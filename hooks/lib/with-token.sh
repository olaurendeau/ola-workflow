#!/usr/bin/env bash
# with-token.sh <forge> <kind> <command…> — runs the command with that forge's token of that
# kind, in the variables that forge's tool reads: GH_TOKEN for github; GITLAB_TOKEN and
# GITLAB_HOST for gitlab.
#
# hooks/elevate.sh puts this in front of the three commands that need more than the base
# token (the merge token serves the merge and the release). It never falls back: with no
# token it stops before running anything, because the
# command would otherwise run with whatever token the session holds and fail in a way
# that names the wrong cause. A forge it does not know stops it the same way: nothing runs,
# and nothing is exported.
#
# On github the token is the one of the owner of the project the command runs in (the
# owner's key first, then the one with no owner, hooks/lib/github-tokens.sh); with no owner
# readable, the one with no owner alone.
#
# On gitlab the token is read for the host of the project the command runs in, going up from
# the project to the host (hooks/lib/gitlab-tokens.sh), and GITLAB_HOST is set to that host
# in the same breath: the human's token goes to the host it was read for, and nowhere else.
set -uo pipefail

SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

[ $# -ge 3 ] || { echo "usage: with-token.sh <forge> <kind> <command…>" >&2; exit 2; }
forge=$1 kind=$2
shift 2

case $forge in
  github)
    # shellcheck source=hooks/lib/profile.sh
    . "$SELF_DIR/profile.sh"
    # shellcheck source=hooks/lib/github-tokens.sh
    . "$SELF_DIR/github-tokens.sh"
    # The owner of the project the command runs in; none when the remote names none.
    owner=""
    read -r owner _ <<EOF_OWNER || owner=""
$(ola_github_owner_repo "$PWD" 2>/dev/null)
EOF_OWNER
    if ! token=$(ola_github_token_read "$kind" "$owner"); then
      if [ -n "$owner" ]; then
        echo "ola-workflow: there is no '$kind' token in the keychain for $owner, so this command was not run. The human runs: ola-workflow-tokens setup --owner $owner $kind" >&2
      else
        echo "ola-workflow: there is no '$kind' token in the keychain, so this command was not run. The human runs: ola-workflow-tokens setup $kind" >&2
      fi
      exit 3
    fi
    GH_TOKEN=$token exec "$@" ;;
  gitlab)
    # shellcheck source=hooks/lib/profile.sh
    . "$SELF_DIR/profile.sh"
    # shellcheck source=hooks/lib/gitlab-tokens.sh
    . "$SELF_DIR/gitlab-tokens.sh"
    if ! id=$(ola_gitlab_id "$PWD"); then
      echo "ola-workflow: this project has no remote to read a GitLab host from, so this command was not run." >&2
      exit 3
    fi
    if ! token=$(ola_gitlab_token_read "$kind" "$id"); then
      echo "ola-workflow: there is no '$kind' token in the keychain for ${id%%/*}, so this command was not run. The human runs: ola-workflow-tokens setup $kind" >&2
      exit 3
    fi
    GITLAB_TOKEN=$token GITLAB_HOST=${id%%/*} exec "$@" ;;
  *)
    echo "ola-workflow: no token is lent for the forge '$forge', so this command was not run." >&2
    exit 2 ;;
esac
