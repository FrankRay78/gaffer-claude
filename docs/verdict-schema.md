# The verdict schema

Every stage command in the build chain — `/gaffer:build`, `/gaffer:verify`, `/gaffer:raise-pr` and `/gaffer:pre-review` — and `/gaffer:refresh-pr` ends its report with a verdict: one JSON object, the last thing in the report, saying whether the stage succeeded and what it produced. The human-readable report sits above it. The verdict is the contract between the commands and whatever drives them — a chain script that starts the next stage only on a success verdict and stops on anything else, or the refresh script that accepts a resolution only on one. This file is the one place the schema is stated: the commands show the verdict they write and the plugin's own chain scripts, `chain/chain.sh` and `chain/refresh-pr.sh`, say how they read it, and both point here for the fields.

## Version 1

```json
{"schema": 1, "outcome": "<outcome>", ...payload}
```

| Field | Type | Present | Meaning |
|---|---|---|---|
| `schema` | number | always | The version of this schema the verdict follows. `1`. |
| `outcome` | string | always | What the stage concluded: `ready`, `verified`, `raised`, `pre-reviewed`, `resolved` or `failed`. Matched exactly, lowercase. |
| `branch` | string | with `ready` and `verified` | The branch the stage left its work on. Non-empty, no whitespace. |
| `pr` | string | with `raised` and `pre-reviewed` | The pull request this run opened, or for `pre-reviewed` the one it reviewed and fixed, left ready for review or, where its base has merged, still a draft, as a bare URL: `https://github.com/<owner>/<repo>/pull/<n>`. Not an autolink, not a markdown link, nothing after it. |
| `commit` | string | with `resolved` | The merge commit that resolves the conflicts, as its hexadecimal object name. |
| `findings` | object | with `verified` and `pre-reviewed` | What the stage's review counted: `critical`, `major`, `minor`, `mechanical`, `fixed` and `left`, each a whole number, or `null` where the run did not look for that kind of item. Added to version 1: a reader that does not know it behaves as without it, and a missing or unreadable one changes no outcome. A `failed` verdict carries none. The object may also carry `items`, the stage's findings one by one — `/gaffer:verify`'s verdict lists them as `/gaffer:pre-review`'s does: see *The findings line*. |
| `reason` | string | with `failed` | Why the stage stopped, as one short line of prose. A reader passes it on with outer whitespace stripped and any line break or run of whitespace inside it flattened to one space, so it lands on one line; nothing else is changed. |

Each command has one success outcome, and all five share the failure outcome:

| Command | Success | Failure |
|---|---|---|
| `/gaffer:build` | `{"schema": 1, "outcome": "ready", "branch": "<branch>"}` | `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` |
| `/gaffer:verify` | `{"schema": 1, "outcome": "verified", "branch": "<branch>", "findings": {…}}` | `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` |
| `/gaffer:raise-pr` | `{"schema": 1, "outcome": "raised", "pr": "<url>"}` | `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` |
| `/gaffer:pre-review` | `{"schema": 1, "outcome": "pre-reviewed", "pr": "<url>", "findings": {…}}` | `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` |
| `/gaffer:refresh-pr` | `{"schema": 1, "outcome": "resolved", "commit": "<sha>"}` | `{"schema": 1, "outcome": "failed", "reason": "<short reason>"}` |

A success verdict is written only for work the run did: `raised` names a pull request this run opened, `ready` and `verified` describe a suite this run saw pass, and `pre-reviewed` names a pull request this run reviewed, whose fixes it pushed over a passing suite and which it left ready for review, or a draft where its base has merged, and `resolved` a merge commit this run made and saw the suite pass on — save that `verified` and `pre-reviewed` may carry on past a failure that did not reproduce in a test file the branch, or pre-review's fix, left untouched, or whose file the output did not show, which the report names. A success verdict that also carries a `reason` contradicts itself and is not read as a success.

**Fields a reader does not recognise are ignored.** A verdict of version 1 may carry more than the fields above, and a reader of version 1 behaves exactly as it would without them. That is what lets a command add to its verdict — assumptions, deferred findings — without a version bump and without touching anything that reads it.

## How a verdict is read

**Position is the verdict's identity.** The verdict is whatever ends the report, and nothing else in the report is read: the final non-blank line, or — because a model writing JSON will often fence it — the whole body of a code fence that closes the report. A verdict quoted anywhere above that, in a code block, a list, a table or a sentence, cannot be mistaken for the stage's own, because a quotation cannot fake being last. A report that ends on anything else — a closing sentence, a note after the verdict — has no readable verdict, however correct the verdict above it was.

**Decoration around the object is tolerated.** The verdict is written by a model, and asking for a bare line does not always get one, so a reader strips one leading heading, blockquote, bullet or numbered-item marker (one, not a stack), a run of `*`, `_` or backticks wrapping the line, an indent of up to three spaces, and the code fence around it when that fence closes the report. Four spaces or a tab is markdown's indented code block — a quotation — and is not stripped. Anything beyond that leaves the text something other than one JSON object, which is no verdict.

**What a reader does with it**, in this order:

1. The text is not one JSON object — prose, malformed JSON, two objects, an array, the retired text verdict (`READY branch=…`), or an empty report: the stage has **no readable verdict**, and the reader says so rather than guessing.
2. The object has no `schema`: no readable verdict, naming the missing version.
3. The `schema` is a version the reader does not know: the stage fails with a reason **naming that version**. Nothing else in the verdict is read, not even a reason — a reader cannot know what the fields of a version it does not understand mean.
4. The object has no `outcome`, or one that is not a string: no readable verdict.
5. The `outcome` is `failed`: the stage failed, with its `reason`. An empty or missing reason is reported as a failure with no reason, never as a dangling dash.
6. The `outcome` is not the one this stage succeeds with: no readable verdict, naming the outcome found. Another stage's success, `unverified`, `Ready` — none is this stage's success.
7. The success outcome also carries a `reason`: no readable verdict — the verdict contradicts itself.
8. The success outcome's payload is missing, empty or the wrong shape — a `branch` with whitespace, a `pr` that is not a bare pull request URL, a `commit` that is not an object name: no readable verdict, naming the missing payload.
9. Otherwise the stage succeeded, with its payload.

The two failure directions are not equal in cost, and the rules above fail safe in the cheap one: a false stop costs the rest of one run, a false success opens a pull request off unverified work. [`chain/refresh-pr.sh`](../chain/refresh-pr.sh) reads `/gaffer:refresh-pr`'s verdict by these rules, and reports one it cannot read as a conflict it could not resolve.

## The findings line

`/gaffer:review-pr` and `/gaffer:review-followup` write **no verdict**. Each ends its report on a findings line instead, which is not a verdict: it has no `schema` and no `outcome`, says nothing about success, and nothing gates on it. The exception is `/gaffer:review-pr` run by `/gaffer:pre-review`, which writes no report and so no findings line: that stage's verdict carries its findings. A review run's success is the review it posted ([`unattended.md`](unattended.md) → *Checking the result*).

```json
{"findings": {"critical": 0, "major": 1, "minor": null, "mechanical": null, "fixed": 2, "left": 1}, "round": 2, "risk": "Medium", "humanReview": "Light"}
```

`findings` has the six fields of the verdict's `findings` above, and may carry two lists beside them. `items` is the findings the run raised, one object each — every candidate a specialist returned, whatever the verifier made of it, and a finding merged from several reports once — and `settled`, on `/gaffer:review-followup`'s line alone, the earlier findings the round evaluated, each `{"review": <id>, "n": <number>, "outcome": "fixed" | "no-change-needed" | "open"}`. Both are optional: a reader that does not know them behaves as without them. [`chain.md`](chain.md) → *What a finding entry holds* is the one place the fields of an entry are stated — `severity`, `kind` from its list of categories, `file`, `line`, `summary`, `verdict`, `outcome`, `reason` and `n` — and the records `pr-record.sh` makes derive the six counts from them. A run that lists its findings gives `items` even where it found none, as `[]`. `round` is `/gaffer:review-followup`'s alone: the command's number for the round, in which the first review is round 1 and the first follow-up round 2. `risk` (`Low`, `Medium` or `High`) and `humanReview` (`Optional`, `Light` or `Detailed`) are the review's risk tier and human-review level, as its tier line states them; a schema 2 record keeps them, and leaves out one written any other way. [`chain/pr-record.sh`](../chain/pr-record.sh) reads the line to record the run ([`chain.md`](chain.md) → *The record*), taking it from the report's final non-blank line, or the line above a closing code fence, with only an indent and wrapping `*`, `_` or backticks stripped; a count it cannot read is recorded as unknown.

## Changing the schema

- **Adding a field** needs no version bump. Document it in the table above; readers ignore it until they are taught it.
- **A change a version-1 reader would misread** — renaming or removing a field, changing an outcome word, changing what the payload means — is version 2. Bump the number here and in every reader first, because a reader stops loudly on a version it does not know; then change the writers. The readers are the plugin's own `chain/chain.sh` and `chain/refresh-pr.sh`, run from a checkout of its `main`, so every reader is taught the new version and that change lands before the one that changes the writers; the five command prompts are the writers.
