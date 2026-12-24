-- A side panel with one project's landings as a tree: each landing folds open to
-- its open findings in full, with an icon for my call on each; h adds the ones from
-- earlier review rounds. Keys judge in place; <CR> on a
-- finding opens its code and makes the landing the quickfix list, so :cnext and
-- the <leader>v keys keep working there.
local data = require("plugins.verdicts.data")

local M = {}

local status_icon = { agrees = "✓", disagrees = "✗", comments = "✎" }
local status_hl = { agrees = "DiagnosticOk", disagrees = "DiagnosticError", comments = "DiagnosticInfo" }
local severity_icon = { blocking = "", ["should-fix"] = "", nit = "" }
local severity_hl = { blocking = "DiagnosticError", ["should-fix"] = "DiagnosticWarn", nit = "DiagnosticHint" }
local ns = vim.api.nvim_create_namespace("verdicts")
local help = "a d c finding · A D landing · <CR> open · <Tab> fold · h earlier rounds · r refresh · q close"

-- state: { repo, landings, earlier = bool, open = { [id] = true }, rows = { [lnum] = { landing, finding } } }
local state

local function shown(landing)
  return vim.tbl_filter(function(finding)
    return finding.open or state.earlier
  end, landing.findings)
end

local function answered(landing)
  local n = 0
  for _, finding in ipairs(shown(landing)) do
    n = n + (finding.status and finding.status ~= "comments" and 1 or 0)
  end
  return n
end

-- Lines, highlights and the row map for the current state.
local function draw()
  local lines, marks, rows = {}, {}, {}
  local total, done = 0, 0
  for _, landing in ipairs(state.landings) do
    total, done = total + #shown(landing), done + answered(landing)
  end
  local function add(line, row, hls)
    table.insert(lines, line)
    rows[#lines] = row
    for _, hl in ipairs(hls or {}) do
      table.insert(marks, { #lines - 1, hl[1], hl[2], hl[3] })
    end
  end
  add(string.format("%s · %d landings · %d of %d answered", state.repo, #state.landings, done, total), nil,
    { { 0, -1, "Title" } })
  add(help, nil, { { 0, -1, "Comment" } })
  for _, landing in ipairs(state.landings) do
    local fold = state.open[landing.id] and "▾" or "▸"
    local icon = status_icon[landing.judged] or "●"
    local findings = shown(landing)
    local hidden = #landing.findings - #findings
    local head = string.format("%s %s %s %d/%d%s  %s", fold, icon, landing.id, answered(landing), #findings,
      hidden > 0 and " (+" .. hidden .. " earlier)" or "", landing.note or "")
    add(head, { landing = landing }, {
      { #fold + 1, #fold + 1 + #icon, status_hl[landing.judged] or "DiagnosticWarn" },
      { #fold + #icon + 2, #fold + #icon + 2 + #landing.id, "Identifier" },
    })
    if state.open[landing.id] then
      for _, finding in ipairs(findings) do
        local mark = status_icon[finding.status] or "○"
        local sev = severity_icon[finding.severity] or "?"
        local where = vim.fn.fnamemodify(finding.file, ":t") .. ":" .. finding.lnum
        local line = string.format("    %s %s %s %s  %s%s", mark, sev, finding.id, where,
          finding.text, finding.fixed and "  (fixed)" or "")
        local hls = {
          { 4, 4 + #mark, status_hl[finding.status] or "Comment" },
          { 5 + #mark, 5 + #mark + #sev, severity_hl[finding.severity] or "Comment" },
        }
        if finding.status and finding.status ~= "comments" then
          table.insert(hls, { 6 + #mark + #sev, -1, "Comment" })
        elseif line:find(" — ", 1, true) then
          -- Dim the reason, so the findings themselves still scan.
          table.insert(hls, { line:find(" — ", 1, true), -1, "Comment" })
        end
        add(line, { landing = landing, finding = finding }, hls)
      end
    end
  end
  return lines, marks, rows
end

local function render()
  if not (state and state.buf and vim.api.nvim_buf_is_valid(state.buf)) then
    return
  end
  local lines, marks, rows = draw()
  state.rows = rows
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    local stop = m[3] == -1 and #lines[m[1] + 1] or m[3]
    vim.api.nvim_buf_set_extmark(state.buf, ns, m[1], m[2], { end_col = stop, hl_group = m[4] })
  end
end

local function at_cursor()
  return state.rows[vim.api.nvim_win_get_cursor(0)[1]] or {}
end

-- The landing's findings as the quickfix list, for :cnext and the global keys.
function M.quickfix(landing, current)
  local items, idx = {}, 1
  for i, finding in ipairs(shown(landing)) do
    table.insert(items, {
      filename = finding.file, lnum = finding.lnum, text = finding.severity .. ": " .. finding.id .. " " .. finding.text,
      valid = vim.fn.filereadable(finding.file), user_data = { landing = landing.id, finding = finding.id },
    })
    idx = finding == current and i or idx
  end
  vim.fn.setqflist({}, " ", { title = "review " .. landing.id, items = items, idx = idx })
end

local function open_finding(landing, finding)
  -- Before the check: the <leader>v keys judge the current entry, so a finding whose
  -- file is gone must not leave the previous one current.
  M.quickfix(landing, finding)
  if vim.fn.filereadable(finding.file) == 0 then
    return vim.notify(finding.file .. " is gone since; see the landing commit", vim.log.levels.WARN)
  end
  vim.cmd("wincmd p")
  if vim.api.nvim_get_current_buf() == state.buf then
    vim.cmd("leftabove vsplit")
  end
  vim.cmd.edit(vim.fn.fnameescape(finding.file))
  vim.api.nvim_win_set_cursor(0, { finding.lnum, 0 })
end

-- Reload one landing from the CLI and redraw; called after every recorded call.
function M.refresh(id)
  if not state then
    return
  end
  for i, landing in ipairs(state.landings) do
    if not id or landing.id == id then
      state.landings[i] = data.load(landing.id)
    end
  end
  render()
end

-- Ask for a note, record, then refresh; cancelling (<Esc>) records nothing.
function M.ask(landing, prompt, flags)
  vim.ui.input({ prompt = prompt }, function(note)
    if note then
      vim.notify(data.record(landing, flags, note))
      M.refresh(landing)
    end
  end)
end

local function on_finding(prompt, flag)
  local row = at_cursor()
  if not row.finding then
    return vim.notify("No finding on this line; A or D judge a whole landing", vim.log.levels.WARN)
  end
  local flags = { "--on", row.finding.id }
  if flag then
    table.insert(flags, flag)
  end
  M.ask(row.landing.id, row.landing.id .. " " .. row.finding.id .. " " .. prompt, flags)
end

local function on_landing(prompt, flag)
  local row = at_cursor()
  if not row.landing then
    return
  end
  M.ask(row.landing.id, row.landing.id .. ", whole landing: " .. prompt, { flag })
end

local function keys(buf)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, desc = desc, nowait = true })
  end
  local function toggle()
    local row = at_cursor()
    if row.landing then
      state.open[row.landing.id] = not state.open[row.landing.id] or nil
      render()
    end
  end
  map("<CR>", function()
    local row = at_cursor()
    if row.finding then
      open_finding(row.landing, row.finding)
    else
      toggle()
    end
  end, "Open the finding's code, or fold the landing")
  map("<Tab>", toggle, "Fold or unfold the landing")
  map("a", function() on_finding("agree. Comment (optional): ", "--agree") end, "Agree with the finding")
  map("d", function() on_finding("why do you disagree? ", "--disagree") end, "Disagree with the finding")
  map("c", function() on_finding("comment: ") end, "Comment on the finding")
  map("A", function() on_landing("agree. Comment (optional): ", "--agree") end, "Agree with the landing")
  map("D", function() on_landing("why do you disagree? ", "--disagree") end, "Disagree with the landing")
  map("h", function()
    state.earlier = not state.earlier
    render()
  end, "Show or hide findings from earlier review rounds")
  map("r", function() M.refresh() end, "Reload every landing")
  map("q", function() vim.api.nvim_win_close(0, false) end, "Close the panel")
end

-- Open (or reuse) the panel on repo's waiting landings; expand opens one landing.
function M.show(repo, expand)
  local landings = {}
  for _, landing in ipairs(data.pending()) do
    if landing.repo == repo then
      table.insert(landings, data.load(landing.id))
    end
  end
  if #landings == 0 then
    return vim.notify("No " .. repo .. " landings waiting for a verdict")
  end
  local buf = state and state.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = "verdicts"
    keys(buf)
  end
  state = { repo = repo, landings = landings, open = expand and { [expand] = true } or {}, buf = buf }
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    vim.cmd("botright 72vsplit")
    vim.api.nvim_win_set_buf(0, buf)
    vim.wo.number, vim.wo.relativenumber, vim.wo.cursorline = false, false, true
    -- One buffer line per finding, wrapped: j still moves a finding at a time.
    vim.wo.wrap, vim.wo.linebreak, vim.wo.breakindent, vim.wo.breakindentopt = true, true, true, "shift:4"
    vim.wo.winfixwidth, vim.wo.signcolumn = true, "no"
  else
    vim.api.nvim_set_current_win(win)
  end
  render()
  for lnum, row in pairs(state.rows) do
    if expand and row.landing.id == expand and not row.finding then
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
    end
  end
end

return M
