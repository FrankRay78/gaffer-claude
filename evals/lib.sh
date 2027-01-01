# lib.sh — what the eval's scripts share. Sourced, never run; the matrices of the scripts that
# source it cover it.
#
# EVAL_DATA, the folder holding cases/, results/, matches/ and REPORT.md, is this one unless the
# environment names another.

EVAL_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EVAL_DATA="${EVAL_DATA:-$EVAL_HOME}"
# The model that matches findings to problems, unless --match-model names another.
MATCH_MODEL=claude-sonnet-5-6
NAME_PATTERN='^[a-z0-9][a-z0-9-]*$'

die() { echo "eval: $*" >&2; exit 1; }

# pinned_model <name> — whether the name is one model version that can never move. A dated ID is; so
# is a dateless one from 4.6 on, while the older dateless names follow the latest snapshot.
pinned_model() {
  local base=${1%'[1m]'}
  [[ $base =~ ^claude-[a-z0-9-]+-[0-9]{8}$ ]] && return 0
  [[ $base =~ ^claude-[a-z]+-([0-9]{1,2})(-([0-9]{1,2}))?$ ]] || return 1
  local major=$((10#${BASH_REMATCH[1]})) minor=${BASH_REMATCH[3]}
  [ "$major" -ge 5 ] && return 0
  [ "$major" = 4 ] && [ -n "$minor" ] && [ "$((10#$minor))" -ge 6 ]
}

require_pinned() {
  pinned_model "$1" || die "'$1' is not an exact model version: a name that can move to a newer model would record results under a label that no longer says what ran. Give the full ID, such as claude-sonnet-5-5."
}

# parse_setting <review>:<model>:<effort> — sets S_REVIEW, S_MODEL and S_EFFORT, or stops.
parse_setting() {
  S_REVIEW=${1%%:*}
  S_EFFORT=${1##*:}
  S_MODEL=${1#*:}
  S_MODEL=${S_MODEL%:*}
  case "$S_REVIEW" in pre-review|pr-review) ;; *) die "setting '$1': the review is pre-review or pr-review" ;; esac
  case "$S_EFFORT" in low|medium|high|xhigh|max) ;; *) die "setting '$1': the effort is one of low, medium, high, xhigh, max" ;; esac
  require_pinned "$S_MODEL"
}

case_file() { echo "$EVAL_DATA/cases/$1/case.json"; }

# require_case <id> — the test pull request is there and whole, or stop.
require_case() {
  [[ $1 =~ $NAME_PATTERN ]] || die "'$1' is not a test pull request's name: lower case letters, digits and hyphens"
  local f
  f=$(case_file "$1")
  [ -f "$f" ] || die "there is no test pull request '$1' ($f)"
  jq -e --arg p "$NAME_PATTERN" '
    (.repo | type == "string" and test("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$"))
    and (.pr | type == "number")
    and all(.commit, .base; type == "string" and test("^[0-9a-f]{40}$"))
    and all(.title, .body, .author, .baseRefName, .headRefName; type == "string")
    and ((.issues // []) | type == "array")
    and all(.planted // [] | .[]; (.id | type == "string" and test($p)) and (.description | type == "string"))' \
    "$f" >/dev/null 2>&1 || die "$f is not a whole test pull request (docs/evals.md says what one holds)"
}

# write_json <file> <json> — replace the file, never leaving half of one.
write_json() {
  # jq takes empty input and exits 0, which would empty the file.
  [ -n "$2" ] || return 1
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" | jq . > "$1.tmp" && mv "$1.tmp" "$1"
}

new_id() {
  local h
  h=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  printf '%s-%s-4%s-%x%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" $(( (16#${h:16:1} & 3) | 8 )) "${h:17:3}" "${h:20:12}"
}
