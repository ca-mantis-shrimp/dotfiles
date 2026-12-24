-- What the agent CLI says about landings waiting for my verdict, as plain tables.
-- Talks only to the agent CLI from agent-sandbox, never to its run records.
local M = {}

local function run(cmd)
  local out = vim.fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then
    return nil
  end
  return out
end

-- Landings without my verdict: { id, repo, label }.
function M.pending()
  local landings = {}
  for _, line in ipairs(run({ "agent", "verdict", "--pending" }) or {}) do
    local id, repo, label = unpack(vim.split(line, "\t"))
    table.insert(landings, { id = id, repo = repo, label = label or "" })
  end
  return landings
end

-- One landing from its agent show --all lines:
-- { id, note, judged = "agrees"|"disagrees"|nil, findings = { { id, severity, file,
--   lnum, text, fixed, open, status = "agrees"|"disagrees"|"comments"|nil } } }.
-- Every review round restates what it still finds, so only the last round's unfixed
-- findings are open; the earlier ones are history.
-- A finding's status is my latest agree or disagree; a comment counts only alone.
function M.parse(id, lines)
  local landing = { id = id, findings = {} }
  local by_id, header, last_round = {}, "", nil
  for _, line in ipairs(lines) do
    local file, lnum, rest = line:match("^(/[^:]+):(%d+): (.*)")
    local severity, fid, text
    if rest then
      severity, fid, text = rest:match("^([%w-]+): (%d+#%d+) (.*)")
    end
    if line:match("^#") then
      header = line
      last_round = line:match("^# review [^/]+/(%d+)") or last_round
      local f, verb = line:match("^# finding (%d+#%d+): human (%a+)")
      local finding = f and by_id[f]
      if finding and (verb ~= "comments" or not finding.status) then
        finding.status = verb
      end
      landing.judged = line:match("^# verdict: human (%a+)") or landing.judged
    elseif header:match("^# verdict: [fo]%l+ ") and line:match("^note: ") then
      landing.note = line:sub(7)
    elseif line:match("^fixed: %d+#%d+") then
      local finding = by_id[line:match("^fixed: (%d+#%d+)")]
      if finding then
        finding.fixed = true
      end
    elseif fid then
      local finding = { id = fid, severity = severity, file = file, lnum = tonumber(lnum), text = text }
      by_id[fid] = finding
      table.insert(landing.findings, finding)
    end
  end
  for _, finding in ipairs(landing.findings) do
    finding.open = not finding.fixed and finding.id:match("^%d+") == last_round
  end
  return landing
end

function M.load(id)
  return M.parse(id, run({ "agent", "show", "--all", id }) or { "# agent show --all " .. id .. " failed" })
end

-- flags: { "--agree" }, { "--on", "2#1", "--disagree" }, ...; an empty note is left out.
function M.record(landing, flags, note)
  local cmd = vim.list_extend({ "agent", "verdict", landing, "--by", "human" }, flags)
  if note ~= "" then
    vim.list_extend(cmd, { "--note", note })
  end
  return vim.trim(vim.fn.system(cmd))
end

return M
