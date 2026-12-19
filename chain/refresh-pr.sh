#!/usr/bin/env bash
#
# refresh-pr.sh — bring one open pull request level with main, in two halves that a repository's
# workflow runs apart, so that the agent never holds the credential that pushes.
#
#   Usage:  refresh-pr.sh merge <pr-number> --out <dir> [--before-agent <script>] [-- <claude flag>...]
#           refresh-pr.sh push <pull-request-url> <dir>
#
# MERGE, the unprivileged half, runs in a checkout of the pull request's head with full history and
# origin/main fetched. It merges origin/main, and starts /gaffer:refresh-pr only where that
# conflicts, with the plugin this script sits in and the model and effort of the refresh-pr stage
# (stage-flags.sh), passing on the claude flags given after `--`. It pushes nothing and calls no
# GitHub, and fetches nothing. It leaves in <dir> refresh.json (the outcome so far), refresh.bundle
# (the merge commit, where there is one) and result.json (where the agent ran, the model its session
# ran on and claude's result, and nothing else of the session: what pr-record.sh makes the Refresh
# record from). `--before-agent` names a bash script run in the
# checkout after a conflicting merge and before the agent, which is where a workflow puts main's
# agent settings and rules files in place. It must leave the conflicted files alone and stage
# nothing; what else it changes stays uncommitted.
#
# PUSH, the credentialed half, runs in a checkout of the repository with full history, signed in to
# push and comment. It runs nothing of the pull request's. Whatever <dir> claims, it pushes only a
# commit that check_result accepts, onto the head <dir> names, only while the branch is still on it,
# and never by rewriting: the branch only gains commits. It comments where a conflict was resolved and where
# the refresh needs the maintainer, and writes nothing else: no label, review, description edit,
# auto-merge or merge.
#
# THE LAST LINE of either, a refused call aside, is `refresh-pr: <outcome> — <detail>`, the outcome
# one of
#   current     the branch already holds main; nothing to do
#   updated     it was only out of date; merged with no agent
#   resolved    it conflicted, and the agent's resolution stands
#   unresolved  it needs the maintainer; nothing is pushed
#   moved       push only: the head moved while the refresh ran; nothing is written
#   skipped     push only: the pull request is not an open, ready one from this repository into main
#   failed      the run itself went wrong (a tool, GitHub, claude, a usage limit); exit non-zero
# and every outcome but `failed` exits 0. A usage limit exits 75, as chain.sh's does. `merge` writes
# no refresh.json when it fails, so a `push` after it writes nothing.
#
# Prerequisites: git 2.43 or later and jq; claude, signed in, for `merge`, with a git identity to
# commit as; gh, signed in, for `push`. There is no time limit here: the workflow's job sets one.
# Tests: refresh-pr.tests.sh beside this file.

# No -e: outcomes are decided from exit codes that are expected to be non-zero.
set -uo pipefail

CHAIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$CHAIN_DIR/.." && pwd)"
# shellcheck source=verdict.sh
source "$CHAIN_DIR/verdict.sh" || exit 1

USAGE_LIMIT_EXIT=75
FAILED_MARKER='gaffer-refresh-failed'
# A comment holds 65,536 characters; this leaves room for the words around the diff.
DIFF_LIMIT=60000

usage() {
  echo "usage: refresh-pr.sh merge <pr-number> --out <dir> [--before-agent <script>] [-- <claude flag>...]" >&2
  echo "       refresh-pr.sh push <pull-request-url> <dir>" >&2
}
refuse() { echo "refresh-pr: $1" >&2; usage; exit 1; }
finish() { echo "refresh-pr: $1 — $(flatten "$2")"; exit 0; }
die() { echo "refresh-pr: failed — $(flatten "$1")"; exit "${2:-1}"; }
flatten() { printf '%s' "$1" | tr -s '[:space:]' ' ' | sed -e 's/^ //' -e 's/ $//'; }

need() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH"
  done
}

# check_result <commit> <starting head> — whether <commit> is one merge commit of that head and a
# commit of main, differing from git's own merge of the two only in files that merge left
# conflicted, none left with a conflict marker. Leaves those files in CONFLICTED, or why not in
# REFUSAL. It reads commits and origin/main, never the working tree or what is checked out.
CONFLICTED=()
REFUSAL=
check_result() {
  local commit=$1 head=$2 parents second on_main on_head tree rc file known
  local -a words=() merged=() differing=()
  CONFLICTED=()
  REFUSAL=
  parents=$(git rev-list --parents -n 1 "$commit") || die "git could not read the result"
  read -r -a words <<<"$parents"
  if [ "${#words[@]}" != 3 ] || [ "${words[1]}" != "$head" ]; then
    REFUSAL="the result is not one merge commit of the starting head and main"
    return 1
  fi
  second=${words[2]}
  git merge-base --is-ancestor "$second" origin/main
  on_main=$?
  git merge-base --is-ancestor "$second" "$head"
  on_head=$?
  [ "$on_main" -le 1 ] && [ "$on_head" -le 1 ] || die "git could not check the merge's second parent"
  if [ "$on_main" != 0 ] || [ "$on_head" = 0 ]; then
    REFUSAL="the merge's second parent is not a commit of main that the head lacked"
    return 1
  fi
  # Attributes from the head, as the checkout the merge was made in had them.
  GIT_ATTR_SOURCE=$head git -c core.attributesFile=/dev/null merge-tree --write-tree --name-only \
    --no-messages -z "$head" "$second" > "$TMP/merge-tree"
  rc=$?
  [ "$rc" -le 1 ] || die "git could not repeat the merge to check the result"
  mapfile -d '' merged < "$TMP/merge-tree"
  tree=${merged[0]}
  for file in "${merged[@]:1}"; do [ -z "$file" ] || CONFLICTED+=("$file"); done
  git diff-tree -r --no-renames --name-only -z "$tree" "$commit^{tree}" > "$TMP/differing" \
    || die "git could not compare the result with the repeated merge"
  mapfile -d '' differing < "$TMP/differing"
  for file in "${differing[@]}"; do
    for known in ${CONFLICTED[@]+"${CONFLICTED[@]}"}; do
      [ "$file" != "$known" ] || continue 2
    done
    REFUSAL="the result changes a file that did not conflict: $file"
    return 1
  done
  [ "${#CONFLICTED[@]}" -gt 0 ] || return 0
  git --literal-pathspecs diff --no-ext-diff --no-textconv --no-color --text "$head" "$commit" \
    -- "${CONFLICTED[@]}" > "$TMP/resolution" || die "git could not read the resolution"
  # Seven characters at least: a conflict-marker-size attribute makes them longer.
  if LC_ALL=C grep -qE '^\+(<{7,}|\|{7,}|>{7,})( |$)' "$TMP/resolution"; then
    REFUSAL="the result still holds a conflict marker"
    return 1
  fi
}

# ---- merge --------------------------------------------------------------------------------------

# write_result <outcome> <commit or ''> <reason or ''> — refresh.json, and with a commit the bundle
# that carries it to the push.
write_result() {
  local outcome=$1 commit=$2 reason=$3
  if [ -n "$commit" ]; then
    git bundle create -q "$OUT/refresh.bundle" HEAD "^$HEAD_SHA" "^$MAIN_SHA" >&2 \
      || die "the merge commit could not be bundled"
  fi
  jq -n --argjson pr "$NUMBER" --arg outcome "$outcome" --arg head "$HEAD_SHA" --arg main "$MAIN_SHA" \
    --arg commit "$commit" --arg reason "$reason" \
    'def or_null: if . == "" then null else . end;
     {schema: 1, pr: $pr, outcome: $outcome, head: $head, main: $main,
      commit: ($commit | or_null), reason: ($reason | or_null)}' > "$OUT/refresh.json" \
    || die "the result could not be written"
}

unresolved() {
  write_result unresolved '' "$(flatten "$1")"
  finish unresolved "$1"
}

# What a conflicted file holds now, to tell whether the before-agent script changed it.
fingerprint() {
  local file
  for file in "$@"; do
    if [ -e "$file" ]; then git hash-object --no-filters -- "$file" 2>/dev/null || echo other
    else echo absent; fi
  done
}

# read_agent_verdict <report> — where the verdict says resolved, leaves its commit in COMMIT;
# anything else ends the run unresolved, as docs/verdict-schema.md reads a verdict.
read_agent_verdict() {
  local schema outcome reason verdict_type
  read_verdict "$1"
  # jq prints the first value's type before failing on text after it, so its exit status decides.
  verdict_type=$(jq -e -r 'type' 2>/dev/null <<<"$STAGE_VERDICT") || verdict_type=''
  [ "$verdict_type" = object ] \
    || unresolved "no readable verdict — the agent's report does not end with a JSON verdict"
  schema=$(jq -r 'if .schema == null then empty else (.schema | tojson) end' <<<"$STAGE_VERDICT")
  [ -n "$schema" ] || unresolved "no readable verdict — it carries no schema version"
  [ "$schema" = 1 ] || unresolved "the verdict has schema version $schema, which this script does not read"
  outcome=$(jq -r '.outcome | strings' <<<"$STAGE_VERDICT")
  if [ "$outcome" = failed ]; then
    # Flattened before the fallback is chosen: a reason of only whitespace is as good as none, and
    # would leave the closing line ending in a dangling dash.
    reason=$(flatten "$(jq -r '.reason | strings' <<<"$STAGE_VERDICT")")
    unresolved "${reason:-the agent reported a failure with no reason}"
  fi
  [ -n "$outcome" ] || unresolved "no readable verdict — the verdict names no outcome"
  [ "$outcome" = resolved ] \
    || unresolved "no readable verdict — the verdict's outcome is $(jq -r '.outcome | tojson' <<<"$STAGE_VERDICT"), not \"resolved\" or \"failed\""
  [ "$(jq -r 'has("reason")' <<<"$STAGE_VERDICT")" = false ] \
    || unresolved "no readable verdict — a resolved verdict that also carries a reason contradicts itself"
  COMMIT=$(jq -r '.commit | strings' <<<"$STAGE_VERDICT")
  [[ $COMMIT =~ ^[0-9a-f]{7,64}$ ]] || unresolved "no readable verdict — the resolved verdict names no commit"
}

merge_mode() {
  NUMBER=${1:-}
  [[ $NUMBER =~ ^[1-9][0-9]*$ ]] || refuse "merge needs a pull request number"
  shift
  local hook=''
  local -a extra=()
  OUT=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --out) [ $# -ge 2 ] || refuse "$1 needs a value"; OUT=$2; shift 2 ;;
      --before-agent) [ $# -ge 2 ] || refuse "$1 needs a value"; hook=$2; shift 2 ;;
      --) shift; extra=("$@"); break ;;
      *) refuse "unknown argument '$1'" ;;
    esac
  done
  [ -n "$OUT" ] || refuse "merge needs --out"
  need git jq claude

  # Both paths are the caller's, so they are settled before the directory changes.
  mkdir -p "$OUT" && OUT=$(cd "$OUT" && pwd) || die "the output directory could not be made"
  rm -f "$OUT/refresh.json" "$OUT/refresh.bundle" "$OUT/result.json"
  if [ -n "$hook" ]; then
    [ -f "$hook" ] || die "the before-agent script $hook does not exist"
    hook="$(cd "$(dirname "$hook")" && pwd)/$(basename "$hook")"
  fi
  local top status
  top=$(git rev-parse --show-toplevel) || die "this is not a git checkout"
  cd "$top" || die "the checkout could not be entered"
  status=$(git status --porcelain --untracked-files=no) || die "git could not read the checkout"
  [ -z "$status" ] || die "the checkout has uncommitted changes"
  MAIN_SHA=$(git rev-parse --verify -q 'origin/main^{commit}') \
    || die "origin/main is not in this checkout; fetch it first"
  HEAD_SHA=$(git rev-parse HEAD) || die "git could not read HEAD"

  if git merge-base --is-ancestor "$MAIN_SHA" "$HEAD_SHA"; then
    write_result current '' ''
    finish current "the branch already holds main"
  fi

  # rerere off: a remembered resolution would settle a conflict nobody looked at.
  local log
  local -a conflicted=() still=() overlay=()
  if log=$(git -c merge.conflictStyle=diff3 -c rerere.enabled=false merge --no-ff --no-edit \
    -m "Merge branch 'main' into the pull request branch" origin/main 2>&1); then
    write_result updated "$(git rev-parse HEAD)" ''
    finish updated "main merged with no conflict"
  fi
  mapfile -d '' conflicted < <(git diff --name-only --diff-filter=U -z)
  if [ "${#conflicted[@]}" = 0 ]; then
    printf '%s\n' "$log"
    die "git could not merge main"
  fi
  printf 'refresh-pr: conflicted: %s\n' "${conflicted[@]}"

  if [ -n "$hook" ]; then
    local before line i index index_after
    local -a after=()
    before=$(fingerprint "${conflicted[@]}")
    index=$(git ls-files --stage) || die "git could not read the index"
    bash "$hook" </dev/null || die "the before-agent script failed"
    mapfile -t after < <(fingerprint "${conflicted[@]}")
    i=0
    while IFS= read -r line; do
      [ "$line" = "${after[i]}" ] || die "the before-agent script changed the conflicted file ${conflicted[i]}"
      i=$((i + 1))
    done <<<"$before"
    mapfile -d '' still < <(git diff --name-only --diff-filter=U -z)
    [ "${still[*]}" = "${conflicted[*]}" ] || die "the before-agent script changed the merge's conflicts"
    index_after=$(git ls-files --stage) || die "git could not read the index"
    [ "$index_after" = "$index" ] || die "the before-agent script staged a change"
  fi
  # What differs from the index before the agent starts is not the agent's.
  mapfile -d '' overlay < <(git diff --name-only --diff-filter=u -z)

  local flags reply rc
  local -a model=()
  flags=$(bash "$CHAIN_DIR/stage-flags.sh" refresh-pr) || die "no model for the refresh-pr stage (see above)"
  read -r -a model <<<"$flags"
  # As in chain.sh: the prompt straight after -p, stdin redirected, and the wait for background
  # subagents lifted so the session finishes its own work.
  reply=$(CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 claude -p "/gaffer:refresh-pr $NUMBER" \
    --plugin-dir "$PLUGIN_ROOT" "${model[@]}" --output-format json --verbose \
    ${extra[@]+"${extra[@]}"} </dev/null)
  rc=$?
  # Written first: a run that fails still spent what its record counts. Of the session, only what the
  # record reads is kept: the workflow uploads <dir>, and a session holds all the agent read.
  jq -c 'if type == "array" then
      [(map(objects | select(.type == "system" and .subtype == "init")) | first // empty | {type, subtype, model}),
       (map(objects | select(.type == "result")) | last // empty)]
    else objects | select(.type == "result") end' <<<"$reply" > "$OUT/result.json" 2>/dev/null || : > "$OUT/result.json"
  reply=$(result_message "$reply")

  # None of these says anything about the conflict, so none is reported on the pull request.
  local cause
  # A session holds all the agent read, so only a reply with no JSON object in it is quoted whole.
  cause=$(jq -r '[.subtype, .result] | map(strings) | join(" — ")' 2>/dev/null <<<"$reply") || case $reply in
    *'{'*) cause="claude's reply held no readable result message" ;;
    *) cause=$reply ;;
  esac
  cause=${cause:-no detail}
  [ "$(jq -r '.api_error // empty' 2>/dev/null <<<"$reply")" != usage_limit_reached ] \
    || die "the Claude usage limit was reached: $cause" "$USAGE_LIMIT_EXIT"
  [ "$rc" = 0 ] || die "claude exited with $rc: $cause"
  [ "$(jq -r 'type' 2>/dev/null <<<"$reply")" = object ] || die "claude's reply was not a JSON object"
  [ "$(jq -r '.is_error // false' <<<"$reply")" != true ] \
    || die "claude reported an error: $cause"
  local report
  report=$(jq -r '.result // empty' <<<"$reply")
  printf '%s\n' "$report"
  read_agent_verdict "$report"

  [ "$(git rev-parse --verify -q "$COMMIT^{commit}")" = "$(git rev-parse HEAD)" ] \
    || unresolved "the verdict names $COMMIT, which is not the commit the checkout is on"
  COMMIT=$(git rev-parse HEAD)
  check_result "$COMMIT" "$HEAD_SHA" || unresolved "$REFUSAL"

  # The suite the agent ran saw the working tree, so a change left out of the commit may be what
  # made it pass.
  local file known
  local -a changed=()
  git diff --name-only -z HEAD > "$TMP/changed" || die "git could not read the checkout"
  mapfile -d '' changed < "$TMP/changed"
  for file in "${changed[@]}"; do
    for known in ${overlay[@]+"${overlay[@]}"}; do
      [ "$file" != "$known" ] || continue 2
    done
    unresolved "the agent left uncommitted changes to tracked files: $file"
  done

  write_result resolved "$COMMIT" ''
  finish resolved "$COMMIT resolves the conflicts"
}

# ---- push ---------------------------------------------------------------------------------------

# fence_for <file> — a run of backticks longer than any the file holds, three at least.
fence_for() {
  local longest fence='```'
  longest=$(grep -o '`\+' "$1" | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')
  while [ "${#fence}" -le "$longest" ]; do fence="$fence\`"; done
  printf '%s' "$fence"
}

post_comment() { gh pr comment "$NUMBER" --repo "$REPO" --body-file "$1" </dev/null >/dev/null; }

# A zero-width space after every `@`. The push credential may post as the maintainer, whose comment
# a mention workflow matching `@claude` as plain text would answer, fence or no fence.
ZWSP=$'\xe2\x80\x8b'
unmention() { LC_ALL=C sed "s/@/@$ZWSP/g"; }

# give_up <reason> — comment that the pull request needs the maintainer, and end unresolved. The
# marker is the first line, where a workflow reads it, and the reason, which a model or the branch
# may have worded, is fenced, unable to open a comment of its own and unmentioned, so it can
# neither forge a marker nor mention anyone.
give_up() {
  local reason fence
  reason=$(flatten "$1")
  reason=${reason:0:2000}
  reason=${reason//<!--/<! --}
  reason=$(unmention <<<"$reason")
  printf '%s\n' "$reason" > "$TMP/reason"
  fence=$(fence_for "$TMP/reason")
  {
    printf '<!-- %s head=%s -->\n' "$FAILED_MARKER" "$HEAD_SHA"
    # shellcheck disable=SC2016
    printf 'The refresh could not bring this branch up to date with `main`, so it needs the maintainer. Nothing was pushed. Why:\n\n'
    printf '%stext\n%s\n%s\n' "$fence" "$reason" "$fence"
  } > "$TMP/comment.md"
  post_comment "$TMP/comment.md" || die "the comment saying why could not be posted; nothing was pushed"
  finish unresolved "$reason"
}

# resolved_comment <commit> — the comment on a pushed resolution, in $TMP/comment.md.
resolved_comment() {
  local commit=$1 fence cut=''
  GIT_ATTR_SOURCE=$HEAD_SHA git -c core.quotePath=false show --remerge-diff --format= --no-color \
    --no-ext-diff --no-textconv "$commit" | unmention > "$TMP/diff" || return 1
  # Bytes, so the limit holds whatever the diff's encoding; whole lines, so none is split.
  LC_ALL=C awk -v limit="$DIFF_LIMIT" '{ n += length($0) + 1; if (n > limit) exit; print }' \
    "$TMP/diff" > "$TMP/shown"
  [ "$(wc -l < "$TMP/shown")" = "$(wc -l < "$TMP/diff")" ] || cut=1
  fence=$(fence_for "$TMP/shown")
  {
    # shellcheck disable=SC2016
    printf 'This branch was brought up to date with `main` and its conflicts resolved, in %s.\n\n' "$commit"
    if [ -n "$cut" ]; then
      # shellcheck disable=SC2016
      printf 'The remerge diff of the resolved hunks is cut short to fit a comment; `git show --remerge-diff %s` shows it whole.\n\n' "$commit"
    else
      printf 'The remerge diff of the resolved hunks:\n\n'
    fi
    printf '%sdiff\n' "$fence"
    cat "$TMP/shown"
    printf '%s\n' "$fence"
  } > "$TMP/comment.md"
}

# Sets NOW to the branch's head on origin, empty where the branch is gone.
read_remote_head() {
  local refs
  refs=$(git ls-remote origin "refs/heads/$BRANCH") || die "origin could not be read; nothing was pushed"
  NOW=$(awk -v ref="refs/heads/$BRANCH" '$2 == ref { print $1 }' <<<"$refs")
}

moved() {
  finish moved "the head of $BRANCH moved from $HEAD_SHA while the refresh ran; nothing was pushed or commented"
}

push_mode() {
  [ $# -eq 2 ] || refuse "push needs a pull request URL and the directory merge wrote"
  local url=$1 dir=$2
  [[ $url =~ ^https://github\.com/([^/[:space:]]+/[^/[:space:]]+)/pull/([1-9][0-9]*)$ ]] \
    || refuse "'$url' is not a pull request URL"
  REPO=${BASH_REMATCH[1]} NUMBER=${BASH_REMATCH[2]}
  need git jq gh
  dir=$(cd "$dir" 2>/dev/null && pwd) || die "$2 holds no refresh result; nothing was pushed or commented"
  local file="$dir/refresh.json" outcome
  [ -f "$file" ] || die "$dir holds no refresh result; nothing was pushed or commented"
  jq -e --argjson pr "$NUMBER" '.schema == 1 and .pr == $pr
    and (.outcome | IN("current", "updated", "resolved", "unresolved"))
    and (.head | type == "string" and test("\\A([0-9a-f]{40}|[0-9a-f]{64})\\z"))' "$file" >/dev/null 2>&1 \
    || die "$file is not a refresh result of $url; nothing was pushed or commented"
  outcome=$(jq -r .outcome "$file")
  HEAD_SHA=$(jq -r .head "$file")
  [ "$outcome" != current ] || finish current "the branch already holds main; nothing to push"

  local pr
  pr=$(gh pr view "$NUMBER" --repo "$REPO" --json state,isDraft,isCrossRepository,baseRefName,headRefName </dev/null) \
    || die "$url could not be read; nothing was pushed or commented"
  jq -e '.state == "OPEN" and .isDraft == false and .isCrossRepository == false and .baseRefName == "main"' <<<"$pr" >/dev/null
  case $? in
    0) ;;
    1) finish skipped "$url is not an open, ready pull request from this repository into main; nothing was pushed or commented" ;;
    *) die "$url could not be read; nothing was pushed or commented" ;;
  esac
  BRANCH=$(jq -r .headRefName <<<"$pr")
  git check-ref-format "refs/heads/$BRANCH" || die "$url names no usable head branch"
  read_remote_head
  # A branch already on the result's commit was pushed by an earlier run, which may still owe the
  # comment.
  local claimed
  claimed=$(jq -r '.commit // "none"' "$file")
  [ "$NOW" = "$HEAD_SHA" ] || [ "$NOW" = "$claimed" ] || moved
  [ "$outcome" != unresolved ] || give_up "$(jq -r '.reason // "no reason was given"' "$file")"

  local commit why
  git fetch -q origin main || die "main could not be fetched; nothing was pushed"
  git fetch -q "$dir/refresh.bundle" HEAD || die "the merge commit could not be read from $dir; nothing was pushed"
  commit=$(git rev-parse FETCH_HEAD) || die "the merge commit could not be read from $dir; nothing was pushed"
  check_result "$commit" "$HEAD_SHA" || give_up "$REFUSAL"

  # The lease refuses the push if the head has moved since it was read. check_result has made the
  # starting head the commit's first parent, so nothing is rewritten.
  if [ "$NOW" != "$commit" ] \
    && ! why=$(git push -q --force-with-lease="refs/heads/$BRANCH:$HEAD_SHA" origin "$commit:refs/heads/$BRANCH" 2>&1); then
    printf '%s\n' "$why"
    read_remote_head
    if [ "$NOW" != "$commit" ]; then
      [ "$NOW" = "$HEAD_SHA" ] || moved
      die "the push to $BRANCH was refused; nothing was pushed"
    fi
  fi

  # Which comment is owed is read from the commits, not from what the merge half claimed.
  [ "${#CONFLICTED[@]}" -gt 0 ] || finish updated "pushed $commit to $BRANCH"
  resolved_comment "$commit" && post_comment "$TMP/comment.md" \
    || die "pushed $commit to $BRANCH, but the comment on the resolution could not be posted"
  finish resolved "pushed $commit to $BRANCH"
}

TMP=$(mktemp -d) || die "mktemp failed"
trap 'rm -rf "$TMP"' EXIT

mode=${1:-}
[ $# -eq 0 ] || shift
case $mode in
  merge) merge_mode "$@" ;;
  push) push_mode "$@" ;;
  *) refuse "unknown mode '$mode'" ;;
esac
