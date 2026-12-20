# Troubleshooting

## The `/gaffer:` commands are not offered

`claude plugin list` should name `gaffer@gaffer-claude`; if not, run the two commands under *Installing* in the [README](../README.md). A repository's settings can enable the plugin but not install it, so each machine installs it once; `/plugin` then reports "enabled in project settings but isn't installed here". A project not yet trusted gets no commands either.

## `conventions missing: Build, test and format`

`/gaffer:build`, `/gaffer:verify`, `/gaffer:pre-review` or `/gaffer:refresh-pr` stopped because no build-and-test command is stated — the one convention with no default. Add the section to the repository's `CONVENTIONS.md`, as [`getting-started.md`](getting-started.md) step 4 shows, or re-run `/gaffer:init` if a file in the repository already runs it.

## `/gaffer:build` stops without starting

It checks its starting point first: nothing uncommitted but the setup files `/gaffer:init` writes, none of which `origin/main` has changed, `main` checked out, no unpushed local commits, an open issue with no open PR, and no leftover branch holding uninspected commits or a setup commit this run would lose. Its report names which failed. It never resets, stashes or deletes anything to clear its own way. A later stop is not a starting-point check: where the issue cannot be built without a new dependency in a library the repository marks as dependency-controlled, it stops mid-build and says so.

## A reviewer subagent could not be found

`/gaffer:verify` spawns its reviewers by their `pr-review-toolkit:` names: `claude plugin install pr-review-toolkit@claude-plugins-official`, and enable it beside `gaffer`.

## `git`, `gh` or `jq` not found; `gh` not signed in

Install the tool; for `gh`, `gh auth login` in the account the remote accepts. A scheduled job starts with a minimal `PATH`, so name where each tool lives.

## `defaults unreadable: <full path>`

The command could not read one of the plugin's `defaults/` files, the one the message names, and stopped; `review-pr` and `review-followup` posted nothing, `reviewissue` changed nothing on the issue, and `confirmissue` changed nothing on the issue. In a headless run that is usually a read denied outside the working directory. `chain.sh` passes the plugin checkout's directory to every stage with `--add-dir`, so this comes from a command run outside the chain: allow the plugin's directory under `permissions.additionalDirectories` in `~/.claude/settings.json`, pass it with `--add-dir`, or bypass permissions. Interactively, accept the prompt ([`unattended.md`](unattended.md)).

## The hook refused a `chmod`

Run the script as `bash script.sh`, or record the bit on a committed file with `git add --chmod=+x <path>`. `GAFFER_ALLOW_CHMOD=1` bypasses the hook for one call and says so; the repository's `ask` rule still applies behind it.

## A CI review ran green but posted nothing

The action exits green whenever the model finishes. Add the post-condition step ([`unattended.md`](unattended.md), *In CI*), then read the log for the refused tool call — usually a `gh` subcommand missing from `--allowedTools`, or a scratch path under `.claude/`.

## The runner parked an issue

Read the comment: it names the stage, the reason and the log on the build machine, and whether a branch was kept or pushed. Fix what it names, then remove the `parked` label and the next firing builds the issue again from scratch. A comment saying the usage limit was reached needs only the label removed once the limit has reset ([`chain.md`](chain.md)).

## The runner refused to start

Its message names what it refused on, before anything was selected: a settings key missing, misspelt or wrongly shaped; a plugin checkout that is not on `main`, has local edits or commits, or has no `origin/main`; a clone not marked `chain-next.dedicated`; or a missing tool, `flock` most often. Nothing was reset and no issue was parked.

## A command behaved wrongly for this repository

If the generic rule is wrong, or the command misread a section under the right heading, raise an issue here with the command, the input and what it did. Until the fix lands, a repository section under the matching heading is the workaround, since the repository's file wins. Never edit an installed copy: the next update overwrites it.
