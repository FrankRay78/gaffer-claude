#!/usr/bin/env bash
#
# report.sh — build the report from the recorded results and saved matches alone. It calls no model.
#
#   Usage:  report.sh                            write REPORT.md
#           report.sh --pair <setting> <setting> print the report comparing those two (repeatable)
#
# A <setting> is <review>:<model>:<effort>, as run.sh takes it. A finding not yet matched stops the
# build, so no report quietly leaves one out. Tests: report.tests.sh.

set -uo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

command -v jq >/dev/null 2>&1 || die "jq is not on PATH"

pairs='[]'
while [ $# -gt 0 ]; do
  [ "$1" = --pair ] && [ $# -ge 3 ] || die "usage: report.sh [--pair <setting> <setting>]..."
  pair='[]'
  for s in "$2" "$3"; do
    parse_setting "$s"
    pair=$(jq -c --arg r "$S_REVIEW" --arg m "$S_MODEL" --arg e "$S_EFFORT" '. + [{review: $r, model: $m, effort: $e}]' <<<"$pair")
  done
  pairs=$(jq -c --argjson p "$pair" '. + [$p]' <<<"$pairs")
  shift 3
done

work=$(mktemp -d) || die "no temporary folder"
trap 'rm -rf "$work"' EXIT
: > "$work/cases"
for d in "$EVAL_DATA"/results/*/; do
  files=()
  for f in "$d"*.json; do
    [ -f "$f" ] || continue
    # jq -s passes over an empty file, which would drop the run without a word.
    [ -s "$f" ] || die "$f is empty"
    files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || continue
  c=$(basename "$d")
  require_case "$c"
  matches="$EVAL_DATA/matches/$c.json"
  [ -f "$matches" ] || { matches="$work/none.json"; echo '{"matches": {}, "marks": {}, "withheld": []}' > "$matches"; }
  jq -s . "${files[@]}" > "$work/results.json" || die "a result of '$c' cannot be read"
  jq -c --arg id "$c" --slurpfile m "$matches" --slurpfile r "$work/results.json" \
    '{id: $id, repo, pr, commit, planted, matches: $m[0], results: $r[0]}' "$(case_file "$c")" >> "$work/cases" \
    || die "'$c' cannot be read"
done
jq -s -c . "$work/cases" > "$work/all.json" || die "the results cannot be read"

unmatched=$(jq -r '.[] | . as $c | [.results[] | .id as $id | .findings | to_entries[]
  | select($c.matches.matches["\($id)#\(.key)"] == null)] | length | select(. > 0) | "\($c.id): \(.)"' "$work/all.json")
[ -z "$unmatched" ] || die "findings not yet matched to a problem ($(paste -sd',' <<<"$unmatched")): run 'bash evals/results.sh match'"

if [ "$pairs" != '[]' ]; then
  missing=$(jq -r --argjson p "$pairs" '([.[].results[].setting]) as $run | $p[][] | select(. as $s | $run | index($s) | not)
    | "\(.review):\(.model):\(.effort)"' "$work/all.json") || die "the settings could not be checked"
  [ -z "$missing" ] || die "no result was recorded with $(paste -sd' ' <<<"$missing")"
fi

jq -r --argjson pairs "$pairs" -f "$EVAL_HOME/report.jq" "$work/all.json" > "$work/report.md" || die "the report could not be built"
if [ "$pairs" != '[]' ]; then
  cat "$work/report.md"
else
  mkdir -p "$EVAL_DATA"
  cp "$work/report.md" "$EVAL_DATA/REPORT.md" || die "the report could not be written"
  echo "wrote $EVAL_DATA/REPORT.md"
fi
