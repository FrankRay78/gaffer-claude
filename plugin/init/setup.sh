#!/usr/bin/env bash
#
# setup.sh — the mechanical part of /gaffer:init, and of /gaffer:build carrying what init wrote.
#
# `files` wires a repository for the plugin, in the checkout as it stands: the files every command
# assumes. The judgement part of init (reading the repository and filling CONVENTIONS.md and
# REVIEW.md) is the command's; `files` does only what a person would otherwise type from
# gaffer's docs/getting-started.md, so it can be tested without a model.
#
#   bash setup.sh check [<repo>]                 can init run here? Changes nothing.
#   bash setup.sh files [--install-plugins] [<repo>]
#                                                ensure the settings entries, the git-ignore line,
#                                                the memory index and the CLAUDE.md imports.
#   bash setup.sh carry [<repo>]                 may /gaffer:build commit everything uncommitted
#                                                here onto the issue's branch? Changes nothing.
#
# <repo> defaults to the current directory and must be the root of a git work tree. Nothing here
# stages, commits, pushes, switches branch or reaches a host. `check` and `files` run on any branch,
# clean or not, with or without a remote.
#
# --install-plugins also writes the entries that offer the plugins to everyone who clones the
# repository: the gaffer marketplace, gaffer and pr-review-toolkit. Without it they are not written,
# since a shared settings file that enables a plugin offers its code to every clone. The marketplace
# is written as this machine added it, from Claude Code's record of its marketplaces, so a mirror
# or a pinned ref carries through and no owner is assumed.
#
# What `files` writes is meant to be committed, so only a .gitignore rule counts as ignoring
# scratch, since a commit carries it to every clone.
#
# `carry` allows an uncommitted path only where it is a setup file (CONVENTIONS.md, REVIEW.md,
# CLAUDE.md or the file it links to, .gitignore, .claude/settings.json, anything under
# .claude/memory/), it is not unmerged, and origin/main, as last fetched, has not changed it since
# this checkout branched from it.
#
# OUTPUT. One line per item, `<status>: <item>`, for the command's report. `check` prints `ready`,
# or `not ready: <reason>` when jq is missing or, from an installed copy, when the install record
# is missing or unreadable or does not name this copy. `files` prints `added:` for something it
# puts in place and `present:` for something already there, and `skipped:` for the CONVENTIONS.md
# import when there is no CONVENTIONS.md, for the plugin entries without --install-plugins, and
# for the gaffer marketplace and plugin entries when this script runs from a local checkout (see
# LOCAL_CHECKOUT) and the settings enable no gaffer@ plugin; where they do, the plugin is
# `present:`, and the marketplace is too where the settings name it. An added marketplace names its
# source and the ref it is pinned to, or says it is unpinned. `missing: <plugin> (...)` names a
# plugin the commands need that is not installed for this repository on this machine, with the
# command that installs it.
# `ignored: <path>` names any file it manages that the repository git-ignores, since a commit will
# not carry it.
# `carry` prints `clean`; or one `carry: <path>` per uncommitted file, then `subject: <subject>` for
# the commit that holds them, then any `ignored:` setup file; or, refusing, only the paths in the
# way: `other: <path> (<why>)` and `upstream: <path> (<why>)`.
#
# IDEMPOTENT. Anything already present is left exactly as it is, including a setting the
# repository has deliberately turned off: a second run of `files` changes no byte. A file is only
# rewritten when something in it is missing; .claude/settings.json is then re-serialised by jq, so
# its entries are kept but its indentation may change.
#
# EXIT. 0 on success (including `ready`); 1 on `not ready`, an unreadable settings file, `files`
# from an installed copy the install record does not name, --install-plugins with no readable
# record of the gaffer marketplace, or a `carry` refused or unable to read git, with nothing
# changed by the step that failed; 2 on bad usage.
#
# Needs git, and jq for `check` and `files`. Run with `bash`; nothing relies on an executable bit.

set -uo pipefail

# The marketplace this copy of the plugin was installed from, as Claude Code records the install,
# so a distribution published under another marketplace name wires itself and not this one. Its
# source is where this machine added it from. Set by find_marketplace and read_marketplace, which
# need jq, and never from a local checkout.
MARKETPLACE=''
MARKETPLACE_SOURCE='null'
GAFFER_PLUGIN=''
PLUGINS=('pr-review-toolkit@claude-plugins-official')
ASK_RULE='Bash(chmod:*)'
SCRATCH='.claude/scratch/'
MEMORY_INDEX='.claude/memory/MEMORY.md'
MEMORY_HEADER='<!-- Memory index: one line per entry, `- [Title](file.md) — one-line hook`. -->'
SETTINGS='.claude/settings.json'
IMPORTS='CLAUDE.md'

# LOCAL_CHECKOUT — the plugin root when this script runs from a checkout passed as --plugin-dir,
# and empty when it runs from a copy Claude Code installed, which lives under the config
# directory's plugins/. A checkout may differ from the marketplace's gaffer, such as a clone with
# its own tracker skill, so the entries that enable the marketplace's gaffer are not written for
# it: a session opened without the --plugin-dir would load the marketplace copy instead.
plugin_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || { echo "error: cannot find the plugin root" >&2; exit 1; }
installed_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins"
[ ! -d "$installed_dir" ] || installed_dir=$(cd "$installed_dir" && pwd -P)
case "$plugin_root/" in
  "$installed_dir"/*) LOCAL_CHECKOUT='' ;;
  *)                  LOCAL_CHECKOUT=$plugin_root ;;
esac

usage() { echo "usage: bash setup.sh check [<repo>] | files [--install-plugins] [<repo>] | carry [<repo>]" >&2; exit 2; }
fail() { echo "error: $*" >&2; exit 1; }

[ $# -ge 1 ] || usage
MODE=$1; shift
INSTALL_PLUGINS=0
REPO=''
for arg in "$@"; do
  case "$arg" in
    --install-plugins) [ "$MODE" = files ] || usage; INSTALL_PLUGINS=1 ;;
    -*)           usage ;;
    *)            [ -z "$REPO" ] || usage; REPO=$arg ;;
  esac
done
REPO=${REPO:-.}
cd "$REPO" 2>/dev/null || fail "no such directory: $REPO"
top=$(git rev-parse --show-toplevel 2>/dev/null) || fail "not a git repository: $REPO"
[ "$(cd "$top" && pwd -P)" = "$(pwd -P)" ] || fail "not the root of the work tree: $REPO (the root is $top)"

# ---------------------------------------------------------------------------------------------
# check
# ---------------------------------------------------------------------------------------------
not_ready() { echo "not ready: $*"; exit 1; }

# The install record is tested here, not only in `files`, since init writes CONVENTIONS.md and
# REVIEW.md between the two.
do_check() {
  command -v jq >/dev/null || not_ready "jq is not on the path"
  [ -n "$LOCAL_CHECKOUT" ] || find_marketplace || not_ready "$REFUSAL"
  echo "ready"
}

# ---------------------------------------------------------------------------------------------
# files
# ---------------------------------------------------------------------------------------------

# find_marketplace — MARKETPLACE, from the gaffer@<marketplace> install record whose installPath is
# this copy; fails with the reason in REFUSAL.
find_marketplace() {
  local record="$installed_dir/installed_plugins.json" installs name path
  installs=$(jq -r '.plugins | to_entries[] | select(.key | startswith("gaffer@"))
    | (.key | ltrimstr("gaffer@")) as $m | .value[] | "\($m)\t\(.installPath)"' "$record" 2>/dev/null) \
    || { REFUSAL="cannot read the marketplace name: cannot read the install record $record"; return 1; }
  while IFS=$'\t' read -r name path; do
    # Compared as physical paths, since either may reach the copy through a symlink.
    [ -n "$path" ] && [ "$(cd "$path" 2>/dev/null && pwd -P)" = "$plugin_root" ] || continue
    MARKETPLACE=$name
    break
  done <<<"$installs"
  [[ $MARKETPLACE =~ ^[A-Za-z0-9._-]+$ ]] \
    || { REFUSAL="cannot read the marketplace name: $record records no gaffer install at $plugin_root; if gaffer was just updated, restart the session"; return 1; }
}

# read_marketplace — MARKETPLACE (by find_marketplace), GAFFER_PLUGIN and, where the gaffer entries
# will be written, MARKETPLACE_SOURCE: the marketplace's entry as Claude Code recorded it when this
# machine added it, ref included.
read_marketplace() {
  local known="$installed_dir/known_marketplaces.json"
  find_marketplace || fail "$REFUSAL (the settings were not changed)"
  GAFFER_PLUGIN="gaffer@$MARKETPLACE"
  if [ "$INSTALL_PLUGINS" = 1 ]; then
    MARKETPLACE_SOURCE=$(jq -ec --arg m "$MARKETPLACE" '.[$m].source | select(type == "object" and (.source | type) == "string") | {source: .}' "$known" 2>/dev/null) \
      || fail "cannot read where marketplace $MARKETPLACE was added from, in $known (the settings were not changed)"
  fi
}

# plugin_installed <plugin> — installed on this machine for every project, or for this one.
plugin_installed() {
  jq -e --arg p "$1" --arg here "$(pwd -P)" \
    '(.plugins[$p] // []) | any(.scope == "user" or .scope == "managed" or .projectPath == $here)' \
    "$installed_dir/installed_plugins.json" >/dev/null 2>&1
}

# A plugin the commands need that is not installed here: init can offer it to the repository's
# clones, but only `claude plugin install` puts it on this machine.
report_missing_plugins() {
  local p
  for p in "${PLUGINS[@]}"; do
    plugin_installed "$p" || echo "missing: $p (not installed for this repository; /gaffer:verify needs it: claude plugin install $p)"
  done
}

# read_settings <file> — the file's JSON, or {} when there is none; fails on anything but an object.
read_settings() {
  local json='{}'
  if [ -f "$1" ]; then
    json=$(cat "$1")
    jq -e 'type == "object"' >/dev/null 2>&1 <<<"$json" || fail "$1 is not a JSON object; fix it and re-run (the settings were not changed)"
  fi
  printf '%s\n' "$json"
}

# Prints what the settings are missing, one item per line, and writes the merged $SETTINGS to $1.
# An entry already there is kept as it is, so a plugin the repository turned off stays off. Without
# --install-plugins no plugin entry is written, and what would have been is still listed. From a
# local checkout the gaffer marketplace and plugin are neither written nor listed
# (report_checkout_gaffer).
settings_merge() {
  local out=$1 json local_checkout=false plugins=false
  [ -z "$LOCAL_CHECKOUT" ] || local_checkout=true
  [ "$INSTALL_PLUGINS" = 0 ] || plugins=true
  json=$(read_settings "$SETTINGS") || exit 1
  jq --arg m "$MARKETPLACE" --argjson ms "$MARKETPLACE_SOURCE" --arg g "$GAFFER_PLUGIN" --arg ask "$ASK_RULE" \
     --argjson local "$local_checkout" --argjson plugins "$plugins" --args '
    def ensure(path; v): if getpath(path) == null then setpath(path; v) else . end;
    (if $plugins and ($local | not) then ensure(["extraKnownMarketplaces", $m]; $ms) | ensure(["enabledPlugins", $g]; true) else . end)
    | (if $plugins then reduce $ARGS.positional[] as $p (.; ensure(["enabledPlugins", $p]; true)) else . end)
    | if (.permissions.ask // [] | index($ask)) then . else .permissions.ask = ((.permissions.ask // []) + [$ask]) end
  ' "${PLUGINS[@]}" <<<"$json" > "$out" || fail "could not merge $SETTINGS"
  jq -r --arg m "$MARKETPLACE" --arg g "$GAFFER_PLUGIN" --arg ask "$ASK_RULE" --argjson local "$local_checkout" --args '
    (if $local or .extraKnownMarketplaces[$m] != null then empty else "marketplace \($m)" end),
    (. as $s | (if $local then [] else [$g] end) + $ARGS.positional | .[] as $p | if $s.enabledPlugins[$p] == null then "plugin \($p)" else empty end),
    (if (.permissions.ask // [] | index($ask)) then empty else "permission ask \($ask)" end)
  ' "${PLUGINS[@]}" <<<"$json"
}

# From a local checkout the gaffer entries are never written, so there is no marketplace to name
# unless the settings already enable a gaffer.
report_checkout_gaffer() {
  local name reason="(gaffer runs from the local checkout $LOCAL_CHECKOUT, not a marketplace install)"
  name=$(jq -r 'first(.enabledPlugins // {} | to_entries[] | select(.value == true and (.key | startswith("gaffer@"))) | .key | ltrimstr("gaffer@"))' "$SETTINGS" 2>/dev/null)
  if [ -n "$name" ] && jq -e --arg m "$name" '.extraKnownMarketplaces[$m] != null' "$SETTINGS" >/dev/null 2>&1; then
    echo "present: $SETTINGS marketplace $name"
  else
    echo "skipped: $SETTINGS gaffer marketplace $reason"
  fi
  if [ -n "$name" ]; then
    echo "present: $SETTINGS plugin gaffer@$name"
  else
    echo "skipped: $SETTINGS gaffer plugin $reason"
  fi
}

report_settings() {
  local tmp missing written item reason source
  local -a gaffer_items=() skippable=()
  [ -n "$LOCAL_CHECKOUT" ] || gaffer_items=("marketplace $MARKETPLACE" "plugin $GAFFER_PLUGIN")
  if [ "$INSTALL_PLUGINS" = 0 ]; then
    skippable=(${gaffer_items[@]+"${gaffer_items[@]}"} "${PLUGINS[@]/#/plugin }")
    reason="(not offered to this repository's clones; --install-plugins writes it)"
  fi
  tmp=$(mktemp) || fail "mktemp failed"
  missing=$(settings_merge "$tmp") || { rm -f "$tmp"; exit 1; }
  written=$missing
  # ${a[@]+...}: an empty array is unbound under set -u in bash 3.2, macOS's own.
  for item in ${skippable[@]+"${skippable[@]}"}; do written=$(grep -vxF "$item" <<<"$written"); done
  if [ -n "$written" ]; then
    mkdir -p .claude
    mv "$tmp" "$SETTINGS"
  else
    rm -f "$tmp"
  fi
  # How an added marketplace is reported: where it comes from, and whether it is pinned.
  source=$(jq -r '.source | (.repo // .url // .path // .source | tostring)
    + if .ref then " at \(.ref)" elif .source == "github" or .source == "git" then ", unpinned: follows its default branch" else "" end' \
    <<<"$MARKETPLACE_SOURCE" 2>/dev/null)
  [ -z "$LOCAL_CHECKOUT" ] || report_checkout_gaffer
  for item in ${gaffer_items[@]+"${gaffer_items[@]}"} "${PLUGINS[@]/#/plugin }" "permission ask $ASK_RULE"; do
    if ! grep -qxF "$item" <<<"$missing"; then
      echo "present: $SETTINGS $item"
    elif ! grep -qxF "$item" <<<"$written"; then
      echo "skipped: $SETTINGS $item $reason"
    elif [ "$item" = "marketplace $MARKETPLACE" ]; then
      echo "added: $SETTINGS $item ($source)"
    else
      echo "added: $SETTINGS $item"
    fi
  done
}

# append_line <file> <line> — the line on a line of its own, whatever the file ends with.
append_line() {
  if [ -s "$1" ] && [ -n "$(tail -c1 "$1")" ]; then printf '\n' >> "$1"; fi
  printf '%s\n' "$2" >> "$1"
}

# ignore_source <path> — the file holding the rule that makes git ignore the path, or nothing
# when no rule does or the deciding rule is a negation. --no-index, so a tracked file answers by
# the rules too; a directory is asked about through a file inside it.
ignore_source() {
  local path=$1 line pattern
  case "$path" in */) path="${path}probe" ;; esac
  line=$(git check-ignore -v --no-index "$path" 2>/dev/null) || return 0
  pattern=${line#*:*:}
  case "$pattern" in '!'*) return 0 ;; esac
  printf '%s\n' "${line%%:*}"
}

# A .gitignore in this work tree, as opposed to the exclude file or a global excludes file, which
# git names by an absolute path.
is_gitignore() { case "$1" in /*|'~'*) return 1 ;; .gitignore|*/.gitignore) return 0 ;; *) return 1 ;; esac; }

# Ignored by a .gitignore, which a commit carries to every clone.
ignored_for_all() {
  local src
  src=$(ignore_source "$1")
  [ -n "$src" ] && is_gitignore "$src"
}

ensure_ignored() {
  if ignored_for_all "$SCRATCH"; then
    echo "present: $SCRATCH git-ignored"
    return
  fi
  append_line .gitignore "$SCRATCH"
  echo "added: $SCRATCH git-ignored (.gitignore)"
}

ensure_memory_index() {
  if [ -f "$MEMORY_INDEX" ]; then
    echo "present: $MEMORY_INDEX"
    return
  fi
  mkdir -p "$(dirname "$MEMORY_INDEX")"
  printf '%s\n' "$MEMORY_HEADER" > "$MEMORY_INDEX"
  echo "added: $MEMORY_INDEX"
}

# An import counts as present when a line of CLAUDE.md is exactly `@<path>` or `@./<path>`.
has_import() { grep -sqE "^@(\./)?$(sed 's/[.]/\\./g' <<<"$1")[[:space:]]*$" "$IMPORTS"; }

ensure_import() {
  local path=$1
  if has_import "$path"; then
    echo "present: $IMPORTS imports $path"
    return
  fi
  if [ -s "$IMPORTS" ]; then
    [ -n "$(tail -c1 "$IMPORTS")" ] && printf '\n' >> "$IMPORTS"
    printf '\n@%s\n' "$path" >> "$IMPORTS"
  else
    printf '@%s\n' "$path" >> "$IMPORTS"
  fi
  echo "added: $IMPORTS imports $path"
}

do_files() {
  command -v jq >/dev/null || fail "jq is not on the path"
  [ -n "$LOCAL_CHECKOUT" ] || read_marketplace
  report_settings
  report_missing_plugins
  ensure_ignored
  ensure_memory_index
  # CONVENTIONS.md is imported only once it exists: the command writes it before calling this, and
  # leaves it out when the repository gave it nothing to say.
  if [ -f CONVENTIONS.md ]; then ensure_import CONVENTIONS.md; else echo "skipped: $IMPORTS import of CONVENTIONS.md (no CONVENTIONS.md)"; fi
  ensure_import "$MEMORY_INDEX"
  report_ignored "$SETTINGS" "$MEMORY_INDEX" "$IMPORTS" .gitignore CONVENTIONS.md REVIEW.md
}

# A file git ignores is in no commit, even though it is written here. A file git already tracks
# is not ignored, whatever the patterns say, so no --no-index here.
report_ignored() {
  local f
  for f in "$@"; do
    if [ -e "$f" ] && git check-ignore -q "$f" 2>/dev/null; then echo "ignored: $f"; fi
  done
}

# ---------------------------------------------------------------------------------------------
# carry
# ---------------------------------------------------------------------------------------------

# A file init writes, or anything under .claude/memory/.
is_setup_path() {
  case "$1" in
    */) return 1 ;; # a nested repository, which would be committed as a gitlink
    CONVENTIONS.md|REVIEW.md|"$IMPORTS"|.gitignore|"$SETTINGS"|.claude/memory/*) return 0 ;;
    # init writes through a symlinked CLAUDE.md, into the file it points at.
    *) [ -L "$IMPORTS" ] && [ ! -L "$1" ] && [ "$1" -ef "$IMPORTS" ] ;;
  esac
}

do_carry() {
  local list base entry path rc subject='Update gaffer setup files'
  local -a entries=() carried=() blocked=()
  list=$(mktemp) || fail "mktemp failed"
  # --untracked-files=all: a clone's status.showUntrackedFiles=no would hide a file, and an
  # untracked directory would be one path. --no-renames: a rename is a deletion and an addition.
  git status --porcelain -z --no-renames --untracked-files=all > "$list" || { rm -f "$list"; fail "git status failed"; }
  while IFS= read -r -d '' entry; do entries+=("$entry"); done < "$list"
  rm -f "$list"
  if [ ${#entries[@]} -eq 0 ]; then echo "clean"; return; fi
  base=$(git merge-base HEAD origin/main) || fail "cannot compare with origin/main"
  for entry in "${entries[@]}"; do
    path=${entry:3}
    case "${entry:0:2}" in DD|AA|U?|?U) blocked+=("other: $path (unmerged)"); continue ;; esac
    if ! is_setup_path "$path"; then blocked+=("other: $path (not a setup file)"); continue; fi
    # A staged change undone on disk can leave `git add -A` nothing to commit.
    case "${entry:0:2}" in
      'D ') [ ! -e "$path" ] ;;
      MM|AD) ! git --literal-pathspecs diff --quiet HEAD -- "$path" ;;
    esac || { blocked+=("other: $path (a staged change is undone on disk)"); continue; }
    git --literal-pathspecs diff --quiet "$base" origin/main -- "$path"; rc=$?
    case $rc in
      # commands/build.md step 4 matches both subjects.
      0) carried+=("carry: $path")
         git rev-parse -q --verify "origin/main:$path" >/dev/null || subject='Add gaffer setup files' ;;
      1) blocked+=("upstream: $path (origin/main has changed it)") ;;
      *) fail "cannot compare $path with origin/main" ;;
    esac
  done
  if [ ${#blocked[@]} -gt 0 ]; then printf '%s\n' "${blocked[@]}"; exit 1; fi
  printf '%s\n' "${carried[@]}" "subject: $subject"
  report_ignored "$SETTINGS" "$MEMORY_INDEX" "$IMPORTS" .gitignore CONVENTIONS.md REVIEW.md
}

case "$MODE" in
  check)  do_check ;;
  files)  do_files ;;
  carry)  do_carry ;;
  *)      usage ;;
esac
