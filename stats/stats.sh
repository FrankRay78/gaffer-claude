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
# <id8> the first 8 characters of the record's id. A record whose path already exists, or whose id the
# pull request already holds, is not written, so a record delivered twice is stored once and a hand
# correction to it stands. A pull request's records join an existing folder whose name differs only in
# case, and that folder keeps its spelling. Where several match, one already holding the pull request
# wins, then one spelled exactly as sent; a record any of them holds is not stored again.
#
# SOURCES. Where sources.txt is at the stats repository's root, `store` takes a bundle only from a
# repository it lists (docs/chain.md → Setting up a stats repository), and from none where the list
# cannot be used. `build` does not read it.
#
# BUILD. out/costs.csv and out/findings-counts.csv, a row per pull request with a Closed record
# (docs/chain.md → The columns of the extracts describes every column); out/findings.csv, a row per
# finding any record lists, its outcome the latest word on it (docs/chain.md → The findings
# extract); and out/records.jsonl, every record with its repository and pull request.
#
# Stored records are not held to pr-record.sh's shape check again. A file the build cannot read is
# left where it is and named, in the output and in out/build-errors.txt, and the build still succeeds.
# So is an empty pull request folder and, where a pull request holds a record more than once, every
# copy but the one whose name sorts last. A build that fails leaves out/ as it was: in
# gaffer-record.yml the record for the pull request is then not kept, and the job is run again once
# the cause in its log is fixed.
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

# An entry of sources.txt, in the characters pr-record.sh's shape check allows a repository name,
# plus *.
ENTRY='^[A-Za-z0-9*-]+/[A-Za-z0-9._*-]+$'

# check_source <root> <repo> — stop unless <root> has no sources.txt, or a usable one listing <repo>.
check_source() {
  local list="$1/sources.txt" repo=$2 content line entries=0 listed=
  # A link to nothing is a list that cannot be read, not a missing one.
  [ -e "$list" ] || [ -L "$list" ] || return 0
  [ -f "$list" ] && content=$(cat "$list") \
    || die "sources.txt cannot be read, so every delivery is refused; nothing was stored."
  # The bracket ranges in ENTRY are ASCII's in the C locale alone.
  local LC_ALL=C
  # A byte-order mark is no part of the first entry.
  content=${content#$'\xef\xbb\xbf'}
  while IFS= read -r line; do
    line=${line%$'\r'}
    [[ $line =~ [^[:space:]] ]] || continue
    # ${line@Q} shows a stray space or unprintable character.
    [[ $line =~ $ENTRY && ! $line =~ /\.+$ ]] \
      || die "sources.txt holds ${line@Q}, which is not <owner>/<name> with an optional *, so every delivery is refused; nothing was stored."
    entries=$((entries + 1))
    # Each side of the slash apart, so that no * reaches across it.
    if [[ ${repo%/*} == ${line%/*} && ${repo#*/} == ${line#*/} ]]; then listed=1; fi
  done <<<"$content"
  [ "$entries" -gt 0 ] || die "sources.txt is empty, so every delivery is refused; nothing was stored."
  [ -n "$listed" ] || die "$repo is not on the list in sources.txt; nothing was stored."
}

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
  # The name as sent, before it takes an existing folder's spelling.
  check_source "$root" "$repo"
  repo=$(folder_for "$root" "$repo" "$pr") || die "$root/records could not be listed; nothing was stored."
  local dir="$root/records/$repo/$pr" kept=0 skipped=0 i path held
  local -a names ids records
  mapfile -t ids < <(jq -r '.records[].id' "$file")
  mapfile -t names < <(jq -r '.records[] | "\(.at | gsub(":"; "-"))-\(.run | ascii_downcase | gsub(" "; "-"))-\(.id[0:8])"' "$file")
  mapfile -t records < <(jq -c '.records[]' "$file")
  mkdir -p "$dir"
  local have
  have=$(for path in "$dir"/*.json; do
    jq -s -r 'if length == 1 then .[0] | objects | .id | strings else empty end' "$path" 2>/dev/null || true
  done)
  for i in "${!names[@]}"; do
    path="$dir/${names[i]}.json"
    # A split pull request's other folder may be the one that holds it.
    held=$(find "$root/records" -mindepth 4 -maxdepth 4 -ipath "*/records/$repo/$pr/${names[i]}.json")
    if [ -n "$held" ] || grep -qxF -- "${ids[i]}" <<<"$have"; then
      skipped=$((skipped + 1))
    else
      printf '%s\n' "${records[i]}" > "$path"
      have+=$'\n'${ids[i]}
      kept=$((kept + 1))
    fi
  done
  say "$repo#$pr: stored $kept record(s), $skipped already kept."
}

# What the build asks of a stored file, apart from its place under records/: one JSON object, in which
# whatever would stop the rows is, where present, an object or a list of objects. Kept apart from
# pr-record.sh's shape check, so that tightening that one never leaves out a record already stored. It
# prints the record's id, JSON-encoded to stay on one line and blank if not a string, then the record
# under the repository and pull request of its folder.
READ='
  def object_or_absent: . == null or type == "object";
  def objects_or_absent: . == null or (type == "array" and all(.[]; type == "object"));
  def readable: type == "object"
    and (.cost | object_or_absent)
    and (.cost.modelUsage | object_or_absent and all(.[]?; object_or_absent))
    and (.cost.usage | object_or_absent)
    and (.close | object_or_absent)
    and (.close.lines | object_or_absent and all(.code, .tests, .docs; object_or_absent))
    and (.review | object_or_absent)
    and (.items | objects_or_absent)
    and (.settled | objects_or_absent);
  if length == 1 and (.[0] | readable)
  then .[0] | (.id | if type == "string" then @json else "" end),
    ({repo: $repo, pr: $pr} + del(.repo, .pr) | tojson)
  else error("unreadable") end'

# A value of a type the extracts cannot show reads as blank, as a missing one does.
VALUES='
  def text: if type == "string" then . else null end;
  def number: if type == "number" then . else null end;
  def flag: if type == "boolean" then . else null end;'

# One row per closed pull request, from every record (records.jsonl, slurped). A cost that could
# not be read in full is null, and so is a stage any of whose runs has one: a partial sum would
# read as the whole. A run's tokens are null on the same terms, every model's four figures or none,
# and so is a row with such a run. They are kept in tenths of a million, as the CSV shows them.
# A stage's findings counts follow the same rule: one run's, or the runs' sum, except Left, which
# is the latest run's; a count any of its runs did not give is null.
ROWS="$VALUES"'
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
  def size: [.added, .deleted] | complete;
  def counts(f): [.[] | select(.run | f)] | sort_by(.at, .id) as $runs
    | ["critical", "major", "minor", "mechanical", "fixed", "left"]
    | map(. as $k | [$runs[] | .findings | if type == "object" then .[$k] else null end]
        | if length == 0 or any(.[]; type != "number") then null elif $k == "left" then last else add end);
  map(.run |= (text // ""))
  | group_by([.repo, .pr])
  | map((map(select(.run == "Closed")) | sort_by(.close.closedAt) | last) as $closed
    | select($closed != null)
    | (map(select(.run == "PR Review")) | sort_by(.at) | first) as $first
    | {repo: .[0].repo, pr: .[0].pr, merged: ($closed.close.merged | flag),
       closed: ($closed.close.closedAt | text),
       code: ($closed.close.lines.code | size), tests: ($closed.close.lines.tests | size),
       docs: ($closed.close.lines.docs | size),
       risk: ($first.review.risk | text), human: ($first.review.humanReview | text),
       build: sum_of(. == "Build"), verify: sum_of(. == "Verify"), raise: sum_of(. == "Raise PR"),
       prereview: sum_of(. == "Pre-review"), review: sum_of(. == "PR Review"), followup1: sum_of(. == "Review 1"),
       # Refresh: nothing makes one now; kept for records already stored.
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
    | map(if . == null then "" else tostring end) | join(","))'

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
FINDING_ROWS="$VALUES"'
  def outcome_of($settled; $closed):
    . as {r: $r, i: $i}
    | ([$settled[] | select(.review == $r.reviewId and .n == $i.n)] | last) as $s
    | (if $i.verdict == "rejected" then {}
       elif $s != null then {outcome: $s.outcome}
       else {outcome: $i.outcome, reason: $i.reason} end)
    | if .outcome == "open" and $closed then {outcome: "left", reason: "unresolved-at-close"} else . end;
  map(.run |= (text // ""))
  | group_by([.repo, .pr])
  | map(. as $recs
    | any($recs[]; .run == "Closed") as $closed
    | ([$recs[] | select(.settled != null) | . as $r | $r.settled[] | . + {at: $r.at, id: $r.id}] | sort_by(.at, .id)) as $settled
    | $recs[] | select(.items != null) | . as $r
    | .items[] | . as $i
    | ({r: $r, i: $i} | outcome_of(if $r.reviewId == null or $i.n == null then [] else $settled end; $closed)) as $o
    | {repo: $r.repo, pr: $r.pr, at: $r.at, id: $r.id, stage: $r.run, commit: ($r.commit | text),
       model: ($r.model | text), effort: ($r.effort | text), review: ($r.reviewId | number),
       n: ($i.n | number), severity: ($i.severity | text), kind: ($i.kind | text), file: ($i.file | text),
       line: ($i.line | number), summary: ($i.summary | text), verdict: ($i.verdict | text),
       outcome: ($o.outcome | text), reason: ($o.reason | text)})
  | flatten | sort_by(.repo, .pr, .at, .id)'

FINDING_CSV="$CSV_TEXT"'
  "Repo,PR,Stage,Commit,Model,Effort,Review,N,Severity,Kind,File,Line,Summary,Verdict,Outcome,Reason",
  (.[] | [(.repo | q), .pr, (.stage | q), (.commit | q), (.model | q), (.effort | q), (.review // ""), (.n // ""),
      (.severity | q), (.kind | q), (.file | q), (.line // ""), (.summary | q), (.verdict | q), (.outcome | q), (.reason | q)]
    | map(tostring) | join(","))'

build() {
  [ $# -le 1 ] || refuse "build takes at most the stats repository's root"
  local root=${1:-.}
  local tmp
  # Beside out/, so the move into place is a rename.
  tmp=$(mktemp -d "$root/.stats-build.XXXXXX")
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  mkdir -p "$tmp/out"
  : > "$tmp/out/records.jsonl"

  # The bracket ranges below are ASCII's in the C locale alone.
  local LC_ALL=C
  local file out id record key rc
  local -a left=()
  local -A seen=()
  if [ -d "$root/records" ]; then
    # Every file, and every empty pull request folder. To a file, so that a failed listing fails the
    # build rather than dropping records.
    (cd "$root" && find records -mindepth 1 \( ! -type d -o -empty -path 'records/*/*/*' ! -path 'records/*/*/*/*' \) -print0) > "$tmp/files"
    # Last name first, so that of two copies of a record the one whose name sorts last is kept.
    LC_ALL=C sort -z -r -o "$tmp/files" "$tmp/files"
    while IFS= read -r -d '' file; do
      # 2, 4 and 5 are jq failing to open, parse or accept a file; any other failure says nothing about it.
      if [[ $file =~ ^records/([A-Za-z0-9-]+/[A-Za-z0-9._-]+)/([1-9][0-9]*)/[^/.][^/]*\.json$ ]] \
          && { out=$(jq -s -r --arg repo "${BASH_REMATCH[1]}" --argjson pr "${BASH_REMATCH[2]}" "$READ" "$root/$file" 2>/dev/null) \
            || { rc=$?; [[ $rc == [245] ]] || die "jq failed with status $rc on $file; out/ is unchanged."; false; }; }; then
        { IFS= read -r id; IFS= read -r record; } <<<"$out"
        key=${file%/*}/$id
        if [ -z "$id" ] || [ -z "${seen[$key]:-}" ]; then
          seen[$key]=1
          printf '%s\n' "$record" >> "$tmp/out/records.jsonl"
          continue
        fi
      fi
      left+=("$file")
    done < "$tmp/files"
  fi
  if [ "${#left[@]}" -gt 0 ]; then
    mapfile -t left < <(printf '%s\n' "${left[@]}" | LC_ALL=C sort)
    { echo "Files left out of this build: ${#left[@]}"; printf '%s\n' "${left[@]}"; } > "$tmp/out/build-errors.txt"
  fi

  jq -s -c 'sort_by(.repo, .pr, .at, .id) | .[]' "$tmp/out/records.jsonl" > "$tmp/records.jsonl"
  mv "$tmp/records.jsonl" "$tmp/out/records.jsonl"
  jq -s -c "$ROWS" "$tmp/out/records.jsonl" > "$tmp/rows.json"
  jq -r "$CSV" "$tmp/rows.json" > "$tmp/out/costs.csv"
  jq -r "$FINDINGS" "$tmp/rows.json" > "$tmp/out/findings-counts.csv"
  jq -s -c "$FINDING_ROWS" "$tmp/out/records.jsonl" | jq -r "$FINDING_CSV" > "$tmp/out/findings.csv"

  rm -rf "$root/out"
  mv "$tmp/out" "$root/out"
  for file in "${left[@]}"; do say "left out $file"; done
  say "built out/ from $(wc -l < "$root/out/records.jsonl" | tr -d ' ') record(s), $(jq length "$tmp/rows.json") closed pull request(s), leaving out ${#left[@]} file(s)."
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
