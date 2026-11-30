# Where the GitHub tokens of each role live, and how they are read. Sourced, never run.
#
# GitHub enforces the roles here, not a reading of the command line. Every agent works with
# the **base** token, which can neither merge nor write a commit status: GitHub refuses
# both with a 403, however the command is spelled — `gh`, `gh api`, an alias, `eval`, a
# script. Three commands, in one exact form each, get a stronger token (hooks/elevate.sh):
#
#   merge   the coordinator's `gh pr merge`        Contents: write
#           and its `gh release create`, when approval.release lets it: the same token
#   review  the pr-reviewer's review status        Commit statuses: write
#
# When anything goes wrong, nobody gains a right, they lose one: a form the hook does not
# recognise runs with the base token and gets a 403. The guard this replaces had to read
# every spelling of every shell to stop the same commands, and each missed spelling let a
# merge through.
#
# The tokens are fine-grained PATs, kept in the macOS keychain under one account, one
# service per kind and per owner of the project (the one with no owner, from before, is the
# fallback). They are never written to a file and never put in the text of a command.

# shellcheck disable=SC2034
#   Read by the files that source this one.
OLA_TOKEN_ACCOUNT=ola-workflow
# shellcheck disable=SC2034
OLA_TOKEN_KINDS="base merge review"

# What each token may do, as the query string GitHub's creation form accepts. The single
# source: the setup command builds its URLs from it and the README copies it.
ola_token_permissions() { # ola_token_permissions <kind>
  case $1 in
    base)   echo 'metadata=read&contents=read&pull_requests=write&issues=write&statuses=read&actions=read' ;;
    merge)  echo 'metadata=read&contents=write&pull_requests=write' ;;
    review) echo 'metadata=read&statuses=write' ;;
    *) return 1 ;;
  esac
}

# ola_token_service <kind> [owner] → the keychain service. With no owner it is the one every
# token had before there was one per owner (and the one GitLab still uses); with one,
# `ola-workflow-<kind>-<owner>`. The owner is a validated GitHub name (ola_github_owner_ok),
# in lower case: nothing else goes into a service name.
ola_token_service() {
  if [ -n "${2:-}" ]; then printf 'ola-workflow-%s-%s' "$1" "$2"; else printf 'ola-workflow-%s' "$1"; fi
}

# ola_github_owner_ok <owner> → 0 when it is a GitHub owner name.
ola_github_owner_ok() {
  case $1 in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
  return 0
}

# ola_github_owner_repo [dir] → `<owner> <repo>` on one line, the owner in lower case, or 1.
# Read from the profile's identity (host/owner/repo; needs hooks/lib/profile.sh): exactly
# three segments, so a local path or a GitLab subgroup has no owner. The host is not checked:
# an ssh alias keeps its owner. Both names come from a remote, and the owner ends up in a
# keychain service and in a line that is sourced, so each is checked here, not by a caller.
ola_github_owner_repo() {
  local id rest owner repo
  id=$(ola_profile_id "${1:-$PWD}") || return 1
  case $id in */*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*/*) ;; *) return 1 ;; esac
  rest=${id#*/}
  owner=$(printf '%s' "${rest%%/*}" | tr '[:upper:]' '[:lower:]')
  repo=${rest#*/}
  ola_github_owner_ok "$owner" || return 1
  case $repo in ''|.|..|*/*) return 1 ;; esac
  printf '%s %s\n' "$owner" "$repo"
}

# ola_token_read <kind> [account] → the token on stdout, or 1 when there is none. The account
# is the keychain's and defaults to ola-workflow. An empty answer is
# a missing token: `GH_TOKEN=` empty makes gh fall back to the human's own login, which
# is the one outcome this file exists to prevent.
ola_token_read() {
  local token
  command -v security >/dev/null 2>&1 || return 1
  token=$(security find-generic-password -s "$(ola_token_service "$1")" \
            -a "${2:-$OLA_TOKEN_ACCOUNT}" -w 2>/dev/null) || return 1
  [ -n "$token" ] || return 1
  printf '%s' "$token"
}

# ola_github_token_which <kind> [owner] → the service that holds the token, on stdout, or 1:
# the owner's first, then the one with no owner. A token that is empty is a missing one, as
# in ola_token_read, and the search goes on; with no owner only the one with no owner is asked.
ola_github_token_which() {
  local service
  command -v security >/dev/null 2>&1 || return 1
  for service in ${2:+"$(ola_token_service "$1" "$2")"} "$(ola_token_service "$1")"; do
    [ -n "$(security find-generic-password -s "$service" -a "$OLA_TOKEN_ACCOUNT" -w 2>/dev/null)" ] || continue
    printf '%s' "$service"
    return 0
  done
  return 1
}

# ola_github_token_read <kind> [owner] → the token, searched in the same order, or 1. Never
# an empty one: GH_TOKEN= empty makes gh fall back to the human's own login.
ola_github_token_read() {
  local service token
  service=$(ola_github_token_which "$1" "${2:-}") || return 1
  token=$(security find-generic-password -s "$service" -a "$OLA_TOKEN_ACCOUNT" -w 2>/dev/null) || return 1
  [ -n "$token" ] || return 1
  printf '%s' "$token"
}

# ola_github_token_exact <kind> [owner] → the token kept in that one service, or 1: no
# fallback, so that a command that reports on the keys can say which one is missing. Never an
# empty one. With no owner, the service with no owner.
ola_github_token_exact() {
  local token
  command -v security >/dev/null 2>&1 || return 1
  token=$(security find-generic-password -s "$(ola_token_service "$1" "${2:-}")" \
            -a "$OLA_TOKEN_ACCOUNT" -w 2>/dev/null) || return 1
  [ -n "$token" ] || return 1
  printf '%s' "$token"
}

# The line the SessionStart hook writes to CLAUDE_ENV_FILE, which Claude Code sources
# before each Bash command, subagents included (measured on 2.1.302). It looks the token up
# each time rather than writing it into the file, so the secret stays in the keychain.
# With no token it exports a value GitHub rejects (401), never an empty one.
#
# With an owner (already validated by the caller, ola_github_owner_repo) the line asks for
# the owner's service, then for the one with no owner, and exports the first token that is
# not empty. The owner is written in the line, the secret is not. The loop runs in a command
# substitution so that its variables are not left in the session. With no owner the line is,
# byte for byte, the one there was before there were owners.
# shellcheck disable=SC2016
#   The $ are for the shell that sources the line, not for this one.
ola_token_env_line() {
  local owner=${1:-}
  if [ -z "$owner" ]; then
    printf 'export GH_TOKEN="$(security find-generic-password -s %s -a %s -w 2>/dev/null)"; ' \
      "$(ola_token_service base)" "$OLA_TOKEN_ACCOUNT"
  else
    printf 'export GH_TOKEN="$(for s in %q %q; do t=$(security find-generic-password -s "$s" -a %q -w 2>/dev/null) && [ -n "$t" ] && { printf %%s "$t"; break; }; done)"; ' \
      "$(ola_token_service base "$owner")" "$(ola_token_service base)" "$OLA_TOKEN_ACCOUNT"
  fi
  printf '[ -n "$GH_TOKEN" ] || export GH_TOKEN=ola-workflow-has-no-base-token\n'
}
