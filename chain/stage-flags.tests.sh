#!/usr/bin/env bash
#
# stage-flags.tests.sh — standalone test matrix for stage-flags.sh.
#
# The script turns a stage name into the --model and --effort flags a workflow passes to claude,
# read from the repository's .gaffer/chain.json as origin/main holds it. Every case runs it inside a
# throwaway git repository whose origin/main is a local ref, so nothing reaches a remote. The last
# group checks this repository's own workflows against its own settings file: every stage a
# workflow looks up has a row, and no workflow names a model or an effort of its own. Exits
# non-zero on any failure.
#
#   Usage:  bash chain/stage-flags.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
LOOKUP="$HERE/stage-flags.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

pass=0; fail=0; cases=0; OUTPUT=; RC=
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

# new_case — a fresh repository with one commit and no origin/main yet.
new_case() {
  cases=$((cases+1))
  REPO="$SB/case$cases"
  mkdir -p "$REPO"
  git -C "$REPO" init -q -b main
  git -C "$REPO" config user.name stage-flags-tests
  git -C "$REPO" config user.email stage-flags-tests@example.invalid
  git -C "$REPO" config commit.gpgsign false
  git -C "$REPO" commit -q --allow-empty -m init
}
# main_has <json> — commit <json> as .gaffer/chain.json and make that commit origin/main.
main_has() {
  mkdir -p "$REPO/.gaffer"; printf '%s' "$1" > "$REPO/.gaffer/chain.json"
  git -C "$REPO" add .gaffer && git -C "$REPO" commit -q -m settings
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
}
# lookup <stage> — run the script in the case repository. OUTPUT is stdout and stderr together;
# STDOUT is stdout alone, from a second run.
lookup() {
  OUTPUT="$(cd "$REPO" && bash "$LOOKUP" "$@" 2>&1)"; RC=$?
  STDOUT="$(cd "$REPO" && bash "$LOOKUP" "$@" 2>/dev/null)"
}
refused() { [ "$RC" != 0 ] && [ -z "$STDOUT" ] && grep -qF "$1" <<<"$OUTPUT"; }

echo "A stage the settings file names:"
new_case
main_has '{"clone": "~/x", "stages": {"review-pr": {"model": "sonnet", "effort": "high"}, "confirmissue": {"model": "claude-x", "effort": "medium", "note": "kept"}}}'
lookup review-pr
ok "prints its model and effort as flags" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model sonnet --effort high" ]'
lookup confirmissue
ok "each stage takes its own row, and a key the row adds is not the lookup's business" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model claude-x --effort medium" ]'
mkdir -p "$REPO/sub" && OUTPUT="$(cd "$REPO/sub" && bash "$LOOKUP" review-pr 2>&1)"; RC=$?
ok "run from a subdirectory, it still reads the repository's file" '[ "$RC" = 0 ] && [ "$OUTPUT" = "--model sonnet --effort high" ]'

echo "Main's copy is the one read, never the checkout's:"
new_case
main_has '{"stages": {"review-pr": {"model": "m-main", "effort": "high"}}}'
printf '{"stages": {"review-pr": {"model": "m-head", "effort": "max"}}}' > "$REPO/.gaffer/chain.json"
git -C "$REPO" commit -q -am "a pull request's edit"
lookup review-pr
# SCENARIO: a pull request cannot change its own review model
ok "a committed edit on the checked-out branch changes nothing" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model m-main --effort high" ]'
printf '{"stages": {"review-pr": {"model": "m-tree", "effort": "low"}}}' > "$REPO/.gaffer/chain.json"
lookup review-pr
ok "nor does an uncommitted one" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model m-main --effort high" ]'

echo "A stage with no row, or one claude could not run on, stops the workflow:"
new_case
main_has '{"stages": {"review-pr": {"model": "sonnet", "effort": "high"}}}'
lookup review-followup
# SCENARIO: an unconfigured workflow stage stops
ok "a stage the file has no row for fails, naming the stage and the file" 'refused "review-followup" && grep -qF ".gaffer/chain.json" <<<"$OUTPUT"'
lookup
ok "no stage named at all fails" '[ "$RC" != 0 ] && [ -z "$STDOUT" ]'
for bad in \
  '{"stages": {"review-pr": {"model": "sonnet"}}}' \
  '{"stages": {"review-pr": {"effort": "high"}}}' \
  '{"stages": {"review-pr": {"model": "", "effort": "high"}}}' \
  '{"stages": {"review-pr": {"model": 7, "effort": "high"}}}' \
  '{"stages": {"review-pr": {"model": "sonnet", "effort": "hgih"}}}' \
  '{"stages": {"review-pr": {"model": "sonnet", "effort": 3}}}' \
  '{"stages": {"review-pr": "sonnet"}}' \
  '{"stages": ["review-pr"]}' \
  '{"clone": "~/x"}' \
  '["not", "an", "object"]' \
  '{"stages": '
do
  new_case
  main_has "$bad"
  lookup review-pr
  ok "fails with no flags, naming the stage or the file: $bad" '[ "$RC" != 0 ] && [ -z "$STDOUT" ] && grep -qE "review-pr|\.gaffer/chain\.json" <<<"$OUTPUT"'
done

echo "A repository the lookup cannot read main's settings from:"
new_case
mkdir -p "$REPO/.gaffer"; printf '{"stages": {"review-pr": {"model": "sonnet", "effort": "high"}}}' > "$REPO/.gaffer/chain.json"
lookup review-pr
ok "no origin/main fails rather than read the checkout's copy" 'refused "origin/main"'
new_case
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
lookup review-pr
ok "main with no settings file fails" 'refused ".gaffer/chain.json"'
OUTPUT="$(cd "$SB" && bash "$LOOKUP" review-pr 2>&1)"; RC=$?
ok "outside a git repository it fails" '[ "$RC" != 0 ] && ! grep -qF -- "--model" <<<"$OUTPUT"'

echo "This repository's workflows and its own settings file:"
# Every stage a workflow looks up, as the workflow names it on the lookup's command line,
# `$(bash …/stage-flags.sh <stage>)`.
looked_up=$(grep -ohE 'stage-flags\.sh"? [a-z][a-z-]*\)' "$ROOT"/.github/workflows/*.yml | awk '{print $NF}' | tr -d ')' | sort -u)
ok "at least one workflow looks its stage up" '[ -n "$looked_up" ]'
missing=
for stage in $looked_up; do
  jq -e --arg s "$stage" '.stages[$s] | (.model | type == "string" and length > 0) and (.effort | IN("low", "medium", "high", "xhigh", "max"))' "$ROOT/.gaffer/chain.json" >/dev/null 2>&1 || missing="$missing $stage"
done
OUTPUT=$missing; RC=
# SCENARIO: one change moves every stage
ok "every stage a workflow looks up has a full row in .gaffer/chain.json" '[ -z "$missing" ]'
OUTPUT=$(grep -nE -- '--model|--effort' "$ROOT"/.github/workflows/*.yml)
# SCENARIO: one change moves every stage
ok "no workflow names a model or an effort of its own" '[ -z "$OUTPUT" ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
