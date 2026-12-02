#!/usr/bin/env bash
#
# stage-flags.sh — print the claude flags for one unattended stage: its row in the plugin's
# defaults/chain.json, with the repository's .gaffer/chain.json, as origin/main holds it, read over
# that row field by field.
#
#   Usage:  stage-flags.sh <stage>      prints `--model <model> --effort <effort>`
#
# Run inside the repository: a workflow runs it from its checkout, with origin/main fetched, from a
# copy of the plugin it trusts. Main's copy of the repository's file is read, never the checkout's,
# so a pull request cannot change the model or effort of a workflow its own push starts. The
# plugin's file names every stage there is and gives each a model and an effort, so a stage it does
# not name is a typo; a repository whose main has no file, or no row for the stage, runs on the
# plugin's row. Anything unusable — either file, the row they make, or no origin/main to read —
# fails with nothing on stdout, so a workflow stops before claude starts.
# Tests: stage-flags.tests.sh beside this file.

set -uo pipefail

PLUGIN_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/defaults/chain.json"
FILE=.gaffer/chain.json
stage=${1:-}
[ -n "$stage" ] || { echo "usage: stage-flags.sh <stage>" >&2; exit 2; }

fail() { echo "stage-flags: $1" >&2; exit 1; }

# jq reads both files; without it, either would be blamed for a tool that is not installed.
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
plugin=$(jq -c 'if type == "object" and (.stages | type) == "object" then .stages else error("x") end' "$PLUGIN_FILE" 2>/dev/null) \
  || fail "the plugin's $PLUGIN_FILE is missing, or not a JSON object with \"stages\" as an object"
# Checked whole, as chain.sh and chain-next.sh check it: a row the plugin leaves incomplete is
# refused whichever stage is looked up, and whatever the repository's row supplies.
incomplete=$(jq -r 'to_entries[] | select((.value | type) != "object" or (.value.model | type) != "string" or (.value.model | length) == 0 or ((.value.effort | IN("low", "medium", "high", "xhigh", "max")) | not)) | .key' <<<"$plugin" | paste -sd' ')
[ -z "$incomplete" ] || fail "the plugin's $PLUGIN_FILE does not give these stages a model and an effort: $incomplete"
jq -e --arg s "$stage" 'has($s)' <<<"$plugin" >/dev/null \
  || fail "no such stage '$stage': the plugin's $PLUGIN_FILE names every stage"

git rev-parse --verify -q 'origin/main^{commit}' >/dev/null 2>&1 \
  || fail "origin/main is not in this checkout, so main's $FILE cannot be read for stage '$stage'"
repo='{}'
where="the plugin's $PLUGIN_FILE"
if git cat-file -e "origin/main:$FILE" 2>/dev/null; then
  where="main's $FILE, over the plugin's $PLUGIN_FILE"
  repo=$(git show "origin/main:$FILE" | jq -c 'if type != "object" then error("x") elif .stages == null then {} elif (.stages | type) == "object" then .stages else error("x") end' 2>/dev/null) \
    || fail "main's $FILE is not a JSON object with \"stages\" as an object"
  unknown=$(jq -r --argjson p "$plugin" 'keys - ($p | keys) | .[]' <<<"$repo" | paste -sd' ')
  [ -z "$unknown" ] || fail "main's $FILE names no such stage: $unknown"
fi

# A repository row that is an object is read over the plugin's field by field; anything else in its
# place — a string, a null — replaces it, and is refused below.
row=$(jq -c --arg s "$stage" --argjson r "$repo" '
  if ($r | has($s)) | not then .[$s]
  elif ($r[$s] | type) == "object" and (.[$s] | type) == "object" then .[$s] * $r[$s]
  else $r[$s] end' <<<"$plugin")
model=$(jq -r 'if type == "object" and (.model | type) == "string" and (.model | length) > 0 then .model else error("x") end' <<<"$row" 2>/dev/null) \
  || fail "in $where, stages.$stage has no model that is a non-empty string"
effort=$(jq -r 'if (.effort | type) == "string" then .effort else error("x") end' <<<"$row" 2>/dev/null) \
  || fail "in $where, stages.$stage.effort is not a string"
case "$effort" in low|medium|high|xhigh|max) ;; *)
  fail "in $where, stages.$stage.effort is '$effort', not one of low, medium, high, xhigh, max" ;;
esac

echo "--model $model --effort $effort"
