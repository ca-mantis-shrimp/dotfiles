-- Ask about a place without leaving it. Point at some lines, type a question and keep working: the answer waits as
-- a mark where you asked, and nothing opens until you follow it. Answers are places with short captions (trail.lua).
--
--   <leader>k{motion}  ask about what the motion covers (also in visual mode); <leader>K asks about this line
--   <leader>f          follow the answer under the cursor, or the next unread one; again to come back
--   <leader>F          drop the question under the cursor, or the one you are following
--
-- The model sits behind a command that reads the request on stdin and prints stops: see ~/.local/bin/ask-about.
-- Design: ~/Products/assistant/discussions/two-cursors.md
local trail = require("plugins.ask.trail")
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
    return mark[1], mark[3].end_row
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

local function project_of(buf)
  local name = vim.bo[buf].buftype == "" and vim.uv.fs_realpath(api.nvim_buf_get_name(buf)) or nil
  local dir = name and vim.fs.dirname(name) or vim.fn.getcwd()
  local root = vim.fs.root(dir, ".git") or dir
  root = vim.uv.fs_realpath(root) or root
  return root, name and vim.fs.relpath(root, name)
end

local function receive(ask, result)
  ask.job = nil
  local ok, stops = pcall(vim.json.decode, result.stdout or "")
  if result.code == 0 and ok and vim.islist(stops) and #stops > 0 then
    ask.state, ask.stops = "ready", stops
    label(ask, ("● %d place%s"):format(#stops, #stops == 1 and "" or "s"))
  else
    local reason = vim.trim(result.stderr or "")
    ask.state = "failed"
    ask.error = result.code == 124 and "it took too long" or reason ~= "" and reason or "no answer came back"
    label(ask, "✗ ask failed", "DiagnosticWarn")
  end
  api.nvim_exec_autocmds("User", { pattern = "AskAnswered", data = { state = ask.state } })
end

function M.send(buf, first, last, question)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local root, file = project_of(buf)
  local ask = { buf = buf, question = question, root = root, state = "asking" }
  ask.mark = api.nvim_buf_set_extmark(buf, ns, first - 1, 0, { end_row = last - 1 })
  label(ask, "… asking")
  table.insert(asks, ask)
  local request = {
    question = question,
    file = file,
    first = first,
    last = last,
    lines = api.nvim_buf_get_lines(buf, first - 1, last, false),
  }
  local started, job = pcall(
    vim.system,
    M.command,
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

local function prompt(first, last)
  local buf = api.nvim_get_current_buf()
  vim.ui.input({ prompt = "Ask: " }, function(question)
    if question then
      M.send(buf, first, last, vim.trim(question) ~= "" and question or "What is going on here, and why?")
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
    return vim.notify("No question here")
  end
  if ask.job then
    ask.job:kill("sigterm")
  end
  if ask == following and trail.is_here() then
    trail.close()
  end
  if api.nvim_buf_is_valid(ask.buf) then
    api.nvim_buf_del_extmark(ask.buf, ns, ask.mark)
  end
  asks = vim.tbl_filter(function(other)
    return other ~= ask
  end, asks)
end

local function visit(ask)
  if not ask then
    return
  end
  if ask.state == "failed" then
    vim.notify(("Ask failed: %s\n%s"):format(ask.question, ask.error), vim.log.levels.WARN)
    return M.dismiss(ask)
  end
  local first = rows(ask)
  if trail.open(ask.root, ask.question, first and { bufnr = ask.buf, lnum = first + 1 }, ask.stops) then
    following = ask
  end
  ask.state = "seen"
  label(ask, ("○ %d place%s"):format(#ask.stops, #ask.stops == 1 and "" or "s"), "AskSeen")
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
        return (ask.state == "failed" and "✗ " or "● ") .. ask.question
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

function M.operator()
  prompt(vim.fn.line("'["), vim.fn.line("']"))
end

vim.keymap.set("n", "<leader>k", function()
  vim.o.operatorfunc = "v:lua.require'plugins.ask'.operator"
  return "g@"
end, { expr = true, desc = "As[k] about {motion}" })
vim.keymap.set("x", "<leader>k", function()
  vim.o.operatorfunc = "v:lua.require'plugins.ask'.operator"
  return "g@"
end, { expr = true, desc = "As[k] about the selection" })
vim.keymap.set("n", "<leader>K", function()
  local line = vim.fn.line(".")
  prompt(line, line)
end, { desc = "As[K] about this line" })
vim.keymap.set("n", "<leader>f", M.follow, { desc = "[f]ollow an answer, or come back" })
vim.keymap.set("n", "<leader>F", function()
  M.dismiss()
end, { desc = "Drop this question" })

return M
