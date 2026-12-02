#!/usr/bin/env bash
# PreToolUse/Bash: three commands, in one exact form each, get a stronger token than the base
# one every agent holds (hooks/session.sh, hooks/lib/github-tokens.sh).
#
#   the coordinator   gh pr merge <N> --squash --match-head-commit <40-hex SHA>
#   the coordinator   gh release create <tag> --verify-tag --notes-from-tag --title '<title>'
#                       only when the profile's approval.release is exactly "agent" or "human"
#   the pr-reviewer   gh api [-X POST] repos/<owner>/<repo>/statuses/<40-hex SHA>
#                       -f state=… -f context=<review status> [-f description='…'] [-f target_url=…]
#
# On GitLab (`forge: gitlab`) the pr-reviewer has one form, the review status, and the merge
# has none yet:
#
#   the pr-reviewer   glab api -X POST projects/<this project's path, `/` as %2F>/statuses/<40-hex SHA>
#                       -f state=(success|failed) -f name=<review status> [-f description='…'] [-f target_url=…]
#
# The path is the profile's own project, read from its remote, never `:id` (which glab resolves
# against whichever remote it prefers, measured) and never another project of the human's: the
# token this form is given writes as the human. What GitLab says of who wrote a status is read
# back by bin/ola-workflow-review-status.
#
# The release runs with the merge token (Contents: write): no token is added. The tag is
# verified to exist, the notes are the annotated tag's, and nothing else is accepted — no
# --target, no --draft, no attached file, no --notes-file, which would publish a file the
# coordinator names.
#
# The forms of a forge are tried only in a project whose `forge` is that forge (github is the
# default). The command is rewritten to run through hooks/lib/with-token.sh, which is told the
# forge, and allowed.
# Everything else passes through untouched, as if this hook did not exist: no rewrite, no
# decision, the human's permission rules apply as they are written. That matters, because a
# rewritten command is the one those rules are matched against (measured), so rewriting
# every command would turn every allowlisted one into a question.
#
# This hook never refuses, and nothing depends on it reading a command right. A form it
# does not recognise — a pipe, a `;`, a substitution, `--admin`, a short SHA, another
# role — runs with the base token, and GitHub answers 403. A mistake here costs a merge
# that has to be retried in the right form, never a merge that should not have happened.
# Which is why the forms are recognised by one regular expression each, over a character
# set with no shell metacharacter in it, and why "allow" is safe to answer: what is allowed
# is exactly one simple command, with nothing around it.
set -uo pipefail

SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
input=$(cat)

# Diagnostic tap used by scripts/spike/agent-identity.sh to see the raw payload.
if [ -n "${OLA_WORKFLOW_PROBE_LOG:-}" ]; then
  printf '%s\n' "$input" >>"$OLA_WORKFLOW_PROBE_LOG" 2>/dev/null || true
fi

# Without jq nothing is elevated, which is the safe direction: the command runs with the
# base token.
command -v jq >/dev/null 2>&1 || exit 0
field() { printf '%s' "$input" | jq -r "$1 // empty" 2>/dev/null; }

command_line=$(field '.tool_input.command')
[ -n "$command_line" ] || exit 0
# One line, or it is not one of the forms.
case $command_line in
  *$'\n'*|*$'\r'*) exit 0 ;;
esac

# Only this plugin's agents. A role name is what follows the plugin prefix, and another
# plugin's `coordinator` is not ours.
agent_type=$(field '.agent_type')
case $agent_type in
  ola-workflow:*) role=${agent_type##*:} ;;
  *) exit 0 ;;
esac

SHA='[0-9a-f]{40}'
MERGE_FORM="^gh pr merge [0-9]+ --squash --match-head-commit $SHA\$"
RELEASE_FORM="^gh release create [A-Za-z0-9][A-Za-z0-9._-]* --verify-tag --notes-from-tag --title '[^']*'\$"

# The prefilter: a role, and the first words of a forge's tool for that role. It reads no
# profile, so it does not say whose form this is: the project's forge decides that, below.
candidate=""
case $role in
  coordinator)
    case $command_line in "gh pr merge "*|"glab mr merge "*|"gh release create "*) candidate=1 ;; esac ;;
  pr-reviewer)
    case $command_line in "gh api "*|"glab api "*) candidate=1 ;; esac ;;
esac
# Cheap so far: nothing above read the profile, and almost every command stops here.
[ -n "$candidate" ] || exit 0

# shellcheck source=hooks/lib/profile.sh
. "$SELF_DIR/lib/profile.sh"
cwd=$(field '.cwd')
[ -n "$cwd" ] || cwd=$(pwd)
ola_profile_path "$cwd" >/dev/null 2>&1 || exit 0
[ "$(ola_profile_mode "$cwd" 2>/dev/null)" = integrated ] || exit 0
[ "$(ola_profile_get github_tokens "$cwd" "" keychain 2>/dev/null)" = off ] && exit 0

# Only the forms of the project's forge are tried. A form of the other forge is not elevated:
# it runs with the base token, and the forge answers. The forge is one of two literals from
# here on: the rewritten command is given the literal, never the profile's text.
forge=$(ola_profile_get forge "$cwd" "" github 2>/dev/null)
kind=""
case $forge in
  gitlab)
    forge=gitlab
    case $role in
      pr-reviewer)
        [[ $command_line == "glab api "*statuses/* ]] && kind=review ;;
    esac ;;
  github)
    forge=github
    case $role in
      coordinator)
        if [[ $command_line =~ $MERGE_FORM ]]; then
          kind=merge
        elif [[ $command_line =~ $RELEASE_FORM ]]; then
          # Only a profile that says so: approval.release is exactly the string "agent" or
          # "human", read by jq's own truth (`get` would unpack ["agent"] and strip a newline).
          # Absent, null, another value, a profile that is no object: not elevated.
          file=$(ola_profile_path "$cwd" 2>/dev/null) || exit 0
          approval=$(jq -r -n "$OLA_PROFILE_GATE
            | if (.approval | type) == \"object\" and (.approval.release == \"agent\" or .approval.release == \"human\")
              then \"yes\" else \"no\" end" "$file" 2>/dev/null)
          [ "$approval" = yes ] && kind=release
        fi ;;
      pr-reviewer)
        [[ $command_line == "gh api "*statuses/* ]] && kind=review ;;
    esac ;;
esac
[ -n "$kind" ] || exit 0

if [ "$kind" = review ]; then
  # The context is the profile's review status, and only a plain name is accepted: it goes
  # into the expression below, and a name with a regex or shell metacharacter in it is not
  # elevated at all rather than escaped. `.` is the one ERE metacharacter the set lets
  # through, and it is escaped.
  context=$(ola_profile_get merge.review_status "$cwd" "" agent-review 2>/dev/null)
  case $context in
    ''|*[!A-Za-z0-9._/-]*) exit 0 ;;
  esac
  context_re=${context//./\\.}
  q="'"
  # A description in single quotes may hold anything but a single quote; in double quotes,
  # nothing the shell would expand. A URL is unquoted and holds no metacharacter.
  description="description=(${q}[^${q}]*${q}|\"[^\"\$\`\\\\]*\")"
  url="target_url=https://[A-Za-z0-9/._~:%#=+@-]+"
  if [ "$forge" = gitlab ]; then
    # The one project is this one: its path from the remote, put in the expression only when it
    # is made of plain components (hooks/lib/gitlab-tokens.sh), `.` escaped as in the name.
    # shellcheck source=hooks/lib/gitlab-tokens.sh
    . "$SELF_DIR/lib/gitlab-tokens.sh"
    gl_id=$(ola_gitlab_id "$cwd" 2>/dev/null) || exit 0
    gl_path=$(ola_gitlab_project_path "$gl_id" 2>/dev/null) || exit 0
    gl_path_re=${gl_path//./\\.}
    fields="-f (state=(success|failed)|name=$context_re|$description|$url)"
    status_form="^glab api -X POST projects/$gl_path_re/statuses/$SHA( $fields)+\$"
    has_name=" -f name=$context_re( |\$)"
  else
    repo='repos/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|\{owner\}/\{repo\})'
    fields="-f (state=(success|failure|error|pending)|context=$context_re|$description|$url)"
    status_form="^gh api (-X POST |--method POST )?$repo/statuses/$SHA( $fields)+\$"
    has_name=" -f context=$context_re( |\$)"
  fi
  # The form says which fields may appear, not that the two which matter do.
  has_state=' -f state='
  [[ $command_line =~ $status_form ]] || exit 0
  [[ $command_line =~ $has_state ]] || exit 0
  [[ $command_line =~ $has_name ]] || exit 0
fi

# A release is run with the merge token: the kind says what the command is, the token is
# the one that may write contents.
token=$kind
[ "$kind" = release ] && token=merge
rewritten="bash $(printf '%q' "$SELF_DIR/lib/with-token.sh") $(printf '%q' "$forge") $token $command_line"
reason="ola-workflow: the $role runs this with the $kind token"
[ "$kind" = release ] && reason="ola-workflow: the $role publishes this release with the $token token"
printf '%s' "$input" | jq -c --arg c "$rewritten" --arg r "$reason" '
  {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow",
                        permissionDecisionReason: $r,
                        updatedInput: (.tool_input + {command: $c})}}'
