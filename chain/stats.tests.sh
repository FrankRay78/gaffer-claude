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

# next_id — the next record id, its number counted in a file, since records are made in subshells.
next_id() {
  local n; n=$(( $(cat "$SB/id" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$SB/id"
  printf '%08x-0000-4000-8000-%012x' "$n" "$n"
}
# rec <run> <at> <usd|-> [model effort] [review-json] — one schema 2 run record, on stdout.
rec() {
  jq -n -c --arg id "$(next_id)" --arg run "$1" --arg at "$2" --arg usd "$3" \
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
  jq -n -c --arg id "$(next_id)" --arg at "$1" --argjson m "$2" --arg t "$3" \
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
for bad in 'del(.repo) | .schema = 1' '.records[0].run = "Deploy"' '.records[0].id = "x"' '.repo = "../../etc"' '.repo = "o/.."' '.repo = "o/."' '.repo = "o/.git"'; do
  new_case
  bundle o/r 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high)"
  jq -c "$bad" "$ROOT/bundle.json" > "$ROOT/bad.json"
  run store bad.json
  ok "refused: $bad" '[ "$RC" != 0 ] && [ -n "$OUTPUT" ] && [ ! -e "$ROOT/records" ]'
done
new_case
printf '{"schema": 1, "pr": 5, "records": [{"run": "Verify", "at": "2026-12-07T10:00:00Z", "commit": null, "cost": null}]}\n' > "$ROOT/bad.json"
run store bad.json
ok "refused: a schema 1 bundle the shape check keeps" '[ "$RC" != 0 ] && bash "$HERE/pr-record.sh" check "$ROOT/bad.json" && [ ! -e "$ROOT/records" ]'
new_case
bundle o/r 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high)"
sed 's/"pr":5,/"pr":5.0,/' "$ROOT/bundle.json" > "$ROOT/bad.json"
run store bad.json
ok "refused: a pull request number written 5.0" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'
new_case
run store nothing.json
ok "a missing file is refused" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'

# A repository's pull requests: #5 built by the chain, reviewed, followed up three rounds and refreshed twice;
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
ok "the header is today's columns, with total tokens, and model and effort" \
  'grep -qxF "| PR | Title | Closed | Code | Tests | Docs | Risk | Human review | Build | Verify | Raise PR | Pre-review | Chain subtotal | Review | Follow-up 1 | Follow-up 2+ | Review subtotal | Refresh | Total cost | Total tokens | Model and effort |" "$ROOT/out/costs.md"'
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
  '[ "$(cut -d/ -f21- <<<"$r5")" = "claude-opus-5-5 max: Build, Verify · claude-sonnet-5-5 low: Raise PR · claude-opus-5-5 high: Pre-review, PR Review, Review 1, Review 2, Review 3 · claude-sonnet-5-5 medium: Refresh" ]'
r7=$(row "r#7" | sed 's|https://github.com/o/r/pull/7||')
ok "a pull request closed unmerged says so, and a | in a title is escaped" 'grep -qF "| Try a \| pipe *(not merged)* |" "$ROOT/out/costs.md"'
ok "a review that gave no tier leaves it empty, and a chain that never ran leaves its cells empty" \
  '[ "$(cut -d/ -f7-13 <<<"$r7")" = "/Optional/////" ]'
ok "a total row sums sizes and costs over every row" \
  'grep -qxF "| **Total** | | | **1,239** | **310** | **42** | | | **\$1.00** | **\$3.00** | **\$0.25** | | **\$4.25** | **\$7.00** | **\$0.60** | **\$1.00** | **\$8.60** | **\$0.25** | **\$13.10** | | |" "$ROOT/out/costs.md"'

echo "The CSV holds the same rows, plain:"
ok "a header, then one line per closed pull request, newest first" \
  '[ "$(head -1 "$ROOT/out/costs.csv")" = "Repo,PR,Url,Title,Merged,Closed,CodeLines,TestLines,DocsLines,Risk,HumanReview,BuildCost,VerifyCost,RaisePrCost,PreReviewCost,ChainSubtotalCost,ReviewCost,FollowUp1Cost,FollowUp2Cost,ReviewSubtotalCost,RefreshCost,TotalCost,TotalTokensMillions,ModelAndEffort" ] && [ "$(wc -l < "$ROOT/out/costs.csv")" = 3 ]'
ok "numbers plain, text quoted, a title's pipe as written" \
  '[ "$(sed -n 2p "$ROOT/out/costs.csv")" = "\"o/r\",7,https://github.com/o/r/pull/7,\"Try a | pipe\",false,\"2026-12-04\",5,0,0,\"\",\"Optional\",,,,,,2.00,,,2.00,,2.00,,\"claude-opus-5-5 high: PR Review\"" ]'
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
rm "$ROOT/records/o/r/7/broken.json"
one=$(cd "$ROOT" && ls records/o/r/7/*.json | head -1)
refused_build() { names=$2; run build; ok "$1 fails the build, naming it, and out/ is left as it was" '[ "$RC" != 0 ] && grep -qF "$names" <<<"$OUTPUT" && diff -r "$ROOT/before" "$ROOT/out" >/dev/null && ! ls -a "$ROOT" | grep -q "^.stats-build"'; }
: > "$ROOT/records/o/r/7/empty.json"; refused_build "an empty record file" empty.json; rm "$ROOT/records/o/r/7/empty.json"
cat "$ROOT/$one" "$ROOT/$one" > "$ROOT/records/o/r/7/two.json"; refused_build "a file holding two records" two.json; rm "$ROOT/records/o/r/7/two.json"
cp "$ROOT/$one" "$ROOT/records/o/r/7/copy.json"; refused_build "a record kept twice" "records/o/r/7"; rm "$ROOT/records/o/r/7/copy.json"
cp "$ROOT/$one" "$ROOT/records/o/r/stray.json"; refused_build "a file outside a pull request's directory" records/o/r/stray.json; rm "$ROOT/records/o/r/stray.json"
printf 'x\n' > "$ROOT/records/o/r/7/notes.txt"; refused_build "a file that is not .json" notes.txt; rm "$ROOT/records/o/r/7/notes.txt"
mkdir -p "$ROOT/records/o/r/7/sub" && cp "$ROOT/$one" "$ROOT/records/o/r/7/sub/"; refused_build "a file below a pull request's directory" records/o/r/7/sub; rm -r "$ROOT/records/o/r/7/sub"
cp "$ROOT/$one" "$ROOT/records/o/r/7/.hidden.json"; refused_build "a hidden file" records/o/r/7/.hidden.json; rm "$ROOT/records/o/r/7/.hidden.json"
mkdir "$ROOT/records/o/r/11"; refused_build "a pull request's directory with no record" records/o/r/11; rmdir "$ROOT/records/o/r/11"
run build
ok "and with each put right it builds again" '[ "$RC" = 0 ]'

echo "Pull requests of the same number in two repositories are two rows:"
new_case
bundle o/r 4 "$(rec Build 2026-12-01T10:00:00Z 1 m high)" "$(closed 2026-12-02T09:00:00Z true 'In r' 1 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
bundle p/s 4 "$(rec Build 2026-12-01T10:00:00Z 2 m high)" "$(closed 2026-12-02T09:00:00Z true 'In s' 3 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
run build
ok "each with its own link, title, lines and cost" \
  '[ "$RC" = 0 ] && grep -qF "| [r#4](https://github.com/o/r/pull/4) | In r | 2026-12-02 | 1 |" "$ROOT/out/costs.md" && grep -qF "| [s#4](https://github.com/p/s/pull/4) | In s | 2026-12-02 | 3 |" "$ROOT/out/costs.md" && [ "$(row "r#4" | sed "s|https://github.com/o/r/pull/4||" | cut -d/ -f9)" = "\$1.00" ] && [ "$(row "s#4" | sed "s|https://github.com/p/s/pull/4||" | cut -d/ -f9)" = "\$2.00" ]'
ok "and records.jsonl keeps them apart" '[ "$(jq -r "\"\(.repo)#\(.pr) \(.run)\"" "$ROOT/out/records.jsonl" | paste -sd,)" = "o/r#4 Build,o/r#4 Closed,p/s#4 Build,p/s#4 Closed" ]'

echo "Costs are shown as they can be read, and text as it can be shown:"
new_case
usage_rec() { rec "$1" "$2" - m high | jq -c --argjson u "$3" '.cost.modelUsage = $u'; }
bundle o/r 3 "$(usage_rec Build 2026-12-01T10:00:00Z '{"a": {"costUSD": 1.004}, "b": {"costUSD": 0.5}}')" \
  "$(usage_rec Verify 2026-12-01T11:00:00Z '{"a": {"costUSD": 1}, "b": {"inputTokens": 5}}')" \
  "$(rec Verify 2026-12-01T12:00:00Z 2 m high)" \
  "$(rec 'Raise PR' 2026-12-01T12:30:00Z -1.5 m high)" \
  "$(rec Refresh 2026-12-01T13:00:00Z 1234.5 m high)" \
  "$(closed 2026-12-02T09:00:00Z true 'Old title' 1 0 0 0 0 0)" "$(closed 2026-12-03T09:00:00Z true '=HYPERLINK("x") a\|b' 2 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
run build
r3=$(row "r#3" | sed 's|https://github.com/o/r/pull/3||')
ok "a cost from modelUsage alone is the sum of its figures" '[ "$RC" = 0 ] && [ "$(cut -d/ -f9 <<<"$r3")" = "\$1.50" ]'
ok "a stage with a run whose cost is not all there is empty, not a partial sum" '[ "$(cut -d/ -f10 <<<"$r3")" = "" ]'
ok "a negative cost keeps its sign, and thousands are separated" '[ "$(cut -d/ -f11 <<<"$r3")" = "-\$1.50" ] && [ "$(cut -d/ -f18 <<<"$r3")" = "\$1,234.50" ]'
ok "a pull request closed twice is shown as its last close" '[ "$(cut -d/ -f4 <<<"$r3")" = 2 ] && grep -qF "| 2026-12-03 |" "$ROOT/out/costs.md"'
ok "a backslash before a | in a title does not end its cell" 'grep -qF "| =HYPERLINK(\"x\") a\\\\\|b | 2026-12-03 |" "$ROOT/out/costs.md"'
ok "a title a spreadsheet would read as a formula is opened with a quote mark, its quotes doubled" \
  'sed -n 2p "$ROOT/out/costs.csv" | grep -qF ",\"'"'"'=HYPERLINK(\"\"x\"\") a\\|b\","'
ok "and the CSV signs a negative cost too" 'sed -n 2p "$ROOT/out/costs.csv" | grep -qF ",1.50,,-1.50,"'

echo "Total tokens counts every run's tokens, in millions:"
new_case
# tok_rec <run> <cost-fields> — a $1, m/high record whose cost carries those fields too.
tok_rec() { rec "$1" 2026-12-01T10:00:00Z 1 m high | jq -c --argjson c "$2" '.cost += $c'; }
# four <in> <out> <cache-read> <cache-write> — one model's token figures.
four() { printf '{"inputTokens": %s, "outputTokens": %s, "cacheReadInputTokens": %s, "cacheCreationInputTokens": %s}' "$@"; }
# tok_pr <pr> <record…> — the pull request's records and a Closed record, stored.
tok_pr() {
  local pr=$1; shift
  bundle o/r "$pr" "$@" "$(closed "2026-12-${pr}T09:00:00Z" true "Tokens $pr" 1 0 0 0 0 0)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
}
tok_pr 11 "$(tok_rec Build "{\"modelUsage\": {\"a\": $(four 1000000 200000 3000000 60000), \"b\": $(four 100000 0 0 0)}}")" \
  "$(tok_rec Verify '{"usage": {"input_tokens": 1000000, "output_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 2000000}}')" \
  "$(tok_rec 'PR Review' "{\"modelUsage\": {\"a\": $(four 500000 0 0 0)}, \"usage\": {\"input_tokens\": 9000000, \"output_tokens\": 0, \"cache_creation_input_tokens\": 0, \"cache_read_input_tokens\": 0}}")" \
  "$(tok_rec Refresh "{\"modelUsage\": {\"a\": $(four 100000 0 0 0)}}")"
tok_pr 12 "$(tok_rec Build "{\"modelUsage\": {\"a\": $(four 5000000 0 0 0)}}")" "$(rec Verify 2026-12-01T11:00:00Z 1 m high)"
tok_pr 13 "$(tok_rec Build "{\"modelUsage\": {\"a\": $(four 1260000 0 0 0)}}")"
tok_pr 14 "$(tok_rec Build "{\"modelUsage\": {\"a\": $(four 5000000 0 0 0), \"b\": {}}}")"
tok_pr 15 "$(tok_rec Build '{"modelUsage": {"a": {"inputTokens": 5000000, "outputTokens": 0, "cacheReadInputTokens": 0}}}')"
tok_pr 16 "$(tok_rec Build '{"modelUsage": {"a": {"inputTokens": 1}}, "usage": {"input_tokens": 9000000, "output_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}}')"
tok_pr 17 "$(tok_rec Build "{\"modelUsage\": {\"a\": $(four 40000 0 0 0)}}")"
tok_pr 18 "$(tok_rec Build "{\"modelUsage\": {\"a\": $(four 1234560000 0 0 0)}}")"
run build
tokens_of() { row "r#$1" | sed "s|https://github.com/o/r/pull/$1||" | cut -d/ -f20; }
ok "every run's tokens, cache reads and writes and a refresh included, modelUsage over usage, to a tenth of a million" \
  '[ "$RC" = 0 ] && [ "$(tokens_of 11)" = "8.0M" ] && [ "$(tokens_of 13)" = "1.3M" ] && [ "$(tokens_of 17)" = "0.0M" ]'
ok "thousands of millions are separated" '[ "$(tokens_of 18)" = "1,234.6M" ]'
ok "empty where a run has no token figures, not a partial sum" '[ "$(tokens_of 12)" = "" ]'
ok "empty where a model's figures are missing or incomplete, and usage is not used in their place" \
  '[ "$(tokens_of 14)/$(tokens_of 15)/$(tokens_of 16)" = "//" ]'
ok "the bottom row sums the cells above it, as rounded" 'grep -qE "^\| \*\*Total\*\* .*\| \*\*1,243\.9M\*\* \| \|$" "$ROOT/out/costs.md"'
ok "the CSV gives the same figures, plain" \
  '[ "$(awk -F, "NR > 1 { print \$2 \"=\" \$23 }" "$ROOT/out/costs.csv" | sort -n | paste -sd,)" = "11=8.0,12=,13=1.3,14=,15=,16=,17=0.0,18=1234.6" ]'

echo "A stats repository with no records builds empty extracts:"
new_case
run build
ok "the page has its header and no rows, and nothing is open" \
  '[ "$RC" = 0 ] && grep -qF "| PR | Title |" "$ROOT/out/costs.md" && ! grep -qE "^\| \[" "$ROOT/out/costs.md" && [ "$(wc -l < "$ROOT/out/costs.csv")" = 1 ] && [ ! -s "$ROOT/out/records.jsonl" ] && grep -qF "No pull request has records without a Closed record." "$ROOT/out/open.md"'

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
