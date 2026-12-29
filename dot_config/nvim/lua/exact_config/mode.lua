-- The mode, shown where you are looking instead of in a statusline.
local M = {}

-- By the first letter of mode(). Each has a MiniStatuslineMode color, which every colorscheme here sets.
local names = {
  n = "Normal",
  i = "Insert",
  v = "Visual",
  V = "Visual",
  ["\22"] = "Visual",
  s = "Visual",
  S = "Visual",
  ["\19"] = "Visual",
  R = "Replace",
  c = "Command",
}

---@return string name
---@return string highlight
function M.current()
  local name = names[vim.api.nvim_get_mode().mode:sub(1, 1)] or "Other"
  return name, "MiniStatuslineMode" .. name
end

-- In neorex every pane would repeat a statusline, so there is none: the current line's number takes the mode's color, and
-- file names are Rex's pane labels. Plain nvim keeps its statusline.
-- No :redraw in here: neorex 0.3.2 dies when one comes during ModeChanged.
if vim.g.neorex then
  vim.o.laststatus = 0
  local function color_number()
    local _, highlight = M.current()
    vim.api.nvim_set_hl(0, "CursorLineNr", { link = highlight })
    vim.api.nvim_set_hl(0, "CursorLineSign", { link = highlight })
  end
  vim.api.nvim_create_autocmd({ "ModeChanged", "ColorScheme" }, {
    group = vim.api.nvim_create_augroup("mode-color", { clear = true }),
    callback = color_number,
  })
  color_number()
end

return M
