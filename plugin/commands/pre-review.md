---
description: Review the current branch's open pull request with /gaffer:review-pr --dry-run --with-notes, fix what that review confirms once, push the fix, and mark the pull request ready if it was a draft. Posts no review. Runs unattended, so the chain can run it as the stage after raise-pr.
argument-hint: ""
---

Read `CLAUDE.md` for project context, and the conventions as *Repository conventions* below says, before proceeding.

**Load the `gaffer:tracker` skill with the Skill tool before the first tracker operation.** A line written `tracker: <operation> <arguments>` names an operation that skill says how to carry out on this repository's tracker; it is notation, not a command to run. This command's only operations are the two that read the issue off the branch name for the fix commit.

`/gaffer:pre-review` runs the repository's own review over a pull request before that review is posted, and fixes what it finds while fixing is cheapest. It runs `/gaffer:review-pr --dry-run --with-notes` against the current branch's open pull request, makes **one** fix pass over what that review confirms, pushes the fix once the suite is green or its only failures are ones `/gaffer:verify`'s rule carries on past, corrects the pull request body where a finding or mechanical note is about the body, and then marks the pull request ready for review if it was a draft. Where the repository runs its review in CI on a pull request being marked ready (`REVIEW.md` → *Where it runs*), marking it ready starts that review; either way the posted review then runs on a pull request whose verified findings are already dealt with.

It is the stage every full chain run ends with, after `/gaffer:raise-pr --draft` ([`docs/chain.md`](https://github.com/FrankRay78/gaffer-claude/blob/main/docs/chain.md)), and it runs the same way by hand: to pre-review a pull request you raised yourself, or to finish a draft a failed chain run left open. A pull request that is already ready for review stays as it is — only a draft is marked ready.

**It is not `/gaffer:verify`'s review.** Verify's reviewers ask generic quality questions of a branch before any pull request exists. This one asks the repository's own: `/gaffer:review-pr` judges against `REVIEW.md`. Both run; neither replaces the other.

**The fix pass runs once, and its fix is read on the pull request.** Do not review your own fix, here or by running the dry-run review again: `/gaffer:verify` reviewed its own fixes for up to four rounds once, and the later rounds only ever reviewed text the stage had just written. The posted review reads the fix commit, as it reads verify's.

**Nothing from this review reaches the posted one.** The dry run posts nothing — no review, comment, reply or label — and nothing it found is written to the pull request body, a commit message, a comment or a file the posted review reads. The posted review judges the pull request on what it sees, as verify's hand-off already requires. The one record of what this review found, fixed and left is this command's own report; its verdict also carries counts, with no item's text, which a chain keeps where no review reads them until the pull request closes.

**Stop-on-failure is global:** if any step fails, STOP at that step, report it, and run no later step. A stop never marks the pull request ready, and never pushes anything the suite has not passed. The one red run that is not a stop is a failure step 3 carries on past. Every stop report says what state the working tree is in, whether anything was pushed, and that the pull request is still a draft where it was one.

## Repository conventions

The steps in this file are generic. The conventions they run on live in two files, read section by section: the plugin's defaults in `${CLAUDE_PLUGIN_ROOT}/defaults/CONVENTIONS.md`, and the repository's own `CONVENTIONS.md` at the root of the repository this command runs in, written as additions to the defaults. Read both before step 0; each step applies its own rule together with the two sections under the matching heading — the default first, then the repository's, which wins where they conflict, and stands alone where its first line is `Replaces the default.`. Wherever this file says `CONVENTIONS.md` → *Heading*, it means those two sections read that way. The headings this command reads:

| Heading | Supplies |
|---|---|
| `Build, test and format` | the formatter and the build-and-test command step 3 runs against the fix, and the optional single-test command step 3 re-runs a failing test with |
| `Code quality` | the comment rule step 2 holds every comment its fix adds or changes to |
| `Commit messages` | the commit-message form step 3 uses |
| `Scratch files` | the git-ignored file step 4 writes a corrected body to |

A section under any other heading is read too, and applied where its text says. Where neither file has a heading, the step concerned runs on its generic rule alone, and the final report names each heading found in neither. A step whose convention is the thing itself — the command to run, the file to write — has no generic rule and no default, so where the repository supplies none the command STOPS rather than invent one, with the reason `conventions missing: <heading>`; the one exception is the formatter, whose default is none. The review criteria are `/gaffer:review-pr`'s, read by it from `REVIEW.md`. The harness itself is not a repository convention: the verdict protocol, whatever drives the chain by reading it, and the sibling commands stay named in the steps.

**A plugin defaults file that cannot be read is a STOP, never a heading it lacks.** Where the plugin's `${CLAUDE_PLUGIN_ROOT}/defaults/CONVENTIONS.md` cannot be read — the read is refused, the file is not there, or it fails any other way — run no step, and end on the failure verdict with the reason `defaults unreadable: <full path>`, `<full path>` being that file's path in full. Nothing stands in for it: not the repository's file alone, a copy found elsewhere, or what you remember of it. Step 1's review stopping on a defaults file it cannot read ends this run too, with its reason verbatim.

## Steps

**Every STOP below ends its report with the failure verdict, and nothing after it.** Where a step names the reason, report it verbatim; where it does not, write a short reason of your own that names the finding or the failing step. Whatever else the stop has to say goes *above* the verdict.

0. **Preconditions (before the review).** Each is a failure, so each STOPS with the failure verdict.
   - `git rev-parse --abbrev-ref HEAD` is not `main`. Reason: `/gaffer:pre-review was run on main, not a feature branch`.
   - `git status --porcelain` is empty. Reason: `the working tree has uncommitted changes`. A clean tree is what lets step 3 treat everything in it as the fix and nothing else.
   - `gh pr view <branch> --repo <R> --json number,url,state,isDraft,headRefName,headRefOid` names an open pull request for this branch, `<branch>` being the name the first check read. `<R>` is origin's repository under its current name, where `/gaffer:raise-pr` opens the pull request: the `owner/repo` of `git remote get-url origin`, resolved with `gh repo view <owner/repo> --json nameWithOwner --jq .nameWithOwner`. Left to choose, `gh` looks on the upstream of a fork clone, which has no pull request for this branch. Reason: `no open pull request for this branch`.
   - `git rev-parse HEAD` equals the pull request's `headRefOid`, so the review reads exactly what is pushed, in this checkout, and the fix lands on top of it. Reason: `the branch and its pull request are at different commits`.

   Note whether the pull request is a draft (`isDraft`); step 5 reads it. Note `headRefOid` as the starting HEAD; step 3 reads it.

1. **Review, posting nothing.** Run `/gaffer:review-pr <url> --dry-run --with-notes` in this session (the Skill tool, `gaffer:review-pr`), with the pull request's URL from step 0, so it reviews the pull request on `<R>`, and follow it up to where its *Phase 4* stops a run under this command. With HEAD at the pull request's head it reviews this checkout in place. `--dry-run` is not optional: the run must post no review, comment, reply or label, and if you see that it posted anything, STOP. Reason: `the dry-run review posted to the pull request`. Nor is `--with-notes`: without it the review verifies no notes and gives none, and the mechanical ones would go unfixed.

   **Print neither the review nor a findings line**, and go on to step 2 with no message in between: the only report this run writes is its own *Final report*. From the review, take every **finding** (Critical or Major, verified) and every **note** (Minor or mechanical, verified), each with its `file:line`, claim and any **Pre-existing** tag. If the review stops before it has set its tier, STOP with its reason.

   Drop any item about the pull request's title: this command does not check, change or report on the title, and does not fail over it, even where the title does not match a form `CONVENTIONS.md` → *Pull requests* names. Such an item is not counted, fixed or named in the report, and the title is left exactly as it is.

   `/gaffer:review-pr` reads `REVIEW.md` from this checkout, so on a branch that edits `REVIEW.md` this review judges by the branch's copy where the posted review in CI uses the default branch's. The report says so when the branch touches it.

2. **Decide and fix.** The table is the only statement of what happens to an item:

   | Item | Outcome |
   |---|---|
   | Critical or Major finding | **Fix it** |
   | Mechanical note | **Fix it**, held to the no-added-complexity test |
   | Minor note | **Left** |
   | Anything tagged **Pre-existing** | **Left** |

   - **The no-added-complexity test.** A mechanical note's fix adds no complexity likely to cause further findings: no new branch, guard, helper, option or test case added just to satisfy the note. A mechanical note whose fix would fail it is **Left**. This is not re-rating the note: it stays mechanical, and the report names it as left for this reason.
   - **Fix it** — fix it in the working tree with the smallest change that removes the defect: correct the one fact, change the lines that misbehave, add the missing test where the finding is that a test is missing. Hold every comment the fix adds or changes to the comment rule (`CONVENTIONS.md` → *Code quality*): say what is true at no greater length than that needs, or delete the comment where a competent reader would not miss it, and carry reasoning a comment would argue into the step 3 commit message body. Do not restructure around it; anything larger belongs in an issue of its own. Findings and notes were both verified by the review, so do not re-judge either, and do not re-rate a finding down or a mechanical note up to Minor. Mechanical notes are fixed alongside the findings, in step 3's one fix commit, never in a commit of their own. If one that must be fixed genuinely cannot be, STOP, naming it, and say that the edits already in the tree are uncommitted and unverified and that discarding them is the recovery.
   - **A finding or mechanical note about the pull request body** — missing evidence, an unstated breaking change, a body that disagrees with the diff — is fixed in the body, not the code: write the corrected body in full and hold it for step 4. Correct what the finding or note names and nothing else, keep any block between `<!-- gaffer-rebase -->` and `<!-- /gaffer-rebase -->` as it is, and leave no trace of this review in it.
   - **Left** — not fixed and not carried anywhere: a Minor note needs the author's judgement, and a Pre-existing item is work the branch did not cause, so fixing it would fold an unrelated mission into the branch. Name each in the report.

   If a subagent this step starts errors, STOP. Every STOP in this step also names, by `file:line` and claim, each finding and note not fixed.

3. **Verify, commit and push the fix.** If the tree is clean and `git rev-parse HEAD` still equals the starting HEAD from step 0, there is no fix commit: go to step 4. Otherwise — the tree is dirty, or something committed during steps 1–2 — every bullet below runs, and the commit bullet commits whatever is uncommitted:
   - **Format** with the project's formatter (`CONVENTIONS.md` → *Build, test and format*); skip where it names none. A non-zero exit ⇒ STOP. Reason: `formatting failed`.
   - **Run** the project's build-and-test command. Not green ⇒ follow *When a suite run is not green* in `/gaffer:verify`, read from `${CLAUDE_PLUGIN_ROOT}/commands/verify.md` and not from memory, which re-runs the failing tests and decides from their counts whether to stop or carry on. Where it says the branch, read the branch or the fix: a file the fix changed counts as touched, whether it is among the tree's uncommitted edits or in a commit made since the starting HEAD. Where it carries on, go to the commit. Where it stops, STOP with the `suite failed: …` reason it gives, and say that the tree holds the fix uncommitted, that nothing was pushed, and that discarding the edits is the recovery — or, where HEAD has moved, resetting to the starting HEAD. Do not commit a fix it stops on.
   - **Commit** whatever the tree holds with `git add -A`, immediately (skip where nothing is uncommitted), in the project's form (`CONVENTIONS.md` → *Commit messages*) — e.g. `Refs #<N>: apply pre-review findings`, with `#<N>` the issue read off the branch name: `tracker: branch-ref <branch>` yields the branch's reference, and `tracker: ref <that reference>` its mention form, the `#<N>` here. Where the branch carries no reference (`branch-ref` yields none), write no prefix. If either operation fails, drop the prefix the same way, commit, and quote what it reported in the report. The message names no finding, and no failure carried on past.
   - **Push** with `git push`. A failed push ⇒ STOP, saying that the fix is committed locally and not pushed.

   Do not review the commit you just made.

4. **Correct the body**, where step 2 held a corrected body. Write it to `pre-review-body.md` in the scratch directory (`CONVENTIONS.md` → *Scratch files*) with the native `Write` tool, never a shell heredoc, and run `gh pr edit <number> --repo <R> --body-file <scratch file>`. A failure ⇒ STOP; say what was pushed.

5. **Settle the base, then mark it ready.** Where the branch is stacked — `git config --get "branch.<branch>.gafferBase"` names a branch other than `main` — first run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack.sh" settle <url>`. Where the base's pull request has merged, it puts the commands that rebase the branch onto `main` into the description and prints them: give them in the final report as printed, and **do not mark the pull request ready**, since its diff on GitHub holds the base's commits too until the branch is rebased. That is not a failure. A failure of the command ⇒ STOP; say what was pushed. It prints nothing where the base has not merged.

   Otherwise mark it ready, only if step 0 found a draft: `gh pr ready <number> --repo <R>`. A failure ⇒ STOP, saying the fix is pushed and the pull request is still a draft. A pull request that was already ready is left alone.

## Final report

Report, in this order:

- The pull request, and whether it was a draft and is now ready. Where step 5 left it a draft because its base has merged, say so, with the commands it printed.
- What the review found: the counts of findings by severity, of Minor notes and of mechanical notes, and the risk tier and human-review level it set. Where the repository has no `REVIEW.md`, say the review ran on the defaults alone.
- What was fixed: each finding and mechanical note fixed, by `file:line` and claim; the fix commit, and the suite's result against it: green, or carried on past as the next bullet records; and whether the body was corrected. Or that there was nothing to fix and no commit was added.
- For any suite run that was not green, stop or carry-on, what *When a suite run is not green* says the report must: each failing test, its count, and whether the branch or the fix touched it or the link was not determined. This report is the only place a failure carried on past is recorded — not the pull request body, a comment, a review or the commit message.
- What was left: each Minor note, each Pre-existing item, each mechanical note whose fix would fail the no-added-complexity test (step 2), and each mechanical note whose claim did not hold, by `file:line` and claim. This report is the only place they are recorded — do not raise an issue for one, write it to a file, or put it in the pull request.
- Whether the branch edits `REVIEW.md` (step 1).

**Close the report with the verdict as its last line** — one JSON object on one line, at column 1, nothing else on that line and nothing after it. Exactly one of:

- `{"schema": 1, "outcome": "pre-reviewed", "pr": "<url>", "findings": {"critical": <n>, "major": <n>, "minor": <n>, "mechanical": <n>, "fixed": <n>, "left": <n>, "items": [<entries>]}}` — the review ran, every item the table says to fix is fixed and pushed over a green suite or one step 3 carried on past, and the pull request is ready for review, or left a draft because its base has merged (step 5).
- `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` — on any failure.

`findings` may also carry `items`, the review's entries ([`contracts/verdict-schema.md`](../contracts/verdict-schema.md) → *What a finding entry holds*), which the run's own record keeps and derives its counts from. Give one for every entry `/gaffer:review-pr` step 11 would put on its findings line, by the rules there, except any about the pull request's title, with the `outcome` this command settled: `fixed` for each item step 2 fixed, in the code or the body; otherwise `left`, with the reason `out-of-scope` for a Pre-existing item, `deferred` for a Minor note and `not-worth-fixing` for a mechanical note that failed the no-added-complexity test, and the outcome `no-change-needed` for a mechanical note whose claim did not hold. A candidate the review rejected or dropped unverified keeps the verdict and outcome those rules give it. The entries carry no `n`, and are given from the same decisions as the counts.

`findings` counts what this run reported: `critical` and `major` the review's findings of each severity, `minor` and `mechanical` its notes of each kind, `fixed` the findings and notes step 2 fixed, in the code or the body, and `left` every one it did not, Pre-existing items and mechanical notes left for either reason among them. An item about the title, which step 1 drops, is not counted. The `failed` verdict carries no `findings`.

The schema is [`contracts/verdict-schema.md`](../contracts/verdict-schema.md) in the plugin (`${CLAUDE_PLUGIN_ROOT}/contracts/verdict-schema.md`). Whatever drives the chain reads only what ends the report: nothing may follow the verdict; the `pr` URL must be bare, not an autolink or a markdown link; and nothing else may share the line. A code fence around the verdict is tolerated, a sentence after the fence is not.

Never report `pre-reviewed` over a red suite — save a failure step 3 carried on past, which the report names — an unfixed item the table says to fix, an unpushed commit, or a pull request still a draft — save one step 5 leaves a draft because its base has merged.
