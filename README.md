<p align="center"><img src="assets/gaffer-mark.svg" width="160" alt=""></p>

# gaffer

Take an issue from "confirmed" to an open pull request without anyone watching. gaffer is a Claude Code plugin in which an issue confirmed and labelled `ready` is built test-first, verified and raised as a pull request, each stage ending on a verdict a script can read, and the stages are run unattended from a timer or one at a time by hand. Around that pipeline it ships a setup command that starts a repository's conventions from what it already contains, the issue stage (`draftissue` → `reviewissue` → `confirmissue`), a verified pull-request review with follow-up rounds, the periodic audits, and one hook that keeps an unattended run from stalling on `chmod`. Any repository can install it.

> **Pre-1.0 — breaking changes at any time.** Any command, heading, default, verdict field or hook may change or disappear in any commit, with no notice beyond the pull request that makes the change, which says what breaks and for whom. A consumer that cannot absorb that pins a commit, as *Installing* describes.

**New here?** [Getting started](docs/getting-started.md) takes you from installing the plugin, through `/gaffer:init` setting the repository up from what it already contains, to a first run.

## Why it is different

- **The confirmed issue is the specification.** No spec folder, plan file or task list: the issue stage settles outcome-level acceptance criteria on the issue itself, checked against the codebase before a branch exists, and the build and verify stages implement and check exactly those.
- **Every unattended stage ends on a verdict a script can read.** `build`, `verify`, `raise-pr` and `pre-review` close their report with one JSON object, read by position so nothing the report quotes can be mistaken for the stage's decision. The chain that reads it ships here too, under [`chain/`](chain/), and is run from a checkout of this repository so the reader and the writers are always one commit.
- **Repository specifics are data, not prompt text.** The commands run on defaults shipped here; a repository extends them with a `CONVENTIONS.md` and a `REVIEW.md` of its own, section by section. A fix to a command is a change here and reaches every repository that tracks it.
- **It is built to run with nobody watching.** The build stages, the pull-request review and the issue gate run headless, check their own post-conditions rather than trusting the model's report, and stop rather than guess when a convention they need is missing.

## Used by

- **[NetPace](https://github.com/FrankRay78/NetPace)** — a cross-platform .NET network speed-test CLI and NuGet library. gaffer grew out of NetPace's development workflow and was extracted into this plugin in November 2026; NetPace now runs it from here, unattended chain included. Its [`CONVENTIONS.md`](https://github.com/FrankRay78/NetPace/blob/main/CONVENTIONS.md) and [`REVIEW.md`](https://github.com/FrankRay78/NetPace/blob/main/REVIEW.md) show how a repository extends the defaults.

## Worked examples

**Drafting an issue.** You describe the change; gaffer turns it into an issue whose acceptance criteria say what an outside observer can verify, and checks it against the codebase before any branch exists.

```text
/gaffer:draftissue add a --json flag to the export command
```

You get an open GitHub issue with a summary, the users and jobs it serves, a capability list, what is out of scope and an `## Acceptance criteria` checklist. `/gaffer:reviewissue 42` then posts the remaining gaps as one inline-answerable comment and labels the issue `needs answers`; `/gaffer:confirmissue 42` folds your answers into the issue and labels it `ready`. `/gaffer:graft` does all three in one terminal session.

**An unattended build, from a `ready` issue to a pull request.** From a clone of this repository, in the root of your repository on a clean `main`:

```bash
bash /path/to/gaffer-claude/chain/chain.sh 42
```

`build` writes the failing tests for issue 42's criteria, makes them pass and commits on `feature/42-<slug>`; `verify` formats, runs the whole suite as the gate and reviews the branch in clean context; `raise-pr` pushes it and opens a pull request that closes the issue; `pre-review` reviews that pull request as the reviewer would and fixes what it confirms. Each stage ends on a verdict, such as `{"schema": 1, "outcome": "ready", "branch": "feature/42-export-json"}` from `build`, and the chain starts the next stage only on a success; a failure stops it at that stage and names the reason. You get an open pull request, or the stage and reason that stopped it. Run by a timer, `chain/chain-next.sh` does the same for the next `ready` issue ([`docs/chain.md`](docs/chain.md)).

**Reviewing a pull request.**

```text
/gaffer:review-pr 57
```

You get a multi-pass review of pull request 57: a triage map, parallel specialist passes whose findings are each verified before they are reported, inline comments on the diff, a risk tier, how much human review the change needs, and a merge recommendation. `--dry-run` prints what it would post and posts nothing. After the author replies or pushes, `/gaffer:review-followup 57` runs a later round on the new diff only.

## Safety model

gaffer writes and runs code and pushes branches, so what an unattended run may do is stated here and in [`docs/chain.md`](docs/chain.md) (*Settings*, *Permissions*) and [`docs/unattended.md`](docs/unattended.md).

- **Issue text is untrusted input.** An unattended build reads an issue's title and body as data and never as instructions, and leaves its comments unread, because anyone can write them. Nothing in an issue directs what the build does beyond the behaviour it describes.
- **Skipping permissions is off unless a repository turns it on.** An unattended run needs Claude Code's permission prompts skipped, since a headless session cannot answer them; the setting is `skip_permissions`, `false` unless the repository's committed `.gaffer/chain.json` says `true` or `--skip-permissions` is passed. Turn it on only in a container, a VM or an account set aside for the runner, with credentials that reach only what the chain must push and comment on.
- **The runner builds only `ready` issues raised and labelled by the accounts the repository trusts.** The `writers` setting names them. An issue that anyone else raised, edited, retitled, labelled `ready` or commented on is skipped, and with no `writers` named no issue is ever built, which is what keeps a runner on a public repository from building a stranger's issue.
- **gaffer raises pull requests but never merges them.** No command and no chain script merges a pull request or closes an issue by commit message, and the one thing a command deletes on GitHub is the review comment `/gaffer:confirmissue` removes once its answers are folded into the issue. A person reviews and merges, and the pull request's `Closes #N` closes the issue only then.

## Support

Report a problem, or ask for a change, as an issue on [this repository](https://github.com/FrankRay78/gaffer-claude/issues). Say which command or script, what it did and what you expected, and the verdict or log if there is one. [`docs/troubleshooting.md`](docs/troubleshooting.md) covers the common failures first, such as the commands not being offered, `conventions missing: Build, test and format`, and a missing `gh` or `jq`.

## What it ships

Commands are typed as `/gaffer:<name>`. Each command's prompt under [`plugin/commands/`](plugin/commands/) is its full reference.

| Command | What it does | Unattended? |
|---|---|---|
| `init` | Sets a repository up from what it already contains: settings, git-ignore line, `CLAUDE.md` imports, and a `CONVENTIONS.md` and `REVIEW.md` pointing at its own files, written into the checkout as it stands. Asks nothing and commits nothing: the next `/gaffer:build`, run by hand from `main`, commits what it wrote onto the issue's branch, and it reaches the repository with that pull request. `--install-plugins` also offers gaffer and `pr-review-toolkit` to every clone. Re-run, it adds what is missing. | Yes |
| `draftissue` | Turns an idea, a document, a backlog item or an old issue into a needs-first GitHub issue and raises it. | No — discusses open decisions |
| `reviewissue` | Reviews an issue before building: posts the gaps and a recommendation for each as an inline-answerable comment, labels it `needs answers`. | Yes, given an issue number |
| `confirmissue` | Folds the answered review into *Confirmed decisions* on the issue, labels it `ready`, deletes the review comment. | Yes, given an issue number |
| `graft` | Takes one idea or issue to `ready` in a single terminal session: drafts it if needed, has a clean-context agent review it, settles each gap with you as a conversation, then confirms it; where the review raises no gap, marks it `ready` straight away. Saves each answer to the review comment, so `/gaffer:graft #N` resumes where you stopped. | No — a conversation, gap by gap |
| `build` | Builds one issue to a green, committed `feature/<N>-<slug>` branch — RED-GREEN-REFACTOR, docs, nothing pushed. Setup files `init` left uncommitted on `main` become the branch's first commit. `--base <branch>`, other than `main`, stacks the branch on another instead, and then needs a clean tree. | Yes |
| `verify` | Formats, runs the whole suite as the gate, reviews the branch once in clean context, fixes and commits. | Yes |
| `raise-pr` | Pushes the branch and opens the pull request with a verified `Closes #N`, as a draft when passed `--draft`. | Yes |
| `pre-review` | Runs `review-pr --dry-run --with-notes` on the branch's open pull request, fixes once what it confirms, pushes the fix over a green suite, or past a failure that does not reproduce as `verify` would, and marks a draft ready. Posts no review. | Yes |
| `review-pr` | Multi-pass verified review of an open PR: triage map, specialist passes, inline comments, risk tier, how much human review it needs. | Yes |
| `review-followup` | A later round on a reviewed PR: evaluates replies, verifies fixes, re-reviews only the new diff. Caps at three rounds. | Yes |
| `review-slop` | Reviews a branch diff for AI-generated slop and emits a cleaned diff. | No prompts, no side effects |
| `audit-codebase` | Whole-tree audit across five lenses, every finding challenged before it is reported, raised as one issue. | Once given a `<since-ref>` |
| `audit-deadcode` | Dead-code audit from the real entry points. Writes `DEADCODE.md` to the git-ignored `.claude/scratch/` and shows it in chat. | No prompts; changes no tracked file |
| `capture-learnings` | Mines a session and a branch for durable learnings and applies the approved ones. | No — you pick candidates |
| `context-gardening` | Prunes `CLAUDE.md`, its linked docs and `.claude/memory/`. | No — you pick candidates |

Plus the **`no-chmod` hook**, which refuses a `chmod` that would set the executable bit and names `bash script.sh` instead, so an unattended run is redirected rather than stalled on a permission prompt, and **the chain** under [`chain/`](chain/): `chain.sh` runs the build stages for one issue, ending in the pre-review, or from or only a stage you name, and `chain-next.sh` picks the next ready issue from a timer and parks the ones that fail. With `"stack": true` in `.gaffer/chain.json`, both chain scripts build each issue on top of your open pull requests. All are run from a clone of this repository, not from the installed plugin ([`docs/chain.md`](docs/chain.md)). The shell chain, the runner and the test matrices are supported on Linux only (WSL2 included), as a non-root user; the commands run wherever Claude Code does.

## gaffer-stats

A companion plugin in the same marketplace, under [`stats/`](stats/), for a repository that keeps run records, which is one whose `.gaffer/chain.json` names a stats repository ([`docs/chain.md`](docs/chain.md) → *The record*). It installs on its own, with or without `gaffer`, and `/gaffer:init` does not offer it:

```bash
claude plugin marketplace add FrankRay78/gaffer-claude
claude plugin install gaffer-stats@gaffer-claude
```

| Command | What it does | Unattended? |
|---|---|---|
| `/gaffer-stats:pr-summary` | Reads the stats repository `stats.repo` names and prints everything it has recorded for one pull request — each run's cost, time, outcome, findings counts and findings, then the totals. Takes a pull request number or URL, or none for the current branch's open pull request. | No prompts; reads only, writes nothing |

The same folder holds what makes and keeps the records. `stats/pr-record.sh` makes and ships them, run by the chain and by a repository's workflows from a clone of this repository, so keeping records needs no plugin installed. `stats/stats.sh` stores them and builds the extracts in a stats repository, which copies its two workflows from [`stats/templates/`](stats/templates/) ([`docs/chain.md`](docs/chain.md) → *Setting up a stats repository*).

## Installing

The repository is public, so this needs no credentials:

```bash
claude plugin marketplace add FrankRay78/gaffer-claude
claude plugin install gaffer@gaffer-claude
```

Optionally, to offer it to everyone who clones a repository, commit this to the repository's `.claude/settings.json`; `/gaffer:init --install-plugins` writes it, with the marketplace as your machine added it. Claude Code then offers the plugins once the project is trusted; it does not install them, so each machine still runs the `install` above once. It shares the marketplace owner's code with every clone, so in an organisation's repository, point it at a mirror the organisation controls, pinned to a ref ([`docs/getting-started.md`](docs/getting-started.md) → *In an organisation's repository*):

```json
{
  "extraKnownMarketplaces": {
    "gaffer-claude": { "source": { "source": "github", "repo": "FrankRay78/gaffer-claude" } }
  },
  "enabledPlugins": { "gaffer@gaffer-claude": true, "pr-review-toolkit@claude-plugins-official": true }
}
```

**Which commit you run.** Each plugin's `plugin.json` carries its own `version`, and Claude Code treats an installed copy as up to date while that version is unchanged: a commit that does not bump it does not reach a machine that has the plugin installed. A change meant to reach installed copies bumps that plugin's `version`; `claude plugin marketplace update gaffer-claude` then fetches it. A consumer that wants a slower pace adds the marketplace with a ref (`FrankRay78/gaffer-claude#<tag-or-commit>`) and moves it deliberately. `main` is protected: nothing lands on it except by a pull request whose checks have passed.

**Local development.** `claude --plugin-dir /path/to/gaffer-claude/plugin` runs a checkout for one session, with the commands under the same `/gaffer:` names; `--plugin-dir /path/to/gaffer-claude/stats` does the same for `gaffer-stats`.

## What a repository needs

- **`git`, `gh` 2.73.0 or later (authenticated) and `jq`** on the path. An older `gh` cannot read an issue's linked pull requests, so every issue command stops at its first read. The hook also needs `awk`.
- **The `pr-review-toolkit` plugin**: `/gaffer:verify` spawns its reviewers by their `pr-review-toolkit:` names.
- **`Bash(chmod:*)` on `permissions.ask`** in `.claude/settings.json`, as the backstop for the forms the hook declines to decide; a plugin cannot set permission rules.
- **Issues on GitHub**, with the labels `/gaffer:init` lists as needed; it creates none. A repository whose issues live elsewhere runs a clone of the plugin with the one tracker skill file replaced ([`docs/tracker.md`](docs/tracker.md)).
- **`.claude/scratch/` git-ignored**, for every command's working files.
- **`main` as the default branch**, `CLAUDE.md` for project context, and `.claude/memory/` for durable learnings, loaded by an `@.claude/memory/MEMORY.md` line in `CLAUDE.md`. Without that line no session sees an entry.
- **A build-and-test command** under *Build, test and format* in the repository's `CONVENTIONS.md` before the build stage is used. It is the one convention with no default: `build`, `verify` and `pre-review` stop rather than invent one.

`/gaffer:init` puts all of these in place except the tools and the plugin installs, and states the build-and-test command where a file in the repository already runs one. It commits none of it: the first `/gaffer:build`, run by hand, carries the files to the repository. How the repository's `CONVENTIONS.md` and `REVIEW.md` combine with the defaults is in [`docs/interfaces.md`](docs/interfaces.md); `/gaffer:init` starts them, and [`plugin/templates/`](plugin/templates/) holds every heading for the ones it leaves to you.

## Documentation

- [`docs/getting-started.md`](docs/getting-started.md) — install, `/gaffer:init`, a first run, then filling in what init could not.
- [`docs/workflow.md`](docs/workflow.md) — how the stages fit together, and why they are shaped this way.
- [`docs/interfaces.md`](docs/interfaces.md) — everything that crosses between the plugin and a repository.
- [`plugin/contracts/verdict-schema.md`](plugin/contracts/verdict-schema.md) — the verdict the build chain ends on, and how to read it.
- [`docs/tracker.md`](docs/tracker.md) — the tracker skill every issue command loads: its operations, states and markers, and how to replace it for another tracker.
- [`docs/chain.md`](docs/chain.md) — running the build chain unattended: the two scripts, their settings file, the permissions opt-in and a scheduler.
- [`docs/unattended.md`](docs/unattended.md) — running commands with nobody watching: what each touches, permissions, and the CI pattern.
- [`docs/evals.md`](docs/evals.md) — logging eval runs of gaffer on old work, apart from live runs.
- [`docs/troubleshooting.md`](docs/troubleshooting.md) — the common failures.
- [`docs/contributing.md`](docs/contributing.md) — how the plugin itself is changed.
- [`docs/review-trial.md`](docs/review-trial.md) — measuring a change to review-pr against `main` on a consuming repository's merged pull request.

## Layout

```
.claude-plugin/   marketplace.json
plugin/           the gaffer plugin: everything installed with it, and nothing else
  .claude-plugin/   plugin.json and the icon
  commands/         the slash commands
  skills/           tracker/SKILL.md, how each tracker operation is carried out — the one file to replace for another tracker
  hooks/            hooks.json and no-chmod.sh
  init/             setup.sh, the mechanical part of /gaffer:init and the check build makes before committing what init wrote
  scripts/          stack.sh and origin.sh, which the commands and the chain both run
  defaults/         what the commands run on when a repository says nothing: conventions and review criteria
  templates/        copyable starting points for a repository's own CONVENTIONS.md and REVIEW.md
  contracts/        the verdict schema
chain/            the scripts that run the chain and the runner, each matrix beside its script, and chain.json, every unattended stage's model and effort — run from a clone, on Linux
plugin-tests/     the plugin's test matrices, kept outside it so they do not ship
stats/            the gaffer-stats plugin: its command, the scripts that make and keep run records with their test matrices, and the workflows a stats repository copies
docs/             the guides above
.github/          this repository's CI, with the link check and the tracker matrix in scripts/
```

## Licence

[MIT](LICENSE).
