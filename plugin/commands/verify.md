---
description: Orchestrator that turns "implementation looks done" into a reviewed, test-green branch — runs the full suite first and hard-gates on it, then reviews the branch once, fixes the confirmed findings its rules table calls for, and commits them on a green re-run, save one carry-on past a failure that does not reproduce. Stops short of the pull request. Runs unattended, so it can drive a loop.
---

Read `CLAUDE.md` for project context, and the conventions as *Repository conventions* below says, before proceeding.

**Load the `gaffer:tracker` skill with the Skill tool before the first tracker operation.** A line written `tracker: <operation> <arguments>` names an operation that skill says how to carry out on this repository's tracker; it is notation, not a command to run. This command's only operations are the two that read the issue off the branch name for the commit in step 3.

`/gaffer:verify` is the stage between `/gaffer:build` and `/gaffer:raise-pr`: it turns a feature branch into a **formatted, test-green, reviewed, fully-committed** branch with a clean working tree. It does not push, open a PR, or merge — `/gaffer:raise-pr` owns all of that, and you run it yourself afterwards.

**The full test suite gates everything downstream, and no review happens unless it is green** (save the one carry-on *When a suite run is not green* allows). The gate is structural: the review step is downstream of the step-1 exit code. Do not add a hook to police this ordering; the exit code *is* the gate. The one step that precedes the suite is formatting (step 1a), which the gate then covers.

**The review is one round, and its fix is read on the pull request.** A fix written in response to a review is new code, and someone who did not write it should read it. That reader is Review B — the `/gaffer:review-pr` review on the pull request (`REVIEW.md` → *Where it runs* says how it is run), which reads the whole PR diff, fix commit included — not a further round here. Re-reviewing the fix inside `/gaffer:verify` was tried and fed itself (step 2 says how), so step 2 runs once and step 3 commits what it led to.

`/gaffer:verify` runs to completion **without prompting**, so an automated loop can drive it. Reflection (`/gaffer:capture-learnings`) is **not** a step: it needs human curation, so it belongs at a supervised checkpoint after a batch — not inside each verify, where it would either block the loop or be auto-skipped to nothing. Nor is raising the pull request: it is the first irreversible act in the chain, and everything `/gaffer:verify` does is safe to re-run.

**Stop-on-failure is global:** if any step fails — the tree is dirty, a suite run is not green (save the one carry-on *When a suite run is not green* allows), the format tool errors, a review subagent errors, a confirmed finding that must be fixed cannot be — STOP at that step, report it to the invoker, and do not run any later step. Every such report says what state the working tree is in: clean, or holding uncommitted edits, and whose they are.

## Repository conventions

The steps in this file are generic. The conventions they run on — the formatter, the build-and-test command, the comment rule, the commit-message form, the hooks and plugins around them — live in two files, read section by section: the plugin's defaults in `${CLAUDE_PLUGIN_ROOT}/defaults/CONVENTIONS.md`, and the repository's own `CONVENTIONS.md` at the root of the repository this command runs in, written as additions to the defaults. Read both, and both `REVIEW.md` files below, before step 0; each step then applies its own rule together with the two sections under the matching heading — the default first, then the repository's, which wins where they conflict, and stands alone where its first line is `Replaces the default.`. Wherever this file says `CONVENTIONS.md` → *Heading*, it means those two sections read that way. The headings this command reads:

| Heading | Supplies |
|---|---|
| `Build, test and format` | the formatter steps 1a and 3 run, the build-and-test command steps 1b and 3 run, and the optional single-test command step 2 runs the tests its fixes changed with, and *When a suite run is not green* re-runs a failing test with |
| `Code quality` | the comment rule step 2 briefs `comment-analyzer` with, rates a breach of, and holds a fix to |
| `Commit messages` | the commit-message form steps 1a and 3 use |
| `Hooks, scripts and plugins` | the pull-request hook step 1b weighs, the hooks that can block a commit, and the plugin the reviewers come from |

How Review B runs is named by `REVIEW.md` → *Where it runs* — the plugin's `${CLAUDE_PLUGIN_ROOT}/defaults/REVIEW.md` and the repository's `REVIEW.md`, read the same way. A section under any other heading is read too, and applied where its text says. Where neither file has a heading, the step concerned runs on its generic rule alone, and the final report names each heading found in neither. A step whose convention is the thing itself — the command to run, the file to write — has no generic rule and no default, so where the repository supplies none the command STOPS rather than invent one, with the reason `conventions missing: <heading>`; the one exception is the formatter, whose default is none (step 1a). The repository's `CONVENTIONS.md` is read from the root of the repository this command runs in, and trusted as this command file is. The harness itself is not a repository convention: the verdict protocol, whatever drives the chain by reading it, and the sibling commands stay named in the steps, so whoever edits the protocol sees what consumes it.

**A plugin defaults file that cannot be read is a STOP, never a heading it lacks.** Where either of the plugin's defaults files, `${CLAUDE_PLUGIN_ROOT}/defaults/CONVENTIONS.md` or `${CLAUDE_PLUGIN_ROOT}/defaults/REVIEW.md`, cannot be read — the read is refused, the file is not there, or it fails any other way — run no step, and end on the failure verdict with the reason `defaults unreadable: <full path>`, `<full path>` being that file's path in full. Nothing stands in for it: not the repository's file alone, a copy found elsewhere, or what you remember of it.

## The branch's base

The base is the branch this one was built on: `main`, unless the branch is stacked on another. Read it from local git config with `git config --get "branch.<branch>.gafferBase"`, `<branch>` being the checked-out branch. Below, `<base>` is the branch's name and `<base-ref>` the revision to compare against.

- **It prints nothing (exit 1), or `main`:** both are `main`, the local branch, unfetched.
- **It names any other branch, and the branch still holds the commit it was built on:** that commit is `<base-ref>`, and nothing is fetched, so a `<base>` rewritten or deleted since changes nothing. The commit is what `git config --get "branch.<branch>.gafferBaseCommit"` prints, and the branch holds it where `git merge-base --is-ancestor <commit> HEAD` exits 0 and `git rev-list --merges <commit>..HEAD` prints nothing: what was merged in since is not the branch's work.
- **It names any other branch, and no such commit:** none is recorded, or the branch does not hold it. Fetch origin's copy with `git fetch origin "+refs/heads/<base>:refs/remotes/origin/<base>"`. `<base-ref>` is `origin/<base>`.

Where the base cannot be had, STOP: never fall back to `main`.

- The fetch says it couldn't find the remote ref. Reason: `base branch <base> not found on origin`.
- The fetch fails any other way: quote git above the verdict. Reason: `base branch <base> could not be fetched`.
- `git config --get`, of either key, exits with anything but 0 or 1: quote git above the verdict. Reason: `the branch's base could not be read`.

## Steps

**Every STOP below ends its report with the failure verdict, and nothing after it.** Where a step names the reason (`formatting failed`), report that reason verbatim; where it does not, write a short reason of your own. Whatever else the stop has to say — which finding was raised and by whom, what state the tree is in, what the recovery is — goes *above* the verdict, however naturally it reads to close on it. A stop message whose last line is not the verdict reaches whatever drives the chain as `no readable verdict` instead of the reason, and a runner that parks a failed issue then parks it with that non-reason.

0. **Preconditions (before any suite run or review).** Each of these is a **failure**, so each STOPS with the *Final report*'s failure verdict as the report's last line and nothing after it. Report the reason below verbatim; the explanatory sentence for a human goes *above* the verdict.
   - Run `git rev-parse --abbrev-ref HEAD`. If it is `main`, STOP immediately. Reason: `/gaffer:verify was run on main, not a feature branch`. Do not run the format pass or the suite, do not spawn reviewers.
   - Find the branch's base (*The branch's base*). Where that says to STOP, do not run the format pass or the suite, do not spawn reviewers.
   - Run `git log <base-ref>..HEAD --oneline`. If empty, STOP immediately. Reason: `no commits on this branch over <base>`. Do not run the suite or spawn reviewers.
   - Require a **clean working tree**. Run `git status --porcelain`; if it is non-empty, STOP, adding that committing or stashing them is the recovery. Reason: `the working tree has uncommitted changes`. A clean tree is what makes step 3 correct: after the review, *anything* that shows up in the tree is a review edit and nothing else.

1. **Format (1a), then the full test run (1b).**

   **1a — Format the tree.** Run the project's formatter, exactly as `CONVENTIONS.md` → *Build, test and format* gives it. Where the conventions name no formatter — the plugin's default — there is no format pass: skip 1a and the format pass in step 3, and say so in the final report.

   - Formatting runs **once here, and once more in step 3 if the review led to edits** — never per commit.
   - **If formatting changed files, commit them now** — `git add -A` and a message in the same `Refs #<N>: <imperative>` form step 3 uses (`CONVENTIONS.md` → *Commit messages*), e.g. `Refs #328: apply formatting` — *before* running the suite. This restores the clean tree step 3's invariant depends on. Do not carry format edits forward into the review commit; they belong in their own commit.
   - **If formatting changed nothing, make no commit.**
   - A **non-zero exit** from the formatter is a real failure (bad workspace argument, unparseable source) ⇒ **STOP and report**, with the reason `formatting failed`. A clean run that merely rewrote files is not a failure: the distinction is the exit code, not whether `git status` is dirty afterwards.
   - Formatting precedes 1b so that any change it makes is verified by the suite below.

   **1b — Full test run (always).** Run the project's build-and-test command (`CONVENTIONS.md` → *Build, test and format*) — always, including docs-only branches. Do not add a skip path for docs-only branches: this is the first whole-suite gate after `/gaffer:build`, whose run precedes formatting and review fixes. A hook `CONVENTIONS.md` → *Hooks, scripts and plugins* names re-runs the suite when the PR is created, but that hook fires inside a separately invoked `/gaffer:raise-pr` that may not happen for a long while, or at all — so skipping here would leave a branch reported verified that no suite ever ran against.
   - Gate on the run's **exit code**, not on any stored marker.
   - **Not green ⇒ follow *When a suite run is not green* below**, which decides whether the run stops or carries on. Where it stops, report the failures to the invoker and do nothing else — no review subagents. Where it carries on, go to step 2.
   - **Green ⇒ continue.**

2. **Review (synchronous — this is Review A).** One round, over the whole branch diff, `git diff <base-ref>...HEAD`. Note `git rev-parse HEAD` before spawning anyone; step 3 opens by checking it. On a base other than `main`, give every reviewer you spawn that command as the diff, say that what `<base>` introduced is not this branch's, and tell `pr-review-toolkit:code-simplifier` to edit only what the diff changes.

   **There is no second round.** Earlier rounds reviewed only text `/gaffer:verify` had just written, and fed themselves; Review B reads the fix commit on the pull request. So do not go back over your own fixes with another set of reviewers, however short the fix.

   **Who reviews.** Spawn independent, clean-context reviewer subagents over the branch diff and run a `/gaffer:review-slop` pass, in the two waves below. The clean-context subagents must not see the code being written — "do not inline the review" governs the *reviewing*. The *deciding-and-fixing* legitimately happens in `/gaffer:verify`'s own main loop.
   - Spawn the `pr-review-toolkit` reviewers that apply to this diff, as independent, clean-context Task subagents. The `pr-review-toolkit:` prefix is required — the bare names do not resolve. Leave out any reviewer that does not apply (e.g. `pr-review-toolkit:type-design-analyzer` on a docs-only diff). They run in **two waves**:
     - **Wave 1 — the reporters, in parallel.** `pr-review-toolkit:code-reviewer`, `pr-review-toolkit:silent-failure-hunter`, `pr-review-toolkit:pr-test-analyzer`, `pr-review-toolkit:type-design-analyzer` and `pr-review-toolkit:comment-analyzer` only **report** findings. Launch them together, and run `/gaffer:review-slop` (which emits a cleaned diff) while they work.
     - **Wave 2 — `pr-review-toolkit:code-simplifier`, alone, only after every wave-1 reviewer you launched and `/gaffer:review-slop` have returned.** It is the one reviewer that **edits files directly**, so it must not run while anything is still reading the tree. If it does not apply to the diff, skip wave 2. While it runs you may aggregate and validate wave-1 findings, but make no edit to the working tree until it has returned. Wave-1 findings and the cleaned diff are anchored to HEAD: before applying one, relocate it in the current file, and drop any the simplifier's edits already resolved, keeping it for the verdict's `items` all the same.
   - **Keep the waves — never run `code-simplifier` alongside the reporters.** They share one working tree, so a concurrent simplifier rewrites files the reporters are still reading, and their `file:line` anchors silently drift between the edited file and HEAD. Do not fix this instead by giving the simplifier its own worktree: step 3 finds review edits through `git status --porcelain`, and edits made in another worktree never show up there, so they would never be committed.

   **Ask every reviewer for a severity on one scale.** Tell each one to rate every finding it reports **Blocker**, **Important** or **Suggestion**, and to say which. The reviewers' own prompts rate on scales of their own and cannot be edited, so the brief is the only place this scale can be asked for. Quote beside it the **Text** and **Rating a finding about text** definitions below, and ask each to rate a finding about text by them.

   **Brief `pr-review-toolkit:comment-analyzer` with the comment rule** (`CONVENTIONS.md` → *Code quality*), quoted beside the severity scale, for the same reason: its prompt can ask for fuller explanations, and the brief is the only lever. A finding from any reviewer that only a rule-breaking comment would settle — asking for a comment that narrates the code, or that argues a decision the rule sends to a change-intent record or the commit message — is rejected as not real, whatever it was rated. Where a real finding comes with such a fix, make the fix the rule allows instead. A finding that a comment is missing something a competent reader needs, or that a comment is wrong, is judged on its merits like any other.

   **What to do with the findings.** Aggregate the returned findings and the cleaned diff. For each finding, first *validate it is real* — do not act on a false positive. Then find its row in the table below by severity and scope. **The table and the definitions under it are the only statement of which outcome a finding gets.**

   | Finding | Outcome |
   |---|---|
   | Rejected as not real | Not acted on |
   | **Blocker** or **Important**, in scope | **Fix it** |
   | **Blocker** or **Important**, out of scope | Not fixed |
   | **Suggestion**, any scope | Discretionary |

   What the table's words mean:

   - **Severity** — for a confirmed finding about text, what *Rating a finding about text* gives. For every other finding, the highest rating any reviewer who reported the finding gave it, on the scale they were briefed to use. A reviewer who reported it with no rating on that scale — unrated, or rated on a scale of its own — counts as having rated it Important when the finding is a defect and Suggestion when it is not, and the report marks the finding **unrated**. A hunk of the cleaned diff is a Suggestion. One more thing raises such a rating: a confirmed defect in scope takes at least the Important row whatever its reviewer called it. A *defect* there is something wrong in how code or a test behaves, as against an improvement to something already correct.
   - **Text** — comments, documents, prompts, and the wording of messages the program prints for people. A finding about any other output is about how code behaves, not about text.
   - **Rating a finding about text** — would a reader who believed the text do the wrong thing: run a wrong command, use a wrong option or field, call a member wrongly, make a wrong change to the code, or rely on a protection that is not there? If so, it is at least **Important**. If not, it is a **Suggestion**, whatever its reviewer rated it: a grammar, punctuation, style or wording slip, a harmless inaccuracy, a comment that is true but breaks the comment rule. A comment that would lead a reader to a wrong action is Important whether or not it also breaks the rule. Where it is in doubt whether a reader would be led to a wrong action:
     - **False text** is **Important**. It is a Suggestion only where you can say why no reader would act wrongly on it.
     - **Any other finding about text**, missing or ambiguous text included, is a **Suggestion**.
   - **Blocker** — a correctness bug, breakage, or anything that would ship broken.
   - **In scope** — the finding concerns the branch's own new or edited code, or breakage that code causes elsewhere. **Out of scope** — it concerns code the branch did not touch, *and* you have checked that the problem is there on `<base-ref>` (on a base other than `main`, at `git merge-base <base-ref> HEAD`, since `<base>` may have fixed it since), unchanged by this branch. A finding you have not shown that for is in scope, wherever the file is.
   - **Fix it** — fix it in the working tree, with the smallest change that removes the defect (see below). If a confirmed one genuinely cannot be fixed, **STOP and report**, naming the finding, the edits already applied for other findings, and that those edits are uncommitted and unverified. Discarding them is the recovery: committing them to satisfy step 0 on a later run would put untested code on the branch. Declining to fix one and leaving the tree empty is not a clean review.
   - **Not fixed** — do not fix it here. Name it in the final report with its severity. It does not block the verdict.
   - **Discretionary** — apply it if cheap and clearly correct, otherwise skip it.
   - **Not acted on** — nothing is changed for it, and it does not block the verdict.

   **On a base other than `main`, change no code that only `<base>` introduced**, save where the branch's own change is what broke it. Such code belongs to another pull request: a Suggestion about it is left unapplied, and any edit `pr-review-toolkit:code-simplifier` made to it is undone.

   **Make the smallest change that removes the defect.** No reviewer inside `/gaffer:verify` reads a fix, so keep it small enough to be read at a glance on the pull request. Where a sentence states something false, delete it or correct the one fact — do not write a fuller account in its place. A fixed comment, other than required public API documentation, says what is true, at no greater length than that needs, or is deleted where a competent reader would not miss it. Where what you cut argues a decision, carry that reasoning into the body of the step 3 commit message rather than dropping it. Where code misbehaves, change the lines that misbehave — do not restructure around them. Add a test, a guard, a comment or a document only where the finding itself is that it is missing. Anything larger that the review made you want belongs in its own issue, not in this commit.

   **Apart from *Rating a finding about text*, a rating can be raised, never lowered.** You may reject a finding as *not real*: that is a judgement about the facts. You may **not** re-rate a real Blocker or Important down to a Suggestion except by that test, nor decide a real one is "minor enough", nor narrow "the branch's own code" to exclude a file the branch edited, nor call a finding out of scope without the check that definition requires. The thing deciding the verdict must not be the thing that wants the run to finish.

   If a review subagent errors, STOP and report (stop-on-failure) — a wave-1 error means wave 2 is never launched.

   **Run every test the fixes added or changed, as the last thing step 2 does** — after every fix and wave 2, before step 3's format pass. Step 3's re-run runs the whole suite, so a mistake in a test written here would otherwise end the run red with the finding no longer in hand.
   - **Which tests.** Every test whose code differs from the HEAD step 2 noted, whoever edited it, `pr-review-toolkit:code-simplifier` included; new and untracked test files count. A parameterised test counts as changed when any of its cases or its body changed. An edit to a helper or fixture runs every test in its file.
   - **Run each** with the single-test command `CONVENTIONS.md` → *Build, test and format* gives, naming only those tests. Each must pass in every case, and the report records whether it passed first time.
   - **A test that fails is a fix that does not yet work.** Correct it with the same smallest-change rule. A correction keeps every case and the assertion the finding asked for; a case the assertion cannot hold for moves to a test of its own. Run it again, and run any test the correction newly added or changed too. At most two corrections per test, so three runs of it in all: a test still failing on the third run is a confirmed finding that cannot be fixed, so STOP as *Fix it* says, naming the finding (or, for an edit no finding asked for, the test), and the edits applied so far, uncommitted and unverified.
   - **Where the conventions give no single-test command, make no run here.** Step 3's whole-suite re-run is the check, and the report says no single-test run was made.

3. **Re-verify and commit the review's edits.** Step 0 required a clean tree and step 1a committed its own formatting, so `git status --porcelain` now shows exactly what the review changed — from *any* source (your own fixes **and** any files `pr-review-toolkit:code-simplifier` edited directly) — and nothing else.
   - **If the tree is clean and HEAD is where step 2 noted it:** the review changed nothing and the branch is verified. Skip the format pass, the re-run and the commit — go to step 4.
   - **Otherwise** — the tree has edits, or HEAD has moved because a reviewer committed something itself:
     - **Format, before the suite re-run** — the project's formatter, the same command as step 1a. A non-zero exit is a real failure ⇒ **STOP and report**, with the reason `formatting failed`; the tool merely rewriting files is not.
     - Re-run the project's build-and-test command. Not green ⇒ follow *When a suite run is not green* below; where it carries on, go to the commit. Where it stops, report — and say that the tree is dirty, that the edits in it are the review's failed fix (and its formatting), and that discarding them is the recovery. Do **not** commit them to satisfy step 0's clean-tree precondition on a later run: that would put a red fix on the branch. If HEAD had moved, name the commits from the noted value to HEAD as well: they are a reviewer's own, and they are in the red run too.
     - Once green, or carried on, **commit whatever the tree holds** with `git add -A` and a message in the project's `Refs #<N>: <imperative>` form — e.g. `Refs #328: apply /gaffer:verify review findings`, with `#<N>` the issue read off the branch name, not left as a placeholder: `tracker: branch-ref <branch>` yields the branch's reference, and `tracker: ref <that reference>` its mention form, the `#<N>` here. If the branch name carries no issue reference (`branch-ref` yields none), drop the `Refs #<N>: ` prefix and keep the rest. If either operation fails, drop the prefix the same way, commit, and quote what it reported in the final report. Commit immediately, with no further edit in between, so the suite run above was against exactly the code the commit contains. This is what makes the fixes reach the eventual PR — `/gaffer:raise-pr` pushes *commits*, so uncommitted or untracked working-tree edits would silently never leave this machine. `git add -A` is correct and complete here precisely because the tree started clean: it stages every review edit and its formatting (including new untracked files and deletions) with no risk of sweeping in unrelated local changes. If the format pass put every edit back and the tree is clean, there is nothing to commit.
     - The branch is verified. Go to step 4 — **do not review the commit you just made.**

4. **Stop here.** Do **not** push, open a PR, merge, or run `/gaffer:raise-pr`. Leave the working tree clean — everything committed to the branch — because that is exactly `/gaffer:raise-pr`'s entry condition.

## When a suite run is not green

A run of the build-and-test command that is not green comes here, from this command and from `/gaffer:pre-review`. Do not judge a failure from one re-run either way — it says little about a failure that happens a third or a tenth of the time: gather the counts below, then stop or carry on as they say.

1. **Name the failing tests** from the run's output. If any part of the build did not complete, the runner did not start, or the output names no failing test, there is nothing to re-run: STOP, with the reason `suite failed: the build did not complete, not re-run` or `suite failed: no failing test named, not re-run`.
2. **Re-run the failing tests ten times** with the single-test command `CONVENTIONS.md` → *Build, test and format* gives, naming only the failing tests; one invocation may name them all. Record, for each test, how many of the ten re-runs it failed:
   - all ten — **reproduced 10/10**;
   - some — **intermittent, failed k of 10**;
   - none — **did not reproduce, failed 0 of 10**.

   Where the conventions give no single-test command, re-run the whole build-and-test command three times instead, and record each test as **not determined, failed k of 3** — never as reproduced or intermittent, because three runs cannot tell the two apart (0 of 3: **did not reproduce, failed 0 of 3**). A test that fails in any re-run counts as a failing test.

   The counts are of the re-runs only; the run that sent you here is not among them.
3. **Say whether the branch touched each failing test.** Touched means the branch added or changed the failing test's file: the file appears in `git diff --name-only <base-ref>...HEAD`, with `<base-ref>` found as *The branch's base* in this file says, its STOPs included, whether or not the run that sent you here has found it, or, on a run against uncommitted edits, among those edits. In every other case — the file is untouched, or the output does not show which file the test is in — the report says the link was **not determined**. Never call such a failure unrelated, noise or a known flake: an untouched test file does not show the branch left alone the code the test exercises.
4. **Stop or carry on.**
   - Any failing test failed at least once in its re-runs ⇒ **STOP**.
   - The run that sent you here, or any re-run, was not green for a reason its failing tests do not account for — part of the build did not complete, the runner did not start or crashed, or a step such as a coverage or lint gate failed ⇒ **STOP**, with the reason `suite failed: not accounted for by a failing test`.
   - Every failing test did not reproduce, the branch touched none of their files, and every red run is accounted for by its failing tests ⇒ **carry on** to what the step that ran the suite does next on green. The final report names each such test with its counts and says its link was not determined.
   - Every failing test did not reproduce, but the branch touched any of their files ⇒ **STOP**. A failure that comes and goes in a test the branch wrote or changed is the intermittent bug in new code this check exists to catch.

**What the report says.** Every report on a suite failure, stop or carry-on, names each failing test, its count in the form above, and whether the branch touched it or the link was not determined. Never call a failure "stable", "deterministic" or "not a flake", whatever the counts: write the count. A stop's verdict reason says whether the failure reproduced, naming the failing test that failed the most re-runs (on a tie, one in a test file the branch changed), its count, and how many more failed, e.g. `suite failed: <test> reproduced 10/10`, `suite failed: <test> and 2 more, intermittent, failed 3 of 10`, `suite failed: <test> did not reproduce, failed 0 of 10, in a test file the branch changed`, or `suite failed: <test> not determined, failed 1 of 3`.

## The two reviews (Review A vs Review B)

- **Review A** — steps 2 and 3, synchronous, in-`/gaffer:verify`: the clean-context `pr-review-toolkit` subagents plus `/gaffer:review-slop`, run once over the branch diff. Its findings drive the step-2 fixes, which step 3 commits.
- **Review B** — asynchronous, on the PR: `/gaffer:review-pr`, which the project runs on the PR — `REVIEW.md` → *Where it runs* says how and when, and names any gate on it. It reads the whole PR diff, so it is what reads the commit step 3 made; it is handed none of Review A's findings. It is outside `/gaffer:verify` entirely, and nothing here waits on it.

## Final report

Report, in this order:

- Whether formatting changed anything, and the commit if it did — step 1a's, and step 3's if its commit carried formatting alongside the fix.
- The suite result(s). For any run that was not green, what *When a suite run is not green* says the report must: each failing test, its count, and whether the branch touched it — including a failure the run carried on past.
- Each test step 2 ran on its own after the fixes, and whether it passed first time or after how many corrections; or that no test was added or changed; or, where the conventions give no single-test command, that no single-test run was made.
- Which reviewers ran, and the commit step 3 made, if the review led to one. If HEAD had moved by step 3 because a reviewer committed itself, name each such commit by hash and say which reviewer made it: it is on the branch, but nothing in `/gaffer:verify` judged it against step 2's rules.
- Which review findings were fixed-and-committed, and which confirmed ones were not — each *Not fixed* finding and each Suggestion left unapplied, by name and severity. Mark as **unrated** any finding whose severity you set because its reviewer gave none on the scale, with one line on why it was or was not counted a defect. For each confirmed finding that text is false and that you rated a Suggestion, applied or not, say why no reader would act wrongly on it. **Apart from its entry in the verdict's `items`, this report is the only place an unfixed finding is recorded.** Do not raise an issue for one, write it to a file, or ask for it to go in the PR body: nothing carries Review A's findings to the pull request, so that Review B reads the branch untainted by them. The verdict's `findings` are the one thing that leaves this report: the counts, and one entry per finding that holds its one-line summary and file path, never more of its text.
- On the way to a `verified` verdict, add this **above the verdict**, never below it: "Run `/gaffer:raise-pr` to push the branch and open the PR — it derives the PR's closing line from this branch name and verifies it before use, then reports what it settled; check that line to confirm the link was made. Review B posts async on the raised PR, and `/gaffer:capture-learnings` folds it in when you next review the batch."

**Close the report with the verdict as its last line** — one JSON object on one line, at column 1, nothing else on that line and nothing after it. Exactly one of:

- `{"schema": 1, "outcome": "verified", "branch": "<branch>", "findings": {"critical": <n>, "major": <n>, "minor": <n>, "mechanical": null, "fixed": <n>, "left": <n>, "items": [<entries>]}}` — on success.
- `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` — on any failure.

`findings` counts this run's own confirmed findings, each once, as step 2's table placed them: `critical` those of Blocker severity, `major` Important, `minor` Suggestion, a cleaned-diff hunk among them; `fixed` those fixed and committed; `left` those confirmed and not fixed. A finding rejected as not real is not counted, nor is an edit `pr-review-toolkit:code-simplifier` made without reporting a finding. `mechanical` is always `null`: this command has no such category. Where no reviewer and no `/gaffer:review-slop` pass ran, every count is `null`, which says not looked for, as `0` does not, and there is no `items`. The `failed` verdict carries no `findings`.

`findings` also carries `items`, the review's entries ([`contracts/verdict-schema.md`](../contracts/verdict-schema.md) → *What a finding entry holds*), which the run's own record keeps and derives its counts from, so give them from the same decisions as the counts. Give one for every candidate a reviewer or the `/gaffer:review-slop` pass raised, a finding several of them reported once, and `[]` where they raised none. Each entry has:

- `severity`: `critical` for Blocker, `major` for Important, `minor` for Suggestion, as step 2 rated it. A finding rejected as not real keeps the severity its reviewer gave it, on the same rule for an unrated one. There is no `mechanical` entry.
- `kind`: the one that fits what the finding is about, of `correctness`, `security`, `contracts`, `tests`, `conventions`, `call-chain` and `other`, `other` where none does, and `conventions` for a cleaned-diff hunk.
- `file` and `line`, where the finding has a place, `file` relative to the repository root and `line` as it stands at the HEAD step 2 noted, not relocated for any later edit, and `null` where it is about the branch as a whole; and `summary`, one line of your own words, at most 200 characters.
- `verdict`: `confirmed` for a finding step 2 validated as real, `rejected` for one it rejected as not real. A finding the simplifier's edits resolved is `confirmed` where you validated it before dropping it and `unverified` where you did not.
- `outcome`, on every entry but a rejected one: `fixed` for each finding fixed and committed, a Suggestion applied among them, and for each the simplifier's edits resolved, whatever its verdict; otherwise `left`, with the reason `out-of-scope` for a Blocker or Important finding the table calls out of scope and `deferred` for a Suggestion left unapplied.

The entries carry no `n`.

The schema — its fields, what each outcome carries, how it is read — is [`contracts/verdict-schema.md`](../contracts/verdict-schema.md) in the plugin (`${CLAUDE_PLUGIN_ROOT}/contracts/verdict-schema.md`). The fixed reasons this command emits are `formatting failed` (step 1a or step 3), step 0's precondition reasons, those of *The branch's base*, `conventions missing: <heading>` and `defaults unreadable: <full path>` (*Repository conventions*), and the `suite failed: …` forms *When a suite run is not green* gives. Anything else is a short reason of your own.

What ends the report is the whole of what the chain reads:

- **Nothing may follow it.** Not a closing sentence, not a blank-line-and-a-postscript: a report whose last line is anything but the verdict stops the chain as unreadable. A code fence around the verdict is tolerated; a sentence after the fence is not.
- **Nothing above it can be mistaken for it.** Quote either verdict as often as the report needs to — a failure verdict a reviewer raised, a table of both — and it changes nothing.
- **The verdict carries nothing but its fields.** `Verdict: {…}` is not a verdict, because the line must be the object and nothing else; neither is a success verdict with a hedge after it — `{…} (2 Important deferred)` is read as no verdict at all, not as a pass — nor one that carries a `reason`, which contradicts itself. A deferred finding belongs in the report above and in `items`, never as text around the verdict.

Never report verified over a red suite — save a failure *When a suite run is not green* carried on past, which the report names — a confirmed finding whose row in step 2's table is **Fix it** and that is still unresolved, or an uncommitted change.
