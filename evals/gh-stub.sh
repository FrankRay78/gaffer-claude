#!/usr/bin/env bash
#
# gh-stub.sh — the gh an eval run sees. It answers from the saved copy of one test pull request,
# in $EVAL_SAVED (saved.json and diff.patch, which run.sh writes), and reaches no network. Anything
# else, every write among it, fails and is logged to refused.log there. The copy is the pull request
# before anyone reviewed it, so its reviews and comments are empty. Tests: gh-stub.tests.sh.

set -uo pipefail

SAVED=${EVAL_SAVED:-}
CALL="$*"
refuse() {
  printf '%s\n' "$CALL" >> "$SAVED/refused.log"
  echo "gh (eval stand-in): $1" >&2
  exit 1
}
[ -f "$SAVED/saved.json" ] || { echo "gh (eval stand-in): no saved copy" >&2; exit 1; }

saved() { jq -r "$@" "$SAVED/saved.json"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

command=${1:-}
shift || true
sub=
case "$command" in pr|issue|repo) sub=${1:-}; shift || true ;; esac

positional=()
repo= json= filter= name_only=0 write=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|-R|--json|--jq|-q|--method|-X|--header|-H|-f|-F|--field|--raw-field|--input)
      [ $# -ge 2 ] || refuse "$1 needs a value"
      case "$1" in
        --repo|-R) repo=$2 ;;
        --json) json=$2 ;;
        --jq|-q) filter=$2 ;;
        --method|-X) [ "$2" = GET ] || write=1 ;;
        --header|-H) ;;
        *) write=1 ;;
      esac
      shift 2; continue ;;
    --repo=*) repo=${1#*=} ;;
    --json=*) json=${1#*=} ;;
    --jq=*) filter=${1#*=} ;;
    --method=GET|-XGET|--paginate) ;;
    --method=*|-X?*|--field=*|--raw-field=*|--input=*|-f?*|-F?*) write=1 ;;
    --name-only) name_only=1 ;;
    -*) refuse "the option $1 is not supported" ;;
    *) positional+=("$1") ;;
  esac
  shift
done
[ "$write" = 0 ] || refuse "the eval posts nothing and changes nothing"

REPO=$(saved .repo)
NUMBER=$(saved .pr.number)
same_repo() { [ -z "$1" ] || [ "$(lower "$1")" = "$(lower "$REPO")" ]; }

# answer <json> — as gh prints it: the fields --json names, through the --jq filter.
answer() {
  local out=$1 missing
  if [ -n "$json" ]; then
    missing=$(jq -r --arg f "$json" '. as $o | ($f | split(",")) - ($o | keys) | join(", ")' <<<"$out")
    [ -z "$missing" ] || refuse "not saved: $missing"
    out=$(jq -c --arg f "$json" '. as $o | reduce ($f | split(","))[] as $k ({}; .[$k] = $o[$k])' <<<"$out")
  fi
  if [ -n "$filter" ]; then jq -r "$filter" <<<"$out"; else printf '%s\n' "$out"; fi
}

require_pr() {
  local target=${positional[0]:-}
  same_repo "$repo" || refuse "not saved: $repo"
  [ -z "$target" ] || [ "$target" = "$NUMBER" ] || [ "#$NUMBER" = "$target" ] \
    || [ "$(lower "$target")" = "$(lower "$(saved .pr.url)")" ] || [ "$target" = "$(saved .pr.headRefName)" ] \
    || refuse "not saved: pull request $target"
}

# issue_of <owner/repo> <number> — the saved issue, or nothing.
issue_of() {
  saved -c --arg k "$(lower "$1")#$2" 'first(.issues | to_entries[] | select((.key | ascii_downcase) == $k) | .value) // empty'
}

case "$command $sub" in
  "pr view")
    require_pr
    if [ -n "$json" ]; then answer "$(saved -c .pr)"
    else saved '.pr | "title:\t\(.title)\nstate:\t\(.state)\nauthor:\t\(.author.login)\nnumber:\t\(.number)\nurl:\t\(.url)\n--\n\(.body)"'
    fi ;;
  "pr diff")
    require_pr
    if [ "$name_only" = 1 ]; then saved '.pr.files[].path'; else cat "$SAVED/diff.patch"; fi ;;
  "issue view")
    target=${positional[0]:-}
    at=${repo:-$REPO}
    if [[ $target =~ ^https://github\.com/([^/]+/[^/]+)/issues/([0-9]+)$ ]]; then at=${BASH_REMATCH[1]} target=${BASH_REMATCH[2]}; fi
    issue=$(issue_of "$at" "${target#\#}")
    [ -n "$issue" ] || refuse "not saved: issue $target of $at"
    if [ -n "$json" ]; then answer "$issue"; else jq -r '"title:\t\(.title)\nstate:\t\(.state)\n--\n\(.body)"' <<<"$issue"; fi ;;
  "repo view")
    same_repo "${positional[0]:-$repo}" || refuse "not saved: ${positional[0]:-$repo}"
    answer "$(saved -c '{nameWithOwner: .repo, name: (.repo | split("/")[1]), owner: {login: (.repo | split("/")[0])},
      url: "https://github.com/\(.repo)", defaultBranchRef: {name: .pr.baseRefName}}')" ;;
  "api ")
    path=${positional[0]:-}
    path=${path#/}
    path=${path%%\?*}
    [[ $path =~ ^repos/([^/]+/[^/]+)/(pulls|issues)/([0-9]+)(/([a-z]+))?$ ]] || refuse "not saved: $path"
    at=${BASH_REMATCH[1]} kind=${BASH_REMATCH[2]} number=${BASH_REMATCH[3]} part=${BASH_REMATCH[5]}
    case "$kind/$part" in
      issues/comments)
        { same_repo "$at" && [ "$number" = "$NUMBER" ]; } || [ -n "$(issue_of "$at" "$number")" ] || refuse "not saved: $path"
        answer '[]' ;;
      issues/)
        issue=$(issue_of "$at" "$number")
        [ -n "$issue" ] || refuse "not saved: $path"
        answer "$(jq -c '{number, title, body, state: (.state | ascii_downcase), html_url: .url, labels}' <<<"$issue")" ;;
      pulls/*)
        { same_repo "$at" && [ "$number" = "$NUMBER" ]; } || refuse "not saved: $path"
        case "$part" in
          "") answer "$(saved -c '.pr | {number, title, body, state: "open", html_url: .url, user: .author,
              head: {sha: .headRefOid, ref: .headRefName}, base: {sha: .baseRefOid, ref: .baseRefName}, additions, deletions}')" ;;
          files) answer "$(saved -c '[.pr.files[] | {filename: .path, additions, deletions}]')" ;;
          commits) answer "$(saved -c '[.pr.commits[] | {sha: .oid, commit: {message: .messageHeadline}}]')" ;;
          reviews|comments) answer '[]' ;;
          *) refuse "not saved: $path" ;;
        esac ;;
      *) refuse "not saved: $path" ;;
    esac ;;
  *) refuse "not saved, and the eval posts nothing" ;;
esac
