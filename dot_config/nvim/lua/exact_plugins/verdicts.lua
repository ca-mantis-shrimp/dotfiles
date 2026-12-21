-- Landings waiting for my verdict, as quickfix lists: one landing from a picker
-- (<leader>vv), or every waiting landing of this project at once (<leader>vp).
-- Each landing gets a line for the steward's note, then one line per finding I
-- haven't judged yet, which jumps to its code. The verdict keys act on the entry
-- under the cursor, or the current entry after :cnext into the code.
-- Talks only to the agent CLI from agent-sandbox, never to its run records.
local M = {}

local function run(cmd)
  local out = vim.fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then
    return nil
  end
  return out
end

-- Projects whose landings don't wait on me (2026-10-31); <leader>vV and
-- <leader>vp still list them.
local optional = { ["agent-sandbox"] = true }

local function pending(all)
  local landings = {}
  for _, line in ipairs(run({ "agent", "verdict", "--pending" }) or {}) do
    local id, repo, label = unpack(vim.split(line, "\t"))
    if all or not optional[repo] then
      table.insert(landings, { id = id, repo = repo, label = label or "" })
    end
  end
  return landings
end

-- One landing's entries, from agent show --all: a head line with the newest
-- steward note, then each finding with no human agree or disagree yet.
local function entries(id)
  local lines = run({ "agent", "show", "--all", id })
  if not lines then
    return { { text = id .. ": agent show --all failed", valid = 0, user_data = { landing = id } } }
  end
  local judged, findings, note, header = {}, {}, nil, ""
  for _, line in ipairs(lines) do
    local done = line:match("^# finding (%d+#%d+): human [ad]")
    if done then
      judged[done] = true
    end
    if line:match("^#") then
      header = line
    elseif header:match("^# verdict: [fo]%l+ ") and line:match("^note: ") then
      note = line:sub(7)
    end
    -- Only a finding's own "/path:line: text" line jumps; "fixed: 2#1" and
    -- headers stay out.
    local file, lnum, text = line:match("^(/[^:]+):(%d+): (.*)")
    local finding = text and text:match("(%d+#%d+)")
    if finding then
      local item = { filename = file, lnum = tonumber(lnum), text = text, user_data = { landing = id, finding = finding } }
      if vim.fn.filereadable(file) == 0 then
        item = { text = line .. "  (file gone since; see the landing commit)", valid = 0, user_data = item.user_data }
      end
      table.insert(findings, item)
    end
  end
  local items = { { text = id .. ": " .. (note or "no steward note"), valid = 0, user_data = { landing = id } } }
  for _, item in ipairs(findings) do
    if not judged[item.user_data.finding] then
      table.insert(items, item)
    end
  end
  return items
end

function M.open(title, ids)
  local items = {}
  for _, id in ipairs(ids) do
    vim.list_extend(items, entries(id))
  end
  vim.fn.setqflist({}, " ", { title = title, items = items })
  vim.cmd("copen")
  -- Steward notes are a paragraph each: wrap them rather than clip.
  vim.wo.wrap, vim.wo.linebreak = true, true
end

function M.pick(all)
  local items = vim.tbl_map(function(landing)
    local summary = run({ "agent", "show", landing.id }) or { "(agent show " .. landing.id .. " failed)" }
    return {
      id = landing.id,
      text = landing.id .. "  " .. landing.repo .. "  " .. landing.label,
      preview = { text = table.concat(summary, "\n") },
    }
  end, pending(all))
  if #items == 0 then
    return vim.notify("No landings waiting for a verdict")
  end
  Snacks.picker.pick({
    title = "Landings waiting for a verdict",
    items = items,
    format = "text",
    preview = "preview",
    confirm = function(picker, item)
      picker:close()
      if item then
        M.open("review " .. item.id, { item.id })
      end
    end,
  })
end

-- Every landing of the project at the working directory that waits on me.
function M.project()
  local root = vim.trim(vim.fn.system({ "git", "rev-parse", "--show-toplevel" }))
  if vim.v.shell_error ~= 0 then
    return vim.notify("Not in a git repository", vim.log.levels.WARN)
  end
  local repo = vim.fn.fnamemodify(root, ":t")
  local ids = {}
  for _, landing in ipairs(pending(true)) do
    if landing.repo == repo then
      table.insert(ids, landing.id)
    end
  end
  if #ids == 0 then
    return vim.notify("No " .. repo .. " landings waiting for a verdict")
  end
  M.open(repo .. ": " .. #ids .. " landings waiting for a verdict", ids)
end

-- The landing and finding of the quickfix entry under the cursor in the
-- quickfix window, or of the current entry anywhere else.
local function current()
  local list = vim.fn.getqflist({ idx = 0, items = 0 })
  local idx = vim.bo.buftype == "quickfix" and vim.fn.line(".") or list.idx
  local item = list.items[idx]
  return item and type(item.user_data) == "table" and item.user_data or {}
end

-- Ask for a note, then record; cancelling (<Esc>) records nothing, and an
-- empty note is left out. flags: { "--agree" }, { "--on", "2#1", "--disagree" }, ...
local function ask(landing, prompt, flags)
  vim.ui.input({ prompt = prompt }, function(note)
    if not note then
      return
    end
    local cmd = vim.list_extend({ "agent", "verdict", landing, "--by", "human" }, flags)
    if note ~= "" then
      vim.list_extend(cmd, { "--note", note })
    end
    vim.notify(vim.trim(vim.fn.system(cmd)))
  end)
end

local function on_landing(prompt, flag)
  local landing = current().landing
  if not landing then
    return vim.notify("No landing here: list them with <leader>vp or <leader>vv", vim.log.levels.WARN)
  end
  ask(landing, landing .. ", whole landing: " .. prompt, { flag })
end

local function on_finding(prompt, flag)
  local at = current()
  if not at.finding then
    local hint = at.landing and "this is the landing's note: <leader>vba or vbd judge it" or "no landing here"
    return vim.notify("No finding here; " .. hint, vim.log.levels.WARN)
  end
  local flags = { "--on", at.finding }
  if flag then
    table.insert(flags, flag)
  end
  ask(at.landing, at.landing .. " " .. at.finding .. " " .. prompt, flags)
end

vim.keymap.set("n", "<leader>vv", function()
  M.pick()
end, { desc = "Landings waiting for a [v]erdict" })
vim.keymap.set("n", "<leader>vV", function()
  M.pick(true)
end, { desc = "All landings without my [V]erdict, optional ones too" })
vim.keymap.set("n", "<leader>vp", M.project, { desc = "This [p]roject's landings waiting for a verdict" })
vim.keymap.set("n", "<leader>va", function()
  on_finding("agree. Comment (optional): ", "--agree")
end, { desc = "[a]gree with this finding" })
vim.keymap.set("n", "<leader>vd", function()
  on_finding("why do you disagree? ", "--disagree")
end, { desc = "[d]isagree with this finding" })
vim.keymap.set("n", "<leader>vc", function()
  on_finding("comment: ")
end, { desc = "[c]omment on this finding" })
vim.keymap.set("n", "<leader>vba", function()
  on_landing("agree. Comment (optional): ", "--agree")
end, { desc = "[a]gree with this whole landing, marking it done" })
vim.keymap.set("n", "<leader>vbd", function()
  on_landing("why do you disagree? ", "--disagree")
end, { desc = "[d]isagree with this whole landing, marking it done" })

return M
