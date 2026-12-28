#!/usr/bin/env bash
#
# chain-next.sh — build the next ready issue to a pull request, from a timer, unattended.
#
# With "stack": true in the settings file, the issue is built on the branch the plugin's
# scripts/stack.sh picks from the open pull requests of the account gh is signed in as, and a
# blocking issue whose pull request is that branch's, or below it, counts as met.
#
# Each firing reads one settings file (docs/chain.md), as origin's main holds it where the file
# sits in the clone, picks the lowest-numbered eligible issue of the repository the settings
# name — open, carrying the ready label, not the parked label, with no open pull request linked
# to it, no open blocking issue, and nothing raised, edited, retitled, last labelled ready or
# commented on by anyone outside the settings' writers, the runner's own comments aside —
# resets the runner's own dedicated clone of that repository to the latest main, and runs
# chain.sh, beside this file, against the issue there. A firing ends in one of four ways:
# - nothing eligible, another run holding the lock, --dry-run, or this script refusing to start
#   (exit 1, with the reason): no chain is started;
# - an open pull request, the chain's last stage;
# - the issue labelled parked, with a comment naming the failed stage, the log and the kept branch;
# - the chain's own configuration refused (the settings, the plugin checkout or CHAIN_STAGE_TIMEOUT):
#   neither a pull request nor a parked issue, the firing exits 1 naming the log, and the issue
#   stays eligible.
# Where the chain's own exit code says a stage was cut off by the account's Claude usage limit, the
# park comment says so as well. With no pull request open it tells the maintainer the issue needs
# only its parked label removed once the limit has reset; with one open, that removing the label
# alone will not rebuild the issue; where that could not be checked, to check first. It never
# merges, and it never itself deletes or pushes anything on GitHub; only the chain's raise-pr and
# pre-review stages push. A pre-review that fails leaves its pull request open as a draft, and the
# comment names it.
#
# WHY. chain.sh carries one named issue to a pull request, but someone still has to pick the
# issue, and return the checkout to a clean main afterwards — the chain leaves its feature branch
# checked out and refuses to start anywhere else. Doing that in the checkout someone also works
# in interactively lets the two collide. This runner owns a clone nobody else touches.
#
# WHAT IT COSTS. A firing with something eligible spends a full chain run of model time and opens
# a real pull request. An empty firing costs a few gh calls and changes nothing but the clone's
# remote-tracking refs.
#
# THE RESET IS DESTRUCTIVE: `git checkout -f -B main origin/main` and `git clean -fdx`. It runs only in a
# clone marked `git config chain-next.dedicated true`, never in a worktree, and only once an issue
# has been selected. Logs and the lock live outside the clone, or `clean -fdx` would delete them.
#
# WHICH PLUGIN RUNS. The chain loads its stages from this checkout, so every firing runs the
# commit this file belongs to. Bringing that checkout up to date is the scheduler's step, before
# the firing (docs/chain.md shows it); this script never updates itself. It does refuse to run from
# a checkout that is not plainly a plugin main: not on main, with uncommitted or untracked files,
# or with local commits its origin's main does not have — a headless run must use what main holds,
# and a checkout that has been edited is a fault to look at, not one to force past.
#
# Prerequisites: git, gh, jq and flock on PATH, plus chain.sh's own (claude, timeout); gh signed
# in as a user account, and claude signed in; a git identity in the clone. flock comes from
# util-linux. Tests: chain-next.tests.sh beside this file.

# No -e: every failure below is reported by name rather than killing the firing silently.
set -uo pipefail

CHAIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKOUT="$(cd "$CHAIN_DIR/.." && pwd)"
PLUGIN_ROOT="$CHECKOUT/plugin"

usage() {
  echo "usage: chain-next.sh [--dry-run] <settings-file>" >&2
  echo "  <settings-file>: the repository's chain settings, usually its .gaffer/chain.json" >&2
  echo "  --dry-run: name the issue the next firing would build, and change nothing but the remote-tracking refs of the checkout the settings file sits in" >&2
}

# chain.sh's exit codes, as the literals it defines. The two files sit in one checkout and change
# together. 75: a stage the account's usage limit cut off — parked, but with a comment saying so.
# 78: the chain's own configuration could not be read, so nothing ran and the issue is not at
# fault; parking it would blame it, and every later firing would park the next issue the same way.
CHAIN_USAGE_LIMIT_EXIT=75
CHAIN_CONFIG_EXIT=78

say() { echo "chain-next: $*"; }
die() { echo "chain-next: $*" >&2; exit 1; }
# shellcheck source=../plugin/scripts/origin.sh
source "$PLUGIN_ROOT/scripts/origin.sh" || die "refused — $PLUGIN_ROOT/scripts/origin.sh could not be loaded; nothing was run."
# shellcheck source=../plugin/scripts/stack.sh
source "$PLUGIN_ROOT/scripts/stack.sh" || die "refused — $PLUGIN_ROOT/scripts/stack.sh could not be loaded; nothing was run."

# expand_home <path> — a leading `~/` as the current user's home, so a committed settings file can
# name a path without naming the machine's user.
expand_home() { case "$1" in "~/"*) printf '%s' "$HOME/${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }

# load_settings <file> — read_settings on the copy the runner trusts. Where the file sits in a git
# checkout — the clone, as its committed .gaffer/chain.json does — that is origin's main's copy,
# freshly fetched, never the one on disk: the chain leaves its feature branch checked out, so the
# disk copy is whatever the last build made of it. That checkout must be the clone that main's
# copy names. A file outside any checkout is read as it stands.
load_settings() {
  local f=$1 dir rest top path err
  dir=$(dirname "$f"); rest=$(basename "$f")
  # The branch left checked out may have deleted the file's directory too.
  while [ ! -d "$dir" ]; do rest="$(basename "$dir")/$rest"; dir=$(dirname "$dir"); done
  if ! top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null); then
    err=$(LC_ALL=C git -C "$dir" rev-parse --show-toplevel 2>&1)
    [[ $err == *"not a git repository"* ]] \
      || die "refused — git could not read the checkout around $f: $err; nothing was run."
    [ -f "$f" ] || die "refused — the settings file $f does not exist; nothing was run."
    read_settings "$(cat "$f")" "$f"
    return
  fi
  path="$(git -C "$dir" rev-parse --show-prefix)$rest"
  git -C "$top" fetch -q origin \
    || die "refused — could not fetch origin in $top to read the settings file $f from its main; nothing was run."
  git -C "$top" cat-file -e "refs/remotes/origin/main:$path" 2>/dev/null \
    || die "refused — origin's main in $top has no settings file at $path, and the settings are read only from there; nothing was run."
  read_settings "$(git -C "$top" show "refs/remotes/origin/main:$path")" "$f on origin's main"
  [ "$(cd "$CLONE" 2>/dev/null && pwd -P)" = "$(cd "$top" && pwd -P)" ] \
    || die "refused — the settings file $f sits in $top, but origin's main names $CLONE as the clone; nothing was run."
}

# read_settings <json> <source> — every key the runner owns, checked before anything else happens, so a
# fault in the file is reported with nothing selected, reset or run. The clone path and the
# writers have no default: the clone because it is where the destructive reset runs, the writers
# because they are what stops the runner building a stranger's issue on a public repository — a
# file that names none refuses every issue. A key the runner does not know is a typo until proven
# otherwise, and refused, since a misspelt key would otherwise be a silently applied default.
# `pre_review`, the opt-in the chain no longer has, is refused by name, so the file's author is
# told it is gone rather than that it was never known.
read_settings() {
  local f=$2 s unknown
  s=$(jq -e 'if type == "object" then . else error("x") end' <<<"$1" 2>/dev/null) \
    || die "refused — the settings file $f is not a JSON object; nothing was run."
  ! jq -e 'has("pre_review")' <<<"$s" >/dev/null \
    || die "refused — $f names pre_review, a setting that no longer exists: every chain run includes the pre-review, so remove the key. Nothing was run."
  unknown=$(jq -r 'keys - ["clone", "writers", "labels", "stages", "skip_permissions", "stack", "state_dir", "stats"] | .[]' <<<"$s" | paste -sd' ')
  [ -z "$unknown" ] || die "refused — $f names a setting this runner does not know: $unknown. Nothing was run."
  # stats (docs/chain.md → The settings file) is for shipping records, which the runner never
  # does; its shape is checked here all the same, as every key's is.
  jq -e '.stats == null or (.stats | type == "object"
      and (keys - ["repo", "lines"] | length == 0)
      and (.repo | type == "string" and test("\\A[A-Za-z0-9-]+/[A-Za-z0-9._-]+\\z") and (test("/\\.+\\z") | not))
      and (.lines == null or (.lines | type == "object" and (keys - ["tests", "docs"] | length == 0)
        and all(.[]; . == null or (type == "array" and all(.[]; type == "string" and length > 0))))))' <<<"$s" >/dev/null 2>&1 \
    || die "refused — in $f, stats must be an object naming the stats repository as \"repo\": \"<owner>/<name>\", and optionally \"lines\" with \"tests\", \"docs\" or both as lists of path patterns. Nothing was run."
  # The chain's stage rows, checked as chain.sh checks them: each is the row in chain.json beside
  # this file with the settings file's read over it, and chain.json's names are the stages there
  # are. chain.sh refuses a row it cannot run on only once a firing has selected an issue and reset
  # the clone, where report mode would never reach it.
  local chain_file="$CHAIN_DIR/chain.json" rows stage
  rows=$(jq -c 'if type == "object" and (.stages | type) == "object" then .stages else error("x") end' "$chain_file" 2>/dev/null) \
    || die "refused — the chain's $chain_file is missing, or not a JSON object with \"stages\" as an object. Nothing was run."
  # Checked whole, as chain.sh checks it, before the repository's rows are read over it: a row
  # chain.json leaves incomplete is refused even where this file would cover it.
  unknown=$(jq -r 'to_entries[] | select((.value | type) != "object" or (.value.model | type) != "string" or (.value.model | length) == 0 or ((.value.effort | IN("low", "medium", "high", "xhigh", "max")) | not)) | .key' <<<"$rows" | paste -sd' ')
  [ -z "$unknown" ] || die "refused — the chain's $chain_file does not give these stages a model and an effort: $unknown. Nothing was run."
  for stage in build verify raise-pr pre-review; do
    jq -e --arg st "$stage" 'has($st)' <<<"$rows" >/dev/null || die "refused — the chain's $chain_file has no stages.$stage row. Nothing was run."
  done
  jq -e '.stages == null or (.stages | type) == "object"' <<<"$s" >/dev/null 2>&1 \
    || die "refused — in $f, \"stages\" is not an object. Nothing was run."
  unknown=$(jq -r --argjson p "$rows" '(.stages // {}) | keys - ($p | keys) | .[]' <<<"$s" | paste -sd' ')
  [ -z "$unknown" ] || die "refused — in $f, \"stages\" names no such stage: $unknown. Nothing was run."
  for stage in build verify raise-pr pre-review; do
    jq -e --arg st "$stage" --argjson p "$rows" '
      (if (.stages // {} | has($st)) | not then $p[$st]
       elif (.stages[$st] | type) == "object" and ($p[$st] | type) == "object" then $p[$st] * .stages[$st]
       else .stages[$st] end)
      | type == "object" and (.model | type == "string" and length > 0) and (.effort | IN("low", "medium", "high", "xhigh", "max"))' <<<"$s" >/dev/null 2>&1 \
      || die "refused — in $f, over the chain's $chain_file, stages.$stage must come to a non-empty model and an effort of low, medium, high, xhigh or max. Nothing was run."
  done
  CLONE=$(jq -r 'if (.clone | type) == "string" and (.clone | length) > 0 then .clone else error("x") end' <<<"$s" 2>/dev/null) \
    || die "refused — $f must name the runner's dedicated clone as \"clone\"; nothing was run."
  CLONE=$(expand_home "$CLONE")
  WRITERS=$(jq -c 'if (.writers | type) == "array" and (.writers | length) > 0 and all(.writers[]; type == "string" and test("^[A-Za-z]+:.+$")) then .writers else error("x") end' <<<"$s" 2>/dev/null) \
    || die "refused — $f must name the accounts whose issues may be built, as \"writers\": a non-empty list of \"<Type>:<login>\" (\"User:octocat\", \"Bot:dependabot\"); with none named, no issue is ever built. Nothing was run."
  READY_LABEL=$(jq -r 'if .labels == null then "ready" elif (.labels | type) == "object" and (.labels.ready == null or ((.labels.ready | type) == "string" and (.labels.ready | length) > 0)) then (.labels.ready // "ready") else error("x") end' <<<"$s" 2>/dev/null) \
    || die "refused — in $f, labels.ready is not a non-empty string; nothing was run."
  PARKED_LABEL=$(jq -r 'if .labels == null then "parked" elif (.labels | type) == "object" and (.labels.parked == null or ((.labels.parked | type) == "string" and (.labels.parked | length) > 0)) then (.labels.parked // "parked") else error("x") end' <<<"$s" 2>/dev/null) \
    || die "refused — in $f, labels.parked is not a non-empty string; nothing was run."
  unknown=$(jq -r 'if (.labels | type) == "object" then (.labels | keys - ["ready", "parked"] | .[]) else empty end' <<<"$s" | paste -sd' ')
  [ -z "$unknown" ] || die "refused — in $f, labels names a label this runner does not know: $unknown. Nothing was run."
  # Label names compare without regard to case, as GitHub's do; in jq, since bash 3.2 has no ${x,,}.
  jq -en --arg r "$READY_LABEL" --arg p "$PARKED_LABEL" '($r | ascii_downcase) != ($p | ascii_downcase)' >/dev/null \
    || die "refused — in $f, the ready and parked labels are the same label; nothing was run."
  # The chain reads skip_permissions from this same file; it is checked here too, so a bad value
  # is refused before anything is selected.
  jq -e '.skip_permissions == null or (.skip_permissions | type) == "boolean"' <<<"$s" >/dev/null 2>&1 \
    || die "refused — in $f, skip_permissions is not true or false; nothing was run."
  STACK=$(jq -r 'if has("stack") | not then false elif (.stack | type) == "boolean" then .stack else error("x") end' <<<"$s" 2>/dev/null) \
    || die "refused — in $f, stack is not true or false; nothing was run."
  STATE=$(jq -r --arg d "${XDG_STATE_HOME:-$HOME/.local/state}/gaffer-chain/$(basename "$CLONE")" \
      'if .state_dir == null then $d elif (.state_dir | type) == "string" and (.state_dir | length) > 0 then .state_dir else error("x") end' <<<"$s" 2>/dev/null) \
    || die "refused — in $f, state_dir is not a non-empty string; nothing was run."
  STATE=$(expand_home "$STATE")
}

# read_runner — the account gh is signed in as, into $runner as "User:<login>". `gh api user`
# needs a user's token: an app or Actions token is refused, and so is the firing.
read_runner() {
  runner=$(gh api user --jq .login) && [ -n "$runner" ] \
    || die "refused — could not read which account gh is signed in as; nothing selected."
  runner="User:$runner"
}

# select_issue — print the number of the lowest-numbered eligible issue, or nothing; with the
# stack setting on, followed by the branch it would be built on. Fails closed:
# any GitHub query that fails or returns something unreadable ends the firing with an error
# rather than guessing, because a guess in either direction builds the wrong thing or nothing.
select_issue() {
  local issues prs raised candidates n blockers open writers why runner= repo= top= met='[]'
  issues=$(gh issue list --state open --label "$READY_LABEL" --json number,labels --limit 1000) \
    || die "refused — could not list $READY_LABEL issues; nothing selected."
  # The repository gh resolves the clone to, which check_repo holds to be origin's.
  repo=$(gh repo view --json nameWithOwner -q .nameWithOwner) && [ -n "$repo" ] \
    || die "refused — gh could not say which repository this is; nothing selected."
  if [ "$STACK" = true ]; then
    read_runner
    prs=$(stack_open_prs "$repo") || die "refused — could not list open pull requests; nothing selected."
    # An issue with a pull request of its own is never selected, so none is passed over here.
    top=$(stack_top "$prs" "${runner#User:}" "" "$repo") && met=$(stack_issues "$prs" "$top" "$repo") \
      || die "refused — the open pull request list was unreadable; nothing selected."
    top=${top:-main}
  else
    prs=$(gh pr list --state open --json number,headRefName,closingIssuesReferences --limit 1000) \
      || die "refused — could not list open pull requests; nothing selected."
  fi
  # An issue is already raised when an open pull request closes it, or — the fallback for a
  # pull request opened without the closing keyword — when its branch is feature/<N>-…, the name
  # /gaffer:build gives it.
  # Only this repository's issues count: a pull request that closes other/repo#12 says nothing of #12 here.
  # A reference with no url is taken as this repository's.
  raised=$(jq -r --arg repo "$repo" '[.[] | (.closingIssuesReferences // [] | .[]
      | select((.url // "") | . == "" or (ascii_downcase | startswith("https://github.com/\($repo | ascii_downcase)/")))
      | .number),
      (.headRefName | capture("^feature/(?<n>[0-9]+)-")? | .n | tonumber)] | unique | .[]' <<<"$prs") \
    || die "refused — the open pull request list was unreadable; nothing selected."
  # Label names compare without regard to case, as GitHub's do.
  candidates=$(jq -r --argjson raised "$(jq -s . <<<"$raised")" --arg parked "$PARKED_LABEL" \
      '[.[] | select((.labels | map(.name | ascii_downcase) | index($parked | ascii_downcase)) | not) | .number]
       | map(select(. as $n | $raised | index($n) | not)) | sort | .[]' <<<"$issues") \
    || die "refused — the $READY_LABEL issue list was unreadable; nothing selected."
  for n in $candidates; do
    blockers=$(gh api --paginate "repos/{owner}/{repo}/issues/$n/dependencies/blocked_by") \
      || die "refused — could not read what blocks #$n; nothing selected."
    # A blocker counts as met where it is this repository's and its pull request is in the stack.
    open=$(jq -s --argjson met "$met" --arg repo "$repo" '[.[][] | select(.state == "open")
        | select((((.repository_url // "") | ascii_downcase | endswith("/repos/\($repo | ascii_downcase)"))
            and (.number as $b | $met | index($b) != null)) | not)] | length' <<<"$blockers") \
      || die "refused — the blocker list for #$n was unreadable; nothing selected."
    [ "$open" = 0 ] || continue
    # The runner's own account, read once: its park comments do not count against the issue.
    # Only its comments are exempt; an issue it raised, edited, retitled or labelled still counts.
    [ -n "$runner" ] || read_runner
    # Who has written on the issue, as type and login: who raised it, edited its body, changed its
    # title, last added the ready label, or commented. The type matters because GraphQL names a
    # bot by a login an unrelated person can also hold. Deleted comments count: GitHub records
    # the author of a comment someone else deleted, so a stranger's comment that a confirmation
    # folded in and then deleted still shows here.
    writers=$(gh api graphql --paginate -F owner='{owner}' -F repo='{repo}' -F n="$n" -f query='
      query($owner: String!, $repo: String!, $n: Int!, $endCursor: String) {
        repository(owner: $owner, name: $repo) { issue(number: $n) { author { __typename login }
          userContentEdits(first: 100) { pageInfo { hasNextPage } nodes { editor { __typename login } } }
          timelineItems(first: 100, after: $endCursor, itemTypes: [ISSUE_COMMENT, COMMENT_DELETED_EVENT, LABELED_EVENT, RENAMED_TITLE_EVENT]) {
            pageInfo { hasNextPage endCursor }
            nodes { ... on IssueComment { author { __typename login } } ... on CommentDeletedEvent { deletedCommentAuthor { __typename login } }
              ... on LabeledEvent { actor { __typename login } label { name } } ... on RenamedTitleEvent { actor { __typename login } } } } } } }') \
      || die "refused — could not read who has written on #$n; nothing selected."
    # Prints why the issue is passed over, or nothing. A label event carries a label; a title
    # change carries only its actor. Label names compare without regard to case, as GitHub's do.
    why=$(jq -rs --argjson allowed "$WRITERS" --arg runner "$runner" --arg ready "$READY_LABEL" '
        def who: if . == null then "unknown" else "\(.__typename):\(.login)" end;
        .[0].data.repository.issue as $i | [.[].data.repository.issue.timelineItems.nodes[]] as $t
        | ([$t[] | select(has("label") and (.label.name | ascii_downcase) == ($ready | ascii_downcase))] | last) as $l
        | if $i.userContentEdits.pageInfo.hasNextPage then "its edit history is too long to check."
          elif $l == null then "nothing records who labelled it \($ready)."
          elif ([($i.author | who), ($i.userContentEdits.nodes[] | .editor | who),
                 ($t[] | select(has("actor") and (has("label") | not)) | .actor | who), ($l.actor | who),
                 ($t[] | select(has("author") or has("deletedCommentAuthor")) | (.author // .deletedCommentAuthor) | who | select(. != $runner))]
                - $allowed | length) != 0
          then "someone outside the settings'"'"' writers has raised, edited, retitled, labelled or commented on it."
          else empty end' <<<"$writers") \
      || die "refused — the writer list for #$n was unreadable; nothing selected."
    if [ -n "$why" ]; then
      say "skipped #$n — $why" >&2
      continue
    fi
    echo "$n${top:+ $top}"; return 0
  done
}

# free_name <prefix> <exists-command…> — <prefix>, or <prefix>-2, -3… — the first the command
# reports as not existing. Several branches set aside in one firing, or two attempts at one issue
# within a second, would otherwise collide.
free_name() {
  local base=$1 name=$1 i=1; shift
  while "$@" "$name"; do i=$((i+1)); name="$base-$i"; done
  echo "$name"
}
branch_exists() { git rev-parse -q --verify "refs/heads/$1" >/dev/null; }
log_exists() { [ -e "$1.log" ]; }

# keep_attempts <n> — rename every local feature/<n>-* branch to attempt/<n>-<stamp>, printing
# the new names. /gaffer:build stops when the issue's branch already exists with commits it has not
# inspected, so a branch left by a failed or killed run would park the issue again on retry.
# Renaming keeps the work for diagnosis and lets the next /gaffer:build start clean. Nothing is pushed.
keep_attempts() {
  local n=$1 b kept
  for b in $(git for-each-ref --format='%(refname:short)' "refs/heads/feature/$n-*"); do
    kept=$(free_name "attempt/$n-$STAMP" branch_exists)
    git branch -m "$b" "$kept" || die "could not rename $b to $kept."
    echo "$kept"
  done
}

# check_plugin — this checkout holds the plugin, is on main, clean, and holds nothing its origin's
# main does not. Checked against the origin/main the last fetch left, with no network call of its own:
# the scheduler's update step is what fetches, and a checkout that step could not fast-forward is
# refused here rather than run from. Nothing is changed to clear the way.
check_plugin() {
  local branch dirty
  [ -f "$PLUGIN_ROOT/.claude-plugin/plugin.json" ] \
    || die "refused — $PLUGIN_ROOT is not a plugin checkout (no .claude-plugin/plugin.json); nothing was run."
  branch=$(git -C "$CHECKOUT" rev-parse --abbrev-ref HEAD 2>/dev/null) \
    || die "refused — $CHECKOUT is not a git checkout, so what it holds cannot be checked; nothing was run."
  [ "$branch" = main ] || die "refused — $CHECKOUT has $branch checked out, not main; nothing was run."
  dirty=$(git -C "$CHECKOUT" status --porcelain) || die "could not read the state of $CHECKOUT; nothing was run."
  [ -z "$dirty" ] || die "refused — $CHECKOUT has uncommitted or untracked files; nothing was run."
  git -C "$CHECKOUT" rev-parse -q --verify refs/remotes/origin/main >/dev/null \
    || die "refused — $CHECKOUT has no origin/main to compare with; nothing was run."
  git -C "$CHECKOUT" merge-base --is-ancestor HEAD refs/remotes/origin/main \
    || die "refused — $CHECKOUT has local commits its origin's main does not; nothing was run."
}

# check_repo — gh, asked with no repository named, must choose the one the tracker skill sends every
# issue call to: origin's, under its current name. The runner's issue calls name no repository, so
# gh chooses; in a fork clone it chooses upstream (gh repo set-default, or an `upstream` remote), and
# the runner would select and park upstream's #N while the chain builds origin's. Origin's name is
# looked up rather than read from its URL, which still works after a rename or transfer but names
# the old repository. Where origin is not a GitHub URL there is no repository to compare, and the
# check passes.
check_repo() {
  local here chosen fix
  origin_named || return 0
  here=$(gh repo view "$ORIGIN_NAMED" --json nameWithOwner -q .nameWithOwner 2>/dev/null) \
    || die "refused — gh could not look up origin's repository, $ORIGIN_NAMED, which the issue commands use. Nothing was selected."
  fix="Run \`gh repo set-default $here\` in the clone. Nothing was selected."
  chosen=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null) \
    || die "refused — gh could not say which repository $CLONE resolves to, and the issue commands use its origin, $here. $fix"
  [ "$(tr '[:upper:]' '[:lower:]' <<<"$chosen")" = "$(tr '[:upper:]' '[:lower:]' <<<"$here")" ] \
    || die "refused — gh resolves $CLONE to $chosen, but the issue commands use its origin, $here. $fix"
}

# reset_clone — the latest main: no local change, no untracked or ignored file, and no local
# feature branch whose upstream is gone (merged and deleted on GitHub). attempt/* branches stay,
# even when a pushed twin they still track has been removed by hand.
reset_clone() {
  local gone
  git fetch -q --prune origin || die "could not fetch origin in $CLONE; nothing was run."
  git checkout -q -f -B main origin/main || die "could not check out origin/main in $CLONE; nothing was run."
  git clean -q -fdx || die "could not clean $CLONE; nothing was run."
  for gone in $(git for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads/feature | awk '$2 == "[gone]" {print $1}'); do
    git branch -q -D "$gone" || say "could not delete $gone, whose upstream is gone; continuing."
  done
}

# park <n> <log> <chain exit code> — label the issue parked and say why on it, from the chain's
# closing line. The exit code, not the closing line's prose, is what tells a usage-limit stop from
# every other failure: the chain decides that from the reply's typed error field, where the prose
# could be a report quoting a limit message it merely read about.
park() {
  local n=$1 log=$2 rc=$3 closing stage reason kept remote body open_prs opened b url
  closing=$(grep -E '^chain: FAILED at \[[0-9]+/[0-9]+\] ' "$log" | tail -n 1)
  if [ -n "$closing" ]; then
    stage=$(sed -E 's/^chain: FAILED at (\[[0-9]+\/[0-9]+\] [^ ]+) — .*/\1/' <<<"$closing")
    reason=${closing#* — }
  else
    stage="before the first stage"
    reason=$(grep -v '^[[:space:]]*$' "$log" | tail -n 1)
    reason=${reason:-no output}
  fi
  kept=$(keep_attempts "$n" | paste -sd' ')
  remote=$(git ls-remote --heads origin "refs/heads/feature/$n-*" | awk '{sub("refs/heads/", "", $2); print $2}' | paste -sd' ')
  # A pull request the run left open — typically a draft whose pre-review failed — keeps the issue
  # from being selected again, so un-parking alone would not rebuild it. Found by its feature/<N>-
  # branch, the one raise-pr opened it from. A query that fails is said in the comment rather than
  # guessed at, and then no pushed branch is called one without a pull request.
  if open_prs=$(gh pr list --state open --json url,headRefName --limit 1000 2>/dev/null) \
      && opened=$(jq -r --arg p "feature/$n-" '[.[] | select(.headRefName | startswith($p))] | map("\(.url) \(.headRefName)") | .[]' <<<"$open_prs" 2>/dev/null); then
    :
  else
    opened=; open_prs=unreadable
  fi
  body="Parked by the chain runner: the chain stopped at **$stage** — $reason"$'\n\n'
  body+="- Full log on the build machine: \`$log\`"$'\n'
  if [ -n "$kept" ]; then
    body+="- The attempt's commits are kept locally in the runner's clone on \`$kept\` (not pushed)."$'\n'
  fi
  for b in $remote; do
    if [ "$open_prs" = unreadable ]; then
      body+="- \`$b\` was pushed, but whether a pull request is open for it could not be checked. Check before un-parking: if one is open, the runner will not build this issue again until it is closed; if none is, remove or reuse the branch by hand, or the next push will be rejected."$'\n'
      continue
    fi
    awk -v b="$b" '$2 == b { f = 1 } END { exit !f }' <<<"$opened" && continue
    body+="- \`$b\` was pushed but has no open pull request. The runner never deletes anything on GitHub, so remove or reuse it by hand before un-parking, or the next push will be rejected."$'\n'
  done
  while read -r url b; do
    [ -n "$url" ] || continue
    body+="- $url is open from \`$b\`; the work on it is pushed and kept."$'\n'
  done <<<"$opened"
  if [ "$open_prs" = unreadable ] && [ -n "$remote" ]; then
    # Whether the runner would build the issue again is unknown, so neither closing below holds.
    if [ "$rc" = "$CHAIN_USAGE_LIMIT_EXIT" ]; then
      body+=$'\n'"The chain stopped because the Claude usage limit was reached, not because anything is wrong with the issue."
    fi
    body+=$'\n'"Remove the \`$PARKED_LABEL\` label once you have checked, as above."
  elif [ -n "$opened" ]; then
    # The runner skips an issue with an open pull request, so removing the label alone would leave
    # it parked in all but name. Either way out is the maintainer's: finish the pull request, or close it.
    if [ "$rc" = "$CHAIN_USAGE_LIMIT_EXIT" ]; then
      body+=$'\n'"The chain stopped because the Claude usage limit was reached, not because anything is wrong with the issue or the pull request."
    fi
    body+=$'\n'"The runner never builds an issue that has an open pull request, so removing the \`$PARKED_LABEL\` label alone will not rebuild it. Either finish the pull request by hand — check out its branch, fix what stopped the run, commit and push any fix you make to its branch, then run \`/gaffer:pre-review\`, which marks a draft ready — or close it, delete its branch, and remove the label to have the runner build this issue again from scratch."
  elif [ "$rc" = "$CHAIN_USAGE_LIMIT_EXIT" ]; then
    # Nothing to diagnose, so the comment says so first: a usage-limit stop and a genuine failure
    # would otherwise park identically, and the maintainer would read the transcript to tell them
    # apart. "From scratch" stays true — un-parking restarts the issue, it does not resume it.
    body+=$'\n'"Nothing on this issue needs looking at: the chain stopped because the Claude usage limit was reached, not because anything is wrong with the issue. Remove the \`$PARKED_LABEL\` label once the limit has reset, and the runner will build it again from scratch."
  else
    body+=$'\n'"Remove the \`$PARKED_LABEL\` label to have the runner build this issue again from scratch."
  fi
  gh issue edit "$n" --add-label "$PARKED_LABEL" >/dev/null || die "could not label #$n $PARKED_LABEL — it will be selected again. Log: $log"
  gh issue comment "$n" --body "$body" >/dev/null || die "#$n is parked but the comment could not be posted. Log: $log"
  say "#$n parked — $stage — $reason (log: $log)"
}

main() {
  local dry_run=0 settings selected n base log rc kept attempts top git_dir common_dir
  local -a chain_flags
  if [ "${1:-}" = --dry-run ]; then dry_run=1; shift; fi
  if [ $# -ne 1 ]; then usage; exit 1; fi
  case "$1" in --*) usage; exit 1 ;; esac
  # Absolute, because the chain is started from inside the clone and handed the same file.
  settings=$1
  case "$settings" in /*) ;; *) settings="$PWD/$settings" ;; esac

  for tool in git gh jq flock claude timeout; do
    command -v "$tool" >/dev/null 2>&1 || die "refused — $tool is not on PATH; nothing was run."
  done

  load_settings "$settings"
  # The plugin checkout before the tracker is queried: a machine fault is reported before
  # anything is chosen, and report mode says what the next firing would refuse on.
  check_plugin

  # The reset below is destructive, so the clone must be exactly the one set aside for it: its
  # top level, not a worktree (worktrees share the marker and would share branches with the
  # checkout they belong to), and marked.
  [ -d "$CLONE" ] || die "refused — the runner's clone $CLONE does not exist; create it, or correct \"clone\" in $settings. Nothing was run."
  cd "$CLONE" || die "refused — cannot enter $CLONE."
  top=$(git rev-parse --show-toplevel 2>/dev/null) || die "refused — $CLONE is not a git repository."
  git_dir=$(cd "$(git rev-parse --git-dir)" && pwd -P)
  common_dir=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
  if [ "$(cd "$top" && pwd -P)" != "$(pwd -P)" ] || [ "$git_dir" != "$common_dir" ] \
      || [ "$(git config --get chain-next.dedicated)" != true ]; then
    die "refused — $CLONE is not the runner's dedicated clone (a full clone marked with \`git config chain-next.dedicated true\`); nothing was run."
  fi
  check_repo

  if [ "$dry_run" = 1 ]; then
    selected=$(select_issue) || exit 1
    read -r n base <<<"$selected"
    if [ -n "$n" ]; then say "would build #$n on ${base:-main}"; else say "nothing eligible — the next firing would do nothing"; fi
    exit 0
  fi

  mkdir -p "$STATE/logs" || die "could not create $STATE/logs."
  # One chain at a time. A scheduler never starts an active unit twice, but running the script
  # directly, outside it, could overlap; a firing that finds the lock held is not an error, only a
  # no-op.
  exec 9>>"$STATE/lock" || die "could not open the lock $STATE/lock."
  if ! flock -n 9; then say "a run is already in progress; nothing started."; exit 0; fi

  selected=$(select_issue) || exit 1
  read -r n base <<<"$selected"
  if [ -z "$n" ]; then say "nothing eligible."; exit 0; fi

  STAMP=$(date -u +%Y%m%dT%H%M%SZ)
  say "building #$n in $CLONE${base:+ on $base}"
  say "gaffer at $(git -C "$CHECKOUT" rev-parse --short HEAD) in $CHECKOUT"
  reset_clone
  attempts=$(keep_attempts "$n") || die "could not set aside an earlier attempt at #$n; nothing was run."
  for kept in $attempts; do say "kept an earlier attempt at #$n as $kept"; done
  log=$(free_name "$STATE/logs/$n-$STAMP" log_exists).log
  # The chain reads skip_permissions from the settings file itself.
  chain_flags=(--settings "$settings")
  # The base the blockers were judged against, main included, so the chain picks no other.
  [ -z "$base" ] || chain_flags+=(--base "$base")
  # Started from the freshly reset main. Its stdin is /dev/null and its descriptor 9 is closed, so
  # no stage can hold the lock after the firing ends.
  bash "$CHAIN_DIR/chain.sh" "${chain_flags[@]}" "$n" </dev/null 9>&- 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  if [ "$rc" = 0 ]; then
    say "#$n raised (log: $log)"
    exit 0
  fi
  if [ "$rc" = "$CHAIN_CONFIG_EXIT" ]; then
    die "refused — the chain stopped on its own configuration (the settings, the plugin checkout, or CHAIN_STAGE_TIMEOUT; see the log), so #$n was not parked. Log: $log"
  fi
  park "$n" "$log" "$rc"
  exit 1
}

main "$@"
