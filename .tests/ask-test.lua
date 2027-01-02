-- Asking never takes the editor away from you, and an answer never takes you to the wrong place.
-- Run from the repo: nvim --clean --headless -l .tests/ask-test.lua
local api, fn = vim.api, vim.fn
local here = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local plugin = here .. "/dot_config/nvim/lua/exact_plugins/ask/"
package.preload["plugins.ask.trail"] = loadfile(plugin .. "trail.lua")
package.preload["plugins.ask.edit"] = loadfile(plugin .. "edit.lua")
package.preload["plugins.ask.assign"] = loadfile(plugin .. "assign.lua")
package.preload["plugins.ask.command"] = loadfile(plugin .. "command.lua")
package.preload["plugins.ask.log"] = loadfile(plugin .. "log.lua")
package.preload["plugins.ask.review"] = loadfile(plugin .. "review.lua")
package.preload["plugins.ask"] = loadfile(plugin .. "init.lua")
vim.g.mapleader = " "
vim.o.swapfile = false
local ask = require("plugins.ask")

local root = vim.uv.fs_realpath(fn.tempname():match("(.*)/")) .. "/project"
fn.mkdir(root .. "/.git", "p")
fn.mkdir(root .. "/bin", "p")
local function put(name, lines)
  fn.writefile(lines, root .. "/" .. name)
end
put("a.txt", { "one", "two", "three", "four" })
put("b.txt", { "  alpha", "beta", "beta", "gamma" })
fn.writefile({ "secret" }, root .. "/../outside.txt")

-- Stands in for ask-about: waits as long as the question says, then replies with that question's stops.
put("bin/responder", {
  "#!/bin/sh",
  "req=$(cat)",
  'q=$(printf %s "$req" | jq -r .question)',
  'printf %s "$req" >"$q.req"',
  'sleep "$(cat "$q.wait")"; cat "$q.reply"; exit "$(cat "$q.code")"',
})
fn.setfperm(root .. "/bin/responder", "rwx------")
ask.command = { root .. "/bin/responder" }
local function answer(question, stops, opts)
  opts = opts or {}
  put(question .. ".reply", { type(stops) == "string" and stops or vim.json.encode(stops) })
  put(question .. ".wait", { tostring(opts.wait or 0) })
  put(question .. ".code", { tostring(opts.code or 0) })
end
local function stop(file, line, expected, caption)
  return { file = file, line = line, expected = expected, caption = caption or "because" }
end

local answered, notices = 0, {}
api.nvim_create_autocmd("User", {
  pattern = "AskAnswered",
  callback = function()
    answered = answered + 1
  end,
})
vim.notify = function(text)
  table.insert(notices, text)
end
local function wait(count)
  assert(
    vim.wait(5000, function()
      return answered >= count
    end, 10),
    "no answer within five seconds"
  )
end
local function mark_at(row)
  for _, mark in ipairs(api.nvim_buf_get_extmarks(0, api.nvim_create_namespace("ask"), 0, -1, { details = true })) do
    if mark[2] == row - 1 then
      return mark[4].virt_text[1][1]
    end
  end
end
local function at()
  return fn.fnamemodify(api.nvim_buf_get_name(0), ":t") .. ":" .. fn.line(".")
end

local tests = {}
local function test(name, run)
  table.insert(tests, { name, run })
end

test("the reply leaves cursor, draft, window and tab alone", function()
  answer("q1", { stop("b.txt", 1, "alpha"), stop("b.txt", 4, "gamma") })
  ask.send("ask", 0, 2, 3, "q1")
  assert(mark_at(2) == "… asking")
  vim.cmd("new")
  api.nvim_buf_set_lines(0, 0, -1, false, { "draft" })
  api.nvim_win_set_cursor(0, { 1, 3 })
  local win = api.nvim_get_current_win()
  wait(1)
  assert(api.nvim_get_current_win() == win and fn.col(".") == 4 and #api.nvim_list_tabpages() == 1)
  local request = vim.json.decode(fn.readfile(root .. "/q1.req")[1])
  assert(request.file == "a.txt" and request.first == 2 and vim.deep_equal(request.lines, { "two", "three" }))
end)

test("follow walks the places with captions, and comes back to the draft", function()
  local win = api.nvim_get_current_win()
  ask.follow()
  assert(at() == "b.txt:1", at())
  local captions = api.nvim_buf_get_extmarks(0, api.nvim_create_namespace("ask-trail"), 0, -1, { details = true })
  assert(#captions == 2 and captions[1][4].virt_lines[1][1][1]:match("1/2 because"))
  vim.cmd("lnext")
  assert(at() == "b.txt:4", at())
  vim.cmd("lfirst")
  assert(at() == "a.txt:2", "the question's own place comes first: " .. at())
  ask.follow()
  assert(api.nvim_get_current_win() == win and fn.getline(1) == "draft" and fn.col(".") == 4)
  assert(#api.nvim_list_tabpages() == 1)
  assert(#api.nvim_buf_get_extmarks(fn.bufnr("b.txt"), api.nvim_create_namespace("ask-trail"), 0, -1, {}) == 0)
  vim.cmd("bwipeout!")
  assert(mark_at(2) == "○ 2 places")
end)

test("several questions can be out at once, and each answer lands on its own mark", function()
  answer("slow", { stop("b.txt", 1, "alpha") }, { wait = 0.4 })
  answer("fast", { stop("b.txt", 4, "gamma"), stop("a.txt", 1, "one") })
  ask.send("ask", 0, 1, 1, "slow")
  ask.send("ask", 0, 4, 4, "fast")
  wait(2)
  assert(mark_at(1) == "… asking" and mark_at(4) == "● 2 places")
  api.nvim_buf_set_lines(0, 0, 0, false, { "typed above" })
  wait(3)
  assert(mark_at(2) == "● 1 place" and mark_at(5) == "● 2 places", "marks follow their text")
  api.nvim_win_set_cursor(0, { 5, 0 })
  ask.follow()
  assert(at() == "b.txt:4", "the answer under the cursor wins")
  ask.follow()
end)

test("captions fit a narrow window, and a stop inside a closed fold is opened", function()
  local columns = vim.o.columns
  vim.o.columns = 40
  local trail = require("plugins.ask.trail")
  local long = ("several words that go on "):rep(6)
  assert(trail.open(root, "q", nil, { stop("b.txt", 1, "alpha", long), stop("b.txt", 4, "gamma") }))
  local caption = api.nvim_buf_get_extmarks(0, api.nvim_create_namespace("ask-trail"), 0, 0, { details = true })[1]
  for _, row in ipairs(caption[4].virt_lines) do
    assert(fn.strdisplaywidth(row[1][1]) <= 40, row[1][1])
  end
  vim.wo.foldmethod = "manual"
  vim.cmd("2,4fold")
  vim.cmd("lnext")
  api.nvim_exec_autocmds("CursorMoved", {})
  assert(at() == "b.txt:4" and fn.foldclosed(4) == -1, "still folded")
  trail.close()
  vim.o.columns = columns
end)

test("a moved line is found again; a gone or ambiguous one is never guessed", function()
  put("b.txt", { "new first", "  alpha", "beta", "beta", "gamma" })
  local trail = require("plugins.ask.trail")
  vim.cmd("silent! bwipeout! " .. root .. "/b.txt")
  assert(select(2, trail.locate(root, stop("b.txt", 1, "alpha"))) == 2)
  assert(trail.locate(root, stop("b.txt", 1, "beta")) == nil)
  assert(select(2, trail.locate(root, stop("b.txt", 4, "beta"))) == 4)
  assert(trail.locate(root, stop("b.txt", 1, "delta")) == nil)
  assert(select(2, trail.locate(root, stop("a.txt", 1, "one"))) == 2, "unsaved text counts")
end)

test("a place outside the project is refused", function()
  local trail = require("plugins.ask.trail")
  assert(trail.locate(root, stop("../outside.txt", 1, "secret")) == nil)
  assert(trail.locate(root, stop("missing.txt", 1, "x")) == nil)
  vim.uv.fs_symlink(root .. "/../outside.txt", root .. "/link.txt")
  assert(trail.locate(root, stop("link.txt", 1, "secret")) == nil)
end)

test("a failure waits like an answer and says why", function()
  answer("bad", "not json", { code = 1 })
  api.nvim_win_set_cursor(0, { 1, 0 })
  ask.send("ask", 0, 1, 1, "bad")
  wait(4)
  assert(mark_at(1) == "✗ ask failed")
  ask.follow()
  assert(notices[#notices]:match("^ask failed: bad"))
  assert(mark_at(1) == nil)
  ask.command = { root .. "/bin/none" }
  ask.send("ask", 0, 1, 1, "gone")
  assert(mark_at(1) == "✗ ask failed", "a missing command is a failure, not an error")
  ask.dismiss()
end)

test("a dropped question leaves no mark and its late answer is ignored", function()
  ask.command = { root .. "/bin/responder" }
  answer("late", { stop("b.txt", 5, "gamma") }, { wait = 0.2 })
  local before = answered
  ask.send("ask", 0, 1, 1, "late")
  ask.dismiss()
  vim.wait(500)
  assert(answered == before and mark_at(1) == nil)
end)

test("where questions share a place, the unread answer comes first", function()
  ask.command = { root .. "/bin/responder" }
  answer("first", { stop("b.txt", 5, "gamma") })
  answer("second", { stop("b.txt", 2, "alpha") })
  local before = answered
  ask.send("ask", 0, 1, 1, "first")
  wait(before + 1)
  ask.follow()
  ask.follow()
  ask.send("ask", 0, 1, 1, "second")
  wait(before + 2)
  ask.follow()
  assert(at() == "b.txt:2", at())
  ask.follow()
end)

test("the motion key asks about what the motion covers", function()
  answer("motion", { stop("b.txt", 5, "gamma") })
  vim.ui.input = function(_, done)
    done("motion")
  end
  api.nvim_win_set_cursor(0, { 2, 0 })
  local before = answered
  api.nvim_feedkeys(" kj", "xm", false)
  wait(before + 1)
  local request = vim.json.decode(fn.readfile(root .. "/motion.req")[1])
  assert(request.first == 2 and request.last == 3, vim.inspect(request))
end)

-- Edits. Each test starts from a fresh file, with the reply for "e" set by the caller.
local function editing(lines, edits, opts)
  put("e.txt", lines)
  vim.cmd("silent edit! " .. root .. "/e.txt")
  api.nvim_win_set_cursor(0, { 1, 0 })
  answer("e", { edits = edits, note = opts and opts.note or "" }, opts)
  local before = answered
  ask.send("edit", 0, 1, 1, "e")
  return function()
    wait(before + 1)
  end
end
local function buffer()
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "|")
end
local two =
  { { old = "two\nthree", new = "2\n2.5\n3", caption = "numbers" }, { old = "five", new = "", caption = "gone" } }
local five = { "one", "two", "three", "four", "five" }

test("an edit next to your unsaved work stays unsaved, and u takes back all of it and nothing else", function()
  local done = editing(five, two)
  api.nvim_buf_set_text(0, 0, 0, 0, 3, { "ONE" })
  done()
  assert(buffer() == "ONE|2|2.5|3|four|", buffer())
  assert(mark_at(1) == "● 2 changes")
  assert(table.concat(fn.readfile(root .. "/e.txt"), "|") == "one|two|three|four|five")
  local request = vim.json.decode(fn.readfile(root .. "/e.req")[1])
  assert(request.text == "one\ntwo\nthree\nfour\nfive")
  vim.cmd("silent undo")
  assert(buffer() == "ONE|two|three|four|five", buffer())
end)

test("an edit to a saved file is saved too, and so is taking it back", function()
  local function disk()
    return table.concat(fn.readfile(root .. "/e.txt"), "|")
  end
  editing(five, two)()
  assert(disk() == "one|2|2.5|3|four|" and not vim.bo.modified, disk())
  ask.revert()
  assert(disk() == table.concat(five, "|") and not vim.bo.modified, disk())
end)

test("one edit at a time per file, any number of files, and the count shows them", function()
  editing(five, two, { wait = 0.3 })
  local sent = answered
  ask.send("edit", 0, 1, 1, "e")
  assert(notices[#notices]:match("one at a time"))
  put("f.txt", { "five", "two", "three" })
  vim.cmd("silent edit " .. root .. "/f.txt")
  ask.send("edit", 0, 1, 1, "e")
  assert(ask.status():match("…2"), ask.status())
  wait(sent + 2)
  assert(buffer() == "|2|2.5|3", buffer())
  assert(not ask.status():match("…"), ask.status())
  vim.cmd("silent buffer e.txt")
  assert(buffer() == "one|2|2.5|3|four|", "the other file was edited while hidden")
  vim.wait(100)
  assert(answered == sent + 2, "the refused edit never ran")
end)

test("an edit never overwrites text you changed meanwhile, and does nothing by halves", function()
  local done = editing(five, two, { wait = 0.2 })
  api.nvim_buf_set_lines(0, 4, 5, false, { "FIVE" })
  done()
  assert(buffer() == "one|two|three|four|FIVE", buffer())
  assert(mark_at(1) == "✗ edit failed")
  editing({ "same", "same" }, { { old = "same", new = "x", caption = "" } })()
  assert(buffer() == "same|same")
end)

test("an edit can be taken back later, unless you have worked on those lines since", function()
  editing(five, two)()
  api.nvim_buf_set_lines(0, 0, 0, false, { "above" })
  api.nvim_win_set_cursor(0, { 2, 0 })
  ask.revert()
  assert(buffer() == "above|one|two|three|four|five", buffer())
  assert(mark_at(2) == nil)
  editing(five, two)()
  api.nvim_buf_set_lines(0, 1, 2, false, { "mine" })
  ask.revert()
  assert(buffer() == "one|mine|2.5|3|four|", buffer())
end)

test("following an edit walks its unsaved changes with the reasons", function()
  editing(five, { two[1], { old = "four", new = "4", caption = "digit" } })()
  ask.follow()
  assert(at() == "e.txt:2", at())
  vim.cmd("lnext")
  assert(at() == "e.txt:5" and fn.getloclist(0)[3].text:match("digit"), at())
  ask.follow()
  assert(#api.nvim_list_tabpages() == 1 and mark_at(1) == "○ 2 changes")
end)

test("an edit waits while you are typing in that file", function()
  local done = editing(five, two)
  local mode = api.nvim_get_mode
  api.nvim_get_mode = function()
    return { mode = "i" }
  end
  vim.wait(1000, function()
    return (mark_at(1) or ""):match("waiting") ~= nil
  end, 10)
  assert(buffer() == table.concat(five, "|") and mark_at(1):match("waiting for normal mode"))
  api.nvim_get_mode = mode
  api.nvim_exec_autocmds("ModeChanged", { pattern = "i:n" })
  done()
  assert(buffer() == "one|2|2.5|3|four|", buffer())
end)

test("an empty edit breaks an action into steps, and they wait for your save, which gives them ids", function()
  local input, asked = vim.ui.input, nil
  vim.ui.input = function(opts, done)
    asked = opts.prompt
    done("")
  end
  local usual = "Break this into steps, one for each commit, in the repository it belongs to."
  put("s.actions", { "[ ] Whole" })
  answer(usual, { edits = { { old = "Whole", new = "Whole ~\n    >[ ] One +core", caption = "" } }, note = "" })
  vim.cmd("silent edit! " .. root .. "/s.actions")
  vim.bo.filetype = "actions"
  local before = answered
  vim.cmd.normal(" R")
  wait(before + 1)
  assert(asked:match("break into steps") and buffer() == "[ ] Whole ~|    >[ ] One +core", buffer())
  assert(vim.bo.modified and #fn.readfile(root .. "/s.actions") == 1, "it was saved without ids")
  vim.cmd("silent undo")
  assert(buffer() == "[ ] Whole")
  vim.cmd("silent edit! " .. root .. "/e.txt")
  ask.edit_operator()
  assert(answered == before + 1 and asked == "Edit: ", "anywhere else an empty edit does nothing")
  vim.ui.input = input
end)

test("an edit that doesn't fit in one file says so and changes nothing", function()
  editing(five, {}, { note = "b.txt has to change too" })()
  ask.follow()
  assert(notices[#notices]:match("b.txt has to change too") and buffer() == table.concat(five, "|"))
end)

-- Assign, with a stand-in for ~/.local/bin/assign that keeps its state in files. The real one: assign-test.sh.
local assigning = require("plugins.ask.assign")
local uuid = "01a2a1d2-6cbe-71c9-b988-0563abfc3c43"
package.preload["clearhead.actions"] = function()
  return {
    id_under_cursor = function()
      local id = api.nvim_get_current_line():match("#([%x-]+)")
      return id and "urn:uuid:" .. id
    end,
  }
end
put("bin/assign", {
  "#!/bin/sh",
  'cd "$(dirname "$0")/.." && echo "$*" >>assign.log',
  "case $1 in",
  "list) cat assign.list ;;",
  'next) cat assign.next 2>/dev/null || echo \'{"state":"none"}\' ;;',
  "start) sed -i 's/^\\[ \\]/[-]/' x.actions; echo id1 ;;",
  'wait) while [ ! -s "assign.reply" ]; do sleep 0.02; done; cat assign.reply ;;',
  'sessions) cat assign.sessions 2>/dev/null || printf \'[{"path":"%s","said":null}]\' "$PWD/session.jsonl" ;;',
  "steer) cat assign.refusal >&2; [ ! -s assign.refusal ] ;;",
  "accept) cat assign.refusal >&2; [ ! -s assign.refusal ] ;;",
  "esac",
})
fn.setfperm(root .. "/bin/assign", "rwx------")
assigning.command = { root .. "/bin/assign" }
local git = vim
  .system({
    "sh",
    "-c",
    [[
  mkdir code && cd code && git init -q . && echo one >f && git add f &&
  git -c user.name=t -c user.email=t@t commit -qm first && echo two >f &&
  git -c user.name=t -c user.email=t@t commit -qam 'feat: two' && git rev-parse HEAD]],
  }, { cwd = root, text = true })
  :wait()
local made = vim.trim(git.stdout)
local ready = vim.json.encode({
  state = "ready",
  commit = made,
  subject = "feat: two",
  commits = { { path = ".", repo = root .. "/code", commit = made, subject = "feat: two" } },
  note = "I couldn't run the tests",
  actions = {
    { id = "1", name = "Do it", depth = 0, done = false },
    { id = "2", name = "Part", depth = 1, done = true },
  },
})

put(".gitmodules", { '[submodule "code"]', "  path = code" })
local select = vim.ui.select
local picked = "code"
local function assigned(reply, listed)
  vim.ui.select = function(items, opts, choose)
    if opts.prompt:match("^Assign") then
      assert(vim.list_contains(items, picked))
      return choose(picked)
    end
    return select(items, opts, choose)
  end
  vim.cmd("silent! %bwipeout!")
  put("x.actions", { "[ ] Something else #01a2a1d2-0000-7000-8000-000000000000", "[ ] Do it =do-it !2 #" .. uuid })
  put("assign.list", { listed or "[]" })
  put("assign.log", {})
  fn.writefile({}, root .. "/assign.refusal")
  fn.delete(root .. "/assign.sessions")
  fn.delete(root .. "/assign.next")
  put("assign.reply", { reply })
  if reply == "" then
    fn.writefile({}, root .. "/assign.reply")
  end
  vim.cmd.edit(root .. "/x.actions")
  vim.bo.filetype = "actions"
  vim.bo.autoread = true
  api.nvim_win_set_cursor(0, { 2, 0 })
end
local function until_mark(want)
  local ok = vim.wait(5000, function()
    return mark_at(2) == want
  end, 10)
  assert(ok, ("wanted %s, got %s"):format(want, tostring(mark_at(2))))
end
local function logged(want)
  return vim.wait(5000, function()
    return vim.list_contains(fn.readfile(root .. "/assign.log"), want)
  end, 10)
end
local choice = 1
fn.confirm = function()
  return choice
end

test("an assigned action keeps its mark while its file is rewritten, and ends in a commit to read", function()
  assigned("")
  ask.assign()
  until_mark("… working")
  assert(logged("start urn:uuid:" .. uuid .. " " .. root .. "/code"), "started")
  assert(
    vim.wait(5000, function()
      return api.nvim_get_current_line():match("^%[%-%]") ~= nil
    end, 10),
    "the action shows as in progress"
  )
  until_mark("… working")
  put("assign.reply", { ready })
  until_mark("● 1 commit")
  ask.dismiss()
  assert(notices[#notices]:match("Read it first"), "a commit isn't kept unread")
  ask.follow()
  local text = buffer()
  local report, message, change =
    text:find("I couldn't run the tests", 1, true), text:find("feat: two"), text:find("%+two")
  assert(#api.nvim_list_tabpages() == 2 and report < message and message < change, text)
  assert(text:match("^KEEPING IT COMPLETES %[x%], AND LEAVES %[ %] OPEN||%[ %] Do it|  %[x%] Part||WHAT"), text)
  ask.follow()
  assert(#api.nvim_list_tabpages() == 1 and mark_at(2) == "○ 1 commit")
end)

test("keeping a commit accepts it, and a refusal leaves it to try again", function()
  ask.follow()
  put("assign.refusal", { "you changed the same lines since" })
  ask.dismiss()
  assert(vim.wait(5000, function()
    return notices[#notices]:match("same lines since") ~= nil
  end, 10))
  assert(#api.nvim_list_tabpages() == 2, "still reading it")
  put("assign.refusal", {})
  fn.writefile({}, root .. "/assign.refusal")
  ask.dismiss()
  assert(vim.wait(5000, function()
    return notices[#notices]:match("feat: two") ~= nil
  end, 10))
  assert(#api.nvim_list_tabpages() == 1 and mark_at(2) == nil)
end)

test("work that crosses repositories is given to the whole project, and read and kept as one", function()
  local first =
    vim.trim(vim.system({ "git", "rev-parse", "HEAD^" }, { cwd = root .. "/code", text = true }):wait().stdout)
  local both = vim.json.decode(ready)
  both.commits = {
    { path = "code", repo = root .. "/code", commit = first, subject = "first" },
    { path = "more", repo = root .. "/code/../code", commit = made, subject = "feat: two" },
  }
  picked = "."
  assigned(vim.json.encode(both))
  ask.assign()
  picked = "code"
  assert(logged("start urn:uuid:" .. uuid .. " " .. root), "the project itself")
  until_mark("● 2 commits")
  ask.follow()
  local text = buffer()
  local one, two = text:find("COMMIT 1 OF 2, IN code", 1, true), text:find("COMMIT 2 OF 2, IN code", 1, true)
  assert(one < text:find("%+one") and text:find("%+one") < two and two < text:find("%+two"), text)
  ask.dismiss()
  assert(logged("accept id1"))
  assert(vim.wait(5000, function()
    return #api.nvim_list_tabpages() == 1 and mark_at(2) == nil
  end, 10))
end)

test("a file you have unsaved work in is never changed underneath you", function()
  assigned(ready)
  ask.assign()
  until_mark("● 1 commit")
  vim.cmd("silent badd " .. root .. "/code/f")
  local buf = fn.bufnr(root .. "/code/f")
  fn.bufload(buf)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "mine" })
  local commits = { { repo = root .. "/code", commit = made } }
  assert(vim.deep_equal(assigning.unsaved(commits), { "f" }))
  vim.bo[buf].modified = false
  assert(#assigning.unsaved(commits) == 0)
end)

test("turning a commit down asks first", function()
  choice = 2
  ask.revert()
  assert(mark_at(2) == "● 1 commit" and not vim.list_contains(fn.readfile(root .. "/assign.log"), "drop id1"))
  choice = 1
  ask.revert()
  assert(logged("drop id1"))
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

-- A session as Claude writes it: what it says, one command that works and one that fails, and an edit.
local function session(...)
  local file = assert(io.open(root .. "/session.jsonl", "a"))
  for _, event in ipairs({ ... }) do
    file:write(type(event) == "string" and event or vim.json.encode(event) .. "\n")
  end
  file:close()
end
local function agent(part)
  return { type = "assistant", message = { role = "assistant", content = { part } } }
end
local function result(id, content, failed)
  local part = { type = "tool_result", tool_use_id = id, content = content, is_error = failed }
  return { type = "user", message = { role = "user", content = { part } } }
end
local function shows(want)
  local ok = vim.wait(5000, function()
    return buffer():find(want, 1, true) ~= nil
  end, 10)
  assert(ok, "wanted " .. want .. " in " .. buffer())
end
local function folded()
  local lines, line = {}, 1
  while line <= fn.line("$") do
    table.insert(lines, fn.getline(line))
    line = math.max(line, fn.foldclosedend(line)) + 1
  end
  return table.concat(lines, "|")
end

test("following a running agent shows its log as it grows, and the commit waits for you to ask", function()
  assigned("")
  fn.delete(root .. "/session.jsonl")
  ask.assign()
  assert(logged("wait id1"))
  ask.follow()
  assert(#api.nvim_list_tabpages() == 2 and vim.wo.winbar:match("working"), vim.wo.winbar)
  session(
    agent({ type = "text", text = "Looking at **f**.\n\nThen the rest." }),
    agent({ type = "tool_use", id = "a", name = "Bash", input = { command = "cat f" } }),
    agent({ type = "tool_use", id = "b", name = "Read", input = { file_path = "/srv/job/1/work/g" } })
  )
  shows("(2 commands)")
  session(result("b", "no such file", true), result("a", "one\n```\ntwo"))
  shows("no such file")
  assert(folded():match("Looking at %*%*f%*%*%.||Then the rest%.||▸ Looked around  %(2 commands%)$"), folded())
  vim.wo.foldlevel = 1
  assert(folded():match("%(2 commands%)|  ▸ `cat f`|  ▸ Read g$"), folded())
  vim.wo.foldlevel = 0
  local text = buffer()
  assert(text:find("▸ `cat f`|````|one|```|two|````|  ▸ Read g|```|no such file|```", 1, true), text)
  assert(not vim.bo.modifiable)

  -- At the end you stay at the end; anywhere else you stay where you are. A line half written waits for the rest.
  api.nvim_win_set_cursor(0, { fn.line("$"), 0 })
  local edited = { file_path = "/srv/job/1/work/f", old_string = "one", new_string = "two" }
  local line = vim.json.encode(agent({ type = "tool_use", id = "c", name = "Edit", input = edited })) .. "\n"
  session(line:sub(1, 40))
  vim.wait(700)
  session(line:sub(41))
  shows("-one|+two")
  assert(folded():match("▸ Changed f  %+1 −1$"), folded())
  assert(fn.line(".") == fn.line("$"))
  api.nvim_win_set_cursor(0, { 3, 0 })
  session(agent({ type = "text", text = "All done." }))
  shows("All done.")
  assert(fn.line(".") == 3)

  put("assign.reply", { ready })
  assert(vim.wait(5000, function()
    return vim.wo.winbar:match("finished") ~= nil
  end, 10))
  assert(buffer():match("All done"), "still the log")
  ask.dismiss()
  assert(notices[#notices]:match("Read it first"), "you decide at the commit")
  ask.follow()
  assert(#api.nvim_list_tabpages() == 2 and buffer():match("%+two") and vim.wo.winbar:match("keep it"))
  assert(vim.wo.foldmethod ~= "expr" or not vim.wo.foldexpr:match("ask.log"), "the log's folds stay with the log")
  api.nvim_feedkeys("gl", "xm", false)
  assert(buffer():match("All done") and fn.line(".") == 3, "back in the log, where you were")
  api.nvim_feedkeys("gl", "xm", false)
  assert(buffer():match("%+two"))
  ask.follow()
  assert(#api.nvim_list_tabpages() == 1 and mark_at(2) == "○ 1 commit")
  for _, buf in ipairs(api.nvim_list_bufs()) do
    assert(not api.nvim_buf_get_name(buf):match("^assign:"), "nothing left behind")
  end
  ask.revert()
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

test("the log of a commit is there afterwards, also from pi, and closing the tab by hand is fine", function()
  assigned(ready)
  fn.delete(root .. "/session.jsonl")
  local function pi(message)
    return { type = "message_end", message = message }
  end
  local asked = { type = "toolCall", id = "p", name = "bash", arguments = { command = "cd src; ls\npwd" } }
  local content = { { type = "text", text = "here" } }
  session(
    pi({ role = "user", content = { { type = "text", text = "the brief" } } }),
    pi({ role = "assistant", content = { asked, { type = "text", text = "I looked." } } }),
    pi({ role = "toolResult", toolCallId = "p", content = content, isError = false })
  )
  ask.assign()
  until_mark("● 1 commit")
  ask.follow()
  api.nvim_feedkeys("gl", "xm", false)
  shows("here")
  assert(folded():match("▸ Looked around  %(1 command%)||I looked%.|") and not buffer():match("the brief"), folded())
  vim.cmd.tabclose()
  ask.follow()
  assert(#api.nvim_list_tabpages() == 2 and buffer():match("%+two"))
  ask.revert()
  assert(vim.wait(5000, function()
    return #api.nvim_list_tabpages() == 1 and mark_at(2) == nil
  end, 10))
end)

-- What the log says beside a line: whether it went well.
local function beside(pattern)
  local namespace = api.nvim_get_namespaces()["ask-log"]
  for _, mark in ipairs(api.nvim_buf_get_extmarks(0, namespace, 0, -1, { details = true })) do
    if fn.getline(mark[2] + 1):match(pattern) and mark[4].virt_text then
      return mark[4].virt_text[1][1]
    end
  end
end

test("the log says what each command was for, and claims a pass only where the command shows one", function()
  assigned("")
  fn.delete(root .. "/session.jsonl")
  ask.assign()
  assert(logged("wait id1"))
  ask.follow()
  local function run(id, command, description, output, failed)
    session(
      agent({
        type = "tool_use",
        id = id,
        name = "Bash",
        input = { command = command, description = description },
      }),
      result(id, output or "", failed)
    )
  end
  run("a", "cd src && sed -n 1,20p a.rs 2>/dev/null", "Read the start", "fn main() {}")
  run("b", "grep -n 'x; rm y > z' a.rs lib/b.rs | head", nil, "1:x")
  run("c", "cargo test 2>&1", "Run the tests")
  run("d", "cargo test | tail -5", "Run the tests, briefly", "test result: FAILED")
  run("e", "set -o pipefail; scripts/gate.sh | tail", "Run the gate", "bad", true)
  run("f", "cat a.rs > b.rs", "Copy a")
  run("h", "sleep 5; pgrep -f gate.sh", "Wait for it")
  run("i", "cd lib && timeout 60 sh scripts/gate.sh --fast", "Run it here")
  run("g", "git log -3", "See what came before")
  shows("See what came before")
  vim.wait(500)
  local lines = folded()
  assert(
    lines:find(
      "▸ Looked around: a.rs, b.rs  (2 commands)|▸ Run the tests|▸ Run the tests, briefly|▸ Run the gate|▸ Copy a|▸ Wait for it|▸ Run it here|▸ Looked around",
      1,
      true
    ),
    lines
  )
  assert(buffer():find("```rust|fn main() {}", 1, true), "a file it printed has its own colours")
  assert(buffer():find("```sh|cargo test 2>&1|```", 1, true), "the command is in the fold")
  assert(
    beside("Run the tests$") == "✓ passed"
      and beside("briefly") == nil
      and beside("Wait") == nil
      and beside("here$") == "✓ passed"
      and beside("gate$") == "✗ failed"
  )
  ask.follow()
  ask.revert()
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

test("the log sets what it did apart from what it said, and heads its report when it is done", function()
  assigned("")
  fn.delete(root .. "/session.jsonl")
  ask.assign()
  assert(logged("wait id1"))
  ask.follow()
  local edited = { file_path = "f", old_string = "one", new_string = "two" }
  session(
    agent({ type = "text", text = "On it." }),
    agent({ type = "tool_use", id = "a", name = "Read", input = { file_path = "g" } }),
    agent({ type = "tool_use", id = "b", name = "Edit", input = edited }),
    agent({ type = "tool_use", id = "c", name = "Bash", input = { command = "make", description = "Build it" } }),
    agent({ type = "tool_use", id = "d", name = "Bash", input = { command = "make x", description = "Break it" } }),
    result("d", "bad", true),
    agent({ type = "text", text = "All done." })
  )
  shows("All done.")
  assert(not buffer():find("## Report", 1, true), "it may still go on")
  session({ type = "result", subtype = "success" })
  shows("## Report||All done.")
  assert(not buffer():match("## Report.*## Report"), "one heading")

  local function look(pattern)
    local groups, icon = {}, nil
    local namespace = api.nvim_get_namespaces()["ask-log-paint"]
    for _, mark in ipairs(api.nvim_buf_get_extmarks(0, namespace, 0, -1, { details = true })) do
      if fn.getline(mark[2] + 1):match(pattern) then
        if mark[4].virt_text then
          icon = mark[4].virt_text[1][1]
        else
          table.insert(groups, mark[4].hl_group)
        end
      end
    end
    table.sort(groups)
    return table.concat(groups, " "), icon
  end
  local looked, eye = look("Looked around")
  local changed, pencil = look("Changed f")
  local ran, prompt = look("Build it$")
  assert(looked == "Comment" and changed == "Added Comment Removed" and ran == "Comment", changed)
  assert(eye and pencil and prompt and eye ~= pencil and pencil ~= prompt and eye ~= prompt)
  assert(look("Break it$") == "DiagnosticError")
  assert(look("On it") == "" and look("All done") == "")
  ask.follow()
  ask.revert()
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

local function type_message(text)
  api.nvim_feedkeys(api.nvim_replace_termcodes("i" .. text .. "<CR>", true, true, true), "xm", false)
end

test("you can say something to a running agent, and the log goes on below it", function()
  assigned("")
  fn.delete(root .. "/session.jsonl")
  session(agent({ type = "text", text = "First idea." }))
  ask.assign()
  assert(logged("wait id1"))
  ask.follow()
  shows("First idea.")
  put("assign.refusal", { "too early" })
  type_message("only the LSP")
  assert(logged("steer id1 only the LSP"))
  assert(vim.wait(5000, function()
    return notices[#notices]:match("too early") ~= nil
  end, 10))
  assert(#api.nvim_tabpage_list_wins(0) == 1 and vim.wo.winbar:match("working"), vim.wo.winbar)
  fn.writefile({}, root .. "/assign.refusal")
  put("second.jsonl", { vim.json.encode(agent({ type = "text", text = "Right, only that." })) })
  put("assign.sessions", {
    vim.json.encode({
      { path = root .. "/session.jsonl", said = vim.NIL },
      { path = root .. "/second.jsonl", said = "only the LSP" },
    }),
  })
  type_message("") -- what you wrote is still there
  shows("Right, only that.")
  assert(buffer():find("First idea.|||> **You:** only the LSP|||Right, only that.", 1, true), buffer())
  put("assign.reply", { ready })
  assert(vim.wait(5000, function()
    return vim.wo.winbar:match("finished") ~= nil
  end, 10))
end)

test("asking for a change at the commit goes back to the log, and the next commit is a new one to read", function()
  ask.follow()
  assert(buffer():match("%+two") and vim.wo.winbar:match("ask for a change"))
  fn.writefile({}, root .. "/assign.reply")
  type_message("shorter")
  assert(logged("steer id1 shorter"))
  assert(vim.wait(5000, function()
    return vim.wo.winbar:match("working") ~= nil
  end, 10))
  assert(buffer():match("First idea") and not buffer():match("%+two"))
  ask.dismiss()
  assert(logged("drop id1"))
  assert(vim.wait(5000, function()
    return #api.nvim_list_tabpages() == 1 and mark_at(2) == nil
  end, 10))
end)

test("everything assigned is listed at its action, also in files that aren't open", function()
  local listed = vim.json.encode({
    { id = "id1", action = "urn:uuid:" .. uuid, workspace = root, repo = root .. "/code", state = "working" },
    {
      id = "id2",
      action = "urn:uuid:01a2a1d2-0000-7000-8000-00000000000f",
      workspace = root,
      repo = "/r/other",
      state = "ready",
      commits = 1,
    },
  })
  assigned("", "[]")
  fn.mkdir(root .. "/.clearhead/charters", "p")
  fn.delete(root .. "/.clearhead/charters/plan.md")
  put(
    ".clearhead/charters/next.actions",
    { "[ ] Waits <" .. uuid .. " #01a2a1d2-0000-7000-8000-000000000001", "  >[-] Listed =l #" .. uuid }
  )
  put("assign.list", { listed })
  ask.list()
  assert(vim.wait(5000, function()
    return vim.bo.buftype == "quickfix"
  end, 10))
  local items = fn.getloclist(0)
  assert(#items == 2 and items[1].lnum == 2 and items[1].text == "… working  Listed  (code)", vim.inspect(items))
  assert(items[2].text:match("● 1 commit.*%(other%)"), "one that can't be found is still listed")
  vim.cmd("ll 1")
  assert(at() == "next.actions:2", at())
  vim.cmd.lclose()
  until_mark("… working") -- and there you can follow it, or stop it
  put("assign.list", { "[]" })
  ask.revert()
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
  put("assign.list", { "[]" })
  ask.list()
  assert(vim.wait(5000, function()
    return notices[#notices] == "Nothing is assigned"
  end, 10))
end)

-- Steps of "Something else" on line 1: "Do it" on line 2, then one on line 3.
local whole, third = "urn:uuid:01a2a1d2-0000-7000-8000-000000000000", "01a2a1d2-0000-7000-8000-000000000003"
local function step(id, name, number)
  put("assign.next", {
    vim.json.encode({
      state = "ready",
      step = { id = id, name = name },
      repo = root .. "/code",
      number = number,
      of = 3,
    }),
  })
end
local function steps()
  fn.writefile({ "    >[ ] Then this +code #" .. third }, root .. "/x.actions", "a")
  vim.cmd("silent edit!")
  vim.bo.filetype = "actions"
  api.nvim_win_set_cursor(0, { 1, 0 })
  step(uuid, "Do it", 1)
end

test("a sequential action starts its next step, and keeping that starts the one after", function()
  assigned(ready)
  steps()
  picked = "nothing is asked"
  ask.assign()
  assert(logged(("start urn:uuid:%s %s/code %s"):format(uuid, root, whole)))
  until_mark("● 1 commit")
  assert(vim.list_contains(notices, "Step 1 of 3, in code: Do it"))
  assert(mark_at(1) == nil, "the whole has no mark of its own")
  step(third, "Then this", 2)
  api.nvim_win_set_cursor(0, { 2, 0 })
  ask.follow()
  assert(vim.wo[0].winbar:find("keep it, and start the next step", 1, true), vim.wo[0].winbar)
  ask.dismiss()
  assert(logged(("start urn:uuid:%s %s/code %s"):format(third, root, whole)))
  assert(vim.wait(5000, function()
    return mark_at(3) == "● 1 commit"
  end, 10))
  put("assign.next", { '{"state":"person","note":"yours: Publish"}' })
  api.nvim_win_set_cursor(0, { 3, 0 })
  ask.follow()
  ask.dismiss()
  assert(vim.wait(5000, function()
    return notices[#notices] == "yours: Publish"
  end, 10))
  picked = "code"
end)

test("a step picked up after a restart still goes on to the next, and turning it down doesn't", function()
  local listed = { { id = "id7", action = "urn:uuid:" .. uuid, repo = root .. "/code", chain = whole } }
  assigned(ready, vim.json.encode(listed))
  steps()
  until_mark("● 1 commit")
  step(third, "Then this", 2)
  api.nvim_win_set_cursor(0, { 2, 0 })
  choice = 1
  ask.revert()
  assert(logged("drop id7"))
  vim.wait(300)
  assert(not vim.list_contains(fn.readfile(root .. "/assign.log"), "next " .. whole))
  put("assign.log", {})
  vim.cmd("silent edit!")
  until_mark("● 1 commit")
  api.nvim_win_set_cursor(0, { 2, 0 })
  ask.follow()
  ask.dismiss()
  assert(logged(("start urn:uuid:%s %s/code %s"):format(third, root, whole)))
end)

test("a charter is assigned from its document, and its mark sits on the title", function()
  assigned(ready)
  fn.mkdir(root .. "/.clearhead/charters", "p")
  put(".clearhead/charters/plan.md", { "---", "id: " .. uuid, "alias: plan", "---", "# The plan", "", "Why #1." })
  vim.cmd("silent edit " .. root .. "/.clearhead/charters/plan.md")
  ask.assign()
  assert(logged("start urn:uuid:" .. uuid .. " " .. root .. "/code"))
  assert(vim.wait(5000, function()
    return mark_at(5) == "● 1 commit"
  end, 10))
  api.nvim_win_set_cursor(0, { 5, 0 })
  ask.follow()
  assert(vim.wo.winbar:match("keep it"))
  api.nvim_feedkeys("gl", "xm", false)
  assert(fn.getline(1) == "# The plan")
  ask.revert()
  assert(vim.wait(5000, function()
    return #api.nvim_list_tabpages() == 1 and mark_at(5) == nil
  end, 10))
  put("notes.md", { "---", "id: " .. uuid, "---" })
  vim.cmd("silent edit " .. root .. "/notes.md")
  ask.assign()
  assert(notices[#notices]:match("needs an action"), "only a charter's own document counts")
end)

test("an assigned action isn't hidden in a fold when its file is opened again", function()
  assigned("")
  ask.assign()
  until_mark("… working")
  local folding = api.nvim_create_autocmd("BufWinEnter", {
    pattern = "*.actions",
    callback = vim.schedule_wrap(function()
      vim.wo.foldmethod, vim.wo.foldexpr, vim.wo.foldlevel = "expr", "1", 0
    end),
  })
  for _, leave in ipairs({ "enew", "bdelete", "bwipeout" }) do
    vim.cmd(leave)
    vim.cmd.edit(root .. "/x.actions")
    assert(
      vim.wait(2000, function()
        return vim.wo.foldmethod == "expr" and fn.foldclosed(2) == -1
      end, 10),
      leave
    )
    until_mark("… working")
  end
  api.nvim_del_autocmd(folding)
  vim.wo.foldmethod = "manual"
  api.nvim_win_set_cursor(0, { 2, 0 })
  ask.revert()
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

test("a running agent can be stopped from its log", function()
  assigned("")
  ask.assign()
  assert(logged("wait id1"))
  ask.follow()
  ask.revert()
  assert(logged("drop id1"))
  assert(vim.wait(5000, function()
    return #api.nvim_list_tabpages() == 1 and mark_at(2) == nil
  end, 10))
end)

test("a failed assignment shows its log and why, until you let it go", function()
  assigned(vim.json.encode({ state = "failed", note = "it needs another repository, 100% sure" }))
  ask.assign()
  until_mark("✗ assign failed")
  ask.follow()
  assert(vim.wo.winbar:match("another repository, 100%%%% sure") and buffer():match("^# Do it"), vim.wo.winbar)
  ask.follow()
  assert(#api.nvim_list_tabpages() == 1 and mark_at(2) == "✗ assign failed")
  ask.revert()
  assert(logged("drop id1"))
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

test("an assignment from before Neovim started is picked up when its file opens", function()
  assigned(ready, vim.json.encode({ { id = "id7", action = "urn:uuid:" .. uuid, repo = root .. "/code" } }))
  until_mark("● 1 commit")
  assert(vim.list_contains(fn.readfile(root .. "/assign.log"), "wait id7"))
  ask.revert()
  assert(logged("drop id7"))
  assert(vim.wait(5000, function()
    return mark_at(2) == nil
  end, 10))
end)

test("an action assigned again elsewhere shows the new agent, not how the old one ended", function()
  for _, notice_by in ipairs({ "listing", "reopening" }) do
    assigned(vim.json.encode({ state = "failed", note = "it was stopped" }))
    ask.assign()
    until_mark("✗ assign failed")
    put("assign.reply", { ready })
    put("assign.list", {
      vim.json.encode({
        {
          id = "id8",
          action = "urn:uuid:" .. uuid,
          workspace = root,
          repo = root .. "/code",
          state = "ready",
          commits = 1,
        },
      }),
    })
    if notice_by == "listing" then
      ask.list()
      assert(vim.wait(5000, function()
        return vim.bo.buftype == "quickfix"
      end, 10))
      vim.cmd.lclose()
    else
      vim.cmd.edit()
    end
    until_mark("● 1 commit")
    local log = fn.readfile(root .. "/assign.log")
    assert(vim.list_contains(log, "wait id8") and not vim.list_contains(log, "drop id1"), table.concat(log, ", "))
    ask.revert()
    assert(vim.wait(5000, function()
      return mark_at(2) == nil
    end, 10))
  end
end)

test("ask-about uses the subscription login, never an API key", function()
  local reply = vim.json.encode({ stops = { stop("a.txt", 1, "one") } })
  put(
    "bin/claude",
    { "#!/bin/sh", '[ -z "${ANTHROPIC_API_KEY-}" ] || exit 9', 'echo \'{"structured_output":' .. reply .. "}'" }
  )
  put("bin/codex", {
    "#!/bin/sh",
    '[ -z "${OPENAI_API_KEY-}" ] || exit 9',
    'while [ "$1" != --output-last-message ]; do shift; done',
    "echo '" .. reply .. '\' >"$2"',
  })
  for _, model in ipairs({ "claude", "codex" }) do
    fn.setfperm(root .. "/bin/" .. model, "rwx------")
    local result = vim
      .system({ "sh", here .. "/dot_local/bin/executable_ask-about", model }, {
        stdin = "{}",
        text = true,
        env = { PATH = root .. "/bin:" .. vim.env.PATH, ANTHROPIC_API_KEY = "x", OPENAI_API_KEY = "x" },
      })
      :wait()
    assert(result.code == 0 and vim.json.decode(result.stdout)[1].file == "a.txt", model .. ": " .. result.stderr)
  end
end)

vim.cmd.edit(root .. "/a.txt")
local failed = false
for _, case in ipairs(tests) do
  local ok, err = xpcall(case[2], debug.traceback)
  io.stdout:write((ok and "ok    " or "FAIL  ") .. case[1] .. "\n" .. (ok and "" or err .. "\n"))
  failed = failed or not ok
end
fn.delete(root, "rf")
os.exit(failed and 1 or 0)
