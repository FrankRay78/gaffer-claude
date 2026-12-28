#!/usr/bin/env bash
#
# chain-next.tests.sh — standalone test matrix for chain-next.sh.
#
# The runner's job is choosing: which issue it builds, from what starting point, and what it
# leaves behind when the chain fails. All of that is provable from outside with a stub `gh` first
# on PATH and a stub chain.sh beside the runner in a throwaway plugin checkout, so no model is
# called, nothing reaches GitHub and nothing is spent. Every case runs the runner the way a
# scheduler runs it — from a clone of a plugin origin, against a settings file naming a dedicated
# clone of a target origin — under a mktemp sandbox, so your checkout is never touched. Exits
# non-zero on any failure. Run it after any edit to the runner.
#
# The stub chain stands in for chain.sh: it records the flags it was handed, refuses to start
# anywhere but a clean main and, standing in for /gaffer:build's stop on an uninspected earlier branch,
# fails at build when a feature/<N>-* branch is already present. A limit-<N> file makes it stop
# the way the real chain stops when the account's usage limit cut a stage off: that closing line,
# and the chain's own usage-limit exit code rather than its ordinary 1. That is what makes "the
# second run starts cleanly" and "an un-parked issue is built from scratch" observable: a runner
# that got the starting point wrong would see the stub refuse.
#
# An installed timer and a real run against GitHub need the build machine, so they are checked by
# hand.
#
#   Usage:  bash chain/chain-next.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER="$HERE/chain-next.sh"

SB="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$SB"' EXIT
# A developer's ambient overrides would otherwise reach the chain the stub stands in for.
unset CHAIN_MODEL CHAIN_STAGE_TIMEOUT XDG_STATE_HOME
# Where the runner keeps its state when the settings name none is under $HOME, so the sandbox has
# a home of its own and nothing lands in the developer's; new_case then gives each case one.
export HOME="$SB/home"; mkdir -p "$HOME"

# The stub gh. One log line per invocation, arguments separated by `|`. Issues live in
# issues.json as [{number, state, labels:[names], author?}] and are filtered by whatever --state
# and --label the runner asks for, so a runner that forgot to ask would see closed or unready ones.
# An issue with no author was raised by the maintainer. Open pull requests live in prs.json;
# blockers in blocked-<n>.json. The GraphQL lookup of who has written on an issue answers with
# that author, always a User; a labelled event by the maintainer for each label the issue carries,
# unless a no-label-event-<n> file exists; then the timeline nodes in comments-<n>.json; and the
# body's edits in edits-<n>.json, with more to page through when an edits-more-<n> file exists. A
# comments-fail-<n> file makes it fail; a comments-<n>.json that is not JSON is passed through as
# the reply. `gh api user` answers with the login in gh-user, or maintainer, and gh-fail-user
# makes it fail. A gh-fail file makes every call fail, as an outage would; gh-fail-<command> fails
# only that command (gh-fail-pr, gh-fail-api). Label and comment writes are applied to the stub's
# own state, so a parked issue stays parked for the next firing. `gh repo view` answers as JSON unless asked
# for `-q .nameWithOwner`. Named a repository, it gives that repository's current name: the
# gh-renamed file, or the name it was given if there is none, and gh-fail-repo-lookup makes it fail.
# Named none, it gives the repository gh resolves the clone to: the gh-repo file, o/r if there is
# none, and gh-fail-repo-choice makes it fail.
mkdir -p "$SB/bin"
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/gh-log"
if [ -f "$STUB_DIR/gh-fail" ] || [ -f "$STUB_DIR/gh-fail-$1" ]; then echo "gh: HTTP 502: Bad Gateway" >&2; exit 1; fi
args=("$@")
opt() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = "$1" ] && { printf '%s' "${args[i+1]}"; return; }; done; }
case "$1 $2" in
  "issue list")
    state=$(opt --state); label=$(opt --label)
    jq -c --arg s "$state" --arg l "$label" '
      map(select(($s == "" or $s == "all" or (.state | ascii_downcase) == $s)
        and ($l == "" or (.labels | index($l)))))
      | map({number, state, labels: (.labels | map({name: .}))})' "$STUB_DIR/issues.json" ;;
  "repo view")
    [ "$(opt -q)" = .nameWithOwner ] || { echo '{"nameWithOwner":"o/r"}'; exit 0; }
    if [ -n "${3:-}" ] && [ "${3#-}" = "$3" ]; then
      [ ! -f "$STUB_DIR/gh-fail-repo-lookup" ] || { echo "gh: Could not resolve to a Repository" >&2; exit 1; }
      if [ -f "$STUB_DIR/gh-renamed" ]; then cat "$STUB_DIR/gh-renamed"; else echo "$3"; fi
    else
      [ ! -f "$STUB_DIR/gh-fail-repo-choice" ] || { echo "gh: no default repository" >&2; exit 1; }
      if [ -f "$STUB_DIR/gh-repo" ]; then cat "$STUB_DIR/gh-repo"; else echo o/r; fi
    fi ;;
  "pr list")
    if [ -f "$STUB_DIR/prs.json" ]; then cat "$STUB_DIR/prs.json"; else echo '[]'; fi ;;
  "issue edit")
    n=$3; add=$(opt --add-label)
    jq --argjson n "$n" --arg l "$add" 'map(if .number == $n then .labels += [$l] else . end)' \
      "$STUB_DIR/issues.json" > "$STUB_DIR/issues.tmp" && mv "$STUB_DIR/issues.tmp" "$STUB_DIR/issues.json" ;;
  "issue comment")
    printf '%s' "$(opt --body)" > "$STUB_DIR/comment-$3.txt" ;;
  *)
    if [ "$1 $2" = "api user" ]; then
      [ ! -f "$STUB_DIR/gh-fail-user" ] || { echo "gh: HTTP 401: Bad credentials" >&2; exit 1; }
      if [ -f "$STUB_DIR/gh-user" ]; then cat "$STUB_DIR/gh-user"; else echo maintainer; fi
      exit 0
    fi
    if [ "$1 $2" = "api graphql" ]; then
      n=$(printf '%s\n' "$@" | sed -n 's/^n=//p')
      if [ -f "$STUB_DIR/comments-fail-$n" ]; then echo "gh: HTTP 502: Bad Gateway" >&2; exit 1; fi
      f="$STUB_DIR/comments-$n.json"
      [ -f "$f" ] || f=/dev/null
      jq . "$f" >/dev/null 2>&1 || { cat "$f"; exit 0; }
      e="$STUB_DIR/edits-$n.json"
      [ -f "$e" ] || e=/dev/null
      more=0; [ ! -f "$STUB_DIR/edits-more-$n" ] || more=1
      nolabel=0; [ ! -f "$STUB_DIR/no-label-event-$n" ] || nolabel=1
      jq -n --argjson n "$n" --slurpfile i "$STUB_DIR/issues.json" --slurpfile c "$f" --slurpfile e "$e" \
          --argjson more "$more" --argjson nolabel "$nolabel" \
        '($i[0][] | select(.number == $n)) as $issue
        | {data: {repository: {issue: {author: {__typename: "User", login: ($issue.author // "maintainer")},
          userContentEdits: {pageInfo: {hasNextPage: ($more == 1)}, nodes: ($e[0] // [])},
          timelineItems: {pageInfo: {hasNextPage: false},
            nodes: ((if $nolabel == 1 then [] else [$issue.labels[] | {actor: {__typename: "User", login: "maintainer"}, label: {name: .}}] end) + ($c[0] // []))}}}}}'
      exit $?
    fi
    if [ "$1" = api ]; then
      for a in "$@"; do
        if [[ "$a" =~ issues/([0-9]+)/dependencies/blocked_by ]]; then
          f="$STUB_DIR/blocked-${BASH_REMATCH[1]}.json"
          if [ -f "$f" ]; then cat "$f"; else echo '[]'; fi
          exit 0
        fi
      done
    fi
    echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
cat > "$SB/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ "$2" = github-work ] && echo "hostname github.com" || echo "hostname $2"
STUB
chmod +x "$SB/bin/gh" "$SB/bin/ssh"
# chain.sh needs claude; the stub chain never calls it, but the runner checks it is there.
printf '#!/bin/sh\nexit 0\n' > "$SB/bin/claude"
chmod +x "$SB/bin/claude"

# The stub chain, committed beside the runner in each case's plugin origin so the runner meets it
# the way it meets the real one: as chain.sh in its own directory. It records the flags and the
# starting point it was handed, then behaves like a chain run: a feature branch, a commit, and
# either a pushed branch with a linked pull request or a FAILED closing line.
cat > "$SB/stub-chain.sh" <<'STUB'
#!/usr/bin/env bash
flags=; while [ $# -gt 1 ]; do flags="$flags$1|"; shift; done
n=$1
echo "$n" >> "$STUB_DIR/chain-log"
k=$(grep -c '' "$STUB_DIR/chain-log")
{ echo "branch=$(git rev-parse --abbrev-ref HEAD)"; echo "head=$(git rev-parse HEAD)"; echo "status=$(git status --porcelain --ignored | paste -sd,)";
  echo "flags=$flags"; } > "$STUB_DIR/start-$k"
if [ -f "$STUB_DIR/chain-sleep" ]; then sleep "$(cat "$STUB_DIR/chain-sleep")"; fi
if [ -n "$(git status --porcelain)" ] || [ "$(git rev-parse --abbrev-ref HEAD)" != main ]; then
  echo "chain: refused — not a clean main"; exit 1
fi
if [ -n "$(git for-each-ref --format='%(refname)' "refs/heads/feature/$n-*")" ]; then
  echo "chain: [1/4] build — starting"
  echo "chain: FAILED at [1/4] build — feature/$n-work already exists"; exit 1
fi
if [ -f "$STUB_DIR/config-$n" ]; then
  echo "chain: refused — in .gaffer/chain.json, stages.verify.effort is 'hgih', not one of low, medium, high, xhigh, max; no stage was started."
  exit 78
fi
if [ -f "$STUB_DIR/limit-$n" ]; then
  echo "chain: [1/4] build — starting"
  echo "chain: FAILED at [1/4] build — the Claude usage limit was reached — You've hit your session limit · resets 3:20pm (Europe/Berlin)"
  exit 75
fi
git checkout -q -b "feature/$n-work"
git commit -q --allow-empty -m "Refs #$n: stub work"
mkdir -p obj && echo build-output > obj/out.txt && echo half-written > "wip-$n.txt"
echo "chain: [1/4] build — ok"
if [ -f "$STUB_DIR/draft-then-fail-$n" ]; then
  # raise-pr opened a draft, and the pre-review stopped on it.
  git push -q -u origin "feature/$n-work"
  prs="$STUB_DIR/prs.json"; [ -f "$prs" ] || echo '[]' > "$prs"
  jq --argjson n "$n" '. += [{number: (100 + $n), url: "https://github.com/o/r/pull/\(100 + $n)", isDraft: true, headRefName: "feature/\($n)-work", closingIssuesReferences: [{number: $n}]}]' \
    "$prs" > "$prs.tmp" && mv "$prs.tmp" "$prs"
  # pr-lookup-fails-<n>: from here on every `gh pr` call fails, so only the runner's park-time
  # lookup sees the outage, not its earlier selection.
  [ -f "$STUB_DIR/pr-lookup-fails-$n" ] && touch "$STUB_DIR/gh-fail-pr"
  echo "chain: FAILED at [4/4] pre-review — suite red after the fix"
  exit "$(cat "$STUB_DIR/draft-then-fail-$n" 2>/dev/null | grep . || echo 1)"
fi
if [ -f "$STUB_DIR/push-then-fail-$n" ]; then
  git push -q -u origin "feature/$n-work"
  echo "chain: FAILED at [3/4] raise-pr — gh pr create failed"; exit 1
fi
if [ -f "$STUB_DIR/fail-$n" ]; then
  echo "chain: FAILED at [2/$(cat "$STUB_DIR/chain-total" 2>/dev/null || echo 4)] verify — suite red"
  echo "chain: no later stage ran; reopen that stage with \`claude --resume sess-2\`."
  exit 1
fi
git push -q -u origin "feature/$n-work"
prs="$STUB_DIR/prs.json"; [ -f "$prs" ] || echo '[]' > "$prs"
jq --argjson n "$n" '. += [{number: (100 + $n), headRefName: "feature/\($n)-work", closingIssuesReferences: [{number: $n}]}]' \
  "$prs" > "$prs.tmp" && mv "$prs.tmp" "$prs"
echo "chain: done — https://github.com/o/r/pull/$((100 + n))"
STUB

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

# commit_all <repo> <message> — commit every change as the test identity.
commit_all() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m "$2"; }

# A fresh case: a bare origin standing in for the plugin's repository, whose main carries the
# runner under test and the stub chain under chain/, with the runner's clone of it; a bare origin
# standing in for the target repository, the runner's dedicated clone of it, marked as such, and
# an interactive clone that must never change; a settings file naming that clone; and empty stub
# and state directories.
new_case() {
  cases=$((cases+1))
  local d="$SB/case$cases"
  export STUB_DIR="$d/stub"
  ORIGIN="$d/origin.git"; SEED="$d/seed"; CLONE="$d/runner"; OTHER="$d/interactive"; STATE="$d/state"
  HOME="$d/home"; mkdir -p "$HOME"
  GAFFER_ORIGIN="$d/gaffer-origin.git"; GAFFER_SEED="$d/gaffer-seed"; GAFFER="$d/gaffer"; SETTINGS="$d/chain.json"
  mkdir -p "$STUB_DIR" "$SEED" "$GAFFER_SEED/plugin/.claude-plugin" "$GAFFER_SEED/plugin/scripts" "$GAFFER_SEED/chain"
  git init -q --bare -b main "$GAFFER_ORIGIN"
  git init -q -b main "$GAFFER_SEED"
  git -C "$GAFFER_SEED" remote add origin "$GAFFER_ORIGIN"
  echo '{"name": "gaffer"}' > "$GAFFER_SEED/plugin/.claude-plugin/plugin.json"
  cp "$HERE/chain.json" "$GAFFER_SEED/chain/chain.json"
  cp "$RUNNER" "$GAFFER_SEED/chain/chain-next.sh"
  cp "$SB/stub-chain.sh" "$GAFFER_SEED/chain/chain.sh"
  cp "$HERE/../plugin/scripts/stack.sh" "$GAFFER_SEED/plugin/scripts/stack.sh"
  cp "$HERE/../plugin/scripts/origin.sh" "$GAFFER_SEED/plugin/scripts/origin.sh"
  commit_all "$GAFFER_SEED" "plugin v1"
  git -C "$GAFFER_SEED" push -q origin main
  git clone -q "$GAFFER_ORIGIN" "$GAFFER"
  echo '[]' > "$STUB_DIR/issues.json"
  git init -q --bare -b main "$ORIGIN"
  git init -q -b main "$SEED"
  git -C "$SEED" remote add origin "$ORIGIN"
  printf 'obj/\n' > "$SEED/.gitignore"
  echo readme > "$SEED/README.md"
  commit_all "$SEED" init
  git -C "$SEED" push -q origin main
  git clone -q "$ORIGIN" "$CLONE"
  git -C "$CLONE" config user.name chain-next-tests
  git -C "$CLONE" config user.email chain-next-tests@example.invalid
  git -C "$CLONE" config commit.gpgsign false
  git -C "$CLONE" config chain-next.dedicated true
  git clone -q "$ORIGIN" "$OTHER"
  settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\", \"Bot:claude\"], \"state_dir\": \"$STATE\"}"
}
# no_state — nothing written where the runner would have written: the case's state_dir, and the
# default under HOME that it falls back to when the settings name none.
no_state() { [ ! -e "$STATE" ] && [ ! -e "$HOME/.local/state" ]; }
# settings <json> — the case's settings file, as the scheduler would hand it to the runner.
settings() { printf '%s' "$1" > "$SETTINGS"; }

# issues <json> — the repository's issues, as [{number, state, labels}].
issues() { printf '%s' "$1" > "$STUB_DIR/issues.json"; }
unpark() { jq --argjson n "$1" 'map(if .number == $n then .labels -= ["parked"] else . end)' "$STUB_DIR/issues.json" > "$STUB_DIR/i.tmp" && mv "$STUB_DIR/i.tmp" "$STUB_DIR/issues.json"; }

# fire [args…] — one firing of the runner, run as a scheduler runs it: the plugin clone's copy,
# from outside every clone, handed the settings file. Sets OUTPUT (stdout and stderr) and RC,
# which every assertion reads. fire_with <settings> fires against another settings file.
fire() { fire_with "$SETTINGS" "$@"; }
fire_with() {
  local f=$1; shift
  OUTPUT="$(cd "$SB" && PATH="$SB/bin:$PATH" bash "$GAFFER/chain/chain-next.sh" "$@" "$f" </dev/null 2>&1)"; RC=$?
}
# advance_gaffer <message> — a new commit on the plugin origin's main, as a merge there would make,
# fetched into the runner's clone but not merged — the state a scheduler's failed update leaves.
advance_gaffer() { echo "$1" > "$GAFFER_SEED/CHANGE.md"; commit_all "$GAFFER_SEED" "$1"; git -C "$GAFFER_SEED" push -q origin main; git -C "$GAFFER" fetch -q origin; }

chain_calls() { if [ -f "$STUB_DIR/chain-log" ]; then paste -sd, "$STUB_DIR/chain-log"; fi; }
gh_writes() { { grep -E '^issue\|(edit|comment)\|' "$STUB_DIR/gh-log" 2>/dev/null || true; } | grep -c ''; }
start_of() { grep "^$2=" "$STUB_DIR/start-$1" | cut -d= -f2-; }
# Everything about a checkout a firing could change: commit, branch, tree (ignored files too),
# and every local branch.
checkout_state() { git -C "$1" rev-parse HEAD; git -C "$1" rev-parse --abbrev-ref HEAD; git -C "$1" status --porcelain --ignored; git -C "$1" for-each-ref --format='%(refname) %(objectname)' refs/heads; }
# What the comment has a maintainer do before running /gaffer:pre-review.
before_pre_review() { local c; c=$(cat "$1"); printf '%s' "${c%%/gaffer:pre-review*}"; }
labels_of() { jq -r --argjson n "$1" '.[] | select(.number == $n) | .labels | join(",")' "$STUB_DIR/issues.json"; }
origin_main() { git -C "$ORIGIN" rev-parse main; }

echo "Asked what it would pick:"
new_case
issues '[{"number":2,"state":"CLOSED","labels":["ready"]},{"number":3,"state":"OPEN","labels":[]},{"number":7,"state":"OPEN","labels":["ready"]},{"number":5,"state":"OPEN","labels":["ready"]}]'
git -C "$CLONE" checkout -q -b feature/1-left-behind
echo stray > "$CLONE/stray.txt"
before="$(checkout_state "$CLONE")"
fire --dry-run
ok "exits 0" '[ "$RC" = 0 ]'
ok "names the lowest-numbered eligible issue" 'grep -qF "#5" <<<"$OUTPUT" && ! grep -qF "#7" <<<"$OUTPUT"'
ok "no chain started" '[ -z "$(chain_calls)" ]'
ok "no label or comment written" '[ "$(gh_writes)" = 0 ]'
ok "the dedicated clone is not reset, even from a feature branch with a dirty tree" '[ "$(checkout_state "$CLONE")" = "$before" ]'
ok "no state written: no lock, no log" 'no_state'
new_case
issues '[{"number":3,"state":"OPEN","labels":[]}]'
fire --dry-run
ok "with nothing eligible, says so and exits 0" '[ "$RC" = 0 ] && grep -qi "nothing" <<<"$OUTPUT" && [ -z "$(chain_calls)" ]'

echo "Blocked and already-raised issues are skipped:"
new_case
issues '[{"number":1,"state":"CLOSED","labels":["ready"]},{"number":2,"state":"OPEN","labels":["bug"]},{"number":3,"state":"OPEN","labels":["ready","parked"]},{"number":4,"state":"OPEN","labels":["ready"]},{"number":5,"state":"OPEN","labels":["ready"]},{"number":6,"state":"OPEN","labels":["ready"]},{"number":8,"state":"OPEN","labels":["ready"]},{"number":9,"state":"OPEN","labels":["ready"]}]'
echo '[{"number":40,"state":"open"}]' > "$STUB_DIR/blocked-4.json"
echo '[{"number":50,"headRefName":"some-other-name","closingIssuesReferences":[{"number":5}]},{"number":60,"headRefName":"feature/6-thing","closingIssuesReferences":[]}]' > "$STUB_DIR/prs.json"
echo '[{"number":41,"state":"closed"}]' > "$STUB_DIR/blocked-8.json"
fire --dry-run
ok "closed, not-ready, parked, blocked and already-raised issues are passed over" '[ "$RC" = 0 ] && grep -qF "#8" <<<"$OUTPUT"'
fire
ok "and a real firing builds the first one that is none of those" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 8 ]'
new_case
issues '[{"number":4,"state":"OPEN","labels":["ready"]}]'
echo '[{"number":40,"state":"open"}]' > "$STUB_DIR/blocked-4.json"
fire
ok "an issue whose only blocker is open is not built" '[ "$RC" = 0 ] && [ -z "$(chain_calls)" ]'
echo '[{"number":40,"state":"closed"}]' > "$STUB_DIR/blocked-4.json"
fire
ok "and is picked up once its blocker closes, with nothing restarted" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 4 ]'

# SCENARIO: a pull request closing another repository's issue does not block this repository's issue
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
echo '[{"number":50,"headRefName":"some-other-name","closingIssuesReferences":[{"number":12,"url":"https://github.com/other/repo/issues/12"}]}]' > "$STUB_DIR/prs.json"
fire --dry-run
ok "an open pull request closing another repository's issue of the same number does not hide this one" '[ "$RC" = 0 ] && grep -qF "would build #12" <<<"$OUTPUT"'
echo '[{"number":50,"headRefName":"some-other-name","closingIssuesReferences":[{"number":12,"url":"https://github.com/o/r/issues/12"}]}]' > "$STUB_DIR/prs.json"
fire --dry-run
ok "… while one closing this repository's still does" '[ "$RC" = 0 ] && ! grep -qF "would build #12" <<<"$OUTPUT"'

echo "An issue raised by someone else is not built:"
new_case
issues '[{"number":3,"state":"OPEN","labels":["ready"],"author":"someone-else"},{"number":5,"state":"OPEN","labels":["ready"]}]'
fire --dry-run
ok "the issue someone else raised is passed over, and named as skipped" '[ "$RC" = 0 ] && grep -qF "would build #5" <<<"$OUTPUT" && grep -qF "skipped #3" <<<"$OUTPUT"'
fire
ok "and a real firing builds only the maintainer's, parking nothing" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ] && [ "$(gh_writes)" = 0 ]'

echo "An issue someone else has commented on is not built:"
new_case
issues '[{"number":4,"state":"OPEN","labels":["ready"]},{"number":5,"state":"OPEN","labels":["ready"]},{"number":6,"state":"OPEN","labels":["ready"]},{"number":7,"state":"OPEN","labels":["ready"]}]'
echo '[{"author":{"__typename":"User","login":"someone-else"}}]' > "$STUB_DIR/comments-4.json"
echo '[{"author":{"__typename":"User","login":"claude"}}]' > "$STUB_DIR/comments-5.json"
echo '[{"deletedCommentAuthor":{"__typename":"User","login":"someone-else"}}]' > "$STUB_DIR/comments-6.json"
echo '[{"author":{"__typename":"Bot","login":"claude"}},{"author":{"__typename":"User","login":"maintainer"}},{"deletedCommentAuthor":{"__typename":"Bot","login":"claude"}}]' > "$STUB_DIR/comments-7.json"
fire --dry-run
ok "issues with someone else's comment, live or deleted, are passed over for one only the maintainer and the bot wrote on" '[ "$RC" = 0 ] && grep -qF "would build #7" <<<"$OUTPUT" && grep -qF "skipped #4" <<<"$OUTPUT" && grep -qF "skipped #6" <<<"$OUTPUT"'
ok "a person whose login matches the bot's is someone else too" 'grep -qF "skipped #5" <<<"$OUTPUT"'
fire
ok "and a real firing builds that one, parking nothing" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 7 ] && [ "$(gh_writes)" = 0 ]'

echo "An issue whose ready label, body or title someone else touched is not built:"
new_case
issues '[{"number":3,"state":"OPEN","labels":["ready"]},{"number":4,"state":"OPEN","labels":["ready"]},{"number":5,"state":"OPEN","labels":["ready"]},{"number":6,"state":"OPEN","labels":["ready"]},{"number":7,"state":"OPEN","labels":["ready"]},{"number":8,"state":"OPEN","labels":["ready"]}]'
echo '[{"actor":{"__typename":"User","login":"someone-else"},"label":{"name":"ready"}}]' > "$STUB_DIR/comments-3.json"
echo '[{"author":null}]' > "$STUB_DIR/comments-4.json"
echo '[{"editor":{"__typename":"User","login":"maintainer"}},{"editor":{"__typename":"User","login":"someone-else"}}]' > "$STUB_DIR/edits-5.json"
echo '[{"actor":{"__typename":"User","login":"someone-else"}}]' > "$STUB_DIR/comments-6.json"
echo '[{"actor":{"__typename":"User","login":"someone-else"},"label":{"name":"READY"}}]' > "$STUB_DIR/comments-7.json"
echo '[{"actor":{"__typename":"User","login":"someone-else"},"label":{"name":"ready"}},{"actor":{"__typename":"User","login":"maintainer"},"label":{"name":"ready"}},{"actor":{"__typename":"User","login":"maintainer"}}]' > "$STUB_DIR/comments-8.json"
echo '[{"editor":{"__typename":"User","login":"maintainer"}}]' > "$STUB_DIR/edits-8.json"
fire --dry-run
ok "an issue someone else last labelled ready is passed over" '[ "$RC" = 0 ] && grep -qF "skipped #3" <<<"$OUTPUT"'
ok "and so is one commented on by an account that no longer exists" 'grep -qF "skipped #4" <<<"$OUTPUT"'
ok "and so is one whose body someone else edited" 'grep -qF "skipped #5" <<<"$OUTPUT"'
ok "and one whose title someone else changed" 'grep -qF "skipped #6" <<<"$OUTPUT"'
ok "the ready label is matched whatever its case" 'grep -qF "skipped #7" <<<"$OUTPUT"'
ok "one the maintainer labelled ready again after someone else, edited and retitled, is built" 'grep -qF "would build #8" <<<"$OUTPUT"'
ok "the runner's own account is looked up once per firing, however many issues are checked" '[ "$(grep -c "^api|user|" "$STUB_DIR/gh-log")" = 1 ]'
new_case
issues '[{"number":9,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/edits-more-9"
fire --dry-run
ok "an issue whose edit history is too long to read in full is passed over, and says why" '[ "$RC" = 0 ] && grep -qF "skipped #9 — its edit history is too long to check." <<<"$OUTPUT" && grep -qF "nothing eligible" <<<"$OUTPUT"'
new_case
issues '[{"number":9,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/no-label-event-9"
fire --dry-run
ok "and so is one with no record of who labelled it ready, and says why" '[ "$RC" = 0 ] && grep -qF "skipped #9 — nothing records who labelled it ready." <<<"$OUTPUT" && grep -qF "nothing eligible" <<<"$OUTPUT"'

echo "The runner's own comments do not disqualify an issue:"
new_case
settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\"}"
echo runner-account > "$STUB_DIR/gh-user"
issues '[{"number":3,"state":"OPEN","labels":["ready"],"author":"runner-account"},{"number":4,"state":"OPEN","labels":["ready"]},{"number":5,"state":"OPEN","labels":["ready"]}]'
echo '[{"author":{"__typename":"Bot","login":"runner-account"}}]' > "$STUB_DIR/comments-4.json"
echo '[{"author":{"__typename":"User","login":"runner-account"}},{"deletedCommentAuthor":{"__typename":"User","login":"runner-account"}},{"actor":{"__typename":"User","login":"runner-account"},"label":{"name":"parked"}},{"actor":{"__typename":"User","login":"someone-else"},"label":{"name":"bug"}}]' > "$STUB_DIR/comments-5.json"
fire --dry-run
ok "an issue only the runner's account commented on and labelled parked, and someone else labelled otherwise, is built" '[ "$RC" = 0 ] && grep -qF "would build #5" <<<"$OUTPUT"'
ok "but one the runner's account raised is passed over" 'grep -qF "skipped #3" <<<"$OUTPUT"'
ok "and so is one a bot with the runner's login commented on" 'grep -qF "skipped #4" <<<"$OUTPUT"'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/gh-fail-user"
fire
ok "a failed lookup of the runner's own account selects nothing, parks nothing, and says so" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ] && grep -qF "could not read which account gh is signed in as" <<<"$OUTPUT"'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
: > "$STUB_DIR/gh-user"
fire
ok "and so does an empty one" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ] && grep -qF "could not read which account gh is signed in as" <<<"$OUTPUT"'

echo "A failed comment lookup selects nothing:"
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/comments-fail-12"
fire
ok "a failed lookup of who wrote on the issue selects nothing" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ]'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
printf 'not json' > "$STUB_DIR/comments-12.json"
fire
ok "and so does an unreadable one" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ]'

echo "A ready issue becomes a pull request:"
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
# What an earlier run could leave behind: a feature branch checked out, a dirty tree, build output.
git -C "$CLONE" checkout -q -b feature/1-left-behind
echo stray > "$CLONE/stray.txt"
mkdir -p "$CLONE/obj" && echo stale > "$CLONE/obj/stale.txt"
# main has moved on since the clone was made.
echo newer > "$SEED/newer.txt"; commit_all "$SEED" newer; git -C "$SEED" push -q origin main
other_before="$(checkout_state "$OTHER")"
fire
ok "exits 0" '[ "$RC" = 0 ]'
ok "the chain ran once, against the issue" '[ "$(chain_calls)" = 12 ]'
ok "it started on main" '[ "$(start_of 1 branch)" = main ]'
ok "at the latest main" '[ "$(start_of 1 head)" = "$(origin_main)" ]'
ok "with nothing left of the earlier run: no change, no stray file, no build output" '[ -z "$(start_of 1 status)" ]'
ok "the issue ends with an open pull request linked to it" '[ "$(jq "[.[] | select(.closingIssuesReferences[].number == 12)] | length" "$STUB_DIR/prs.json")" = 1 ]'
ok "the closing line names the pull request" 'grep -qF "https://github.com/o/r/pull/112" <<<"$OUTPUT"'
ok "the issue is not parked" '[ "$(labels_of 12)" = ready ] && [ "$(gh_writes)" = 0 ]'
ok "the chain's output is kept in a per-issue log outside the clone" 'ls "$STATE"/logs/12-*.log >/dev/null 2>&1 && grep -qF "chain: done" "$STATE"/logs/12-*.log'
ok "no other checkout changed" '[ "$(checkout_state "$OTHER")" = "$other_before" ]'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
# A branch merged and deleted on GitHub, and a kept earlier attempt with no upstream at all.
git -C "$CLONE" checkout -q -b feature/3-merged
git -C "$CLONE" commit -q --allow-empty -m merged
git -C "$CLONE" push -q -u origin feature/3-merged
git -C "$CLONE" branch -q attempt/4-20260101T000000Z
git -C "$CLONE" checkout -q main
git -C "$ORIGIN" branch -D feature/3-merged >/dev/null
fire
ok "local branches whose upstream is gone are deleted" '[ "$RC" = 0 ] && ! git -C "$CLONE" rev-parse -q --verify refs/heads/feature/3-merged >/dev/null'
ok "kept attempt branches are not" 'git -C "$CLONE" rev-parse -q --verify refs/heads/attempt/4-20260101T000000Z >/dev/null'

echo "A failing issue is parked and not retried:"
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/fail-8"
fire
ok "exits non-zero" '[ "$RC" != 0 ]'
ok "the issue is marked parked" '[ "$(labels_of 8)" = "ready,parked" ]'
ok "the comment names the failed stage and its reason" 'grep -qF "stopped at **[2/4] verify** — suite red" "$STUB_DIR/comment-8.txt"'
ok "the comment names no usage limit, and closes the way it always has" '! grep -qi "usage limit" "$STUB_DIR/comment-8.txt" && grep -qF "Remove the \`parked\` label to have the runner build this issue again from scratch." "$STUB_DIR/comment-8.txt"'
log=$(ls "$STATE"/logs/8-*.log 2>/dev/null | head -n 1)
ok "the comment names the log, which holds the chain's full output" '[ -n "$log" ] && grep -qF "$log" "$STUB_DIR/comment-8.txt" && grep -qF "claude --resume sess-2" "$log"'
kept=$(git -C "$CLONE" for-each-ref --format='%(refname:short)' 'refs/heads/attempt/8-*')
ok "the attempt's work is kept on an attempt branch, which the comment names" '[ -n "$kept" ] && grep -qF "$kept" "$STUB_DIR/comment-8.txt" && [ "$(git -C "$CLONE" log -1 --format=%s "$kept")" = "Refs #8: stub work" ]'
ok "no feature branch for the issue is left behind" '[ -z "$(git -C "$CLONE" for-each-ref "refs/heads/feature/8-*")" ]'
ok "nothing is pushed" '[ -z "$(git -C "$ORIGIN" for-each-ref refs/heads/attempt refs/heads/feature)" ]'
fire
ok "a later firing does not select it" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 8 ]'
unpark 8; rm "$STUB_DIR/fail-8"
fire
ok "once un-parked it is picked up, with nothing restarted" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 8,8 ]'
ok "and built from scratch on a clean main" '[ "$(start_of 2 branch)" = main ] && [ -z "$(start_of 2 status)" ] && grep -qF "pull/108" <<<"$OUTPUT"'
ok "the earlier attempt's work is still there" 'git -C "$CLONE" rev-parse -q --verify "refs/heads/$kept" >/dev/null'
ok "the retry has a log of its own; the first is kept" '[ "$(ls "$STATE"/logs/8-*.log | grep -c "")" = 2 ] && [ -f "$log" ]'
# The stage total is matched as any number, so the runner needs no change when the chain gains or
# loses a stage.
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/fail-8"; echo 5 > "$STUB_DIR/chain-total"
fire
ok "a chain with a different number of stages is still parked at its stage" '[ "$RC" != 0 ] && grep -qF "stopped at **[2/5] verify** — suite red" "$STUB_DIR/comment-8.txt"'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/push-then-fail-8"
fire
ok "a branch pushed without a pull request is named in the comment and left on GitHub" '[ "$RC" != 0 ] && grep -qF "feature/8-work" "$STUB_DIR/comment-8.txt" && git -C "$ORIGIN" rev-parse -q --verify refs/heads/feature/8-work >/dev/null'
kept=$(git -C "$CLONE" for-each-ref --format='%(refname:short)' 'refs/heads/attempt/8-*')
# As the comment advises, someone removes the pushed branch by hand; then another issue is built.
git -C "$ORIGIN" branch -D feature/8-work >/dev/null
issues '[{"number":8,"state":"OPEN","labels":["ready","parked"]},{"number":9,"state":"OPEN","labels":["ready"]}]'
fire
ok "the kept attempt survives its pushed branch being removed from GitHub" '[ "$RC" = 0 ] && [ -n "$kept" ] && git -C "$CLONE" rev-parse -q --verify "refs/heads/$kept" >/dev/null'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
# A leftover branch that cannot be set aside: a branch named `attempt` blocks every attempt/* name.
git -C "$CLONE" branch -q feature/8-work
git -C "$CLONE" branch -q attempt
fire
ok "a leftover branch that cannot be set aside stops the firing before any chain, parking nothing" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ] && [ "$(labels_of 8)" = ready ]'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
# A run killed mid-way (a reboot, a stopped service) leaves its branch but parks nothing.
git -C "$CLONE" checkout -q -b feature/8-work
git -C "$CLONE" commit -q --allow-empty -m "killed mid-run"
fire
ok "an earlier run's leftover branch does not stop the next run" '[ "$RC" = 0 ] && grep -qF "pull/108" <<<"$OUTPUT" && [ -n "$(git -C "$CLONE" for-each-ref "refs/heads/attempt/8-*")" ]'

echo "A failed pre-review leaves its draft open, and the comment says how to go on:"
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/draft-then-fail-8"
fire
ok "the issue is parked at the pre-review, with its reason" '[ "$RC" != 0 ] && [ "$(labels_of 8)" = "ready,parked" ] && grep -qF "stopped at **[4/4] pre-review** — suite red after the fix" "$STUB_DIR/comment-8.txt"'
ok "the comment names the open draft" 'grep -qF "https://github.com/o/r/pull/108 is open from \`feature/8-work\`" "$STUB_DIR/comment-8.txt"'
ok "and does not call its branch one with no open pull request" '! grep -qF "has no open pull request" "$STUB_DIR/comment-8.txt"'
ok "and says un-parking alone will not rebuild it: finish the draft by hand, or close it and remove the label" 'grep -qF "removing the \`parked\` label alone will not rebuild it" "$STUB_DIR/comment-8.txt" && grep -qF "/gaffer:pre-review" "$STUB_DIR/comment-8.txt" && grep -qF "or close it, delete its branch, and remove the label" "$STUB_DIR/comment-8.txt" && ! grep -qF "Remove the \`parked\` label to have the runner build this issue again" "$STUB_DIR/comment-8.txt"'
# SCENARIO: finishing a parked draft by hand
ok "and its steps to finish the draft commit and push the fix to its branch before running pre-review, which needs a clean tree at the pull request's head" 'grep -qF "commit and push any fix you make to its branch" <<<"$(before_pre_review "$STUB_DIR/comment-8.txt")"'
ok "the draft and its branch are left on GitHub" '[ "$(jq length "$STUB_DIR/prs.json")" = 1 ] && git -C "$ORIGIN" rev-parse -q --verify refs/heads/feature/8-work >/dev/null'
unpark 8
fire
ok "un-parked with the draft still open, it is not built again" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 8 ]'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/draft-then-fail-8" "$STUB_DIR/pr-lookup-fails-8"
fire
ok "when the pull request lookup fails at park time, the issue is still parked" '[ "$(labels_of 8)" = "ready,parked" ]'
ok "and the comment does not call the pushed branch one with no pull request" '! grep -qF "has no open pull request" "$STUB_DIR/comment-8.txt"'
ok "but says the lookup could not be checked, and to check before un-parking" 'grep -qF "\`feature/8-work\` was pushed, but whether a pull request is open for it could not be checked. Check before un-parking" "$STUB_DIR/comment-8.txt"'
ok "and closes by saying to remove the label only once that is checked" 'grep -qF "Remove the \`parked\` label once you have checked" "$STUB_DIR/comment-8.txt" && ! grep -qF "Remove the \`parked\` label to have the runner build this issue again" "$STUB_DIR/comment-8.txt"'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
echo 75 > "$STUB_DIR/draft-then-fail-8"; touch "$STUB_DIR/pr-lookup-fails-8"
fire
ok "a usage-limit stop with the lookup failing says so, and still says to check before un-parking" 'grep -qF "usage limit was reached" "$STUB_DIR/comment-8.txt" && grep -qF "Remove the \`parked\` label once you have checked" "$STUB_DIR/comment-8.txt" && ! grep -qF "Nothing on this issue needs looking at" "$STUB_DIR/comment-8.txt"'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
echo 75 > "$STUB_DIR/draft-then-fail-8"
fire
ok "a usage-limit stop at the pre-review says so, and still names the draft's way on" 'grep -qF "usage limit was reached" "$STUB_DIR/comment-8.txt" && grep -qF "alone will not rebuild it" "$STUB_DIR/comment-8.txt" && ! grep -qF "Nothing on this issue needs looking at" "$STUB_DIR/comment-8.txt"'
ok "a usage-limit stop at the pre-review gives the same steps to finish the draft, committing and pushing any fix first" 'grep -qF "/gaffer:pre-review" "$STUB_DIR/comment-8.txt" && grep -qF "commit and push any fix you make to its branch" <<<"$(before_pre_review "$STUB_DIR/comment-8.txt")"'
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\", \"stages\": {\"pre-review\": {\"effort\": \"max\"}}}"
fire
ok "the runner accepts a pre-review row in stages and passes the settings on" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 8 ] && grep -qF -- "--settings|$SETTINGS|" "$STUB_DIR/start-1"'
# pre_review was the chain's opt-in to the pre-review, which every run now includes; a file that
# still names it is refused by name, whatever its value, rather than as a key never known.
for gone in true false; do
  new_case
  issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
  settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\", \"pre_review\": $gone}"
  fire
  ok "a settings file naming pre_review: $gone is refused, saying the key no longer exists, with nothing queried, reset or run" '[ "$RC" = 1 ] && grep -qF "pre_review, a setting that no longer exists" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null && no_state'
done
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\", \"tracker\": \"jira\"}"
fire --dry-run
ok "tracker is no setting: the runner refuses it as a key it does not know" '[ "$RC" != 0 ] && grep -qF "does not know: tracker" <<<"$OUTPUT"'
for stats in \
  'null' \
  '{"repo": "o/r", "lines": null}' \
  '{"repo": "o/r", "lines": {"tests": null, "docs": ["**/*.md"]}}' \
  '{"repo": "Own3r/Repo-stats"}' \
  '{"repo": "my-org/my.stats_repo", "lines": {"tests": ["**/*.Tests/**", "**/*.tests.sh"], "docs": ["**/*.md"]}}' \
  '{"repo": "o/r", "lines": {"docs": ["docs/**"]}}' \
  '{"repo": "o/r", "lines": {}}'
do
  new_case
  issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
  settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\", \"stats\": $stats}"
  fire
  ok "a stats entry is accepted, and the issue is built as without one: $stats" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 8 ]'
done

echo "A chain that stops on its own configuration does not park the issue:"
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/config-8"
fire
ok "exits non-zero" '[ "$RC" != 0 ]'
ok "the issue is not parked, so it is not blamed for the configuration" '[ "$(labels_of 8)" = "ready" ] && [ ! -f "$STUB_DIR/comment-8.txt" ]'
ok "the runner's log says the chain stopped on its configuration" 'grep -qF "configuration" <<<"$OUTPUT"'
rm "$STUB_DIR/config-8"

echo "Usage limit is named in the parked comment:"
new_case
issues '[{"number":8,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/limit-8"
fire
ok "exits non-zero" '[ "$RC" != 0 ]'
ok "the issue is parked, as any other stop parks it" '[ "$(labels_of 8)" = "ready,parked" ]'
ok "the comment says the usage limit was reached" 'grep -qF "the Claude usage limit was reached" "$STUB_DIR/comment-8.txt"'
ok "the comment carries the reply's own reset wording" 'grep -qF "resets 3:20pm (Europe/Berlin)" "$STUB_DIR/comment-8.txt"'
ok "the comment says the issue itself needs nothing" 'grep -qF "not because anything is wrong with the issue" "$STUB_DIR/comment-8.txt"'
ok "the comment says to remove the label once the limit has reset" 'grep -qF "Remove the \`parked\` label once the limit has reset" "$STUB_DIR/comment-8.txt"'
ok "the runner's own log names the usage limit in the same way" 'grep -qF "the Claude usage limit was reached" <<<"$OUTPUT"'
limit_log=$(ls "$STATE"/logs/8-*.log 2>/dev/null | head -n 1)
ok "so does the chain log the comment points at" '[ -n "$limit_log" ] && grep -qF "the Claude usage limit was reached" "$limit_log"'
unpark 8; rm "$STUB_DIR/limit-8"
fire
ok "removing the label is all it takes: the next firing builds the issue" '[ "$RC" = 0 ] && grep -qF "pull/108" <<<"$OUTPUT"'

echo "Overlapping triggers do not start a second run:"
new_case
issues '[{"number":20,"state":"OPEN","labels":["ready"]},{"number":21,"state":"OPEN","labels":["ready"]}]'
echo 3 > "$STUB_DIR/chain-sleep"
( cd "$SB" && PATH="$SB/bin:$PATH" bash "$GAFFER/chain/chain-next.sh" "$SETTINGS" </dev/null > "$SB/first.out" 2>&1; echo $? > "$SB/first.rc" ) &
first=$!
for _ in $(seq 1 50); do [ -f "$STUB_DIR/chain-log" ] && break; sleep 0.1; done
during="$(checkout_state "$CLONE")"
fire
ok "the second firing exits 0" '[ "$RC" = 0 ]'
ok "and starts no chain" '[ "$(chain_calls)" = 20 ]'
ok "and leaves the in-progress run's checkout alone" '[ "$(checkout_state "$CLONE")" = "$during" ]'
wait "$first"
ok "the in-progress run finishes unaffected" '[ "$(cat "$SB/first.rc")" = 0 ] && grep -qF "pull/120" "$SB/first.out"'

echo "Back to back without human help:"
new_case
issues '[{"number":11,"state":"OPEN","labels":["ready"]},{"number":10,"state":"OPEN","labels":["ready"]}]'
fire
ok "the first firing builds the lower-numbered issue" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 10 ]'
ok "and leaves its feature branch checked out" '[ "$(git -C "$CLONE" rev-parse --abbrev-ref HEAD)" = feature/10-work ]'
fire
ok "the second firing builds the other" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 10,11 ]'
ok "starting cleanly on main" '[ "$(start_of 2 branch)" = main ] && [ -z "$(start_of 2 status)" ] && [ "$(start_of 2 head)" = "$(origin_main)" ]'
ok "both issues end with a pull request" '[ "$(jq length "$STUB_DIR/prs.json")" = 2 ]'
fire
ok "a third firing finds nothing left and exits 0" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 10,11 ]'

echo "Nothing to do is not an error:"
new_case
issues '[{"number":3,"state":"OPEN","labels":["ready","parked"]}]'
git -C "$CLONE" checkout -q -b feature/1-left-behind
echo stray > "$CLONE/stray.txt"
before="$(checkout_state "$CLONE")"
fire
ok "exits 0, no chain" '[ "$RC" = 0 ] && [ -z "$(chain_calls)" ]'
ok "changes nothing: no reset, no label, no comment" '[ "$(checkout_state "$CLONE")" = "$before" ] && [ "$(gh_writes)" = 0 ]'

echo "A failed GitHub query selects nothing:"
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/gh-fail"
before="$(checkout_state "$CLONE")"
fire
ok "exits non-zero and says why" '[ "$RC" != 0 ] && grep -qF "502" <<<"$OUTPUT"'
ok "no chain, no reset" '[ -z "$(chain_calls)" ] && [ "$(checkout_state "$CLONE")" = "$before" ]'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
printf 'not json' > "$STUB_DIR/blocked-12.json"
fire
ok "an unreadable blocker list selects nothing rather than assuming unblocked" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ]'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
touch "$STUB_DIR/gh-fail-api"
fire
ok "a failed blocker lookup selects nothing rather than assuming unblocked" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ]'
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
echo '[{"number":112,"headRefName":"feature/12-work","closingIssuesReferences":[{"number":12}]}]' > "$STUB_DIR/prs.json"
touch "$STUB_DIR/gh-fail-pr"
fire
ok "a failed pull request lookup selects nothing rather than assuming none is open" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ]'

echo "A fork clone, where gh would choose another repository than origin:"
# Report mode, with the settings file outside the clone, fetches nothing, so origin can be a GitHub URL the sandbox never reaches.
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
git -C "$CLONE" remote set-url origin https://github.com/o/r.git
echo up/r > "$STUB_DIR/gh-repo"
fire --dry-run
ok "gh resolving the clone to upstream is refused, naming the fix, before any issue is listed" '[ "$RC" != 0 ] && grep -qF "gh repo set-default o/r" <<<"$OUTPUT" && ! grep -q "^issue|list" "$STUB_DIR/gh-log"'
echo O/R > "$STUB_DIR/gh-repo"
fire --dry-run
ok "gh resolving it to origin, whatever the case, selects as before" '[ "$RC" = 0 ] && grep -qF "#5" <<<"$OUTPUT"'
touch "$STUB_DIR/gh-fail-repo-choice"; rm -f "$STUB_DIR/gh-log"
fire --dry-run
ok "gh unable to say which repository: refused, never assumed" '[ "$RC" != 0 ] && grep -qF "gh repo set-default o/r" <<<"$OUTPUT" && ! grep -q "^issue|list" "$STUB_DIR/gh-log"'
rm -f "$STUB_DIR/gh-fail-repo-choice" "$STUB_DIR/gh-log"; touch "$STUB_DIR/gh-fail-repo-lookup"
fire --dry-run
ok "gh unable to look up origin's repository: refused, never assumed" '[ "$RC" != 0 ] && grep -qF "look up origin" <<<"$OUTPUT" && ! grep -q "^issue|list" "$STUB_DIR/gh-log"'
rm -f "$STUB_DIR/gh-fail-repo-lookup"
git -C "$CLONE" remote set-url origin https://example.invalid/o/r.git
touch "$STUB_DIR/gh-fail-repo-choice"
fire --dry-run
ok "with an origin that is not on GitHub, gh unable to say which repository is still refused, never assumed" '[ "$RC" != 0 ] && grep -qF "gh could not say which repository this is" <<<"$OUTPUT" && ! grep -qF "would build" <<<"$OUTPUT"'
rm -f "$STUB_DIR/gh-fail-repo-choice"
git -C "$CLONE" remote set-url origin git@github.com:old/name.git
echo o/r > "$STUB_DIR/gh-renamed"
fire --dry-run
ok "an origin URL naming the repository before a rename selects as before" '[ "$RC" = 0 ] && grep -qF "#5" <<<"$OUTPUT"'
echo up/r > "$STUB_DIR/gh-repo"
fire --dry-run
ok "… and the fix it names on a refusal is the current name" '[ "$RC" != 0 ] && grep -qF "gh repo set-default o/r" <<<"$OUTPUT" && ! grep -qF "set-default old/name" <<<"$OUTPUT"'
rm -f "$STUB_DIR/gh-renamed"
# SCENARIO: an aliased origin is treated as the GitHub repository it stands for
git -C "$CLONE" remote set-url origin git@github-work:o/r.git
echo up/r > "$STUB_DIR/gh-repo"; rm -f "$STUB_DIR/gh-log"
fire --dry-run
ok "an origin reached through an SSH host alias for GitHub is compared: gh resolving to upstream is refused" '[ "$RC" != 0 ] && grep -qF "gh resolves" <<<"$OUTPUT" && grep -qF "gh repo set-default o/r" <<<"$OUTPUT" && ! grep -q "^issue|list" "$STUB_DIR/gh-log"'
echo o/r > "$STUB_DIR/gh-repo"
fire --dry-run
ok "… and gh resolving to origin's repository selects as before" '[ "$RC" = 0 ] && grep -qF "#5" <<<"$OUTPUT"'
git -C "$CLONE" remote set-url origin git@elsewhere:o/r.git
echo up/r > "$STUB_DIR/gh-repo"
fire --dry-run
ok "an alias ssh does not map to GitHub is no GitHub origin, and passes as before" '[ "$RC" = 0 ] && grep -qF "#5" <<<"$OUTPUT"'
for url in https://github.com/o/r/ ssh://git@ssh.github.com:443/o/r.git; do
  git -C "$CLONE" remote set-url origin "$url"
  fire --dry-run
  ok "origin $url is compared too" '[ "$RC" != 0 ] && grep -qF "gh resolves" <<<"$OUTPUT"'
done

echo "A machine fault is not blamed on the issue:"
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
mv "$ORIGIN" "$ORIGIN.away"
fire
ok "an unreachable origin starts no chain and parks nothing" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ] && [ "$(labels_of 12)" = ready ]'
mv "$ORIGIN.away" "$ORIGIN"
fire
ok "and the next firing builds the issue" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 12 ]'
issues '[{"number":12,"state":"OPEN","labels":["ready"]},{"number":13,"state":"OPEN","labels":["ready"]}]'
# Every PATH entry that holds a claude, dropped, with the stub gh kept.
mkdir -p "$SB/noclaude" && ln -sf "$SB/bin/gh" "$SB/noclaude/gh"
noclaude="$SB/noclaude:$(tr : '\n' <<<"$PATH" | while read -r d; do [ -x "$d/claude" ] || printf '%s:' "$d"; done)"
OUTPUT="$(cd "$SB" && PATH="$noclaude" bash "$GAFFER/chain/chain-next.sh" "$SETTINGS" </dev/null 2>&1)"; RC=$?
ok "claude missing from PATH starts no chain, parks nothing and says so" '[ "$RC" != 0 ] && grep -qF claude <<<"$OUTPUT" && [ "$(chain_calls)" = 12 ] && [ "$(labels_of 13)" = ready ]'

echo "Only its own checkout is ever touched:"
new_case
issues '[{"number":12,"state":"OPEN","labels":["ready"]}]'
git -C "$OTHER" checkout -q -b feature/2-mine
echo mine > "$OTHER/mine.txt"
other_before="$(checkout_state "$OTHER")"
settings "{\"clone\": \"$OTHER\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\"}"
fire
ok "a checkout not marked as the runner's is refused" '[ "$RC" != 0 ] && grep -qF "$OTHER" <<<"$OUTPUT" && [ -z "$(chain_calls)" ]'
ok "and left exactly as it was" '[ "$(checkout_state "$OTHER")" = "$other_before" ]'
git -C "$CLONE" worktree add -q "$SB/case$cases/wt" -b wt-branch
settings "{\"clone\": \"$SB/case$cases/wt\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\"}"
fire
ok "a worktree of the runner's clone is refused too" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ]'
settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\", \"Bot:claude\"], \"state_dir\": \"$STATE\"}"
fire
ok "while a run in its own clone leaves the other checkout alone" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 12 ] && [ "$(checkout_state "$OTHER")" = "$other_before" ]'

echo "Wrong invocation is refused:"
new_case
fire --bogus
ok "an unknown argument exits 1 with usage, starting nothing" '[ "$RC" = 1 ] && grep -q usage <<<"$OUTPUT" && [ -z "$(chain_calls)" ]'
OUTPUT="$(cd "$SB" && PATH="$SB/bin:$PATH" bash "$GAFFER/chain/chain-next.sh" </dev/null 2>&1)"; RC=$?
ok "no settings file named exits 1 with usage" '[ "$RC" = 1 ] && grep -q usage <<<"$OUTPUT"'

echo "The settings file is read before anything else:"
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
before="$(checkout_state "$CLONE")"
fire_with "$SB/case$cases/no-such.json"
ok "a settings file that does not exist is refused, naming it" '[ "$RC" != 0 ] && grep -qF "no-such.json" <<<"$OUTPUT"'
ok "before anything was queried, reset or run" '[ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null && [ "$(checkout_state "$CLONE")" = "$before" ] && no_state'
for bad in \
  '{"writers": ["User:maintainer"]}' \
  '{"clone": "CLONE"}' \
  '{"clone": "CLONE", "writers": []}' \
  '{"clone": "CLONE", "writers": ["maintainer"]}' \
  '{"clone": "CLONE", "writers": "User:maintainer"}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "writer": ["User:x"]}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "labels": {"ready": 1}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "labels": {"queued": "x"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "labels": {"ready": "same", "parked": "same"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "labels": {"ready": "Same", "parked": "same"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "skip_permissions": "yes"}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "skip_permissions": 1}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "pre_review": "yes"}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "state_dir": ""}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "tracker": "github"}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "github": {"labels": {"ready": "go"}}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": "o/r-stats"}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "r-stats"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "a/b/c"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r\n"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "/r"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/.."}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r", "branch": "main"}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r", "lines": ["**/*.md"]}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r", "lines": {"code": ["src/**"]}}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r", "lines": {"docs": "**/*.md"}}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r", "lines": {"tests": [""]}}}' \
  '{"clone": "CLONE", "writers": ["User:maintainer"], "stats": {"repo": "o/r", "lines": {"tests": [1]}}}' \
  '["not", "an", "object"]' \
  '{"clone": '
do
  new_case
  issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
  settings "${bad//CLONE/$CLONE}"
  fire
  ok "refused with nothing queried, reset or run: $bad" '[ "$RC" != 0 ] && grep -qF "chain.json" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null && no_state'
done
# A chain stage's model and effort is its row in the chain's chain.json, with the file's
# row read over it field by field. The runner checks the rows the chain would refuse before it
# selects anything, so its report mode does not pass a file every real firing would then stop on,
# after selecting and resetting.
for stages in \
  ', "stages": ["build"]' \
  ', "stages": false' \
  ', "stages": {"verify": {"effort": "hgih"}}' \
  ', "stages": {"build": {"model": ""}}' \
  ', "stages": {"raise-pr": {"effort": null}}' \
  ', "stages": {"pre-review": "a-model"}' \
  ', "stages": {"deploy": {"model": "m", "effort": "low"}}'
do
  for mode in --dry-run ''; do
    new_case
    issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
    settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\"$stages}"
    before="$(checkout_state "$CLONE")"
    fire $mode
    ok "a chain stage with no usable model and effort is refused before anything is selected, reset or run${mode:+ (report mode)}:$stages" '[ "$RC" != 0 ] && grep -qF "stages" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null && no_state && [ "$(checkout_state "$CLONE")" = "$before" ]'
  done
done
# A file with no rows, or rows that leave a field to the chain's, is one the chain runs on.
for stages in \
  '' \
  ', "stages": {}' \
  ', "stages": {"build": {"model": "m"}, "verify": {"effort": "max"}}'
do
  new_case
  issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
  settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\"$stages}"
  fire --dry-run
  ok "the chain's rows stand in for any the file leaves out:${stages:- no stages}" '[ "$RC" = 0 ] && grep -qF "would build #5" <<<"$OUTPUT"'
done
# A broken chain file is refused as chain.sh refuses it, whatever the repository's file supplies:
# every row it names needs a model and an effort, and the chain's four must be there. Otherwise
# report mode would pass a file every real firing then stops on, after selecting and resetting.
# chain_file <text>|-- — the chain's chain.json as gaffer's main holds it, or absent for --.
chain_file() {
  if [ "$1" = -- ]; then git -C "$GAFFER_SEED" rm -q chain/chain.json; else printf '%s' "$1" > "$GAFFER_SEED/chain/chain.json"; fi
  commit_all "$GAFFER_SEED" "chain rows" && git -C "$GAFFER_SEED" push -q origin main && git -C "$GAFFER" pull -q --ff-only
}
good_rows=$(cat "$HERE/chain.json")
for rows in \
  -- \
  '{"stages": ' \
  '{"stages": ["build"]}' \
  "$(jq -c 'del(.stages.confirmissue.effort)' <<<"$good_rows")" \
  "$(jq -c 'del(.stages.build.effort)' <<<"$good_rows")" \
  "$(jq -c 'del(.stages["pre-review"])' <<<"$good_rows")"
do
  for mode in --dry-run ''; do
    new_case
    issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
    chain_file "$rows"
    settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\", \"stages\": {\"build\": {\"effort\": \"high\"}}}"
    before="$(checkout_state "$CLONE")"
    fire $mode
    ok "a chain file chain.sh would refuse is refused before anything is selected, reset or run${mode:+ (report mode)}: ${rows:0:60}" '[ "$RC" != 0 ] && grep -qF "chain/chain.json" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null && no_state && [ "$(checkout_state "$CLONE")" = "$before" ]'
  done
done
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
settings "{\"clone\": \"$CLONE\"}"
fire --dry-run
ok "with no writers named, report mode refuses too and says why" '[ "$RC" != 0 ] && grep -qF "writers" <<<"$OUTPUT" && grep -qF "no issue is ever built" <<<"$OUTPUT"'

echo "The settings name the labels, the clone, the permissions and the state:"
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]},{"number":6,"state":"OPEN","labels":["queued"]},{"number":7,"state":"OPEN","labels":["queued","on-hold"]}]'
settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"labels\": {\"ready\": \"queued\", \"parked\": \"on-hold\"}, \"state_dir\": \"$STATE\"}"
touch "$STUB_DIR/fail-6"
fire
ok "the ready label is the one the settings name, and the parked one is passed over" '[ "$RC" != 0 ] && [ "$(chain_calls)" = 6 ]'
ok "a failure parks with the settings' parked label, and the comment names it" '[ "$(labels_of 6)" = "queued,on-hold" ] && grep -qF "Remove the \`on-hold\` label" "$STUB_DIR/comment-6.txt"'
# SCENARIO: a parked label that differs in case from the setting still parks the issue
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready","on-hold"]},{"number":6,"state":"OPEN","labels":["ready","ON-HOLD"]},{"number":7,"state":"OPEN","labels":["ready"]}]'
settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"labels\": {\"parked\": \"On-Hold\"}, \"state_dir\": \"$STATE\"}"
fire
ok "an issue whose parked label differs in case from the setting is passed over" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 7 ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready","Parked"]},{"number":7,"state":"OPEN","labels":["ready"]}]'
fire
ok "and so is one labelled Parked under the default parked label" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 7 ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
fire
ok "without skip_permissions the chain is handed only the settings file" '[ "$RC" = 0 ] && [ "$(start_of 1 flags)" = "--settings|$SETTINGS|" ]'
# The chain reads skip_permissions from the file it is handed (chain.tests.sh), so the runner
# passes no option of its own: the file is the one place the opt-in lives.
for value in true false; do
  new_case
  issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
  settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"skip_permissions\": $value, \"state_dir\": \"$STATE\"}"
  fire
  ok "with skip_permissions $value the chain is handed only the settings file, and no option" '[ "$RC" = 0 ] && [ "$(start_of 1 flags)" = "--settings|$SETTINGS|" ]'
done
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
mkdir -p "$HOME/Repos"; mv "$CLONE" "$HOME/Repos/runner"; CLONE="$HOME/Repos/runner"
settings "{\"clone\": \"~/Repos/runner\", \"writers\": [\"User:maintainer\"]}"
fire
ok "a clone written with ~/ is found under the user's home" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ]'
ok "and with no state_dir named, state lives under the user's state directory, per clone" 'ls "$HOME/.local/state/gaffer-chain/runner/logs"/5-*.log >/dev/null 2>&1 && [ -f "$HOME/.local/state/gaffer-chain/runner/lock" ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
settings "{\"clone\": \"$SB/case$cases/no-such-clone\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\"}"
fire
ok "a clone that does not exist is refused, naming it and the setting" '[ "$RC" != 0 ] && grep -qF "no-such-clone" <<<"$OUTPUT" && grep -qF "clone" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && no_state'

echo "A settings file inside the clone is read as origin's main holds it:"
# on_main <json> — the settings committed to the target origin's main, as a merged pull request
# leaves them, and the clone brought to that main, as setting it up does.
on_main() {
  mkdir -p "$SEED/.gaffer" && printf '%s' "$1" > "$SEED/.gaffer/chain.json"
  commit_all "$SEED" settings && git -C "$SEED" push -q origin main
  git -C "$CLONE" fetch -q origin && git -C "$CLONE" checkout -q -f -B main origin/main
}
# on_branch <json> — the clone left on a feature branch whose committed settings differ, as an
# earlier firing's build of an issue that edited them leaves it.
on_branch() {
  git -C "$CLONE" checkout -q -b feature/9-edit-settings
  printf '%s' "$1" > "$CLONE/.gaffer/chain.json"
  commit_all "$CLONE" "Refs #9: edit the settings"
}
main_json="{\"clone\": \"CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"STATE\"}"
wide_json="{\"clone\": \"CLONE\", \"writers\": [\"User:maintainer\", \"User:someone-else\"], \"labels\": {\"ready\": \"queued\"}, \"skip_permissions\": true, \"state_dir\": \"STATE\"}"
in_case() { local j=${1//CLONE/$CLONE}; printf '%s' "${j//STATE/$STATE}"; }
three_issues='[{"number":3,"state":"OPEN","labels":["ready","queued"],"author":"someone-else"},{"number":4,"state":"OPEN","labels":["queued"]},{"number":5,"state":"OPEN","labels":["ready"]}]'
# SCENARIO: unmerged settings edit is not applied
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
on_branch "$(in_case "$wide_json")"
before="$(checkout_state "$CLONE")"
fire_with "$CLONE/.gaffer/chain.json" --dry-run
ok "report mode selects with main's writers and labels, not the branch's" '[ "$RC" = 0 ] && grep -qF "would build #5" <<<"$OUTPUT" && grep -qF "skipped #3" <<<"$OUTPUT"'
ok "and leaves the clone's branches and tree as they were" '[ "$(checkout_state "$CLONE")" = "$before" ]'
fire_with "$CLONE/.gaffer/chain.json"
ok "a real firing builds what report mode named, without the branch's skip_permissions" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ] && [ "$(start_of 1 flags)" = "--settings|$CLONE/.gaffer/chain.json|" ]'
new_case
issues "$three_issues"
git -C "$OTHER" config chain-next.dedicated true
on_main "$(in_case "$main_json")"
on_branch "{\"clone\": \"$OTHER\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE-branch\"}"
other_before="$(checkout_state "$OTHER")"
fire_with "$CLONE/.gaffer/chain.json"
ok "a real firing builds in main's clone and keeps its lock and logs in main's state_dir, not the branch's" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ] && grep -qF "building #5 in $CLONE" <<<"$OUTPUT" && [ -e "$STATE/lock" ] && ls "$STATE"/logs/5-*.log >/dev/null 2>&1 && [ ! -e "$STATE-branch" ] && [ "$(checkout_state "$OTHER")" = "$other_before" ]'
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
in_case "$wide_json" > "$CLONE/.gaffer/chain.json"
fire_with "$CLONE/.gaffer/chain.json"
ok "an uncommitted edit on main is not applied either" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ]'
# SCENARIO: broken settings edit on a branch does not stop the runner
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
on_branch '{"clone": '
fire_with "$CLONE/.gaffer/chain.json"
ok "a branch whose settings are invalid is not refused for them, and main's are used" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ]'
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
git -C "$CLONE" checkout -q -b feature/9-drop-settings && git -C "$CLONE" rm -q -r .gaffer && commit_all "$CLONE" "Refs #9: drop the settings"
fire_with "$CLONE/.gaffer/chain.json"
ok "nor is a branch that deleted them" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ]'
# SCENARIO: merged settings change is applied
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
git -C "$CLONE" checkout -q -b feature/9-other
in_case "$wide_json" > "$SEED/.gaffer/chain.json"; commit_all "$SEED" "widen"; git -C "$SEED" push -q origin main
fire_with "$CLONE/.gaffer/chain.json" --dry-run
ok "a change merged since the clone last fetched is in effect at the next firing" '[ "$RC" = 0 ] && grep -qF "would build #3" <<<"$OUTPUT"'
new_case
issues "$three_issues"
on_main '{"clone": '
on_branch "$(in_case "$main_json")"
fire_with "$CLONE/.gaffer/chain.json"
ok "settings invalid on main are refused before any issue is selected, whatever the branch holds" '[ "$RC" != 0 ] && grep -qF "main is not a JSON object" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null && no_state'
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
in_case "$main_json" > "$CLONE/.gaffer/other.json"
fire_with "$CLONE/.gaffer/other.json"
ok "a path main has no settings file at is refused, saying so, never read from disk" '[ "$RC" != 0 ] && grep -qF "other.json" <<<"$OUTPUT" && grep -qF "has no settings file" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null'
new_case
issues "$three_issues"
git -C "$OTHER" config chain-next.dedicated true
on_main "$(in_case "${main_json//CLONE/$OTHER}")"
fire_with "$CLONE/.gaffer/chain.json"
ok "main's copy naming another clone than the one it sits in is refused" '[ "$RC" != 0 ] && grep -qF "$OTHER" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null'
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
in_case "$main_json" > "$CLONE/.git/chain.json"
fire_with "$CLONE/.git/chain.json"
ok "a checkout git cannot read is refused with git's reason, never read from disk" '[ "$RC" != 0 ] && grep -qF "work tree" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null'
new_case
issues "$three_issues"
on_main "$(in_case "$main_json")"
mv "$ORIGIN" "$ORIGIN.away"
fire_with "$CLONE/.gaffer/chain.json" --dry-run
ok "a fetch that fails is refused before any issue is selected, in report mode too" '[ "$RC" != 0 ] && grep -qF "fetch" <<<"$OUTPUT" && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null'
mv "$ORIGIN.away" "$ORIGIN"

echo "The runner runs only from a plugin checkout that is plainly main:"
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
fire
ok "a clean checkout at its origin's main runs the chain from beside itself" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ]'
ok "and the runner's own output names the plugin commit" 'grep -qF "gaffer at $(git -C "$GAFFER" rev-parse --short HEAD)" <<<"$OUTPUT"'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
advance_gaffer "plugin v2"
fire
ok "a checkout behind its origin's main still runs: being behind is the scheduler's update step to fix, not a fault here" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 5 ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
# The local commit touches a file the incoming one does not, so a plain merge would succeed with
# a merge commit: only the ancestry rule refuses this checkout.
echo local-edit > "$GAFFER/LOCAL.md"; commit_all "$GAFFER" "a local commit nobody should lose"
advance_gaffer "plugin v2"
local_head="$(git -C "$GAFFER" rev-parse HEAD)"
before="$(checkout_state "$CLONE")"
fire
ok "a checkout whose main has diverged stops the firing" '[ "$RC" != 0 ] && grep -qF "local commits" <<<"$OUTPUT" && [ -z "$(chain_calls)" ]'
ok "and loses nothing: the local commit is still its head" '[ "$(git -C "$GAFFER" rev-parse HEAD)" = "$local_head" ]'
ok "and the issue is not parked, the clone not reset" '[ "$(gh_writes)" = 0 ] && [ "$(labels_of 5)" = ready ] && [ "$(checkout_state "$CLONE")" = "$before" ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
git -C "$GAFFER" checkout -q -b experiment
fire
ok "a checkout on another branch stops the firing, naming the branch" '[ "$RC" != 0 ] && grep -qF experiment <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
echo local-commit > "$GAFFER/CHANGE.md"; commit_all "$GAFFER" "a local commit, origin unmoved"
local_head="$(git -C "$GAFFER" rev-parse HEAD)"
fire
ok "a checkout with local commits stops the firing even when origin has not moved" '[ "$RC" != 0 ] && grep -qF "local commits" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ]'
ok "and its local commit is still its head" '[ "$(git -C "$GAFFER" rev-parse HEAD)" = "$local_head" ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
echo "an edit" >> "$GAFFER/plugin/.claude-plugin/plugin.json"
fire
ok "a checkout with an uncommitted edit stops the firing" '[ "$RC" != 0 ] && grep -qF "uncommitted or untracked" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ]'
ok "and the edit is kept" 'grep -qF "an edit" "$GAFFER/plugin/.claude-plugin/plugin.json"'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
echo " " >> "$GAFFER/chain/chain.json"
fire
ok "so does an edit outside the plugin folder" '[ "$RC" != 0 ] && grep -qF "uncommitted or untracked" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
mkdir -p "$GAFFER/commands"; echo "# planted" > "$GAFFER/commands/planted.md"
fire
ok "a checkout with an untracked file stops the firing" '[ "$RC" != 0 ] && grep -qF "uncommitted or untracked" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ]'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
echo "an edit" >> "$GAFFER/plugin/.claude-plugin/plugin.json"
fire --dry-run
ok "report mode refuses an edited checkout too, so the fault is seen before the next firing" '[ "$RC" != 0 ] && grep -qF "uncommitted or untracked" <<<"$OUTPUT"'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
rm "$GAFFER/plugin/.claude-plugin/plugin.json"; commit_all "$GAFFER" "not a plugin"; git -C "$GAFFER" push -q origin main
fire
ok "a checkout that is not a plugin is refused before selecting anything" '[ "$RC" != 0 ] && grep -qF "plugin.json" <<<"$OUTPUT" && [ -z "$(chain_calls)" ] && ! grep -q "^issue|list|" "$STUB_DIR/gh-log" 2>/dev/null'
new_case
issues '[{"number":5,"state":"OPEN","labels":["ready"]}]'
rm -rf "$GAFFER/.git"
fire
ok "a copy of the plugin that is not a git checkout is refused, since what it holds cannot be checked" '[ "$RC" != 0 ] && grep -qF "not a git checkout" <<<"$OUTPUT" && [ -z "$(chain_calls)" ]'

echo "The stack setting builds on the author's open pull requests:"
stacking() { settings "{\"clone\": \"$CLONE\", \"writers\": [\"User:maintainer\"], \"state_dir\": \"$STATE\", \"stack\": ${1:-true}}"; }
# stack_pr <pr number> <issue> <head> <base> [jq overrides] — an open, ready pull request of the
# account gh is signed in as, closing <issue>.
stack_pr() {
  local f="$STUB_DIR/prs.json"
  [ -f "$f" ] || echo '[]' > "$f"
  jq --argjson n "$1" --argjson i "$2" --arg h "$3" --arg b "$4" \
    ". += [{number: \$n, url: \"https://github.com/o/r/pull/\\(\$n)\", headRefName: \$h, baseRefName: \$b,
      isDraft: false, isCrossRepository: false, author: {login: \"maintainer\"},
      closingIssuesReferences: [{number: \$i, url: \"https://github.com/o/r/issues/\\(\$i)\"}]} + (${5:-{\}})]" \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}
# blocked <issue> <blocker> [repository] — <issue> is blocked by the open issue <blocker>.
blocked() {
  printf '[{"number": %s, "state": "open", "repository_url": "https://api.github.com/repos/%s"}]' "$2" "${3:-o/r}" \
    > "$STUB_DIR/blocked-$1.json"
}
ready_issues() { issues "$(jq -nc '[$ARGS.positional[] | {number: ., state: "OPEN", labels: ["ready"]}]' --jsonargs "$@")"; }

for bad in '"yes"' '0' 'null'; do
  new_case
  ready_issues 13
  stacking "$bad"
  fire
  ok "stack: $bad is refused before anything is selected" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ] && grep -q "refused.*stack is not true or false" <<<"$OUTPUT"'
done

new_case
ready_issues 12 13
stack_pr 22 12 feature/12-b main
blocked 13 12
stacking false
fire
ok "stack: false holds back a blocked issue, its blocker's pull request open or not" '[ "$RC" = 0 ] && [ -z "$(chain_calls)" ]'
new_case
ready_issues 14
stack_pr 22 12 feature/12-b main
stacking false
fire
ok "… and hands the chain no base" '[ "$(chain_calls)" = 14 ] && ! grep -qF -- "--base" <<<"$(start_of 1 flags)"'

# SCENARIO: the runner builds an issue whose blocker is in the stack
new_case
ready_issues 12 13
stack_pr 22 12 feature/12-b main
blocked 13 12
stacking
fire
ok "the blocked issue is built, on its blocker's branch" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 13 ] && grep -qF -- "--base|feature/12-b|" <<<"$(start_of 1 flags)"'

new_case
ready_issues 13
stack_pr 21 11 feature/11-a main
stack_pr 22 12 feature/12-b feature/11-a
blocked 13 11
stacking
fire --dry-run
ok "a blocker lower in the stack is met too, and the dry run shows the base" '[ "$RC" = 0 ] && grep -qF "would build #13 on feature/12-b" <<<"$OUTPUT"'

new_case
ready_issues 13
stack_pr 22 12 feature/12-b main '{closingIssuesReferences: []}'
blocked 13 12
stacking
fire --dry-run
ok "a pull request not linked to its issue counts by its branch" 'grep -qF "would build #13 on feature/12-b" <<<"$OUTPUT"'

new_case
ready_issues 13
stack_pr 21 11 feature/11-a main
stack_pr 22 12 feature/12-b main
blocked 13 11
stacking
fire --dry-run
ok "a blocker whose pull request is beside the stack holds the issue back" '[ "$RC" = 0 ] && grep -qF "nothing eligible" <<<"$OUTPUT"'

new_case
ready_issues 13
stack_pr 22 12 feature/12-b main
blocked 13 12 other/repo
stacking
fire --dry-run
ok "so does a blocker of the same number in another repository" 'grep -qF "nothing eligible" <<<"$OUTPUT"'

new_case
ready_issues 12
stack_pr 22 14 feature/14-b main '{closingIssuesReferences: [{number: 12, url: "https://github.com/other/repo/issues/12"}]}'
stacking
fire --dry-run
ok "in stack mode, a pull request closing another repository's issue of that number does not hide this one" '[ "$RC" = 0 ] && grep -qF "would build #12" <<<"$OUTPUT"'

new_case
ready_issues 13
stack_pr 22 14 feature/14-b main '{closingIssuesReferences: [{number: 12, url: "https://github.com/other/repo/issues/12"}]}'
blocked 13 12
stacking
fire --dry-run
ok "a pull request closing another repository's issue of that number does not meet the blocker" 'grep -qF "nothing eligible" <<<"$OUTPUT"'

new_case
ready_issues 13
stack_pr 22 12 feature/12-b main '{isDraft: true}'
blocked 13 12
stacking
fire --dry-run
ok "so does one whose pull request is a draft, which no stack is built on" 'grep -qF "nothing eligible" <<<"$OUTPUT"'

new_case
ready_issues 14
stacking
fire
ok "with no open pull request the chain is told main" '[ "$(chain_calls)" = 14 ] && grep -qF -- "--base|main|" <<<"$(start_of 1 flags)"'

new_case
ready_issues 11 12 13
stacking
# The runner built 12 on 11; merging 11's pull request then rewrote 12's branch on origin, so the
# clone's copy of it holds a commit origin's lacks.
git -C "$CLONE" checkout -q -b feature/12-b
git -C "$CLONE" commit -q --allow-empty -m "Refs #12: as first built"
git -C "$CLONE" push -q -u origin feature/12-b
git -C "$OTHER" fetch -q origin
git -C "$OTHER" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false checkout -q -B feature/12-b origin/main
git -C "$OTHER" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m "Refs #12: rebased"
git -C "$OTHER" push -q -f origin feature/12-b
git -C "$CLONE" checkout -q main
stack_pr 22 12 feature/12-b main
issues '[{"number": 13, "state": "OPEN", "labels": ["ready"]}]'
fire
ok "the next issue is built on the branch origin now holds, and is not parked" '[ "$RC" = 0 ] && [ "$(chain_calls)" = 13 ] && grep -qF -- "--base|feature/12-b|" <<<"$(start_of 1 flags)" && [ "$(labels_of 13)" = ready ]'

new_case
ready_issues 13
stacking
touch "$STUB_DIR/gh-fail-pr"
fire
ok "open pull requests that cannot be read select nothing and park nothing" '[ "$RC" != 0 ] && [ -z "$(chain_calls)" ] && [ "$(gh_writes)" = 0 ]'

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
