-- What an agent did, as a buffer: what it says as markdown, and each thing it did folded to one line that says what for,
-- with the command and its output inside. Looking around is one line, however many commands it took (command.lua tells
-- which those are). It is read from the sessions' own transcripts as they grow, so it works during and after.
local command = require("plugins.ask.command")
local api = vim.api
local ns = api.nvim_create_namespace("ask-log")
local paint_ns = api.nvim_create_namespace("ask-log-paint")
-- What it did recedes, so what it says stands out; the icon drawn over the ▸ tells which kind of step it was.
local icons = {
  looked = { "󰍉", "Comment" },
  changed = { "󰏫", "Function" },
  ran = { "󰆍", "Special" },
}
local M = {}
-- [buf] = { sessions = { { path, said } }, at = which of them, offset, rest, calls = { [id] = { mark, level, ... } },
--           looking = the line that stands for looking around, said = a mark on the last thing it said, folds = { [line] = fold level } }
local logs = {}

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

local function paint(buf, row, kind, failed)
  local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  local function colour(first, last, group, priority)
    api.nvim_buf_set_extmark(buf, paint_ns, row, first, { end_col = last, hl_group = group, priority = priority })
  end
  api.nvim_buf_clear_namespace(buf, paint_ns, row, row + 1)
  colour(0, #line, failed and "DiagnosticError" or "Comment", 200)
  local added, removed, past = line:match("  ()%+%d+ ()−%d+()$")
  if kind == "changed" and added and not failed then
    colour(added - 1, removed - 2, "Added", 201)
    colour(removed - 1, past - 1, "Removed", 201)
  end
  api.nvim_buf_set_extmark(buf, paint_ns, row, line:find("▸", 1, true) - 1, {
    virt_text = { failed and { icons[kind][1], "DiagnosticError" } or icons[kind] },
    virt_text_pos = "overlay",
    hl_mode = "combine",
  })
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

local function count(text)
  return select(2, vim.trim(text):gsub("\n", "\n")) + (vim.trim(text) == "" and 0 or 1)
end

-- What a change to a file did, and the difference for its fold. Claude edits one place at a time; pi sends a list.
local function changes(input)
  local body, added, removed, edits = {}, 0, 0, input.edits or { input }
  for _, edit in ipairs(type(edits) == "table" and edits or {}) do
    local old, new = edit.old_string or edit.oldText, edit.new_string or edit.newText
    if old and new then
      local diff = vim.text.diff(old .. "\n", new .. "\n", { ctxlen = 3 })
      added = added + select(2, ("\n" .. diff):gsub("\n%+", ""))
      removed = removed + select(2, ("\n" .. diff):gsub("\n%-", ""))
      vim.list_extend(body, fenced(diff, "diff"))
    end
  end
  if type(input.content) == "string" then
    added = count(input.content)
    body = fenced(input.content, vim.filetype.match({ filename = input.file_path or input.path }))
  end
  return #body > 0 and body or nil, ("  +%d −%d"):format(added, removed)
end

-- The one line that stands for a call, what belongs in its fold before the output, and whether it changed a file.
local function describe(name, input)
  local path = input.file_path or input.path
  local body, counts = nil, nil
  if path then
    body, counts = changes(input)
  end
  local title
  local changed = body ~= nil
  if body then
    title = "Changed " .. path .. counts
  elseif input.command then
    local first = split(input.command)[1]:gsub("^cd %S+%s*[;&]+%s*(%S)", "%1")
    title = input.description and vim.trim(input.description) or ""
    if title == "" then
      title = first:find("`") and first or "`" .. first .. "`"
    end
    if input.description or vim.trim(input.command) ~= first or #first > 100 then
      body = fenced(shorten(input.command), "sh")
    end
  else
    title = name .. " " .. (path or input.pattern or input.description or input.query or input.url or "")
  end
  title = shorten(vim.trim(title:gsub("%s*\n%s*", " ")))
  if vim.fn.strchars(title) > 100 then
    title = vim.fn.strcharpart(title, 0, 99) .. "…" .. (title:sub(1, 1) == "`" and "`" or "")
  end
  return title, body or {}, changed
end

local function say(buf, text)
  local lines = split(text)
  if #lines == 1 and lines[1] == "" then
    return
  end
  logs[buf].looking = nil
  table.insert(lines, 1, "")
  table.insert(lines, "")
  local row = api.nvim_buf_line_count(buf)
  insert(buf, row, lines, "0")
  logs[buf].said = api.nvim_buf_set_extmark(buf, ns, row + 1, 0, {})
end

-- It is done, so if the last thing was something it said, that is its report.
local function finish(buf)
  local said = logs[buf].said
  if said then
    logs[buf].said = nil
    insert(buf, api.nvim_buf_get_extmark_by_id(buf, ns, said, {})[1], { "## Report", "" }, "0")
  end
end

-- One more command under the line that stands for looking around, which names the files.
local function look(buf, files)
  local log = logs[buf]
  if not log.looking then
    local row = api.nvim_buf_line_count(buf)
    insert(buf, row, { "▸ Looked around" }, ">1")
    log.looking = { mark = api.nvim_buf_set_extmark(buf, ns, row, 0, {}), commands = 0, files = {} }
  end
  local looking = log.looking
  looking.commands = looking.commands + 1
  for _, path in ipairs(files) do
    local file = vim.fs.basename(path)
    if not vim.list_contains(looking.files, file) then
      table.insert(looking.files, file)
    end
  end
  local names = table.concat(vim.list_slice(looking.files, 1, 4), ", ") .. (#looking.files > 4 and ", …" or "")
  local row = api.nvim_buf_get_extmark_by_id(buf, ns, looking.mark, {})[1]
  local line = ("▸ Looked around%s  (%d command%s)"):format(
    names ~= "" and ": " .. names or "",
    looking.commands,
    looking.commands == 1 and "" or "s"
  )
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_text(buf, row, 0, row, -1, { line })
  vim.bo[buf].modifiable = false
  paint(buf, row, "looked")
end

local function call(buf, id, name, input)
  input = type(input) == "table" and input or {}
  local title, body, changed = describe(name, input)
  local files, language = command.looks(name, input)
  local level = files and 2 or 1
  local kind = files and "looked" or changed and "changed" or "ran"
  logs[buf].said = nil
  if files then
    look(buf, files)
  else
    logs[buf].looking = nil
  end
  local row = api.nvim_buf_line_count(buf)
  insert(buf, row, { ("  "):rep(level - 1) .. "▸ " .. title }, ">" .. level)
  paint(buf, row, kind)
  insert(buf, row + 1, body, tostring(level))
  logs[buf].calls[id] = {
    mark = api.nvim_buf_set_extmark(buf, ns, row, 0, {}),
    level = tostring(level),
    kind = kind,
    language = language,
    numbered = name == "Read",
    checks = command.checks(input),
  }
end

local function answer(buf, id, content, failed)
  local log = logs[buf]
  local asked = log.calls[id]
  if not asked then
    return
  end
  log.calls[id] = nil
  if type(content) == "table" then
    content = vim.iter(content):fold("", function(all, part)
      return all .. (part.text or ("[" .. (part.type or "?") .. "]")) .. "\n"
    end)
  end
  content = shorten(content or "")
  if asked.numbered then -- the file's own text, without the line numbers it was read with
    content = ("\n" .. content):gsub("\n *%d+[\t→]", "\n")
  end
  local first = api.nvim_buf_get_extmark_by_id(buf, ns, asked.mark, {})[1]
  local last = first + 1
  while log.folds[last + 1] == asked.level do
    last = last + 1
  end
  local lines = vim.trim(content) ~= "" and fenced(content, not failed and asked.language or nil) or { "(no output)" }
  insert(buf, last, lines, asked.level)
  local passed = asked.checks and not content:find("running in background", 1, true)
  local outcome = failed and { "✗ failed", "DiagnosticError" } or passed and { "✓ passed", "DiagnosticOk" }
  if outcome then
    api.nvim_buf_set_extmark(buf, ns, first, 0, { id = asked.mark, virt_text = { outcome } })
  end
  if failed then
    paint(buf, first, asked.kind, true)
  end
end

-- Claude and pi write the same three things in different shapes. What a subagent does stays inside the call that
-- started it, and thinking is left out.
local function add(buf, event)
  if event.type == "result" or event.type == "agent_end" then
    return finish(buf)
  end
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
  local session = log.sessions[log.at]
  local file = session and io.open(session.path, "r")
  if file then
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
  local after = log.sessions[log.at + 1]
  if after then -- so this one is over: it was told something, and went on in the next
    log.at, log.offset, log.rest, log.calls = log.at + 1, 0, "", {}
    say(buf, "> **You:** " .. vim.trim(after.said or ""):gsub("\n", "\n> "))
    read(buf)
  end
end

function M.set_sessions(buf, sessions)
  if logs[buf] then
    logs[buf].sessions = sessions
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
  wo.spell = false -- nothing here is yours to correct
  -- Themes colour a code block like a string. Here most of the text is in one, so only what has a language gets colour.
  wo.winhighlight = "@markup.raw.block.markdown:Normal"
end

function M.create(title)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "# " .. title })
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].modifiable = false
  logs[buf] = { sessions = {}, at = 1, offset = 0, rest = "", calls = {}, folds = { "0" } }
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
