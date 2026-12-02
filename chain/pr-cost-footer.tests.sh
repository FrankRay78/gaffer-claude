#!/usr/bin/env bash
#
# pr-cost-footer.tests.sh — standalone test matrix for pr-cost-footer.sh.
#
# The script's job is deciding what a pull request's description must say once rows are added to
# its cost footer: which rows it already holds, what each new row is called and cost, and what the
# Total comes to. All of that is provable from outside with a stub `gh` first on PATH, so nothing
# reaches GitHub and no description is really edited. The stub holds one pull request's description
# in body.md and applies a `gh pr edit` write to it, so what the script did is read back from the
# description it changed rather than from its own output. A gh-fail file makes every call fail, as
# an outage would; gh-fail-edit fails only the write, and gh-bad-json answers with something
# unparseable.
#
#   Usage:  bash chain/pr-cost-footer.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/pr-cost-footer.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
# The script reads its repository from the pull request's URL alone; an ambient GH_REPO naming
# another one must not reach it unnoticed.
export GH_REPO=elsewhere/other

mkdir -p "$SB/bin"
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/gh-log"
if [ -f "$STUB_DIR/gh-fail" ]; then echo "gh: HTTP 502: Bad Gateway" >&2; exit 1; fi
args=("$@")
opt() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = "$1" ] && printf '%s\n' "${args[i+1]}"; done; }
case "$1 $2" in
  "pr view")
    [ -f "$STUB_DIR/gh-bad-json" ] && { printf 'not json at all\n'; exit 0; }
    jq -n --rawfile b "$STUB_DIR/body.md" '{body: $b}' ;;
  "pr edit")
    [ -f "$STUB_DIR/gh-fail-edit" ] && { echo "gh: could not edit pull request" >&2; exit 1; }
    cp "$(opt --body-file)" "$STUB_DIR/body.md" ;;
  *)
    echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$SB/bin/gh"

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

PR=https://github.com/o/r/pull/5

# body <text> — the pull request description, as the author and earlier rows left it.
body() { printf '%s' "$1" > "$STUB_DIR/body.md"; }

# result <file> <usage-json> <cost-json> — a `claude -p --output-format json` reply: one result
# object carrying the run's totals.
result() {
  jq -n --argjson u "$2" --argjson c "$3" \
    '{type: "result", subtype: "success", is_error: false, result: "done", session_id: "s"} + $u + $c' > "$STUB_DIR/$1"
}
# The default run: one model, cache tokens included, 1,234,567 tokens at $12.34.
default_result() {
  result "$1" '{"usage": {"input_tokens": 12000, "cache_creation_input_tokens": 200000, "cache_read_input_tokens": 1000000, "output_tokens": 22567},
                "modelUsage": {"claude-opus-4-5": {"inputTokens": 12000, "outputTokens": 22567, "cacheReadInputTokens": 1000000, "cacheCreationInputTokens": 200000, "costUSD": 12.34}}}' \
    '{"total_cost_usd": 12.34}'
}
# small <file> <tokens> <cost> — a run of that many input tokens at that cost.
small() { result "$1" "{\"modelUsage\": {\"m\": {\"inputTokens\": $2}}}" "{\"total_cost_usd\": $3}"; }

# A fresh case: an author's description with no footer, and a run in a.json that used 1,234,567
# tokens at $12.34.
new_case() {
  cases=$((cases+1))
  export STUB_DIR="$SB/case$cases"
  mkdir -p "$STUB_DIR"
  body 'Closes #7.'$'\n'
  default_result a.json
}

# run_raw [args…] — one run of the script with exactly these arguments. Sets OUTPUT (stdout and
# stderr) and RC.
run_raw() {
  OUTPUT="$(cd "$STUB_DIR" && PATH="$SB/bin:$PATH" bash "$SCRIPT" "$@" </dev/null 2>&1)"; RC=$?
}
# row <name> [file] — the ordinary call: one named row on pull request 5, from a.json by default.
row() { run_raw "$PR" --row "$1" "$STUB_DIR/${2:-a.json}"; }
# series <prefix> [file] — one row of the series <prefix>.
series() { run_raw "$PR" --series "$1" "$STUB_DIR/${2:-a.json}"; }

now() { cat "$STUB_DIR/body.md"; }
# cell <row> <1=tokens|2=cost> [text] — one cell of the table, trimmed, from the description or
# from the text given.
cell() {
  local src=${3-$(now)}
  awk -F'|' -v r="$1" -v c="$2" \
    'function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
     NF > 2 && t($2) == r { print t($(2 + c)); exit }' <<<"$src"
}
# names — the row names in the description's table, in order, one per line, the heading and
# separator left out.
names() {
  awk -F'|' 'function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^\| / && t($2) != "Round" && t($2) !~ /^-+$/ { print t($2) }' "$STUB_DIR/body.md"
}
above() { sed -n '/^<!-- pr-cost-footer -->$/q;p' "$STUB_DIR/body.md"; }
footer() { sed -n '/^<!-- pr-cost-footer -->$/,$p' "$STUB_DIR/body.md"; }
# gap — how many blank lines sit between the author's last line and the footer marker. Counted,
# because `$(…)` strips trailing newlines, so comparing `above` with the author's text cannot.
gap() { awk '/^<!-- pr-cost-footer -->$/ { print n + 0; exit } /^$/ { n++; next } { n = 0 }' "$STUB_DIR/body.md"; }
footers() { grep -cF '<!-- pr-cost-footer -->' "$STUB_DIR/body.md"; }
rules() { grep -cE '^---$' "$STUB_DIR/body.md"; }
calls() { local c; c=$(grep -c '' "$STUB_DIR/gh-log" 2>/dev/null); echo "${c:-0}"; }
writes() { local c; c=$(grep -cE '^pr\|edit\|' "$STUB_DIR/gh-log" 2>/dev/null); echo "${c:-0}"; }

# A footer an earlier copy of this script wrote: a first review and one follow-up, in the format
# this script must keep reading.
EARLIER_FOOTER=$'Closes #7.\n\n<!-- pr-cost-footer -->\n\n---\n\n| Round | Tokens | API cost |\n| --- | --- | --- |\n| PR Review | 1,000 | $1.00 |\n| Review 1 | 2,000 | $2.50 |\n| Total | 3,000 | $3.50 |\n'

echo "The first rows add the footer:"
new_case
small b.json 1000 1.5
run_raw "$PR" --row Build "$STUB_DIR/a.json" --row Verify "$STUB_DIR/b.json"
ok "exits 0 and edits the description once" '[ "$RC" = 0 ] && [ "$(writes)" = 1 ]'
ok "the description ends with the marker, a horizontal rule and the table, Total last" \
  'footer | head -n 3 | tr "\n" "/" | grep -qxF "<!-- pr-cost-footer -->//---/" &&
   grep -qF "| Round | Tokens | API cost |" "$STUB_DIR/body.md" && printf "%s" "$(now)" | tail -n 1 | grep -q "^| Total |"'
ok "each row is under the name given, in the order given" '[ "$(names | paste -sd,)" = "Build,Verify,Total" ]'
ok "each row carries its own run's tokens and cost" \
  '[ "$(cell Build 1)" = "1,234,567" ] && [ "$(cell Build 2)" = "\$12.34" ] && [ "$(cell Verify 1)" = "1,000" ] && [ "$(cell Verify 2)" = "\$1.50" ]'
ok "the Total sums them" '[ "$(cell Total 1)" = "1,235,567" ] && [ "$(cell Total 2)" = "\$13.84" ]'
ok "the author's own text is still there, above the footer" '[ "$(above)" = "Closes #7." ] && [ "$(gap)" = 1 ]'
ok "the call reads and writes the repository the URL names, whatever GH_REPO says" \
  '[ "$(grep -c "|--repo|o/r|" "$STUB_DIR/gh-log")" = 2 ] && ! grep -qF "elsewhere/other" "$STUB_DIR/gh-log" && grep -q "^pr|view|5|" "$STUB_DIR/gh-log" && grep -q "^pr|edit|5|" "$STUB_DIR/gh-log"'
ok "and says what it recorded" 'grep -qF "Build" <<<"$OUTPUT" && grep -qF "Verify" <<<"$OUTPUT"'

# SCENARIO: Review rounds add to the chain's footer
echo "A review round adds to a footer the chain wrote:"
new_case
small b.json 100 0.10; small c.json 200 0.20; small d.json 300 0.30; small e.json 400 0.40
run_raw "$PR" --row Build "$STUB_DIR/b.json" --row Verify "$STUB_DIR/c.json" --row "Raise PR" "$STUB_DIR/d.json" --row Pre-review "$STUB_DIR/e.json"
row "PR Review"
ok "exits 0" '[ "$RC" = 0 ]'
ok "the round's row sits under the chain's rows, above Total" '[ "$(names | paste -sd,)" = "Build,Verify,Raise PR,Pre-review,PR Review,Total" ]'
ok "the chain's rows are unchanged" '[ "$(cell Build 1)" = 100 ] && [ "$(cell Pre-review 2)" = "\$0.40" ]'
ok "and the Total covers every row" '[ "$(cell Total 1)" = "1,235,567" ] && [ "$(cell Total 2)" = "\$13.34" ]'
ok "there is still one footer and one rule" '[ "$(footers)" = 1 ] && [ "$(rules)" = 1 ]'

echo "A name is never derived from how many rows exist:"
new_case
row Build
row Build
ok "a name given twice is two rows, the first never replaced" '[ "$(names | paste -sd,)" = "Build,Build,Total" ] && [ "$(cell Total 1)" = "2,469,134" ]'
new_case
row "PR Review"
ok "a first review row on an empty footer is called what the caller called it" '[ "$(names | paste -sd,)" = "PR Review,Total" ]'

echo "A series row takes the next number among rows with its prefix:"
new_case
series Review
ok "the first of a series is 1" '[ "$RC" = 0 ] && [ "$(names | paste -sd,)" = "Review 1,Total" ]'
series Review
ok "the next is 2" '[ "$(names | paste -sd,)" = "Review 1,Review 2,Total" ]'
new_case
body "$EARLIER_FOOTER"
series Review
ok "on a footer an earlier copy wrote, the next follow-up continues its numbering" '[ "$(names | paste -sd,)" = "PR Review,Review 1,Review 2,Total" ]'
new_case
body $'<!-- pr-cost-footer -->\n\n---\n\n| Round | Tokens | API cost |\n| --- | --- | --- |\n| Review 1 | 1 | $0.01 |\n| Review 3 | 1 | $0.01 |\n| Reviewer 9 | 1 | $0.01 |\n| Review 7b | 1 | $0.01 |\n| Total | 4 | $0.04 |\n'
series Review
ok "the next number is above the highest, and only exact <prefix> <number> rows count" '[ "$(names | tail -n 2 | head -n 1)" = "Review 4" ]'
new_case
run_raw "$PR" --series Review "$STUB_DIR/a.json" --row Build "$STUB_DIR/a.json" --series Review "$STUB_DIR/a.json"
ok "two series rows in one call number consecutively" '[ "$(names | paste -sd,)" = "Review 1,Build,Review 2,Total" ]'

echo "A footer an earlier copy wrote is read and added to:"
new_case
body "$EARLIER_FOOTER"
row Build
ok "its rows are kept, the new row follows them, and the Total covers all three" \
  '[ "$(names | paste -sd,)" = "PR Review,Review 1,Build,Total" ] && [ "$(cell "Review 1" 2)" = "\$2.50" ] && [ "$(cell Total 1)" = "1,237,567" ] && [ "$(cell Total 2)" = "\$15.84" ]'
ok "and it is still one footer" '[ "$(footers)" = 1 ] && [ "$(rules)" = 1 ] && [ "$(above)" = "Closes #7." ]'
new_case
body $'Closes #7.\n\n<!-- pr-cost-footer -->\n\n---\n\n| Round | Tokens | API cost |\n| --- | --- | --- |\n| PR Review | 08 | $1.08 |\n| Total | 08 | $1.08 |\n'
row Build
ok "a figure with a leading zero is read as decimal, not octal" \
  '[ "$RC" = 0 ] && [ "$(cell Total 1)" = "1,234,575" ] && [ "$(cell Total 2)" = "\$13.42" ]'
new_case
body $'Closes #7.\n\n<!-- pr-cost-footer -->\n\n---\n\n| Round | Tokens | API cost |\n| --- | --- | --- |\n| PR Review | ~1,000 | $1.5 |\n| Total | 1,000 | $1.50 |\n'
row Build
ok "a figure in the footer it cannot read becomes unknown, and it says so" \
  '[ "$RC" = 0 ] && [ "$(cell "PR Review" 1)" = unknown ] && [ "$(cell "PR Review" 2)" = unknown ] && grep -q "could not read PR Review" <<<"$OUTPUT"'

echo "The author's description is left intact:"
new_case
row Build
author=$'# Title\n\nRewritten after the chain.\n\n- a bullet\n- and `---` in a sentence\n'
printf '%s%s' "$author" "$(footer)" > "$STUB_DIR/body.md"
row "PR Review"
ok "everything above the footer is exactly as the author left it" '[ "$(above)" = "$(printf "%s" "$author")" ]'
ok "the description carries one footer, not two" '[ "$(footers)" = 1 ] && [ "$(rules)" = 1 ]'
ok "the earlier row survived the author's rewrite" '[ "$(cell Build 1)" = "1,234,567" ]'
new_case
body 'No trailing newline.'
row Build
ok "a description with no trailing newline is separated from the footer by one blank line" \
  '[ "$RC" = 0 ] && [ "$(above)" = "No trailing newline." ] && [ "$(gap)" = 1 ]'
row Verify
ok "and a second write does not grow the gap" '[ "$(gap)" = 1 ]'
new_case
body ''
row Build
ok "a description the author left empty starts with the footer" '[ "$RC" = 0 ] && [ "$(head -n 1 "$STUB_DIR/body.md")" = "<!-- pr-cost-footer -->" ]'

echo "A description GitHub hands back with CRLF endings stays one footer:"
new_case
row Build
sed -i 's/$/\r/' "$STUB_DIR/body.md"
row Verify
ok "a second write appends a row rather than a second footer" '[ "$(footers)" = 1 ] && [ "$(rules)" = 1 ] && [ "$(names | paste -sd,)" = "Build,Verify,Total" ]'
ok "and the earlier row is still counted in the Total" '[ "$(cell Total 1)" = "2,469,134" ]'

echo "A description that quotes the footer marker keeps the text below the quotation:"
new_case
printf 'Intro.\n\n```\n<!-- pr-cost-footer -->\n```\n\nOutro that matters.\n' > "$STUB_DIR/body.md"
row Build
ok "the quoted marker is not a split point" 'grep -qF "Outro that matters." "$STUB_DIR/body.md" && [ "$(names | paste -sd,)" = "Build,Total" ]'
row Verify
ok "and a later write appends to the real footer, not to the quotation" \
  '[ "$(names | paste -sd,)" = "Build,Verify,Total" ] && grep -qF "Outro that matters." "$STUB_DIR/body.md"'
new_case
printf 'Intro.\n\n```\n<!-- pr-cost-footer -->\n\n---\n\n| Round | Tokens | API cost |\n| --- | --- | --- |\n| Example | 1 | $9.99 |\n| Total | 1 | $9.99 |\n```\n\nOutro that matters.\n' > "$STUB_DIR/body.md"
quoted=$(cat "$STUB_DIR/body.md")
below() { sed -n '/^Outro that matters\.$/,$p' "$STUB_DIR/body.md"; }
row Build
ok "a whole footer quoted in a fenced block is not the footer: the text below it survives, and its rows are not counted" \
  '[ "$RC" = 0 ] && [[ "$(now)" == "$quoted"* ]] && [ "$(cell Total 2 "$(below)")" = "\$12.34" ]'
row Verify
ok "and a later write adds to the real footer below it, leaving the quotation as it was" \
  '[[ "$(now)" == "$quoted"* ]] && [ "$(cell Total 2 "$(below)")" = "\$24.68" ] && [ "$(grep -c "^| Example |" "$STUB_DIR/body.md")" = 1 ]'
new_case
printf '```foo``` is inline code.\n' > "$STUB_DIR/body.md"
row Build
row Verify
ok "a line opening with inline code opens no fence, so a later write still finds the footer" \
  '[ "$(footers)" = 1 ] && [ "$(names | paste -sd,)" = "Build,Verify,Total" ]'
new_case
printf '````\n```\n````\n\nAfter.\n' > "$STUB_DIR/body.md"
row Build
row Verify
ok "a shorter fence inside a longer one closes nothing, so a later write still finds the footer" \
  '[ "$(footers)" = 1 ] && [ "$(names | paste -sd,)" = "Build,Verify,Total" ]'

echo "A description that leaves a fence open gets it closed above the footer:"
new_case
printf 'Intro.\n```\nlog\n' > "$STUB_DIR/body.md"
row Build
closed=$'Intro.\n```\nlog\n```\n\n<!-- pr-cost-footer -->\n'
ok "the author's text is kept, a closing fence after it, then the footer" '[ "$RC" = 0 ] && [[ "$(now)" == "$closed"* ]]'
row Verify
ok "so a later write finds the footer: one footer, every row, and a Total that counts them all" \
  '[ "$(footers)" = 1 ] && [ "$(rules)" = 1 ] && [ "$(names | paste -sd,)" = "Build,Verify,Total" ] && [ "$(cell Total 2)" = "\$24.68" ] && [[ "$(now)" == "$closed"* ]]'
new_case
printf 'Intro.\n  ~~~~ text\n```\nlog\n' > "$STUB_DIR/body.md"
row Build
row Verify
ok "a fence is closed with its own character and length, whatever it holds" \
  '[ "$(footers)" = 1 ] && [[ "$(now)" == $'"'"'Intro.\n  ~~~~ text\n```\nlog\n~~~~\n\n'"'"'* ]] && [ "$(names | paste -sd,)" = "Build,Verify,Total" ]'

echo "A row covers the whole run, including the subagents it started:"
new_case
result a.json '{"modelUsage": {"claude-opus-4-5": {"inputTokens": 100, "outputTokens": 200, "cacheReadInputTokens": 300, "cacheCreationInputTokens": 400, "costUSD": 1.00},
                              "claude-sonnet-4-5": {"inputTokens": 1000, "outputTokens": 2000, "cacheReadInputTokens": 3000, "cacheCreationInputTokens": 4000, "costUSD": 0.50}}}' \
  '{"total_cost_usd": 1.50}'
row Build
ok "every model the run used is counted" '[ "$(cell Build 1)" = "11,000" ] && [ "$(cell Build 2)" = "\$1.50" ]'
new_case
result a.json '{"modelUsage": {"a": {"inputTokens": 1, "costUSD": 0.25}, "b": {"inputTokens": 2, "costUSD": 0.5}}}' '{}'
row Build
ok "a run whose totals are only per-model still gets real figures" '[ "$(cell Build 1)" = "3" ] && [ "$(cell Build 2)" = "\$0.75" ]'
new_case
result a.json '{"usage": {"input_tokens": 1, "output_tokens": 2, "cache_creation_input_tokens": 3, "cache_read_input_tokens": 4}}' '{"total_cost_usd": 2}'
row Build
ok "a run reporting one combined usage total is read from that instead" '[ "$(cell Build 1)" = "10" ] && [ "$(cell Build 2)" = "\$2.00" ]'
new_case
result a.json '{"usage": {"input_tokens": 100}, "modelUsage": {"orchestrator": {"inputTokens": 100}, "specialist": {"inputTokens": 900}}}' '{"total_cost_usd": 1}'
row Build
ok "where the two token sources disagree, the per-model totals win" '[ "$(cell Build 1)" = "1,000" ]'
new_case
result a.json '{"modelUsage": {"a": {"inputTokens": 1, "costUSD": 0.25}, "b": {"inputTokens": 2, "costUSD": 0.5}}}' '{"total_cost_usd": 2}'
row Build
ok "where the two cost sources disagree, the run's own total wins" '[ "$(cell Build 2)" = "\$2.00" ] && [ "$(cell Total 2)" = "\$2.00" ]'

echo "Big figures are grouped, and fractions of a cent are rounded, not dropped:"
new_case
small a.json 1234567890 1234.5
row Build
ok "tokens and dollars both read naturally" '[ "$(cell Build 1)" = "1,234,567,890" ] && [ "$(cell Build 2)" = "\$1,234.50" ]'
new_case
small a.json 10 12.346
row Build
ok "a cost over the half-cent rounds up" '[ "$(cell Build 2)" = "\$12.35" ]'

echo "Every result shape is read the same way:"
new_case
jq -n '[{type: "system", subtype: "init"}, {type: "assistant"}, {type: "result", total_cost_usd: 3.21, modelUsage: {m: {inputTokens: 7}}}]' > "$STUB_DIR/a.json"
row Build
ok "the claude-code-action execution file: a message list ending in the result" '[ "$(cell Build 1)" = "7" ] && [ "$(cell Build 2)" = "\$3.21" ]'
new_case
jq -n '{messages: [{type: "result", total_cost_usd: 3.21, modelUsage: {m: {inputTokens: 7}}}]}' > "$STUB_DIR/a.json"
row Build
ok "a message list under a messages key" '[ "$(cell Build 1)" = "7" ] && [ "$(cell Build 2)" = "\$3.21" ]'
new_case
{ jq -nc '{type: "system"}'; jq -nc '{type: "assistant"}'
  jq -nc '{type: "result", total_cost_usd: 5, modelUsage: {m: {inputTokens: 11}}}'; } > "$STUB_DIR/a.json"
row Build
ok "a stream of one document per line, read whole" '[ "$(cell Build 1)" = "11" ] && [ "$(cell Build 2)" = "\$5.00" ]'

echo "A row whose figures cannot be read says unknown instead of guessing:"
for shape in missing empty blank notjson nousage noresult; do
  new_case
  case $shape in
    missing) rm -f "$STUB_DIR/a.json" ;;
    empty) : > "$STUB_DIR/a.json" ;;
    blank) printf '   \n' > "$STUB_DIR/a.json" ;;
    notjson) printf 'not json at all' > "$STUB_DIR/a.json" ;;
    nousage) result a.json '{}' '{}' ;;
    noresult) jq -n '[{type: "assistant"}]' > "$STUB_DIR/a.json" ;;
  esac
  row Build
  ok "a result file that is $shape: the row is written, unknown in both cells, and the run says so" \
    '[ "$RC" = 0 ] && [ "$(writes)" = 1 ] && [ "$(cell Build 1)" = unknown ] && [ "$(cell Build 2)" = unknown ] && grep -qi "could not read" <<<"$OUTPUT"'
done
new_case
run_raw "$PR" --row Build ''
ok "an empty path is a row of unknowns, not an error" '[ "$RC" = 0 ] && [ "$(writes)" = 1 ] && [ "$(cell Build 1)" = unknown ]'
new_case
row Build
rm -f "$STUB_DIR/a.json"
row Verify
ok "a known row and an unknown one total to the known sum, saying what is missing" \
  '[ "$(cell Build 1)" = "1,234,567" ] && [ "$(cell Verify 1)" = unknown ] && [ "$(cell Total 1)" = "1,234,567 + unknown" ] && [ "$(cell Total 2)" = "\$12.34 + unknown" ]'
default_result a.json
row "PR Review"
ok "a later known row adds to the known sum, still flagged incomplete" '[ "$(cell Total 1)" = "2,469,134 + unknown" ]'
new_case
rm -f "$STUB_DIR/a.json"
row Build
ok "a Total with no known figure at all is unknown" '[ "$(cell Total 1)" = unknown ] && [ "$(cell Total 2)" = unknown ]'
new_case
small a.json 500 null
row Build
ok "tokens and cost are totalled independently" '[ "$(cell Build 1)" = "500" ] && [ "$(cell Build 2)" = unknown ] && [ "$(cell Total 1)" = "500" ] && [ "$(cell Total 2)" = unknown ]'

echo "Print mode writes nothing and prints the table:"
new_case
small b.json 1000 1.5
run_raw --print --row Build "$STUB_DIR/a.json" --series Review "$STUB_DIR/b.json"
ok "exits 0 and makes no gh call at all" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && [ "$(now)" = "Closes #7." ]'
ok "the table has each row and the Total, figures as the footer shows them" \
  'grep -qF "| Round | Tokens | API cost |" <<<"$OUTPUT" && [ "$(cell Build 1 "$OUTPUT")" = "1,234,567" ] && [ "$(cell "Review 1" 2 "$OUTPUT")" = "\$1.50" ] && [ "$(cell Total 1 "$OUTPUT")" = "1,235,567" ] && [ "$(cell Total 2 "$OUTPUT")" = "\$13.84" ]'
new_case
rm -f "$STUB_DIR/a.json"
run_raw --print --row Build "$STUB_DIR/a.json"
ok "an unknown row prints as unknown" '[ "$RC" = 0 ] && [ "$(cell Build 1 "$OUTPUT")" = unknown ] && [ "$(calls)" = 0 ]'

echo "An unanswerable question fails loudly, changing nothing:"
new_case
touch "$STUB_DIR/gh-fail"
row Build
ok "a failed read exits non-zero and writes nothing" '[ "$RC" != 0 ] && [ "$(writes)" = 0 ]'
new_case
touch "$STUB_DIR/gh-bad-json"
row Build
ok "an unreadable answer about the pull request exits non-zero, changing nothing" '[ "$RC" != 0 ] && [ "$(writes)" = 0 ] && [ "$(now)" = "Closes #7." ]'
new_case
touch "$STUB_DIR/gh-fail-edit"
row Build
ok "a failed edit exits non-zero and says so" '[ "$RC" != 0 ] && [ "$(now)" = "Closes #7." ] && grep -qi "unrecorded" <<<"$OUTPUT"'

echo "Wrong invocation is refused, changing nothing:"
for bad in "none" "url-only" "no-file" "bad-url" "pr-not-url" "issue-url" "unknown-option" "empty-name" "pipe-name" "total-name" "round-name" "rule-name" "newline-name" "padded-name" "pipe-prefix"; do
  new_case
  case $bad in
    none) run_raw ;;
    url-only) run_raw "$PR" ;;
    no-file) run_raw "$PR" --row Build ;;
    bad-url) run_raw "https://example.com/o/r/pull/5" --row Build "$STUB_DIR/a.json" ;;
    pr-not-url) run_raw 5 --row Build "$STUB_DIR/a.json" ;;
    issue-url) run_raw "https://github.com/o/r/issues/5" --row Build "$STUB_DIR/a.json" ;;
    unknown-option) run_raw "$PR" --rows Build "$STUB_DIR/a.json" ;;
    empty-name) run_raw "$PR" --row '' "$STUB_DIR/a.json" ;;
    pipe-name) run_raw "$PR" --row 'a | b' "$STUB_DIR/a.json" ;;
    total-name) run_raw "$PR" --row Total "$STUB_DIR/a.json" ;;
    round-name) run_raw "$PR" --row Round "$STUB_DIR/a.json" ;;
    rule-name) run_raw "$PR" --row -- "$STUB_DIR/a.json" ;;
    newline-name) run_raw "$PR" --row $'a\nb' "$STUB_DIR/a.json" ;;
    padded-name) run_raw "$PR" --row ' Build' "$STUB_DIR/a.json" ;;
    pipe-prefix) run_raw "$PR" --series 'a|b' "$STUB_DIR/a.json" ;;
  esac
  ok "$bad: exits 1 with usage, making no gh call" '[ "$RC" = 1 ] && grep -qi usage <<<"$OUTPUT" && [ "$(calls)" = 0 ] && [ "$(now)" = "Closes #7." ]'
done

echo ""
echo "RESULT: $pass passed, $fail failed"
# A floor: dropping a whole block lowers the count while reporting zero failures.
[ "$pass" -ge 80 ] || { echo "FAIL: expected at least 80 assertions, ran $pass — did a block get dropped?" >&2; exit 1; }
[ "$fail" = 0 ]
