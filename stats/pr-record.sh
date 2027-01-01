#!/usr/bin/env bash
#
# pr-record.sh — make the record of a run or of a pull request's close, and ship records to the
# stats repository a source repository names.
#
# A RECORD is one run's name, time, reviewed commit, the gaffer commit that ran it, the gaffer and
# Claude Code versions, the model it ran on and its effort, duration and turns, how it ended, cost and
# findings counts, or a closed pull request's Closed record. chain.sh makes one per stage, and a
# repository's workflows one per posted review round and per close. A
# record never holds report text. The chain's Raise PR record also carries the pull request's title.
#
# FINDINGS. An object keyed critical, major, minor, mechanical, fixed and left. In a record a whole
# number is a count, null is "not looked for", and a missing key, or no object at all, is a count
# that could not be read.
#
# SCHEMA 2, the one schema. Every record has an id (a version 4 UUID, made here and never
# changed); a run's record has the model the run's own session ran on, as the opening init message
# of its reply names it, or `--model` where the reply holds none, and the effort as `--effort` gives
# it, neither ever null, the commit of the gaffer checkout this script is in, the gaffer plugin's
# version there and the Claude Code version that init message names, either version left out where it
# cannot be read, the chain run's identifier where `--chain-run-id` gives one, whether the run
# succeeded or failed and, on a failure, a reason where the stage gave one, the duration, API
# duration and turns the result message gave, and, for a review round, whether it ran with notes;
# with --review-from-report a
# review's record carries the risk tier and human-review level its findings line gives. A findings
# object may also list the run's findings one by one (`items`) and, for a follow-up round, the
# outcome it settled on earlier ones (`settled`): the record keeps both when both pass the shape
# check, after make's repairs of an entry's cosmetic slips, and its six counts are then derived
# from them, except that a count the run gave as not looked for stays so where the derived count
# is 0 (docs/chain.md → The record). `close` makes the Closed record, which counts the pull request's
# lines from GitHub's file list. Records are bundled with the source repository
# and are what a stats repository keeps (docs/chain.md → The record). `stats-repo` reads the stats
# repository a source repository's main settings name, and `ship` dispatches a bundle to it
# (docs/chain.md → Shipping to a stats repository). `new-id` prints a version 4 UUID, which the chain
# uses to mark one run's records.
#
# Prerequisites: jq on PATH; for `close`, `stats-repo` and `ship`, gh signed in with permission to
# read the repository, and for `ship` to run the stats repository's workflows. Tests:
# pr-record.tests.sh beside this file.
#
#   Usage:  pr-record.sh make (--run <name> | --follow-up <n>) --result <file> [--at <time>]
#                  [--commit <sha>] (--findings <json> | --findings-from-report | --no-findings)
#                  --model <model> --effort <effort> [--review-from-report]
#                  [--outcome succeeded|failed] [--reason <text>] [--with-notes | --without-notes]
#                  [--review-id <id>] [--title <title>] [--chain-run-id <id>]
#           pr-record.sh new-id
#           pr-record.sh close <pull-request-url>
#           pr-record.sh bundle --repo <owner>/<name> <pr-number> <record-file>...
#           pr-record.sh check <bundle-file>
#           pr-record.sh stats-repo <owner>/<name>
#           pr-record.sh ship <stats-repo> <bundle-file>

set -euo pipefail

PR_URL='^https://github\.com/([^/[:space:]]+/[^/[:space:]]+)/pull/([0-9]+)$'

usage() {
  echo "usage: pr-record.sh make (--run <name> | --follow-up <n>) --result <file> [--at <time>] [--commit <sha>] (--findings <json> | --findings-from-report | --no-findings) --model <model> --effort <effort> [--review-from-report] [--outcome succeeded|failed] [--reason <text>] [--with-notes | --without-notes] [--review-id <id>] [--title <title>] [--chain-run-id <id>]" >&2
  echo "       pr-record.sh new-id" >&2
  echo "       pr-record.sh close <pull-request-url>" >&2
  echo "       pr-record.sh bundle --repo <owner>/<name> <pr-number> <record-file>..." >&2
  echo "       pr-record.sh check <bundle-file>" >&2
  echo "       pr-record.sh stats-repo <owner>/<name>" >&2
  echo "       pr-record.sh ship <stats-repo> <bundle-file>" >&2
}
refuse() { echo "pr-record: $1" >&2; usage; exit 1; }
say() { echo "pr-record: $*"; }
die() { echo "pr-record: $*" >&2; exit 1; }

# Kept in step with the same regular expressions in BUNDLE_SHAPE, so that make and bundle refuse
# what check would. They are tested with jq, as check tests them: a bash bracket range depends on
# the locale.
MODEL_REGEX='\A[A-Za-z0-9][A-Za-z0-9._:@/\[\]-]{0,99}\z'
VERSION_REGEX='\A[0-9A-Za-z][0-9A-Za-z.+_-]{0,63}\z'
UUID4_REGEX='\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z'
REPO_REGEX='\A[A-Za-z0-9-]+/(?!\.+\z)[A-Za-z0-9._-]+\z'
EFFORTS='low medium high xhigh max'
ID_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'

# matches <string> <regex> — whether jq's regular expressions match anywhere in the string. A
# whole-string match needs the caller's pattern anchored, as MODEL_REGEX and REPO_REGEX are with \A and \z.
matches() { jq -e -n --arg s "$1" --arg p "$2" '$s | test($p)' >/dev/null 2>&1; }

# new_id — a version 4 UUID.
new_id() {
  local h
  h=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  printf '%s-%s-4%s-%x%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" $(( (16#${h:16:1} & 3) | 8 )) "${h:17:3}" "${h:20:12}"
}

# The messages of a claude result file: one result object (`claude -p --output-format json`), or a
# run's whole message list (`--verbose`, or the claude-code-action execution file), bare, under
# `messages`, or one document per line.
MESSAGES='
  [ .[] | if type == "array" then .[]
    elif (type == "object") and ((.messages | type) == "array") then .messages[]
    else . end ]'
# The last result message among them, or null.
RESULT_MESSAGE="$MESSAGES"'
  | map(select((type == "object") and (.type == "result"))) | last'

# init_field <result-file> <field> <regex> — that field of the init message that opens the run's own
# session, or nothing where the file holds none a record can carry. The model is never read from the
# cost's modelUsage, which holds the subagents' models too.
init_field() {
  [ -f "$1" ] && [ -r "$1" ] || return 0
  jq -s -r --arg k "$2" --arg p "$3" "$MESSAGES"'
    | map(select((type == "object") and (.type == "system") and (.subtype == "init"))) | first
    | .[$k] | strings | select(test($p))' "$1" 2>/dev/null || true
}

# cost_of <result-file> — the fields a cost is read from, as a result object, and nothing else of
# the reply. A file that cannot be read gives an object with no figures, which reads as unknown.
cost_of() {
  # jq given a missing file still runs the filter over nothing, then fails.
  [ -f "$1" ] && [ -r "$1" ] || { echo '{"type":"result"}'; return; }
  jq -s -c "($RESULT_MESSAGE) as \$r"'
    | def numbers_only: with_entries(select(.value | type == "number"));
      {type: "result"}
      + (if ($r.modelUsage | type) == "object" then {modelUsage: ($r.modelUsage | with_entries(.value |=
          (if type == "object" then ({inputTokens, outputTokens, cacheReadInputTokens, cacheCreationInputTokens, costUSD} | numbers_only) else {} end)))} else {} end)
      + (if ($r.usage | type) == "object" then {usage: ($r.usage
          | {input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens} | numbers_only)} else {} end)
      + (if ($r.total_cost_usd | type) == "number" then {total_cost_usd: $r.total_cost_usd} else {} end)
  ' "$1" 2>/dev/null || echo '{"type":"result"}'
}

# run_figures_of <result-file> — the run's duration, API duration and turns, as the record's fields,
# each left out where the result message does not give a whole number for it. A file that cannot be
# read gives none.
run_figures_of() {
  [ -f "$1" ] && [ -r "$1" ] || { echo '{}'; return; }
  jq -s -c "($RESULT_MESSAGE) as \$r"'
    | def whole: type == "number" and . >= 0 and . == floor;
      {}
      + (if ($r.duration_ms | whole) then {durationMs: $r.duration_ms} else {} end)
      + (if ($r.duration_api_ms | whole) then {durationApiMs: $r.duration_api_ms} else {} end)
      + (if ($r.num_turns | whole) then {turns: $r.num_turns} else {} end)
  ' "$1" 2>/dev/null || echo '{}'
}

# gaffer_commit — the commit of the gaffer checkout this script is in, which is the commit the run
# was made from where the caller loads gaffer and runs this script from the same clone. Prints
# nothing where it is not a git checkout.
gaffer_commit() {
  git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse HEAD 2>/dev/null </dev/null || true
}

# gaffer_version — the gaffer plugin's version in that checkout, or nothing where its plugin.json
# gives none a record can carry.
gaffer_version() {
  jq -r --arg p "$VERSION_REGEX" '.version | strings | select(test($p))' \
    "$(dirname "${BASH_SOURCE[0]}")/../plugin/.claude-plugin/plugin.json" 2>/dev/null </dev/null || true
}

print_id() {
  [ $# -eq 0 ] || refuse "new-id takes nothing"
  local id
  id=$(new_id)
  [[ $id =~ $ID_PATTERN ]] || die "could not make an id."
  printf '%s\n' "$id"
}

# report_line <result-file> — the `{"findings": …}` object that ends the run's report, or nothing.
# Read from the final non-blank line, or the line above a closing code fence.
report_line() {
  local report line previous='' last=''
  [ -f "$1" ] || return 0
  report=$(jq -s -r "($RESULT_MESSAGE)"' | .result // empty' "$1" 2>/dev/null) || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    [[ $line =~ [^[:space:]] ]] || continue
    previous=$last
    last=$line
  done <<<"$report"
  if [[ $last =~ ^\ {0,3}(\`\`\`|~~~) ]]; then last=$previous; fi
  last=$(sed -E -e 's/^ {0,3}//' -e 's/[[:space:]]+$//' -e 's/^[*_`]+//' -e 's/[*_`]+$//' <<<"$last")
  case $last in '{'*) ;; *) return 0 ;; esac
  jq -s -c 'select(length == 1) | .[0] | select(type == "object" and (.findings | type) == "object")' <<<"$last" 2>/dev/null || true
}

# The readable counts of a findings object: a column the object gets wrong, or leaves out, is left
# out. Anything but an object gives nothing.
readable_findings() {
  jq -c 'select(type == "object")
    | with_entries(select((.key | IN("critical", "major", "minor", "mechanical", "fixed", "left"))
        and (.value == null or (.value | type == "number" and . >= 0 and . == floor))))' <<<"$1" 2>/dev/null || true
}

make_record() {
  local run='' follow_up='' result='' at='' commit='' source='' findings='' report='' round=''
  local model='' effort='' review_from_report=0 review='' outcome=succeeded reason='' notes=''
  local review_id='' raw='' detail='{}' title='' chain_run=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --run) [ $# -ge 2 ] || refuse "$1 needs a value"; run=$2; shift 2 ;;
      --follow-up) [ $# -ge 2 ] || refuse "$1 needs a value"; follow_up=$2; shift 2 ;;
      --result) [ $# -ge 2 ] || refuse "$1 needs a value"; result=$2; shift 2 ;;
      --at) [ $# -ge 2 ] || refuse "$1 needs a value"; at=$2; shift 2 ;;
      --commit) [ $# -ge 2 ] || refuse "$1 needs a value"; commit=$2; shift 2 ;;
      --findings) [ $# -ge 2 ] || refuse "$1 needs a value"; source=given; findings=$2; shift 2 ;;
      --findings-from-report) source=report; shift ;;
      --no-findings) source=none; shift ;;
      --model) [ $# -ge 2 ] || refuse "$1 needs a value"; model=$2; shift 2
        matches "$model" "$MODEL_REGEX" || refuse "'$model' is not a model name" ;;
      --effort) [ $# -ge 2 ] || refuse "$1 needs a value"; effort=$2; shift 2
        case $effort in low|medium|high|xhigh|max) ;; *) refuse "--effort is one of: $EFFORTS" ;; esac ;;
      --review-from-report) review_from_report=1; shift ;;
      --outcome) [ $# -ge 2 ] || refuse "$1 needs a value"; outcome=$2; shift 2
        case $outcome in succeeded|failed) ;; *) refuse "--outcome is one of: succeeded failed" ;; esac ;;
      --reason) [ $# -ge 2 ] || refuse "$1 needs a value"; reason=$2; shift 2 ;;
      --review-id) [ $# -ge 2 ] || refuse "$1 needs a value"; review_id=$2; shift 2
        [[ $review_id =~ ^[1-9][0-9]{0,17}$ ]] || refuse "--review-id needs a whole number above nought" ;;
      --title) [ $# -ge 2 ] || refuse "$1 needs a value"; title=$2; shift 2 ;;
      --chain-run-id) [ $# -ge 2 ] || refuse "$1 needs a value"; chain_run=$2; shift 2
        matches "$chain_run" "$UUID4_REGEX" || refuse "--chain-run-id needs a version 4 UUID" ;;
      --with-notes|--without-notes)
        [ -z "$notes" ] || refuse "make is told once whether the run had notes"
        notes=${1#--}; shift ;;
      *) refuse "unknown argument '$1'" ;;
    esac
  done
  [ -n "$result" ] || refuse "make needs --result"
  [ -n "$source" ] || refuse "make needs to be told where the findings come from"
  [ -n "$at" ] || at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  case $source in
    report)
      report=$(report_line "$result")
      [ -z "$report" ] || { raw=$(jq -c .findings <<<"$report"); findings=$(readable_findings "$raw"); } ;;
    given) raw=$findings; findings=$(readable_findings "$raw") ;;
    none) findings='{"critical":null,"major":null,"minor":null,"mechanical":null,"fixed":null,"left":null}' ;;
  esac
  [ "$review_from_report" = 0 ] || [ -n "$report" ] || report=$(report_line "$result")

  # A follow-up is the command's round 2 or later, so `Review 1` is round 2. The caller's number
  # stands where the report gave no such round, or one written so (`1e30`) that it is not plain
  # digits once jq prints it. `2.0` is round 2.
  if [ -n "$follow_up" ]; then
    [[ $follow_up =~ ^[1-9][0-9]*$ ]] || refuse "--follow-up needs a whole number above nought"
    [ -z "$report" ] || round=$(jq -r '.round | select(type == "number" and . >= 2 and . == floor) | floor | tostring' <<<"$report")
    [[ $round =~ ^[1-9][0-9]{0,3}$ ]] && follow_up=$((round - 1))
    run="Review $follow_up"
  fi
  [ -n "$run" ] || refuse "make needs --run or --follow-up"

  [ "$run" != Closed ] || refuse "a Closed record is made by close, not make"
  [ -z "$title" ] || [ "$run" = 'Raise PR' ] || refuse "--title is for a Raise PR record"
  [ -z "$reason" ] || [ "$outcome" = failed ] || refuse "--reason is for a run that failed"
  if [ "$run" = 'PR Review' ] || [ -n "$follow_up" ]; then
    [ -n "$notes" ] || refuse "a review's record says whether it ran with notes: --with-notes or --without-notes"
  else
    [ -z "$notes" ] || refuse "--with-notes and --without-notes are for a PR Review or a follow-up round"
  fi
  [ -z "$review_id" ] || [ "$run" = 'PR Review' ] || [ -n "$follow_up" ] || refuse "--review-id is for a PR Review or a follow-up round"
  # The entries are kept only as a whole and only as the shape check would keep them: an entry it
  # would refuse costs the record all its detail, never its cost or its counts, which then stand
  # as given, and make says so. Three cosmetic slips are repaired first, so they cost the record
  # nothing else: an entry's value from a fixed list is put in lower case, a summary is cut to 200
  # characters, and a path the record cannot keep is dropped, with its line.
  [ -z "$raw" ] || detail=$(jq -c --arg run "$run" "$TITLE_UNSAFE$FINDING_DEFS"'
    def lowered($k): if type == "object" and (.[$k] | type) == "string" then .[$k] |= ascii_downcase else . end;
    def repaired: if type != "object" then . else
        reduce ("severity", "kind", "verdict", "outcome", "reason") as $k (.; lowered($k))
        | (if .summary | type == "string" and length > 200 then .summary |= .[0:200] else . end)
        | if .file != null and (.file | f_path | not) then .file = null | .line = null else . end
      end;
    select(type == "object" and ($run | f_reviews_run))
    | if (.items | type) == "array" then .items |= map(repaired) else . end
    | if (.settled | type) == "array" then .settled |= map(lowered("outcome")) else . end
    | select((has("items") | not) or (.items | f_items))
    | select(($run | f_round | not) or (has("settled") | not) or (.settled | f_settled))
    | (if has("items") then {items} else {} end)
      + (if ($run | f_round) and has("settled") then {settled} else {} end)
    | if has("items") or has("settled") then . else empty end' <<<"$raw" 2>/dev/null) || detail='{}'
  [ -n "$detail" ] || detail='{}'
  local dropped=''
  if [ "$detail" = '{}' ] && [ -n "$raw" ] && jq -e --arg run "$run" "$TITLE_UNSAFE$FINDING_DEFS"'
      type == "object" and (has("items") or (($run | f_round) and has("settled")))' <<<"$raw" >/dev/null 2>&1; then
    dropped=1
  fi
  if [ "$review_from_report" = 1 ]; then
    [ "$run" = 'PR Review' ] || [ -n "$follow_up" ] || refuse "--review-from-report is for a PR Review or a follow-up round"
    # A tier or level the report wrote any other way is left out, as an unreadable count is.
    [ -z "$report" ] || review=$(jq -c '
      (if .risk | IN("Low", "Medium", "High") then {risk} else {} end)
      + (if .humanReview | IN("Optional", "Light", "Detailed") then {humanReview} else {} end)
      | select(length > 0)' <<<"$report")
  fi
  # Asked for last, so that a call wrong in another way is told of that.
  [ -n "$model" ] || refuse "make needs --model"
  [ -n "$effort" ] || refuse "make needs --effort"
  local ran
  ran=$(init_field "$result" model "$MODEL_REGEX")
  [ -z "$ran" ] || model=$ran

  local id gaffer version claude_code
  id=$(new_id)
  [[ $id =~ $ID_PATTERN ]] || die "could not make a record id; no record was made."
  gaffer=$(gaffer_commit)
  [[ $gaffer =~ ^[0-9a-f]{7,64}$ ]] || die "could not read the commit of the gaffer checkout; no record was made."
  version=$(gaffer_version)
  claude_code=$(init_field "$result" claude_code_version "$VERSION_REGEX")
  jq -n -c --arg id "$id" --arg run "$run" --arg at "$at" --arg commit "$commit" \
    --arg model "$model" --arg effort "$effort" --arg gaffer "$gaffer" --arg outcome "$outcome" \
    --arg reason "$reason" --arg notes "$notes" --arg reviewid "$review_id" --arg title "$title" \
    --arg chainrun "$chain_run" --arg version "$version" --arg claudecode "$claude_code" \
    --slurpfile detail_file <(printf '%s' "$detail") --argjson figures "$(run_figures_of "$result")" \
    --argjson cost "$(cost_of "$result")" --arg findings "$findings" --arg review "$review" "$TITLE_UNSAFE$FINDING_DEFS"'
    def or_null: if . == "" then null else . end;
    def tidy: explode | map(if unsafe then 32 else . end) | implode | gsub("\\A\\s+|\\s+\\z"; "") | .[0:200];
    $detail_file[0] as $detail
    | {id: $id, run: $run, at: $at, commit: ($commit | or_null), model: $model,
     effort: $effort, gaffer: $gaffer, outcome: $outcome, cost: $cost}
    + (if $chainrun == "" then {} else {chainRunId: $chainrun} end)
    + (if $version == "" then {} else {gafferVersion: $version} end)
    + (if $claudecode == "" then {} else {claudeCodeVersion: $claudecode} end)
    + $figures
    + ($reason | tidy | if . == "" then {} else {reason: .} end)
    + (if $notes == "" then {} else {options: {withNotes: ($notes == "with-notes")}} end)
    + (if $detail == {} then (if $findings == "" then {} else {findings: ($findings | fromjson)} end)
       else
         # With the entries the counts are theirs. One the run gave as not looked for stays so while
         # no entry contradicts it.
         f_derived($run; $detail.items // []; $detail.settled // []) as $d
         | (if $findings == "" then {} else ($findings | fromjson) end) as $given
         | {findings: ($d | with_entries(.key as $k | if ($given | has($k)) and $given[$k] == null and .value == 0 then .value = null else . end))}
           + $detail
       end)
    + (if $review == "" then {} else {review: ($review | fromjson)} end)
    + (if $reviewid == "" then {} else {reviewId: ($reviewid | tonumber)} end)
    + (if $title == "" then {} else {title: ($title | clean_title)} end)'
  # Not opened "pr-record: ": chain.sh quotes such a line as why a record could not be made.
  [ -z "$dropped" ] || echo "warning: pr-record dropped the finding entries of the $run run; its counts stand as the run gave them." >&2
  [ -n "$version" ] || echo "warning: pr-record could not read the gaffer version; the record of the $run run has none." >&2
}

# A path pattern as a regular expression: `**/` is any number of directories, a trailing `/**`
# everything under one, `*` anything but a `/`, `?` one character but a `/`.
GLOB_REGEX='
  def glob_regex:
    gsub("(?<c>[.+^${}()|\\[\\]\\\\])"; "\\\(.c)")
    | gsub("\\*\\*/"; "\u0001") | gsub("/\\*\\*$"; "\u0002") | gsub("\\*\\*"; "\u0003")
    | gsub("\\*"; "[^/]*") | gsub("\\?"; "[^/]")
    | gsub("\u0001"; "(.*/)?") | gsub("\u0002"; "/.*") | gsub("\u0003"; ".*")
    | "\\A" + . + "\\z";'

# main_settings <owner>/<name> — that repository's .gaffer/chain.json as main holds it, read through
# the API so nothing is checked out; {} where main has no such file. Fails on any other error,
# printing gh's, and on a file that is not one JSON object. GitHub answers 404 for no file, for no
# main branch and for a repository it cannot find; only the first is {}.
main_settings() {
  local err out
  err=$(mktemp)
  if ! out=$(gh api "repos/$1/contents/.gaffer/chain.json?ref=main" -H "Accept: application/vnd.github.raw" </dev/null 2>"$err"); then
    if grep -qF '(HTTP 404)' "$err" && jq -e '.message == "Not Found"' <<<"$out" >/dev/null 2>&1 \
      && gh api "repos/$1" --silent </dev/null >/dev/null 2>"$err"; then
      out='{}'
    else
      cat "$err" >&2
      rm -f "$err"
      return 1
    fi
  fi
  rm -f "$err"
  jq -e -s 'length == 1 and (.[0] | type == "object")' <<<"$out" >/dev/null 2>&1 \
    || { echo "pr-record: main's .gaffer/chain.json in $1 is not a JSON object." >&2; return 1; }
  printf '%s\n' "$out"
}

# The code points a record's title may not hold: C0 and C1 controls, DEL, the line and paragraph
# separators and the bidirectional overrides. clean_title makes a pull request's title one the shape
# check keeps.
TITLE_UNSAFE='def unsafe: . < 32 or (. >= 127 and . <= 159) or . == 8232 or . == 8233
  or (. >= 8234 and . <= 8238) or (. >= 8294 and . <= 8297);
  def clean_title: explode | map(if unsafe then 32 else . end) | implode | .[0:256];'

# The finding entries of a review round, and what the counts derived from them are. Shared by make,
# which keeps the entries it can read and derives the counts from them, and by the shape check, which
# holds a stored record to both. Documented in docs/chain.md → The record.
FINDING_DEFS='
  def f_only(allowed): type == "object" and ((keys - allowed) == []);
  def f_pos: type == "number" and . >= 1 and . == floor;
  def f_text: type == "string" and length >= 1 and length <= 200 and (explode | any(unsafe) | not);
  def f_path: type == "string" and length <= 300
    and test("\\A[A-Za-z0-9._@+=,~\\[\\]()-][A-Za-z0-9._@+=,~/\\[\\]() -]*\\z")
    and (test("(\\A|/)\\.\\.(/|\\z)") | not);
  def f_item: f_only(["n", "severity", "kind", "file", "line", "summary", "verdict", "outcome", "reason"])
    and has("severity") and has("kind") and has("summary") and has("verdict")
    and (.severity | IN("critical", "major", "minor", "mechanical"))
    and (.kind | IN("correctness", "security", "contracts", "tests", "conventions", "call-chain", "other"))
    and ((has("n") | not) or (.n | f_pos))
    and ((has("file") | not) or .file == null or (.file | f_path))
    and ((has("line") | not) or .line == null or (.line | f_pos))
    and (.summary | f_text)
    and (.verdict | IN("confirmed", "rejected", "unverified"))
    and (if .verdict == "rejected" then (has("outcome") | not) and (has("reason") | not)
         else has("outcome") and (.outcome | IN("fixed", "left", "no-change-needed", "open"))
           and (if .outcome == "left"
                then has("reason") and (.reason | IN("deferred", "out-of-scope", "not-worth-fixing", "unresolved-at-close"))
                else (has("reason") | not) end)
         end);
  def f_items: type == "array" and all(.[]; f_item) and ([.[] | .n? // empty] | length == (unique | length));
  def f_settled: type == "array" and all(.[]; f_only(["review", "n", "outcome"])
    and has("review") and has("n") and has("outcome") and (.review | f_pos) and (.n | f_pos)
    and (.outcome | IN("fixed", "no-change-needed", "open")));
  def f_reviews_run: IN("Verify", "Pre-review", "PR Review") or startswith("Review ");
  def f_round: startswith("Review ");
  # The six counts a run'"'"'s entries give. Only confirmed entries are counted. A PR Review fixes
  # nothing and leaves every item it counted; a follow-up round fixes the earlier findings it settled
  # as fixed or no change needed, and leaves those it settled as open and its own confirmed critical
  # and major ones, never its minor or mechanical notes; any other stage fixes the items it recorded
  # fixed and leaves the rest.
  def f_derived($run; $items; $settled):
    ($items | map(select(.verdict == "confirmed"))) as $c
    | ({critical: 0, major: 0, minor: 0, mechanical: 0}
       | with_entries(.key as $k | .value = ([$c[] | select(.severity == $k)] | length)))
      + (if $run == "PR Review" then {fixed: 0, left: ($c | length)}
         elif ($run | f_round) then
           {fixed: ([$settled[] | select(.outcome | IN("fixed", "no-change-needed"))] | length),
            left: (([$settled[] | select(.outcome == "open")] | length)
                   + ([$c[] | select(.severity | IN("critical", "major"))] | length))}
         else {fixed: ([$c[] | select(.outcome == "fixed")] | length), left: ([$c[] | select(.outcome != "fixed")] | length)}
         end);
'

# close_record <pull-request-url> — the Closed record of a closed pull request, from GitHub alone.
# Lines are classed by main's stats.lines, never by the pull request's own copy of the settings.
close_record() {
  [ $# -eq 1 ] || refuse "close needs one pull request URL"
  local url=$1
  [[ $url =~ $PR_URL ]] || refuse "'$url' is not a pull request URL"
  local repo=${BASH_REMATCH[1]} number=${BASH_REMATCH[2]}
  local pull settings lines id tmp

  pull=$(gh api "repos/$repo/pulls/$number" --jq '{state, closed_at, merged, merge_commit_sha, title, changed_files, head: {sha: .head.sha}}' </dev/null) \
    || die "could not read $url; no record was made."
  jq -e 'type == "object"' <<<"$pull" >/dev/null 2>&1 || die "GitHub's answer for $url could not be read; no record was made."
  jq -e '.state == "closed" and (.closed_at | type == "string")' <<<"$pull" >/dev/null \
    || die "$url is not closed; no record was made."

  tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  settings=$(main_settings "$repo") || die "could not read main's .gaffer/chain.json in $repo; no record was made."
  lines=$(jq -c '(if .stats.lines == null then {} else .stats.lines end) as $l
    | if ($l | type == "object") and ($l | keys - ["tests", "docs"] | length == 0)
        and all($l[]; . == null or (type == "array" and all(.[]; type == "string" and length > 0)))
      then {tests: ($l.tests // []), docs: ($l.docs // ["**/*.md"])} else error("x") end' <<<"$settings" 2>/dev/null) \
    || die "main's .gaffer/chain.json in $repo has a stats.lines this script cannot read; no record was made."
  # To a file, not an argument: a long file list passes the size one argument may have.
  gh api --paginate "repos/$repo/pulls/$number/files?per_page=100" --jq '.[] | {filename, additions, deletions}' </dev/null > "$tmp/files" \
    || die "could not list the files of $url; no record was made."
  id=$(new_id)
  [[ $id =~ $ID_PATTERN ]] || die "could not make a record id; no record was made."

  jq -n -c --arg id "$id" --argjson pull "$pull" --rawfile files "$tmp/files" --argjson lines "$lines" "$GLOB_REGEX$TITLE_UNSAFE"'
    def any_of($patterns): . as $f | any($patterns[]; . as $p | $f | test($p | glob_regex));
    def total($class): map(select(.class == $class))
      | {added: (map(.additions) | add // 0), deleted: (map(.deletions) | add // 0)};
    [$files | splits("\n") | select(length > 0) | fromjson
      | .class = (.filename | if any_of($lines.tests) then "tests" elif any_of($lines.docs) then "docs" else "code" end)] as $all
    # GitHub lists at most 3,000 of a pull request'"'"'s files: counting from a short list would be wrong.
    | if ($pull.changed_files | type) == "number" and $pull.changed_files != ($all | length)
      then error("GitHub listed \($all | length) of the \($pull.changed_files) files changed") else . end
    | {id: $id, run: "Closed", at: $pull.closed_at,
       commit: (if $pull.merged == true then $pull.merge_commit_sha else $pull.head.sha end),
       close: {
         title: ($pull.title | clean_title),
         merged: ($pull.merged == true),
         closedAt: $pull.closed_at,
         lines: {code: ($all | total("code")), tests: ($all | total("tests")), docs: ($all | total("docs"))}}}' \
    || die "could not make the Closed record of $url; no record was made."
}

# stats_repo <owner>/<name> — the stats repository that repository's main .gaffer/chain.json names,
# printed as the setting spells it, or nothing where main has no stats entry.
stats_repo() {
  [ $# -eq 1 ] || refuse "stats-repo needs one repository"
  matches "$1" "$REPO_REGEX" || refuse "'$1' is not a repository: <owner>/<name>"
  local settings stats
  settings=$(main_settings "$1") || die "could not read main's .gaffer/chain.json in $1."
  stats=$(jq -r 'if .stats == null then "" elif (.stats | type) == "object" and (.stats.repo | type) == "string" and (.stats.repo | length > 0) then .stats.repo else error("x") end' <<<"$settings" 2>/dev/null) \
    || die "main's .gaffer/chain.json in $1 has a stats entry that names no repository."
  [ -n "$stats" ] || return 0
  matches "$stats" "$REPO_REGEX" || die "main's .gaffer/chain.json in $1 names '$stats' as the stats repository, which is not <owner>/<name>."
  printf '%s\n' "$stats"
}

# A workflow dispatch's inputs together are capped at about 65,000 characters.
DISPATCH_LIMIT=60000

# ship <stats-repo> <bundle-file> — dispatch a bundle to the stats repository. A bundle past the
# cap goes as one dispatch per record, each a whole bundle of its own that `check` keeps, so the
# stats repository reassembles nothing. A record that is past the cap alone goes without its
# entries, marked truncated, keeping its cost and counts: what a run cost is never lost to what it
# found. A record still past the cap without them is refused, and nothing is dispatched.
ship() {
  [ $# -eq 2 ] || refuse "ship needs the stats repository and a bundle"
  local stats=$1 file=$2 record chunk i total truncated=0
  local -a chunks=()
  matches "$stats" "$REPO_REGEX" || refuse "'$stats' is not a repository: <owner>/<name>"
  is_bundle "$file" || die "$file is not a record bundle this script can keep; nothing was shipped."
  record=$(jq -c . "$file")
  if [ "${#record}" -le "$DISPATCH_LIMIT" ]; then
    chunks=("$record")
  else
    total=$(jq '.records | length' "$file")
    for ((i = 0; i < total; i++)); do
      chunk=$(jq -c --argjson i "$i" '.records |= [.[$i]]' "$file")
      if [ "${#chunk}" -gt "$DISPATCH_LIMIT" ]; then
        chunk=$(jq -c '.records[0] |= (del(.items, .settled) | .truncated = true)' <<<"$chunk")
        truncated=$((truncated + 1))
      fi
      [ "${#chunk}" -le "$DISPATCH_LIMIT" ] \
        || die "$file holds a record too large for a workflow dispatch's input even without its findings (${#chunk} characters); nothing was shipped."
      jq -e -s "$BUNDLE_SHAPE" <<<"$chunk" >/dev/null 2>&1 || die "$file holds a record that cannot be shipped without its findings; nothing was shipped."
      chunks+=("$chunk")
    done
  fi
  i=0
  for chunk in "${chunks[@]}"; do
    gh workflow run gaffer-record.yml --repo "$stats" -f "pr=$(jq -r .pr "$file")" -f "record=$chunk" </dev/null >&2 \
      || die "$stats refused the dispatch of $file after $i of ${#chunks[@]} dispatches; the rest were not shipped."
    i=$((i + 1))
  done
  say "shipped $(jq '.records | length' "$file") record(s) of $(jq -r '"\(.repo)#\(.pr)"' "$file") to $stats in ${#chunks[@]} dispatch(es)$([ "$truncated" = 0 ] || echo ", $truncated of them without findings, marked truncated")."
}

bundle_records() {
  local repo f
  [ "${1:-}" = --repo ] || refuse "bundle needs --repo <owner>/<name> first"
  [ $# -ge 2 ] || refuse "--repo needs a value"
  repo=$2
  matches "$repo" "$REPO_REGEX" || refuse "'$repo' is not a repository: <owner>/<name>"
  shift 2
  [ $# -ge 2 ] || refuse "bundle needs a pull request number and a record"
  local number=$1
  shift
  [[ $number =~ ^[1-9][0-9]*$ ]] || refuse "'$number' is not a pull request number"
  for f in "$@"; do [ "$f" != --repo ] || refuse "--repo goes before the pull request number"; done
  jq -s -c --arg repo "$repo" --argjson pr "$number" '{schema: 2, repo: $repo, pr: $pr, records: .}' "$@"
}

# Whether a file is one bundle of records, with nothing in it but what a record may hold. Strict
# because a stats repository stores and renders what it is sent: every string value is held to a
# pattern.
BUNDLE_SHAPE="$TITLE_UNSAFE$FINDING_DEFS"'
  def count: type == "number" and . >= 0 and . == floor;
  def only(allowed): type == "object" and ((keys - allowed) == []);
  def figures(allowed): only(allowed) and all(.[]; type == "number");
  def cost: only(["type", "modelUsage", "usage", "total_cost_usd"]) and .type == "result"
    and ((has("modelUsage") | not) or (.modelUsage | type == "object"
      and all(.[]; figures(["inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "costUSD"]))))
    and ((has("usage") | not) or (.usage | figures(["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"])))
    and ((has("total_cost_usd") | not) or (.total_cost_usd | type == "number"));
  def matches(pattern): type == "string" and test(pattern);
  def uuid4: matches("\\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\\z");
  def version_string: matches("\\A[0-9A-Za-z][0-9A-Za-z.+_-]{0,63}\\z");
  def absent_or($k; shape): (has($k) | not) or (.[$k] | shape);
  def time: matches("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z");
  def sha: . == null or matches("\\A[0-9a-f]{7,64}\\z");
  # Refresh: nothing makes one now; one sent is still accepted.
  def run_name: matches("\\A(Build|Verify|Raise PR|Pre-review|PR Review|Refresh|Review [1-9][0-9]{0,3})\\z");
  def counted: (has("findings") | not) or (.findings
    | only(["critical", "major", "minor", "mechanical", "fixed", "left"]) and all(.[]; . == null or count));
  # No pattern can hold a title, so it is bounded and holds no code point TITLE_UNSAFE names. A
  # renderer escapes any `|` in it.
  def title: type == "string" and length <= 256 and (explode | any(unsafe) | not);
  def added_deleted: only(["added", "deleted"]) and has("added") and has("deleted") and all(.[]; count);
  def close: only(["title", "merged", "closedAt", "lines"])
    and (.title | title)
    and (.merged | type == "boolean") and (.closedAt | time)
    and (.lines | only(["code", "tests", "docs"]) and has("code") and has("tests") and has("docs")
      and all(.[]; added_deleted));
  def review: only(["risk", "humanReview"])
    and ((has("risk") | not) or (.risk | IN("Low", "Medium", "High")))
    and ((has("humanReview") | not) or (.humanReview | IN("Optional", "Light", "Detailed")));
  def is_review: .run == "PR Review" or (.run | startswith("Review "));
  # A record with entries, or settlements, has the counts they give: each count is theirs, or null
  # where nothing counted. A record without entries has the counts its run gave.
  def detail_ok: . as $r
    | if (has("items") or has("settled")) | not then true
      else (.run | f_reviews_run) and has("findings")
        and ((has("items") | not) or (.items | f_items))
        and ((has("settled") | not) or ((.run | f_round) and (.settled | f_settled)))
        and (f_derived($r.run; $r.items // []; $r.settled // []) as $d
          | all($d | keys[]; . as $k | $r.findings[$k] == $d[$k] or ($r.findings[$k] == null and $d[$k] == 0)))
      end;
  def review_id_ok: (has("reviewId") | not) or (is_review and (.reviewId | f_pos));
  def truncated_ok: (has("truncated") | not) or (.truncated == true and (has("items") | not) and (has("settled") | not));
  def reason: .outcome == "failed" and (.reason | type == "string" and length >= 1 and length <= 200
    and (explode | any(unsafe) | not));
  def figures_ok: . as $r | ["durationMs", "durationApiMs", "turns"]
    | all(.[]; . as $k | ($r | has($k) | not) or ($r[$k] | count));
  def options: if is_review then has("options") and (.options | only(["withNotes"])
      and has("withNotes") and (.withNotes | type == "boolean"))
    else has("options") | not end;
  def record: type == "object"
    and (.id | uuid4)
    and (.at | time) and (.commit | sha)
    and if .run == "Closed" then only(["id", "run", "at", "commit", "close"]) and (.close | close)
      else only(["id", "run", "at", "commit", "model", "effort", "gaffer", "outcome", "reason", "durationMs", "durationApiMs", "turns", "options", "cost", "findings", "review", "items", "settled", "reviewId", "truncated", "title", "chainRunId", "gafferVersion", "claudeCodeVersion"])
        and (.run | run_name)
        and (.gaffer | type == "string" and sha) and (.outcome | IN("succeeded", "failed"))
        and absent_or("chainRunId"; uuid4)
        and absent_or("gafferVersion"; version_string) and absent_or("claudeCodeVersion"; version_string)
        and ((has("reason") | not) or reason)
        and figures_ok
        and options
        and (.model | matches("\\A[A-Za-z0-9][A-Za-z0-9._:@/\\[\\]-]{0,99}\\z"))
        and (.effort | IN("low", "medium", "high", "xhigh", "max"))
        and (.cost == null or (.cost | cost)) and counted
        and ((has("review") | not) or (is_review and (.review | review)))
        and detail_ok and review_id_ok and truncated_ok
        and ((has("title") | not) or (.run == "Raise PR" and (.title | title)))
      end;
  length == 1 and (.[0] | only(["schema", "repo", "pr", "records"]) and .schema == 2
    and (.pr | count and . > 0)
    and (.repo | matches("\\A[A-Za-z0-9-]+/(?!\\.+\\z)[A-Za-z0-9._-]+\\z"))
    and (.records | type == "array" and length > 0 and all(.[]; record)))'

is_bundle() { jq -e -s "$BUNDLE_SHAPE" "$1" >/dev/null 2>&1; }

check_bundle() {
  [ $# -eq 1 ] || refuse "check needs one file"
  is_bundle "$1" || die "$1 is not a record bundle this script can keep."
}

record_main() {
  local command=${1:-}
  [ $# -eq 0 ] || shift
  case $command in
    make) make_record "$@" ;;
    new-id) print_id "$@" ;;
    close) close_record "$@" ;;
    stats-repo) stats_repo "$@" ;;
    ship) ship "$@" ;;
    bundle) bundle_records "$@" ;;
    check) check_bundle "$@" ;;
    *) refuse "unknown command '$command'" ;;
  esac
}

record_main "$@"
