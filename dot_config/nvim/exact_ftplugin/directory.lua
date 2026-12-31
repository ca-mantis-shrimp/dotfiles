-- Create, rename and delete from a directory listing. Core's dir.lua only browses (:help dir); drop each key here
-- once core has its own.
local buf = vim.api.nvim_get_current_buf()
local dir = vim.api.nvim_buf_get_name(buf)

local function map(key, action, desc)
  vim.keymap.set("n", key, action, { buffer = buf, nowait = true, desc = desc })
end

local function fail(message)
  vim.notify(message, vim.log.levels.ERROR)
end

local function reload()
  if vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_buf_call(buf, vim.cmd.edit)
  end
end

---@param name string relative to the listing, or absolute
local function resolve(name)
  return vim.fs.normalize(vim.fs.abspath(name, { cwd = dir }))
end

---@param act fun(name: string, path: string) gets the entry under the cursor
local function on_entry(act)
  return function()
    local name = vim.api.nvim_get_current_line():gsub("/$", "")
    if name ~= "" then
      act(name, vim.fs.joinpath(dir, name))
    end
  end
end

local function create()
  vim.ui.input({ prompt = "Create (end with / for a directory): " }, function(name)
    if not name or name == "" then
      return
    end
    local path = resolve(name)
    if name:sub(-1) ~= "/" then
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      return vim.cmd.edit(vim.fn.fnameescape(path)) -- the file exists once you write it
    end
    vim.fn.mkdir(path, "p")
    reload()
  end)
end

local function rename(name, from)
  vim.ui.input({ prompt = "Rename or move to: ", default = name }, function(answer)
    if not answer or answer == "" or answer == name then
      return
    end
    local to = resolve(answer)
    if vim.uv.fs_lstat(to) then
      return fail(to .. " already exists")
    end
    -- Core's rename carries open buffers along, but follows a symlink and would move its target instead.
    local stat = vim.uv.fs_lstat(from)
    if stat and stat.type == "link" then
      local ok, err = vim.uv.fs_rename(from, to)
      if not ok then
        fail(err)
      end
    else
      vim.lsp.util.rename(from, to)
    end
    reload()
  end)
end

local function delete(name, path)
  if vim.fn.confirm("Move " .. name .. " to the trash?", "&Yes\n&No", 2) ~= 1 then
    return
  end
  if vim.fn.executable("gio") == 0 then
    return fail("No gio here to reach the trash; nothing was deleted")
  end
  local result = vim.system({ "gio", "trash", "--", path }, { text = true }):wait()
  if result.code ~= 0 then
    fail(result.stderr)
  end
  reload()
end

map("c", create, "Create a file or directory")
map("r", on_entry(rename), "Rename or move the entry")
map("D", on_entry(delete), "Move the entry to the trash")
