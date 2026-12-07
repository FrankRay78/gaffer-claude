#!/usr/bin/env bash
#
# pr-record.tests.sh — standalone test matrix for pr-record.sh.
#
# The script's job is deciding what a run's record holds, and what a closed pull request's
# description says once its records are published into it. Both are provable from outside with a
# stub `gh` first on PATH, so nothing reaches GitHub and no description is really edited. The stub
# holds one pull request's description in body.md, lists the artifacts in artifacts.json, "downloads"
# a run's artifact by copying runs/<id>/, and applies a `gh pr edit` write to body.md. A
# gh-fail-list, gh-fail-download, gh-fail-view or gh-fail-edit file fails that one call.
#
#   Usage:  bash chain/pr-record.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/pr-record.sh"
FOOTER="$HERE/pr-cost-footer.sh"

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
    [ -f "$STUB_DIR/gh-fail-list" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    case "$3" in
      "repos/o/r/actions/artifacts?name=gaffer-record-pr5&per_page=100") jq -r "$(opt --jq)" "$STUB_DIR/artifacts.json" ;;
      *) echo "stub gh: unexpected path: $3" >&2; exit 1 ;;
    esac ;;
  "run download")
    [ -f "$STUB_DIR/gh-fail-download" ] && { echo "gh: could not download" >&2; exit 1; }
    mkdir -p "$(opt --dir)" && cp "$STUB_DIR/runs/$3/"* "$(opt --dir)/" ;;
  "pr view")
    [ -f "$STUB_DIR/gh-fail-view" ] && { echo "gh: could not view pull request" >&2; exit 1; }
    jq -n --rawfile b "$STUB_DIR/body.md" '{body: $b}' ;;
  "pr edit")
    [ -f "$STUB_DIR/gh-fail-edit" ] && { echo "gh: could not edit pull request" >&2; exit 1; }
    cp "$(opt --body-file)" "$STUB_DIR/body.md" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$SB/bin/gh"

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

PR=https://github.com/o/r/pull/5
SHA=0123456789abcdef0123456789abcdef01234567

new_case() {
  cases=$((cases+1))
  export STUB_DIR="$SB/case$cases"
  mkdir -p "$STUB_DIR/runs"
  printf 'Closes #7.\n' > "$STUB_DIR/body.md"
  printf '{"artifacts": []}\n' > "$STUB_DIR/artifacts.json"
  RC=0; OUTPUT=
}

# run <args…> — one run of the script. Sets OUTPUT (stdout and stderr) and RC.
run() { OUTPUT="$(cd "$STUB_DIR" && PATH="$SB/bin:$PATH" bash "$SCRIPT" "$@" </dev/null 2>&1)"; RC=$?; }
publish() { run publish "$PR"; }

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
line() { printf '{"findings": %s}' "$(f "$@")"; }

# made <name> <make args…> — one record, written to <name> in the case directory.
made() {
  local name=$1; shift
  (cd "$STUB_DIR" && bash "$SCRIPT" make "$@" </dev/null > "$name")
}
# kept <run-id> <record-file…> — those records as the one artifact run <run-id> uploaded.
kept() {
  local id=$1; shift
  mkdir -p "$STUB_DIR/runs/$id"
  (cd "$STUB_DIR" && bash "$SCRIPT" bundle 5 "$@" </dev/null > "runs/$id/record-$id-1.json")
  artifact "$id"
}
# artifact <run-id> [head-repository-id] [expired]
artifact() {
  jq --argjson i "$1" --argjson h "${2-1}" --argjson e "${3-false}" \
    '.artifacts = [{id: $i, expired: $e, workflow_run: {id: $i, repository_id: 1, head_repository_id: $h}}] + .artifacts' \
    "$STUB_DIR/artifacts.json" > "$STUB_DIR/artifacts.tmp" && mv "$STUB_DIR/artifacts.tmp" "$STUB_DIR/artifacts.json"
}

# chain_records — what a chain run sends: its four stages, in one record bundle.
chain_records() {
  result build.json 1000 1.00; result verify.json 2000 2.50; result raise.json 300 0.25; result pre.json 4000 4.00
  made r1 --run Build --result build.json --at 2026-12-04T10:00:00Z --no-findings
  made r2 --run Verify --result verify.json --at 2026-12-04T11:00:00Z --commit "$SHA" --findings "$(f 0 2 3 n 2 3)"
  made r3 --run 'Raise PR' --result raise.json --at 2026-12-04T12:00:00Z --no-findings
  made r4 --run Pre-review --result pre.json --at 2026-12-04T13:00:00Z --commit "$SHA" --findings "$(f 0 1 2 3 4 2)"
  kept 100 r1 r2 r3 r4
}
# review_record / followup_record — what the two review workflows keep.
review_record() {
  execution review.json 5000 5.00 $'Posted.\n'"$(line 1 1 n n n 2)"
  made pr --run 'PR Review' --result review.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report
  kept 200 pr
}
followup_record() {
  execution follow.json 600 0.60 $'Round posted.\n```json\n{"findings": '"$(f 0 1 n n 2 1)"$', "round": 2}\n```'
  made fu --follow-up 9 --result follow.json --at 2026-12-04T15:00:00Z --commit "$SHA" --findings-from-report
  kept 300 fu
}

now() { cat "$STUB_DIR/body.md"; }
writes() { local c; c=$(grep -cE '^pr\|edit\|' "$STUB_DIR/gh-log" 2>/dev/null); echo "${c:-0}"; }
block() { sed -n '/^<!-- pr-findings -->$/,/^<!-- pr-cost-footer -->$/p' "$STUB_DIR/body.md"; }
costs_block() { sed -n '/^<!-- pr-cost-footer -->$/,$p' "$STUB_DIR/body.md"; }
above() { sed -n '/^<!-- pr-findings -->$/q;p' "$STUB_DIR/body.md"; }
# rows <text> — the first column of a table's rows, comma-separated.
rows() {
  awk -F'|' 'function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^\| / && t($2) != "Run" && t($2) != "Round" && t($2) !~ /^-+$/ { print t($2) }' <<<"$1" | paste -sd, -
}
# cells <row name> — every cell after the name in the findings table's row, `/`-separated.
cells() {
  awk -F'|' -v r="$1" 'function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    t($2) == r { print t($3) "/" t($4) "/" t($5) "/" t($6) "/" t($7) "/" t($8); exit }' <<<"$(block)"
}
# under_table — the non-blank lines between the findings table and its hidden JSON copy.
under_table() { block | awk '/^<!-- pr-findings-data$/ { exit } seen && NF && !/^\|/ { print } /^\|/ { seen = 1 }'; }
KEY='Key: `—` not looked for · `0` looked, none found'
# data <jq filter> — the findings block's hidden JSON copy, filtered.
data() { sed -n '/^<!-- pr-findings-data$/,/^-->$/p' "$STUB_DIR/body.md" | sed '1d;$d' | jq -c "$1"; }
count() { grep -cF "$1" "$STUB_DIR/body.md"; }

echo "A record holds the figures and counts, and none of the report:"
new_case
result a.json 1000 1.00 $'SECRET report text\n'"$(line 0 1 n n n 1)"
made rec --run 'PR Review' --result a.json --at 2026-12-04T14:00:00Z --commit "$SHA" --findings-from-report
kept 1 rec
OUTPUT=$(cat "$STUB_DIR/runs/1/record-1-1.json")
ok "no report text, session id or other reply field is in it" '! grep -qE "SECRET|session_id|contextWindow|server_tool_use|subtype" <<<"$OUTPUT"'
ok "the cost is a result object holding only what the cost table reads" \
  '[ "$(jq -c ".records[0].cost | keys" <<<"$OUTPUT")" = "[\"modelUsage\",\"total_cost_usd\",\"type\",\"usage\"]" ]'
ok "it says which run, when, on which commit, for which pull request, and what was found" \
  '[ "$(jq -c ".pr, (.records[0] | .run, .at, .commit, .findings.major, .findings.minor)" <<<"$OUTPUT" | paste -sd" ")" = "5 \"PR Review\" \"2026-12-04T14:00:00Z\" \"$SHA\" 1 null" ]'
run check "$STUB_DIR/runs/1/record-1-1.json"
ok "and it passes the shape check" '[ "$RC" = 0 ]'

echo "The shape check refuses anything else:"
good="$(cat "$STUB_DIR/runs/1/record-1-1.json")"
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
refuses "a schema this script does not know" '.schema = 2'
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

# SCENARIO: a chain-opened pull request closes with its full record
echo "A chain-opened pull request closes with its full record:"
new_case
chain_records; review_record; followup_record
publish
ok "exits 0 after one write" '[ "$RC" = 0 ] && [ "$(writes)" = 1 ]'
ok "the findings table has Verify, Pre-review, PR Review and Review 1 rows, and no row for a stage that reviews nothing" \
  '[ "$(rows "$(block)")" = "Verify,Pre-review,PR Review,Review 1" ]'
ok "under the columns Run, Critical, Major, Minor, Mechanical, Fixed and Left" \
  'grep -qxF "| Run | Critical | Major | Minor | Mechanical | Fixed | Left |" "$STUB_DIR/body.md"'
ok "verify's row has no mechanical category" '[ "$(cells "Verify")" = "0/2/3/—/2/3" ]'
ok "pre-review's row gives what it found, fixed and left" '[ "$(cells Pre-review)" = "0/1/2/3/4/2" ]'
ok "the posted review's findings are all left open" '[ "$(cells "PR Review")" = "1/1/—/—/—/2 open" ]'
ok "a follow-up round says what is new, resolved and left" '[ "$(cells "Review 1")" = "0/1 new/—/—/2 resolved/1" ]'
ok "followed by the one-line key and nothing else" '[ "$(under_table)" = "$KEY" ]'
ok "with no footnote marker anywhere in the table" '! block | grep -q "¹"'
ok "the JSON copy carries the same rows, with the counts as numbers and nulls" \
  '[ "$(data "[.rows[].run]")" = "[\"Verify\",\"Pre-review\",\"PR Review\",\"Review 1\"]" ] && [ "$(data ".rows[0].findings")" = "{\"critical\":0,\"major\":2,\"minor\":3,\"mechanical\":null,\"fixed\":2,\"left\":3}" ] && [ "$(data ".rows[3].findings.fixed")" = 2 ]'
ok "the cost table follows, with a row for every chain stage, PR Review and Review 1" \
  '[ "$(rows "$(costs_block)")" = "Build,Verify,Raise PR,Pre-review,PR Review,Review 1,Total" ] && grep -qxF "| Total | 12,900 | \$13.35 |" "$STUB_DIR/body.md"'
ok "everything above the two blocks is unchanged" '[ "$(above)" = "Closes #7." ]'

echo "Rows appear in the order the runs happened, a repeated run a row of its own:"
new_case
result a.json 10 0.10
made late --run Verify --result a.json --at 2026-12-04T18:00:00Z --findings "$(f 0 0 0 n 0 0)"
made early --run Verify --result a.json --at 2026-12-04T09:00:00Z --findings "$(f 1 0 0 n 1 0)"
made mid --run 'PR Review' --result a.json --at 2026-12-04T12:00:00Z --findings "$(f 0 0 n n n 0)"
kept 1 late; kept 2 mid; kept 3 early
publish
ok "ordered by when each ran, not by when it was kept" '[ "$(rows "$(block)")" = "Verify,PR Review,Verify" ] && [ "$(data ".rows[0].findings.critical")" = 1 ]'
ok "and the cost rows with them" '[ "$(rows "$(costs_block)")" = "Verify,PR Review,Verify,Total" ]'
ok "a count of nought is a nought" '[ "$(cells "PR Review")" = "0/0/—/—/—/0" ]'

# SCENARIO: unreadable or lost counts are recorded as unknown
echo "Unreadable or lost counts are recorded as unknown:"
new_case
execution review.json 5000 5.00 'Posted, and that is all I have to say.'
made pr --run 'PR Review' --result review.json --at 2026-12-04T14:00:00Z --findings-from-report
ok "the record is still made" '[ -s "$STUB_DIR/pr" ]'
result v.json 10 0.10
made ve --run Verify --result v.json --at 2026-12-04T11:00:00Z --findings '{"critical": 0, "major": "two", "minor": -1, "mechanical": null, "fixed": 0}'
made pre --run Pre-review --result missing.json --at 2026-12-04T13:00:00Z --findings null
kept 1 ve pre pr
publish
ok "the run whose report gave no counts has a row saying unknown" '[ "$RC" = 0 ] && [ "$(cells "PR Review")" = "unknown/unknown/unknown/unknown/unknown/unknown" ]'
ok "and the JSON says the same" '[ "$(data ".rows[] | select(.run == \"PR Review\") | [.findings[]] | unique")" = "[\"unknown\"]" ]'
ok "one unreadable or missing count is unknown on its own, beside a nought and a not looked for" \
  '[ "$(cells "Verify")" = "0/unknown/unknown/—/0/unknown" ] && [ "$(data ".rows[0].findings")" = "{\"critical\":0,\"major\":\"unknown\",\"minor\":\"unknown\",\"mechanical\":null,\"fixed\":0,\"left\":\"unknown\"}" ]'
ok "a run with no reply has unknown costs too" '[ "$(cells Pre-review)" = "unknown/unknown/unknown/unknown/unknown/unknown" ] && grep -qxF "| Pre-review | unknown | unknown |" "$STUB_DIR/body.md"'
new_case
made pr --run 'PR Review' --result nowhere.json --findings-from-report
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
made pr --run 'PR Review' --result a.json --findings-from-report
ok "a findings line the report only quotes is not read" 'jq -e "has(\"findings\") | not" "$STUB_DIR/pr" >/dev/null'

echo "A follow-up round is named from the round it reported:"
named() {
  new_case
  execution a.json 1 0.01 "$1"
  made fu --follow-up 2 --result a.json --findings-from-report
  OUTPUT=$(jq -r .run "$STUB_DIR/fu")
}
named '{"findings": {"critical": 0}, "round": 2}'; ok "round 2, the first follow-up, is Review 1" '[ "$OUTPUT" = "Review 1" ]'
named '{"findings": {"critical": 0}, "round": 3}'; ok "round 3 is Review 2" '[ "$OUTPUT" = "Review 2" ]'
named '`{"findings": {"critical": 0}, "round": 3}`'; ok "a line wrapped in backticks is read" '[ "$OUTPUT" = "Review 2" ]'
named 'no line at all'; ok "with no readable round, the number the caller gave" '[ "$OUTPUT" = "Review 2" ]'
named '{"findings": {"critical": 0}, "round": 1}'; ok "round 1 is not a follow-up, so the caller's number stands" '[ "$OUTPUT" = "Review 2" ]'
named '{"findings": {"critical": 0}, "round": 3.0}'; ok "a whole round written with a decimal point is read as that round" '[ "$OUTPUT" = "Review 2" ]'
named '{"findings": {"critical": 0}, "round": 1e30}'; ok "a round too large to name a run, the caller's number" '[ "$OUTPUT" = "Review 2" ]'

# SCENARIO: an abandoned pull request keeps its record
echo "A pull request closed without merging keeps its record:"
new_case
chain_records; review_record
publish
ok "both tables are written, as for a merged one: publishing asks nothing about the merge" \
  '[ "$RC" = 0 ] && [ "$(rows "$(block)")" = "Verify,Pre-review,PR Review" ] && [ "$(rows "$(costs_block)")" = "Build,Verify,Raise PR,Pre-review,PR Review,Total" ] && ! grep -qE "merged|state" "$STUB_DIR/gh-log"'

echo "A close that finds no records leaves the description unchanged:"
new_case
publish
ok "exits 0 with no write" '[ "$RC" = 0 ] && [ "$(writes)" = 0 ] && [ "$(now)" = "Closes #7." ]'
new_case
result a.json 1 0.01
made rec --run Verify --result a.json --findings null
kept 1 rec; printf '{"artifacts": []}\n' > "$STUB_DIR/artifacts.json"; artifact 1 2
publish
ok "an artifact a fork's run uploaded is not a record" '[ "$RC" = 0 ] && [ "$(writes)" = 0 ] && ! grep -q "^run|download|" "$STUB_DIR/gh-log"'
printf '{"artifacts": []}\n' > "$STUB_DIR/artifacts.json"; artifact 1 1 true
publish
ok "nor is an expired one" '[ "$RC" = 0 ] && [ "$(writes)" = 0 ]'

echo "The first close reads and extends a cost footer already there:"
new_case
printf 'Closes #7.\r\n\r\n<!-- pr-cost-footer -->\r\n\r\n---\r\n\r\n| Round | Tokens | API cost |\r\n| --- | --- | --- |\r\n| PR Review | 1,000 | $1.00 |\r\n| Review 1 | 2,000 | $2.50 |\r\n| Total | 3,000 | $3.50 |\r\n' > "$STUB_DIR/body.md"
chain_records
publish
ok "the rows already there are kept, and the records' added" \
  '[ "$RC" = 0 ] && [ "$(rows "$(costs_block)")" = "PR Review,Review 1,Build,Verify,Raise PR,Pre-review,Total" ] && grep -qxF "| Total | 10,300 | \$11.25 |" "$STUB_DIR/body.md"'
ok "one footer, below the findings block, with the author's text above both" \
  '[ "$(count "<!-- pr-cost-footer -->")" = 1 ] && [ "$(above)" = "Closes #7." ] && [ "$(grep -nxF "<!-- pr-findings -->" "$STUB_DIR/body.md" | cut -d: -f1)" -lt "$(grep -nxF "<!-- pr-cost-footer -->" "$STUB_DIR/body.md" | cut -d: -f1)" ]'

echo "A close after a reopen rebuilds both tables from the records alone:"
result live.json 77 0.77
(cd "$STUB_DIR" && PATH="$SB/bin:$PATH" bash "$FOOTER" "$PR" --row Live live.json </dev/null >/dev/null 2>&1)
OUTPUT=$(now)
ok "a row added live after publishing goes in the footer, the findings block untouched" \
  '[ "$(rows "$(costs_block)")" = "PR Review,Review 1,Build,Verify,Raise PR,Pre-review,Live,Total" ] && [ "$(rows "$(block)")" = "Verify,Pre-review" ]'
review_record
publish
ok "one findings table and one cost table, holding every run recorded and only those" \
  '[ "$RC" = 0 ] && [ "$(count "<!-- pr-findings -->")" = 1 ] && [ "$(count "<!-- pr-cost-footer -->")" = 1 ] && [ "$(rows "$(block)")" = "Verify,Pre-review,PR Review" ] && [ "$(rows "$(costs_block)")" = "Build,Verify,Raise PR,Pre-review,PR Review,Total" ] && [ "$(above)" = "Closes #7." ]'
first="$(now)"
publish
ok "closing again with the same records writes the same description" '[ "$RC" = 0 ] && [ "$(now)" = "$first" ]'

echo "A pull request reviewed only in CI has the same columns and key:"
new_case
review_record
publish
ok "one PR Review row, under the seven columns" \
  '[ "$RC" = 0 ] && [ "$(rows "$(block)")" = "PR Review" ] && block | grep -qxF "| Run | Critical | Major | Minor | Mechanical | Fixed | Left |"'
ok "followed by the one-line key and no footnote" '[ "$(under_table)" = "$KEY" ] && ! block | grep -q "¹"'

echo "A description's own fences and quoted markers are left alone:"
new_case
printf 'Quoting:\n\n```\n<!-- pr-findings -->\n\n---\n```\n\n~~~\nan open fence\n' > "$STUB_DIR/body.md"
chain_records
publish
ok "the author's text is kept, the open fence closed, and one real block follows" \
  '[ "$RC" = 0 ] && grep -qxF "an open fence" "$STUB_DIR/body.md" && [ "$(count "<!-- pr-findings -->")" = 2 ] && [ "$(grep -cxF "~~~" "$STUB_DIR/body.md")" = 2 ]'
publish
ok "and a second close finds that block again" '[ "$RC" = 0 ] && [ "$(count "<!-- pr-findings -->")" = 2 ] && [ "$(count "<!-- pr-findings-data")" = 1 ]'

echo "A record that cannot be read is reported and skipped:"
new_case
chain_records
mkdir -p "$STUB_DIR/runs/400"; printf 'not json\n' > "$STUB_DIR/runs/400/record-400-1.json"; artifact 400
result a.json 1 0.01
made other --run 'PR Review' --result a.json --findings null
mkdir -p "$STUB_DIR/runs/500"; (cd "$STUB_DIR" && bash "$SCRIPT" bundle 6 other > runs/500/record-500-1.json); artifact 500
publish
ok "the others are published, and the output names both" \
  '[ "$RC" = 0 ] && [ "$(rows "$(block)")" = "Verify,Pre-review" ] && [ "$(grep -c "skipped" <<<"$OUTPUT")" = 2 ]'

new_case
mkdir -p "$STUB_DIR/runs/400"; printf 'not json\n' > "$STUB_DIR/runs/400/record-400-1.json"; artifact 400
result a.json 1 0.01
made other --run 'PR Review' --result a.json --findings null
mkdir -p "$STUB_DIR/runs/500"; (cd "$STUB_DIR" && bash "$SCRIPT" bundle 6 other > runs/500/record-500-1.json); artifact 500
publish
ok "where records were kept but none can be read, it exits non-zero, says so, and writes nothing" \
  '[ "$RC" != 0 ] && grep -q "^pr-record: could read none" <<<"$OUTPUT" && [ "$(writes)" = 0 ] && [ "$(now)" = "Closes #7." ]'

echo "An earlier attempt's record kept beside the new one is published with it:"
new_case
result a.json 10 0.10
made first --run 'PR Review' --result a.json --at 2026-12-04T09:00:00Z --findings null
made second --run 'PR Review' --result a.json --at 2026-12-04T10:00:00Z --findings null
kept 1 first
(cd "$STUB_DIR" && bash "$SCRIPT" bundle 5 second </dev/null > runs/1/record-1-2.json)
publish
ok "both attempts have a row" '[ "$RC" = 0 ] && [ "$(rows "$(block)")" = "PR Review,PR Review" ]'

echo "A failure to publish is reported and writes nothing:"
for failure in list download view edit; do
  new_case
  chain_records; touch "$STUB_DIR/gh-fail-$failure"
  publish
  ok "a failed $failure exits non-zero, says so, and leaves the description" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && [ "$(now)" = "Closes #7." ]'
done
new_case
run publish https://example.invalid/o/r/pull/5
ok "a URL that is not a pull request's is refused before any call" '[ "$RC" != 0 ] && [ ! -f "$STUB_DIR/gh-log" ]'

echo "Wrong invocation of make and bundle is refused, making nothing:"
new_case
result a.json 1 0.01
refused() { local name=$1; shift; run "$@"; ok "$name" '[ "$RC" != 0 ] && grep -q "^pr-record: " <<<"$OUTPUT" && ! grep -q "^{" <<<"$OUTPUT"'; }
refused "make with no --result" make --run Verify --findings null
refused "make not told where the findings come from" make --run Verify --result a.json
refused "make with an unknown argument" make --run Verify --result a.json --no-findings --colour
refused "make with an option missing its value" make --run Verify --result
refused "make with no run named" make --result a.json --no-findings
refused "make with follow-up round nought" make --follow-up 0 --result a.json --no-findings
refused "make with a follow-up round that is not a number" make --follow-up two --result a.json --no-findings
(cd "$STUB_DIR" && bash "$SCRIPT" make --run Verify --result a.json --no-findings </dev/null > rec)
refused "bundle with a pull request number that is not one" bundle x rec
refused "bundle with no record" bundle 5

echo "A refresh's record has a cost row and no findings row:"
new_case
chain_records
result refresh.json 100 0.25
made rf --run Refresh --result refresh.json --at 2026-12-04T20:00:00Z --no-findings
kept 9 rf
publish
ok "it is accepted, and shown as Refresh in the cost table" '[ "$RC" = 0 ] && grep -qxF "| Refresh | 100 | \$0.25 |" "$STUB_DIR/body.md"'
ok "and not in the findings table, since it reviews nothing" '[ "$(rows "$(block)")" = "Verify,Pre-review" ]'

echo "The findings table can be printed without a pull request:"
new_case
chain_records
run findings-table r1 r2 r3 r4
ok "the review rows, and nothing reaches GitHub" '[ "$RC" = 0 ] && [ "$(rows "$OUTPUT")" = "Verify,Pre-review" ] && [ ! -f "$STUB_DIR/gh-log" ]'
run findings-table r1 r3
ok "runs that review nothing print no table" '[ "$RC" = 0 ] && [ -z "$OUTPUT" ]'
made skipped --run Verify --result verify.json --findings "$(f n n n n n n)"
run findings-table skipped
ok "a review run that looked for nothing still has its row" '[ "$RC" = 0 ] && grep -qxF "| Verify | — | — | — | — | — | — |" <<<"$OUTPUT"'

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
