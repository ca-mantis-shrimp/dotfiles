-- Rex's configuration (https://www.superlogical.com/rex/docs/customize/config.md).

-- Resume each project's nvim with its session after Rex restarts; nvim's config.workspace reports the command.
-- -S runs the file as a script, so only session files in nvim's own state directory are trusted.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

-- Read the file or =alias this pane just named, in nvim; :q comes back. Works over full-screen programs too.
-- place: float (over the pane, the default), or right, left, above or below to keep the pane in view beside it.
local splits = {
  right = { "horizontal", "after" },
  left = { "horizontal", "before" },
  below = { "vertical", "after" },
  above = { "vertical", "before" },
}
rex.action{
  name = "open_path",
  title = "Open the File or Action Named Here",
  args = { place = "string?" },
  run = function(ctx, args)
    local place = args.place or "float"
    local split = splits[place]
    if not split and place ~= "float" then error("place is float, right, left, above or below", 0) end
    local proc = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id }) or {}
    local at = proc.foreground or proc.child or {}
    -- The pane's machine finds its own $HOME: the desktop's config also opens panes on devbox, where the home differs.
    local command = { "sh", "-c", 'exec "$HOME/.local/bin/rex-open-path" "$1"', "sh", ctx.block_id }
    local layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = command, cwd = at.cwd },
    }
    local _, err
    if split then
      _, err = rex.session.new_split{
        anchor_id = ctx.block_id, direction = split[1], side = split[2], focus = true, layout = layout,
      }
    else
      _, err = rex.session.new_layer{ bounds = { 0.02, 0.02, 0.96, 0.96 }, focus = true, layout = layout }
    end
    if err then error(err, 0) end
  end,
}
rex.bind("ctrl+alt+o", "open_path")
rex.bind("ctrl+alt+shift+o", "open_path", { place = "right" })