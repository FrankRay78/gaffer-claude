#!/usr/bin/env bash
#
# add.tests.sh — the test matrix for add.sh: the saved copy it makes of a pull request as it stood
# at a fixed commit. gh is a stub answering from files in the sandbox, so nothing reaches GitHub.
#
#   Usage:  bash evals/add.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADD="$HERE/add.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

PASS=0; FAIL=0
ok() { if eval "$2"; then echo "  ok   $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi; }

FIRST=1111111111111111111111111111111111111111
LAST=2222222222222222222222222222222222222222
MERGE=3333333333333333333333333333333333333333
PARENT=4444444444444444444444444444444444444444
FORK=5555555555555555555555555555555555555555

# The stub gh: each call's answer is a file, and --jq is applied to it as gh applies it. A call it
# has no file for fails, so a case cannot pass on an answer it never gave.
mkdir -p "$SB/bin" "$SB/gh"
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_DIR/log"
filter=. file= q=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    --jq) filter=${args[i+1]} ;;
    query=*) q=${args[i]} ;;
    number=*) number=${args[i]#number=} ;;
  esac
done
case "$1 $2" in
  "pr view") file=pr.json ;;
  api\ *)
    for a in "${args[@]}"; do
      case "$a" in
        graphql) case "$q" in *pullRequest\(*) file=pr-edits.json ;; *) file=issue-edits-$number.json ;; esac ;;
        repos/*/pulls/*/reviews) file=reviews.json ;;
        repos/*/commits/*) file=merge-commit.json ;;
        repos/*/compare/*) file=compare.json ;;
        repos/*/issues/*) file=issue-${a##*/}.json ;;
      esac
    done ;;
esac
# An HTTP error: gh prints the reply's body and fails.
[ -n "$file" ] && [ -f "$GH_DIR/$file.err" ] && { cat "$GH_DIR/$file.err"; exit 1; }
[ -n "$file" ] && [ -f "$GH_DIR/$file" ] || { echo "stub gh: no answer for: $*" >&2; exit 1; }
jq -r "$filter" "$GH_DIR/$file"
STUB
chmod +x "$SB/bin/gh"
export PATH="$SB/bin:$PATH" GH_DIR="$SB/gh" EVAL_DATA="$SB/data"

jq -n --arg h "$LAST" --arg m "$MERGE" '{number: 5, url: "https://github.com/acme/widget/pull/5", title: "Add a thing",
  body: "The body as it is now, Closes #7", author: {login: "someone"}, baseRefName: "main",
  headRefName: "feature/7-thing", headRefOid: $h, state: "MERGED", mergeCommit: {oid: $m}}' > "$SB/gh/pr.json"
jq -n --arg a "$FIRST" --arg b "$LAST" '[
  {body: "LGTM", commit_id: $b, submitted_at: "2026-01-01T00:00:00Z"},
  {body: "<!-- review-pr -->\nLater", commit_id: $b, submitted_at: "2026-01-04T00:00:00Z"},
  {body: "<!-- review-pr -->\nFirst", commit_id: $a, submitted_at: "2026-01-02T00:00:00Z"}]' > "$SB/gh/reviews.json"
jq -n --arg p "$PARENT" '{parents: [{sha: $p}, {sha: "x"}]}' > "$SB/gh/merge-commit.json"
jq -n --arg f "$FORK" '{merge_base_commit: {sha: $f}}' > "$SB/gh/compare.json"
jq -n '{data: {repository: {pullRequest: {userContentEdits: {nodes: [
  {editedAt: "2026-01-03T00:00:00Z", diff: "Rewritten after the fixes, Closes #7"},
  {editedAt: "2026-01-01T12:00:00Z", diff: "First round body.\n\nCloses #7\nRefs acme/widget#8\n\n<!-- pr-cost-footer -->\ncost $9"},
  {editedAt: "2026-01-01T00:00:00Z", diff: "Draft"}]}}}}}' > "$SB/gh/pr-edits.json"
jq -n '{number: 7, title: "The issue", body: "Edited since", html_url: "https://github.com/acme/widget/issues/7", labels: [{name: "ready"}]}' > "$SB/gh/issue-7.json"
jq -n '{data: {repository: {issue: {userContentEdits: {nodes: [
  {editedAt: "2026-01-09T00:00:00Z", diff: "Edited since"},
  {editedAt: "2025-12-01T00:00:00Z", diff: "As it was asked"}]}}}}}' > "$SB/gh/issue-edits-7.json"
jq -n '{number: 8, title: "A pull request", body: "", html_url: "https://github.com/acme/widget/pull/8", labels: [], pull_request: {}}' > "$SB/gh/issue-8.json"

add() { OUT=$(bash "$ADD" "$@" 2>&1); RC=$?; }
C="$SB/data/cases/thing/case.json"

echo "Saving a pull request:"
add https://github.com/acme/widget/pull/5 --id thing
ok "succeeds" '[ $RC = 0 ] && [ -f "$C" ]'
ok "at the commit the first review was posted on" '[ "$(jq -r "[.repo, .pr, .commit] | join(\" \")" "$C")" = "acme/widget 5 $FIRST" ]'
ok "with the commit its branch left the base at" '[ "$(jq -r .base "$C")" = "$FORK" ] && grep -q "compare/$PARENT...$FIRST" "$SB/gh/log"'
ok "with the body as it stood at that review, its cost footer dropped" '[ "$(jq -r .body "$C")" = "$(printf "First round body.\n\nCloses #7\nRefs acme/widget#8")" ]'
ok "and what the stand-in gh answers with" '[ "$(jq -r "[.title, .author, .baseRefName, .headRefName] | join(\" / \")" "$C")" = "Add a thing / someone / main / feature/7-thing" ]'
ok "and the issue it names, as it stood then, a pull request it names left out" '[ "$(jq -r ".issues | map([.repo, .number, .title, .body] | join(\" \")) | join(\";\")" "$C")" = "acme/widget 7 The issue As it was asked" ]'
ok "with no planted bug" '[ "$(jq -c .planted "$C")" = "[]" ]'
ok "no write reaches GitHub" '! grep -qE "(-X|--method)|pr (comment|edit|review)|issue (comment|edit|create)|mutation" "$SB/gh/log"'
BEFORE=$(sha256sum "$C")
add https://github.com/acme/widget/pull/5 --id thing
ok "a test pull request already saved is not overwritten" '[ $RC != 0 ] && [ "$(sha256sum "$C")" = "$BEFORE" ]'

echo "A pull request not yet merged:"
cp "$SB/gh/pr.json" "$SB/merged.json"
jq '.state = "OPEN" | .mergeCommit = null' "$SB/merged.json" > "$SB/gh/pr.json"
add https://github.com/acme/widget/pull/5 --id open
ok "is measured from where its branch left the base branch" '[ "$(jq -r .base "$SB/data/cases/open/case.json")" = "$FORK" ] && grep -qF "compare/main...$FIRST" "$SB/gh/log"'
cp "$SB/merged.json" "$SB/gh/pr.json"

echo "Choosing the commit:"
add https://github.com/acme/widget/pull/5 --id chosen --commit "$LAST" --base "$PARENT" --as-of 2026-01-03T12:00:00Z
ok "a named commit, base and time are used" '[ "$(jq -r "[.commit, .base] | join(\" \")" "$SB/data/cases/chosen/case.json")" = "$LAST $PARENT" ] && jq -r .body "$SB/data/cases/chosen/case.json" | grep -q "Rewritten after"'
echo '[]' > "$SB/gh/reviews.json"
add https://github.com/acme/widget/pull/5 --id unreviewed
ok "with no review posted, the pull request's head, and a warning to check the body" '[ "$(jq -r .commit "$SB/data/cases/unreviewed/case.json")" = "$LAST" ] && grep -qi "check" <<<"$OUT"'
cp "$SB/gh/pr.json" "$SB/merged.json"
jq '.body = ""' "$SB/merged.json" > "$SB/gh/pr.json"
cp "$SB/gh/pr-edits.json" "$SB/edits.json"
jq -n '{data: {repository: {pullRequest: {userContentEdits: {nodes: []}}}}}' > "$SB/gh/pr-edits.json"
add https://github.com/acme/widget/pull/5 --id nobody-now
ok "an empty description is saved as one" '[ $RC = 0 ] && [ "$(jq -r .body "$SB/data/cases/nobody-now/case.json")" = "" ]'
cp "$SB/merged.json" "$SB/gh/pr.json"
jq -n '{data: {repository: {pullRequest: {userContentEdits: {nodes: [{editedAt: "2026-01-01T00:00:00Z", diff: null}]}}}}}' > "$SB/gh/pr-edits.json"
add https://github.com/acme/widget/pull/5 --id deleted --as-of 2026-01-02T00:00:00Z
ok "a description deleted from its edit history stops the save" '[ $RC != 0 ] && [ ! -e "$SB/data/cases/deleted" ]'
cp "$SB/edits.json" "$SB/gh/pr-edits.json"
echo '{"status": "404", "message": "Not Found"}' > "$SB/gh/issue-7.json.err"
add https://github.com/acme/widget/pull/5 --id gone --as-of 2026-01-02T00:00:00Z
ok "an issue there is not is noted and left out" '[ $RC = 0 ] && grep -qF "acme/widget#7" <<<"$OUT" && [ "$(jq -c .issues "$SB/data/cases/gone/case.json")" = "[]" ]'
echo '{"status": "502", "message": "Bad Gateway"}' > "$SB/gh/issue-7.json.err"
add https://github.com/acme/widget/pull/5 --id broken --as-of 2026-01-02T00:00:00Z
ok "an issue that cannot be read for another reason stops the save" '[ $RC != 0 ] && [ ! -e "$SB/data/cases/broken" ]'
rm "$SB/gh/issue-7.json.err"
add https://github.com/acme/widget/pull/5 --id "Bad Name"
ok "a name that is not lower case letters, digits and hyphens is refused" '[ $RC != 0 ] && [ ! -e "$SB/data/cases/Bad Name" ]'
jq -n --arg f "$LAST" '{merge_base_commit: {sha: $f}}' > "$SB/gh/compare.json"
add https://github.com/acme/widget/pull/5 --id nobase
ok "a base that cannot be told from the commit asks for --base" '[ $RC != 0 ] && grep -q -- "--base" <<<"$OUT" && [ ! -e "$SB/data/cases/nobase" ]'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
