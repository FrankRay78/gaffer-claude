<p align="center"><img src="assets/gaffer-mark.svg" width="160" alt=""></p>

# gaffer

A personal SDLC toolbox for Claude Code, packaged as a plugin so any repository can install it: a setup command that starts a repository's conventions from what it already contains, the issue stage (`draftissue` → `reviewissue` → `confirmissue`), the build chain (`build` → `verify` → `raise-pr` → `pre-review`, each ending on a machine-readable verdict), the scripts that run that chain unattended from a timer, a verified pull-request review with follow-up rounds, the periodic audits, and one hook that keeps an unattended run from stalling on `chmod`.

> **Personal toolbox — breaking changes at any time.** Any command, heading, default, verdict field or hook may change or disappear in any commit, with no notice beyond the pull request that makes the change, which says what breaks and for whom. A consumer that cannot absorb that pins a commit, as *Installing* describes.

**New here?** [Getting started](docs/getting-started.md) takes you from installing the plugin, through `/gaffer:init` setting the repository up from what it already contains, to a first run.

## Why it is different

- **The confirmed issue is the specification.** No spec folder, plan file or task list: the issue stage settles outcome-level acceptance criteria on the issue itself, checked against the codebase before a branch exists, and the build and verify stages implement and check exactly those.
- **Every unattended stage ends on a verdict a script can read.** `build`, `verify`, `raise-pr` and `pre-review` close their report with one JSON object, read by position so nothing the report quotes can be mistaken for the stage's decision. The chain that reads it ships here too, under [`chain/`](chain/), and is run from a checkout of this repository so the reader and the writers are always one commit.
- **Repository specifics are data, not prompt text.** The commands run on defaults shipped here; a repository extends them with a `CONVENTIONS.md` and a `REVIEW.md` of its own, section by section. A fix to a command is a change here and reaches every repository that tracks it.
- **It is built to run with nobody watching.** The build stages, the pull-request review and the issue gate run headless, check their own post-conditions rather than trusting the model's report, and stop rather than guess when a convention they need is missing.

## Used by

- **[NetPace](https://github.com/FrankRay78/NetPace)** — a cross-platform .NET network speed-test CLI and NuGet library. gaffer grew out of NetPace's development workflow and was extracted into this plugin in November 2026; NetPace now runs it from here, unattended chain included. Its [`CONVENTIONS.md`](https://github.com/FrankRay78/NetPace/blob/main/CONVENTIONS.md) and [`REVIEW.md`](https://github.com/FrankRay78/NetPace/blob/main/REVIEW.md) show how a repository extends the defaults.

## What it ships

Commands are typed as `/gaffer:<name>`. Each command's prompt under [`commands/`](commands/) is its full reference.

| Command | What it does | Unattended? |
|---|---|---|
| `init` | Sets a repository up from what it already contains: settings, git-ignore line, `CLAUDE.md` imports, and a `CONVENTIONS.md` and `REVIEW.md` pointing at its own files, written into the checkout as it stands. Asks nothing and commits nothing: the next `/gaffer:build`, run by hand from `main`, commits what it wrote onto the issue's branch, and it reaches the repository with that pull request. `--install-plugins` also offers gaffer and `pr-review-toolkit` to every clone. Re-run, it adds what is missing. | Yes |
| `draftissue` | Turns an idea, a document, a backlog item or an old issue into a needs-first GitHub issue and raises it. | No — discusses open decisions |
| `reviewissue` | Reviews an issue before building: posts the gaps and a recommendation for each as an inline-answerable comment, labels it `needs answers`. | Yes, given an issue number |
| `confirmissue` | Folds the answered review into *Confirmed decisions* on the issue, labels it `ready`, deletes the review comment. | Yes, given an issue number |
| `graft` | Takes one idea or issue to `ready` in a single terminal session: drafts it if needed, has a clean-context agent review it, settles each gap with you as a conversation, then confirms it. Saves each answer to the review comment, so `/gaffer:graft #N` resumes where you stopped. | No — a conversation, gap by gap |
| `build` | Builds one issue to a green, committed `feature/<N>-<slug>` branch — RED-GREEN-REFACTOR, docs, nothing pushed. Setup files `init` left uncommitted on `main` become the branch's first commit. `--base <branch>`, other than `main`, stacks the branch on another instead, and then needs a clean tree. | Yes |
| `verify` | Formats, runs the whole suite as the gate, reviews the branch once in clean context, fixes and commits. | Yes |
| `raise-pr` | Pushes the branch and opens the pull request with a verified `Closes #N`, as a draft when passed `--draft`. | Yes |
| `pre-review` | Runs `review-pr --dry-run --with-notes` on the branch's open pull request, fixes once what it confirms, pushes the fix over a green suite, or past a failure that does not reproduce as `verify` would, and marks a draft ready. Posts no review. | Yes |
| `review-pr` | Multi-pass verified review of an open PR: triage map, specialist passes, inline comments, risk tier, how much human review it needs. | Yes |
| `review-followup` | A later round on a reviewed PR: evaluates replies, verifies fixes, re-reviews only the new diff. Caps at three rounds. | Yes |
| `refresh-pr` | Brings one open pull request that conflicts with `main` level with it: resolves inside the conflict markers only, runs the suite and commits the merge. Pushes nothing; `chain/refresh-pr.sh` starts it, only on a conflict, then pushes and comments from a step that holds the credential. | Yes, given a PR number |
| `review-slop` | Reviews a branch diff for AI-generated slop and emits a cleaned diff. | No prompts, no side effects |
| `stats-pr-summary` | Reads the stats repository `stats.repo` names and prints everything it has recorded for one pull request — each run's cost, time, outcome, findings counts and findings, then the totals. Only of use once `stats.repo` is set. | No prompts; reads only, writes nothing |
| `audit-codebase` | Whole-tree audit across five lenses, every finding challenged before it is reported, raised as one issue. | Once given a `<since-ref>` |
| `audit-deadcode` | Dead-code audit from the real entry points. Writes `DEADCODE.md` to the git-ignored `.claude/scratch/` and shows it in chat. | No prompts; changes no tracked file |
| `capture-learnings` | Mines a session and a branch for durable learnings and applies the approved ones. | No — you pick candidates |
| `context-gardening` | Prunes `CLAUDE.md`, its linked docs and `.claude/memory/`. | No — you pick candidates |

Plus the **`no-chmod` hook**, which refuses a `chmod` that would set the executable bit and names `bash script.sh` instead, so an unattended run is redirected rather than stalled on a permission prompt, and **the chain** under [`chain/`](chain/): `chain.sh` runs the build stages for one issue, ending in the pre-review, `chain-next.sh` picks the next ready issue from a timer and parks the ones that fail, and `refresh-pr.sh` brings an open pull request level with `main` from a repository's workflow. With `"stack": true` in `.gaffer/chain.json`, both chain scripts build each issue on top of your open pull requests. All are run from a clone of this repository, not from the installed plugin ([`docs/chain.md`](docs/chain.md)). The shell chain, the runner and the test matrices are supported on Linux only (WSL2 included), as a non-root user; the commands run wherever Claude Code does.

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

**Which commit you run.** The plugin has no `version` field: an installed copy is `main` as of the last `claude plugin marketplace update gaffer-claude`. Tracking `main` is the intended way to consume it; a consumer that wants a slower pace adds the marketplace with a ref (`FrankRay78/gaffer-claude#<tag-or-commit>`) and moves it deliberately. `main` is protected: nothing lands on it except by a pull request whose checks have passed.

**Local development.** `claude --plugin-dir /path/to/gaffer-claude` runs a checkout for one session, with the commands under the same `/gaffer:` names.

## What a repository needs

- **`git`, `gh` 2.73.0 or later (authenticated) and `jq`** on the path. An older `gh` cannot read an issue's linked pull requests, so every issue command stops at its first read. The hook also needs `awk`.
- **The `pr-review-toolkit` plugin**: `/gaffer:verify` spawns its reviewers by their `pr-review-toolkit:` names.
- **`Bash(chmod:*)` on `permissions.ask`** in `.claude/settings.json`, as the backstop for the forms the hook declines to decide; a plugin cannot set permission rules.
- **Issues on GitHub**, with the labels `/gaffer:init` lists as needed; it creates none. A repository whose issues live elsewhere runs a clone of the plugin with the one tracker skill file replaced ([`docs/tracker.md`](docs/tracker.md)).
- **`.claude/scratch/` git-ignored**, for every command's working files.
- **`main` as the default branch**, `CLAUDE.md` for project context, and `.claude/memory/` for durable learnings, loaded by an `@.claude/memory/MEMORY.md` line in `CLAUDE.md`. Without that line no session sees an entry.
- **A build-and-test command** under *Build, test and format* in the repository's `CONVENTIONS.md` before the build stage is used. It is the one convention with no default: `build`, `verify`, `pre-review` and `refresh-pr` stop rather than invent one.

`/gaffer:init` puts all of these in place except the tools and the plugin installs, and states the build-and-test command where a file in the repository already runs one. It commits none of it: the first `/gaffer:build`, run by hand, carries the files to the repository. How the repository's `CONVENTIONS.md` and `REVIEW.md` combine with the defaults is in [`docs/interfaces.md`](docs/interfaces.md); `/gaffer:init` starts them, and [`templates/`](templates/) holds every heading for the ones it leaves to you.

## Documentation

- [`docs/getting-started.md`](docs/getting-started.md) — install, `/gaffer:init`, a first run, then filling in what init could not.
- [`docs/workflow.md`](docs/workflow.md) — how the stages fit together, and why they are shaped this way.
- [`docs/interfaces.md`](docs/interfaces.md) — everything that crosses between the plugin and a repository.
- [`docs/verdict-schema.md`](docs/verdict-schema.md) — the verdict the build chain ends on, and how to read it.
- [`docs/tracker.md`](docs/tracker.md) — the tracker skill every issue command loads: its operations, states and markers, and how to replace it for another tracker.
- [`docs/chain.md`](docs/chain.md) — running the build chain unattended: the two scripts, their settings file, the permissions opt-in and a scheduler.
- [`docs/unattended.md`](docs/unattended.md) — running commands with nobody watching: what each touches, permissions, and the CI pattern.
- [`docs/troubleshooting.md`](docs/troubleshooting.md) — the common failures.
- [`docs/contributing.md`](docs/contributing.md) — how the plugin itself is changed.
- [`docs/review-trial.md`](docs/review-trial.md) — measuring a change to review-pr against `main` on a consuming repository's merged pull request.

## Layout

```
.claude-plugin/   plugin.json and marketplace.json
commands/         the slash commands
skills/           tracker/SKILL.md, how each tracker operation is carried out — the one file to replace for another tracker — and its test matrix
hooks/            hooks.json, no-chmod.sh and its test matrix
chain/            the scripts that run the chain, the runner, the pull request refresh and a stats repository's records, all but two with a test matrix beside them — run from a clone, on Linux; the commands also run stack.sh and pr-record.sh from the installed plugin
init/             setup.sh, the mechanical part of /gaffer:init and the check build makes before committing what init wrote, and its test matrix
defaults/         what the commands and the chain run on when a repository says nothing: conventions, review criteria and every unattended stage's model and effort
templates/        copyable starting points: a repository's own CONVENTIONS.md and REVIEW.md, and the workflows a stats repository copies
docs/             the guides above
```

## Licence

[MIT](LICENSE).
