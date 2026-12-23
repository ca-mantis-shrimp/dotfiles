-- Rex's configuration (https://www.superlogical.com/rex/docs/customize/config.md).

-- Resume each project's nvim with its session after Rex restarts; nvim's config.workspace reports the command.
-- -S runs the file as a script, so only session files in nvim's own state directory are trusted.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

-- Read the file or =alias this pane just named, in nvim over the pane; :q comes back. Works over full-screen programs too.
rex.action{
  name = "open_path",
  title = "Open the File or Action Named Here",
  run = function(ctx)
    local proc = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id }) or {}
    local at = proc.foreground or proc.child or {}
    local _, err = rex.session.new_layer{
      bounds = { 0.02, 0.02, 0.96, 0.96 },
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { os.getenv("HOME") .. "/.local/bin/rex-open-path", ctx.block_id }, cwd = at.cwd },
      },
    }
    if err then error(err, 0) end
  end,
}
rex.bind("ctrl+alt+o", "open_path")
