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
# record delivered twice is stored once and a hand correction to it stands.
#
# BUILD. out/costs.md and out/costs.csv, a row per pull request with a Closed record, as the page's
# own text describes; out/records.jsonl, every record with its repository and pull request; and
# out/open.md, the pull requests with records but no Closed record. Anything under records/ that is
# not one record in its own file at records/<owner>/<repo>/<pr>/<name>.json, or a record kept
# twice, fails the build, naming it, and leaves out/ as it was.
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

# is_record_bundle <file> — whether pr-record.sh keeps it as a schema 2 bundle.
is_record_bundle() {
  bash "$RECORD" check "$1" >/dev/null 2>&1 && jq -e '.schema == 2' "$1" >/dev/null 2>&1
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
  local dir="$root/records/$repo/$pr" kept=0 skipped=0 i path
  local -a names records
  mapfile -t names < <(jq -r '.records[] | "\(.at | gsub(":"; "-"))-\(.run | ascii_downcase | gsub(" "; "-"))-\(.id[0:8])"' "$file")
  mapfile -t records < <(jq -c '.records[]' "$file")
  mkdir -p "$dir"
  for i in "${!names[@]}"; do
    path="$dir/${names[i]}.json"
    if [ -e "$path" ]; then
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
# and so is a row with such a run. They are kept in tenths of a million, as the page shows them, so
# the bottom row is the sum of the cells above it.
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
  def uniq: reduce .[] as $x ([]; if any(.[]; . == $x) then . else . + [$x] end);
  def pair: "\(.model // "—") \(.effort // "—")";
  group_by([.repo, .pr])
  | map((map(select(.run == "Closed")) | sort_by(.close.closedAt) | last) as $closed
    | select($closed != null)
    | (map(select(.run == "PR Review")) | sort_by(.at) | first) as $first
    | (map(select(.run != "Closed" and (.model != null or .effort != null))) | sort_by(.at)) as $configured
    | {repo: .[0].repo, pr: .[0].pr, title: $closed.close.title, merged: $closed.close.merged,
       closed: $closed.close.closedAt,
       code: ($closed.close.lines.code | size), tests: ($closed.close.lines.tests | size),
       docs: ($closed.close.lines.docs | size),
       risk: $first.review.risk, human: $first.review.humanReview,
       build: sum_of(. == "Build"), verify: sum_of(. == "Verify"), raise: sum_of(. == "Raise PR"),
       prereview: sum_of(. == "Pre-review"), review: sum_of(. == "PR Review"), followup1: sum_of(. == "Review 1"),
       followup2: sum_of(startswith("Review ") and . != "Review 1"), refresh: sum_of(. == "Refresh"),
       tokens: (map(select(.run != "Closed") | tokens)
         | if length == 0 or any(. == null) then null else add / 100000 | round end),
       configured: ($configured | map(pair) | uniq | map(. as $p
         | "\($p): \([$configured[] | select(pair == $p) | .run] | uniq | join(", "))") | join(" · "))}
    | .chain = ([.build, .verify, .raise, .prereview] | total)
    | .reviews = ([.review, .followup1, .followup2] | total)
    | .total = ([.chain, .reviews, .refresh] | total))
  | sort_by(.closed, .repo, .pr) | reverse'

PAGE='
  def commafy: tostring | if length <= 3 then . else (.[0:-3] | commafy) + "," + .[-3:] end;
  def money: if . == null then "" elif . < 0 then "-" + (-. | money)
    else "$\((. / 100) | floor | commafy).\(. % 100 | tostring | if length == 1 then "0" + . else . end)" end;
  def lines: if . == null then "" else commafy end;
  def text: if . == null then "" else gsub("\\\\"; "\\\\") | gsub("\\|"; "\\|") end;
  def bold: if . == "" then "" else "**\(.)**" end;
  def millions: if . == null then "" elif . < 0 then "-" + (-. | millions) else "\(. / 10 | floor | commafy).\(. % 10)M" end;
  def sum(f): map(f | numbers) | if length == 0 then null else add end;
  "| PR | Title | Closed | Code | Tests | Docs | Risk | Human review | Build | Verify | Raise PR | Pre-review | Chain subtotal | Review | Follow-up 1 | Follow-up 2+ | Review subtotal | Refresh | Total cost | Total tokens | Model and effort |",
  "| --- | --- | --- | ---: | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |",
  (.[] | "| [\(.repo | split("/")[1])#\(.pr)](https://github.com/\(.repo)/pull/\(.pr)) | \(.title | text)\(if .merged then "" else " *(not merged)*" end) | \(.closed[0:10]) | \(.code | lines) | \(.tests | lines) | \(.docs | lines) | \(.risk | text) | \(.human | text) | \([.build, .verify, .raise, .prereview, .chain, .review, .followup1, .followup2, .reviews, .refresh, .total] | map(money) | join(" | ")) | \(.tokens | millions) | \(.configured | text) |"),
  (if length == 0 then empty else
    "| **Total** | | | \([sum(.code), sum(.tests), sum(.docs)] | map(lines | bold) | join(" | ")) | | | \([sum(.build), sum(.verify), sum(.raise), sum(.prereview), sum(.chain), sum(.review), sum(.followup1), sum(.followup2), sum(.reviews), sum(.refresh), sum(.total)] | map(money | bold) | join(" | ")) | \(sum(.tokens) | millions | bold) | |"
  end)'

# A field a spreadsheet would read as a formula is opened with a quote mark.
CSV='
  def q: if . == null then "\"\"" else (if test("^[=+@-]") then "'"'"'" + . else . end) | "\"\(gsub("\""; "\"\""))\"" end;
  def money: if . == null then "" elif . < 0 then "-" + (-. | money)
    else "\((. / 100) | floor).\(. % 100 | tostring | if length == 1 then "0" + . else . end)" end;
  def millions: if . == null then "" elif . < 0 then "-" + (-. | millions) else "\(. / 10 | floor).\(. % 10)" end;
  "Repo,PR,Url,Title,Merged,Closed,CodeLines,TestLines,DocsLines,Risk,HumanReview,BuildCost,VerifyCost,RaisePrCost,PreReviewCost,ChainSubtotalCost,ReviewCost,FollowUp1Cost,FollowUp2Cost,ReviewSubtotalCost,RefreshCost,TotalCost,TotalTokensMillions,ModelAndEffort",
  (.[] | [(.repo | q), .pr, "https://github.com/\(.repo)/pull/\(.pr)", (.title | q), .merged, (.closed[0:10] | q),
      .code, .tests, .docs, (.risk | q), (.human | q),
      ([.build, .verify, .raise, .prereview, .chain, .review, .followup1, .followup2, .reviews, .refresh, .total] | map(money) | join(",")),
      (.tokens | millions), (.configured | q)]
    | map(tostring) | join(","))'

OPEN='
  group_by([.repo, .pr])
  | map(select(all(.[]; .run != "Closed")) | {repo: .[0].repo, pr: .[0].pr, count: length, last: (map(.at) | max)})
  | sort_by(.last) | reverse
  | if length == 0 then "No pull request has records without a Closed record." else
      (.[] | "- [\(.repo | split("/")[1])#\(.pr)](https://github.com/\(.repo)/pull/\(.pr)) — \(.count) record(s), the last at \(.last)")
    end'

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
  {
    cat <<'PROSE'
<!-- Generated by gaffer's chain/stats.sh from records/. Do not edit: correct a record instead, and rebuild. -->

# Pull request costs

What each closed pull request's automated cycle cost, newest close first, stage by stage, beside how much it changed and how risky its first review judged it.

- **Code / Tests / Docs** — lines added plus deleted, sorted by the source repository's `stats.lines` patterns.
- **Risk** and **Human review** — from the first `PR Review` round.
- **Build**, **Verify**, **Raise PR**, **Pre-review** — each chain stage's API cost, a stage run more than once summed; **Chain subtotal** is the four added.
- **Review** — the first review's cost; **Follow-up 1** — the next round's; **Follow-up 2+** — every later round, summed; **Review subtotal** is the three added.
- **Refresh** — every refresh session, summed. **Total cost** — the subtotals and Refresh added.
- **Total tokens** — every run's tokens, cache reads and writes included, in millions; empty where any run's could not be read in full.
- **Model and effort** — what each stage was configured to run on, and the stages that ran on it.
- An empty cell means nothing was recorded: a stage not run, or a run whose cost or tokens could not be read. Every cost subtotal and total is the sum of the cells beside it. The bottom row sums every row, unmerged pull requests included.

The same rows as CSV: [costs.csv](costs.csv). Every record: [records.jsonl](records.jsonl). Pull requests not yet closed: [open.md](open.md).

PROSE
    jq -r "$PAGE"' | gsub("\\|  (?=\\|)"; "| ")' "$tmp/rows.json"
  } > "$tmp/out/costs.md"
  jq -r "$CSV" "$tmp/rows.json" > "$tmp/out/costs.csv"
  {
    printf '# Pull requests with records and no Closed record\n\n'
    jq -s -r "$OPEN" "$tmp/out/records.jsonl"
  } > "$tmp/out/open.md"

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
