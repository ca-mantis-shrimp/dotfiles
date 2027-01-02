#!/usr/bin/env bash
# Tests for ~/.local/bin/assign: what accepting does to work you haven't committed. Run: .tests/assign-test.sh
# Real git, in throwaway repositories. The sandbox and ClearHead are stubs, so no model runs.
set -uo pipefail
assign=$(cd "$(dirname "$0")/.." && pwd)/dot_local/bin/executable_assign
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=$tmp/gitconfig GIT_CONFIG_NOSYSTEM=1 ASSIGN_STATE=$tmp/state ASSIGN_BRIEF=$tmp/bin/brief
export AGENT_DO=$tmp/do STUB=$tmp LOG=$tmp/log PATH=$tmp/bin:$PATH
git config --global user.name Someone
git config --global user.email someone@example.com
git config --global init.defaultBranch main
mkdir "$tmp/bin"
stub() { { echo '#!/usr/bin/env bash'; cat; } >"$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
stub brief <<<'echo "the brief of $1"'
# Action 1 stands alone. 2 has 3 (done), 4 with 5 under it, and 6; charter "plan" holds 1 and 2.
stub clearhead <<'END'
case "$*" in
"show action urn:uuid:plan"*) exit 1 ;;
"show action"*) ;;
"show charter"*) echo '{"charters": [{"alias": "plan", "id": "9"}]}' ;;
"read actions"*) cat "$STUB/actions.json" ;;
"query raw"*) cat "$STUB/waits" 2>/dev/null || echo '{"results": {"bindings": []}}' ;;
*) echo "clearhead $*" >>"$LOG" ;;
esac
END
jq -n '{actions: [
  {id: "1", name: "one", state: "in_progress", charter: "plan"},
  {id: "2", name: "two", state: "not_started", charter: "plan"},
  {id: "3", name: "three", state: "completed", charter: "plan", parentId: "2"},
  {id: "4", name: "four", state: "not_started", charter: "plan", parentId: "2"},
  {id: "5", name: "five", state: "not_started", charter: "plan", parentId: "4"},
  {id: "6", name: "six", state: "blocked", charter: "plan", parentId: "2"},
  {id: "7", name: "elsewhere", state: "not_started", charter: "other"}]}' >"$tmp/actions.json"
stub agent-stop <<<'echo "agent-stop $*" >>"$LOG"'
# The fields of a real session record (agent-sandbox, 2026-12-31): a good one is "finished" with "ok": true.
stub agent-result <<'END'
n=${1#*/}
if [ "${2-}" != --wait ] && [ -e "$STUB/slow" ]; then echo '{"state": "running"}'; exit 3; fi
while [ -e "$STUB/slow" ] && [ ! -e "$STUB/ended.$n" ] && [ ! -e "$STUB/session.$n" ]; do sleep 0.05; done
jq -n --arg state "$(cat "$STUB/session.$n" 2>/dev/null || cat "$STUB/session")" \
  '{n: 1, state: $state, ok: ($state == "finished"), closing: "my report"} +
    if $state == "finished" then {outcome: $state, exit: 0} else {outcome: "failed:exit:1", exit: 1} end'
[ "$(cat "$STUB/session")" = finished ]
END
stub agent-harvest <<'END'
for at in . $(git submodule --quiet foreach 'echo "$sm_path"'); do
  git -C "$at" fetch -q --no-recurse-submodules "$STUB/clone/$at" "+agent/ws:agent/ws" 2>/dev/null
done
true
END
# Works in a clone of HEAD, like the sandbox, by sourcing $AGENT_DO there.
stub agent-run <<'END'
set -e
if [ "$1" = --in ]; then # said to a session there is already
  [ ! -s "$STUB/refusal" ] || { echo "agent-run > $(cat "$STUB/refusal")" >&2; exit 1; }
  printf '%s\n' "$@" >"$STUB/steered"
  echo stopped >"$STUB/session.1"
  cd "$STUB/clone"
  . "$STUB/then"
  touch "$STUB/ended.2"
  echo ws/2
  exit
fi
# With what it holds, cloned the way agent-sandbox's clone_local does.
from=$PWD
git clone -q "$from" "$STUB/clone"
cd "$STUB/clone"
git submodule -q init
for at in $(git -C "$from" submodule --quiet foreach 'echo "$sm_path"'); do git config "submodule.$at.url" "$from/$at"; done
git -c protocol.file.allow=always submodule -q update
git switch -q -c agent/ws
git submodule -q foreach 'git switch -q -c agent/ws'
while [ "$1" != --prompt ]; do shift; done
cp "$2" "$STUB/prompt"
. "$AGENT_DO"
echo ws/1
END

failures=0 name=
check() { # <what> <expected> <actual>
  [ "$2" = "$3" ] && return
  failures=$((failures + 1))
  printf 'FAIL %s: %s\n  expected: %q\n  actual:   %q\n' "$name" "$1" "$2" "$3"
}
new_repo() { # <name of the case>: ten numbered lines, one other file, one ignored pattern
  name=$1
  rm -rf "$tmp/repo" "$tmp/clone" "$tmp/state" "$tmp"/session.* "$tmp"/ended.* "$tmp/slow" "$tmp/refusal"
  : >"$LOG"
  echo finished >"$tmp/session"
  git init -q "$tmp/repo"
  cd "$tmp/repo" || exit 1
  seq 10 >lines
  echo other >other
  echo '*.ignored' >.gitignore
  git add -A
  git commit -qm first
}
commit_all='git add -A; git commit -qm "feat: the change"'
assigned() { # <what the agent does>: start, and wait for it
  printf '%s\n' "$1" >"$AGENT_DO"
  id=$("$assign" start "urn:uuid:${2:-1}" .) && reply=$("$assign" wait "$id")
}
now() { git rev-parse HEAD; git status --porcelain; git diff; git diff --cached; cat lines other ./*new* 2>/dev/null; true; }
refused() { # <words in the reason>
  local before out
  before=$(now)
  if out=$("$assign" accept "$id" 2>&1); then check "was refused" yes no; fi
  case $out in *"$1"*) ;; *) check reason "$1" "$out" ;; esac
  check "nothing was touched" "$before" "$(now)"
  check "it can still be accepted later" ready "$("$assign" wait "$id" | jq -r .state)"
}

new_repo "a clean checkout"
assigned "sed -i s/^2$/two/ lines; $commit_all"
check state ready "$(jq -r .state <<<"$reply")"
check "its closing report comes with it" "my report" "$(jq -r .note <<<"$reply")"
check "where its session is written" '[{"path":"/runs/ws/transcripts/1.jsonl","said":null}]' "$(AGENT_RUNS=/runs "$assign" sessions "$id")"
check "your checkout waits untouched" "" "$(git status --porcelain)"
check "the line is unchanged until accepted" 2 "$(sed -n 2p lines)"
"$assign" accept "$id" >/dev/null
check "the file" two "$(sed -n 2p lines)"
check "one commit on the branch" "feat: the change/first" "$(git log --format=%s | paste -sd /)"
check "it names the action" "Intent: urn:uuid:1" "$(git log -1 --format='%(trailers:only,unfold)' | head -n 1)"
check "nothing left over" "" "$(git status --porcelain)$(git worktree list | tail -n +2)$(git for-each-ref refs/assign refs/heads/agent)$(ls "$ASSIGN_STATE")"
check "the action" "clearhead update action urn:uuid:1 --state in-progress/clearhead complete action urn:uuid:1" "$(paste -sd / "$LOG")"

new_repo "uncommitted, staged and new files of yours stay as they were"
echo mine >my-new
sed -i 's/^9$/nine/' lines
echo staged >>other
git add other
assigned "sed -i s/^2$/two/ lines; $commit_all"
sed -i 's/^10$/ten/' lines # while it works
"$assign" accept "$id" >/dev/null
check status " M lines/M  other/?? my-new" "$(git status --porcelain | paste -sd /)"
check "both changes are on disk" "two nine ten" "$(sed -n '2p;9p;10p' lines | paste -sd ' ')"
check "the commit has only its change" "1 file changed, 1 insertion(+), 1 deletion(-)" "$(git show --shortstat --format= | sed 's/^ *//')"

new_repo "the agent sees your uncommitted work"
echo mine >my-new
sed -i 's/^9$/nine/' lines
assigned "cp my-new seen-new; sed -n 9p lines >>seen-new; $commit_all"
"$assign" accept "$id" >/dev/null
check seen "mine nine" "$(paste -sd ' ' seen-new)"

new_repo "you changed the same line"
assigned "sed -i s/^2$/two/ lines; $commit_all"
sed -i 's/^2$/zwei/' lines
refused "same lines since: lines"

new_repo "it changed a line you haven't committed"
sed -i 's/^2$/zwei/' lines
assigned "sed -i s/^zwei$/two/ lines; $commit_all"
refused "commit that first"

new_repo "it changed a file git doesn't have yet"
echo mine >my-new
assigned "echo theirs >>my-new; $commit_all"
refused "commit that first"

new_repo "you staged the same line and put it back on disk"
assigned "sed -i s/^2$/two/ lines; $commit_all"
sed -i 's/^2$/zwei/' lines
git add lines
sed -i 's/^zwei$/2/' lines
refused "staged"

new_repo "new, deleted, renamed, executable and binary files"
head -c 300 /dev/urandom >blob
seq 20 30 >name
git add -A
git commit -qm more
assigned "mkdir a; echo new >'a/with space-new'; git rm -q other; git mv name renamed; chmod +x lines; head -c 300 /dev/zero >blob; $commit_all"
"$assign" accept "$id" >/dev/null
check status "" "$(git status --porcelain)"
check "new file" new "$(cat 'a/with space-new')"
check "deleted and renamed" ".gitignore a blob lines renamed" "$(ls -A | grep -vx .git | paste -sd ' ')"
check "executable" yes "$([ -x lines ] && echo yes)"
check "binary" 0 "$(tr -d '\0' <blob | wc -c)"

new_repo "it deleted a file you changed"
assigned "git rm -q other; $commit_all"
echo more >>other
refused "other"

new_repo "you made a file with the same name"
assigned "echo theirs >x-new; $commit_all"
echo mine >x-new
refused "x-new"

new_repo "an ignored file of yours is in the way"
assigned "echo theirs >x-new.ignored; git add -f x-new.ignored; $commit_all"
echo mine >x-new.ignored
refused "in the way"

new_repo "a merge isn't finished"
assigned "sed -i s/^2$/two/ lines; $commit_all"
git switch -qc side && sed -i 's/^5$/a/' lines && git commit -qam side
git switch -q main && sed -i 's/^5$/b/' lines && git commit -qam main
git merge -q side >/dev/null 2>&1
refused "finish a merge"

new_repo "the branch can't move after the files were written"
echo staged >>other
git add other
assigned "sed -i s/^2$/two/ lines; $commit_all"
printf '#!/bin/sh\nexit 1\n' >.git/hooks/reference-transaction
chmod +x .git/hooks/reference-transaction
refused "at the same moment"

new_repo "you committed meanwhile"
assigned "sed -i s/^2$/two/ lines; $commit_all"
echo more >>other
git commit -qam mine
"$assign" accept "$id" >/dev/null
check "on top of yours" "feat: the change/mine/first" "$(git log --format=%s | paste -sd /)"
check status "" "$(git status --porcelain)"

new_repo "several commits become one"
assigned "sed -i s/^2$/two/ lines; git commit -qam 'feat: one'; sed -i s/^3$/three/ lines; git commit -qam 'test: two'"
"$assign" accept "$id" >/dev/null
check "one commit" "feat: one/first" "$(git log --format=%s | paste -sd /)"
check "both messages" 1 "$(git log -1 --format=%B | grep -c 'test: two')"

shown() { jq -r '.actions[] | "\(.depth)\(.name)\(if .done then "+" else "" end)"' <<<"$reply" | paste -sd ' '; }
change="sed -i s/^2$/two/ lines; git commit -qam 'feat: x"
new_repo "an action by itself needs no naming"
assigned "$change'"
check "what it shows" "0one+" "$(shown)"

new_repo "an action with others under it: only what is finished is completed"
assigned "$change

Completes: urn:uuid:5
Completes: #4
Completes: urn:uuid:7'" 2
check "what it shows" "0two 1four+ 2five+ 1six" "$(shown)"
"$assign" accept "$id" >/dev/null 2>"$tmp/said"
check "children first, and the parent stays open" \
  "clearhead update action urn:uuid:2 --state in-progress/clearhead complete action urn:uuid:5/clearhead complete action urn:uuid:4" \
  "$(paste -sd / "$LOG")"
check "it says what is left" "Still open: 2" "$(cat "$tmp/said")"

new_repo "a parent named with something open under it isn't finished"
assigned "$change

Completes: urn:uuid:2
Completes: urn:uuid:4'" 2
check "what it shows" "0two 1four 2five 1six" "$(shown)"

new_repo "nothing named, nothing completed"
assigned "$change'" 2
check "what it shows" "0two 1four 2five 1six" "$(shown)"

new_repo "several commits, everything named"
assigned "$change

Completes: urn:uuid:5
Completes: urn:uuid:4'; sed -i s/^3$/three/ lines; git commit -qam 'feat: y

Completes: urn:uuid:6
Completes: urn:uuid:2'" 2
check "what it shows" "0two+ 1four+ 2five+ 1six+" "$(shown)"

new_repo "a charter brings all its open actions, and is never completed itself"
assigned "$change

Completes: urn:uuid:1'" plan
check "what it shows" "0one+ 0two 1four 2five 1six" "$(shown)"
"$assign" accept "$id" >/dev/null 2>&1
check "the actions" "clearhead complete action urn:uuid:1" "$(paste -sd / "$LOG")"
check "the brief says what it is" 1 "$(grep -c "is a ClearHead charter" "$tmp/prompt")"

new_repo "saying something to a running agent: only what comes after it is the result"
touch "$tmp/slow"
echo : >"$AGENT_DO"
id=$("$assign" start urn:uuid:1 .)
"$assign" wait "$id" >"$tmp/waited" &
sleep 0.3
echo "sed -i s/^3$/three/ lines; $commit_all" >"$tmp/then"
"$assign" steer "$id" "only line 3"
wait $!
check "the one waiting gets the new commit" ready "$(jq -r .state "$tmp/waited")"
check "how it is told" "--in/ws/--continue/--prompt/only line 3" "$(head -n 5 "$tmp/steered" | paste -sd /)"
check "both sessions, and what was said" \
  '[{"path":"/runs/ws/transcripts/1.jsonl","said":null},{"path":"/runs/ws/transcripts/2.jsonl","said":"only line 3"}]' \
  "$(AGENT_RUNS=/runs "$assign" sessions "$id")"
"$assign" accept "$id" >/dev/null
check "the file" three "$(sed -n 3p lines)"

new_repo "saying something about a finished commit replaces it"
assigned "sed -i s/^2$/two/ lines; $commit_all"
echo "sed -i s/^two$/zwei/ lines; git commit -qa --amend -m 'feat: better'" >"$tmp/then"
"$assign" steer "$id" "in German"
check "there is no commit to keep until it is done" "there is no commit to accept" "$("$assign" accept "$id" 2>&1)"
check "the new one" "ready feat: better" "$("$assign" wait "$id" | jq -r '.state + " " + .subject')"
"$assign" accept "$id" >/dev/null
check "one commit" "feat: better/first" "$(git log --format=%s | paste -sd /)"
check "the file" zwei "$(sed -n 2p lines)"

new_repo "when it can't be told, nothing changes"
assigned "sed -i s/^2$/two/ lines; $commit_all"
echo "it is too early" >"$tmp/refusal"
check "says why" "it is too early" "$("$assign" steer "$id" "hello" 2>&1)"
check "nothing to say" "say what?" "$("$assign" steer "$id" " " 2>&1)"
check "the commit is still there" "ready" "$("$assign" wait "$id" | jq -r .state)"
"$assign" accept "$id" >/dev/null
check "the file" two "$(sed -n 2p lines)"

new_repo "turning a charter down changes no action"
assigned "$change'" plan
"$assign" drop "$id"
check "the actions" "" "$(cat "$LOG")"

new_repo "it is told when it starts from work you haven't committed"
assigned :
check "clean" 0 "$(grep -c "isn't committed yet" "$tmp/prompt")"
"$assign" drop "$id"
rm -rf "$tmp/clone"
echo mine >>other
assigned :
check "with work" 1 "$(grep -c "isn't committed yet" "$tmp/prompt")"

new_repo "it changed nothing"
assigned :
check reply 'failed my report' "$(jq -r '.state + " " + .note' <<<"$reply")"

new_repo "the session failed after a commit"
echo failed >"$tmp/session"
assigned "sed -i s/^2$/two/ lines; $commit_all"
check state failed "$(jq -r .state <<<"$reply")"
check "accept is refused" "there is no commit to accept" "$("$assign" accept "$id" 2>&1)"

new_repo "the list knows how it ended when nobody waited"
listed() { "$assign" list | jq -r '.[].state'; }
printf '%s\n' "sed -i s/^2$/two/ lines; $commit_all" >"$AGENT_DO"
touch "$tmp/slow"
id=$("$assign" start urn:uuid:1 .)
check "while it works" working "$(listed)"
rm "$tmp/slow"
check "once it ended" ready "$(listed)"
"$assign" accept "$id" >/dev/null
check "it can be accepted" two "$(sed -n 2p lines)"
rm -rf "$tmp/clone"
echo "sed -i s/^3$/three/ lines; $commit_all" >"$AGENT_DO"
"$assign" start urn:uuid:1 . >/dev/null
echo failed >"$tmp/session"
check "when it failed" failed "$(listed)"

new_repo "dropping"
assigned "sed -i s/^2$/two/ lines; $commit_all"
check "one at a time" "repo already has an assignment: accept or drop it first" "$("$assign" start urn:uuid:2 . 2>&1)"
check listed "urn:uuid:1 ready" "$("$assign" list | jq -r '.[] | .action + " " + .state')"
"$assign" drop "$id"
check "nothing left over" "[]" "$("$assign" list)$(git worktree list | tail -n +2)$(git for-each-ref refs/assign refs/heads/agent)$(git status --porcelain)"
check "the action" "clearhead update action urn:uuid:1 --state not-started" "$(tail -n 1 "$LOG")"
: >"$LOG"
check "dropping it again is fine, and changes nothing" "0" "$("$assign" drop "$id" 2>&1; echo $?)$(cat "$LOG")"
check "dropping nothing is a mistake" 1 "$("$assign" drop >/dev/null 2>&1; echo $?)"

# A feature that crosses repositories: "repo" holds core, nvim and spec.
new_family() {
  new_repo "$1"
  local one
  for one in core nvim spec; do
    rm -rf "${tmp:?}/$one"
    git init -q "$tmp/$one"
    (cd "$tmp/$one" && seq 10 >lines && git add -A && git commit -qm "$one first")
    git -c protocol.file.allow=always submodule --quiet add "$tmp/$one" "$one"
  done
  git commit -qm "hold three"
}
everywhere() { local at; for at in . core nvim spec; do (cd "$at" && "$@"); done; }
all_now() { everywhere now; }
pins() { git ls-tree "${1:-HEAD}" core nvim spec | awk '{print $3}' | paste -sd ' '; }
tips() { git rev-parse HEAD:core >/dev/null; for at in core nvim spec; do git -C "$at" rev-parse HEAD; done | paste -sd ' '; }
in_two="(cd core; sed -i s/^2$/two/ lines; git commit -qam 'feat: core part')
(cd nvim; sed -i s/^3$/three/ lines; git commit -qam 'feat: nvim part')"
subjects() { git -C "$1" log --format=%s | paste -sd /; }
nothing_left() {
  check "nothing left over" "" "$(everywhere git for-each-ref refs/assign refs/heads/agent)$(ls "$ASSIGN_STATE")$(everywhere git worktree list | grep -F "$ASSIGN_STATE")"
}

new_family "one commit in each repository it changed, and the pins move with them"
assigned "$in_two
git add -A; git commit -qm 'feat: both

Completes: urn:uuid:1'"
check "the commits" "core:feat: core part nvim:feat: nvim part .:feat: both" "$(jq -r '.commits[] | "\(.path):\(.subject)"' <<<"$reply" | paste -sd ' ')"
check "what it completes" "0one+" "$(shown)"
check "it is told what is there" 1 "$(grep -c "this one holds core nvim spec" "$tmp/prompt")"
check "listed" "ready 3" "$("$assign" list | jq -r '.[] | "\(.state) \(.commits)"')"
check "your checkouts wait untouched" "" "$(everywhere git status --porcelain)"
"$assign" accept "$id" >/dev/null
check core "two/feat: core part/core first" "$(sed -n 2p core/lines)/$(subjects core)"
check nvim "three/feat: nvim part/nvim first" "$(sed -n 3p nvim/lines)/$(subjects nvim)"
check "spec has nothing new" "spec first" "$(subjects spec)"
check "itself" "feat: both/hold three/first" "$(subjects .)"
check "it pins what is there" "$(tips)" "$(pins)"
check "everything is clean" "" "$(everywhere git status --porcelain)"
check "each names the action" 3 "$(for at in . core nvim; do git -C "$at" log -1 --format='%(trailers:key=Intent)'; done | grep -c "urn:uuid:1")"
check "the branches moved, not a loose HEAD" "main main main main" "$(everywhere git branch --show-current | paste -sd ' ')"
nothing_left

new_family "it forgot the pins"
assigned "$in_two"
"$assign" accept "$id" >/dev/null
check "they move all the same" "$(tips)" "$(pins)"
check "what that commit says" "chore(pins): move core nvim" "$(git log -1 --format=%s)"
check "everything is clean" "" "$(everywhere git status --porcelain)"

new_family "only its own files"
assigned "sed -i s/^2$/two/ lines; git commit -qam 'docs: here'"
"$assign" accept "$id" >/dev/null
check "one commit" "docs: here/hold three/first" "$(subjects .)"
check "the others" "core first nvim first spec first" "$(subjects core) $(subjects nvim) $(subjects spec)"

new_family "your own work in them stays as it was, and is there for the agent"
echo mine >>nvim/lines
echo mine >spec/my-new
(cd core && echo staged >staged && git add staged)
echo mine >>other
(cd spec && git commit -q --allow-empty -m "mine, not pinned")
old=$(git rev-parse HEAD:spec)
assigned "tail -n 1 nvim/lines >core/seen; cat core/staged spec/my-new other >>core/seen; (cd core; git add -A; git commit -qm 'feat: seen')"
check "it is told which" 1 "$(grep -c "start from in core nvim spec repo is a snapshot" "$tmp/prompt")"
"$assign" accept "$id" >/dev/null
check seen "mine staged mine other mine" "$(paste -sd ' ' core/seen)"
check "core" "A  staged" "$(git -C core status --porcelain)"
check "nvim" " M lines" "$(git -C nvim status --porcelain)"
check "spec" "?? my-new" "$(git -C spec status --porcelain)"
check "itself: your file, and the pin you hadn't moved" "$old  M core/ M nvim/ M other/ M spec" "$(git rev-parse HEAD:spec) $(git status --porcelain | paste -sd /)"
check "only the pin of what it changed moved" "core" "$(git show --format= --name-only)"

new_family "you committed in one of them meanwhile"
assigned "$in_two"
(cd core && sed -i 's/^9$/nine/' lines && git commit -qam mine)
"$assign" accept "$id" >/dev/null
check "on top of yours" "feat: core part/mine/core first" "$(subjects core)"
check "both" "two nine" "$(sed -n '2p;9p' core/lines | paste -sd ' ')"
check "pinned" "$(tips)" "$(pins)"

new_family "when it doesn't fit one of them, none is touched"
assigned "$in_two"
sed -i 's/^3$/drei/' nvim/lines
before=$(all_now)
check "it says where" "nvim: you changed the same lines since: lines. Nothing was changed" "$("$assign" accept "$id" 2>&1)"
check "nothing was touched" "$before" "$(all_now)"
git -C nvim checkout -q lines
"$assign" accept "$id" >/dev/null
check "it can still be accepted later" "two three" "$(sed -n 2p core/lines) $(sed -n 3p nvim/lines)"

new_family "the last one can't move after the others did"
echo mine >>core/lines
echo staged >nvim/staged
git -C nvim add staged
assigned "$in_two"
printf '#!/bin/sh\n[ "$1" != prepared ] || ! grep -q refs/heads/main\n' >.git/hooks/reference-transaction
chmod +x .git/hooks/reference-transaction
before=$(all_now)
out=$("$assign" accept "$id" 2>&1)
check "it says so" "Nothing was changed, try again" "$(grep -o "Nothing was changed, try again" <<<"$out")"
check "the others are taken back" "$before" "$(all_now)"
rm .git/hooks/reference-transaction
"$assign" accept "$id" >/dev/null
check "trying again works" "$(tips)" "$(pins)"

new_family "an assignment to one of them and one to all don't overlap"
assigned "$in_two"
check "one of them" "core already has an assignment: accept or drop it first" "$(cd core && "$assign" start urn:uuid:2 . 2>&1)"
"$assign" drop "$id"
nothing_left
rm -rf "$tmp/clone"
(cd core && assigned "sed -i s/^2$/two/ lines; $commit_all" 2 && echo "$id" >"$tmp/id")
check "all of them" "core already has an assignment: accept or drop it first" "$("$assign" start urn:uuid:1 . 2>&1)"
"$assign" accept "$(cat "$tmp/id")" >/dev/null
check "one of them alone leaves the pin to you" " M core" "$(git status --porcelain)"

new_family "one of them is on no branch"
git -C core checkout -q --detach
check refused "core is on no branch, so a commit there would get lost" "$("$assign" start urn:uuid:1 . 2>&1)"

new_family "one of them isn't checked out"
git submodule --quiet deinit -f spec
check refused "a repository in repo isn't checked out: git submodule update --init" "$("$assign" start urn:uuid:1 . 2>&1)"

# A sequential action whose steps each name the repository they are for.
steps() { # <jq that changes the steps>
  jq -n "{actions: ([
    {id: \"p\", name: \"all of it\", state: \"not_started\", sequentialChildren: true},
    {id: \"s1\", name: \"decide\", state: \"completed\", parentId: \"p\", contexts: [\"human\"]},
    {id: \"s2\", name: \"write it down\", state: \"not_started\", parentId: \"p\", contexts: [\"spec\", \"deep\"]},
    {id: \"s3\", name: \"publish\", state: \"not_started\", parentId: \"p\", contexts: [\"human\", \"spec\"]},
    {id: \"s4\", name: \"build it\", state: \"not_started\", parentId: \"p\", contexts: [\"core\"]}] | ${1:-.})}" >"$tmp/steps.json"
  sed -i "s/actions.json/steps.json/" "$tmp/bin/clearhead"
}
next() { "$assign" next "urn:uuid:${1:-p}" | jq -r "$2"; }

new_family "the next step of a sequential action, in the repository it names"
steps
check "which, and where" "ready s2 write it down $tmp/repo/spec 2 4" \
  "$(next p '"\(.state) \(.step.id) \(.step.name) \(.repo) \(.number) \(.of)"')"
steps '(.[2].state = "completed")'
check "a person's step is theirs, also when it names a repository" "person s3 null yours: publish" "$(next p '"\(.state) \(.step.id) \(.repo) \(.note)"')"
steps '(.[2].state = "in_progress")'
check "one that is under way isn't started twice" "stopped write it down is already in progress" "$(next p '"\(.state) \(.note)"')"
steps '(.[2].state = "blocked")'
check "a blocked one holds back the rest" "stopped write it down is blocked" "$(next p '"\(.state) \(.note)"')"
steps '(.[2].contexts = ["deep"])'
check "one without a repository" "stopped write it down names no repository (+core, +nvim, +repo, +spec)" "$(next p '"\(.state) \(.note)"')"
steps '(.[2].contexts = ["core", "spec"])'
check "one with two" "stopped write it down names more than one repository: core, spec" "$(next p '"\(.state) \(.note)"')"
steps 'map(if .id == "p" then . else .state = "completed" end)'
check "the end" "finished every step of it is done: all of it" "$(next p '"\(.state) \(.note)"')"
steps '(.[0].sequentialChildren = false)'
check "not sequential: one agent gets all of it, as before" none "$(next p .state)"
steps 'map(.contexts = null)'
check "no step names a repository: the same" none "$(next p .state)"
steps
check "an action with nothing under it" none "$(next s4 .state)"
check "an action that isn't there" "no action urn:uuid:zz" "$("$assign" next urn:uuid:zz 2>&1)"
check "it changes nothing" "" "$(cat "$LOG")$(ls "$ASSIGN_STATE" 2>/dev/null)"

new_repo "the same in a repository that holds no others"
steps '(.[2].contexts = ["repo"])'
check "which, and where" "ready $tmp/repo" "$(next p '"\(.state) \(.repo)"')"

new_family "a step remembers what it is a step of"
steps
echo "sed -i s/^2$/two/ lines; $commit_all" >"$AGENT_DO"
id=$("$assign" start urn:uuid:s2 spec urn:uuid:p)
check listed "urn:uuid:s2 urn:uuid:p" "$("$assign" list | jq -r '.[] | .action + " " + .chain')"
"$assign" wait "$id" >/dev/null
"$assign" accept "$id" >/dev/null
check "only the step is completed" "clearhead update action urn:uuid:s2 --state in-progress/clearhead complete action urn:uuid:s2" "$(paste -sd / "$LOG")"
rm -rf "$tmp/clone"
id=$("$assign" start urn:uuid:s4 core)
check "assigned by itself it is no step" null "$("$assign" list | jq -r '.[].chain')"
"$assign" drop "$id"
sed -i "s/steps.json/actions.json/" "$tmp/bin/clearhead"

new_repo "an action that waits for another isn't started"
echo '{"results": {"bindings": [{"name": {"value": "decide"}}, {"name": {"value": "publish"}}]}}' >"$tmp/waits"
check refused "that waits for: decide, publish" "$("$assign" start urn:uuid:1 . 2>&1)"
check "nothing left over" "" "$(ls "$ASSIGN_STATE" 2>/dev/null)$(git worktree list | tail -n +2)$(cat "$LOG")"
echo broken >"$tmp/waits"
check "when that can't be told, it isn't started either" "can't tell what that waits for" "$("$assign" start urn:uuid:1 . 2>&1 | tail -n 1)"
rm "$tmp/waits"

new_repo "the agent can't start"
echo false >"$AGENT_DO"
"$assign" start urn:uuid:1 . >/dev/null 2>&1 && check "start fails" yes no
check "nothing left over" "" "$(ls "$ASSIGN_STATE")$(git worktree list | tail -n +2)$(cat "$LOG")"

[ "$failures" = 0 ] && echo "all passed" || { echo "$failures failed"; exit 1; }
