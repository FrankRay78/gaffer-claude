---
description: Review the current branch diff against its base (main, unless an argument or the branch's git config names another) for AI-generated code slop — unnecessary or stylistically inconsistent code that compiles and passes lint but degrades the codebase.
argument-hint: "[base]"
reference: https://www.josecasanova.com/prompts/ai-code-slop-reviewer
---

## The base

```text
$ARGUMENTS
```

Optionally the branch to review against. Where it is empty, the base is the branch `git config --get "branch.<branch>.gafferBase"` names, `<branch>` being the checked-out branch, or `main` where that prints nothing (exit 1).

- **The base is `main`:** review the diff against `main`, the local branch, unfetched.
- **The base came from the branch's config, and the branch still holds the commit it was built on** — the one `git config --get "branch.<branch>.gafferBaseCommit"` prints, where `git merge-base --is-ancestor <commit> HEAD` exits 0 and `git rev-list --merges <commit>..HEAD` prints nothing: review `git diff <commit>...HEAD`, fetching nothing.
- **Any other branch:** fetch origin's copy with `git fetch origin "+refs/heads/<base>:refs/remotes/origin/<base>"` and review `git diff origin/<base>...HEAD`.

Where the base cannot be had, review nothing, never fall back to `main`, and output one line only: `base branch <base> not found on origin` where the fetch couldn't find the remote ref, and otherwise a line quoting git's error.

## The task

You will be reviewing a code diff against the branch's base to identify and remove "AI code slop" - unnecessary or stylistically inconsistent code that was likely added by AI code generation tools. Your goal is to produce a cleaned version of the diff with all such slop removed or corrected.

## Repository conventions

The comment rule this review holds comments to lives in two files, read section by section: the plugin's defaults in `${CLAUDE_PLUGIN_ROOT}/defaults/CONVENTIONS.md`, and the repository's own `CONVENTIONS.md` at the root of the repository this command runs in, written as additions to the defaults. Read the default section first, then the repository's, which wins where they conflict and stands alone where its first line is `Replaces the default.`. The heading this command reads:

| Heading | Supplies |
|---|---|
| `Code quality` | the comment rule criterion 1 judges every added or changed comment against |

Where neither file states a comment rule, criterion 1 runs on its generic text alone.

## Review

"AI code slop" refers to code patterns that are characteristic of AI-generated code but inconsistent with human coding practices or the existing codebase style. Specifically, you should identify and remove or correct:

1. **Excessive or unnatural comments**: Comments that over-explain obvious code, are overly verbose, or break the comment rule (`CONVENTIONS.md` → *Code quality*). Judge each comment the diff adds or changes against that rule, not against the file: a comment that breaks it is slop even where the rest of the file — including comments this same branch wrote — shares its style. Correct or trim it as the rule says, or remove it where a competent reader would not miss it. Never trim one into a comment that is wrong or missing what a reader needs. Where what you cut argues a decision, note the reasoning beside the cleaned diff, so it can go in the commit message or a change-intent record. Leave comments the diff does not touch alone. Commented-out code counts too: delete it, git remembers.

2. **Unnecessary defensive programming**: Extra try/catch blocks, null checks, or validation that is abnormal for that area of the codebase, especially in code paths where inputs are already trusted or validated upstream.

3. **Type system workarounds**: Casts to `any` or other type assertions used to bypass type-checking issues rather than properly fixing the types.

4. **Stylistic inconsistencies**: Any code patterns, naming conventions, formatting choices, or structural approaches that differ from the established patterns in the file or codebase. Comments are judged by criterion 1, never by matching the file.

5. **Over-engineering**: Unnecessarily complex solutions where simpler code would suffice and match the codebase style.

To complete this task:

First, use a scratchpad to analyze the diff:

- Review each changed section in the diff
- Compare additions against the context of existing code
- Identify specific instances of AI slop with line references
- Note the patterns that appear to be AI-generated versus human-written

Then, provide the cleaned diff with all AI slop removed or corrected. The cleaned diff should:

- Maintain all legitimate functional changes
- Remove or correct only the slop elements identified above
- Preserve the diff format (showing what was added/removed)
- Keep code that is functionally necessary and stylistically consistent

Your final output should be the complete cleaned diff. Present this inside <cleaned_diff> tags. If no slop was found, return the original diff unchanged and note that no changes were needed.
