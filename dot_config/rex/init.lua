-- Rex's configuration (https://www.superlogical.com/rex/docs/customize/config.md).

-- Resume each project's nvim with its session after Rex restarts; nvim's config.workspace reports the command.
-- -S runs the file as a script, so only session files in nvim's own state directory are trusted.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

-- The program in front in a pane.
local function program(block_id)
  local proc = rex.block.call("com.superlogical.terminal", "process", { block_id = block_id }) or {}
  return proc.foreground or proc.child or {}
end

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
    -- The pane's machine finds its own $HOME: the desktop's config also opens panes on devbox, where the home differs.
    local command = { "sh", "-c", 'exec "$HOME/.local/bin/rex-open-path" "$1"', "sh", ctx.block_id }
    local layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = command, cwd = program(ctx.block_id).cwd },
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

-- Alt+hjkl moves to the next pane, whatever is in it. Plain nvim gets the key first, because only it knows its own
-- splits; at its edge it asks Rex to move (nvim's config.rex). neorex needs no exception: its windows are panes.
for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  rex.bind("alt+" .. key, function(ctx)
    if program(ctx.block_id).name == "nvim" then return false end
    local _, err = rex.session.focus_direction{ direction = direction }
    if err then error(err, 0) end
    return true
  end)
end

-- A new tab always starts with a program of its own, so this pane moves in beside a placeholder, which then closes.
rex.action{
  name = "pane_to_tab",
  title = "Move This Pane to Its Own Tab",
  run = function(ctx)
    local tab, err = rex.session.new_window{
      focus = false,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "sleep", "10" }, shell = "none" },
      },
    }
    if err then error(err, 0) end
    local placeholder = tab.block_ids[1]
    _, err = rex.session.move_block{ block_id = ctx.block_id, anchor_block_id = placeholder }
    rex.call("block.close", { session_id = ctx.session_id, block_id = placeholder })
    if err then error(err, 0) end
  end,
}
