#!/usr/bin/env bash
#
# stage-flags.sh — print the claude flags for one unattended stage, from the repository's
# .gaffer/chain.json as origin/main holds it.
#
#   Usage:  stage-flags.sh <stage>      prints e.g. `--model sonnet --effort high`
#
# Run inside the repository whose settings file names the stage: a workflow runs it from its
# checkout, with origin/main fetched. The file is the one docs/chain.md → *The settings file*
# describes, and `stages.<stage>` is the row read. Main's copy is read, never the checkout's, so a
# pull request cannot change the model or effort of a workflow its own push starts.
#
# A workflow stage has no default. A stage with no row, a row without a non-empty model and an
# effort claude accepts, a file main does not hold, or no origin/main fails with nothing on stdout,
# so a workflow stops before claude starts rather than run on whatever the default happens to be.
# Tests: stage-flags.tests.sh beside this file.

set -uo pipefail

FILE=.gaffer/chain.json
stage=${1:-}
[ -n "$stage" ] || { echo "usage: stage-flags.sh <stage>" >&2; exit 2; }

fail() { echo "stage-flags: $1" >&2; exit 1; }

git rev-parse --verify -q 'origin/main^{commit}' >/dev/null 2>&1 \
  || fail "origin/main is not in this checkout, so stage '$stage' cannot be read from main's $FILE"
settings=$(git show "origin/main:$FILE" 2>/dev/null) \
  || fail "origin/main has no $FILE, so stage '$stage' has no model or effort"

row=$(jq -c --arg s "$stage" 'if type == "object" and ((.stages // {}) | type) == "object" then .stages[$s] else error("x") end' <<<"$settings" 2>/dev/null) \
  || fail "main's $FILE is not a JSON object with \"stages\" as an object"
[ "$row" != null ] || fail "main's $FILE has no stages.$stage row; a workflow stage has no default"

model=$(jq -r 'if type == "object" and (.model | type) == "string" and (.model | length) > 0 then .model else error("x") end' <<<"$row" 2>/dev/null) \
  || fail "in main's $FILE, stages.$stage.model is not a non-empty string"
effort=$(jq -r 'if (.effort | type) == "string" then .effort else error("x") end' <<<"$row" 2>/dev/null) \
  || fail "in main's $FILE, stages.$stage.effort is not a string"
case "$effort" in low|medium|high|xhigh|max) ;; *)
  fail "in main's $FILE, stages.$stage.effort is '$effort', not one of low, medium, high, xhigh, max" ;;
esac

echo "--model $model --effort $effort"
