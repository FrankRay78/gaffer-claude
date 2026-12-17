#!/usr/bin/env bash
#
# stack.sh — what the chain and its stage commands ask GitHub about a stack of pull requests.
#
#   stack.sh pick <issue>      the branch <issue> is built on: the head of the highest-numbered
#                              open, ready, feature/<N>-… pull request the signed-in account
#                              raised from this repository, <issue>'s own aside; or main
#   stack.sh target <base>     what became of the pull request from <base>: open, merged, closed
#                              (without merging) or none
#   stack.sh settle <pr-url>   where the checked-out branch's recorded base has merged: retarget
#                              <pr-url> to main, and put the commands that rebase the branch in
#                              its description and on stdout. Otherwise print nothing
#   stack.sh link <pr-url>     link <pr-url> with the open pull requests below it as a GitHub
#                              stack; nothing where there are none
#
# Run from the repository's root. The repository is origin's, under its current name. A lookup
# that fails is an error, never an empty answer. chain-next.sh sources the functions; chain.sh and
# the stage commands run it. Tests: stack.tests.sh beside this file.

STACK_PR_FIELDS=number,url,headRefName,baseRefName,isDraft,isCrossRepository,author,closingIssuesReferences

stack_err() { echo "stack: $*" >&2; }

stack_repo() {
  local url named repo host path
  url=$(git remote get-url origin) || return 1
  url=${url%/}
  # An SSH host alias stands for the host ssh's config gives it, as gh reads it.
  if [[ $url =~ ^(ssh://)?([^/@]+@)?([^/:]+)([:/].+)$ ]]; then
    host=${BASH_REMATCH[3]} path=${BASH_REMATCH[4]}
    [[ $(ssh -G "$host" 2>/dev/null </dev/null | sed -n 's/^hostname //p') =~ ^(ssh\.)?github\.com$ ]] \
      && url="github.com$path"
  fi
  [[ $url =~ github\.com(:[0-9]+)?[:/]([^/]+)/([^/]+)$ ]] \
    || { stack_err "origin is not a GitHub repository"; return 1; }
  named="${BASH_REMATCH[2]}/${BASH_REMATCH[3]%.git}"
  repo=$(gh repo view "$named" --json nameWithOwner --jq .nameWithOwner </dev/null) && [ -n "$repo" ] \
    || { stack_err "gh could not look up origin's repository, $named"; return 1; }
  echo "$repo"
}

stack_login() {
  local login
  login=$(gh api user --jq .login </dev/null) && [ -n "$login" ] \
    || { stack_err "could not read which account gh is signed in as"; return 1; }
  echo "$login"
}

# stack_open_prs <repo> — its open pull requests, as JSON.
stack_open_prs() {
  local prs
  prs=$(gh pr list --repo "$1" --state open --json "$STACK_PR_FIELDS" --limit 1000 </dev/null) \
    && jq -e 'type == "array"' <<<"$prs" >/dev/null 2>&1 \
    || { stack_err "could not read the open pull requests of $1"; return 1; }
  echo "$prs"
}

# stack_top <prs> <login> <issue> <repo> — the head of the pull request a new issue is built on, or
# nothing. <issue> may be empty. A head's <N> is a number, or a key such as ABC-12.
stack_top() {
  local ref=${3%/}
  ref=${ref##*/}
  ref=${ref##*#}
  jq -r --arg me "$2" --arg ref "$ref" --arg repo "$4" '
    ($ref | ascii_downcase) as $ref
    | [.[] | select(.isDraft == false and .isCrossRepository == false
        and ((.author.login // "") | ascii_downcase) == ($me | ascii_downcase)
        and (.headRefName | test("^feature/([A-Za-z][A-Za-z0-9]*-)?[0-9]+-"))
        and ($ref == "" or ((.headRefName | ascii_downcase | startswith("feature/\($ref)-") | not)
          and ([.closingIssuesReferences // [] | .[]
              | select((.url // "") | . == "" or (ascii_downcase | startswith("https://github.com/\($repo | ascii_downcase)/")))
              | .number | tostring] | index($ref) == null))))]
    | max_by(.number) | .headRefName // empty' <<<"$1"
}

# stack_below <prs> <branch> — the open pull requests a branch cut from <branch> sits on: the one
# from <branch>, the one from that one's base, and so on until main. Returned bottom first.
stack_below() {
  jq -c --arg b "$2" '
    . as $prs
    | def below($b; $seen):
        if $b == "main" or ($seen | index($b)) != null then []
        else ([$prs[] | select(.headRefName == $b and .isCrossRepository == false)] | max_by(.number)) as $p
          | if $p == null then [] else below($p.baseRefName; $seen + [$b]) + [$p] end
        end;
      below($b; [])' <<<"$1"
}

# stack_issues <prs> <branch> <repo> — the numbers of <repo>'s issues whose pull requests are below
# a branch cut from <branch>, as a JSON array: those each closes, and the one its head names.
stack_issues() {
  stack_below "$1" "$2" | jq -c --arg repo "$3" '
    [.[] | (.closingIssuesReferences // [] | .[]
        | select((.url // "") | . == "" or (ascii_downcase | startswith("https://github.com/\($repo | ascii_downcase)/")))
        | .number),
      (.headRefName | capture("^feature/(?<n>[0-9]+)-")? | .n | tonumber)] | unique'
}

stack_pick() {
  local repo login prs top
  repo=$(stack_repo) && login=$(stack_login) && prs=$(stack_open_prs "$repo") \
    && top=$(stack_top "$prs" "$login" "$1" "$repo") || return 1
  echo "${top:-main}"
}

stack_target() {
  local repo prs state into head tip seen=${2-}
  repo=$(stack_repo) || return 1
  prs=$(gh pr list --repo "$repo" --head "$1" --state all --json number,state,isCrossRepository,baseRefName,headRefOid --limit 100 </dev/null) \
    || { stack_err "could not read the pull requests from $1"; return 1; }
  state=$(jq -er '[.[] | select(.isCrossRepository == false)]
    | if any(.state == "OPEN") then "open" elif length == 0 then "none"
      else max_by(.number)
        | if .state == "MERGED" then "merged \(.baseRefName) \(.headRefOid // "")" else "closed" end
      end' <<<"$prs") \
    || { stack_err "the pull requests from $1 were unreadable"; return 1; }
  if [[ $state == "merged "* ]]; then
    read -r state into head <<<"$state"
    # A long-lived base that has moved on since that merge is not a merged one.
    tip=$(git rev-parse -q --verify "refs/remotes/origin/$1") && [ "$tip" != "$head" ] \
      && git merge-base --is-ancestor "$head" "$tip" 2>/dev/null && state=none
    # A stack merge leaves the branch below as a pull request's base, though its commits reached
    # main with that branch's own.
    if [ "$state" = merged ] && [ "$into" != main ]; then
      [[ " $seen " != *" $into "* ]] && [ "$(stack_target "$into" "$seen $1")" = merged ] \
        || { stack_err "the pull request from $1 was merged into $into, not main"; return 1; }
    fi
  fi
  echo "$state"
}

stack_settle() {
  local url=$1 branch base commit recorded rc state view commands body file
  branch=$(git rev-parse --abbrev-ref HEAD) || return 1
  base=$(git config --get "branch.$branch.gafferBase")
  [ -n "$base" ] && [ "$base" != main ] || return 0
  recorded=$(git config --get "branch.$branch.gafferBaseCommit")
  if [ -n "$recorded" ]; then
    git merge-base --is-ancestor "$recorded" HEAD
    rc=$?
    # A branch that no longer holds the commit has been rebased already.
    [ "$rc" != 1 ] || return 0
    [ "$rc" = 0 ] || { stack_err "the commit recorded for $branch, $recorded, could not be read"; return 1; }
  fi
  state=$(stack_target "$base") || return 1
  [ "$state" != closed ] || { stack_err "the pull request from $base was closed without merging, and $url still sits on it"; return 1; }
  [ "$state" = merged ] || return 0
  # Without a record, only the tracking ref's history shows where the branch left a rewritten base.
  commit=${recorded:-$(git merge-base --fork-point "refs/remotes/origin/$base" HEAD)}
  [ -n "$commit" ] \
    || { stack_err "the commit $branch was built on is not recorded, and origin/$base does not show it; set branch.$branch.gafferBaseCommit"; return 1; }

  view=$(gh pr view "$url" --json baseRefName,isDraft,body </dev/null) \
    || { stack_err "could not read $url"; return 1; }
  if [ "$(jq -r .baseRefName <<<"$view")" != main ]; then
    gh pr edit "$url" --base main </dev/null >/dev/null || { stack_err "could not retarget $url to main"; return 1; }
  fi
  # Chained, so a failed step stops the push; merge brings a stale local branch up to origin's.
  commands="git fetch origin &&
git switch $branch &&
git merge --ff-only origin/$branch &&
git rebase --onto origin/main $commit &&
git push --force-with-lease origin $branch &&
{ git config --unset branch.$branch.gafferBase || true; }"
  [ -z "$recorded" ] || commands+=$' &&\n'"{ git config --unset branch.$branch.gafferBaseCommit || true; }"
  [ "$(jq -r .isDraft <<<"$view")" != true ] || commands+=$' &&\n'"gh pr ready $url"

  # One block, replaced on a second run.
  body=$(jq -r '.body // "" | gsub("(?<![^\n])<!-- gaffer-rebase -->[\\s\\S]*?\n<!-- /gaffer-rebase -->[^\n]*\n?"; "")' <<<"$view") \
    || { stack_err "could not read the description of $url"; return 1; }
  file=$(mktemp) || return 1
  printf '%s\n\n<!-- gaffer-rebase -->\n## Rebase needed\n\n`%s` has merged, so this pull request targets `main` and still holds its commits. Rebase it without them:\n\n```bash\n%s\n```\n<!-- /gaffer-rebase -->\n' \
    "$body" "$base" "$commands" > "$file" \
    && gh pr edit "$url" --body-file "$file" </dev/null >/dev/null
  rc=$?
  rm -f "$file"
  [ "$rc" = 0 ] || { stack_err "could not put the rebase commands in the description of $url, which now targets main; run them by hand:"$'\n'"$commands"; return 1; }

  echo "stack: $base has merged, so $url targets main. It still holds the commits of $base: rebase it without them with"
  sed 's/^/  /' <<<"$commands"
}

stack_link() {
  local repo view number prs below parent held stacks stack above draft path payload
  repo=$(stack_repo) || return 1
  view=$(gh pr view "$1" --json number,baseRefName,isDraft </dev/null) || { stack_err "could not read $1"; return 1; }
  number=$(jq -r .number <<<"$view")
  prs=$(stack_open_prs "$repo") || return 1
  below=$(stack_below "$prs" "$(jq -r .baseRefName <<<"$view")") || return 1
  [ "$below" != "[]" ] || return 0
  [ "$(jq -r .isDraft <<<"$view")" = false ] || { stack_err "#$number is still a draft"; return 1; }
  parent=$(jq '.[-1].number' <<<"$below")
  # The nearest one below that is in a stack: those above it were never linked.
  for held in $(jq 'reverse | .[].number' <<<"$below"); do
    stacks=$(gh api "repos/$repo/stacks?pull_request=$held" </dev/null) \
      || { stack_err "could not read GitHub's stacks"; return 1; }
    stack=$(jq -r '[.[] | select(.open != false)][0].number // empty' <<<"$stacks") \
      || { stack_err "GitHub's stacks were unreadable"; return 1; }
    [ -z "$stack" ] || break
  done
  if [ -n "$stack" ]; then
    ! jq -e --argjson n "$number" '[.[].pull_requests[].number] | index($n)' <<<"$stacks" >/dev/null || return 0
    above=$(jq -c --argjson h "$held" '.[(map(.number) | index($h)) + 1:]' <<<"$below")
    path="repos/$repo/stacks/$stack/add"
  else
    above=$below
    path="repos/$repo/stacks"
  fi
  draft=$(jq -r '[.[] | select(.isDraft != false) | .number][0] // empty' <<<"$above")
  [ -z "$draft" ] || { stack_err "#$draft below it is a draft"; return 1; }
  payload=$(jq -c --argjson n "$number" '{pull_requests: (map(.number) + [$n])}' <<<"$above")
  gh api --method POST "$path" --input - <<<"$payload" >/dev/null \
    || { stack_err "GitHub refused to link #$number onto #$parent"; return 1; }
  echo "stack: linked #$number onto #$parent as a GitHub stack"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  case "${1-} $#" in
    "pick 2"|"target 2"|"settle 2"|"link 2") "stack_$1" "$2" ;;
    *) echo "usage: stack.sh pick <issue> | target <base> | settle <pr-url> | link <pr-url>" >&2; exit 1 ;;
  esac
fi
