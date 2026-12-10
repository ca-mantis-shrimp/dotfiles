vim.pack.add({
  "https://github.com/folke/sidekick.nvim", -- a nice, minimal ui/terminal wrapper
})

-- Copilot runs as an LSP (options.lua); its ghost text is native inline completion.
-- In insert mode <Tab> goes through blink (blink.lua).
vim.lsp.inline_completion.enable()

require("sidekick").setup({
  cli = {
    -- How the agents show up. layout: "float", "left", "right", "top" or "bottom".
    -- float takes any nvim_open_win option (border, row, col); sizes below 1 are fractions of the screen.
    win = {
      layout = "float",
      float = { width = 0.9, height = 0.9 },
    },
    tools = {
      claude_admin = {
        cmd = { "claude", "--dangerously-skip-permissions" },
      },
      -- The facilitator lives in a Rex pane, not here: chat agents run in Rex, and nv opens nvims of its own to show
      -- things (assistant =rex-core, 2026-12-10).
      -- The focus agent: ~/.pomodoro/hooks/start opens it in the focused action's repo. Attach only, never create:
      -- a bare "focus" session would make the hook think the agent is already up.
      focus = {
        cmd = { "shpool", "attach", "-f", "focus" },
      },
    },
  },
})
vim.keymap.set({ "n", "x" }, "<tab>", function()
  return require("sidekick").nes_jump_or_apply() or "<tab>"
end, { expr = true, desc = "Goto/Apply Next Edit Suggestion" })
vim.keymap.set("n", "<leader>as", function()
  require("sidekick.cli").select()
end, { desc = "Select CLI" })
vim.keymap.set("n", "<leader>ad", function()
  require("sidekick.cli").close()
end, { desc = "Detach CLI Session" })
vim.keymap.set({ "x", "n" }, "<leader>at", function()
  require("sidekick.cli").send({ msg = "{this}" })
end, { desc = "Send This" })
vim.keymap.set({ "x", "n" }, "<leader>af", function()
  require("sidekick.cli").send({ msg = "{file}" })
end, { desc = "Send File" })
vim.keymap.set({ "x", "n" }, "<leader>av", function()
  require("sidekick.cli").send({ msg = "{selection}" })
end, { desc = "Send Visual Selection" })
vim.keymap.set({ "n", "x" }, "<leader>ap", function()
  require("sidekick.cli").prompt()
end, { desc = "Sidekick Prompt" })
vim.keymap.set("n", "<leader>ac", function()
  require("sidekick.cli").toggle({ name = "claude", focus = true })
end, { desc = "Sidekick Toggle Claude" })
vim.keymap.set("n", "<leader>aa", function()
  require("sidekick.cli").toggle({ name = "facilitator", focus = true })
end, { desc = "Facilitator (persistent, shpool)" })
vim.keymap.set("n", "<leader>pa", function()
  local sessions = vim.system({ "shpool", "list" }):wait().stdout or ""
  if not sessions:match("\nfocus%s") then
    return vim.notify("No focus session: start a pomodoro on an action", vim.log.levels.WARN)
  end
  require("sidekick.cli").toggle({ name = "focus", focus = true })
end, { desc = "Focus agent ([p]omodoro [a]gent, shpool)" })
