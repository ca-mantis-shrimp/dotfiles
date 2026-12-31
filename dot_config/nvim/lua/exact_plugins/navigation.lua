vim.pack.add({
  "https://github.com/folke/flash.nvim",
  "https://github.com/mrjones2014/smart-splits.nvim",
})

require("flash").setup()
vim.keymap.set({ "n", "x", "o" }, "<leader>j", function()
  require("flash").jump()
end, { desc = "Flash Jump" })
vim.keymap.set({ "n", "x", "o" }, "<leader>J", function()
  require("flash").treesitter()
end, { desc = "Flash Treesitter" })
vim.keymap.set("o", "r", function()
  require("flash").remote()
end, { desc = "Flash Remote" })
vim.keymap.set({ "o", "x" }, "R", function()
  require("flash").treesitter_search()
end, { desc = "Flash Treesitter Search" })
vim.keymap.set("c", "<c-s>", function()
  require("flash").toggle()
end, { desc = "Flash Toggle" })

-- Files are browsed with core's dir.lua (:help dir); ftplugin/directory.lua adds create, rename and delete.
vim.keymap.set("n", "-", "<Plug>(nvim-dir-up)", { desc = "Open the parent directory" })
vim.keymap.set("n", "<leader>e", "<cmd>edit .<cr>", { desc = "Browse the working directory" })

require("smart-splits").setup({ mux = { backend = require("config.rex").backend, warn_if_unusable = false } })
-- Alt moves between splits and, at nvim's edge, on to the next Rex pane (config.rex); Alt+Shift resizes them. Alt is
-- unused by Vim's defaults, so the same keys work in terminal mode too (Nvim's own suggestion: :help terminal-config).
local ss = require("smart-splits")
for key, dir in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  vim.keymap.set({ "n", "t" }, "<A-" .. key .. ">", ss["move_cursor_" .. dir], { desc = "Move to the split " .. dir })
  vim.keymap.set("n", "<A-" .. key:upper() .. ">", ss["resize_" .. dir], { desc = "Resize the split " .. dir })
  vim.keymap.set("n", "<leader><leader>" .. key, ss["swap_buf_" .. dir], { desc = "Swap the buffer " .. dir })
end
