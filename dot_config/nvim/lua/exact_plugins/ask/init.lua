-- Hand small things to a model without leaving your place. Point at some lines, say what you want and keep working.
-- Ask answers with places to look: a mark waits where you asked, and nothing opens until you follow it (trail.lua).
-- Edit changes this one file directly, as one undo step, and marks what it changed (edit.lua). One at a time per file,
-- in as many files as you like; the statusline counts what is running and what is ready.
--
--   <leader>k{motion}  ask about what the motion covers (also in visual mode); <leader>K asks about this line
--   <leader>r{motion}  edit it ([r]ework; also in visual mode); <leader>R edits at this line
--   <leader>f          follow the answer or the changes under the cursor, or the next unread; again to come back
--   <leader>x          take back the edit under the cursor (u does too, while it is the last change)
--   <leader>F          drop the mark under the cursor, or the one you are following; an edit stays made
--
-- The model sits behind a command that reads the request on stdin and prints a reply: see ~/.local/bin/ask-about.
-- Design: ~/Products/assistant/discussions/two-cursors.md
local trail = require("plugins.ask.trail")
local edit = require("plugins.ask.edit")
local api = vim.api
local ns = api.nvim_create_namespace("ask")
local M = { command = { "ask-about", "claude" }, timeout = 5 * 60 * 1000 }
local asks, following = {}, nil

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

local function count(ask)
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
  vim.ui.input({ prompt = verb == "edit" and "Edit: " or "Ask: " }, function(text)
    text = text and vim.trim(text)
    if text and text ~= "" then
      M.send(verb, buf, first, last, text)
    elseif text and verb == "ask" then
      M.send(verb, buf, first, last, "What is going on here, and why?")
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

function M.dismiss(ask)
  ask = ask or (trail.is_here() and following) or under_cursor()
  if not ask then
    return vim.notify("Nothing marked here")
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
  local ask = trail.is_here() and following or under_cursor()
  if not ask or not ask.changes then
    return vim.notify("No edit here")
  end
  if not edit.revert(ask.buf, ask.changes) then
    return vim.notify("Those lines have changed since the edit, so they are yours to undo", vim.log.levels.WARN)
  end
  M.dismiss(ask)
end

local function visit(ask)
  if not ask then
    return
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
  local here = under_cursor()
  if here and here.state ~= "asking" then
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
vim.keymap.set("n", "<leader>f", M.follow, { desc = "[f]ollow an answer or edit, or come back" })
vim.keymap.set("n", "<leader>x", M.revert, { desc = "Take back this edit" })
vim.keymap.set("n", "<leader>F", function()
  M.dismiss()
end, { desc = "Drop this mark" })

return M
