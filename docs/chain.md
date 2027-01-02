# The chain

Two of the scripts under [`chain/`](../chain/) take an issue from a clean `main` to an open pull request with nobody watching: `chain.sh` runs the build stages for one named issue, and `chain-next.sh` picks the next ready issue and runs the chain against it from a timer. Where no CI review is set up, run `chain.sh`, then `/gaffer:review-pr` on the pull request it opened, for a reviewed pull request by hand. They are run from a checkout of this repository, not from the installed plugin: each loads the stage commands from the checkout it sits in, so the script reading a verdict and the command writing it always come from one commit.

## `chain.sh` — one issue

```bash
bash /path/to/gaffer-claude/chain/chain.sh [--dry-run] [--skip-permissions] [--settings <file>] [--base <branch>] [--from <stage> | --only <stage>] <issue>
```

From the root of the repository, on a clean `main`. `<issue>` is the issue as the repository's tracker names it — on GitHub `270` or `#270`, an issue of this repository — and the chain reads nothing from it: it is handed to the stages as typed, and a reference the tracker does not recognise is stopped by the build stage's first read of the issue, before anything changes ([`tracker.md`](tracker.md)). It runs `/gaffer:build <issue>`, `/gaffer:verify`, `/gaffer:raise-pr --draft <issue>` and `/gaffer:pre-review` (below) as four headless `claude -p` sessions, starting each only on the previous one's success verdict, read by position as [`verdict-schema.md`](../plugin/contracts/verdict-schema.md) describes. The first stage that fails — a failure verdict, a verdict it cannot read, an agent error, a non-zero exit or a stall past its time limit — stops the run, and the closing line names the stage, its position and the reason: `chain: FAILED at [2/4] verify — suite red`, followed by the `claude --resume <id>` that reopens that stage. Before that it prints what the branch holds over its recorded base, `main` unless the run was stacked (at the commit it was built on, *Stacking pull requests*), and whether the tree is dirty, which is the state to read before continuing by hand. A stage the account's Claude usage limit cut off exits 75 and quotes the limit's own reset wording; a settings file, checkout or `CHAIN_STAGE_TIMEOUT` the chain cannot use exits 78, so a runner does not blame the issue for either.

The chain never resets, cleans, checks out or pushes, and writes no file in the repository: the branch and tree are exactly as the last stage left them. Its own writes are the dispatch that ships its records for the run's pull request to the stats repository `main` names (*The record*, below), and, on a stacked run, linking or retargeting that pull request (*Stacking pull requests*). `--dry-run` lists what would run and the base it would build on, and changes nothing; it reaches GitHub only where `stack` is on and no `--base` is given, to read that base, and git only for that and, in a run that starts after build, for a committed `.gaffer/chain.json`. It still reads the settings file, and refuses one it cannot read as a real run would. Time limits are 2h for build, verify and pre-review and 30m for raise-pr; `CHAIN_STAGE_TIMEOUT=<seconds>` overrides them all and `CHAIN_MODEL=<model>` overrides every stage's model, for a one-off run.

The chain passes its stages no permission rule for the tracker: under the repository's own permissions, a stage needs whatever the tracker skill's calls need allowed, by the repository or the user ([`tracker.md`](tracker.md) → *What a headless stage needs allowed*).

It needs `git`, `claude`, `gh`, `jq` and `timeout` on the path, with `claude` and `gh` signed in.

**Supported platform.** The shell chain — `chain.sh`, `chain-next.sh`, the other scripts under [`chain/`](../chain/) and those under [`stats/`](../stats/) — the runner and the test matrices are supported on Linux only, WSL2 included, run as a non-root user. The commands themselves run wherever Claude Code does.

### Starting from a stage

The stages are `build`, `verify`, `raise-pr` and `pre-review`. `--from <stage>` starts at that stage and runs every one after it, and `--only <stage>` runs that stage alone; the two cannot be combined. A run that names neither, or `--from build`, is a full run. Any other is a partial run.

```bash
bash /path/to/gaffer-claude/chain/chain.sh --from verify     # verify, raise-pr, pre-review
bash /path/to/gaffer-claude/chain/chain.sh --only verify     # verify alone
bash /path/to/gaffer-claude/chain/chain.sh --only build 270  # build alone
```

- **Starting after build**, the run takes no issue and no `--base`. It runs on the branch checked out, as it stands, with a clean tree, and on the base that branch records ([`interfaces.md`](interfaces.md) §8), `main` where it records none, whatever `stack` says. Where pre-review succeeds on a stacked branch, the stack is finished as at the end of a full run (*Stacking pull requests*). A committed `.gaffer/chain.json` is read as local `main` holds it, as a full run reads it, not as the branch does; `--settings` still names another file.
- **Running build alone** takes the issue, and everything else a full run's build takes.
- **Each stage** has the model, effort and time limit it has in a full run, and reports its position in the full chain: verify is `[2/4]` wherever the run started.
- **`--only raise-pr`** leaves the pull request a draft, since pre-review is what marks it ready.
- **The records** of every stage that started are kept under the branch's open pull request, as the chain itself reads it from GitHub, whether the run succeeded or failed. Where the branch still has none when the run ends, as where verify fails before raise-pr, nothing is sent and the run says so.
- **`--dry-run`** lists the stages the run would start. It refuses an unknown stage, bad settings and a command line a real run would refuse, and checks nothing about the branch, the tree, the pull request or the records.

**What is refused.** Each of these stops the run before any stage, with the reason, spending and changing nothing:

- a stage that does not exist, or both `--from` and `--only`;
- a start after build given an issue or `--base`, or a run of build given no issue;
- a start after build with `main` or no branch checked out, or with uncommitted changes;
- a start after build with a committed `.gaffer/chain.json` and no local `main` to read it from;
- a start at pre-review where the branch has no open pull request, or is not at the same commit as it, as where commits are unpushed;
- a run that includes raise-pr, after build, on a branch that already has an open pull request, which raise-pr would fail on;
- where `main` names a stats repository (*The record*), a run that could not end with a pull request to keep its records under: one without raise-pr on a branch with no open pull request, build alone included, or one with raise-pr, after build, on a branch with no commits over its base;
- a partial run where GitHub cannot be read to tell whether `main` names a stats repository or whether the branch has an open pull request. The reason says which could not be read.

A partial run in a repository that keeps no records is not refused for having no pull request, pre-review aside.

**Repeating a run from the same point.** The chain never resets, copies or pushes a branch, and a stage leaves its commits behind, so give each run its own copy of the branch and its own pull request. Make the copies before the first run, and where a run has already added commits, reset each copy to the commit it started at. A copy's name still has to carry the issue number, and `git branch -c` copies the recorded base with it, which a plain `git branch` or another clone does not:

```bash
git branch -c feature/270-export feature/270-export-run2
git switch feature/270-export-run2
```

A run that includes raise-pr opens the copy's pull request itself. One that starts at pre-review, or runs verify alone in a repository that keeps records, needs it opened first:

```bash
git push -u origin feature/270-export-run2
gh pr create --draft --fill
```

Add `--base <branch>` to `gh pr create` where the branch is stacked. Every copy's pull request is for the same issue, so merge at most one and close the rest.

### Stacking pull requests

A stacked pull request is built on another open pull request's branch rather than on `main`, covers only its own issue's commits, and merges after the one below it. Two things choose the branch:

- **`--base <branch>`**, for one run by hand: `<branch>` has only to exist on origin.

  ```bash
  bash /path/to/gaffer-claude/chain/chain.sh --base feature/11-a 12
  ```

- **`"stack": true`** in the settings file, for hand runs and the runner alike: the run builds on the branch of the highest-numbered pull request that is open and not a draft, from a branch of this repository rather than a fork, raised by the account `gh` is signed in as, on a `feature/<N>-…` branch, and not the issue's own; on `main` where there is none. A draft is passed over because it usually means its pre-review failed. Where the open pull requests cannot be read, the run stops before any branch is created rather than guess. `--base` overrides the setting, and `--base main` builds one run on `main`.

`--dry-run` shows the base of a run that includes build. The chain hands a base other than `main` to the build stage as `/gaffer:build <issue> --base <branch>`, and the run still starts from a clean `main`. Build creates the issue's branch from origin's copy of `<branch>`, whatever a local `<branch>` holds, which it leaves alone and reports where the two differ; so a stack GitHub has rebased since the last run stops nothing. It stops before creating a branch where origin has no `<branch>`, or where the tree holds any uncommitted change, so setup files `init` left uncommitted are not carried onto a stacked branch.

**The commit built on.** Build records `<branch>` and the commit of it the new branch starts at, and every later stage measures against that commit while the branch holds it and has merged nothing since ([`interfaces.md`](interfaces.md) §8). So a base rewritten or deleted during a run changes nothing in what verify, pre-review and the pull request body cover.

**A base that merges during the run.** Where the base's pull request has merged, whether or not its branch is kept, the pull request targets `main`, and the run prints the commands that rebase it without the parent's commits and puts them in its description. A pull request still a draft is left one, and the commands end by marking it ready; the run counts as a success, so the runner does not park the issue. Where the base's pull request was closed without merging, the run stops before raising one, naming the base, and it stops too where the base was merged into a branch that has not itself merged.

**Linking.** A pull request the chain stacks on another open one is linked with it as a GitHub stack once the pre-review has succeeded, so a draft is never linked. GitHub then rebases the rest of the stack each time one below merges. Linking needs:

- GitHub's stacked pull requests on the repository, reached through its REST API (`repos/<owner>/<repo>/stacks`); no `gh` extension is needed.
- `gh` signed in with write access to the pull requests.
- No draft among those being linked.

Where it cannot be done, the run warns and still succeeds, and merging the one below rebases nothing: the next pull request moves to `main` still holding its parent's commits, and you rebase it by hand. Two things change once a pull request is linked. `gh pr merge` refuses it, and auto-merge cannot be enabled on it: merge it on the web page or with `gh stack merge`. And a workflow filtered to `branches: [main]`, a required check among them, runs on a stacked pull request only once it is linked, on a `stacked` event, so a review workflow that filters so and lists `types` must add `stacked` to them. A workflow that restores `.claude/` from the base branch, as `claude-code-action` does, restores the unmerged branch's ([`unattended.md`](unattended.md) → *In CI*).

**When a stacked pull request conflicts.** Restacking, retargeting and merging are GitHub's, not the chain's, and GitHub restacks only after a merge. A fix pushed to a lower pull request on a line an upper one also edits leaves the upper one conflicting once the lower merges; GitHub does not say so, and runs no `pull_request` workflow on a conflicted pull request. Rebase it by hand: `git fetch origin`, switch to its branch as origin holds it, `git rebase -i origin/main` dropping the commits of what has merged, resolve, and `git push --force-with-lease`. A review that starts on `ready_for_review` then needs the pull request switched to draft and back.

## The pre-review

Every full chain run reviews its own pull request with the repository's own review before anyone is asked to read it. `raise-pr` opens the pull request as a draft (`/gaffer:raise-pr --draft <issue>`), and a fourth stage, `/gaffer:pre-review`, runs `/gaffer:review-pr --dry-run --with-notes` against it, fixes once what that review confirms, and marks the pull request ready. Where the repository runs its review in CI on a pull request being marked ready (`REVIEW.md` → *Where it runs*), marking it ready starts that review; either way the posted review then reads a pull request whose verified findings are already dealt with. No setting turns the stage off; a settings file that still names `pre_review`, the opt-in it once had, is refused.

- **What is fixed:** every Critical and Major finding the dry run confirms and every mechanical note it raises whose fix adds no complexity likely to cause further findings, each in one commit pushed to the pull request after the formatter and the build-and-test command pass against it, or after a failure that `/gaffer:verify`'s rule carries on past — one that did not reproduce in a test file neither the branch nor the fix touched, or whose file the output did not show, which the stage's report names and nothing else does; and a finding or mechanical note about the pull request body, in the body. An item about the pull request's title is dropped: not fixed, not named in the report, and never a failure. A pre-review with nothing to fix adds no commit.
- **What is left:** Minor notes, which need the author's judgement; mechanical notes whose fix would add such complexity; and anything the review tags Pre-existing, which the branch did not cause. Each is named in the stage's report and carried nowhere else — not to the pull request, and not to the posted review, which judges the pull request on what it sees.
- **It runs once.** The fix is not reviewed again here; the posted review reads it.
- **Nothing is posted** by the dry run: no review, comment, reply or label.
- **On failure** — a finding the fix pass cannot fix, a suite that fails after the fix and is not carried on past, a push or `gh` call that fails — nothing failing is pushed, the pull request stays a draft, and the chain stops at `[4/4] pre-review` naming the cause. The runner parks the issue with a comment naming the open draft, and says what to do with it: finish it by hand (check out its branch, fix what stopped the run, commit and push any fix you make to its branch, then run `/gaffer:pre-review`, which marks it ready), or close it, delete its branch and remove the label to rebuild. Removing the label alone does not rebuild it, because the runner never builds an issue with an open pull request.

`/gaffer:pre-review` runs by hand too, against the current branch's open pull request: it marks the pull request ready only if it was a draft.

**The repository's own review must wait for the draft.** The pre-review only helps where the posted review runs when a pull request is marked ready, not when it is opened: a workflow that skips drafts and runs on `ready_for_review`. That is the repository's to configure; the plugin ships no workflow. A branch that edits `REVIEW.md` is pre-reviewed by the branch's copy, where a review in CI uses `main`'s.

## The record

Where a repository's `main` names a stats repository in `.gaffer/chain.json` (*The settings file*), every automated review run on a pull request leaves a record of what it found and what it cost, and every closed pull request a `Closed` record of its size. Each is shipped to the stats repository as it is made, where no reviewing run reads it, and the stats repository builds its extracts from them (*Setting up a stats repository*). No count or cost recorded for a pull request is written to its description, comments or reviews, or to the repository's files or branches. A repository that names no stats repository keeps no records. `/gaffer-stats:pr-summary`, a command of the companion plugin `gaffer-stats` ([`README.md`](../README.md) → *gaffer-stats*), is how to read one pull request's records: it prints every record kept for the pull request, run by run, and the totals, from the stats repository's `records/<owner>/<repo>/<pr>/` folder, and writes nothing.

**What a record holds:** which run it was, when it ran, the commit it reviewed, the gaffer commit that ran it, the gaffer and Claude Code versions, the chain run it was part of, how long it took, how it ended, the run's tokens and cost, and its findings counts — `critical`, `major`, `minor`, `mechanical`, `fixed` and `left`, each a number, "not looked for", or unreadable. The cost is a result object holding only its token and cost figures, so no report text leaves the machine. The counts are a model's own report; the costs come from Claude Code.

A review run's record — `Verify`, `Pre-review`, `PR Review` and each follow-up round — also lists its findings one by one (*What a finding entry holds*, below), and those entries are the counts' source. **A record's `items` hold the claims the run made about the pull request's code, in a one-line summary and a file path each. Records, summaries, file paths and pull request titles included, are as visible as the stats repository they are shipped to:** a private stats repository keeps them from the world, and a public one publishes them. Name a stats repository only where that visibility is acceptable for every source repository that ships to it.

**Schema 2** is the one record schema ([#143](https://github.com/FrankRay78/gaffer-claude/issues/143) holds the contract), and [`stats/pr-record.sh`](../stats/pr-record.sh) `make` writes nothing else. Beside the run, time, commit, cost and counts, a record has:

- `id`, a version 4 UUID made with the record and never changed, so a record delivered twice is stored once;
- `model` and `effort`, neither ever `null`: `make` requires `--model` and `--effort` and refuses a call without either. `model` is the pinned model the run's own session ran on, such as `claude-sonnet-5-5`, read from the `system`/`init` message that opens the session in the result file, never from the cost's `modelUsage`, which holds the subagents' models too. Where the file is missing or unreadable, or holds no such message, as for a stage that failed before replying, `model` is the `--model` value as passed, which may be an alias. `effort` is always the `--effort` value as passed. A result file holds the session where it is a claude-code-action execution file, or the output of `claude -p --output-format json --verbose`, as the chain runs claude;
- `gaffer`, the commit of the gaffer checkout that made the record: the one `pr-record.sh` itself is in, which is the checkout the stage ran from where the caller loads gaffer and runs the script from the same clone. It is how a change in cost or in findings is put down to a change in the prompts. `make` stops, making no record, where that directory is not a git checkout;
- `gafferVersion`, the version of the `gaffer` plugin in that same checkout, as its `plugin/.claude-plugin/plugin.json` gives it: a label to read, where `gaffer`, the commit, is what tells two versions apart. It is left out where the version cannot be read, as where the file is missing or is not JSON; `make` still makes the record, and prints a warning on stderr naming the run;
- `claudeCodeVersion`, the Claude Code version the run reported, read as `claude_code_version` from the same `system`/`init` message as `model`. It is left out where the run reported none, as for a stage that failed before replying, and where a record cannot carry the one it reported;
- `chainRunId`, on a chain's records alone: a version 4 UUID the chain makes once per run, with `pr-record.sh new-id`, the same on every record of that run and different for every other run. `make` takes it with `--chain-run-id`, which refuses anything but a version 4 UUID. The records of a repository's workflows and `Closed` records are part of no chain run and have none;
- `outcome`, `succeeded` or `failed`, and on a failure `reason`, the short reason the stage's own verdict gave ([`verdict-schema.md`](../plugin/contracts/verdict-schema.md)), left out where it gave none. A reason is one line, made of the stage's text with every control character, line and paragraph separator and bidirectional override made a space, trimmed and cut to 200 characters. A failure's other causes, such as a stall or an error reply, give no reason, since their closing lines can quote the report. A record is a success unless it is made `--outcome failed`;
- `durationMs`, `durationApiMs` and `turns`: the run's wall-clock duration, its API duration and its number of turns, as the last result message of the run's reply gave them, each left out where the reply did not give a whole number for it;
- `options`, on a `PR Review` or `Review <n>` record alone: `{"withNotes": <true or false>}`, whether the run was made with `--with-notes`, since a run without it looks for no Minor notes and its counts are not comparable with one made with it (*Which are `null` from a choice*, below). `make` is told which with `--with-notes` or `--without-notes`, and refuses a review's record without one, and any other run's with one. A stage with no such option records none; the chain's `Pre-review`, which always passes the flag to its review, is one;
- `title`, on the chain's `Raise PR` record alone: the pull request's title as GitHub held it when the chain shipped its records, read in the lookup that confirms the pull request is this run's (*How the chain sends its records*, below), never from raise-pr's verdict. It is cleaned as the `Closed` record's title is: control characters, line and paragraph separators and bidirectional overrides made spaces, cut to 256 characters. A later rename changes no stored title. `make` takes it with `--title`, which it refuses for any other run, and a record made without one, or with an empty one, has none. Review records carry none, and neither does the bundle itself;
- on a `PR Review` or `Review <n>` record made with `--review-from-report`, `review`: the `risk` tier and `humanReview` level from the findings line ([`verdict-schema.md`](../plugin/contracts/verdict-schema.md) → *The findings line*), each left out where the line has none or words it otherwise;
- on a `PR Review` or `Review <n>` record made with `--review-id <id>`, `reviewId`: the GitHub id of the review the round posted, which is how a later round names the findings it raised (*What a finding entry holds*);
- on a `Verify`, `Pre-review`, `PR Review` or `Review <n>` record whose findings line or verdict listed its findings, `items`: one entry per finding the run raised, and on a `Review <n>` record `settled`, the outcomes it recorded against earlier findings;
- `truncated`, `true`, on a record shipped without its `items` and `settled` because it alone passed a dispatch's input cap (*Shipping to a stats repository*); the counts and the cost stand.

### What a finding entry holds

A review run — the chain's `Verify` and `Pre-review`, `PR Review` and each follow-up round `Review <n>` — records every finding it raised, not only how many: each is one entry of the record's `items`, and what the run said about it is all the entry has. The entry of a finding is in the record of the run that raised it, so its **stage** is the record's `run`, the **commit it reviewed** the record's `commit`, and its **model** and **effort** the record's. The fields of an entry, and of a follow-up round's `settled`, are stated in [the verdict schema](../plugin/contracts/verdict-schema.md#what-a-finding-entry-holds), which the commands that write them read.

`pr-record.sh make` repairs three cosmetic slips before it holds an entry to those fields, so that none of them costs the record anything else: an entry's `severity`, `kind`, `verdict`, `outcome` and `reason`, and a settled finding's `outcome`, are put in lower case; a `summary` longer than 200 characters is cut to its first 200; and a `file` that is not a path as the schema describes one is made `null`, with its `line`. Capitals are converted and meanings are never guessed: a value still not on its list, such as a `severity` of `Important`, is not mapped to one that is. `make` repairs nothing else, and `check` repairs nothing.

**A follow-up round's `settled` adds to earlier findings.** The earlier round's record is never edited; a later record only adds a word on the finding.

**The counts are derived from the entries**, wherever a run lists them, so a record's counts and its detail never disagree: `pr-record.sh make` takes `critical`, `major`, `minor` and `mechanical` as the number of `confirmed` entries of that severity, never counting a rejected or unverified one, whatever counts the run gave. `fixed` and `left` keep the meaning they have for the stage (*Reading the findings counts*): a `PR Review` leaves every entry it counted and fixes none; a `Verify` or `Pre-review` fixes the confirmed entries recorded `fixed` and leaves the other confirmed ones, a `Verify` Suggestion left unapplied among them; a follow-up round fixes the earlier findings it settled `fixed` or `no-change-needed`, and leaves those it settled `open` and its own confirmed `critical` and `major` entries, never its notes. A count the run gave as `null`, not looked for, stays `null` while no entry contradicts it. `check` holds a stored record to the same derivation. An entry the shape check would still refuse after `make`'s repairs (*What a finding entry holds*) costs the record all its entries and settlements, never its cost or its counts, which stand as the run gave them; `make` still makes the record, and prints a line on stderr naming the run and saying its entries were dropped.
`pr-record.sh close <pull-request-url>` makes the `Closed` record of a closed pull request from GitHub alone, checking nothing out: its `title` (control characters, line and paragraph separators and bidirectional overrides made spaces, cut to 256 characters), whether it `merged`, when it closed (`closedAt`, also the record's `at`), and the lines added and deleted as `code`, `tests` and `docs`, counted from GitHub's list of its files. A file matching one of the `tests` patterns of `stats.lines` in `main`'s `.gaffer/chain.json` (*The settings file*) is tests, else one matching a `docs` pattern is docs, else it is code; with no `lines`, or no file, `docs` is `**/*.md` and `tests` is empty. A repository with no `main` branch, or a pull request whose files GitHub will not list in full (over 3,000), gets no `Closed` record. In a pattern `**/` is any number of directories, a trailing `/**` everything under one, and `*` and `?` match within one path segment. Its `commit` is the merge commit, or the head commit of a pull request closed unmerged. It has no `cost`, `findings`, `model`, `effort`, `gaffer`, `gafferVersion`, `claudeCodeVersion`, `chainRunId`, `outcome`, duration, `turns` or `options`.

`bundle --repo <owner>/<name>` bundles records as `{"schema": 2, "repo", "pr", "records"}`. `repo` holds the repository's name as GitHub spells it, case included, which the chain and `ship-record.yml` each set whatever casing the pull request's URL or the bundle they were handed used. `check` holds a bundle to that shape: no key the schema does not name, every string but a title and a reason to a pattern, every count, duration and turn number to a whole number, a `model`, an `effort`, a `gaffer` and an `outcome` on every run record, none of them `null`, a `chainRunId`, `gafferVersion` and `claudeCodeVersion` on a run record alone, each optional, a `reason` only on a failure, a `review` only on a review record, a run record's `title` only on a `Raise PR` one, `options` on every review record and no other, a `close` only on a `Closed` one, and entries as *What a finding entry holds* describes them: every field to its list or bounds, counts equal to what the entries give, `settled` and `reviewId` on a review round alone, and `truncated` only where there are no entries. It refuses a schema 1 bundle, which nothing keeps any more.

### Shipping to a stats repository

A repository whose `main` names a stats repository in `.gaffer/chain.json` (*The settings file*) ships its schema 2 records there, one bundle per dispatch, to the stats repository's `gaffer-record.yml`, with the inputs `pr` and `record`. `pr-record.sh stats-repo <owner>/<name>` prints the stats repository `main`'s settings name, reading them through the API, and prints nothing where they have no stats entry; `pr-record.sh ship <stats-repo> <bundle-file>` checks the bundle passes `check`, then dispatches it.

**A dispatch's inputs together are capped** at about 65,000 characters, and `ship` sends at most 60,000 in the `record` input. Past that, it sends **one dispatch per record**: each is a bundle of one record that `check` can validate alone, so the stats repository reassembles nothing. A single record that would pass the cap alone — a round that would need about 150 findings — is still shipped, **without its `items` and `settled` and marked `truncated: true`**, keeping its id, cost and counts: a run's cost is never lost because of its findings. A record still past the cap without its entries is refused, and nothing is dispatched. Splitting one record's entries across dispatches is not done: it would need reassembly state in the stats repository.

A workflow ships through the plugin's reusable [`ship-record.yml`](../.github/workflows/ship-record.yml), called as its own job after the job that made the records, which hands the bundle over as a job output; the file's header shows the call. With no stats entry on `main` it does nothing and succeeds. Otherwise it checks the bundle is for the calling repository and the pull request named, mints a token from the GitHub App whose ID and private key the caller passes as `GAFFER_STATS_APP_ID` and `GAFFER_STATS_APP_KEY`, and dispatches. The App is installed on the stats repository alone, with Actions: write, and the two secrets are passed only to the shipping job. The calling job grants `contents: read`, for reading `main`'s settings. It checks out nothing of the pull request's and runs no agent. A run that names a stats repository but lacks either secret fails, as does a bundle it refuses or a dispatch GitHub refuses. What the stats repository's own run then makes of the bundle shows only in that repository's runs.

**Who records:**

- **The chain** records every stage that started — `Build`, `Verify`, `Raise PR`, `Pre-review` — once it has a pull request to keep them under, each with the outcome it ended in and, where the stage's own failed verdict gave one, its reason. Verify's and pre-review's counts, and the findings they list one by one, come from the `findings` of their success verdicts ([`verdict-schema.md`](../plugin/contracts/verdict-schema.md)); a stopped `Verify` run lists none; a verdict without readable ones, and a failed stage, leave them unknown. Build and raise-pr review nothing.
- **A repository's review workflows** record `PR Review` and each follow-up round, `Review 1` onwards, once the round is confirmed posted, from the findings line that ends its report, each naming the model it ran on, its effort and the risk tier and human-review level the report gives.
- **A repository's close workflow** records `Closed` when a pull request closes, with `pr-record.sh close <pull-request-url>`.
- **A command run by hand** records nothing.

**How the chain sends its records.** As the run ends, success or failure, where there is a pull request and `main` names a stats repository, the chain ships all its records there, once, with your own `gh` login: each naming the model and effort its stage ran on (`model`, above) and all carrying the one `chainRunId` of the run, to the stats repository's `gaffer-record.yml` (*Shipping to a stats repository*). The chain checks the records' shape before sending and treats an accepted dispatch as kept: it does not wait for the workflow, which fails its own run otherwise.

- **The stats entry is the opt-in.** The chain reads `main`'s `.gaffer/chain.json` through the API, as the workflows do, whatever settings file the run was handed. Where it names no stats repository, the chain sends nothing, and once the pull request is confirmed as this run's (below) says so in one line; where it cannot be read, the records are not kept, and the run says why.
- **Which pull request.** A full run's is the one raise-pr's verdict names. A partial run's is the branch's open one as the chain reads it from GitHub, never one a verdict names (*Starting from a stage*).
- **Only for a pull request confirmed as this run's.** A model wrote raise-pr's verdict, so the chain sends records only when that pull request is on origin's repository, under its current name, and is the one `gh` finds there for the checked-out branch; that same lookup reads the title the `Raise PR` record carries. If a full run's pre-review verdict names a different pull request, none are sent.
- **Records not kept fail nothing.** Where origin is not on GitHub, the stats repository has no `gaffer-record.yml`, or the dispatch is refused, the chain says in one line that its records were not kept; the run's outcome and exit code are what the stages made them. The chain never writes the description, and prints no cost or findings figures: they are read on the stats repository.

### Setting up a stats repository

A stats repository keeps the records one or more source repositories ship, and the extracts built from them. Nothing in it is written by hand but a correction to a record and, where its owner wants one, the list of sources it accepts (*Which sources it accepts*, below).

1. **Create the repository**, private or public, with a `main` branch.
2. **Copy the two workflows** from [`stats/templates/`](../stats/templates/) into its `.github/workflows/`, unchanged: `gaffer-record.yml`, which a source repository dispatches with the inputs `pr` and `record`, and `gaffer-rebuild.yml`, run by hand. Each loads gaffer from its `main` and runs [`stats/stats.sh`](../stats/stats.sh). They share one concurrency group that queues every run (`queue: max`), so commits land one at a time.
3. **Create a GitHub App** with the repository permission Actions: read and write, and install it on the stats repository alone. In each source repository, add its ID as the secret `GAFFER_STATS_APP_ID` and a private key as `GAFFER_STATS_APP_KEY`, and pass both only to the shipping job (*Shipping to a stats repository*).
4. **Name it** in each source repository's `.gaffer/chain.json` on `main`, as `stats.repo` (*The settings file*), with `stats.lines` if Markdown is not the only documentation or there are tests to count apart.

**Which sources it accepts.** A stats repository with no `sources.txt` at its top stores the records of any repository that sends them. With one, it stores a delivery only where the repository its bundle names matches an entry. The owner edits the file by hand and commits it to `main`. It is plain text, one entry per line; blank lines are ignored, and there is no comment syntax:

```text
octocat/app
octocat/eval-*
```

- An entry is an owner, one `/` and a name, written in the characters a record's repository name may use (letters, digits and `-`, and in the name `.` and `_` too), plus `*`.
- An exact `<owner>/<name>` matches that repository. In a pattern, `*` stands for any characters, or none, within the owner or the name, and never across the `/`: `*/*` matches every repository, and a bare `*` is not a valid entry.
- Capitals count, in names and in patterns: spell an entry as GitHub spells the repository. A renamed or transferred source repository needs its entry changed too.
- The file must be named `sources.txt` exactly. Saved under any other name it is no list, and everything is accepted.

**What a refusal looks like.** The delivery's `gaffer-record.yml` run fails, nothing is stored and `out/` is unchanged. Its log reads `stats: <owner>/<name> is not on the list in sources.txt; nothing was stored.` A list that is present but empty, cannot be read or holds an entry that is not valid refuses every delivery, and the log says which. The sender is not told: its own run still succeeds. Once the list is corrected, re-run the failed run, which reads the list as `main` then holds it, and its records are stored. Records already stored stay and are still built from, whatever the list says, and `gaffer-rebuild.yml` does not read it.

**The list guards against mistakes only**, such as a copied repository whose settings still name this one. A record states its own source, so anyone who can dispatch the workflow can name a listed repository.

What it holds:

- `records/<owner>/<repo>/<pr>/<at>-<run>-<id8>.json` — one schema 2 record per file, `<at>` the record's time with its colons made dashes, `<run>` its run in lower case with spaces made dashes (`raise-pr`, `review-2`), `<id8>` the first 8 characters of its `id`. `gaffer-record.yml` checks a bundle, refuses one whose `pr` is not its input's or whose repository is not accepted (*Which sources it accepts*, above), and writes each record whose file does not exist yet and whose `id` the pull request's folder does not already hold: a record delivered twice is stored once. A pull request's records join an existing folder whose name differs only in case, which keeps its spelling; where several match, one already holding the pull request wins, then one spelled exactly as sent. Folders already split stay as they are, and a record any of them holds is not written again.
- `out/`, regenerated whole by every run of either workflow that is not refused, in the same job that stored the records. Every extract lists its rows in one order: by repository, then by pull request number from lowest to highest, then, within a pull request, by the time its records were made, oldest first.
  - `costs.csv` — one row per pull request with a `Closed` record.
  - `findings-counts.csv` — the same rows, with each reviewing stage's findings counts. Both files start with the `Repo` and `PR` columns, so they join on them; *The columns of the extracts*, below, describes every column.
  - `findings.csv` — one row per finding any record lists, see *The findings extract*, below.
  - `records.jsonl` — every record on a line of its own, with its `repo` and `pr`.
  - `build-errors.txt` — only where the build left files out: how many, and each one's path (*What a build leaves out*, below).

**What a build leaves out.** A bundle is checked against the schema once, as it is stored. A build does not check stored records again, so a record an earlier schema allowed is still built from, a value that is missing or of a type the extracts cannot show reading as blank. A build leaves out only what it cannot read:

- a file that is not one JSON object, or in which, where present and not `null`, `cost`, `cost.usage`, `cost.modelUsage` or one of its models, `close`, `close.lines` or one of its three classes, or `review` is something other than an object, or `items` or `settled` something other than a list of objects;
- a file that is not at `records/<owner>/<repo>/<pr>/<name>.json`, `<pr>` a pull request number: a hidden or other stray file, or one in a misnamed folder;
- an empty pull request folder;
- where a pull request's folder holds more than one file with one `id`, every one but the file whose name sorts last.

What is left out stays where it is, unchanged. The build names each path in its output and in `out/build-errors.txt`, and the run is still green, so look for that file before reading the extracts. A pull request's row is computed from the records that are left, so a left-out record reads as a stage that did not run.

**Correcting a record** is a hand edit to its file, committed to `main`; then run `gaffer-rebuild.yml`. Git keeps the original. The correction can be pushed while deliveries are running: a run of either workflow whose push is refused starts again from the new `main`, and fails only when 3 pushes are refused.

### The columns of the extracts

`costs.csv` and `findings-counts.csv` have one row per pull request with a `Closed` record, and the same rows in the same order, keyed by `Repo` (`<owner>/<name>`) and `PR`. A cell is empty where nothing was recorded: a stage that did not run, or a run whose figure could not be read. A stage's cost, tokens or findings cell that covers several runs is empty if any run it combines could not be read, so a partial sum never looks like the whole; a subtotal or total adds whichever of the cells beside it have figures. A text field a spreadsheet would read as a formula is opened with a quote mark.

**`costs.csv`**

- `Repo`, `PR`, `Url`, `Merged` (`true` or `false`) and `Closed`, the date.
- `CodeLines`, `TestLines` and `DocsLines` — lines added plus deleted, sorted by the source repository's `stats.lines` patterns.
- `Risk` and `HumanReview` — from the first `PR Review` round.
- `BuildCost`, `VerifyCost`, `RaisePrCost` and `PreReviewCost` — each chain stage's API cost in dollars, a stage run more than once summed; `ChainSubtotalCost` is the four added.
- `ReviewCost` — the first review's cost; `FollowUp1Cost` — the next round's; `FollowUp2Cost` — every later round, summed; `ReviewSubtotalCost` is the three added.
- `RefreshCost` — every `Refresh` record, summed. Gaffer no longer makes one; a stats repository still accepts and reports those it is sent or already holds. `TotalCost` — the two subtotals and `RefreshCost` added.
- `TotalTokensMillions` — every run's tokens, cache reads and writes included, in millions to a tenth; empty where any run's could not be read in full.
- Every subtotal and total is the sum of the cells beside it.

**`findings-counts.csv`** has `Repo` and `PR`, then six columns for each of five stages: `Verify`, `PreReview`, `PrReview`, `FollowUp1` and `FollowUp2`, each followed by `Critical`, `Major`, `Minor`, `Mechanical`, `Fixed` and `Left` (`VerifyCritical`, `FollowUp2Left`). `FollowUp1` is the first follow-up round, `Review 1`, and `FollowUp2` every round after it. Each cell is the count the stage's record holds. Where a stage ran more than once, or `FollowUp2` covers several rounds, `Critical`, `Major`, `Minor`, `Mechanical` and `Fixed` are summed across its runs and `Left` is the latest run's, since it counts what was still open after that run. A cell is empty where its count was not looked for (`null`) or could not be read (*Reading the findings counts*, below), and a stage that did not run has empty cells. `Fixed` and `Left` mean different things for different stages: `PrReview` never fixes anything, so its `Fixed` is empty, and its `Left` is every item it counted; for `Verify` and `PreReview`, `Fixed` is the items the stage fixed and committed and `Left` the items it counted and did not fix; for a follow-up round, `Fixed` is the earlier findings it recorded fixed or justified and accepted, and `Left` every finding still open after it, new ones included. The counts of different stages overlap, so do not total them across stages.

### The findings extract

`findings.csv` has one row per finding of every record that lists them, whatever the pull request's state, and starts with the `Repo` and `PR` columns the other extracts do: `Repo`, `PR`, `Stage` (the record's `run`), `Commit`, `Model`, `Effort`, `Review` (the review's id, where it has one), `N`, `Severity`, `Kind`, `File`, `Line`, `Summary`, `Verdict`, `Outcome` and `Reason`. Group it by stage, kind, model, effort and pull request to see where the noise comes from, which problems recur, and how each stage, model and effort does. A cell is empty where the entry has nothing: a rejected finding has no `Outcome`, a finding about a whole pull request no `File`. Text is quoted, a quote doubled and a formula opened with a quote mark, as in the other extracts.

**The outcome is the latest word on the finding.** A finding a review posted is named by its review's id and its number; the `settled` entries of the later rounds of the same repository and pull request that name it say what happened to it, and the one made last, by the time of its record, is its `Outcome`. The records are never edited. A finding no round settled shows as the run recorded it; where its outcome is `open` and the pull request has a `Closed` record, it shows as `left` with the reason `unresolved-at-close`. A `Verify` or `Pre-review` entry has its stage's own outcome and is settled by nothing. A record shipped `truncated` has no rows, and its counts are in `findings-counts.csv`.

### Reading the findings counts

A record's `findings` is one run's own report of what it found, in the run's own terms. Each count is one of three things:

- **A number** — the run looked for that kind of item and counted this many. `0` means it looked and found none.
- **`null`** — the run did not look for that kind of item, which is not the same as `0`: it says nothing about whether there are any.
- **Missing** — the run should have given a count and it could not be read: its report ended without a readable one, or the run failed. A record with no `findings` at all is a run whose report gave no counts.

**What the counts are.** `critical` and `major` are findings of each severity. `minor` and `mechanical` are notes: observations below a finding, split into those needing a judgement call and mechanical ones. `fixed` is the items the run fixed and committed, and `left` the items it counted and did not fix.

**Verify rates on its own scale.** Its Blocker is counted as `critical`, Important as `major`, and Suggestion as `minor`.

**A review round counts in its own terms.** Every item a `PR Review` counts is left on the pull request for the author. A follow-up round, `Review 1` onwards, counts as `critical` and `major` only the findings new in that round; its `fixed` is the earlier findings it recorded fixed or justified and accepted, and its `left` is every finding still open after it, new ones included.

**Which counts are `null` from the type of run**, on every pull request:

- **`fixed` on `PR Review`** — a review posts findings and fixes nothing.
- **`mechanical` on `Verify` and every follow-up round** — verify has no mechanical category, and a follow-up round does not split its notes into minor and mechanical.
- **Every count on `Build`, `Raise PR` and `Refresh`**, which review nothing.

**Which are `null` from a choice**, and so do not mean there are none:

- **`minor` and `mechanical` on `PR Review`, and `minor` on a follow-up round**, when the run was started without `--with-notes`: it looked for no notes. The chain's `Pre-review` always passes it.
- **Every count on `Verify`**, when none of its reviewers ran, as where the repository's conventions give a branch's diff no code review; it then lists no findings either.

**Do not total them.** The runs overlap: pre-review can find again what verify left, and the posted review what pre-review left, so the same defect may be counted by more than one run.

### Recording in a repository's workflows

The plugin ships no workflow for a source repository to copy; [`stats/pr-record.sh`](../stats/pr-record.sh), run from a clone of the plugin's `main`, does the work, and [`ship-record.yml`](../.github/workflows/ship-record.yml) ships what it makes (*Shipping to a stats repository*).

- **A review round**, after the post-condition check of the workflow that runs it ([`unattended.md`](unattended.md) → *Checking the result*): `pr-record.sh make --run "PR Review"`, or `--follow-up <n>`, with `--findings-from-report`, `--review-from-report`, `--with-notes` or `--without-notes` as the round was run, the run's execution file as `--result`, the stage's `--model` and `--effort`, and `--review-id <id>`, the GitHub id of the review the round posted (the newest marked review at the commit the run reviewed, read back by the post-condition check), so the record names the model and effort of the round and carries its risk tier, human-review level, whether it ran with notes, the review's id and its findings entry by entry (a round is recorded only once its post-condition holds, so its record is a success), then `bundle --repo "$GITHUB_REPOSITORY"` and `check`, the bundle handed to the shipping job as a job output.
- **A close**, on `pull_request: closed`, checking out nothing of the pull request's: `pr-record.sh close <pull-request-url>`, then the same.

A failed record or ship step is reported in its own run and changes no review's posting or exit code.

### Recording a review run by hand

A command run by hand records nothing by itself. A `PR Review` or follow-up round run headlessly can be recorded afterwards with [`stats/pr-record.sh`](../stats/pr-record.sh), from the gaffer checkout whose `plugin/` folder the run loaded, since the record names that checkout's commit:

- **Run it as the chain runs a stage**, with `claude -p … --output-format json --verbose`, and keep the reply: it is what `make --result` reads.
- **Record it only once its post-condition holds** ([`unattended.md`](unattended.md) → *Checking the result*). The new review gives `--commit` and `--review-id`.
- **Make, bundle and ship it.** `make` and `bundle` take what a workflow gives them (*Recording in a repository's workflows*, above). `stats-repo` prints the stats repository `main` names, and `ship` sends the bundle there with your own `gh` login, so it needs no GitHub App.

[`evals.md`](evals.md) gives these as commands, for eval runs.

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
  "stack": false,
  "state_dir": "~/.local/state/gaffer-chain/my-repo-runner",
  "stats": {
    "repo": "my-org/my-repo-stats",
    "lines": { "tests": ["**/*.tests.sh"], "docs": ["**/*.md"] }
  }
}
```

Every stage's model and effort default to the chain's own [`chain/chain.json`](../chain/chain.json), the one place they are named, which gives every stage both. A repository names only what it changes: a row, or one field of a row, in its own `stages` is read over the chain's, and a stage it leaves out runs on the chain's row. With no settings file at all, every stage runs on the chain's rows.

| Key | Read by | Default | Meaning |
|---|---|---|---|
| `clone` | runner | none — required | The runner's dedicated clone of the repository, where the destructive reset runs. `~/` is the user's home. |
| `writers` | runner | none — required | The accounts whose issues may be built, as `<Type>:<login>` the way GitHub's GraphQL names them. An issue that anyone else raised, edited, retitled, last labelled ready, or commented on is skipped; the runner's own comments, such as a park comment, do not count, so its account need not be listed. List no account an agent acts as when it reads text other people can write — the Claude app's `Bot:claude`, which `@claude` runs as, is one, and so is the bot a CI workflow posts as — because an issue it writes or labels would be built unread. So an issue `@claude` has commented on, edited or labelled, or one a workflow confirmed, is skipped: confirm issues meant for the chain by hand, keep `@claude` off them, or raise a fresh issue. The runner reads its own login with `gh api user`, so `gh` must be signed in as a user account; an app or Actions token is refused. With none named, no issue is ever built, which is what keeps a runner on a public repository from building a stranger's issue. |
| `labels.ready`, `labels.parked` | runner | `ready`, `parked` | The opt-in label the runner selects on, and the one it applies when a run fails. `ready` is what `/gaffer:confirmissue` applies, so the default queues every confirmed issue; name another to confirm and queue separately. |
| `stages.<stage>.model`, `.effort` | chain, runner, workflows | the stage's row in `chain/chain.json` | Each stage's model and reasoning effort, read over the chain's row field by field. The stages are the ones the chain's file names: the chain's four and the stages a workflow starts — `review-pr`, `review-followup`, `claude-mention`, `reviewissue` and `confirmissue`. Any other name is refused as a typo. A row that leaves a stage without a non-empty string model, or with an effort other than `low`, `medium`, `high`, `xhigh` or `max`, is refused, as is a chain file that does not give every stage it names both, or lacks one of the chain's four: `chain.sh` exits 78 before any stage, the runner refuses before it selects an issue, and a workflow's lookup fails with nothing on stdout. Unlike `skip_permissions` and `labels`, `null` here does not mean the default: a row or field set to `null` or `false` replaces the chain's and is refused, so delete the key to keep the chain's value. A workflow reads its row with `stage-flags.sh` (*Workflow stages*). A command run by hand keeps the session's model; these bind only unattended runs. |
| `skip_permissions` | chain, runner | `false` | Whether every stage runs with permissions skipped, as `--skip-permissions` does; the option can switch the skip on but not off. See *Permissions*. |
| `stack` | chain, runner | `false` | Whether each issue is built on top of the open pull requests, and the finished one linked to them (*Stacking pull requests*). `true` or `false`; any other value, `null` included, is refused before anything runs. |
| `state_dir` | runner | `$XDG_STATE_HOME/gaffer-chain/<clone name>`, or `~/.local/state/…` | Where the runner keeps its lock and `logs/`, outside the clone. Per clone, so two repositories on one machine never share a lock or mix logs. |
| `stats.repo`, `stats.lines` | chain, workflows, `/gaffer-stats:pr-summary` | none — no records are shipped | The stats repository, as `<owner>/<name>`, that the repository's run records are shipped to, and the path patterns that sort a changed file into `tests` or `docs` when a closed pull request's lines are counted: a file matching a `tests` pattern is tests, else one matching a `docs` pattern is docs, else it is code. A field of `lines` left out, or `null`, takes its default: `docs` is `**/*.md` and `tests` is empty. The runner only checks the entry's shape, and refuses a `repo` that is not `<owner>/<name>` or a field it does not know. `chain.sh` reads `repo`, through `stats/pr-record.sh stats-repo`, to ship its records; so do the reusable `ship-record.yml` and `/gaffer-stats:pr-summary`; `pr-record.sh close` reads `lines`. |

`chain.sh` reads only `stages`, `skip_permissions` and `stack`, and of `stages` only the rows of its four stages, though it refuses a name it does not know; from `.gaffer/chain.json` in the current directory when it exists (a committed one, in a run that starts after build, as local `main` holds it: *Starting from a stage*) or from `--settings <file>`; without either it runs on the chain's rows, with permissions not skipped. `--dry-run` names each stage's model and effort and the file or files they came from, and refuses what a real run would. Both scripts refuse a file that names `pre_review`, a key that no longer exists, and say so. `chain-next.sh` is handed the file and refuses it when a required key is missing, a value has the wrong shape, or a key is one it does not know — a misspelt key would otherwise be a silently applied default. It checks the rows of the chain's four stages as `chain.sh` does, each the file's `stages` row read over that stage's row in `chain/chain.json`, so a file the chain would refuse is refused before anything is selected, in report mode too.

Where the file `chain-next.sh` is handed sits inside a git checkout — as the clone's own `.gaffer/chain.json` does — it fetches that checkout's `origin` and reads the file as `origin/main` holds it at the same path, never the copy on disk: a branch an earlier firing left checked out, or an edit left uncommitted, decides nothing, and a broken one stops nothing. It refuses, before anything is selected, when the fetch fails, when `main` has no file at that path, when `main`'s copy is invalid, and when `main`'s `clone` names another checkout than the one the file sits in. A file outside any checkout is read as it stands.

**Where you can't commit the file**, each reader has its own answer. A hand run of `chain.sh` reads `.gaffer/chain.json` from the working tree (a committed one from local `main`, in a run that starts after build), or the file `--settings` names; since it refuses a tree `git status` shows changes in, an uncommitted file there must be git-ignored or excluded. The runner reads `origin/main`'s copy for a file inside a checkout, so give it a file outside any checkout, such as `~/.config/gaffer/<repo>.json`. A git-ignored file in the runner's clone cannot work: the runner refuses it because `main` has none, and its reset (`git clean -fdx`) deletes it. A workflow reads `origin/main`'s copy and nothing else, so that a pull request cannot change the model its own review runs on; a repository that carries the workflow can carry the file, or the workflow can pass its own `--model` and `--effort`.

## Workflow stages

A repository's own workflows — a pull request review, a follow-up round, an answer to an `@claude` mention — take their model and effort from the same rows, so the chain's file, with the repository's read over it, says what every unattended stage runs on. A workflow runs the chain's lookup from its checkout, with `origin/main` fetched:

```bash
args=$(bash "$GAFFER/chain/stage-flags.sh" review-pr)   # prints --model <model> --effort <effort>
```

and passes what it prints to claude ahead of its other flags. `$GAFFER` is the clone of the plugin's `main` the workflow already loads its commands from.

- **Main's copy is read**, never the checkout's: `.gaffer/chain.json` as `origin/main` holds it, over `chain/chain.json` from the trusted clone. A pull request that edits or adds the file does not change the model its own review runs on; the change takes effect on merge.
- **The chain's row stands in** for a stage `main`'s file has no row for, and for a field a row leaves out, and for every stage when `main` has no file.
- **A row claude could not run on stops it.** A row without a non-empty `model` and an `effort` of `low`, `medium`, `high`, `xhigh` or `max`, a stage the chain's file does not name, a chain file that is missing or malformed, and a checkout with no `origin/main` each fail with nothing on stdout and a message naming the stage or the file, so the workflow stops before claude starts rather than run on whatever claude's default is.
- **The stage names** are the ones *The settings file* lists. A workflow may look up any of them; `chain.sh` refuses a file naming any other.
- **`reviewissue` and `confirmissue`** are for a repository's own issue workflows: the plugin ships no workflow that runs them, and neither the chain nor the runner looks their rows up. A workflow that runs `/gaffer:reviewissue` or `/gaffer:confirmissue` looks its row up as above.

## `chain-next.sh` — the runner

```bash
bash /path/to/gaffer-claude/chain/chain-next.sh [--dry-run] <settings-file>
```

One firing. The runner is GitHub-only: it selects and parks issues with `gh` itself, loads no tracker skill, and refuses a `tracker` setting as a key it does not know. It picks the lowest-numbered open issue carrying the ready label that is not parked, has no open pull request linked to it (by `Closes` or by a `feature/<N>-` branch), has no open blocking issue in GitHub's issue dependencies (with `stack` on, a blocker of this repository whose pull request is in the stack the issue would be built on counts as met), and was raised, edited, retitled, last labelled ready and commented on by nobody outside `writers` — a comment counts even after it is deleted, and the runner's own comments do not count. An edit history too long to read in full, or no record of who added the ready label, also skips the issue. Then it resets the dedicated clone to the latest `origin/main` (`checkout -f`, `clean -fdx`, local `feature/` branches whose upstream is gone deleted; `attempt/` branches are kept), sets aside any `feature/<N>-*` branch an earlier attempt left as `attempt/<N>-<stamp>`, and runs `chain.sh` there (with `stack` on, handing it as `--base` the branch it judged the blockers against), logging to `logs/<N>-<stamp>.log` in the state directory. On success the issue has an open pull request. On failure the issue is labelled parked with a comment naming the failed stage, the reason, the log, the kept attempt branch, any branch that was pushed without a pull request, and any draft pull request a failed pre-review left open; removing the label has the next firing build it again from scratch, except where a draft is open — then the comment says to finish the draft or close it first. A usage-limit stop is parked too, with a comment saying nothing on the issue needs looking at. `--dry-run` names the issue the next firing would build and the base it would build on, and changes nothing on GitHub or in the clone's branches and working tree; it does fetch, as a firing does, which moves only the remote-tracking refs of the checkout the settings file sits in — the clone, unless the run refuses.

The runner never merges, never pushes and never deletes anything on GitHub; only the chain's raise-pr and pre-review stages push. It changes nothing but the clone's remote-tracking refs when nothing is eligible, when another firing holds the lock, or when a GitHub query fails — every query fails closed, selecting nothing rather than guessing. A fault in its own setup — the settings, the plugin checkout, the clone, a missing tool — is refused before anything is selected, so no issue is parked for it. So is a clone `gh` resolves to another repository than its `origin`, as a fork clone with an `upstream` remote or `gh repo set-default` does: the runner's own `gh` calls name no repository, while the tracker skill sends every issue call to `origin`, so the runner would select and park one repository's issue while the chain builds the other's. `gh repo set-default <origin's owner/repo>` in the clone makes them agree. Origin's repository is compared under its current name, so a clone whose origin URL predates a rename or transfer is not refused for it. `chain.sh` run by hand makes no such check, and needs none for the pull request: raise-pr opens it on origin's repository, and pre-review finds it there. The lock is `flock(1)`, from util-linux, so a scheduler that never overlaps its own runs needs no lock of its own.

**Which plugin runs.** The runner refuses to run from a checkout that is not plainly this repository's `main`: on another branch, with uncommitted or untracked files, or with local commits `origin/main` does not have. It never updates the checkout itself; the scheduler does, in the step before the firing, so the run that follows is a known commit, printed in the runner's output as `gaffer at <sha>`.

## Permissions

**An unattended run needs `skip_permissions`.** The stages write scratch files under `.claude/scratch/` — raise-pr and pre-review their pull request bodies — and Claude Code refuses a write under `.claude/` in a headless session that does not skip permissions, in the default and `acceptEdits` modes and even with an allow rule for the path. Without the opt-in a run reaches those stages and cannot do its work. Run under the repository's own permission rules only by hand, where a person can answer what is asked. Under them a headless session denies anything they do not allow — silently, so a stage can carry on degraded and still report success ([`unattended.md`](unattended.md)). The plugin's defaults are not at stake: the chain passes its checkout's `plugin/` folder, not the whole checkout, to every stage with `--add-dir`, and a stage that cannot read them stops. That makes the folder one of each stage's working directories, so a permission mode or rule that lets a stage edit working files lets it edit the plugin's files there too; the chain scripts and the rest of the checkout are not among those directories. The opt-in is `skip_permissions: true` (or `--skip-permissions` on the chain), which runs every stage with `--dangerously-skip-permissions`: nothing is refused, including a write to any path the user can reach or a command that leaves the clone. Opt in only where that is contained: a clone used by nothing else, a machine or account set aside for the runner — a container or a VM is the right unit — credentials that reach only what the chain must push and comment on, and `writers` naming only accounts you trust to write an issue the chain will build unread. The chain reads the opt-in from the settings file; for the runner, that is the file as `origin/main` holds it, fetched at the start of every firing, so it changes only by a reviewed pull request: an edit on a branch the previous firing left checked out is not read.

**A committed `true` applies to every checkout, not only the runner's.** `chain.sh` reads the key from `.gaffer/chain.json` whenever it is present, so once the committed file says `true`, every hand run of it in any checkout of the repository skips permissions for every stage — a maintainer's own working copy too, on a machine that is not contained. Nothing announces it but the `permissions:` line of `--dry-run`, so check that line before a hand run. `--skip-permissions` cannot switch the skip off; to run by hand under the repository's own rules, name a settings file without the key — `--settings <file>` holding `{}`, which leaves every stage on the chain's rows, or a copy of `.gaffer/chain.json` with `skip_permissions` removed.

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

3. Commit the settings file to the repository's `main`, with `clone` and `writers` at least, and a `stages` row for any stage whose model or effort should differ from the chain's. Each firing fetches the clone's `origin` and reads the file as `origin/main` holds it, whatever branch the clone was left on, so a change takes effect at the first firing that starts after it merges. Create the runner's parked label once, unless it exists already:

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

Every script under [`chain/`](../chain/) but one has its matrix beside it, `chain/<script>.tests.sh` for `chain/<script>.sh`, whose header says what it specifies; run one with `bash chain/<script>.tests.sh`. CI runs them all. They use a stub `claude`, a stub `gh` and throwaway repositories under a temp directory, so no model is called, nothing reaches GitHub and your checkout is untouched. Two scripts have no matrix of their own and are specified through the matrices of the scripts that use them: `chain/verdict.sh`, which `chain/chain.sh` reads a verdict with, and `plugin/scripts/origin.sh`, which reads origin's repository for the scripts that need it. `plugin/scripts/stack.sh`, which the chain runs from the plugin, has its matrix in [`plugin-tests/`](../plugin-tests/). Each script under [`stats/`](../stats/) has its matrix beside it in the same way.
