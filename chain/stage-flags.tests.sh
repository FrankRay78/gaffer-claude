#!/usr/bin/env bash
#
# stage-flags.tests.sh — standalone test matrix for stage-flags.sh.
#
# The script turns a stage name into the --model and --effort flags a workflow passes to claude:
# the stage's row in the chain.json beside it, with the repository's .gaffer/chain.json as
# origin/main holds it read over it. Every case runs a copy of the script inside a sandbox checkout
# whose chain.json the case controls, from a throwaway git repository whose origin/main is
# a local ref, so nothing reaches a remote. The last group checks this repository's own chain.json
# and workflows: every stage a workflow looks up resolves, the chain's file gives every stage
# a model and an effort, and nothing else names a model or an effort. It also checks that every file
# a workflow or stats template names in its clone of gaffer, or reads from main, exists, and that a
# workflow loads the plugin from a plugin folder. Exits non-zero on any failure.
#
#   Usage:  bash chain/stage-flags.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

# The sandbox checkout: this script's copy, beside a chain.json each case can rewrite.
SANDBOX="$SB/sandbox"
mkdir -p "$SANDBOX/chain"
cp "$HERE/stage-flags.sh" "$SANDBOX/chain/stage-flags.sh"
LOOKUP="$SANDBOX/chain/stage-flags.sh"
CHAIN_ROWS='{"stages": {"review-pr": {"model": "p-review", "effort": "high"}, "review-followup": {"model": "p-followup", "effort": "medium"}, "confirmissue": {"model": "p-confirm", "effort": "low"}}}'
# chain_has <text> — the sandbox checkout's chain/chain.json, exactly <text>.
chain_has() { printf '%s' "$1" > "$SANDBOX/chain/chain.json"; }

pass=0; fail=0; cases=0; OUTPUT=; RC=
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

# new_case — a fresh repository with one commit and no origin/main yet, and the chain's own rows.
new_case() {
  cases=$((cases+1))
  REPO="$SB/case$cases"
  mkdir -p "$REPO"
  git -C "$REPO" init -q -b main
  git -C "$REPO" config user.name stage-flags-tests
  git -C "$REPO" config user.email stage-flags-tests@example.invalid
  git -C "$REPO" config commit.gpgsign false
  git -C "$REPO" commit -q --allow-empty -m init
  chain_has "$CHAIN_ROWS"
}
# main_bare — make the current commit origin/main, with no settings file on it.
main_bare() { git -C "$REPO" update-ref refs/remotes/origin/main HEAD; }
# main_has <json> — commit <json> as .gaffer/chain.json and make that commit origin/main.
main_has() {
  mkdir -p "$REPO/.gaffer"; printf '%s' "$1" > "$REPO/.gaffer/chain.json"
  git -C "$REPO" add .gaffer && git -C "$REPO" commit -q -m settings
  main_bare
}
# lookup <stage> — run the script in the case repository. OUTPUT is stdout and stderr together;
# STDOUT is stdout alone, from a second run.
lookup() {
  OUTPUT="$(cd "$REPO" && bash "$LOOKUP" "$@" 2>&1)"; RC=$?
  STDOUT="$(cd "$REPO" && bash "$LOOKUP" "$@" 2>/dev/null)"
}
refused() { [ "$RC" != 0 ] && [ -z "$STDOUT" ] && grep -qF "$1" <<<"$OUTPUT"; }

echo "A repository with no settings file runs on the chain's rows:"
new_case
main_bare
lookup review-pr
ok "a stage takes the chain's row" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-review --effort high" ]'
lookup confirmissue
ok "each stage its own" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-confirm --effort low" ]'
new_case
main_has '{"clone": "~/x", "writers": ["User:someone"]}'
lookup review-followup
ok "so does a settings file with no stages" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-followup --effort medium" ]'
new_case
main_has '{"clone": "~/x", "stats": {"repo": "o/stats", "lines": {"docs": ["**/*.md"]}}, "stages": {"review-pr": {"effort": "max"}}}'
lookup review-pr
ok "a stats entry beside the stages changes no stage's flags" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-review --effort max" ]'
new_case
main_bare
lookup deploy
ok "a stage chain.json does not name is refused as a typo, naming it" 'refused "deploy"'

echo "A stage the repository's settings file names:"
new_case
main_has '{"clone": "~/x", "stages": {"review-pr": {"model": "m-repo", "effort": "max"}, "confirmissue": {"model": "claude-x", "effort": "medium", "note": "kept"}}}'
lookup review-pr
ok "its row is read over the chain's" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model m-repo --effort max" ]'
lookup confirmissue
ok "each stage takes its own row, and a key the row adds is not the lookup's business" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model claude-x --effort medium" ]'
lookup review-followup
ok "a stage it has no row for takes the chain's" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-followup --effort medium" ]'
mkdir -p "$REPO/sub" && OUTPUT="$(cd "$REPO/sub" && bash "$LOOKUP" review-pr 2>&1)"; RC=$?
ok "run from a subdirectory, it still reads the repository's file" '[ "$RC" = 0 ] && [ "$OUTPUT" = "--model m-repo --effort max" ]'
new_case
main_has '{"stages": {"review-pr": {"effort": "low"}, "confirmissue": {"model": "m-repo"}}}'
lookup review-pr
# SCENARIO: one change moves every stage
ok "a row naming only an effort keeps the chain's model" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-review --effort low" ]'
lookup confirmissue
ok "and one naming only a model keeps the chain's effort" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model m-repo --effort low" ]'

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
new_case
main_bare
mkdir -p "$REPO/.gaffer"; printf '{"stages": {"review-pr": {"model": "m-head", "effort": "max"}}}' > "$REPO/.gaffer/chain.json"
git -C "$REPO" add .gaffer && git -C "$REPO" commit -q -m "a pull request adds the file"
lookup review-pr
ok "a pull request that adds the file, where main has none, changes nothing either" '[ "$RC" = 0 ] && [ "$STDOUT" = "--model p-review --effort high" ]'

echo "A row claude could not run on stops the workflow:"
new_case
main_bare
lookup
ok "no stage named at all fails" '[ "$RC" != 0 ] && [ -z "$STDOUT" ]'
for bad in \
  '{"stages": {"review-pr": {"model": ""}}}' \
  '{"stages": {"review-pr": {"model": 7}}}' \
  '{"stages": {"review-pr": {"model": null}}}' \
  '{"stages": {"review-pr": {"effort": "hgih"}}}' \
  '{"stages": {"review-pr": {"effort": 3}}}' \
  '{"stages": {"review-pr": {"effort": null}}}' \
  '{"stages": {"review-pr": "sonnet"}}' \
  '{"stages": {"review-pr": null}}' \
  '{"stages": {"deploy": {"model": "m", "effort": "low"}}}' \
  '{"stages": ["review-pr"]}' \
  '{"stages": false}' \
  '["not", "an", "object"]' \
  '{"stages": '
do
  new_case
  main_has "$bad"
  lookup review-pr
  ok "fails with no flags, naming main's file: $bad" 'refused ".gaffer/chain.json"'
done
new_case
main_has '{"stages": {"review-pr": {"effort": "hgih"}}}'
lookup review-pr
ok "a bad row's refusal names its stage" 'refused "stages.review-pr"'

echo "A chain whose own file is unusable stops the workflow:"
for bad in \
  '{"stages": {"review-pr": {"model": "p-review"}}}' \
  '{"stages": {"review-pr": {"model": "", "effort": "high"}}}' \
  '{"stages": ["review-pr"]}' \
  '{"stages": '
do
  new_case
  main_bare
  chain_has "$bad"
  lookup review-pr
  ok "fails with no flags, naming the chain's file: $bad" 'refused "chain/chain.json"'
done
new_case
main_bare
rm -f "$SANDBOX/chain/chain.json"
lookup review-pr
ok "and so does a checkout with no file" 'refused "chain/chain.json"'
# Checked whole, as chain.sh and the runner check it: a row chain.json leaves incomplete is refused
# whichever stage is looked up, and whatever the repository's row supplies.
new_case
main_bare
chain_has "$(jq -c 'del(.stages.confirmissue.effort)' <<<"$CHAIN_ROWS")"
lookup review-pr
ok "a chain row with no effort is refused even when another stage is looked up" 'refused "confirmissue"'
new_case
main_has '{"stages": {"review-pr": {"effort": "high"}}}'
chain_has "$(jq -c 'del(.stages["review-pr"].effort)' <<<"$CHAIN_ROWS")"
lookup review-pr
ok "and even when the repository's row supplies the field it lacks" 'refused "chain/chain.json"'

echo "A repository the lookup cannot read main from:"
new_case
mkdir -p "$REPO/.gaffer"; printf '{"stages": {"review-pr": {"model": "m-tree", "effort": "high"}}}' > "$REPO/.gaffer/chain.json"
git -C "$REPO" add .gaffer && git -C "$REPO" commit -q -m settings
lookup review-pr
ok "no origin/main fails, rather than read the checkout's copy or fall back to the chain's" 'refused "origin/main"'
OUTPUT="$(cd "$SB" && bash "$LOOKUP" review-pr 2>&1)"; RC=$?
ok "outside a git repository it fails" '[ "$RC" != 0 ] && ! grep -qF -- "--model" <<<"$OUTPUT"'

echo "This repository's chain file, workflows and scripts:"
CHAIN_FILE="$HERE/chain.json"
OUTPUT=$(jq -r '.stages | to_entries[] | select((.value | type) != "object" or ((.value.model | type) != "string" or (.value.model | length) == 0) or ((.value.effort | IN("low", "medium", "high", "xhigh", "max")) | not)) | .key' "$CHAIN_FILE" 2>&1); RC=$?
ok "the chain's chain.json gives every stage it names a model and an effort" '[ "$RC" = 0 ] && [ -z "$OUTPUT" ]'
for stage in build verify raise-pr pre-review review-pr; do
  OUTPUT=$stage; RC=
  ok "it names the chain's stage $stage" 'jq -e --arg s "$stage" ".stages | has(\$s)" "$CHAIN_FILE" >/dev/null'
done
for stage in reviewissue confirmissue; do
  OUTPUT=$stage; RC=
  ok "it offers $stage, for a repository's own issue workflows" 'jq -e --arg s "$stage" ".stages | has(\$s)" "$CHAIN_FILE" >/dev/null'
done
new_case
chain_has "$(cat "$CHAIN_FILE")"
main_has '{"stages": {"refresh-pr": {"effort": "low"}}}'
lookup build
ok "a settings file naming refresh-pr is refused as naming an unknown stage" 'refused "no such stage: refresh-pr"'
OUTPUT=reviewissue-refine; RC=
ok "it no longer offers reviewissue-refine, which names no command" '! jq -e ".stages | has(\"reviewissue-refine\")" "$CHAIN_FILE" >/dev/null'
# Every stage a workflow looks up, as the workflow names it on the lookup's command line,
# `$(bash …/stage-flags.sh <stage>)`.
looked_up=$(grep -ohE 'stage-flags\.sh"? [a-z][a-z-]*\)' "$ROOT"/.github/workflows/*.yml | awk '{print $NF}' | tr -d ')' | sort -u)
ok "at least one workflow looks its stage up" '[ -n "$looked_up" ]'
missing=
for stage in $looked_up; do
  jq -e --arg s "$stage" '.stages | has($s)' "$CHAIN_FILE" >/dev/null 2>&1 || missing="$missing $stage"
done
OUTPUT=$missing; RC=
ok "every stage a workflow looks up is one the chain's file names" '[ -z "$missing" ]'
OUTPUT=$(grep -nE -- '--model|--effort' "$ROOT"/.github/workflows/*.yml)
# SCENARIO: one change moves every stage
ok "no workflow names a model or an effort of its own" '[ -z "$OUTPUT" ]'
OUTPUT=$(grep -nwiE 'opus|sonnet|haiku|fable' $(git -C "$ROOT" ls-files 'chain/*.sh' 'plugin/scripts/*.sh' 'stats/*.sh' ':!*.tests.sh' | sed "s|^|$ROOT/|") "$ROOT"/.github/workflows/*.yml "$ROOT/.gaffer/chain.json")
ok "no script, workflow or repository setting names a model: the chain's file is the one place" '[ -z "$OUTPUT" ]'
clone='(RUNNER_TEMP/gaffer|\$\{\{ steps\.gaffer\.outputs\.dir \}\})/'
cloned=$(grep -ohE "$clone"'[^"` ]+' "$ROOT"/.github/workflows/*.yml "$ROOT"/stats/templates/*.yml | sed -E "s#^$clone##" | sort -u)
ok "at least one workflow runs a file from its clone of gaffer" '[ -n "$cloned" ]'
missing=
for path in $cloned; do
  [ -e "$ROOT/$path" ] || missing="$missing $path"
done
OUTPUT=$missing; RC=
ok "every file a workflow or template names in that clone exists" '[ -z "$missing" ]'
# Each folder of the clone a workflow hands claude as --plugin-dir; an empty entry is the clone's root.
loaded=$(grep -ohE -- '--plugin-dir \$\{\{ steps\.gaffer\.outputs\.dir \}\}[^ ]*' "$ROOT"/.github/workflows/*.yml | sed -E 's#^.*\}\}##' | sort -u)
ok "at least one workflow loads the plugin from its clone" 'grep -qF -- "--plugin-dir" "$ROOT"/.github/workflows/*.yml'
missing=
while IFS= read -r dir; do
  [ -f "$ROOT$dir/.claude-plugin/plugin.json" ] || missing="$missing ${dir:-/}"
done <<<"$loaded"
OUTPUT=$missing; RC=
ok "every folder a workflow loads as a plugin is one" '[ -z "$missing" ]'
shown=$(grep -ohE 'git show origin/main:[^ "$<]+' "$ROOT"/.github/workflows/*.yml | sed 's/^.*://' | sort -u)
ok "at least one workflow reads a file of gaffer from main by path" '[ -n "$shown" ]'
missing=
for path in $shown; do
  [ -f "$ROOT/$path" ] || missing="$missing $path"
done
OUTPUT=$missing; RC=
ok "every file a workflow reads from main by path exists" '[ -z "$missing" ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
