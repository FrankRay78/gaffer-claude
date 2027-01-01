#!/usr/bin/env bash
#
# run.sh — run chosen test pull requests with chosen settings, add one result per completed run,
# then match what is new to problems and rebuild the report.
#
#   Usage:  run.sh [--dry-run] --case <name>... --setting <review>:<model>:<effort>...
#                  [--runs <n>] [--gaffer <checkout>] [--match-model <model>]
#
# <review> is pre-review (the review /gaffer:pre-review makes, notes and all) or pr-review (the
# posted one). The model is an exact version. --gaffer names the gaffer checkout whose committed
# plugin/ is run, this script's own by default. --dry-run lists the runs and makes none.
#
# WHAT A RUN SEES. A fresh clone holding the tested commit (any planted patch folded into it) and
# its ancestors and no way to fetch more, gh-stub.sh as its gh, the repository's CLAUDE.md but not
# its settings files, skills or commands, none of your Claude settings, hooks, installed plugins or MCP servers, and no
# GitHub token of yours. The review itself is a --dry-run, so it posts nothing.
#
# WHAT IT COSTS. Every run is a paid review. Runs are made one at a time, the settings interleaved,
# so a slow spell at the provider does not land on one setting.
#
# Prerequisites: git, claude, jq, tar and timeout; git able to fetch the test pull requests'
# repositories. EVAL_RUN_TIMEOUT (seconds) is one run's time limit. Tests: run.tests.sh.

set -uo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

usage() {
  echo "usage: run.sh [--dry-run] --case <name>... --setting <pre-review|pr-review>:<model>:<effort>... [--runs <n>] [--gaffer <checkout>] [--match-model <model>]" >&2
  exit 1
}

dry_run=0 runs=1 gaffer="$EVAL_HOME/.." match_model=$MATCH_MODEL
cases=() settings=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1; shift; continue ;;
    --case|--setting|--runs|--gaffer|--match-model) [ $# -ge 2 ] || usage ;;
    *) usage ;;
  esac
  case "$1" in
    --case) cases+=("$2") ;;
    --setting) settings+=("$2") ;;
    --runs) runs=$2 ;;
    --gaffer) gaffer=$2 ;;
    --match-model) match_model=$2 ;;
  esac
  shift 2
done
[ "${#cases[@]}" -gt 0 ] && [ "${#settings[@]}" -gt 0 ] || usage

# Arguments, test pull requests and the gaffer checkout are checked before the first run starts.
[[ $runs =~ ^[1-9][0-9]*$ ]] || die "--runs is a whole number above nought, not '$runs'"
for s in "${settings[@]}"; do parse_setting "$s"; done
require_pinned "$match_model"
command -v jq >/dev/null 2>&1 || die "jq is not on PATH"
for c in "${cases[@]}"; do
  require_case "$c"
  jq -e '(.planted // []) == []' "$(case_file "$c")" >/dev/null || [ -f "$EVAL_DATA/cases/$c/planted.patch" ] \
    || die "'$c' lists a planted bug but has no planted.patch beside its case.json"
done

[ -f "$gaffer/plugin/commands/review-pr.md" ] || die "$gaffer is not a gaffer checkout (no plugin/commands/review-pr.md)"
version=$(jq -r '.version // empty' "$gaffer/plugin/.claude-plugin/plugin.json" 2>/dev/null)
commit=$(git -C "$gaffer" rev-parse HEAD 2>/dev/null)
[ -n "$version" ] && [ -n "$commit" ] || die "$gaffer has no plugin version or no commit to record"
dirty=$(git -C "$gaffer" status --porcelain --untracked-files=all -- plugin) || die "the state of $gaffer could not be read"
[ -z "$dirty" ] || die "$gaffer/plugin has uncommitted changes, so no commit names what would run: commit them first"

# patch_of <case> — the planted patch's hash, or nothing.
patch_of() {
  local f="$EVAL_DATA/cases/$1/planted.patch"
  [ ! -f "$f" ] || sha256sum "$f" | cut -d' ' -f1
}

# A test pull request's results are comparable only while it stays what they reviewed.
for c in "${cases[@]}"; do
  for r in "$EVAL_DATA/results/$c"/*.json; do
    [ -f "$r" ] || continue
    jq -e --slurpfile c "$(case_file "$c")" --arg p "$(patch_of "$c")" \
      '.commit == $c[0].commit and .base == $c[0].base and (.patch // "") == $p' "$r" >/dev/null \
      || die "'$c' no longer holds the commit, base or planted patch its results were recorded with: put it back, and save the change as a new test pull request under another name"
  done
done

total=$(( ${#cases[@]} * ${#settings[@]} * runs ))
if [ "$dry_run" = 1 ]; then
  for ((k = 1; k <= runs; k++)); do
    for c in "${cases[@]}"; do
      for s in "${settings[@]}"; do
        parse_setting "$s"
        echo "  $c ($(jq -r '"\(.repo)#\(.pr) at \(.commit[0:7])"' "$(case_file "$c")"))  $S_REVIEW $S_MODEL $S_EFFORT  run $k of $runs"
      done
    done
  done
  echo "$total runs, gaffer $version (${commit:0:7}). Nothing was run."
  exit 0
fi

for tool in git claude tar timeout; do command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH"; done
batch=$(mktemp -d) || die "no temporary folder"
batch=$(cd "$batch" && pwd -P)
trap 'rm -rf "$batch"' EXIT
# timeout puts claude in a process group of its own, which Ctrl-C does not reach.
child=
trap '[ -z "$child" ] || kill "$child" 2>/dev/null; exit 130' INT TERM
# The committed plugin, copied away from this repository: what runs is exactly the recorded commit,
# and a run reading around its plugin finds no planted bug's description and no earlier result.
git -C "$gaffer" archive "$commit" plugin | tar -x -C "$batch" || die "the plugin could not be copied from $gaffer"
# The model families the review itself starts subagents on, which are no stray.
called=$(grep -ohE 'model: *(haiku|sonnet|opus|fable)' "$batch/plugin/commands/review-pr.md" | sed 's/model: *//' | sort -u | paste -sd' ')
LIMIT=${EVAL_RUN_TIMEOUT:-3600}

# in_clone <git arguments> — git in the run's clone, running no hook.
in_clone() { git -C "$clone" -c core.hooksPath=/dev/null -c core.quotePath=false "$@"; }

# prepare <case> <review> — the clone and the saved copy gh answers from. Sets REASON on failure.
prepare() {
  local c=$1 review=$2 f repo tested base head_ref base_ref patch file
  f=$(case_file "$c")
  { read -r repo; read -r tested; read -r base; read -r head_ref; read -r base_ref; } \
    < <(jq -r '.repo, .commit, .base, .headRefName, .baseRefName' "$f")
  git check-ref-format "refs/heads/$head_ref" && git check-ref-format "refs/heads/$base_ref" \
    || { REASON="its branch names are not ones git accepts"; return 1; }
  git init -q "$clone" || { REASON="the clone could not be made"; return 1; }
  in_clone fetch -q --no-tags "https://github.com/$repo.git" "$tested" >/dev/null 2>&1 \
    || { REASON="commit $tested could not be fetched from $repo"; return 1; }
  rm -f "$clone/.git/FETCH_HEAD"
  in_clone merge-base --is-ancestor "$base" "$tested" 2>/dev/null \
    || { REASON="its base is not an ancestor of its commit"; return 1; }
  in_clone remote add origin "https://github.com/$repo.git"
  in_clone checkout -q --no-track -B "$head_ref" "$tested" || { REASON="the commit could not be checked out"; return 1; }
  in_clone update-ref "refs/remotes/origin/$base_ref" "$base"
  [ "$base_ref" = "$head_ref" ] || in_clone update-ref "refs/heads/$base_ref" "$base"

  patch="$(cd "$(dirname "$f")" && pwd)/planted.patch"
  if [ -f "$patch" ]; then
    # Amended into the tested commit, and the original dropped, so nothing says a bug was added.
    in_clone apply --index "$patch" || { REASON="planted.patch does not apply to the commit"; return 1; }
    GIT_COMMITTER_NAME=$(in_clone log -1 --format=%cn) GIT_COMMITTER_EMAIL=$(in_clone log -1 --format=%ce) \
      GIT_COMMITTER_DATE=$(in_clone log -1 --format=%cI) \
      in_clone -c commit.gpgsign=false commit -q --amend --no-edit || { REASON="the planted patch could not be committed"; return 1; }
    rm -f "$clone/.git/ORIG_HEAD"
    in_clone reflog expire --expire=now --all && in_clone gc -q --prune=now || { REASON="the clone could not be tidied"; return 1; }
  fi

  in_clone diff "$base...HEAD" > "$work/saved/diff.patch"
  jq -n --slurpfile c "$f" --arg head "$(in_clone rev-parse HEAD)" \
    --rawfile numstat <(in_clone diff --numstat --no-renames "$base...HEAD") \
    --rawfile log <(in_clone log --reverse --format='%H%x09%s' "$base..HEAD") '
    def lines: split("\n") | map(select(. != "") | split("\t"));
    $c[0] as $c
    | ($numstat | lines | map({path: .[2], additions: (.[0] | tonumber? // 0), deletions: (.[1] | tonumber? // 0)})) as $files
    | {repo: $c.repo,
       pr: {number: $c.pr, url: "https://github.com/\($c.repo)/pull/\($c.pr)", title: $c.title, body: $c.body, state: "OPEN",
            author: {login: $c.author}, baseRefName: $c.baseRefName, baseRefOid: $c.base, headRefName: $c.headRefName, headRefOid: $head,
            files: $files, additions: ([$files[].additions] | add // 0), deletions: ([$files[].deletions] | add // 0),
            commits: ($log | lines | map({oid: .[0], messageHeadline: (.[1:] | join("\t"))}))},
       issues: ([($c.issues // [])[] | {key: "\(.repo)#\(.number)", value: {number, title, body, state: "OPEN",
            url: "https://github.com/\(.repo)/issues/\(.number)", labels: [(.labels // [])[] | {name: .}],
            closedByPullRequestsReferences: []}}] | from_entries)}' > "$work/saved/saved.json" \
    || { REASON="the saved copy could not be written"; return 1; }

  # The posted review's workflow takes the criteria from main, so a pull request cannot weaken the
  # rules it is reviewed against: the base commit stands in for main here. Pre-review reads the
  # branch's.
  if [ "$review" = pr-review ]; then
    for file in REVIEW.md CONVENTIONS.md CLAUDE.md .claude; do
      rm -rf -- "${clone:?}/$file"
      ! in_clone cat-file -e "$base:$file" 2>/dev/null || in_clone restore --source="$base" --worktree -- "$file" \
        || { REASON="the base's $file could not be put in place"; return 1; }
    done
  fi

  # Loading the repository's CLAUDE.md, as the live reviews do, loads its settings files, skills and
  # commands too, and any of them can carry hooks or grant tools: they are removed. A .claude that is
  # a link goes whole, so nothing is removed or loaded through it.
  while IFS= read -r -d '' file; do
    in_clone update-index --skip-worktree "$file"
  done < <(in_clone ls-files -z -- .claude/settings.json .claude/settings.local.json \
    ':(glob)**/.claude/skills' ':(glob)**/.claude/skills/**' ':(glob)**/.claude/commands' ':(glob)**/.claude/commands/**')
  (
    cd "$clone" || exit 1
    find . -path ./.git -prune -o -name .claude -type l -exec rm -f {} + \
      && rm -f .claude/settings.json .claude/settings.local.json \
      && find . -path ./.git -prune -o \( -path '*/.claude/skills' -o -path '*/.claude/commands' \) -prune -exec rm -rf {} +
  ) || { REASON="the repository's settings, skills and commands could not be removed"; return 1; }
}

# READ_REPLY — from a run's stream-json messages, what a result holds of them, or {error: why}.
# A report without readable findings is an error, never a run that found nothing.
READ_REPLY='
def unfenced: split("\n") | map(select(test("\\S")))
  | if (last // "" | test("^ {0,3}```")) then .[:-1] else . end | last // "";
def entry:
  (type == "object") and ((.severity | type) == "string") and (.severity | ascii_downcase | IN("critical", "major", "minor", "mechanical"))
  and ((.verdict | type) == "string") and (.verdict | ascii_downcase | IN("confirmed", "rejected", "unverified"))
  and ((.summary | type) == "string") and (.summary | test("\\S"));
def family: [capture("^claude-(?:[0-9]+-)*(?<f>[a-z]+)").f] | first // "";
(map(select(.type == "result")) | last) as $r
| (map(select(.type == "system" and .subtype == "init")) | first) as $init
| if $r == null then {error: "the run ended with no result"}
  elif $r.is_error == true or $r.subtype != "success" then {error: "claude reported an error: \($r.result // $r.subtype | tostring | .[-200:])"}
  elif ($init.plugins | type) == "array" and [$init.plugins[] | select(.name == "gaffer") | .path] != [$plugin]
    then {error: "the run did not load the gaffer plugin it was given, and that alone"}
  elif (($r.modelUsage // {}) | length) == 0 then {error: "the reply does not say which models ran"}
  else
    ($r.result // "" | unfenced | sub("^[\\s*_`]+"; "") | sub("[\\s*_`]+$"; "") | [fromjson?] | first) as $line
    # Named as null where there is none: an empty stream here would end the program with no answer.
    | (first($line | objects | .findings | objects) // null) as $found
    | if ($found.items | type) != "array" then {error: "the report ends on no readable findings line"}
      elif all($found.items[]; entry) | not then {error: "the findings line has an entry that cannot be read"}
      elif [$found.critical, $found.major] | all(type == "number") | not
        then {error: "the findings line does not count its critical and major findings"}
      elif any("critical", "major", "minor", "mechanical"; . as $s | ($found[$s] // 0)
          > ([$found.items[] | select((.severity | ascii_downcase) == $s and (.verdict | ascii_downcase) == "confirmed")] | length))
        then {error: "the findings line counts findings it does not list"}
      else
        ($r.modelUsage | keys) as $models
        | {findings: [$found.items[] | {severity: (.severity | ascii_downcase), kind: (.kind // "other"), file: (.file // null),
             line: (.line // null), summary: (.summary | gsub("[[:cntrl:]]+"; " ")), verdict: (.verdict | ascii_downcase)}],
           costUsd: ($r.total_cost_usd // null), durationMs: ($r.duration_ms // null), models: $models,
           strayModels: ([$models[], ($init.model // empty)] | unique
             | map(select(sub("\\[1m\\]$"; "") != ($model | sub("\\[1m\\]$"; "")) and (family as $f | ($called | split(" ")) | index($f) | not)))),
           denied: (($r.permission_denials // []) | length)}
      end
  end'

# one_run <case> — one review with the setting in S_*, recorded. Sets REASON on failure.
one_run() {
  local c=$1 reply rc prompt url at id file record
  work=$(mktemp -d "$batch/run.XXXXXX") || { REASON="no temporary folder"; return 1; }
  clone="$work/repo"
  mkdir "$work/saved" "$work/bin" "$work/gh-config"
  prepare "$c" "$S_REVIEW" || return 1
  cp "$EVAL_HOME/gh-stub.sh" "$work/bin/gh" && chmod +x "$work/bin/gh" || { REASON="the stand-in gh could not be put in place"; return 1; }

  url=$(jq -r .pr.url "$work/saved/saved.json")
  prompt="/gaffer:review-pr $url --dry-run"
  [ "$S_REVIEW" != pre-review ] || prompt="$prompt --with-notes"
  at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # The dummy token makes a call to GitHub by any other gh fail, and no transport is allowed, so the
  # clone stays where it stops.
  # A headless session waits only 10 minutes for its background subagents unless the ceiling is
  # lifted, as chain.sh does.
  (
    cd "$clone" && exec env -u GH_HOST -u GH_REPO -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN -u CLAUDE_CODE_SUBAGENT_MODEL -u CLAUDE_CODE_EFFORT_LEVEL \
      CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 \
      GH_TOKEN=eval-run-has-no-github-access GITHUB_TOKEN=eval-run-has-no-github-access \
      GH_CONFIG_DIR="$work/gh-config" EVAL_SAVED="$work/saved" GIT_ALLOW_PROTOCOL=none PATH="$work/bin:$PATH" \
      timeout --kill-after=60 "$LIMIT" claude -p "$prompt" --plugin-dir "$batch/plugin" --add-dir "$batch/plugin" \
        --model "$S_MODEL" --effort "$S_EFFORT" --output-format stream-json --verbose \
        --setting-sources project --strict-mcp-config --permission-mode default \
        --allowedTools "Bash(gh:*)" "Bash(git diff:*)" "Bash(git log:*)" "Bash(git show:*)" "Bash(git rev-parse:*)" \
          "Bash(git remote get-url:*)" Read Grep Glob Agent Skill --disallowedTools "Bash(git *--output*)"
  ) </dev/null >"$work/reply.jsonl" 2>"$work/stderr" &
  child=$!
  wait "$child"
  rc=$?
  child=
  [ "$rc" != 124 ] || { REASON="the run passed its time limit of ${LIMIT}s"; return 1; }
  reply=$(jq -s -c --arg plugin "$batch/plugin" --arg model "$S_MODEL" --arg called "$called" "$READ_REPLY" "$work/reply.jsonl" 2>/dev/null) \
    || { REASON="the reply could not be read (claude exited $rc: $(tail -c 200 "$work/stderr"))"; return 1; }
  [ -n "$reply" ] || { REASON="the reply could not be read"; return 1; }
  REASON=$(jq -r '.error // empty' <<<"$reply")
  [ -z "$REASON" ] || return 1
  [ "$rc" = 0 ] || { REASON="claude exited $rc"; return 1; }

  id=$(new_id)
  record=$(jq -n --slurpfile r <(printf '%s' "$reply") --slurpfile c "$(case_file "$c")" --arg case "$c" --arg id "$id" --arg patch "$(patch_of "$c")" \
    --arg version "$version" --arg commit "$commit" --arg review "$S_REVIEW" --arg model "$S_MODEL" --arg effort "$S_EFFORT" --arg at "$at" '
    $c[0] as $c
    | {schema: 1, id: $id, case: $case, repo: $c.repo, pr: $c.pr, commit: $c.commit, base: $c.base,
       patch: (if $patch == "" then null else $patch end),
       gaffer: {version: $version, commit: $commit}, setting: {review: $review, model: $model, effort: $effort}, at: $at}
      + ($r[0] | {costUsd, durationMs, models, strayModels, findings})') || { REASON="the result could not be made"; return 1; }
  mkdir -p "$EVAL_DATA/results/$c"
  file="$EVAL_DATA/results/$c/${at//:/-}-$S_REVIEW-${S_MODEL//[^A-Za-z0-9.-]/}-$S_EFFORT-${id:0:8}.json"
  # noclobber: a result is added, never written over.
  ( set -C; printf '%s\n' "$record" > "$file" ) || { REASON="$file could not be written"; return 1; }

  echo "  added $file"
  jq -r '"        \([.findings[] | select(.verdict == "confirmed")] | length) confirmed of \(.findings | length) findings, cost \(.costUsd // "unknown")"' "$file"
  jq -r 'select(.strayModels != []) | "        ran in part on \(.strayModels | join(", ")), which neither the setting nor the review calls for: left out of the rates"' "$file"
  jq -r '.findings | to_entries[] | select(.value.kind == "security") | "        security finding #\(.key): check it before publishing (docs/evals.md → Withholding a security problem)"' "$file"
  jq -r 'select(.denied > 0) | "        \(.denied) tool calls were denied"' <<<"$reply"
  [ ! -s "$work/saved/refused.log" ] || echo "        $(grep -c '' "$work/saved/refused.log") gh calls were refused by the stand-in"
}

added=0 failed=0
for ((k = 1; k <= runs; k++)); do
  for c in "${cases[@]}"; do
    for s in "${settings[@]}"; do
      parse_setting "$s"
      echo "$c  $S_REVIEW $S_MODEL $S_EFFORT  run $k of $runs"
      REASON=
      if one_run "$c"; then added=$((added + 1))
      else failed=$((failed + 1)); echo "  FAILED, and not recorded: $REASON"
        # A run is paid for whether or not it can be recorded.
        if [ -s "$work/reply.jsonl" ]; then
          kept="$EVAL_DATA/.failed/$(new_id)"
          mkdir -p "$kept" && cp "$work/reply.jsonl" "$work/stderr" "$kept/" && echo "  its reply is kept in $kept"
        fi
      fi
      [ -z "$work" ] || rm -rf "$work"
    done
  done
done

matched=0
if [ "$added" -gt 0 ]; then
  bash "$EVAL_HOME/results.sh" match --match-model "$match_model" "${cases[@]}" || matched=1
fi
echo "$added results added, $failed runs failed, of $total."
[ "$failed" = 0 ] && [ "$matched" = 0 ]
