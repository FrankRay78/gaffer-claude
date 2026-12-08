#!/usr/bin/env bash
#
# pr-record.sh — make the record of a run or of a pull request's close, and publish a closed pull
# request's records into its description.
#
# A RECORD is one run's name, time, reviewed commit, cost and findings counts, or, in schema 2, a
# closed pull request's Closed record. chain.sh makes one
# per stage, and a repository's workflows one per posted review round and per refresh agent
# session. Records are kept as workflow artifacts named gaffer-record-pr<N>, where no reviewing run
# reads them, and `publish` puts them in the description once the pull request has closed. A
# record never holds report text.
#
# FINDINGS. An object keyed critical, major, minor, mechanical, fixed and left. In a record a whole
# number is a count, null is "not looked for", and a missing key, or no object at all, is a count
# that could not be read.
#
# SCHEMA 2. A record made with any of --model, --effort or --review-from-report is a schema 2
# record: it gains an id (a version 4 UUID, made here and never changed), the stage's configured
# model and effort (null where not given) and its variant, always control; and with
# --review-from-report, a review's record carries the risk tier and human-review level its findings
# line gives. `close` makes the Closed record, which counts the pull request's lines from GitHub's
# file list. Schema 2 records are bundled with --repo, and are what a stats repository keeps
# (docs/chain.md → The record). A record made with none of those options is a schema 1 record.
# `stats-repo` reads the stats repository a source repository's main settings name, and `ship`
# dispatches a schema 2 bundle to it (docs/chain.md → Shipping to a stats repository).
#
# WHAT PUBLISHING OWNS. The findings block, from its marker down, and the cost footer under it
# (pr-cost-footer.sh). The first publish keeps and extends a cost footer already there; where the
# findings block is already there (a reopened pull request), both are rebuilt from the records
# alone. No records, no write.
#
# Prerequisites: jq on PATH; for `close`, gh signed in with permission to read the repository; for
# `publish`, gh signed in with permission to read the repository's artifacts and edit the pull
# request. Tests: pr-record.tests.sh beside this file.
#
#   Usage:  pr-record.sh make (--run <name> | --follow-up <n>) --result <file> [--at <time>]
#                  [--commit <sha>] (--findings <json> | --findings-from-report | --no-findings)
#                  [--model <model>] [--effort <effort>] [--review-from-report]
#           pr-record.sh close <pull-request-url>
#           pr-record.sh bundle [--repo <owner>/<name>] <pr-number> <record-file>...
#           pr-record.sh check <bundle-file>
#           pr-record.sh stats-repo <owner>/<name>
#           pr-record.sh ship <stats-repo> <bundle-file>
#           pr-record.sh findings-table <record-file>...
#           pr-record.sh publish <pull-request-url>

set -euo pipefail

# shellcheck source=pr-cost-footer.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-cost-footer.sh"

FINDINGS_MARKER='<!-- pr-findings -->'
DATA_MARKER='<!-- pr-findings-data'

usage() {
  echo "usage: pr-record.sh make (--run <name> | --follow-up <n>) --result <file> [--at <time>] [--commit <sha>] (--findings <json> | --findings-from-report | --no-findings) [--model <model>] [--effort <effort>] [--review-from-report]" >&2
  echo "       pr-record.sh close <pull-request-url>" >&2
  echo "       pr-record.sh bundle [--repo <owner>/<name>] <pr-number> <record-file>..." >&2
  echo "       pr-record.sh check <bundle-file>" >&2
  echo "       pr-record.sh stats-repo <owner>/<name>" >&2
  echo "       pr-record.sh ship <stats-repo> <bundle-file>" >&2
  echo "       pr-record.sh findings-table <record-file>..." >&2
  echo "       pr-record.sh publish <pull-request-url>" >&2
}
refuse() { echo "pr-record: $1" >&2; usage; exit 1; }
say() { echo "pr-record: $*"; }
die() { echo "pr-record: $*" >&2; exit 1; }

# Kept in step with the same regular expressions in BUNDLE_SHAPE, so that make and bundle refuse
# what check would. They are tested with jq, as check tests them: a bash bracket range depends on
# the locale.
MODEL_REGEX='\A[A-Za-z0-9][A-Za-z0-9._:@/\[\]-]{0,99}\z'
REPO_REGEX='\A[A-Za-z0-9-]+/(?!\.+\z)[A-Za-z0-9._-]+\z'
EFFORTS='low medium high xhigh max'
ID_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'

# matches <string> <regex> — whether jq's regular expressions match the whole string.
matches() { jq -e -n --arg s "$1" --arg p "$2" '$s | test($p)' >/dev/null 2>&1; }

# new_id — a version 4 UUID.
new_id() {
  local h
  h=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  printf '%s-%s-4%s-%x%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" $(( (16#${h:16:1} & 3) | 8 )) "${h:17:3}" "${h:20:12}"
}

# The last result message in a claude result file, in any of the shapes pr-cost-footer.sh reads,
# or null.
RESULT_MESSAGE='
  [ .[] | if type == "array" then .[]
    elif (type == "object") and ((.messages | type) == "array") then .messages[]
    else . end ]
  | map(select((type == "object") and (.type == "result"))) | last'

# cost_of <result-file> — the fields the cost table reads, as a result object, and nothing else of
# the reply. A file that cannot be read gives an object with no figures, which renders as unknown.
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
  local schema=1 model='' effort='' review_from_report=0 review=''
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
      --model) [ $# -ge 2 ] || refuse "$1 needs a value"; schema=2; model=$2; shift 2
        matches "$model" "$MODEL_REGEX" || refuse "'$model' is not a model name" ;;
      --effort) [ $# -ge 2 ] || refuse "$1 needs a value"; schema=2; effort=$2; shift 2
        case $effort in low|medium|high|xhigh|max) ;; *) refuse "--effort is one of: $EFFORTS" ;; esac ;;
      --review-from-report) schema=2; review_from_report=1; shift ;;
      *) refuse "unknown argument '$1'" ;;
    esac
  done
  [ -n "$result" ] || refuse "make needs --result"
  [ -n "$source" ] || refuse "make needs to be told where the findings come from"
  [ -n "$at" ] || at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  case $source in
    report)
      report=$(report_line "$result")
      [ -z "$report" ] || findings=$(readable_findings "$(jq -c .findings <<<"$report")") ;;
    given) findings=$(readable_findings "$findings") ;;
    none) findings='{"critical":null,"major":null,"minor":null,"mechanical":null,"fixed":null,"left":null}' ;;
  esac
  [ "$review_from_report" = 0 ] || [ -n "$report" ] || report=$(report_line "$result")

  # A follow-up is the command's round 2 or later, so `Review 1` is round 2. The caller's number
  # stands where the report gave no such round, or one written so (`2.0`, `1e30`) that it is not
  # plain digits once jq prints it.
  if [ -n "$follow_up" ]; then
    [[ $follow_up =~ ^[1-9][0-9]*$ ]] || refuse "--follow-up needs a whole number above nought"
    [ -z "$report" ] || round=$(jq -r '.round | select(type == "number" and . >= 2 and . == floor) | floor | tostring' <<<"$report")
    [[ $round =~ ^[1-9][0-9]{0,3}$ ]] && follow_up=$((round - 1))
    run="Review $follow_up"
  fi
  [ -n "$run" ] || refuse "make needs --run or --follow-up"

  if [ "$schema" = 1 ]; then
    jq -n -c --arg run "$run" --arg at "$at" --arg commit "$commit" --argjson cost "$(cost_of "$result")" --arg findings "$findings" '
      {run: $run, at: $at, commit: (if $commit == "" then null else $commit end), cost: $cost}
      + (if $findings == "" then {} else {findings: ($findings | fromjson)} end)'
    return
  fi

  [ "$run" != Closed ] || refuse "a Closed record is made by close, not make"
  if [ "$review_from_report" = 1 ]; then
    [ "$run" = 'PR Review' ] || [ -n "$follow_up" ] || refuse "--review-from-report is for a PR Review or a follow-up round"
    # A tier or level the report wrote any other way is left out, as an unreadable count is.
    [ -z "$report" ] || review=$(jq -c '
      (if .risk | IN("Low", "Medium", "High") then {risk} else {} end)
      + (if .humanReview | IN("Optional", "Light", "Detailed") then {humanReview} else {} end)
      | select(length > 0)' <<<"$report")
  fi
  local id
  id=$(new_id)
  [[ $id =~ $ID_PATTERN ]] || die "could not make a record id; no record was made."
  jq -n -c --arg id "$id" --arg run "$run" --arg at "$at" --arg commit "$commit" \
    --arg model "$model" --arg effort "$effort" \
    --argjson cost "$(cost_of "$result")" --arg findings "$findings" --arg review "$review" '
    def or_null: if . == "" then null else . end;
    {id: $id, run: $run, at: $at, commit: ($commit | or_null), model: ($model | or_null),
     effort: ($effort | or_null), variant: "control", cost: $cost}
    + (if $findings == "" then {} else {findings: ($findings | fromjson)} end)
    + (if $review == "" then {} else {review: ($review | fromjson)} end)'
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

# The code points a Closed record's title may not hold, since it is shown on one line of a table:
# C0 and C1 controls, DEL, the line and paragraph separators and the bidirectional overrides.
TITLE_UNSAFE='def unsafe: . < 32 or (. >= 127 and . <= 159) or . == 8232 or . == 8233
  or (. >= 8234 and . <= 8238) or (. >= 8294 and . <= 8297);'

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
       variant: "control",
       close: {
         title: ($pull.title | explode | map(if unsafe then 32 else . end) | implode | .[0:256]),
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

# ship <stats-repo> <bundle-file> — dispatch a schema 2 bundle to the stats repository.
ship() {
  [ $# -eq 2 ] || refuse "ship needs the stats repository and a bundle"
  local stats=$1 file=$2 record
  matches "$stats" "$REPO_REGEX" || refuse "'$stats' is not a repository: <owner>/<name>"
  is_bundle "$file" || die "$file is not a record bundle this script can keep; nothing was shipped."
  jq -e '.schema == 2' "$file" >/dev/null \
    || die "$file is a schema 1 bundle, which a stats repository does not keep; nothing was shipped."
  record=$(jq -c . "$file")
  [ "${#record}" -le "$DISPATCH_LIMIT" ] \
    || die "$file is too large for a workflow dispatch's input (${#record} characters); nothing was shipped."
  gh workflow run gaffer-record.yml --repo "$stats" -f "pr=$(jq -r .pr "$file")" -f "record=$record" </dev/null >&2 \
    || die "$stats refused the dispatch of $file; nothing was shipped."
  say "shipped $(jq '.records | length' "$file") record(s) of $(jq -r '"\(.repo)#\(.pr)"' "$file") to $stats."
}

bundle_records() {
  local repo='' f
  if [ "${1:-}" = --repo ]; then
    [ $# -ge 2 ] || refuse "--repo needs a value"
    repo=$2
    matches "$repo" "$REPO_REGEX" || refuse "'$repo' is not a repository: <owner>/<name>"
    shift 2
  fi
  [ $# -ge 2 ] || refuse "bundle needs a pull request number and a record"
  local number=$1
  shift
  [[ $number =~ ^[1-9][0-9]*$ ]] || refuse "'$number' is not a pull request number"
  for f in "$@"; do [ "$f" != --repo ] || refuse "--repo goes before the pull request number"; done
  if [ -n "$repo" ]; then
    jq -s -c --arg repo "$repo" --argjson pr "$number" '{schema: 2, repo: $repo, pr: $pr, records: .}' "$@"
  else
    jq -s -c --argjson pr "$number" '{schema: 1, pr: $pr, records: .}' "$@"
  fi
}

# Whether a file is one bundle of records, with nothing in it but what a record may hold. Strict
# because the artifact's contents end up in a description: every string value is held to a pattern.
BUNDLE_SHAPE="$TITLE_UNSAFE"'
  def count: type == "number" and . >= 0 and . == floor;
  def only(allowed): type == "object" and ((keys - allowed) == []);
  def figures(allowed): only(allowed) and all(.[]; type == "number");
  def cost: only(["type", "modelUsage", "usage", "total_cost_usd"]) and .type == "result"
    and ((has("modelUsage") | not) or (.modelUsage | type == "object"
      and all(.[]; figures(["inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "costUSD"]))))
    and ((has("usage") | not) or (.usage | figures(["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"])))
    and ((has("total_cost_usd") | not) or (.total_cost_usd | type == "number"));
  def matches(pattern): type == "string" and test(pattern);
  def time: matches("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z");
  def sha: . == null or matches("\\A[0-9a-f]{7,64}\\z");
  def run_name: matches("\\A(Build|Verify|Raise PR|Pre-review|PR Review|Refresh|Review [1-9][0-9]{0,3})\\z");
  def counted: (has("findings") | not) or (.findings
    | only(["critical", "major", "minor", "mechanical", "fixed", "left"]) and all(.[]; . == null or count));
  def record: only(["run", "at", "commit", "cost", "findings"])
    and (.run | run_name) and (.at | time) and (.commit | sha) and (.cost == null or (.cost | cost)) and counted;
  # Schema 2. The title is the one string no pattern can hold, so it is bounded and holds no code
  # point TITLE_UNSAFE names. A renderer escapes any `|` in it.
  def added_deleted: only(["added", "deleted"]) and has("added") and has("deleted") and all(.[]; count);
  def close: only(["title", "merged", "closedAt", "lines"])
    and (.title | type == "string" and length <= 256 and (explode | any(unsafe) | not))
    and (.merged | type == "boolean") and (.closedAt | time)
    and (.lines | only(["code", "tests", "docs"]) and has("code") and has("tests") and has("docs")
      and all(.[]; added_deleted));
  def review: only(["risk", "humanReview"])
    and ((has("risk") | not) or (.risk | IN("Low", "Medium", "High")))
    and ((has("humanReview") | not) or (.humanReview | IN("Optional", "Light", "Detailed")));
  def record2: type == "object"
    and (.id | matches("\\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\\z"))
    and (.at | time) and (.commit | sha) and (.variant == "control")
    and if .run == "Closed" then only(["id", "run", "at", "commit", "variant", "close"]) and (.close | close)
      else only(["id", "run", "at", "commit", "model", "effort", "variant", "cost", "findings", "review"])
        and (.run | run_name) and has("model") and has("effort")
        and (.model == null or (.model | matches("\\A[A-Za-z0-9][A-Za-z0-9._:@/\\[\\]-]{0,99}\\z")))
        and (.effort == null or (.effort | IN("low", "medium", "high", "xhigh", "max")))
        and (.cost == null or (.cost | cost)) and counted
        and ((has("review") | not) or ((.run == "PR Review" or (.run | startswith("Review "))) and (.review | review)))
      end;
  def records(shape): type == "array" and length > 0 and all(.[]; shape);
  length == 1 and (.[0] | type == "object" and (.pr | count and . > 0) and (
    (only(["schema", "pr", "records"]) and .schema == 1 and (.records | records(record)))
    or (only(["schema", "repo", "pr", "records"]) and .schema == 2
      and (.repo | matches("\\A[A-Za-z0-9-]+/(?!\\.+\\z)[A-Za-z0-9._-]+\\z")) and (.records | records(record2)))))'

is_bundle() { jq -e -s "$BUNDLE_SHAPE" "$1" >/dev/null 2>&1; }

check_bundle() {
  [ $# -eq 1 ] || refuse "check needs one file"
  is_bundle "$1" || die "$1 is not a record bundle this script can keep."
}

# The findings rows of a JSON array of records, as the JSON copy holds them: every review run, in
# the order the runs happened, each column a count, null or "unknown". Build, Raise PR and Refresh
# review nothing, so they have no row, and nor does a Closed record.
FINDINGS_ROWS='
  sort_by(.at)
  | map(select(.run | IN("Build", "Raise PR", "Refresh", "Closed") | not))
  | map({run, at, commit, findings: ((.findings // {}) as $f
      | reduce ("critical", "major", "minor", "mechanical", "fixed", "left") as $c
          ({}; .[$c] = (if ($f | has($c)) then $f[$c] else "unknown" end)))})'

# findings_rows_table — the Markdown table of the rows on stdin. The PR Review and follow-up rows
# word a count above nought, as what it counts differs from the chain's rows.
findings_rows_table() {
  jq -r '
    def cell(suffix): if . == null then "—" elif type == "number" and . > 0 and suffix != "" then "\(.) \(suffix)" else tostring end;
    "| Run | Critical | Major | Minor | Mechanical | Fixed | Left |",
    "| --- | --- | --- | --- | --- | --- | --- |",
    (.[] | (.run | startswith("Review ")) as $round | (.run == "PR Review") as $first
      | (if $round then "new" else "" end) as $new
      | "| \(.run) | \(.findings
          | [ (.critical, .major, .minor, .mechanical | cell($new)),
              (.fixed | cell(if $round then "resolved" else "" end)),
              (.left | cell(if $first then "open" else "" end)) ]
          | join(" | ")) |")'
}

findings_block() {
  local rows=$1
  printf '%s\n\n---\n\n' "$FINDINGS_MARKER"
  findings_rows_table <<<"$rows"
  printf '\nKey: `—` not looked for · `0` looked, none found\n'
  printf '\n%s\n%s\n-->\n' "$DATA_MARKER" "$(jq -c '{schema: 1, rows: .}' <<<"$rows")"
}

print_findings_table() {
  [ $# -ge 1 ] || refuse "findings-table needs a record"
  local rows
  rows=$(jq -s -c "$FINDINGS_ROWS" "$@")
  [ "$rows" = '[]' ] || findings_rows_table <<<"$rows"
}

publish() {
  [ $# -eq 1 ] || refuse "publish needs one pull request URL"
  local url=$1
  [[ $url =~ $PR_URL ]] || refuse "'$url' is not a pull request URL"
  local repo=${BASH_REMATCH[1]} number=${BASH_REMATCH[2]}
  local name="gaffer-record-pr$number"

  local tmp
  tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT

  # Only artifacts of runs on the repository's own commits: a fork's pull request runs its own
  # workflow files, and could upload anything under this name.
  local runs run
  runs=$(gh api --paginate "repos/$repo/actions/artifacts?name=$name&per_page=100" \
    --jq '.artifacts[] | select(.expired == false and .workflow_run.head_repository_id == .workflow_run.repository_id) | .workflow_run.id' </dev/null) \
    || die "could not list the records of $url; its description is unchanged."
  for run in $(sort -n -u <<<"$runs"); do
    gh run download "$run" --repo "$repo" --name "$name" --dir "$tmp/runs/$run" </dev/null >&2 \
      || die "could not download the record run $run kept for $url; its description is unchanged."
  done

  local file
  local -a bundles=()
  for file in "$tmp"/runs/*/*.json; do
    [ -f "$file" ] || continue
    if is_bundle "$file" && jq -e --argjson pr "$number" --arg repo "$repo" \
        '.pr == $pr and (.schema == 1 or (.repo | ascii_downcase) == ($repo | ascii_downcase))' "$file" >/dev/null; then
      bundles+=("$file")
    else
      say "skipped ${file#"$tmp"/runs/}, which is not a record of this pull request."
    fi
  done
  if [ "${#bundles[@]}" = 0 ]; then
    [ -z "$runs" ] || die "could read none of the records kept for $url; its description is unchanged."
    say "$url has no records; its description is unchanged."
    return
  fi
  local records
  records=$(jq -s -c '[.[].records[]] | sort_by(.at)' "${bundles[@]}")

  local pr_json body author
  pr_json=$(gh pr view "$number" --repo "$repo" --json body </dev/null) \
    || die "could not read $url; its description is unchanged."
  body=$(jq -r '.body // ""' <<<"$pr_json" | tr -d '\r') \
    || die "the description of $url was unreadable; it is unchanged."
  # Published before: what is there is dropped, cost footer included, and rebuilt below.
  if [ -n "$(MARKER=$FINDINGS_MARKER split_body after <<<"$body")" ]; then
    body=$(MARKER=$FINDINGS_MARKER split_body before <<<"$body")
    body=$(split_body before <<<"$body")
  fi
  author=$(split_body before <<<"$body")
  read_rows < <(split_body after <<<"$body")

  local i=0 record run_name tokens cents
  while IFS= read -r record; do
    i=$((i + 1))
    run_name=$(jq -r .run <<<"$record")
    jq -c .cost <<<"$record" > "$tmp/cost-$i.json"
    IFS=$'\t' read -r tokens cents < <(read_usage "$tmp/cost-$i.json")
    [[ "$tokens" =~ ^[0-9]+$ ]] || tokens=unknown
    [[ "$cents" =~ ^[0-9]+$ ]] || cents=unknown
    row_name+=("$run_name"); row_tokens+=("$tokens"); row_cents+=("$cents")
  done < <(jq -c '.[] | select(.cost != null)' <<<"$records")

  {
    if [ -n "$author" ]; then printf '%s\n\n' "$author"; fi
    findings_block "$(jq -c "$FINDINGS_ROWS" <<<"$records")"
    if [ "${#row_name[@]}" -gt 0 ]; then
      printf '\n%s\n\n---\n\n' "$MARKER"
      table
    fi
  } > "$tmp/body.md"

  gh pr edit "$number" --repo "$repo" --body-file "$tmp/body.md" >/dev/null </dev/null \
    || die "could not update the description of $url; it is unchanged, and its records are not published."
  say "$url: published $(jq length <<<"$records") record(s)."
}

record_main() {
  local command=${1:-}
  [ $# -eq 0 ] || shift
  case $command in
    make) make_record "$@" ;;
    close) close_record "$@" ;;
    stats-repo) stats_repo "$@" ;;
    ship) ship "$@" ;;
    bundle) bundle_records "$@" ;;
    check) check_bundle "$@" ;;
    findings-table) print_findings_table "$@" ;;
    publish) publish "$@" ;;
    *) refuse "unknown command '$command'" ;;
  esac
}

record_main "$@"
