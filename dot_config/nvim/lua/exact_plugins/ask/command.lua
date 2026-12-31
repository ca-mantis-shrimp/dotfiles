-- What kind of command it was, judged from its text: only looking, or a check whose result can be believed. In doubt it
-- is neither: then it stays a line of its own, and nothing is claimed about how it went.
local M = {}

local function set(words)
  local all = {}
  for word in words:gmatch("%S+") do
    all[word] = true
  end
  return all
end
local looking =
  set("cat sed grep egrep rg fd ls head tail find wc cd echo sort uniq cut nl tree file stat pwd jq tr diff")
local printing = set("cat sed head tail cd")
local git = set("log show diff status grep blame ls-files")
local tools = set("Read Grep Glob LS read grep find ls")

-- Without what is quoted, which is text and not commands.
local function bare(text)
  return (text:gsub("\\.", ""):gsub("'[^']*'", "''"):gsub('"[^"]*"', '""'))
end

local function files_in(text)
  local files = {}
  for word in text:gmatch("[%w_%-%./]+") do
    if vim.fs.basename(word):match("^[%w_][%w_%-%.]*%.%a%w*$") then
      table.insert(files, word)
    end
  end
  return files
end

local function language_of(files)
  return #files == 1 and vim.filetype.match({ filename = files[1] }) or nil
end

-- The files a call looked at, and their language when it printed just one. nil if it may have done more than look.
function M.looks(name, input)
  if not input.command then
    local path = input.file_path or input.path
    if tools[name] then
      return files_in(path or ""), name:lower() == "read" and language_of({ path }) or nil
    end
    return nil
  end
  if input.command:find("$(", 1, true) or input.command:find("`", 1, true) or input.command:find("<<", 1, true) then
    return nil
  end
  local text = bare(input.command):gsub("%d?&?>%s*/dev/null", ""):gsub("%d>&%d", "")
  if text:find(">") then
    return nil
  end
  local prints = true
  for part in text:gmatch("[^;|&\n]+") do
    local first, second = part:match("^%s*(%S+)%s*(%S*)")
    if first == "git" and git[second] then
      prints = false
    elseif first and not looking[first] then
      return nil
    elseif first == "sed" and part:find("%s%-%w*i") or first == "find" and part:find("%s%-[def][exlp]") then
      return nil -- changes files, deletes them or runs something
    end
    prints = prints and (not first or printing[first] == true)
  end
  local files = files_in(text)
  return files, prints and language_of(files) or nil
end

local wrappers =
  set("sh bash time timeout env nice cargo npm pnpm yarn npx make just go run uv python python3 mise exec")
local check_words = { "test", "tests", "gate", "check", "clippy", "lint", "busted", "pytest" }

-- The program a command comes down to, or its subcommand: "gate.sh" of "timeout 60 sh scripts/gate.sh --fast".
local function program(part)
  for word in part:gmatch("%S+") do
    local wrapper = wrappers[word] or word:match("^[%w_]+=") or word:match("^%-") or word:match("^%d+[smh]?$")
    if not wrapper then
      return vim.fs.basename(word)
    end
  end
  return ""
end

-- Whether this runs a check, in such a way that it fails when the check does. Naming one isn't running it.
function M.checks(input)
  if not input.command or input.run_in_background then
    return false
  end
  local text = bare(input.command):gsub("%d?>&%d?", ""):gsub("&>", ">")
  local last = vim.trim(text):match("[^;\n]*$")
  if last:find("||", 1, true) or last:gsub("&&", ""):find("&", 1, true) then
    return false
  end
  if last:find("|", 1, true) and not text:find("pipefail", 1, true) then
    return false
  end
  for part in last:gmatch("[^&|]+") do
    local name = program(part)
    for _, word in ipairs(check_words) do
      if name:find("%f[%w]" .. word .. "%f[%W]") then
        return true
      end
    end
  end
  return false
end

return M
