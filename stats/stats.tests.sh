#!/usr/bin/env bash
#
# stats.tests.sh — standalone test matrix for stats.sh.
#
# The script's job is what a stats repository holds: one file per record a bundle carries, and the
# extracts in out/ built from every record file it can read. Both are provable from outside on a scratch
# directory standing in for the stats repository; nothing reaches GitHub.
#
#   Usage:  bash stats/stats.tests.sh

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
# rec <run> <at> <usd|-> [model effort] [review-json] [findings-json|-] — one schema 2 run record, on
# stdout. Its findings are those given, or none at all where `-` is.
rec() {
  jq -n -c --arg id "$(next_id)" --arg run "$1" --arg at "$2" --arg usd "$3" \
    --arg model "${4-m}" --arg effort "${5-high}" --arg review "${6-}" --arg findings "${7-}" '
    {id: $id, run: $run, at: $at, commit: null,
     model: $model, effort: $effort,
     gaffer: "89abcdef0123456789abcdef0123456789abcdef", outcome: "succeeded",
     cost: (if $usd == "-" then {type: "result"} else {type: "result", total_cost_usd: ($usd | tonumber)} end)}
    + (if $findings == "" then {findings: {critical: 0, major: 0, minor: null, mechanical: null, fixed: null, left: 0}}
       elif $findings == "-" then {} else {findings: ($findings | fromjson)} end)
    + (if $review == "" then {} else {review: ($review | fromjson)} end)
    + (if $run == "PR Review" or ($run | startswith("Review ")) then {options: {withNotes: true}} else {} end)'
}
# closed <at> <merged> <title> <code+> <code-> <tests+> <tests-> <docs+> <docs-> — a Closed record.
closed() {
  jq -n -c --arg id "$(next_id)" --arg at "$1" --argjson m "$2" --arg t "$3" \
    --argjson a "[${4},${5},${6},${7},${8},${9}]" '
    {id: $id, run: "Closed", at: $at, commit: null,
     close: {title: $t, merged: $m, closedAt: $at,
       lines: {code: {added: $a[0], deleted: $a[1]}, tests: {added: $a[2], deleted: $a[3]}, docs: {added: $a[4], deleted: $a[5]}}}}'
}
# bundle <repo> <pr> <record…> — a schema 2 bundle of those records, written to bundle.json.
bundle() {
  local repo=$1 pr=$2; shift 2
  printf '%s\n' "$@" | jq -s -c --arg repo "$repo" --argjson pr "$pr" '{schema: 2, repo: $repo, pr: $pr, records: .}' > "$ROOT/bundle.json"
}
stored() { (cd "$ROOT" && find records -type f -name '*.json' | sort); }
# cells <extract> <repo> <pr> <column>… — those columns of that pull request's row in an extract of
# out/, `/`-separated. The cells it is used on hold no comma.
cells() {
  local file=$1 repo=$2 pr=$3; shift 3
  awk -F, -v repo="\"$repo\"" -v pr="$pr" -v want="$*" '
    BEGIN { n = split(want, w, " ") }
    NR == 1 { for (i = 1; i <= NF; i++) col[$i] = i; next }
    $1 == repo && $2 == pr { out = ""; for (j = 1; j <= n; j++) out = out (j > 1 ? "/" : "") $col[w[j]]; print out }' "$ROOT/out/$file"
}

echo "Storing a bundle writes each record to its own file:"
new_case
rm -f "$SB/id"
bundle o/r 658 "$(rec Build 2026-12-07T16:41:10Z 1.5 claude-opus-5-5 max)" "$(rec 'Raise PR' 2026-12-07T17:02:00Z 0.25 claude-sonnet-5-5 low)"
run store bundle.json
ok "one file per record, under the repository and pull request, named by time, run and id" \
  '[ "$RC" = 0 ] && [ "$(stored | paste -sd,)" = "records/o/r/658/2026-12-07T16-41-10Z-build-00000001.json,records/o/r/658/2026-12-07T17-02-00Z-raise-pr-00000002.json" ]'
ok "each file holds its record as it came" \
  '[ "$(jq -c . "$ROOT/records/o/r/658/2026-12-07T16-41-10Z-build-00000001.json")" = "$(jq -c ".records[0]" "$ROOT/bundle.json")" ]'
printf '{"corrected": true}\n' > "$ROOT/records/o/r/658/2026-12-07T16-41-10Z-build-00000001.json"
run store bundle.json
ok "a record delivered again is left alone, so a hand correction to it stands" \
  '[ "$RC" = 0 ] && [ "$(jq -c . "$ROOT/records/o/r/658/2026-12-07T16-41-10Z-build-00000001.json")" = "{\"corrected\":true}" ] && [ "$(stored | wc -l)" = 2 ]'
bundle o/r 658 "$(rec 'Review 2' 2026-12-08T09:00:00Z 0.4 m high '{"risk":"Low"}')"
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
ok "refused: a schema 1 bundle" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'
new_case
bundle o/r 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high)"
sed 's/"pr":5,/"pr":5.0,/' "$ROOT/bundle.json" > "$ROOT/bad.json"
run store bad.json
ok "refused: a pull request number written 5.0" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'
new_case
run store nothing.json
ok "a missing file is refused" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'

# findings <critical> <major> <minor> <mechanical> <fixed> <left> — a findings object, `n` a null.
findings() { jq -n -c --arg v "$*" '$v | split(" ") | map(if . == "n" then null else tonumber end)
  | {critical: .[0], major: .[1], minor: .[2], mechanical: .[3], fixed: .[4], left: .[5]}'; }

# A repository's pull requests: #5 built by the chain, reviewed, followed up three rounds and refreshed twice;
# #7 reviewed only, with counts missing, closed unmerged; #9 still open.
fixture() {
  bundle o/r 5 \
    "$(rec Build 2026-12-01T10:00:00Z 1.00 claude-opus-5-5 max)" \
    "$(rec Verify 2026-12-01T11:00:00Z 2.50 claude-opus-5-5 max '' "$(findings 1 2 3 n 4 5)")" \
    "$(rec Verify 2026-12-01T11:30:00Z 0.50 claude-opus-5-5 max '' "$(findings 0 1 1 n 2 3)")" \
    "$(rec 'Raise PR' 2026-12-01T12:00:00Z 0.25 claude-sonnet-5-5 low)" \
    "$(rec Pre-review 2026-12-01T13:00:00Z - claude-opus-5-5 high '' "$(findings 1 0 2 1 3 0)")"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec 'PR Review' 2026-12-01T14:00:00Z 5.00 claude-opus-5-5 high '{"risk":"Medium","humanReview":"Light"}' "$(findings 2 3 4 5 n 6)")"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec 'Review 1' 2026-12-01T15:00:00Z 0.60 claude-opus-5-5 high '{"risk":"High","humanReview":"Detailed"}' "$(findings 1 1 n n 2 2)")"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec 'Review 2' 2026-12-01T16:00:00Z 0.70 claude-opus-5-5 high '' "$(findings 0 1 n n 1 1)")" \
    "$(rec 'Review 3' 2026-12-01T17:00:00Z 0.30 claude-opus-5-5 high '' "$(findings 1 0 n n 2 0)")"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(rec Refresh 2026-12-01T18:00:00Z 0.10 claude-sonnet-5-5 medium)" "$(rec Refresh 2026-12-01T18:30:00Z 0.15 claude-sonnet-5-5 medium)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 5 "$(closed 2026-12-02T09:00:00Z true 'Count the lines' 1200 34 300 10 40 2)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 7 "$(rec 'PR Review' 2026-12-03T10:00:00Z 2.00 claude-opus-5-5 high '{"humanReview":"Optional"}' '{"critical": 1, "major": 0}')" \
    "$(closed 2026-12-04T09:00:00Z false 'Abandoned' 5 0 0 0 0 0)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
  bundle o/r 9 "$(rec Build 2026-12-05T10:00:00Z 3.00 claude-opus-5-5 max)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
}

echo "Building writes the cost extract, one row per closed pull request:"
new_case
fixture
run build
ok "it succeeds and writes the extracts, and no costs.md" \
  '[ "$RC" = 0 ] && [ "$(cd "$ROOT/out" && ls | paste -sd,)" = "costs.csv,findings-counts.csv,findings.csv,records.jsonl" ]'
ok "nothing in out/ links to costs.md" '! grep -rqF "costs.md" "$ROOT/out"'
ok "the header is today's columns, with total tokens and without model and effort" \
  '[ "$(head -1 "$ROOT/out/costs.csv")" = "Repo,PR,Url,Merged,Closed,CodeLines,TestLines,DocsLines,Risk,HumanReview,BuildCost,VerifyCost,RaisePrCost,PreReviewCost,ChainSubtotalCost,ReviewCost,FollowUp1Cost,FollowUp2Cost,ReviewSubtotalCost,RefreshCost,TotalCost,TotalTokensMillions" ]'
ok "rows run by pull request number, and a pull request with no Closed record has no row" \
  '[ "$(awk -F, "NR > 1 { print \$2 }" "$ROOT/out/costs.csv" | paste -sd,)" = "5,7" ]'
ok "a row links its pull request, and gives its close date" \
  '[ "$(cells costs.csv o/r 5 Url Closed)" = "https://github.com/o/r/pull/5/\"2026-12-02\"" ]'
ok "lines are added plus deleted, by kind" '[ "$(cells costs.csv o/r 5 CodeLines TestLines DocsLines)" = "1234/310/42" ]'
ok "risk and human review come from the first review, not a later round" '[ "$(cells costs.csv o/r 5 Risk HumanReview)" = "\"Medium\"/\"Light\"" ]'
ok "each stage's cost, a repeated stage summed, one with no figure empty" \
  '[ "$(cells costs.csv o/r 5 BuildCost VerifyCost RaisePrCost PreReviewCost)" = "1.00/3.00/0.25/" ]'
ok "the chain subtotal is the cells beside it" '[ "$(cells costs.csv o/r 5 ChainSubtotalCost)" = "4.25" ]'
ok "review, follow-up 1, every later round summed, and their subtotal" \
  '[ "$(cells costs.csv o/r 5 ReviewCost FollowUp1Cost FollowUp2Cost ReviewSubtotalCost)" = "5.00/0.60/1.00/6.60" ]'
ok "refresh sessions summed, and the total of every subtotal" '[ "$(cells costs.csv o/r 5 RefreshCost TotalCost)" = "0.25/11.10" ]'
ok "a pull request closed unmerged says so" '[ "$(cells costs.csv o/r 7 Merged)" = false ]'
ok "a review that gave no tier leaves it empty, and a chain that never ran leaves its cells empty" \
  '[ "$(cells costs.csv o/r 7 Risk HumanReview BuildCost VerifyCost RaisePrCost PreReviewCost ChainSubtotalCost)" = "\"\"/\"Optional\"/////" ]'
ok "numbers plain and text quoted" \
  '[ "$(sed -n 3p "$ROOT/out/costs.csv")" = "\"o/r\",7,https://github.com/o/r/pull/7,false,\"2026-12-04\",5,0,0,\"\",\"Optional\",,,,,,2.00,,,2.00,,2.00," ]'

echo "findings-counts.csv holds each stage's counts beside the costs:"
STAGES="Verify PreReview PrReview FollowUp1 FollowUp2"
COUNTS="Critical Major Minor Mechanical Fixed Left"
cols_of() { for st in $1; do for c in $COUNTS; do printf '%s%s ' "$st" "$c"; done; done; }
header=Repo,PR; for st in $STAGES; do for c in $COUNTS; do header="$header,$st$c"; done; done
ok "the header is Repo and PR, then a column for each count of each reviewing stage" \
  '[ "$(head -1 "$ROOT/out/findings-counts.csv")" = "$header" ]'
ok "it has the rows of costs.csv, in the same order, keyed by the same Repo and PR" \
  '[ "$(cut -d, -f1,2 "$ROOT/out/findings-counts.csv")" = "$(cut -d, -f1,2 "$ROOT/out/costs.csv" | sed "1s/.*/Repo,PR/")" ]'
# SCENARIO: findings counts sit beside costs
ok "a repeated stage's counts are summed, except Left, which is the latest run's, and a not-looked-for count leaves its cell empty" \
  '[ "$(cells findings-counts.csv o/r 5 $(cols_of Verify))" = "1/3/4//6/3" ]'
ok "a stage run once gives its counts as recorded" '[ "$(cells findings-counts.csv o/r 5 $(cols_of PreReview))" = "1/0/2/1/3/0" ]'
ok "the first review gives its counts, an unset one empty" '[ "$(cells findings-counts.csv o/r 5 $(cols_of PrReview))" = "2/3/4/5//6" ]'
ok "Follow-up 1 is the first round" '[ "$(cells findings-counts.csv o/r 5 $(cols_of FollowUp1))" = "1/1///2/2" ]'
ok "Follow-up 2+ sums every later round, and its Left is the latest round's" '[ "$(cells findings-counts.csv o/r 5 $(cols_of FollowUp2))" = "1/1///3/0" ]'
ok "a pull request with counts missing or no run of a stage leaves those cells empty" \
  '[ "$(cells findings-counts.csv o/r 7 $(cols_of "$STAGES") | tr -d /)" = "10" ] && [ "$(cells findings-counts.csv o/r 7 $(cols_of PrReview))" = "1/0////" ]'
ok "costs.csv has the matching row" '[ "$(cells costs.csv o/r 5 TotalCost)" = "11.10" ]'

echo "Every record is listed flat:"
ok "records.jsonl has a line per record, each with its repository and pull request" \
  '[ "$(wc -l < "$ROOT/out/records.jsonl")" = 15 ] && jq -e -s "all(.[]; .repo == \"o/r\" and (.pr | IN(5, 7, 9)) and (.id | type == \"string\"))" "$ROOT/out/records.jsonl" >/dev/null'
ok "in order of repository, pull request and time" \
  '[ "$(jq -r "\"\(.pr) \(.run)\"" "$ROOT/out/records.jsonl" | head -3 | paste -sd,)" = "5 Build,5 Verify,5 Verify" ] && [ "$(tail -1 "$ROOT/out/records.jsonl" | jq -r .pr)" = 9 ]'

echo "A rebuild reads the records as they stand:"
f=$(cd "$ROOT" && ls records/o/r/5/*-build-*.json)
jq -c '.cost.total_cost_usd = 2' "$ROOT/$f" > "$ROOT/x" && mv "$ROOT/x" "$ROOT/$f"
touch "$ROOT/out/stale.md"
run build
ok "a hand-corrected record is what the extract shows" '[ "$RC" = 0 ] && [ "$(cells costs.csv o/r 5 BuildCost)" = "2.00" ]'
ok "and out/ is regenerated whole, so nothing stale is left" '[ ! -e "$ROOT/out/stale.md" ]'
echo "An open pull request can be named from what is stored:"
new_case
bundle o/r 9 "$(rec 'Raise PR' 2026-12-05T10:00:00Z 0.25 m low | jq -c '.title = "Name the open one"')"
run store bundle.json
ok "the Raise PR record is stored with its title" '[ "$RC" = 0 ] && [ "$(jq -r .title "$ROOT"/records/o/r/9/*raise-pr*.json)" = "Name the open one" ]'
run build
ok "and the build keeps it" '[ "$RC" = 0 ] && [ "$(jq -r .title "$ROOT/out/records.jsonl")" = "Name the open one" ]'

echo "Pull requests of the same number in two repositories are two rows:"
new_case
bundle o/r 4 "$(rec Build 2026-12-01T10:00:00Z 1 m high)" "$(rec Verify 2026-12-01T10:30:00Z 1 m high '' "$(findings 1 1 1 n 1 1)")" "$(closed 2026-12-02T09:00:00Z true 'In r' 1 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
bundle p/s 4 "$(rec Build 2026-12-01T10:00:00Z 2 m high)" "$(rec Verify 2026-12-01T10:30:00Z 1 m high '' "$(findings 2 2 2 n 2 2)")" "$(closed 2026-12-02T09:00:00Z true 'In s' 3 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
run build
ok "each with its own link, lines and cost" \
  '[ "$RC" = 0 ] && [ "$(cells costs.csv o/r 4 Url CodeLines BuildCost)" = "https://github.com/o/r/pull/4/1/1.00" ] && [ "$(cells costs.csv p/s 4 Url CodeLines BuildCost)" = "https://github.com/p/s/pull/4/3/2.00" ]'
ok "and its own findings counts" \
  '[ "$(cells findings-counts.csv o/r 4 VerifyCritical VerifyLeft)" = "1/1" ] && [ "$(cells findings-counts.csv p/s 4 VerifyCritical VerifyLeft)" = "2/2" ]'
ok "and records.jsonl keeps them apart" '[ "$(jq -r "\"\(.repo)#\(.pr) \(.run)\"" "$ROOT/out/records.jsonl" | paste -sd,)" = "o/r#4 Build,o/r#4 Verify,o/r#4 Closed,p/s#4 Build,p/s#4 Verify,p/s#4 Closed" ]'

echo "Costs are shown as they can be read:"
new_case
usage_rec() { rec "$1" "$2" - m high | jq -c --argjson u "$3" '.cost.modelUsage = $u'; }
bundle o/r 3 "$(usage_rec Build 2026-12-01T10:00:00Z '{"a": {"costUSD": 1.004}, "b": {"costUSD": 0.5}}')" \
  "$(usage_rec Verify 2026-12-01T11:00:00Z '{"a": {"costUSD": 1}, "b": {"inputTokens": 5}}')" \
  "$(rec Verify 2026-12-01T12:00:00Z 2 m high)" \
  "$(rec 'Raise PR' 2026-12-01T12:30:00Z -1.5 m high)" \
  "$(rec Refresh 2026-12-01T13:00:00Z 1234.5 m high)" \
  "$(closed 2026-12-02T09:00:00Z true 'Old title' 1 0 0 0 0 0)" "$(closed 2026-12-03T09:00:00Z true 'New title' 2 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
run build
ok "a cost from modelUsage alone is the sum of its figures" '[ "$RC" = 0 ] && [ "$(cells costs.csv o/r 3 BuildCost)" = "1.50" ]'
ok "a stage with a run whose cost is not all there is empty, not a partial sum" '[ "$(cells costs.csv o/r 3 VerifyCost)" = "" ]'
ok "a negative cost keeps its sign" '[ "$(cells costs.csv o/r 3 RaisePrCost)" = "-1.50" ]'
ok "a pull request closed twice is shown as its last close" '[ "$(cells costs.csv o/r 3 CodeLines)" = 2 ] && [ "$(cells costs.csv o/r 3 Closed)" = "\"2026-12-03\"" ]'
ok "and a cost over a thousand is plain" '[ "$(cells costs.csv o/r 3 RefreshCost)" = "1234.50" ]'

echo "Findings counts are shown only as they can be read:"
new_case
# A closed pull request with three follow-up rounds, the third's counts unreadable (no findings at all).
bundle o/r 21 "$(rec 'PR Review' 2026-12-01T10:00:00Z 1 m high '' "$(findings 1 1 1 1 n 1)")" \
  "$(rec 'Review 1' 2026-12-01T11:00:00Z 1 m high '' "$(findings 2 2 n n 2 2)")" \
  "$(rec 'Review 2' 2026-12-01T12:00:00Z 1 m high '' "$(findings 3 3 n n 3 3)")" \
  "$(rec 'Review 3' 2026-12-01T13:00:00Z 1 m high '' -)" \
  "$(closed 2026-12-02T09:00:00Z true 'Rounds' 1 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
# Follow-up 2+ is Review 2 to 4: only Review 2 counted minor, and it gave no Left.
bundle o/r 22 "$(rec 'Review 1' 2026-12-01T11:00:00Z 1 m high '' "$(findings 1 1 n n 1 1)")" \
  "$(rec 'Review 2' 2026-12-01T12:00:00Z 1 m high '' '{"critical": 2, "major": 2, "minor": 4, "mechanical": null, "fixed": 2}')" \
  "$(rec 'Review 3' 2026-12-01T13:00:00Z 1 m high '' "$(findings 3 3 n n 3 3)")" \
  "$(rec 'Review 4' 2026-12-01T14:00:00Z 1 m high '' "$(findings 4 4 n n 4 4)")" \
  "$(closed 2026-12-02T09:00:00Z true 'Partial' 1 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
run build
# SCENARIO: an unreadable round leaves its cell empty
ok "an unreadable later round empties Follow-up 2+, and Follow-up 1 keeps the first round's counts" \
  '[ "$RC" = 0 ] && [ "$(cells findings-counts.csv o/r 21 $(cols_of FollowUp1))" = "2/2///2/2" ] && [ "$(cells findings-counts.csv o/r 21 $(cols_of FollowUp2) | tr -d /)" = "" ]'
ok "the stages around it keep their counts" '[ "$(cells findings-counts.csv o/r 21 $(cols_of PrReview))" = "1/1/1/1//1" ]'
ok "a count one of several runs did not give, or an earlier run missed in Left, leaves the cell empty, and the rest are summed" \
  '[ "$(cells findings-counts.csv o/r 22 $(cols_of FollowUp2))" = "9/9///9/" ]'

echo "A text field a spreadsheet would read as a formula is guarded in both CSVs:"
new_case
bundle -x/r 3 "$(rec Build 2026-12-01T10:00:00Z 1 m high)" "$(closed 2026-12-02T09:00:00Z true 'Guarded' 1 0 0 0 0 0)"
bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
run build
ok "a repository name opened with a minus sign is opened with a quote mark" \
  '[ "$RC" = 0 ] && sed -n 2p "$ROOT/out/costs.csv" | grep -qF "\"'"'"'-x/r\",3," && sed -n 2p "$ROOT/out/findings-counts.csv" | grep -qF "\"'"'"'-x/r\",3,"'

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
tokens_of() { cells costs.csv o/r "$1" TotalTokensMillions; }
ok "every run's tokens, cache reads and writes and a refresh included, modelUsage over usage, to a tenth of a million" \
  '[ "$RC" = 0 ] && [ "$(tokens_of 11)" = "8.0" ] && [ "$(tokens_of 13)" = "1.3" ] && [ "$(tokens_of 17)" = "0.0" ]'
ok "a thousand millions is plain" '[ "$(tokens_of 18)" = "1234.6" ]'
ok "every one of those pull requests has a row, so an empty cell below is a cell and not a missing row" \
  '[ "$(awk -F, "NR > 1 { print \$2 }" "$ROOT/out/costs.csv" | sort -n | paste -sd,)" = "11,12,13,14,15,16,17,18" ]'
ok "empty where a run has no token figures, not a partial sum" '[ "$(tokens_of 12)" = "" ]'
ok "empty where a model's figures are missing or incomplete, and usage is not used in their place" \
  '[ "$(tokens_of 14)/$(tokens_of 15)/$(tokens_of 16)" = "//" ]'

echo "A stats repository with no records builds empty extracts:"
new_case
run build
ok "each CSV has its header and no rows" \
  '[ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/costs.csv")" = 1 ] && [ "$(wc -l < "$ROOT/out/findings-counts.csv")" = 1 ] && [ "$(head -1 "$ROOT/out/findings.csv" | cut -d, -f1-3)" = "Repo,PR,Stage" ] && [ "$(wc -l < "$ROOT/out/findings.csv")" = 1 ] && [ ! -s "$ROOT/out/records.jsonl" ] && [ ! -e "$ROOT/out/costs.md" ]'

# made <make args…> — a record from pr-record.sh make, on stdout; its cost is not read from a reply.
made() { (cd "$ROOT" && bash "$HERE/pr-record.sh" make --result none.json --model m --effort high "$@" </dev/null); }
# it <n|-> <severity> <kind> <verdict> [outcome|-] [summary] — one finding entry; `-` leaves a field out.
it() {
  jq -n -c --arg n "$1" --arg s "$2" --arg k "$3" --arg v "$4" --arg o "${5--}" --arg m "${6-A claim about the line}" '
    (if $n == "-" then {} else {n: ($n | tonumber)} end)
    + {severity: $s, kind: $k, file: "commands/review-pr.md", line: 12, summary: $m, verdict: $v}
    + (if $o == "-" then {} else {outcome: $o} end)'
}
# detailed <counts-json> <settled-json|-> <item-json>… — a findings object holding those counts, settlements and entries.
detailed() {
  local c=$1 s=$2; shift 2
  printf '%s\n' "$@" | jq -s -c --argjson c "$c" --arg s "$s" '$c + {items: .} + (if $s == "-" then {} else {settled: ($s | fromjson)} end)'
}
# fcells <extract-column…> — the findings.csv cells of each row of o/r#5, one row to a line.
fcells() { cells findings.csv "${REPO:-o/r}" "${PRN:-5}" "$@"; }
SHA=0123456789abcdef0123456789abcdef01234567

# SCENARIO: noise is visible
echo "findings.csv has one row per finding:"
new_case
bundle o/r 5 "$(made --run 'PR Review' --at 2026-12-04T14:00:00Z --commit "$SHA" --model claude-opus-5-5 --effort high --with-notes --review-id 900 \
  --findings "$(detailed '{"critical":0,"major":0,"minor":0,"mechanical":null,"fixed":null,"left":0}' - \
    "$(it 1 critical correctness confirmed open 'Null path is not handled')" "$(it 2 major tests confirmed open 'Test checks mechanism')" \
    "$(it 3 minor conventions confirmed open 'Comment restates the code')" \
    "$(it - major security rejected - 'Input is not escaped')" "$(it - minor other rejected - 'Name is odd')")")"
run store bundle.json
run build
ok "the build succeeds and findings.csv is among the extracts" '[ "$RC" = 0 ] && [ "$(cd "$ROOT/out" && ls | paste -sd,)" = "costs.csv,findings-counts.csv,findings.csv,records.jsonl" ]'
ok "its header names the columns" \
  '[ "$(head -1 "$ROOT/out/findings.csv")" = "Repo,PR,Stage,Commit,Model,Effort,Review,N,Severity,Kind,File,Line,Summary,Verdict,Outcome,Reason" ]'
ok "five rows come from the run, whatever their verdict" '[ "$(fcells Stage | sort | uniq -c | tr -s " ")" = " 5 \"PR Review\"" ]'
ok "two of them are rejected" '[ "$(fcells Verdict | grep -c rejected)" = 2 ]'
ok "every row has its kind and summary" '[ "$(fcells Kind Summary | grep -c "\"\"")" = 0 ] && [ "$(fcells Kind | sort | paste -sd,)" = "\"conventions\",\"correctness\",\"other\",\"security\",\"tests\"" ]'
ok "a row carries its pull request, the commit reviewed, model, effort, severity, place and review" \
  '[ "$(fcells Commit Model Effort Review N Severity File Line | head -1)" = "\"$SHA\"/\"claude-opus-5-5\"/\"high\"/900/1/\"critical\"/\"commands/review-pr.md\"/12" ]'
ok "a rejected finding has no outcome" '[ "$(fcells Verdict Outcome | grep rejected | sort -u)" = "\"rejected\"/\"\"" ]'
ok "a confirmed finding no round has settled is open while the pull request is" '[ "$(fcells Verdict Outcome | grep confirmed | sort -u)" = "\"confirmed\"/\"open\"" ]'

# SCENARIO: a later round settles an outcome
echo "A later round's record settles an earlier finding's outcome, and the earlier record stays as it was:"
new_case
bundle o/r 5 "$(made --run 'PR Review' --at 2026-12-04T14:00:00Z --commit "$SHA" --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - \
  "$(it 1 major tests confirmed open 'Test checks mechanism')")")"
run store bundle.json
before=$(cat "$ROOT"/records/o/r/5/*pr-review*.json)
bundle o/r 5 "$(made --follow-up 1 --at 2026-12-05T10:00:00Z --commit "$SHA" --with-notes --review-id 901 --findings "$(detailed "$(findings 0 1 0 n 0 1)" \
  '[{"review":900,"n":1,"outcome":"fixed"}]' "$(it 2 major tests confirmed open 'A new claim')")")"
run store bundle.json
run build
ok "the finding shows as fixed" '[ "$RC" = 0 ] && [ "$(fcells Review N Stage Outcome | grep "^900/1/")" = "900/1/\"PR Review\"/\"fixed\"" ]'
ok "the new finding the round raised is open" '[ "$(fcells Review N Stage Outcome | grep "^901/2/")" = "901/2/\"Review 1\"/\"open\"" ]'
ok "the earlier review's own record is the file it was" '[ "$(cat "$ROOT"/records/o/r/5/*pr-review*.json)" = "$before" ]'
bundle o/r 5 "$(made --follow-up 2 --at 2026-12-06T10:00:00Z --commit "$SHA" --with-notes --review-id 902 --findings "$(detailed "$(findings 0 0 0 n 0 2)" \
  '[{"review":900,"n":1,"outcome":"open"},{"review":901,"n":2,"outcome":"open"}]')")"
run store bundle.json
run build
ok "where several rounds speak to one finding, the latest wins" '[ "$(fcells Review N Outcome | grep "^900/1/")" = "900/1/\"open\"" ]'
bundle o/r 5 "$(made --follow-up 3 --at 2026-12-04T09:00:00Z --commit "$SHA" --with-notes --review-id 903 --findings "$(detailed "$(findings 0 0 0 n 1 0)" '[{"review":900,"n":1,"outcome":"no-change-needed"}]')")"
run store bundle.json
run build
ok "the latest by time, not by the order the records arrived in" '[ "$(fcells Review N Outcome | grep "^900/1/")" = "900/1/\"open\"" ]'
bundle o/r 5 "$(closed 2026-12-07T09:00:00Z true 'Done' 1 0 0 0 0 0)"
run store bundle.json
run build
ok "once the pull request has its Closed record, a finding still open is left, unresolved at close" \
  '[ "$(fcells Review N Outcome Reason | grep "^900/1/")" = "900/1/\"left\"/\"unresolved-at-close\"" ]'
ok "and a finding a round fixed stays fixed" '
  new_case; bundle o/r 5 "$(made --run "PR Review" --at 2026-12-04T14:00:00Z --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open)")")" \
    "$(made --follow-up 1 --at 2026-12-05T10:00:00Z --with-notes --review-id 901 --findings "$(detailed "$(findings 0 0 0 n 1 0)" "[{\"review\":900,\"n\":1,\"outcome\":\"fixed\"}]")")" \
    "$(closed 2026-12-07T09:00:00Z true Done 1 0 0 0 0 0)"
  run store bundle.json; run build; [ "$(fcells Outcome Reason)" = "\"fixed\"/\"\"" ]'

echo "A settlement reaches the finding of its own pull request and repository only:"
new_case
bundle o/r 5 "$(made --run 'PR Review' --at 2026-12-04T14:00:00Z --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open)")")" \
  "$(made --follow-up 1 --at 2026-12-05T10:00:00Z --with-notes --review-id 901 --findings "$(detailed "$(findings 0 0 0 n 1 0)" '[{"review":900,"n":1,"outcome":"fixed"}]')")"
run store bundle.json
bundle p/s 5 "$(made --run 'PR Review' --at 2026-12-04T14:00:00Z --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open)")")"
run store bundle.json
bundle o/r 6 "$(made --run 'PR Review' --at 2026-12-04T14:00:00Z --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open)")")"
run store bundle.json
run build
ok "the same review id and number in another repository, or another pull request, stays open" \
  '[ "$(REPO=p/s fcells Outcome)" = "\"open\"" ] && [ "$(PRN=6 fcells Outcome)" = "\"open\"" ] && [ "$(fcells Outcome | head -1)" = "\"fixed\"" ]'

echo "findings.csv shows each stage's own outcomes and guards its text:"
new_case
bundle o/r 5 "$(made --run Pre-review --at 2026-12-04T14:00:00Z --commit "$SHA" --findings "$(detailed "$(findings 0 0 0 0 0 0)" - \
    "$(it - major tests confirmed fixed)" "$(jq -c '.outcome = "left" | .reason = "deferred" | .verdict = "unverified"' <<<"$(it - minor tests confirmed)")" \
    "$(jq -c '.summary = "=HYPERLINK(\"x\") | \"quoted\""' <<<"$(it - minor tests confirmed no-change-needed)")")")" \
  "$(made --run 'PR Review' --at 2026-12-04T15:00:00Z --with-notes --review-id 5 --no-findings 2>/dev/null)" 2>/dev/null
run store bundle.json
run build
ok "a stage that settles its own findings shows them as recorded" \
  '[ "$RC" = 0 ] && [ "$(fcells Stage Verdict Outcome Reason | sort | paste -sd" ")" = "\"Pre-review\"/\"confirmed\"/\"fixed\"/\"\" \"Pre-review\"/\"confirmed\"/\"no-change-needed\"/\"\" \"Pre-review\"/\"unverified\"/\"left\"/\"deferred\"" ]'
ok "a summary a spreadsheet would read as a formula is opened with a quote mark, and quotes are doubled" \
  '[ "$(fcells Summary | grep HYPERLINK)" = "\"'"'"'=HYPERLINK(\"\"x\"\") | \"\"quoted\"\"\"" ]'
ok "a review record with no entries adds no rows to the pre-review's" '[ "$(fcells Stage | wc -l | tr -d " ")" = 3 ]'

echo "A record shipped truncated is still a run, and has no rows:"
new_case
bundle o/r 5 "$(made --run Verify --at 2026-12-04T14:00:00Z --findings "$(findings 0 1 0 n 1 0)" | jq -c '.truncated = true')"
run store bundle.json
run build
ok "its counts stay in findings-counts.csv and it has no finding rows" \
  '[ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/findings.csv" | tr -d " ")" = 1 ] && [ "$(jq -r .truncated "$ROOT/out/records.jsonl")" = true ]'

# listed <repo> <pr> <record-at> <closed-at> — a closed pull request with one finding, stored.
listed() {
  bundle "$1" "$2" \
    "$(made --run 'PR Review' --at "$3" --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open)")")" \
    "$(closed "$4" true 'Listed' 1 0 0 0 0 0)"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
}
# order <extract> — the pull requests of an extract's rows as repo#pr, in file order, a run of one
# pull request's rows given once.
order() {
  case $1 in
    *.jsonl) jq -r '"\(.repo)#\(.pr)"' "$ROOT/out/$1" ;;
    *) awk -F, 'NR > 1 { gsub(/"/, "", $1); print $1 "#" $2 }' "$ROOT/out/$1" ;;
  esac | uniq | paste -sd,
}
# every_order <expected> <extract…> — whether each of those extracts lists that order.
every_order() { local want=$1 e; shift; for e in "$@"; do [ "$(order "$e")" = "$want" ] || return 1; done; }
EXTRACTS="costs.csv findings-counts.csv findings.csv records.jsonl"

echo "Every extract lists its rows by repository, then pull request number:"
# SCENARIO: The summaries follow pull request number, not close time
new_case
listed o/r 10 2026-12-01T10:00:00Z 2026-12-03T09:00:00Z
listed o/r 11 2026-12-01T09:00:00Z 2026-12-02T09:00:00Z
listed o/r 12 2026-12-01T08:00:00Z 2026-12-04T09:00:00Z
run build
ok "the summaries list a lower number first, whenever it closed" \
  '[ "$RC" = 0 ] && every_order "o/r#10,o/r#11,o/r#12" costs.csv findings-counts.csv'
# SCENARIO: Pull request numbers compare as numbers
new_case
listed o/r 10 2026-12-01T09:00:00Z 2026-12-03T09:00:00Z
listed o/r 9 2026-12-01T10:00:00Z 2026-12-02T09:00:00Z
run build
ok "every extract lists 9 before 10" '[ "$RC" = 0 ] && every_order "o/r#9,o/r#10" $EXTRACTS'
# SCENARIO: Repositories group before pull requests
new_case
listed p/s 3 2026-12-01T08:00:00Z 2026-12-05T09:00:00Z
listed o/r 20 2026-12-01T09:00:00Z 2026-12-04T09:00:00Z
listed p/s 15 2026-12-01T10:00:00Z 2026-12-02T09:00:00Z
listed o/r 4 2026-12-01T11:00:00Z 2026-12-03T09:00:00Z
run build
ok "every extract lists one repository's rows before the other's, each by number" \
  '[ "$RC" = 0 ] && every_order "o/r#4,o/r#20,p/s#3,p/s#15" $EXTRACTS'
cp -r "$ROOT/out" "$ROOT/before"
run build
ok "building the same records again gives the same bytes" '[ "$RC" = 0 ] && diff -r "$ROOT/before" "$ROOT/out" >/dev/null'
# The ids run against the times, so only the time can put the older record first.
new_case
for spec in '11 00000001 later' '10 ffffffff earlier'; do
  read -r hour id summary <<<"$spec"
  bundle o/r 5 "$(made --run 'PR Review' --at "2026-12-01T$hour:00:00Z" --with-notes --review-id 900 \
    --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open "$summary")")" |
    jq -c --arg id "$id-0000-4000-8000-000000000000" '.id = $id')"
  bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" >/dev/null
done
run build
ok "within a pull request, the older record is listed first" \
  '[ "$RC" = 0 ] && [ "$(fcells Summary | paste -sd,)" = "\"earlier\",\"later\"" ] && [ "$(jq -r .at "$ROOT/out/records.jsonl" | paste -sd,)" = "2026-12-01T10:00:00Z,2026-12-01T11:00:00Z" ]'

echo "Records join a folder whose name differs only in case:"
# pr_dirs — the pull request directories that hold a record.
pr_dirs() { stored | cut -d/ -f2-4 | LC_ALL=C sort -u | paste -sd,; }
# store_one <repo> <pr> <record> — that record, bundled under that spelling and stored.
store_one() { bundle "$@"; run store bundle.json; }
# SCENARIO: Differently spelled bundles meet in one directory
new_case
store_one Own/Repo 7 "$(rec Build 2026-12-01T10:00:00Z 1 m high)"
store_one own/repo 7 "$(rec Verify 2026-12-01T11:00:00Z 2 m high)"
ok "two spellings of one pull request's repository are one directory, spelled as it was first" \
  '[ "$RC" = 0 ] && [ "$(pr_dirs)" = "Own/Repo/7" ]'
store_one OWN/REPO 7 "$(closed 2026-12-02T09:00:00Z true 'Spelled' 1 0 0 0 0 0)"
run build
ok "and its one row covers every run" \
  '[ "$RC" = 0 ] && [ "$(cells costs.csv Own/Repo 7 BuildCost VerifyCost TotalCost)" = "1.00/2.00/3.00" ] && [ "$(wc -l < "$ROOT/out/costs.csv")" = 2 ]'
store_one own/REPO 8 "$(rec Build 2026-12-03T10:00:00Z 1 m high)"
ok "another pull request of that repository joins the same folder" '[ "$RC" = 0 ] && [ "$(pr_dirs)" = "Own/Repo/7,Own/Repo/8" ]'
store_one own/repo-two 8 "$(rec Build 2026-12-03T10:00:00Z 1 m high)"
ok "a repository whose name is not the same keeps its own" '[ "$RC" = 0 ] && [ "$(pr_dirs)" = "Own/Repo/7,Own/Repo/8,own/repo-two/8" ]'

# A stats repository already split in two, each folder holding its own pull request.
new_case
store_one Own/Repo 5 "$(rec Build 2026-12-01T10:00:00Z 1 m high)"
mkdir -p "$ROOT/records/own/repo"
cp -r "$ROOT/records/Own/Repo/5" "$ROOT/records/own/repo/6"
store_one own/repo 9 "$(rec Build 2026-12-03T10:00:00Z 1 m high)"
store_one Own/Repo 10 "$(rec Build 2026-12-03T10:00:00Z 1 m high)"
ok "where two folders already match, the exact spelling wins over one differing in case" \
  '[ "$RC" = 0 ] && [ "$(pr_dirs)" = "Own/Repo/10,Own/Repo/5,own/repo/6,own/repo/9" ]'
store_one OWN/REPO 6 "$(rec Verify 2026-12-03T11:00:00Z 1 m high)"
store_one Own/Repo 6 "$(rec Refresh 2026-12-03T12:00:00Z 1 m high)"
ok "a pull request already kept is added to where it is, whichever folder spells the repository as sent" \
  '[ "$RC" = 0 ] && [ "$(pr_dirs)" = "Own/Repo/10,Own/Repo/5,own/repo/6,own/repo/9" ] && [ "$(stored | grep -c "^records/own/repo/6/")" = 3 ]'
new_case
store_one Own/Repo 6 "$(rec Build 2026-12-01T10:00:00Z 1 m high)"
mkdir -p "$ROOT/records/own/repo"
cp -r "$ROOT/records/Own/Repo/6" "$ROOT/records/own/repo/6"
store_one own/repo 6 "$(rec Verify 2026-12-03T11:00:00Z 1 m high)"
ok "where both matching folders hold the pull request, the exact spelling wins" \
  '[ "$RC" = 0 ] && [ "$(stored | grep -c "^records/own/repo/6/")" = 2 ] && [ "$(stored | grep -c "^records/Own/Repo/6/")" = 1 ]'
new_case
old=$(rec Build 2026-12-01T10:00:00Z 1 m high)
store_one Own/Repo 6 "$old"
mkdir -p "$ROOT/records/own/repo/6"
store_one own/repo 6 "$old"
ok "a record the other matching folder already holds is not stored a second time" \
  '[ "$RC" = 0 ] && [ "$(stored | wc -l)" = 1 ]'
new_case
store_one Own/Repo 7 "$(rec Build 2026-12-01T10:00:00Z 1 m high)"
bundle own/repo 8 "$(rec Build 2026-12-03T10:00:00Z 1 m high)"
find() { return 1; }; export -f find
run store bundle.json
unset -f find
ok "where records/ cannot be listed, nothing is stored and the run says so" \
  '[ "$RC" != 0 ] && grep -qF "records could not be listed; nothing was stored." <<<"$OUTPUT" && [ "$(pr_dirs)" = "Own/Repo/7" ] && [ ! -e "$ROOT/records/own" ]'

echo "A stored file is never a reason to stop the build:"
# left — the files the last build says it left out.
left() { grep -o 'records/.*' "$ROOT/out/build-errors.txt" 2>/dev/null | sort | paste -sd,; }
new_case
fixture
old=records/o/r/7/2026-12-03T08-00-00Z-build-0000dead.json
rec Build 2026-12-03T08:00:00Z 4 m high | jq -c '.model = null | .retired = "a key of an older shape"' > "$ROOT/$old"
printf 'not json\n' > "$ROOT/records/o/r/7/broken.json"
cp "$ROOT/records/o/r/7/broken.json" "$ROOT/asis"
run build
# SCENARIO: An old or unreadable stored file does not stop the build
ok "out/ is built from every record, one the shape check would refuse included, and the unreadable file is named" \
  '[ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/records.jsonl")" = 16 ] && [ "$(cells costs.csv o/r 7 BuildCost)" = "4.00" ] && [ "$(cells costs.csv o/r 5 TotalCost)" = "11.10" ] && grep -qF "records/o/r/7/broken.json" <<<"$OUTPUT"'
bundle o/r 7 "$(rec Verify 2026-12-03T09:00:00Z 1.25 m high)"
run store bundle.json
stored_rc=$RC
run build
# SCENARIO: A new record is kept beside an old or unreadable stored file
ok "a new record is stored beside them and out/ rebuilt with it" \
  '[ "$stored_rc" = 0 ] && [ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/records.jsonl")" = 17 ] && [ "$(cells costs.csv o/r 7 VerifyCost)" = "1.25" ]'
printf 'x\n' > "$ROOT/records/o/r/7/notes.txt"
run build
# SCENARIO: Left-out files are listed in out/
ok "the run is green and out/build-errors.txt gives how many were left out and each path" \
  '[ "$RC" = 0 ] && grep -qw 2 "$ROOT/out/build-errors.txt" && [ "$(left)" = "records/o/r/7/broken.json,records/o/r/7/notes.txt" ]'
ok "the build says how many were left out, naming each" \
  'grep -qF "leaving out 2 file(s)" <<<"$OUTPUT" && grep -qF "records/o/r/7/broken.json" <<<"$OUTPUT" && grep -qF "records/o/r/7/notes.txt" <<<"$OUTPUT"'
ok "a left-out file is left in place, unchanged" 'cmp -s "$ROOT/asis" "$ROOT/records/o/r/7/broken.json"'
rm "$ROOT/records/o/r/7/broken.json" "$ROOT/records/o/r/7/notes.txt"
run build
ok "a build that leaves nothing out writes no build-errors.txt" '[ "$RC" = 0 ] && [ ! -e "$ROOT/out/build-errors.txt" ]'

echo "A file the build cannot read is left out and named, and the rest build without it:"
new_case
fixture
run build
cp -r "$ROOT/out" "$ROOT/before"
one=$(cd "$ROOT" && ls records/o/r/7/*.json | head -1)
# left_out <label> <path> — builds, checks that path alone is left out, then removes it.
left_out() {
  local path=$2 listed
  listed=$(ls -a "$ROOT")
  run build
  ok "$1" '[ "$RC" = 0 ] && [ "$(left)" = "$path" ] && grep -qF "$path" <<<"$OUTPUT" && cmp -s "$ROOT/out/records.jsonl" "$ROOT/before/records.jsonl" && { [ -e "$ROOT/$path" ] || [ -L "$ROOT/$path" ]; } && [ "$(ls -a "$ROOT")" = "$listed" ] && ! grep -q "^.stats-build" <<<"$listed"'
  rm -r "$ROOT/$path"
}
bad=records/o/r/7/bad.json
: > "$ROOT/$bad"; left_out "an empty file" "$bad"
cat "$ROOT/$one" "$ROOT/$one" > "$ROOT/$bad"; left_out "a file holding two records" "$bad"
jq -s -c . "$ROOT/$one" > "$ROOT/$bad"; left_out "a file that is not an object" "$bad"
echo null > "$ROOT/$bad"; left_out "a file holding null" "$bad"
ln -s missing "$ROOT/$bad"; left_out "a file that cannot be opened" "$bad"
for change in '.cost = "free"' '.cost.modelUsage = 3' '.cost.modelUsage = {a: 3}' '.cost.usage = "none"' \
  '.close = "yes"' '.close = {lines: 3}' '.close = {lines: {code: 3}}' '.review = "Low"' \
  '.close = {lines: {tests: 3}}' '.close = {lines: {docs: 3}}' \
  '.items = "none"' '.items = [3]' '.settled = 3' '.settled = ["x"]'; do
  jq -c ".id = \"ffffffff-0000-4000-8000-000000000000\" | $change" "$ROOT/$one" > "$ROOT/$bad"
  left_out "a field of a type the build cannot use: $change" "$bad"
done
cp "$ROOT/$one" "$ROOT/records/o/r/stray.json"; left_out "a file outside a pull request's folder" records/o/r/stray.json
jq -c '.id = "ffffffff-0000-4000-8000-000000000000"' "$ROOT/$one" > "$ROOT/records/o/r/7/.hidden.json"; left_out "a hidden file" records/o/r/7/.hidden.json
cp "$ROOT/$one" "$ROOT/$bad.bak"; left_out "a file that is not .json" "$bad.bak"
mkdir "$ROOT/records/o/r/7/sub"; cp "$ROOT/$one" "$ROOT/records/o/r/7/sub/deep.json"; left_out "a file below a pull request's folder" records/o/r/7/sub/deep.json
for pr in x7 0 07; do
  mkdir "$ROOT/records/o/r/$pr"; cp "$ROOT/$one" "$ROOT/records/o/r/$pr/a.json"
  left_out "a file in a misnamed pull request folder: $pr" "records/o/r/$pr/a.json"; rmdir "$ROOT/records/o/r/$pr"
done
mkdir -p "$ROOT/records/o,x/r/7"; cp "$ROOT/$one" "$ROOT/records/o,x/r/7/a.json"; left_out "a file in a misnamed repository folder" records/o,x/r/7/a.json; rm -r "$ROOT/records/o,x"
mkdir "$ROOT/records/o/r/11"; left_out "an empty pull request folder" records/o/r/11

echo "A build that fails leaves out/ as it was:"
new_case
fixture
run build
cp -r "$ROOT/out" "$ROOT/before"
mkdir "$ROOT/bin"
# fails <label> <tool> <arguments-pattern> <status> — builds with <tool> exiting <status> on a call
# whose arguments match. The wrapper touches a .hit file when it fails a call, so a pattern
# that no longer matches any call fails the case.
fails() {
  local listed hit="$ROOT/bin/$2.hit"
  printf '#!/usr/bin/env bash\ncase "$*" in %s) : > %q; exit %s ;; esac\nexec %q "$@"\n' "$3" "$hit" "$4" "$(command -v "$2")" > "$ROOT/bin/$2"
  chmod +x "$ROOT/bin/$2"
  listed=$(ls -a "$ROOT")
  PATH="$ROOT/bin:$PATH" run build
  ok "$1" '[ -e "$hit" ] && [ "$RC" != 0 ] && diff -r "$ROOT/before" "$ROOT/out" >/dev/null && [ "$(ls -a "$ROOT")" = "$listed" ] && ! grep -q "^.stats-build" <<<"$listed"'
  rm "$ROOT/bin/$2" "$hit"
}
fails "a file listing that fails" find '*' 1
fails "a failure while the extracts are being written" jq '*rows.json' 1
fails "jq killed while reading a stored file" jq '*--argjson*' 137

echo "A missing or odd-typed value reads as blank:"
new_case
bundle o/r 5 \
  "$(rec Build 2026-12-01T10:00:00Z 1 m high)" \
  "$(made --run 'PR Review' --at 2026-12-01T11:00:00Z --with-notes --review-id 900 --findings "$(detailed "$(findings 0 1 0 n n 1)" - "$(it 1 major tests confirmed open)")")" \
  "$(closed 2026-12-02T09:00:00Z true 'Odd' 1 2 3 4 5 6)"
run store bundle.json
odd() { local f; f=$(cd "$ROOT" && ls records/o/r/5/*-"$1"-*.json); jq -c "$2" "$ROOT/$f" > "$ROOT/x" && mv "$ROOT/x" "$ROOT/$f"; }
odd build '.run = 7 | .items = [{}]'
odd pr-review '.model = 5 | .commit = [] | .effort = {} | .reviewId = "900" | .review = {risk: 3, humanReview: false} | .items[0] |= (.severity = 1 | .kind = [] | .file = {} | .line = "x" | .summary = 4 | .n = "1" | .verdict = 1 | .outcome = [] | .reason = {}) | .findings = "x" | .repo = "someone/else" | .pr = 99'
odd closed '.close.merged = "yes" | .close.closedAt = 5 | .close.lines.code.added = "x" | del(.close.lines.tests)'
run build
ok "the build succeeds and leaves nothing out" '[ "$RC" = 0 ] && [ ! -e "$ROOT/out/build-errors.txt" ]'
ok "the pull request's row is blank where the values are, and no cell says null" \
  '[ "$(cells costs.csv o/r 5 Merged Closed CodeLines TestLines DocsLines Risk HumanReview BuildCost)" = "/\"\"///11/\"\"/\"\"/" ] && ! grep -qw null "$ROOT"/out/*.csv'
ok "a finding's row is blank where the values are" \
  '[ "$(fcells Commit Model Effort Review N Severity Kind File Line Summary Verdict Outcome Reason | tail -1)" = "\"\"/\"\"/\"\"///\"\"/\"\"/\"\"//\"\"/\"\"/\"\"/\"\"" ]'
ok "a record's repository and pull request are those of its folder" \
  '[ "$(jq -r "\"\(.repo)#\(.pr)\"" "$ROOT/out/records.jsonl" | sort -u)" = "o/r#5" ]'
odd closed 'del(.close)'
run build
ok "a Closed record with nothing about the close still gives its row" \
  '[ "$RC" = 0 ] && [ "$(cells costs.csv o/r 5 Merged Closed CodeLines)" = "/\"\"/" ]'

echo "A record is counted once for its pull request:"
new_case
once=$(rec Build 2026-12-01T10:00:00Z 1 m high)
bundle o/r 5 "$once" "$(closed 2026-12-02T09:00:00Z true 'Once' 1 0 0 0 0 0)"
run store bundle.json
bundle o/r 5 "$(jq -c '.at = "2026-12-01T12:00:00Z"' <<<"$once")"
run store bundle.json
ok "store keeps no second file for an id the pull request already holds" '[ "$RC" = 0 ] && [ "$(stored | wc -l)" = 2 ]'
twice=$(rec Verify 2026-12-01T11:00:00Z 1 m high)
bundle o/r 5 "$twice" "$(jq -c '.at = "2026-12-01T13:00:00Z"' <<<"$twice")"
run store bundle.json
ok "nor for one a bundle carries twice" '[ "$RC" = 0 ] && [ "$(stored | wc -l)" = 3 ]'
bundle o/r 6 "$once"
run store bundle.json
ok "another pull request may hold the same id" '[ "$RC" = 0 ] && [ "$(stored | wc -l)" = 4 ]'
first=$(cd "$ROOT" && ls records/o/r/5/*-build-*.json)
jq -c '.cost.total_cost_usd = 9' "$ROOT/$first" > "$ROOT/records/o/r/5/zz-by-hand.json"
run build
ok "a copy made by hand is counted once, the file whose name sorts last kept and the other named" \
  '[ "$RC" = 0 ] && [ "$(cells costs.csv o/r 5 BuildCost)" = "9.00" ] && [ "$(left)" = "$first" ] && [ "$(wc -l < "$ROOT/out/records.jsonl")" = 4 ]'

new_case
bundle o/r 5 "$(rec Build 2026-12-01T10:00:00Z 1 m high)" "$(rec Verify 2026-12-01T11:00:00Z 2 m high)"
run store bundle.json
for f in $(stored); do jq -c 'del(.id)' "$ROOT/$f" > "$ROOT/x" && mv "$ROOT/x" "$ROOT/$f"; done
run build
ok "records with no id are each counted" \
  '[ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/records.jsonl")" = 2 ] && [ ! -e "$ROOT/out/build-errors.txt" ]'

echo "A repository name with a dot and an underscore is built from:"
new_case
bundle o/site.github_io 5 "$(rec Build 2026-12-01T10:00:00Z 1 m high)" "$(closed 2026-12-02T09:00:00Z true 'Dotted' 1 0 0 0 0 0)"
run store bundle.json
run build
ok "its records are built from, none left out" \
  '[ "$RC" = 0 ] && [ "$(cells costs.csv o/site.github_io 5 BuildCost)" = "1.00" ] && [ ! -e "$ROOT/out/build-errors.txt" ]'

echo "Wrong invocation is refused:"
new_case
run
ok "no command" '[ "$RC" != 0 ] && grep -q "^stats: " <<<"$OUTPUT"'
run deploy
ok "an unknown command" '[ "$RC" != 0 ] && grep -q "^stats: " <<<"$OUTPUT"'
run store
ok "store with no bundle" '[ "$RC" != 0 ] && grep -q "^stats: " <<<"$OUTPUT"'

echo "An incoming record naming no model or effort is not stored:"
for key in model effort; do
  new_case
  bundle o/r 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high | jq -c ".$key = null")"
  run store bundle.json
  ok "a bundle whose record's $key is null is refused, storing nothing" '[ "$RC" != 0 ] && [ ! -e "$ROOT/records" ]'
done

# built_from <jq filter> — a case holding one pull request's records, each run record changed by
# the filter, stored and built.
built_from() {
  local filter=$1 r records=()
  new_case
  for r in "${old[@]}"; do records+=("$(jq -c "if .run == \"Closed\" then . else $filter end" <<<"$r")"); done
  bundle o/r 5 "${records[@]}"
  run store bundle.json
  [ "$RC" != 0 ] || run build
}
rm -f "$SB/id"
old=(
  "$(rec Build 2026-12-01T10:00:00Z 1.00 claude-opus-5-5 max)"
  "$(rec Verify 2026-12-01T11:00:00Z 2.50 claude-opus-5-5 max '' "$(findings 1 2 3 n 4 5)")"
  "$(rec 'PR Review' 2026-12-01T14:00:00Z 5.00 claude-opus-5-5 high '{"risk":"Medium"}' "$(findings 0 1 0 0 n 1)" \
     | jq -c '. + {reviewId: 7, items: [{n: 1, severity: "major", kind: "tests", file: "a.sh", line: 2, summary: "s", verdict: "confirmed", outcome: "open"}]}')"
  "$(closed 2026-12-02T10:00:00Z true t 1 2 3 4 5 6)"
)

# SCENARIO: Existing records are untouched
echo "Records made before the chain run and version fields are built from as they are:"
built_from .
ok "they are stored and built from, none left out" '[ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/records.jsonl")" = 4 ] && [ ! -e "$ROOT/out/build-errors.txt" ]'
ok "records.jsonl holds each as it was stored, with nothing added but its repository and pull request" \
  '[ "$(jq -S -c "del(.repo, .pr)" "$ROOT/out/records.jsonl")" = "$(printf "%s\n" "${old[@]}" | jq -S -c .)" ]'
before=$ROOT

echo "The new fields change no column or value of the CSV files, and records.jsonl includes them:"
built_from '. + {chainRunId: "11111111-2222-4333-8444-555555555555", gafferVersion: "0.1.8", claudeCodeVersion: "2.1.302"}'
ok "records carrying them are stored and built from" '[ "$RC" = 0 ] && [ "$(wc -l < "$ROOT/out/records.jsonl")" = 4 ]'
for csv in costs findings-counts findings; do
  ok "$csv.csv is the same as without them" 'cmp -s "$before/out/$csv.csv" "$ROOT/out/$csv.csv"'
done
ok "records.jsonl includes them on every run record" \
  '[ "$(jq -s -c "[.[] | select(.run != \"Closed\") | [.chainRunId, .gafferVersion, .claudeCodeVersion]] | unique" "$ROOT/out/records.jsonl")" = "[[\"11111111-2222-4333-8444-555555555555\",\"0.1.8\",\"2.1.302\"]]" ]'

echo "A stats repository's sources.txt decides whose records are stored:"
sources() { new_case; printf '%s\n' "$@" > "$ROOT/sources.txt"; }
deliver() { bundle "$1" 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high)"; run store bundle.json; }
took() { [ "$RC" = 0 ] && [ -n "$(find "$ROOT/records/$1/5" -name '*.json' 2>/dev/null)" ]; }
# turned_away <repo> — the last delivery failed, naming it as not listed, and stored nothing of it.
turned_away() { [ "$RC" != 0 ] && grep -qF -- "$1" <<<"$OUTPUT" && grep -qF "not on the list" <<<"$OUTPUT" && [ ! -e "$ROOT/records/$1" ]; }
# unusable <text> — the last delivery failed over the list, saying <text> of it, and stored nothing.
unusable() { [ "$RC" != 0 ] && grep -qF "sources.txt" <<<"$OUTPUT" && grep -qF -- "$1" <<<"$OUTPUT" && [ ! -e "$ROOT/records" ]; }

# SCENARIO: No list
new_case
deliver Octo/eval-app-694
ok "with no list, any repository's records are stored" 'took Octo/eval-app-694'

# SCENARIO: A listed repository's records are kept
sources Octo/App
deliver Octo/App
ok "a listed repository's records are stored" 'took Octo/App'
run build
ok "and the output is built from them" '[ "$RC" = 0 ] && [ "$(jq -r .repo "$ROOT/out/records.jsonl")" = Octo/App ]'

# SCENARIO: An unlisted repository's records are refused
cp -r "$ROOT/records" "$ROOT/records.before"; cp -r "$ROOT/out" "$ROOT/out.before"
deliver Octo/eval-app-694
ok "an unlisted repository is refused, named as not on the list" 'turned_away Octo/eval-app-694'
ok "nothing is stored and the output is unchanged" \
  'diff -r "$ROOT/records" "$ROOT/records.before" >/dev/null && diff -r "$ROOT/out" "$ROOT/out.before" >/dev/null'

# SCENARIO: A pattern lets in a family of repositories
sources 'Octo/eval-*'
deliver Octo/eval-app-694
ok "a repository the pattern matches is stored" 'took Octo/eval-app-694'
deliver Octo/App
ok "one it does not match is refused" 'turned_away Octo/App'

sources '*/*'
deliver Octo/App
ok "*/* matches every repository" 'took Octo/App'
sources 'Oct*/Ap*'
deliver Octo/App
ok "a * stands for characters within the owner and within the name" 'took Octo/App'
deliver Other/App
ok "and the rest of each part still has to match" 'turned_away Other/App'
sources Octo/App.Web
deliver Octo/AppxWeb
ok "a dot in an entry is only a dot" 'turned_away Octo/AppxWeb'

for entry in octo/App Octo/app 'Octo/ap*' 'oct*/App'; do
  sources "$entry"
  deliver Octo/App
  ok "capitals count: $entry does not match Octo/App" 'turned_away Octo/App'
done
sources o/R
mkdir -p "$ROOT/records/o/R"
deliver o/r
ok "an existing folder spelled as the entry does not let a differently spelled name in" \
  '[ "$RC" != 0 ] && grep -qF "not on the list" <<<"$OUTPUT" && [ -z "$(find "$ROOT/records" -type f)" ]'

sources '' o/a '   ' o/r ''
deliver o/r
ok "blank lines are ignored" 'took o/r'
sources o/r o/other
deliver o/r
ok "an entry still counts when one after it does not match" 'took o/r'
for name in Acme-2/my_app-3.x o/.github; do
  sources "$name"
  deliver "$name"
  ok "every character a name may use is accepted: $name" 'took "$name"'
done
sources o/other
bundle o/r 5 "$(rec Verify 2026-12-07T10:00:00Z 1 m high)"
OUTPUT="$(cd "$SB" && bash "$SCRIPT" store "$ROOT/bundle.json" "$ROOT" 2>&1)"; RC=$?
ok "the list is read from the root given, wherever store runs from" 'turned_away o/r'
new_case
printf 'o/a\no/r' > "$ROOT/sources.txt"
deliver o/r
ok "a last line with no newline counts" 'took o/r'
new_case
printf 'o/a\r\n\r\no/r\r\n' > "$ROOT/sources.txt"
deliver o/r
ok "a list with Windows line endings reads the same" 'took o/r'
new_case
printf '\357\273\277o/r\r\n' > "$ROOT/sources.txt"
deliver o/r
ok "a list saved with a byte-order mark reads the same" 'took o/r'

# SCENARIO: A list that cannot be used
new_case
: > "$ROOT/sources.txt"
deliver o/r
ok "an empty list refuses, saying it is empty" 'unusable empty'
sources '' '  '
deliver o/r
ok "a list of blank lines alone is empty" 'unusable empty'
new_case
mkdir "$ROOT/sources.txt"
deliver o/r
ok "a list that is not a file refuses, saying it cannot be read" 'unusable "cannot be read"'
new_case
ln -s nowhere "$ROOT/sources.txt"
deliver o/r
ok "a list linked to nothing cannot be read either" 'unusable "cannot be read"'
for entry in '*' '?' 'o/r?' 'o /r' 'o/r ' ' o/r' 'o/r/x' o /r o/ o//r '# a comment' 'o/[r]' o_o/r o/.. ; do
  sources o/r "$entry"
  deliver o/r
  ok "an entry that is not valid refuses even a listed repository: '$entry'" 'unusable "$entry"'
done

sources o/other
deliver o/r
ok "refused before the list is corrected" 'turned_away o/r'
echo o/r >> "$ROOT/sources.txt"
run store bundle.json
ok "the same delivery run again once it is corrected stores its records" 'took o/r'

new_case
deliver o/r
echo o/other > "$ROOT/sources.txt"
run build
ok "records already stored from an unlisted repository stay, and are still built from" \
  'took o/r && [ "$(jq -r .repo "$ROOT/out/records.jsonl")" = o/r ]'
for list in '' 'not an entry'; do
  printf '%s\n' "$list" > "$ROOT/sources.txt"
  run build
  ok "a rebuild works whatever the list holds: '$list'" '[ "$RC" = 0 ] && [ "$(jq -r .repo "$ROOT/out/records.jsonl")" = o/r ]'
done

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
