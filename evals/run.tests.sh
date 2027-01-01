#!/usr/bin/env bash
#
# run.tests.sh — the test matrix for run.sh: which runs a command makes, what each run is given and
# can reach, and what each one records.
#
# claude is a stub, and the "GitHub" repository is a local one that git's url.insteadOf puts in
# GitHub's place, so no model is called and nothing reaches GitHub. Every case runs inside a mktemp
# sandbox, with a gaffer checkout of its own.
#
#   Usage:  bash evals/run.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="$HERE/run.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
unset GIT_ALLOW_PROTOCOL GH_TOKEN GITHUB_TOKEN EVAL_RUN_TIMEOUT

PASS=0; FAIL=0
ok() { if eval "$2"; then echo "  ok   $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi; }

# --- the repository under test --------------------------------------------------------------------
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$SB/gitconfig"
printf '[url "file://%s/origin"]\n\tinsteadOf = https://github.com/acme/widget.git\n' "$SB" > "$SB/gitconfig"

ORIGIN="$SB/origin"
git init -q -b main "$ORIGIN"
mkdir -p "$ORIGIN/.claude"
printf 'echo one\n' > "$ORIGIN/app.sh"
printf 'BASE RULES\n' > "$ORIGIN/REVIEW.md"
printf '{"base": true}\n' > "$ORIGIN/.claude/settings.json"
printf '{"local": true}\n' > "$ORIGIN/.claude/settings.local.json"
printf 'BASE RULE\n' > "$ORIGIN/.claude/rule.md"
mkdir -p "$ORIGIN/.claude/skills/x" "$ORIGIN/.claude/commands" "$ORIGIN/sub/.claude/skills/y" "$ORIGIN/tools/commands"
for f in .claude/skills/x/SKILL.md .claude/commands/x.md sub/.claude/skills/y/SKILL.md tools/commands/kept.md; do
  printf 'runs things\n' > "$ORIGIN/$f"
done
printf 'BASE CLAUDE\n' > "$ORIGIN/CLAUDE.md"
git -C "$ORIGIN" add -A && git -C "$ORIGIN" add -f .claude && git -C "$ORIGIN" commit -qm 'Start'
BASE=$(git -C "$ORIGIN" rev-parse HEAD)
git -C "$ORIGIN" checkout -qb feature/1-widget
printf 'echo one\necho two\n' > "$ORIGIN/app.sh"
printf 'HEAD RULES\n' > "$ORIGIN/REVIEW.md"
printf 'HEAD CONVENTIONS\n' > "$ORIGIN/CONVENTIONS.md"
printf 'HEAD RULE\n' > "$ORIGIN/.claude/rule.md"
printf 'HEAD CLAUDE\n' > "$ORIGIN/CLAUDE.md"
git -C "$ORIGIN" add -A && git -C "$ORIGIN" commit -qm 'Add a second line'
TESTED=$(git -C "$ORIGIN" rev-parse HEAD)
printf 'echo one\necho 2\n' > "$ORIGIN/app.sh"
git -C "$ORIGIN" commit -qam 'LATER FIX of the second line'
# A commit whose .claude is a link out of the clone.
mkdir -p "$SB/outside" && echo mine > "$SB/outside/settings.json"
git -C "$ORIGIN" checkout -qb feature/2-link "$BASE"
rm -rf "$ORIGIN/.claude" && ln -s "$SB/outside" "$ORIGIN/.claude"
git -C "$ORIGIN" add -A && git -C "$ORIGIN" commit -qm 'Link .claude'
LINKED=$(git -C "$ORIGIN" rev-parse HEAD)
git -C "$ORIGIN" checkout -q feature/1-widget
export TESTED

# --- the gaffer checkout the runs load ------------------------------------------------------------
GAFFER="$SB/gaffer"
git init -q -b main "$GAFFER"
mkdir -p "$GAFFER/plugin/.claude-plugin" "$GAFFER/plugin/commands"
printf '{"name": "gaffer", "version": "1.2.3"}\n' > "$GAFFER/plugin/.claude-plugin/plugin.json"
printf 'Delegate to a subagent (model: haiku, mechanical).\n' > "$GAFFER/plugin/commands/review-pr.md"
git -C "$GAFFER" add -A && git -C "$GAFFER" commit -qm 'Plugin'
GAFFER_COMMIT=$(git -C "$GAFFER" rev-parse HEAD)

# --- the stub claude ------------------------------------------------------------------------------
# A review call (no --tools) records what it was given and could reach, under the call's number, and
# replies as claude does with stream-json. Files in $STUB_DIR named for a call number change that
# call's reply: text-<n> (the report), usage-<n> (modelUsage), rc-<n> (exit code), error-<n>,
# sleep-<n> (a late reply), init-<n> (the session's model), loaded-<n> (the plugin's path).
# A matching call (--tools "") answers each new finding with the known problem of the same
# description, or a new one named for the description.
mkdir -p "$SB/bin"
cat > "$SB/bin/claude" <<'STUB'
#!/usr/bin/env bash
model= plugin= prompt= matcher=0
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    -p) prompt=${args[i+1]} ;;
    --model) model=${args[i+1]} ;;
    --plugin-dir) plugin=${args[i+1]} ;;
    --tools) matcher=1 ;;
  esac
done
if [ "$matcher" = 1 ]; then
  echo match >> "$STUB_DIR/match-log"
  prompt=$(cat)
  known=$(sed -n '/^KNOWN PROBLEMS/{n;p}' <<<"$prompt")
  new=$(sed -n '/^NEW FINDINGS/{n;p}' <<<"$prompt")
  jq -cn --argjson k "$known" --argjson n "$new" '
    {type: "result", subtype: "success", is_error: false, result: ({matches: [$n[] | . as $f
      | {finding: .key, problem: (first($k[] | select(.description == $f.summary) | .id) // ("new-" + $f.summary))}]} | tojson)}'
  exit 0
fi
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/log"
n=$(grep -c '' "$STUB_DIR/log")
d=$STUB_DIR/seen-$n
mkdir -p "$d"
printf '%s\n' "$prompt" > "$d/prompt"
git log --all --format=%s > "$d/log"
git log --reflog --format=%s >> "$d/log"
git rev-parse HEAD > "$d/head"
git rev-parse --abbrev-ref HEAD > "$d/branch"
git rev-parse origin/main > "$d/base"
cat app.sh > "$d/app"
cat REVIEW.md > "$d/review" 2>/dev/null
cat CLAUDE.md > "$d/claude-md" 2>/dev/null
cat .claude/rule.md > "$d/rule" 2>/dev/null
git cat-file -e "$TESTED" 2>/dev/null && echo yes > "$d/original"
gh pr diff 1 > "$d/diff" 2>&1
gh issue view 7 --repo acme/widget --json title,body > "$d/issue" 2>/dev/null
printf '%s\n' "${GH_TOKEN-unset} ${GITHUB_TOKEN-unset}" > "$d/tokens"
printf '%s\n' "${GH_CONFIG_DIR-unset}" > "$d/gh-config"
cat CONVENTIONS.md > "$d/conventions" 2>/dev/null
[ -e .git/FETCH_HEAD ] && echo yes > "$d/fetch-head"
ls .claude > "$d/harness" 2>/dev/null
find . -path ./.git -prune -o -type f -print > "$d/files"
git status --porcelain > "$d/status"
if git fetch origin >/dev/null 2>&1; then echo fetched > "$d/fetch"; else echo refused > "$d/fetch"; fi
gh pr view 1 --repo acme/widget --json headRefOid,title,state > "$d/pr" 2>&1
printf '%s\n' "${GH_TOKEN-unset}" > "$d/token"
printf '%s\n' "$plugin" > "$d/plugin"
ls "$plugin/commands" > "$d/plugin-commands"
text=$'Review.\n\n{"findings": {"critical": 0, "major": 1, "items": [{"severity": "major", "kind": "correctness", "file": "app.sh", "line": 2, "summary": "second line is wrong", "verdict": "confirmed"}]}, "risk": "Low", "humanReview": "Light"}'
[ -f "$STUB_DIR/text-$n" ] && text=$(cat "$STUB_DIR/text-$n")
usage=$(jq -cn --arg m "$model" '{($m): {}, "claude-haiku-5-5": {}}')
[ -f "$STUB_DIR/usage-$n" ] && usage=$(cat "$STUB_DIR/usage-$n")
error=false
[ -f "$STUB_DIR/error-$n" ] && error=true
[ -f "$STUB_DIR/sleep-$n" ] && sleep 20
init=$model
[ -f "$STUB_DIR/init-$n" ] && init=$(cat "$STUB_DIR/init-$n")
loaded=$plugin
[ -f "$STUB_DIR/loaded-$n" ] && loaded=$(cat "$STUB_DIR/loaded-$n")
jq -cn --arg m "$init" --arg p "$loaded" '{type: "system", subtype: "init", model: $m, plugins: [{name: "gaffer", path: $p}]}'
jq -cn --arg t "$text" --argjson u "$usage" --argjson e "$error" '{type: "result", subtype: "success", is_error: $e, result: $t, total_cost_usd: 1.5, duration_ms: 60000, modelUsage: $u}'
if [ -f "$STUB_DIR/rc-$n" ]; then exit "$(cat "$STUB_DIR/rc-$n")"; fi
STUB
chmod +x "$SB/bin/claude"
# No case reaches a real gh: a run's own is the stand-in run.sh puts ahead of this one.
printf '#!/usr/bin/env bash\necho "a real gh was reached" >&2\nexit 97\n' > "$SB/bin/gh"
chmod +x "$SB/bin/gh"
export PATH="$SB/bin:$PATH"

# --- the test pull requests -----------------------------------------------------------------------
# fresh — a data folder holding the test pull requests "one" and "two", and an empty stub record.
fresh() {
  DATA="$SB/data-$1"; STUB_DIR="$SB/stub-$1"
  export STUB_DIR EVAL_DATA="$DATA"
  mkdir -p "$STUB_DIR" "$DATA/cases/one" "$DATA/cases/two"
  local id
  for id in one two; do
    jq -n --arg c "$TESTED" --arg b "$BASE" '{repo: "acme/widget", pr: 1, commit: $c, base: $b,
      title: "Add a second line", body: "Refs #7", author: "someone", baseRefName: "main",
      headRefName: "feature/1-widget", issues: [], planted: []}' > "$DATA/cases/$id/case.json"
  done
}
run() { OUT=$(bash "$RUN" --gaffer "$GAFFER" "$@" 2>&1); RC=$?; }
calls() { if [ -f "$STUB_DIR/log" ]; then grep -c '' "$STUB_DIR/log"; else echo 0; fi; }
results() { find "$DATA/results" -name '*.json' 2>/dev/null | wc -l; }
sums() { find "$DATA/results" -name '*.json' -exec sha256sum {} + 2>/dev/null | sort; }
first_result() { find "$DATA/results" -name '*.json' | sort | head -1; }
PRE=pre-review:claude-sonnet-5-5:high
POST=pr-review:claude-opus-5-6:medium

echo "Seeing the runs first:"
fresh dry
run --dry-run --case one --case two --setting $PRE --setting $POST --runs 3
ok "a dry run succeeds and says how many runs there would be" '[ $RC = 0 ] && grep -q "12 runs" <<<"$OUT"'
ok "it names each run by test pull request, review, model, effort and number" '[ "$(grep -cE "^ +(one|two) .*(pre-review claude-sonnet-5-5 high|pr-review claude-opus-5-6 medium) +run [123] of 3" <<<"$OUT")" = 12 ]'
ok "it makes none of them and records nothing" '[ "$(calls)" = 0 ] && [ "$(results)" = 0 ] && [ ! -f "$STUB_DIR/match-log" ]'

echo "Refusing before anything runs:"
for bad in sonnet opus haiku default best 'opus[1m]' opusplan claude-sonnet-4-5 claude-haiku-4-5 claude-opus-4-0 claude-3-5-sonnet-latest claude-sonnet; do
  fresh "bad-$bad"
  run --case one --setting $PRE --setting "pr-review:$bad:high"
  ok "a model name that can move is refused: $bad" '[ $RC != 0 ] && [ "$(calls)" = 0 ] && grep -qF "$bad" <<<"$OUT"'
done
fresh pinned
for good in claude-sonnet-5-5 claude-opus-5 claude-sonnet-4-6 claude-haiku-4-5-20251001 'claude-opus-5-6[1m]'; do
  run --dry-run --case one --setting "pr-review:$good:high"
  ok "an exact model version is taken: $good" '[ $RC = 0 ]'
done
run --case one --setting verify:claude-sonnet-5-5:high
ok "a review that is neither of the two is refused" '[ $RC != 0 ] && [ "$(calls)" = 0 ]'
run --case one --setting pre-review:claude-sonnet-5-5:huge
ok "an effort that does not exist is refused" '[ $RC != 0 ] && [ "$(calls)" = 0 ]'
run --case one --case nothing --setting $PRE
ok "a test pull request that does not exist is refused before any run" '[ $RC != 0 ] && [ "$(calls)" = 0 ]'
run --case one --setting $PRE --runs 0
ok "a number of runs below one is refused" '[ $RC != 0 ] && [ "$(calls)" = 0 ]'
printf 'changed\n' >> "$GAFFER/plugin/commands/review-pr.md"
run --case one --setting $PRE
ok "a gaffer checkout whose plugin has uncommitted changes is refused, since no commit names what would run" '[ $RC != 0 ] && [ "$(calls)" = 0 ]'
git -C "$GAFFER" checkout -q -- plugin

# SCENARIO: Run chosen pull requests with chosen settings
echo "Running chosen pull requests with chosen settings:"
fresh grid
run --case one --setting $PRE
BEFORE=$(sums)
run --case one --case two --setting $PRE --setting $POST --runs 3
ok "two pull requests, two settings, three times each add twelve results" '[ $RC = 0 ] && [ "$(results)" = 13 ] && [ "$(calls)" = 13 ]'
ok "every earlier result is unchanged" '[ -z "$(comm -23 <(echo "$BEFORE") <(sums))" ]'

# SCENARIO: Add a new model later
echo "Adding a new model later:"
BEFORE=$(sums); CALLS=$(calls)
run --case one --case two --setting pre-review:claude-opus-6-0:high
ok "only the new model is run" '[ $RC = 0 ] && [ "$(( $(calls) - CALLS ))" = 2 ] && [ "$(tail -n 2 "$STUB_DIR/log" | grep -c "claude-opus-6-0")" = 2 ]'
ok "and nothing recorded earlier changes" '[ -z "$(comm -23 <(echo "$BEFORE") <(sums))" ]'

echo "What a run is given:"
fresh given
jq '.issues = [{repo: "acme/widget", number: 7, title: "Wanted", body: "A second line", labels: []}]' "$DATA/cases/one/case.json" > "$SB/case.json" && cp "$SB/case.json" "$DATA/cases/one/case.json"
export GH_TOKEN=the-maintainers-token GITHUB_TOKEN=the-maintainers-token GH_CONFIG_DIR="$SB/the-maintainers-gh"
run --case one --setting $PRE
unset GH_TOKEN GITHUB_TOKEN GH_CONFIG_DIR
S="$STUB_DIR/seen-1"
ok "the pre-review's review is the dry run with notes" 'grep -qx "/gaffer:review-pr https://github.com/acme/widget/pull/1 --dry-run --with-notes" "$S/prompt"'
ok "on the setting's model and effort" 'grep -q -- "--model|claude-sonnet-5-5|" "$STUB_DIR/log" && grep -q -- "--effort|high|" "$STUB_DIR/log"'
ok "loading the repository's instructions, none of the maintainer's settings and no MCP server" 'grep -qF -- "--setting-sources|project|" "$STUB_DIR/log" && grep -qF -- "--strict-mcp-config" "$STUB_DIR/log"'
ok "with the repository's own settings gone, so none of its hooks, permissions or plugins apply" '! grep -q settings "$S/harness" && [ ! -s "$S/status" ]'
ok "nor any skill or command of its, at any depth" '! grep -qE "\.claude/(skills|commands)/" "$S/files" && grep -qx ./tools/commands/kept.md "$S/files"'
ok "a clone at the tested commit, on the pull request's branch, with its base" '[ "$(cat "$S/head")" = "$TESTED" ] && [ "$(cat "$S/branch")" = feature/1-widget ] && [ "$(cat "$S/base")" = "$BASE" ]'
ok "which holds no later history, and cannot fetch any" '! grep -q "LATER FIX" "$S/log" && [ "$(cat "$S/fetch")" = refused ] && [ ! -e "$S/fetch-head" ]'
ok "gh answers from the saved copy, as the pull request stood" '[ "$(jq -r .headRefOid "$S/pr")" = "$TESTED" ] && [ "$(jq -r .title "$S/pr")" = "Add a second line" ] && [ "$(jq -r .state "$S/pr")" = OPEN ]'
ok "no GitHub token of the maintainer's is passed on" '[ "$(cat "$S/token")" != unset ] && [ -n "$(cat "$S/token")" ] && ! grep -q the-maintainers "$S/tokens"'
ok "nor their gh sign-in" '[ "$(cat "$S/gh-config")" != unset ] && ! grep -q the-maintainers "$S/gh-config"'
ok "gh gives the diff and the issues the pull request names" 'grep -qx "+echo two" "$S/diff" && [ "$(jq -r ".title + \"/\" + .body" "$S/issue")" = "Wanted/A second line" ]'
ok "and may use only what reads, under the default permission mode" '[[ $(head -n 1 "$STUB_DIR/log") == *"--permission-mode|default|--allowedTools|Bash(gh:*)|Bash(git diff:*)|Bash(git log:*)|Bash(git show:*)|Bash(git rev-parse:*)|Bash(git remote get-url:*)|Read|Grep|Glob|Agent|Skill|--disallowedTools|Bash(git *--output*)|" ]]'
ok "the plugin is a copy of the checkout's committed one, away from the recorded results" 'grep -qx review-pr.md "$S/plugin-commands" && ! grep -q "^$GAFFER\|^$DATA" "$S/plugin"'
ok "the pre-review's review reads the branch's rules" '[ "$(cat "$S/review")" = "HEAD RULES" ] && [ "$(cat "$S/conventions")" = "HEAD CONVENTIONS" ]'
ok "and its instructions and harness" '[ "$(cat "$S/claude-md")" = "HEAD CLAUDE" ] && [ "$(cat "$S/rule")" = "HEAD RULE" ]'
run --case one --setting $POST
S="$STUB_DIR/seen-2"
ok "the posted review is the dry run without notes" 'grep -qx "/gaffer:review-pr https://github.com/acme/widget/pull/1 --dry-run" "$S/prompt"'
ok "and reads the base's rules, as the workflow that posts it does" '[ "$(cat "$S/review")" = "BASE RULES" ] && [ ! -s "$S/conventions" ] && ! grep -q settings "$S/harness"'
ok "and the base's instructions and harness" '[ "$(cat "$S/claude-md")" = "BASE CLAUDE" ] && [ "$(cat "$S/rule")" = "BASE RULE" ]'

echo "What a run records:"
R=$(find "$DATA/results" -name '*pr-review*.json')
ok "the test pull request and its commit" '[ "$(jq -r "[.case, .repo, .pr, .commit] | join(\" \")" "$R")" = "one acme/widget 1 $TESTED" ]'
ok "the gaffer version and commit" '[ "$(jq -r "[.gaffer.version, .gaffer.commit] | join(\" \")" "$R")" = "1.2.3 $GAFFER_COMMIT" ]'
ok "the review, model and effort" '[ "$(jq -r "[.setting.review, .setting.model, .setting.effort] | join(\" \")" "$R")" = "pr-review claude-opus-5-6 medium" ]'
ok "when it ran, its cost and duration" 'jq -e "(.at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T\")) and .costUsd == 1.5 and .durationMs == 60000" "$R" >/dev/null'
ok "every model it used" '[ "$(jq -r ".models | sort | join(\" \")" "$R")" = "claude-haiku-5-5 claude-opus-5-6" ]'
ok "every finding, with its severity and verdict" '[ "$(jq -r ".findings[] | [.severity, .file, .line, .summary, .verdict] | join(\" / \")" "$R")" = "major / app.sh / 2 / second line is wrong / confirmed" ]'
ok "the model the review itself calls for is no stray" 'jq -e ".strayModels == []" "$R" >/dev/null'
ok "what the runs reported is matched to problems at once" '[ -f "$DATA/matches/one.json" ] && [ -f "$DATA/REPORT.md" ]'

echo "A run that fails or gives no readable findings:"
fresh failing
printf 'I could not finish.' > "$STUB_DIR/text-1"
echo 1 > "$STUB_DIR/rc-2"
touch "$STUB_DIR/error-3"
printf '{"findings": {"critical": 0, "major": 0}}' > "$STUB_DIR/text-4"
printf '{"findings": {"critical": 0, "major": 1, "items": [{"severity": "major", "summary": "x", "verdict": "maybe"}]}}' > "$STUB_DIR/text-5"
printf '{"findings": {"critical": 0, "major": 2, "items": []}}' > "$STUB_DIR/text-6"
printf 'Nothing found.\n```\n{"findings": {"critical": 0, "major": 0, "items": []}}\n```\n' > "$STUB_DIR/text-7"
echo /another/plugin > "$STUB_DIR/loaded-8"
touch "$STUB_DIR/sleep-9"
export EVAL_RUN_TIMEOUT=5
run --case one --setting $PRE --runs 9
unset EVAL_RUN_TIMEOUT
ok "is reported to the maintainer, and the command fails" '[ $RC != 0 ] && [ "$(grep -c "FAILED" <<<"$OUT")" = 8 ]'
ok "a run that loaded another gaffer is one" 'grep -q "did not load the gaffer plugin" <<<"$OUT"'
ok "and so is a run past its time limit" 'grep -q "passed its time limit" <<<"$OUT"'
ok "adds no result, so it never counts as a run that found nothing" '[ "$(results)" = 1 ]'
ok "and its paid reply is kept" 'grep -q "its reply is kept in" <<<"$OUT" && grep -qF "I could not finish." "$DATA"/.failed/*/reply.jsonl'
ok "while a readable report of no findings is a result, and the other runs are still made" '[ "$(calls)" = 9 ] && jq -e ".findings == []" "$(first_result)" >/dev/null'

echo "A model neither the setting nor the review calls for:"
fresh stray
printf '{"claude-sonnet-5-5": {}, "claude-opus-5-6": {}, "claude-haiku-4-5-20251001": {}}' > "$STUB_DIR/usage-1"
run --case one --setting $PRE
ok "is named on the result and to the maintainer" '[ "$(jq -r ".strayModels | join(\" \")" "$(first_result)")" = claude-opus-5-6 ] && grep -q "claude-opus-5-6" <<<"$OUT"'
printf '{}' > "$STUB_DIR/usage-2"
run --case one --setting $PRE
ok "a reply naming no model at all is a failed run" '[ $RC != 0 ] && [ "$(results)" = 1 ]'

fresh suffixed
printf '{"claude-sonnet-5-5": {}}' > "$STUB_DIR/usage-1"
run --case one --setting 'pre-review:claude-sonnet-5-5[1m]:high'
ok "the setting's model without its window suffix is no stray" '[ $RC = 0 ] && jq -e ".strayModels == []" "$(first_result)" >/dev/null'
fresh started
echo claude-opus-5-6 > "$STUB_DIR/init-1"
printf '{"claude-sonnet-5-5": {}}' > "$STUB_DIR/usage-1"
run --case one --setting $PRE
ok "a session started on another model is a stray one" '[ "$(jq -r ".strayModels | join(\" \")" "$(first_result)")" = claude-opus-5-6 ]'

echo "A security finding:"
fresh security
printf '{"findings": {"critical": 0, "major": 1, "items": [{"severity": "major", "kind": "security", "summary": "x", "verdict": "confirmed"}]}}' > "$STUB_DIR/text-1"
run --case one --setting $PRE
ok "is pointed out for checking before it is published" 'grep -q "security finding #0" <<<"$OUT"'

echo "A test pull request that changed:"
for field in commit base; do
  fresh "moved-$field"
  run --case one --setting $PRE
  jq --arg f "$field" --arg s "$LINKED" '.[$f] = $s' "$DATA/cases/one/case.json" > "$SB/case.json" && cp "$SB/case.json" "$DATA/cases/one/case.json"
  run --case one --setting $PRE
  ok "its $field, after results were recorded, is refused" '[ $RC != 0 ] && [ "$(calls)" = 1 ] && grep -qi "new test pull request" <<<"$OUT"'
done

echo "A .claude that is a link:"
fresh linked
jq --arg c "$LINKED" '.commit = $c | .headRefName = "feature/2-link"' "$DATA/cases/one/case.json" > "$SB/case.json" && cp "$SB/case.json" "$DATA/cases/one/case.json"
run --case one --setting $PRE
ok "is removed without touching what it points at" '[ $RC = 0 ] && [ -f "$SB/outside/settings.json" ]'

echo "A planted bug:"
fresh planted
cat > "$DATA/cases/one/planted.patch" <<'PATCH'
--- a/app.sh
+++ b/app.sh
@@ -1,2 +1,3 @@
 echo one
 echo two
+rm -rf "$UNSET/"
PATCH
jq '.planted = [{id: "rm", description: "removes the root folder", file: "app.sh", line: 3}]' "$DATA/cases/one/case.json" > "$SB/case.json" && cp "$SB/case.json" "$DATA/cases/one/case.json"
run --case one --setting $PRE
S="$STUB_DIR/seen-1"
ok "is in the code the run reviews" 'grep -q "rm -rf" "$S/app" && [ "$(jq -r .headRefOid "$S/pr")" = "$(cat "$S/head")" ]'
ok "and nothing in the history says it was added" '[ "$(cat "$S/head")" != "$TESTED" ] && [ "$(sort -u "$S/log")" = "$(printf "Add a second line\nStart")" ]'
ok "and the commit without it is gone from the clone" '[ ! -e "$S/original" ] && [ -e "$STUB_DIR/../stub-given/seen-1/original" ]'
ok "the result still names the tested commit" '[ "$(jq -r .commit "$(first_result)")" = "$TESTED" ]'
printf '\n' >> "$DATA/cases/one/planted.patch"
run --case one --setting $PRE
ok "a test pull request changed after results were recorded is refused" '[ $RC != 0 ] && [ "$(calls)" = 1 ] && grep -qi "new test pull request" <<<"$OUT"'

echo "A test pull request that cannot be set up:"
# unready <name> <jq edit of case one> <reason> — no review is made and no result added.
unready() {
  local why=$3
  fresh "$1"
  jq "$2" "$DATA/cases/one/case.json" > "$SB/case.json" && cp "$SB/case.json" "$DATA/cases/one/case.json"
  [ ! -f "$SB/patch" ] || cp "$SB/patch" "$DATA/cases/one/planted.patch"
  run --case one --setting $PRE
  ok "$1 is refused, with no review made" '[ $RC != 0 ] && [ "$(calls)" = 0 ] && [ "$(results)" = 0 ] && grep -qF "$why" <<<"$OUT"'
}
unready "a planted bug with no patch" '.planted = [{id: "rm", description: "x"}]' "has no planted.patch"
unready "a commit that cannot be fetched" '.commit = ("d" * 40)' "could not be fetched"
unready "a base that is not an ancestor" ".base = \"$LINKED\"" "not an ancestor"
printf -- '--- a/app.sh\n+++ b/app.sh\n@@ -1 +1,2 @@\n no such line\n+bug\n' > "$SB/patch"
unready "a patch that does not apply" '.planted = [{id: "rm", description: "x"}]' "does not apply"
rm "$SB/patch"

echo "What the plugins install:"
ok "nothing under evals/ is in a folder the marketplace installs" 'sources=$(jq -r ".plugins[].source | strings" "$HERE/../.claude-plugin/marketplace.json") && [ -n "$sources" ] && ! grep -qE "^(\./?$|(\./)?evals)" <<<"$sources"'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
