# Logging eval runs

An eval run is gaffer run on old work, to compare the results by model, effort and version. Its records go to a stats repository of their own, `gaffer-claude-eval`, so they never mix with a live one's, and are made and kept as any other record is ([`chain.md`](chain.md) → *The record*). This page covers where eval runs happen and how they are logged, not how to define an eval or recreate old work.

**No eval runs until the live stats repository accepts records only from the source repositories it lists**, and its list matches no scratch repository ([`chain.md`](chain.md) → *Setting up a stats repository*). Without that, a scratch repository still naming it would add its records to the live figures.

## The eval repository

`gaffer-claude-eval` is an ordinary public stats repository. Create it as [`chain.md`](chain.md) → *Setting up a stats repository* describes, with the two workflows unchanged. The GitHub App and its two secrets are needed only for records a workflow sends, so an eval needs neither: the chain and the review script below send with your own `gh` login. Everything in the repository is an eval record, so no record is marked as one.

**Being public, it publishes what it is sent:** records, finding summaries, file paths and pull request titles are there for anyone to read. Run evals only on work where that is acceptable.

## A scratch repository

An eval runs in a scratch repository, **one for each original pull request, serving every run of it**. Name it `eval-<repository>-<number>`, with the original pull request's number, or the issue's where there was none: `eval-app-12` for pull request 12 of a repository named `app`. A record does not say what original work it came from, and some, such as a build's, name no commit, so the repository's name is what says which original was under test.

**Never delete a scratch repository and recreate it under the same name.** Its pull request numbers would restart, and new records would join the old runs' folders in the eval repository.

Set one up in this order:

1. Create it **private** and empty, and turn GitHub Actions off (*Settings → Actions → General → Disable actions*) **before anything is pushed to it**. Give it no secrets. On a public repository anyone can reply on a review thread, and a follow-up round reads the replies with permissions skipped.
2. Push the old work.
3. **Before its first run**, point `stats.repo` on `main` at the eval repository, since old work may still name a live one. It is set in `.gaffer/chain.json` ([`chain.md`](chain.md) → *The settings file*); add the file or the entry where there is none:

   ```json
   {
     "stats": { "repo": "octocat/gaffer-claude-eval" }
   }
   ```

## Running the chain

Any stage or the whole chain may run in a scratch repository, as in any other ([`chain.md`](chain.md)). Whole-chain runs start from the scratch repository's `main`. Single-stage runs are told apart by their pull request number, and by the commit where the record names one ([`chain.md`](chain.md) → *Starting from a stage*).

The chain sends its own records, once there is a pull request to keep them under: a run that stops before one is opened logs nothing.

## PR Review and follow-up reviews

With Actions off, no workflow reviews a pull request. Run PR Review and follow-up rounds headlessly yourself, in the scratch repository's checkout with the plugin loaded from your gaffer checkout, where skipping permissions is contained ([`chain.md`](chain.md) → *Permissions*), and record and send each one ([`chain.md`](chain.md) → *Recording a review run by hand*). The record names the gaffer checkout's commit, so have no uncommitted changes there.

Save this outside any scratch checkout, as `eval-review.sh`, and set `gaffer` to your checkout:

```bash
#!/usr/bin/env bash
# eval-review.sh <review-pr|review-followup> <pr number> <model> <effort> [--with-notes]
set -euo pipefail

command=$1 pr=$2 model=$3 effort=$4 notes=${5:-}
case $notes in ''|--with-notes) ;; *) echo "the fifth argument is --with-notes or nothing, not '$notes'" >&2; exit 1 ;; esac
gaffer=~/Repos/gaffer-claude
record_sh="$gaffer/stats/pr-record.sh"

repo=$(gh repo view "$(git remote get-url origin)" --json nameWithOwner --jq .nameWithOwner)
stats=$(bash "$record_sh" stats-repo "$repo")
[ "${stats##*/}" = gaffer-claude-eval ] \
  || { echo "main of $repo names '$stats' as its stats repository, not the eval repository" >&2; exit 1; }

# Your marked reviews on the pull request, as "<review id> <commit>", oldest first.
me=$(gh api user --jq .login)
export me
marked() {
  gh api --paginate "repos/$repo/pulls/$pr/reviews" \
    --jq '.[] | select(.user.login == $ENV.me and ((.body // "") | contains("<!-- review-pr -->")) and .state != "PENDING") | "\(.id) \(.commit_id)"'
}

work=$(mktemp -d)
echo "the reply, record and bundle are kept in $work"
before=$(marked)
at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 claude -p "/gaffer:$command https://github.com/$repo/pull/$pr $notes" \
  --plugin-dir "$gaffer/plugin" --add-dir "$gaffer/plugin" --model "$model" --effort "$effort" \
  --output-format json --verbose --dangerously-skip-permissions </dev/null >"$work/reply.json"

after=$(marked)
new=$(grep -vxF -f <(printf '%s\n' "$before") <<<"$after" | tail -n 1) \
  || { echo "no new review was posted, so nothing was recorded" >&2; exit 1; }
read -r review_id commit <<<"$new"

case $command in
  review-pr) run=(--run "PR Review") ;;
  review-followup) run=(--follow-up "$(wc -l <<<"$before")") ;;
esac

bash "$record_sh" make "${run[@]}" --result "$work/reply.json" --at "$at" --commit "$commit" \
  --findings-from-report --review-from-report "${notes:---without-notes}" \
  --model "$model" --effort "$effort" --review-id "$review_id" >"$work/record.json"
bash "$record_sh" bundle --repo "$repo" "$pr" "$work/record.json" >"$work/bundle.json"
bash "$record_sh" ship "$stats" "$work/bundle.json"
```

Then run it from the root of the scratch repository's checkout, on a clean `main`:

```bash
bash ~/eval-review.sh review-pr 1 <model> <effort>
bash ~/eval-review.sh review-followup 1 <model> <effort>
```

A follow-up round needs an earlier review on the pull request. It counts every review of yours there as an earlier round, whatever model posted it, so give each PR Review you will follow up its own pull request. The script skips permissions because a headless review cannot write its files without that; [`chain.md`](chain.md) → *Permissions* says what it exposes and where it is safe. `ship` only dispatches: the record is kept once the eval repository's *Gaffer Record* run succeeds.

## Reading what is logged

Compare evals from `out/records.jsonl` in the eval repository, and from nothing else there. It holds every run separately, one record to a line, with the `repo` and `pr` it came from and what the record holds, its `model`, `effort` and `gaffer` commit among them ([`chain.md`](chain.md) → *The record*). The CSV files in `out/` are not meant for evals: they are derived outputs for a repository sending its live stats.
