-- One tab for one assignment: the log while the agent works, then its commit, or one for each repository it changed, to
-- read before you keep it. Like a trail, closing it puts you back where you were.
local assign = require("plugins.ask.assign")
local log = require("plugins.ask.log")
local api = vim.api
local M = {}
local open -- { tab, from, win, ask, view, log, diff }, where log and diff are buffers made when first shown

-- What to do with something you say to the agent: function(ask, message). Set by init.lua.
M.on_say = nil

-- What you are looking at, if you are in the tab: the assignment, and "log" or "diff".
function M.here()
  if open and api.nvim_get_current_tabpage() == open.tab then
    return open.ask, open.view
  end
end

local function forget()
  local was = open
  open = nil
  for _, buf in pairs({ was.log, was.diff }) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
end

function M.close()
  if not open then
    return
  end
  local tab, from, here = open.tab, open.from, M.here() ~= nil
  if api.nvim_tabpage_is_valid(tab) and #api.nvim_list_tabpages() > 1 then
    vim.cmd.tabclose(api.nvim_tabpage_get_number(tab))
  end
  if open then
    forget()
  end
  if here and api.nvim_win_is_valid(from) then
    api.nvim_set_current_win(from)
  end
end

api.nvim_create_autocmd("TabClosed", {
  group = api.nvim_create_augroup("ask-review", { clear = true }),
  nested = true, -- so that the log hears its buffer go, and stops reading
  callback = function()
    if open and not api.nvim_tabpage_is_valid(open.tab) then
      forget()
    end
  end,
})

-- The keys that matter now. The log never leaves by itself: when the agent finishes, this line says so.
local function bar()
  local ask, text = open.ask, nil
  if ask.steering then
    text = "… telling it"
  elseif open.view == "diff" then
    text = (ask.chain and "<leader>F keep it, and start the next step" or "<leader>F keep it")
      .. "   i ask for a change   <leader>x turn it down   gl how it got here   <leader>f decide later"
  elseif ask.commit then
    text = "● finished   <leader>f read the commit"
  elseif ask.state == "failed" then
    text = "✗ "
      .. vim.split(ask.error, "\n")[1]
      .. "   i say how to go on   <leader>x let it go   <leader>f come back"
  else
    text = "… working   i say something   <leader>x stop it   <leader>f come back"
  end
  vim.wo[open.win][0].winbar = " " .. text:gsub("%%", "%%%%")
end

function M.refresh(ask)
  if open and open.ask == ask and api.nvim_win_is_valid(open.win) then
    bar()
  end
end

local function diff_of(ask)
  local commits = {}
  for number, one in ipairs(ask.commits) do
    local shown = vim
      .system({
        "git",
        "show",
        "--no-color",
        "--no-ext-diff",
        "--stat",
        "--patch",
        "--format=%B",
        one.commit,
      }, { cwd = one.repo, text = true })
      :wait()
    if shown.code ~= 0 then
      vim.notify("The commit can't be read: " .. vim.trim(shown.stderr), vim.log.levels.WARN)
      return nil
    end
    local heading = #ask.commits == 1 and "THE COMMIT"
      or ("COMMIT %d OF %d, IN %s"):format(number, #ask.commits, vim.fs.basename(one.repo))
    table.insert(commits, { heading, shown.stdout })
  end
  local lines, headings = {}, {}
  local function section(heading, text)
    table.insert(headings, #lines)
    vim.list_extend(lines, { heading, "" })
    vim.list_extend(lines, vim.split(vim.trim(text), "\n", { plain = true }))
    table.insert(lines, "")
  end
  local actions = vim.tbl_map(function(action)
    return ("  "):rep(action.depth) .. (action.done and "[x] " or "[ ] ") .. action.name
  end, ask.actions or {})
  if #actions > 0 then
    local open = vim.iter(ask.actions):any(function(action)
      return not action.done
    end)
    section(
      open and "KEEPING IT COMPLETES [x], AND LEAVES [ ] OPEN" or "KEEPING IT COMPLETES",
      table.concat(actions, "\n")
    )
  end
  if vim.trim(ask.note or "") ~= "" then
    section("WHAT THE AGENT SAYS", ask.note)
  end
  for _, one in ipairs(commits) do
    section(one[1], one[2])
  end
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].modifiable = false
  for _, row in ipairs(headings) do
    api.nvim_buf_set_extmark(buf, api.nvim_create_namespace("ask-review"), row, 0, { line_hl_group = "Title" })
  end
  return buf
end

local function flip()
  local ask, view = M.here()
  if view == "diff" then
    M.open(ask, "log")
  elseif ask and ask.commit then
    M.open(ask, "diff")
  end
end

-- A small window at the bottom for what you want to say. <CR> sends it; leaving the window drops it.
local function write()
  local ask = M.here()
  if not ask or ask.steering then
    return
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.b[buf].neorex_title = "Say to the agent"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(ask.unsent or "", "\n", { plain = true }))
  local win = api.nvim_open_win(buf, true, { split = "below", win = open.win, height = 4 })
  vim.wo[win][0].winbar = " Say to the agent   <CR> send   <C-j> new line   q never mind"
  vim.wo[win][0].winfixheight = true
  vim.wo[win][0].wrap = true
  local function leave()
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  local function send()
    local message = vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    leave()
    if message ~= "" then
      M.on_say(ask, message)
    end
  end
  vim.keymap.set({ "n", "i" }, "<CR>", send, { buffer = buf, desc = "Send" })
  vim.keymap.set("i", "<C-j>", "<C-v><NL>", { buffer = buf, desc = "New line" })
  vim.keymap.set("n", "q", leave, { buffer = buf, desc = "Never mind" })
  api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(leave) })
  vim.cmd("startinsert!")
end

local function load_sessions(ask, buf)
  assign.run({ "sessions", ask.id }, ask.root, function(result)
    local ok, sessions = pcall(vim.json.decode, result.stdout, { luanil = { object = true } })
    if result.code == 0 and ok then
      log.set_sessions(buf, sessions)
    end
  end)
end

-- It was told something and goes on: back to the log, and the commit you were reading isn't the one any more.
function M.goes_on(ask)
  if not open or open.ask ~= ask then
    return
  end
  local diff = open.diff
  open.diff = nil
  if open.view == "diff" and api.nvim_win_is_valid(open.win) then
    open.view = "log"
    if open.log then
      api.nvim_win_set_buf(open.win, open.log)
      log.show(open.win)
    elseif M.here() then
      M.open(ask, "log")
    end
  end
  if diff and api.nvim_buf_is_valid(diff) then
    api.nvim_buf_delete(diff, { force = true })
  end
  if open.log then
    api.nvim_win_set_cursor(open.win, { api.nvim_buf_line_count(open.log), 0 })
    load_sessions(ask, open.log)
  end
  bar()
end

-- Shows one side of it, making the tab and the buffer when they aren't there yet. False when it can't be read.
function M.open(ask, view)
  if open and open.ask ~= ask then
    M.close()
  end
  local buf = open and open[view]
  local new = not buf
  if new then
    buf = view == "log" and log.create(ask.question) or view == "diff" and diff_of(ask)
    if not buf then
      return false
    end
    vim.b[buf].neorex_title = (view == "log" and "Log: " or "Commit: ") .. (ask.question or "assignment")
    vim.keymap.set("n", "gl", flip, { buffer = buf, desc = "Flip between the commit and the log" })
    vim.keymap.set("n", "i", write, { buffer = buf, desc = "Say something to the agent" })
  end
  if not open then
    local from = api.nvim_get_current_win()
    vim.cmd("tab split")
    open = { tab = api.nvim_get_current_tabpage(), from = from, win = api.nvim_get_current_win(), ask = ask }
  end
  api.nvim_set_current_tabpage(open.tab)
  if not api.nvim_win_is_valid(open.win) then
    open.win = api.nvim_get_current_win()
  end
  api.nvim_set_current_win(open.win)
  open[view], open.view = buf, view
  api.nvim_win_set_buf(open.win, buf)
  if new then
    vim.bo[buf].filetype = view == "log" and "markdown" or "git"
    pcall(api.nvim_buf_set_name, buf, ("assign://%s/%s"):format(ask.id, view))
  end
  if view == "log" then
    log.show(open.win)
  end
  if view == "log" and new then
    load_sessions(ask, buf)
  end
  bar()
  return true
end

return M
