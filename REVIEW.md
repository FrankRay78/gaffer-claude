# Review criteria

This repository's additions to the gaffer plugin's default review criteria. Each section sits under a heading the plugin's `defaults/REVIEW.md` documents — the part of `/gaffer:review-pr`'s method it extends — and is read together with the plugin's section of the same name; this file wins where the two conflict. A section whose first line is exactly `Replaces the default.` is read instead of the plugin's section. Delete any section this repository has nothing to add under. In CI the review reads the default branch's copy of this file, never the pull request's, so a change here takes effect on merge, and is itself a change that always needs the maintainer.

## Where it runs

- **`/gaffer:review-pr`** — [`.github/workflows/review-pr.yml`](.github/workflows/review-pr.yml), on a pull request the maintainer opens from a branch of this repository, once it is opened ready or marked ready; a draft waits. It re-runs by re-running that pull request's *Review PR* run from the Actions tab; the workflow has no *Run workflow* button, because a dispatched run would execute the checkout's own `.claude/` hooks.
- **`/gaffer:review-followup`** — [`.github/workflows/review-followup.yml`](.github/workflows/review-followup.yml), when the `review-followup` label is added to such a pull request, by the maintainer or by `@claude` on the maintainer's request; the label comes off when the run ends.
- **Both** — post as `github-actions[bot]`, and a hand run of either posts as `FrankRay78`: a follow-up counts only these two accounts' marked reviews as rounds. Both run on `main`'s copy of this file and `CONVENTIONS.md`, put in place over the checkout's before the agent starts, and on gaffer's commands loaded from a clone of `main`, never the pull request's — [`docs/contributing.md`](docs/contributing.md) → *Continuous integration*.

## Severity

- **Who can act on this repository** — one maintainer, with no collaborators, and no outside contributions accepted. Only the maintainer, and the agents acting for them, can push a branch, open a pull request the review runs on, or write something on an issue that the chain will build: the chain runner, `@claude` and these review workflows. Rate a security finding with that in mind.
- **Anyone outside that** — a stranger's fork, issue, comment or review — counts as the attacker, and a finding that gives them access they don't already have keeps its default severity.
- **A finding that needs the maintainer, or one of their agents, to act against the repository on purpose** — planting files or git metadata, building a decoy repository, writing a hostile branch — is a Minor at most. That rating holds unless the review can show the step happens without anyone meaning it to, or gives a stranger a route in. Such an actor can already do more than any one gate stops, so hardening against them is a choice for the maintainer, not a merge blocker.
- **Mandatory rules** — every rule in [`docs/contributing.md`](docs/contributing.md) → *What a change must keep to*. A breach of one is a Major.

## What not to flag

- **The `shell-tests` gate** — every committed `*.tests.sh` passing, every tracked JSON file parsing, and `claude plugin validate .`, `claude plugin validate ./plugin` and `claude plugin validate ./stats` — [`.github/workflows/shell-tests.yml`](.github/workflows/shell-tests.yml).
- **A missing test for a Markdown change** — a command, skill, default, template or doc has no test by design, and none is written for its wording — [`CONVENTIONS.md`](CONVENTIONS.md) → *Test-driven development*.
- **A pull request that records no manual trial of a changed command** — the maintainer makes that trial before merging, and no unattended stage can — [`docs/contributing.md`](docs/contributing.md) → *Tests and checks*.
- **The `link-check` gate** — every markdown link to a file in this repository, and the heading it names, resolving — [`.github/workflows/link-check.yml`](.github/workflows/link-check.yml).

## Contracts

- **The interfaces between the plugin and a repository** — [`docs/interfaces.md`](docs/interfaces.md).
- **The verdict schema** — [`plugin/contracts/verdict-schema.md`](plugin/contracts/verdict-schema.md).
- **The chain settings file** — [`docs/chain.md`](docs/chain.md) → *The settings file*.
- **Unattended commands' outward-facing acts** — [`docs/unattended.md`](docs/unattended.md).

## Context to load

- **Rules for changing the plugin** — [`docs/contributing.md`](docs/contributing.md).
- **The interfaces with a repository** — [`docs/interfaces.md`](docs/interfaces.md).
- **The chain scripts** — [`docs/chain.md`](docs/chain.md).
- **How the stages fit together** — [`docs/workflow.md`](docs/workflow.md).

## Change map

- **Top-level directories** — [`docs/contributing.md`](docs/contributing.md) → *Layout*: `.claude-plugin/`, `plugin/`, `chain/`, `plugin-tests/`, `stats/`, `evals/`, `docs/`, `.github/`.

## Tests

- **Test matrices and what each specifies** — [`docs/contributing.md`](docs/contributing.md) → *Tests and checks*.
