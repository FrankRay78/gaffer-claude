#!/usr/bin/env bash
#
# results.tests.sh — the test matrix for results.sh: matching findings to problems, and the
# maintainer's corrections, marks and withholding. claude is a stub that answers a match from a
# file, so no model is called.
#
#   Usage:  bash evals/results.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS="$HERE/results.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

PASS=0; FAIL=0
ok() { if eval "$2"; then echo "  ok   $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi; }

# The stub claude keeps each prompt and answers its n-th call with the reply in answer-<n>.
mkdir -p "$SB/bin"
cat > "$SB/bin/claude" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/args"
echo x >> "$STUB_DIR/calls"
n=$(grep -c '' "$STUB_DIR/calls")
cat > "$STUB_DIR/prompt-$n"
[ ! -f "$STUB_DIR/during-$n" ] || bash "$STUB_DIR/during-$n"
[ -f "$STUB_DIR/answer-$n" ] || exit 1
jq -cn --rawfile a "$STUB_DIR/answer-$n" '{type: "result", subtype: "success", is_error: false, result: $a}'
STUB
chmod +x "$SB/bin/claude"
export PATH="$SB/bin:$PATH"

# fresh <name> — a data folder with one test pull request and two results: aaaaaaaa, with one
# finding, then bbbbbbbb, with two.
fresh() {
  DATA="$SB/data-$1"; STUB_DIR="$SB/stub-$1"
  export STUB_DIR EVAL_DATA="$DATA"
  mkdir -p "$STUB_DIR" "$DATA/cases/one" "$DATA/results/one"
  jq -n '{repo: "acme/widget", pr: 1, commit: "c0ffee0000000000000000000000000000000000", base: "b000000000000000000000000000000000000000", title: "t", body: "", author: "a", baseRefName: "main", headRefName: "f", planted: [{id: "leak", description: "the planted leak"}]}' > "$DATA/cases/one/case.json"
  result aaaaaaaa 2026-01-01T00:00:00Z '[{"severity": "major", "kind": "security", "file": "a.sh", "line": 3, "summary": "token is printed", "verdict": "confirmed"}]'
  result bbbbbbbb 2026-01-02T00:00:00Z '[{"severity": "major", "kind": "security", "file": "a.sh", "line": 3, "summary": "secret reaches the log", "verdict": "confirmed"},
    {"severity": "minor", "kind": "tests", "file": null, "line": null, "summary": "no test", "verdict": "unverified"}]'
}
result() {
  jq -n --arg id "$1-0000-4000-8000-000000000000" --arg at "$2" --slurpfile f <(printf '%s' "$3") '{schema: 1, id: $id, case: "one", repo: "acme/widget", pr: 1,
    commit: "c0ffee0000000000000000000000000000000000", base: "b000000000000000000000000000000000000000", patch: null, gaffer: {version: "1.0.0", commit: "abc1234def"},
    setting: {review: "pre-review", model: "claude-sonnet-5-5", effort: "high"}, at: $at, costUsd: 1, durationMs: 1000,
    models: ["claude-sonnet-5-5"], strayModels: [], findings: $f[0]}' > "$DATA/results/one/$1.json"
}
answer() { printf '%s' "$2" > "$STUB_DIR/answer-$1"; }
res() { OUT=$(bash "$RESULTS" "$@" 2>&1); RC=$?; }
calls() { if [ -f "$STUB_DIR/calls" ]; then grep -c '' "$STUB_DIR/calls"; else echo 0; fi; }
problem() { jq -r --arg k "$1" '.matches[$k].problem // "none"' "$DATA/matches/one.json" 2>/dev/null; }
A=aaaaaaaa-0000-4000-8000-000000000000; B=bbbbbbbb-0000-4000-8000-000000000000
SAME='{"matches": [{"finding": "'$B'#0", "problem": "p1"}, {"finding": "'$B'#1", "problem": "new-1"}]}'

echo "Matching:"
fresh match
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
answer 2 "$SAME"
res match
ok "the same problem in different words is one problem" '[ $RC = 0 ] && [ "$(problem "$A#0")" = p1 ] && [ "$(problem "$B#0")" = p1 ]'
ok "another problem is another" '[ "$(problem "$B#1")" = p2 ]'
ok "the model is shown the known problems, planted ones among them, and the new findings" 'grep -q "the planted leak" "$STUB_DIR/prompt-1" && grep -q "token is printed" "$STUB_DIR/prompt-2" && grep -q "secret reaches the log" "$STUB_DIR/prompt-2"'
ok "with no tools" 'grep -qF -- "--tools||" "$STUB_DIR/args"'
res match
ok "a finding already matched is never asked about again" '[ $RC = 0 ] && [ "$(calls)" = 2 ]'

fresh planted
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "planted:leak"}]}'
answer 2 '{"matches": [{"finding": "'$B'#0", "problem": "planted:leak"}, {"finding": "'$B'#1", "problem": "new-1"}]}'
res match
ok "a finding of a planted bug is matched to it" '[ "$(problem "$A#0")" = planted:leak ] && [ "$(problem "$B#1")" = p1 ]'

fresh bad
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
answer 2 '{"matches": [{"finding": "'$B'#0", "problem": "p9"}, {"finding": "'$B'#1", "problem": "new-1"}]}'
res match
ok "an answer naming a problem there is not matches nothing, and says so" '[ $RC != 0 ] && [ "$(problem "$B#0")" = none ] && [ "$(problem "$B#1")" = none ] && [ "$(problem "$A#0")" = p1 ]'
answer 3 "$SAME"
res match
ok "and the next match asks again, for those alone" '[ $RC = 0 ] && [ "$(problem "$B#0")" = p1 ] && [ "$(calls)" = 3 ]'

fresh large
result aaaaaaaa 2026-01-01T00:00:00Z "$(jq -cn '[range(900) | {severity: "major", kind: "other", file: "a.sh", line: ., summary: ("finding \(.) " + "x" * 180), verdict: "confirmed"}]')"
rm "$DATA/results/one/bbbbbbbb.json"
mkdir -p "$DATA/matches"
jq -n --arg a "$A" '{matches: ([range(900) | {key: "\($a)#\(.)", value: {problem: "p\(. + 1)", by: "m"}}] | from_entries), marks: {}, withheld: [], next: 901}' > "$DATA/matches/one.json"
result cccccccc 2026-01-03T00:00:00Z '[{"severity": "major", "kind": "other", "file": "a.sh", "line": 1, "summary": "again", "verdict": "confirmed"}]'
answer 1 '{"matches": [{"finding": "cccccccc-0000-4000-8000-000000000000#0", "problem": "p1"}]}'
res match
ok "a history far longer than one command line holds is still matched" '[ $RC = 0 ] && [ "$(problem "cccccccc-0000-4000-8000-000000000000#0")" = p1 ]'

echo "Correcting and marking:"
fresh fix
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
answer 2 "$SAME"
res match
res move one "bbbbbbbb#0" new
ok "a wrong match is moved to a problem of its own" '[ $RC = 0 ] && [ "$(problem "$B#0")" = p3 ]'
res move one "bbbbbbbb#1" p1
ok "or to another problem" '[ "$(problem "$B#1")" = p1 ]'
res move one "bbbbbbbb#0" p9
ok "not to one there is not" '[ $RC != 0 ] && [ "$(problem "$B#0")" = p3 ]'
res match
ok "and a correction is not asked about again" '[ "$(calls)" = 2 ] && [ "$(problem "$B#0")" = p3 ]'
res mark one p1 false
ok "a problem is marked" '[ $RC = 0 ] && [ "$(jq -r .marks.p1 "$DATA/matches/one.json")" = false ]'
res mark one p1 real
res mark one p3 real
res mark one p3 none
ok "re-marked, and unmarked" '[ "$(jq -c .marks "$DATA/matches/one.json")" = "{\"p1\":\"real\"}" ]'
res mark one p1 maybe
ok "a mark is real, false or none" '[ $RC != 0 ]'

echo "Withholding an unfixed security problem:"
fresh hold
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
answer 2 "$SAME"
res match
res withhold one p1
published() { cat "$DATA/results/one/"*.json "$DATA/matches/one.json" "$DATA/REPORT.md"; }
ok "its details leave every result, the matches and the report" '[ $RC = 0 ] && out=$(published) && ! grep -qE "token is printed|secret reaches the log|a\.sh" <<<"$out"'
ok "and the results still count, with their severity and verdict" '[ "$(jq -r ".findings[0] | [.severity, .verdict, .withheld] | join(\" \")" "$DATA/results/one/aaaaaaaa.json")" = "major confirmed true" ] && [ "$(problem "$A#0")" = p1 ]'
ok "the other findings are untouched" '[ "$(jq -r ".findings[1].summary" "$DATA/results/one/bbbbbbbb.json")" = "no test" ]'
result cccccccc 2026-01-03T00:00:00Z '[{"severity": "major", "kind": "security", "file": "a.sh", "line": 3, "summary": "credential is echoed", "verdict": "confirmed"}]'
answer 3 '{"matches": [{"finding": "cccccccc-0000-4000-8000-000000000000#0", "problem": "p1"}]}'
res match
ok "a later run's finding of it is matched against the details kept aside" 'grep -q "token is printed" "$STUB_DIR/prompt-3"'
ok "and is withheld as it is matched" 'out=$(published) && ! grep -qE "credential is echoed" <<<"$out"'

res withhold one p1
ok "withholding again keeps the originals aside" 'grep -q "token is printed" "$DATA/.withheld/one.json" && grep -q "secret reaches the log" "$DATA/.withheld/one.json"'
res move one "bbbbbbbb#1" p1
ok "a finding moved into a withheld problem is withheld" '[ $RC = 0 ] && out=$(published) && ! grep -q "no test" <<<"$out"'

# held — matched findings, ready to withhold.
held() {
  fresh "$1"
  answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
  answer 2 "$SAME"
  res match
}
held unbuilt
result cccccccc 2026-01-03T00:00:00Z '[{"severity": "minor", "kind": "other", "file": null, "line": null, "summary": "not yet matched", "verdict": "confirmed"}]'
res withhold one p1
ok "where the report cannot be rebuilt, withholding fails and says the report may still hold the details" '[ $RC != 0 ] && grep -q "REPORT.md may still hold" <<<"$OUT"'
held aside
mkdir -p "$DATA/.withheld/one.json.tmp"
res withhold one p1
ok "details that cannot be kept aside are not removed" '[ $RC != 0 ] && grep -q "token is printed" "$DATA/results/one/aaaaaaaa.json" && ! grep -q "are withheld" <<<"$OUT"'
held unwritable
mkdir -p "$DATA/results/one/aaaaaaaa.json.tmp"
res withhold one p1
ok "a result that cannot be rewritten is not called withheld" '[ $RC != 0 ] && ! grep -q "are withheld" <<<"$OUT"'
rmdir "$DATA/results/one/aaaaaaaa.json.tmp"
res match
ok "and the next match finishes withholding it" '[ $RC = 0 ] && out=$(published) && ! grep -qE "token is printed|secret reaches the log" <<<"$out"'

held by-finding
res withhold one "bbbbbbbb#0"
ok "naming a finding withholds its problem, and no other" '[ $RC = 0 ] && out=$(published) && ! grep -qE "token is printed|secret reaches the log" <<<"$out" && grep -q "no test" <<<"$out"'

fresh during
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
answer 2 "$SAME"
printf 'bash %q withhold one p1 >/dev/null 2>&1\n' "$RESULTS" > "$STUB_DIR/during-2"
res match
ok "what the maintainer withholds while a model is matching stays withheld" '[ $RC = 0 ] && [ "$(jq -c .withheld "$DATA/matches/one.json")" = "[\"p1\"]" ] && out=$(published) && ! grep -qE "token is printed|secret reaches the log" <<<"$out"'

held committed
git init -q "$DATA" && git -C "$DATA" add results
res withhold one p1
ok "withholding what git already holds warns that it stays published" 'grep -q "already committed" <<<"$OUT"'
held elsewhere
res withhold one p1
rm -rf "$DATA/.withheld"
result cccccccc 2026-01-03T00:00:00Z '[{"severity": "major", "kind": "security", "file": "a.sh", "line": 3, "summary": "credential is echoed", "verdict": "confirmed"}]'
answer 3 '{"matches": [{"finding": "cccccccc-0000-4000-8000-000000000000#0", "problem": "p1"}]}'
res match
ok "matching without the details kept aside warns to check by hand" 'grep -q "not on this machine" <<<"$OUT"'

echo "Reading the model's answer:"
fresh extra
answer 1 '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}'
answer 2 '{"matches": [{"finding": "'$A'#0", "problem": "new-x"}, {"finding": "'$B'#0", "problem": "p1"}, {"finding": "'$B'#1", "problem": "new-1"}]}'
res match
ok "one that also re-matches an earlier finding matches nothing" '[ $RC != 0 ] && [ "$(problem "$A#0")" = p1 ] && [ "$(problem "$B#0")" = none ]'
fresh fenced
answer 1 "$(printf '```json\n%s\n```' '{"matches": [{"finding": "'$A'#0", "problem": "new-a"}]}')"
answer 2 "$SAME"
res match
ok "one in a code fence is read" '[ $RC = 0 ] && [ "$(problem "$A#0")" = p1 ]'

echo "Naming a finding:"
held ambiguous
result aaaa1111 2026-01-03T00:00:00Z '[{"severity": "minor", "kind": "other", "file": null, "line": null, "summary": "another", "verdict": "confirmed"}]'
answer 3 '{"matches": [{"finding": "aaaa1111-0000-4000-8000-000000000000#0", "problem": "new-1"}]}'
res match
BEFORE=$(cat "$DATA/matches/one.json")
res move one "aaaa#0" new
ok "by characters two results share, it is refused" '[ $RC != 0 ] && [ "$(cat "$DATA/matches/one.json")" = "$BEFORE" ]'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
