-- Rex's configuration (https://www.superlogical.com/rex/docs/customize/config.md).

-- Resume each project's nvim with its session after Rex restarts; nvim's config.workspace reports the command.
-- -S runs the file as a script, so only session files in nvim's own state directory are trusted.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/sessions") },
})

-- Lets neorex ask in Rex's palette. neorex writes this file when it starts.
pcall(dofile, os.getenv("HOME") .. "/.local/state/neorex/rex.lua")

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
local function open_path(ctx, args)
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
end
rex.action{
  name = "open_path",
  title = "Open the File or Action Named Here",
  args = { place = "string?" },
  run = open_path,
}
-- neorex gets the key itself and opens the file in the nvim you're already in (nvim's config.named).
for key, place in pairs({ ["ctrl+alt+o"] = "float", ["ctrl+alt+shift+o"] = "right" }) do
  rex.bind(key, function(ctx)
    if program(ctx.block_id).name == "neorex" then return false end
    open_path(ctx, { place = place })
    return true
  end)
end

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

-- The window a block is in, and its place there as { x, y, w, h } fractions.
local function place(block_id)
  local function find(node)
    if not node then return end
    if node.block_id == block_id then return node.rect end
    if node.split then return find(node.split.before) or find(node.split.after) end
  end
  for _, window in ipairs(rex.session.view{}.windows) do
    for _, layer in ipairs(window.layers) do
      local rect, b = find(layer.layout), layer.bounds
      if rect then
        return window.window_id, { b[1] + rect[1] * b[3], b[2] + rect[2] * b[4], rect[3] * b[3], rect[4] * b[4] }
      end
    end
  end
  error("that pane isn't on screen", 0)
end

-- Rex's normal mode: the pane's text opens in nvim, exactly over the pane, which keeps running underneath. The session's
-- neorex reads it when there is one, so yanks and gF land among your files. nvim's half is config.rex.
local function focused_block()
  local view = rex.session.view{}
  for _, window in ipairs(view.windows) do
    if window.window_id == view.active_window_id then return window.focused_block_id end
  end
end

-- neorex opens the reader's pane a moment after nvim opens its window, in the tab neorex is in.
local function float_new_pane_over(block_id, bounds)
  for _ = 1, 100 do
    local reader = focused_block()
    if reader ~= block_id then
      local _, err = rex.session.move_block{ block_id = reader, anchor_block_id = block_id }
      if err then error(err, 0) end
      _, err = rex.session.float_block{ block_id = reader, bounds = bounds }
      if err then error(err, 0) end
      rex.session.focus_block{ block_id = reader }
      return
    end
    rex.exec{ "sleep", "0.005" }
  end
  error("neorex didn't open a pane", 0)
end

rex.action{
  name = "read_pane",
  title = "Read This Pane in nvim",
  run = function(ctx)
    local front = program(ctx.block_id)
    if front.name == "nvim" or front.name == "neorex" then return end
    local window_id, bounds = place(ctx.block_id)
    local size = rex.block.call("com.superlogical.terminal", "size", { block_id = ctx.block_id }) or {}
    local pane = rex.json.encode{ block = ctx.block_id, columns = size.columns, cwd = front.cwd }
    local state = os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")
    rex.session.focus_block{ block_id = ctx.block_id }
    local neorex = rex.exec({
      "nvim", "--clean", "--server", state .. "/nvim/neorex/" .. ctx.session_id:gsub("^session:", ""), "--remote-expr",
      ("luaeval('require([[config.rex]]).read(vim.json.decode(_A))', '%s')"):format((pane:gsub("'", "''"))),
    }, { timeout = 3 })
    if neorex and neorex.ok then return float_new_pane_over(ctx.block_id, bounds) end
    local _, err = rex.session.new_layer{
      window_id = window_id, bounds = bounds, focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "nvim", "rex://" .. ctx.block_id }, cwd = front.cwd },
      },
    }
    if err then error(err, 0) end
  end,
}
rex.bind("ctrl+alt+n", "read_pane")
