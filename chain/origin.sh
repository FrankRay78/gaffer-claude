#!/usr/bin/env bash
#
# origin.sh — which GitHub repository the clone's origin names. Sourced by stack.sh, chain.sh and
# chain-next.sh, so the three agree on every origin URL; each matrix holds a case of its own for it.

# origin_named — sets ORIGIN_URL to origin's URL, trailing slash dropped, and ORIGIN_NAMED to the
# repository it names as <owner>/<repo>, spelled as the URL spells it and not necessarily as GitHub
# does now. Returns 1 where the clone has no origin, and 2 where the URL is not a GitHub one, for
# the caller to word as it must. Called directly, never in a command substitution, which would
# lose both variables.
#
# An SSH host alias (`git@github-work:o/r`) stands for the host ssh's config gives it, as gh reads
# it. An http(s) URL has no alias to look up.
origin_named() {
  local url host path
  ORIGIN_URL= ORIGIN_NAMED=
  url=$(git remote get-url origin 2>/dev/null) || return 1
  ORIGIN_URL=${url%/}
  url=$ORIGIN_URL
  if [[ $url != http://* && $url != https://* ]] \
      && [[ $url =~ ^(ssh://)?([^/@]+@)?([^/:]+)([:/].+)$ ]]; then
    host=${BASH_REMATCH[3]} path=${BASH_REMATCH[4]}
    [[ $(ssh -G "$host" 2>/dev/null </dev/null | sed -n 's/^hostname //p') =~ ^(ssh\.)?github\.com$ ]] \
      && url="github.com$path"
  fi
  [[ $url =~ github\.com(:[0-9]+)?[:/]([^/]+)/([^/]+)$ ]] || return 2
  ORIGIN_NAMED="${BASH_REMATCH[2]}/${BASH_REMATCH[3]%.git}"
}
