#!/usr/bin/env bash
#
# gh-stub.tests.sh — the test matrix for gh-stub.sh, the gh a run sees: it answers from the saved
# copy of one pull request and refuses everything else, every write among it.
#
#   Usage:  bash evals/gh-stub.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STUB="$HERE/gh-stub.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
export EVAL_SAVED="$SB"

PASS=0; FAIL=0
ok() { if eval "$2"; then echo "  ok   $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi; }
gh() { OUT=$(bash "$STUB" "$@" 2>"$SB/err"); RC=$?; ERR=$(cat "$SB/err"); }

jq -n '{repo: "acme/widget",
  pr: {number: 5, url: "https://github.com/acme/widget/pull/5", title: "A title", body: "Closes #7", state: "OPEN",
       author: {login: "someone"}, baseRefName: "main", headRefName: "feature/7-x", headRefOid: "abc123",
       baseRefOid: "def456", additions: 2, deletions: 1,
       files: [{path: "app.sh", additions: 2, deletions: 1}], commits: [{oid: "abc123", messageHeadline: "Change"}]},
  issues: {"acme/widget#7": {number: 7, title: "An issue", body: "Wanted", state: "OPEN", labels: [],
       url: "https://github.com/acme/widget/issues/7", closedByPullRequestsReferences: []}}}' > "$SB/saved.json"
printf 'diff --git a/app.sh b/app.sh\n' > "$SB/diff.patch"

echo "Answering from the saved copy:"
gh pr view 5 --repo acme/widget --json number,title,headRefOid
ok "the fields asked for, and no others" '[ $RC = 0 ] && [ "$(jq -cS . <<<"$OUT")" = "{\"headRefOid\":\"abc123\",\"number\":5,\"title\":\"A title\"}" ]'
gh pr view https://github.com/acme/widget/pull/5 --json headRefOid --jq .headRefOid
ok "by URL, with a filter, a string printed bare" '[ "$OUT" = abc123 ]'
gh pr view feature/7-x -R Acme/Widget --json url -q .url
ok "by branch, the repository's case aside" '[ "$OUT" = "https://github.com/acme/widget/pull/5" ]'
gh pr view 5 --repo=acme/widget
ok "with no fields asked for, the title and body as text" '[ $RC = 0 ] && grep -q "A title" <<<"$OUT" && grep -q "Closes #7" <<<"$OUT"'
gh pr diff 5 --repo acme/widget
ok "the diff" '[ "$OUT" = "diff --git a/app.sh b/app.sh" ]'
gh pr diff 5 --name-only
ok "the changed files' names" '[ "$OUT" = app.sh ]'
gh issue view 7 --repo acme/widget --json number,title,body,state,labels,url,closedByPullRequestsReferences
ok "a saved issue" '[ "$(jq -r .title <<<"$OUT")" = "An issue" ]'
gh repo view acme/widget --json nameWithOwner --jq .nameWithOwner
ok "the repository's name" '[ "$OUT" = acme/widget ]'
gh api repos/acme/widget/pulls/5 --jq .head.sha
ok "the pull request over REST" '[ "$OUT" = abc123 ]'
gh api --paginate repos/acme/widget/pulls/5/files --jq '.[].filename'
ok "its files over REST" '[ "$OUT" = app.sh ]'
gh pr view 5 --json commits --jq '.commits[0].oid'
ok "its commits" '[ "$OUT" = abc123 ]'
gh api repos/acme/widget/pulls/5/commits --jq '.[0].sha'
ok "its commits over REST" '[ "$OUT" = abc123 ]'
gh api repos/acme/widget/issues/7 --jq .title
ok "a saved issue over REST" '[ "$OUT" = "An issue" ]'
for path in pulls/5/reviews pulls/5/comments issues/7/comments issues/5/comments; do
  gh api "repos/acme/widget/$path"
  ok "no review or comment had been made yet: $path" '[ $RC = 0 ] && [ "$OUT" = "[]" ]'
done

echo "Refusing what was not saved:"
gh pr view 6 --repo acme/widget --json title
ok "another pull request" '[ $RC != 0 ] && [ -z "$OUT" ] && grep -q "not saved" <<<"$ERR"'
gh pr view 5 --repo other/repo --json title
ok "another repository" '[ $RC != 0 ] && [ -z "$OUT" ]'
gh issue view 8 --repo acme/widget --json title
ok "another issue" '[ $RC != 0 ] && [ -z "$OUT" ]'
gh pr view 5 --json reviews
ok "a field that was not saved" '[ $RC != 0 ] && [ -z "$OUT" ]'
gh api repos/acme/widget/commits
ok "another path" '[ $RC != 0 ] && [ -z "$OUT" ]'
gh search prs --repo acme/widget
ok "another command" '[ $RC != 0 ] && [ -z "$OUT" ]'

echo "Refusing every write:"
: > "$SB/refused.log"
for call in "pr comment 5 --body x" "pr review 5 --approve" "pr edit 5 --title x" "pr ready 5" "pr merge 5" \
  "pr close 5" "issue create --title x" "issue comment 7 --body x" "issue edit 7 --add-label x" \
  "api -X POST repos/acme/widget/pulls/5/reviews" "api --method=PATCH repos/acme/widget/pulls/5" \
  "api repos/acme/widget/issues/7/comments -f body=x" "api repos/acme/widget/pulls/5/reviews --input r.json" \
  "api repos/acme/widget/issues/7 -XDELETE" "api graphql -f query=x"; do
  # shellcheck disable=SC2086
  gh $call
  ok "$call" '[ $RC != 0 ] && [ -z "$OUT" ]'
done
ok "and each is logged" '[ "$(grep -c "" "$SB/refused.log")" = 15 ]'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
