#!/usr/bin/env bash
#
# stats.sh — keep a stats repository's records, and build its extracts from them.
#
# A stats repository (docs/chain.md → Setting up a stats repository) holds one file per schema 2
# record under records/<owner>/<repo>/<pr>/, and out/, which this script regenerates whole from
# those files and nothing else. Its workflows call this script from gaffer's main.
#
# STORE. Each record of a bundle pr-record.sh checks goes to
# records/<owner>/<repo>/<pr>/<at>-<run-slug>-<id8>.json, <at> with its colons made dashes and
# <id8> the first 8 characters of the record's id. A path that already exists is left alone, so a
# record delivered twice is stored once and a hand correction to it stands. A pull request's records
# join an existing folder whose name differs only in case, and that folder keeps its spelling. Where
# several match, one already holding the pull request wins, then one spelled exactly as sent; a
# record any of them holds is not stored again.
#
# BUILD. out/costs.csv and out/findings-counts.csv, a row per pull request with a Closed record
# (docs/chain.md → The columns of the extracts describes every column); out/findings.csv, a row per
# finding any record lists, its outcome the latest word on it (docs/chain.md → The findings
# extract); and out/records.jsonl, every record with its repository and pull request. Anything
# under records/ that is not one record in its own file at records/<owner>/<repo>/<pr>/<name>.json,
# or a record kept twice, fails the build, naming it, and leaves out/ as it was.
#
# Prerequisites: jq on PATH. Tests: stats.tests.sh beside this file.
#
#   Usage:  stats.sh store <bundle-file> [<stats-repo-root>]
#           stats.sh build [<stats-repo-root>]

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECORD="$HERE/pr-record.sh"

usage() {
  echo "usage: stats.sh store <bundle-file> [<stats-repo-root>]" >&2
  echo "       stats.sh build [<stats-repo-root>]" >&2
}
refuse() { echo "stats: $1" >&2; usage; exit 1; }
say() { echo "stats: $*"; }
die() { echo "stats: $*" >&2; exit 1; }

# is_record_bundle <file> — whether pr-record.sh keeps it as a bundle.
is_record_bundle() { bash "$RECORD" check "$1" >/dev/null 2>&1; }

# folder_for <root> <repo> <pr> — the <owner>/<repo> under records/ that this pull request's records
# go to: <repo> as sent where no folder matches it.
folder_for() {
  local root=$1 repo=$2 pr=$3 folder listing= rank best=$2 best_rank=4
  if [ -d "$root/records" ]; then
    listing=$(find "$root/records" -mindepth 2 -maxdepth 2 -type d | LC_ALL=C sort) || return 1
  fi
  while IFS= read -r folder; do
    folder=${folder#"$root/records/"}
    [ "${folder,,}" = "${repo,,}" ] || continue
    rank=0
    [ -d "$root/records/$folder/$pr" ] || rank=2
    [ "$folder" = "$repo" ] || rank=$((rank + 1))
    if [ "$rank" -lt "$best_rank" ]; then best=$folder best_rank=$rank; fi
  done <<<"$listing"
  echo "$best"
}

store() {
  [ $# -ge 1 ] && [ $# -le 2 ] || refuse "store needs a bundle"
  local file=$1 root=${2:-.}
  is_record_bundle "$file" || die "$file is not a schema 2 record bundle; nothing was stored."
  local repo pr
  repo=$(jq -r .repo "$file")
  pr=$(jq -r .pr "$file")
  [[ $pr =~ ^[1-9][0-9]*$ ]] || die "$file names the pull request '$pr'; nothing was stored."
  # The repository becomes two directories: neither may climb out of records/, nor be git's own.
  case "/$repo/" in */./* | */../* | */.git/*) die "$file names the repository '$repo'; nothing was stored." ;; esac
  repo=$(folder_for "$root" "$repo" "$pr") || die "$root/records could not be listed; nothing was stored."
  local dir="$root/records/$repo/$pr" kept=0 skipped=0 i path held
  local -a names records
  mapfile -t names < <(jq -r '.records[] | "\(.at | gsub(":"; "-"))-\(.run | ascii_downcase | gsub(" "; "-"))-\(.id[0:8])"' "$file")
  mapfile -t records < <(jq -c '.records[]' "$file")
  mkdir -p "$dir"
  for i in "${!names[@]}"; do
    path="$dir/${names[i]}.json"
    # A split pull request's other folder may be the one that holds it.
    held=$(find "$root/records" -mindepth 4 -maxdepth 4 -ipath "*/records/$repo/$pr/${names[i]}.json")
    if [ -n "$held" ]; then
      skipped=$((skipped + 1))
    else
      printf '%s\n' "${records[i]}" > "$path"
      kept=$((kept + 1))
    fi
  done
  say "$repo#$pr: stored $kept record(s), $skipped already kept."
}

# One row per closed pull request, from every record (records.jsonl, slurped). A cost that could
# not be read in full is null, and so is a stage any of whose runs has one: a partial sum would
# read as the whole. A run's tokens are null on the same terms, every model's four figures or none,
# and so is a row with such a run. They are kept in tenths of a million, as the CSV shows them.
# A stage's findings counts follow the same rule: one run's, or the runs' sum, except Left, which
# is the latest run's; a count any of its runs did not give is null.
ROWS='
  def total: map(numbers) | if length == 0 then null else add end;
  def cents: .cost as $c
    | (if ($c.total_cost_usd | type) == "number" then $c.total_cost_usd
       elif ($c.modelUsage // {} | length) > 0 and all($c.modelUsage[]; .costUSD | type == "number")
       then [$c.modelUsage[].costUSD] | add
       else null end)
    | if . == null then null else (. * 100 | round) end;
  def complete: if all(.[]; type == "number") then add else null end;
  def tokens: .cost as $c
    | if ($c.modelUsage // {} | length) > 0
      then [$c.modelUsage[] | [.inputTokens, .outputTokens, .cacheReadInputTokens, .cacheCreationInputTokens] | complete] | complete
      else [$c.usage // {} | .input_tokens, .output_tokens, .cache_creation_input_tokens, .cache_read_input_tokens] | complete end;
  def sum_of(f): [.[] | select(.run | f) | cents] | if length == 0 or any(. == null) then null else add end;
  def size: .added + .deleted;
  def counts(f): [.[] | select(.run | f)] | sort_by(.at, .id) as $runs
    | ["critical", "major", "minor", "mechanical", "fixed", "left"]
    | map(. as $k | [$runs[] | .findings | if type == "object" then .[$k] else null end]
        | if length == 0 or any(.[]; type != "number") then null elif $k == "left" then last else add end);
  group_by([.repo, .pr])
  | map((map(select(.run == "Closed")) | sort_by(.close.closedAt) | last) as $closed
    | select($closed != null)
    | (map(select(.run == "PR Review")) | sort_by(.at) | first) as $first
    | {repo: .[0].repo, pr: .[0].pr, merged: $closed.close.merged,
       closed: $closed.close.closedAt,
       code: ($closed.close.lines.code | size), tests: ($closed.close.lines.tests | size),
       docs: ($closed.close.lines.docs | size),
       risk: $first.review.risk, human: $first.review.humanReview,
       build: sum_of(. == "Build"), verify: sum_of(. == "Verify"), raise: sum_of(. == "Raise PR"),
       prereview: sum_of(. == "Pre-review"), review: sum_of(. == "PR Review"), followup1: sum_of(. == "Review 1"),
       followup2: sum_of(startswith("Review ") and . != "Review 1"), refresh: sum_of(. == "Refresh"),
       tokens: (map(select(.run != "Closed") | tokens)
         | if length == 0 or any(. == null) then null else add / 100000 | round end),
       findings: [counts(. == "Verify"), counts(. == "Pre-review"), counts(. == "PR Review"),
                  counts(. == "Review 1"), counts(startswith("Review ") and . != "Review 1")]}
    | .chain = ([.build, .verify, .raise, .prereview] | total)
    | .reviews = ([.review, .followup1, .followup2] | total)
    | .total = ([.chain, .reviews, .refresh] | total))
  | sort_by(.repo, .pr)'

# A field a spreadsheet would read as a formula is opened with a quote mark.
CSV_TEXT='
  def q: if . == null then "\"\"" else (if test("^[=+@-]") then "'"'"'" + . else . end) | "\"\(gsub("\""; "\"\""))\"" end;'

CSV="$CSV_TEXT"'
  def money: if . == null then "" elif . < 0 then "-" + (-. | money)
    else "\((. / 100) | floor).\(. % 100 | tostring | if length == 1 then "0" + . else . end)" end;
  def millions: if . == null then "" elif . < 0 then "-" + (-. | millions) else "\(. / 10 | floor).\(. % 10)" end;
  "Repo,PR,Url,Merged,Closed,CodeLines,TestLines,DocsLines,Risk,HumanReview,BuildCost,VerifyCost,RaisePrCost,PreReviewCost,ChainSubtotalCost,ReviewCost,FollowUp1Cost,FollowUp2Cost,ReviewSubtotalCost,RefreshCost,TotalCost,TotalTokensMillions",
  (.[] | [(.repo | q), .pr, "https://github.com/\(.repo)/pull/\(.pr)", .merged, (.closed[0:10] | q),
      .code, .tests, .docs, (.risk | q), (.human | q),
      ([.build, .verify, .raise, .prereview, .chain, .review, .followup1, .followup2, .reviews, .refresh, .total] | map(money) | join(",")),
      (.tokens | millions)]
    | map(tostring) | join(","))'

# Each stage's six counts, in the order of ROWS' .findings and the header's stages.
FINDINGS="$CSV_TEXT"'
  ["Verify", "PreReview", "PrReview", "FollowUp1", "FollowUp2"] as $stages
  | ["Critical", "Major", "Minor", "Mechanical", "Fixed", "Left"] as $counts
  | (["Repo", "PR"] + [$stages[] as $s | $counts[] as $c | $s + $c] | join(",")),
  (.[] | [(.repo | q), .pr] + (.findings | add | map(. // "")) | map(tostring) | join(","))'

# One row per finding of every record that lists them, pull request by pull request, in the order
# the records were made. A finding a review posted is known by its review's id and its number in
# that review, which is how a later round names it, and the latest settlement of it, by the time of
# the record that made it, is its outcome. One no round settled stays as the run recorded it. Where
# the outcome is open and the pull request has a Closed record, it is left, unresolved at close.
# A settlement reaches the findings of its own repository and pull request only.
FINDING_ROWS='
  def outcome_of($settled; $closed):
    . as {r: $r, i: $i}
    | ([$settled[] | select(.review == $r.reviewId and .n == $i.n)] | last) as $s
    | (if $i.verdict == "rejected" then {}
       elif $s != null then {outcome: $s.outcome}
       else {outcome: $i.outcome, reason: $i.reason} end)
    | if .outcome == "open" and $closed then {outcome: "left", reason: "unresolved-at-close"} else . end;
  group_by([.repo, .pr])
  | map(. as $recs
    | any($recs[]; .run == "Closed") as $closed
    | ([$recs[] | select(.settled != null) | . as $r | $r.settled[] | . + {at: $r.at, id: $r.id}] | sort_by(.at, .id)) as $settled
    | $recs[] | select(.items != null) | . as $r
    | .items[] | . as $i
    | ({r: $r, i: $i} | outcome_of(if $r.reviewId == null or $i.n == null then [] else $settled end; $closed)) as $o
    | {repo: $r.repo, pr: $r.pr, at: $r.at, id: $r.id, stage: $r.run, commit: $r.commit, model: $r.model,
       effort: $r.effort, review: $r.reviewId, n: $i.n, severity: $i.severity, kind: $i.kind,
       file: $i.file, line: $i.line, summary: $i.summary, verdict: $i.verdict,
       outcome: $o.outcome, reason: $o.reason})
  | flatten | sort_by(.repo, .pr, .at, .id)'

FINDING_CSV="$CSV_TEXT"'
  "Repo,PR,Stage,Commit,Model,Effort,Review,N,Severity,Kind,File,Line,Summary,Verdict,Outcome,Reason",
  (.[] | [(.repo | q), .pr, (.stage | q), (.commit | q), (.model | q), (.effort | q), (.review // ""), (.n // ""),
      (.severity | q), (.kind | q), (.file | q), (.line // ""), (.summary | q), (.verdict | q), (.outcome | q), (.reason | q)]
    | map(tostring) | join(","))'

build() {
  [ $# -le 1 ] || refuse "build takes at most the stats repository's root"
  local root=${1:-.}
  local tmp stray
  # Beside out/, so the move into place is a rename.
  tmp=$(mktemp -d "$root/.stats-build.XXXXXX")
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  mkdir -p "$tmp/out"
  : > "$tmp/out/records.jsonl"

  # Each pull request's records are checked as one bundle, and a refused one file by file, to name
  # the file at fault.
  if [ -d "$root/records" ]; then
    stray=$(cd "$root" && find records -mindepth 1 ! -type d \( -empty -o -name '.*' -o ! -name '*.json' -o ! -path 'records/*/*/*/*' -o -path 'records/*/*/*/*/*' \) | sort | head -1)
    [ -z "$stray" ] || die "$stray is not a record file at records/<owner>/<repo>/<pr>/<name>.json; out/ is unchanged."
  fi
  local dir repo pr file dupe
  local -a files
  while IFS= read -r dir; do
    repo=${dir#"$root/records/"}; repo=${repo%/*}
    pr=${dir##*/}
    [[ $pr =~ ^[1-9][0-9]*$ ]] || die "$dir is not a pull request's directory; out/ is unchanged."
    files=("$dir"/*.json)
    [ -e "${files[0]}" ] || die "${dir#"$root"/} holds no record file; out/ is unchanged."
    if ! jq -s -c --arg repo "$repo" --argjson pr "$pr" '{schema: 2, repo: $repo, pr: $pr, records: .}' "${files[@]}" > "$tmp/bundle.json" 2>/dev/null \
        || ! is_record_bundle "$tmp/bundle.json" || [ "$(jq '.records | length' "$tmp/bundle.json")" != "${#files[@]}" ]; then
      for file in "${files[@]}"; do
        jq -s -e 'length == 1' "$file" >/dev/null 2>&1 \
          && jq -c --arg repo "$repo" --argjson pr "$pr" '{schema: 2, repo: $repo, pr: $pr, records: [.]}' "$file" > "$tmp/one.json" 2>/dev/null \
          && is_record_bundle "$tmp/one.json" \
          || die "${file#"$root"/} is not a record this schema keeps; out/ is unchanged."
      done
      die "the records in ${dir#"$root"/} cannot be read together; out/ is unchanged."
    fi
    dupe=$(jq -r '[.records[].id] | group_by(.) | map(select(length > 1)[0]) | first // empty' "$tmp/bundle.json")
    [ -z "$dupe" ] || die "${dir#"$root"/} keeps the record $dupe more than once; out/ is unchanged."
    jq -c '.repo as $repo | .pr as $pr | .records[] | {repo: $repo, pr: $pr} + .' "$tmp/bundle.json" >> "$tmp/out/records.jsonl"
  done < <([ -d "$root/records" ] && find "$root/records" -mindepth 3 -maxdepth 3 -type d | sort)

  jq -s -c 'sort_by(.repo, .pr, .at, .id) | .[]' "$tmp/out/records.jsonl" > "$tmp/records.jsonl"
  mv "$tmp/records.jsonl" "$tmp/out/records.jsonl"
  jq -s -c "$ROWS" "$tmp/out/records.jsonl" > "$tmp/rows.json"
  jq -r "$CSV" "$tmp/rows.json" > "$tmp/out/costs.csv"
  jq -r "$FINDINGS" "$tmp/rows.json" > "$tmp/out/findings-counts.csv"
  jq -s -c "$FINDING_ROWS" "$tmp/out/records.jsonl" | jq -r "$FINDING_CSV" > "$tmp/out/findings.csv"

  rm -rf "$root/out"
  mv "$tmp/out" "$root/out"
  say "built out/ from $(wc -l < "$root/out/records.jsonl" | tr -d ' ') record(s), $(jq length "$tmp/rows.json") closed pull request(s)."
}

main() {
  local command=${1:-}
  [ $# -eq 0 ] || shift
  command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
  case $command in
    store) store "$@" ;;
    build) build "$@" ;;
    *) refuse "unknown command '$command'" ;;
  esac
}

main "$@"
