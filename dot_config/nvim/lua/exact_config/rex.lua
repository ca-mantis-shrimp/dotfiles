-- Moving and tabs, sent to whichever of nvim and Rex owns them. In plain nvim, nvim owns its splits and tabs and Rex
-- takes over at the edge. In neorex every window is a Rex pane, so Rex owns both. Rex's half is ~/.config/rex/init.lua.
local M = {}

-- neorex outlives the pane it started in, so it needs the session's own ID, read while that pane is still there.
local session = vim.env.REX_BLOCK
if vim.g.neorex then
  vim.system({ "rex", "whoami", "--json" }, { text = true }, function(out)
    session = out.code == 0 and vim.json.decode(out.stdout).session_id or session
    -- Where Rex's read_pane finds the session's neorex. The newest one wins; a dead link only means it opens its own.
    vim.schedule(function()
      local dir = vim.fs.joinpath(vim.fn.stdpath("state"), "neorex")
      local link = vim.fs.joinpath(dir, (session:gsub("^session:", ""))) -- nvim --server takes a colon for host:port
      vim.fn.mkdir(dir, "p")
      vim.uv.fs_unlink(link)
      vim.uv.fs_symlink(vim.v.servername, link)
      vim.api.nvim_create_autocmd("VimLeavePre", {
        callback = function()
          if vim.uv.fs_readlink(link) == vim.v.servername then
            vim.uv.fs_unlink(link)
          end
        end,
      })
    end)
  end)
end

local function rex(args, on_exit)
  local argv = vim.list_extend({ "rex" }, args)
  return vim.system(vim.list_extend(argv, { "-s", session }), { text = true }, on_exit)
end

---The smart-splits backend: called when nvim has no split that way. Rex stops at the last pane.
M.backend = {
  name = "rex",
  protocol_version = "3.0.0",
  detect = function()
    return vim.env.REX_BLOCK ~= nil and vim.fn.executable("rex") == 1
  end,
  move = function(direction)
    rex({ "focus", direction })
    return true
  end,
}

local focused_block = [[
  local view = rex.session.view{}
  for _, window in ipairs(view.windows) do
    if window.window_id == view.active_window_id then return window.focused_block_id end
  end
]]

---Open a tab: nvim's own, or in neorex a Rex tab on this same nvim.
function M.new_tab()
  -- neorex-tabs, our build from ~/Products/neorex, makes every tab page a Rex tab; released neorex has no M.focus.
  if not vim.g.neorex or (_G.neorex and _G.neorex.focus) then
    return vim.cmd.tabnew()
  end
  local function failed(why)
    vim.schedule(function()
      vim.notify("New tab: " .. why, vim.log.levels.ERROR)
    end)
  end
  local before = rex({ "do", "-e", focused_block }):wait().stdout
  vim.cmd.new()
  -- neorex opens the window's pane a moment later, and says nothing when it has.
  local tries = 0
  local function move_when_open()
    rex({ "do", "-e", focused_block }, function(out)
      tries = tries + 1
      if out.stdout ~= before then
        rex({ "do", "pane_to_tab", "-b", (vim.trim(out.stdout):gsub('"', "")) }, function(moved)
          if moved.code ~= 0 then
            failed(vim.trim(moved.stderr))
          end
        end)
      elseif tries < 40 then
        vim.defer_fn(move_when_open, 25)
      else
        failed("neorex didn't open a pane")
      end
    end)
  end
  move_when_open()
end

-- Reading a Rex pane as text. The process stays Rex's: a rex://<block ID> buffer holds what the pane had printed when it
-- was read, in its colors. p pastes into the pane's input, R reads it again, and i goes back to the live pane.

local function back_to_pane()
  vim.cmd(vim.g.neorex and "bwipeout!" or "qall!")
end

---Show a pane's text in this window, at the bottom or at `view`.
---@param block string
---@param captured vim.SystemCompleted
---@param view? vim.fn.winsaveview.ret
local function show(block, captured, view)
  if captured.code ~= 0 then
    return vim.notify("Reading the pane: " .. vim.trim(captured.stderr), vim.log.levels.ERROR)
  end
  -- A terminal buffer can't be emptied, so each read gets a new one.
  local win, name = vim.api.nvim_get_current_win(), "rex://" .. block
  local earlier, buf = vim.fn.bufnr(name), vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(win, buf)
  if earlier ~= -1 then
    vim.api.nvim_buf_delete(earlier, { force = true })
  end
  vim.api.nvim_buf_set_name(buf, name)
  for option, value in pairs({ number = false, relativenumber = false, signcolumn = "no", list = false }) do
    vim.api.nvim_set_option_value(option, value, { scope = "local", win = win })
  end

  local text = captured.stdout:gsub("\r?\n$", ""):gsub("\r?\n", "\r\n")
  local _, breaks = text:gsub("\n", "")
  vim.bo[buf].scrollback = 100000
  vim.api.nvim_chan_send(vim.api.nvim_open_term(buf, {}), text)
  vim.wait(2000, function()
    return vim.api.nvim_buf_line_count(buf) > breaks
  end, 5)

  local bottom = vim.api.nvim_buf_line_count(buf)
  if view then
    vim.fn.winrestview(view)
  else
    vim.fn.winrestview({ topline = math.max(1, bottom - vim.api.nvim_win_get_height(win) + 1) })
    vim.api.nvim_win_set_cursor(win, { math.max(1, vim.fn.prevnonblank(bottom)), 0 })
  end

  local function read_again()
    show(block, rex({ "capture", "-b", block, "--format=vt" }):wait(), vim.fn.winsaveview())
  end
  -- Rex types it as a paste, and without the last line break, so it waits in the input and never runs by itself.
  local function paste()
    local register = vim.fn.getreg(vim.v.register):gsub("\n$", "")
    local script = [[
      local _, err = rex.call("block.event", { session_id = rex.session_id, block_id = rex.block_id,
        event = { type = "paste", payload = { text = rex.args.text } } })
      if err then error(err, 0) end
    ]]
    local sent = rex({ "do", "-b", block, "-e", script, "--args", vim.json.encode({ text = register }) }):wait()
    if sent.code ~= 0 then
      return vim.notify("Pasting into the pane: " .. vim.trim(sent.stderr), vim.log.levels.ERROR)
    end
    vim.defer_fn(function() -- the program needs a moment to draw it
      if vim.api.nvim_get_current_buf() == buf then
        read_again()
      end
    end, 50)
  end
  local function map(keys, action, desc)
    for _, key in ipairs(keys) do
      vim.keymap.set("n", key, action, { buffer = buf, desc = desc })
    end
  end
  -- The live pane has no badge, so it also tells the two apart. Line numbers would push the text aside.
  local badge = vim.api.nvim_create_namespace("rex-pane-mode")
  local function show_mode()
    local mode, highlight = require("config.mode").current()
    vim.api.nvim_buf_set_extmark(buf, badge, vim.api.nvim_win_get_cursor(0)[1] - 1, 0, {
      id = 1,
      virt_text = { { " " .. mode:upper() .. " ", highlight } },
      virt_text_pos = "right_align",
    })
  end
  vim.api.nvim_create_autocmd({ "CursorMoved", "ModeChanged" }, { buffer = buf, callback = show_mode })
  show_mode()

  map({ "i", "a", "I", "A", "q" }, back_to_pane, "Back to the live pane")
  map({ "p", "P" }, paste, "Paste into the pane's input")
  map({ "R" }, read_again, "Read the pane again")
end

-- An nvim that Rex opened only to read a pane: nvim rex://<block ID>.
vim.api.nvim_create_autocmd("BufReadCmd", {
  group = vim.api.nvim_create_augroup("rex-pane", { clear = true }),
  pattern = "rex://*",
  callback = function(event)
    local block = event.match:gsub("^rex://", "")
    vim.o.showtabline, vim.o.laststatus, vim.o.cmdheight = 0, 0, 0 -- each line stays on the row it had in the pane
    show(block, rex({ "capture", "-b", block, "--format=vt" }):wait())
  end,
})

---Read a pane in this neorex. Rex's read_pane calls this, then floats the new window's pane over the one being read.
---@param pane { block: string, columns: integer, cwd?: string }
function M.read(pane)
  vim.cmd.new()
  vim.bo.bufhidden = "wipe" -- the empty buffer goes once the text is in
  local win = vim.api.nvim_get_current_win()
  if pane.cwd then
    -- So gF finds the relative paths it printed. Silent, or :lcd prints the path and waits for Enter.
    vim.cmd.lcd({ vim.fn.fnameescape(pane.cwd), mods = { silent = true } })
  end
  rex({ "capture", "-b", pane.block, "--format=vt" }, function(captured)
    vim.schedule(function()
      -- Lines wrap at the window's width, so wait for the pane to be in place.
      vim.wait(500, function()
        return vim.api.nvim_win_get_width(win) == pane.columns
      end, 5)
      vim.api.nvim_win_call(win, function()
        show(pane.block, captured)
      end)
    end)
  end)
end

return M
