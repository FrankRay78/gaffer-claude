# The interfaces between the plugin and a repository

Everything that crosses between gaffer and a repository goes through one of these. A command that needs something fitting none of them is a sign the abstraction is wrong, not a reason for a special case — raise it as an issue here.

## 1. The verdict schema

`/gaffer:build`, `/gaffer:verify`, `/gaffer:raise-pr`, `/gaffer:pre-review` and `/gaffer:refresh-pr` end their report on one JSON object, read by the scripts under [`chain/`](../chain/). [`verdict-schema.md`](verdict-schema.md) is its one statement. It also states the findings line `review-pr` and `review-followup` end their reports on, which is not a verdict and which only a record reads.

## 2. `CONVENTIONS.md` and `REVIEW.md`

The commands read conventions and review criteria section by section, from the plugin's [`defaults/`](../defaults/) and from the repository root. `REVIEW.md` is read by `review-pr` and `review-followup` (and `verify`, for *Where it runs*, whose logins `review-followup` also reads to tell a round from a review someone else posted); `CONVENTIONS.md` by the rest, and by `review-pr` and `review-followup` for the comment rule under *Code quality*, which `build` writes to and `verify`, `pre-review`, `review-slop` and the pull request review hold a branch to.

- **They combine.** For each heading, the default section is read, then the repository's section of the same name; the repository's is an addition and wins where they conflict.
- **A repository can replace a default.** A section whose first line is exactly `Replaces the default.` is read instead of the default.
- **Nothing is mandatory.** A missing file or section means the default; a heading of the repository's own is read too. Where neither has anything, the command runs on its generic rule — except the build-and-test command, where it stops with `conventions missing: <heading>`.
- **The defaults must be readable.** A command runs on a default only where it read the plugin's file. `build`, `verify`, `raise-pr`, `pre-review`, `refresh-pr`, `review-pr` and `review-followup` stop with `defaults unreadable: <full path>` where one they need cannot be read, for whatever reason, and the two reviews post nothing ([`unattended.md`](unattended.md) → *Permissions a headless run meets*).
- **The headings** are the ones the defaults files use. Each command's *Repository conventions* or *Repository criteria* table names those it reads, and is authoritative.
- **They are trusted like the commands**: read from the root of the repository the command runs in, never from a review worktree, and in CI from the default branch's copy. A change to either needs a person at review.

## 3. The hook

`hooks/hooks.json` runs `no-chmod.sh` on every Bash call. It refuses a `chmod` that sets the executable bit, naming `bash script.sh`, and fails open on a missing tool or bad input. Its test matrix, `hooks/no-chmod.tests.sh`, is the specification, including its known limits. The repository keeps `Bash(chmod:*)` on `permissions.ask` as the backstop. The plugin ships no other hook. Its one other script run inside a session, `init/setup.sh`, is called by `/gaffer:init`, for which it writes only the setup the README's *What a repository needs* lists — the `.claude/settings.json` entries, the git-ignore line, the memory index and `CLAUDE.md` imports. The settings entries that enable gaffer and `pr-review-toolkit` for the repository's clones, and gaffer's marketplace, it writes only with `--install-plugins`, taking the marketplace's source from the machine's record of where it was added. `/gaffer:build` calls its `carry` mode, which changes nothing, where the tree has uncommitted changes (§5). A repository's own gates stay in the repository, named under `CONVENTIONS.md` → *Hooks, scripts and plugins* so the commands weigh them.

## 4. The chain settings file

`.gaffer/chain.json` in the repository, read by the chain scripts and by nothing inside a session: the runner's clone and the accounts whose issues it may build, each stage's model and effort, read over the plugin's own [`defaults/chain.json`](../defaults/chain.json) field by field, defaults for the runner's labels, the permissions opt-in and where state is kept, and the stats repository its run records are shipped to. A repository with no file runs every stage on the plugin's rows. The same rows cover the stages a repository's workflows start, which a workflow reads with `chain/stage-flags.sh` from the file as `main` holds it ([`chain.md`](chain.md) → *Workflow stages*). It names no tracker. [`chain.md`](chain.md) → *The settings file* is its one statement; a key the runner does not know is refused.

## 5. Conventions the commands assume

Not configurable; a repository that differs changes the command, by an issue here.

- `CLAUDE.md` at the root is the project context every command reads first.
- `.claude/memory/` holds durable learnings, one file per fact, indexed in `MEMORY.md`, which `CLAUDE.md` loads into every session with the line `@.claude/memory/MEMORY.md`. Claude Code does not read the folder on its own.
- `.claude/scratch/`, git-ignored, holds every working file.
- The setup files are `CONVENTIONS.md`, `REVIEW.md`, `CLAUDE.md`, `.gitignore`, `.claude/settings.json` and anything under `.claude/memory/`, plus the file a symlinked `CLAUDE.md` points at: what `/gaffer:init` writes. Where uncommitted changes to them are the only ones on `main`, `build` with no base other than `main` commits them first on the issue's branch, with the subject `Add gaffer setup files` when any of them is new to `origin/main` and `Update gaffer setup files` otherwise, and no issue reference. `init/setup.tests.sh` is the specification of that check.
- `main` is the default branch; `build` branches from `origin/main`, or from origin's copy of the branch `--base` names (§9), and names branches `feature/<N>-<slug>`, where `<N>` is the issue reference in the tracker's branch form, which `raise-pr` reads back.
- The commands speak of three tracker states (§6): `needs-answers` and `ready` carry the issue stage's state, and `parked` the runner's. On GitHub they are the labels `needs answers`, `ready` and `parked`, which the tracker skill names. No command creates one: `/gaffer:init` lists them and says which are missing. `audit-codebase` puts its issue in no state, never `ready` or `parked`, because automation reacts to them.
- Markers let the commands find each other's output: the tracker's `review` and `confirmed-decisions` markers on issues (on GitHub `<!-- speckit:review -->` and `<!-- confirmed-decisions -->`), and `<!-- review-pr -->` on pull request reviews, which `review-followup` takes as a round only from an account `REVIEW.md` → *Where it runs* names or the account it posts as. A refresh that gives up marks its pull request comment `<!-- gaffer-refresh-failed head=<sha> -->`, which the repository's refresh workflow reads ([`unattended.md`](unattended.md) → *A refresh workflow*).

## 6. The tracker skill

[`skills/tracker/SKILL.md`](../skills/tracker/SKILL.md), loaded as `gaffer:tracker`, is the one way a command reaches the issue tracker. A command names an operation — `tracker: view <ref>` — with states and markers by name, never a label, a `gh` issue call or a closing keyword, and loads the skill before its first one; the skill says how to carry each out, on GitHub with `gh`. A repository whose issues live elsewhere runs a clone of the plugin with that one file replaced, and nothing else changed. [`tracker.md`](tracker.md) is its one statement — every operation and what it must yield, the states and markers, and what a headless stage needs allowed. Pull requests and reviews are outside it and stay on GitHub, as does the runner, `chain/chain-next.sh`. `chain.sh` reads no issue reference and reaches no tracker: it hands its argument to the first stage as typed.

## 7. The record and the stats repository

A repository records its runs by naming a stats repository in `main`'s `.gaffer/chain.json` (`stats.repo`); one that names none keeps no records. `chain.sh` then ships what its stages found and cost there itself, and a repository's own workflows ship their review, refresh and close records by calling the plugin's reusable workflow [`.github/workflows/ship-record.yml`](../.github/workflows/ship-record.yml) with the inputs `pr`, the pull request number, and `record`, a bundle `chain/pr-record.sh` made, and the secrets `GAFFER_STATS_APP_ID` and `GAFFER_STATS_APP_KEY`. Either way the stats repository's workflow is dispatched under the fixed name `gaffer-record.yml`, with the same two inputs. The plugin ships that workflow as a template, and no workflow for a source repository; [`chain.md`](chain.md) → *The record* is the one statement of what a record holds, what each side holds and what each workflow must do.

## 8. The refresh script

A repository that wants its open pull requests kept level with `main` runs `chain/refresh-pr.sh` from its own workflow: `merge` where the agent runs, then `push` where the push credential is. The two share nothing but the directory `merge` writes. The script's header is the one statement of its arguments, outcomes and exit codes, and [`unattended.md`](unattended.md) → *A refresh workflow* of what the workflow must provide.

## 9. The branch's base

The key `branch.<branch>.gafferBase`, in a checkout's local git config, names the branch `<branch>` was built on, for a branch stacked on another. `/gaffer:build <issue> --base <base>`, or `chain.sh --base <base> <issue>`, sets it on the branch it creates; for any other branch, `git config branch.<branch>.gafferBase <base>` does. `build` given a base other than `main` needs a clean tree, setup files included, and makes the local `<base>` match origin's, creating or fast-forwarding it; it stops where the local one holds commits origin lacks. `chain.sh`, when a run stops, counts what the branch holds over `origin/<base>` as last fetched. `verify`, `raise-pr` and `review-slop` measure the checked-out branch against that base, and `raise-pr` opens the pull request against it. Unset, it falls back to `main`, and unset or `main` means the local `main`, unfetched. Any other base is fetched and compared as `origin/<base>`; one that is not on origin stops the command, which never falls back to `main`. `review-slop <base>` takes its argument in place of the key. `pre-review` reads the key only through `verify`'s *When a suite run is not green*.

## What does not cross

How the chain is scheduled, CI workflows and a repository's own hooks are the repository's. Each loads the plugin from a checkout of `main` it controls, never from whatever copy is installed on the machine — the chain scripts from the checkout they sit in, a CI job from a clone it makes. **Learnings cross by issue**: when a command is wrong, the fix is an issue or PR here, never an edit to a plugin checkout from a consuming repository.
