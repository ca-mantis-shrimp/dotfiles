vim.pack.add({
  "https://github.com/projekt0n/github-nvim-theme",
  "https://github.com/folke/tokyonight.nvim",
})

-- Inside neorex, draw with Rex's own palette so the theme picked in Rex is the only one to change.
-- Plain nvim falls back to Tokyo Night, which Rex Rune also ships.
vim.cmd.colorscheme(vim.g.neorex and "neorex" or "tokyonight-night")
