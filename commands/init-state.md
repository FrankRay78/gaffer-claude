---
description: Keep /gaffer:init's output out of git in a repository whose owners have not yet agreed to gaffer's files, then offer it to them in a pull request. Run with no argument to see where this clone is and what to do next. Keeps the output excluded on main so /gaffer:build and chain.sh start from a clean tree, adds it as the last commit of a finished feature branch, puts it back in its excluded state when the next feature starts, and retires that state once a pull request carrying it has merged. Use only when a person asks for one of these in their own words, or invokes /gaffer:init-state; never inside another gaffer command or a chain stage.
argument-hint: "[exclude | commit | park | pull | retire | status] — none: where this clone is, and what to do next"
---

# init-state

`/gaffer:init` writes gaffer's setup into a repository's working tree. Where the repository's owners have not yet agreed to carry it, init's *not yet* answer hands it to this command, which keeps it out of the way of the chain until a pull request carrying it merges. A clone that keeps the setup to itself for good runs Exclude once and nothing after. There are five steps, in lifecycle order, each offered at one point:

| Point | Step | What it does |
|---|---|---|
| Init's output is uncommitted on main | **Exclude** | Hides the setup from git in this clone only, and keeps a committed copy of it for later |
| A feature branch is finished and lacks the setup commit | **Commit** | Adds the setup as the branch's last commit, so its pull request offers it to the owners |
| Back on main, or about to start the next feature, while the setup has not merged | **Park** | Puts the setup back on main in its hidden form, for the next feature |
| A pull request carrying the setup has merged | **Retire** | Updates main and removes the hiding, now that the repository carries the setup itself |
| Any time main needs updating while the setup is hidden | **Pull** | Brings main up to date without losing or exposing the hidden setup |

Whatever the argument, first check that this clone is one the command can carry. Both stops below apply only while the setup has not merged, by the test under Retire, which reads `origin/main` as of the last fetch; a merged setup goes on to Status, which offers Retire for anything left to clean up. A setup exclude line is an owned line other than `/CLAUDE.local.md` and `/.claude/settings.local.json`, which a user may keep for their own reasons.

- **Init has not run**: no init output in `git status`, no setup exclude line, no snapshot and no setup commit. Say that and stop: run `/gaffer:init` on main and answer *not yet* to its first question, then `/gaffer:init-state` again.
- **Excluded by hand**: a setup exclude line is in place, init's output does not show in `git status`, and there is no snapshot and no setup commit. The setup is already excluded, by something other than this command, but has no committed form for it to carry, so say that and stop, naming the setup exclude lines in place. For this command to carry it, remove those lines from the exclude file, which shows the files they hid in `git status`, then run `/gaffer:init` on main, answer *not yet*, and run `/gaffer:init-state` again.

Otherwise go on.

Given a step's name, run **Status**, then check that step's own *Offer this when* condition, counting the request itself as the user's wish where the condition names one, as Pull's "the user wants main brought up to date" and Park's "about to start the next feature" do. Offer the step if its condition holds. If it does not, say which part fails and name the step Status found instead.

Given no argument, or asked anything else, such as "what state am I in?", run **Status** and answer in this order, briefly:

1. **What this command is for**, in one sentence: it carries `/gaffer:init`'s output in a repository that has not yet agreed to it, until a pull request carrying that output merges.
2. **Where the clone is now**, as Status found it, and the step that comes next. Offer to run that step, under the ground rules below. If nothing is due, say so.
3. **The steps**, as the table above, with how to run one directly: `/gaffer:init-state <step>`, for example `/gaffer:init-state park`, and `/gaffer:init-state status` for this report alone.

## Ground rules

- **Never inside a chain stage.** This command never runs inside `/gaffer:build`, `/gaffer:verify`, `/gaffer:raise-pr`, `/gaffer:pre-review`, any other gaffer command, or a `claude -p` stage that `chain.sh` starts. If it was started in one, stop at once and change nothing.
- **Nobody to ask, no change.** In any other session where no person can answer a question, such as a `claude -p` run, only Status may run, because it changes nothing. Any other step stops before its first change, and says that this command makes each change only after a person confirms it.
- **Ask before every change.** Before a step changes anything, show the exact commands it will run and the files each touches, then ask. Run them only after a yes. Reads need no confirmation: `git status`, `log`, `diff`, `show`, `ls-files`, `check-ignore`, `rev-parse`, `for-each-ref`, and `gh pr list`. `git fetch` updates the clone's refs, so it counts as a change and is asked for.
- **Never paste a name from command output into a command.** A branch name or path read from `gh`, `git log` or any other output can hold `$(...)` or backticks, which the shell expands before the command runs. Read such names into a variable in a `while IFS= read -r` loop and use only the quoted variable, as Retire step 8 does.
- **Stop on failure.** If a command fails, stop. Show what it printed, say what state it left the clone in, and run nothing after it.
- **Only what init wrote.** The steps never re-run `/gaffer:init` or its setup script. They only move what init wrote in this clone between the tracked files and the clone-local files that stand in for them.

## The setup and its two forms

| What init writes | Excluded form: this clone only | Committed form |
|---|---|---|
| A new `CONVENTIONS.md`, `REVIEW.md`, `CLAUDE.md` or `.claude/settings.json` | the file, with an exclude line for it | the file |
| `.claude/memory/MEMORY.md`, and the memory files written while the setup is excluded | the files, with `/.claude/memory/` excluded | the files |
| Headings appended to a tracked `CONVENTIONS.md` or `REVIEW.md` | kept in the file, hidden by `git update-index --skip-worktree` | the file with them |
| Imports appended to a tracked `CLAUDE.md` | the import lines in `CLAUDE.local.md`, which is excluded | the lines in `CLAUDE.md` |
| Entries added to a tracked `.claude/settings.json` | the entries in `.claude/settings.local.json`, which is excluded | the entries in `settings.json` |
| The `.claude/scratch/` line in `.gitignore` | `/.claude/scratch/` excluded; `.gitignore` as committed, or absent if init created it | the line in `.gitignore` |

These names are used throughout:

- **The exclude file**: `EXCLUDE=$(git rev-parse --git-path info/exclude)`. The command owns exactly these lines in it: `/CONVENTIONS.md`, `/REVIEW.md`, `/CLAUDE.md`, `/CLAUDE.local.md`, `/.claude/settings.json`, `/.claude/settings.local.json`, `/.claude/memory/` and `/.claude/scratch/`. It never touches any other line. Add a line only if it is missing:

  ```bash
  mkdir -p "$(dirname "$EXCLUDE")"; touch "$EXCLUDE"
  for line in <lines>; do
    grep -qxF "$line" "$EXCLUDE" || { [ -z "$(tail -c1 "$EXCLUDE")" ] || echo >> "$EXCLUDE"; printf '%s\n' "$line" >> "$EXCLUDE"; }
  done
  ```

  Claude Code replaces a `$` followed by a digit in a command file with a word of the arguments it was invoked with, so no command in this file uses shell or awk positional fields. Keep it that way when editing them.

- **The setup commit** has the subject `Add gaffer setup files`, exactly. It is found by that subject, never by the files it adds: a repository that already tracks `CONVENTIONS.md` has no commit adding it. A colleague who uses this command pushes commits with the same subject, so `S` is the newest one the user authored, looked for first in the snapshot below and the local branches, and only then, as in a fresh clone, in the remote-tracking refs:

  ```bash
  me="<$(git config user.email)>"
  S=$(git log --glob='refs/gaffer/*' --branches -F --author="$me" --format='%H %s' | grep -m1 -E '^[0-9a-f]+ Add gaffer setup files$' | cut -d' ' -f1)
  [ -n "$S" ] || S=$(git log --remotes=origin -F --author="$me" --format='%H %s' | grep -m1 -E '^[0-9a-f]+ Add gaffer setup files$' | cut -d' ' -f1)
  git branch -a --contains "$S"; git for-each-ref --contains "$S" refs/gaffer/
  ```

  Name the refs `S` was found on. Before any step uses `S`, check that it holds only init's output. Both commands print nothing when it does; if either prints anything, show it and stop:

  ```bash
  git diff --name-only "$S^" "$S" | grep -vxE 'CONVENTIONS\.md|REVIEW\.md|CLAUDE\.md|\.gitignore|\.claude/settings\.json|\.claude/memory/[^/]+\.md'
  git diff "$S^" "$S" -- CLAUDE.md | sed -n '/^+++ /d; s/^+//p' | grep -vxE '|@CONVENTIONS\.md|@\.claude/memory/MEMORY\.md'
  ```

  Always diff a setup commit against its own parent, `"$S^" "$S"`, and never against main: a diff against main also picks up the feature's own files.
- **The snapshot**: `refs/gaffer/setup`, a local ref that Exclude writes. It holds a setup commit built from init's output on main, so Commit has init's edits to the tracked files in their committed form before any branch carries them. It is never pushed, and Retire deletes it.
- **The settings program**: jq definitions that the settings commands below start with. `fresh` gives the entries that `$new` has and `$old` lacks, which are the ones init added. `plus` adds such entries to a settings object. `minus` drops from one the entries that another already has with the same value.

  ```bash
  DEFS='
  def prune: reduce ("extraKnownMarketplaces", "enabledPlugins") as $k (.; if .[$k] == {} then del(.[$k]) else . end)
    | if .permissions.ask == [] then del(.permissions.ask) else . end | if .permissions == {} then del(.permissions) else . end;
  def fresh($old; $new): ({} | .extraKnownMarketplaces = (($new.extraKnownMarketplaces // {}) | with_entries(select(.key as $k | ($old.extraKnownMarketplaces // {}) | has($k) | not))))
    | .enabledPlugins = (($new.enabledPlugins // {}) | with_entries(select(.key as $k | ($old.enabledPlugins // {}) | has($k) | not)))
    | .permissions.ask = (($new.permissions.ask // []) - ($old.permissions.ask // [])) | prune;
  def plus($a): . * ($a | del(.permissions)) | if $a.permissions.ask then (.permissions.ask // []) as $h | .permissions.ask = $h + ($a.permissions.ask - $h) else . end;
  def minus($t): reduce ("extraKnownMarketplaces", "enabledPlugins") as $k (.; if .[$k] then .[$k] |= with_entries(select(.key as $x | ($t[$k] // {})[$x] != .value)) else . end)
    | if .permissions.ask then .permissions.ask -= ($t.permissions.ask // []) else . end | prune;
  '
  ```

## Exclude

Offer this when the current branch is main, init's output shows in `git status`, and no setup exclude line (see the check before Status) is in place yet. A user's own `/CLAUDE.local.md` or `/.claude/settings.local.json` line does not count, and step 3 keeps it. A clone already excluded some other way has no record of its setup in committed form, so the check before Status stops it.

1. **Check that every change is init's.** First, the index must be empty: if `git diff --cached --quiet` fails, name the staged paths (`git diff --cached --name-only`), say to unstage them with `git restore --staged -- <paths>`, and change nothing. Then list the changes with `git status --porcelain --untracked-files=all`. Each entry must be one of the following, or the step changes nothing: name the entry, show it (`git diff HEAD -- <path>`, or its content if it is untracked), and say to commit or discard it first.
   - An untracked `CONVENTIONS.md`, `REVIEW.md` or `.claude/memory/MEMORY.md`, or an untracked `.gitignore` whose only line is `.claude/scratch/`.
   - An untracked `CLAUDE.md` whose every line is blank, `@CONVENTIONS.md` or `@.claude/memory/MEMORY.md`, so `grep -vxE '|@CONVENTIONS\.md|@\.claude/memory/MEMORY\.md' CLAUDE.md` prints nothing.
   - An untracked `.claude/settings.json` that holds only the kinds of entry init writes, so this prints `true`:

     ```bash
     jq -n --argjson new "$(cat .claude/settings.json)" "$DEFS"'fresh({}; $new) == $new'
     ```

     Show its content all the same, since a personal plugin in `enabledPlugins` passes this check, and ask whether all of it belongs in the repository.

   Init adds to an untracked `CLAUDE.md` or `settings.json` that already exists, so either can hold the user's own content, which Commit would publish. If one fails its check, show it and say to move the personal content to `CLAUDE.local.md` or `.claude/settings.local.json` first.
   - A tracked `CONVENTIONS.md` or `REVIEW.md` whose committed text is unchanged at its start, so init has only appended to it.
   - A tracked `CLAUDE.md` or `.gitignore` that init has only appended to, where what it appended is only blank lines and its own lines. The check prints nothing when that holds. The `$(...)` drops trailing newlines, so the newline init may add after the last committed line does not count:

     ```bash
     for f in CLAUDE.md .gitignore; do
       [ -n "$(git diff --name-only HEAD -- "$f")" ] || continue
       case "$f" in CLAUDE.md) ok='|@CONVENTIONS\.md|@\.claude/memory/MEMORY\.md' ;; *) ok='|\.claude/scratch/' ;; esac
       old=$(git show "HEAD:$f"); new=$(cat "$f")
       case "$new" in "$old"*) printf '%s\n' "${new#"$old"}" | grep -vxE "$ok" ;; *) echo "not an append: $f" ;; esac
     done
     ```

   - A tracked `.claude/settings.json` that differs from the committed one only by init's entries. This prints `true` when that holds:

     ```bash
     old=$(git show HEAD:.claude/settings.json); new=$(cat .claude/settings.json)
     jq -n --argjson old "$old" --argjson new "$new" "$DEFS"'($old | plus(fresh($old; $new))) == $new'
     ```

2. **Snapshot it.** Build the setup commit from init's output on main, using a separate index so that main, its index and the working tree are left alone. `<paths>` are the entries from step 1:

   ```bash
   tmp=$(mktemp -d)
   GIT_INDEX_FILE="$tmp/index" git read-tree HEAD
   GIT_INDEX_FILE="$tmp/index" git add -f -- <paths>
   git update-ref refs/gaffer/setup "$(git commit-tree "$(GIT_INDEX_FILE="$tmp/index" git write-tree)" -p HEAD -m 'Add gaffer setup files')"
   rm -r -- "$tmp"
   ```

3. **Move it to its excluded form**:
   - For each untracked file, add its exclude line: `/.claude/memory/` for the memory index, and `/<path>` for the others. If init created `.gitignore`, delete it; the snapshot keeps it. Add `/.claude/scratch/` in every case.
   - For a tracked `CLAUDE.md`, append to `CLAUDE.local.md` each import line from step 1 that it does not already have, then run `git restore -- CLAUDE.md`. Add `/CLAUDE.local.md` unless `git check-ignore -q CLAUDE.local.md` says it is already ignored.
   - For a tracked `.claude/settings.json`, write init's entries into `.claude/settings.local.json`, then restore the committed file. `old` and `new` are set as in step 1:

     ```bash
     loc=$(cat .claude/settings.local.json 2>/dev/null || echo '{}')
     jq -n --argjson old "$old" --argjson new "$new" --argjson loc "$loc" "$DEFS"'$loc | plus(fresh($old; $new))' > .claude/settings.local.json.tmp \
       && mv .claude/settings.local.json.tmp .claude/settings.local.json && git restore -- .claude/settings.json
     ```

     Add `/.claude/settings.local.json` unless that file is already ignored.
   - For a tracked `.gitignore`, run `git restore -- .gitignore`.
   - For a tracked `CONVENTIONS.md` or `REVIEW.md`, run `git update-index --skip-worktree -- <path>`.
4. **Check**: `git status --porcelain` prints nothing, and every file init wrote, other than a `.gitignore` it created, is still in the working tree. Say that `/gaffer:build` and `chain.sh` can now start.
5. **Say what comes next**: when a feature branch is finished, run `/gaffer:init-state commit` on it before raising its pull request. A clone that keeps the setup to itself for good has nothing more to run; re-running `/gaffer:init` on a clean main adds any new headings without showing them to git.

## Commit

Offer this on a finished feature branch that is not main, whose working tree is clean apart from the excluded files, while `S` exists and has not merged (see Retire), and `git log --format=%s main..HEAD` has no setup commit. A branch that already carries one needs nothing; offer only the push in step 4.

1. **Stage each path the setup commit touched.** List them with `git diff --name-only "$S^" "$S"`. For each one, `git ls-files --error-unmatch -- <path>` tells whether this branch tracks it:
   - If it is a tracked `CONVENTIONS.md` or `REVIEW.md` marked skip-worktree (`git ls-files -v -- <path>` starts with `S`), run `git update-index --no-skip-worktree -- <path>` and then `git add -- <path>`.
   - If it is any other path that this branch tracks, apply the setup's change to it: `git diff "$S^" "$S" -- <path> | git apply --index --3way`. This is how the imports reach a tracked `CLAUDE.md`, the entries a tracked `settings.json`, and the scratch line a tracked `.gitignore`.
   - If it is untracked and in the working tree, `git add -f -- <path>`. That stages the file as it is now, including any edit made since the snapshot. Run Exclude step 1's content check again on an untracked `CLAUDE.md` or `.claude/settings.json`, since an edit since then may be personal.
   - If it is `.claude/memory/MEMORY.md`, also stage the memory files its pointer lines link to. While the setup was excluded, `/gaffer:capture-learnings` may have written memory files and added pointers to them. List every untracked file under the memory folder with `git ls-files --others -- .claude/memory/`, show the list, and `git add -f -- .claude/memory/` after a yes. If the user wants a memory file kept out, its pointer line must come out of `MEMORY.md` too.
   - If it is untracked and missing, which is `.gitignore` where init created it, `git checkout "$S" -- <path>`.

   The clone-local files, `CLAUDE.local.md` and `.claude/settings.local.json`, are never staged. If any of these commands fails, unstage everything with `git reset -q`, restore each path `git apply` changed with `git restore -- <path>`, delete a `.gitignore` taken from `S`, set skip-worktree again on any file it was cleared from without restoring that file, since its working copy holds the headings, then stop and show the failure.
2. **Commit.** First check that every file the staged `MEMORY.md` links to is staged too. This prints nothing when that holds; if it prints anything, stop as step 1 does on a failure:

   ```bash
   git show :.claude/memory/MEMORY.md 2>/dev/null | grep -oE '\]\([^)#]+' | cut -c3- | grep -v '://' | while IFS= read -r l; do
     git cat-file -e ":.claude/memory/$l" 2>/dev/null || echo "missing: $l"
   done
   ```

   Then `git commit -m 'Add gaffer setup files'`. Show `git show --stat HEAD`: it lists only the setup's paths and the memory files, and `git status --porcelain` prints nothing.
3. **Remind the user** to mention the setup in the pull request body. Suggest a line: "The last commit adds gaffer's setup, which `/gaffer:init` wrote from this repository's own files: `CONVENTIONS.md` and `REVIEW.md`, the imports in `CLAUDE.md`, the settings entries and the scratch line in `.gitignore`." Where the setup commit adds an `extraKnownMarketplaces` entry (`git diff "$S^" "$S" -- .claude/settings.json`), name in that line each plugin it enables and the marketplace's source, with its `ref` or as unpinned: those entries offer that source's code to everyone who clones the repository, and the owners should see that before they merge.
4. **Offer the push.** If the branch has an upstream (`git rev-parse --abbrev-ref @{u}`), for example because `chain.sh` already pushed it, offer `git push` and push only after a yes. Otherwise leave the push to `/gaffer:raise-pr`.
5. **Say what comes next**: back on main, or before starting the next feature, run `/gaffer:init-state park`.

On this branch, `CLAUDE.local.md` and `settings.local.json` now repeat what the tracked files carry. That does no harm, and it is what lets Park find them still in place back on main.

## Park

Offer this when the current branch is main, or the user is about to start the next feature, while `S` exists and has not merged (see Retire), and any file the setup commit added is missing or any part of its excluded form is not in place.

1. **Go to main.** If the current branch is not main, `git checkout main`. The working tree must be clean first. This deletes the files the branch tracked and main does not, and step 2 brings them back.
2. **Restore the files the setup commit added**, without staging them. Restore only the missing ones, and leave out `.gitignore`, whose line lives in the exclude file:

   ```bash
   git diff --name-only --diff-filter=A "$S^" "$S"
   git restore --source="$S" --worktree -- <each of them that is missing, except .gitignore>
   ```

   A file that is present but differs from `S`'s copy is left as it is. Name it, show the difference with `git show "$S:<path>" | diff -u - <path>`, and ask whether to keep it or take `S`'s copy.
3. **Restore the headings in a tracked `CONVENTIONS.md` or `REVIEW.md`** that the setup commit changed, then hide them again:

   ```bash
   git diff "$S^" "$S" -- <path> | git apply && git update-index --skip-worktree -- <path>
   ```

   Skip a file that already holds those headings and is already marked skip-worktree.
4. **Rebuild the clone-local parts if they are gone**, as they are after a cleanup or in a fresh clone:
   - Add the exclude line for each file the setup commit added, except `.gitignore` (`/.claude/memory/` for any file under the memory folder), and `/.claude/scratch/`.
   - Where the setup commit changed a tracked `CLAUDE.md`, append each import line it added to `CLAUDE.local.md` if that file lacks it, and exclude the file. The lines are `git diff "$S^" "$S" -- CLAUDE.md | sed -n 's/^+\(@.*\)$/\1/p'`.
   - Where it changed a tracked `.claude/settings.json`, merge its entries into `.claude/settings.local.json` and exclude that file, using the command from Exclude with `old=$(git show "$S^:.claude/settings.json")` and `new=$(git show "$S:.claude/settings.json")`, and without the `git restore`.
5. **Check**: `git status --porcelain` prints nothing, and the setup's files are in the working tree for the next `/gaffer:build` or `chain.sh` run to read.
6. **Say what comes next**: when the next feature branch is finished, run `/gaffer:init-state commit` on it; once a pull request carrying the setup has merged, run `/gaffer:init-state retire`.

## Pull

Offer this when the user wants main brought up to date while the setup is excluded, and before Retire. `git pull` and `git checkout` overwrite an ignored file without asking, and they refuse to pull over a file marked skip-worktree that upstream changed.

1. **Fetch**: `git fetch origin`.
2. **Warn before anything would be overwritten.** For each excluded file that `origin/main` tracks, `git pull` will replace it with `origin/main`'s copy. If the file differs from `S`'s copy, the user has edited it since the setup commit, and those edits would be lost. This lists each such file:

   ```bash
   git ls-tree -r --name-only origin/main | while read -r p; do
     git ls-files --error-unmatch -- "$p" >/dev/null 2>&1 || [ ! -e "$p" ] || git show "$S:$p" 2>/dev/null | cmp -s - "$p" || echo "$p"
   done
   ```

   For each one, show the difference (`git show "$S:<path>" | diff -u - <path>`, or say that `S` lacks the file) and say that the pull will overwrite it. Pull only after the user agrees.
3. **Clear the way for a skip-worktree file that upstream changed** (`git diff --quiet HEAD origin/main -- <path>` fails). Run `git update-index --no-skip-worktree -- <path>` and `git stash push -- <path>`, pull, then `git stash pop`. If the pop conflicts, stop and show the conflict. Otherwise mark the file skip-worktree again.
4. **Pull**: `git merge --ff-only origin/main`. Then `git status --porcelain` prints nothing.
5. **Say what comes next**: the clone is where it was before the pull; name the step Status now finds, if any.

## Retire

Offer this when the setup has merged. With `S`, it has merged when `git merge-base --is-ancestor "$S" origin/main` succeeds, or the setup commit added at least one file and every file it added is tracked on `origin/main` (`git ls-tree -r --name-only origin/main`). After a squash merge, only the second test holds. Where the setup commit added no file, only the first test can show the merge, so after a squash merge ask the user whether the pull request merged. Without `S`, as after a squash merge whose branch is gone or in a fresh clone, it has merged when `origin/main`'s `CLAUDE.md` imports the memory index. Init writes that import whether or not it writes a `CONVENTIONS.md`, and a repository has no other reason to carry it; this matches it as init's setup script does:

```bash
git show origin/main:CLAUDE.md 2>/dev/null | grep -qE '^@(\./)?\.claude/memory/MEMORY\.md[[:space:]]*$'
```

Ask the user to confirm that the pull request merged.

1. **Fetch and warn**, as Pull steps 1 and 2 do, and get the user's agreement to the pull. Without `S`, Pull step 2 has no copy to compare against: name every excluded file that `origin/main` tracks, show its difference from that copy (`git show "origin/main:<path>" | diff -u - <path>`), and say the pull will replace it. If the user declines, stop here: the fetch is the only change made so far.
2. **Clear the skip-worktree flags.** For each tracked `CONVENTIONS.md` or `REVIEW.md` marked skip-worktree, run `git update-index --no-skip-worktree -- <path>`, then:
   - **With `S`**, take the setup's headings back out with `git diff "$S^" "$S" -- <path> | git apply -R`. If `git diff --quiet -- <path>` then succeeds, the file held nothing else: the merge carries those headings, so nothing is lost. If it fails, or the reverse apply fails, the file holds edits of the user's: put the headings back with `git diff "$S^" "$S" -- <path> | git apply` if they came out, show the remaining edits, and say they will be kept.
   - **Without `S`**, the setup's headings cannot be told apart from the user's edits. Show `git diff -- <path>`, say that the merge carries the setup's headings, and ask whether anything else in it should be kept. If nothing should, run `git restore -- <path>`; otherwise the edits are kept.

   A file whose edits are kept is now a modified tracked file, which the pull refuses to merge over, so carry it through the pull: `git stash push -- <path>` before it and `git stash pop` after, stopping to show any conflict.
3. **Pull**: `git merge --ff-only origin/main`, with any stash from step 2 pushed before it and popped after.
4. **Remove the exclusions the merge has made redundant.** An owned line is redundant once main tracks its path, or once a `.gitignore` ignores it, as it does `/.claude/scratch/`. The lines for `CLAUDE.local.md` and `settings.local.json` are left to step 5. This sorts the owned lines:

   ```bash
   grep -xE '/(CONVENTIONS\.md|REVIEW\.md|CLAUDE\.md|\.claude/settings\.json|\.claude/memory/|\.claude/scratch/)' "$EXCLUDE" | while read -r l; do
     p=${l#/}; case "$p" in */) q=${p}probe ;; *) q=$p ;; esac
     if [ -n "$(git ls-files -- "$p")" ] || git check-ignore -v --no-index "$q" | grep -qE '^\.gitignore:[0-9]+:[^!]'; then echo "redundant: $l"; else echo "keep: $l"; fi
   done
   grep -vxF -e '<redundant line>' -e '<redundant line>' "$EXCLUDE" > "$EXCLUDE.tmp"; mv "$EXCLUDE.tmp" "$EXCLUDE"
   ```

   Name each line that is kept, and say why.

   Removing `/.claude/memory/` means a memory file written since the setup commit shows in `git status` again, ready to be committed.
5. **Remove the local duplicates.** Delete each line of `CLAUDE.local.md` that is an import `CLAUDE.md` now has. Remove from `.claude/settings.local.json`, where it exists, each entry that `settings.json` now has with the same value:

   ```bash
   [ ! -f .claude/settings.local.json ] || { jq -n --argjson loc "$(cat .claude/settings.local.json)" --argjson t "$(cat .claude/settings.json)" "$DEFS"'$loc | minus($t)' > .claude/settings.local.json.tmp \
     && mv .claude/settings.local.json.tmp .claude/settings.local.json; }
   ```

   Delete a file that is left empty, or holds only blank lines or `{}`, together with its exclude line. A file the user still has content in keeps its exclude line.
6. **Delete the snapshot**: `git update-ref -d refs/gaffer/setup`.
7. **Check**: `git ls-files -v | grep '^S '` prints nothing, no owned line remains for a path main tracks, and `git status --porcelain` lists nothing but untracked files under `.claude/memory/`, which step 4 means to show, and any `CONVENTIONS.md` or `REVIEW.md` whose edits step 2 kept. Name each of those and say it is expected.
8. **Name the user's open branches that still carry a setup commit.** Only the user's own pull requests from this repository are checked: another author's branch is theirs to fix, and a fork's branch name is chosen by a stranger. This lists each branch with the setup commit `C` it carries, and writes the list to a file so that no branch name is ever pasted into a command. If `gh` is unavailable, feed the loop `git for-each-ref --format='%(refname:short)' refs/heads/` instead, skip main, and say that it was:

   ```bash
   L=$(git rev-parse --git-path gaffer-setup-branches); : > "$L"
   gh pr list --state open --author @me --json headRefName,isCrossRepository --jq '.[] | select(.isCrossRepository | not) | .headRefName' |
   while IFS= read -r b; do
     git check-ref-format --branch "$b" >/dev/null 2>&1 || { echo "skipped, not a valid branch name: $b"; continue; }
     if git rev-parse -q --verify "refs/heads/$b" >/dev/null; then r="refs/heads/$b"
     elif git rev-parse -q --verify "refs/remotes/origin/$b" >/dev/null; then r="refs/remotes/origin/$b"
     else echo "skipped, neither local nor on origin: $b"; continue; fi
     C=$(git log --format='%H %s' "origin/main..$r" | grep -m1 -E '^[0-9a-f]+ Add gaffer setup files$' | cut -d' ' -f1)
     [ -z "$C" ] || printf '%s %s\n' "$C" "$b" >> "$L"
   done
   cat -n "$L"
   ```

   Name each listed branch and each skipped one, and offer to drop the setup commit from a listed branch. `<n>` is the branch's line number in the list, the only thing written into the command. A branch that exists only as `origin/<b>` is first created locally, since a rebase of `origin/<b>` would rewrite no branch:

   ```bash
   line=$(sed -n '<n>p' "$L"); C=${line%% *}; b=${line#* }
   git rev-parse -q --verify "refs/heads/$b" >/dev/null || git branch "$b" "origin/$b"
   git rebase --onto "$C^" "$C" "$b" && git checkout main
   ```

   That rewrites the branch, so pushing it takes `git push --force-with-lease origin "$b"`, with `b` read from the list the same way. Offer that separately. Without the drop, the branch's pull request still shows the setup files. Delete the list file when done.
9. **Say what comes next**: nothing. The repository carries the setup itself now, and this command has nothing more to do in this clone.

## Status

Status is read only. Run it when asked what state the clone is in, and before offering any step. It reads the remote-tracking refs as of the last fetch: give that time (the date of `$(git rev-parse --git-path FETCH_HEAD)`) and offer a fetch when the answer depends on it.

Gather these:

- the current branch, and `git status --porcelain --untracked-files=all`
- the owned lines in the exclude file
- the skip-worktree files: `git ls-files -v | sed -n 's/^S //p'`
- `S`, the refs it was found on, and whether it passes the check under *The setup commit*
- whether the setup has merged, by the test under Retire
- which of the setup's files are in the working tree

Then name the first point that matches, and the step it offers:

1. Init's output is uncommitted on main: **Exclude**.
2. The setup has merged, and owned exclude lines for tracked paths, skip-worktree flags, local duplicates or the snapshot remain: **Retire**.
3. The current branch is main, `S` has not merged, and its files or its excluded form are incomplete: **Park**.
4. The current branch is a feature branch without a setup commit, while `S` exists and has not merged: **Commit**, once the feature is finished.
5. The current branch carries a setup commit that its upstream lacks (`git log --format=%s @{u}..HEAD` lists it), while `S` has not merged: offer the push from Commit step 4.
6. Otherwise, report that everything is consistent, name the point the clone is at, and change nothing.

Name anything that fits none of these, such as a setup file that shows in `git status` on a feature branch, and offer no step for it.
