-- snacks plugin collecton
vim.pack.add({ "https://github.com/folke/snacks.nvim" })

require("snacks").setup({
  bigfile = { enabled = true },
  dashboard = {
    sections = {
      { section = "header" },
      { icon = "⌨️", title = "Keymaps", section = "keys" },
      { icon = "", title = "Recent Files", section = "recent_files" },
      { icon = "📁", title = "Projects", section = "projects" },
    },
  },
  explorer = { enabled = true },
  -- Rex speaks the kitty graphics protocol (it answered the query, 2026-12-12) but
  -- Snacks detects terminals only by name, and Rex isn't one it knows. Drop force
  -- once Snacks recognizes Rex: https://github.com/folke/snacks.nvim/issues/3008
  image = { enabled = true, force = true },
  indent = { enabled = true },
  input = { enabled = true },
  picker = {
    enabled = true,
    sources = {
      projects = {
        confirm = function(picker, item)
          picker:close()
          if item and item.file then
            require("config.workspace").project_open(item.file)
          end
        end,
      },
    },
  },
  notifier = { enabled = true },
  quickfile = { enabled = true },
  scope = { enabled = true },
  scroll = { enabled = true },
  statuscolumn = { enabled = true },
  words = { enabled = true },
  zen = {},
})

-- In neorex, questions and the pickers Rex has a version of open in Rex's own palette (Rex's half is one line in
-- ~/.config/rex/init.lua). Rex can't preview or search as you type: grep asks for the whole query first.
vim.g.neorex_config = { ui = { select = "rex", input = "rex" } }

---@param name string Snacks' picker
---@param rex_name? string neorex's, when it's named differently
local function pick(name, rex_name)
  return function()
    if vim.g.neorex then
      return require("neorex.pick")[rex_name or name]()
    end
    Snacks.picker[name]()
  end
end

vim.keymap.set("n", "<leader><space>", pick("smart", "files"), { desc = "Smart Find Files" })
vim.keymap.set("n", "<leader>,", pick("buffers"), { desc = "Search Buffers" })
vim.keymap.set("n", "<leader>/", pick("grep"), { desc = "Grep Files" })
vim.keymap.set("n", "<leader>:", pick("command_history"), { desc = "Search Command History" })
vim.keymap.set("n", "<leader>N", function()
  Snacks.picker.notifications()
end, { desc = "Search Notifications" })
vim.keymap.set("n", "<leader>e", function()
  Snacks.explorer()
end, { desc = "Open File Explorer" })
vim.keymap.set("n", '<leader>"', pick("registers"), { desc = "Search Registers" })
vim.keymap.set("n", "<leader>sh", function()
  Snacks.picker.help()
end, { desc = "Search Help Docs" })
vim.keymap.set("n", "<leader>sm", pick("marks"), { desc = "Search Marks" })
vim.keymap.set("n", "<leader>sM", function()
  Snacks.picker.man()
end, { desc = "Search Man Pages" })
vim.keymap.set("n", "<leader>sk", function()
  Snacks.picker.keymaps()
end, { desc = "Search Keymaps" })
vim.keymap.set("n", "<leader>sp", function()
  require("config.workspace").pick_project()
end, { desc = "Open Project Workspace" })
vim.keymap.set("n", "<leader>sc", pick("commands"), { desc = "Search Commands" })
vim.keymap.set("n", "<leader>si", function()
  Snacks.picker.icons()
end, { desc = "Search Icons" })
vim.keymap.set("n", "<leader>sj", pick("jumps"), { desc = "Search Jumps" })
vim.keymap.set("n", "<leader>sd", pick("diagnostics"), { desc = "Search Diagnostics" })
vim.keymap.set("n", "<c-/>", function()
  Snacks.terminal()
end, { desc = "Open Horizontal Terminal Window" })
vim.keymap.set("n", "<leader>uz", function()
  Snacks.zen()
end, { desc = "Zen Mode" })
