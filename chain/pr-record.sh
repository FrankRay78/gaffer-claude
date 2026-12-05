#!/usr/bin/env bash
#
# pr-record.sh — make the record of a run, and publish a closed pull request's records into its
# description.
#
# A RECORD is one run's name, time, reviewed commit, cost and findings counts. chain.sh makes one
# per stage, and a repository's workflows one per posted review round and per refresh agent
# session. Records are kept as workflow artifacts named gaffer-record-pr<N>, where no reviewing run
# reads them, and `publish` puts them in the description once the pull request has closed. A
# record never holds report text.
#
# FINDINGS. An object keyed critical, major, minor, mechanical, fixed and left. In a record a whole
# number is a count, null is "not looked for", and a missing key, or no object at all, is a count
# that could not be read.
#
# WHAT PUBLISHING OWNS. The findings block, from its marker down, and the cost footer under it
# (pr-cost-footer.sh). The first publish keeps and extends a cost footer already there; where the
# findings block is already there (a reopened pull request), both are rebuilt from the records
# alone. No records, no write.
#
# Prerequisites: jq on PATH; for `publish`, gh signed in with permission to read the repository's
# artifacts and edit the pull request. Tests: pr-record.tests.sh beside this file.
#
#   Usage:  pr-record.sh make (--run <name> | --follow-up <n>) --result <file> [--at <time>]
#                  [--commit <sha>] (--findings <json> | --findings-from-report | --no-findings)
#           pr-record.sh bundle <pr-number> <record-file>...
#           pr-record.sh check <bundle-file>
#           pr-record.sh findings-table <record-file>...
#           pr-record.sh publish <pull-request-url>

set -euo pipefail

# shellcheck source=pr-cost-footer.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-cost-footer.sh"

FINDINGS_MARKER='<!-- pr-findings -->'
DATA_MARKER='<!-- pr-findings-data'

usage() {
  echo "usage: pr-record.sh make (--run <name> | --follow-up <n>) --result <file> [--at <time>] [--commit <sha>] (--findings <json> | --findings-from-report | --no-findings)" >&2
  echo "       pr-record.sh bundle <pr-number> <record-file>..." >&2
  echo "       pr-record.sh check <bundle-file>" >&2
  echo "       pr-record.sh findings-table <record-file>..." >&2
  echo "       pr-record.sh publish <pull-request-url>" >&2
}
refuse() { echo "pr-record: $1" >&2; usage; exit 1; }
say() { echo "pr-record: $*"; }
die() { echo "pr-record: $*" >&2; exit 1; }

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

  jq -n -c --arg run "$run" --arg at "$at" --arg commit "$commit" --argjson cost "$(cost_of "$result")" --arg findings "$findings" '
    {run: $run, at: $at, commit: (if $commit == "" then null else $commit end), cost: $cost}
    + (if $findings == "" then {} else {findings: ($findings | fromjson)} end)'
}

bundle_records() {
  [ $# -ge 2 ] || refuse "bundle needs a pull request number and a record"
  local number=$1
  shift
  [[ $number =~ ^[1-9][0-9]*$ ]] || refuse "'$number' is not a pull request number"
  jq -s -c --argjson pr "$number" '{schema: 1, pr: $pr, records: .}' "$@"
}

# Whether a file is one bundle of records, with nothing in it but what a record may hold. Strict
# because the artifact's contents end up in a description: every string value is held to a pattern.
BUNDLE_SHAPE='
  def count: type == "number" and . >= 0 and . == floor;
  def only(allowed): type == "object" and ((keys - allowed) == []);
  def figures(allowed): only(allowed) and all(.[]; type == "number");
  def cost: only(["type", "modelUsage", "usage", "total_cost_usd"]) and .type == "result"
    and ((has("modelUsage") | not) or (.modelUsage | type == "object"
      and all(.[]; figures(["inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "costUSD"]))))
    and ((has("usage") | not) or (.usage | figures(["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"])))
    and ((has("total_cost_usd") | not) or (.total_cost_usd | type == "number"));
  def matches(pattern): type == "string" and test(pattern);
  def record: only(["run", "at", "commit", "cost", "findings"])
    and (.run | matches("\\A(Build|Verify|Raise PR|Pre-review|PR Review|Refresh|Review [1-9][0-9]{0,3})\\z"))
    and (.at | matches("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z"))
    and (.commit == null or (.commit | matches("\\A[0-9a-f]{7,64}\\z")))
    and (.cost == null or (.cost | cost))
    and ((has("findings") | not) or (.findings
      | only(["critical", "major", "minor", "mechanical", "fixed", "left"]) and all(.[]; . == null or count)));
  length == 1 and (.[0] | only(["schema", "pr", "records"]) and .schema == 1 and (.pr | count and . > 0)
    and (.records | type == "array" and length > 0 and all(.[]; record)))'

is_bundle() { jq -e -s "$BUNDLE_SHAPE" "$1" >/dev/null 2>&1; }

check_bundle() {
  [ $# -eq 1 ] || refuse "check needs one file"
  is_bundle "$1" || die "$1 is not a record bundle this script can keep."
}

# The findings rows of a JSON array of records, as the JSON copy holds them: every review run, in
# the order the runs happened, each column a count, null or "unknown". Build, Raise PR and Refresh
# review nothing, so they have no row.
FINDINGS_ROWS='
  sort_by(.at)
  | map(select(.run | IN("Build", "Raise PR", "Refresh") | not))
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
      | "| \(.run)\(if .run == "Verify" then " ¹" else "" end) | \(.findings
          | [ (.critical, .major, .minor, .mechanical | cell($new)),
              (.fixed | cell(if $round then "resolved" else "" end)),
              (.left | cell(if $first then "open" else "" end)) ]
          | join(" | ")) |")'
}

findings_block() {
  local rows=$1
  printf '%s\n\n---\n\n' "$FINDINGS_MARKER"
  findings_rows_table <<<"$rows"
  printf '\n¹ Verify rates on its own scale: Blocker is shown as Critical, Important as Major, Suggestion as Minor. It has no mechanical category.\n'
  printf '\nCounts are each run'\''s own report. The same defect may appear in more than one row, so there is no total. `—` means the run did not look for that kind of item — verify has no mechanical category, and a review run without notes looks for no Minor or mechanical ones — which is not the same as `0`.\n'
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
    if is_bundle "$file" && [ "$(jq -r .pr "$file")" = "$number" ]; then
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
    bundle) bundle_records "$@" ;;
    check) check_bundle "$@" ;;
    findings-table) print_findings_table "$@" ;;
    publish) publish "$@" ;;
    *) refuse "unknown command '$command'" ;;
  esac
}

record_main "$@"
