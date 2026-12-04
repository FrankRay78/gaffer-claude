#!/usr/bin/env bash
#
# pr-cost-footer.sh — add rows to the cost footer at the end of a pull request's description: one
# row per run, each showing the tokens and API cost the run's `claude` result reported, and a Total
# row under them.
#
# pr-record.sh renders a closed pull request's cost footer with this script's table, and a
# repository's own workflow may add rows by calling it. It reads and extends footers an earlier
# copy of this script wrote in the same format.
#
# NAMES ARE THE CALLER'S. A row is added under the name it is given (`--row`), or as the next of a
# numbered series (`--series Review` adds `Review 3` after `Review 2`), and a row is never replaced:
# a repeated name is a second row.
#
# WHAT IT NEVER TOUCHES. Everything above the footer is the author's, and is written back unchanged
# bar trailing blank lines and carriage returns, and a closing line for a code fence it left open. Everything from the footer down belongs to this
# script and is regenerated, which is what keeps a description from collecting two footers.
#
# UNKNOWN IS A REAL ANSWER. A result file whose shape this script does not recognise, that cannot be
# read, that carries no result message or no figures, gives a row whose cells say `unknown`, and a
# Total marked `+ unknown`.
#
# Prerequisites: jq on PATH, and, except under --print, which reads no pull request and writes
# nothing, gh signed in with permission to edit the pull request. The repository is read from the
# pull request's URL alone, never from GH_REPO or the current directory. Tests:
# pr-cost-footer.tests.sh beside this file.
#
#   Usage:  pr-cost-footer.sh (<pull-request-url> | --print) <row>...
#           <row>: --row <name> <result-file> | --series <prefix> <result-file>

set -euo pipefail

# The footer's own marker. It sits above the horizontal rule rather than below it so the split
# point is a line that renders as nothing, leaving the rendered description ending in the rule
# and the table.
MARKER='<!-- pr-cost-footer -->'
PR_URL='^https://github\.com/([^/[:space:]]+/[^/[:space:]]+)/pull/([0-9]+)$'

usage() {
  echo "usage: pr-cost-footer.sh (<pull-request-url> | --print) <row>..." >&2
  echo "  <row>: --row <name> <result-file> | --series <prefix> <result-file>" >&2
  echo "  <result-file>: a claude result, as --output-format json or the claude-code-action execution file writes it" >&2
  echo "  --print: print the table these rows alone make, and write nothing" >&2
}
refuse() { echo "pr-cost-footer: $1" >&2; usage; exit 1; }
say() { echo "pr-cost-footer: $*"; }
die() { echo "pr-cost-footer: $*" >&2; exit 1; }

trim() {
  local s=$1
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# A name must come back out of the table as itself. A `|` or a line break would split the row, a
# name the table already uses for its heading, separator or Total would be skipped as one when the
# footer is next read, and surrounding whitespace is trimmed on reading.
check_name() {
  local name=$1
  [ -n "$name" ] || refuse "a row needs a name"
  case "$name" in *'|'* | *$'\n'* | *$'\r'*) refuse "a row name may not hold '|' or a line break: '$name'" ;; esac
  [ "$name" = "$(trim "$name")" ] || refuse "a row name may not start or end with whitespace: '$name'"
  case "$name" in Round | Total) refuse "'$name' is the table's own, not a row name" ;; esac
  [[ ! "$name" =~ ^:?-+:?$ ]] || refuse "'$name' would read as the table's separator, not a row name"
}

# 1234567 -> 1,234,567. A row of millions of cache-read tokens is unreadable ungrouped.
commafy() {
  local s=$1 out=''
  while [ "${#s}" -gt 3 ]; do
    out=",${s: -3}$out"
    s=${s:0:${#s}-3}
  done
  printf '%s%s' "$s" "$out"
}

fmt_tokens() {
  if [ "$1" = unknown ]; then printf 'unknown'; else commafy "$1"; fi
}

# Cost is carried in whole cents everywhere but the cell it is printed into, so that summing the
# rows is exact integer arithmetic over the figures a reader can see.
fmt_cost() {
  if [ "$1" = unknown ]; then printf 'unknown'; return; fi
  printf '$%s.%02d' "$(commafy "$(($1 / 100))")" "$(($1 % 100))"
}

# The inverse of the two above, so an earlier row is read back from the table rather than from
# state hidden in a comment that could disagree with what the table shows.
parse_tokens() {
  local v=${1//,/}
  if [[ "$v" =~ ^[0-9]+$ ]]; then printf '%s' "$v"; else printf 'unknown'; fi
}

parse_cents() {
  local v=${1//,/}
  v=${v#\$}
  if [[ "$v" =~ ^[0-9]+\.[0-9][0-9]$ ]]; then
    printf '%s' "$((10#${v%.*} * 100 + 10#${v#*.}))"
  else
    printf 'unknown'
  fi
}

# total_cell <formatter> <value…> — the Total row's cell for one column, formatted by <formatter>.
#
# The two columns are totalled separately because their gaps are independent: a run can report its
# tokens and not its cost.
total_cell() {
  local fmt=$1 sum=0 known=0 missing=0 value
  shift
  for value in "$@"; do
    # `10#` so a cell padded with a leading zero is read as decimal: bash reads `08` as octal,
    # errors inside the substitution, and the Total cell comes out blank.
    if [ "$value" = unknown ]; then missing=1; else sum=$((sum + 10#$value)); known=1; fi
  done
  if [ "$known" = 0 ]; then
    printf 'unknown'
  elif [ "$missing" = 1 ]; then
    printf '%s + unknown' "$("$fmt" "$sum")"
  else
    "$fmt" "$sum"
  fi
}

# The two halves of a description: everything before the footer is the author's, everything from
# the footer down belongs to this script and is regenerated.
#
# The footer is identified by the shape this script writes it in — the marker line, a blank line,
# then the horizontal rule — outside any fenced code block, and the last such occurrence wins. A
# description that ends inside an open fence has the fence closed after its last line, so the
# footer written below it is outside the fence, where the next write finds it.
# Matching the marker line alone would split a description that quotes it, and lose the text below.
# Each comparison is an exact line match, not a pattern, so no metacharacter in a description can
# stand in for any of the three lines.
split_body() {
  awk -v m="$MARKER" -v mode="$1" '
    {
      line[NR] = $0
      if (match($0, /^ ? ? ?(```+|~~~+)/)) {
        f = substr($0, 1, RLENGTH); sub(/^ +/, "", f); rest = substr($0, RLENGTH + 1)
        # As CommonMark has it: a backtick run followed by another backtick is inline code, not a
        # fence, and only a bare run of the same character, at least as long, closes one.
        if (fence == "") { if (!(f ~ /^`/ && rest ~ /`/)) fence = f }
        else if (substr(f, 1, 1) == substr(fence, 1, 1) && length(f) >= length(fence) && rest ~ /^[ \t]*$/) fence = ""
      }
      fenced[NR] = fence != ""
    }
    END {
      for (i = 1; i <= NR; i++)
        if (!fenced[i] && line[i] == m && line[i + 1] == "" && line[i + 2] == "---") s = i
      if (mode == "before") {
        for (i = 1; i < (s ? s : NR + 1); i++) print line[i]
        # A fence the author left open would swallow the footer written below it: no later write
        # would find it, and each would add another. It is closed here with its own run, which
        # only happens where no footer was found, since a footer is found outside any fence.
        if (!s && fence != "") print fence
      }
      else { for (i = s + 1; s && i <= NR; i++) print line[i] }
    }'
}

# read_usage <result-file> — prints "<tokens>\t<cents>", either value `unknown`.
#
# The file is one result object (`claude -p --output-format json`), or a run's whole message list
# ending in one (the claude-code-action execution file), bare, under `messages`, or one document
# per line. `modelUsage` is preferred over `usage` for tokens because it is keyed by model, and a
# run spends on several — the orchestrator plus every subagent it started — so summing its entries
# is what makes a row cover the whole run. Every token the run was charged for counts, cache reads
# and cache writes included. Cost takes the opposite precedence — the scalar `total_cost_usd`
# first, the per-model `costUSD` sum only as a fallback — because that scalar is already the run's
# own total. Cents are rounded, not truncated.
#
# `-s` so the filter runs exactly once whatever the file holds: without it an empty file gives jq
# no input, it prints nothing, and the `read` at the call site hits EOF under `set -e`.
read_usage() {
  local file=$1
  if [ ! -r "$file" ] || [ -d "$file" ]; then
    printf 'unknown\tunknown\n'
    return
  fi
  jq -s -r '
    def numsum(a): (a | map(select(type == "number"))) as $n
      | if ($n | length) == 0 then null else ($n | add) end;
    def msgs: [ .[] | if type == "array" then .[]
      elif (type == "object") and ((.messages | type) == "array") then .messages[]
      else . end ];
    (msgs | map(select((type == "object") and (.type == "result"))) | last) as $r
    | (if ($r.modelUsage | type) == "object" then $r.modelUsage else {} end) as $m
    | numsum([$m | to_entries[] | .value
        | (.inputTokens, .outputTokens, .cacheReadInputTokens, .cacheCreationInputTokens)]) as $mt
    | numsum([$r.usage.input_tokens, $r.usage.output_tokens,
              $r.usage.cache_creation_input_tokens, $r.usage.cache_read_input_tokens]) as $ut
    | (if ($r.total_cost_usd | type) == "number" then $r.total_cost_usd
       else numsum([$m | to_entries[] | .value.costUSD]) end) as $cost
    | (if $cost == null then "unknown" else (($cost * 100) | round) end) as $cents
    | "\(($mt // $ut) // "unknown")\t\($cents)"
  ' "$file" 2>/dev/null || printf 'unknown\tunknown\n'
}

# The rows: those already in the footer, then those this call adds.
row_name=()
row_tokens=()
row_cents=()

# read_rows — the rows of the footer on stdin, appended to the arrays above.
read_rows() {
  local line name tok cost tokens cents
  while IFS= read -r line; do
    case "$line" in '|'*) ;; *) continue ;; esac
    # The trailing `_` takes any cells past the third, so `cost` holds its own cell alone.
    IFS='|' read -r _ name tok cost _ <<<"$line"
    name=$(trim "$name"); tok=$(trim "$tok"); cost=$(trim "$cost")
    # The heading, the separator under it and the Total row are not rows.
    if [ -z "$name" ] || [ "$name" = Round ] || [ "$name" = Total ] \
      || [[ "$name" =~ ^:?-+:?$ ]]; then
      continue
    fi
    tokens=$(parse_tokens "$tok"); cents=$(parse_cents "$cost")
    row_name+=("$name"); row_tokens+=("$tokens"); row_cents+=("$cents")
    if { [ "$tokens" = unknown ] && [ "$tok" != unknown ]; } \
      || { [ "$cents" = unknown ] && [ "$cost" != unknown ]; }; then
      say "could not read ${name}'s figures ('$tok', '$cost') from the footer — the row now says unknown."
    fi
  done
}

# next_in_series <prefix> — `<prefix> <n>`, n one above the highest among rows named exactly that
# way, or 1. The highest rather than the count, so a gap in the numbering is never filled by a
# second row of a number already used.
next_in_series() {
  local prefix=$1 name n max=0
  for name in ${row_name[@]+"${row_name[@]}"}; do
    case "$name" in "$prefix "*) ;; *) continue ;; esac
    n=${name#"$prefix "}
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    n=$((10#$n))
    [ "$n" -le "$max" ] || max=$n
  done
  printf '%s %s' "$prefix" "$((max + 1))"
}

table() {
  local i
  printf '| Round | Tokens | API cost |\n| --- | --- | --- |\n'
  for ((i = 0; i < ${#row_name[@]}; i++)); do
    printf '| %s | %s | %s |\n' "${row_name[i]}" \
      "$(fmt_tokens "${row_tokens[i]}")" "$(fmt_cost "${row_cents[i]}")"
  done
  printf '| Total | %s | %s |\n' \
    "$(total_cell fmt_tokens "${row_tokens[@]}")" "$(total_cell fmt_cost "${row_cents[@]}")"
}

main() {
  local target=${1:-} repo='' number='' body author
  [ "$#" -ge 1 ] || refuse "no pull request was named"
  shift
  if [ "$target" != --print ]; then
    [[ "$target" =~ $PR_URL ]] || refuse "'$target' is not a pull request URL"
    repo=${BASH_REMATCH[1]}
    number=${BASH_REMATCH[2]}
  fi

  # Every argument is checked before GitHub is asked anything, so a wrong call changes nothing.
  local -a kinds=() labels=() files=()
  [ "$#" -ge 1 ] || refuse "no row was given"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --row | --series) [ "$#" -ge 3 ] || refuse "$1 needs a name and a result file" ;;
      *) refuse "unknown argument '$1'" ;;
    esac
    check_name "$2"
    kinds+=("$1"); labels+=("$2"); files+=("$3")
    shift 3
  done

  if [ -n "$number" ]; then
    local pr_json
    pr_json=$(gh pr view "$number" --repo "$repo" --json body </dev/null) \
      || die "could not read $target; its description is unchanged."
    # Stripped of CRs: GitHub returns a description saved through the web UI with CRLF line
    # endings, and every line comparison the split makes is exact.
    body=$(jq -r '.body // ""' <<<"$pr_json" | tr -d '\r') \
      || die "the description of $target was unreadable; it is unchanged."
    author=$(split_body before <<<"$body")
    read_rows < <(split_body after <<<"$body")
  fi

  local i name tokens cents first=${#row_name[@]}
  for ((i = 0; i < ${#kinds[@]}; i++)); do
    if [ "${kinds[i]}" = --series ]; then name=$(next_in_series "${labels[i]}"); else name=${labels[i]}; fi
    IFS=$'\t' read -r tokens cents < <(read_usage "${files[i]}")
    [[ "$tokens" =~ ^[0-9]+$ ]] || tokens=unknown
    [[ "$cents" =~ ^[0-9]+$ ]] || cents=unknown
    # An `unknown` row is a real answer, but it is also what a moved result file or a changed
    # result shape looks like. Saying so here puts the gap in the caller's log.
    if [ "$tokens" = unknown ] || [ "$cents" = unknown ]; then
      say "could not read ${name}'s figures from '${files[i]}' — the row says unknown."
    fi
    row_name+=("$name"); row_tokens+=("$tokens"); row_cents+=("$cents")
  done

  if [ -z "$number" ]; then
    table
    return
  fi

  local tmp
  tmp=$(mktemp)
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" EXIT
  # One blank line between the author's last line and the marker, whatever the author left:
  # command substitution has already dropped any trailing newlines, so the gap neither closes up
  # nor grows a line per write.
  {
    if [ -n "$author" ]; then printf '%s\n\n' "$author"; fi
    printf '%s\n\n---\n\n' "$MARKER"
    table
  } > "$tmp"

  gh pr edit "$number" --repo "$repo" --body-file "$tmp" >/dev/null </dev/null \
    || die "could not update the description of $target; it is unchanged, and these rows went unrecorded."
  for ((i = first; i < ${#row_name[@]}; i++)); do
    say "$target: recorded ${row_name[i]} as $(fmt_tokens "${row_tokens[i]}") tokens, $(fmt_cost "${row_cents[i]}")."
  done
}

# pr-record.sh sources this file for the table and the description's split.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
