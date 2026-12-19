#!/usr/bin/env bash
#
# refresh-pr.tests.sh — standalone test matrix for refresh-pr.sh.
#
# The script's job is bringing one pull request level with main: merging, starting the agent only
# on a conflict, and pushing only a result its own check accepts, over a head that has not moved.
# Every case runs against a throwaway bare repository standing in for origin, with one clone for
# the unprivileged `merge` mode and another for the credentialed `push` mode, so git is real and
# nothing leaves the temp directory. `claude` and `gh` are stubs first on PATH: the stub claude
# runs the case's agent.sh in the checkout and replies with the case's verdict, and the stub gh
# answers `pr view`, keeps the last `pr comment` body and counts them. The stub git moves the
# branch on origin just before a push where there is a `race` file, fails the call a `git-fail`
# file names, and fails a push after it lands where there is a `push-lands` file.
#
#   Usage:  bash chain/refresh-pr.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$HERE/refresh-pr.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
export GH_REPO=elsewhere/other
export GIT_AUTHOR_NAME=refresh-tests GIT_AUTHOR_EMAIL=refresh-tests@example.invalid
export GIT_COMMITTER_NAME=refresh-tests GIT_COMMITTER_EMAIL=refresh-tests@example.invalid
export GIT_CONFIG_GLOBAL="$SB/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[init]\n\tdefaultBranch = main\n[commit]\n\tgpgsign = false\n' > "$SB/gitconfig"
REAL_GIT="$(command -v git)"
export REAL_GIT

mkdir -p "$SB/bin"
cat > "$SB/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_DIR/claude-args"
echo call >> "$STUB_DIR/claude-calls"
[ ! -f "$STUB_DIR/agent.sh" ] || bash "$STUB_DIR/agent.sh" >/dev/null 2>&1
if [ -f "$STUB_DIR/reply.json" ]; then
  reply=$(cat "$STUB_DIR/reply.json")
else
  report=$(cat "$STUB_DIR/report" 2>/dev/null)
  report=${report//__HEAD__/$(git rev-parse HEAD)}
  reply=$(jq -n --arg r "$report" '{type: "result", is_error: false, result: $r, total_cost_usd: 0.5}')
fi
# As claude does: with --verbose the reply is the whole session, opening on an init message that names
# the model the session ran on; without it, or with no model file to name one, the reply as it is.
if [ -f "$STUB_DIR/model" ] && [[ " $* " == *" --verbose "* ]]; then
  jq -c --arg m "$(cat "$STUB_DIR/model")" '[{type: "system", subtype: "init", model: $m, cwd: "/home/runner"},
    {type: "user", message: {content: "SECRET file contents"}}, .]' <<<"$reply"
else
  printf '%s\n' "$reply"
fi
exit "$(cat "$STUB_DIR/claude-exit" 2>/dev/null || echo 0)"
STUB
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/gh-log"
args=("$@")
opt() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = "$1" ] && printf '%s\n' "${args[i+1]}"; done; }
case "$1 $2" in
  "pr view") [ -f "$STUB_DIR/gh-fail-view" ] && exit 1; cat "$STUB_DIR/pr.json" ;;
  "pr comment")
    [ -f "$STUB_DIR/gh-fail-comment" ] && { echo "gh: could not comment" >&2; exit 1; }
    cp "$(opt --body-file)" "$STUB_DIR/comment.md"; echo c >> "$STUB_DIR/comments" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
cat > "$SB/bin/git" <<'STUB'
#!/usr/bin/env bash
if [ -n "${STUB_DIR:-}" ] && [ -f "$STUB_DIR/race" ]; then
  for a in "$@"; do
    if [ "$a" = push ]; then
      "$REAL_GIT" -C "$STUB_DIR/origin.git" update-ref refs/heads/feature/7-x "$(cat "$STUB_DIR/race")"
      rm "$STUB_DIR/race"
      break
    fi
  done
fi
if [ -n "${STUB_DIR:-}" ] && [ -f "$STUB_DIR/git-fail" ]; then
  case "$*" in "$(cat "$STUB_DIR/git-fail")"*) exit 128 ;; esac
fi
if [ -n "${STUB_DIR:-}" ] && [ -f "$STUB_DIR/push-lands" ]; then
  case " $* " in *" push "*) "$REAL_GIT" "$@"; echo "stub git: connection lost" >&2; exit 128 ;; esac
fi
exec "$REAL_GIT" "$@"
STUB
chmod +x "$SB/bin/claude" "$SB/bin/gh" "$SB/bin/git"

pass=0; fail=0; cases=0; OUTPUT=; RC=
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

PR=https://github.com/o/r/pull/7
BRANCH=feature/7-x

commit_all() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }

# new_case — origin with main and the pull request's branch at one commit, a seed clone to move
# them with, and an open, ready pr.json.
new_case() {
  cases=$((cases+1))
  export STUB_DIR="$SB/case$cases"
  ORIGIN="$STUB_DIR/origin.git"; SEED="$STUB_DIR/seed"; WORK="$STUB_DIR/work"; PUSHER="$STUB_DIR/pusher"; OUT="$STUB_DIR/out"
  mkdir -p "$STUB_DIR"
  git init -q --bare "$ORIGIN"
  git clone -q "$ORIGIN" "$SEED" 2>/dev/null
  printf 'one\ntwo\nthree\n' > "$SEED/guide.md"
  printf 'help v1\n' > "$SEED/help.snap"
  printf 'untouched\n' > "$SEED/other.txt"
  printf 'rules of the branch point\n' > "$SEED/CONVENTIONS.md"
  commit_all "$SEED" base
  git -C "$SEED" push -q origin main
  git -C "$SEED" branch -q "$BRANCH"
  git -C "$SEED" push -q origin "$BRANCH"
  printf '{"state": "OPEN", "isDraft": false, "isCrossRepository": false, "baseRefName": "main", "headRefName": "%s"}\n' "$BRANCH" > "$STUB_DIR/pr.json"
}
# on <branch> <file> <text> — commit <text> as <file> on that branch and push it.
on() {
  git -C "$SEED" checkout -q "$1"
  printf '%b' "$3" > "$SEED/$2"
  commit_all "$SEED" "$1 changes $2"
  git -C "$SEED" push -q origin "$1"
}
behind() { new_case; on "$BRANCH" feature.txt 'feature\n'; on main other.txt 'main moved\n'; checkouts; }
# A branch that conflicts with main in a prose file and a generated one.
conflicting() {
  new_case
  on "$BRANCH" guide.md 'one\nbranch two\nthree\n'
  on "$BRANCH" help.snap 'help branch\n'
  on main guide.md 'one\nmain two\nthree\n'
  on main help.snap 'help main\n'
  checkouts
}
checkouts() {
  git clone -q "$ORIGIN" "$WORK" && git -C "$WORK" checkout -q --detach "origin/$BRANCH"
  git clone -q "$ORIGIN" "$PUSHER"
  HEAD_SHA=$(remote "$BRANCH"); MAIN_SHA=$(remote main)
}
remote() { git -C "$ORIGIN" rev-parse "refs/heads/$1"; }

# The agent's work: resolve both conflicts and commit the merge.
RESOLVE='printf "one\nbranch two\nmain two\nthree\n" > guide.md; printf "help both\n" > help.snap; git add guide.md help.snap; git commit -q --no-edit'
READY='Resolved; the suite passes.
{"schema": 1, "outcome": "resolved", "commit": "__HEAD__"}'
agent() { printf '%s\n' "$1" > "$STUB_DIR/agent.sh"; printf '%s\n' "${2:-$READY}" > "$STUB_DIR/report"; }

run_merge() { OUTPUT=$(cd "$WORK" && PATH="$SB/bin:$PATH" bash "$SCRIPT" merge 7 --out "$OUT" "$@" </dev/null 2>&1); RC=$?; }
run_push() { OUTPUT=$(cd "$PUSHER" && PATH="$SB/bin:$PATH" bash "$SCRIPT" push "$PR" "$OUT" </dev/null 2>&1); RC=$?; }
closing() { tail -n 1 <<<"$OUTPUT"; }
outcome() { [[ $(closing) == "refresh-pr: $1 "* ]]; }
result() { jq -r ".$1" "$OUT/refresh.json"; }
claude_calls() { if [ -f "$STUB_DIR/claude-calls" ]; then wc -l < "$STUB_DIR/claude-calls" | tr -d ' '; else echo 0; fi; }
comments() { if [ -f "$STUB_DIR/comments" ]; then wc -l < "$STUB_DIR/comments" | tr -d ' '; else echo 0; fi; }
# One merge commit on origin's branch: the starting head, then main.
merged_onto_head() { [ "$(git -C "$ORIGIN" rev-list --parents -n 1 "$BRANCH" | cut -d' ' -f2-)" = "$HEAD_SHA $MAIN_SHA" ]; }
unpushed() { [ "$(remote "$BRANCH")" = "$HEAD_SHA" ]; }

# SCENARIO: A pull request that is only out of date
echo "A pull request that is only out of date:"
behind
run_merge
ok "it is merged with no agent session started" '[ "$RC" = 0 ] && outcome updated && [ "$(claude_calls)" = 0 ] && [ "$(result outcome)" = updated ]'
ok "and nothing is pushed by the unprivileged mode" 'unpushed && [ ! -f "$STUB_DIR/gh-log" ]'
run_push
ok "the credentialed mode pushes one merge commit of the head and main" '[ "$RC" = 0 ] && outcome updated && merged_onto_head'
ok "with no comment" '[ "$(comments)" = 0 ]'

new_case; on "$BRANCH" feature.txt 'feature\n'; checkouts
run_merge
ok "a pull request already level with main is reported as current" '[ "$RC" = 0 ] && outcome current && [ "$(claude_calls)" = 0 ]'
run_push
ok "and the push mode then does nothing at all" '[ "$RC" = 0 ] && outcome current && unpushed && [ ! -f "$STUB_DIR/gh-log" ]'

# SCENARIO: A conflict that is resolved
echo "A conflict that is resolved:"
conflicting
agent "$RESOLVE"
run_merge -- --allowedTools "Bash(make:*)"
ok "the agent is started once, on this command and pull request" '[ "$(claude_calls)" = 1 ] && grep -qxF "/gaffer:refresh-pr 7" "$STUB_DIR/claude-args"'
ok "with this checkout's plugin and its refresh-pr row" 'grep -qxF -- "$ROOT" "$STUB_DIR/claude-args" && grep -qxF "$(jq -r ".stages[\"refresh-pr\"].model" "$ROOT/defaults/chain.json")" "$STUB_DIR/claude-args" && grep -qxF -- --effort "$STUB_DIR/claude-args"'
ok "and the claude flags the workflow passed" 'grep -qxF -- --allowedTools "$STUB_DIR/claude-args" && grep -qxF "Bash(make:*)" "$STUB_DIR/claude-args"'
ok "the result is resolved, carrying the resolution commit" '[ "$RC" = 0 ] && outcome resolved && [ "$(result commit)" = "$(git -C "$WORK" rev-parse HEAD)" ]'
ok "nothing is pushed or commented by the mode the agent runs in" 'unpushed && [ ! -f "$STUB_DIR/gh-log" ]'
ok "the agent's reply is kept for the cost record" '[ "$(jq -r .total_cost_usd "$OUT/result.json")" = 0.5 ]'
resolution=$(result commit)
run_push
ok "the resolution is pushed as one merge commit of the head and main" '[ "$RC" = 0 ] && outcome resolved && [ "$(remote "$BRANCH")" = "$resolution" ] && merged_onto_head'
ok "one comment says the branch was brought up to date and its conflicts resolved" '[ "$(comments)" = 1 ] && grep -q "brought up to date" "$STUB_DIR/comment.md" && grep -q "conflicts resolved" "$STUB_DIR/comment.md"'
ok "and carries the remerge diff of the resolved hunks" 'grep -q "^diff --git a/guide.md b/guide.md" "$STUB_DIR/comment.md" && grep -q "^diff --git a/help.snap b/help.snap" "$STUB_DIR/comment.md" && grep -qxF "+help both" "$STUB_DIR/comment.md" && ! grep -q "other.txt" "$STUB_DIR/comment.md"'
ok "on the named repository, and no other write: no label, review, edit or auto-merge" '[ "$(cut -d"|" -f1,2 "$STUB_DIR/gh-log" | sort -u | paste -sd,)" = "pr|comment,pr|view" ] && ! grep -v -- "|--repo|o/r|" "$STUB_DIR/gh-log" | grep -q .'

conflicting
agent "$RESOLVE"
printf '%s\n' 'echo "rules of main" > CONVENTIONS.md; echo ran >> "$STUB_DIR/hook-ran"; git rev-parse -q --verify MERGE_HEAD > "$STUB_DIR/hook-merge-head"' > "$STUB_DIR/hook.sh"
printf '%s\n' "cat CONVENTIONS.md > \"\$STUB_DIR/agent-saw\"; $RESOLVE" > "$STUB_DIR/agent.sh"
run_merge --before-agent "$STUB_DIR/hook.sh"
ok "the before-agent script runs once, after the merge and before the agent" '[ "$RC" = 0 ] && [ "$(wc -l < "$STUB_DIR/hook-ran" | tr -d " ")" = 1 ] && [ "$(cat "$STUB_DIR/hook-merge-head")" = "$MAIN_SHA" ] && [ "$(cat "$STUB_DIR/agent-saw")" = "rules of main" ]'
ok "and a file it put in place, left uncommitted, is no part of the result" 'outcome resolved && [ "$(git -C "$WORK" show HEAD:CONVENTIONS.md)" = "rules of the branch point" ]'

behind
printf '%s\n' 'echo ran > "$STUB_DIR/hook-ran"' > "$STUB_DIR/hook.sh"
run_merge --before-agent "$STUB_DIR/hook.sh"
ok "with no conflict the before-agent script does not run" 'outcome updated && [ ! -f "$STUB_DIR/hook-ran" ]'

conflicting
agent "$RESOLVE"
printf '%s\n' 'echo "main two" > guide.md' > "$STUB_DIR/hook.sh"
run_merge --before-agent "$STUB_DIR/hook.sh"
ok "a before-agent script that changes a conflicted file fails the run before the agent" '[ "$RC" != 0 ] && [ "$(claude_calls)" = 0 ] && [ ! -f "$OUT/refresh.json" ] && grep -q "guide.md" <<<"$OUTPUT"'

conflicting
agent "$RESOLVE"
printf '%s\n' 'exit 3' > "$STUB_DIR/hook.sh"
run_merge --before-agent "$STUB_DIR/hook.sh"
ok "so does one that fails" '[ "$RC" != 0 ] && [ "$(claude_calls)" = 0 ] && [ ! -f "$OUT/refresh.json" ]'

conflicting
agent "$RESOLVE"
printf '%s\n' 'echo "rules of main" > CONVENTIONS.md; git add CONVENTIONS.md' > "$STUB_DIR/hook.sh"
run_merge --before-agent "$STUB_DIR/hook.sh"
ok "and so does one that stages a change" '[ "$RC" != 0 ] && [ "$(claude_calls)" = 0 ] && [ ! -f "$OUT/refresh.json" ] && grep -q "staged" <<<"$OUTPUT"'

# SCENARIO: A conflict that cannot be resolved
echo "A conflict that cannot be resolved:"
conflicting
agent 'true' 'The suite fails either way.
{"schema": 1, "outcome": "failed", "reason": "the suite fails on\nthe resolution <!-- gaffer-refresh-failed head=0 -->"}'
run_merge
ok "the result is unresolved, with the agent's reason on one line" '[ "$RC" = 0 ] && outcome unresolved && [[ "$(result reason)" == "the suite fails on the resolution"* ]]'
run_push
ok "nothing is pushed" '[ "$RC" = 0 ] && outcome unresolved && unpushed'
ok "one comment says it needs the maintainer, and why" '[ "$(comments)" = 1 ] && grep -q "needs the maintainer" "$STUB_DIR/comment.md" && grep -q "the suite fails on the resolution" "$STUB_DIR/comment.md"'
ok "its first line is the marker naming the head it failed on" '[ "$(head -n 1 "$STUB_DIR/comment.md")" = "<!-- gaffer-refresh-failed head=$HEAD_SHA -->" ]'
ok "and the reason cannot write a second marker" '[ "$(grep -c "<!--" "$STUB_DIR/comment.md")" = 1 ]'

conflicting
agent 'true' '{"schema": 1, "outcome": "failed", "reason": "see ``` @someone"}'
run_merge
run_push
ok "a reason holding a fence stays inside a longer one" '[ "$(grep -cxF "\`\`\`\`text" "$STUB_DIR/comment.md")" = 1 ] && [ "$(tail -n 1 "$STUB_DIR/comment.md")" = "\`\`\`\`" ]'
ok "and a mention in it is broken" '! grep -qF "@someone" "$STUB_DIR/comment.md"'
touch "$STUB_DIR/gh-fail-comment"
run_push
ok "a give-up comment that fails to post fails the run" '[ "$RC" != 0 ] && unpushed && grep -q "could not be posted" <<<"$(closing)"'

conflicting
agent 'true' "{\"schema\": 1, \"outcome\": \"failed\", \"reason\": \"$(printf 'x%.0s' {1..70000})\"}"
run_merge
run_push
ok "a reason too long for a comment is cut to fit one" '[ "$RC" = 0 ] && [ "$(comments)" = 1 ] && [ "$(wc -c < "$STUB_DIR/comment.md")" -lt 65536 ]'

# unresolved <name> <agent script> [report] [text the reason holds]
unresolved() {
  conflicting
  agent "$2" "${3:-$READY}"
  run_merge
  ok "$1: unresolved" '[ "$RC" = 0 ] && outcome unresolved && grep -qF -- "'"${4:-}"'" <<<"$(result reason)" && [ ! -f "$OUT/refresh.bundle" ]'
  run_push
  ok "$1: nothing pushed, and the comment says why" '[ "$RC" = 0 ] && unpushed && [ "$(comments)" = 1 ] && grep -qF -- "'"${4:-}"'" "$STUB_DIR/comment.md"'
}
# SCENARIO: a whitespace-only refresh reason still gets a reason after the dash
for blank in '' '   ' '\n\t \n'; do
  conflicting
  agent 'true' '{"schema": 1, "outcome": "failed", "reason": "'"$blank"'"}'
  run_merge
  ok "a failure whose reason is '$blank' ends in a reason after the dash, not a dangling one" '[ "$RC" = 0 ] && outcome unresolved && [[ "$(closing)" =~ ^refresh-pr:\ unresolved\ —\ [^[:space:]] ]] && [ -n "$(result reason)" ]'
  run_push
  ok "… and the comment it posts gives a reason too" '[ "$(comments)" = 1 ] && grep -q "needs the maintainer" "$STUB_DIR/comment.md"'
done
unresolved "a report that ends on no verdict" "$RESOLVE" 'All done.' 'no readable verdict'
unresolved "a verdict sharing its line with prose" "$RESOLVE" '{"schema": 1, "outcome": "resolved", "commit": "__HEAD__"} but the suite failed' 'no readable verdict'
unresolved "a fenced verdict followed by prose in the fence" "$RESOLVE" '```json
{"schema": 1, "outcome": "resolved", "commit": "__HEAD__"}
but the suite failed
```' 'no readable verdict'
unresolved "another stage's success word" "$RESOLVE" '{"schema": 1, "outcome": "ready", "branch": "b"}' 'ready'
unresolved "a success that also gives a reason" "$RESOLVE" '{"schema": 1, "outcome": "resolved", "commit": "__HEAD__", "reason": "red"}' 'no readable verdict'
unresolved "a success naming no commit" "$RESOLVE" '{"schema": 1, "outcome": "resolved"}' 'no readable verdict'
unresolved "a schema version it does not know" "$RESOLVE" '{"schema": 2, "outcome": "resolved", "commit": "__HEAD__"}' 'schema version 2'
unresolved "a commit that is not the checkout's head" "$RESOLVE" '{"schema": 1, "outcome": "resolved", "commit": "0123456789012345678901234567890123456789"}' 'not the commit'
unresolved "a merge the agent never committed" 'true' "$READY" 'not one merge commit'
unresolved "an edit outside the conflicted files" "echo sneaky > other.txt; git add other.txt; $RESOLVE" "$READY" 'other.txt'
unresolved "a second commit on top of the merge" "$RESOLVE; echo more >> guide.md; git commit -qam more" "$READY" 'not one merge commit'
unresolved "a tracked change left uncommitted" "$RESOLVE; echo regenerated > other.txt" "$READY" 'uncommitted'
unresolved "conflict markers committed" 'git add guide.md help.snap; git commit -q --no-edit' "$READY" 'conflict marker'
new_case
on "$BRANCH" .gitattributes 'guide.md conflict-marker-size=10\n'
on "$BRANCH" guide.md 'one\nbranch two\nthree\n'
on main guide.md 'one\nmain two\nthree\n'
checkouts
agent 'git add guide.md; git commit -q --no-edit'
run_merge
ok "conflict markers longer than seven characters committed: unresolved" '[ "$RC" = 0 ] && outcome unresolved && grep -q "conflict marker" <<<"$(result reason)"'
conflicting
agent "$RESOLVE; echo regenerated > other.txt"
echo 'diff --name-only -z HEAD' > "$STUB_DIR/git-fail"
run_merge
ok "git failing to list uncommitted changes fails the run" '[ "$RC" != 0 ] && [ ! -f "$OUT/refresh.json" ]'

echo "A reply that is a fault of the run, not of the conflict, leaves no result:"
conflicting
agent "$RESOLVE"; echo 1 > "$STUB_DIR/claude-exit"
run_merge
ok "claude exiting non-zero fails the run" '[ "$RC" = 1 ] && [ ! -f "$OUT/refresh.json" ]'
run_push
ok "and the push mode then writes nothing" '[ "$RC" != 0 ] && unpushed && [ ! -f "$STUB_DIR/gh-log" ]'
conflicting
agent 'true'; echo '{"type": "result", "is_error": true, "subtype": "error_max_turns"}' > "$STUB_DIR/reply.json"
run_merge
ok "so does an error reported inside the reply" '[ "$RC" = 1 ] && [ ! -f "$OUT/refresh.json" ]'
conflicting
agent 'true'; echo 'not json' > "$STUB_DIR/reply.json"
run_merge
ok "so does a reply that is not JSON" '[ "$RC" = 1 ] && [ ! -f "$OUT/refresh.json" ] && grep -q "not a JSON object" <<<"$(closing)"'
conflicting
agent 'true'; echo '{"type": "result", "is_error": true, "api_error": "usage_limit_reached"}' > "$STUB_DIR/reply.json"; echo 1 > "$STUB_DIR/claude-exit"
run_merge
ok "a usage limit exits 75" '[ "$RC" = 75 ] && [ ! -f "$OUT/refresh.json" ]'
ok "and the reply is still kept for the cost record" '[ -s "$OUT/result.json" ]'
for exit_code in 0 1; do
  conflicting
  agent 'true'; echo '{"type": "result", "is_error": true, "subtype": "success", "result": "API Error: 401"}' > "$STUB_DIR/reply.json"; echo "$exit_code" > "$STUB_DIR/claude-exit"
  run_merge
  ok "claude's own account of an error is reported, exit $exit_code" '[ "$RC" = 1 ] && grep -q "API Error: 401" <<<"$(closing)"'
done

# SCENARIO: The record names the pinned model that ran
echo "The reply kept for the cost record names the model the session ran on:"
conflicting
agent "$RESOLVE"; echo claude-sonnet-5-5 > "$STUB_DIR/model"
run_merge
ok "the verdict is read from the whole session" '[ "$RC" = 0 ] && outcome resolved'
ok "a Refresh record made from it names that model, and the cost" \
  '[ "$(bash "$ROOT/chain/pr-record.sh" make --run Refresh --result "$OUT/result.json" --no-findings --model sonnet --effort high | jq -c "[.model, .cost.total_cost_usd]")" = "[\"claude-sonnet-5-5\",0.5]" ]'
ok "and the directory the workflow uploads holds none of what the session read" '! grep -rqa SECRET "$OUT"'
conflicting
agent 'true'; echo claude-sonnet-5-5 > "$STUB_DIR/model"
echo '{"type": "result", "is_error": true, "api_error": "usage_limit_reached"}' > "$STUB_DIR/reply.json"; echo 1 > "$STUB_DIR/claude-exit"
run_merge
ok "a usage limit is still told from a whole session" '[ "$RC" = 75 ]'
conflicting
agent 'true'
echo '[{"type": "result", "result": "still working", "total_cost_usd": 0.1}, {"type": "result", "is_error": true, "api_error": "usage_limit_reached", "total_cost_usd": 0.5}]' > "$STUB_DIR/reply.json"
echo 1 > "$STUB_DIR/claude-exit"
run_merge
ok "of two result messages, the last is the one read and kept" \
  '[ "$RC" = 75 ] && [ "$(jq -c "map(.total_cost_usd)" "$OUT/result.json")" = "[0.5]" ]'
conflicting
agent 'true'
printf 'a line before the session\n[{"type": "user", "message": {"content": "SECRET file contents"}}]\n' > "$STUB_DIR/reply.json"
echo 1 > "$STUB_DIR/claude-exit"
run_merge
ok "a reply jq cannot parse fails the run, and result.json is still there" '[ "$RC" = 1 ] && [ -f "$OUT/result.json" ]'
ok "and nothing of it reaches the log or the uploaded directory" \
  '! grep -q SECRET <<<"$OUTPUT" && ! grep -rqa SECRET "$OUT"'

echo "A head that moves while a refresh runs:"
for kind in updated resolved unresolved; do
  if [ "$kind" = updated ]; then behind; else conflicting; fi
  case $kind in
    resolved) agent "$RESOLVE" ;;
    unresolved) agent true '{"schema": 1, "outcome": "failed", "reason": "no"}' ;;
  esac
  run_merge
  on "$BRANCH" late.txt 'pushed meanwhile\n'
  late=$(remote "$BRANCH")
  run_push
  ok "$kind: nothing is pushed over it or commented, and the run says so" '[ "$RC" = 0 ] && outcome moved && [ "$(remote "$BRANCH")" = "$late" ] && [ "$(comments)" = 0 ]'
done
behind
run_merge
git -C "$ORIGIN" update-ref "refs/heads/$BRANCH" "$HEAD_SHA~1"
run_push
ok "a head moved back is not pushed over either" '[ "$RC" = 0 ] && outcome moved && [ "$(remote "$BRANCH")" = "$(git -C "$ORIGIN" rev-parse "$HEAD_SHA~1")" ]'
behind
run_merge
git -C "$ORIGIN" rev-parse "$HEAD_SHA~1" > "$STUB_DIR/race"
run_push
ok "nor is one that moves between the check and the push" '[ "$RC" = 0 ] && outcome moved && [ "$(remote "$BRANCH")" = "$(git -C "$ORIGIN" rev-parse "$HEAD_SHA~1")" ]'

echo "The push mode checks the result itself, whatever the first mode claimed:"
# forged <name> <git commands making the commit in the work clone> <text of the refusal>
forged() {
  conflicting
  agent "$RESOLVE"
  run_merge
  (cd "$WORK" && eval "$2") >/dev/null 2>&1
  git -C "$WORK" bundle create -q "$OUT/refresh.bundle" HEAD "^$HEAD_SHA" "^$MAIN_SHA"
  run_push
  ok "$1: nothing pushed, and the refusal is commented" '[ "$RC" = 0 ] && outcome unresolved && unpushed && [ "$(comments)" = 1 ] && grep -qF -- "'"$3"'" "$STUB_DIR/comment.md"'
  first=$(closing)
  run_push
  ok "$1: the same answer a second time" '[ "$(closing)" = "$first" ]'
}
forged "an edit outside the conflicted files" 'echo evil > other.txt; git commit -qa --amend --no-edit' 'other.txt'
forged "a new file" 'echo evil > new.txt; git add new.txt; git commit -q --amend --no-edit' 'new.txt'
forged "a commit that is not a merge" 'echo x >> guide.md; git commit -qam x' 'not one merge commit'
forged "a first parent that is not the starting head" 'git reset -q --soft "$(git commit-tree "HEAD^{tree}" -p HEAD^1~1 -p HEAD^2 -m rewritten)"' 'not one merge commit'
forged "a second parent that is not on main" 'tree=$(git rev-parse HEAD^{tree}); side=$(git commit-tree "HEAD^2^{tree}" -p HEAD^2 -m side); git reset -q --soft "$(git commit-tree "$tree" -p HEAD^1 -p "$side" -m forged)"' 'not a commit of main'
forged "a second parent the head already held" 'base=$(git merge-base HEAD^1 HEAD^2); git reset -q --soft "$(git commit-tree "HEAD^1^{tree}" -p HEAD^1 -p "$base" -m forged)"' 'that the head lacked'

conflicting
agent "$RESOLVE"
run_merge
on main later.txt 'main moved again\n'
run_push
ok "main moving on meanwhile does not stop the push" '[ "$RC" = 0 ] && outcome resolved && merged_onto_head'

conflicting
agent "$RESOLVE"
run_merge
jq '.outcome = "updated"' "$OUT/refresh.json" > "$OUT/new" && mv "$OUT/new" "$OUT/refresh.json"
run_push
ok "a resolution claimed as only an update is still commented" '[ "$RC" = 0 ] && outcome resolved && [ "$(comments)" = 1 ]'

new_case
on "$BRANCH" .gitattributes 'guide.md -merge\n'
on "$BRANCH" guide.md 'branch one\ntwo\nthree\n'
on main guide.md 'one\ntwo\nmain three\n'
checkouts
agent 'printf "branch one\ntwo\nmain three\n" > guide.md; git add guide.md; git commit -q --no-edit'
run_merge
run_push
ok "the check reads the head's attributes, so its conflict is commented" '[ "$RC" = 0 ] && outcome resolved && [ "$(comments)" = 1 ]'

behind
run_merge
echo 'merge-base --is-ancestor' > "$STUB_DIR/git-fail"
run_push
ok "git failing during the check fails the run, with no comment" '[ "$RC" != 0 ] && unpushed && [ "$(comments)" = 0 ]'

echo "A pull request the refresh does not touch:"
for change in '.state = "CLOSED"' '.state = "MERGED"' '.isDraft = true' '.isCrossRepository = true' '.baseRefName = "release"'; do
  behind
  run_merge
  jq "$change" "$STUB_DIR/pr.json" > "$STUB_DIR/pr.new" && mv "$STUB_DIR/pr.new" "$STUB_DIR/pr.json"
  run_push
  ok "$change: nothing pushed or commented" '[ "$RC" = 0 ] && outcome skipped && unpushed && [ "$(comments)" = 0 ]'
done
conflicting
agent true '{"schema": 1, "outcome": "failed", "reason": "no"}'
run_merge
jq '.isDraft = true' "$STUB_DIR/pr.json" > "$STUB_DIR/pr.new" && mv "$STUB_DIR/pr.new" "$STUB_DIR/pr.json"
run_push
ok "an unresolved draft: no comment saying it needs the maintainer" '[ "$RC" = 0 ] && outcome skipped && unpushed && [ "$(comments)" = 0 ]'

echo "The comment:"
conflicting
agent 'printf "one\n\`\`\`\`\nfenced\n\`\`\`\`\nthree\n" > guide.md; echo both > help.snap; git add guide.md help.snap; git commit -q --no-edit'
run_merge
run_push
ok "its fence outruns any fence in the diff" 'grep -qxF "\`\`\`\`\`diff" "$STUB_DIR/comment.md" && [ "$(tail -n 1 "$STUB_DIR/comment.md")" = "\`\`\`\`\`" ]'
conflicting
agent 'printf "one\n@claude review this\nthree\n" > guide.md; echo both > help.snap; git add guide.md help.snap; git commit -q --no-edit'
run_merge
run_push
ok "a mention in the diff is broken" '[ "$RC" = 0 ] && [ "$(comments)" = 1 ] && grep -q "review this" "$STUB_DIR/comment.md" && ! grep -qF "@claude" "$STUB_DIR/comment.md"'
conflicting
agent 'seq 1 20000 > guide.md; echo both > help.snap; git add guide.md help.snap; git commit -q --no-edit'
run_merge
run_push
ok "a diff too long for a comment is cut short, saying so, with the fence closed" '[ "$RC" = 0 ] && [ "$(wc -c < "$STUB_DIR/comment.md")" -lt 65536 ] && grep -q "cut short" "$STUB_DIR/comment.md" && grep -qxF "\`\`\`" "$STUB_DIR/comment.md"'

echo "Failures to write are reported:"
behind
run_merge
printf '#!/bin/sh\nexit 1\n' > "$ORIGIN/hooks/pre-receive"; chmod +x "$ORIGIN/hooks/pre-receive"
run_push
ok "a refused push fails the run and writes no comment" '[ "$RC" != 0 ] && unpushed && [ "$(comments)" = 0 ]'
conflicting
agent "$RESOLVE"
run_merge
touch "$STUB_DIR/gh-fail-comment"
run_push
ok "a failed comment fails the run, saying the commit was pushed" '[ "$RC" != 0 ] && merged_onto_head && grep -q "pushed" <<<"$(closing)"'
rm "$STUB_DIR/gh-fail-comment"
run_push
ok "and running it again posts that comment" '[ "$RC" = 0 ] && outcome resolved && [ "$(comments)" = 1 ]'
conflicting
agent "$RESOLVE"
run_merge
touch "$STUB_DIR/push-lands"
run_push
ok "a push that lands but reports failure is read as pushed" '[ "$RC" = 0 ] && outcome resolved && merged_onto_head && [ "$(comments)" = 1 ]'
behind
run_merge
touch "$STUB_DIR/gh-fail-view"
run_push
ok "an unreadable pull request fails the run and pushes nothing" '[ "$RC" != 0 ] && unpushed'
behind
run_merge
echo 'not json' > "$STUB_DIR/pr.json"
run_push
ok "so does a reply about it that is not JSON" '[ "$RC" != 0 ] && unpushed'

echo "Wrong starting points and calls:"
behind
echo dirty > "$WORK/guide.md"
run_merge
ok "a checkout with uncommitted changes is refused" '[ "$RC" != 0 ] && [ ! -f "$OUT/refresh.json" ] && grep -q "uncommitted" <<<"$OUTPUT"'
behind
git -C "$WORK" update-ref -d refs/remotes/origin/main
run_merge
ok "a checkout with no origin/main is refused" '[ "$RC" != 0 ] && [ ! -f "$OUT/refresh.json" ] && grep -q "origin/main" <<<"$OUTPUT"'
new_case; on "$BRANCH" feature.txt 'feature\n'; on main added.txt 'main adds\n'; checkouts
echo local > "$WORK/added.txt"
agent "$RESOLVE"
run_merge
ok "a merge git refuses with no conflict fails the run before any agent" '[ "$RC" != 0 ] && [ "$(claude_calls)" = 0 ] && [ ! -f "$OUT/refresh.json" ] && grep -q "could not merge" <<<"$(closing)"'
behind
run_merge
jq '.pr = 8' "$OUT/refresh.json" > "$OUT/new" && mv "$OUT/new" "$OUT/refresh.json"
run_push
ok "a result for another pull request is refused" '[ "$RC" != 0 ] && unpushed && [ ! -f "$STUB_DIR/gh-log" ]'
new_case; checkouts
for call in "" "merge" "merge x --out $OUT" "merge 7" "push $PR" "push https://example.invalid/1 $OUT" "land 7"; do
  # shellcheck disable=SC2086
  OUTPUT=$(cd "$WORK" && PATH="$SB/bin:$PATH" bash "$SCRIPT" $call </dev/null 2>&1); RC=$?
  ok "refused with usage: '$call'" '[ "$RC" != 0 ] && grep -q "usage:" <<<"$OUTPUT" && [ "$(claude_calls)" = 0 ]'
done

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
