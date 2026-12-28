# Review trial procedure

How to measure a change to review-pr against `main` on a merged NetPace PR, before the change merges. The trial is tracked on an issue in this repository — the *tracking issue* below — which holds the arms, the pass rule and the results. It was first run for #23, whose results comment on #23, for NetPace PR 520, is the worked example.

### 0. Fixed for every run

Hold these constant across all arms, or the comparison is void:

- **Orchestrator model:** `--model opus` on every run. Arms differ only in what the plugin itself sets, such as arm C's specialist model.
- **Settings:** don't change `/effort`, `settings.json` or installed plugins between runs.
- **One run at a time.** review-pr makes a worktree named after the PR number, so two concurrent runs on the same PR collide.
- **Only the arm's plugin is loaded.** If the installed `gaffer` plugin is also enabled in the trial clone, disable it there for the trial — `{"enabledPlugins": {"gaffer@gaffer-claude": false}}` in the clone's `.claude/settings.local.json`, which NetPace ignores in git — then check on the first run that the commands came from the arm's directory and not the installed copy. The init message in the run's `--output-format stream-json` output, or `/plugin` interactively, shows which is loaded.

### 1. Arms

Each arm is a gaffer-claude worktree, detached at a fixed commit, its `plugin/` folder passed as `--plugin-dir`. Detaching keeps the arm still while its branch moves on, and lets the branch stay checked out in your own clone:

```bash
cd ~/Repos/gaffer-claude    # your gaffer-claude clone
git worktree add --detach ../gaffer-arm-A main
git worktree add --detach ../gaffer-arm-B <commit of the change under trial>
git worktree add --detach ../gaffer-arm-C <commit of a further variant, if any>
```

Record each arm's commit (`git -C ../gaffer-arm-X rev-parse --short HEAD`) in the results. Don't move an arm mid-trial; if it must change, re-run that arm's runs.

### 2. Find the PR's first-round state

For each NetPace PR under trial (the examples use PR 520, for #494):

```bash
# First-round head: the commit the first review-pr review was posted against
gh api repos/FrankRay78/NetPace/pulls/520/reviews \
  --jq '[.[] | select(.body | contains("<!-- review-pr -->"))] | min_by(.submitted_at) | .commit_id'

# The merge commit, to find the base
gh pr view 520 --repo FrankRay78/NetPace --json mergeCommit,body,title --jq '.mergeCommit.oid'
```

In a NetPace clone with full history, the base is where the branch left `main`:

```bash
BASE=$(git merge-base <first-round-head> <merge-commit>^1)
```

This holds for squash and merge-commit merges. For a rebase merge it doesn't; find the base from the PR's commit list instead.

Also record the real first-round counts by severity, from that first review's summary comment. That is the reference row.

### 3. Build the scratch repository (once per trial, with approval)

This creates a private repository and pushes to it, so it needs the maintainer's go-ahead. Nothing is pushed to NetPace.

```bash
gh repo create FrankRay78/gaffer-trial-netpace --private
cd <netpace-clone>
git remote add trial https://github.com/FrankRay78/gaffer-trial-netpace.git
git push trial $BASE:refs/heads/main <first-round-head>:refs/heads/trial/pr520
```

Then open the PR in the scratch repository. Use the original PR's title, and its body **as it stood at the first review**, not as GitHub holds it now: authors edit the body as the PR changes, and a later body describes code the first round never saw. GitHub keeps every version; take the latest one edited at or before the first review's `submitted_at`:

```bash
gh api graphql -f query='{repository(owner:"FrankRay78",name:"NetPace"){pullRequest(number:520){userContentEdits(first:50){nodes{editedAt diff}}}}}' \
  --jq '.data.repository.pullRequest.userContentEdits.nodes[] | "\(.editedAt)\n\(.diff)\n----"'
```

Drop any cost footer (from `<!-- pr-cost-footer -->` on), and put each `Closes #N` / `Refs #N` line in backticks with the full NetPace issue URL — `` `Closes https://github.com/FrankRay78/NetPace/issues/494` ``. The backticks stop GitHub linking the scratch PR to the real issue, so nothing lands on its timeline and merging a scratch PR by accident cannot close it; review-pr still reads the URL as text and loads the issue for intent. Check on the first run that it does. Never merge a scratch PR.

```bash
gh pr create --repo FrankRay78/gaffer-trial-netpace --base main --head trial/pr520 \
  --title "<original title>" --body-file <rewritten body file>
```

Record the scratch PR number. For a second PR in the same scratch repository, don't move its `main`: push that PR's base to its own branch (`base/pr<N>`) and open the PR against it, then check the trial clone out at that branch before each of its runs, so review-pr reads the rules as they stood at that base.

### 4. The trial clone

Runs happen in a local clone of the scratch repository, checked out at `main` (the base). review-pr reads `REVIEW.md` and `CONVENTIONS.md` from the root of the repository it runs in, so this gives every run NetPace's rules as they stood at the base.

```bash
git clone https://github.com/FrankRay78/gaffer-trial-netpace.git ~/Repos/gaffer-trial-netpace
```

Check the clone is clean, and that `.claude/scratch/review-pr-<N>` doesn't exist before each run.

### 5. One run

```bash
cd ~/Repos/gaffer-trial-netpace
claude -p "/gaffer:review-pr <scratch-PR> --dry-run" \
  --plugin-dir ~/Repos/gaffer-arm-X/plugin \
  --model opus \
  --output-format stream-json --verbose \
  --allowedTools "Bash(gh:*)" "Bash(git:*)" "Bash(rtk gh:*)" "Bash(rtk git:*)" Read Grep Glob Agent \
  > ~/trial-results/pr520-X-<run>.jsonl
```

`stream-json` rather than `json`: its last line is the same `result` event `json` prints, and the lines before it show which plugin loaded, the tool calls, and how many verifiers ran.

Headless runs need permission for `gh`, `git`, Read, Grep, Glob and Agent, granted with `--allowedTools`, the same for every arm. review-pr never runs the PR's code. Two things in the environment change what that list must hold:

- **A hook that rewrites commands.** If a `PreToolUse` hook rewrites `git …` to another command (such as `rtk git …`), the permission check sees the rewritten command, so allow that form too, as above. Without it the PR worktree is refused and review-pr reads the PR through `git show` instead of a checkout, which voids the run.
- **An untrusted workspace.** Until the trial clone has been trusted interactively, Claude ignores the `permissions.allow` entries in its committed `.claude/settings.json` and says so on stderr. Leave it untrusted: the runs then depend only on `--allowedTools`.

After the first run, check stderr, and that the `result` event's `permission_denials` is empty. A run with a denial on the fetch or the worktree is void; re-run it.

From the `result` event, record `total_cost_usd` and `duration_ms` (confirmed on the first run of the PR 520 trial). Its `result` field holds the printed review: save it alongside. Count the verifier subagents from the `Agent` tool calls.

Then remove any leftover worktree: `git worktree remove --force .claude/scratch/review-pr-<N>` if it exists.

### 6. Runs per arm

At least 2 runs per arm. Interleave arms (A1, B1, A2, B2, …) rather than running one arm back to back, so a provider slowdown doesn't land on one arm.

Start with A against B on one PR. If B fails, stop and report. Add further arms and PRs only where the result is still in doubt and the saving at stake is worth the runs: the #23 trial stopped after one PR, because its saving was smaller than the spread between runs.

### 7. Results table

One row per run:

| PR | Arm | Arm commit | Run | Cost ($) | Duration (min) | Critical | Major | Notes | Verifier runs |
|---|---|---|---|---|---|---|---|---|---|

Under step 5's command, a run of an arm that has `--with-notes` verifies and prints no notes, so its Notes figure is 0. An arm at a commit from before that flag prints notes either way. Compare Notes, and verifier runs, across arms only where every arm treats notes the same way.

Under the table, list every Critical and Major finding from every run, deduplicated by root cause across arms. Give each one an ID, the runs that found it, `file:line` and a one-line claim.

### 8. Judging and pass rule

The maintainer marks each listed finding **real** or **not real**. Then apply the tracking issue's pass rule. The one #23 used:

- The bar is every real Critical or Major found in any A run.
- An arm passes if every finding on the bar appears in at least one of its runs, and its mean cost per run is below the arm it's compared with (B against A; C against B).
- A failing arm's change doesn't merge. The results comment says why.

### 9. Post the results

Post one comment on the tracking issue per trial stage, with the arm commits, the table, the judged finding list, the pass/fail call for each arm, and anything that deviated from this procedure.

### 10. Cleanup

Keep the scratch repository until the tracking issue closes, so runs can be repeated. Delete it then, with the maintainer's approval.
