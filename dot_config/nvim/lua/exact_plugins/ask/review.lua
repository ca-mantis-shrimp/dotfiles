-- One tab for one assignment: the log while the agent works, then its commit, to read before you keep it. Like a trail,
-- closing it puts you back where you were.
local assign = require("plugins.ask.assign")
local log = require("plugins.ask.log")
local api = vim.api
local M = {}
local open -- { tab, from, win, ask, view, log, diff }, where log and diff are buffers made when first shown

-- What you are looking at, if you are in the tab: the assignment, and "log" or "diff".
function M.here()
  if open and api.nvim_get_current_tabpage() == open.tab then
    return open.ask, open.view
  end
end

local function forget()
  local was = open
  open = nil
  for _, buf in pairs({ was.log, was.diff }) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
end

function M.close()
  if not open then
    return
  end
  local tab, from, here = open.tab, open.from, M.here() ~= nil
  if api.nvim_tabpage_is_valid(tab) and #api.nvim_list_tabpages() > 1 then
    vim.cmd.tabclose(api.nvim_tabpage_get_number(tab))
  end
  if open then
    forget()
  end
  if here and api.nvim_win_is_valid(from) then
    api.nvim_set_current_win(from)
  end
end

api.nvim_create_autocmd("TabClosed", {
  group = api.nvim_create_augroup("ask-review", { clear = true }),
  nested = true, -- so that the log hears its buffer go, and stops reading
  callback = function()
    if open and not api.nvim_tabpage_is_valid(open.tab) then
      forget()
    end
  end,
})

-- The keys that matter now. The log never leaves by itself: when the agent finishes, this line says so.
local function bar()
  local ask, text = open.ask, nil
  if open.view == "diff" then
    text = "<leader>F keep it   <leader>x turn it down   gl how it got here   <leader>f decide later"
  elseif ask.commit then
    text = "● finished   <leader>f read the commit"
  elseif ask.state == "failed" then
    text = "✗ " .. vim.split(ask.error, "\n")[1] .. "   <leader>x let it go   <leader>f come back"
  else
    text = "… working   <leader>x stop it   <leader>f come back"
  end
  vim.wo[open.win][0].winbar = " " .. text:gsub("%%", "%%%%")
end

function M.refresh(ask)
  if open and open.ask == ask and api.nvim_win_is_valid(open.win) then
    bar()
  end
end

local function diff_of(ask)
  local shown = vim
    .system({
      "git",
      "show",
      "--no-color",
      "--no-ext-diff",
      "--stat",
      "--patch",
      "--format=%B",
      ask.commit,
    }, { cwd = ask.repo, text = true })
    :wait()
  if shown.code ~= 0 then
    vim.notify("The commit can't be read: " .. vim.trim(shown.stderr), vim.log.levels.WARN)
    return nil
  end
  local lines, headings = {}, {}
  local function section(heading, text)
    table.insert(headings, #lines)
    vim.list_extend(lines, { heading, "" })
    vim.list_extend(lines, vim.split(vim.trim(text), "\n", { plain = true }))
    table.insert(lines, "")
  end
  local actions = vim.tbl_map(function(action)
    return ("  "):rep(action.depth) .. (action.done and "[x] " or "[ ] ") .. action.name
  end, ask.actions or {})
  if #actions > 0 then
    local open = vim.iter(ask.actions):any(function(action)
      return not action.done
    end)
    section(
      open and "KEEPING IT COMPLETES [x], AND LEAVES [ ] OPEN" or "KEEPING IT COMPLETES",
      table.concat(actions, "\n")
    )
  end
  if vim.trim(ask.note or "") ~= "" then
    section("WHAT THE AGENT SAYS", ask.note)
  end
  section("THE COMMIT", shown.stdout)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].modifiable = false
  for _, row in ipairs(headings) do
    api.nvim_buf_set_extmark(buf, api.nvim_create_namespace("ask-review"), row, 0, { line_hl_group = "Title" })
  end
  return buf
end

local function flip()
  local ask, view = M.here()
  if view == "diff" then
    M.open(ask, "log")
  elseif ask and ask.commit then
    M.open(ask, "diff")
  end
end

-- Shows one side of it, making the tab and the buffer when they aren't there yet. False when it can't be read.
function M.open(ask, view)
  if open and open.ask ~= ask then
    M.close()
  end
  local buf = open and open[view]
  local new = not buf
  if new then
    buf = view == "log" and log.create(ask.question) or view == "diff" and diff_of(ask)
    if not buf then
      return false
    end
    vim.keymap.set("n", "gl", flip, { buffer = buf, desc = "Flip between the commit and the log" })
  end
  if not open then
    local from = api.nvim_get_current_win()
    vim.cmd("tab split")
    open = { tab = api.nvim_get_current_tabpage(), from = from, win = api.nvim_get_current_win(), ask = ask }
  end
  api.nvim_set_current_tabpage(open.tab)
  if not api.nvim_win_is_valid(open.win) then
    open.win = api.nvim_get_current_win()
  end
  api.nvim_set_current_win(open.win)
  open[view], open.view = buf, view
  api.nvim_win_set_buf(open.win, buf)
  if new then
    vim.bo[buf].filetype = view == "log" and "markdown" or "git"
    pcall(api.nvim_buf_set_name, buf, ("assign://%s/%s"):format(ask.id, view))
  end
  if view == "log" then
    log.show(open.win)
  end
  if view == "log" and new then
    assign.run({ "transcript", ask.id }, ask.root, function(result)
      if result.code == 0 then
        log.set_path(buf, vim.trim(result.stdout))
      end
    end)
  end
  bar()
  return true
end

return M
