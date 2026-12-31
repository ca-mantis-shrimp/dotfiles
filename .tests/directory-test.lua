-- Changing files from a directory listing: nothing is overwritten, and open buffers follow a rename.
-- Run from the repo: nvim --clean --headless -l .tests/directory-test.lua
local fn = vim.fn
local here = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local plugin = here .. "/dot_config/nvim/exact_ftplugin/directory.lua"
vim.o.swapfile = false
vim.o.hidden = true
vim.cmd.runtime("plugin/dir.lua")
vim.api.nvim_create_autocmd("FileType", { pattern = "directory", callback = function() dofile(plugin) end })

local root, answer, choice, trashed, errors
vim.ui.input = function(_, cb) cb(answer) end
fn.confirm = function() return choice end
fn.executable = function() return 1 end
vim.notify = function(message) errors[#errors + 1] = message end
vim.system = function(cmd)
  trashed = cmd[#cmd]
  return { wait = function() return { code = 0 } end }
end

local function put(name, text) fn.writefile({ text }, root .. "/" .. name) end
local function read(name) return fn.readfile(root .. "/" .. name)[1] end
local function exists(name) return vim.uv.fs_lstat(root .. "/" .. name) ~= nil end
local function listing() return vim.api.nvim_buf_get_lines(0, 0, -1, true) end
local function press(key, entry)
  if entry then
    assert(fn.search("\\V\\^" .. entry .. "\\$", "cw") > 0, entry .. " is not listed: " .. vim.inspect(listing()))
  end
  vim.api.nvim_feedkeys(key, "xt", false)
end

local tests = {
  { "a name ending in / makes a directory and lists it", function()
    answer = "new/deep/"
    press("c")
    assert(fn.isdirectory(root .. "/new/deep") == 1)
    assert(vim.list_contains(listing(), "new/"))
  end },
  { "any other name opens the file there, parents made", function()
    answer = "sub/new file.txt"
    press("c")
    assert(vim.api.nvim_buf_get_name(0) == root .. "/sub/new file.txt")
    vim.cmd.write()
    assert(exists("sub/new file.txt"))
  end },
  { "a rename keeps an open buffer and its unsaved text", function()
    vim.cmd.edit(root .. "/a.txt")
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, true, { "unsaved" })
    vim.cmd.edit(root)
    answer = "sub/b.txt"
    press("r", "a.txt")
    assert(exists("sub/b.txt") and not exists("a.txt"))
    assert(vim.api.nvim_buf_get_name(buf) == root .. "/sub/b.txt")
    assert(vim.api.nvim_buf_get_lines(buf, 0, 1, true)[1] == "unsaved")
    assert(not vim.list_contains(listing(), "a.txt"))
  end },
  { "a rename never overwrites", function()
    put("taken.txt", "keep")
    answer = "taken.txt"
    press("r", "a.txt")
    assert(read("taken.txt") == "keep" and read("a.txt") == "a" and #errors == 1)
  end },
  { "renaming a symlink leaves its target alone", function()
    vim.uv.fs_symlink(root .. "/a.txt", root .. "/link")
    vim.cmd.edit()
    answer = "moved"
    press("r", "link")
    assert(exists("a.txt") and not exists("link"))
    assert(vim.uv.fs_readlink(root .. "/moved") == root .. "/a.txt")
  end },
  { "a directory can be renamed", function()
    fn.mkdir(root .. "/old")
    vim.cmd.edit()
    answer = "renamed"
    press("r", "old/")
    assert(exists("renamed") and not exists("old"))
  end },
  { "delete trashes the entry only on yes", function()
    choice = 2
    press("D", "a.txt")
    assert(trashed == nil)
    choice = 1
    press("D", "a.txt")
    assert(trashed == root .. "/a.txt")
  end },
}

local failed = false
for _, case in ipairs(tests) do
  root, trashed, errors = vim.uv.fs_realpath(fn.fnamemodify(fn.tempname(), ":h")) .. "/" .. fn.rand(), nil, {}
  fn.mkdir(root)
  put("a.txt", "a")
  vim.cmd.edit(root)
  local ok, err = xpcall(function()
    assert(vim.bo.filetype == "directory", "not a listing")
    case[2]()
  end, debug.traceback)
  io.stdout:write((ok and "ok    " or "FAIL  ") .. case[1] .. "\n" .. (ok and "" or err .. "\n"))
  failed = failed or not ok
  vim.cmd("silent! %bwipeout!")
  fn.delete(root, "rf")
end
os.exit(failed and 1 or 0)
