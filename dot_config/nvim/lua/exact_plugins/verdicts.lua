-- Landings waiting for my verdict: browse each review bundle in a picker (the
-- strategic view), open one as a quickfix list to read the code (the tactical
-- view), then agree or disagree with one finding, by key. Judging the bundle takes
-- an extra key, because it marks the whole landing done.
-- Talks only to the agent CLI from agent-sandbox, never to its run records.
local M = { current = nil }

local function run(cmd)
  local out = vim.fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then
    return nil
  end
  return out
end

-- Projects whose landings don't wait on me (2026-10-31); <leader>vV still lists them.
local optional = { ["agent-sandbox"] = true }

local function pending(all)
  local items = {}
  for _, line in ipairs(run({ "agent", "verdict", "--pending" }) or {}) do
    local id, repo, label = unpack(vim.split(line, "\t"))
    if all or not optional[repo] then
      local bundle = run({ "agent", "show", id }) or { "(agent show " .. id .. " failed)" }
      table.insert(items, {
        id = id,
        text = id .. "  " .. repo .. "  " .. (label or ""),
        preview = { text = table.concat(bundle, "\n") },
      })
    end
  end
  return items
end

-- Only a finding's own "/path:line: text" line can jump. 'errorformat' would also
-- read "fixed: ... a.ts:3:" and "finding 2#1: human agrees (...T18:18:16)" as files,
-- which open as empty buffers.
local function entry(line)
  local file, lnum, text = line:match("^(/[^:]+):(%d+): (.*)")
  if not file then
    return { text = line, valid = 0 }
  end
  if vim.fn.filereadable(file) == 0 then
    return { text = line .. "  (file gone since; see the landing commit)", valid = 0 }
  end
  return { filename = file, lnum = tonumber(lnum), text = text }
end

function M.open(id)
  local bundle = run({ "agent", "show", id })
  if not bundle then
    return vim.notify("agent show " .. id .. " failed", vim.log.levels.ERROR)
  end
  M.current = id
  local items = vim.tbl_map(entry, bundle)
  -- Nothing to jump to: a quickfix list would only clip the note, so show it to read.
  if #vim.tbl_filter(function(item) return item.filename end, items) == 0 then
    vim.cmd("botright new")
    vim.bo.buftype, vim.bo.bufhidden = "nofile", "wipe"
    vim.wo.wrap, vim.wo.linebreak = true, true
    vim.api.nvim_buf_set_lines(0, 0, -1, false, bundle)
    vim.bo.modifiable = false
    vim.b.review = id -- its lines carry the finding ids (Finding-Open: 6#1 ...)
    return
  end
  vim.fn.setqflist({}, " ", { title = "review " .. id, items = items })
  vim.cmd("copen")
end

function M.pick(all)
  local items = pending(all)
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
        M.open(item.id)
      end
    end,
  })
end

-- flags: { "--agree" }, { "--on", "2#1", "--disagree" }, ...; an empty note is left out.
local function record(flags, note)
  if not M.current then
    return vim.notify("No landing open: pick one with <leader>vv", vim.log.levels.WARN)
  end
  local cmd = vim.list_extend({ "agent", "verdict", M.current, "--by", "human" }, flags)
  if note and note ~= "" then
    vim.list_extend(cmd, { "--note", note })
  end
  vim.notify(vim.trim(vim.fn.system(cmd)))
end

-- Ask for a note, then record; cancelling (<Esc>) records nothing.
local function ask(prompt, flags)
  vim.ui.input({ prompt = prompt }, function(note)
    if note then
      record(flags, note)
    end
  end)
end

function M.agree()
  ask("Whole bundle: agree. Comment (optional): ", { "--agree" })
end

function M.disagree()
  ask("Whole bundle: why do you disagree? ", { "--disagree" })
end

-- The finding id (2#1) on the line under the cursor in a review note or the
-- quickfix window, or on the current quickfix entry anywhere else (after :cnext
-- into the code).
local function finding()
  local text
  if vim.b.review then
    text = vim.api.nvim_get_current_line()
  else
    local idx = vim.bo.buftype == "quickfix" and vim.fn.line(".") or vim.fn.getqflist({ idx = 0 }).idx
    local item = vim.fn.getqflist()[idx]
    text = item and item.text
  end
  return text and text:match("(%d+#%d+)")
end

local function on_finding(prompt, flag)
  local id = finding()
  if not id then
    return vim.notify("No finding id on this line", vim.log.levels.WARN)
  end
  local flags = { "--on", id }
  if flag then
    table.insert(flags, flag)
  end
  ask(id .. " " .. prompt, flags)
end

function M.finding_agree()
  on_finding("agree. Comment (optional): ", "--agree")
end

function M.finding_disagree()
  on_finding("why do you disagree? ", "--disagree")
end

function M.finding_comment()
  on_finding("comment: ")
end

vim.keymap.set("n", "<leader>vv", function()
  M.pick()
end, { desc = "Landings waiting for a [v]erdict" })
vim.keymap.set("n", "<leader>vV", function()
  M.pick(true)
end, { desc = "All landings without my [V]erdict, optional ones too" })
vim.keymap.set("n", "<leader>va", M.finding_agree, { desc = "[a]gree with this finding" })
vim.keymap.set("n", "<leader>vd", M.finding_disagree, { desc = "[d]isagree with this finding" })
vim.keymap.set("n", "<leader>vc", M.finding_comment, { desc = "[c]omment on this finding" })
vim.keymap.set("n", "<leader>vba", M.agree, { desc = "[a]gree with the whole bundle, marking it done" })
vim.keymap.set("n", "<leader>vbd", M.disagree, { desc = "[d]isagree with the whole bundle, marking it done" })

return M
