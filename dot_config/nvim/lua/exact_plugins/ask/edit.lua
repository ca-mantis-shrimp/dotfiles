-- Put a model's edits into a buffer, or take them out again. All of them or none: a piece whose text is no longer
-- there, or is there twice, means you changed it meanwhile, and your version wins.
local api = vim.api
local ns = api.nvim_create_namespace("ask-edit")
local M = {}

api.nvim_set_hl(0, "AskEdit", { default = true, link = "DiffAdd" })

local function position(text, offset)
  local before = text:sub(1, offset)
  local _, row = before:gsub("\n", "")
  return row, #before:match("[^\n]*$")
end

-- One undo step of its own, so u takes back exactly this.
local function as_one_change(buf, change)
  api.nvim_buf_call(buf, function()
    vim.cmd("let &l:undolevels = &l:undolevels")
    change()
    vim.cmd("let &l:undolevels = &l:undolevels")
  end)
end

local function replace(buf, row, col, end_row, end_col, text)
  local lines = vim.split(text, "\n", { plain = true })
  api.nvim_buf_set_text(buf, row, col, end_row, end_col, lines)
  local last = #lines == 1 and col + #lines[1] or #lines[#lines]
  return row + #lines - 1, last
end

local function mark(buf, id, row, col, end_row, end_col, highlight)
  return api.nvim_buf_set_extmark(buf, ns, row, col, {
    id = id,
    end_row = end_row,
    end_col = end_col,
    hl_group = highlight,
  })
end

-- Where a change is now, and whether it still reads as it was made.
local function find(buf, change)
  local at = api.nvim_buf_get_extmark_by_id(buf, ns, change.mark, { details = true })
  if not at[1] then
    return nil
  end
  local row, col = at[1], at[2]
  local end_row, end_col = at[3].end_row or row, at[3].end_col or col -- a deletion leaves an empty mark
  local ok, lines = pcall(api.nvim_buf_get_text, buf, row, col, end_row, end_col, {})
  return { row, col, end_row, end_col }, ok and table.concat(lines, "\n") == change.new
end

-- Run a change, and save it if the file had no unsaved work, so tests and other tools see it. Autocommands are
-- skipped: formatting on save would rewrite the change and make it impossible to take back. Your next save formats.
-- Actions wait for that save, because it is what gives new ones their ids.
local function saving(buf, change)
  local save = not vim.bo[buf].modified and not vim.bo[buf].readonly and vim.bo[buf].filetype ~= "actions"
  as_one_change(buf, change)
  if save then
    api.nvim_buf_call(buf, function()
      vim.cmd("silent! noautocmd write")
    end)
  end
end

function M.apply(buf, edits)
  if not vim.bo[buf].modifiable then
    return nil, "this buffer can't be changed"
  end
  if not vim.bo[buf].modified then
    vim.cmd("silent! checktime " .. buf) -- pick up a change on disk first, or :write would stop to ask
  end
  local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  local pieces = {}
  for _, edit in ipairs(edits) do
    local first, last = text:find(edit.old, 1, true)
    if edit.old == "" or not first or text:find(edit.old, first + 1, true) then
      return nil, "the text it wanted to change is not there any more, or is there twice. Nothing was changed"
    end
    table.insert(pieces, { first = first, last = last, edit = edit })
  end
  table.sort(pieces, function(a, b)
    return a.first < b.first
  end)
  for i = 2, #pieces do
    if pieces[i].first <= pieces[i - 1].last then
      return nil, "its changes overlap each other. Nothing was changed"
    end
  end

  local changes = {}
  saving(buf, function()
    for i = #pieces, 1, -1 do -- from the end, so earlier positions stay right
      local piece = pieces[i]
      local row, col = position(text, piece.first - 1)
      local end_row, end_col = position(text, piece.last)
      end_row, end_col = replace(buf, row, col, end_row, end_col, piece.edit.new)
      changes[i] = vim.tbl_extend("error", { mark = mark(buf, nil, row, col, end_row, end_col, "AskEdit") }, piece.edit)
    end
  end)
  return changes
end

-- Your later work on the same lines is never thrown away: then it is yours to undo.
function M.revert(buf, changes)
  local places = {}
  for i, change in ipairs(changes) do
    local place, untouched = find(buf, change)
    if not untouched then
      return false
    end
    places[i] = place
  end
  saving(buf, function()
    for i = #changes, 1, -1 do
      local row, col, end_row, end_col = unpack(places[i])
      replace(buf, row, col, end_row, end_col, changes[i].old)
    end
  end)
  return true
end

-- The changes that still stand, as stops for a trail.
function M.stops(buf, changes, file)
  local lines, stops = api.nvim_buf_get_lines(buf, 0, -1, false), {}
  for _, change in ipairs(changes) do
    local place, untouched = find(buf, change)
    if untouched then
      local line = place[1] + 1
      while line < #lines and not lines[line]:find("%S") do
        line = line + 1
      end
      table.insert(stops, { file = file, line = line, expected = lines[line], caption = change.caption })
    end
  end
  return stops
end

function M.unhighlight(buf, changes)
  for _, change in ipairs(changes) do
    local place = find(buf, change)
    if place then
      mark(buf, change.mark, place[1], place[2], place[3], place[4])
    end
  end
end

function M.forget(buf, changes)
  for _, change in ipairs(changes) do
    api.nvim_buf_del_extmark(buf, ns, change.mark)
  end
end

return M
