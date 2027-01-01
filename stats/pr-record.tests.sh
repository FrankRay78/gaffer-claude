#!/usr/bin/env bash
#
# pr-record.tests.sh — standalone test matrix for pr-record.sh.
#
# The script's job is deciding what a run's record holds, bundling records for a stats repository,
# holding a bundle to the schema, making a closed pull request's Closed record, and finding and
# dispatching to the stats repository. All of it is provable from outside with a stub `gh` first
# on PATH, so nothing reaches GitHub. For `close` and `stats-repo` the stub answers with pull.json,
# files.json and settings.json, whose absence is GitHub's Not Found, or with no-main its answer for a missing branch, or with no-repo its answer
# for a repository it cannot find; for `ship` it writes a dispatch's inputs to dispatched, and every
# dispatch's, on a line each, to dispatches. A gh-fail-pull, gh-fail-files, gh-fail-settings or
# gh-fail-dispatch file fails that one call; gh-fail-dispatch-second fails every dispatch after the first.
#
#   Usage:  bash stats/pr-record.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/pr-record.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
export GH_REPO=elsewhere/other

mkdir -p "$SB/bin"
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/gh-log"
args=("$@")
opt() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = "$1" ] && printf '%s\n' "${args[i+1]}"; done; }
case "$1 $2" in
  "api --paginate")
    case "$3" in
      "repos/o/r/pulls/5/files?per_page=100")
        [ -f "$STUB_DIR/gh-fail-files" ] && { echo "gh: HTTP 502" >&2; exit 1; }
        jq -c "$(opt --jq)" "$STUB_DIR/files.json" ;;
      *) echo "stub gh: unexpected path: $3" >&2; exit 1 ;;
    esac ;;
  "api repos/o/r")
    [ -f "$STUB_DIR/no-repo" ] && { echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    echo '{}' ;;
  "api repos/o/r/pulls/5")
    [ -f "$STUB_DIR/gh-fail-pull" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    if [ -n "$(opt --jq)" ]; then jq -c "$(opt --jq)" "$STUB_DIR/pull.json"; else cat "$STUB_DIR/pull.json"; fi ;;
  "api repos/o/r/contents/.gaffer/chain.json?ref=main")
    [ -f "$STUB_DIR/gh-fail-settings" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    [ "$(opt -H)" = "Accept: application/vnd.github.raw" ] || { echo '{"type": "file", "encoding": "base64", "content": "e30="}'; exit 0; }
    [ -f "$STUB_DIR/no-main" ] && { echo '{"message":"No commit found for the ref main","status":"404"}'; echo "gh: No commit found for the ref main (HTTP 404)" >&2; exit 1; }
    [ -f "$STUB_DIR/settings.json" ] || { echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$STUB_DIR/settings.json" ;;
  "workflow run")
    [ -f "$STUB_DIR/gh-fail-dispatch" ] && { echo "gh: HTTP 403" >&2; exit 1; }
    [ -f "$STUB_DIR/gh-fail-dispatch-second" ] && [ -f "$STUB_DIR/dispatches" ] && { echo "gh: HTTP 403" >&2; exit 1; }
    printf '%s\n' "$(opt -f)" > "$STUB_DIR/dispatched"
    printf '%s\n' "$(opt -f | paste -sd'\t')" >> "$STUB_DIR/dispatches" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$SB/bin/gh"

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

PR=https://github.com/o/r/pull/5
SHA=0123456789abcdef0123456789abcdef01234567
UUID4='^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'

new_case() {
  cases=$((cases+1))
  export STUB_DIR="$SB/case$cases"
  mkdir -p "$STUB_DIR"
  RC=0; OUTPUT=
}

# Every record names a model and an effort, so run and made give each make these; a case's own,
# coming later, wins. bare_run gives make nothing it was not handed.
NAMED=(--model m-given --effort low)
# bare_run <args…> — one run of the script. Sets OUTPUT (stdout and stderr) and RC.
bare_run() { OUTPUT="$(cd "$STUB_DIR" && PATH="$SB/bin:$PATH" bash "$SCRIPT" "$@" </dev/null 2>&1)"; RC=$?; }
run() {
  if [ "$1" = make ]; then shift; set -- make "${NAMED[@]}" "$@"; fi
  bare_run "$@"
}

# result <file> <tokens> <usd> [report] — a `claude -p --output-format json` reply.
result() {
  jq -n --argjson t "$2" --argjson c "$3" --arg r "${4-done}" \
    '{type: "result", subtype: "success", result: $r, session_id: "s", total_cost_usd: $c,
      usage: {input_tokens: $t, server_tool_use: {web_search_requests: 0}},
      modelUsage: {"claude-opus": {inputTokens: $t, costUSD: $c, contextWindow: 200000}}}' > "$STUB_DIR/$1"
}
# execution <file> <tokens> <usd> <report> — the claude-code-action execution file: every message.
execution() {
  result "$1.one" "$2" "$3" "$4"
  jq -s '[{type: "system"}, {type: "assistant"}] + .' "$STUB_DIR/$1.one" > "$STUB_DIR/$1"
}

# f <critical> <major> <minor> <mechanical> <fixed> <left> — a findings object; `n` is null.
f() {
  local v=() a
  for a in "$@"; do if [ "$a" = n ]; then v+=(null); else v+=("$a"); fi; done
  printf '{"critical": %s, "major": %s, "minor": %s, "mechanical": %s, "fixed": %s, "left": %s}' "${v[@]}"
}
fc() { f "$@" | jq -c .; }
line() { printf '{"findings": %s}' "$(f "$@")"; }

# made <name> <make args…> — one record, written to <name> in the case directory.
made() {
  local name=$1; shift
  (cd "$STUB_DIR" && bash "$SCRIPT" make "${NAMED[@]}" "$@" </dev/null > "$name")
}
# bundled <name> <bundle args…> — one bundle, written to <name> in the case directory.
bundled() {
  local name=$1; shift
  (cd "$STUB_DIR" && bash "$SCRIPT" bundle "$@" </dev/null > "$name")
}

# chain_records — what a chain run records: its four stages.
chain_records() {
  result build.json 1000 1.00; result verify.json 2000 2.50; result raise.json 300 0.25; result pre.json 4000 4.00
  made r1 --run Build --result build.json --at 2026-12-04T10:00:00Z --no-findings
  made r2 --run Verify --result verify.json --at 2026-12-04T11:00:00Z --commit "$SHA" --findings "$(f 0 2 3 n 2 3)"
  made r3 --run 'Raise PR' --result raise.json --at 2026-12-04T12:00:00Z --no-findings
  made r4 --run Pre-review --result pre.json --at 2026-12-04T13:00:00Z --commit "$SHA" --findings "$(f 0 1 2 3 4 2)"
}
# closed_pull — a pull request merged at $SHA that changed no file, as GitHub gives it.
closed_pull() {
  printf '[]\n' > "$STUB_DIR/files.json"
  printf '{"title": "t", "state": "closed", "merged": true, "closed_at": "2026-12-07T18:00:00Z", "merge_commit_sha": "%s", "head": {"sha": "%s"}}\n' "$SHA" "$SHA" > "$STUB_DIR/pull.json"
}

# refused <name> <args…> — a wrong invocation: non-zero, saying so, and printing no JSON.
refused() { local name=$1; shift; run "$@"; ok "$name" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && ! grep -q "^{" <<<"$OUTPUT"'; }

echo "A record holds the figures and counts, and none of the report:"
new_case
result a.json 1000 1.00 $'SECRET report text\n'"$(line 0 1 n n n 1)"
made rec --run 'PR Review' --result a.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report --with-notes
bundled b.json --repo o/r 5 rec
OUTPUT=$(cat "$STUB_DIR/b.json")
ok "no report text, session id or other reply field is in it" '! grep -qE "SECRET|session_id|contextWindow|server_tool_use|subtype" <<<"$OUTPUT"'
ok "the cost is a result object holding only its token and cost figures" \
  '[ "$(jq -c ".records[0].cost | keys" <<<"$OUTPUT")" = "[\"modelUsage\",\"total_cost_usd\",\"type\",\"usage\"]" ]'
ok "it says which run, when, on which commit, for which pull request, and what was found" \
  '[ "$(jq -c ".pr, (.records[0] | .run, .at, .commit, .findings.major, .findings.minor)" <<<"$OUTPUT" | paste -sd" ")" = "5 \"PR Review\" \"2026-12-04T14:00:00Z\" \"$SHA\" 1 null" ]'
run check b.json
ok "and it passes the shape check" '[ "$RC" = 0 ]'

echo "The shape check refuses anything else:"
good="$(cat "$STUB_DIR/b.json")"
# refuses <what> <mutation> — the good bundle, changed by a jq filter that must itself succeed, so a
# mutation that errors cannot pass as a refusal of an empty file.
refuses() {
  if ! jq -c "$2" <<<"$good" > "$STUB_DIR/bad.json" || ! jq -e . "$STUB_DIR/bad.json" >/dev/null 2>&1; then
    RC=; OUTPUT="the mutation '$2' did not run"; ok "$1" false; return
  fi
  run check "$STUB_DIR/bad.json"; ok "$1" '[ "$RC" != 0 ] && [ -n "$OUTPUT" ]'
}
refuses "an unknown run name" '.records[0].run = "Review x"'
refuses "a run name carrying a second line" '.records[0].run = "Verify\n| x |"'
refuses "a time that is not one" '.records[0].at = "yesterday -->"'
refuses "a commit that is not a sha" '.records[0].commit = "-->"'
refuses "a count that is not a whole number" '.records[0].findings.major = 1.5'
refuses "an extra column" '.records[0].findings.blocker = 1'
refuses "report text beside the cost" '.records[0].cost.result = "text"'
refuses "text among the cost figures" '.records[0].cost.modelUsage.m = {inputTokens: "text"}'
refuses "an extra key on the record" '.records[0].report = "text"'
refuses "no records" '.records = []'
refuses "no pull request number" 'del(.pr)'
refuses "an extra top-level key" '.report = "text"'
refuses "a pull request number of nought" '.pr = 0'
refuses "a cost that is not a result" '.records[0].cost.type = "assistant"'
refuses "an unknown key among the usage figures" '.records[0].cost.usage.server_tool_use = 0'
refuses "text among the usage figures" '.records[0].cost.usage.input_tokens = "text"'
refuses "a total cost that is text" '.records[0].cost.total_cost_usd = "$1.00"'
refuses "a negative count" '.records[0].findings.major = -1'
refuses "findings that are null" '.records[0].findings = null'
refuses "findings that are not an object" '.records[0].findings = [1, 2]'
printf '%s\n%s\n' "$good" "$good" > "$STUB_DIR/bad.json"
run check "$STUB_DIR/bad.json"
ok "a file holding two bundles" '[ "$RC" != 0 ] && [ -n "$OUTPUT" ]'
printf '%s\n' '{"schema":1,"pr":5,"records":[{"run":"Verify","at":"2026-12-07T10:00:00Z","commit":null,"cost":null}]}' > "$STUB_DIR/b1.json"
run check b1.json
ok "a schema 1 bundle, which is no longer kept" '[ "$RC" != 0 ] && grep -qF "is not a record bundle this script can keep" <<<"$OUTPUT"'

# SCENARIO: unreadable or lost counts are recorded as unknown
echo "Unreadable or lost counts are recorded as unknown:"
new_case
execution review.json 5000 5.00 'Posted, and that is all I have to say.'
made pr --run 'PR Review' --result review.json --at 2026-12-04T14:00:00Z --findings-from-report --with-notes
ok "the record is still made, with no findings" '[ -s "$STUB_DIR/pr" ] && jq -e "has(\"findings\") | not" "$STUB_DIR/pr" >/dev/null'
result v.json 10 0.10
made ve --run Verify --result v.json --at 2026-12-04T11:00:00Z --findings '{"critical": 0, "major": "two", "minor": -1, "mechanical": null, "fixed": 0}'
made pre --run Pre-review --result missing.json --at 2026-12-04T13:00:00Z --findings null
ok "one unreadable or missing count is left out of the record, beside a nought and a not looked for" \
  '[ "$(jq -c .findings "$STUB_DIR/ve")" = "{\"critical\":0,\"mechanical\":null,\"fixed\":0}" ]'
ok "a run with no reply has a cost with no figures, and no findings" '[ "$(jq -c "[.cost, has(\"findings\")]" "$STUB_DIR/pre")" = "[{\"type\":\"result\"},false]" ]'
bundled b.json --repo o/r 5 ve pre pr
run check b.json
ok "records with unknown counts pass the shape check" '[ "$RC" = 0 ]'
new_case
made pr --run 'PR Review' --result nowhere.json --findings-from-report --with-notes
OUTPUT=$(cat "$STUB_DIR/pr")
ok "with no time given, the record is dated now" 'jq -e ".at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$\")" <<<"$OUTPUT" >/dev/null'
printf 'killed mid-reply {"type": "res\n' > "$STUB_DIR/cut.json"
run make --run Pre-review --result "$STUB_DIR/cut.json" --no-findings
ok "a reply that is not JSON still makes a record, with no figures" '[ "$RC" = 0 ] && [ "$(jq -c .cost <<<"$OUTPUT")" = "{\"type\":\"result\"}" ]'
result a.json 10 0.10
run make --run Verify --result a.json --findings '{"blocker": 1, "major": 0}'
ok "a column the record does not have is dropped, and the rest kept" '[ "$RC" = 0 ] && [ "$(jq -c .findings <<<"$OUTPUT")" = "{\"major\":0}" ]'

new_case
result a.json 10 0.10 "$(line 9 9 n n n 9)"$'\nmore prose'
made pr --run 'PR Review' --result a.json --findings-from-report --with-notes
ok "a findings line the report only quotes is not read" 'jq -e "has(\"findings\") | not" "$STUB_DIR/pr" >/dev/null'

echo "A follow-up round is named from the round it reported:"
named() {
  new_case
  execution a.json 1 0.01 "$1"
  made fu --follow-up 2 --result a.json --findings-from-report --with-notes
  OUTPUT=$(jq -r .run "$STUB_DIR/fu")
}
named '{"findings": {"critical": 0}, "round": 2}'; ok "round 2, the first follow-up, is Review 1" '[ "$OUTPUT" = "Review 1" ]'
named '{"findings": {"critical": 0}, "round": 3}'; ok "round 3 is Review 2" '[ "$OUTPUT" = "Review 2" ]'
named '`{"findings": {"critical": 0}, "round": 3}`'; ok "a line wrapped in backticks is read" '[ "$OUTPUT" = "Review 2" ]'
named 'no line at all'; ok "with no readable round, the number the caller gave" '[ "$OUTPUT" = "Review 2" ]'
named '{"findings": {"critical": 0}, "round": 1}'; ok "round 1 is not a follow-up, so the caller's number stands" '[ "$OUTPUT" = "Review 2" ]'
named '{"findings": {"critical": 0}, "round": 3.0}'; ok "a whole round written with a decimal point is read as that round" '[ "$OUTPUT" = "Review 2" ]'
named '{"findings": {"critical": 0}, "round": 1e30}'; ok "a round too large to name a run, the caller's number" '[ "$OUTPUT" = "Review 2" ]'

echo "Wrong invocation of make and bundle is refused, making nothing:"
new_case
result a.json 1 0.01
refused "make with no --result" make --run Verify --findings null
refused "make not told where the findings come from" make --run Verify --result a.json
refused "make with an unknown argument" make --run Verify --result a.json --no-findings --colour
refused "make with an option missing its value" make --run Verify --result
refused "make with no run named" make --result a.json --no-findings
refused "make with follow-up round nought" make --follow-up 0 --result a.json --no-findings --with-notes
refused "make with a follow-up round that is not a number" make --follow-up two --result a.json --no-findings --with-notes
made rec --run Verify --result a.json --no-findings
refused "bundle with no --repo" bundle 5 rec
refused "bundle with a pull request number that is not one" bundle --repo o/r x rec
refused "bundle with no record" bundle --repo o/r 5

echo "A refresh's record has its cost and looked for no findings:"
new_case
chain_records
result refresh.json 100 0.25
made rf --run Refresh --result refresh.json --at 2026-12-04T20:00:00Z --no-findings
ok "it holds the session's cost" '[ "$(jq -c "[.run, .cost.total_cost_usd, .cost.usage.input_tokens]" "$STUB_DIR/rf")" = "[\"Refresh\",0.25,100]" ]'
bundled b.json --repo o/r 5 r1 r2 r3 r4 rf
run check b.json
ok "it passes the shape check" '[ "$RC" = 0 ]'
ok "and every count is not looked for, since it reviews nothing" '[ "$(jq -c "[.findings[]] | unique" "$STUB_DIR/rf")" = "[null]" ]'

echo "A record made with only the options every run needs is schema 2:"
new_case
result a.json 1000 1.00
made rec --run Verify --result a.json --at 2026-12-04T11:00:00Z --commit "$SHA" --findings "$(f 0 1 2 n 1 1)"
OUTPUT=$(cat "$STUB_DIR/rec")
ok "it holds an id, the run, time, commit, cost and findings, a model and effort, the gaffer commit and version, and how it ended" \
  '[ "$(jq -c "keys" <<<"$OUTPUT")" = "[\"at\",\"commit\",\"cost\",\"effort\",\"findings\",\"gaffer\",\"gafferVersion\",\"id\",\"model\",\"outcome\",\"run\"]" ]'
ok "its model and effort are those given, and it succeeded" '[ "$(jq -c "[.model, .effort, .outcome]" <<<"$OUTPUT")" = "[\"m-given\",\"low\",\"succeeded\"]" ]'
ok "its id is a version 4 UUID" '[[ $(jq -r .id <<<"$OUTPUT") =~ $UUID4 ]]'
bundled b.json --repo o/r 5 rec
ok "it bundles as schema 2, naming the repository" '[ "$(jq -c "[.schema, .repo, .pr]" "$STUB_DIR/b.json")" = "[2,\"o/r\",5]" ]'
run check b.json
ok "which passes the shape check" '[ "$RC" = 0 ]'

echo "A record carries an id, a model and an effort:"
new_case
result a.json 1000 1.00
made rec --run Verify --result a.json --at 2026-12-04T11:00:00Z --commit "$SHA" --findings "$(f 0 1 2 n 1 1)" --model claude-opus-5-5 --effort high
OUTPUT=$(cat "$STUB_DIR/rec")
ok "it names the model and effort it was given" '[ "$(jq -c "[.model, .effort]" <<<"$OUTPUT")" = "[\"claude-opus-5-5\",\"high\"]" ]'
ok "its id is a version 4 UUID" '[[ $(jq -r .id <<<"$OUTPUT") =~ $UUID4 ]]'
ok "and it still holds the run, time, commit, cost and findings" '[ "$(jq -c "[.run, .at, .commit, .findings.minor, (.cost.total_cost_usd == 1)]" <<<"$OUTPUT")" = "[\"Verify\",\"2026-12-04T11:00:00Z\",\"$SHA\",2,true]" ]'
made rec2 --run Verify --result a.json --at 2026-12-04T11:00:00Z --commit "$SHA" --findings "$(f 0 1 2 n 1 1)" --model claude-opus-5-5 --effort high
ok "two records made alike have different ids" '[ "$(jq -r .id "$STUB_DIR/rec")" != "$(jq -r .id "$STUB_DIR/rec2")" ]'
bundled b.json --repo Own3r/Repo 5 rec rec2
ok "bundled, it is a schema 2 bundle naming the repository and the pull request" '[ "$(jq -c "[.schema, .repo, .pr, (.records | length)]" "$STUB_DIR/b.json")" = "[2,\"Own3r/Repo\",5,2]" ]'
run check b.json
ok "which passes the shape check" '[ "$RC" = 0 ]'

# session <file> <model> — a `claude -p --output-format json --verbose` reply: the whole session, its
# own messages on <model>, a subagent's on claude-haiku-5-5, and the cost holding both.
session() {
  jq -n --arg m "$2" '[{type: "system", subtype: "hook_response"},
    {type: "system", subtype: "init", model: $m, cwd: "/SECRET"},
    {type: "assistant", message: {model: $m}},
    {type: "assistant", parent_tool_use_id: "t", message: {model: "claude-haiku-5-5"}},
    {type: "result", subtype: "success", result: "done", total_cost_usd: 1,
     modelUsage: {"claude-haiku-5-5": {costUSD: 0.9}, ($m): {costUSD: 0.1}}}]' > "$STUB_DIR/$1"
}
model_in() { jq -r .model "$STUB_DIR/$1"; }

# SCENARIO: The record names the pinned model that ran
echo "The record names the pinned model that ran:"
new_case
session s.json claude-sonnet-5-5
made rec --run Verify --result s.json --no-findings --model sonnet --effort high
ok "the record names the model the run's own session ran on, and the effort as passed" \
  '[ "$(jq -c "[.model, .effort]" "$STUB_DIR/rec")" = "[\"claude-sonnet-5-5\",\"high\"]" ]'
ok "the subagent's model appears only in the cost's modelUsage" \
  '[ "$(jq -c "del(.cost.modelUsage) | [.. | strings | select(contains(\"haiku\"))]" "$STUB_DIR/rec")" = "[]" ] && [ "$(jq -c ".cost.modelUsage | has(\"claude-haiku-5-5\")" "$STUB_DIR/rec")" = true ]'
ok "and nothing else of the session is in it" '! grep -qE "SECRET|hook_response" "$STUB_DIR/rec"'
jq '{messages: .}' "$STUB_DIR/s.json" > "$STUB_DIR/wrapped.json"
jq -c '.[]' "$STUB_DIR/s.json" > "$STUB_DIR/lines.json"
made wrapped --run Verify --result wrapped.json --no-findings --model sonnet
made lines --run Verify --result lines.json --no-findings --model sonnet
ok "the same from a session under messages, or one message per line" '[ "$(model_in wrapped) $(model_in lines)" = "claude-sonnet-5-5 claude-sonnet-5-5" ]'
jq '. + [{type: "system", subtype: "init", model: "claude-later"}]' "$STUB_DIR/s.json" > "$STUB_DIR/twice.json"
made twice --run Verify --result twice.json --no-findings --model sonnet
ok "a session that opens more than once names the model it first opened on" '[ "$(model_in twice)" = claude-sonnet-5-5 ]'
bundled b.json --repo o/r 5 rec wrapped lines twice
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'

# SCENARIO: A call without a model or an effort is refused
echo "A call without a model or an effort is refused:"
new_case
session s.json claude-sonnet-5-5
bare_run make --run Verify --result s.json --no-findings --effort high
ok "no --model: no record, non-zero, naming the flag" '[ "$RC" != 0 ] && grep -q "^pr-record: .*needs --model" <<<"$OUTPUT" && ! grep -q "^{" <<<"$OUTPUT"'
bare_run make --run Verify --result s.json --no-findings --model sonnet
ok "no --effort: no record, non-zero, naming the flag" '[ "$RC" != 0 ] && grep -q "^pr-record: .*needs --effort" <<<"$OUTPUT" && ! grep -q "^{" <<<"$OUTPUT"'

# SCENARIO: A run with nothing readable keeps the model as passed
echo "A run with nothing readable keeps the model as passed:"
new_case
printf 'killed mid-reply [{"type": "sys\n' > "$STUB_DIR/cut.json"
result alone.json 10 0.10
session odd.json 'not | a model'
for file in missing cut alone odd; do
  made "$file" --run Verify --result "$file.json" --no-findings --model sonnet --effort high
done
ok "a missing result file: the model and effort as passed" '[ "$(jq -c "[.model, .effort]" "$STUB_DIR/missing")" = "[\"sonnet\",\"high\"]" ]'
ok "and so for one that cannot be read" '[ "$(model_in cut)" = sonnet ]'
ok "a reply that shows no model of its session keeps it too, whatever modelUsage names" '[ "$(model_in alone)" = sonnet ]'
ok "and one naming a model no record can hold" '[ "$(model_in odd)" = sonnet ]'
bundled b.json --repo o/r 5 missing cut alone odd
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'

echo "A review record carries the review's risk tier and human-review level from its report:"
new_case
execution review.json 5000 5.00 $'Posted.\n{"findings": '"$(f 1 1 n n n 2)"', "risk": "Medium", "humanReview": "Detailed"}'
made pr --run 'PR Review' --result review.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report --review-from-report --model m --effort max --with-notes
ok "the review holds the tier and the level" '[ "$(jq -c .review "$STUB_DIR/pr")" = "{\"risk\":\"Medium\",\"humanReview\":\"Detailed\"}" ] && [ "$(jq -c .findings.critical "$STUB_DIR/pr")" = 1 ]'
execution follow.json 600 0.60 $'Round posted.\n```json\n{"findings": '"$(f 0 1 n n 2 1)"$', "round": 3, "risk": "High"}\n```'
made fu --follow-up 9 --result follow.json --at 2026-12-04T15:00:00Z --commit "$SHA" --findings-from-report --review-from-report --with-notes
ok "a follow-up round's too, a level the report left out missing, and the round still named from the report" '[ "$(jq -c "[.run, .review]" "$STUB_DIR/fu")" = "[\"Review 2\",{\"risk\":\"High\"}]" ]'
execution odd.json 600 0.60 $'Posted.\n{"findings": '"$(f 0 0 n n n 0)"', "risk": "Severe", "humanReview": "light"}'
made odd --run 'PR Review' --result odd.json --findings-from-report --review-from-report --with-notes
ok "a tier or level the report wrote otherwise is left out, and no review is recorded with neither" '[ "$(jq -c "has(\"review\")" "$STUB_DIR/odd")" = false ] && [[ $(jq -r .id "$STUB_DIR/odd") =~ $UUID4 ]]'
made given --run 'PR Review' --result review.json --findings "$(f 0 0 0 n n 0)" --review-from-report --with-notes
made none --follow-up 1 --result follow.json --no-findings --review-from-report --with-notes
ok "the report is read for the review when the findings come from elsewhere" '[ "$(jq -c "[.review, .findings.critical]" "$STUB_DIR/given")" = "[{\"risk\":\"Medium\",\"humanReview\":\"Detailed\"},0]" ] && [ "$(jq -c "[.run, .review]" "$STUB_DIR/none")" = "[\"Review 2\",{\"risk\":\"High\"}]" ]'
execution plain.json 600 0.60 $'Posted.\n'"$(line 0 0 n n n 0)"
made plain --run 'PR Review' --result plain.json --findings-from-report --review-from-report --with-notes
ok "and so does a report whose findings line gives neither" '[ "$(jq -c "has(\"review\")" "$STUB_DIR/plain")" = false ]'
bundled b.json --repo o/r 5 pr fu odd plain
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'

echo "A record names the gaffer commit that made it, and holds the run's duration and turns:"
new_case
result a.json 1000 1.00
jq '. + {duration_ms: 61234, duration_api_ms: 50210, num_turns: 17}' "$STUB_DIR/a.json" > "$STUB_DIR/timed.json"
made timed --run Verify --result timed.json --no-findings
made untimed --run Verify --result a.json --no-findings
# SCENARIO: a prompt change can be judged
ok "it names the commit of the gaffer checkout it was made from" '[ "$(jq -r .gaffer "$STUB_DIR/timed")" = "$(git -C "$HERE" rev-parse HEAD)" ]'
ok "it holds the duration, API duration and turns the result gave" \
  '[ "$(jq -c "[.durationMs, .durationApiMs, .turns]" "$STUB_DIR/timed")" = "[61234,50210,17]" ]'
ok "a result that gives none leaves all three out" '[ "$(jq -c "[has(\"durationMs\"), has(\"durationApiMs\"), has(\"turns\")]" "$STUB_DIR/untimed")" = "[false,false,false]" ]'
execution exec.json 1000 1.00 done
jq -c 'map(if .type == "result" then . + {duration_ms: 5, num_turns: 2} else . end)' "$STUB_DIR/exec.json" > "$STUB_DIR/exec2.json"
made exec2 --run Verify --result exec2.json --no-findings
ok "the figures are read from an execution file's result message as well, each left out where it is missing" \
  '[ "$(jq -c "[.durationMs, has(\"durationApiMs\"), .turns]" "$STUB_DIR/exec2")" = "[5,false,2]" ]'
jq '. + {duration_ms: -1, duration_api_ms: 1.5, num_turns: "many"}' "$STUB_DIR/a.json" > "$STUB_DIR/odd.json"
made odd --run Verify --result odd.json --no-findings
ok "a figure that is not a whole number of at least nought is left out" '[ "$(jq -c "[has(\"durationMs\"), has(\"durationApiMs\"), has(\"turns\")]" "$STUB_DIR/odd")" = "[false,false,false]" ]'
made nowhere --run Verify --result nowhere.json --no-findings
ok "a run with no reply has none of them, and still names the gaffer commit" '[ "$(jq -c "[has(\"durationMs\"), has(\"gaffer\")]" "$STUB_DIR/nowhere")" = "[false,true]" ]'
bundled b.json --repo o/r 5 timed untimed exec2 odd nowhere
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'

echo "A script outside any git checkout makes no record:"
new_case
result a.json 1000 1.00
mkdir "$STUB_DIR/copy" && cp "$SCRIPT" "$STUB_DIR/copy/pr-record.sh"
OUTPUT="$(cd "$STUB_DIR" && bash copy/pr-record.sh make "${NAMED[@]}" --run Verify --result a.json --no-findings </dev/null 2>"$STUB_DIR/err")"; RC=$?
ok "make refuses, naming the gaffer checkout, and prints no record" '[ "$RC" != 0 ] && [ -z "$OUTPUT" ] && grep -q "gaffer checkout" "$STUB_DIR/err"'

echo "A record says whether the run succeeded or failed, and why:"
new_case
result a.json 1000 1.00
made ok_rec --run Verify --result a.json --no-findings
ok "a run is a success unless it is said to have failed, and a success has no reason" '[ "$(jq -c "[.outcome, has(\"reason\")]" "$STUB_DIR/ok_rec")" = "[\"succeeded\",false]" ]'
made failed_rec --run Pre-review --result a.json --no-findings --outcome failed --reason 'suite red after fixing finding 2'
# SCENARIO: a failed stage is visible
ok "a failed run says so and gives its reason" '[ "$(jq -c "[.outcome, .reason]" "$STUB_DIR/failed_rec")" = "[\"failed\",\"suite red after fixing finding 2\"]" ]'
made no_reason --run Pre-review --result a.json --no-findings --outcome failed
made blank --run Pre-review --result a.json --no-findings --outcome failed --reason $'  \n '
ok "a failure with no reason, or only blanks, has none" '[ "$(jq -c "[has(\"reason\"), .outcome]" "$STUB_DIR/no_reason")" = "[false,\"failed\"]" ] && [ "$(jq -c "has(\"reason\")" "$STUB_DIR/blank")" = false ]'
made messy --run Pre-review --result a.json --no-findings --outcome failed --reason $'one\n\ttwo\xe2\x80\xae| three '"$(head -c 400 /dev/zero | tr '\0' x)"
ok "a reason is made one line with no control or bidirectional character, and cut to 200 characters" \
  '[ "$(jq -r .reason "$STUB_DIR/messy" | cut -c1-20)" = "one  two | three xxx" ] && [ "$(jq ".reason | length" "$STUB_DIR/messy")" = 200 ]'
bundled b.json --repo o/r 5 ok_rec failed_rec no_reason blank messy
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'
refused "an outcome that is neither" make --run Verify --result a.json --no-findings --outcome unknown
refused "a reason on a run that did not fail" make --run Verify --result a.json --no-findings --reason 'because'
refused "a reason with no value" make --run Verify --result a.json --no-findings --outcome failed --reason

echo "A review's record says whether it ran with notes, and no other run's does:"
new_case
result a.json 1000 1.00 "$(line 0 1 n n n 1)"
made with --run 'PR Review' --result a.json --findings-from-report --with-notes
made without --run 'PR Review' --result a.json --findings-from-report --without-notes
made round --follow-up 1 --result a.json --findings-from-report --without-notes
ok "a PR review's record says it ran with notes, or without" \
  '[ "$(jq -c .options "$STUB_DIR/with")" = "{\"withNotes\":true}" ] && [ "$(jq -c .options "$STUB_DIR/without")" = "{\"withNotes\":false}" ]'
ok "a follow-up round's record says the same of its own run" '[ "$(jq -c "[.run, .options]" "$STUB_DIR/round")" = "[\"Review 1\",{\"withNotes\":false}]" ]'
made verify --run Verify --result a.json --no-findings
ok "a stage with no such option records none" '[ "$(jq -c "has(\"options\")" "$STUB_DIR/verify")" = false ]'
bundled b.json --repo o/r 5 with without round verify
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'
refused "a PR review not told whether it ran with notes" make --run 'PR Review' --result a.json --findings-from-report
refused "a follow-up round not told whether it ran with notes" make --follow-up 1 --result a.json --findings-from-report
refused "a run told both" make --run 'PR Review' --result a.json --findings-from-report --with-notes --without-notes
refused "notes asked of a run that has no such option" make --run Verify --result a.json --no-findings --with-notes
refused "no notes asked of a run that has no such option" make --run Build --result a.json --no-findings --without-notes

echo "A model, effort, repository or review is refused where it cannot be recorded:"
new_case
result a.json 1 0.01
refused "an effort that is not one" make --run Verify --result a.json --no-findings --effort extreme
refused "several efforts in one" make --run Verify --result a.json --no-findings --effort 'low medium'
refused "a model with a space in it" make --run Verify --result a.json --no-findings --model 'opus | x'
refused "an empty model" make --run Verify --result a.json --no-findings --model ''
LC_ALL=en_US.UTF-8 run make --run Verify --result a.json --no-findings --model 'claudé'
ok "a model with a letter outside ASCII, whatever the locale" '[ "$RC" != 0 ] && grep -qF "not a model name" <<<"$OUTPUT"'
refused "a variant, which no record carries" make --run Verify --result a.json --no-findings --variant control
refused "a review asked of a run that is not a review" make --run Verify --result a.json --no-findings --review-from-report
refused "a model on a Closed run, which close makes" make --run Closed --result a.json --no-findings --model m
made rec --run Verify --result a.json --no-findings
refused "bundle with a repository that is not owner/name" bundle --repo r 5 rec
refused "bundle with a repository named only by dots" bundle --repo o/.. 5 rec
refused "bundle with --repo and no value" bundle --repo
refused "bundle with --repo after the pull request number" bundle 5 rec --repo o/r
refused "bundle with --repo given twice" bundle --repo o/r 5 rec --repo

echo "The shape check holds a bundle to the schema:"
new_case
result a.json 1000 1.00 $'Posted.\n{"findings": '"$(f 0 1 n n n 1)"', "risk": "Low", "humanReview": "Optional"}'
made rv --run 'PR Review' --result a.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report --review-from-report --model claude-opus-5-5 --effort high --with-notes
closed_pull
(cd "$STUB_DIR" && PATH="$SB/bin:$PATH" bash "$SCRIPT" close "$PR" </dev/null > cl)
bundled good.json --repo o/r 5 rv cl
run check good.json
ok "a review and a Closed record pass" '[ "$RC" = 0 ]'
made md --run Verify --result a.json --no-findings --model 'claude-opus-4-5[1m]' --effort xhigh
bundled md.json --repo o/r 5 md
run check md.json
ok "a model with a context suffix in brackets is made and kept" '[ "$RC" = 0 ] && [ "$(jq -r .model "$STUB_DIR/md")" = "claude-opus-4-5[1m]" ]'
good="$(cat "$STUB_DIR/good.json")"
refuses "a bundle with no repository" 'del(.repo)'
refuses "a repository that is not owner/name" '.repo = "r -->"'
refuses "a bundle marked schema 1, even holding records of today's shape" 'del(.repo) | .schema = 1'
refuses "a record of the old shape, with no id, model, effort, gaffer commit or outcome" '.records[0] |= del(.id, .model, .effort, .gaffer, .outcome, .options, .review)'
refuses "a schema this script does not know" '.schema = 3'
refuses "a bundle with no schema" 'del(.schema)'
refuses "an id that is not a UUID" '.records[0].id = "1234"'
refuses "a record with no id" '.records[0] |= del(.id)'
refuses "a record with no model key" '.records[0] |= del(.model)'
refuses "a record with no effort key" '.records[0] |= del(.effort)'
refuses "a record whose model is null" '.records[0].model = null'
refuses "a record whose effort is null" '.records[0].effort = null'
refuses "a model carrying Markdown" '.records[0].model = "a | b"'
refuses "an effort that is not one" '.records[0].effort = "extreme"'
refuses "a variant of any value" '.records[0].variant = "control"'
refuses "a Closed record with a variant" '.records[1].variant = "control"'
refuses "a record with no gaffer commit" '.records[0] |= del(.gaffer)'
refuses "a gaffer commit that is not a sha" '.records[0].gaffer = "-->"'
refuses "a gaffer commit that is null" '.records[0].gaffer = null'
refuses "a record with no outcome" '.records[0] |= del(.outcome)'
refuses "an outcome that is neither" '.records[0].outcome = "unknown"'
refuses "a reason on a success" '.records[0].reason = "text"'
refuses "an empty reason on a failure" '.records[0] |= (.outcome = "failed" | .reason = "")'
refuses "a reason that is not text" '.records[0] |= (.outcome = "failed" | .reason = 5)'
refuses "a reason of two lines" '.records[0] |= (.outcome = "failed" | .reason = "a\nb")'
refuses "a reason carrying a bidirectional override" '.records[0] |= (.outcome = "failed" | .reason = "a‮b")'
refuses "a reason too long to be one" '.records[0] |= (.outcome = "failed" | .reason = ("x" * 201))'
refuses "a duration that is not a whole number" '.records[0].durationMs = 1.5'
refuses "a negative API duration" '.records[0].durationApiMs = -1'
refuses "turns that are text" '.records[0].turns = "many"'
refuses "an option on a run that has none" '.records[0].run = "Verify" | .records[0] |= del(.review)'
refuses "a review with no options" '.records[0] |= del(.options)'
refuses "options that are not an object" '.records[0].options = true'
refuses "withNotes that is not true or false" '.records[0].options.withNotes = "yes"'
refuses "an unknown option" '.records[0].options.verbose = true'
refuses "a Closed record with a gaffer commit" '.records[1].gaffer = "0123456"'
refuses "a Closed record with an outcome" '.records[1].outcome = "succeeded"'
refuses "a tier that is not one" '.records[0].review.risk = "Severe"'
refuses "a review with an unknown key" '.records[0].review.why = "text"'
refuses "a review on a run that is not a review" '.records[0].run = "Verify" | .records[0] |= del(.options)'
refuses "a Closed record with a cost" '.records[1].cost = {type: "result"}'
refuses "a Closed record with a model" '.records[1].model = null'
refuses "a Closed record with no close" '.records[1] |= del(.close)'
refuses "a close on a record that is not Closed" '.records[0].close = .records[1].close'
refuses "a title carrying a line break" '.records[1].close.title = "a\n| x |"'
refuses "a title carrying a line separator" '.records[1].close.title = "a b"'
refuses "a title carrying a bidirectional override" '.records[1].close.title = "a‮b"'
refuses "a title carrying a C1 control" '.records[1].close.title = "a\u0085b"'
refuses "a repository named only by dots" '.repo = "o/.."'
refuses "a title too long to be one" '.records[1].close.title = ("x" * 300)'
refuses "merged that is not true or false" '.records[1].close.merged = "yes"'
refuses "a close time that is not one" '.records[1].close.closedAt = "yesterday"'
refuses "a line count that is not a whole number" '.records[1].close.lines.code.added = 1.5'
refuses "a line class this schema does not know" '.records[1].close.lines.config = {added: 0, deleted: 0}'
refuses "a line class missing" '.records[1].close.lines |= del(.docs)'

echo "A closed pull request's Closed record counts its lines from GitHub's file list:"
new_case
printf '%s\n' '[{"filename": "src/App/Main.cs", "additions": 10, "deletions": 2},
  {"filename": "src/App.Tests/MainTests.cs", "additions": 30, "deletions": 1},
  {"filename": "chain/x.tests.sh", "additions": 5, "deletions": 0},
  {"filename": "README.md", "additions": 4, "deletions": 4},
  {"filename": "docs/a/b.md", "additions": 1, "deletions": 0},
  {"filename": "notes.markdown", "additions": 7, "deletions": 7},
  {"filename": "READMEXmd", "additions": 100, "deletions": 0},
  {"filename": "testsX/a.cs", "additions": 200, "deletions": 0},
  {"filename": "tests/deep/a.cs", "additions": 1000, "deletions": 0},
  {"filename": "tests/x.md", "additions": 50000, "deletions": 7},
  {"filename": "spec/a.cs", "additions": 3, "deletions": 0},
  {"filename": "spec/ab.cs", "additions": 300, "deletions": 0},
  {"filename": "guide/x.txt", "additions": 2, "deletions": 0},
  {"filename": "guide/sub/x.txt", "additions": 400, "deletions": 0}]' > "$STUB_DIR/files.json"
printf '{"title": "Count the lines", "state": "closed", "merged": true, "closed_at": "2026-12-07T17:59:24Z", "merge_commit_sha": "%s", "head": {"sha": "abcdef0"}, "changed_files": 14}\n' "$SHA" > "$STUB_DIR/pull.json"
printf '%s\n' '{"clone": "~/x", "stats": {"repo": "o/stats", "lines": {"tests": ["**/*.Tests/**", "**/*.tests.sh", "tests/**", "spec/?.cs"], "docs": ["**/*.md", "guide/*.txt"]}}}' > "$STUB_DIR/settings.json"
run close "$PR"
ok "it names the pull request's title, that it merged, and when it closed" '[ "$RC" = 0 ] && [ "$(jq -c "[.run, .at, .commit, .close.title, .close.merged, .close.closedAt]" <<<"$OUTPUT")" = "[\"Closed\",\"2026-12-07T17:59:24Z\",\"$SHA\",\"Count the lines\",true,\"2026-12-07T17:59:24Z\"]" ]'
ok "it sorts each file by the setting's patterns, tests before docs, the rest code" '[ "$(jq -c .close.lines <<<"$OUTPUT")" = "{\"code\":{\"added\":1017,\"deleted\":9},\"tests\":{\"added\":51038,\"deleted\":8},\"docs\":{\"added\":7,\"deleted\":4}}" ]'
ok "it has an id, and no cost, findings, model, effort, gaffer commit or outcome" '[[ $(jq -r .id <<<"$OUTPUT") =~ $UUID4 ]] && [ "$(jq -c "[has(\"cost\"), has(\"findings\"), has(\"model\"), has(\"effort\"), has(\"gaffer\"), has(\"outcome\"), has(\"variant\")]" <<<"$OUTPUT")" = "[false,false,false,false,false,false,false]" ]'
ok "it reads main's settings, never the pull request's, as the raw file" 'grep -qF "contents/.gaffer/chain.json?ref=main|-H|Accept: application/vnd.github.raw|" "$STUB_DIR/gh-log"'
printf '%s\n' '{"clone": "~/x", "stats": {"repo": "o/stats"}}' > "$STUB_DIR/settings.json"
run close "$PR"
ok "with no lines named, Markdown is docs and nothing is tests" '[ "$RC" = 0 ] && [ "$(jq -c .close.lines <<<"$OUTPUT")" = "{\"code\":{\"added\":2057,\"deleted\":10},\"tests\":{\"added\":0,\"deleted\":0},\"docs\":{\"added\":50005,\"deleted\":11}}" ]'
printf '%s\n' '{"stats": {"repo": "o/stats", "lines": {"tests": null, "docs": null}}}' > "$STUB_DIR/settings.json"
run close "$PR"
ok "and so with each field of lines null" '[ "$RC" = 0 ] && [ "$(jq -c .close.lines.tests <<<"$OUTPUT")" = "{\"added\":0,\"deleted\":0}" ] && [ "$(jq -c .close.lines.docs <<<"$OUTPUT")" = "{\"added\":50005,\"deleted\":11}" ]'
rm "$STUB_DIR/settings.json"
run close "$PR"
ok "and so with no settings file on main" '[ "$RC" = 0 ] && [ "$(jq -c .close.lines.docs <<<"$OUTPUT")" = "{\"added\":50005,\"deleted\":11}" ]'
printf '{"title": "Abandoned", "state": "closed", "merged": false, "closed_at": "2026-12-07T18:00:00Z", "merge_commit_sha": "1234567", "head": {"sha": "%s"}}\n' "$SHA" > "$STUB_DIR/pull.json"
run close "$PR"
ok "a pull request closed unmerged says so, on its head commit" '[ "$RC" = 0 ] && [ "$(jq -c "[.close.merged, .commit]" <<<"$OUTPUT")" = "[false,\"$SHA\"]" ]'
jq -n --arg t "$(printf 'Line one\nline two\t%0300d' 0)" --arg s "$SHA" '{title: $t, state: "closed", merged: true, closed_at: "2026-12-07T18:00:00Z", merge_commit_sha: $s, head: {sha: $s}}' > "$STUB_DIR/pull.json"
run close "$PR"
printf '%s\n' "$OUTPUT" > "$STUB_DIR/cl"
bundled b.json --repo o/r 5 cl
ok "a title with control characters, or too long, is made one the shape check keeps" '[ "$(jq -r .close.title "$STUB_DIR/cl" | head -c 18)" = "Line one line two " ] && bash "$SCRIPT" check "$STUB_DIR/b.json"'
jq '.title = "a b‮c\u0085d"' "$STUB_DIR/pull.json" > "$STUB_DIR/p" && mv "$STUB_DIR/p" "$STUB_DIR/pull.json"
run close "$PR"
ok "and so is one with a line separator, a bidirectional override or a C1 control" '[ "$RC" = 0 ] && [ "$(jq -r .close.title <<<"$OUTPUT")" = "a b c d" ]'

echo "A Closed record is refused where it could not be counted:"
for fault in gh-fail-pull gh-fail-files gh-fail-settings no-main open short; do
  new_case
  closed_pull
  if [ "$fault" = short ]; then jq '.changed_files = 3001' "$STUB_DIR/pull.json" > "$STUB_DIR/p" && mv "$STUB_DIR/p" "$STUB_DIR/pull.json"
  elif [ "$fault" = open ]; then jq '.state = "open" | .closed_at = null' "$STUB_DIR/pull.json" > "$STUB_DIR/p" && mv "$STUB_DIR/p" "$STUB_DIR/pull.json"; else touch "$STUB_DIR/$fault"; fi
  run close "$PR"
  ok "$fault: refused, with no record printed" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && ! grep -q "^{" <<<"$OUTPUT"'
done
new_case
closed_pull
printf '{"stats": {"repo": "o/stats", "lines": {"tests": "**/*.cs"}}}\n' > "$STUB_DIR/settings.json"
run close "$PR"
ok "a lines setting of the wrong shape is refused, not read as the default" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && ! grep -q "^{" <<<"$OUTPUT"'
printf '{"stats": {"repo": "o/stats", "lines": false}}\n' > "$STUB_DIR/settings.json"
run close "$PR"
ok "and so is lines set to false" '[ "$RC" != 0 ] && ! grep -q "^{" <<<"$OUTPUT"'
printf '' > "$STUB_DIR/settings.json"
run close "$PR"
ok "and so is a settings file with nothing in it" '[ "$RC" != 0 ] && ! grep -q "^{" <<<"$OUTPUT"'
new_case
awk 'BEGIN { printf "["; for (i = 0; i < 4000; i++) printf "%s{\"filename\": \"src/a/long/path/to/some/file%05d.cs\", \"additions\": 1, \"deletions\": 0}", (i ? "," : ""), i; print "]" }' > "$STUB_DIR/files.json"
printf '{"title": "Big", "state": "closed", "merged": true, "closed_at": "2026-12-07T18:00:00Z", "merge_commit_sha": "%s", "head": {"sha": "%s"}, "changed_files": 4000}\n' "$SHA" "$SHA" > "$STUB_DIR/pull.json"
run close "$PR"
ok "a pull request with thousands of files is counted" '[ "$RC" = 0 ] && [ "$(jq -c .close.lines.code <<<"$OUTPUT")" = "{\"added\":4000,\"deleted\":0}" ]'
run close https://github.com/o/r/issues/5
ok "a URL that is not a pull request's is refused" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT"'

echo "The stats repository is the one main's settings name:"
new_case
printf '%s\n' '{"clone": "~/x", "stats": {"repo": "Own3r/Repo-stats", "lines": {"docs": ["**/*.md"]}}}' > "$STUB_DIR/settings.json"
run stats-repo o/r
ok "it is printed, exactly as the setting spells it" '[ "$RC" = 0 ] && [ "$OUTPUT" = Own3r/Repo-stats ] && grep -qF "contents/.gaffer/chain.json?ref=main" "$STUB_DIR/gh-log"'
printf '%s\n' '{"clone": "~/x"}' > "$STUB_DIR/settings.json"
run stats-repo o/r
ok "with no stats entry nothing is printed, and that is no failure" '[ "$RC" = 0 ] && [ -z "$OUTPUT" ]'
rm "$STUB_DIR/settings.json"
run stats-repo o/r
ok "and so with no settings file on main" '[ "$RC" = 0 ] && [ -z "$OUTPUT" ]'
for bad in '{"stats": {"repo": "no-owner"}}' '{"stats": {"repo": ""}}' '{"stats": "o/stats"}' '{"stats": {"lines": {}}}' 'not json'; do
  printf '%s\n' "$bad" > "$STUB_DIR/settings.json"
  run stats-repo o/r
  ok "a stats entry that names no repository is refused, printing none: $bad" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && ! grep -qv "^pr-record: \|^usage\|^ " <<<"$OUTPUT"'
done
ok "and a file that is not JSON is called that" 'grep -qF "is not a JSON object" <<<"$OUTPUT"'
rm "$STUB_DIR/settings.json"
for fault in gh-fail-settings no-main no-repo; do
  touch "$STUB_DIR/$fault"
  run stats-repo o/r
  ok "$fault: a failure, not an absent entry" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && [ -z "$(grep -v "^pr-record: \|^gh: " <<<"$OUTPUT")" ]'
  rm "$STUB_DIR/$fault"
done
refused "stats-repo with no repository" stats-repo
refused "ship with no bundle" ship o/r-stats
run stats-repo not-a-repo
ok "a repository that is not owner/name is refused" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT"'

echo "Shipping dispatches the stats repository's record workflow with the bundle:"
new_case
result a.json 1000 1.00
made rec --run Verify --result a.json --at 2026-12-04T11:00:00Z --findings "$(f 0 1 2 n 1 1)" --model m --effort high
bundled b2.json --repo o/r 5 rec
run ship o/r-stats b2.json
ok "the dispatch names gaffer-record.yml in the stats repository" '[ "$RC" = 0 ] && grep -qF "workflow|run|gaffer-record.yml|--repo|o/r-stats|" "$STUB_DIR/gh-log"'
ok "with the pull request number and the bundle as its inputs" '[ "$(head -1 "$STUB_DIR/dispatched")" = "pr=5" ] && [ "$(sed -n "2s/^record=//p" "$STUB_DIR/dispatched" | jq -c .)" = "$(jq -c . "$STUB_DIR/b2.json")" ]'
printf '%s\n' '{"schema":1,"pr":5,"records":[{"run":"Verify","at":"2026-12-07T10:00:00Z","commit":null,"cost":null}]}' > "$STUB_DIR/b1.json"
rm -f "$STUB_DIR/gh-log"
for refused in "a schema 1 bundle:b1.json:is not a record bundle this script can keep" "a file that is no bundle:a.json:is not a record bundle" "a missing file:nothing.json:is not a record bundle"; do
  IFS=: read -r name file says <<<"$refused"
  run ship o/r-stats "$file"
  ok "$name is refused, saying so, and nothing is dispatched" '[ "$RC" != 0 ] && grep -qF "$says" <<<"$OUTPUT" && ! grep -q "^workflow|" "$STUB_DIR/gh-log" 2>/dev/null'
done
run ship no-owner b2.json
ok "a stats repository that is not owner/name is refused" '[ "$RC" != 0 ] && ! grep -q "^workflow|" "$STUB_DIR/gh-log" 2>/dev/null'
jq --arg t "$(printf '%070000d' 0)" '.records[0].cost.modelUsage[$t] = {}' "$STUB_DIR/b2.json" > "$STUB_DIR/big.json"
run ship o/r-stats big.json
ok "a bundle too large for a dispatch's input is refused, saying so" '[ "$RC" != 0 ] && grep -qF "too large" <<<"$OUTPUT" && ! grep -q "^workflow|" "$STUB_DIR/gh-log" 2>/dev/null'
touch "$STUB_DIR/gh-fail-dispatch"
run ship o/r-stats b2.json
ok "a refused dispatch is a failure" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT"'

# it <n|-> <severity> <kind> <verdict> [outcome|-] [reason|-] — one finding entry; `-` leaves a field out.
it() {
  jq -n -c --arg n "$1" --arg s "$2" --arg k "$3" --arg v "$4" --arg o "${5--}" --arg r "${6--}" '
    (if $n == "-" then {} else {n: ($n | tonumber)} end)
    + {severity: $s, kind: $k, file: "commands/review-pr.md", line: 12, summary: "A claim about the line", verdict: $v}
    + (if $o == "-" then {} else {outcome: $o} end) + (if $r == "-" then {} else {reason: $r} end)'
}
# detailed <counts-json> <item-json>… — a findings object holding those counts and entries.
detailed() { local c=$1; shift; printf '%s\n' "$@" | jq -s -c --argjson c "$c" '$c + {items: .}'; }

# SCENARIO: noise is visible
echo "Each finding a review raised is recorded as an entry, and the counts are derived from them:"
new_case
# The counts the model gave disagree with its entries, and the entries win.
review_line=$(jq -n -c --argjson f "$(detailed "$(f 9 9 n n n 9)" \
  "$(it 1 critical correctness confirmed open)" "$(it 2 major tests confirmed open)" "$(it 3 minor conventions confirmed open)" \
  "$(it - major security rejected)" "$(it - minor other rejected)")" '{findings: $f, risk: "Low", humanReview: "Optional"}')
result a.json 1000 1.00 $'Posted.\n'"$review_line"
made rec --run 'PR Review' --result a.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report --review-from-report --with-notes --review-id 4242
ok "the record holds all five entries, the two the verifier rejected among them" \
  '[ "$(jq -c "[(.items | length), ([.items[] | select(.verdict == \"rejected\")] | length)]" "$STUB_DIR/rec")" = "[5,2]" ]'
ok "each entry has its severity, kind, place, summary and verdict" \
  '[ "$(jq -c ".items[0] | [.severity, .kind, .file, .line, .summary, .verdict, .outcome]" "$STUB_DIR/rec")" = "[\"critical\",\"correctness\",\"commands/review-pr.md\",12,\"A claim about the line\",\"confirmed\",\"open\"]" ]'
ok "a rejected entry carries no outcome" '[ "$(jq -c "[.items[3:][] | has(\"outcome\")]" "$STUB_DIR/rec")" = "[false,false]" ]'
ok "only the confirmed entries are counted, whatever counts were given; not looked for stays so" \
  '[ "$(jq -c ".findings" "$STUB_DIR/rec")" = "$(fc 1 1 1 n n 3)" ]'
ok "the review that posted them is named, so a later round can settle them" '[ "$(jq -c .reviewId "$STUB_DIR/rec")" = 4242 ]'
bundled b.json --repo o/r 5 rec
run check b.json
ok "and the bundle passes the shape check" '[ "$RC" = 0 ]'

echo "Entries from a stage that fixes its own findings give fixed and left their per-stage meaning:"
new_case
result a.json 1000 1.00
made pre --run Pre-review --result a.json --commit "$SHA" --findings "$(detailed "$(f 0 0 0 0 0 0)" \
  "$(it - critical correctness confirmed fixed)" "$(it - major contracts confirmed left out-of-scope)" "$(it - minor conventions confirmed left deferred)" \
  "$(it - mechanical conventions confirmed fixed)" "$(it - mechanical tests confirmed left not-worth-fixing)" \
  "$(it - minor other unverified left deferred)" "$(it - major tests rejected)")"
ok "counts are the confirmed entries by severity, fixed those fixed and left those confirmed and not fixed" \
  '[ "$(jq -c .findings "$STUB_DIR/pre")" = "$(fc 1 1 1 2 2 3)" ]'
ok "an entry dropped before verification is recorded, not verified, left as deferred" \
  '[ "$(jq -c "[.items[5] | .verdict, .outcome, .reason]" "$STUB_DIR/pre")" = "[\"unverified\",\"left\",\"deferred\"]" ]'
made verify --run Verify --result a.json --findings "$(detailed "$(f 0 0 0 n 0 0)" "$(it - major tests confirmed fixed)" "$(it - minor tests confirmed left deferred)")"
ok "a count given as not looked for stays so while nothing contradicts it" '[ "$(jq -c .findings "$STUB_DIR/verify")" = "$(fc 0 1 1 n 1 1)" ]'
made nonotes --run 'PR Review' --result a.json --commit "$SHA" --without-notes --findings "$(detailed "$(f 0 1 n n 0 1)" "$(it 1 major tests confirmed open)" "$(it - minor conventions unverified left deferred)")"
ok "a note a verifier confirmed in a run without notes is recorded unverified, so minor stays not looked for and left counts no note" \
  '[ "$(jq -c .findings "$STUB_DIR/nonotes")" = "$(fc 0 1 n n 0 1)" ]'
made none --run Verify --result a.json --findings "$(f 0 1 1 n 1 1)"
ok "a record whose findings have no entries has none, and keeps the counts it was given" \
  '[ "$(jq -c "[has(\"items\"), .findings]" "$STUB_DIR/none")" = "[false,$(fc 0 1 1 n 1 1)]" ]'
bundled b.json --repo o/r 5 pre verify none
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'

# SCENARIO: a later round settles an outcome
echo "A follow-up round records the outcome of earlier findings against them:"
new_case
round_line=$(jq -n -c --argjson f "$(detailed "$(f 0 0 0 n 0 0)" "$(it 7 major tests confirmed open)" "$(it 8 minor tests confirmed left deferred)")" \
  '{findings: ($f + {settled: [{review: 4242, n: 1, outcome: "fixed"}, {review: 4242, n: 2, outcome: "no-change-needed"}, {review: 4242, n: 3, outcome: "open"}]}), round: 2}')
result a.json 1000 1.00 $'Posted.\n'"$round_line"
made fu --follow-up 1 --result a.json --at 2026-12-04T15:00:00Z --commit "$SHA" --findings-from-report --with-notes --review-id 4300
ok "the record names each earlier finding by review and number, with its outcome" \
  '[ "$(jq -c "[.settled[] | [.review, .n, .outcome]]" "$STUB_DIR/fu")" = "[[4242,1,\"fixed\"],[4242,2,\"no-change-needed\"],[4242,3,\"open\"]]" ]'
ok "fixed is the earlier findings fixed or accepted, and left every finding still open, new ones included and notes not" \
  '[ "$(jq -c .findings "$STUB_DIR/fu")" = "$(fc 0 1 1 n 2 2)" ]'
ok "the round's own findings are numbered on, and the round names its review" '[ "$(jq -c "[.items[].n, .reviewId]" "$STUB_DIR/fu")" = "[7,8,4300]" ]'
bundled b.json --repo o/r 5 fu
run check b.json
ok "and the bundle passes the shape check" '[ "$RC" = 0 ]'
good="$(cat "$STUB_DIR/b.json")"
refuses "an outcome a settlement may not take" '.records[0].settled[0].outcome = "left"'
refuses "a capitalised settlement outcome" '.records[0].settled[0].outcome = "Fixed" | .records[0].findings.fixed = 1'
refuses "a settlement with no review" 'del(.records[0].settled[0].review)'
refuses "a settlement naming review 0" '.records[0].settled[0].review = 0'
refuses "a settlement with no number" 'del(.records[0].settled[0].n)'
refuses "a settlement with an extra key" '.records[0].settled[0].why = "x"'
refuses "settlements that are not a list" '.records[0].settled = {}'
refuses "counts that disagree with the settlements" '.records[0].findings.fixed = 0'
refuses "a review id of nought" '.records[0].reviewId = 0'
refuses "a review id written as text" '.records[0].reviewId = "4300"'

echo "The shape check holds entries to the documented list and bounds:"
new_case
result a.json 1000 1.00 $'Posted.\n'"$review_line"
made rec --run 'PR Review' --result a.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report --with-notes --review-id 4242
bundled b.json --repo o/r 5 rec
good="$(cat "$STUB_DIR/b.json")"
refuses "a kind outside the list" '.records[0].items[0].kind = "style"'
refuses "a capitalised severity" '.records[0].items[0].severity = "Critical" | .records[0].findings.critical = 0'
refuses "a capitalised kind" '.records[0].items[0].kind = "Correctness"'
refuses "a capitalised verdict" '.records[0].items[0].verdict = "Confirmed" | .records[0].findings.critical = 0 | .records[0].findings.left = 2'
refuses "a capitalised outcome" '.records[0].items[0].outcome = "Open"'
refuses "a capitalised reason" '.records[0].items[0] |= (.outcome = "left" | .reason = "Deferred")'
refuses "a severity outside the four" '.records[0].items[0].severity = "blocker"'
refuses "a verdict outside the three" '.records[0].items[0].verdict = "maybe"'
refuses "an outcome outside the four" '.records[0].items[0].outcome = "done"'
refuses "an outcome on a rejected entry" '.records[0].items[3].outcome = "fixed"'
refuses "no outcome on a confirmed entry" 'del(.records[0].items[0].outcome)'
refuses "a left reason on an entry that is not left" '.records[0].items[0].reason = "deferred"'
refuses "a left entry with no reason" '.records[0].items[0].outcome = "left"'
refuses "a reason outside the four" '.records[0].items[0] |= (.outcome = "left" | .reason = "because")'
refuses "a summary with a line break" '.records[0].items[0].summary = "a\nb"'
refuses "a summary with a bidirectional override" '.records[0].items[0].summary = "a‮b"'
refuses "a summary of 201 characters" '.records[0].items[0].summary = ([range(201) | "x"] | join(""))'
refuses "an empty summary" '.records[0].items[0].summary = ""'
refuses "a path that climbs out" '.records[0].items[0].file = "../etc/passwd"'
refuses "an absolute path" '.records[0].items[0].file = "/etc/passwd"'
refuses "a path with a line break" '.records[0].items[0].file = "a\nb"'
refuses "a path with a pipe" '.records[0].items[0].file = "a|b"'
refuses "a line of nought" '.records[0].items[0].line = 0'
refuses "a line that is not whole" '.records[0].items[0].line = 1.5'
refuses "a number of nought" '.records[0].items[0].n = 0'
refuses "two entries with one number" '.records[0].items[1].n = .records[0].items[0].n'
refuses "a key the entry does not have" '.records[0].items[0].note = "x"'
refuses "entries that are not a list" '.records[0].items = {}'
refuses "counts that disagree with the entries" '.records[0].findings.critical = 2'
refuses "a left count that disagrees with the entries" '.records[0].findings.left = 0'
refuses "settlements on a round that is not a follow-up" '.records[0].settled = [{review: 1, n: 1, outcome: "fixed"}]'
refuses "entries on a run that reviews nothing" '.records[0].run = "Build" | del(.records[0].options)'
refuses "a truncation marker beside the entries it says were dropped" '.records[0].truncated = true'
refuses "a truncation marker that is false" 'del(.records[0].items) | .records[0].truncated = false'
printf '%s\n' "$good" | jq -c 'del(.records[0].items) | .records[0].truncated = true' > "$STUB_DIR/trunc.json"
run check trunc.json
ok "a record marked truncated, without entries and keeping its counts, is kept" '[ "$RC" = 0 ]'
printf '%s\n' "$good" | jq -c '.records[0].items[0] |= (.file = null | .line = null)' > "$STUB_DIR/nofile.json"
run check nofile.json
ok "an entry with no place, as one about the pull request itself, is kept" '[ "$RC" = 0 ]'
printf '%s\n' "$good" | jq -c '.records[0].items[0].summary = ([range(200) | "x"] | join(""))' > "$STUB_DIR/long.json"
run check long.json
ok "a summary of 200 characters is kept" '[ "$RC" = 0 ]'

echo "Wrong invocation of make with entries is refused:"
new_case
result a.json 1000 1.00
refused "--review-id on a run that is no review" make --run Build --result a.json --no-findings --review-id 5
refused "--review-id of nought" make --run 'PR Review' --result a.json --no-findings --with-notes --review-id 0
refused "--review-id that is not a number" make --run 'PR Review' --result a.json --no-findings --with-notes --review-id abc
made nothing --run Build --result a.json --findings "$(detailed "$(f 0 1 0 0 0 1)" "$(it - major tests confirmed open)")"
ok "entries on a stage that reviews nothing are not kept, and the counts stand as given" \
  '[ "$(jq -c "[has(\"items\"), .findings]" "$STUB_DIR/nothing")" = "[false,$(fc 0 1 0 0 0 1)]" ]'
made slip --run Verify --result a.json --findings "$(detailed "$(f 0 2 0 n 0 2)" "$(it - major tests confirmed open)" "$(it - major style confirmed open)")"
ok "one entry the shape check would refuse costs the record its entries, not its counts" \
  '[ "$(jq -c "[has(\"items\"), .findings]" "$STUB_DIR/slip")" = "[false,$(fc 0 2 0 n 0 2)]" ]'
made badround --follow-up 1 --result a.json --with-notes --findings "$(detailed "$(f 0 2 0 n 1 2)" "$(it - major tests confirmed open)" "$(it - major style confirmed open)" | jq -c '. + {settled: [{review: 4242, n: 1, outcome: "fixed"}]}')"
ok "a round's one refused entry costs it its settlements too, and its counts stand" \
  '[ "$(jq -c "[has(\"items\"), has(\"settled\"), .findings]" "$STUB_DIR/badround")" = "[false,false,$(fc 0 2 0 n 1 2)]" ]'
made badsettled --follow-up 1 --result a.json --with-notes --findings "$(detailed "$(f 0 2 0 n 1 2)" "$(it - major tests confirmed open)" | jq -c '. + {settled: [{review: 4242, n: 1, outcome: "bogus"}]}')"
ok "a round's refused settlement costs it its entries too, and its counts stand" \
  '[ "$(jq -c "[has(\"items\"), has(\"settled\"), .findings]" "$STUB_DIR/badsettled")" = "[false,false,$(fc 0 2 0 n 1 2)]" ]'
made lone --run Verify --result a.json --findings "$(detailed "$(f 0 2 0 n 0 2)" "$(it - major tests confirmed open)")"
ok "entries that are all good are kept" '[ "$(jq -c "[has(\"items\"), .findings.major]" "$STUB_DIR/lone")" = "[true,1]" ]'

# noted <name> <make args…> — made, keeping what make said on stderr in <name>.err and its status in RC.
noted() { local name=$1; shift; made "$name" "$@" 2>"$STUB_DIR/$name.err"; RC=$?; OUTPUT=$(cat "$STUB_DIR/$name.err"); }
# entry <jq filter> — a confirmed, open, major entry, changed by the filter.
entry() { it - major tests confirmed open | jq -c "$1"; }

# SCENARIO: A long summary is cut, not fatal
echo "A summary past 200 characters is cut, and every entry is kept:"
new_case
result a.json 1000 1.00
noted cut --run Verify --result a.json --findings "$(detailed "$(f 0 9 9 n 0 9)" \
  "$(entry .)" "$(entry '.summary = ("é" * 199) + "yz"')" "$(it - minor conventions confirmed left deferred)")"
ok "the record holds all three entries, the long summary cut to its first 200 characters" \
  '[ "$(jq -c "[.items[].summary]" "$STUB_DIR/cut")" = "$(jq -n -c "[\"A claim about the line\", (\"é\" * 199) + \"y\", \"A claim about the line\"]")" ]'
ok "the counts are the entries', and nothing is said, since nothing was dropped" \
  '[ "$RC" = 0 ] && [ "$(jq -c .findings "$STUB_DIR/cut")" = "$(fc 0 2 1 n 0 3)" ] && [ ! -s "$STUB_DIR/cut.err" ]'

# SCENARIO: A path the record cannot keep is dropped, not fatal
echo "A path the record cannot keep is dropped with its line, and every entry is kept:"
new_case
result a.json 1000 1.00
kept=$(entry '.file = "stats/pr-record.sh"')
noted paths --run Verify --result a.json --findings "$(detailed "$(f 0 9 0 n 0 9)" \
  "$(entry '.file = "/home/me/repo/a.sh"')" "$(entry '.file = "../a.sh"')" "$(entry '.file = "a/../b"')" \
  "$(entry '.file = "café.md"')" "$(entry '.file = "a|b"')" "$(entry '.file = ""')" "$(entry '.file = ("x" * 301)')" \
  "$(entry '.file = 5')" "$(entry 'del(.line) | .file = "/a"')" "$(entry '.file = "/a" | .line = 0')" "$kept")"
ok "each such entry is held with file and line both null" \
  '[ "$RC" = 0 ] && [ "$(jq -c "[.items[:-1][] | [has(\"file\"), .file, has(\"line\"), .line]] | [length, unique]" "$STUB_DIR/paths")" = "[10,[[true,null,true,null]]]" ]'
ok "and every other entry is as given" '[ "$(jq -c ".items[-1]" "$STUB_DIR/paths")" = "$kept" ] && [ ! -s "$STUB_DIR/paths.err" ]'

echo "A record with repaired entries is one the stats repository keeps and lists:"
new_case
result a.json 1000 1.00
noted fixedup --run Verify --result a.json --findings "$(detailed "$(f 0 2 0 n 0 2)" \
  "$(entry '.summary = ("x" * 201)')" "$(entry '.file = "/etc/passwd"')")"
bundled b.json --repo o/r 5 fixedup
run check b.json
ok "it passes the shape check" '[ "$RC" = 0 ]'
(cd "$STUB_DIR" && bash "$HERE/stats.sh" store b.json root && bash "$HERE/stats.sh" build root) >/dev/null 2>&1
ok "and the build puts each of its entries in findings.csv" '[ "$(wc -l < "$STUB_DIR/root/out/findings.csv" | tr -d " ")" = 3 ]'

# SCENARIO: A capitalised value keeps the list
echo "A value off its list only by its capitals is recorded in lower case, and every entry is kept:"
new_case
result a.json 1000 1.00
noted minors --run Pre-review --result a.json --findings "$(detailed "$(f 0 0 2 n 0 2)" \
  "$(it - Minor conventions confirmed left deferred)" "$(it - Minor tests confirmed left deferred)")"
ok "every entry is held with the severity in lower case, and nothing is said" \
  '[ "$RC" = 0 ] && [ "$(jq -c "[.items[].severity]" "$STUB_DIR/minors")" = "[\"minor\",\"minor\"]" ] && [ ! -s "$STUB_DIR/minors.err" ]'
noted shouted --run Verify --result a.json --findings "$(detailed "$(f 9 9 9 n 9 9)" \
  "$(it - CRITICAL Correctness Confirmed Fixed)" "$(it - Major CALL-CHAIN CONFIRMED Left Out-Of-Scope)" "$(it - minor Other Rejected)")"
ok "so are kind, verdict, outcome and reason" \
  '[ "$(jq -c "[.items[] | [.severity, .kind, .verdict, .outcome, .reason]]" "$STUB_DIR/shouted")" = "[[\"critical\",\"correctness\",\"confirmed\",\"fixed\",null],[\"major\",\"call-chain\",\"confirmed\",\"left\",\"out-of-scope\"],[\"minor\",\"other\",\"rejected\",null,null]]" ]'
ok "and the counts are those of the converted entries" '[ "$(jq -c .findings "$STUB_DIR/shouted")" = "$(fc 1 1 0 n 1 1)" ]'
round_findings=$(detailed "$(f 0 0 0 n 0 0)" "$(it 7 Major Tests Confirmed Open)" \
  | jq -c '. + {settled: [{review: 4242, n: 1, outcome: "Fixed"}, {review: 4242, n: 2, outcome: "No-Change-Needed"}, {review: 4242, n: 3, outcome: "OPEN"}]}')
noted settledcaps --follow-up 1 --result a.json --with-notes --findings "$round_findings"
ok "and a settled finding's outcome" \
  '[ "$(jq -c "[.settled[].outcome]" "$STUB_DIR/settledcaps")" = "[\"fixed\",\"no-change-needed\",\"open\"]" ] && [ "$(jq -c .findings "$STUB_DIR/settledcaps")" = "$(fc 0 1 0 n 2 2)" ]'
bundled b.json --repo o/r 5 minors shouted settledcaps
run check b.json
ok "and the bundle passes the shape check" '[ "$RC" = 0 ]'

# SCENARIO: A clearly wrong entry still costs the list, and says so
echo "A clearly wrong entry costs the record its entries, and make says so:"
new_case
result a.json 1000 1.00
# said_dropped <record> <run> — one line on stderr, naming the run and saying its entries were
# dropped. chain.sh quotes a line opening "pr-record: " as why a record could not be made.
said_dropped() {
  [ "$(wc -l < "$STUB_DIR/$1.err" | tr -d ' ')" = 1 ] && grep -qF "$2" "$STUB_DIR/$1.err" \
    && grep -q "entries.*dropped\|dropped.*entries" "$STUB_DIR/$1.err" && ! grep -q "^pr-record: " "$STUB_DIR/$1.err"
}
# costs_the_list <record> <run> <counts> — the record was still made, with no entries or
# settlements and the counts as given, and make said so.
costs_the_list() {
  [ "$RC" = 0 ] && [ "$(jq -c '[has("items"), has("settled"), .findings]' "$STUB_DIR/$1")" = "[false,false,$3]" ] && said_dropped "$1" "$2"
}
while IFS= read -r slip; do
  noted wrong --run Verify --result a.json --findings "$(detailed "$(f 0 2 0 n 0 2)" "$(entry .)" "$(entry "$slip")")"
  ok "an entry with $slip is not repaired" 'costs_the_list wrong Verify "$(fc 0 2 0 n 0 2)"'
done <<'SLIPS'
.kind = "style"
.line = 0
.line = -3
.summary = ""
.summary = 5
.summary = "a\nb"
.summary = "a\u2028b"
.summary = "a\u202eb"
.summary = "a\u0007" + ("x" * 300)
SLIPS
noted round --follow-up 1 --result a.json --with-notes --findings "$(jq -n -c --argjson f "$(f 0 0 0 n 1 0)" '$f + {settled: [{review: 4242, n: 1, outcome: "bogus"}]}')"
ok "a follow-up round's refused settlement says so too, naming the round" 'costs_the_list round "Review 1" "$(fc 0 0 0 n 1 0)"'
noted build --run Build --result a.json --findings "$(detailed "$(f 0 1 0 0 0 1)" "$(entry .)")"
ok "so do entries on a stage that reviews nothing" 'costs_the_list build Build "$(fc 0 1 0 0 0 1)"'
result r.json 1000 1.00 "$(jq -n -c --argjson f "$(detailed "$(f 0 1 0 n 0 1)" "$(entry '.kind = "style"')")" '{findings: $f}')"
noted reported --run Pre-review --result r.json --findings-from-report
ok "and entries read from the run's report" 'costs_the_list reported Pre-review "$(fc 0 1 0 n 0 1)"'
noted notlist --run Verify --result a.json --findings "$(f 0 2 0 n 0 2 | jq -c '. + {items: {}}')"
ok "items given as an empty object are refused, not read as an empty list" 'costs_the_list notlist Verify "$(fc 0 2 0 n 0 2)"'
noted keyed --run Verify --result a.json --findings "$(f 0 2 0 n 0 2 | jq -c --argjson e "$(entry .)" '. + {items: {a: $e}}')"
ok "and so are entries keyed in an object" 'costs_the_list keyed Verify "$(fc 0 2 0 n 0 2)"'
noted settledobj --follow-up 1 --result a.json --with-notes --findings "$(f 0 0 0 n 0 0 | jq -c '. + {settled: {}}')"
ok "and so are settlements given as an empty object" 'costs_the_list settledobj "Review 1" "$(fc 0 0 0 n 0 0)"'
# SCENARIO: A value that is not on the list is not guessed at
noted guessed --run Verify --result a.json --findings "$(detailed "$(f 0 2 0 n 0 2)" "$(entry .)" "$(entry '.severity = "Important"')")"
ok "a capitalised value that is not on its list is not guessed at" 'costs_the_list guessed Verify "$(fc 0 2 0 n 0 2)"'

echo "Entries that pass as given are recorded byte for byte, and nothing is said:"
new_case
result a.json 1000 1.00
good=$(detailed "$(f 0 4 0 n 0 4)" "$(entry '.summary = ("x" * 200)')" "$(entry '.file = ("x" * 300)')" \
  "$(entry '.file = null')" "$(entry 'del(.file, .line)')")
noted asgiven --run Verify --result a.json --findings "$good"
ok "the entries are the ones given" '[ "$(jq -c .items "$STUB_DIR/asgiven")" = "$(jq -c .items <<<"$good")" ] && [ ! -s "$STUB_DIR/asgiven.err" ]'
noted empty --run Verify --result a.json --findings "$(f 0 0 0 n 0 0 | jq -c '. + {items: []}')"
noted counts --run Verify --result a.json --findings "$(f 0 1 0 n 0 1)"
noted unread --run Verify --result a.json --findings null
noted nofindings --run Build --result a.json --no-findings
noted stray --run Verify --result a.json --findings "$(f 0 1 0 n 0 1 | jq -c '. + {settled: []}')"
ok "nor is anything said of an empty list, or of a run that listed none" \
  '[ "$(cat "$STUB_DIR"/{empty,counts,unread,nofindings,stray}.err)" = "" ] && [ "$(jq -c .items "$STUB_DIR/empty")" = "[]" ]'

echo "A bundle past the dispatch's cap is shipped one record at a time:"
new_case
result a.json 1000 1.00
made r1 --run Build --result a.json --at 2026-12-04T10:00:00Z --no-findings
made r2 --run Verify --result a.json --at 2026-12-04T11:00:00Z --findings "$(f 0 1 2 n 1 1)"
made r3 --run Pre-review --result a.json --at 2026-12-04T12:00:00Z --findings "$(f 0 0 0 0 0 0)"
for r in r1 r2 r3; do jq -c --arg t "$(printf '%025000d' 0)" '.cost.modelUsage[$t] = {}' "$STUB_DIR/$r" > "$STUB_DIR/$r.big"; done
bundled whole.json --repo o/r 5 r1.big r2.big r3.big
ok "the bundle is past the cap, as the case needs" '[ "$(jq -c . "$STUB_DIR/whole.json" | wc -c)" -gt 60000 ]'
run ship o/r-stats whole.json
ok "each record is a dispatch of its own" '[ "$RC" = 0 ] && [ "$(wc -l < "$STUB_DIR/dispatches" | tr -d " ")" = 3 ]'
dispatches_are_whole() {
  local pr record all=1
  while IFS=$'\t' read -r pr record; do
    [ "$pr" = "pr=5" ] || all=0
    printf '%s' "${record#record=}" > "$STUB_DIR/one.json"
    (cd "$STUB_DIR" && bash "$SCRIPT" check one.json >/dev/null 2>&1) || all=0
    [ "$(jq -r '[.repo, .pr, (.records | length)] | join(" ")' "$STUB_DIR/one.json")" = "o/r 5 1" ] || all=0
  done < "$STUB_DIR/dispatches"
  [ "$all" = 1 ]
}
ok "each dispatch is a whole bundle for the same pull request, which check keeps" 'dispatches_are_whole'
ok "and together they are every record, each once" \
  '[ "$(sed -n "s/.*record=//p" "$STUB_DIR/dispatches" | jq -r ".records[0].id" | sort | paste -sd,)" = "$(jq -r ".records[].id" "$STUB_DIR/whole.json" | sort | paste -sd,)" ]'
ok "a refused dispatch partway says how many were sent, and sends no more" '
  rm -f "$STUB_DIR/dispatches"; touch "$STUB_DIR/gh-fail-dispatch-second"
  run ship o/r-stats whole.json
  rm -f "$STUB_DIR/gh-fail-dispatch-second"
  [ "$RC" != 0 ] && grep -qF "after 1 of 3 dispatches" <<<"$OUTPUT" && [ "$(wc -l < "$STUB_DIR/dispatches" | tr -d " ")" = 1 ]'
ok "a bundle that fits is still one dispatch" '
  rm -f "$STUB_DIR/dispatches"; bundled small.json --repo o/r 5 r1 r2 r3
  run ship o/r-stats small.json; [ "$RC" = 0 ] && [ "$(wc -l < "$STUB_DIR/dispatches" | tr -d " ")" = 1 ]'
jq -c --arg t "$(printf '%070000d' 0)" '.cost.modelUsage[$t] = {}' "$STUB_DIR/r3" > "$STUB_DIR/r3.huge"
bundled hopeless.json --repo o/r 5 r1 r2 r3.huge
rm -f "$STUB_DIR/dispatches" "$STUB_DIR/gh-log"
run ship o/r-stats hopeless.json
ok "a record too large even without its entries refuses the bundle, and the records before it are not dispatched" \
  '[ "$RC" != 0 ] && grep -qF "even without its findings" <<<"$OUTPUT" && ! grep -q "^workflow|" "$STUB_DIR/gh-log" 2>/dev/null && [ ! -s "$STUB_DIR/dispatches" ]'

echo "A record too large on its own is shipped without its entries, marked truncated:"
new_case
result a.json 1000 1.00
many=(); for i in $(seq 1 300); do many+=("$(it "$i" major tests confirmed open | jq -c '.summary = ([range(200) | "x"] | join(""))')"); done
made big --run 'PR Review' --result a.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings "$(detailed "$(f 0 0 n n n 0)" "${many[@]}")" --with-notes --review-id 77
made small --run Verify --result a.json --at 2026-12-04T11:00:00Z --findings "$(f 0 1 2 n 1 1)"
bundled whole.json --repo o/r 5 small big
ok "the record alone is past the cap, as the case needs" '[ "$(jq -c ".records[1]" "$STUB_DIR/whole.json" | wc -c)" -gt 60000 ]'
run check whole.json
ok "though it passes the shape check" '[ "$RC" = 0 ]'
run ship o/r-stats whole.json
ok "both are shipped, one dispatch each" '[ "$RC" = 0 ] && [ "$(wc -l < "$STUB_DIR/dispatches" | tr -d " ")" = 2 ]'
sent=$(sed -n '2s/.*record=//p' "$STUB_DIR/dispatches")
ok "the large one has no entries and says it was truncated" '[ "$(jq -c ".records[0] | [has(\"items\"), .truncated]" <<<"$sent")" = "[false,true]" ]'
ok "it keeps its identity, cost, counts and review id" \
  '[ "$(jq -c ".records[0] | [.id, .run, .cost, .findings, .reviewId]" <<<"$sent")" = "$(jq -c ".records[1] | [.id, .run, .cost, .findings, .reviewId]" "$STUB_DIR/whole.json")" ]'
ok "the small one is shipped whole" '[ "$(sed -n "1s/.*record=//p" "$STUB_DIR/dispatches" | jq -c ".records[0]")" = "$(jq -c ".records[0]" "$STUB_DIR/whole.json")" ]'
ok "what is shipped passes the shape check" '
  printf "%s" "$sent" > "$STUB_DIR/sent.json"; (cd "$STUB_DIR" && bash "$SCRIPT" check sent.json >/dev/null 2>&1)'

echo "The chain's Raise PR record carries the pull request's title:"
new_case
result a.json 1000 1.00
made rp --run 'Raise PR' --result a.json --no-findings --title '--run "Name the open one" | $HOME'
ok "the title is kept as given" '[ "$(jq -r .title "$STUB_DIR/rp")" = "--run \"Name the open one\" | \$HOME" ]'
made dirty --run 'Raise PR' --result a.json --no-findings --title "$(jq -rn '"a\nb c‮d\u0085e\u007ff⁦g\th"')"
ok "control characters, line separators and bidirectional overrides become spaces" '[ "$(jq -r .title "$STUB_DIR/dirty")" = "a b c d e f g h" ]'
made long --run 'Raise PR' --result a.json --no-findings --title "$(printf '%0300d' 0)"
ok "a title past 256 characters is cut to 256" '[ "$(jq -r ".title | length" "$STUB_DIR/long")" = 256 ]'
made none --run 'Raise PR' --result a.json --no-findings
made empty --run 'Raise PR' --result a.json --no-findings --title ''
ok "with no title, or an empty one, the record carries none" '[ "$(jq -s -c "map(has(\"title\"))" "$STUB_DIR/none" "$STUB_DIR/empty")" = "[false,false]" ]'
bundled b.json --repo o/r 5 rp dirty long none
run check b.json
ok "a Raise PR record passes the shape check with a title and without one" '[ "$RC" = 0 ] && [ "$(jq -c "keys" "$STUB_DIR/b.json")" = "[\"pr\",\"records\",\"repo\",\"schema\"]" ]'
good="$(cat "$STUB_DIR/b.json")"
refuses "a Raise PR title too long to be one" '.records[0].title = ("x" * 257)'
refuses "a Raise PR title that is not text" '.records[0].title = 5'
for code in 0 10 31 127 133 159 8232 8233 8234 8238 8294 8297; do
  refuses "a Raise PR title holding code point $code" ".records[0].title = ([97, $code, 98] | implode)"
done
for other in Build Verify Pre-review Refresh; do
  refuses "a title on a $other record" ".records[0].run = \"$other\""
done
refuses "a title on a review record" '.records[0] |= (.run = "PR Review" | .options = {withNotes: true})'
refuses "a title on a follow-up round's record" '.records[0] |= (.run = "Review 1" | .options = {withNotes: true})'
refuses "a title on the shipment itself" '.title = "t"'
for other in Build Verify Pre-review Refresh; do
  refused "a title given for a $other record" make --run "$other" --result a.json --no-findings --title t
done
refused "a title given for a review record" make --run 'PR Review' --result a.json --no-findings --with-notes --title t
refused "a title given for a follow-up round" make --follow-up 1 --result a.json --no-findings --with-notes --title t
refused "--title with no value" make --run 'Raise PR' --result a.json --no-findings --title

GAFFER_VERSION=$(jq -r .version "$HERE/../plugin/.claude-plugin/plugin.json")
CHAIN_ID=11111111-2222-4333-8444-555555555555
# versioned <file> <claude-code-version-as-json> — a whole session whose init message reports it.
versioned() {
  jq -n --argjson v "$2" '[{type: "system", subtype: "init", model: "m", claude_code_version: $v},
    {type: "result", subtype: "success", result: "done", total_cost_usd: 1}]' > "$STUB_DIR/$1"
}

echo "A record names the gaffer version and the Claude Code version, and its chain run where given one:"
new_case
versioned s.json '"2.1.302"'
made stage --run Build --result s.json --no-findings --chain-run-id "$CHAIN_ID"
made review --run 'PR Review' --result s.json --no-findings --with-notes
ok "the gaffer version is the plugin's, beside the commit, on a chain's record and a review workflow's" \
  '[ "$(jq -r .gafferVersion "$STUB_DIR/stage")" = "$GAFFER_VERSION" ] && [ "$(jq -r .gafferVersion "$STUB_DIR/review")" = "$GAFFER_VERSION" ] && jq -e "has(\"gaffer\")" "$STUB_DIR/stage" >/dev/null'
ok "the Claude Code version is the one the session's opening message reports" \
  '[ "$(jq -r .claudeCodeVersion "$STUB_DIR/stage")" = 2.1.302 ] && [ "$(jq -r .claudeCodeVersion "$STUB_DIR/review")" = 2.1.302 ]'
ok "the chain run is the one given, and none where none was" \
  '[ "$(jq -r .chainRunId "$STUB_DIR/stage")" = "$CHAIN_ID" ] && [ "$(jq -c "has(\"chainRunId\")" "$STUB_DIR/review")" = false ]'
bundled b.json --repo o/r 5 stage review
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'
good="$(cat "$STUB_DIR/b.json")"
refuses "a chain run that is not a UUID" '.records[0].chainRunId = "1234"'
refuses "a chain run that is a UUID of another version" '.records[0].chainRunId = "11111111-2222-1333-8444-555555555555"'
refuses "a chain run that is a UUID of another variant" '.records[0].chainRunId = "11111111-2222-4333-c444-555555555555"'
refuses "a chain run that is null" '.records[0].chainRunId = null'
refuses "a gaffer version carrying Markdown" '.records[0].gafferVersion = "a | b"'
refuses "a gaffer version that is null" '.records[0].gafferVersion = null'
refuses "a Claude Code version carrying a second line" '.records[0].claudeCodeVersion = "2.1\n| x |"'
refuses "a Claude Code version that is a number" '.records[0].claudeCodeVersion = 2'
jq -c 'del(.records[] | .chainRunId, .gafferVersion, .claudeCodeVersion)' <<<"$good" > "$STUB_DIR/none.json"
run check none.json
ok "records carrying none of the three are still accepted" '[ "$RC" = 0 ]'
closed_pull
(cd "$STUB_DIR" && PATH="$SB/bin:$PATH" bash "$SCRIPT" close "$PR" </dev/null > cl)
bundled closed.json --repo o/r 5 cl
good="$(cat "$STUB_DIR/closed.json")"
for key in chainRunId gafferVersion claudeCodeVersion; do
  refuses "a $key on a Closed record, which is no run" ".records[0].$key = \"$CHAIN_ID\""
done
refused "a chain run that is not a version 4 UUID given to make" make --run Build --result s.json --no-findings --chain-run-id 1234
refused "an empty chain run" make --run Build --result s.json --no-findings --chain-run-id ''
refused "--chain-run-id with no value" make --run Build --result s.json --no-findings --chain-run-id

echo "make and check accept the same versions, up to 64 characters:"
new_case
longest="2.2.0-beta_1+$(printf 'a%.0s' {1..51})"
versioned longest.json "\"$longest\""
versioned over.json "\"${longest}a\""
made longest --run Build --result longest.json --no-findings
made over --run Verify --result over.json --no-findings
ok "one of 64 characters is recorded, and one of 65 left out" \
  '[ "$(jq -r .claudeCodeVersion "$STUB_DIR/longest")" = "$longest" ] && [ "$(jq -c "has(\"claudeCodeVersion\")" "$STUB_DIR/over")" = false ]'
bundled b.json --repo o/r 5 longest
run check b.json
ok "the recorded one passes the shape check" '[ "$RC" = 0 ]'
good="$(cat "$STUB_DIR/b.json")"
refuses "a Claude Code version of 65 characters" ".records[0].claudeCodeVersion = \"${longest}a\""

echo "A new id is a version 4 UUID:"
new_case
run new-id; first=$OUTPUT
ok "new-id prints one" '[ "$RC" = 0 ] && [[ $first =~ $UUID4 ]]'
run new-id
ok "and another each time" '[[ $OUTPUT =~ $UUID4 ]] && [ "$OUTPUT" != "$first" ]'

echo "A run that reported no Claude Code version keeps its record without it:"
new_case
result alone.json 10 0.10
session quiet.json m
versioned odd.json '"not | a version"'
versioned number.json 2
for file in missing alone quiet odd number; do
  made "$file" --run Verify --result "$file.json" --no-findings
done
ok "a stage that failed before replying, or whose reply names none or one no record can hold" \
  '[ "$(cd "$STUB_DIR" && jq -s -c "[length, any(has(\"claudeCodeVersion\"))]" missing alone quiet odd number)" = "[5,false]" ]'
bundled b.json --repo o/r 5 missing alone quiet odd number
run check b.json
ok "they pass the shape check" '[ "$RC" = 0 ]'

# checkout_with <plugin.json-text|-> — a git checkout holding a copy of the script, its plugin.json
# the text given, or none where `-` is.
checkout_with() {
  local root="$STUB_DIR/checkout"
  mkdir -p "$root/stats"
  cp "$SCRIPT" "$root/stats/pr-record.sh"
  if [ "$1" != - ]; then mkdir -p "$root/plugin/.claude-plugin"; printf '%s' "$1" > "$root/plugin/.claude-plugin/plugin.json"; fi
  git -C "$root" init -q
  git -C "$root" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
}

echo "A gaffer version that cannot be read is left out, with a warning:"
for manifest in - 'not json' '{"name": "gaffer"}' '{"version": 2}' '{"version": "a | b"}'; do
  new_case
  result a.json 10 0.10
  checkout_with "$manifest"
  (cd "$STUB_DIR" && bash checkout/stats/pr-record.sh make "${NAMED[@]}" --run Verify --result a.json --no-findings </dev/null >rec 2>err); RC=$?
  OUTPUT=$(cat "$STUB_DIR/rec" "$STUB_DIR/err")
  ok "plugin.json '$manifest': the record is made, without it" '[ "$RC" = 0 ] && jq -e "has(\"gaffer\") and (has(\"gafferVersion\") | not)" "$STUB_DIR/rec" >/dev/null'
  ok "and the output warns, naming the run" 'grep -q "^warning: pr-record .*gaffer version.*Verify" "$STUB_DIR/err"'
done

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
