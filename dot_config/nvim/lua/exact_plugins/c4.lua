-- c4.nvim: walk ClearHead's C4 model with :C4 (~/Products/c4.nvim, a local plugin like clearhead.nvim).
vim.opt.rtp:prepend(vim.fn.expand("~/Products/c4.nvim"))
vim.cmd.runtime("plugin/c4.lua")
require("c4").setup({
  workspace = { repo = "~/Products/platform" },
  -- a repo is checked out in ~/Products, or only as a platform submodule (clearhead-core)
  roots = { "~/Products", "~/Products/platform" },
})
