#!/usr/bin/env bash
#
# add.sh — save a pull request as a test pull request: cases/<name>/case.json, what the stand-in gh
# answers with and the commits a run's clone is made from. It only reads GitHub.
#
#   Usage:  add.sh <pull request URL> --id <name> [--commit <sha>] [--base <sha>] [--as-of <time>]
#
# The commit is the one the first posted review read, else the pull request's head. The base is
# where its branch left the base branch. The descriptions of the pull request and of the issues it
# names are saved as they stood at --as-of (an ISO 8601 UTC time), else at the first review posted
# on that commit, else as they are today: authors rewrite them as a pull request changes. Read what
# it saved before committing it.
# Prerequisites: gh signed in, and jq. Tests: add.tests.sh.

set -uo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

usage() {
  echo "usage: add.sh <pull request URL> --id <name> [--commit <sha>] [--base <sha>] [--as-of <time>]" >&2
  exit 1
}

url= id= commit= base= as_of=
while [ $# -gt 0 ]; do
  case "$1" in
    --id|--commit|--base|--as-of) [ $# -ge 2 ] || usage
      case "$1" in --id) id=$2 ;; --commit) commit=$2 ;; --base) base=$2 ;; --as-of) as_of=$2 ;; esac
      shift 2 ;;
    -*) usage ;;
    *) [ -z "$url" ] || usage; url=$1; shift ;;
  esac
done
[[ $url =~ ^https://github\.com/([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)/pull/([0-9]+)$ ]] || usage
owner=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]} number=${BASH_REMATCH[3]}
repo=$owner/$name
[[ $id =~ $NAME_PATTERN ]] || die "--id is the test pull request's name: lower case letters, digits and hyphens"
# The times are compared as strings, so only this one form compares rightly.
[ -z "$as_of" ] || [[ $as_of =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
  || die "--as-of is a time such as 2026-01-31T09:00:00Z, not '$as_of'"
[ ! -e "$(case_file "$id")" ] || die "there is already a test pull request '$id'"
command -v jq >/dev/null 2>&1 || die "jq is not on PATH"

pr=$(gh pr view "$url" --json number,url,title,body,author,baseRefName,headRefName,headRefOid,mergeCommit) || die "the pull request could not be read"
reviews=$(gh api --paginate "repos/$repo/pulls/$number/reviews") || die "its reviews could not be read"
reviews=$(jq -s -c '[add // [] | .[] | select((.body // "") | contains("<!-- review-pr -->"))] | sort_by(.submitted_at)' <<<"$reviews")

[ -n "$commit" ] || commit=$(jq -r --slurpfile pr <(printf '%s' "$pr") 'first.commit_id // $pr[0].headRefOid' <<<"$reviews")
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "the commit is a full 40-character sha, not '$commit'"
[ -n "$as_of" ] || as_of=$(jq -r --arg c "$commit" 'first(.[] | select(.commit_id == $c) | .submitted_at) // ""' <<<"$reviews")

if [ -z "$base" ]; then
  merge=$(jq -r '.mergeCommit.oid // empty' <<<"$pr")
  # After a merge the base branch holds the change, so measure from where it was just before.
  if [ -n "$merge" ]; then
    mainline=$(gh api "repos/$repo/commits/$merge" --jq '.parents[0].sha') || die "the merge commit could not be read"
  else
    mainline=$(jq -r .baseRefName <<<"$pr")
  fi
  base=$(gh api "repos/$repo/compare/$mainline...$commit" --jq .merge_base_commit.sha) || die "the base could not be worked out: give it with --base"
  [ "$base" != "$commit" ] || die "the base could not be told from the commit, as after a rebase merge: give it with --base"
fi
[[ $base =~ ^[0-9a-f]{40}$ ]] || die "the base is a full 40-character sha, not '$base'"

# body_then <pullRequest|issue> <repo> <number> <body now> — the description as it stood at $as_of.
body_then() {
  local edits='[]'
  if [ -n "$as_of" ]; then
    edits=$(gh api graphql \
      -f query="query(\$owner: String!, \$repo: String!, \$number: Int!) { repository(owner: \$owner, name: \$repo) { $1(number: \$number) { userContentEdits(first: 100) { nodes { editedAt diff } } } } }" \
      -f "owner=${2%/*}" -f "repo=${2#*/}" -F "number=$3" --jq ".data.repository.$1.userContentEdits.nodes") \
      || die "the earlier descriptions of $2#$3 could not be read"
  fi
  # Each edit holds the whole description as it was then. Without one, or without $as_of, the body
  # now stands. Descriptions outgrow a command argument, so jq reads each from a file.
  jq -r --arg at "$as_of" --rawfile now <(printf '%s' "$4") '
    (sort_by(.editedAt) | (map(select(.editedAt <= $at)) | last) // first)
    | if . == null then $now else .diff // error("the description as it stood was deleted from its edit history") end
    | (split("<!-- pr-cost-footer")[0] // "") | sub("\\s+$"; "")' <<<"$edits"
}

body=$(body_then pullRequest "$repo" "$number" "$(jq -r '.body // ""' <<<"$pr")") || exit 1

issues='[]'
while read -r at n; do
  [ -n "$n" ] || continue
  [ "$at#$n" != "$repo#$number" ] || continue
  # On an HTTP error gh prints the reply's body, which holds the status.
  if ! issue=$(gh api "repos/$at/issues/$n"); then
    case "$(jq -r '.status // empty' <<<"$issue" 2>/dev/null)" in
      404|410) echo "note: there is no $at#$n to read, and it is left out"; continue ;;
      *) die "$at#$n could not be read" ;;
    esac
  fi
  jq -e 'has("pull_request") | not' <<<"$issue" >/dev/null || continue
  then_body=$(body_then issue "$at" "$n" "$(jq -r '.body // ""' <<<"$issue")") || exit 1
  issues=$(jq -c --slurpfile i <(printf '%s' "$issue") --arg r "$at" --rawfile b <(printf '%s' "$then_body") \
    '. + [{repo: $r, number: $i[0].number, title: $i[0].title, body: $b, labels: [($i[0].labels // [])[].name]}]' <<<"$issues")
done < <(jq -R -s -r --arg repo "$repo" '
  [ . as $b
    | ($b | match("(?<![\\w&/.#-])([\\w.-]+/[\\w.-]+)?#([0-9]+)\\b"; "g") | [.captures[0].string // $repo, .captures[1].string]),
      ($b | match("github\\.com/([\\w.-]+/[\\w.-]+)/issues/([0-9]+)"; "g") | [.captures[].string]) ]
  | reduce .[] as $x ([]; if index([$x]) then . else . + [$x] end) | .[] | join(" ")' <<<"$body")

write_json "$(case_file "$id")" "$(jq -n --slurpfile pr <(printf '%s' "$pr") --slurpfile issues <(printf '%s' "$issues") \
  --arg repo "$repo" --argjson number "$number" --arg commit "$commit" --arg base "$base" --rawfile body <(printf '%s' "$body") '
  $pr[0] as $pr | $issues[0] as $issues
  | {repo: $repo, pr: $number, commit: $commit, base: $base, title: $pr.title, body: $body, author: ($pr.author.login // ""),
   baseRefName: $pr.baseRefName, headRefName: $pr.headRefName, issues: $issues, planted: []}')" || die "the test pull request could not be written"

echo "saved $(case_file "$id")"
[ -n "$as_of" ] || echo "No review was posted on this commit and no --as-of given, so the descriptions are today's: check that they describe commit ${commit:0:7} and hold no later answer."
echo "Read it before committing it."
