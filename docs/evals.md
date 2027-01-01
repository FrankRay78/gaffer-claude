# Evals of the late reviews

The eval runs the two late reviews against pull requests you choose, with the models and efforts you choose, as often as you like. Every run adds one result to [`evals/`](../evals/), and [the report](../evals/REPORT.md) built from those results shows how often each setting finds each problem, and what it costs. The scripts are this repository's own: neither plugin installs them.

There are three separate things, and adding to one changes nothing recorded for the others:

- **A test pull request** is a pull request as it stood at a fixed commit, from any repository you can read, in `evals/cases/<name>/`. It may carry planted bugs.
- **A setting** is which review to run, an exact model version and an effort.
- **A result** is what one run reported, in `evals/results/<name>/`. A result is added and never written over; the one edit the eval makes to one is withholding a security problem's details (below).

The scripts run on Linux, with `git`, `jq`, `gh` and `claude`, each signed in, and `tar` and `timeout`.

## Adding a test pull request

```bash
bash evals/add.sh https://github.com/<owner>/<repo>/pull/<n> --id <name>
```

It reads GitHub, changes nothing there, and writes `evals/cases/<name>/case.json`:

- the commit to review: the one the first posted review read, else the pull request's head;
- the base: where its branch left the base branch;
- what `gh` answers with during a run: the title, the description, the author, the branch names, and the title, description and labels of each issue the description names.

`--commit` and `--base` name another commit or base; give `--base` for a pull request merged by rebase. Authors rewrite descriptions as a pull request changes, so each is saved as it stood at `--as-of <time>`, else at the first review posted on that commit, else as it is today. **Read the file before committing it**: a description written after the reviews can hold the answers.

A run's clone is fetched from the repository by commit, so the test pull request works for as long as GitHub serves that commit.

## Planting a bug

A planted bug is a known problem added on purpose, so the report can show what every run missed. Do it before the first run:

1. In a clone of the repository at the test pull request's commit, make the change, and write it with `git diff > planted.patch`.
2. Save `planted.patch` beside `case.json`.
3. Describe each bug in `case.json`:

```json
"planted": [
  { "id": "unquoted-path", "description": "cleanup.sh deletes $DIR unquoted", "file": "cleanup.sh", "line": 12 }
]
```

`id` is lower case letters, digits and hyphens, and `file` and `line` are optional. A run reviews the tested commit with the patch folded into it, so nothing in its history says a bug was added. Give the patch lines the pull request itself changed, so the bug reads as its author's.

Once a test pull request has results, its commit, base and patch are fixed. To plant another bug, save it again under a new name.

## Adding a setting

A setting is written `<review>:<model>:<effort>`, and naming it in a run is all there is to adding one.

- `<review>` is `pre-review`, the review [`/gaffer:pre-review`](../plugin/commands/pre-review.md) makes, Minor and mechanical notes included, or `pr-review`, the posted PR Review.
- `<model>` is an exact version, such as `claude-sonnet-5-6` or `claude-haiku-4-5-20251001`. A name that can move to a newer model, such as `sonnet` or `claude-sonnet-4-5`, is refused before anything runs.
- `<effort>` is `low`, `medium`, `high`, `xhigh` or `max`.

The chain's own model and effort for each review are in [`chain/chain.json`](../chain/chain.json), under `pre-review` and `review-pr`. It names models by alias, so give the version the alias stands for today.

## Running the eval

See what a command would run, then run it. Every run is a paid review, and there is no spending limit.

```bash
bash evals/run.sh --dry-run --case <name> --case <other> \
  --setting pre-review:claude-sonnet-5-6:high --setting pr-review:claude-sonnet-5-6:high --runs 3
bash evals/run.sh --case <name> --case <other> \
  --setting pre-review:claude-sonnet-5-6:high --setting pr-review:claude-sonnet-5-6:high --runs 3
```

Every test pull request is run with every setting, `--runs` times, one run at a time. A new model needs only its own runs: name it alone, and the report compares it with what is already recorded.

**What a run sees.** A fresh clone holding the tested commit and nothing later, with no way to fetch more; a stand-in `gh` that answers only from the saved copy, before any review or comment; and the review run with `--dry-run`, so it posts nothing. The repository's `CLAUDE.md` is loaded, and its `.claude/` settings files, skills and commands are removed, so no hook or permission of theirs applies. Of `git`, the run may use only commands that read. None of your Claude settings, hooks, installed plugins or MCP servers is loaded, and no GitHub token of yours is passed on. As each live review does, a `pre-review` run reads the branch's `REVIEW.md`, `CONVENTIONS.md`, `CLAUDE.md` and what is left of `.claude/`, and a `pr-review` run reads the base's.

**A run that fails**, or whose report ends on no readable findings, is printed as `FAILED` with the reason and adds no result, so it is never counted as a run that found nothing. The other runs carry on. To make up a missing run, name only its test pull request and setting: repeating the whole command makes, and charges for, every run again.

**A run partly on another model**, one that neither the setting nor the review itself calls for, is recorded and named, and left out of that setting's rates and average cost.

**Measuring a change to gaffer.** `--gaffer <checkout>` runs the `plugin/` committed in that checkout, such as a worktree of the branch under trial, in place of this one's. The result records its version and commit, and the report shows them beside the others without pooling them. A checkout with uncommitted changes under `plugin/` is refused.

## Matching findings to problems

Two runs describe one problem in different words. After the runs, a model matches each new finding to a known problem or a new one, and the match is saved in `evals/matches/<name>.json`: a finding is never asked about twice. The model is the one `MATCH_MODEL` in [`evals/lib.sh`](../evals/lib.sh) names, or `--match-model`, and its cost is not in the report. If a match fails, the report is not rebuilt until `bash evals/results.sh match` succeeds.

Nobody has to judge a finding before it counts. To correct a match, or to mark a problem, name the problem and finding as the report's *Evidence* table lists them:

```bash
bash evals/results.sh move <name> 1a2b3c4d#0 p3      # this finding is p3, not what it was matched to
bash evals/results.sh move <name> 1a2b3c4d#0 new     # it is a problem of its own
bash evals/results.sh mark <name> p3 real            # or false, or none to remove the mark
```

## Publishing results

The results and the report are public in this repository, so publishing is committing them.

1. Read each new result. `run.sh` points out only the findings of the security pass, and another pass can report a security problem too.
2. Withhold the details of any unfixed security problem (below).
3. Correct any wrong match.
4. Commit `evals/cases/`, `evals/results/`, `evals/matches/` and `evals/REPORT.md`, and raise a pull request.

`bash evals/report.sh` rebuilds the report from the recorded results and saved matches alone, at no model cost.

### Withholding a security problem

```bash
bash evals/results.sh withhold <name> p3
```

Do this **before** committing: it cannot take back what is already published. It removes the summary, file and line from every result's finding of that problem, and from the report, which shows "details withheld". The results still count, with their severity and verdict. The removed details are kept in `evals/.withheld/`, which git ignores, so later runs' findings can be matched to the problem; they are withheld as they are matched. On a machine without that folder, check those matches by hand. A saved test pull request or a planted bug's description is not rewritten, so look there too.

## Reading the report

[The report](../evals/REPORT.md) opens with each setting's average cost per run, then has a section for each test pull request:

- **Runs** — for each gaffer version, commit and setting: the runs counted, those left out, and their average cost and duration.
- **How often each setting found each problem** — every distinct problem any run reported, and every planted bug, against each setting. A problem a later run reports joins the list, and the earlier runs count as not having found it.
  - `2/3`: two of three runs reported it, and their review confirmed it. Only a confirmed finding counts as found.
  - `raised, not confirmed in 1`: one more run reported it, and its review rejected it or left it unverified.
  - `not looked for`: the posted review skips Minor and mechanical problems, and this one has never been rated higher.
- **Evidence** — whether each problem was planted, how many runs confirmed it, rejected it or left it unverified, which models reported it, your mark, and the findings that are it.
- **Keeping both reviews, or one** — how often at least one of two settings would find each problem, worked out from each one's own rate, with no further runs. It pairs each `pre-review` setting with each `pr-review` one; `bash evals/report.sh --pair <setting> <setting>` prints any other pair.
- **Planted bugs no run found**.

Each column is one gaffer version and commit: runs on different ones are shown side by side and never pooled, and only settings on the same one are paired.

## What the results cannot show

- **A small number of runs shows only large differences.** One run in three against three in three may be chance.
- **Agreement between runs shows consistency, not truth.** A problem every run confirms can still be wrong; mark it once you have checked.
- The baseline holds what some run reported. A problem no run has reported, and nobody planted, is not in it.
- Both reviews are replayed on one commit. In the chain the posted review reads the code after pre-review's fixes, so problems those fixes introduce are not measured.
- A replayed pull request's original, with its later fixes and reviews, may be public. A run's `gh` cannot read it, but nothing else blocks the network.
- A `pre-review` run is the review alone, not the whole stage it sits in.
