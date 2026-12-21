-- Landings waiting for my verdict. <leader>vp opens a side panel with this
-- project's landings as a tree, an icon for my call on each finding; judge there
-- (a, d, c, A, D). <leader>vv picks one landing from every project. In the code,
-- the <leader>v keys act on the current quickfix entry, which the panel sets when
-- it opens a finding. Data comes from the agent CLI (verdicts/data.lua).
local data = require("plugins.verdicts.data")
local panel = require("plugins.verdicts.panel")

-- Projects whose landings don't wait on me (2026-10-31); <leader>vV and the
-- panel still show them.
local optional = { ["agent-sandbox"] = true }

local function pick(all)
  local items = {}
  for _, landing in ipairs(data.pending()) do
    if all or not optional[landing.repo] then
      local summary = vim.fn.systemlist({ "agent", "show", landing.id })
      table.insert(items, {
        landing = landing,
        text = landing.id .. "  " .. landing.repo .. "  " .. landing.label,
        preview = { text = table.concat(summary, "\n") },
      })
    end
  end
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
        panel.show(item.landing.repo, item.landing.id)
      end
    end,
  })
end

local function project()
  local root = vim.trim(vim.fn.system({ "git", "rev-parse", "--show-toplevel" }))
  if vim.v.shell_error ~= 0 then
    return vim.notify("Not in a git repository", vim.log.levels.WARN)
  end
  panel.show(vim.fn.fnamemodify(root, ":t"))
end

-- The landing and finding of the current quickfix entry (the one under the
-- cursor in the quickfix window).
local function current()
  local list = vim.fn.getqflist({ idx = 0, items = 0 })
  local idx = vim.bo.buftype == "quickfix" and vim.fn.line(".") or list.idx
  local item = list.items[idx]
  return item and type(item.user_data) == "table" and item.user_data or {}
end

local function on_finding(prompt, flag)
  local at = current()
  if not at.finding then
    return vim.notify("No finding here: open one from the panel (<leader>vp)", vim.log.levels.WARN)
  end
  local flags = { "--on", at.finding }
  if flag then
    table.insert(flags, flag)
  end
  panel.ask(at.landing, at.landing .. " " .. at.finding .. " " .. prompt, flags)
end

local function on_landing(prompt, flag)
  local at = current()
  if not at.landing then
    return vim.notify("No landing here: open one from the panel (<leader>vp)", vim.log.levels.WARN)
  end
  panel.ask(at.landing, at.landing .. ", whole landing: " .. prompt, { flag })
end

vim.keymap.set("n", "<leader>vp", project, { desc = "This [p]roject's landings waiting for a verdict" })
vim.keymap.set("n", "<leader>vv", function()
  pick()
end, { desc = "Landings waiting for a [v]erdict" })
vim.keymap.set("n", "<leader>vV", function()
  pick(true)
end, { desc = "All landings without my [V]erdict, optional ones too" })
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

return { pick = pick, project = project }
