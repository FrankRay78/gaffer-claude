# The chain

Two of the scripts under [`chain/`](../chain/) take an issue from a clean `main` to an open pull request with nobody watching: `chain.sh` runs the build stages for one named issue, and `chain-next.sh` picks the next ready issue and runs the chain against it from a timer. Where no CI review is set up, run `chain.sh`, then `/gaffer:review-pr` on the pull request it opened, for a reviewed pull request by hand. They are run from a checkout of this repository, not from the installed plugin: each loads the stage commands from the checkout it sits in, so the script reading a verdict and the command writing it always come from one commit.

## `chain.sh` — one issue

```bash
bash /path/to/gaffer-claude/chain/chain.sh [--dry-run] [--skip-permissions] [--settings <file>] <issue>
```

From the root of the repository, on a clean `main`. `<issue>` is the issue as the repository's tracker names it — on GitHub `270` or `#270`, an issue of this repository — and the chain reads nothing from it: it is handed to the stages as typed, and a reference the tracker does not recognise is stopped by the build stage's first read of the issue, before anything changes ([`tracker.md`](tracker.md)). It runs `/gaffer:build <issue>`, `/gaffer:verify`, `/gaffer:raise-pr --draft <issue>` and `/gaffer:pre-review` (below) as four headless `claude -p` sessions, starting each only on the previous one's success verdict, read by position as [`verdict-schema.md`](verdict-schema.md) describes. The first stage that fails — a failure verdict, a verdict it cannot read, an agent error, a non-zero exit or a stall past its time limit — stops the run, and the closing line names the stage, its position and the reason: `chain: FAILED at [2/4] verify — suite red`, followed by the `claude --resume <id>` that reopens that stage. Before that it prints what the branch holds over `main` and whether the tree is dirty, which is the state to read before continuing by hand. A stage the account's Claude usage limit cut off exits 75 and quotes the limit's own reset wording; a settings file, checkout or `CHAIN_STAGE_TIMEOUT` the chain cannot use exits 78, so a runner does not blame the issue for either.

The chain never resets, cleans, checks out or pushes, and writes no file in the repository: the branch and tree are exactly as the last stage left them. Its one write of its own is the dispatch that sends its record for the pull request raise-pr opened (*The record*, below). `--dry-run` lists what would run and touches nothing, GitHub and git included; it still reads the settings file, and refuses one it cannot read as a real run would. Time limits are 2h for build, verify and pre-review and 30m for raise-pr; `CHAIN_STAGE_TIMEOUT=<seconds>` overrides them all and `CHAIN_MODEL=<model>` overrides every stage's model, for a one-off run.

The chain passes its stages no permission rule for the tracker: under the repository's own permissions, a stage needs whatever the tracker skill's calls need allowed, by the repository or the user ([`tracker.md`](tracker.md) → *What a headless stage needs allowed*).

It needs `git`, `claude`, `gh`, `jq` and `timeout` on the path, with `claude` and `gh` signed in. `timeout` is GNU coreutils; on macOS, install coreutils.

## The pre-review

Every chain run reviews its own pull request with the repository's own review before anyone is asked to read it. `raise-pr` opens the pull request as a draft (`/gaffer:raise-pr --draft <issue>`), and a fourth stage, `/gaffer:pre-review`, runs `/gaffer:review-pr --dry-run --with-notes` against it, fixes once what that review confirms, and marks the pull request ready. Marking it ready is what starts the repository's usual review, which then reads a pull request whose verified findings are already dealt with. No setting turns the stage off; a settings file that still names `pre_review`, the opt-in it once had, is refused.

- **What is fixed:** every Critical and Major finding the dry run confirms and every mechanical note it raises whose fix adds no complexity likely to cause further findings, each in one commit pushed to the pull request after the formatter and the build-and-test command pass against it, or after a failure that `/gaffer:verify`'s rule carries on past — one that did not reproduce in a test file neither the branch nor the fix touched, or whose file the output did not show, which the stage's report names and nothing else does; and a finding or mechanical note about the pull request body, in the body. An item about the pull request's title is dropped: not fixed, not named in the report, and never a failure. A pre-review with nothing to fix adds no commit.
- **What is left:** Minor notes, which need the author's judgement; mechanical notes whose fix would add such complexity; and anything the review tags Pre-existing, which the branch did not cause. Each is named in the stage's report and carried nowhere else — not to the pull request, and not to the posted review, which judges the pull request on what it sees.
- **It runs once.** The fix is not reviewed again here; the posted review reads it.
- **Nothing is posted** by the dry run: no review, comment, reply or label.
- **On failure** — a finding the fix pass cannot fix, a suite that fails after the fix and is not carried on past, a push or `gh` call that fails — nothing failing is pushed, the pull request stays a draft, and the chain stops at `[4/4] pre-review` naming the cause. The runner parks the issue with a comment naming the open draft, and says what to do with it: finish it by hand (check out its branch, fix what stopped the run, commit and push any fix you make to its branch, then run `/gaffer:pre-review`, which marks it ready), or close it, delete its branch and remove the label to rebuild. Removing the label alone does not rebuild it, because the runner never builds an issue with an open pull request.

`/gaffer:pre-review` runs by hand too, against the current branch's open pull request: it marks the pull request ready only if it was a draft.

**The repository's own review must wait for the draft.** The pre-review only helps where the posted review runs when a pull request is marked ready, not when it is opened: a workflow that skips drafts and runs on `ready_for_review`. That is the repository's to configure; the plugin ships no workflow. A branch that edits `REVIEW.md` is pre-reviewed by the branch's copy, where a review in CI uses `main`'s.

## The record

Every automated review run on a pull request leaves a record of what it found and what it cost, and every refresh agent session one of what it cost, kept where no reviewing run reads it and published into the pull request's description when it closes. While the pull request is open, no count or cost recorded for it is in its description, comments or reviews, or in the repository's files or branches, save the tables an earlier close published, which a reopened pull request keeps.

**What a record holds:** which run it was, when it ran, the commit it reviewed, the run's tokens and cost, and its findings counts — `critical`, `major`, `minor`, `mechanical`, `fixed` and `left`, each a number, "not looked for", or unreadable. The cost is a result object holding only the figures the cost table reads, so no report text leaves the machine. The counts are a model's own report; the costs come from Claude Code.

**Schema 2** is the record a stats repository keeps ([#143](https://github.com/FrankRay78/gaffer-claude/issues/143) holds the contract). `pr-record.sh make` writes one when given any of `--model`, `--effort` or `--review-from-report`, and the record it writes with none of them is unchanged. A schema 2 record adds:

- `id`, a version 4 UUID made with the record and never changed, so a record delivered twice is stored once;
- `model` and `effort`, what the stage was configured to run on, `null` where not given — the cost's `modelUsage` still says what actually ran, subagents included;
- `variant`, always `control`: the field a future trial sets, and `check` refuses any other value until then;
- on a `PR Review` or `Review <n>` record made with `--review-from-report`, `review`: the `risk` tier and `humanReview` level from the findings line ([`verdict-schema.md`](verdict-schema.md) → *The findings line*), each left out where the line has none or words it otherwise.

`pr-record.sh close <pull-request-url>` makes the `Closed` record of a closed pull request from GitHub alone, checking nothing out: its `title` (control characters, line and paragraph separators and bidirectional overrides made spaces, cut to 256 characters), whether it `merged`, when it closed (`closedAt`, also the record's `at`), and the lines added and deleted as `code`, `tests` and `docs`, counted from GitHub's list of its files. A file matching one of the `tests` patterns of `stats.lines` in `main`'s `.gaffer/chain.json` (*The settings file*) is tests, else one matching a `docs` pattern is docs, else it is code; with no `lines`, or no file, `docs` is `**/*.md` and `tests` is empty. A repository with no `main` branch, or a pull request whose files GitHub will not list in full (over 3,000), gets no `Closed` record. In a pattern `**/` is any number of directories, a trailing `/**` everything under one, and `*` and `?` match within one path segment. Its `commit` is the merge commit, or the head commit of a pull request closed unmerged. It has no `cost`, `findings`, `model` or `effort`.

`bundle --repo <owner>/<name>` bundles schema 2 records as `{"schema": 2, "repo", "pr", "records"}`. `check` accepts a schema 1 or a schema 2 bundle and holds each to its own shape: no key the schema does not name, every string to a pattern, a `review` only on a review record, a `close` only on a `Closed` one. `publish` reads both, skips a schema 2 bundle naming another repository, and gives a `Closed` record no row.

### Shipping to a stats repository

A repository whose `main` names a stats repository in `.gaffer/chain.json` (*The settings file*) ships its schema 2 records there, one bundle per dispatch, to the stats repository's `gaffer-record.yml`, with the inputs `pr` and `record`. `pr-record.sh stats-repo <owner>/<name>` prints the stats repository `main`'s settings name, reading them through the API, and prints nothing where they have no stats entry; `pr-record.sh ship <stats-repo> <bundle-file>` checks the bundle is a schema 2 one that fits a dispatch's input, then dispatches it.

A workflow ships through the plugin's reusable [`ship-record.yml`](../.github/workflows/ship-record.yml), called as its own job after the job that made the records, which hands the bundle over as a job output; the file's header shows the call. With no stats entry on `main` it does nothing and succeeds. Otherwise it checks the bundle is for the calling repository and the pull request named, mints a token from the GitHub App whose ID and private key the caller passes as `GAFFER_STATS_APP_ID` and `GAFFER_STATS_APP_KEY`, and dispatches. The App is installed on the stats repository alone, with Actions: write, and the two secrets are passed only to the shipping job. The calling job grants `contents: read`, for reading `main`'s settings. It checks out nothing of the pull request's and runs no agent. A run that names a stats repository but lacks either secret fails, as does a bundle it refuses or a dispatch GitHub refuses. What the stats repository's own run then makes of the bundle shows only in that repository's runs.

**Who records:**

- **The chain** records every stage that started — `Build`, `Verify`, `Raise PR`, `Pre-review` — once raise-pr has named the pull request. Verify's and pre-review's counts come from the `findings` of their success verdicts ([`verdict-schema.md`](verdict-schema.md)); a verdict without readable ones, and a failed stage, leave them unknown. Build and raise-pr review nothing.
- **A repository's review workflows** record `PR Review` and each follow-up round, `Review 1` onwards, once the round is confirmed posted, from the findings line that ends its report.
- **A repository's refresh workflow** records `Refresh` for each agent session `refresh-pr.sh` started ([`unattended.md`](unattended.md) → *A refresh workflow*). It reviews nothing, so it has a cost row and no findings row, and no cost goes in the refresh's comment.
- **A command run by hand** records nothing.

**How the chain sends its records.** As the run ends, success or failure, it prints the cost table and the findings table above its closing lines. Where raise-pr opened a pull request, it then dispatches the repository's `gaffer-record.yml` workflow, once, with all its records, which the workflow keeps as an artifact named `gaffer-record-pr<N>`. The chain checks the records' shape before sending and treats an accepted dispatch as kept: it does not wait for the workflow, which fails its own run otherwise.

- **Having `gaffer-record.yml` is the opt-in.** No setting turns it on or off. The dispatch names origin's repository, never the upstream of a fork clone.
- **Where `main` names a stats repository**, in `.gaffer/chain.json` as `stats.repo`, the chain sends there instead, with your own `gh` login: schema 2 records, each naming the model and effort its stage ran on, to the stats repository's `gaffer-record.yml` (*Shipping to a stats repository*), and nothing to origin's. It reads `main`'s copy through the API, as the workflows do, whatever settings file the run was handed; where it cannot read it, the records are not kept, and the run says why.
- **Only for a pull request confirmed as this run's.** raise-pr's verdict names the pull request, and a model wrote it, so the chain sends records only when that pull request is on origin's repository, under its current name, and is the one `gh` finds there for the checked-out branch. If the pre-review's verdict names a different pull request, none are sent.
- **Records not kept fail nothing.** Where origin is not on GitHub, the repository has no `gaffer-record.yml`, or the dispatch is refused, the chain says in one line that its records were not kept; the run's outcome and exit code are what the stages made them, and the printed tables are the only record. The chain never writes the description.

**Publishing** is a workflow that runs when the pull request closes, so it needs no build machine. Merged or not, a pull request that is not from a fork gains two blocks at the end of its description, save one closed unmerged while it conflicts with `main` (*Installing it in a repository*, below):

- **The findings table** — a `<!-- pr-findings -->` marker, a horizontal rule, then `Run | Critical | Major | Minor | Mechanical | Fixed | Left`, a row for each review run in the order the runs happened, a repeated run a row of its own, and one line under it: ``Key: `—` not looked for · `0` looked, none found``. The columns are the same whatever the rows, and *Reading the findings table*, below, says what each cell means; the table does not link to it. A hidden `<!-- pr-findings-data` comment holds the same rows as JSON, `{"schema": 1, "rows": [{"run", "at", "commit", "findings"}]}`, with `null` for not looked for and `"unknown"` for unreadable.
- **The cost table** (*The cost footer*, below), a row for each run that recorded a cost.

Reopening does nothing, so the published tables stay while the pull request is open again. A later close that finds records removes both blocks and rebuilds them from the records alone, which loses cost rows written into the footer by other means. A close that finds no records changes nothing. A record lost before the close leaves its run unknown or without a row: artifacts last at most 90 days on a public repository.

### Setting up a stats repository

A stats repository keeps the records one or more source repositories ship, and the extracts built from them. Nothing in it is written by hand but a correction to a record.

1. **Create the repository**, private or public, with a `main` branch.
2. **Copy the two workflows** from [`templates/stats-repo/`](../templates/stats-repo/) into its `.github/workflows/`, unchanged: `gaffer-record.yml`, which a source repository dispatches with the inputs `pr` and `record`, and `gaffer-rebuild.yml`, run by hand. Each loads gaffer from its `main` and runs [`chain/stats.sh`](../chain/stats.sh). They share one concurrency group that queues every run (`queue: max`), so commits land one at a time.
3. **Create a GitHub App** with the repository permission Actions: read and write, and install it on the stats repository alone. In each source repository, add its ID as the secret `GAFFER_STATS_APP_ID` and a private key as `GAFFER_STATS_APP_KEY`, and pass both only to the shipping job (*Shipping to a stats repository*).
4. **Name it** in each source repository's `.gaffer/chain.json` on `main`, as `stats.repo` (*The settings file*), with `stats.lines` if Markdown is not the only documentation or there are tests to count apart.

What it holds:

- `records/<owner>/<repo>/<pr>/<at>-<run>-<id8>.json` — one schema 2 record per file, `<at>` the record's time with its colons made dashes, `<run>` its run in lower case with spaces made dashes (`raise-pr`, `review-2`), `<id8>` the first 8 characters of its `id`. `gaffer-record.yml` checks a bundle, refuses one whose `pr` is not its input's, and writes each record whose file does not exist yet: a record delivered twice is stored once.
- `out/`, regenerated whole by every run of either workflow, in the same job that stored the records:
  - `costs.md` and `costs.csv` — one row per pull request with a `Closed` record, newest close first: its title and close date, its lines as code, tests and docs, the risk tier and human-review level its first `PR Review` gave, each stage's cost (a stage run twice summed, Follow-up 2+ every round after the first follow-up), the chain and review subtotals, Refresh and the total, and the model and effort each stage was configured with. Every subtotal and total is the sum of the cells beside it; the page's bottom row sums every row.
  - `records.jsonl` — every record on a line of its own, with its `repo` and `pr`.
  - `open.md` — the pull requests with records but no `Closed` record.

**Correcting a record** is a hand edit to its file, committed to `main`; then run `gaffer-rebuild.yml`. Git keeps the original. A record file the schema refuses fails the build, naming the file, and leaves `out/` as it was.

### Reading the findings table

Each row is one run's own report of what it found, in the run's own terms. A cell holds one of three things:

- **A number** — the run looked for that kind of item and counted this many. `0` means it looked and found none.
- **`—`** — the run did not look for that kind of item, which is not the same as `0`: it says nothing about whether there are any.
- **`unknown`** — the run should have given a count and it could not be read: its report ended without a readable one, the run failed, or its record was lost. A row of `unknown` is a run whose report gave no counts at all.

**What the columns count.** Critical and Major are findings of each severity. Minor and Mechanical are notes: observations below a finding, split into those needing a judgement call and mechanical ones. Fixed is the items the run fixed and committed, and Left the items it counted and did not fix.

**Verify rates on its own scale.** Its Blocker is shown as Critical, Important as Major, and Suggestion as Minor.

**Each row's own wording.** The `PR Review` row says `open` after a Left count above nought, as every item it counts is left on the pull request for the author. A follow-up round, `Review 1` onwards, says `new` after a Critical or Major count above nought, since it counts only the findings new in that round; `resolved` after Fixed, the earlier findings that round recorded fixed or justified and accepted; and its Left is every finding still open after it, new ones included.

**Which `—` cells come from the type of run**, and are `—` on every pull request:

- **Fixed on `PR Review`** — a review posts findings and fixes nothing.
- **Mechanical on `Verify` and every follow-up round** — verify has no mechanical category, and a follow-up round does not split its notes into Minor and mechanical.

**Which `—` cells come from a choice**, and so do not mean there are none:

- **Minor and Mechanical on `PR Review`, and Minor on a follow-up round**, when the run was started without `--with-notes`: it looked for no notes. The chain's `Pre-review` always passes it; this repository's review workflows do not.
- **Every cell on `Verify`**, when none of its reviewers ran, as where the repository's conventions give a branch's diff no code review.

**There is no total.** The rows overlap: pre-review can find again what verify left, and the posted review what pre-review left, so the same defect may appear in more than one row and a sum would count it twice.

### Installing it in a repository

The plugin ships no workflow; this repository's own are the working examples. [`chain/pr-record.sh`](../chain/pr-record.sh), run from a clone of the plugin's `main`, does the work.

- [`gaffer-record.yml`](../.github/workflows/gaffer-record.yml), under that name: a `workflow_dispatch` with inputs `pr` and `record`, which runs `pr-record.sh check` on the record and uploads it as the artifact `gaffer-record-pr<N>`. It receives the chain's records.
- [`gaffer-publish.yml`](../.github/workflows/gaffer-publish.yml): on `pull_request: closed`, since GitHub refuses to start `pull_request_target` on a public repository unless an Actions policy allows it; checking out nothing of the pull request's and skipping forks, `pr-record.sh publish <pull-request-url>`, with `actions: read` and `pull-requests: write`, in the reviews' concurrency group with the queue kept, so a review in flight is recorded first. The known gap: GitHub starts no `pull_request` run on a pull request that conflicts with its base, so one closed unmerged while it conflicts with `main` gets no tables, though its records are kept. A merged pull request cannot conflict, so every merged one is covered.
- The record steps after the post-condition check in [`review-pr.yml`](../.github/workflows/review-pr.yml) and [`review-followup.yml`](../.github/workflows/review-followup.yml): `pr-record.sh make`, `bundle` and `check`, then the upload.
- The record steps after the first job of a refresh workflow, where `<dir>/result.json` exists: `pr-record.sh make --run Refresh --result <dir>/result.json --no-findings`, `bundle` and `check`, then the upload ([`unattended.md`](unattended.md) → *A refresh workflow*).

`publish` reads only artifacts of runs on the repository's own commits, and refuses a record holding anything but the fields above. A failed record or publish step is reported in its own run and changes no review's posting or exit code.

## The cost footer

The footer is a `<!-- pr-cost-footer -->` marker, a horizontal rule, then a `Round | Tokens | API cost` table ending in `Total`, which says `+ unknown` where a figure is missing. A run whose result carried no figures is a row of `unknown`. The figures are read from the result and totalled by a script, never by a model. Publishing writes it below the findings table; the first close keeps the rows of a footer already there and adds the records' to them. Everything above the two blocks is the author's and is left as written, bar trailing blank lines and carriage returns, and a closing line for a code fence the author left open, which would otherwise swallow what follows; a description saved with CRLF line endings, one that merely quotes a marker, or one that ends inside an open fence, keeps a single footer and all its text.

### Adding a row directly

[`chain/pr-cost-footer.sh`](../chain/pr-cost-footer.sh) can also write a row into a description at once, as a repository's own workflow may. Such a row is visible to a later review, and is lost when a close after a reopen rebuilds the tables:

```bash
bash /path/to/gaffer-claude/chain/pr-cost-footer.sh <pull-request-url> --row "PR Review" <result-file>
bash /path/to/gaffer-claude/chain/pr-cost-footer.sh <pull-request-url> --series Review <result-file>
```

- **`<pull-request-url>`** is the pull request's `https://github.com/<owner>/<repo>/pull/<N>` URL; the repository is read from it alone. `--print` in its place prints the table the rows make on their own and touches no pull request.
- **`--row <name> <result-file>`** adds a row under that name. **`--series <prefix> <result-file>`** adds `<prefix> <n>`, one above the highest `<prefix> <n>` row already there, or `1`. Give either as often as there are rows to add. A row is always added, never replaced, and no name is derived from how many rows exist. A name may not hold `|` or a line break, start or end with whitespace, be shaped like the table's separator, such as `---`, or be `Round` or `Total`.
- **`<result-file>`** is a `claude` result: what `claude -p --output-format json` prints, or the claude-code-action's execution file. One that is missing, empty or carries no figures gives a row of `unknown`, and the script says so.
- **It needs `jq`, and `gh` signed in with permission to edit the pull request.** It re-reads the description just before writing, which keeps the window small for another writer. A call it cannot make exits 1 with its usage and changes nothing; a failed read or write exits non-zero, leaving the description unchanged.

Footers written by an earlier copy of this script are read and added to as they stand.

## The settings file

`chain.sh` and `chain-next.sh` read one JSON file in the repository they run for, conventionally `.gaffer/chain.json`, committed so a change to it is reviewed. Everything in it has a default except the two things that make the runner safe to leave alone:

```json
{
  "clone": "~/Repos/my-repo-runner",
  "writers": ["User:octocat"],
  "labels": { "ready": "ready", "parked": "parked" },
  "stages": {
    "build": { "effort": "max" },
    "review-followup": { "model": "<model>", "effort": "medium" }
  },
  "skip_permissions": false,
  "state_dir": "~/.local/state/gaffer-chain/my-repo-runner",
  "stats": {
    "repo": "my-org/my-repo-stats",
    "lines": { "tests": ["**/*.tests.sh"], "docs": ["**/*.md"] }
  }
}
```

Every stage's model and effort default to the plugin's own [`defaults/chain.json`](../defaults/chain.json), the one place they are named, which gives every stage both. A repository names only what it changes: a row, or one field of a row, in its own `stages` is read over the plugin's, and a stage it leaves out runs on the plugin's row. With no settings file at all, every stage runs on the plugin's rows.

| Key | Read by | Default | Meaning |
|---|---|---|---|
| `clone` | runner | none — required | The runner's dedicated clone of the repository, where the destructive reset runs. `~/` is the user's home. |
| `writers` | runner | none — required | The accounts whose issues may be built, as `<Type>:<login>` the way GitHub's GraphQL names them. An issue that anyone else raised, edited, retitled, last labelled ready, or commented on is skipped; the runner's own comments, such as a park comment, do not count, so its account need not be listed. List no account an agent acts as when it reads text other people can write — the Claude app's `Bot:claude`, which `@claude` runs as, is one, and so is the bot a CI workflow posts as — because an issue it writes or labels would be built unread. So an issue `@claude` has commented on, edited or labelled, or one a workflow confirmed, is skipped: confirm issues meant for the chain by hand, keep `@claude` off them, or raise a fresh issue. The runner reads its own login with `gh api user`, so `gh` must be signed in as a user account; an app or Actions token is refused. With none named, no issue is ever built, which is what keeps a runner on a public repository from building a stranger's issue. |
| `labels.ready`, `labels.parked` | runner | `ready`, `parked` | The opt-in label the runner selects on, and the one it applies when a run fails. `ready` is what `/gaffer:confirmissue` applies, so the default queues every confirmed issue; name another to confirm and queue separately. |
| `stages.<stage>.model`, `.effort` | chain, runner, workflows | the stage's row in the plugin's `defaults/chain.json` | Each stage's model and reasoning effort, read over the plugin's row field by field. The stages are the ones the plugin's file names: the chain's four and the stages a workflow starts — `review-pr`, `review-followup`, `refresh-pr`, `claude-mention`, `reviewissue`, `reviewissue-refine` and `confirmissue`. Any other name is refused as a typo. A row that leaves a stage without a non-empty string model, or with an effort other than `low`, `medium`, `high`, `xhigh` or `max`, is refused, as is a plugin file that does not give every stage it names both, or lacks one of the chain's four: `chain.sh` exits 78 before any stage, the runner refuses before it selects an issue, and a workflow's lookup fails with nothing on stdout. Unlike `skip_permissions` and `labels`, `null` here does not mean the default: a row or field set to `null` or `false` replaces the plugin's and is refused, so delete the key to keep the plugin's value. A workflow reads its row with `stage-flags.sh` (*Workflow stages*). A command run by hand keeps the session's model; these bind only unattended runs. |
| `skip_permissions` | chain, runner | `false` | Whether every stage runs with permissions skipped, as `--skip-permissions` does; the option can switch the skip on but not off. See *Permissions*. |
| `state_dir` | runner | `$XDG_STATE_HOME/gaffer-chain/<clone name>`, or `~/.local/state/…` | Where the runner keeps its lock and `logs/`, outside the clone. Per clone, so two repositories on one machine never share a lock or mix logs. |
| `stats.repo`, `stats.lines` | runner | none — no records are shipped | The stats repository, as `<owner>/<name>`, that the repository's run records are shipped to, and the path patterns that sort a changed file into `tests` or `docs` when a closed pull request's lines are counted: a file matching a `tests` pattern is tests, else one matching a `docs` pattern is docs, else it is code. A field of `lines` left out, or `null`, takes its default: `docs` is `**/*.md` and `tests` is empty. The runner only checks the entry's shape, and refuses a `repo` that is not `<owner>/<name>` or a field it does not know. |

`chain.sh` reads only `stages` and `skip_permissions`, and of `stages` only the rows of its four stages, though it refuses a name it does not know; from `.gaffer/chain.json` in the current directory when it exists or from `--settings <file>`; without either it runs on the plugin's rows, with permissions not skipped. `--dry-run` names each stage's model and effort and the file or files they came from, and refuses what a real run would. Both scripts refuse a file that names `pre_review`, a key that no longer exists, and say so. `chain-next.sh` is handed the file and refuses it when a required key is missing, a value has the wrong shape, or a key is one it does not know — a misspelt key would otherwise be a silently applied default. It checks the chain's four `stages` rows, over the plugin's, as `chain.sh` does, so a file the chain would refuse is refused before anything is selected, in report mode too.

Where the file `chain-next.sh` is handed sits inside a git checkout — as the clone's own `.gaffer/chain.json` does — it fetches that checkout's `origin` and reads the file as `origin/main` holds it at the same path, never the copy on disk: a branch an earlier firing left checked out, or an edit left uncommitted, decides nothing, and a broken one stops nothing. It refuses, before anything is selected, when the fetch fails, when `main` has no file at that path, when `main`'s copy is invalid, and when `main`'s `clone` names another checkout than the one the file sits in. A file outside any checkout is read as it stands.

**Where you can't commit the file**, each reader has its own answer. A hand run of `chain.sh` reads `.gaffer/chain.json` from the working tree, or the file `--settings` names; since it refuses a tree `git status` shows changes in, an uncommitted file there must be git-ignored or excluded. The runner reads `origin/main`'s copy for a file inside a checkout, so give it a file outside any checkout, such as `~/.config/gaffer/<repo>.json`. A git-ignored file in the runner's clone cannot work: the runner refuses it because `main` has none, and its reset (`git clean -fdx`) deletes it. A workflow reads `origin/main`'s copy and nothing else, so that a pull request cannot change the model its own review runs on; a repository that carries the workflow can carry the file, or the workflow can pass its own `--model` and `--effort`.

## Workflow stages

A repository's own workflows — a pull request review, a follow-up round, an answer to an `@claude` mention — take their model and effort from the same rows, so the plugin's file, with the repository's read over it, says what every unattended stage runs on. A workflow runs the plugin's lookup from its checkout, with `origin/main` fetched:

```bash
args=$(bash "$GAFFER/chain/stage-flags.sh" review-pr)   # prints --model <model> --effort <effort>
```

and passes what it prints to claude ahead of its other flags. `$GAFFER` is the clone of the plugin's `main` the workflow already loads its commands from.

- **Main's copy is read**, never the checkout's: `.gaffer/chain.json` as `origin/main` holds it, over the plugin's `defaults/chain.json` from the trusted clone. A pull request that edits or adds the file does not change the model its own review runs on; the change takes effect on merge.
- **The plugin's row stands in** for a stage `main`'s file has no row for, and for a field a row leaves out, and for every stage when `main` has no file.
- **A row claude could not run on stops it.** A row without a non-empty `model` and an `effort` of `low`, `medium`, `high`, `xhigh` or `max`, a stage the plugin's file does not name, a plugin file that is missing or malformed, and a checkout with no `origin/main` each fail with nothing on stdout and a message naming the stage or the file, so the workflow stops before claude starts rather than run on whatever claude's default is.
- **The stage names** are the ones *The settings file* lists. A workflow may look up any of them; `chain.sh` refuses a file naming any other.

`refresh-pr.sh` looks its own `refresh-pr` row up the same way, so its workflow passes no model ([`unattended.md`](unattended.md) → *A refresh workflow*).

## `chain-next.sh` — the runner

```bash
bash /path/to/gaffer-claude/chain/chain-next.sh [--dry-run] <settings-file>
```

One firing. The runner is GitHub-only: it selects and parks issues with `gh` itself, loads no tracker skill, and refuses a `tracker` setting as a key it does not know. It picks the lowest-numbered open issue carrying the ready label that is not parked, has no open pull request linked to it (by `Closes` or by a `feature/<N>-` branch), has no open blocking issue in GitHub's issue dependencies, and was raised, edited, retitled, last labelled ready and commented on by nobody outside `writers` — a comment counts even after it is deleted, and the runner's own comments do not count. An edit history too long to read in full, or no record of who added the ready label, also skips the issue. Then it resets the dedicated clone to the latest `origin/main` (`checkout -f`, `clean -fdx`, local branches whose upstream is gone deleted), sets aside any `feature/<N>-*` branch an earlier attempt left as `attempt/<N>-<stamp>`, and runs `chain.sh` there, logging to `logs/<N>-<stamp>.log` in the state directory. On success the issue has an open pull request. On failure the issue is labelled parked with a comment naming the failed stage, the reason, the log, the kept attempt branch, any branch that was pushed without a pull request, and any draft pull request a failed pre-review left open; removing the label has the next firing build it again from scratch, except where a draft is open — then the comment says to finish the draft or close it first. A usage-limit stop is parked too, with a comment saying nothing on the issue needs looking at. `--dry-run` names the issue the next firing would build, and changes nothing on GitHub or in the clone's branches and working tree; it does fetch, as a firing does, which moves only the remote-tracking refs of the checkout the settings file sits in — the clone, unless the run refuses.

The runner never merges, never pushes and never deletes anything on GitHub; only the chain's raise-pr and pre-review stages push. It changes nothing but the clone's remote-tracking refs when nothing is eligible, when another firing holds the lock, or when a GitHub query fails — every query fails closed, selecting nothing rather than guessing. A fault in its own setup — the settings, the plugin checkout, the clone, a missing tool — is refused before anything is selected, so no issue is parked for it. So is a clone `gh` resolves to another repository than its `origin`, as a fork clone with an `upstream` remote or `gh repo set-default` does: the runner's own `gh` calls name no repository, while the tracker skill sends every issue call to `origin`, so the runner would select and park one repository's issue while the chain builds the other's. `gh repo set-default <origin's owner/repo>` in the clone makes them agree. Origin's repository is compared under its current name, so a clone whose origin URL predates a rename or transfer is not refused for it. `chain.sh` run by hand makes no such check, and needs none for the pull request: raise-pr opens it on origin's repository, and pre-review finds it there. The lock is `flock(1)`, from util-linux: Linux has it, macOS needs it installed, and a scheduler that never overlaps its own runs needs nothing from it.

**Which plugin runs.** The runner refuses to run from a checkout that is not plainly this repository's `main`: on another branch, with uncommitted or untracked files, or with local commits `origin/main` does not have. It never updates the checkout itself; the scheduler does, in the step before the firing, so the run that follows is a known commit, printed in the runner's output as `gaffer at <sha>`.

## Permissions

By default every stage runs under the repository's own permission rules, and a headless session denies anything they do not allow — silently, so a stage can carry on degraded and still report success ([`unattended.md`](unattended.md)). Most repositories' rules do not allow a build, so an unattended runner will want `skip_permissions: true` (or `--skip-permissions` on the chain), which runs every stage with `--dangerously-skip-permissions`: nothing is refused, including a write to any path the user can reach or a command that leaves the clone. Opt in only where that is contained: a clone used by nothing else, a machine or account set aside for the runner — a container or a VM is the right unit — credentials that reach only what the chain must push and comment on, and `writers` naming only accounts you trust to write an issue the chain will build unread. The chain reads the opt-in from the settings file; for the runner, that is the file as `origin/main` holds it, fetched at the start of every firing, so it changes only by a reviewed pull request: an edit on a branch the previous firing left checked out is not read.

**A committed `true` applies to every checkout, not only the runner's.** `chain.sh` reads the key from `.gaffer/chain.json` whenever it is present, so once the committed file says `true`, every hand run of it in any checkout of the repository skips permissions for every stage — a maintainer's own working copy too, on a machine that is not contained. Nothing announces it but the `permissions:` line of `--dry-run`, so check that line before a hand run. `--skip-permissions` cannot switch the skip off; to run by hand under the repository's own rules, name a settings file without the key — `--settings <file>` holding `{}`, which leaves every stage on the plugin's rows, or a copy of `.gaffer/chain.json` with `skip_permissions` removed.

## Setting it up

1. Clone the repository for the runner alone, as a full clone rather than a worktree, mark it, and give it a git identity if the user has none:

   ```bash
   git clone https://github.com/<owner>/<repo>.git ~/Repos/<repo>-runner
   git -C ~/Repos/<repo>-runner config chain-next.dedicated true
   ```

2. Clone this repository beside it, on `main`. Nobody edits it; the scheduler fast-forwards it before each firing. In an organisation's repository, clone a mirror the organisation controls instead ([`getting-started.md`](getting-started.md) → *In an organisation's repository*).

   ```bash
   git clone https://github.com/FrankRay78/gaffer-claude.git ~/Repos/gaffer-runner
   ```

3. Commit the settings file to the repository's `main`, with `clone` and `writers` at least, and a `stages` row for any stage whose model or effort should differ from the plugin's. Each firing fetches the clone's `origin` and reads the file as `origin/main` holds it, whatever branch the clone was left on, so a change takes effect at the first firing that starts after it merges. Create the runner's parked label once, unless it exists already:

   ```bash
   gh label create parked --description "An unattended run stopped on this issue; remove to retry"
   ```

   The runner parks with its own `labels.parked`; name another there and create that label by hand.

4. Check what the first firing would do. This reads GitHub, confirms both clones are where the runner expects, and changes nothing but the clone's remote-tracking refs, which it fetches:

   ```bash
   bash ~/Repos/gaffer-runner/chain/chain-next.sh --dry-run ~/Repos/<repo>-runner/.gaffer/chain.json
   ```

5. Schedule it. The plugin ships no unit; this is the shape, as a systemd user timer with lingering enabled so it survives logout. A user unit starts with a minimal environment, so `PATH` names where `claude`, `gh`, `jq`, `git`, `flock`, `timeout` and the repository's build tools live. The update step is the scheduler's, which is why it is here and not in the runner.

   ```ini
   [Service]
   Type=oneshot
   Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
   ExecStartPre=/bin/mkdir -p %h/.local/state/gaffer-chain/<repo>-runner
   ExecStartPre=/usr/bin/flock -n %h/.local/state/gaffer-chain/<repo>-runner/lock /usr/bin/git -C %h/Repos/gaffer-runner pull -q --ff-only
   ExecStart=/bin/bash %h/Repos/gaffer-runner/chain/chain-next.sh %h/Repos/<repo>-runner/.gaffer/chain.json
   TimeoutStartSec=infinity
   ```

   with a timer of `OnCalendar=*:0/15`. A firing while a run is in progress does nothing: systemd does not start an active service twice, and the lock covers a run started by hand — including the update step, which takes the runner's own lock so a run in progress is never updated beneath; a held lock fails the step, and the firing with it, which is right.

To retry a parked issue, remove the label. To finish a parked attempt instead of rebuilding it, fetch its `attempt/<N>-<stamp>` branch from the runner's clone into a checkout of your own, rebase it onto `main`, and run the stages the chain did not finish by hand — leaving `parked` on until the pull request is open, or the next firing rebuilds the issue beside it.

## Tests

`bash chain/chain.tests.sh`, `bash chain/chain-next.tests.sh`, `bash chain/stage-flags.tests.sh`, `bash chain/pr-cost-footer.tests.sh`, `bash chain/pr-record.tests.sh` and `bash chain/refresh-pr.tests.sh`, all run by CI. They use a stub `claude`, a stub `gh` and throwaway repositories under a temp directory, so no model is called, nothing reaches GitHub and your checkout is untouched. The chain matrix is the specification of how a verdict is read; the runner matrix, of what is selected and what a failure leaves behind; the lookup matrix, of which row a workflow stage runs on, and that the plugin's `defaults/chain.json` is the one place a model or an effort is named; the footer matrix, of what a pull request's cost footer says once rows are added to it; the record matrix, of what a record holds and what a closed pull request's description says once its records are published; the refresh matrix, of what a refresh merges, pushes and comments, and what it refuses to.
