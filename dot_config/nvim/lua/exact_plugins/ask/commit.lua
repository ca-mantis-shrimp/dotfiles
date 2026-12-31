-- An agent's commit, to read before you keep it. Like a trail, it opens in a tab of its own, and closing it puts you back
-- where you were.
local api = vim.api
local M = {}
local open -- { tab, from }

function M.is_here()
  return open ~= nil and api.nvim_get_current_tabpage() == open.tab
end

function M.close()
  if not open then
    return
  end
  local tab, from = open.tab, open.from
  open = nil
  if api.nvim_tabpage_is_valid(tab) and #api.nvim_list_tabpages() > 1 then
    vim.cmd.tabclose(api.nvim_tabpage_get_number(tab))
  end
  if api.nvim_win_is_valid(from) then
    api.nvim_set_current_win(from)
  end
end

function M.open(root, commit)
  M.close()
  local shown = vim
    .system({
      "git",
      "show",
      "--no-color",
      "--no-ext-diff",
      "--stat",
      "--patch",
      "--format=%B",
      commit,
    }, { cwd = root, text = true })
    :wait()
  if shown.code ~= 0 then
    vim.notify("The commit can't be read: " .. vim.trim(shown.stderr), vim.log.levels.WARN)
    return false
  end
  local from = api.nvim_get_current_win()
  vim.cmd.tabnew()
  local buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(vim.trim(shown.stdout), "\n", { plain = true }))
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "git"
  api.nvim_buf_set_name(buf, "assign://" .. commit:sub(1, 8))
  vim.wo.winbar = " <leader>F keep it   <leader>x turn it down   <leader>f decide later"
  open = { tab = api.nvim_get_current_tabpage(), from = from }
  return true
end

return M
