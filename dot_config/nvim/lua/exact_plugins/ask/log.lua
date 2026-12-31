-- What an agent did, as a buffer: what it says as markdown, and each command, edit and file it read folded to one line
-- with the output inside. It is the session's own transcript, read from disk as it grows, so it works during and after.
local api = vim.api
local ns = api.nvim_create_namespace("ask-log")
local M = {}
local logs = {} -- [buf] = { path, offset, rest, calls = { [id] = extmark }, folds = { [line] = fold level } }

function M.fold(line)
  local log = logs[api.nvim_get_current_buf()]
  return log and log.folds[line] or "0"
end

-- Puts lines in at a row, and keeps a window that was at the end at the end.
local function insert(buf, row, lines, fold)
  local log = logs[buf]
  local count = api.nvim_buf_line_count(buf)
  local at_end = vim.tbl_filter(function(win)
    return api.nvim_win_get_cursor(win)[1] == count
  end, vim.fn.win_findbuf(buf))
  local folds = vim.tbl_map(function()
    return fold
  end, lines)
  log.folds = vim.list_extend(vim.list_extend(vim.list_slice(log.folds, 1, row), folds), log.folds, row + 1)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, row, row, false, lines)
  vim.bo[buf].modifiable = false
  for _, win in ipairs(at_end) do
    api.nvim_win_set_cursor(win, { count + #lines, 0 })
  end
end

local function split(text)
  text = text:gsub("\27%[[%d;?]*%a", ""):gsub("\r", "")
  return vim.split(vim.trim(text), "\n", { plain = true })
end

-- A fence longer than any inside it, so output that is markdown itself stays output.
local function fenced(text, language)
  local longest = 2
  for ticks in text:gmatch("`+") do
    longest = math.max(longest, #ticks)
  end
  local fence = ("`"):rep(longest + 1)
  local lines = split(text)
  table.insert(lines, 1, fence .. (language or ""))
  table.insert(lines, fence)
  return lines
end

-- Paths are shown from the repository, not from where the sandbox keeps it.
local function shorten(text)
  return (text:gsub("/srv/job/[^/%s]+/work/", ""))
end

local function changed(old, new)
  return vim.text.diff(old .. "\n", new .. "\n", { ctxlen = 3 }):gsub("\n$", "")
end

-- The one line that stands for a call, and what belongs in its fold before the output.
local function describe(name, input)
  local path = input.file_path or input.path
  local title, body = nil, {}
  if input.command then
    title = split(input.command)[1]:gsub("^cd %S+%s*[;&]+%s*(%S)", "%1")
    if vim.trim(input.command) ~= title or #title > 100 then
      body = fenced(input.command, "sh")
    end
  else
    title = name .. " " .. (path or input.pattern or input.description or input.query or input.url or "")
  end
  -- Claude edits one place at a time; pi sends a list.
  local edits = input.edits or { input }
  for _, edit in ipairs(type(edits) == "table" and edits or {}) do
    local old, new = edit.old_string or edit.oldText, edit.new_string or edit.newText
    if old and new then
      vim.list_extend(body, fenced(changed(old, new), "diff"))
    end
  end
  if path and type(input.content) == "string" then
    vim.list_extend(body, fenced(input.content))
  end
  title = shorten(vim.trim(title))
  if vim.fn.strchars(title) > 100 then
    title = vim.fn.strcharpart(title, 0, 99) .. "…"
  end
  return title:find("`") and title or "`" .. title .. "`", body
end

local function say(buf, text)
  local lines = split(text)
  if #lines == 1 and lines[1] == "" then
    return
  end
  table.insert(lines, 1, "")
  table.insert(lines, "")
  insert(buf, api.nvim_buf_line_count(buf), lines, "0")
end

local function call(buf, id, name, input)
  local title, body = describe(name, type(input) == "table" and input or {})
  local row = api.nvim_buf_line_count(buf)
  insert(buf, row, { "▸ " .. title }, ">1")
  insert(buf, row + 1, body, "1")
  logs[buf].calls[id] = api.nvim_buf_set_extmark(buf, ns, row, 0, {})
end

local function answer(buf, id, content, failed)
  local log = logs[buf]
  local mark = log.calls[id]
  if not mark then
    return
  end
  log.calls[id] = nil
  if type(content) == "table" then
    content = vim.iter(content):fold("", function(all, part)
      return all .. (part.text or ("[" .. (part.type or "?") .. "]")) .. "\n"
    end)
  end
  local first = api.nvim_buf_get_extmark_by_id(buf, ns, mark, {})[1]
  local last = first + 1
  while log.folds[last + 1] == "1" do
    last = last + 1
  end
  local lines = vim.trim(content or "") ~= "" and fenced(shorten(content)) or { "(no output)" }
  insert(buf, last, lines, "1")
  if failed then
    api.nvim_buf_set_extmark(buf, ns, first, 0, { id = mark, virt_text = { { "✗ failed", "DiagnosticWarn" } } })
  end
end

-- Claude and pi write the same three things in different shapes. What a subagent does stays inside the call that
-- started it, and thinking is left out.
local function add(buf, event)
  local message = event.message
  if type(message) ~= "table" or type(message.content) ~= "table" or event.parent_tool_use_id then
    return
  end
  if event.type == "message_end" and message.role == "toolResult" then
    return answer(buf, message.toolCallId, message.content, message.isError)
  end
  local agent = event.type == "assistant" or event.type == "message_end" and message.role == "assistant"
  for _, part in ipairs(message.content) do
    if agent and part.type == "text" then
      say(buf, part.text)
    elseif agent and part.type == "tool_use" then
      call(buf, part.id, part.name, part.input)
    elseif agent and part.type == "toolCall" then
      call(buf, part.id, part.name, part.arguments)
    elseif event.type == "user" and part.type == "tool_result" then
      answer(buf, part.tool_use_id, part.content, part.is_error)
    end
  end
end

-- What was written since the last look. The last line may be half written, so it waits for the rest.
local function read(buf)
  local log = logs[buf]
  local file = log.path and io.open(log.path, "r")
  if not file then
    return
  end
  file:seek("set", log.offset)
  local text = file:read("*a")
  file:close()
  log.offset = log.offset + #text
  local lines = vim.split(log.rest .. text, "\n", { plain = true })
  log.rest = table.remove(lines)
  for _, line in ipairs(lines) do
    local ok, event = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if ok and type(event) == "table" then
      add(buf, event)
    end
  end
end

function M.set_path(buf, path)
  if logs[buf] then
    logs[buf].path = path
    read(buf)
  end
end

-- Call this with the buffer in a window: folds belong to windows.
function M.show(win)
  local wo = vim.wo[win][0]
  wo.foldmethod = "expr"
  wo.foldexpr = "v:lua.require'plugins.ask.log'.fold(v:lnum)"
  wo.foldtext = ""
  wo.foldlevel = 0
  wo.foldenable = true
  wo.wrap = true
  wo.linebreak = true
end

function M.create(title)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "# " .. title })
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].modifiable = false
  logs[buf] = { offset = 0, rest = "", calls = {}, folds = { "0" } }
  local timer = assert(vim.uv.new_timer())
  timer:start(
    300,
    300,
    vim.schedule_wrap(function()
      if logs[buf] then
        read(buf)
      end
    end)
  )
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    callback = function()
      timer:close()
      logs[buf] = nil
    end,
  })
  return buf
end

return M
