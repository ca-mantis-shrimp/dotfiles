-- Hand the action under the cursor, or the charter you are in, to an agent, with everything open under it. The work happens in ~/.local/bin/assign, outside Neovim, so it goes on
-- when Neovim quits; opening the action's file again picks its mark up.
local M = { command = { "assign" } }

function M.run(args, cwd, done)
  local command = vim.list_extend(vim.list_slice(M.command), args)
  local started, problem = pcall(vim.system, command, { cwd = cwd, text = true }, vim.schedule_wrap(done))
  if not started then
    done({ code = 1, stdout = "", stderr = problem })
  end
end

-- The step of a sequential action to take now, as `assign next` gives it, or nil and why it can't be told. You wait for
-- it, a tenth of a second, so that what it asks you next comes while you are still there.
function M.next(root, action)
  local command = vim.list_extend(vim.list_slice(M.command), { "next", action })
  local started, job = pcall(vim.system, command, { cwd = root, text = true })
  local result = started and job:wait() or { code = 1, stderr = job }
  local ok, next = pcall(vim.json.decode, result.stdout or "")
  if result.code ~= 0 or not ok then
    return nil, vim.trim(result.stderr)
  end
  return next
end

-- A charter's document names its id at the top, between two lines of dashes.
local function charter_id(lines)
  for number, line in ipairs(lines) do
    if number > 1 and line == "---" or number == 1 and line ~= "---" then
      return nil
    end
    local id = line:match("^id:%s*['\"]?(%x+%-[%x-]+)")
    if id then
      return id
    end
  end
end

-- What you are pointing at: the action under the cursor, or the charter whose document this is.
function M.target(buf)
  if vim.bo[buf].filetype == "actions" then
    return require("clearhead.actions").id_under_cursor()
  end
  local id = vim.api.nvim_buf_get_name(buf):match("/%.clearhead/charters/.*%.md$")
    and charter_id(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  return id and "urn:uuid:" .. id
end

-- The line of an action, found by its id, because lines move and the file is rewritten when a state changes. For a
-- charter it is the title.
local function row_in(lines, target)
  local id = target:match("[%x-]+$")
  local charter = charter_id(lines) == id
  for number, line in ipairs(lines) do
    if charter and line:match("^# ") or line:find("#" .. id, 1, true) then
      return number - 1
    end
  end
  return charter and 0 or nil
end

function M.row(buf, target)
  return row_in(vim.api.nvim_buf_get_lines(buf, 0, -1, false), target)
end

local function name_in(line)
  if line:match("^# ") then
    return vim.trim(line:sub(3))
  end
  return vim.trim((line:gsub("^[%s>]*%[.%]%s*", ""):gsub("%s+[=$!+*@%^#%%<].*$", "")))
end

function M.name(buf, row)
  return name_in(vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or "")
end

-- Where an assigned action or charter is written down, in a workspace whose files may not be open.
function M.find(workspace, target)
  local command = { "grep", "-rlF", "--include=*.actions", "--include=*.md", target:match("[%x-]+$"), ".clearhead" }
  local started, job = pcall(vim.system, command, { cwd = workspace, text = true })
  for path in (started and job:wait().stdout or ""):gmatch("[^\n]+") do
    local file = vim.fs.joinpath(workspace, path)
    local lines = vim.fn.readfile(file)
    local row = row_in(lines, target)
    if row then
      return { file = file, row = row, name = name_in(lines[row + 1]) }
    end
  end
end

-- A project that holds other repositories asks which one, or the project with all of them, for work that crosses them.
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
  table.insert(repos, 1, ".")
  vim.ui.select(repos, {
    prompt = "Assign: which repository?",
    format_item = function(path)
      return path == "." and vim.fs.basename(root) .. ", with all it holds" or path
    end,
  }, function(path)
    if path then
      choose(path == "." and root or vim.fs.joinpath(root, path))
    end
  end)
end

-- Files the commits change that you have open with unsaved work: accepting would change them on disk underneath you.
function M.unsaved(commits)
  local paths, unsaved = {}, {}
  for _, one in ipairs(commits) do
    local changed = vim
      .system({ "git", "show", "--name-only", "--no-renames", "--format=", "-z", one.commit }, { cwd = one.repo })
      :wait()
    for path in (changed.stdout or ""):gmatch("%Z+") do
      paths[vim.fs.joinpath(vim.uv.fs_realpath(one.repo) or one.repo, path)] = path
    end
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

return M
