#!/usr/bin/env bash
#
# report.tests.sh — the test matrix for report.sh: what the report says of recorded results and
# saved matches. It calls no model: the claude on PATH here fails the run that reaches it.
#
#   Usage:  bash evals/report.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="$HERE/report.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
mkdir -p "$SB/bin"
printf '#!/usr/bin/env bash\necho called >> "%s/model-called"\nexit 1\n' "$SB" > "$SB/bin/claude"
chmod +x "$SB/bin/claude"
export PATH="$SB/bin:$PATH"

PASS=0; FAIL=0
ok() { if eval "$2"; then echo "  ok   $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi; }

fresh() {
  DATA="$SB/data-$1"; export EVAL_DATA="$DATA"
  mkdir -p "$DATA/cases/one" "$DATA/results/one" "$DATA/matches"
  jq -n '{repo: "acme/widget", pr: 1, commit: "c0ffee0000000000000000000000000000000000", base: "b000000000000000000000000000000000000000", title: "t", body: "", author: "a", baseRefName: "main", headRefName: "f", planted: []}' > "$DATA/cases/one/case.json"
  echo '{"matches": {}, "marks": {}, "withheld": [], "next": 1}' > "$DATA/matches/one.json"
  SEQ=0
}
# result <review> <model> <findings: "problem:severity:verdict ..."> [<jq edit>] — record one run,
# and match its findings to the problems named.
result() {
  local review=$1 model=$2 spec=$3 edit=${4:-.} id findings
  SEQ=$((SEQ+1)); id=$(printf '%08d-0000-4000-8000-000000000000' "$SEQ")
  findings=$(jq -cn --arg s "$spec" '[$s | split(" ")[] | select(. != "") | split(":")
    | {problem: .[0], severity: .[1], verdict: .[2], kind: "correctness", file: "app.sh", line: 1}
    | .summary = "summary of \(.problem)"]')
  jq -n --arg id "$id" --arg r "$review" --arg m "$model" --argjson f "$findings" --argjson seq "$SEQ" '{schema: 1, id: $id, case: "one",
    repo: "acme/widget", pr: 1, commit: "c0ffee0000000000000000000000000000000000", base: "b000000000000000000000000000000000000000", patch: null, gaffer: {version: "1.0.0", commit: "aaaaaaa111"},
    setting: {review: $r, model: $m, effort: "high"}, at: "2026-01-01T00:00:\($seq + 10)Z", costUsd: 2, durationMs: 60000,
    models: [$m], strayModels: [], findings: ($f | map(del(.problem)))}' | jq "$edit" > "$DATA/results/one/$SEQ.json"
  jq --arg id "$id" --argjson f "$findings" '.matches += ([$f | to_entries[] | {key: "\($id)#\(.key)", value: {problem: .value.problem, by: "m"}}] | from_entries)' \
    "$DATA/matches/one.json" > "$SB/m.json" && cp "$SB/m.json" "$DATA/matches/one.json"
}
report() { OUT=$(bash "$REPORT" "$@" 2>&1); RC=$?; DOC=$(cat "$DATA/REPORT.md" 2>/dev/null); }
# section <heading> — the report's lines under that level-three heading.
section() { awk -v h="### $1" '$0 == h { on = 1; next } /^##/ { on = 0 } on' <<<"$DOC"; }
# cell <heading> <problem> <column text> — the cell in that section's table, in the column whose
# heading holds the text, on the problem's row.
cell() {
  section "$1" | awk -F' *[|] *' -v p="$2" -v c="$3" '
    !col { for (i = 2; i < NF; i++) if (index($i, c)) { col = i; next } }
    col && index($2, p ":") == 1 { print $col; exit }'
}
FOUND="How often each setting found each problem"
PRE="pre-review claude-sonnet-5-5 high"; POST="pr-review claude-sonnet-5-5 high"; NEW="pre-review claude-opus-5-6 high"

# SCENARIO: A later run finds something new
echo "A later run finds something new:"
fresh later
result pre-review claude-sonnet-5-5 "p1:major:confirmed"
result pr-review claude-sonnet-5-5 "p1:major:confirmed"
report
ok "the report is built" '[ $RC = 0 ] && [ -n "$DOC" ]'
BEFORE=$(cat "$DATA/results/one/1.json" "$DATA/results/one/2.json")
result pre-review claude-opus-5-6 "p1:major:confirmed p2:major:confirmed p3:minor:confirmed"
report
ok "the new problem joins the baseline" '[ "$(cell "$FOUND" p2 "$NEW")" = 1/1 ]'
ok "the earlier runs are shown as not having found it" '[ "$(cell "$FOUND" p2 "$PRE")" = 0/1 ] && [ "$(cell "$FOUND" p2 "$POST")" = 0/1 ]'
ok "or, where it is a kind the posted review skips, as not having looked for it" '[ "$(cell "$FOUND" p3 "$POST")" = "not looked for" ] && [ "$(cell "$FOUND" p3 "$PRE")" = 0/1 ]'
ok "without changing them" '[ "$(cat "$DATA/results/one/1.json" "$DATA/results/one/2.json")" = "$BEFORE" ]'

echo "What counts as found:"
fresh found
result pre-review claude-sonnet-5-5 "p1:major:confirmed p2:major:rejected"
result pre-review claude-sonnet-5-5 "p1:major:unverified p2:major:unverified"
result pre-review claude-sonnet-5-5 ""
result pr-review claude-sonnet-5-5 "p2:minor:unverified p3:minor:unverified p3:mechanical:unverified"
report
ok "only a confirmed finding, out of the runs made" '[ "$(cell "$FOUND" p1 "$PRE")" = "1/3, raised, not confirmed in 1" ]'
ok "one rejected or left unverified is raised, not confirmed" '[ "$(cell "$FOUND" p2 "$PRE")" = "0/3, raised, not confirmed in 2" ]'
ok "a problem rated major anywhere is looked for by the posted review" '[ "$(cell "$FOUND" p2 "$POST")" = "0/1, raised, not confirmed in 1" ]'
ok "one only ever rated minor or mechanical is not" '[ "$(cell "$FOUND" p3 "$POST")" = "not looked for" ]'
ok "each problem's evidence: how many runs confirmed, rejected or left it unverified" '[ "$(cell Evidence p1 Confirmed)" = 1 ] && [ "$(cell Evidence p2 Rejected)" = 1 ] && [ "$(cell Evidence p2 Unverified)" = 2 ]'
ok "how many runs and which models reported it" '[ "$(cell Evidence p1 "Runs reporting")" = 2 ] && [ "$(cell Evidence p1 "Reported by")" = claude-sonnet-5-5 ]'
ok "and the findings that are it, for a correction to name" '[ "$(cell Evidence p1 Findings)" = "00000001#0 00000002#0" ]'
ok "with no mark until the maintainer gives one" '[ "$(cell Evidence p1 Mark)" = - ]'
jq '.marks.p1 = "real"' "$DATA/matches/one.json" > "$SB/m.json" && cp "$SB/m.json" "$DATA/matches/one.json"
report
ok "and the mark once given" '[ "$(cell Evidence p1 Mark)" = real ]'

echo "Planted bugs:"
fresh planted
jq '.planted = [{id: "leak", description: "the token leaks"}, {id: "loop", description: "never ends"}]' "$DATA/cases/one/case.json" > "$SB/c.json" && cp "$SB/c.json" "$DATA/cases/one/case.json"
result pre-review claude-sonnet-5-5 "x:major:confirmed"
jq '.matches = (.matches | with_entries(.value.problem = "planted:leak"))' "$DATA/matches/one.json" > "$SB/m.json" && cp "$SB/m.json" "$DATA/matches/one.json"
report
ok "one no run found is shown, and named as such" '[ "$(cell "$FOUND" planted:loop "$PRE")" = 0/1 ] && section "Planted bugs no run found" | grep -q "never ends"'
ok "one a run found is not among them" '[ "$(cell "$FOUND" planted:leak "$PRE")" = 1/1 ] && ! section "Planted bugs no run found" | grep -q "the token leaks"'
ok "each problem says whether it was planted" '[ "$(cell Evidence planted:loop Planted)" = yes ] && [ "$(cell Evidence planted:loop "Runs reporting")" = 0 ]'
jq '.planted = [{id: "late", description: "described after the run"}]' "$DATA/cases/one/case.json" > "$SB/c.json" && cp "$SB/c.json" "$DATA/cases/one/case.json"
report
ok "a bug described after the runs is still out of them all" '[ "$(cell "$FOUND" planted:late "$PRE")" = 0/1 ]'
ok "and what was matched to a bug no longer listed stays in the report" '[ "$(cell "$FOUND" planted:leak "$PRE")" = 1/1 ] && [ "$(cell Evidence planted:leak Planted)" = no ]'

echo "Cost, and a run on another model:"
fresh cost
result pre-review claude-sonnet-5-5 "p1:major:confirmed" '.costUsd = 1'
result pre-review claude-sonnet-5-5 "" '.costUsd = 4'
result pre-review claude-sonnet-5-5 "p1:major:confirmed" '.costUsd = 40 | .strayModels = ["claude-opus-5-6"]'
report
ok "the average cost of the setting's runs" 'grep -E "^\|.*$PRE.*\| \\\$2\.50 \|" <<<"$DOC" >/dev/null'
ok "a run on a model neither called for is left out of the setting's rates" '[ "$(cell "$FOUND" p1 "$PRE")" = 1/2 ]'
ok "and is named as left out" 'section "Runs left out of the rates" | grep -q "00000003.*claude-opus-5-6"'

echo "Versions of gaffer:"
fresh versions
result pre-review claude-sonnet-5-5 "p1:major:confirmed"
result pre-review claude-sonnet-5-5 "" '.gaffer = {version: "1.1.0", commit: "bbbbbbb222"}'
result pre-review claude-sonnet-5-5 "p1:major:confirmed" '.gaffer = {version: "1.1.0", commit: "ccccccc333"}'
report
ok "are shown side by side with their commits, never pooled" '[ "$(cell "$FOUND" p1 "1.0.0 (aaaaaaa)")" = 1/1 ] && [ "$(cell "$FOUND" p1 "1.1.0 (bbbbbbb)")" = 0/1 ] && [ "$(cell "$FOUND" p1 "1.1.0 (ccccccc)")" = 1/1 ]'

echo "Keeping both reviews, or one:"
fresh pair
result pre-review claude-sonnet-5-5 "p1:major:confirmed p2:minor:confirmed"
result pre-review claude-sonnet-5-5 ""
result pr-review claude-sonnet-5-5 "p1:major:confirmed"
result pr-review claude-sonnet-5-5 ""
report
BOTH="Keeping both reviews, or one"
ok "how often at least one of the two would find each problem" '[ "$(cell "$BOTH" p1 "At least one")" = 75% ] && [ "$(cell "$BOTH" p2 "At least one")" = 50% ]'
ok "beside what each would find alone" '[ "$(cell "$BOTH" p1 "A alone")" = 50% ] && [ "$(cell "$BOTH" p2 "B alone")" = "not looked for" ]'
result pre-review claude-opus-5-6 "p1:major:confirmed"
report
SAVED=$DOC
report --pair "pre-review:claude-sonnet-5-5:high" "pre-review:claude-opus-5-6:high"
ok "any two settings can be chosen, printed without touching the saved report" '[ $RC = 0 ] && [ "$(cat "$DATA/REPORT.md")" = "$SAVED" ] && DOC=$OUT && [ "$(cell "$BOTH" p1 "At least one")" = 100% ]'
report --pair "pre-review:claude-sonnet-5-5:high" "pr-review:claude-haiku-5-5:high"
ok "a setting with no result is refused" '[ $RC != 0 ]'

echo "Building it:"
fresh safe
result pre-review claude-sonnet-5-5 "p1:major:confirmed" '.findings[0].summary = "see [the doc](gone.md) | <img src=x>"'
report
ok "no finding can add a link, a column or markup" '! grep -qF "](gone.md)" <<<"$DOC" && ! grep -qF "<img" <<<"$DOC" && [ "$(cell "$FOUND" p1 "$PRE")" = 1/1 ]'
ONCE=$DOC
report
ok "rebuilding it changes nothing" '[ $RC = 0 ] && [ "$DOC" = "$ONCE" ]'
jq '.matches = {}' "$DATA/matches/one.json" > "$SB/m.json" && cp "$SB/m.json" "$DATA/matches/one.json"
report
ok "a finding not yet matched stops the build rather than being left out" '[ $RC != 0 ] && grep -q "match" <<<"$OUT" && [ "$DOC" = "$ONCE" ]'
fresh empty
rm "$DATA/matches/one.json"
report
ok "with no results yet it says so" '[ $RC = 0 ] && grep -q "No results recorded yet" <<<"$DOC"'
ok "no model was ever called" '[ ! -e "$SB/model-called" ]'

echo "What is never pooled or paired:"
fresh efforts
result pre-review claude-sonnet-5-5 "p1:major:confirmed"
result pre-review claude-sonnet-5-5 "" '.setting.effort = "low"'
report
ok "two efforts of one model are two settings" '[ "$(cell "$FOUND" p1 "$PRE")" = 1/1 ] && [ "$(cell "$FOUND" p1 "pre-review claude-sonnet-5-5 low")" = 0/1 ]'
fresh two-versions
result pre-review claude-sonnet-5-5 "p1:major:confirmed"
result pr-review claude-sonnet-5-5 "p1:major:confirmed" '.gaffer = {version: "1.1.0", commit: "bbbbbbb222"}'
report
ok "settings on different versions of gaffer are not paired" 'section "Keeping both reviews, or one" | grep -q "Nothing to compare"'

echo "The cost of each setting:"
fresh top-cost
result pre-review claude-sonnet-5-5 "p1:major:confirmed"
result pre-review claude-sonnet-5-5 "" '.costUsd = 9 | .strayModels = ["claude-opus-5-6"]'
report
top() { awk '$0 == "## Cost per run" { on = 1; next } /^## / { on = 0 } on' <<<"$DOC"; }
ok "is its counted runs' average, over every test pull request" 'top | grep -qF "| $PRE | 1 | one | \$2.00 | 1.0 min |"'

echo "Two test pull requests:"
fresh two-cases
result pre-review claude-sonnet-5-5 "p1:major:confirmed" '.costUsd = 1'
result pre-review claude-sonnet-5-5 "" '.costUsd = 2'
mkdir -p "$DATA/cases/two" "$DATA/results/two"
cp "$DATA/cases/one/case.json" "$DATA/cases/two/case.json"
jq '.case = "two" | .id = "00000009-0000-4000-8000-000000000000" | .costUsd = 9 | .findings = []' "$DATA/results/one/2.json" > "$DATA/results/two/9.json"
report
ok "each has a section of its own" '[ $RC = 0 ] && grep -q "^## one:" <<<"$DOC" && grep -q "^## two:" <<<"$DOC"'
ok "and a setting's cost is the average of its runs on both" 'top | grep -qF "| $PRE | 3 | one, two | \$4.00 | 1.0 min |"'

echo "A withheld problem:"
fresh withheld
result pre-review claude-sonnet-5-5 "p1:major:confirmed"
jq '.withheld = ["p1"]' "$DATA/matches/one.json" > "$SB/m.json" && cp "$SB/m.json" "$DATA/matches/one.json"
report
ok "shows no details, even ones a result still holds, and still counts" '[ $RC = 0 ] && grep -q "details withheld" <<<"$DOC" && ! grep -qE "summary of p1|app\.sh" <<<"$DOC" && [ "$(cell "$FOUND" p1 "$PRE")" = 1/1 ]'

echo "A setting with no counted run:"
fresh uncounted
result pre-review claude-sonnet-5-5 "p1:major:confirmed" '.strayModels = ["claude-opus-5-6"]'
result pr-review claude-sonnet-5-5 "p1:major:confirmed"
report
ok "is said to have none, not scored" '[ $RC = 0 ] && [ "$(cell "$FOUND" p1 "$PRE")" = "no counted runs" ] && section "Keeping both reviews, or one" | grep -q "no counted runs"'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
