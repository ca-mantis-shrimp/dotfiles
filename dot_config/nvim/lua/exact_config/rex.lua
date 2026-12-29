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
  if not vim.g.neorex then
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

return M
