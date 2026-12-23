-- A trail: places to visit in order, each with a caption. It opens in a tab of its own, so closing it puts you
-- back exactly where you were. ]l and [l walk it.
local api, fn = vim.api, vim.fn
local ns = api.nvim_create_namespace("ask-trail")
local group = api.nvim_create_augroup("ask-trail", { clear = true })
local M = {}
local open -- { tab, from, captions = { [path] = { { line, text } } } }

api.nvim_set_hl(0, "AskCaption", { default = true, link = "DiagnosticInfo" })

-- The file as you see it: your unsaved buffer if there is one, otherwise the disk.
local function lines_of(path)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and vim.uv.fs_realpath(api.nvim_buf_get_name(buf)) == path then
      return api.nvim_buf_get_lines(buf, 0, -1, false)
    end
  end
  return fn.filereadable(path) == 1 and fn.readfile(path) or {}
end

-- Where a stop is now. Text moves while you work, so find its line again by content, and never guess: a line that
-- is gone, or that could be one of several, has no place.
function M.locate(root, stop)
  local path = vim.uv.fs_realpath(vim.fs.joinpath(root, stop.file))
  if not path or not vim.startswith(path, root .. "/") then
    return nil
  end
  local want, found = vim.trim(stop.expected), {}
  local lines = lines_of(path)
  if want == "" then
    return nil
  end
  if vim.trim(lines[stop.line] or "") == want then
    return path, stop.line
  end
  for number, text in ipairs(lines) do
    if vim.trim(text) == want then
      table.insert(found, number)
    end
  end
  if #found == 1 then
    return path, found[1]
  end
end

local function wrap(text, width)
  local rows, row = {}, ""
  for word in text:gmatch("%S+") do
    if row ~= "" and fn.strdisplaywidth(row .. " " .. word) > width then
      table.insert(rows, row)
      row = word
    else
      row = row == "" and word or row .. " " .. word
    end
  end
  table.insert(rows, row)
  return rows
end

local function show_captions(buf)
  if not open then
    return
  end
  local width = api.nvim_win_get_width(0) - fn.getwininfo(api.nvim_get_current_win())[1].textoff
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local path = vim.uv.fs_realpath(api.nvim_buf_get_name(buf))
  for _, caption in ipairs(path and open.captions[path] or {}) do
    local rows = vim.tbl_map(function(row)
      return { { "  ▎ " .. row, "AskCaption" } }
    end, wrap(caption.text, math.max(20, math.min(90, width - 5))))
    if caption.line <= api.nvim_buf_line_count(buf) then
      api.nvim_buf_set_extmark(buf, ns, caption.line - 1, 0, { virt_lines = rows })
    end
  end
end

local function clear()
  open = nil
  api.nvim_clear_autocmds({ group = group })
  for _, buf in ipairs(api.nvim_list_bufs()) do
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  end
end

function M.is_here()
  return open ~= nil and api.nvim_get_current_tabpage() == open.tab
end

function M.close()
  if not open then
    return
  end
  local tab, from = open.tab, open.from
  if #api.nvim_list_tabpages() == 1 then
    return clear()
  end
  vim.cmd.tabclose(api.nvim_tabpage_get_number(tab))
  clear()
  if api.nvim_win_is_valid(from) then
    api.nvim_set_current_win(from)
  end
end

-- origin is the place the question was asked from: { bufnr, lnum }. It is the first entry, and the trail starts after it.
function M.open(root, question, origin, stops)
  M.close()
  local items, captions, start = {}, {}, nil
  if origin then
    table.insert(items, { bufnr = origin.bufnr, lnum = origin.lnum, text = "You asked: " .. question })
  end
  for i, stop in ipairs(stops) do
    local text = ("%d/%d  %s"):format(i, #stops, stop.caption)
    local path, line = M.locate(root, stop)
    if path then
      table.insert(items, { filename = path, lnum = line, text = text })
      captions[path] = captions[path] or {}
      table.insert(captions[path], { line = line, text = text })
      start = start or #items
    else
      table.insert(items, { text = ("%s  (%s:%d has changed since)"):format(text, stop.file, stop.line), valid = 0 })
    end
  end
  if not start then
    local texts = vim.tbl_map(function(stop)
      return stop.file .. ":" .. stop.line .. "  " .. stop.caption
    end, stops)
    vim.notify("Every place in this answer has changed since:\n" .. table.concat(texts, "\n"), vim.log.levels.WARN)
    return false
  end

  local from = api.nvim_get_current_win()
  vim.cmd("tab split")
  open = { tab = api.nvim_get_current_tabpage(), from = from, captions = captions }
  api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(event)
      if M.is_here() then
        show_captions(event.buf)
      end
    end,
  })
  -- ]l can land inside a closed fold, which would hide the line and its caption.
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function()
      if M.is_here() then
        vim.cmd("normal! zv")
      end
    end,
  })
  api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      if open and not api.nvim_tabpage_is_valid(open.tab) then
        clear()
      end
    end,
  })
  fn.setloclist(0, {}, " ", { title = "Ask: " .. question, items = items })
  vim.cmd("silent ll " .. start)
  vim.cmd("normal! zvzz")
  show_captions(api.nvim_get_current_buf())
  return true
end

return M
