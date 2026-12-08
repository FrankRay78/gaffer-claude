#!/usr/bin/env bash
#
# stats.tests.sh — standalone test matrix for stats.sh.
#
# The script's job is what a stats repository holds: one file per record a bundle carries, and the
# extracts in out/ built from every record file. Both are provable from outside on a scratch
# directory standing in for the stats repository; nothing reaches GitHub.
#
#   Usage:  bash chain/stats.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/stats.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

new_case() {
  cases=$((cases+1))
  ROOT="$SB/case$cases"
  mkdir -p "$ROOT"
  RC=0; OUTPUT=
}
# run <args…> — one run of the script. Sets OUTPUT (stdout and stderr) and RC.
run() { OUTPUT="$(cd "$ROOT" && bash "$SCRIPT" "$@" </dev/null 2>&1)"; RC=$?; }

# next_id — the next record id's number; a file, since records are made in subshells.
next_id() { local n; n=$(( $(cat "$SB/id" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$SB/id"; echo "$n"; }
# rec <run> <at> <usd|-> [model effort] [review-json] — one schema 2 run record, on stdout.
rec() {
  local ID; ID=$(next_id)
  jq -n -c --arg id "$(printf '%08x-0000-4000-8000-%012x' "$ID" "$ID")" --arg run "$1" --arg at "$2" --arg usd "$3" \
    --arg model "${4-}" --arg effort "${5-}" --arg review "${6-}" '
    {id: $id, run: $run, at: $at, commit: null,
     model: (if $model == "" then null else $model end), effort: (if $effort == "" then null else $effort end),
     variant: "control",
     cost: (if $usd == "-" then {type: "result"} else {type: "result", total_cost_usd: ($usd | tonumber)} end),
     findings: {critical: 0, major: 0, minor: null, mechanical: null, fixed: null, left: 0}}
    + (if $review == "" then {} else {review: ($review | fromjson)} end)'
}
# closed <at> <merged> <title> <code+> <code-> <tests+> <tests-> <docs+> <docs-> — a Closed record.
closed() {
  local ID; ID=$(next_id)
  jq -n -c --arg id "$(printf '%08x-0000-4000-8000-%012x' "$ID" "$ID")" --arg at "$1" --argjson m "$2" --arg t "$3" \
    --argjson a "[${4},${5},${6},${7},${8},${9}]" '
    {id: $id, run: "Closed", at: $at, commit: null, variant: "control",
     close: {title: $t, merged: $m, closedAt: $at,
       lines: {code: {added: $a[0], deleted: $a[1]}, tests: {added: $a[2], deleted: $a[3]}, docs: {added: $a[4], deleted: $a[5]}}}}'
}
# bundle <repo> <pr> <record…> — a schema 2 bundle of those records, written to bundle.json.
bundle() {
  local repo=$1 pr=$2; shift 2
  printf '%s\n' "$@" | jq -s -c --arg repo "$repo" --argjson pr "$pr" '{schema: 2, repo: $repo, pr: $pr, records: .}' > "$ROOT/bundle.json"
}
stored() { (cd "$ROOT" && find records -type f -name '*.json' | sort); }
# row <pr cell text> — the costs.md row for that pull request, cells `/`-separated, trimmed.
# An escaped pipe in a title is read as ¦, so it does not split the cell.
row() {
  sed 's/\\|/¦/g' "$ROOT/out/costs.md" \
    | awk -F'|' -v want="$1" 'index($2, want) { out = ""; for (i = 2; i < NF; i++) { c = $i; gsub(/^ +| +$/, "", c); out = out (i > 2 ? "/" : "") c }; print out }'
}

echo "Storing a bundle writes each record to its own file:"
new_case
rm -f "$SB/id"
bundle FrankRay78/NetPace 658 "$(rec Build 2026-12-07T16:41:10Z 1.5 claude-opus-5-5 max)" "$(rec 'Raise PR' 2026-12-07T17:02:00Z 0.25 claude-sonnet-5-5 low)"
run store bundle.json
ok "one file per record, under the repository and pull request, named by time, run and id" \
  '[ "$RC" = 0 ] && [ "$(stored | paste -sd,)" = "records/FrankRay78/NetPace/658/2026-12-07T16-41-10Z-build-00000001.json,records/FrankRay78/NetPace/658/2026-12-07T17-02-00Z-raise-pr-00000002.json" ]'
ok "each file holds its record as it came" \
  '[ "$(jq -c . "$ROOT/records/FrankRay78/NetPace/658/2026-12-07T16-41-10Z-build-00000001.json")" = "$(jq -c ".records[0]" "$ROOT/bundle.json")" ]'
printf '{"corrected": true}\n' > "$ROOT/records/FrankRay78/NetPace/658/2026-12-07T16-41-10Z-build-00000001.json"
run store bundle.json
ok "a record delivered again is left alone, so a hand correction to it stands" \
  '[ "$RC" = 0 ] && [ "$(jq -c . "$ROOT/records/FrankRay78/NetPace/658/2026-12-07T16-41-10Z-build-00000001.json")" = "{\"corrected\":true}" ] && [ "$(stored | wc -l)" = 2 ]'
bundle FrankRay78/NetPace 658 "$(rec 'Review 2' 2026-12-08T09:00:00Z 0.4 m high '{"risk":"Low"}')"
run store bundle.json
ok "a follow-up round's file is named for its round" '[ "$RC" = 0 ] && stored | grep -qF "/658/2026-12-08T09-00-00Z-review-2-00000003.json"'

echo "Storing refuses what is not a schema 2 bundle, writing nothing:"
for bad in 'del(.repo) | .schema = 1' '.records[0].run = "Deploy"' '.records[0].id = "x"' '.repo = "../../etc"' '.repo = "o/.."' '.repo = "o/."'; do
  new_case
  bundle o/r 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high)"
  jq -c "$bad" "$ROOT/bundle.json" > "$ROOT/bad.json"
  run store bad.json
  ok "refused: $bad" '[ "$RC" != 0 ] && [ -n "$OUTPUT" ] && [ ! -e "$ROOT/records" ]'
done
new_case
run store nothing.json
ok "a missing file is refused" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'

# A repository's pull requests: #5 built by the chain, reviewed three rounds and refreshed twice;
# #7 reviewed only, closed unmerged, with a | in its title; #9 still open.
fixture() {
  bundle o/r 5 \
    "$(rec Build 2026-12-01T10:00:00Z 1.00 claude-opus-5-5 max)" \
    "$(rec Verify 2026-12-01T11:00:00Z 2.50 claude-opus-5-5 max)" \
    "$(rec Verify 2026-12-01T11:30:00Z 0.50 claude-opus-5-5 max)" \
    "$(rec 'Raise PR' 2026-12-01T12:00:00Z 0.25 claude-sonnet-5-5 low)" \
    "$(rec Pre-review 2026-12-01T13:00:00Z - claude-opus-5-5 high)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec 'PR Review' 2026-12-01T14:00:00Z 5.00 claude-opus-5-5 high '{"risk":"Medium","humanReview":"Light"}')"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec 'Review 1' 2026-12-01T15:00:00Z 0.60 claude-opus-5-5 high '{"risk":"High","humanReview":"Detailed"}')"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec 'Review 2' 2026-12-01T16:00:00Z 0.70 claude-opus-5-5 high)" "$(rec 'Review 3' 2026-12-01T17:00:00Z 0.30 claude-opus-5-5 high)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec Refresh 2026-12-01T18:00:00Z 0.10 claude-sonnet-5-5 medium)" "$(rec Refresh 2026-12-01T18:30:00Z 0.15 claude-sonnet-5-5 medium)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(closed 2026-12-02T09:00:00Z true 'Count the lines' 1200 34 300 10 40 2)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 7 "$(rec 'PR Review' 2026-12-03T10:00:00Z 2.00 claude-opus-5-5 high '{"humanReview":"Optional"}')" \
    "$(closed 2026-12-04T09:00:00Z false 'Try a | pipe' 5 0 0 0 0 0)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 9 "$(rec Build 2026-12-05T10:00:00Z 3.00 claude-opus-5-5 max)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
}

echo "Building writes the cost page, one row per closed pull request:"
new_case
fixture
run build
ok "it succeeds and writes the four extracts" '[ "$RC" = 0 ] && [ "$(cd "$ROOT/out" && ls | paste -sd,)" = "costs.csv,costs.md,open.md,records.jsonl" ]'
ok "the header is today's columns, with model and effort" \
  'grep -qxF "| PR | Title | Closed | Code | Tests | Docs | Risk | Human review | Build | Verify | Raise PR | Pre-review | Chain subtotal | Review | Follow-up 1 | Follow-up 2+ | Review subtotal | Refresh | Total cost | Model and effort |" "$ROOT/out/costs.md"'
ok "newest close first, and a pull request with no Closed record has no row" \
  '[ "$(grep -oE "^\| \[r#[0-9]+\]" "$ROOT/out/costs.md" | paste -sd,)" = "| [r#7],| [r#5]" ]'
r5=$(row "r#5" | sed 's|https://github.com/o/r/pull/5||')
ok "a row links its pull request, and gives its title and close date" \
  'grep -qF "| [r#5](https://github.com/o/r/pull/5) | Count the lines | 2026-12-02 |" "$ROOT/out/costs.md"'
ok "lines are added plus deleted, by kind" '[ "$(cut -d/ -f4-6 <<<"$r5")" = "1,234/310/42" ]'
ok "risk and human review come from the first review, not a later round" '[ "$(cut -d/ -f7-8 <<<"$r5")" = "Medium/Light" ]'
ok "each stage's cost, a repeated stage summed, one with no figure empty" '[ "$(cut -d/ -f9-12 <<<"$r5")" = "\$1.00/\$3.00/\$0.25/" ]'
ok "the chain subtotal is the cells beside it" '[ "$(cut -d/ -f13 <<<"$r5")" = "\$4.25" ]'
ok "review, follow-up 1, every later round summed, and their subtotal" '[ "$(cut -d/ -f14-17 <<<"$r5")" = "\$5.00/\$0.60/\$1.00/\$6.60" ]'
ok "refresh sessions summed, and the total of every subtotal" '[ "$(cut -d/ -f18-19 <<<"$r5")" = "\$0.25/\$11.10" ]'
ok "the model and effort each stage was configured with" \
  '[ "$(cut -d/ -f20- <<<"$r5")" = "claude-opus-5-5 max: Build, Verify · claude-sonnet-5-5 low: Raise PR · claude-opus-5-5 high: Pre-review, PR Review, Review 1, Review 2, Review 3 · claude-sonnet-5-5 medium: Refresh" ]'
r7=$(row "r#7" | sed 's|https://github.com/o/r/pull/7||')
ok "a pull request closed unmerged says so, and a | in a title is escaped" 'grep -qF "| Try a \| pipe *(not merged)* |" "$ROOT/out/costs.md"'
ok "a review that gave no tier leaves it empty, and a chain that never ran leaves its cells empty" \
  '[ "$(cut -d/ -f7-13 <<<"$r7")" = "/Optional/////" ]'
ok "a total row sums sizes and costs over every row" \
  'grep -qxF "| **Total** | | | **1,239** | **310** | **42** | | | **\$1.00** | **\$3.00** | **\$0.25** | | **\$4.25** | **\$7.00** | **\$0.60** | **\$1.00** | **\$8.60** | **\$0.25** | **\$13.10** | |" "$ROOT/out/costs.md"'

echo "The CSV holds the same rows, plain:"
ok "a header, then one line per closed pull request, newest first" \
  '[ "$(head -1 "$ROOT/out/costs.csv")" = "Repo,PR,Url,Title,Merged,Closed,CodeLines,TestLines,DocsLines,Risk,HumanReview,BuildCost,VerifyCost,RaisePrCost,PreReviewCost,ChainSubtotalCost,ReviewCost,FollowUp1Cost,FollowUp2Cost,ReviewSubtotalCost,RefreshCost,TotalCost,ModelAndEffort" ] && [ "$(wc -l < "$ROOT/out/costs.csv")" = 3 ]'
ok "numbers plain, text quoted, a title's pipe as written" \
  '[ "$(sed -n 2p "$ROOT/out/costs.csv")" = "\"o/r\",7,https://github.com/o/r/pull/7,\"Try a | pipe\",false,\"2026-12-04\",5,0,0,\"\",\"Optional\",,,,,,2.00,,,2.00,,2.00,\"claude-opus-5-5 high: PR Review\"" ]'
ok "a sum is to the cent" 'sed -n 3p "$ROOT/out/costs.csv" | grep -qF ",1.00,3.00,0.25,,4.25,5.00,0.60,1.00,6.60,0.25,11.10,"'

echo "Every record is listed flat, and open pull requests are named:"
ok "records.jsonl has a line per record, each with its repository and pull request" \
  '[ "$(wc -l < "$ROOT/out/records.jsonl")" = 15 ] && jq -e -s "all(.[]; .repo == \"o/r\" and (.pr | IN(5, 7, 9)) and (.id | type == \"string\"))" "$ROOT/out/records.jsonl" >/dev/null'
ok "in order of repository, pull request and time" \
  '[ "$(jq -r "\"\(.pr) \(.run)\"" "$ROOT/out/records.jsonl" | head -3 | paste -sd,)" = "5 Build,5 Verify,5 Verify" ] && [ "$(tail -1 "$ROOT/out/records.jsonl" | jq -r .pr)" = 9 ]'
ok "open.md names a pull request with records but no Closed record, and only that one" \
  'grep -qF "[r#9](https://github.com/o/r/pull/9)" "$ROOT/out/open.md" && ! grep -qE "r#(5|7)\]" "$ROOT/out/open.md"'

echo "A rebuild reads the records as they stand:"
f=$(cd "$ROOT" && ls records/o/r/5/*-build-*.json)
jq -c '.cost.total_cost_usd = 2' "$ROOT/$f" > "$ROOT/x" && mv "$ROOT/x" "$ROOT/$f"
touch "$ROOT/out/stale.md"
run build
ok "a hand-corrected record is what the page shows" '[ "$RC" = 0 ] && [ "$(row "r#5" | sed "s|https://github.com/o/r/pull/5||" | cut -d/ -f9)" = "\$2.00" ]'
ok "and out/ is regenerated whole, so nothing stale is left" '[ ! -e "$ROOT/out/stale.md" ]'
cp -r "$ROOT/out" "$ROOT/before"
printf '{"run": "Build"}\n' > "$ROOT/records/o/r/5/2026-12-09T00-00-00Z-build-ffffffff.json"
run build
ok "a record file that is not a record fails the build, naming it, and out/ is left as it was" \
  '[ "$RC" != 0 ] && grep -qF "2026-12-09T00-00-00Z-build-ffffffff.json" <<<"$OUTPUT" && diff -r "$ROOT/before" "$ROOT/out" >/dev/null'
rm "$ROOT/records/o/r/5/2026-12-09T00-00-00Z-build-ffffffff.json"
printf 'not json\n' > "$ROOT/records/o/r/7/broken.json"
run build
ok "and so does one that is not JSON" '[ "$RC" != 0 ] && grep -qF "broken.json" <<<"$OUTPUT" && diff -r "$ROOT/before" "$ROOT/out" >/dev/null'

echo "A stats repository with no records builds empty extracts:"
new_case
run build
ok "the page has its header and no rows, and nothing is open" \
  '[ "$RC" = 0 ] && grep -qF "| PR | Title |" "$ROOT/out/costs.md" && ! grep -qE "^\| \[" "$ROOT/out/costs.md" && [ "$(wc -l < "$ROOT/out/costs.csv")" = 1 ] && [ ! -s "$ROOT/out/records.jsonl" ]'

echo "Wrong invocation is refused:"
new_case
run
ok "no command" '[ "$RC" != 0 ] && grep -q "^stats: " <<<"$OUTPUT"'
run deploy
ok "an unknown command" '[ "$RC" != 0 ] && grep -q "^stats: " <<<"$OUTPUT"'
run store
ok "store with no bundle" '[ "$RC" != 0 ] && grep -q "^stats: " <<<"$OUTPUT"'

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
