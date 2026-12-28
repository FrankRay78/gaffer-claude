#!/usr/bin/env bash
#
# stack.tests.sh — standalone test matrix for stack.sh.
#
# stack.sh is what the chain and its stage commands ask GitHub about a stack of pull requests:
# which branch a new issue is built on, what has become of a base's pull request, how to rebase
# off a base that has merged, and how a pull request is linked as a GitHub stack. Every case
# runs it in a throwaway git repo under a mktemp sandbox with a stub `gh` first on PATH, so
# nothing reaches GitHub. Exits non-zero on any failure. Run it after any edit to the script.
#
#   Usage:  bash plugin-tests/stack.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK="$HERE/../plugin/scripts/stack.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

# The stub gh. One log line per call. Pull requests live in prs.json, each with number, url,
# state, headRefName, baseRefName, isDraft, isCrossRepository, author, closingIssuesReferences
# and body; `pr list` filters by --state and --head as gh does, it and `pr view` answer only the
# --json fields asked for, and `pr edit` and `pr ready` write back. The signed-in login is the
# `login` file. GitHub's stacks are stacks.json, as the stacks endpoint lists them, and each POST
# to it is logged to stack-posts as `<path> <body>`. A gh-fail-<first>-<second> file fails that
# command, gh-fail-stacks the stacks endpoint, and gh-fail-stacks-post the POSTs alone.
mkdir -p "$SB/bin"
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/gh-log"
[ ! -f "$STUB_DIR/gh-fail-$1-$2" ] || { echo "gh: HTTP 502: Bad Gateway" >&2; exit 1; }
args=("$@")
opt() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = "$1" ] && { printf '%s' "${args[i+1]}"; return; }; done; }
prs="$STUB_DIR/prs.json"
update() { jq "$@" "$prs" > "$prs.tmp" && mv "$prs.tmp" "$prs"; }
asked='def asked: with_entries(select(.key as $k | $fields | split(",") | index($k)));'
case "$1 $2" in
  "repo view") echo o/r ;;
  "pr list")
    jq -c --arg s "$(opt --state)" --arg h "$(opt --head)" --arg fields "$(opt --json)" \
      "$asked"' map(select(($s == "all" or .state == "OPEN") and ($h == "" or .headRefName == $h)) | asked)' "$prs" ;;
  "pr view") jq -c --arg u "$3" --arg fields "$(opt --json)" "$asked"' .[] | select(.url == $u) | asked' "$prs" ;;
  "pr edit")
    if [ -n "$(opt --base)" ]; then update --arg u "$3" --arg b "$(opt --base)" 'map(if .url == $u then .baseRefName = $b else . end)'; fi
    if [ -n "$(opt --body-file)" ]; then update --arg u "$3" --rawfile b "$(opt --body-file)" 'map(if .url == $u then .body = $b else . end)'; fi
    echo "$3" ;;
  "pr ready") update --arg u "$3" 'map(if .url == $u then .isDraft = false else . end)' ;;
  "api user") cat "$STUB_DIR/login" ;;
  "api repos/o/r/stacks"*)
    [ ! -f "$STUB_DIR/gh-fail-stacks" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    n=${2##*pull_request=}
    jq -c --argjson n "$n" 'map(select([.pull_requests[].number] | index($n)))' "$STUB_DIR/stacks.json" ;;
  "api --method")
    [ ! -f "$STUB_DIR/gh-fail-stacks" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    [ ! -f "$STUB_DIR/gh-fail-stacks-post" ] || { echo "gh: Validation Failed (HTTP 422)" >&2; exit 1; }
    printf '%s %s\n' "$4" "$(jq -c .)" >> "$STUB_DIR/stack-posts" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
# The stub ssh answers `ssh -G <host>`: github-work is an alias for github.com.
cat > "$SB/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ "$2" = github-work ] && echo "hostname github.com" || echo "hostname $2"
STUB
chmod +x "$SB/bin/gh" "$SB/bin/ssh"

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC out:[$OUT] err:[$ERR]"; fail=$((fail+1)); fi; }

# Git alone is sent to the bare repository: the origin URL the script reads stays GitHub's.
reach_origin() {
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$ORIGIN.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/o/r.git "$@"
}
git_in() { reach_origin git -C "$REPO" "$@"; }

# A fresh repo with one commit on main, pushed to a bare origin, its origin URL reading as o/r
# on GitHub, and a stub directory with no pull requests or stacks, per case.
new_case() {
  cases=$((cases+1))
  local d="$SB/case$cases"
  export STUB_DIR="$d/stub"
  ORIGIN="$d/origin.git"; REPO="$d/repo"
  mkdir -p "$STUB_DIR"
  git init -q --bare -b main "$ORIGIN"
  git init -q -b main "$REPO"
  git -C "$REPO" config user.name t
  git -C "$REPO" config user.email t@example.invalid
  git -C "$REPO" config commit.gpgsign false
  git -C "$REPO" remote add origin https://github.com/o/r.git
  git_in commit -q --allow-empty -m init
  git_in push -q origin main
  printf 'maintainer\n' > "$STUB_DIR/login"
  echo '[]' > "$STUB_DIR/prs.json"
  echo '[]' > "$STUB_DIR/stacks.json"
}

# pr <number> <head> <base> [jq overrides] — add an open, ready pull request of the maintainer's.
pr() {
  local f="$STUB_DIR/prs.json"
  jq --argjson n "$1" --arg h "$2" --arg b "$3" \
    ". += [{number: \$n, url: \"https://github.com/o/r/pull/\\(\$n)\", state: \"OPEN\", headRefName: \$h, baseRefName: \$b,
      isDraft: false, isCrossRepository: false, author: {login: \"maintainer\"}, closingIssuesReferences: [], body: \"Why.\"} + (${4:-{\}})]" \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

# run <args…> — run stack.sh from the case repo. Sets OUT, ERR and RC.
run() {
  OUT="$(cd "$REPO" && PATH="$SB/bin:$PATH" bash "$STACK" "$@" 2>"$STUB_DIR/err")"; RC=$?
  ERR="$(cat "$STUB_DIR/err")"
}
field() { jq -r --argjson n "$1" ".[] | select(.number == \$n) | $2" "$STUB_DIR/prs.json"; }
posts() { cat "$STUB_DIR/stack-posts" 2>/dev/null; }

echo "pick — the branch a new issue is built on:"
new_case
pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a
run pick 13
ok "the highest-numbered open pull request's branch" '[ "$RC" = 0 ] && [ "$OUT" = feature/12-b ]'
new_case
run pick 13
ok "main where there is none" '[ "$RC" = 0 ] && [ "$OUT" = main ]'
for skip in '{isDraft: true}' '{isCrossRepository: true}' '{author: {login: "someone"}}' '{headRefName: "fix/12-b"}' '{headRefName: "feature/net10-upgrade"}'; do
  new_case
  pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a "$skip"
  run pick 13
  ok "passed over: $skip" '[ "$RC" = 0 ] && [ "$OUT" = feature/11-a ]'
done
for ref in 12 '#12' https://github.com/o/r/issues/12 'o/r#12'; do
  new_case
  pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a
  run pick "$ref"
  ok "the issue's own branch is passed over, the issue named as $ref" '[ "$RC" = 0 ] && [ "$OUT" = feature/11-a ]'
done
new_case
pr 21 feature/11-a main; pr 22 feature/99-b feature/11-a '{closingIssuesReferences: [{number: 12}]}'
run pick 12
ok "a pull request that closes the issue is passed over, whatever its branch" '[ "$RC" = 0 ] && [ "$OUT" = feature/11-a ]'
new_case
pr 21 feature/DEV-112-fix-login main
run pick DEV-113
ok "a branch carrying another tracker's key qualifies" '[ "$RC" = 0 ] && [ "$OUT" = feature/DEV-112-fix-login ]'
run pick dev-112
ok "… and is the issue's own, whatever the key's case" '[ "$RC" = 0 ] && [ "$OUT" = main ]'
new_case
pr 21 feature/11-a main; printf 'Maintainer\n' > "$STUB_DIR/login"
run pick 13
ok "logins compare without regard to case" '[ "$OUT" = feature/11-a ]'
for f in pr-list api-user repo-view; do
  new_case
  pr 21 feature/11-a main; touch "$STUB_DIR/gh-fail-$f"
  run pick 13
  ok "a failed gh $f names no base, rather than guessing main" '[ "$RC" != 0 ] && [ -z "$OUT" ] && [ -n "$ERR" ]'
done
new_case
git -C "$REPO" remote set-url origin https://example.invalid/o/r.git
run pick 13
ok "an origin that is not on GitHub names no base" '[ "$RC" != 0 ] && [ -z "$OUT" ]'
new_case
git -C "$REPO" remote remove origin
run pick 13
ok "a clone with no origin names no base, and says origin is missing" '[ "$RC" != 0 ] && [ -z "$OUT" ] && grep -qF "no origin remote" <<<"$ERR"'
new_case
git -C "$REPO" remote set-url origin git@github-work:o/r.git
run pick 13
ok "an SSH host alias for GitHub is read as GitHub" '[ "$RC" = 0 ] && [ "$OUT" = main ]'

echo "target — what has become of a base's pull request:"
new_case
pr 21 feature/11-a main
run target feature/11-a
ok "open" '[ "$RC" = 0 ] && [ "$OUT" = open ]'
new_case
pr 21 feature/11-a main '{state: "MERGED"}'
run target feature/11-a
ok "merged" '[ "$RC" = 0 ] && [ "$OUT" = merged ]'
new_case
pr 21 feature/11-a main '{state: "CLOSED"}'
run target feature/11-a
ok "closed without merging" '[ "$RC" = 0 ] && [ "$OUT" = closed ]'
new_case
pr 21 feature/11-a main '{state: "CLOSED"}'; pr 23 feature/11-a main
run target feature/11-a
ok "an open one wins over an earlier closed one" '[ "$OUT" = open ]'
new_case
pr 21 feature/11-a main '{state: "MERGED"}'; pr 23 feature/11-a main '{state: "CLOSED"}'
run target feature/11-a
ok "with none open, the latest decides" '[ "$OUT" = closed ]'
new_case
pr 21 feature/11-a main '{state: "CLOSED", isCrossRepository: true}'
run target feature/11-a
ok "none, a fork's pull request from a branch of that name aside" '[ "$RC" = 0 ] && [ "$OUT" = none ]'
new_case
pr 21 feature/11-a main '{state: "MERGED"}'; pr 22 feature/12-b feature/11-a '{state: "MERGED"}'
run target feature/12-b
ok "merged, where a stack merge left the branch below as its base" '[ "$RC" = 0 ] && [ "$OUT" = merged ]'
new_case
pr 21 feature/11-a release '{state: "MERGED"}'
run target feature/11-a
ok "merged into a branch that never reached main is an error" '[ "$RC" != 0 ] && [ -z "$OUT" ] && grep -qF "merged into release, not main" <<<"$ERR"'
new_case
touch "$STUB_DIR/gh-fail-pr-list"
run target feature/11-a
ok "an unreadable list is an error, not none" '[ "$RC" != 0 ] && [ -z "$OUT" ]'

echo "settle — a base that has merged:"
# stacked — the parent's branch feature/12-b pushed, and feature/13-c built on it, recording it,
# with its own commit pushed.
stacked() {
  git_in checkout -q -b feature/12-b main
  echo parent > "$REPO/parent.txt"; git_in add -A; git_in commit -q -m "parent work"
  git_in push -q -u origin feature/12-b
  built_on=$(git -C "$REPO" rev-parse HEAD)
  git_in checkout -q -b feature/13-c
  git_in config branch.feature/13-c.gafferBase feature/12-b
  git_in config branch.feature/13-c.gafferBaseCommit "$built_on"
  echo child > "$REPO/child.txt"; git_in add -A; git_in commit -q -m "child work"
  git_in push -q -u origin feature/13-c
}
# squash_merged — the parent squash-merged into origin's main, as GitHub does it.
squash_merged() {
  git_in checkout -q main
  echo parent > "$REPO/parent.txt"; git_in add -A; git_in commit -q -m "parent work (#22)"
  git_in push -q origin main
  git_in reset -q --hard HEAD~1
  git_in checkout -q feature/13-c
}
URL=https://github.com/o/r/pull/23
# The commands settle prints, as a reader would paste them: the fenced block of the pull
# request's body.
rebase_commands() { field 23 .body | awk '/^```/ { f = !f; next } f'; }

# SCENARIO: the base is merged and deleted during the run
new_case
stacked
pr 22 feature/12-b main '{state: "MERGED"}'
# GitHub retargets a pull request whose base branch it deletes.
pr 23 feature/13-c main '{isDraft: true}'
squash_merged
git -C "$ORIGIN" update-ref -d refs/heads/feature/12-b
run settle "$URL"
ok "it says the base merged, and gives the commands on stdout and in the description" \
  '[ "$RC" = 0 ] && grep -qF "git rebase --onto origin/main $built_on" <<<"$OUT" && grep -qF "git rebase --onto origin/main $built_on" <<<"$(rebase_commands)" && grep -qF "Why." <<<"$(field 23 .body)"'
ok "they clear the recorded base and commit, and end by marking the draft ready" \
  'grep -qF "gafferBaseCommit" <<<"$(rebase_commands)" && [ "$(rebase_commands | tail -n 1)" = "gh pr ready $URL" ]'
ok "it leaves the pull request a draft" '[ "$(field 23 .isDraft)" = true ]'
git_in checkout -q main
rebase_commands > "$STUB_DIR/rebase.sh"
OUT=$(cd "$REPO" && PATH="$SB/bin:$PATH" reach_origin bash -e "$STUB_DIR/rebase.sh" 2>&1); RC=$?; ERR=
ok "pasted as they are, they leave the branch holding only its own commit over main, pushed" \
  '[ "$RC" = 0 ] && [ "$(git -C "$REPO" log origin/main..feature/13-c --format=%s)" = "child work" ] && [ "$(git -C "$ORIGIN" rev-parse feature/13-c)" = "$(git -C "$REPO" rev-parse feature/13-c)" ]'
ok "… with the recorded base and commit gone, and the pull request ready" \
  '[ -z "$(git -C "$REPO" config --get-regexp "branch\.feature/13-c\.gaffer")" ] && [ "$(field 23 .isDraft)" = false ]'

new_case
stacked
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c feature/12-b
run settle "$URL"
ok "a merged base whose branch is kept is retargeted to main all the same" '[ "$RC" = 0 ] && [ "$(field 23 .baseRefName)" = main ] && grep -qF "git rebase --onto" <<<"$OUT"'
ok "a pull request already ready gets no mark-ready command" '! grep -qF "gh pr ready" <<<"$OUT"'
run settle "$URL"
ok "a second run leaves one rebase block in the description" '[ "$(grep -c "git rebase --onto" <<<"$(field 23 .body)")" = 1 ] && grep -qF "Why." <<<"$(field 23 .body)"'
new_case
stacked
pr 22 feature/12-b main; pr 23 feature/13-c feature/12-b
run settle "$URL"
ok "an open base: nothing to say, nothing changed" '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$(field 23 .baseRefName)" = feature/12-b ] && [ "$(field 23 .body)" = "Why." ]'
new_case
stacked
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c main
git_in reset -q --hard main
run settle "$URL"
ok "a branch no longer holding the recorded commit has been rebased: nothing to say" '[ "$RC" = 0 ] && [ -z "$OUT" ]'
new_case
git_in checkout -q -b feature/13-c
run settle "$URL"
ok "a branch with no recorded base asks GitHub nothing" '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ ! -e "$STUB_DIR/gh-log" ]'
new_case
stacked
touch "$STUB_DIR/gh-fail-pr-list"
run settle "$URL"
ok "an unreadable base is an error" '[ "$RC" != 0 ] && [ -n "$ERR" ]'
new_case
stacked
pr 22 feature/12-b main '{state: "CLOSED"}'; pr 23 feature/13-c feature/12-b
run settle "$URL"
ok "a base closed without merging is an error, and nothing is changed" '[ "$RC" != 0 ] && [ -z "$OUT" ] && [ "$(field 23 .baseRefName)" = feature/12-b ] && [ "$(field 23 .body)" = "Why." ]'
new_case
stacked
pr 23 feature/13-c feature/12-b
run settle "$URL"
ok "a base with no pull request: nothing to say, nothing changed" '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ "$(field 23 .baseRefName)" = feature/12-b ] && [ "$(field 23 .body)" = "Why." ]'
new_case
stacked
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c feature/12-b
touch "$STUB_DIR/gh-fail-pr-edit"
run settle "$URL"
ok "a refused retarget is an error" '[ "$RC" != 0 ] && [ -z "$OUT" ] && grep -qF "could not retarget" <<<"$ERR"'
new_case
stacked
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c main
touch "$STUB_DIR/gh-fail-pr-edit"
run settle "$URL"
ok "a description that cannot be edited is an error, which still gives the commands" '[ "$RC" != 0 ] && grep -qF "git rebase --onto origin/main $built_on" <<<"$ERR"'
new_case
stacked
git_in config --unset branch.feature/13-c.gafferBaseCommit
git_in checkout -q feature/12-b
git_in commit -q --allow-empty -m "a later parent fix"
git_in push -q origin feature/12-b
git_in checkout -q feature/13-c
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c main
run settle "$URL"
ok "with no commit recorded, the rebase starts where the branch left its base" '[ "$RC" = 0 ] && grep -qF "git rebase --onto origin/main $built_on" <<<"$OUT" && ! grep -qF gafferBaseCommit <<<"$OUT"'
new_case
stacked
git_in config branch.feature/13-c.gafferBaseCommit 0000000000000000000000000000000000000000
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c main
run settle "$URL"
ok "a recorded commit that cannot be read is an error" '[ "$RC" != 0 ] && [ -z "$OUT" ] && [ -n "$ERR" ]'

new_case
stacked
pr 22 feature/12-b main "{state: \"MERGED\", headRefOid: \"$built_on\"}"
run target feature/12-b
ok "a branch still at its merged head is merged" '[ "$RC" = 0 ] && [ "$OUT" = merged ]'
git_in checkout -q feature/12-b
git_in commit -q --allow-empty -m "work after the merge"
git_in push -q origin feature/12-b
run target feature/12-b
ok "a long-lived base that has moved on since its merge is not a merged one" '[ "$RC" = 0 ] && [ "$OUT" = none ]'
new_case
stacked
git_in config --unset branch.feature/13-c.gafferBaseCommit
git_in update-ref -d refs/remotes/origin/feature/12-b
pr 22 feature/12-b main '{state: "MERGED"}'; pr 23 feature/13-c feature/12-b
run settle "$URL"
ok "with no commit recorded and no fork point, it is an error and nothing is changed" '[ "$RC" != 0 ] && [ -z "$OUT" ] && grep -qF "is not recorded" <<<"$ERR" && [ "$(field 23 .baseRefName)" = feature/12-b ] && [ "$(field 23 .body)" = "Why." ]'

echo "link — a GitHub stack:"
new_case
pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a
run link https://github.com/o/r/pull/22
ok "two unlinked pull requests make a new stack, bottom first" '[ "$RC" = 0 ] && [ "$(posts)" = "repos/o/r/stacks {\"pull_requests\":[21,22]}" ]'
new_case
pr 20 feature/10-z main; pr 21 feature/11-a feature/10-z; pr 22 feature/12-b feature/11-a
run link https://github.com/o/r/pull/22
ok "the whole chain below goes into a new stack" '[ "$(posts)" = "repos/o/r/stacks {\"pull_requests\":[20,21,22]}" ]'
new_case
pr 20 feature/10-z main; pr 21 feature/11-a feature/10-z; pr 22 feature/12-b feature/11-a
echo '[{"number": 8, "open": true, "pull_requests": [{"number": 20}, {"number": 21}]}]' > "$STUB_DIR/stacks.json"
run link https://github.com/o/r/pull/22
ok "a stack that holds the one below is extended" '[ "$RC" = 0 ] && [ "$(posts)" = "repos/o/r/stacks/8/add {\"pull_requests\":[22]}" ]'
echo '[{"number": 8, "open": true, "pull_requests": [{"number": 21}, {"number": 22}]}]' > "$STUB_DIR/stacks.json"
rm "$STUB_DIR/stack-posts"
run link https://github.com/o/r/pull/22
ok "one already in it is left alone" '[ "$RC" = 0 ] && [ -z "$(posts)" ]'
new_case
pr 20 feature/10-z main; pr 21 feature/11-a feature/10-z; pr 22 feature/12-b feature/11-a; pr 23 feature/13-c feature/12-b
echo '[{"number": 8, "open": true, "pull_requests": [{"number": 20}, {"number": 21}]}]' > "$STUB_DIR/stacks.json"
run link https://github.com/o/r/pull/23
ok "a stack further down is extended with the unlinked ones above it" '[ "$RC" = 0 ] && [ "$(posts)" = "repos/o/r/stacks/8/add {\"pull_requests\":[22,23]}" ]'
new_case
pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a '{isDraft: true}'
run link https://github.com/o/r/pull/22
ok "a draft is never linked, and that is said" '[ "$RC" != 0 ] && [ -z "$(posts)" ] && grep -qF draft <<<"$ERR"'
new_case
pr 21 feature/11-a main '{isDraft: true}'; pr 22 feature/12-b feature/11-a
run link https://github.com/o/r/pull/22
ok "nor is a draft below it, in a stack not yet made" '[ "$RC" != 0 ] && [ -z "$(posts)" ]'
new_case
pr 22 feature/12-b main
run link https://github.com/o/r/pull/22
ok "a pull request into main is stacked on nothing" '[ "$RC" = 0 ] && [ -z "$(posts)" ]'
new_case
pr 22 feature/12-b release
run link https://github.com/o/r/pull/22
ok "nor is one whose base has no open pull request" '[ "$RC" = 0 ] && [ -z "$(posts)" ]'
new_case
pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a; touch "$STUB_DIR/gh-fail-stacks"
run link https://github.com/o/r/pull/22
ok "where stacks are unavailable it fails, saying why" '[ "$RC" != 0 ] && grep -qF 404 <<<"$ERR"'
new_case
pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a; touch "$STUB_DIR/gh-fail-stacks-post"
run link https://github.com/o/r/pull/22
ok "a refused link is an error, not reported as linked" '[ "$RC" != 0 ] && [ -z "$OUT" ] && grep -qF 422 <<<"$ERR"'
new_case
pr 21 feature/11-a main; pr 22 feature/12-b feature/11-a; pr 30 feature/11-a main '{isCrossRepository: true}'
run link https://github.com/o/r/pull/22
ok "a fork's pull request from a branch of the same name is no part of the stack" '[ "$RC" = 0 ] && [ "$(posts)" = "repos/o/r/stacks {\"pull_requests\":[21,22]}" ]'

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
