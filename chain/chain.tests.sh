#!/usr/bin/env bash
#
# chain.tests.sh — standalone test matrix for chain.sh.
#
# The chain's one job is gating: which stage starts, in what order, and what happens when a stage
# fails. All of that is provable from outside with a stub `claude`
# first on PATH, so no model is called and nothing is spent. Every case runs the chain inside a
# throwaway git repo under a mktemp sandbox, so your checkout is never touched. Exits non-zero
# on any failure. Run it after any edit to the chain.
#
# Reopening a real session and a real end-to-end run need a real model, so they are checked by
# hand rather than faked here.
#
#   Usage:  bash chain/chain.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHAIN="$HERE/chain.sh"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
# A developer's ambient overrides would otherwise reach every case; the stall case sets its own.
unset CHAIN_MODEL CHAIN_STAGE_TIMEOUT CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS

# The plugin root the chain loads its stages from is plugin/ in the checkout this file sits in,
# which carries the one file that makes it a plugin.
PLUGIN_ROOT="$(cd "$HERE/.." && pwd)/plugin"
# Each stage's model and effort is its row in the chain's chain.json, beside this file, with the
# repository's settings file read over it. Every case starts from a committed .gaffer/chain.json
# with these rows, distinct per stage and from the chain's, so a stage that took another's row
# shows; `settings` overlays a case's own keys on them.
DEFAULT_BUILD='m-build high'; DEFAULT_VERIFY='m-verify high'; DEFAULT_RAISE_PR='m-raise medium'; DEFAULT_PRE_REVIEW='m-pre high'
BASE_SETTINGS='{"stages": {"build": {"model": "m-build", "effort": "high"}, "verify": {"model": "m-verify", "effort": "high"}, "raise-pr": {"model": "m-raise", "effort": "medium"}, "pre-review": {"model": "m-pre", "effort": "high"}}}'

# Anything on the chain's stdin that reaches the stub proves the stage's own `</dev/null` is
# gone — the omission chain.sh records as making an unattended call stall on the terminal.
printf 'this must never reach a stage\n' > "$SB/stdin-data"

# The stub claude. One log line per invocation, arguments separated by `|` so a lost quote is
# visible as a new field rather than hidden by space-joining. The reply is the canned JSON the
# case wrote for that call number. A sleep-<n> file makes call n record its PID and sleep
# instead — exec, so the recorded PID is the sleeping process itself. A kill-<n> file makes call n
# kill itself with SIGKILL, which reaches the chain as exit 137 from a stage killed from outside
# rather than at its time limit (an out-of-memory kill is the real case). An act-<n> file is a
# script run in the case repo before call n replies, so a case can give the repository the branch,
# commits and working-tree state a real stage would have left behind. An rc-<n> file is the exit
# code call n ends with *after* writing its reply, which is how claude ends a turn an API error
# stopped: the reply is there and names the error, and the process still exits non-zero.
# Each call also records the background-wait ceiling it was started with, to bg-wait.
mkdir -p "$SB/bin"
cat > "$SB/bin/claude" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/log"
printf '%s\n' "${CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS-unset}" >> "$STUB_DIR/bg-wait"
if IFS= read -r -t 0.1 _ <&0 2>/dev/null; then printf 'leaked\n' >> "$STUB_DIR/stdin-leak"; fi
n=$(grep -c '' "$STUB_DIR/log")
if [ -f "$STUB_DIR/act-$n" ]; then bash "$STUB_DIR/act-$n" || exit 1; fi
if [ -f "$STUB_DIR/sleep-$n" ]; then
  echo $$ > "$STUB_DIR/pid-$n"
  exec sleep "$(cat "$STUB_DIR/sleep-$n")"
fi
if [ -f "$STUB_DIR/kill-$n" ]; then kill -KILL $$; fi
# As claude does: with --verbose the reply is the whole session, opening on an init message that names
# the model the run's own session ran on and, with a version-<n> file, the Claude Code version; without
# --verbose, or with no model-<n> file to name one, the result alone.
if [ -f "$STUB_DIR/model-$n" ] && [[ " $* " == *" --verbose "* ]]; then
  jq -c --arg m "$(cat "$STUB_DIR/model-$n")" --arg v "$(cat "$STUB_DIR/version-$n" 2>/dev/null)" \
    '[{type: "system", subtype: "init", model: $m} + (if $v == "" then {} else {claude_code_version: $v} end), {type: "assistant"}, .]' "$STUB_DIR/reply-$n.json"
else
  cat "$STUB_DIR/reply-$n.json"
fi
if [ -f "$STUB_DIR/rc-$n" ]; then exit "$(cat "$STUB_DIR/rc-$n")"; fi
STUB
# The stub gh: origin's repository as it is now named, in `repo`; the checked-out branch's pull
# request, in `branch-pr`, and its title in `pr-title`; and the one pull request a case's chain
# raises, its description in pr-body.md, read by `gh pr view` and replaced by
# `gh pr edit --body-file`. `gh workflow run` keeps
# the record it was sent in `dispatched`. Open pull requests are prs.json, none without it; the
# login is maintainer; GitHub has no stacks, and each POST to make one is logged to stack-posts;
# gh-fail-pr-list and gh-fail-stacks fail those lookups. Any other lookup the case gave no file
# for fails. One log line per call to gh-log, so a case can show that nothing reached GitHub.
# A gh-fail-dispatch file refuses the
# dispatch, as GitHub does for a repository with no such workflow. Main's settings, read through the
# API, are main-settings, or not found where there is none, in a repository that is there; a
# gh-fail-settings file fails the read. Any other call fails.
cat > "$SB/bin/gh" <<'STUB'
#!/usr/bin/env bash
{ for a in "$@"; do printf '%s|' "$a"; done; printf '\n'; } >> "$STUB_DIR/gh-log"
args=("$@")
opt() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = "$1" ] && printf '%s\n' "${args[i+1]}"; done; }
asked='def asked: with_entries(select(.key | IN($fields | split(",")[])));'
case "$1 $2" in
  "repo view") cat "$STUB_DIR/repo" 2>/dev/null ;;
  "pr list")
    [ -f "$STUB_DIR/gh-fail-pr-list" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    [ -f "$STUB_DIR/prs.json" ] || { echo '[]'; exit 0; }
    jq -c --arg s "$(opt --state)" --arg h "$(opt --head)" --arg fields "$(opt --json)" \
      "$asked"' map(select(($s == "all" or .state == "OPEN") and ($h == "" or .headRefName == $h)) | asked)' "$STUB_DIR/prs.json" ;;
  "api user") echo maintainer ;;
  "api repos/o/r/stacks"*)
    [ -f "$STUB_DIR/gh-fail-stacks" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    echo '[]' ;;
  "api --method") printf '%s %s\n' "$4" "$(jq -c .)" >> "$STUB_DIR/stack-posts" ;;
  "pr view")
    case "$(opt --json)" in
      number*|baseRefName*) jq -c --arg u "$3" --arg fields "$(opt --json)" "$asked"' .[] | select(.url == $u) | asked' "$STUB_DIR/prs.json" ;;
      url*)
        [ -f "$STUB_DIR/branch-pr" ] || exit 1
        jq -n --arg f "$(opt --json)" --arg u "$(cat "$STUB_DIR/branch-pr")" --rawfile t "$STUB_DIR/pr-title" \
          '{url: $u, title: $t} | with_entries(select(.key | IN($f | split(",")[])))' ;;
      *) jq -n --rawfile b "$STUB_DIR/pr-body.md" '{body: $b}' ;;
    esac ;;
  "pr edit") cp "$(opt --body-file)" "$STUB_DIR/pr-body.md" ;;
  "api repos/"[oO]/[rR]|"api repos/Own/Repo") echo '{}' ;;
  "api repos/"[oO]/[rR]"/contents/.gaffer/chain.json?ref=main"|"api repos/Own/Repo/contents/.gaffer/chain.json?ref=main")
    [ -f "$STUB_DIR/gh-fail-settings" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    [ -f "$STUB_DIR/main-settings" ] || { echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$STUB_DIR/main-settings" ;;
  "workflow run")
    [ -f "$STUB_DIR/gh-fail-dispatch" ] && { printf 'HTTP 404: workflow gaffer-record.yml not found\non the default branch\n' >&2; exit 1; }
    for a in "$@"; do case $a in record=*) printf '%s' "${a#record=}" > "$STUB_DIR/dispatched" ;; esac; done ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 1 ;;
esac
STUB
cat > "$SB/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ "$2" = github-work ] && echo "hostname github.com" || echo "hostname $2"
STUB
chmod +x "$SB/bin/claude" "$SB/bin/gh" "$SB/bin/ssh"

pass=0; fail=0; cases=0
ok() { if eval "$2"; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 -- rc=$RC output:[$OUTPUT]"; fail=$((fail+1)); fi; }

# A fresh repo on main with one commit, and an empty stub directory, per case.
new_case() {
  cases=$((cases+1))
  REPO="$SB/case$cases/repo"
  export STUB_DIR="$SB/case$cases/stub"
  mkdir -p "$REPO" "$STUB_DIR"
  git -C "$REPO" init -q -b main
  git -C "$REPO" config user.name chain-tests
  git -C "$REPO" config user.email chain-tests@example.invalid
  git -C "$REPO" config commit.gpgsign false
  git -C "$REPO" commit -q --allow-empty -m init
  # A clone of o/r, on the branch whose pull request is the one raised() names.
  git -C "$REPO" remote add origin https://github.com/o/r.git
  printf 'o/r\n' > "$STUB_DIR/repo"
  # Main's settings name a stats repository, the one place the chain sends records.
  printf '{"stats": {"repo": "o/stats"}}\n' > "$STUB_DIR/main-settings"
  printf 'https://github.com/o/r/pull/9\n' > "$STUB_DIR/branch-pr"
  printf 'Closes #270.\n' > "$STUB_DIR/pr-body.md"
  printf 'Count the lines' > "$STUB_DIR/pr-title"
  settings_raw "$BASE_SETTINGS"
}

# reply <n> <result text> — the JSON reply for call n.
reply() {
  jq -n --arg r "$2" --arg s "sess-$1" \
    '{type:"result",subtype:"success",is_error:false,result:$r,session_id:$s}' > "$STUB_DIR/reply-$1.json"
}
# costs <n> <tokens> <usd> — call n's reply also carries the run's figures, as a real reply does:
# the total cost, and the tokens under the one model it ran on, and its duration, API duration and turns.
costs() {
  local f="$STUB_DIR/reply-$1.json"
  jq --argjson t "$2" --argjson c "$3" '. + {total_cost_usd: $c, duration_ms: ($t * 10), duration_api_ms: ($t * 8), num_turns: ($t / 100 | floor), modelUsage: {"claude-opus": {inputTokens: $t, costUSD: $c}}}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

# The verdicts the stage prompts write, as gaffer's plugin/contracts/verdict-schema.md states them: one JSON object,
# the last thing in the report. Each stage's success verdict is written here once, in the exact
# shape its prompt shows, so a case that wants a decorated or malformed one builds it from these.
ready()    { echo '{"schema": 1, "outcome": "ready", "branch": "feature/270-x"}'; }
verified() { echo '{"schema": 1, "outcome": "verified", "branch": "feature/270-x"}'; }
raised()   { echo '{"schema": 1, "outcome": "raised", "pr": "https://github.com/o/r/pull/9"}'; }
pre_reviewed() { echo '{"schema": 1, "outcome": "pre-reviewed", "pr": "https://github.com/o/r/pull/9"}'; }
all_ok() { reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"; }
# failed <reason> — the failure verdict, with the reason JSON-encoded by jq so a quote or a
# backslash in it is the stage's own and not a broken verdict.
failed()   { jq -n -c --arg r "$1" '{schema: 1, outcome: "failed", reason: $r}'; }

# The session-limit message a real reply carries, recorded verbatim from a real run. Held
# in one place because the cases below both feed it to the stub and look for it in the output.
LIMIT_TEXT="You've hit your session limit · resets 3:20pm (Europe/Berlin)"

# limit_reply <n> <result text> — the reply claude writes when the account's usage limit refuses
# the next call, and the exit 1 it leaves with. The envelope is the one a real API-error reply
# carries (claude 2.1.302: a result object, subtype success, is_error true, the error's message as
# the result text, and exit 1 all the same), with the typed api_error the CLI documents for a
# usage limit: `usage_limit_reached`, set when the account's own limit refused the request and set
# by no other refusal that shares its rate_limit error.
limit_reply() {
  jq -n --arg r "$2" --arg s "sess-$1" \
    '{type:"result",subtype:"success",is_error:true,api_error:"usage_limit_reached",
      api_error_status:429,terminal_reason:"api_error",result:$r,session_id:$s}' > "$STUB_DIR/reply-$1.json"
  echo 1 > "$STUB_DIR/rc-$1"
}

# The chain's own exit code for a stage the usage limit cut off. Written here as the literal the
# runner reads rather than sourced from the chain, so changing it in one place alone fails here.
LIMIT_EXIT=75

# chain <args…> — run the chain from inside the case repo. Its stdin carries data on purpose;
# see stdin-data above. Sets OUTPUT (stdout and stderr) and RC, which every assertion reads.
chain() { OUTPUT="$(cd "$REPO" && PATH="$SB/bin:$PATH" bash "$CHAIN" "$@" <"$SB/stdin-data" 2>&1)"; RC=$?; }

# grep -c '' rather than `wc -l`, whose output is right-padded on BSD/macOS.
calls() { if [ -f "$STUB_DIR/log" ]; then grep -c '' "$STUB_DIR/log"; else echo 0; fi; }
call() { sed -n "$1p" "$STUB_DIR/log" 2>/dev/null; }
repo_state() { git -C "$REPO" rev-parse HEAD; git -C "$REPO" rev-parse --abbrev-ref HEAD; git -C "$REPO" status --porcelain; }

# The prompt on call n is this, and it is the single positional straight after -p. The position
# is pinned deliberately: chain.sh records that any other placement makes the call stall, and the `|` field separator is what makes a lost quote visible here.
prompt_is() { call "$1" | grep -qF -- "-p|$2|"; }

# Call n passes this model and this effort.
flags_are() { call "$1" | grep -qF -- "--model|$2|" && call "$1" | grep -qF -- "--effort|$3|"; }
# default_flags <n> <"model effort"> — call n passes exactly the base row given.
default_flags() { flags_are "$1" ${2}; }
# chain_flags <n> <stage> — call n passes the stage's row in the chain's own chain.json.
chain_flags() { flags_are "$1" $(jq -r --arg s "$2" '.stages[$s] | .model, .effort' "$HERE/chain.json"); }
# settings_raw <text> — the case repo's .gaffer/chain.json, exactly <text>, committed so the tree
# stays clean.
settings_raw() {
  mkdir -p "$REPO/.gaffer"; printf '%s' "$1" > "$REPO/.gaffer/chain.json"
  git -C "$REPO" add .gaffer && git -C "$REPO" commit -q -m settings
}
# over_base <json> — the base rows with <json> merged over them, key by key.
over_base() { jq -cn --argjson b "$BASE_SETTINGS" --argjson o "$1" '$b * $o'; }
# settings <json> — the case repo's .gaffer/chain.json: the base rows with <json> over them.
settings() { settings_raw "$(over_base "$1")"; }

# The chain's closing message: its last two lines, after any stage report.
closing() { printf '%s\n' "$OUTPUT" | tail -n 2; }
# The single closing line, so an assertion cannot be satisfied by the echoed stage report.
last_line() { printf '%s\n' "$OUTPUT" | tail -n 1; }

echo "One issue to a pull request:"
new_case
reply 1 $'Built.\nEverything committed.\n'"$(ready)"
reply 2 "$(verified)"
reply 3 $'Related work: https://github.com/o/r/pull/1\n'"$(raised)"; reply 4 "$(pre_reviewed)"
CHAIN_MODEL=test-model chain 270
ok "exits 0" '[ "$RC" = 0 ]'
ok "exactly four stages started" '[ "$(calls)" = 4 ]'
ok "stages in order: build, verify, raise-pr as a draft, pre-review, as the plugin's commands" 'prompt_is 1 "/gaffer:build 270" && prompt_is 2 "/gaffer:verify" && prompt_is 3 "/gaffer:raise-pr --draft 270" && prompt_is 4 "/gaffer:pre-review"'
ok "no stage runs an in-repo command" '! grep -qE -- "-p\|/(build|verify|raise-pr|pre-review)" "$STUB_DIR/log"'
ok "every stage loads the plugin from the chain's own checkout" '[ "$(grep -cF -- "--plugin-dir|$PLUGIN_ROOT|" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'
# Followed by an option: --add-dir takes several values, so a bare word after it would be read as one.
ok "every stage can read the plugin's own checkout, under the repository's permission rules" '[ "$(grep -cF -- "--add-dir|$PLUGIN_ROOT|--" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'
# Eight lines, because each stage prints both a "— starting" and an "— ok" line. The negative
# half is what a stray `[n/5]` left in a message would fail on.
ok "every stage counts itself out of four" '[ "$(grep -c "chain: \\[[0-9]*/4\\]" <<<"$OUTPUT")" = 8 ] && ! grep -q "chain: \\[[0-9]*/5\\]" <<<"$OUTPUT"'
ok "every stage starts a fresh session" '! grep -qF -- "--resume|" "$STUB_DIR/log"'
ok "every stage uses the one chosen model" '[ "$(grep -cF -- "--model|test-model|" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'
ok "and still its own row's effort" 'flags_are 1 test-model high && flags_are 2 test-model high && flags_are 3 test-model medium && flags_are 4 test-model high'
ok "no stage skips permissions unless asked to" '! grep -qF -- "--dangerously-skip-permissions|" "$STUB_DIR/log"'
ok "every stage waits for its own background agents however long they run" '[ "$(grep -cx 0 "$STUB_DIR/bg-wait" 2>/dev/null)" = 4 ]'
ok "no stage can read the terminal" '[ ! -f "$STUB_DIR/stdin-leak" ]'
ok "the closing line names the pull request that was raised" 'last_line | grep -qF "chain: done — https://github.com/o/r/pull/9"'
new_case
all_ok
chain 270
ok "every stage runs on its own row of the settings file" '[ "$RC" = 0 ] && default_flags 1 "$DEFAULT_BUILD" && default_flags 2 "$DEFAULT_VERIFY" && default_flags 3 "$DEFAULT_RAISE_PR" && default_flags 4 "$DEFAULT_PRE_REVIEW"'
new_case
all_ok
git -C "$REPO" rm -q -r .gaffer && git -C "$REPO" commit -q -m "no settings"
chain 270
ok "with no settings file every stage runs on the chain's own row" '[ "$RC" = 0 ] && chain_flags 1 build && chain_flags 2 verify && chain_flags 3 raise-pr && chain_flags 4 pre-review'
ok "… and no stage skips permissions" '! grep -qF -- "--dangerously-skip-permissions|" "$STUB_DIR/log"'
chain --dry-run 270
ok "… and the dry run names the chain's file as the one read" '[ "$RC" = 0 ] && grep -qF "settings: $HERE/chain.json" <<<"$OUTPUT"'
new_case
all_ok
settings_raw '{"skip_permissions": false, "stages": {"verify": {"effort": "max"}, "raise-pr": {"model": "m-raise"}}}'
chain 270
ok "a settings file's rows are read over the chain's, field by field, and a stage it does not name keeps the chain's row" '[ "$RC" = 0 ] && chain_flags 1 build && flags_are 2 "$(jq -r ".stages.verify.model" "$HERE/chain.json")" max && flags_are 3 m-raise "$(jq -r ".stages[\"raise-pr\"].effort" "$HERE/chain.json")" && chain_flags 4 pre-review'
chain --dry-run 270
ok "… and the dry run names both files" '[ "$RC" = 0 ] && grep -qF "settings: .gaffer/chain.json, over $HERE/chain.json" <<<"$OUTPUT"'
echo "Permissions are skipped only on request:"
new_case
all_ok
chain --skip-permissions 270
ok "with --skip-permissions every stage runs with --dangerously-skip-permissions" '[ "$RC" = 0 ] && [ "$(grep -cF -- "--dangerously-skip-permissions|" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'
echo "The settings file's skip_permissions skips them too, and the option cannot switch it off:"
skipped_everywhere='[ "$(grep -cF -- "--dangerously-skip-permissions|" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'
skipped_nowhere='! grep -qF -- "--dangerously-skip-permissions|" "$STUB_DIR/log"'
new_case
all_ok
settings '{"skip_permissions": true}'
chain 270
ok "with skip_permissions true in .gaffer/chain.json and no option, every stage skips permissions" '[ "$RC" = 0 ] && '"$skipped_everywhere"
new_case
all_ok
settings '{"skip_permissions": true}'
chain --skip-permissions 270
ok "with skip_permissions true and the option too, every stage skips permissions once" '[ "$RC" = 0 ] && '"$skipped_everywhere"' && [ "$(grep -oF -- "--dangerously-skip-permissions|" "$STUB_DIR/log" | grep -c "")" = 4 ]'
new_case
all_ok
over_base '{"skip_permissions": true}' > "$SB/case$cases/named.json"
chain --settings "$SB/case$cases/named.json" 270
ok "with skip_permissions true in a file named by --settings, every stage skips permissions" '[ "$RC" = 0 ] && '"$skipped_everywhere"
new_case
all_ok
settings '{"skip_permissions": true}'
over_base '{"skip_permissions": false}' > "$SB/case$cases/named.json"
chain --settings "$SB/case$cases/named.json" 270
ok "--settings is read instead of .gaffer/chain.json for skip_permissions too" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && '"$skipped_nowhere"
for quiet in '{"skip_permissions": false}' '{"skip_permissions": null}' '{"stages": {}}'; do
  new_case
  all_ok
  settings "$quiet"
  chain 270
  ok "with $quiet and no option, no stage skips permissions" '[ "$RC" = 0 ] && '"$skipped_nowhere"
  new_case
  all_ok
  settings "$quiet"
  chain --skip-permissions 270
  ok "with $quiet, --skip-permissions still skips them for every stage" '[ "$RC" = 0 ] && '"$skipped_everywhere"
done
new_case
settings '{"skip_permissions": true}'
chain --dry-run 270
ok "report mode says permissions would be skipped when the file opts in" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qF "permissions: skipped" <<<"$OUTPUT"'
new_case
settings '{"skip_permissions": false}'
chain --dry-run 270
ok "and that the repository's rules apply when it does not" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qF "permissions: the repository'"'"'s rules" <<<"$OUTPUT"'
new_case
settings '{"stats": {"repo": "o/stats", "lines": {"tests": ["**/*.tests.sh"]}}}'
chain --dry-run 270
ok "a stats entry in the settings file is accepted, and report mode still says what would run" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qF "permissions: the repository'"'"'s rules" <<<"$OUTPUT"'
for bad in '{"skip_permissions": "yes"}' '{"skip_permissions": "true"}' '{"skip_permissions": 1}' '{"skip_permissions": []}' '{"skip_permissions": {}}'; do
  new_case
  settings "$bad"
  before="$(repo_state)"
  chain 270
  ok "a skip_permissions that is not true, false or null is refused before any stage, as a configuration fault: $bad" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "skip_permissions is not true or false" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
  chain --dry-run 270
  ok "… and so is the dry run" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "skip_permissions" <<<"$OUTPUT" && ! grep -qF "permissions: " <<<"$OUTPUT"'
  chain --skip-permissions 270
  ok "… and the option does not stand in for it" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ]'
done
echo "The settings file names each stage's model and effort:"
new_case
all_ok
settings '{"stages": {"build": {"model": "m-build", "effort": "low"}, "verify": {"model": "m-verify", "effort": "medium"}, "raise-pr": {"model": "m-raise", "effort": "high"}}}'
chain 270
ok ".gaffer/chain.json in the repository is read without being named, and each stage takes its own row" '[ "$RC" = 0 ] && flags_are 1 m-build low && flags_are 2 m-verify medium && flags_are 3 m-raise high'
new_case
all_ok
settings '{"stages": {"verify": {"effort": "max"}}}'
chain 270
ok "a row changes only its own stage" '[ "$RC" = 0 ] && default_flags 1 "$DEFAULT_BUILD" && flags_are 2 m-verify max && default_flags 3 "$DEFAULT_RAISE_PR"'
new_case
all_ok
settings '{"clone": "~/x", "writers": ["User:someone"], "stages": {"build": {"model": "m-build"}}}'
chain 270
ok "the runner's keys in the same file are not the chain's business" '[ "$RC" = 0 ] && flags_are 1 m-build high'
new_case
all_ok
settings '{"stages": {"build": {"model": "m-repo", "effort": "low"}}}'
over_base '{"stages": {"build": {"model": "m-named", "effort": "xhigh"}}}' > "$SB/case$cases/named.json"
chain --settings "$SB/case$cases/named.json" 270
ok "--settings names the file to read, over the repository's own" '[ "$RC" = 0 ] && flags_are 1 m-named xhigh'
new_case
all_ok
settings '{"stages": {"build": {"model": "m-build", "effort": "low"}}}'
CHAIN_MODEL=test-model chain 270
ok "a model override wins over the file, and the effort stays the file's" '[ "$RC" = 0 ] && flags_are 1 test-model low && flags_are 2 test-model high'
new_case
all_ok
settings '{"stages": {"build": {"model": "m-build", "effort": "low"}, "review-pr": {"model": "m-w", "effort": "max"}, "review-followup": {"model": "m-w", "effort": "max"}, "claude-mention": {"model": "m-w", "effort": "max"}, "reviewissue": {"model": "m-w", "effort": "max"}, "confirmissue": {"model": "m-w", "effort": "max"}}}'
chain 270
ok "the rows for stages a workflow starts sit in the same file, and change no stage the chain runs" '[ "$RC" = 0 ] && flags_are 1 m-build low && default_flags 2 "$DEFAULT_VERIFY" && ! grep -qF -- "--model|m-w|" "$STUB_DIR/log"'
echo "A settings file the chain cannot read stops the run before any stage:"
for bad in \
  "$(over_base '{"stages": {"deploy": {"model": "m", "effort": "low"}}}')" \
  "$(over_base '{"stages": {"reviewissue-refine": {"model": "m", "effort": "low"}}}')" \
  "$(over_base '{"stages": {"verify": {"effort": null}}}')" \
  "$(over_base '{"stages": {"verify": {"model": null}}}')" \
  "$(over_base '{"stages": {"verify": "a-model"}}')" \
  "$(over_base '{"stages": {"verify": null}}')" \
  '{"stages": {"build": {"model": "m", "effort": "hgih"}}}' \
  '{"stages": {"build": {"model": 7}}}' \
  '{"stages": {"build": {"model": ""}}}' \
  '{"stages": ["build"]}' \
  '{"stages": false}' \
  '["not", "an", "object"]' \
  '{"stages": {"build": '
do
  new_case
  settings_raw "$bad"
  before="$(repo_state)"
  chain 270
  ok "no stage starts, and the exit is the chain's own configuration code so the runner does not blame the issue: $bad" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF ".gaffer/chain.json" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
  chain --dry-run 270
  ok "… and the dry run refuses it too" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ]'
done
new_case
settings '{"stages": {"build": {"model": "m", "effort": "hgih"}}}'
CHAIN_MODEL=test-model chain 270
ok "a model override does not stand in for a broken row" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ]'
new_case
chain --settings "$SB/case$cases/no-such.json" 270
ok "a named settings file that does not exist is refused, where an absent default is not" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "no-such.json" <<<"$OUTPUT"'
echo "A chain whose own chain.json is unusable stops the run before any stage:"
# copy_checkout <dir> — the chain and the plugin parts it loads, laid out as a checkout holds them.
copy_checkout() {
  mkdir -p "$1/chain" "$1/plugin/.claude-plugin" "$1/plugin/scripts"
  cp "$CHAIN" "$1/chain/chain.sh"
  cp "$HERE/verdict.sh" "$1/chain/verdict.sh"
  cp "$HERE/chain.json" "$1/chain/chain.json"
  cp "$PLUGIN_ROOT/scripts/origin.sh" "$1/plugin/scripts/origin.sh"
  cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$1/plugin/.claude-plugin/plugin.json"
}
# A copy of the chain in a sandbox checkout, beside a chain.json the case writes.
copy_checkout "$SB/sandbox"
for bad in \
  '{"stages": {"build": {"model": "p"}, "verify": {"model": "p", "effort": "high"}, "raise-pr": {"model": "p", "effort": "high"}, "pre-review": {"model": "p", "effort": "high"}}}' \
  '{"stages": {"build": {"model": "p", "effort": "high"}}}' \
  '{"stages": ["build"]}' \
  '{"stages": ' \
  ''
do
  new_case
  if [ -n "$bad" ]; then printf '%s' "$bad" > "$SB/sandbox/chain/chain.json"; else rm -f "$SB/sandbox/chain/chain.json"; fi
  before="$(repo_state)"
  OUTPUT="$(cd "$REPO" && PATH="$SB/bin:$PATH" bash "$SB/sandbox/chain/chain.sh" 270 </dev/null 2>&1)"; RC=$?
  ok "no stage starts, as a configuration fault naming the chain's file: ${bad:-no file}" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "chain/chain.json" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
  OUTPUT="$(cd "$REPO" && PATH="$SB/bin:$PATH" bash "$SB/sandbox/chain/chain.sh" --dry-run 270 </dev/null 2>&1)"; RC=$?
  ok "… and the dry run refuses it too" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ]'
done
echo "The issue reference is the tracker's to read, never the chain's:"
new_case
all_ok
chain "#270"
ok "an issue written #270 is handed to the stages as typed" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build #270" && prompt_is 3 "/gaffer:raise-pr --draft #270"'
new_case
all_ok
chain PROJ-12
ok "a reference in another tracker's form is handed on as typed, with no change to the chain" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build PROJ-12" && prompt_is 3 "/gaffer:raise-pr --draft PROJ-12"'
# The first stage's first read of the issue is what refuses a reference: the stub plays a build
# that stopped there, having changed nothing.
new_case
reply 1 "$(failed "the issue reference was not recognised")"
before="$(repo_state)"
chain not-a-reference
ok "a reference the tracker does not recognise reaches the first stage, which stops the run" '[ "$RC" != 0 ] && [ "$(calls)" = 1 ] && prompt_is 1 "/gaffer:build not-a-reference" && closing | grep -qF "FAILED at [1/4] build — the issue reference was not recognised"'
ok "… with nothing changed" '[ "$(repo_state)" = "$before" ]'
new_case
chain --dry-run PROJ-12
ok "the dry run names the issue as it was typed" '[ "$RC" = 0 ] && grep -qF "dry run for issue PROJ-12" <<<"$OUTPUT" && grep -qF "/gaffer:build PROJ-12" <<<"$OUTPUT"'
new_case
chain ""
ok "an empty reference is the one the chain refuses itself: usage, no stage started" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q usage <<<"$OUTPUT"'
new_case
all_ok
settings '{"tracker": "jira"}'
chain 270
ok "the chain reads no tracker setting: a file that names one runs like any other" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
new_case
all_ok
SPACED="$SB/case$cases/my checkout"
copy_checkout "$SPACED"
CHAIN="$SPACED/chain/chain.sh" chain 270
ok "a plugin checkout whose path holds whitespace runs like any other, its path one argument" '[ "$RC" = 0 ] && [ "$(grep -cF -- "--plugin-dir|$SPACED/plugin|" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'
ok "… to read as well as to load" '[ "$(grep -cF -- "--add-dir|$SPACED/plugin|" "$STUB_DIR/log" 2>/dev/null)" = 4 ]'

echo "The chain passes no permission rule of its own:"
new_case
all_ok
chain 270
ok "under the repository's own permissions no stage is passed an allow rule" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && ! grep -qiE -- "--allowed-?tools" "$STUB_DIR/log"'
new_case
all_ok
chain --skip-permissions 270
ok "… nor with permissions skipped" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && ! grep -qiE -- "--allowed-?tools" "$STUB_DIR/log"'

echo "The chain refuses to run from a checkout that is not a plugin:"
new_case
mkdir -p "$SB/case$cases/not-a-plugin/chain"
cp "$CHAIN" "$SB/case$cases/not-a-plugin/chain/chain.sh"
before="$(repo_state)"
CHAIN="$SB/case$cases/not-a-plugin/chain/chain.sh" chain 270
ok "no stage starts" '[ "$(calls)" = 0 ]'
ok "exits with the chain's own configuration code, so the runner does not blame the issue" '[ "$RC" = 78 ]'
ok "and names the directory that is not a plugin" 'grep -qF "$SB/case$cases/not-a-plugin" <<<"$OUTPUT" && grep -qF "plugin.json" <<<"$OUTPUT"'
ok "nothing changed" '[ "$(repo_state)" = "$before" ]'
# Each decoration a model wraps a JSON verdict in, one shape per case rather than bundled, so a
# broken shape names itself. Inline code and a code fence are the likely two; a fence that closes
# the report is read as holding the verdict, because the verdict is whatever ends the report and a
# fence around it does not move it. The failure verdict gets the same treatment below; this is the
# direction where the cost of a missed shape is a healthy stage stopped over its own verdict.
for ok_verdict in \
  "$(ready)" \
  "\`$(ready)\`" \
  "**$(ready)**" \
  "- $(ready)" \
  "> $(ready)" \
  "1. $(ready)" \
  "   $(ready)" \
  $'```json\n'"$(ready)"$'\n```' \
  $'```\n'"$(ready)"$'\n```' \
  $'~~~\n'"$(ready)"$'\n~~~' \
  $'```json\n{\n  "schema": 1,\n  "outcome": "ready",\n  "branch": "feature/270-x"\n}\n```'
do
  new_case
  reply 1 "Built it."$'\n\n'"$ok_verdict"; reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
  chain 270
  ok "a decorated success verdict still starts the next stage: ${ok_verdict//$'\n'/; }" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
done
# "Final non-blank line" is only half-tested if nothing ever follows the verdict. A report ending in
# a blank or whitespace-only line is what the blank-line strip in read_verdict exists for, and
# a trailing-space line is what a markdown hard break leaves behind.
for trailer in "$(ready)"$'\n' "$(ready)"$'\n\n' "$(ready)"$'\n   \n' "$(ready)"$'\n\t' $'```\n'"$(ready)"$'\n```\n\n'; do
  new_case
  reply 1 "$trailer"; reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
  chain 270
  ok "a blank or whitespace-only line below the verdict does not hide it" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
done

echo "Unrecognised fields are ignored:"
new_case
reply 1 '{"schema": 1, "outcome": "ready", "branch": "feature/270-x", "command": "build", "assumptions": ["none"]}'
reply 2 '{"schema": 1, "outcome": "verified", "branch": "feature/270-x", "findings": {"deferred": 2}}'
reply 3 '{"schema": 1, "outcome": "raised", "pr": "https://github.com/o/r/pull/9", "title": "Input Validation"}'; reply 4 "$(pre_reviewed)"
chain 270
ok "a success verdict carrying fields the chain does not know proceeds exactly as one without them" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
new_case
reply 1 '{"schema": 1, "outcome": "failed", "reason": "suite red", "command": "build", "detail": {"tests": 3}}'
chain 270
ok "a failure verdict carrying unknown fields still stops with its own reason" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — suite red"'

echo "An unknown schema version fails loudly:"
new_case
reply 1 '{"schema": 2, "outcome": "ready", "branch": "feature/270-x"}'
before="$(repo_state)"
chain 270
ok "exits 1 and starts no later stage" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ]'
ok "the closing line names the version this chain does not read" 'closing | grep -qxF "chain: FAILED at [1/4] build — the verdict has schema version 2, which this chain does not read"'
ok "and does not call it a missing verdict" '! grep -q "no readable verdict" <<<"$OUTPUT"'
ok "branch, commits and working tree untouched" '[ "$(repo_state)" = "$before" ]'
new_case
reply 1 "$(ready)"
reply 2 '{"schema": 2, "outcome": "failed", "reason": "suite red"}'
chain 270
ok "a failure verdict of an unknown version is refused by version, not read for its reason" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -qF "schema version 2" && ! closing | grep -qF "suite red"'
new_case
reply 1 '{"schema": "1", "outcome": "ready", "branch": "feature/270-x"}'
chain 270
ok "a version written as a string is not version 1, and the closing line shows it as the string it is" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qF "the verdict has schema version \"1\", which this chain does not read"'
new_case
reply 1 '{"schema": 0, "outcome": "ready", "branch": "feature/270-x"}'
chain 270
ok "version 0 is unknown too" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qF "schema version 0"'

echo "A failing stage stops the run:"
new_case
reply 1 "$(ready)"
reply 2 $'Suite failed.\n'"$(failed 'suite red')"
before="$(repo_state)"
chain 270
ok "exits 1" '[ "$RC" = 1 ]'
ok "no stage after verify started" '[ "$(calls)" = 2 ]'
# The whole closing line, so the reason is shown to arrive exactly as the stage gave it: this is
# the line the runner reads from the log and writes into the parked issue's comment.
ok "closing message names verify, 2/3 and the stage's own reason, unchanged" 'closing | grep -qxF "chain: FAILED at [2/4] verify — suite red"'
ok "closing message says how to reopen the session" 'closing | grep -q "claude --resume"'
ok "closing message names the session to reopen" 'closing | grep -qF "claude --resume sess-2"'
ok "branch, commits and working tree untouched" '[ "$(repo_state)" = "$before" ]'
new_case
reply 1 "$(ready)"$'\n'"$(failed 'half built')"
chain 270
ok "the end of the report decides, so a success verdict above a failure verdict is a failure" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "half built"'
new_case
reply 1 "$(ready)"
reply 2 'Round 2 noted that the build stage can end with '"$(failed 'suite red')"' and stop.'$'\n'"$(verified)"
reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
chain 270
ok "a report that quotes a failure verdict mid-sentence does not stop the run" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
new_case
reply 1 "$(ready)"
printf 'claude: command failed before it could start' > "$STUB_DIR/reply-2.json"
chain 270
ok "a stage that fails before its reply is read names no earlier stage's session" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && ! closing | grep -q "sess-1" && closing | grep -q "no session id was captured"'
new_case
reply 1 "$(ready)"
echo 30 > "$STUB_DIR/sleep-2"
CHAIN_STAGE_TIMEOUT=1 chain 270
ok "a stalled stage names no earlier stage's session either" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -q stalled && closing | grep -qF "[2/4] verify" && ! closing | grep -q "sess-1" && closing | grep -q "no session id was captured"'

echo "A stage with no readable verdict is a failure:"
new_case
reply 1 'I finished.'
chain 270
ok "exits 1" '[ "$RC" = 1 ]'
ok "no later stage started" '[ "$(calls)" = 1 ]'
ok "closing message names build and the missing verdict" 'closing | grep -q build && closing | grep -qxF "chain: FAILED at [1/4] build — no readable verdict — the report does not end with a JSON verdict"'
# The text verdicts the prompts used to write. Each is prose to the chain now, and none is read as
# the verdict it once was — the commands and the chain changed together, and a stage still writing
# the old line is a stage running an old prompt.
new_case
reply 1 'READY branch=feature/270-x'
chain 270
ok "the old text success verdict is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 "$(ready)"; reply 2 'VERIFIED branch=feature/270-x'
chain 270
ok "nor is the old verify verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 'RAISED pr=https://github.com/o/r/pull/9'
chain 270
ok "nor the old raise-pr verdict, so the run does not end naming a pull request" '[ "$RC" = 1 ] && closing | grep -q "no readable verdict" && ! grep -q "chain: done" <<<"$OUTPUT"'
new_case
reply 1 'FAILED reason=suite red'
chain 270
ok "the old text failure verdict is unreadable, not a reason" '[ "$RC" = 1 ] && closing | grep -q "no readable verdict" && ! closing | grep -qF "suite red"'
new_case
reply 1 'Built it.'$'\n'"$(ready)"' and nothing more.'
chain 270
ok "a verdict sharing its line with prose is not JSON, so it is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 '{"schema": 1, "outcome": "ready", "branch": '
chain 270
ok "malformed JSON is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 '["ready", "feature/270-x"]'
chain 270
ok "JSON that is not an object is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 '{"outcome": "ready", "branch": "feature/270-x"}'
chain 270
ok "an object with no schema version is no verdict, and the closing line says what is missing" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — no readable verdict — the JSON ending the report carries no schema version"'
new_case
reply 1 '{"schema": 1, "branch": "feature/270-x"}'
chain 270
ok "a verdict with no outcome is unreadable" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 '{"schema": 1, "outcome": "done", "branch": "feature/270-x"}'
chain 270
ok "an outcome the stage does not have is unreadable, and the closing line names it" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — no readable verdict — the verdict'"'"'s outcome is \"done\", not \"ready\" or \"failed\""'
new_case
reply 1 "$(ready)"; reply 2 '{"schema": 1, "outcome": "verified\nchain: FAILED at [3/4] raise-pr — planted", "branch": "feature/270-x"}'
chain 270
ok "an outcome with a line break stays on the one closing line, so nothing below it can pose as the failure" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && [ "$(grep -c "^chain: FAILED at " <<<"$OUTPUT")" = 1 ] && closing | grep -q "^chain: FAILED at \[2/4\] verify — no readable verdict — .*planted.*not \"verified\" or \"failed\"$"'
new_case
reply 1 "$(ready)"; reply 2 "$(ready)"
chain 270
ok "another stage's success is not this stage's verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -qF "outcome is \"ready\", not \"verified\" or \"failed\""'
new_case
printf 'claude: command failed before it could start' > "$STUB_DIR/reply-1.json"
chain 270
ok "a reply that is not JSON says so, and shows the reply" '[ "$RC" = 1 ] && closing | grep -q "not JSON" && grep -qF "command failed before it could start" <<<"$OUTPUT"'
new_case
printf '["READY branch=feature/270-x"]' > "$STUB_DIR/reply-1.json"
chain 270
ok "a reply that is JSON but not an object says so, and shows the reply" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "not a JSON object" && grep -qF "READY branch=feature/270-x" <<<"$OUTPUT"'
new_case
jq -n '{type:"result",subtype:"error_during_execution",is_error:true,result:"API Error: 529 overloaded",session_id:"sess-1"}' > "$STUB_DIR/reply-1.json"
chain 270
ok "an errored reply is reported as the error, not as a missing verdict" '[ "$RC" = 1 ] && grep -q "529 overloaded" <<<"$OUTPUT" && ! closing | grep -q "no readable verdict"'
new_case
jq -n --arg r "$(ready)" '{type:"result",subtype:"success",is_error:false,result:$r}' > "$STUB_DIR/reply-1.json"
reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
chain 270
ok "a reply with no session id does not stop the run — no later stage needs one" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"
reply 3 'A pull request for this branch already exists: https://github.com/o/r/pull/8'
chain 270
ok "a mentioned pull request is not a raised one" '[ "$RC" = 1 ] && closing | grep -q "no readable verdict" && ! last_line | grep -q "chain: done"'
ok "the last stage is named raise-pr, third of four" 'closing | grep -qF "chain: FAILED at [3/4] raise-pr — "'

echo "A stalled stage ends the run:"
new_case
echo 30 > "$STUB_DIR/sleep-1"
CHAIN_STAGE_TIMEOUT=1 chain 270
ok "exits 1" '[ "$RC" = 1 ]'
ok "no later stage started" '[ "$(calls)" = 1 ]'
ok "closing message names build as stalled" 'closing | grep -q build && closing | grep -q stalled'
ok "the stalled process was ended" '[ -s "$STUB_DIR/pid-1" ] && ! kill -0 "$(cat "$STUB_DIR/pid-1")" 2>/dev/null'

echo "A stage cut off by the usage limit:"
new_case
reply 1 "$(ready)"
limit_reply 2 "$LIMIT_TEXT"
before="$(repo_state)"
chain 270
ok "exits with the chain's own usage-limit code, not its ordinary failure code" '[ "$RC" = "$LIMIT_EXIT" ]'
ok "no stage after verify started" '[ "$(calls)" = 2 ]'
# One whole-line match, so a stray character, a doubled dash or anything appended after the quoted
# message fails the case. The negative is separate because it is what pins the limit check running
# before the exit-code dispatch, which is the ordering the whole feature turns on.
ok "the closing line names the stage, the usage limit and the reply's wording, and nothing else" 'closing | grep -qxF "chain: FAILED at [2/4] verify — the Claude usage limit was reached — $LIMIT_TEXT"'
ok "and not the exit code it arrived as" '! grep -qF "claude exited with" <<<"$OUTPUT"'
ok "the stage whose session is worth reopening after the reset is the one named" 'closing | grep -qF "claude --resume sess-2"'
ok "branch, commits and working tree untouched" '[ "$(repo_state)" = "$before" ]'
new_case
limit_reply 1 ''
chain 270
ok "a limit reply carrying no message still names the usage limit" '[ "$RC" = "$LIMIT_EXIT" ] && [ "$(calls)" = 1 ] && closing | grep -qF "the Claude usage limit was reached"'
ok "and says the reset time was missing rather than trailing an empty quotation" 'closing | grep -qF "no reset time"'
new_case
reply 1 "The build stage reported: $LIMIT_TEXT"$'\n'"$(ready)"
reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
chain 270
ok "a report that merely quotes the limit wording is not a usage-limit stop" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
new_case
reply 1 "$LIMIT_TEXT"$'\n'"$(failed 'suite red')"
chain 270
ok "nor is a failing report that quotes it — that fails with the stage's own reason" '[ "$RC" = 1 ] && closing | grep -qF "suite red" && ! grep -qi "usage limit" <<<"$OUTPUT"'
new_case
reply 1 "$(ready)"
echo 1 > "$STUB_DIR/rc-1"
chain 270
ok "a stage that exits non-zero with no limit in its reply fails as it does today" '[ "$RC" = 1 ] && closing | grep -qF "claude exited with 1"'
# The field is matched for one exact value, and the design rests on that: the sibling refusals that
# share its rate_limit error carry no limit that will ever reset, so parking one as a limit stop
# would advise the maintainer to wait for nothing.
new_case
limit_reply 1 "$LIMIT_TEXT"
jq '.api_error = "api_key_auth_disabled"' "$STUB_DIR/reply-1.json" > "$STUB_DIR/reply-1.tmp" && mv "$STUB_DIR/reply-1.tmp" "$STUB_DIR/reply-1.json"
chain 270
ok "a reply whose api_error is some other refusal is not a usage-limit stop" '[ "$RC" = 1 ] && ! grep -qi "usage limit" <<<"$OUTPUT"'
# The message is quoted into a one-line closing line, so the pipeline that reduces it to one line
# is load-bearing. A CRLF reply would otherwise quote a reset time one character short, and the
# carriage returns go through `tr` for that reason — BSD sed reads `s/\r$//` as a literal `r`.
new_case
limit_reply 1 "$(printf '%s\r' "$LIMIT_TEXT")"
chain 270
ok "a CRLF limit message leaves no carriage return in the quoted reset time" '[ "$RC" = "$LIMIT_EXIT" ] && closing | grep -qxF "chain: FAILED at [1/4] build — the Claude usage limit was reached — $LIMIT_TEXT"'
new_case
limit_reply 1 '   '
chain 270
ok "a limit message of nothing but whitespace is no message, not a blank quotation" '[ "$RC" = "$LIMIT_EXIT" ] && closing | grep -qxF "chain: FAILED at [1/4] build — the Claude usage limit was reached; the reply gave no reset time"'
# A multi-line message: the closing line carries one line of it, and the whole of it still reaches
# the output, which is the log the parked comment points the maintainer at.
new_case
limit_reply 1 "$(printf 'Claude usage limit reached.\n%s\nRun /status for details.' "$LIMIT_TEXT")"
chain 270
ok "a multi-line limit message is reduced to its last line in the closing line" '[ "$RC" = "$LIMIT_EXIT" ] && closing | grep -qxF "chain: FAILED at [1/4] build — the Claude usage limit was reached — Run /status for details."'
ok "and the whole message still reaches the output, reset time included" 'grep -qF "$LIMIT_TEXT" <<<"$OUTPUT"'

echo "Wrong starting point is refused:"
new_case
before="$(repo_state)"
chain
ok "no issue: exits 1 with usage, no stage started, nothing changed" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q usage <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
new_case
before="$(repo_state)"
chain 270 271
ok "more than one issue: exits 1 with usage, no stage started" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q usage <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
new_case
touch "$REPO/stray.txt"
before="$(repo_state)"
chain 270
ok "dirty tree: exits 1 naming the dirty tree, no stage started, nothing changed" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q "not clean" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
new_case
git -C "$REPO" checkout -q -b feature/x
before="$(repo_state)"
chain 270
ok "not on main: exits 1 naming the branch, no stage started, nothing changed" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q "feature/x" <<<"$OUTPUT" && grep -q "not main" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
new_case
OUTPUT="$(cd "$SB" && PATH="$SB/bin:$PATH" bash "$CHAIN" --settings "$REPO/.gaffer/chain.json" 270 <"$SB/stdin-data" 2>&1)"; RC=$?
ok "outside a repository: refuses naming git, rather than reading it as a clean tree" '[ "$RC" = 1 ] && grep -q "could not read this repository" <<<"$OUTPUT" && [ "$(calls)" = 0 ]'

echo "Asked what it would do:"
new_case
before="$(repo_state)"
chain --dry-run 270
ok "exits 0" '[ "$RC" = 0 ]'
ok "lists the four plugin commands in run order, raise-pr as a draft" '[ "$(grep -oE "/(gaffer:)?(build|verify|raise-pr|pre-review)( --draft)?( 270)?" <<<"$OUTPUT" | paste -sd,)" = "/gaffer:build 270,/gaffer:verify,/gaffer:raise-pr --draft 270,/gaffer:pre-review" ]'
ok "and names the plugin checkout it would load" 'grep -qF "$PLUGIN_ROOT" <<<"$OUTPUT"'
ok "and says permissions would be the repository's, and names the settings file it read" 'grep -qF "the repository" <<<"$OUTPUT" && grep -qF "settings: .gaffer/chain.json" <<<"$OUTPUT"'
ok "and the model and effort each stage would run on" 'grep -qF "1. build: /gaffer:build 270 (m-build, high)" <<<"$OUTPUT" && grep -qF "3. raise-pr: /gaffer:raise-pr --draft 270 (m-raise, medium)" <<<"$OUTPUT" && grep -qF "4. pre-review: /gaffer:pre-review (m-pre, high)" <<<"$OUTPUT"'
ok "no stage started" '[ "$(calls)" = 0 ]'
ok "branch, commits and working tree untouched" '[ "$(repo_state)" = "$before" ]'
new_case
touch "$REPO/stray.txt"
before="$(repo_state)"
chain --dry-run 270
ok "a dirty tree is still told what would run" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && [ "$(repo_state)" = "$before" ]'
new_case
git -C "$REPO" checkout -q -b feature/x
before="$(repo_state)"
chain --dry-run 270
ok "a feature branch is still told what would run" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && [ "$(repo_state)" = "$before" ]'
new_case
settings '{"stages": {}}'
chain --dry-run --skip-permissions 270
ok "report mode names the settings file it would read and that permissions would be skipped" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qF ".gaffer/chain.json" <<<"$OUTPUT" && grep -qF "skipped" <<<"$OUTPUT"'
new_case
chain --bogus 270
ok "an unknown flag exits 1 with usage" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q usage <<<"$OUTPUT"'
new_case
chain --settings
ok "--settings with no file exits 1 with usage" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q usage <<<"$OUTPUT"'

echo "A decorated failure verdict still stops the run:"
# The decoration the chain tolerates around a verdict: a heading, bold, a hyphen and a plus
# bullet, a numbered item, backticks, underscores, a blockquote, outer whitespace and a code fence —
# each ending the report, which is the only part the chain reads. Each must stop the run AND yield
# the bare reason, so the assertion pins the whole closing line rather than just the exit code.
# Keep this list and the loop below in step; prune by the loop, not the comment.
for decorated in \
  "## $(failed 'suite red')" \
  "**$(failed 'suite red')**" \
  "- **$(failed 'suite red')**" \
  "1. $(failed 'suite red')" \
  "+ $(failed 'suite red')" \
  "\`$(failed 'suite red')\`" \
  "_$(failed 'suite red')_" \
  "  $(failed 'suite red')  " \
  "> $(failed 'suite red')" \
  $'```json\n'"$(failed 'suite red')"$'\n```' \
  $'```\n'"$(failed 'suite red')"$'\n```'
do
  new_case
  reply 1 "Report of the build stage."$'\n'"$decorated"
  chain 270
  ok "stops at build with the bare reason: ${decorated//$'\n'/; }" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — suite red"'
done
new_case
reply 1 "$(ready)"
reply 2 $'Nothing to verify.\n\n'"$(failed 'no commits on this branch over main')"
chain 270
ok "a /verify precondition stop reaches the chain as its own reason" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -qF "no commits on this branch over main" && ! closing | grep -q "no readable verdict"'
new_case
reply 1 $'Something went wrong.\n'"$(failed '')"
chain 270
ok "a failure verdict with an empty reason still stops, and says the reason is missing" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — the stage reported a failure with no reason"'
new_case
reply 1 $'Something went wrong.\n{"schema": 1, "outcome": "failed"}'
chain 270
ok "a failure verdict with no reason field still stops, and says the reason is missing" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — the stage reported a failure with no reason"'
new_case
reply 1 $'Something went wrong.\n{"schema": 1, "outcome": "failed", "reason": null}'
chain 270
ok "a null reason is a missing reason" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qF "the stage reported a failure with no reason"'

echo "A failure report that mentions the success verdict is not a success:"
new_case
reply 1 "$(ready)"
reply 2 'The branch did not reach '"$(verified)"' — it stays unverified.'$'\n\n'"## $(failed 'a confirmed Blocker could not be fixed')"
chain 270
ok "a decorated failure outranks prose that quotes the success verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -qF "a confirmed Blocker could not be fixed"'

echo "A word that merely contains the success word is not a success verdict:"
new_case
reply 1 "$(ready)"
reply 2 '{"schema": 1, "outcome": "unverified", "branch": "feature/270-x"}'
chain 270
ok "an outcome of unverified is not the verify verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 '{"schema": 1, "outcome": "not ready", "branch": "feature/270-x"}'
chain 270
ok "an outcome of not ready is not the build verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 '{"schema": 1, "outcome": "Ready", "branch": "feature/270-x"}'
chain 270
ok "the outcome is matched exactly, so a capitalised one is unreadable rather than guessed at" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'

echo "A report that quotes a failure verdict does not stop a healthy stage:"
# Everything a report has been seen to show a verdict *inside*: a backtick fence, a tilde fence,
# an indented block, a bullet, a numbered item, a blockquote and a markdown table row (a review
# finding's native shape). None of them ends the report, so none of them is the verdict.
new_case
reply 1 'RED evidence — the verdicts this stage can print:

```json
'"$(failed 'suite red')"'
```

~~~
'"$(failed 'the issue is unbuildable as written')"'
~~~

    '"$(failed 'an indented code block')"'

- '"$(failed 'a bullet')"'
1. '"$(failed 'a numbered item')"'
> '"$(failed 'a blockquote')"'

| Verdict | Meaning |
|---|---|
| '"$(failed 'in a table')"' | the stage stopped |

'"$(ready)"
reply 2 '| Reviewer: the chain read `'"$(failed 'suite red')"'` out of a code block | Execution | fixed |

'"$(verified)"
reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
chain 270
ok "quoted failure verdicts in fences, lists, tables and quotations do not stop the run" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
# The shape that made dropping fenced blocks before the scan unworkable:
# an unclosed fence hid every line beneath it, including a correctly written verdict.
new_case
reply 1 'RED evidence:

```
'"$(failed 'suite red')"'

'"$(ready)"
reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(pre_reviewed)"
chain 270
ok "an unclosed fence above the verdict does not hide it" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
# The other direction of the same scenario: a success verdict quoted in the body, and a report that
# ends on something else. The quotation is not the verdict however it is shown, and the stage is one
# with no readable verdict, not a success.
new_case
reply 1 'The verdict this stage prints on success:'$'\n\n'"$(ready)"$'\n\nBut the suite is red and I could not fix it.'
chain 270
ok "a success verdict quoted above closing prose is not the verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 'On success the report ends:'$'\n\n```json\n'"$(ready)"$'\n```\n\nIt did not, this time.'
chain 270
ok "a fenced success verdict quoted above closing prose is not the verdict either" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 "$(ready)"
reply 2 'I will end with '"$(verified)"' once the suite is green.'
chain 270
ok "a success verdict quoted mid-sentence on the last line is not the verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 $'The verdicts, for reference:\n\n```\n'"$(failed 'suite red')"$'\n'"$(ready)"$'\n```'
chain 270
ok "a fence that closes the report but holds more than one verdict is unreadable, not the last of them" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'

echo "A failed stage never starts the next stage:"
new_case
reply 1 "$(ready)"
reply 2 'The review: the branch reached '"$(verified)"' in every respect but one.'$'\n'"$(failed 'a confirmed Blocker could not be fixed')"
chain 270
ok "a failure verdict last is a failure however the report reads above it" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -qxF "chain: FAILED at [2/4] verify — a confirmed Blocker could not be fixed"'
# The report shapes that used to pass a failed /gaffer:verify through to a raised pull request, in their
# JSON form plus the retired text hedge: a verdict that hedges on its own line, prose that names the
# success word, and a success verdict that also carries a reason — the one contradiction JSON lets a
# stage write inside the object itself, so it is refused rather than read as the success half. None
# is a readable verdict, so each stops the run instead of starting /gaffer:raise-pr.
for shaped in \
  "Verdict: $(verified)" \
  "$(verified) — except the suite is red, so this is NOT a pass." \
  "$(verified) but 3 Blockers remain unfixed" \
  "**$(verified)** (2 Important deferred, see above)" \
  "$(verified), $(failed 'suite red')" \
  '{"schema": 1, "outcome": "verified", "branch": "feature/270-x", "reason": "suite red"}' \
  $'Result: NOT-VERIFIED branch=feature/270-x'
do
  new_case
  reply 1 "$(ready)"
  reply 2 "$shaped"
  chain 270
  ok "no later stage starts after: $shaped" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -q "no readable verdict" && ! grep -q "chain: done" <<<"$OUTPUT"'
done

echo "A report with no clear verdict stops the run:"
new_case
reply 1 "$(ready)"$'\n\nRun /verify next.'
chain 270
ok "a closing sentence after the verdict stops the run, and the closing line says the verdict could not be read" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — no readable verdict — the report does not end with a JSON verdict"'
new_case
reply 1 $'```json\n'"$(ready)"$'\n```\nRun /verify next.'
chain 270
ok "a sentence after a fenced verdict stops the run too" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 "Verdict: $(failed 'suite red')"
chain 270
ok "an unreadable verdict is reported distinctly from a stage that failed with a reason" '[ "$RC" = 1 ] && closing | grep -q "no readable verdict" && ! closing | grep -qF "suite red"'
# A truncated reply is the commonest way a payload goes missing, and an empty one must not read as
# a verdict for whatever branch or issue the reader assumes.
new_case
reply 1 '{"schema": 1, "outcome": "ready", "branch": ""}'
chain 270
ok "an empty branch is not a verdict, and the closing line says what is missing" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — no readable verdict — the ready verdict names no branch"'
new_case
reply 1 '{"schema": 1, "outcome": "ready"}'
chain 270
ok "a missing branch is not a verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qF "names no branch"'
new_case
reply 1 '{"schema": 1, "outcome": "ready", "branch": "feature/270 x"}'
chain 270
ok "a branch with whitespace in it is not a branch" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 "$(ready)"
reply 2 '{"schema": 1, "outcome": "verified", "branch": null}'
chain 270
ok "a null branch does not verify a branch" '[ "$RC" = 1 ] && [ "$(calls)" = 2 ] && closing | grep -qF "the verified verdict names no branch"'
for bad_pr in \
  '""' \
  '"<https://github.com/o/r/pull/9>"' \
  '"[pr](https://github.com/o/r/pull/9)"' \
  '"https://github.com/o/r/issues/9"' \
  '"https://github.com/o/r/pull/9 (draft)"' \
  '"https://github.com/o/r/extra/pull/9"' \
  '"https://github.com/o/pull/9"' \
  '"https://github.com/o/r/pull/9/files"' \
  '9' \
  'null'
do
  new_case
  reply 1 "$(ready)"; reply 2 "$(verified)"
  reply 3 '{"schema": 1, "outcome": "raised", "pr": '"$bad_pr"'}'
  chain 270
  ok "a raised verdict whose pr is not a bare pull request URL is unreadable: $bad_pr" '[ "$RC" = 1 ] && [ "$(calls)" = 3 ] && closing | grep -qxF "chain: FAILED at [3/4] raise-pr — no readable verdict — the raised verdict names no pull request URL" && ! grep -q "chain: done" <<<"$OUTPUT"'
  new_case
  reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"
  reply 4 '{"schema": 1, "outcome": "pre-reviewed", "pr": '"$bad_pr"'}'
  chain 270
  # SCENARIO: a stage verdict with a malformed pull request URL fails the stage
  ok "a pre-reviewed verdict whose pr is not a bare pull request URL is unreadable: $bad_pr" '[ "$RC" = 1 ] && [ "$(calls)" = 4 ] && closing | grep -qxF "chain: FAILED at [4/4] pre-review — no readable verdict — the pre-reviewed verdict names no pull request URL" && ! grep -q "chain: done" <<<"$OUTPUT"'
done
# Markdown's other code block: four spaces or a tab. Stripping leading whitespace without limit let
# an indented quotation sit last and be read as the stage's own verdict — the one shape where a
# quotation *could* fake position.
for indented in "    $(ready)" $'\t'"$(ready)"; do
  new_case
  reply 1 "Built it. The verdict this stage prints on success:"$'\n\n'"$indented"
  chain 270
  ok "an indented verdict is a quotation, not a verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
done
# One marker comes off, not a stack: a bullet inside a blockquote is a quotation of a list item.
new_case
reply 1 "Built it."$'\n\n'"> - $(ready)"
chain 270
ok "a stacked marker is not stripped" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
# A verdict pretty-printed over several lines with no fence around it. The prompts ask for one line,
# and the fence is the only shape that extends the verdict over more than one — pinned so the limit
# is known rather than discovered.
new_case
reply 1 $'Built it.\n\n{\n  "schema": 1,\n  "outcome": "ready",\n  "branch": "feature/270-x"\n}'
chain 270
ok "a multi-line verdict outside a fence is unreadable" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 $'Built it.\n```'
chain 270
ok "a report ending on a closing fence that nothing opened is unreadable" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
# A report that produced nothing at all. verdict.sh documents the empty case at read_verdict; without
# a case, a reading that could ever accept the empty string would turn it into a passing stage.
new_case
reply 1 ''
chain 270
ok "an empty report is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
reply 1 $'   \n\t\n  '
chain 270
ok "a whitespace-only report is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'
new_case
jq -n '{type:"result",subtype:"success",is_error:false,result:null,session_id:"sess-1"}' > "$STUB_DIR/reply-1.json"
chain 270
ok "a reply carrying no report at all is no verdict" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -q "no readable verdict"'

echo "The stated reason is the stage's reason:"
new_case
reply 1 $'Something went wrong.\n'"$(failed '   ')"
chain 270
ok "a whitespace-only reason is reported as missing, with no dangling dash" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — the stage reported a failure with no reason"'
new_case
reply 1 $'Something went wrong.\n'"$(failed '  suite red  ')"
chain 270
ok "outer whitespace on the reason is stripped" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — suite red"'
# A line break inside the JSON string is legal, and the runner parks the issue with the one line
# the closing message occupies, so the break is flattened rather than cutting the reason short.
new_case
reply 1 "$(failed $'formatting failed:\n- Foo.cs\n  - Bar.cs')"
chain 270
ok "a multi-line reason reaches the closing line whole, on one line" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — formatting failed: - Foo.cs - Bar.cs"'
new_case
reply 1 $'Formatting failed.\n'"$(failed 'the tool that failed is `fmt`')"
chain 270
ok "a reason that ends in a backtick keeps it" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — the tool that failed is \`fmt\`"'
# The verdict wrapped in inline code: the wrapper's backticks come off, and the reason's own stay,
# because the reason is inside the JSON string and the wrapper is outside the object.
new_case
reply 1 $'Formatting failed.\n`'"$(failed 'the tool that failed is `fmt`')"'`'
chain 270
ok "a backtick-wrapped verdict keeps a reason ending in a backtick" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — the tool that failed is \`fmt\`"'
# What JSON encoding buys the reason: characters that would have been markup or a broken line in a
# text verdict arrive as themselves.
new_case
reply 1 "$(failed 'a "quoted" word, a \ backslash and a — dash')"
chain 270
ok "quotes, a backslash and a dash in the reason arrive as themselves" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — a \"quoted\" word, a \\ backslash and a — dash"'
new_case
reply 1 $'Built on Windows.\r\n'"$(failed 'suite red')"$'\r'
chain 270
ok "a CRLF report leaves no carriage return in the reason" '[ "$RC" = 1 ] && closing | grep -qxF "chain: FAILED at [1/4] build — suite red"'
new_case
reply 1 $'Findings table:\n| '"$(failed 'suite red')"' |'
chain 270
ok "a table-row verdict is unreadable rather than a reason with a stray pipe" '[ "$RC" = 1 ] && closing | grep -q "no readable verdict" && ! closing | grep -qF "|"'

echo "A raised pull request is reported as raised:"
# Decoration on the last stage's verdict used to be the one kind tolerated nowhere, so a raised
# pull request was reported as a failure *after* it was already open.
for raised_shape in \
  "$(raised)" \
  "**$(raised)**" \
  "\`$(raised)\`" \
  "- $(raised)" \
  "## $(raised)" \
  "> $(raised)" \
  $'```json\n'"$(raised)"$'\n```'
do
  new_case
  reply 1 "$(ready)"; reply 2 "$(verified)"
  reply 3 "An earlier attempt left https://github.com/o/r/pull/8 behind."$'\n'"$raised_shape"; reply 4 "$(pre_reviewed)"
  chain 270
  ok "the run ends naming the pull request: ${raised_shape//$'\n'/; }" '[ "$RC" = 0 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
done

echo "A stage killed from outside is not called a stall:"
new_case
touch "$STUB_DIR/kill-1"
chain 270
ok "exits 1 naming the external kill, not a stall" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qF "exit 137" && ! closing | grep -q stalled'

echo "A stopped run says what state the branch is in:"
new_case
cat > "$STUB_DIR/act-1" <<'ACT'
git checkout -q -b feature/270-x
printf 'one\n' > a.txt; git add a.txt; git commit -q -m "Refs #270: add the first thing"
printf 'two\n' > b.txt; git add b.txt; git commit -q -m "Refs #270: add the second thing"
printf 'wip\n' > c.txt
{ git rev-parse HEAD; git rev-parse --abbrev-ref HEAD; git status --porcelain; } > "$STUB_DIR/state-after-act"
ACT
reply 1 $'Built, then the suite went red.\n'"$(failed 'suite red')"
chain 270
ok "names the branch and how many commits it holds over main" 'grep -qF "feature/270-x holds 2 commit(s) over main" <<<"$OUTPUT"'
ok "lists those commits" 'grep -qF "add the first thing" <<<"$OUTPUT" && grep -qF "add the second thing" <<<"$OUTPUT"'
ok "says the working tree has uncommitted changes" 'grep -q "working tree has uncommitted changes" <<<"$OUTPUT"'
ok "the closing lines still sit at the tail, after the branch state" '[ "$RC" = 1 ] && closing | grep -qF "chain: FAILED at [1/4] build — suite red" && last_line | grep -q "claude --resume"'
ok "reporting the state changed nothing in the repository" '[ "$(repo_state)" = "$(cat "$STUB_DIR/state-after-act")" ]'
new_case
cat > "$STUB_DIR/act-1" <<'ACT'
git checkout -q -b feature/270-x
printf 'one\n' > a.txt; git add a.txt; git commit -q -m "Refs #270: add the first thing"
printf 'wip\n' > b.txt
ACT
echo 30 > "$STUB_DIR/sleep-1"
# A longer limit than the other stall cases: this stub does git work before it sleeps.
CHAIN_STAGE_TIMEOUT=3 chain 270
ok "a stage killed at its time limit still has its branch state reported" '[ "$RC" = 1 ] && closing | grep -q stalled && grep -qF "feature/270-x holds 1 commit(s) over main" <<<"$OUTPUT" && grep -q "working tree has uncommitted changes" <<<"$OUTPUT"'

echo "A stopped run with nothing left behind says so:"
new_case
reply 1 $'Could not build it.\n'"$(failed 'issue unbuildable as written')"
before="$(repo_state)"
chain 270
ok "says the branch holds no commits over main and the tree is clean" '[ "$RC" = 1 ] && grep -q "holds no commits over main" <<<"$OUTPUT" && grep -q "working tree is clean" <<<"$OUTPUT"'
ok "branch, commits and working tree untouched" '[ "$(repo_state)" = "$before" ]'

echo "A zero time limit is refused:"
new_case
before="$(repo_state)"
CHAIN_STAGE_TIMEOUT=0 chain 270
ok "exits 78, a configuration fault, naming the override, no stage started, nothing changed" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -q "CHAIN_STAGE_TIMEOUT" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
new_case
before="$(repo_state)"
CHAIN_STAGE_TIMEOUT=0 chain --dry-run 270
ok "a zero override is still told what would run" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && [ "$(repo_state)" = "$before" ]'
new_case
all_ok
CHAIN_STAGE_TIMEOUT=60 chain 270
ok "a non-zero override is still accepted" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
new_case
before="$(repo_state)"
CHAIN_STAGE_TIMEOUT=abc chain 270
ok "an override that is not a whole number is refused as a configuration fault (78) before any stage starts" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -q "CHAIN_STAGE_TIMEOUT" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
new_case
all_ok
CHAIN_STAGE_TIMEOUT= chain 270
ok "an empty override is no override" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'

echo "Every run ends in the pre-review, on the draft raise-pr opened:"
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"
reply 4 $'Fixed 1 Major; left 2 Minor notes.\n'"$(pre_reviewed)"
chain 270
ok "exits 0 after four stages" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'
ok "raise-pr opens a draft, then the pre-review runs on it" 'prompt_is 3 "/gaffer:raise-pr --draft 270" && prompt_is 4 "/gaffer:pre-review"'
ok "the pre-review runs on its own row, from the chain's own checkout" 'default_flags 4 "$DEFAULT_PRE_REVIEW" && call 4 | grep -qF -- "--plugin-dir|$PLUGIN_ROOT|"'
ok "the pre-review's report reaches the output" 'grep -qF "left 2 Minor notes" <<<"$OUTPUT"'
ok "the closing line names the pull request" 'last_line | grep -qF "chain: done — https://github.com/o/r/pull/9"'
new_case
settings '{"stages": {"pre-review": {"model": "m-pre", "effort": "max"}}}'
all_ok
chain 270
ok "the pre-review stage takes its own row in stages" '[ "$RC" = 0 ] && flags_are 4 m-pre max'
new_case
settings '{"stages": {"pre-review": {"effort": "hgih"}}}'
chain 270
ok "a pre-review row the chain cannot read stops the run before any stage, as a configuration fault" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ]'
# pre_review was the opt-in that made the stage optional. A file that still names it, whatever its
# value, expects a chain this is not, so the run is refused rather than the key ignored.
for gone in '{"pre_review": false}' '{"pre_review": true}' '{"pre_review": "yes"}' '{"pre_review": true, "stages": {"build": {"model": "m"}}}'; do
  new_case
  settings "$gone"
  before="$(repo_state)"
  chain 270
  ok "a settings file naming pre_review is refused before any stage, as a configuration fault, saying the key no longer exists: $gone" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "pre_review is a setting that no longer exists" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
  chain --dry-run 270
  ok "… and so is the dry run" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "no longer exists" <<<"$OUTPUT"'
done
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"
reply 4 $'The suite failed after the fix; nothing was pushed and the pull request is still a draft.\n'"$(failed 'suite red after fixing finding 2 (src/a.sh:10)')"
chain 270
ok "a failed pre-review stops the run at its stage, with its reason" '[ "$RC" = 1 ] && closing | head -n 1 | grep -qxF "chain: FAILED at [4/4] pre-review — suite red after fixing finding 2 (src/a.sh:10)"'
ok "and names the session to reopen" 'last_line | grep -qF "claude --resume sess-4"'
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 "$(raised)"
chain 270
ok "another stage's success is not the pre-review's" '[ "$RC" = 1 ] && grep -qF "FAILED at [4/4] pre-review — no readable verdict" <<<"$OUTPUT"'
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"; reply 4 '{"schema": 1, "outcome": "pre-reviewed"}'
chain 270
ok "a pre-reviewed verdict naming no pull request is no verdict" '[ "$RC" = 1 ] && grep -qF "the pre-reviewed verdict names no pull request URL" <<<"$OUTPUT"'
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(raised)"
reply 4 '{"schema": 1, "outcome": "pre-reviewed", "pr": "https://github.com/o/r/pull/10"}'
chain 270
ok "a pre-review of some other pull request is a failure" '[ "$RC" = 1 ] && closing | head -n 1 | grep -qF "not the pull request raise-pr opened (https://github.com/o/r/pull/9)"'
new_case
settings '{"stages": {"verify": {"effort": "max"}}}'
before="$(repo_state)"
chain --dry-run 270
ok "report mode lists the draft and the pre-review whatever the settings say" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qF "3. raise-pr: /gaffer:raise-pr --draft 270" <<<"$OUTPUT" && grep -qF "4. pre-review: /gaffer:pre-review" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'

# gh_calls / gh_writes — how many gh calls the case made, and how many of them edited a pull request.
gh_calls() { if [ -f "$STUB_DIR/gh-log" ]; then grep -c '' "$STUB_DIR/gh-log"; else echo 0; fi; }
gh_writes() { if [ -f "$STUB_DIR/gh-log" ]; then grep -c '^pr|edit|' "$STUB_DIR/gh-log"; else echo 0; fi; }
# sent <jq filter> — the record the chain dispatched, filtered.
sent() { jq -c "$1" "$STUB_DIR/dispatched" 2>/dev/null; }
dispatches() { local c; c=$(grep -c '^workflow|run|' "$STUB_DIR/gh-log" 2>/dev/null); echo "${c:-0}"; }
untouched() { [ "$(gh_writes)" = 0 ] && [ "$(cat "$STUB_DIR/pr-body.md")" = "Closes #270." ]; }
all_costs() { costs 1 1000 1.00; costs 2 2000 2.50; costs 3 300 0.25; costs 4 4000 4.00; }
# counted <outcome payload> <findings> — a success verdict carrying its findings counts.
counted() { jq -c --argjson f "$2" '. + {findings: $f}' <<<"$1"; }
VERIFY_FOUND='{"critical":0,"major":2,"minor":3,"mechanical":null,"fixed":2,"left":3}'
PRE_FOUND='{"critical":0,"major":1,"minor":2,"mechanical":3,"fixed":4,"left":2}'
all_counted() {
  all_ok
  reply 2 "$(counted "$(verified)" "$VERIFY_FOUND")"
  reply 4 "$(counted "$(pre_reviewed)" "$PRE_FOUND")"
  all_costs
}

echo "The chain sends what its stages found and cost to the stats repository, and writes no description:"
new_case
all_counted
printf 'date -u +%%Y-%%m-%%dT%%H:%%M:%%SZ > "$STUB_DIR/built-at"; sleep 2\n' > "$STUB_DIR/act-1"
for n in 2 4; do
  printf 'git rev-parse HEAD > "$STUB_DIR/head-%s"; git commit -q --allow-empty -m fix\n' "$n" > "$STUB_DIR/act-$n"
done
chain 270
ok "exits 0, the closing line still naming the pull request" '[ "$RC" = 0 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
ok "one dispatch, to the stats repository's gaffer-record.yml by name, for that pull request" \
  '[ "$(dispatches)" = 1 ] && grep -q "^workflow|run|gaffer-record.yml|--repo|o/stats|-f|pr=9|-f|record=" "$STUB_DIR/gh-log"'
ok "the description is not written" 'untouched'
ok "the record passes the shape check" 'bash "$HERE/../stats/pr-record.sh" check "$STUB_DIR/dispatched" >/dev/null'
ok "a record per stage, in order, for that pull request" '[ "$(sent "[.pr] + [.records[].run]")" = "[9,\"Build\",\"Verify\",\"Raise PR\",\"Pre-review\"]" ]'
ok "each carries its own stage's cost" '[ "$(sent "[.records[].cost.total_cost_usd * 100]")" = "[100,250,25,400]" ]'
ok "verify and pre-review carry the counts their verdicts reported" \
  '[ "$(sent ".records[1].findings")" = "$VERIFY_FOUND" ] && [ "$(sent ".records[3].findings")" = "$PRE_FOUND" ]'
ok "build and raise-pr looked for nothing" '[ "$(sent "[.records[0, 2].findings[]] | unique")" = "[null]" ]'
ok "the reviewing stages name the commit they started on, and the others none" \
  '[ "$(sent "[.records[].commit]")" = "[null,\"$(cat "$STUB_DIR/head-2")\",null,\"$(cat "$STUB_DIR/head-4")\"]" ]'
ok "each record is dated, from when its stage started" \
  '[ "$(sent "[.records[] | select(.at)] | length")" = 4 ] && [ "$(sent ".records[0].at <= \"$(cat "$STUB_DIR/built-at")\"")" = true ]'
ok "no report text leaves the machine" '! grep -qE "\"result\":|sess-|feature/270-x" "$STUB_DIR/dispatched"'
ok "no cost or findings table is printed" '! grep -qE "^\| (Round|Run) \|" <<<"$OUTPUT"'
# SCENARIO: a prompt change can be judged
ok "each record names the commit of the gaffer checkout the chain ran from" \
  '[ "$(sent "[.records[].gaffer] | unique")" = "[\"$(git -C "$HERE" rev-parse HEAD)\"]" ]'
ok "each carries its run's duration, API duration and turns, as its reply gave them" \
  '[ "$(sent "[.records[] | [.durationMs, .durationApiMs, .turns]]")" = "[[10000,8000,10],[20000,16000,20],[3000,2400,3],[40000,32000,40]]" ]'
ok "each succeeded, and none gives a reason or an option" \
  '[ "$(sent "[.records[] | [.outcome, has(\"reason\"), has(\"options\")]] | unique")" = "[[\"succeeded\",false,false]]" ]'
new_case
all_ok; costs 1 1000 1.00; costs 3 300 0.25; costs 4 4000 4.00
chain 270
ok "a stage whose reply carried no figures still gets its record, its cost holding none" \
  '[ "$RC" = 0 ] && [ "$(sent ".records[1].cost | keys")" = "[\"type\"]" ] && [ "$(sent ".records | length")" = 4 ]'
ok "and it carries no duration or turns, which the reply did not give" \
  '[ "$(sent ".records[1] | [has(\"durationMs\"), has(\"durationApiMs\"), has(\"turns\")]")" = "[false,false,false]" ]'

# on_models <model>… — the model each stage's own session ran on, in stage order.
on_models() { local n=0 m; for m in "$@"; do n=$((n+1)); printf '%s' "$m" > "$STUB_DIR/model-$n"; done; }

# SCENARIO: The record names the pinned model that ran
echo "Each stage's record names the pinned model its own session ran on:"
new_case
all_counted
on_models claude-build-1 claude-verify-2 claude-raise-3 claude-pre-4
chain 270
ok "the verdicts are read from the whole session, and the run is done" '[ "$RC" = 0 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
ok "each record names the model that ran, not the one configured, and the effort configured" \
  '[ "$(sent "[.records[] | \"\\(.model) \\(.effort)\"]")" = "[\"claude-build-1 high\",\"claude-verify-2 high\",\"claude-raise-3 medium\",\"claude-pre-4 high\"]" ]'
ok "with the cost and counts as before, and none of the session" \
  '[ "$(sent "[.records[].cost.total_cost_usd * 100]")" = "[100,250,25,400]" ] && [ "$(sent ".records[1].findings")" = "$VERIFY_FOUND" ] && ! grep -qE "\"result\":|sess-|assistant" "$STUB_DIR/dispatched"'
new_case
all_ok; limit_reply 1 "$LIMIT_TEXT"; on_models claude-build-1
chain 270
ok "a usage limit is still told from a whole session, naming its session" \
  '[ "$RC" = "$LIMIT_EXIT" ] && grep -qF "$LIMIT_TEXT" <<<"$OUTPUT" && grep -qF -- "--resume sess-1" <<<"$OUTPUT"'
new_case
jq -n '{type:"result",subtype:"error_during_execution",is_error:true,result:"API Error: 529 overloaded",session_id:"sess-1"}' > "$STUB_DIR/reply-1.json"
on_models claude-build-1
chain 270
ok "and so is an error the reply reports" '[ "$RC" = 1 ] && grep -q "claude reported an error (error_during_execution) — API Error: 529" <<<"$OUTPUT"'
new_case
all_ok
jq -n --arg r "$(ready)" '[{type:"result",subtype:"success",is_error:false,result:"still working",session_id:"sess-1"},
  {type:"result",subtype:"success",is_error:false,result:$r,session_id:"sess-1"}]' > "$STUB_DIR/reply-1.json"
chain 270
ok "of two result messages in a session, the last is the one read" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ]'

# SCENARIO: A chain run's records belong together
echo "Every record of one chain run carries one identifier, and no other run's:"
GAFFER_VERSION=$(jq -r .version "$HERE/../plugin/.claude-plugin/plugin.json")
# one_run — a whole chain run whose sessions report their Claude Code versions.
one_run() {
  local n
  new_case
  all_counted
  on_models m m m m
  for n in 1 2 3 4; do printf '2.1.30%s' "$n" > "$STUB_DIR/version-$n"; done
  chain 270
}
one_run
first=$(sent "[.records[].chainRunId] | unique")
ok "the four records of a run carry one version 4 UUID" \
  '[ "$RC" = 0 ] && jq -e "length == 1 and (.[0] | strings | test(\"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$\"))" <<<"$first" >/dev/null && [ "$(sent "[.records[] | select(has(\"chainRunId\"))] | length")" = 4 ]'
ok "each names the Claude Code version its own stage ran on" '[ "$(sent "[.records[].claudeCodeVersion]")" = "[\"2.1.301\",\"2.1.302\",\"2.1.303\",\"2.1.304\"]" ]'
ok "and the gaffer version" '[ "$(sent "[.records[].gafferVersion]")" = "$(jq -n -c --arg v "$GAFFER_VERSION" "[\$v, \$v, \$v, \$v]")" ]'
one_run
second=$(sent "[.records[].chainRunId] | unique")
ok "the next run carries another, on every record" '[ "$(jq length <<<"$second")" = 1 ] && [ "$second" != "[null]" ] && [ "$second" != "$first" ]'
new_case
all_ok; all_costs; reply 2 "$(failed 'suite red')"; on_models m; printf '2.1.301' > "$STUB_DIR/version-1"
chain 270
ok "a stopped run sends nothing, since no pull request was raised" '[ "$(dispatches)" = 0 ]'
new_case
all_ok; all_costs; reply 4 "$(failed 'push refused')"; on_models m m m; printf '2.1.301' > "$STUB_DIR/version-1"
chain 270
ok "a run that stops after raise-pr gives its records one identifier too" \
  '[ "$RC" = 1 ] && [ "$(sent "[(.records | length), ([.records[].chainRunId] | unique | length), all(.records[]; has(\"chainRunId\"))]")" = "[4,1,true]" ]'
ok "and a stage that reported no version keeps its record, without one" \
  '[ "$(sent "[.records[] | has(\"claudeCodeVersion\")]")" = "[true,false,false,false]" ]'

echo "Counts a verdict does not give are unknown, and change nothing else:"
new_case
all_ok; all_costs
reply 4 "$(counted "$(pre_reviewed)" '"three"')"
chain 270
ok "exits 0 as before, the closing line unchanged" '[ "$RC" = 0 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
ok "the verdict with no counts, and the one with unreadable ones, are recorded without any" \
  '[ "$(sent "[.records[1, 3] | has(\"findings\")]")" = "[false,false]" ]'

echo "A record whose finding entries are dropped is sent, and the run says so:"
new_case
all_counted
reply 2 "$(counted "$(verified)" "$(jq -c '. + {items: [{kind: "style"}]}' <<<"$VERIFY_FOUND")")"; costs 2 2000 2.50
chain 270
ok "the run is done, and the record is sent without the entries" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 1 ] && [ "$(sent ".records[1] | has(\"items\")")" = false ]'
ok "and the output says the Verify run's entries were dropped" \
  'grep -F Verify <<<"$OUTPUT" | grep -q "entries.*dropped\|dropped.*entries"'

echo "Records that cannot be kept are said so in one line, and change nothing:"
new_case
all_counted; touch "$STUB_DIR/gh-fail-dispatch"
chain 270
ok "exits 0, the closing line naming the pull request" '[ "$RC" = 0 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
ok "one line says the records were not kept, with GitHub's reason" \
  '[ "$(grep -c "not kept" <<<"$OUTPUT")" = 1 ] && grep -q "^chain: .*not kept.*gaffer-record.yml not found on the default branch" <<<"$OUTPUT"'
ok "and nothing is written to the description" 'untouched'

echo "The Raise PR record carries the pull request's title, as GitHub holds it:"
new_case
all_ok; all_costs
reply 3 '{"schema": 1, "outcome": "raised", "pr": "https://github.com/o/r/pull/9", "title": "From the verdict"}'; costs 3 300 0.25
chain 270
ok "on that record alone, from the one lookup of the pull request, never from the verdict" \
  '[ "$RC" = 0 ] && [ "$(sent "[.records[].title]")" = "[null,null,\"Count the lines\",null]" ] && [ "$(grep -c "^pr|view|" "$STUB_DIR/gh-log")" = 1 ]'
ok "and the shipment has no title of its own" '[ "$(sent keys)" = "[\"pr\",\"records\",\"repo\",\"schema\"]" ]'
new_case
all_ok; all_costs
jq -rjn '"a\u2028b\u202ec\td" + ("x" * 300)' > "$STUB_DIR/pr-title"
chain 270
ok "cleaned and cut to 256 characters, in a bundle that passes the shape check" \
  '[ "$RC" = 0 ] && [ "$(sent ".records[2].title | [.[0:7], length]")" = "[\"a b c d\",256]" ] && bash "$HERE/../stats/pr-record.sh" check "$STUB_DIR/dispatched" >/dev/null'

echo "Where main names a stats repository, the records go there, as schema 2:"
new_case
all_counted
printf '{"stats": {"repo": "o/r-stats"}}\n' > "$STUB_DIR/main-settings"
chain 270
ok "exits 0, the closing line naming the pull request" '[ "$RC" = 0 ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
ok "one dispatch, to the stats repository's gaffer-record.yml, and none to origin's" \
  '[ "$(dispatches)" = 1 ] && grep -q "^workflow|run|gaffer-record.yml|--repo|o/r-stats|-f|pr=9|-f|record=" "$STUB_DIR/gh-log"'
ok "a schema 2 bundle naming origin's repository and the pull request, which passes the shape check" \
  '[ "$(sent "[.schema, .repo, .pr]")" = "[2,\"o/r\",9]" ] && bash "$HERE/../stats/pr-record.sh" check "$STUB_DIR/dispatched" >/dev/null'
ok "where no reply shows a model, each stage's record names the model and effort it was configured with" \
  '[ "$(sent "[.records[] | \"\\(.run) \\(.model) \\(.effort)\"]")" = "[\"Build $DEFAULT_BUILD\",\"Verify $DEFAULT_VERIFY\",\"Raise PR $DEFAULT_RAISE_PR\",\"Pre-review $DEFAULT_PRE_REVIEW\"]" ]'
ok "no record carries a variant" '[ "$(sent "[.records[] | has(\"variant\")] | unique")" = "[false]" ]'
ok "and carries the cost and counts as before" \
  '[ "$(sent "[.records[].cost.total_cost_usd * 100]")" = "[100,250,25,400]" ] && [ "$(sent ".records[1].findings")" = "$VERIFY_FOUND" ]'
ok "one line says where they went" 'grep -qx "chain: sent the records of https://github.com/o/r/pull/9 to o/r-stats." <<<"$OUTPUT"'
new_case
all_counted
printf '{"clone": "~/x"}\n' > "$STUB_DIR/main-settings"
chain 270
ok "main's settings with no stats entry: no dispatch, to origin or anywhere, and nothing written to the description" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && untouched'
ok "and one line says so" \
  'grep -qx "chain: main.s .gaffer/chain.json names no stats repository, so no records were sent." <<<"$OUTPUT" && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'
new_case
all_counted
rm "$STUB_DIR/main-settings"
chain 270
ok "no settings file on main: no dispatch, and the same line" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && grep -qx "chain: main.s .gaffer/chain.json names no stats repository, so no records were sent." <<<"$OUTPUT"'
for entry in '{"stats": {}}' '{"stats": "o/r-stats"}' '{"stats": {"repo": "not a repo"}}'; do
  new_case
  all_counted
  printf '%s\n' "$entry" > "$STUB_DIR/main-settings"
  chain 270
  ok "a stats entry naming no repository, $entry: no dispatch, and one line giving the reason" \
    '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && [ "$(grep -c "not kept" <<<"$OUTPUT")" = 1 ] && grep -q "^chain: .*not kept.*pr-record: main.s .gaffer/chain.json in o/r" <<<"$OUTPUT" && untouched'
done
new_case
all_counted
printf '{"stats": {"repo": "o/r-stats"}}\n' > "$STUB_DIR/main-settings"
CHAIN_MODEL=test-model chain 270
ok "the records name the model a stage ran on, an override included" \
  '[ "$(sent "[.records[].model] | unique")" = "[\"test-model\"]" ]'
new_case
all_counted
printf '{"stats": {"repo": "o/r-stats"}}\n' > "$STUB_DIR/main-settings"
CHAIN_MODEL="claude+opus" chain 270
ok "a model name a schema 2 record cannot hold: no dispatch, and one line naming it" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && grep -q "^chain: .*not kept.*model and effort could not be made: pr-record: .claude+opus. is not a model name" <<<"$OUTPUT"'
new_case
all_counted
touch "$STUB_DIR/gh-fail-settings"
chain 270
ok "main's settings that cannot be read: no dispatch, one line giving gh's reason, and the run's outcome unchanged" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && [ "$(grep -c "not kept" <<<"$OUTPUT")" = 1 ] && grep -q "^chain: .*not kept.*HTTP 502" <<<"$OUTPUT" && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ] && untouched'
new_case
all_counted
printf '{"stats": {"repo": "o/r-stats"}}\n' > "$STUB_DIR/main-settings"
touch "$STUB_DIR/gh-fail-dispatch"
chain 270
ok "a dispatch the stats repository refuses: one line saying so, and the outcome unchanged" \
  '[ "$RC" = 0 ] && [ "$(grep -c "not kept" <<<"$OUTPUT")" = 1 ] && grep -q "^chain: .*not kept.*o/r-stats" <<<"$OUTPUT" && [ "$(dispatches)" = 1 ] && ! grep -q "^workflow|run|.*|--repo|o/r|" "$STUB_DIR/gh-log"'

# SCENARIO: Chain fails before a pull request exists
echo "A chain that stops before a pull request exists sends nothing, and says so:"
new_case
reply 1 "$(ready)"; costs 1 1000 1.00
reply 2 $'Suite red.\n'"$(failed 'suite red')"; costs 2 2000 2.50
chain 270
ok "the closing lines are unchanged and still last" '[ "$RC" = 1 ] && closing | head -n 1 | grep -qxF "chain: FAILED at [2/4] verify — suite red" && last_line | grep -qF "claude --resume sess-2"'
ok "nothing reached GitHub" '[ "$(gh_calls)" = 0 ]'
ok "one line says no records were sent" \
  'grep -qx "chain: raise-pr handed over no pull request, so no records were sent." <<<"$OUTPUT"'
new_case
reply 1 "$(ready)"; reply 2 "$(verified)"; reply 3 "$(failed 'gh pr create failed')"; costs 1 1000 1.00; costs 2 2000 2.50; costs 3 300 0.25
chain 270
ok "a raise-pr failure is treated the same: nothing sent, and said so" \
  '[ "$RC" = 1 ] && [ "$(gh_calls)" = 0 ] && grep -qx "chain: raise-pr handed over no pull request, so no records were sent." <<<"$OUTPUT" && closing | head -n 1 | grep -qF "FAILED at [3/4] raise-pr"'
new_case
echo 30 > "$STUB_DIR/sleep-1"
CHAIN_STAGE_TIMEOUT=1 chain 270
ok "a stage that stalled sends nothing either" '[ "$RC" = 1 ] && [ "$(gh_calls)" = 0 ] && grep -qx "chain: raise-pr handed over no pull request, so no records were sent." <<<"$OUTPUT" && closing | grep -q stalled'
new_case
reply 1 "$(failed 'issue unbuildable as written')"; costs 1 500 0.50
chain 270
ok "a first stage that fails sends nothing, and says so" '[ "$RC" = 1 ] && [ "$(gh_calls)" = 0 ] && grep -qx "chain: raise-pr handed over no pull request, so no records were sent." <<<"$OUTPUT"'
new_case
printf 'dirty\n' > "$REPO/x"
chain 270
ok "a run refused before any stage says nothing of records and makes no gh call" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && [ "$(gh_calls)" = 0 ] && ! grep -q "records" <<<"$OUTPUT"'

echo "A chain that fails at the pre-review still sends the draft's record:"
new_case
all_counted
reply 4 $'Suite red after the fix.\n'"$(failed 'suite red after fixing finding 2')"; costs 4 4000 4.00
chain 270
ok "the run still fails at the pre-review, its closing lines last" '[ "$RC" = 1 ] && closing | head -n 1 | grep -qxF "chain: FAILED at [4/4] pre-review — suite red after fixing finding 2" && last_line | grep -qF "claude --resume sess-4"'
ok "a record for every stage that ran, the failed pre-review's counts unknown" \
  '[ "$(dispatches)" = 1 ] && [ "$(sent "[.records[].run]")" = "[\"Build\",\"Verify\",\"Raise PR\",\"Pre-review\"]" ] && [ "$(sent ".records[3] | has(\"findings\")")" = false ] && untouched'
# SCENARIO: a failed stage is visible
ok "the pre-review's record says it failed and gives the stage's reason, and the others succeeded" \
  '[ "$(sent "[.records[] | [.outcome, .reason]]")" = "[[\"succeeded\",null],[\"succeeded\",null],[\"succeeded\",null],[\"failed\",\"suite red after fixing finding 2\"]]" ]'
new_case
all_counted
reply 4 "$(failed '')"; costs 4 4000 4.00
chain 270
ok "a failure whose verdict gave no reason is recorded as failed with none" \
  '[ "$RC" = 1 ] && [ "$(sent ".records[3] | [.outcome, has(\"reason\")]")" = "[\"failed\",false]" ]'
new_case
all_counted
reply 4 "$(failed $'one\n\ttwo \xe2\x80\xae three '"$(head -c 400 /dev/zero | tr '\0' x)")"; costs 4 4000 4.00
chain 270
ok "a reason is kept on one line and cut to a bounded length, whatever the verdict held" \
  '[ "$(sent ".records[3].reason | length")" = 200 ] && ! grep -q "‮" "$STUB_DIR/dispatched" && bash "$HERE/../stats/pr-record.sh" check "$STUB_DIR/dispatched" >/dev/null'
new_case
all_counted
jq -n '{type:"result",subtype:"error_during_execution",is_error:true,result:"API Error: 529 overloaded LEAKCHECK",session_id:"sess-4"}' > "$STUB_DIR/reply-4.json"
chain 270
ok "a stage that errored with no verdict is recorded as failed, with no reason and none of its text" \
  '[ "$RC" = 1 ] && [ "$(sent ".records[3] | [.outcome, has(\"reason\")]")" = "[\"failed\",false]" ] && ! grep -q LEAKCHECK "$STUB_DIR/dispatched"'
new_case
all_counted
reply 4 '{"schema": 1, "outcome": "pre-reviewed", "pr": "https://github.com/o/r/pull/10"}'; costs 4 4000 4.00
chain 270
ok "a pre-review naming another pull request fails, and no record is sent" \
  '[ "$RC" = 1 ] && [ "$(dispatches)" = 0 ] && untouched && closing | head -n 1 | grep -qF "FAILED at [4/4] pre-review"'
ok "and the output says the records were not kept" 'grep -q "^chain: .*not kept" <<<"$OUTPUT"'

# The URL is a model's, and the dispatch goes out under the user's account, so it is made only for
# the pull request confirmed as this run's: on origin's repository, and the checked-out branch's.
echo "Records are sent only for the pull request confirmed as the checked-out branch's on origin:"
foreign() {
  reply 3 '{"schema": 1, "outcome": "raised", "pr": "https://github.com/other/repo/pull/9"}'; costs 3 300 0.25
  reply 4 '{"schema": 1, "outcome": "pre-reviewed", "pr": "https://github.com/other/repo/pull/9"}'; costs 4 4000 4.00
}
new_case
all_ok; all_costs; foreign
chain 270
ok "a pull request on another repository than origin's gets no dispatch, and no pull request call at all" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && ! grep -q "^pr|" "$STUB_DIR/gh-log" && [ "$(last_line)" = "chain: done — https://github.com/other/repo/pull/9" ]'
ok "and the output says why the records were not kept" \
  'grep -q "^chain: .*not kept.*not on origin.s repository, o/r" <<<"$OUTPUT"'
new_case
all_ok; all_costs; printf 'https://github.com/o/r/pull/8\n' > "$STUB_DIR/branch-pr"
chain 270
ok "a pull request that is not the checked-out branch's gets no dispatch" \
  '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && grep -q "^pr|view|main|--repo|o/r|--json|url" "$STUB_DIR/gh-log" && grep -q "^chain: .*not kept.*https://github.com/o/r/pull/8" <<<"$OUTPUT"'
new_case
all_ok; all_costs; rm "$STUB_DIR/branch-pr"
chain 270
ok "a branch gh finds no pull request for gets no dispatch" '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && grep -q "^chain: .*not kept.*found no pull request" <<<"$OUTPUT"'
new_case
all_ok; all_costs; git -C "$REPO" remote remove origin
chain 270
ok "a checkout with no origin gets no dispatch, and no gh call" '[ "$RC" = 0 ] && [ "$(gh_calls)" = 0 ] && grep -q "^chain: .*not kept.*no origin remote" <<<"$OUTPUT"'
new_case
all_ok; all_costs; git -C "$REPO" remote set-url origin https://example.invalid/o/r.git
chain 270
ok "an origin that is not on GitHub gets no dispatch, and no gh call" '[ "$RC" = 0 ] && [ "$(gh_calls)" = 0 ] && grep -q "^chain: .*not kept.*not a GitHub repository" <<<"$OUTPUT"'
new_case
all_ok; all_costs; rm "$STUB_DIR/repo"
chain 270
ok "an origin gh cannot look up gets no dispatch" '[ "$RC" = 0 ] && [ "$(dispatches)" = 0 ] && grep -q "^chain: .*not kept.*could not look up origin" <<<"$OUTPUT"'
new_case
all_ok; all_costs; git -C "$REPO" remote set-url origin git@github.com:old-owner/old-name.git
chain 270
ok "an origin URL from before a rename is followed to the repository's current name" \
  '[ "$RC" = 0 ] && grep -q "^repo|view|old-owner/old-name|" "$STUB_DIR/gh-log" && [ "$(dispatches)" = 1 ] && grep -q "^workflow|run|gaffer-record.yml|--repo|o/stats|" "$STUB_DIR/gh-log"'
new_case
all_ok; all_costs; printf 'O/R\n' > "$STUB_DIR/repo"
chain 270
ok "the repository's name is compared without regard to case" '[ "$RC" = 0 ] && [ "$(dispatches)" = 1 ]'
# SCENARIO: an aliased origin is treated as the GitHub repository it stands for
new_case
all_ok; all_costs; git -C "$REPO" remote set-url origin git@github-work:o/r.git
chain 270
ok "an origin reached through an SSH host alias for GitHub gets its dispatch, as an ordinary GitHub origin does" \
  '[ "$RC" = 0 ] && grep -q "^repo|view|o/r|" "$STUB_DIR/gh-log" && [ "$(dispatches)" = 1 ]'
new_case
all_ok; all_costs; git -C "$REPO" remote set-url origin git@elsewhere:o/r.git
chain 270
ok "an alias that ssh does not map to GitHub gets no dispatch, and no gh call" \
  '[ "$RC" = 0 ] && [ "$(gh_calls)" = 0 ] && grep -q "^chain: .*not kept.*not a GitHub repository" <<<"$OUTPUT"'

# SCENARIO: The chain's records use GitHub's spelling
new_case
all_ok; all_costs
printf 'Own/Repo\n' > "$STUB_DIR/repo"
printf 'https://github.com/Own/Repo/pull/7\n' > "$STUB_DIR/branch-pr"
git -C "$REPO" remote set-url origin https://github.com/own/repo.git
reply 3 '{"schema": 1, "outcome": "raised", "pr": "https://github.com/own/repo/pull/7"}'; costs 3 300 0.25
reply 4 '{"schema": 1, "outcome": "pre-reviewed", "pr": "https://github.com/own/repo/pull/7"}'; costs 4 4000 4.00
chain 270
ok "the bundle names the repository as GitHub does, not as the verdict's URL spells it" \
  '[ "$RC" = 0 ] && [ "$(sent "[.repo, .pr]")" = "[\"Own/Repo\",7]" ]'

echo "A dry run touches nothing on GitHub:"
new_case
chain --dry-run 270
ok "no gh call is made" '[ "$RC" = 0 ] && [ "$(gh_calls)" = 0 ]'

echo "A run can be stacked on a branch other than main:"
# SCENARIO: an issue is stacked on an open pull request's branch
new_case
all_ok
cat > "$STUB_DIR/act-1" <<'ACT'
git checkout -q -b feature/12-b
git config branch.feature/12-b.gafferBase feature/11-a
ACT
chain --base feature/11-a 12
ok "the build stage is given the base, and the later stages run as ever" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && prompt_is 1 "/gaffer:build 12 --base feature/11-a" && prompt_is 2 "/gaffer:verify" && prompt_is 3 "/gaffer:raise-pr --draft 12" && prompt_is 4 "/gaffer:pre-review"'
# SCENARIO: a stack two deep
new_case
cat > "$STUB_DIR/act-1" <<'ACT'
git checkout -q -b feature/11-a
git commit -q --allow-empty -m "Refs #11: the parent's work"
git update-ref refs/remotes/origin/feature/11-a HEAD
git checkout -q -b feature/12-b
git commit -q --allow-empty -m "Refs #12: the middle work"
git update-ref refs/remotes/origin/feature/12-b HEAD
git checkout -q -b feature/13-c
git config branch.feature/13-c.gafferBase feature/12-b
git commit -q --allow-empty -m "Refs #13: the new work"
git branch -q -f feature/12-b feature/11-a
ACT
reply 1 "$(failed 'suite red')"
chain --base feature/12-b 13
ok "a branch stacked two deep is built on the branch below it" 'prompt_is 1 "/gaffer:build 13 --base feature/12-b"'
ok "and a stopped run counts only what it holds over that branch" '[ "$RC" = 1 ] && grep -qF "feature/13-c holds 1 commit(s) over feature/12-b" <<<"$OUTPUT" && grep -qF "the new work" <<<"$OUTPUT" && ! grep -qE "the (parent.s|middle) work" <<<"$OUTPUT"'
# SCENARIO: the base is not on origin
new_case
reply 1 "$(failed 'base branch feature/9-gone not found on origin')"
before="$(repo_state)"
chain --base feature/9-gone 12
ok "the run stops at the build stage, naming the missing base, the repository unchanged" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && prompt_is 1 "/gaffer:build 12 --base feature/9-gone" && closing | grep -qF "chain: FAILED at [1/4] build — base branch feature/9-gone not found on origin" && [ "$(repo_state)" = "$before" ]'
ok "… and a run stopped on main counts over main, not the base it was given" 'grep -qF "chain: main holds no commits over main." <<<"$OUTPUT"'
new_case
cat > "$STUB_DIR/act-1" <<'ACT'
git branch -q feature/11-a main
git checkout -q -b feature/12-b
git config branch.feature/12-b.gafferBase feature/11-a
ACT
reply 1 "$(failed 'suite red')"
chain --base feature/11-a 12
ok "a recorded base origin's copy of which is not here is not counted over main instead" '[ "$RC" = 1 ] && grep -qF "the commits feature/12-b holds over feature/11-a could not be read" <<<"$OUTPUT"'
new_case
all_ok
cat > "$STUB_DIR/act-1" <<'ACT'
git checkout -q -b feature/11-a
git commit -q --allow-empty -m "Refs #11: the parent's work"
git update-ref refs/remotes/origin/feature/11-a HEAD
git checkout -q -b feature/12-b
git commit -q --allow-empty -m "Refs #12: the new work"
ACT
chain --base feature/11-a 12
ok "a build that records no base stops the run before any later stage" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -F "chain: FAILED at [1/4] build" | grep -qF "feature/11-a"'
ok "… and the stopped run still counts over the base it was given" 'grep -qF "feature/12-b holds 1 commit(s) over feature/11-a" <<<"$OUTPUT" && ! grep -qE "the parent.s work" <<<"$OUTPUT"'
new_case
all_ok
cat > "$STUB_DIR/act-1" <<'ACT'
git update-ref refs/remotes/origin/feature/9-other HEAD
git checkout -q -b feature/12-b
git config branch.feature/12-b.gafferBase feature/9-other
git commit -q --allow-empty -m "Refs #12: the new work"
ACT
chain --base feature/11-a 12
ok "a build that records another base stops the run, counted over the base it recorded" '[ "$RC" = 1 ] && [ "$(calls)" = 1 ] && closing | grep -qF "feature/12-b does not record feature/11-a as its base" && grep -qF "feature/12-b holds 1 commit(s) over feature/9-other" <<<"$OUTPUT"'
new_case
all_ok
chain --base main 270
ok "--base main runs as no --base" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build 270"'
chain --dry-run --base main 270
ok "… and its dry run names no base" '[ "$RC" = 0 ] && ! grep -qF -- "--base" <<<"$OUTPUT"'
new_case
before="$(repo_state)"
chain --dry-run --base feature/11-a 12
ok "the dry run shows the base the run would build on" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qF "1. build: /gaffer:build 12 --base feature/11-a (m-build, high)" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
for bad in '' '--dry-run' '-x' 'two words' $'two\nwords'; do
  new_case
  chain --base "$bad" 270
  ok "--base '$bad' names no branch: usage, no stage started" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q "usage:.*--base <branch>" <<<"$OUTPUT"'
done
new_case
chain --base
ok "--base with no value exits 1 with usage" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q "usage:.*--base <branch>" <<<"$OUTPUT"'

echo "The stack setting builds on the author's open pull requests:"
# open_pr <number> <head> <base> [jq overrides] — a pull request GitHub lists, open, ready and the
# author's own unless overridden.
open_pr() {
  local f="$STUB_DIR/prs.json"
  [ -f "$f" ] || echo '[]' > "$f"
  jq --argjson n "$1" --arg h "$2" --arg b "$3" \
    ". += [{number: \$n, url: \"https://github.com/o/r/pull/\\(\$n)\", state: \"OPEN\", headRefName: \$h, baseRefName: \$b,
      isDraft: false, isCrossRepository: false, author: {login: \"maintainer\"}, closingIssuesReferences: [], body: \"Why.\"} + (${4:-{\}})]" \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}
# builds_on <base> — the build stage leaves the issue's branch, recording <base> and the commit of
# it the branch was made from, with one commit of its own.
builds_on() {
  cat > "$STUB_DIR/act-1" <<ACT
git update-ref refs/remotes/origin/$1 HEAD
git checkout -q -b feature/13-c
git config branch.feature/13-c.gafferBase $1
git config branch.feature/13-c.gafferBaseCommit "\$(git rev-parse HEAD)"
git commit -q --allow-empty -m "Refs #13: the new work"
ACT
}
pr_lists() { grep -c '^pr|list|' "$STUB_DIR/gh-log" 2>/dev/null || true; }
posts() { cat "$STUB_DIR/stack-posts" 2>/dev/null; }

for bad in '"true"' '1' 'null' '{}'; do
  new_case
  settings "{\"stack\": $bad}"
  chain 13
  ok "stack: $bad is refused before anything runs" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -q "refused.*stack is not true or false" <<<"$OUTPUT"'
  chain --dry-run 13
  ok "… and by a dry run too" '[ "$RC" = 78 ]'
done

new_case
all_ok
settings '{"stack": false}'
open_pr 22 feature/12-b main
chain 13
ok "stack: false chooses no base from the open pull requests" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build 13" && [ "$(pr_lists)" = 0 ]'

# SCENARIO: a hand run stacks on the open pull request
new_case
all_ok
settings '{"stack": true}'
open_pr 21 feature/11-a main
open_pr 22 feature/12-b feature/11-a
# The pull request raise-pr opens, a draft until pre-review marks it ready.
open_pr 9 feature/13-c feature/12-b '{isDraft: true}'
builds_on feature/12-b
cat > "$STUB_DIR/act-4" <<'ACT'
jq 'map(if .number == 9 then .isDraft = false else . end)' "$STUB_DIR/prs.json" > "$STUB_DIR/prs.tmp" && mv "$STUB_DIR/prs.tmp" "$STUB_DIR/prs.json"
ACT
chain 13
ok "the build stage is given the top pull request's branch as its base" '[ "$RC" = 0 ] && [ "$(calls)" = 4 ] && prompt_is 1 "/gaffer:build 13 --base feature/12-b"'
ok "the finished pull request is linked onto the stack below it" '[ "$(posts)" = "repos/o/r/stacks {\"pull_requests\":[21,22,9]}" ]'
ok "and the run still ends on its pull request" '[ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'

new_case
all_ok
settings '{"stack": true}'
chain 13
ok "stack: true with no open pull request builds on main" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build 13"'

new_case
all_ok
settings '{"stack": true}'
open_pr 22 feature/12-b main
chain --base main 13
ok "--base main overrides the setting" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build 13" && [ "$(pr_lists)" = 0 ]'
new_case
all_ok
settings '{"stack": true}'
open_pr 22 feature/12-b main
builds_on feature/11-a
chain --base feature/11-a 13
ok "--base <branch> overrides it too" '[ "$RC" = 0 ] && prompt_is 1 "/gaffer:build 13 --base feature/11-a"'

new_case
all_ok
settings '{"stack": true}'
touch "$STUB_DIR/gh-fail-pr-list"
before="$(repo_state)"
chain 13
ok "open pull requests that cannot be read stop the run before any stage" '[ "$RC" != 0 ] && [ "$(calls)" = 0 ] && grep -q "refused.*open pull requests" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'
chain --dry-run 13
ok "… and a dry run says so" '[ "$RC" != 0 ] && grep -q "refused.*open pull requests" <<<"$OUTPUT"'

new_case
settings '{"stack": true}'
open_pr 22 feature/12-b main
chain --dry-run 13
ok "the dry run shows the base the setting picks" '[ "$RC" = 0 ] && [ "$(calls)" = 0 ] && grep -qxF "  base: feature/12-b" <<<"$OUTPUT" && grep -qF "1. build: /gaffer:build 13 --base feature/12-b" <<<"$OUTPUT"'
settings '{"stack": false}'
chain --dry-run 13
ok "… and main without it" 'grep -qxF "  base: main" <<<"$OUTPUT"'

new_case
all_ok
open_pr 22 feature/12-b main '{state: "MERGED"}'
open_pr 9 feature/13-c main '{isDraft: true}'
builds_on feature/12-b
chain --base feature/12-b 13
ok "a base that merged during the run ends it with the rebase commands, the pull request last" '[ "$RC" = 0 ] && grep -qF "git rebase --onto origin/main" <<<"$OUTPUT" && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ] && [ -z "$(posts)" ]'

new_case
all_ok
open_pr 22 feature/12-b main
open_pr 9 feature/13-c feature/12-b
builds_on feature/12-b
touch "$STUB_DIR/gh-fail-stacks"
chain --base feature/12-b 13
ok "a stack that cannot be linked is a warning, and the run still succeeds" '[ "$RC" = 0 ] && grep -q "^chain: warning.*not linked as a GitHub stack.*404" <<<"$OUTPUT" && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'

new_case
all_ok
open_pr 22 feature/12-b main
open_pr 9 feature/13-c feature/12-b
builds_on feature/12-b
touch "$STUB_DIR/gh-fail-pr-list"
chain --base feature/12-b 13
ok "a base that cannot be settled is a warning, nothing is linked, and the run still succeeds" '[ "$RC" = 0 ] && grep -q "^chain: warning — settling .* failed" <<<"$OUTPUT" && [ -z "$(posts)" ] && [ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'

new_case
reply 1 "$(failed 'suite red')"
cat > "$STUB_DIR/act-1" <<'ACT'
git checkout -q -b feature/11-a
git commit -q --allow-empty -m "Refs #11: the parent's work"
git checkout -q -b feature/12-b
git config branch.feature/12-b.gafferBase feature/11-a
git config branch.feature/12-b.gafferBaseCommit "$(git rev-parse HEAD)"
git commit -q --allow-empty -m "Refs #12: the new work"
ACT
chain --base feature/11-a 12
ok "a stopped run counts over the recorded commit, the base branch gone" '[ "$RC" = 1 ] && grep -qF "feature/12-b holds 1 commit(s) over feature/11-a" <<<"$OUTPUT" && ! grep -qE "the parent.s work" <<<"$OUTPUT"'

echo "A run can start from a stage, or run one alone:"
# on_branch — the case repo on a finished issue branch, one commit over main.
on_branch() { git -C "$REPO" checkout -q -b feature/270-x && git -C "$REPO" commit -q --allow-empty -m "Refs #270: the work"; }
# has_pr [jq object] — GitHub lists the branch's pull request, open and at the branch's commit
# unless the object says otherwise.
has_pr() { local more=${1-}; [ -n "$more" ] || more='{}'; open_pr 9 feature/270-x main "{headRefOid: \"$(git -C "$REPO" rev-parse HEAD)\"} + $more"; }
# opens_pr <n> — call n leaves the branch's pull request on GitHub, as raise-pr does.
opens_pr() {
  cat > "$STUB_DIR/act-$1" <<'ACT'
jq -n --arg h "$(git rev-parse HEAD)" '[{number: 9, url: "https://github.com/o/r/pull/9", state: "OPEN", headRefName: "feature/270-x", headRefOid: $h, baseRefName: "main", isDraft: true, isCrossRepository: false}]' > "$STUB_DIR/prs.json"
ACT
}
no_records() { printf '{}\n' > "$STUB_DIR/main-settings"; }
prompts() { sed -n 's/^-p|\([^|]*\)|.*/\1/p' "$STUB_DIR/log" 2>/dev/null | paste -sd,; }
# refused <what the reason says> — the run stopped before any stage, changing nothing, here or on GitHub.
refused() { [ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -qE "^chain: refused — .*($1).*no stage was started" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ] && [ "$(gh_writes)" = 0 ] && [ "$(dispatches)" = 0 ]; }

# SCENARIO: Run one stage alone
new_case
on_branch; has_pr
reply 1 "$(counted "$(verified)" "$VERIFY_FOUND")"; costs 1 2000 2.50
before="$(repo_state)"
chain --only verify
ok "--only verify runs verify and nothing else" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:verify" ] && [ "$(repo_state)" = "$before" ]'
ok "its record is kept under the branch's pull request" '[ "$(dispatches)" = 1 ] && [ "$(sent "[.pr] + [.records[].run]")" = "[9,\"Verify\"]" ] && [ "$(sent ".records[0].findings")" = "$VERIFY_FOUND" ]'
ok "the closing line names the branch verify passed" '[ "$(last_line)" = "chain: done — feature/270-x" ]'

# SCENARIO: Carry on from a stage
new_case
on_branch; opens_pr 2
reply 1 "$(verified)"; reply 2 "$(raised)"; reply 3 "$(pre_reviewed)"
chain --from verify
ok "--from verify runs verify, raise-pr and pre-review in order, and no build" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:verify,/gaffer:raise-pr --draft,/gaffer:pre-review" ]'
ok "the records of all three are kept" '[ "$(dispatches)" = 1 ] && [ "$(sent "[.pr] + [.records[].run]")" = "[9,\"Verify\",\"Raise PR\",\"Pre-review\"]" ]'
ok "and the closing line names the pull request" '[ "$(last_line)" = "chain: done — https://github.com/o/r/pull/9" ]'

new_case
on_branch; opens_pr 1
reply 1 "$(raised)"; reply 2 "$(pre_reviewed)"
chain --from raise-pr
ok "--from raise-pr runs raise-pr and pre-review" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:raise-pr --draft,/gaffer:pre-review" ]'
ok "each on the model and effort it has in a full run" 'default_flags 1 "$DEFAULT_RAISE_PR" && default_flags 2 "$DEFAULT_PRE_REVIEW"'

new_case
on_branch; has_pr
reply 1 "$(pre_reviewed)"
chain --from pre-review
ok "--from pre-review runs the pre-review alone, on the branch's pull request" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:pre-review" ] && [ "$(sent "[.pr] + [.records[].run]")" = "[9,\"Pre-review\"]" ]'

new_case
on_branch; opens_pr 1
reply 1 "$(raised)"
chain --only raise-pr
ok "--only raise-pr stops after raise-pr" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:raise-pr --draft" ] && [ "$(sent "[.records[].run]")" = "[\"Raise PR\"]" ]'

new_case
no_records
reply 1 "$(ready)"
chain --only build 270
ok "--only build runs build alone from main, in a repository that keeps no records" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:build 270" ] && grep -qF "names no stats repository" <<<"$OUTPUT"'

new_case
all_ok
chain --from build 270
ok "--from build is the full run" '[ "$RC" = 0 ] && [ "$(prompts)" = "/gaffer:build 270,/gaffer:verify,/gaffer:raise-pr --draft 270,/gaffer:pre-review" ] && [ "$(pr_lists)" = 0 ]'

mkdir -p "$SB/limits"
cat > "$SB/limits/timeout" <<STUB
#!/usr/bin/env bash
echo "\$2" >> "\$STUB_DIR/limits"
exec $(command -v timeout) "\$@"
STUB
chmod +x "$SB/limits/timeout"
new_case
on_branch; opens_pr 2
reply 1 "$(verified)"; reply 2 "$(raised)"; reply 3 "$(pre_reviewed)"
OUTPUT="$(cd "$REPO" && PATH="$SB/limits:$SB/bin:$PATH" bash "$CHAIN" --from verify </dev/null 2>&1)"; RC=$?
ok "each stage of a partial run has the time limit it has in a full run" '[ "$RC" = 0 ] && [ "$(paste -sd, "$STUB_DIR/limits")" = "7200,1800,7200" ]'

echo "A partial run that cannot work is refused before any stage:"
for unknown in "--from deploy" "--only review-pr" "--only Verify"; do
  new_case
  on_branch
  before="$(repo_state)"
  chain $unknown
  ok "$unknown names no stage" 'refused "no such stage"'
  chain --dry-run $unknown
  ok "… and the dry run refuses it too" 'refused "no such stage"'
done
new_case
on_branch
before="$(repo_state)"
chain --from verify --only verify
ok "--from and --only together are refused" 'refused "--from and --only"'
chain --dry-run --from verify --only verify
ok "… and by the dry run" 'refused "--from and --only"'
for given in "--from verify 270" "--only pre-review 270" "--from raise-pr --base feature/11-a" "--only verify --base main" "--from pre-review --base feature/11-a 270"; do
  new_case
  on_branch
  before="$(repo_state)"
  chain $given
  ok "$given: a start after build takes neither an issue nor --base" 'refused "takes no issue|takes no --base"'
  chain --dry-run $given
  ok "… and the dry run refuses it too" 'refused "takes no issue|takes no --base"'
done
for stage in "--only build" "--from build"; do
  new_case
  before="$(repo_state)"
  chain $stage
  ok "$stage with no issue is refused" 'refused "needs an issue"'
  chain --dry-run $stage
  ok "… and by the dry run" 'refused "needs an issue"'
done
for option in --from --only; do
  new_case
  chain $option
  ok "$option with no stage exits 1 with usage" '[ "$RC" = 1 ] && [ "$(calls)" = 0 ] && grep -q "usage:.*$option <stage>" <<<"$OUTPUT"'
done

for start in "--from verify" "--only raise-pr"; do
  new_case
  before="$(repo_state)"
  chain $start
  ok "$start with main checked out is refused" 'refused "main is checked out"'
  new_case
  on_branch; touch "$REPO/stray.txt"
  before="$(repo_state)"
  chain $start
  ok "$start over uncommitted changes is refused" 'refused "working tree is not clean"'
done
new_case
on_branch; git -C "$REPO" checkout -q --detach
before="$(repo_state)"
chain --from verify
ok "a detached HEAD is no branch to start on" 'refused "no branch is checked out"'

for start in "--from pre-review" "--only pre-review"; do
  new_case
  on_branch; no_records
  before="$(repo_state)"
  chain $start
  ok "$start with no open pull request is refused, whether or not records are kept" 'refused "no open pull request"'
  new_case
  on_branch; has_pr; git -C "$REPO" commit -q --allow-empty -m "not pushed"
  before="$(repo_state)"
  chain $start
  ok "$start with commits the pull request does not hold is refused" 'refused "different commits"'
done

for start in "--from verify" "--from raise-pr" "--only raise-pr"; do
  new_case
  on_branch; has_pr
  before="$(repo_state)"
  chain $start
  ok "$start on a branch that already has an open pull request is refused" 'refused "already has an open pull request"'
  new_case
  on_branch; no_records; has_pr
  before="$(repo_state)"
  chain $start
  ok "… and where the repository keeps no records" 'refused "already has an open pull request"'
done
for not_this in '{isCrossRepository: true}' '{state: "MERGED"}' '{headRefName: "feature/271-y"}'; do
  new_case
  on_branch; has_pr "$not_this"; no_records
  reply 1 "$(raised)"
  chain --only raise-pr
  ok "a pull request that is not the branch's open one does not stop raise-pr: $not_this" '[ "$RC" = 0 ] && [ "$(calls)" = 1 ]'
done

# SCENARIO: A run that would log nothing is refused
new_case
on_branch
before="$(repo_state)"
chain --only verify
ok "no stage starts, and the run is said to need an open pull request for its record" 'refused "record.*open pull request|open pull request.*record"'
new_case
before="$(repo_state)"
chain --only build 270
ok "build alone is refused in a repository that keeps records, since it opens no pull request" 'refused "record.*pull request|pull request.*record"'
new_case
on_branch; no_records
reply 1 "$(verified)"
chain --only verify
ok "a repository that keeps no records is not refused for having no pull request" '[ "$RC" = 0 ] && [ "$(calls)" = 1 ] && [ "$(dispatches)" = 0 ] && grep -qF "names no stats repository" <<<"$OUTPUT"'

echo "A partial run is refused where GitHub cannot be read:"
new_case
on_branch; has_pr; touch "$STUB_DIR/gh-fail-settings"
before="$(repo_state)"
chain --only verify
ok "main's settings unreadable: the reason says so" 'refused "keeps records could not be read.*HTTP 502"'
new_case
on_branch; touch "$STUB_DIR/gh-fail-pr-list"
before="$(repo_state)"
chain --only verify
ok "the pull requests unreadable: the reason says so" 'refused "has an open pull request could not be read.*HTTP 502"'
new_case
on_branch; rm "$STUB_DIR/repo"
before="$(repo_state)"
chain --from verify
ok "origin's repository unreadable: the reason says what could not be read" 'refused "keeps records.*open pull request.*could not be read"'
new_case
on_branch; git -C "$REPO" remote remove origin
before="$(repo_state)"
chain --from verify
ok "… as with no origin at all" 'refused "keeps records.*open pull request.*could not be read"'
new_case
touch "$STUB_DIR/gh-fail-settings"
before="$(repo_state)"
chain --only build 270
ok "build alone too" 'refused "keeps records could not be read"'

echo "A partial run keeps the record of every stage that started, under the branch's pull request:"
new_case
on_branch; has_pr
reply 1 "$(failed 'suite red')"; costs 1 2000 2.50
chain --only verify
ok "a failed stage's record is kept" '[ "$RC" = 1 ] && closing | head -n 1 | grep -qxF "chain: FAILED at [2/4] verify — suite red" && [ "$(sent "[.pr] + [.records[] | .run, .outcome]")" = "[9,\"Verify\",\"failed\"]" ]'
new_case
on_branch; opens_pr 2
reply 1 "$(verified)"; reply 2 "$(failed 'could not link the issue')"
chain --from verify
ok "raise-pr failing after it opened the pull request: both records are kept under it" '[ "$RC" = 1 ] && [ "$(sent "[.pr] + [.records[].run]")" = "[9,\"Verify\",\"Raise PR\"]" ]'
new_case
on_branch
reply 1 "$(failed 'suite red')"
chain --from verify
ok "with no pull request by the end, nothing is sent, and said so" '[ "$RC" = 1 ] && [ "$(dispatches)" = 0 ] && grep -qF "has no open pull request, so no records were sent" <<<"$OUTPUT"'
new_case
on_branch; has_pr
reply 1 '{"schema": 1, "outcome": "pre-reviewed", "pr": "https://github.com/o/r/pull/10"}'
chain --only pre-review
ok "a pre-review naming another pull request fails, its record kept under the branch's own" '[ "$RC" = 1 ] && closing | head -n 1 | grep -qF "FAILED at [4/4] pre-review" && [ "$(sent "[.pr, .records[0].outcome]")" = "[9,\"failed\"]" ]'
new_case
on_branch; opens_pr 1
reply 1 '{"schema": 1, "outcome": "raised", "pr": "https://github.com/o/r/pull/10"}'
chain --only raise-pr
ok "a raise-pr naming another pull request still has its record kept under the branch's own" '[ "$RC" = 0 ] && [ "$(sent "[.pr] + [.records[].run]")" = "[9,\"Raise PR\"]" ]'
new_case
on_branch
printf 'touch "$STUB_DIR/gh-fail-pr-list"\n' > "$STUB_DIR/act-1"
reply 1 "$(failed 'suite red')"
chain --from verify
ok "the pull requests unreadable at the end: the records are said to be lost, and why, and the outcome stands" '[ "$RC" = 1 ] && [ "$(dispatches)" = 0 ] && grep -qE "records were not kept.*could not be read.*HTTP 502" <<<"$OUTPUT" && closing | head -n 1 | grep -qxF "chain: FAILED at [2/4] verify — suite red"'

echo "A partial run after build is on the base the branch records, whatever the stack setting says:"
# stacked — the case repo on feature/270-x, recording feature/12-b as its base.
stacked() {
  git -C "$REPO" checkout -q -b feature/12-b
  git -C "$REPO" update-ref refs/remotes/origin/feature/12-b HEAD
  git -C "$REPO" checkout -q -b feature/270-x
  git -C "$REPO" config branch.feature/270-x.gafferBase feature/12-b
  git -C "$REPO" config branch.feature/270-x.gafferBaseCommit "$(git -C "$REPO" rev-parse HEAD)"
  git -C "$REPO" commit -q --allow-empty -m "Refs #270: the work"
}
for stack in true false; do
  new_case
  settings "{\"stack\": $stack}"
  stacked
  open_pr 22 feature/12-b main
  open_pr 40 feature/99-z main
  has_pr '{baseRefName: "feature/12-b", isDraft: true}'
  cat > "$STUB_DIR/act-1" <<'ACT'
jq 'map(if .number == 9 then .isDraft = false else . end)' "$STUB_DIR/prs.json" > "$STUB_DIR/prs.tmp" && mv "$STUB_DIR/prs.tmp" "$STUB_DIR/prs.json"
ACT
  reply 1 "$(pre_reviewed)"
  chain --from pre-review
  ok "stack $stack: a succeeded pre-review finishes the stack, on the recorded base" '[ "$RC" = 0 ] && [ "$(posts)" = "repos/o/r/stacks {\"pull_requests\":[22,9]}" ]'
done
new_case
settings '{"stack": true}'
stacked
open_pr 40 feature/99-z main
has_pr '{baseRefName: "feature/12-b"}'
reply 1 "$(failed 'suite red')"
chain --only verify
ok "a stopped partial run counts over the recorded base" '[ "$RC" = 1 ] && grep -qF "feature/270-x holds 1 commit(s) over feature/12-b" <<<"$OUTPUT"'
new_case
stacked
open_pr 22 feature/12-b main
has_pr '{baseRefName: "feature/12-b"}'
reply 1 "$(verified)"
chain --only verify
ok "a run that stops before pre-review finishes no stack" '[ "$RC" = 0 ] && [ -z "$(posts)" ]'

echo "A run that includes raise-pr is refused on a branch with nothing to raise, where records are kept:"
for start in "--from verify" "--from raise-pr" "--only raise-pr"; do
  new_case
  git -C "$REPO" checkout -q -b feature/270-x
  before="$(repo_state)"
  chain $start
  ok "$start with no commits over main is refused" 'refused "no commits over main"'
done
new_case
stacked
git -C "$REPO" reset -q --hard HEAD~1
before="$(repo_state)"
chain --from verify
ok "… counted over the base a stacked branch records" 'refused "no commits over feature/12-b"'
new_case
settings '{"stack": true}'
on_branch
open_pr 40 feature/99-z main
has_pr
reply 1 "$(pre_reviewed)"
chain --from pre-review
ok "a branch that records no base is given none from the open pull requests" '[ "$RC" = 0 ] && [ -z "$(posts)" ]'
new_case
settings '{"stack": true}'
on_branch
open_pr 40 feature/99-z main
has_pr
reply 1 "$(failed 'suite red')"
chain --only verify
ok "… and is counted over main" '[ "$RC" = 1 ] && grep -qF "feature/270-x holds 1 commit(s) over main" <<<"$OUTPUT"'

echo "A run that starts after build reads main's committed settings, never the branch's copy:"
new_case
on_branch; no_records
settings '{"skip_permissions": true, "stages": {"verify": {"model": "m-branch"}}}'
reply 1 "$(verified)"
chain --only verify
ok "the branch's rows and skip_permissions are not read" '[ "$RC" = 0 ] && default_flags 1 "$DEFAULT_VERIFY" && ! grep -qF -- "--dangerously-skip-permissions|" "$STUB_DIR/log"'
chain --dry-run --only verify
ok "… and the dry run names main's copy" '[ "$RC" = 0 ] && grep -qF "(m-verify, high)" <<<"$OUTPUT" && grep -qF "settings: main'"'"'s .gaffer/chain.json, over " <<<"$OUTPUT"'
new_case
on_branch; no_records
git -C "$REPO" rm -q -r .gaffer && git -C "$REPO" commit -q -m "drop settings"
reply 1 "$(verified)"
chain --only verify
ok "main's file is read where the branch has dropped it" '[ "$RC" = 0 ] && default_flags 1 "$DEFAULT_VERIFY"'
new_case
git -C "$REPO" rm -q -r .gaffer && git -C "$REPO" commit -q -m "no settings"
on_branch; no_records
settings '{"stages": {"verify": {"model": "m-branch"}}}'
reply 1 "$(verified)"
chain --only verify
ok "a file only the branch holds is not read" '[ "$RC" = 0 ] && chain_flags 1 verify'
new_case
git -C "$REPO" rm -q --cached -r .gaffer && echo '.gaffer/' > "$REPO/.gitignore" && git -C "$REPO" add .gitignore && git -C "$REPO" commit -q -m "ignore settings"
on_branch; no_records
reply 1 "$(verified)"
chain --only verify
ok "a file git ignores is read from the working tree" '[ "$RC" = 0 ] && default_flags 1 "$DEFAULT_VERIFY"'
new_case
on_branch; git -C "$REPO" branch -q -D main
before="$(repo_state)"
chain --only verify
ok "with committed settings and no local main to read them from, the run is refused" '[ "$RC" = 78 ] && [ "$(calls)" = 0 ] && grep -qF "no local main" <<<"$OUTPUT" && [ "$(repo_state)" = "$before" ]'

echo "Listing a partial run shows its stages only, and checks nothing:"
listed() { grep -oE "^  [0-9]\. [a-z-]+" <<<"$OUTPUT" | tr -d ' ' | paste -sd,; }
new_case
touch "$REPO/stray.txt"
before="$(repo_state)"
chain --dry-run --from verify
ok "--from verify lists verify onwards, over main and a dirty tree, with no gh call" '[ "$RC" = 0 ] && [ "$(listed)" = "2.verify,3.raise-pr,4.pre-review" ] && [ "$(calls)" = 0 ] && [ "$(gh_calls)" = 0 ] && [ "$(repo_state)" = "$before" ]'
ok "and names each stage's model and effort" 'grep -qF "3. raise-pr: /gaffer:raise-pr --draft (m-raise, medium)" <<<"$OUTPUT"'
chain --dry-run --only raise-pr
ok "--only lists the one stage" '[ "$RC" = 0 ] && [ "$(listed)" = "3.raise-pr" ] && [ "$(gh_calls)" = 0 ]'
chain --dry-run --only build 270
ok "build alone too, with no check of records" '[ "$RC" = 0 ] && [ "$(listed)" = "1.build" ] && [ "$(gh_calls)" = 0 ]'
new_case
settings '{"stack": true}'
open_pr 22 feature/12-b main
chain --dry-run --from verify
ok "a listing after build picks no base from the open pull requests, whatever stack says" '[ "$RC" = 0 ] && [ "$(gh_calls)" = 0 ] && grep -qxF "  base: the one the branch records, or main" <<<"$OUTPUT"'
new_case
settings '{"stages": {"verify": {"effort": "hgih"}}}'
chain --dry-run --only pre-review
ok "bad settings are refused by a partial listing too" '[ "$RC" = 78 ]'

echo ""
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
