#!/usr/bin/env bash
#
# chain.sh — carry one issue from a clean main to an open pull request, unattended, or run part of
# that (--from, --only).
#
# Runs the plugin's /gaffer:build, /gaffer:verify, /gaffer:raise-pr --draft and /gaffer:pre-review,
# each as its own headless `claude -p` process, starting a stage only after
# the previous one reported its own success verdict at the end of its report. The plugin is loaded from this script's own
# checkout — plugin/ beside this directory — never from whatever copy
# happens to be installed on the machine, so the stage commands always come from the same commit
# as the script reading their verdicts. Every stage starts a fresh session and inherits no
# context. The first stage that fails — a failure verdict, a verdict the chain cannot read, a
# non-zero exit, or a stall past its time limit — stops the run, and the closing line names the
# stage, its position and the reason.
#
# With --base <branch> the issue is built on that branch instead, and the pull request is stacked
# on it; the run still starts from main. With "stack": true in the settings file and no --base,
# the branch is the one the plugin's scripts/stack.sh picks from the open pull requests. A pull
# request so stacked is, once pre-review has succeeded, linked as a GitHub stack, or, where
# its base has merged meanwhile, given the commands that rebase it.
#
# With --from <stage> the run starts at that stage and goes on to the last; with --only <stage> it
# runs that stage alone. A run that starts after build takes no issue, runs on the branch checked
# out, whose tree must be clean, and is on the base that branch records, whatever "stack" says. A
# run that does not go from build to pre-review is a partial one, refused before any stage where it
# could not work or could not end with a pull request to keep its records under (docs/chain.md →
# Starting from a stage).
#
# WHY. Typed by hand, the chain spends most of its wall-clock waiting for someone to read one
# stage's report and start the next. The ordering is enforced here, outside the model, so no
# stage of a run starts after one that failed.
#
# One failure is told apart from the rest: a stage the account's own Claude usage limit cut off,
# which is not a fault in the issue and needs no diagnosis. It is recognised from the reply's
# typed error field alone, the closing line names the limit and quotes the reply's reset wording,
# and the chain exits 75 rather than 1 so a runner can tell that stop from every other one
# without reading the prose.
#
# WHAT IT COSTS. A full run spends substantial model time — the better part of an hour — and its
# raise-pr stage opens a real pull request as a draft; the pre-review stage pushes a fix to it
# and marks it ready. The deliberate human act is starting the chain.
# The chain itself never resets, cleans, stashes, checks out or pushes, and
# writes no file in the repository; the branch and working tree are always exactly as the last
# stage left them, unless a stalled stage left background work of its own still running (see the
# time-limit note below). Its own writes are the record dispatch (see RECORDS) and, on a stacked
# run, what stack.sh does to the finished pull request (above).
#
# RECORDS. Each stage's reply carries the tokens and API cost of its run, and the verify and
# pre-review verdicts their findings counts. Where there is a pull request to keep them under — the
# one raise-pr's verdict named, or in a partial run the branch's open one as the chain itself reads
# it — every stage that started gets a record, naming its model and effort and one identifier the
# run's records share — its cost unknown where its reply carried no figures — and the chain sends
# them, through stats/pr-record.sh, once, after the last stage that ran, success or failure, to the
# gaffer-record.yml of the stats repository main's .gaffer/chain.json names as stats.repo. Where it
# names none, nothing is recorded. The Raise PR record carries the pull request's title. The
# verdict's URL is a model's, so records are sent only for a pull request confirmed as the
# checked-out branch's on origin's repository, and not at all when a full run's pre-review names
# another one.
# Records not sent, or a dispatch refused, are reported in one line and change no outcome.
#
# PERMISSIONS. By default each stage runs under the repository's own permission rules, with the
# checkout's plugin/ added as a working directory (--add-dir), and a headless session denies
# anything neither allows — without prompting, so a stage can carry on degraded and still report
# success. `--skip-permissions` runs every stage with
# --dangerously-skip-permissions instead: nothing is denied, including a write anywhere on the
# machine, so it is an opt-in for a dedicated clone on a machine set aside for the runner, and
# docs/chain.md says what it exposes. `"skip_permissions": true` in the settings file does the same,
# and the option cannot switch it off. Nothing here passes it unasked.
#
# Prerequisites: git, claude, gh, jq and timeout on PATH; claude and gh signed in; a clean main
# in the repository the chain is started from, or for a run that starts after build a clean tree on
# the branch it is to run on. The tools being on PATH and the starting point are checked before the
# first stage starts, so a missing one names itself; sign-in is not checked.
# Tests: chain.tests.sh beside this file.
#
# SETTINGS. Each stage's `model` and `effort` is its row in chain.json beside this file,
# which names every stage there is and gives each both. The target repository may carry
# .gaffer/chain.json (docs/chain.md), or `--settings <file>` names another; a row there is read
# over that one field by field, and a run with neither runs on the rows of chain.json alone. Of the
# repository's file the chain reads three keys: `stages` — rows for the stages a workflow starts sit
# there too, for stage-flags.sh, and change nothing here — `skip_permissions` (see PERMISSIONS)
# and `stack` (above). A run that starts after build reads a committed .gaffer/chain.json as local
# main holds it (docs/chain.md → Starting from a stage). It refuses a file that still names
# `pre_review`, the opt-in that made the pre-review stage optional: every full run now includes it,
# and a file that says otherwise is one whose author expects something else.
# THE ISSUE is named however the repository's tracker names it, and is handed to the stages as
# typed: this script never looks it up, and reads it only to keep the issue's own pull request
# from being chosen as its base. Reading it is an operation of the tracker skill
# (plugin/skills/tracker/SKILL.md, which every stage command loads), so the build stage's first read of
# the issue is what stops a reference the tracker does not recognise, before anything changes.
# Overrides: CHAIN_MODEL replaces every stage's model; the effort stays as configured.
# CHAIN_STAGE_TIMEOUT (seconds) replaces every stage's time limit.

# No -e: the `reply=$(...); rc=$?` dispatch below depends on a non-zero claude not killing the
# script, so the stage can be reported by name instead of the run dying silently.
set -uo pipefail

CHAIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The checkout this script is part of, and its plugin root, which --plugin-dir loads the stages from.
CHECKOUT="$(cd "$CHAIN_DIR/.." && pwd)"
PLUGIN_ROOT="$CHECKOUT/plugin"
PR_RECORD="$CHECKOUT/stats/pr-record.sh"

# Per-stage time limits in seconds, conservative until tuned from real runs.
BUILD_LIMIT=${CHAIN_STAGE_TIMEOUT:-7200}
# 7200s (2h), sized from a measured run: on a branch of about 2,400 added lines, /gaffer:verify's review
# and its fixes took about 40 minutes from start to commit. The limit is the stage's only stall
# detector, so the headroom is deliberately about three times that and no more.
VERIFY_LIMIT=${CHAIN_STAGE_TIMEOUT:-7200}
RAISE_PR_LIMIT=${CHAIN_STAGE_TIMEOUT:-1800}
# The pre-review is a review followed by one fix pass, the shape verify has, so it takes verify's
# limit until a measured run says otherwise.
PRE_REVIEW_LIMIT=${CHAIN_STAGE_TIMEOUT:-7200}

# The chain's own settings: every stage's model and effort, and so the list of stages there are.
CHAIN_SETTINGS="$CHAIN_DIR/chain.json"

# The chain's own exit code for a stage the account's usage limit cut off, so a runner can tell
# that stop from every other failure without parsing the closing line's prose. 75 is sysexits'
# EX_TEMPFAIL — the failure that clears on its own — and collides with none of the codes the chain
# already reports: timeout's 124, the shell's 125-127, and 137 for a stage killed by SIGKILL.
USAGE_LIMIT_EXIT=75
# And for a fault in the chain's own configuration — a settings file that cannot be read, a
# checkout that is not a plugin, or a CHAIN_STAGE_TIMEOUT it cannot use: the fault is not in the issue being built, so a runner must not
# park the issue for it. 78 is sysexits' EX_CONFIG.
CONFIG_EXIT=78

usage() {
  echo "usage: chain.sh [--dry-run] [--skip-permissions] [--settings <file>] [--base <branch>] [--from <stage> | --only <stage>] <issue>" >&2
  echo "  <issue>: one issue, as the repository's tracker names it; it is handed to the stages as typed; none where the run starts after build" >&2
  echo "  --from <stage>: start at build, verify, raise-pr or pre-review and run every stage after it; after build, on the branch checked out" >&2
  echo "  --only <stage>: run that stage alone" >&2
  echo "  --base <branch>: build the issue on this branch, as origin holds it, instead of main or the branch the stack setting picks" >&2
  echo "  --dry-run: list the stages that would run, and run nothing" >&2
  echo "  --skip-permissions: run every stage with --dangerously-skip-permissions (see docs/chain.md)" >&2
  echo "  --settings <file>: the settings file read over the chain's for stage models, and for skip_permissions and stack (default .gaffer/chain.json, if present)" >&2
}

dry_run=0
skip_permissions=0
settings_file=
settings_named=0
base=
from=
only=
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1; shift ;;
    --skip-permissions) skip_permissions=1; shift ;;
    --settings) [ $# -ge 2 ] || { usage; exit 1; }; settings_file=$2; settings_named=1; shift 2 ;;
    # The value becomes words of the build stage's prompt, so it must be one, and not an option.
    # Whether origin has the branch is the build stage's to check.
    --base) case ${2-} in ''|-*|*[[:space:]]*) usage; exit 1 ;; esac; base=$2; shift 2 ;;
    --from) case ${2-} in ''|-*) usage; exit 1 ;; esac; from=$2; shift 2 ;;
    --only) case ${2-} in ''|-*) usage; exit 1 ;; esac; only=$2; shift 2 ;;
    --*) usage; exit 1 ;;
    *) break ;;
  esac
done

refused() {
  echo "chain: refused — $1; no stage was started."
  exit 1
}

# The stages this run takes, by position in the full chain, which is the position a partial run
# reports too: $first to $last.
[ -z "$from" ] || [ -z "$only" ] || refused "--from and --only cannot be combined"
first=1
last=4
named=${from:-$only}
case $named in
  ''|build) ;;
  verify) first=2 ;;
  raise-pr) first=3 ;;
  pre-review) first=4 ;;
  *) refused "no such stage: $named (the stages are build, verify, raise-pr and pre-review)" ;;
esac
if [ -n "$only" ]; then last=$first; fi
partial=0
if [ "$first" -gt 1 ] || [ "$last" -lt 4 ]; then partial=1; fi
runs() { [ "$1" -ge "$first" ] && [ "$1" -le "$last" ]; }

issue=
if runs 1; then
  if [ -n "$named" ] && [ -z "${1-}" ]; then refused "a run that starts at build needs an issue"; fi
  if [ $# -ne 1 ] || [ -z "$1" ]; then usage; exit 1; fi
  issue=$1
else
  [ $# -eq 0 ] || refused "a run that starts after build takes no issue"
  [ -z "$base" ] || refused "a run that starts after build takes no --base: it is on the base the branch records"
fi

config_refused() {
  echo "chain: refused — $1; no stage was started." >&2
  exit "$CONFIG_EXIT"
}

# A run that starts after build has the issue's branch checked out, so a committed
# .gaffer/chain.json is read as local main holds it, which is what a full run reads.
from_main=0
if [ "$settings_named" = 0 ]; then
  if ! runs 1 && { git ls-files --error-unmatch .gaffer/chain.json || git cat-file -e refs/heads/main:./.gaffer/chain.json; } >/dev/null 2>&1; then
    git rev-parse -q --verify refs/heads/main >/dev/null 2>&1 \
      || config_refused "there is no local main to read the committed .gaffer/chain.json from"
    if git cat-file -e refs/heads/main:./.gaffer/chain.json 2>/dev/null; then from_main=1; settings_file="main's .gaffer/chain.json"; fi
  elif [ -f .gaffer/chain.json ]; then
    settings_file=.gaffer/chain.json
  fi
fi

# jq reads the settings; without it a file would be blamed for a tool that is not installed.
command -v jq >/dev/null 2>&1 || refused "jq is not on PATH"

# The checkout this script sits in must hold the plugin, or --plugin-dir would load nothing and the
# first stage would fail on an unknown command after a session had been spent, blaming the issue.
[ -f "$PLUGIN_ROOT/.claude-plugin/plugin.json" ] \
  || config_refused "$PLUGIN_ROOT is not a plugin checkout (no .claude-plugin/plugin.json), so the stages cannot be loaded from it"
# shellcheck source=verdict.sh
source "$CHAIN_DIR/verdict.sh" || config_refused "$CHAIN_DIR/verdict.sh could not be loaded"
# shellcheck source=../plugin/scripts/origin.sh
source "$PLUGIN_ROOT/scripts/origin.sh" || config_refused "$PLUGIN_ROOT/scripts/origin.sh could not be loaded"

# THE CHAIN'S STAGE ROWS, checked whole: every stage it names has a model and an effort, since
# a repository may leave any of them to it. Its names are the stages there are: one in the
# repository's file that it does not name is a typo, refused, since it would otherwise be a row
# that never reaches the stage it was meant for.
CHAIN_STAGES=$(jq -e 'if type == "object" and (.stages | type) == "object" then .stages else error("x") end' "$CHAIN_SETTINGS" 2>/dev/null) \
  || config_refused "the chain's $CHAIN_SETTINGS is missing, or not a JSON object with \"stages\" as an object"
incomplete=$(jq -r 'to_entries[] | select((.value | type) != "object" or (.value.model | type) != "string" or (.value.model | length) == 0 or ((.value.effort | IN("low", "medium", "high", "xhigh", "max")) | not)) | .key' <<<"$CHAIN_STAGES" | paste -sd' ')
[ -z "$incomplete" ] || config_refused "the chain's $CHAIN_SETTINGS does not give these stages a model and an effort: $incomplete"
for stage in build verify raise-pr pre-review; do
  jq -e --arg s "$stage" 'has($s)' <<<"$CHAIN_STAGES" >/dev/null || config_refused "the chain's $CHAIN_SETTINGS has no stages.$stage row"
done

# The repository's file, when there is one. A file that cannot be read at all, or that names
# `pre_review`, is refused before report mode, so a dry run refuses what a real run would. So is a
# `skip_permissions` that is not true, false or null, which is read here so the dry run reports the
# permissions a real run would use, and a `stack` that is neither true nor false.
REPO_STAGES='{}'
STACK=false
settings_shown="$CHAIN_SETTINGS"
if [ -n "$settings_file" ]; then
  settings_shown="$settings_file, over $CHAIN_SETTINGS"
  if [ "$from_main" = 1 ]; then
    settings_json=$(git show refs/heads/main:./.gaffer/chain.json) || config_refused "the settings file $settings_file could not be read"
  else
    [ -f "$settings_file" ] || config_refused "the settings file $settings_file does not exist"
    settings_json=$(cat "$settings_file" 2>/dev/null) || config_refused "the settings file $settings_file is not a JSON object"
  fi
  jq -e 'type == "object"' <<<"$settings_json" >/dev/null 2>&1 \
    || config_refused "the settings file $settings_file is not a JSON object"
  if jq -e 'has("pre_review")' <<<"$settings_json" >/dev/null; then
    config_refused "in $settings_file, pre_review is a setting that no longer exists: every chain run includes the pre-review, so remove the key"
  fi
  file_skip=$(jq -r 'if .skip_permissions == null then false elif (.skip_permissions | type) == "boolean" then .skip_permissions else error("x") end' <<<"$settings_json" 2>/dev/null) \
    || config_refused "in $settings_file, skip_permissions is not true or false"
  [ "$file_skip" != true ] || skip_permissions=1
  STACK=$(jq -r 'if has("stack") | not then false elif (.stack | type) == "boolean" then .stack else error("x") end' <<<"$settings_json" 2>/dev/null) \
    || config_refused "in $settings_file, stack is not true or false"
  REPO_STAGES=$(jq -e 'if .stages == null then {} elif (.stages | type) == "object" then .stages else error("x") end' <<<"$settings_json" 2>/dev/null) \
    || config_refused "in $settings_file, \"stages\" is not an object"
  unknown=$(jq -r --argjson p "$CHAIN_STAGES" 'keys - ($p | keys) | .[]' <<<"$REPO_STAGES" | paste -sd' ')
  [ -z "$unknown" ] || config_refused "in $settings_file, \"stages\" names no such stage: $unknown"
fi

# stage_model_effort <stage> — the stage's model and effort, space-separated, CHAIN_MODEL over the
# model: the chain's row with the repository's read over it field by field. Read for every stage
# before any starts, so a stage the file misdescribes stops the run with nothing done, a stage that
# rewrites the file cannot change a later stage's model, and a dry run names each stage's model. A
# field that is not a string, or an effort claude would refuse, stops the run here rather than
# surfacing as a launch failure blamed on the stage.
stage_model_effort() {
  local stage=$1 row model effort
  row=$(jq -c --arg s "$stage" --argjson r "$REPO_STAGES" '
    if ($r | has($s)) | not then .[$s]
    elif ($r[$s] | type) == "object" then .[$s] * $r[$s]
    else $r[$s] end' <<<"$CHAIN_STAGES")
  model=$(jq -r 'if type == "object" and (.model | type) == "string" and (.model | length) > 0 then .model else error("x") end' <<<"$row" 2>/dev/null) \
    || config_refused "in $settings_shown, stages.$stage has no model that is a non-empty string"
  effort=$(jq -r 'if (.effort | type) == "string" then .effort else error("x") end' <<<"$row" 2>/dev/null) \
    || config_refused "in $settings_shown, stages.$stage.effort is not a string"
  case "$effort" in low|medium|high|xhigh|max) ;; *)
    config_refused "in $settings_shown, stages.$stage.effort is '$effort', not one of low, medium, high, xhigh, max" ;;
  esac
  echo "${CHAIN_MODEL:-$model} $effort"
}
BUILD_MODEL_EFFORT=$(stage_model_effort build) || exit "$CONFIG_EXIT"
VERIFY_MODEL_EFFORT=$(stage_model_effort verify) || exit "$CONFIG_EXIT"
RAISE_PR_MODEL_EFFORT=$(stage_model_effort raise-pr) || exit "$CONFIG_EXIT"
PRE_REVIEW_MODEL_EFFORT=$(stage_model_effort pre-review) || exit "$CONFIG_EXIT"

STAGE_COUNT=4
# choose_base — with the stack setting on and no --base, settle $base from the open pull
# requests, and never by guess; then write the build stage's prompt. Only the build stage is told
# the base: it records it on the branch it creates, and the later stages read it from there.
choose_base() {
  if [ -z "$base" ] && [ "$STACK" = true ]; then
    base=$(bash "$PLUGIN_ROOT/scripts/stack.sh" pick "$issue" </dev/null) || {
      echo "chain: refused — the open pull requests could not be read, so no base was chosen; no stage was started."
      exit 1
    }
  fi
  BUILD_PROMPT="/gaffer:build $issue"
  if [ -n "$base" ] && [ "$base" != main ]; then BUILD_PROMPT="$BUILD_PROMPT --base $base"; fi
}
RAISE_PR_PROMPT="/gaffer:raise-pr --draft${issue:+ $issue}"

# Report mode reaches no claude command and writes nothing. It reaches gh only where the stack
# setting has a base to read, and git for that and, in a run that starts after build, for main's
# settings. It checks nothing a partial run would be refused for beyond its command line and settings.
if [ "$dry_run" = 1 ]; then
  if runs 1; then choose_base; fi
  echo "chain: dry run${issue:+ for issue $issue} — nothing will be run"
  shown() { local m e; read -r m e <<<"$1"; echo "($m, $e)"; }
  if runs 1; then echo "  1. build: $BUILD_PROMPT $(shown "$BUILD_MODEL_EFFORT")"; fi
  if runs 2; then echo "  2. verify: /gaffer:verify $(shown "$VERIFY_MODEL_EFFORT")"; fi
  if runs 3; then echo "  3. raise-pr: $RAISE_PR_PROMPT $(shown "$RAISE_PR_MODEL_EFFORT")"; fi
  if runs 4; then echo "  4. pre-review: /gaffer:pre-review $(shown "$PRE_REVIEW_MODEL_EFFORT")"; fi
  if runs 1; then echo "  base: ${base:-main}"; else echo "  base: the one the branch records, or main"; fi
  echo "  plugin: $PLUGIN_ROOT"
  echo "  settings: $settings_shown"
  if [ "$skip_permissions" = 1 ]; then echo "  permissions: skipped"; else echo "  permissions: the repository's rules"; fi
  exit 0
fi

# An override that is not a whole number reaches `timeout` as a bad argument, which would surface
# as an unhelpful launch failure blamed on the stage. Reject it here, where the cause is obvious.
# Zero is a whole number and passes to `timeout` happily, where it means *no limit* — which
# silently removes the only stall detector any stage has, so a hung run is never reported at all.
# Tested for a non-empty value rather than through ${VAR:-0}, so an unset or empty override, which
# the limits above already treat as no override, is not read as a zero one.
if [ -n "${CHAIN_STAGE_TIMEOUT:-}" ]; then
  case "$CHAIN_STAGE_TIMEOUT" in *[!0-9]*)
    config_refused "CHAIN_STAGE_TIMEOUT must be a whole number of seconds; got '$CHAIN_STAGE_TIMEOUT'" ;;
  esac
  if [ "$CHAIN_STAGE_TIMEOUT" -eq 0 ]; then
    config_refused "CHAIN_STAGE_TIMEOUT=0 means no time limit, so a hung stage would never be reported"
  fi
fi

# Every tool the run depends on, named before an hour of model time is spent. Without this a
# missing jq reads as a stage with no verdict and a missing git as a clean tree on no branch —
# each blaming the model for a tool that was never installed. jq was checked above, before the
# settings were read.
for tool in git claude gh timeout; do
  command -v "$tool" >/dev/null 2>&1 || refused "$tool is not on PATH"
done

# HOW A STAGE'S VERDICT IS READ: BY POSITION. The verdict is whatever ENDS the report — the final
# non-blank line, or the fenced block that closes the report — and no other part of the report is
# read at all, so nothing the report quotes above it, in a code block, a list, a table or a
# quotation, can be taken for the stage's own decision. An earlier chain scanned the whole report
# for verdict-shaped prose, and that reading was wrong in both directions: a run was stopped at a
# build that had succeeded, over a failure verdict the report showed as RED evidence inside a code
# block; and, the dangerous direction, a failed verify whose report also carried a success-shaped
# phrase was read as a success and carried through to a real pull request. Every added pattern
# brought its own exceptions, and dropping fenced blocks before the scan was tried and reverted
# because an unclosed fence hid correctly written verdicts. Position cannot be faked by anything
# the report quotes, and it removes pattern tolerance instead of adding to it.
#
# WHAT IT READS THERE: one JSON object, the verdict plugin/contracts/verdict-schema.md states — a schema
# version, an outcome, and that outcome's payload. The version is checked before anything else is
# read, and one this script does not know stops the run naming it, so a verdict the chain cannot
# read is never guessed at. Fields it does not know are ignored, so a prompt can add to the verdict
# without a change here. The text verdict this replaced (`READY branch=…` and its kin) is prose to
# this script and is reported as no verdict: the prompts and the chain changed together.
#
# The one tolerance kept is decoration AROUND the object, because the verdict is written by a model
# and prompts asking for a bare line do not always get one: one leading heading, blockquote, bullet
# or numbered-item marker — one, not a stack of them — a run of `*`, `_` or backticks wrapping the
# line, an indent of up to three spaces, and a code fence around the object when that fence closes
# the report. A verified branch was once parked over a heading and backticks on a text verdict.
# Anything else — a verdict buried mid-sentence, sharing its line with anything else, or followed by
# anything but blank lines — is not a JSON object, so it is no verdict, and the run stops saying so
# rather than guessing. That is the cheap direction to be wrong in: a false stop costs the rest of
# one run, a false success opens a pull request off unverified work.
#
# Two consequences of that last clause, both of which cost a false success on the text verdict this
# replaced: a success verdict that also carries a reason contradicts itself and is not a success —
# the JSON shape of `VERIFIED branch=x, FAILED reason=suite red`, the hedge that once passed the
# gate. And only up to three leading spaces are stripped, because four spaces or a tab open
# markdown's other kind of code block: stripping those indiscriminately let an indented block
# quoting a success verdict sit last and be read as the stage's own, which is precisely what
# position is meant to prevent. jq tolerates leading whitespace, so the bare line must open with
# the object's own brace once the three spaces are gone.

# The verdicts this script reads are written by the plugin's stage commands: build (ready), verify
# (verified), raise-pr (raised) and pre-review (pre-reviewed), and all four write failed. Their shape is the one
# plugin/contracts/verdict-schema.md states, and this is the one version of it this script reads. The commands
# and this script sit in one checkout, so a schema change lands in both in one commit.
VERDICT_SCHEMA=1

# raise-pr's and pre-review's payload: a bare pull request URL and nothing around it. The commonest failure at that
# stage — a pull request already open for the branch — reports an error whose text contains a
# perfectly good pull request URL, which is why the URL is read from the verdict's own field and
# never from the prose. A markdown autolink (`<…>`) or link (`[…](…)`) around it is not read, and
# raise-pr.md says so.
PR_URL='^https://github\.com/[^/[:space:]]+/[^/[:space:]]+/pull/[0-9]+$'

# verdict_string <field> — the verdict's <field> when it is a JSON string, and nothing otherwise, so
# a number, object or null in a field the chain reads is treated as that field missing.
verdict_string() {
  jq -r --arg f "$1" 'if (.[$f] | type) == "string" then .[$f] else empty end' <<<"$STAGE_VERDICT"
}

# stage_verdict <position> <name> <success outcome> — read $STAGE_VERDICT as the verdict, leaving the
# payload the stage reported in $STAGE_PAYLOAD, or stop the run with the reason the verdict gives or
# the reason it cannot be read. Every refusal that is not the stage's own reason, and not an unknown
# schema version, is reported as `no readable verdict` with what was wrong after the dash: the two
# send whoever reads the closing line to different places — the stage's own work, or the way it
# wrote its report. A verdict the chain cannot read is never retried and never guessed at.
stage_verdict() {
  local pos=$1 name=$2 success=$3 verdict_type schema outcome reason
  # One JSON object and nothing else: two objects, an array, a string, prose, the old text
  # verdict and an empty report all stop here. `jq -e` exits 4 on no input, which covers the empty
  # case without a test of its own.
  verdict_type=$(jq -e -r 'type' 2>/dev/null <<<"$STAGE_VERDICT") || verdict_type=''
  if [ "$verdict_type" != object ]; then
    fail "$pos" "$name" "no readable verdict — the report does not end with a JSON verdict"
  fi
  # The version before anything else, printed as the JSON it was written as, so a version written
  # as a string shows its quotes in the closing line rather than passing as the number it is not.
  schema=$(jq -r 'if .schema == null then empty else (.schema | tojson) end' <<<"$STAGE_VERDICT")
  if [ -z "$schema" ]; then
    fail "$pos" "$name" "no readable verdict — the JSON ending the report carries no schema version"
  fi
  if [ "$schema" != "$VERDICT_SCHEMA" ]; then
    fail "$pos" "$name" "the verdict has schema version $schema, which this chain does not read"
  fi
  outcome=$(verdict_string outcome)
  if [ -z "$outcome" ]; then
    fail "$pos" "$name" "no readable verdict — the verdict names no outcome"
  fi
  # Failure is read before success only so the stage's own reason is what the closing line
  # reports; the outcome is one string, so no ordering could read both.
  if [ "$outcome" = failed ]; then
    # The reason lands on the one closing line the runner reads, so a line break inside the JSON
    # string — legal, and a plausible thing to write — is flattened to a space with the rest of the
    # whitespace runs, rather than cutting the parked reason off at its first line.
    reason=$(verdict_string reason | tr -s '[:space:]' ' ' | sed -E -e 's/^ //' -e 's/ $//')
    # Only a reason the stage gave is kept for its record: the closing lines of any other failure
    # can quote the report, which a record never holds.
    STAGE_REASON[pos]=$reason
    # A failure with no reason is a malformed report, but the stage still failed. Say so, rather
    # than closing with a dangling dash that reads like the reason was lost in transit.
    fail "$pos" "$name" "${reason:-the stage reported a failure with no reason}"
  fi
  if [ "$outcome" != "$success" ]; then
    # Printed as the JSON it was written as, as the version is: the raw string can carry a line
    # break, and a second line shaped like a closing line would be what the runner parks on.
    fail "$pos" "$name" "no readable verdict — the verdict's outcome is $(jq -r '.outcome | tojson' <<<"$STAGE_VERDICT"), not \"$success\" or \"failed\""
  fi
  if [ "$(jq -r 'has("reason")' <<<"$STAGE_VERDICT")" = true ]; then
    fail "$pos" "$name" "no readable verdict — a $success verdict that also carries a reason contradicts itself"
  fi
  # The payload, and its shape. An empty or missing one is a truncated report, not a verified
  # branch or an opened pull request, and must not read as a verdict for whatever the reader assumes.
  case $success in
    raised|pre-reviewed)
      STAGE_PAYLOAD=$(verdict_string pr)
      [[ $STAGE_PAYLOAD =~ $PR_URL ]] \
        || fail "$pos" "$name" "no readable verdict — the $success verdict names no pull request URL" ;;
    *)
      STAGE_PAYLOAD=$(verdict_string branch)
      [[ $STAGE_PAYLOAD =~ ^[^[:space:]]+$ ]] \
        || fail "$pos" "$name" "no readable verdict — the $success verdict names no branch" ;;
  esac
}

# usage_limit_reason <reply> — the reason line for a stage the account's usage limit stopped, or
# nothing (and a non-zero return) when the reply does not say one did.
#
# Read from the reply's typed `api_error` field ALONE, never from the report text. claude sets it
# to usage_limit_reached only when the account's own limit — a session, weekly or per-model plan
# limit, or a spend cap — refused the request, and no other refusal sharing its rate_limit error
# sets it. The text is the wrong source for the same reason the verdict is read by position: a
# report may quote a limit message it merely read about, and such a report must not be mistaken
# for a limit stop.
#
# claude writes the reply and exits non-zero on an API error, so this is read before the exit code
# is dispatched on; a reply that is absent, not JSON, or carries no such field leaves every other
# failure reported exactly as before.
usage_limit_reason() {
  local detail
  [ "$(jq -r '.api_error // empty' 2>/dev/null <<<"$1")" = usage_limit_reached ] || return 1
  # The limit's own message, quoted verbatim and not converted: it carries the reset time in the
  # reader's own timezone ("You've hit your session limit · resets 3:20pm (Europe/Berlin)"), and
  # nothing else in a result reply does — the typed error's reset field rides on the assistant
  # message, not on the result object the chain reads. Its last non-blank line only, because the
  # closing line is one line and a multi-line reason would break the runner's reading of it.
  #
  # The carriage returns go through `tr`, not the `sed` below, and must stay there: BSD sed reads
  # `s/\r$//` as a literal `r`, so on macOS it would eat the message's last character — quoting a
  # reset time one digit short. The trailing-space strip looks like it covers \r on its own, and
  # does under GNU sed, which is exactly how the bug hides.
  detail=$(jq -r '.result // empty' 2>/dev/null <<<"$1" | tr -d '\r' | sed -e 's/[[:space:]]*$//' -e '/^$/d' | tail -n 1)
  if [ -n "$detail" ]; then
    echo "the Claude usage limit was reached — $detail"
  else
    echo "the Claude usage limit was reached; the reply gave no reset time"
  fi
}

# base_ref <branch> — the base <branch> is measured over (branch.<branch>.gafferBase; off main, else
# the run's base; else main), left in $over, and the ref that names it in $ref. A base other than main
# is read at the commit the branch was built on (gafferBaseCommit) while the branch holds it, and
# otherwise as origin's copy was last fetched: the local one may lag it.
base_ref() {
  local built_on
  over=$(git config --get "branch.$1.gafferBase" 2>/dev/null)
  [ "$1" = main ] || over=${over:-$base}
  over=${over:-main}
  ref=$over
  if [ "$over" != main ]; then
    ref="refs/remotes/origin/$over"
    built_on=$(git config --get "branch.$1.gafferBaseCommit" 2>/dev/null)
    if [ -n "$built_on" ] && git merge-base --is-ancestor "$built_on" HEAD 2>/dev/null; then ref=$built_on; fi
  fi
}

# branch_state — what a stopping run leaves behind: the commits the current branch holds over
# its base (base_ref), and whether the tree is dirty.
# Read-only, like everything else the chain does to the repository. Printed *before* fail()'s
# closing lines, not after, so the two closing lines stay the last thing in the output:
# chain.tests.sh reads them from the tail, and so does a person.
branch_state() {
  local branch over ref commits status
  if ! branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || [ -z "$branch" ]; then
    echo "chain: the branch state could not be read; git did not name a branch."
  else
    base_ref "$branch"
    if ! commits=$(git log "$ref..HEAD" --oneline 2>/dev/null); then
      echo "chain: the commits $branch holds over $over could not be read."
    elif [ -z "$commits" ]; then
      echo "chain: $branch holds no commits over $over."
    else
      echo "chain: $branch holds $(grep -c '' <<<"$commits") commit(s) over $over:"
      sed 's/^/  /' <<<"$commits"
    fi
  fi
  if ! status=$(git status --porcelain 2>/dev/null); then
    echo "chain: the working tree state could not be read."
  elif [ -z "$status" ]; then
    echo "chain: the working tree is clean."
  else
    echo "chain: the working tree has uncommitted changes ($(grep -c '' <<<"$status") path(s))."
  fi
}

# fail <position> <name> <reason> [exit code] — the branch state, the closing message, then stop,
# with 1 unless the caller names another code. Nothing is undone: the branch and working tree
# stay exactly as the failed stage left them, for diagnosis. The state lines exist because a
# stage killed at its time limit leaves no report at all, and a stage that stops part-way can
# leave commits or uncommitted edits behind — so the closing output has to say whether there is
# work on the branch before anyone continues it by hand.
fail() {
  STAGE_OUTCOME[$1]=failed
  report_records
  branch_state
  echo "chain: FAILED at [$1/$STAGE_COUNT] $2 — $3"
  if [ -n "${STAGE_SESSION:-}" ]; then
    echo "chain: no later stage ran; reopen that stage with \`claude --resume $STAGE_SESSION\`."
  else
    echo "chain: no later stage ran; no session id was captured, so reopen the most recent headless session in this repo with \`claude --resume\`."
  fi
  exit "${4:-1}"
}

# run_stage <position> <name> <prompt> <success outcome> <limit> <model and effort>
# Prints the stage's report, and leaves the report text in $STAGE_RESULT, the verdict text in
# $STAGE_VERDICT, the payload it carried in $STAGE_PAYLOAD and the session id in $STAGE_SESSION —
# globals: the caller reads the last stage's payload for the `chain: done` line, and fail() reads
# the session id to name the session to reopen. The success outcome is matched against the
# verdict's outcome field exactly, so neither another stage's success nor a word merely containing
# the outcome (`unverified`) is that verdict.
run_stage() {
  local pos=$1 name=$2 prompt=$3 success=$4 limit=$5 model effort
  read -r model effort <<<"$6"
  local reply rc reply_type is_error subtype started elapsed limit_reason
  # Cleared before the call, so a stage that fails before the parse below — a stall, a launch
  # failure, a reply that is not JSON — does not leave the previous stage's id in place and send
  # the reader to an already-finished session. Empty is the "no session id was captured" fallback.
  STAGE_SESSION=
  # Read before the stage runs: the record says when it ran and, for a stage that reviews, the
  # commit it started on.
  local at commit=
  at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  case $name in verify|pre-review) commit=$(git rev-parse HEAD 2>/dev/null) || commit= ;; esac
  echo "chain: [$pos/$STAGE_COUNT] $name — starting"
  # The prompt must be the positional straight after -p, and stdin must be redirected, or the
  # call stalls on the terminal. The prompt stays quoted because a variadic flag would otherwise
  # eat its second word as a separate positional.
  # A headless session waits only 10 minutes for its background subagents once its last turn
  # ends, then stops them and returns that turn's text as the report — /gaffer:verify's
  # code-simplifier has run past it, ending the stage on a progress message with no verdict. The
  # ceiling is lifted so a stage finishes its own work; the stage time limit stays the stall
  # detector. --plugin-dir loads this checkout's plugin/, so the /gaffer: command the prompt names
  # resolves to this checkout's copy whatever else is installed on the machine. --add-dir lets the
  # stage read the plugin's defaults, which sit outside the repository where a headless session is
  # otherwise refused; it takes several values, so no bare word may follow it. --verbose makes the
  # reply the whole session, whose init message is where the stage's record reads the model it ran on.
  local -a cmd=(claude -p "$prompt" --plugin-dir "$PLUGIN_ROOT" --add-dir "$PLUGIN_ROOT" --model "$model" --effort "$effort" --output-format json --verbose)
  [ "$skip_permissions" = 0 ] || cmd+=(--dangerously-skip-permissions)
  started=$SECONDS
  reply=$(CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 timeout --kill-after=60 "$limit" "${cmd[@]}" </dev/null)
  rc=$?
  elapsed=$((SECONDS - started))
  record_stage "$pos" "$name" "$reply" "$at" "$commit" "$model" "$effort"
  # record_stage keeps the whole session; everything below reads its result message alone.
  reply=$(result_message "$reply")
  # 124 is timeout's own report that the limit was reached. 137 is the stage killed by SIGKILL,
  # which `timeout --kill-after` also produces once its TERM has gone unheeded — so the elapsed
  # time, not the exit code, is what tells a stall from a kill that arrived from outside (an
  # out-of-memory kill is the real case). Calling that a stall sends whoever reads the closing line
  # hunting a hung stage that never existed, when what they need to look at is the machine. A stage
  # that exits 124 on its own account is still reported as a stall: telling that apart needs
  # --preserve-status, which is not worth it.
  if [ "$rc" = 137 ] && [ "$elapsed" -lt "$limit" ]; then
    fail "$pos" "$name" "killed (exit 137) after ${elapsed}s, before its ${limit}s time limit"
  fi
  # Before the exit code is dispatched on, because the limit's own exit code is an ordinary 1 and
  # would otherwise be reported as "claude exited with 1" — which is all a parked comment used to
  # say, and the reason the cause had to be dug out of the session transcript by hand.
  if limit_reason=$(usage_limit_reason "$reply"); then
    # The report and the session id, read here because this failure stops the run above the place
    # every other reply-bearing failure reads them. Without the report the limit's own message
    # reaches neither the output nor the log the parked comment points at, leaving only the one
    # line the reason could carry; without the session id the closing line claims no id was
    # captured, over a reply that carried one — and this is the failure whose session is most
    # worth reopening once the limit has reset.
    STAGE_RESULT=$(jq -r '.result // empty' 2>/dev/null <<<"$reply")
    STAGE_SESSION=$(jq -r '.session_id // empty' 2>/dev/null <<<"$reply")
    [ -n "$STAGE_RESULT" ] && printf '%s\n' "$STAGE_RESULT"
    fail "$pos" "$name" "$limit_reason" "$USAGE_LIMIT_EXIT"
  fi
  case $rc in
    0) ;;
    124|137) fail "$pos" "$name" "stalled — exceeded ${limit}s" ;;
    125|126|127) fail "$pos" "$name" "the stage could not be launched (exit $rc)" ;;
    *) fail "$pos" "$name" "claude exited with $rc" ;;
  esac
  # Parsed once, checking that it is JSON at all: a plain-text error from claude would otherwise
  # become an empty report and be misdiagnosed below as a stage that produced no verdict. `jq -e`
  # on `type` rather than on the document itself, so a reply of `null` or `false` — valid JSON,
  # which jq -e reports as a falsy last output — is not blamed on the parser. The type that same
  # parse printed is what the shape check below reads, so the reply is never parsed twice.
  if ! reply_type=$(jq -e -r 'type' 2>/dev/null <<<"$reply"); then
    printf '%s\n' "$reply" >&2
    fail "$pos" "$name" "reply was not JSON (raw reply above)"
  fi
  # Every field below is read off an object. A reply that is valid JSON but an array, a string or a
  # number yields nothing for any of them, which would otherwise surface as a stage that produced
  # no verdict — blaming the stage for a reply shape it never chose.
  if [ "$reply_type" != object ]; then
    printf '%s\n' "$reply" >&2
    fail "$pos" "$name" "reply was not a JSON object (raw reply above)"
  fi
  is_error=$(jq -r '.is_error // false' <<<"$reply")
  subtype=$(jq -r '.subtype // empty' <<<"$reply")
  STAGE_RESULT=$(jq -r '.result // empty' <<<"$reply")
  STAGE_SESSION=$(jq -r '.session_id // empty' <<<"$reply")
  [ -n "$STAGE_RESULT" ] && printf '%s\n' "$STAGE_RESULT"
  # claude reports an API error, an interrupted run or an exhausted turn limit inside the JSON
  # while still exiting 0. Without this the run dies at the verdict check instead, blaming the
  # stage for a missing token when in truth the stage never ran.
  if [ "$is_error" = true ]; then
    fail "$pos" "$name" "claude reported an error${subtype:+ ($subtype)} — ${STAGE_RESULT:-no detail}"
  fi
  # The verdict, read by position — see HOW A STAGE'S VERDICT IS READ above — and then as the JSON
  # it is. Anything but this stage's success outcome with its payload stops the run inside
  # stage_verdict, with the stage's own reason where it gave one.
  read_verdict "$STAGE_RESULT"
  stage_verdict "$pos" "$name" "$success"
  # The counts of an accepted success verdict alone: a failed one carries none. They are never
  # checked here, so a missing or unreadable field changes nothing about the stage.
  STAGE_FINDINGS[pos]=$(jq -c '.findings' <<<"$STAGE_VERDICT")
  echo "chain: [$pos/$STAGE_COUNT] $name — ok"
}

# The stages that started, by position: what each one's record is made from. Filled by run_stage
# and read by report_records.
STAGE_ROW=()
STAGE_AT=()
STAGE_COMMIT=()
STAGE_MODEL=()
STAGE_EFFORT=()
STAGE_FINDINGS=()
STAGE_OUTCOME=()
STAGE_REASON=()
COST_DIR=
raised_pr=
pr_title=
repo_name=

# record_stage <position> <name> <reply> <time> <commit> <model> <effort> — keep a started stage's
# reply. A reply that could not be kept gives a record whose cost has no figures.
record_stage() {
  local row
  case $2 in
    build) row=Build ;; verify) row=Verify ;; raise-pr) row='Raise PR' ;; pre-review) row=Pre-review ;;
    *) row=$2 ;;
  esac
  printf '%s' "$3" 2>/dev/null > "$COST_DIR/$1.json"
  STAGE_ROW[$1]=$row
  STAGE_AT[$1]=$4
  STAGE_COMMIT[$1]=$5
  STAGE_MODEL[$1]=$6
  STAGE_EFFORT[$1]=$7
}

# Set to why no record must be sent, where the run itself has found a reason: a full run's
# pre-review naming another pull request than raise-pr's leaves neither one trusted.
record_refusal=

# origin_repo — origin's repository under its current name, left in $ORIGIN_REPO. It is looked up
# rather than read from origin's URL, which still works after a rename or transfer but names the old
# repository. Returns 1 where there is no origin, 2 where it is not on GitHub and 3 where gh could
# not look it up.
origin_repo() {
  origin_named || return
  ORIGIN_REPO=$(gh repo view "$ORIGIN_NAMED" --json nameWithOwner --jq .nameWithOwner </dev/null 2>/dev/null)
  [ -n "$ORIGIN_REPO" ] || return 3
}

# read_branch_pr — the open pull request from $branch on $ORIGIN_REPO, left in $BRANCH_PR and the
# commit it is at in $BRANCH_PR_HEAD, both empty where there is none. A fork's pull request from a
# branch of the same name is not this branch's. Returns 1, the reason in $COST_DIR/pr-list.err,
# where GitHub could not be read.
BRANCH_PR=
BRANCH_PR_HEAD=
read_branch_pr() {
  local prs found
  prs=$(gh pr list --repo "$ORIGIN_REPO" --head "$branch" --state open --json number,url,headRefOid,isCrossRepository --limit 100 </dev/null 2>"$COST_DIR/pr-list.err") || return 1
  found=$(jq -r 'if type != "array" then error("not a list of pull requests") else . end
    | map(select(.isCrossRepository == false)) | max_by(.number) // empty | "\(.url) \(.headRefOid)"' <<<"$prs" 2>"$COST_DIR/pr-list.err") || return 1
  read -r BRANCH_PR BRANCH_PR_HEAD <<<"$found"
}

# check_partial — refuse a partial run that could not work, or could not end with a pull request to
# keep its records under, before anything is spent. Whether main names a stats repository is left in
# $STATS_REPO, and for a run that starts after build the branch's open pull request in $BRANCH_PR,
# and at a start at pre-review in $raised_pr too.
STATS_REPO=
check_partial() {
  local unread="whether the repository keeps records" over ref
  runs 1 || unread="$unread and whether $branch has an open pull request"
  origin_repo
  case $? in
    1) refused "$unread could not be read: this checkout has no origin remote" ;;
    2) refused "$unread could not be read: origin ($ORIGIN_URL) is not a GitHub repository" ;;
    3) refused "$unread could not be read: gh could not look up origin's repository, $ORIGIN_NAMED" ;;
  esac
  STATS_REPO=$(bash "$PR_RECORD" stats-repo "$ORIGIN_REPO" </dev/null 2>"$COST_DIR/stats-repo.err") \
    || refused "whether the repository keeps records could not be read: $(tr -s '[:space:]' ' ' <"$COST_DIR/stats-repo.err")"
  if ! runs 1; then
    read_branch_pr \
      || refused "whether $branch has an open pull request could not be read: $(tr -s '[:space:]' ' ' <"$COST_DIR/pr-list.err")"
  fi
  if [ "$first" = 4 ]; then
    [ -n "$BRANCH_PR" ] || refused "a run that starts at pre-review reviews a pull request, and $branch has no open pull request"
    [ "$BRANCH_PR_HEAD" = "$(git rev-parse HEAD)" ] \
      || refused "$branch and its pull request, $BRANCH_PR, are at different commits, as where commits are unpushed"
    raised_pr=$BRANCH_PR
  elif runs 3; then
    [ -z "$BRANCH_PR" ] || refused "$branch already has an open pull request, $BRANCH_PR, so raise-pr would fail"
    if [ -n "$STATS_REPO" ]; then
      base_ref "$branch"
      [ "$(git rev-list --count "$ref..HEAD" 2>/dev/null)" != 0 ] \
        || refused "the repository keeps records, and $branch has no commits over $over, so raise-pr would open no pull request to keep them under"
    fi
  elif [ -n "$STATS_REPO" ] && [ -z "$BRANCH_PR" ]; then
    refused "the repository keeps records, so the run needs an open pull request for its record to be kept, and it would not end with one"
  fi
}

# unconfirmed_pr <url> — prints why <url> is not confirmed as this run's pull request and returns 1,
# or prints nothing and returns 0 when it is. A full run's URL arrives through a model's verdict and
# the records are sent under the user's account, so records are sent only for a pull request on
# origin's repository, under its current name, that gh finds there for the checked-out branch. Every
# pull request call names that repository, because `gh`, left to choose, looks on the upstream of a
# fork clone. Where the URL is confirmed, the repository's name, as GitHub spells it,
# is left in $repo_name, and the branch's pull request title, as GitHub holds it, in $pr_title.
unconfirmed_pr() {
  local url=$1 pr_repo head_branch found branch_pr
  [[ $url =~ ^https://github\.com/([^[:space:]/]+/[^[:space:]/]+)/pull/[0-9]+$ ]] \
    || { echo "$url is not a pull request on a GitHub repository"; return 1; }
  pr_repo=${BASH_REMATCH[1]}
  origin_repo
  case $? in
    1) echo "this checkout has no origin remote, so $url could not be confirmed as this branch's"; return 1 ;;
    2) echo "origin ($ORIGIN_URL) is not a GitHub repository, so $url could not be confirmed as this branch's"; return 1 ;;
    3) echo "gh could not look up origin's repository, $ORIGIN_NAMED, so $url could not be confirmed as this branch's"; return 1 ;;
  esac
  [ "$(tr '[:upper:]' '[:lower:]' <<<"$pr_repo")" = "$(tr '[:upper:]' '[:lower:]' <<<"$ORIGIN_REPO")" ] \
    || { echo "$url is not on origin's repository, $ORIGIN_REPO"; return 1; }
  head_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
  [ -n "$head_branch" ] \
    || { echo "git could not name the checked-out branch, so $url could not be confirmed as this branch's"; return 1; }
  found=$(gh pr view "$head_branch" --repo "$ORIGIN_REPO" --json url,title </dev/null 2>/dev/null)
  branch_pr=$(jq -r '.url // empty' <<<"$found" 2>/dev/null)
  [ -n "$branch_pr" ] \
    || { echo "gh found no pull request on $ORIGIN_REPO for the checked-out branch, $head_branch, so $url could not be confirmed as this branch's"; return 1; }
  [ "$(tr '[:upper:]' '[:lower:]' <<<"$branch_pr")" = "$(tr '[:upper:]' '[:lower:]' <<<"$url")" ] \
    || { echo "the checked-out branch's pull request is $branch_pr, not $url"; return 1; }
  repo_name=$ORIGIN_REPO
  pr_title=$(jq -r '.title // empty' <<<"$found")
}

# make_records — a record file per started stage, each naming its effort and the model its reply
# shows it ran on, or failing that the one it was started with, their paths left in $RECORD_FILES.
# Fails where one could not be made.
make_records() {
  local pos file chain_run
  local -a findings reason title
  RECORD_FILES=()
  # Called once a run, so this is the one identifier its records share.
  chain_run=$(bash "$PR_RECORD" new-id </dev/null) || return 1
  for pos in "${!STAGE_ROW[@]}"; do
    case ${STAGE_ROW[pos]} in
      # `null` where no counts were read, which the record keeps as unreadable.
      Verify|Pre-review) findings=(--findings "${STAGE_FINDINGS[pos]:-null}") ;;
      *) findings=(--no-findings) ;;
    esac
    # A stage that did not fail succeeded: a run that stops later leaves the earlier stages' verdicts accepted.
    reason=()
    [ -z "${STAGE_REASON[pos]:-}" ] || reason=(--reason "${STAGE_REASON[pos]}")
    title=()
    [ "${STAGE_ROW[pos]}" != 'Raise PR' ] || title=(--title "$pr_title")
    file="$COST_DIR/record-$pos.json"
    bash "$PR_RECORD" make --run "${STAGE_ROW[pos]}" --result "$COST_DIR/$pos.json" \
      --at "${STAGE_AT[pos]}" --commit "${STAGE_COMMIT[pos]}" "${findings[@]}" \
      --model "${STAGE_MODEL[pos]}" --effort "${STAGE_EFFORT[pos]}" --chain-run-id "$chain_run" \
      --outcome "${STAGE_OUTCOME[pos]:-succeeded}" ${reason[@]+"${reason[@]}"} ${title[@]+"${title[@]}"} \
      </dev/null > "$file" || return 1
    RECORD_FILES+=("$file")
  done
}

# send_records <url> — ship this run's records for the pull request at <url> to the stats repository
# main's settings name, and print its name; print nothing where they name none; or print why they
# were not kept and return 1. An accepted dispatch is taken as kept: the chain does not wait for
# the stats repository's workflow, which fails its own run otherwise.
send_records() {
  local url=$1 repo number bundle why stats
  unconfirmed_pr "$url" || return 1
  repo=$repo_name number=${url##*/}
  bundle="$COST_DIR/bundle.json"
  if ! stats=$(bash "$PR_RECORD" stats-repo "$repo" </dev/null 2>"$COST_DIR/stats-repo.err"); then
    echo "main's .gaffer/chain.json in $repo did not say whether it names a stats repository: $(tr -s '[:space:]' ' ' <"$COST_DIR/stats-repo.err")"
    return 1
  fi
  [ -n "$stats" ] || return 0
  if ! make_records 2>"$COST_DIR/make.err"; then
    echo "a record naming each stage's model and effort could not be made: $(grep -m1 '^pr-record: ' "$COST_DIR/make.err")"
    return 1
  fi
  # To stderr: the caller reads stdout as the stats repository's name.
  grep '^warning: pr-record ' "$COST_DIR/make.err" >&2
  if ! bash "$PR_RECORD" bundle --repo "$repo" "$number" "${RECORD_FILES[@]}" </dev/null > "$bundle" 2>/dev/null; then
    echo "the record made is malformed"
    return 1
  fi
  if ! why=$(bash "$PR_RECORD" ship "$stats" "$bundle" 2>&1); then
    echo "the records were not shipped to $stats: $(tr -s '[:space:]' ' ' <<<"$why")"
    return 1
  fi
  echo "$stats"
}

# partial_run_pr — a partial run's records go under the branch's open pull request as the chain
# itself reads it, never as a verdict names it. Leaves that in $raised_pr, reading it now where the
# branch had none at the start, or prints why no records are sent and returns 1.
partial_run_pr() {
  if [ -z "$STATS_REPO" ]; then
    echo "chain: main's .gaffer/chain.json names no stats repository, so no records were sent."
    return 1
  fi
  if [ -z "$BRANCH_PR" ] && ! read_branch_pr; then
    echo "chain: the records were not kept — whether $branch has an open pull request could not be read: $(tr -s '[:space:]' ' ' <"$COST_DIR/pr-list.err")"
    return 1
  fi
  if [ -z "$BRANCH_PR" ]; then
    echo "chain: $branch has no open pull request, so no records were sent."
    return 1
  fi
  raised_pr=$BRANCH_PR
}

# report_records — send the records for the run's pull request, where there is one and it is
# confirmed as this run's (unconfirmed_pr), and say in one line what became of them. It is the one
# raise-pr's verdict named, or in a partial run the branch's (partial_run_pr). Called once, as the
# run ends, before the closing lines, which must stay last. Never changes the run's outcome.
report_records() {
  local why= sent_to=
  [ "${#STAGE_ROW[@]}" -gt 0 ] || return 0
  if [ "$partial" = 1 ] && ! partial_run_pr; then
    :
  elif [ -z "$raised_pr" ]; then
    echo "chain: raise-pr handed over no pull request, so no records were sent."
  else
    if [ -n "$record_refusal" ]; then why=$record_refusal
    elif ! sent_to=$(send_records "$raised_pr"); then why=${sent_to:-they could not be sent, for no reason given}
    fi
    if [ -n "$why" ]; then
      echo "chain: the records were not kept — $why."
    elif [ -z "$sent_to" ]; then
      echo "chain: main's .gaffer/chain.json names no stats repository, so no records were sent."
    else
      echo "chain: sent the records of $raised_pr to $sent_to."
    fi
  fi
  STAGE_ROW=()
}

# finish_stack <url> — the last word on a pull request stacked on $base, once every stage has
# succeeded. A base that has merged leaves it needing a rebase; otherwise it is linked
# onto the stack below it, last, so that no draft is linked. Neither changes the run's outcome.
finish_stack() {
  local note
  if ! note=$(bash "$PLUGIN_ROOT/scripts/stack.sh" settle "$1" </dev/null); then
    echo "chain: warning — settling $1 against $base failed, as above, so it was not linked as a GitHub stack; check its target and description."
  elif [ -n "$note" ]; then
    printf '%s\n' "$note"
  elif note=$(bash "$PLUGIN_ROOT/scripts/stack.sh" link "$1" 2>&1 </dev/null); then
    [ -z "$note" ] || printf '%s\n' "$note"
  else
    echo "chain: warning — $1 was not linked as a GitHub stack, so merging the pull request below it will not rebase it: $(tr -s '[:space:]' ' ' <<<"$note")"
  fi
}

# Only the starting point is checked here, and for a partial run what GitHub holds (check_partial):
# in a run of build, /gaffer:build checks the fetch, unpushed commits and the issue itself. git's
# own exit code is tested, so an unreadable repository says so rather than passing the clean-tree
# test on empty output and refusing on a blank branch name.
if ! tree_status=$(git status --porcelain 2>&1); then
  echo "chain: refused — git could not read this repository: $tree_status"
  exit 1
fi
[ -z "$tree_status" ] || refused "working tree is not clean"
if ! branch=$(git rev-parse --abbrev-ref HEAD 2>&1); then
  echo "chain: refused — git could not determine the current branch: $branch"
  exit 1
fi
if runs 1; then
  [ "$branch" = main ] || refused "$branch is checked out, not main"
else
  [ "$branch" != HEAD ] || refused "no branch is checked out"
  [ "$branch" != main ] || refused "main is checked out, and a run that starts after build runs on the issue's branch"
fi
# Outside the repository, so the working tree stays exactly as the stages leave it.
COST_DIR=$(mktemp -d) || refused "mktemp failed"
trap 'rm -rf "$COST_DIR"' EXIT

if [ "$partial" = 1 ]; then check_partial; fi
if runs 1; then
  choose_base
else
  # Exit 1 is a branch that records no base.
  base=$(git config --get "branch.$branch.gafferBase")
  [ $? -le 1 ] || refused "git could not read the base $branch records"
fi

if runs 1; then
  run_stage 1 build "$BUILD_PROMPT" ready "$BUILD_LIMIT" "$BUILD_MODEL_EFFORT"
  # A later stage reads an unrecorded base as main, and would open the pull request against it.
  if [ -n "$base" ] && [ "$base" != main ]; then
    built=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
    [ "$(git config --get "branch.$built.gafferBase" 2>/dev/null)" = "$base" ] ||
      fail 1 build "$built does not record $base as its base"
  fi
fi
if runs 2; then
  run_stage 2 verify /gaffer:verify verified "$VERIFY_LIMIT" "$VERIFY_MODEL_EFFORT"
fi
if runs 3; then
  run_stage 3 raise-pr "$RAISE_PR_PROMPT" raised "$RAISE_PR_LIMIT" "$RAISE_PR_MODEL_EFFORT"
  raised_pr=$STAGE_PAYLOAD
fi
# This stage reviews the branch's pull request with the repository's own review, fixes what that
# review confirms once, and marks a draft ready. A failure here leaves the pull request open — the
# chain never deletes or closes anything — and the runner says so.
if runs 4; then
  run_stage 4 pre-review /gaffer:pre-review pre-reviewed "$PRE_REVIEW_LIMIT" "$PRE_REVIEW_MODEL_EFFORT"
  # The pre-review works on the branch's pull request, found from the branch; a verdict naming
  # another one means it worked on something else.
  if [ "$STAGE_PAYLOAD" != "$raised_pr" ]; then
    if runs 3; then expected="the pull request raise-pr opened"; else expected="the branch's open pull request"; fi
    # A partial run's records never go by a verdict's URL (partial_run_pr), so they are still kept.
    [ "$partial" = 1 ] ||
      record_refusal="the pre-review named $STAGE_PAYLOAD and raise-pr $raised_pr, so neither is trusted with them"
    fail 4 pre-review "the pre-review verdict names $STAGE_PAYLOAD, not $expected ($raised_pr)"
  fi
  if [ -n "$base" ] && [ "$base" != main ]; then finish_stack "$raised_pr"; fi
fi
report_records
# The payload the last stage's verdict was accepted on: a branch, or a pull request URL that has
# passed the shape check.
echo "chain: done — $STAGE_PAYLOAD"
exit 0
