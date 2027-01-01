-- Open the file or ClearHead =alias this window named last, in a float: :q comes back. The others it named go in the
-- quickfix list, newest first. In neorex the float is a Rex floating pane on this same nvim, so the file keeps its
-- buffer, undo and language server. Rex's open_path does this for every other pane and passes neorex the key.
local M = {}

local function open_float(buf)
  return vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = 0,
    col = 1,
    width = math.max(1, vim.o.columns - 4),
    height = math.max(1, vim.o.lines - 4),
    border = "rounded",
  })
end

---Where the window's relative paths start: a terminal's program knows, and nvim's own directory can differ.
local function directory(buf)
  local pid = vim.b[buf].terminal_job_pid
  return pid and vim.uv.fs_readlink(("/proc/%d/cwd"):format(pid)) or vim.fn.getcwd()
end

---Show a buffer in the float or beside `from`. When it closes and you were typing in a terminal there, typing goes on.
---@param opener { from: integer, typing: boolean }
local function show(buf, place, opener)
  local win
  if place == "right" then
    -- Not nvim_open_win: every neorex window is external, which it refuses to split. neorex follows :vsplit.
    vim.api.nvim_set_current_win(opener.from)
    vim.cmd("belowright vsplit")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
  else
    win = open_float(buf)
    vim.w[win].named_opener = opener
  end
  vim.wo[win].foldenable = false
  if opener.typing then
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win),
      once = true,
      callback = vim.schedule_wrap(function()
        if vim.api.nvim_get_current_win() == opener.from then
          vim.cmd.startinsert()
        end
      end),
    })
  end
  return win
end

---A float can't be split, so its file moves from the float to a split beside the window it was opened from.
local function move_beside(float, opener)
  local buf, view = vim.api.nvim_win_get_buf(float), vim.fn.winsaveview()
  vim.api.nvim_win_close(float, false)
  show(buf, "right", opener)
  vim.fn.winrestview(view)
end

---@param place? "right" a split beside the window, instead of the float
function M.open(place)
  local from, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local opener = vim.w[from].named_opener
  if opener and not vim.api.nvim_win_is_valid(opener.from) then
    opener = nil
  end
  if place == "right" and opener then
    return move_beside(from, opener)
  end
  local typing = vim.api.nvim_get_mode().mode == "t"
  local first, last = vim.fn.line("w0"), vim.fn.line("w$")
  if vim.bo[buf].buftype == "terminal" then
    last = vim.api.nvim_buf_line_count(buf)
    first = math.max(1, last - 199)
  end
  local text, cwd = vim.api.nvim_buf_get_lines(buf, first - 1, last, false), directory(buf)

  local script = vim.fs.normalize("~/.local/bin/rex-open-path")
  vim.system({ script, "--list" }, { stdin = text, cwd = cwd, text = true }, function(out)
    vim.schedule(function()
      local spots = {}
      for file, line, name in out.stdout:gmatch("([^\n:]+):(%d+):([^\n]*)") do
        file = vim.startswith(file, "/") and file or vim.fs.joinpath(cwd, file)
        table.insert(spots, { filename = vim.fs.normalize(file), lnum = tonumber(line), text = name })
      end
      if #spots == 0 then
        return vim.notify("No file or =alias named in this window", vim.log.levels.WARN)
      end
      vim.fn.setqflist({}, " ", { title = "Named in this window", items = spots })

      local target = vim.fn.bufadd(spots[1].filename)
      vim.bo[target].buflisted = true
      local win = show(target, place, { from = from, typing = typing })
      vim.api.nvim_win_set_cursor(win, { math.min(spots[1].lnum, vim.api.nvim_buf_line_count(target)), 0 })
    end)
  end)
end

return M
