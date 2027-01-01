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

---@param place? "right" a split beside the window, instead of the float
function M.open(place)
  local from, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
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
      local win
      if place == "right" then
        win = vim.api.nvim_open_win(target, true, { split = "right", win = from })
      else
        win = open_float(target)
      end
      vim.wo[win].foldenable = false
      vim.api.nvim_win_set_cursor(win, { math.min(spots[1].lnum, vim.api.nvim_buf_line_count(target)), 0 })

      -- Back in a terminal you were typing in, typing goes on.
      if typing then
        vim.api.nvim_create_autocmd("WinClosed", {
          pattern = tostring(win),
          once = true,
          callback = vim.schedule_wrap(function()
            if vim.api.nvim_get_current_win() == from then
              vim.cmd.startinsert()
            end
          end),
        })
      end
    end)
  end)
end

return M
