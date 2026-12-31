-- Hand the action under the cursor to an agent. The work happens in ~/.local/bin/assign, outside Neovim, so it goes on
-- when Neovim quits; opening the action's file again picks its mark up.
local M = { command = { "assign" } }

function M.run(args, cwd, done)
  local command = vim.list_extend(vim.list_slice(M.command), args)
  local started, problem = pcall(vim.system, command, { cwd = cwd, text = true }, vim.schedule_wrap(done))
  if not started then
    done({ code = 1, stdout = "", stderr = problem })
  end
end

-- The line of an action, found by its id, because lines move and the file is rewritten when a state changes.
function M.row(buf, action)
  local id = action:match("[%x-]+$")
  for number, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find("#" .. id, 1, true) then
      return number - 1
    end
  end
end

function M.name(buf, row)
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  return vim.trim((line:gsub("^[%s>]*%[.%]%s*", ""):gsub("%s+[=$!+*@%^#%%<].*$", "")))
end

-- One repository per assignment. A project that holds others asks which.
function M.choose_repo(root, choose)
  local listed = vim
    .system({ "git", "config", "--file", ".gitmodules", "--get-regexp", "path$" }, { cwd = root, text = true })
    :wait()
  local repos = {}
  for path in (listed.stdout or ""):gmatch("%S+ ([^\n]+)") do
    table.insert(repos, path)
  end
  if #repos == 0 then
    return choose(root)
  end
  vim.ui.select(repos, { prompt = "Assign: which repository?" }, function(path)
    if path then
      choose(vim.fs.joinpath(root, path))
    end
  end)
end

-- Files the commit changes that you have open with unsaved work: accepting would change them on disk underneath you.
function M.unsaved(repo, commit)
  local changed = vim
    .system({ "git", "show", "--name-only", "--no-renames", "--format=", "-z", commit }, { cwd = repo })
    :wait()
  local paths, unsaved = {}, {}
  for path in (changed.stdout or ""):gmatch("%Z+") do
    paths[vim.fs.joinpath(vim.uv.fs_realpath(repo) or repo, path)] = path
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    local path = vim.bo[buf].modified and paths[vim.uv.fs_realpath(name) or name]
    if path then
      table.insert(unsaved, path)
    end
  end
  return unsaved
end

-- Watch it work, in a tab of its own. Closing the tab doesn't stop it.
function M.watch(id)
  vim.cmd.tabnew()
  vim.fn.jobstart(vim.list_extend(vim.list_slice(M.command), { "watch", id }), { term = true })
end

return M
