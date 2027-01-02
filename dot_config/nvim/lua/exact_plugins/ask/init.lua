-- Hand small things to a model without leaving your place. Point at some lines, say what you want and keep working.
-- Ask answers with places to look: a mark waits where you asked, and nothing opens until you follow it (trail.lua).
-- Edit changes this one file directly, as one undo step, and marks what it changed (edit.lua). One at a time per file,
-- in as many files as you like; the statusline counts what is running and what is ready.
-- Assign hands an action or a charter, with everything open under it, to an agent, which brings back a commit in each
-- repository it changed (assign.lua). You read them in one tab with the log of how they were made (review.lua, log.lua),
-- where you can also say something to the agent.
--
-- Keys and workflow: :help ask (doc/ask.txt)
--
-- The model sits behind a command that reads the request on stdin and prints a reply: see ~/.local/bin/ask-about.
-- Design: ~/Products/assistant/discussions/two-cursors.md
local trail = require("plugins.ask.trail")
local edit = require("plugins.ask.edit")
local assign = require("plugins.ask.assign")
local review = require("plugins.ask.review")
local api = vim.api
local ns = api.nvim_create_namespace("ask")
local M = { command = { "ask-about", "claude" }, timeout = 5 * 60 * 1000 }
local asks, following = {}, nil
local take_step -- starts the next step of a sequential action

api.nvim_set_hl(0, "AskMark", { default = true, link = "Special" })
api.nvim_set_hl(0, "AskSeen", { default = true, link = "Comment" })

-- The mark moves with the text, so its position is read back from the buffer. nil once the text is gone.
local function rows(ask)
  if not api.nvim_buf_is_loaded(ask.buf) then
    return nil
  end
  local mark = api.nvim_buf_get_extmark_by_id(ask.buf, ns, ask.mark, { details = true })
  if mark[1] then
    return mark[1], math.max(mark[1], mark[3].end_row) -- a line opened just above pushes only the start down
  end
end

local function label(ask, text, highlight)
  local first, last = rows(ask)
  if first then
    api.nvim_buf_set_extmark(ask.buf, ns, first, 0, {
      id = ask.mark,
      end_row = last,
      virt_text = { { text, highlight or "AskMark" } },
    })
  end
end

-- For the statusline: what is ready to follow, what failed, what is still running.
function M.status()
  local counts = { ready = 0, failed = 0, asking = 0 }
  for _, ask in ipairs(asks) do
    if counts[ask.state] then
      counts[ask.state] = counts[ask.state] + 1
    end
  end
  local parts = {}
  for _, show in ipairs({ { "●", counts.ready }, { "✗", counts.failed }, { "…", counts.asking } }) do
    if show[2] > 0 then
      table.insert(parts, show[1] .. show[2])
    end
  end
  return table.concat(parts, " ")
end

local function is_editing(buf)
  return vim.iter(asks):any(function(ask)
    return ask.buf == buf and ask.verb == "edit" and ask.state == "asking"
  end)
end

local function project_of(buf)
  local name = vim.bo[buf].buftype == "" and vim.uv.fs_realpath(api.nvim_buf_get_name(buf)) or nil
  local dir = name and vim.fs.dirname(name) or vim.fn.getcwd()
  local root = vim.fs.root(dir, ".git") or dir
  root = vim.uv.fs_realpath(root) or root
  return root, name and vim.fs.relpath(root, name)
end

local function commits(number)
  return number == 1 and "1 commit" or number .. " commits"
end

local function count(ask)
  if ask.commit then
    return commits(#ask.commits)
  end
  local n = #(ask.changes or ask.stops)
  return ("%d %s%s"):format(n, ask.changes and "change" or "place", n == 1 and "" or "s")
end

local function finish(ask, failure)
  ask.state, ask.error = failure and "failed" or "ready", failure
  if failure then
    label(ask, ("✗ %s failed"):format(ask.verb), "DiagnosticWarn")
  else
    label(ask, "● " .. count(ask))
  end
  review.refresh(ask)
  vim.cmd.redrawstatus({ bang = true })
  api.nvim_exec_autocmds("User", { pattern = "AskAnswered", data = { state = ask.state } })
end

-- Text never moves under your hands: while you are typing or selecting in this buffer, the edit waits for normal mode.
local function apply(ask, edits)
  if not vim.list_contains(asks, ask) then
    return
  end
  if not api.nvim_buf_is_loaded(ask.buf) then
    return finish(ask, "the file was closed. Nothing was changed")
  end
  if api.nvim_get_current_buf() == ask.buf and api.nvim_get_mode().mode ~= "n" then
    label(ask, "● edit ready, waiting for normal mode")
    return api.nvim_create_autocmd("ModeChanged", {
      pattern = "*:n",
      once = true,
      callback = vim.schedule_wrap(function()
        apply(ask, edits)
      end),
    })
  end
  local changes, problem = edit.apply(ask.buf, edits)
  ask.changes = changes
  finish(ask, problem)
end

local function receive(ask, result)
  ask.job = nil
  local ok, reply = pcall(vim.json.decode, result.stdout or "")
  ok = ok and result.code == 0 and type(reply) == "table"
  if ok and ask.verb == "ask" and #reply > 0 then
    ask.stops = reply
    return finish(ask)
  elseif ok and ask.verb == "edit" and #(reply.edits or {}) > 0 then
    return apply(ask, reply.edits)
  end
  local reason = ok and reply.note or vim.trim(result.stderr or "")
  finish(ask, result.code == 124 and "it took too long" or reason and reason ~= "" and reason or "no answer came back")
end

function M.send(verb, buf, first, last, question)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local root, file = project_of(buf)
  if verb == "edit" and is_editing(buf) then
    return vim.notify("Already editing this file: one at a time")
  end
  if verb == "edit" and not file then
    return vim.notify("Edit needs a file that has been saved once", vim.log.levels.WARN)
  end
  local ask = { verb = verb, buf = buf, question = question, root = root, file = file, state = "asking" }
  ask.mark = api.nvim_buf_set_extmark(buf, ns, first - 1, 0, { end_row = last - 1 })
  label(ask, verb == "edit" and "… editing" or "… asking")
  table.insert(asks, ask)
  local request = {
    question = question,
    file = file,
    first = first,
    last = last,
    lines = api.nvim_buf_get_lines(buf, first - 1, last, false),
    text = verb == "edit" and table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") or nil,
  }
  local started, job = pcall(
    vim.system,
    vim.list_extend(vim.list_slice(M.command), { verb }),
    { cwd = root, stdin = vim.json.encode(request), text = true, timeout = M.timeout },
    vim.schedule_wrap(function(result)
      if vim.list_contains(asks, ask) then
        receive(ask, result)
      end
    end)
  )
  if started then
    ask.job = job
  else
    receive(ask, { code = 1, stderr = job })
  end
end

local function prompt(verb, first, last)
  local buf = api.nvim_get_current_buf()
  if verb == "edit" and is_editing(buf) then
    return vim.notify("Already editing this file: one at a time")
  end
  local label, usual = "Ask: ", "What is going on here, and why?"
  if verb == "edit" then
    local actions = vim.bo[buf].filetype == "actions"
    label = actions and "Edit (empty: break into steps): " or "Edit: "
    usual = actions and "Break this into steps, one for each commit, in the repository it belongs to." or nil
  end
  vim.ui.input({ prompt = label }, function(text)
    text = text and vim.trim(text)
    text = text == "" and usual or text
    if text and text ~= "" then
      M.send(verb, buf, first, last, text)
    end
  end)
end

-- The question at the cursor. When several share the place, an answer you haven't read wins, then the newest.
local function under_cursor()
  local buf, row = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)[1] - 1
  local best
  for _, ask in ipairs(asks) do
    if ask.buf == buf then
      local first, last = rows(ask)
      local unread = ask.state == "ready" or ask.state == "failed"
      if first and row >= first and row <= last and (unread or not best or best.state == "seen") then
        best = ask
      end
    end
  end
  return best
end

-- What you are reading in a tab of its own, if you are.
local function reading()
  return review.here() or trail.is_here() and following or nil
end

local function reload()
  vim.cmd("silent! checktime")
end

-- Tell ~/.local/bin/assign what you decided, and drop the mark once it is done.
local function settle(ask, decision)
  ask.settling = true
  assign.run({ decision, ask.id }, ask.root, function(result)
    ask.settling = nil
    if result.code ~= 0 then
      return vim.notify(("Couldn't %s it: %s"):format(decision, vim.trim(result.stderr)), vim.log.levels.WARN)
    end
    if ask == review.here() then
      review.close()
    end
    ask.settled = true
    M.dismiss(ask)
    reload()
    local warning = vim.trim(result.stderr or "")
    if decision == "accept" then
      vim.notify(
        ("In %s: %s"):format(vim.fs.basename(ask.repo), ask.subject) .. (warning ~= "" and "\n" .. warning or "")
      )
      if ask.chain then
        take_step(ask.buf, ask.chain)
      end
    end
  end)
end

local function turn_down(ask)
  local question = ask.state == "asking" and "Stop the agent and lose its work?" or "Turn this down and lose it?"
  if
    not ask.settling
    and not ask.steering
    and (ask.state == "failed" or vim.fn.confirm(question, "&Yes\n&No", 2) == 1)
  then
    settle(ask, "drop")
  end
end

local function accept(ask)
  local shown, view = review.here()
  if ask ~= shown or view ~= "diff" then
    return vim.notify("Read it first: <leader>f")
  end
  local unsaved = assign.unsaved(ask.commits)
  if vim.bo[ask.buf].modified then
    table.insert(unsaved, ask.file)
  end
  if #unsaved > 0 then
    return vim.notify("Save these first: " .. table.concat(unsaved, ", "), vim.log.levels.WARN)
  end
  if not ask.settling and not ask.steering then
    settle(ask, "accept")
  end
end

function M.dismiss(ask)
  ask = ask or reading() or under_cursor()
  if not ask then
    return vim.notify("Nothing marked here")
  end
  if ask.verb == "assign" and ask.id and not ask.settled then
    return (ask.commit and accept or turn_down)(ask)
  end
  if ask.job then
    ask.job:kill("sigterm")
  end
  if ask == following and trail.is_here() then
    trail.close()
  end
  if api.nvim_buf_is_valid(ask.buf) then
    api.nvim_buf_del_extmark(ask.buf, ns, ask.mark)
    edit.forget(ask.buf, ask.changes or {})
  end
  asks = vim.tbl_filter(function(other)
    return other ~= ask
  end, asks)
end

function M.revert()
  local ask = reading() or under_cursor()
  if ask and ask.id then
    return turn_down(ask)
  end
  if not ask or not ask.changes then
    return vim.notify("No edit here")
  end
  if not edit.revert(ask.buf, ask.changes) then
    return vim.notify("Those lines have changed since the edit, so they are yours to undo", vim.log.levels.WARN)
  end
  M.dismiss(ask)
end

-- Its log, while it works or when it failed, or its commit.
local function show(ask, view)
  if review.open(ask, view) and view == "diff" then
    ask.state = "seen"
    label(ask, "○ " .. count(ask), "AskSeen")
  end
end

local function visit(ask)
  if not ask then
    return
  end
  if ask.id then
    return show(ask, ask.commit and "diff" or "log")
  end
  if ask.state == "failed" then
    vim.notify(("%s failed: %s\n%s"):format(ask.verb, ask.question, ask.error), vim.log.levels.WARN)
    return M.dismiss(ask)
  end
  if ask.changes then
    ask.stops = edit.stops(ask.buf, ask.changes, ask.file)
    if #ask.stops == 0 then
      vim.notify("Nothing is left of that edit")
      return M.dismiss(ask)
    end
  end
  local first = rows(ask)
  if trail.open(ask.root, ask.question, first and { bufnr = ask.buf, lnum = first + 1 }, ask.stops) then
    following = ask
  end
  ask.state = "seen"
  label(ask, "○ " .. count(ask), "AskSeen")
end

function M.follow()
  if trail.is_here() then
    return trail.close()
  end
  local reviewed, view = review.here()
  if reviewed and view == "log" and reviewed.commit then
    return show(reviewed, "diff")
  elseif reviewed then
    return review.close()
  end
  local here = under_cursor()
  if here and (here.id or here.state ~= "asking") then
    return visit(here)
  end
  local waiting = vim.tbl_filter(function(ask)
    return ask.state == "ready" or ask.state == "failed"
  end, asks)
  if #waiting > 1 then
    return vim.ui.select(waiting, {
      prompt = "Follow",
      format_item = function(ask)
        return ("%s %s  %s: %s"):format(
          ask.state == "failed" and "✗" or "●",
          ask.file or "",
          ask.verb,
          ask.question
        )
      end,
    }, visit)
  end
  if waiting[1] then
    return visit(waiting[1])
  end
  local asking = #vim.tbl_filter(function(ask)
    return ask.state == "asking"
  end, asks)
  vim.notify(asking > 0 and ("Still looking into %d"):format(asking) or "No answers waiting")
end

local function mark_action(ask, buf)
  local row = assign.row(buf, ask.action)
  if not row then
    return
  end
  if ask.buf ~= buf then
    ask.mark = nil
  end
  ask.buf = buf
  ask.mark = api.nvim_buf_set_extmark(buf, ns, row, 0, { id = ask.mark, end_row = row })
  local shown = {
    asking = "… working",
    ready = ask.commit and "● " .. count(ask),
    failed = "✗ assign failed",
    seen = ask.commit and "○ " .. count(ask),
  }
  label(ask, shown[ask.state], ask.state == "seen" and "AskSeen" or ask.state == "failed" and "DiagnosticWarn" or nil)
end

-- A file opens with its folds closed, and a closed fold hides the line and its mark. Folds are worked out a little after
-- the file is shown, so this looks until it has opened one.
local function reveal(ask, tries)
  local row = rows(ask)
  local opened = false
  for _, win in ipairs(row and vim.fn.win_findbuf(ask.buf) or {}) do
    api.nvim_win_call(win, function()
      if vim.fn.foldclosed(row + 1) ~= -1 then
        vim.cmd((row + 1) .. "foldopen!")
        opened = true
      end
    end)
  end
  tries = tries or 10
  if row and not opened and tries > 1 then
    vim.defer_fn(function()
      reveal(ask, tries - 1)
    end, 100)
  end
end

local function reveal_all(buf)
  for _, ask in ipairs(asks) do
    if ask.verb == "assign" and ask.buf == buf then
      reveal(ask)
    end
  end
end

local function wait_for(ask)
  local said = ask.said
  ask.waiting = true
  assign.run({ "wait", ask.id }, ask.root, function(result)
    ask.waiting = nil
    if not vim.list_contains(asks, ask) or ask.steering then -- say() waits again when it has been told
      return
    end
    if said ~= ask.said then -- this may be how things were before you said something
      return wait_for(ask)
    end
    local ok, reply = pcall(vim.json.decode, result.stdout)
    if ok and reply.state == "ready" then
      ask.commit, ask.subject, ask.note, ask.actions = reply.commit, reply.subject, reply.note, reply.actions
      ask.commits = reply.commits
      return finish(ask)
    end
    finish(ask, ok and reply.note or vim.trim(result.stderr))
  end)
end

-- Say something to an agent that works, or that has finished: it stops, reads it and goes on from where it was.
local function say(ask, message)
  if ask.settling or ask.steering then
    return
  end
  ask.steering, ask.unsent = true, message
  review.refresh(ask)
  assign.run({ "steer", ask.id, message }, ask.root, function(result)
    ask.steering = nil
    if not vim.list_contains(asks, ask) then
      return
    end
    if result.code == 0 then
      ask.unsent, ask.said = nil, (ask.said or 0) + 1
      ask.state, ask.commit, ask.subject, ask.note, ask.actions, ask.error = "asking", nil, nil, nil, nil, nil
      label(ask, "… working")
      review.goes_on(ask)
      vim.cmd.redrawstatus({ bang = true })
    else
      vim.notify("It wasn't told: " .. vim.trim(result.stderr), vim.log.levels.WARN)
      review.refresh(ask)
    end
    if ask.state == "asking" and not ask.waiting then
      wait_for(ask)
    end
  end)
end
review.on_say = say

-- Mark what is assigned in this buffer, as `assign list` has it. An action can have been assigned again since, from a
-- shell or another editor: then the mark it had, such as why the first one failed, is out of date.
local function pick_up(buf, listed)
  for _, one in ipairs(api.nvim_buf_is_loaded(buf) and listed or {}) do
    local row = assign.row(buf, one.action)
    local known = vim.iter(asks):find(function(ask)
      return ask.action == one.action
    end)
    if row and known and known.id and known.id ~= one.id and not known.settling then
      if known == review.here() then
        review.close()
      end
      known.settled = true
      M.dismiss(known)
      known = nil
    end
    if row and not known then
      local root, file = project_of(buf)
      local ask = { verb = "assign", id = one.id, action = one.action, repo = one.repo, state = "asking" }
      ask.chain = one.chain
      ask.root, ask.file, ask.question = root, file, assign.name(buf, row)
      table.insert(asks, ask)
      mark_action(ask, buf)
      reveal(ask)
      wait_for(ask)
    end
  end
end

-- Everything assigned and not kept or turned down yet, in this window's location list, each at its action.
function M.list()
  local win = api.nvim_get_current_win()
  assign.run({ "list" }, nil, function(result)
    local ok, listed = pcall(vim.json.decode, result.stdout, { luanil = { object = true } })
    if result.code ~= 0 or not ok then
      return vim.notify("Can't list what is assigned: " .. vim.trim(result.stderr), vim.log.levels.WARN)
    end
    if #listed == 0 then
      return vim.notify("Nothing is assigned")
    end
    for _, buf in ipairs(api.nvim_list_bufs()) do -- so the marks say what the list does
      if vim.bo[buf].filetype == "actions" or api.nvim_buf_get_name(buf):match("/%.clearhead/charters/[^/]+%.md$") then
        pick_up(buf, listed)
      end
    end
    if not api.nvim_win_is_valid(win) then
      return
    end
    local shown = { working = "… working", failed = "✗ failed" }
    local items = vim.tbl_map(function(one)
      local place = assign.find(one.workspace, one.action) or {}
      return {
        filename = place.file,
        lnum = place.row and place.row + 1 or nil,
        text = ("%s  %s  (%s)"):format(
          shown[one.state] or "● " .. commits(one.commits),
          place.name or one.action,
          vim.fs.basename(one.repo)
        ),
      }
    end, listed)
    vim.fn.setloclist(win, {}, " ", { title = "Assigned", items = items })
    api.nvim_set_current_win(win)
    vim.cmd.lopen({ count = math.min(#items + 1, 10) })
  end)
end

local function is_assigned(action)
  return vim.iter(asks):any(function(ask)
    return ask.action == action
  end)
end

local function hand_over(buf, action, repo, chain)
  local root, file = project_of(buf)
  local ask = { verb = "assign", action = action, root = root, file = file, repo = repo, chain = chain }
  ask.state, ask.question = "asking", assign.name(buf, assign.row(buf, action) or 0)
  table.insert(asks, ask)
  mark_action(ask, buf)
  reveal(ask)
  assign.run({ "start", action, repo, chain }, root, function(result)
    if result.code ~= 0 then
      return finish(ask, vim.trim(result.stderr))
    end
    ask.id = vim.trim(result.stdout)
    if not vim.list_contains(asks, ask) then -- you dropped it before it had an id
      return assign.run({ "drop", ask.id }, root, reload)
    end
    reload() -- its action is in progress now
    wait_for(ask)
  end)
end

-- Start the next step of a sequential action whose steps name their repository, or say why not. Any other action is
-- for `otherwise`.
function take_step(buf, chain, otherwise)
  local next, problem = assign.next((project_of(buf)), chain)
  if not next then
    return vim.notify("Can't tell what comes next: " .. problem, vim.log.levels.WARN)
  end
  if next.state == "none" then
    return otherwise and otherwise()
  end
  if next.state ~= "ready" then
    return vim.notify(next.note)
  end
  local action = "urn:uuid:" .. next.step.id
  if not is_assigned(action) then
    local where = vim.fs.basename(next.repo)
    vim.notify(("Step %d of %d, in %s: %s"):format(next.number, next.of, where, next.step.name))
    hand_over(buf, action, next.repo, chain)
  end
end

-- Hand the action under the cursor, or the charter you are in, to an agent. A sequential action goes step by step.
function M.assign()
  local buf = api.nvim_get_current_buf()
  local action = assign.target(buf)
  if not action then
    return vim.notify("Assign needs an action under the cursor, or a charter")
  end
  if vim.bo[buf].modified then
    return vim.notify("Save this first: the agent reads it from disk", vim.log.levels.WARN)
  end
  if is_assigned(action) then
    return vim.notify("That is already assigned")
  end
  local function whole()
    assign.choose_repo((project_of(buf)), function(repo)
      hand_over(buf, action, repo)
    end)
  end
  if vim.bo[buf].filetype ~= "actions" then -- a charter
    return whole()
  end
  take_step(buf, action, whole)
end

-- Opening or reloading an actions file or a charter: put the marks back, and pick up what was assigned before Neovim started.
local function restore(buf)
  for _, ask in ipairs(asks) do
    if ask.verb == "assign" then
      mark_action(ask, buf)
    end
  end
  assign.run({ "list" }, nil, function(result)
    local ok, listed = pcall(vim.json.decode, result.stdout)
    pick_up(buf, ok and listed or {})
  end)
end

-- Each verb is an operator: a key and a motion, the same key on a selection, and the capital for this line.
for verb, key in pairs({ ask = { "k", "K", "As[k] about" }, edit = { "r", "R", "[r]ework" } }) do
  M[verb .. "_operator"] = function()
    prompt(verb, vim.fn.line("'["), vim.fn.line("']"))
  end
  vim.keymap.set({ "n", "x" }, "<leader>" .. key[1], function()
    vim.o.operatorfunc = ("v:lua.require'plugins.ask'.%s_operator"):format(verb)
    return "g@"
  end, { expr = true, desc = key[3] .. " {motion} or the selection" })
  vim.keymap.set("n", "<leader>" .. key[2], function()
    local line = vim.fn.line(".")
    prompt(verb, line, line)
  end, { desc = key[3] .. " this line" })
end
local group = api.nvim_create_augroup("ask", { clear = true })
api.nvim_create_autocmd("BufUnload", {
  desc = "Closing or reloading a file lets go of the edits made in it",
  group = group,
  callback = function(event)
    for _, ask in ipairs(vim.list_slice(asks)) do
      if ask.buf == event.buf and ask.verb == "edit" and ask.state ~= "asking" then
        M.dismiss(ask)
      end
    end
  end,
})
api.nvim_create_autocmd("BufWritePost", {
  desc = "Saving keeps an edit, so it stops being highlighted",
  group = group,
  callback = function(event)
    for _, ask in ipairs(asks) do
      if ask.buf == event.buf and ask.changes then
        edit.unhighlight(ask.buf, ask.changes)
      end
    end
  end,
})
api.nvim_create_autocmd("BufWinEnter", {
  desc = "Open the folds around what is assigned",
  group = group,
  pattern = { "*.actions", "*/.clearhead/charters/*.md" },
  callback = function(event)
    reveal_all(event.buf)
  end,
})
api.nvim_create_autocmd("BufReadPost", {
  desc = "Show which actions and charters are assigned",
  group = group,
  pattern = { "*.actions", "*/.clearhead/charters/*.md" },
  callback = function(event)
    restore(event.buf)
  end,
})
vim.keymap.set("n", "<leader>d", M.assign, { desc = "[d]elegate this action or charter to an agent" })
vim.keymap.set("n", "<leader>D", M.list, { desc = "List everything [D]elegated to an agent" })
vim.keymap.set("n", "<leader>f", M.follow, { desc = "[f]ollow an answer, edit or assignment, or come back" })
vim.keymap.set("n", "<leader>x", M.revert, { desc = "Take back this edit, or turn down this commit" })
vim.keymap.set("n", "<leader>F", function()
  M.dismiss()
end, { desc = "Finish: keep it and drop this mark" })

return M
