#!/usr/bin/env bash
#
# verdict.sh — read a stage's reply: the result message of it, and the text of the verdict at the end
# of its report. Sourced by chain.sh and refresh-pr.sh; chain.sh's *HOW A STAGE'S VERDICT IS READ*
# says why it is read by position, and docs/verdict-schema.md what is tolerated around it.
# chain.tests.sh is its matrix.

# result_message <reply> — the result message of what `claude -p --output-format json --verbose`
# printed, which is the whole session as one array. Anything else — a single object, text that is not
# JSON, an array with no result in it — is printed as it came, for the caller to judge.
result_message() {
  # Held back until jq succeeds: it prints the result before it fails on text after the array.
  local result
  if result=$(jq -c -e 'if type == "array" then map(objects | select(.type == "result")) | last // error("no result")
    else error("not a session") end' 2>/dev/null <<<"$1"); then
    printf '%s\n' "$result"
  else
    printf '%s\n' "$1"
  fi
}

# One leading markdown marker, with its whitespace. `-`, `*` and `+` count as a bullet only when
# whitespace follows, so the `**` opening a bold verdict is not read as one and left half-stripped.
VERDICT_MARKER='^(#+[[:space:]]+|>[[:space:]]*|[-+*][[:space:]]+|[0-9]+[.)][[:space:]]+)'
# A run of emphasis characters opening the verdict line.
VERDICT_EMPHASIS='^([*_`]+)'
# A code fence, after up to three spaces of indent. The opening fence may carry an info string
# (```json); the closing one carries nothing.
FENCE_OPEN='^ {0,3}(`{3,}|~{3,})[[:space:]]*[[:alnum:]_-]*[[:space:]]*$'
FENCE_CLOSE='^ {0,3}(`{3,}|~{3,})[[:space:]]*$'

# read_verdict <report> — the text that ends the report, left in $STAGE_VERDICT: the final
# non-blank line with its decoration stripped, or the body of the fenced block that closes the
# report. Empty when the report has no non-blank line at all, or ends on a closing fence nothing
# opened — no verdict, like any other unreadable ending. Whether the text IS a verdict is decided
# by the caller (chain.sh's stage_verdict, refresh-pr.sh's read_agent_verdict); this only chooses
# which text is read.
read_verdict() {
  local -a lines=()
  local l n i line open
  # The carriage-return strip is belt-and-braces rather than load-bearing — `[[:space:]]` already
  # covers \r in the blank test below and in the trailing-space strip — but it keeps the \r off the
  # verdict at the point the lines are read, where it is easiest to see.
  while IFS= read -r l || [ -n "$l" ]; do
    lines+=("${l%$'\r'}")
  done <<<"$1"
  n=${#lines[@]}
  while [ "$n" -gt 0 ] && [[ ! ${lines[n-1]} =~ [^[:space:]] ]]; do n=$((n-1)); done
  STAGE_VERDICT=''
  [ "$n" -gt 0 ] || return 0
  if [[ ${lines[n-1]} =~ $FENCE_CLOSE ]]; then
    # The fence that closes the report. Its whole body is the verdict, so a block holding more than
    # the one object is unreadable rather than read for the last line in it.
    for ((i = n - 2; i >= 0; i--)); do
      if [[ ${lines[i]} =~ $FENCE_OPEN ]]; then
        STAGE_VERDICT=$(printf '%s\n' "${lines[@]:i+1:n-i-2}")
        return 0
      fi
    done
    return 0
  fi
  # Up to three leading spaces only: four, or a tab, is markdown's indented code block, and a
  # quotation that can be indented into position is a quotation that can fake being the verdict.
  line=$(sed -E -e 's/^ {0,3}//' -e "s/$VERDICT_MARKER//" -e 's/[[:space:]]+$//' <<<"${lines[n-1]}")
  if [[ $line =~ $VERDICT_EMPHASIS ]]; then
    open=${BASH_REMATCH[1]}
    line=${line#"$open"}
    # The closing run is stripped only when the same run closes the line that it opened. The
    # object's own last character is always its closing brace, so a reason ending in a backtick
    # is inside the object and never confused with the wrapper.
    line=${line%"$open"}
    # The marker strip above ran before the emphasis run was removed, so re-strip the space a
    # shape like `** {…}**` leaves behind — otherwise the line is unreadable and the stage's own
    # reason is lost with it.
    line=${line#"${line%%[![:space:]]*}"}
  fi
  # The indent rule above is only a rule if the leftover whitespace is not forgiven here: jq reads
  # an object past any amount of leading whitespace, so a four-space indent would otherwise pass.
  case $line in '{'*) STAGE_VERDICT=$line ;; esac
}
