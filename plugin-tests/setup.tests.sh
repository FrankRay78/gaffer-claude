#!/usr/bin/env bash
#
# setup.tests.sh — standalone test matrix for setup.sh.
#
# Every case runs setup.sh against a throwaway git repository under a mktemp sandbox, so your
# checkout is never touched. setup.sh reaches no host: a `gh` that only records being called is
# first on PATH, and the last case checks it never was. Exits non-zero on any failure. Run it
# after any edit to setup.sh.
#
#   Usage:  bash plugin-tests/setup.tests.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

# Most cases run a copy of setup.sh placed where Claude Code installs a marketplace plugin, under
# the config directory's plugins/, since that is how init usually runs. LOCAL_SETUP sits in a
# checkout's plugin/ folder, as `claude --plugin-dir <checkout>/plugin` runs it: a copy of that
# folder alone, beside a marketplace manifest it must not read.
export CLAUDE_CONFIG_DIR="$SB/config"
PLUGIN="$(cd "$HERE/.." && pwd)/plugin"
# record_install <installed record file> <key> <plugin root> — as Claude Code records an install.
record_install() {
  mkdir -p "$(dirname "$1")"
  [ -f "$1" ] || echo '{"version": 2, "plugins": {}}' > "$1"
  jq --arg k "$2" --arg p "$3" '.plugins[$k] += [{scope: "user", installPath: $p}]' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
# copy_plugin <plugin root> — setup.sh alone: an installed copy holds no marketplace manifest.
copy_plugin() { mkdir -p "$1/init" && cp "$PLUGIN/init/setup.sh" "$1/init/setup.sh"; }
# install_copy <plugin root> [<marketplace name>] — copy_plugin, and the record of the install in
# the config directory the root sits under; a name stands in for a distribution published under
# another marketplace.
install_copy() {
  copy_plugin "$1"
  record_install "${1%%/plugins/*}/plugins/installed_plugins.json" "gaffer@${2:-gaffer-claude}" "$1"
}
install_copy "$CLAUDE_CONFIG_DIR/plugins/cache/gaffer-claude/gaffer/0.0.0"
# Where this machine added each marketplace from, as Claude Code records it. --install-plugins copies
# a record into the repository's settings; the jira distribution's names another owner and a ref, so
# nothing can pass by naming the upstream owner.
known() {
  mkdir -p "$1/plugins" && cat > "$1/plugins/known_marketplaces.json" <<'JSON'
{ "gaffer-claude": { "source": { "source": "github", "repo": "FrankRay78/gaffer-claude" }, "installLocation": "/x" },
  "gaffer-claude-jira": { "source": { "source": "github", "repo": "Acme/gaffer-claude-jira", "ref": "v1.2" }, "installLocation": "/y" } }
JSON
}
known "$CLAUDE_CONFIG_DIR"
INSTALLED="$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
cp "$INSTALLED" "$SB/installed.base"
# toolkit <json entries> — the install record with pr-review-toolkit's entries beside gaffer's.
toolkit() { jq --argjson e "$1" '.plugins["pr-review-toolkit@claude-plugins-official"] = $e' "$SB/installed.base" > "$INSTALLED"; }
UNOFFERED="(not offered to this repository's clones; --install-plugins writes it)"
PRT_MISSING="missing: pr-review-toolkit@claude-plugins-official (not installed for this repository; /gaffer:verify needs it: claude plugin install pr-review-toolkit@claude-plugins-official)"
SETUP="$CLAUDE_CONFIG_DIR/plugins/cache/gaffer-claude/gaffer/0.0.0/init/setup.sh"
mkdir -p "$SB/checkout/.claude-plugin" && cp -R "$PLUGIN" "$SB/checkout/plugin"
echo '{"name": "decoy-marketplace"}' > "$SB/checkout/.claude-plugin/marketplace.json"
LOCAL_ROOT="$(cd "$SB/checkout/plugin" && pwd -P)"
LOCAL_SETUP="$LOCAL_ROOT/init/setup.sh"

# The heredoc is unquoted, so $SB is fixed when the stub is written; the escaped \$@ stays for gh.
mkdir -p "$SB/bin"
cat > "$SB/bin/gh" <<STUB
#!/usr/bin/env bash
{ for a in "\$@"; do printf '%s|' "\$a"; done; printf '\n'; } >> "$SB/gh-log"
exit 1
STUB
chmod +x "$SB/bin/gh"
export PATH="$SB/bin:$PATH"
# No global or system git config, and no global excludes file, so the runner's own ignore rules
# cannot decide a case.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$SB/xdg"

# A PATH with everything setup.sh needs except jq, for the cases about whether jq is needed.
mkdir -p "$SB/nojq"
for t in bash git grep sed tail mktemp mv rm mkdir cat dirname env; do ln -s "$(command -v "$t")" "$SB/nojq/$t"; done
BASH_BIN=$(command -v bash)

PASS=0; FAIL=0
ok() {
  if eval "$2"; then PASS=$((PASS + 1)); echo "  ok   $1"; else FAIL=$((FAIL + 1)); echo "  FAIL $1"; echo "       output: $OUT"; fi
}

# A fresh repository with one commit on main and no remote.
N=0
fresh() {
  N=$((N + 1))
  R="$SB/repo$N"
  mkdir -p "$R"
  git -C "$R" init -q -b main
  git -C "$R" config user.email t@example.invalid
  git -C "$R" config user.name t
  echo "# project" > "$R/README.md"
  git -C "$R" add -A && git -C "$R" commit -qm init
}
run() { OUT=$(bash "$SETUP" "$@" 2>&1); RC=$?; }
snapshot() { (cd "$R" && find . -path ./.git -prune -o -type f -print0 | sort -z | xargs -0 sha256sum); }
status() { git -C "$R" status --porcelain --untracked-files=all; }
excluded() { grep -v '^#' "$R/.git/info/exclude" 2>/dev/null; }

echo "check:"
fresh; before=$(snapshot); run check "$R";     ok "jq on the path → ready, nothing changed" '[ $RC = 0 ] && [ "$OUT" = "ready" ] && [ "$(snapshot)" = "$before" ]'
fresh; git -C "$R" switch -qc other; echo x > "$R/x"; echo y >> "$R/README.md"; run check "$R"
ok "another branch, uncommitted changes, no remote → still ready" '[ $RC = 0 ] && [ "$OUT" = "ready" ]'
fresh; OUT=$(PATH="$SB/nojq" "$BASH_BIN" "$SETUP" check "$R" 2>&1); RC=$?
ok "jq missing → not ready" '[ $RC = 1 ] && [ "$OUT" = "not ready: jq is not on the path" ]'
fresh; mkdir "$R/sub"; run check "$R/sub";     ok "not the work-tree root → error" '[ $RC = 1 ] && grep -q "not the root" <<<"$OUT"'
fresh; mkdir "$R/sub"; before=$(snapshot); run files "$R/sub"
ok "files, not at the work-tree root → error, nothing changed" '[ $RC = 1 ] && grep -q "not the root" <<<"$OUT" && [ "$(snapshot)" = "$before" ]'
mkdir -p "$SB/plain"; run files "$SB/plain";    ok "not a git repository → error" '[ $RC = 1 ] && grep -q "not a git repository" <<<"$OUT"'
fresh; run frobnicate "$R";                    ok "unknown mode → usage" '[ $RC = 2 ]'
fresh; run files "$R" "$R";                    ok "two repositories → usage" '[ $RC = 2 ]'
fresh; before=$(snapshot); run files --frob "$R"; ok "unknown option → usage, nothing changed" '[ $RC = 2 ] && [ "$(snapshot)" = "$before" ]'
fresh; run check --install-plugins "$R";       ok "--install-plugins belongs to files alone → usage" '[ $RC = 2 ]'
run;                                           ok "no mode → usage" '[ $RC = 2 ]'

echo "files, on a repository with nothing:"
fresh; run files "$R"
ok "exits 0" '[ $RC = 0 ]'
# SCENARIO: without --install-plugins, init offers no plugin to the repository's clones
ok "no marketplace and no plugin entry: nothing is offered to the repository's clones" 'jq -e ".extraKnownMarketplaces == null and .enabledPlugins == null" "$R/.claude/settings.json" >/dev/null'
ok "the gaffer marketplace, gaffer and pr-review-toolkit each reported skipped, naming the option" '[ "$(grep -cxF -e "skipped: .claude/settings.json marketplace gaffer-claude $UNOFFERED" -e "skipped: .claude/settings.json plugin gaffer@gaffer-claude $UNOFFERED" -e "skipped: .claude/settings.json plugin pr-review-toolkit@claude-plugins-official $UNOFFERED" <<<"$OUT")" = 3 ]'
# SCENARIO: pr-review-toolkit not installed on this machine is reported with its install command
ok "pr-review-toolkit not installed here → reported missing, with the command that installs it" 'grep -qxF "$PRT_MISSING" <<<"$OUT"'
ok "chmod ask rule added" 'jq -e ".permissions.ask | index(\"Bash(chmod:*)\")" "$R/.claude/settings.json" >/dev/null'
ok "scratch is git-ignored" 'git -C "$R" check-ignore -q .claude/scratch/anything'
ok "memory index created" '[ -f "$R/.claude/memory/MEMORY.md" ]'
ok "CLAUDE.md created importing the memory index" 'grep -qx "@.claude/memory/MEMORY.md" "$R/CLAUDE.md"'
ok "no CONVENTIONS.md → no import of it, and says so" '! grep -q CONVENTIONS "$R/CLAUDE.md" && grep -q "^skipped: CLAUDE.md import of CONVENTIONS.md" <<<"$OUT"'
ok "no allow rule is written: what the tracker skill's calls need allowed is the repository's or the user's to grant" 'jq -e ".permissions.allow == null" "$R/.claude/settings.json" >/dev/null'
ok "every change reported as added" '[ "$(grep -c "^added:" <<<"$OUT")" = 4 ] && ! grep -q "^present:" <<<"$OUT"'
ok "nothing is committed, and this clone's exclude file is untouched" '[ "$(git -C "$R" rev-list --count HEAD)" = 1 ] && [ -n "$(status)" ] && [ -z "$(excluded)" ]'

echo "files, run twice:"
before=$(snapshot); run files "$R"
ok "second run changes no byte" '[ "$(snapshot)" = "$before" ]'
ok "second run reports everything present, and the plugin entries skipped again" '! grep -q "^added:" <<<"$OUT" && [ "$(grep -c "^present:" <<<"$OUT")" = 4 ] && [ "$(grep -c "^skipped: .claude/settings.json" <<<"$OUT")" = 3 ]'

echo "files, on another branch with work in progress:"
fresh; git -C "$R" switch -qc work; echo x > "$R/x"; echo y >> "$R/README.md"; run files "$R"
ok "sets up where it stands" '[ $RC = 0 ] && [ "$(grep -c "^added:" <<<"$OUT")" = 4 ] && [ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" = work ]'
ok "the work in progress is as it was" '[ "$(cat "$R/x")" = x ] && [ "$(tail -1 "$R/README.md")" = y ]'

echo "files, preserving what is there:"
fresh; mkdir -p "$R/.claude"
cat > "$R/.claude/settings.json" <<'JSON'
{ "model": "opus", "enabledPlugins": { "gaffer@gaffer-claude": false, "other@x": true },
  "permissions": { "allow": ["Bash(ls:*)"], "ask": ["Bash(rm:*)"] } }
JSON
run files "$R"
ok "unrelated settings kept" 'jq -e ".model == \"opus\" and .enabledPlugins[\"other@x\"] == true and .permissions.allow == [\"Bash(ls:*)\"]" "$R/.claude/settings.json" >/dev/null'
ok "a plugin turned off stays off" 'jq -e ".enabledPlugins[\"gaffer@gaffer-claude\"] == false" "$R/.claude/settings.json" >/dev/null && grep -q "^present: .claude/settings.json plugin gaffer@gaffer-claude" <<<"$OUT"'
ok "ask rule appended after existing ones" 'jq -e ".permissions.ask == [\"Bash(rm:*)\", \"Bash(chmod:*)\"]" "$R/.claude/settings.json" >/dev/null'
fresh; mkdir -p "$R/.claude"; echo '{"enabledPlugins":{"gaffer@gaffer-claude":false}}' > "$R/.claude/settings.json"; run files --install-plugins "$R"
ok "--install-plugins: a plugin turned off stays off, and the rest is added beside it" 'jq -e ".enabledPlugins == {\"gaffer@gaffer-claude\": false, \"pr-review-toolkit@claude-plugins-official\": true} and .extraKnownMarketplaces[\"gaffer-claude\"] != null" "$R/.claude/settings.json" >/dev/null && grep -qx "present: .claude/settings.json plugin gaffer@gaffer-claude" <<<"$OUT"'

fresh; mkdir -p "$R/.claude"; echo '[1,2' > "$R/.claude/settings.json"; before=$(snapshot); run files "$R"
ok "unreadable settings → error, nothing changed" '[ $RC = 1 ] && grep -q "not a JSON object" <<<"$OUT" && [ "$(snapshot)" = "$before" ]'
fresh; mkdir -p "$R/.claude"; echo '[1,2]' > "$R/.claude/settings.json"; before=$(snapshot); run files "$R"
ok "settings that are JSON but not an object → error, nothing changed" '[ $RC = 1 ] && grep -q "not a JSON object" <<<"$OUT" && [ "$(snapshot)" = "$before" ]'
fresh; mkdir -p "$R/.claude"; echo '{"extraKnownMarketplaces":{"gaffer-claude":{"source":{"source":"directory","path":"/x"}}},"permissions":{"ask":["Bash(rm:*)","Bash(chmod:*)"]}}' > "$R/.claude/settings.json"; run files "$R"
ok "an existing gaffer marketplace entry is kept as it is" 'jq -e ".extraKnownMarketplaces[\"gaffer-claude\"].source.path == \"/x\"" "$R/.claude/settings.json" >/dev/null'
ok "chmod rule already among other ask rules → not added again" 'jq -e ".permissions.ask == [\"Bash(rm:*)\", \"Bash(chmod:*)\"]" "$R/.claude/settings.json" >/dev/null'
fresh; before=$(snapshot); OUT=$(PATH="$SB/nojq" "$BASH_BIN" "$SETUP" files "$R" 2>&1); RC=$?
ok "jq missing → files refuses, nothing changed" '[ $RC = 1 ] && grep -q "jq is not on the path" <<<"$OUT" && [ "$(snapshot)" = "$before" ]'

fresh; printf 'bin/' > "$R/.gitignore"; run files "$R"
ok "gitignore without a final newline gets one before the new line" '[ "$(cat "$R/.gitignore")" = "$(printf "bin/\n.claude/scratch/")" ]'

fresh; printf '.claude/\n' > "$R/.gitignore"; run files "$R"
ok "scratch already ignored by a wider rule → gitignore untouched" '[ "$(cat "$R/.gitignore")" = ".claude/" ] && grep -q "^present: .claude/scratch/ git-ignored" <<<"$OUT"'
ok "files written under an ignored .claude/ are reported as ignored" 'grep -qx "ignored: .claude/settings.json" <<<"$OUT" && grep -qx "ignored: .claude/memory/MEMORY.md" <<<"$OUT"'
ok "a file that is not ignored is not reported as ignored" '[ $RC = 0 ] && ! grep -q "^ignored: CLAUDE.md" <<<"$OUT"'
fresh; printf '.claude/\n' > "$R/.gitignore"; mkdir -p "$R/.claude"; echo '{}' > "$R/.claude/settings.json"
git -C "$R" add .gitignore && git -C "$R" add -f .claude/settings.json && git -C "$R" commit -qm tracked; run files "$R"
ok "a tracked file under an ignored .claude/ is not reported as ignored" '! grep -q "^ignored: .claude/settings.json" <<<"$OUT" && grep -qx "ignored: .claude/memory/MEMORY.md" <<<"$OUT"'
fresh; run files "$R"
ok "nothing ignored on a plain repository → no ignored lines" '[ $RC = 0 ] && ! grep -q "^ignored:" <<<"$OUT"'

fresh; printf '# Project\n\nSome context.' > "$R/CLAUDE.md"; echo "# Conventions" > "$R/CONVENTIONS.md"; run files "$R"
ok "existing CLAUDE.md content kept" '[ "$(head -3 "$R/CLAUDE.md")" = "$(printf "# Project\n\nSome context.")" ]'
ok "CONVENTIONS.md imported once it exists" 'grep -qx "@CONVENTIONS.md" "$R/CLAUDE.md"'
ok "memory index imported" 'grep -qx "@.claude/memory/MEMORY.md" "$R/CLAUDE.md"'

fresh; printf '@./CONVENTIONS.md\n# P\n@.claude/memory/MEMORY.md\n' > "$R/CLAUDE.md"; echo c > "$R/CONVENTIONS.md"; before=$(cat "$R/CLAUDE.md"); run files "$R"
ok "imports already present in either form → CLAUDE.md untouched" '[ $RC = 0 ] && [ "$(cat "$R/CLAUDE.md")" = "$before" ]'

fresh; mkdir -p "$R/.claude/memory"; echo "- [A](a.md) — b" > "$R/.claude/memory/MEMORY.md"; run files "$R"
ok "existing memory index kept" '[ "$(cat "$R/.claude/memory/MEMORY.md")" = "- [A](a.md) — b" ]'

echo "files --install-plugins:"
# SCENARIO: --install-plugins writes the marketplace this machine added gaffer from, gaffer and pr-review-toolkit
fresh; run files --install-plugins "$R"
ok "exits 0" '[ $RC = 0 ]'
ok "the gaffer marketplace is written as this machine added it" 'jq -e ".extraKnownMarketplaces == {\"gaffer-claude\": {source: {source: \"github\", repo: \"FrankRay78/gaffer-claude\"}}}" "$R/.claude/settings.json" >/dev/null'
ok "gaffer and pr-review-toolkit enabled" 'jq -e ".enabledPlugins == {\"gaffer@gaffer-claude\": true, \"pr-review-toolkit@claude-plugins-official\": true}" "$R/.claude/settings.json" >/dev/null'
# SCENARIO: an unpinned marketplace source is reported as following its default branch
ok "the marketplace reported added with its source, flagged unpinned" 'grep -qxF "added: .claude/settings.json marketplace gaffer-claude (FrankRay78/gaffer-claude, unpinned: follows its default branch)" <<<"$OUT"'
ok "every change reported as added, nothing skipped" '[ "$(grep -c "^added:" <<<"$OUT")" = 7 ] && ! grep -q "^skipped: .claude/settings.json" <<<"$OUT"'
before=$(snapshot); run files --install-plugins "$R"
ok "second run changes no byte, and reports everything present" '[ "$(snapshot)" = "$before" ] && ! grep -q "^added:" <<<"$OUT" && [ "$(grep -c "^present:" <<<"$OUT")" = 7 ]'
fresh; run files "$R" --install-plugins
ok "the option may follow the repository" '[ $RC = 0 ] && jq -e ".enabledPlugins[\"gaffer@gaffer-claude\"] == true" "$R/.claude/settings.json" >/dev/null'
fresh; run files "$R"; run files --install-plugins "$R"
ok "plain, then --install-plugins: the plugin entries are added to what the first run wrote" '[ "$(grep -c "^added:" <<<"$OUT")" = 3 ] && jq -e ".enabledPlugins[\"pr-review-toolkit@claude-plugins-official\"] == true and (.permissions.ask | index(\"Bash(chmod:*)\"))" "$R/.claude/settings.json" >/dev/null'
# SCENARIO: entries an earlier run wrote are kept without --install-plugins
fresh; run files --install-plugins "$R"; before=$(snapshot); run files "$R"
ok "--install-plugins, then plain: the entries are kept, reported present, and no byte changes" '[ "$(snapshot)" = "$before" ] && [ "$(grep -c "^present: .claude/settings.json \(marketplace\|plugin\) " <<<"$OUT")" = 3 ] && ! grep -q "^skipped: .claude/settings.json" <<<"$OUT"'
# SCENARIO: --install-plugins with no record of where the marketplace was added from refuses, changing nothing
NOREC="$CLAUDE_CONFIG_DIR/plugins/cache/gaffer-claude-norecord/gaffer/0.0.0"
install_copy "$NOREC" gaffer-claude-norecord
fresh; before=$(snapshot); OUT=$(bash "$NOREC/init/setup.sh" files --install-plugins "$R" 2>&1); RC=$?
ok "no record of the marketplace → error naming the record file, nothing changed" '[ $RC = 1 ] && grep -q "marketplace gaffer-claude-norecord" <<<"$OUT" && grep -q "known_marketplaces.json" <<<"$OUT" && [ "$(snapshot)" = "$before" ]'
fresh; OUT=$(bash "$NOREC/init/setup.sh" files "$R" 2>&1); RC=$?
ok "without the option the record is not needed" '[ $RC = 0 ]'
cp "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json" "$SB/known.bak"; echo '[1' > "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json"
fresh; before=$(snapshot); run files --install-plugins "$R"
ok "an unreadable record file → error, nothing changed" '[ $RC = 1 ] && grep -q "known_marketplaces.json" <<<"$OUT" && [ "$(snapshot)" = "$before" ]'
mv "$SB/known.bak" "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json"

echo "files, pr-review-toolkit on this machine:"
fresh; toolkit '[{"scope":"user","installPath":"/x"}]'; run files "$R"
ok "installed for the user → not reported missing" '[ $RC = 0 ] && ! grep -q "^missing:" <<<"$OUT"'
fresh; toolkit "$(jq -nc --arg p "$(cd "$R" && pwd -P)" '[{scope: "project", projectPath: $p}]')"; run files "$R"
ok "installed for this repository's project → not reported missing" '[ $RC = 0 ] && ! grep -q "^missing:" <<<"$OUT"'
fresh; toolkit '[{"scope":"project","projectPath":"/elsewhere"}]'; run files "$R"
ok "installed only for another project → reported missing" 'grep -qxF "$PRT_MISSING" <<<"$OUT"'
fresh; echo '[1' > "$INSTALLED"; OUT=$(bash "$LOCAL_SETUP" files "$R" 2>&1); RC=$?
ok "an unreadable install record → reported missing, and setup from a checkout still runs" '[ $RC = 0 ] && grep -qxF "$PRT_MISSING" <<<"$OUT"'
fresh; toolkit '[{"scope":"user"}]'; run files --install-plugins "$R"
ok "with --install-plugins too, an installed plugin is not reported missing" '[ $RC = 0 ] && ! grep -q "^missing:" <<<"$OUT"'
cp "$SB/installed.base" "$INSTALLED"

echo "files --install-plugins, run from a local checkout rather than a marketplace install:"
fresh; OUT=$(bash "$LOCAL_SETUP" files --install-plugins "$R" 2>&1); RC=$?
ok "exits 0" '[ $RC = 0 ]'
ok "no gaffer marketplace and no gaffer plugin written" 'jq -e ".extraKnownMarketplaces == null and .enabledPlugins[\"gaffer@gaffer-claude\"] == null" "$R/.claude/settings.json" >/dev/null'
ok "pr-review-toolkit and the chmod rule still written" 'jq -e ".enabledPlugins[\"pr-review-toolkit@claude-plugins-official\"] == true and (.permissions.ask | index(\"Bash(chmod:*)\"))" "$R/.claude/settings.json" >/dev/null'
skipped_local() { grep -c "^skipped: .claude/settings.json .*(gaffer runs from the local checkout $LOCAL_ROOT, not a marketplace install)$" <<<"$OUT"; }
gaffer_skipped() { grep -q "^skipped: .claude/settings.json gaffer marketplace " <<<"$OUT" && grep -q "^skipped: .claude/settings.json gaffer plugin " <<<"$OUT"; }
ok "both reported skipped, naming the checkout" '[ "$(skipped_local)" = 2 ] && gaffer_skipped'
ok "no marketplace is named, not even the one beside the plugin folder" '! grep -q "gaffer@\|gaffer-claude\|decoy" <<<"$OUT"'
ok "everything else reported as added" '[ "$(grep -c "^added:" <<<"$OUT")" = 5 ] && ! grep -q "^present:" <<<"$OUT"'
before=$(snapshot); OUT=$(bash "$LOCAL_SETUP" files --install-plugins "$R" 2>&1); RC=$?
ok "second run changes no byte, and skips the two again" '[ "$(snapshot)" = "$before" ] && ! grep -q "^added:" <<<"$OUT" && [ "$(grep -c "^skipped: .claude/settings.json" <<<"$OUT")" = 2 ]'
fresh; mkdir -p "$R/.claude"; echo '{"enabledPlugins":{"pr-review-toolkit@claude-plugins-official":true},"permissions":{"ask":["Bash(chmod:*)"]}}' > "$R/.claude/settings.json"
before=$(snapshot); OUT=$(bash "$LOCAL_SETUP" files --install-plugins "$R" 2>&1); RC=$?
ok "settings needing only the skipped entries → settings.json not rewritten" '[ $RC = 0 ] && [ "$(sha256sum < "$R/.claude/settings.json")" = "$(cd "$R" && grep " ./.claude/settings.json$" <<<"$before" | cut -d" " -f1)  -" ]'
# from_checkout <settings json> [option] — files from the checkout, over those settings.
from_checkout() { fresh; mkdir -p "$R/.claude"; echo "$1" > "$R/.claude/settings.json"; OUT=$(bash "$LOCAL_SETUP" files ${2:-} "$R" 2>&1); RC=$?; }
present() { grep -qx "present: .claude/settings.json marketplace $1" <<<"$OUT" && grep -qx "present: .claude/settings.json plugin gaffer@$1" <<<"$OUT"; }
ENABLED='{"extraKnownMarketplaces":{"gaffer-claude":{"source":{"source":"github","repo":"FrankRay78/gaffer-claude"}}},"enabledPlugins":{"gaffer@gaffer-claude":true}}'
from_checkout "$ENABLED" --install-plugins
ok "gaffer entries already there are kept and reported present" 'jq -e ".enabledPlugins[\"gaffer@gaffer-claude\"] == true and .extraKnownMarketplaces[\"gaffer-claude\"] != null" "$R/.claude/settings.json" >/dev/null && present gaffer-claude'
from_checkout '{"enabledPlugins":{"gaffer@gaffer-claude-jira":true}}' --install-plugins
ok "a gaffer of any marketplace enabled → the plugin present under that name, the marketplace the settings lack skipped" 'grep -qx "present: .claude/settings.json plugin gaffer@gaffer-claude-jira" <<<"$OUT" && grep -q "^skipped: .claude/settings.json gaffer marketplace " <<<"$OUT" && ! grep -q "^present: .claude/settings.json marketplace" <<<"$OUT" && jq -e ".extraKnownMarketplaces == null and (.enabledPlugins | keys) == [\"gaffer@gaffer-claude-jira\", \"pr-review-toolkit@claude-plugins-official\"]" "$R/.claude/settings.json" >/dev/null'
from_checkout '{"enabledPlugins":{"gaffer@gaffer-claude":false}}' --install-plugins
ok "a gaffer turned off is not one enabled → skipped, and left off" '[ "$(skipped_local)" = 2 ] && jq -e ".enabledPlugins[\"gaffer@gaffer-claude\"] == false" "$R/.claude/settings.json" >/dev/null'
from_checkout '{"enabledPlugins":{"gaffer-stats@gaffer-claude":true}}' --install-plugins
ok "the companion plugin enabled is not gaffer → skipped" '[ "$(skipped_local)" = 2 ]'
mv "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json" "$SB/known.bak"
fresh; OUT=$(bash "$LOCAL_SETUP" files --install-plugins "$R" 2>&1); RC=$?
ok "no record of the marketplace → not needed from a local checkout, and the gaffer entries skipped" '[ $RC = 0 ] && [ "$(skipped_local)" = 2 ]'
mv "$SB/known.bak" "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json"

echo "files, run from a local checkout without --install-plugins:"
fresh; OUT=$(bash "$LOCAL_SETUP" files "$R" 2>&1); RC=$?
ok "exits 0, and no plugin entry is written" '[ $RC = 0 ] && jq -e ".extraKnownMarketplaces == null and .enabledPlugins == null" "$R/.claude/settings.json" >/dev/null'
ok "the marketplace, gaffer and pr-review-toolkit all reported skipped, none added" '[ "$(grep -c "^skipped: .claude/settings.json " <<<"$OUT")" = 3 ] && [ "$(skipped_local)" = 2 ] && gaffer_skipped && grep -q "^skipped: .claude/settings.json plugin pr-review-toolkit@" <<<"$OUT" && ! grep -q "^added: .claude/settings.json \(marketplace\|plugin\) " <<<"$OUT"'
fresh; mkdir -p "$R/.claude"; echo '{"permissions":{"ask":["Bash(chmod:*)"]}}' > "$R/.claude/settings.json"
before=$(snapshot); OUT=$(bash "$LOCAL_SETUP" files "$R" 2>&1); RC=$?
ok "settings needing only the plugin entries → settings.json not rewritten" '[ $RC = 0 ] && [ "$(sha256sum < "$R/.claude/settings.json")" = "$(cd "$R" && grep " ./.claude/settings.json$" <<<"$before" | cut -d" " -f1)  -" ]'
from_checkout "$ENABLED"
ok "a gaffer enabled → both entries reported present" '[ $RC = 0 ] && present gaffer-claude'
NAMED_ONLY='{"extraKnownMarketplaces":{"gaffer-claude":{"source":{"source":"directory","path":"/x"}}}}'
for option in '' --install-plugins; do
  from_checkout "$NAMED_ONLY" $option
  ok "a gaffer marketplace named but no gaffer enabled${option:+, $option} → both skipped, the entry kept" '[ $RC = 0 ] && [ "$(skipped_local)" = 2 ] && gaffer_skipped && jq -e --argjson was "$NAMED_ONLY" ".extraKnownMarketplaces == \$was.extraKnownMarketplaces and (.enabledPlugins // {} | has(\"gaffer@gaffer-claude\") | not)" "$R/.claude/settings.json" >/dev/null'
done

fresh; install_copy "$SB/home/.claude/plugins/cache/gaffer-claude/gaffer/0.0.0"; known "$SB/home/.claude"
OUT=$(env -u CLAUDE_CONFIG_DIR HOME="$SB/home" bash "$SB/home/.claude/plugins/cache/gaffer-claude/gaffer/0.0.0/init/setup.sh" files --install-plugins "$R" 2>&1)
ok "no CLAUDE_CONFIG_DIR → an install under ~/.claude/plugins writes the gaffer entries, from the record there" 'jq -e ".enabledPlugins[\"gaffer@gaffer-claude\"] == true" "$R/.claude/settings.json" >/dev/null && ! grep -q "^skipped: .claude/settings.json" <<<"$OUT"'

echo "files, from a distribution published under another marketplace name:"
JIRA="$CLAUDE_CONFIG_DIR/plugins/cache/gaffer-claude-jira/gaffer/0.0.0"
install_copy "$JIRA" gaffer-claude-jira
fresh; OUT=$(bash "$JIRA/init/setup.sh" files --install-plugins "$R" 2>&1); RC=$?
ok "exits 0" '[ $RC = 0 ]'
# SCENARIO: the marketplace source is the one this machine added, whatever its owner, ref included
ok "its own marketplace is written as this machine added it, owner and ref included" 'jq -e ".extraKnownMarketplaces == {\"gaffer-claude-jira\": {source: {source: \"github\", repo: \"Acme/gaffer-claude-jira\", ref: \"v1.2\"}}}" "$R/.claude/settings.json" >/dev/null && ! grep -q FrankRay78 "$R/.claude/settings.json"'
ok "its own gaffer is enabled, and the upstream one is not named" 'jq -e ".enabledPlugins[\"gaffer@gaffer-claude-jira\"] == true and (.enabledPlugins | has(\"gaffer@gaffer-claude\") | not)" "$R/.claude/settings.json" >/dev/null'
ok "both reported as added under that name, the marketplace with the ref it is pinned to" 'grep -qxF "added: .claude/settings.json marketplace gaffer-claude-jira (Acme/gaffer-claude-jira at v1.2)" <<<"$OUT" && grep -qx "added: .claude/settings.json plugin gaffer@gaffer-claude-jira" <<<"$OUT"'
before=$(snapshot); OUT=$(bash "$JIRA/init/setup.sh" files --install-plugins "$R" 2>&1); RC=$?
ok "second run changes no byte" '[ $RC = 0 ] && [ "$(snapshot)" = "$before" ] && ! grep -q "^added:" <<<"$OUT"'

echo "files, from an installed copy the install record does not name:"
UNRECORDED="$CLAUDE_CONFIG_DIR/plugins/cache/gaffer-claude/gaffer/0.0.1"
copy_plugin "$UNRECORDED"
# refused_record — the last run failed naming the record, and changed nothing.
refused_record() { [ $RC = 1 ] && grep -q "installed_plugins.json" <<<"$OUT" && [ "$(snapshot)" = "$before" ]; }
unrecorded() { fresh; before=$(snapshot); OUT=$(bash "$UNRECORDED/init/setup.sh" files "$R" 2>&1); RC=$?; }
unrecorded
ok "a copy not in the record → error naming the record, nothing changed" 'refused_record'
cp "$SB/installed.base" "$INSTALLED"; record_install "$INSTALLED" gaffer-stats@gaffer-claude "$UNRECORDED"; unrecorded
ok "recorded only as another plugin → error" 'refused_record'
cp "$SB/installed.base" "$INSTALLED"; record_install "$INSTALLED" "gaffer@../x y" "$UNRECORDED"; unrecorded
ok "a name that is no marketplace name → error" 'refused_record'
rm "$INSTALLED"; unrecorded
ok "no record file at all → error" 'refused_record'
echo '[1' > "$INSTALLED"; unrecorded
ok "an unreadable record file → error" 'refused_record'
cp "$SB/installed.base" "$INSTALLED"
ln -s "$CLAUDE_CONFIG_DIR/plugins/cache" "$SB/cache-link"
record_install "$INSTALLED" gaffer@gaffer-claude-linked "$SB/cache-link/gaffer-claude/gaffer/0.0.1"
fresh; OUT=$(bash "$UNRECORDED/init/setup.sh" files "$R" 2>&1); RC=$?
ok "a record naming this copy by another path to it is this copy's" '[ $RC = 0 ] && grep -qx "skipped: .claude/settings.json plugin gaffer@gaffer-claude-linked $UNOFFERED" <<<"$OUT"'
run_check() { fresh; before=$(snapshot); OUT=$(bash "$1" check "$R" 2>&1); RC=$?; }
run_check "$UNRECORDED/init/setup.sh"
ok "check: a record naming this copy by another path to it → ready" '[ $RC = 0 ] && [ "$OUT" = "ready" ]'
cp "$SB/installed.base" "$INSTALLED"

echo "check, from an installed copy the install record does not name:"
not_ready() { refused_record && grep -q "^not ready: " <<<"$OUT" && ! grep -qx "ready" <<<"$OUT"; }
# SCENARIO: init stops before writing when the install record does not name this copy
run_check "$UNRECORDED/init/setup.sh"
ok "a copy not in the record → not ready, naming the record and saying to restart, nothing changed" 'not_ready && grep -q "restart the session" <<<"$OUT"'
record_install "$INSTALLED" gaffer-stats@gaffer-claude "$UNRECORDED"; run_check "$UNRECORDED/init/setup.sh"
ok "recorded only as another plugin → not ready" 'not_ready && grep -q "restart the session" <<<"$OUT"'
rm "$INSTALLED"; run_check "$UNRECORDED/init/setup.sh"
ok "no record file at all → not ready" 'not_ready && grep -q "cannot read the install record" <<<"$OUT"'
echo '[1' > "$INSTALLED"; run_check "$UNRECORDED/init/setup.sh"
ok "an unreadable record file → not ready" 'not_ready && grep -q "cannot read the install record" <<<"$OUT"'
# SCENARIO: init stops before writing when the install record does not name this copy
run_check "$LOCAL_SETUP"
ok "a local checkout, the record unreadable → still ready" '[ $RC = 0 ] && [ "$OUT" = "ready" ]'
rm "$INSTALLED"; run_check "$LOCAL_SETUP"
ok "a local checkout, no record file → still ready" '[ $RC = 0 ] && [ "$OUT" = "ready" ]'
echo '{"version": 2, "plugins": {}}' > "$INSTALLED"; run_check "$LOCAL_SETUP"
ok "a local checkout, a record naming no gaffer → still ready" '[ $RC = 0 ] && [ "$OUT" = "ready" ]'
cp "$SB/installed.base" "$INSTALLED"

echo "carry:"
# origin/main is only ever a ref here: carry reads it and fetches nothing.
level() { git -C "$R" update-ref refs/remotes/origin/main HEAD; }
# put <path> <content> — a file in the repository, directories made as needed.
put() { mkdir -p "$(dirname "$R/$1")"; printf '%s\n' "$2" > "$R/$1"; }
commit() { git -C "$R" add -A && git -C "$R" commit -qm "$1"; }
# tracked <path>... — each committed on main, with origin/main level.
tracked() { local p; for p in "$@"; do put "$p" one; done; commit tracked; level; }
# upstream <command>... — origin/main gains a commit holding what the command did; main stays behind.
upstream() { "$@"; commit upstream; level; git -C "$R" reset -q --hard HEAD^; }
state() { snapshot; status; git -C "$R" rev-parse HEAD; git -C "$R" branch --list; git -C "$R" ls-files -s; }
refused() { [ "$RC" = 1 ] && ! grep -qE '^(carry|subject):|^clean$' <<<"$OUT"; }
ADD='subject: Add gaffer setup files'
UPDATE='subject: Update gaffer setup files'
SETUP_PATHS=(.claude/memory/MEMORY.md .claude/settings.json .gitignore CLAUDE.md CONVENTIONS.md)

fresh; level; run carry "$R"
ok "a clean tree → clean" '[ $RC = 0 ] && [ "$OUT" = "clean" ]'

# SCENARIO: first issue in a repository without the setup
fresh; level; put CONVENTIONS.md "# Conventions"; run files "$R"; before=$(state); run carry "$R"
ok "what init just wrote is carried, those files and no others, as an addition" '[ $RC = 0 ] && [ "$OUT" = "$(printf "carry: %s\n" "${SETUP_PATHS[@]}"; echo "$ADD")" ]'
ok "carry changes nothing" '[ "$(state)" = "$before" ]'

fresh; level; put REVIEW.md r; put .claude/memory/fact.md f; put ".claude/memory/sub/a b.md" f; run carry "$R"
ok "REVIEW.md and anything under .claude/memory/, at any depth or name" '[ $RC = 0 ] && [ "$OUT" = "$(printf "carry: %s\n" ".claude/memory/fact.md" ".claude/memory/sub/a b.md" REVIEW.md; echo "$ADD")" ]'

fresh; tracked "${SETUP_PATHS[@]}" REVIEW.md; put CLAUDE.md two; put .gitignore two; git -C "$R" add .gitignore; rm "$R/REVIEW.md"; run carry "$R"
ok "changes, staged changes and deletions of files origin/main has → an update" '[ $RC = 0 ] && [ "$OUT" = "$(printf "carry: %s\n" .gitignore CLAUDE.md REVIEW.md; echo "$UPDATE")" ]'
fresh; tracked REVIEW.md; git -C "$R" rm -q REVIEW.md; run carry "$R"
ok "a staged deletion still deleted on disk is carried" '[ $RC = 0 ] && [ "$OUT" = "$(echo "carry: REVIEW.md"; echo "$UPDATE")" ]'
fresh; level; printf '.claude/\n' > "$R/.gitignore"; run files "$R"; run carry "$R"
ok "an ignored setup file is named, not carried" '[ $RC = 0 ] && [ "$OUT" = "$(echo "carry: .gitignore"; echo "carry: CLAUDE.md"; echo "$ADD"; echo "ignored: .claude/settings.json"; echo "ignored: .claude/memory/MEMORY.md")" ]'

fresh; put AGENTS.md one; ln -s AGENTS.md "$R/CLAUDE.md"; commit tracked; level; run files "$R"; run carry "$R"
ok "a symlinked CLAUDE.md: the file init wrote through it is carried" '[ $RC = 0 ] && grep -qxF "carry: AGENTS.md" <<<"$OUT"'
ln -s AGENTS.md "$R/other.md"; run carry "$R"
ok "another link to that file is not a setup file" 'refused && [ "$OUT" = "other: other.md (not a setup file)" ]'

fresh; tracked CLAUDE.md; put CLAUDE.md two; put CONVENTIONS.md c; run carry "$R"
ok "any carried path new to origin/main → an addition" '[ $RC = 0 ] && grep -qxF "$ADD" <<<"$OUT" && [ "$(grep -c "^carry: " <<<"$OUT")" = 2 ]'
fresh; tracked REVIEW.md; put CONVENTIONS.md c; git -C "$R" add CONVENTIONS.md; put REVIEW.md two; run carry "$R"
ok "a new path listed before a changed one → still an addition" '[ $RC = 0 ] && grep -qxF "$ADD" <<<"$OUT"'

fresh; level; put CLAUDE.md c; OUT=$(PATH="$SB/nojq" "$BASH_BIN" "$SETUP" carry "$R" 2>&1); RC=$?
ok "carry needs no jq" '[ $RC = 0 ] && grep -qx "carry: CLAUDE.md" <<<"$OUT"'

# SCENARIO: something else is uncommitted too
fresh; level; run files "$R"; echo more >> "$R/README.md"; before=$(state); run carry "$R"
ok "setup files plus any other change → refused, naming the other path, nothing carried" 'refused && [ "$OUT" = "other: README.md (not a setup file)" ]'
ok "and nothing is committed or changed" '[ "$(state)" = "$before" ]'

for p in docs/CLAUDE.md CLAUDE.local.md .claude/settings.local.json .claude/commands/x.md .claude/memory.md CONVENTIONS.md.bak sub/.gitignore .claude/scratch.txt; do
  fresh; level; put "$p" x; run carry "$R"
  ok "$p is not a setup file" 'refused && grep -qxF "other: $p (not a setup file)" <<<"$OUT"'
done
fresh; level; git init -q "$R/.claude/memory/nested"
git -C "$R/.claude/memory/nested" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m n; run carry "$R"
ok "a nested repository under .claude/memory/ → refused" 'refused && [ "$OUT" = "other: .claude/memory/nested/ (not a setup file)" ]'

fresh; level; git -C "$R" config status.showUntrackedFiles no; put CLAUDE.md c; put new.txt x; run carry "$R"
ok "an untracked file is seen even where the clone hides untracked files from status" 'refused && grep -qxF "other: new.txt (not a setup file)" <<<"$OUT"'
fresh; level; put new.txt x; git -C "$R" add new.txt; run carry "$R"
ok "a staged other file → refused" 'refused && grep -qxF "other: new.txt (not a setup file)" <<<"$OUT"'
fresh; level; rm "$R/README.md"; run carry "$R"
ok "a deleted other file → refused" 'refused && grep -qxF "other: README.md (not a setup file)" <<<"$OUT"'
fresh; level; git -C "$R" mv README.md REVIEW.md; run carry "$R"
ok "another file renamed onto a setup file's name → refused, naming the file it was" 'refused && grep -qxF "other: README.md (not a setup file)" <<<"$OUT"'

fresh; tracked CLAUDE.md; git -C "$R" switch -qc side; put CLAUDE.md side; commit side; git -C "$R" switch -q main; put CLAUDE.md ours; commit ours; level
git -C "$R" merge -q side >/dev/null 2>&1; run carry "$R"
ok "an unmerged setup file → refused" 'refused && grep -qxF "other: CLAUDE.md (unmerged)" <<<"$OUT"'
fresh; level; git -C "$R" switch -qc side; put CONVENTIONS.md side; commit side; git -C "$R" switch -q main; put CONVENTIONS.md ours; commit ours; level
git -C "$R" merge -q side >/dev/null 2>&1; run carry "$R"
ok "a setup file added on both sides → refused as unmerged" 'refused && [ "$OUT" = "other: CONVENTIONS.md (unmerged)" ]'
fresh; tracked CLAUDE.md; git -C "$R" switch -qc side; git -C "$R" mv CLAUDE.md REVIEW.md; commit side; git -C "$R" switch -q main; git -C "$R" mv CLAUDE.md CONVENTIONS.md; commit ours; level
git -C "$R" merge -q side >/dev/null 2>&1; run carry "$R"
ok "a setup file deleted on both sides → refused as unmerged" 'refused && grep -qxF "other: CLAUDE.md (unmerged)" <<<"$OUT"'

undone() { refused && [ "$OUT" = "other: $1 (a staged change is undone on disk)" ]; }
fresh; tracked CLAUDE.md; git -C "$R" rm -q --cached CLAUDE.md; run carry "$R"
ok "a staged deletion of a file still on disk → refused" 'undone CLAUDE.md'
fresh; tracked CLAUDE.md; put CLAUDE.md two; git -C "$R" add CLAUDE.md; put CLAUDE.md one; run carry "$R"
ok "a staged change put back on disk → refused" 'undone CLAUDE.md'
fresh; level; put CONVENTIONS.md c; git -C "$R" add CONVENTIONS.md; rm "$R/CONVENTIONS.md"; run carry "$R"
ok "a staged addition removed from disk → refused" 'undone CONVENTIONS.md'

# SCENARIO: upstream changed a setup file
fresh; tracked CLAUDE.md; upstream put CLAUDE.md theirs; put CLAUDE.md ours; before=$(state); run carry "$R"
ok "origin/main changed an uncommitted setup file → refused, naming it and why" 'refused && [ "$OUT" = "upstream: CLAUDE.md (origin/main has changed it)" ]'
ok "and nothing is committed or changed" '[ "$(state)" = "$before" ]'
fresh; level; upstream put CONVENTIONS.md theirs; put CONVENTIONS.md ours; run carry "$R"
ok "origin/main added a file that is untracked here → refused" 'refused && grep -qxF "upstream: CONVENTIONS.md (origin/main has changed it)" <<<"$OUT"'
fresh; tracked REVIEW.md; upstream rm "$R/REVIEW.md"; put REVIEW.md ours; run carry "$R"
ok "origin/main deleted a file changed here → refused" 'refused && grep -qxF "upstream: REVIEW.md (origin/main has changed it)" <<<"$OUT"'
fresh; tracked CLAUDE.md .gitignore; upstream eval 'put CLAUDE.md theirs; put .gitignore theirs'; put CLAUDE.md ours; put .gitignore ours; put x.txt x; run carry "$R"
ok "every file in the way is named, each with its reason" 'refused && [ "$(grep -c "^upstream: " <<<"$OUT")" = 2 ] && grep -qxF "other: x.txt (not a setup file)" <<<"$OUT"'
fresh; tracked CLAUDE.md REVIEW.md; upstream eval 'put REVIEW.md theirs; put README.md theirs'; put CLAUDE.md ours; run carry "$R"
ok "origin/main changed only files that are not uncommitted here → carried" '[ $RC = 0 ] && [ "$OUT" = "$(echo "carry: CLAUDE.md"; echo "$UPDATE")" ]'

fresh; put CLAUDE.md c; run carry "$R"
ok "no origin/main to compare with → error, nothing carried" 'refused && grep -q "^error: .*origin/main" <<<"$OUT"'
fresh; level; echo junk > "$R/.git/index"; run carry "$R"
ok "git status failing → error, never clean" 'refused && grep -q "^error: " <<<"$OUT"'
fresh; run carry --install-plugins "$R"; ok "--install-plugins belongs to files alone → usage" '[ $RC = 2 ]'

echo "modes that are gone:"
fresh; run labels "$R"
ok "labels — init lists the tracker's states and creates none — is a usage error" '[ $RC = 2 ]'
fresh; before=$(snapshot); run files --git-ignore "$R"
ok "files --git-ignore — nothing keeps the setup out of git — is a usage error, nothing changed" '[ $RC = 2 ] && [ "$(snapshot)" = "$before" ] && [ -z "$(excluded)" ]'

echo "no host:"
ok "no case called gh" '[ ! -e "$SB/gh-log" ]'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
