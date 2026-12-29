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
# A form this hook does not recognise is not elevated: it runs with the base token, and GitHub
# answers 403. Nothing depends on this hook reading a command right to keep a merge from
# happening that should not: a 403 costs a retry, never a wrong merge. That is why the forms
# are recognised by one regular expression each, over a character set with no shell
# metacharacter in it, and why "allow" is safe to answer: what is allowed is exactly one
# simple command, with nothing around it.
#
# One exception, the only refusal: a command that is not the exact form but runs one of these
# commands in command position (at the start, or after `&&`, `||`, `;`, `|`, `&`, a newline
# or an opening parenthesis; an assignment or `if`, `then`, `time` in front does not hide it) is denied,
# with the exact form in the message (decision 0020). `cd x && gh pr merge …` or a merge
# piped into `tail` would otherwise leave with the base token and come back a 403 that the
# agent reads as a missing right. A mention inside quotes or a here-document (an issue body)
# is not a command and is not refused. Only where the form exists is it refused: the project
# is integrated, the tokens are on, the role owns the form, and for the release the profile
# says so. Everywhere else the command passes untouched, as above.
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
# One line, or it is not one of the forms (it may still be refused, below).
multiline=""
case $command_line in
  *$'\n'*|*$'\r'*) multiline=1 ;;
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

# The prefilter: a role, and the words of a forge's tool for that role, anywhere in the
# command. It reads no profile, so it does not say whose form this is, nor whether the words
# are a command: the project's forge decides the first, the scan below the second.
candidate=""
case $role in
  coordinator)
    case $command_line in *"gh pr merge"*|*"glab mr merge"*|*"gh release create"*) candidate=1 ;; esac ;;
  pr-reviewer)
    case $command_line in *"gh api"*|*"glab api"*) candidate=1 ;; esac ;;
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

# command_at <prefix>…: the first command, in command position, that starts with one of these
# words, printed as "<prefix>|<the rest of its line>"; nothing when there is none. Command
# position is the start, or after `&&`, `||`, `;`, `|`, `&`, a newline, `(` or a backtick,
# with assignments, `!` and `if`, `then`, `time`… in front. What is in single or double
# quotes, after a `#`, or in the body of a here-document is text, not a command; a `$(` inside
# double quotes is code again, up to its `)`. It reads
# words, it runs nothing, and a miss costs what it always cost: a 403.
command_at() {
  printf '%s\n' "$command_line" | awk -v prefixes="$(IFS='|'; printf '%s' "$*")" '
    BEGIN {
      n = split(prefixes, P, "|"); sq = sprintf("%c", 39); dq = "\""
      re = "[ \t;&|()<>`\"\\\\" sq "].*$"
      cmd = 1; q = ""; term = ""; cont = 0; assign = 0; sp = 0; depth = 0
      split("then do else elif if while until ! time exec command builtin nohup env", K, " ")
      for (k in K) KW[K[k]] = 1
    }
    {
      line = $0
      if (term != "") {
        t = line
        if (dash) sub(/^\t+/, "", t)
        if (t == term) term = ""
        next
      }
      if (q == "" && !cont) { cmd = 1; assign = 0 }
      cont = 0
      len = length(line); i = 1
      while (i <= len) {
        c = substr(line, i, 1)
        if (q == sq) { if (c == sq) q = ""; i++; continue }
        if (q == dq) {
          if (c == "\\") { i += 2; continue }
          if (c == "$" && substr(line, i + 1, 1) == "(") {
            # A command substitution inside double quotes is code again, up to its own `)`:
            # a quote in the text of a here-document in it must not close these quotes.
            sp++; SD[sp] = depth; depth = 0; q = ""; cmd = 1; assign = 0; i += 2; continue
          }
          if (c == dq) q = ""
          i++; continue
        }
        if (c == "\\") { if (i == len) cont = 1; i += 2; continue }
        if (c == " " || c == "\t") { assign = 0; i++; continue }
        if (sp > 0 && c == "(") { depth++; cmd = 1; assign = 0; i++; continue }
        if (sp > 0 && c == ")") {
          if (depth > 0) depth--
          else { depth = SD[sp]; sp--; q = dq }
          i++; continue
        }
        if (c == ";" || c == "&" || c == "|" || c == "(" || c == "`") { cmd = 1; assign = 0; i++; continue }
        if (c == sq || c == dq) { q = c; if (!assign) cmd = 0; i++; continue }
        if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t;&|(]/)) break
        if (c == "<" && substr(line, i, 3) == "<<<") { i += 3; continue }
        if (c == "<" && substr(line, i, 2) == "<<") {
          j = i + 2; dash = 0
          if (substr(line, j, 1) == "-") { dash = 1; j++ }
          while (substr(line, j, 1) == " ") j++
          w = ""
          if (substr(line, j, 1) == sq || substr(line, j, 1) == dq) {
            e = substr(line, j, 1); j++
            while (j <= len && substr(line, j, 1) != e) { w = w substr(line, j, 1); j++ }
            j++
          } else {
            while (j <= len && substr(line, j, 1) !~ /[ \t;&|<>()]/) { w = w substr(line, j, 1); j++ }
          }
          if (w != "") term = w
          i = j; continue
        }
        if (!cmd) { i++; continue }
        rest = substr(line, i)
        for (k = 1; k <= n; k++) {
          if (rest == P[k] || index(rest, P[k] " ") == 1 || index(rest, P[k] "\t") == 1) {
            print P[k] "|" rest; exit
          }
        }
        w = rest; sub(re, "", w)
        if (w == "") { cmd = 0; i++; continue }
        if (w in KW) { i += length(w); continue }
        if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { assign = 1; i += length(w); continue }
        cmd = 0; i += length(w)
      }
    }'
}

# deny <the exact form>: the command is refused, and the message says what to send instead.
# Exit 0, as every answer of this hook: the decision is in the output.
deny() {
  local reason="ola-workflow: not the exact form of a command that runs with a stronger token, so it would run with the base token and the forge would answer 403, which is not a missing right: send it alone, in its own Bash call, as exactly this, with nothing before, after or around it (no cd, no &&, no pipe, no redirection, no other flag): $1"
  jq -n -c --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

# refuse_or_pass <kind> <form>: the command is not the form of that kind. When it runs one of
# the kind's commands in command position it is refused with that form and this does not
# return; otherwise it returns 1 and the caller lets the command pass untouched.
refuse_or_pass() {
  local found
  case $1 in
    merge) found=$(command_at "gh pr merge") ;;
    release) found=$(command_at "gh release create") ;;
    review-github) found=$(command_at "gh api") ;;
    review-gitlab) found=$(command_at "glab api") ;;
  esac
  case $1 in
    review-*)
      # A read of a status is not a write: a write sets fields.
      [[ ${found#*|} == *statuses/* ]] && [[ ${found#*|} =~ (^|[[:space:]])(-f|-F|--field|--raw-field|--input)([[:space:]=]|$)|POST ]] || found="" ;;
  esac
  [ -n "$found" ] || return 1
  deny "$2"
}

# Only the forms of the project's forge are tried. A form of the other forge is not elevated:
# it runs with the base token, and the forge answers. The forge is one of two literals from
# here on: the rewritten command is given the literal, never the profile's text.
forge=$(ola_profile_get forge "$cwd" "" github 2>/dev/null)
kind=""
refusable=""
case $forge in
  gitlab)
    forge=gitlab
    case $role in
      pr-reviewer)
        [[ $command_line == *statuses/* ]] && { kind=review; refusable=review-gitlab; } ;;
    esac ;;
  github)
    forge=github
    case $role in
      coordinator)
        release_ok=""
        case $command_line in
          *"gh release create"*)
            # Only a profile that says so: approval.release is exactly the string "agent" or
            # "human", read by jq's own truth (`get` would unpack ["agent"] and strip a newline).
            # Absent, null, another value, a profile that is no object: not elevated.
            file=$(ola_profile_path "$cwd" 2>/dev/null) || exit 0
            approval=$(jq -r -n "$OLA_PROFILE_GATE
              | if (.approval | type) == \"object\" and (.approval.release == \"agent\" or .approval.release == \"human\")
                then \"yes\" else \"no\" end" "$file" 2>/dev/null)
            [ "$approval" = yes ] && release_ok=1 ;;
        esac
        if [ -z "$multiline" ] && [[ $command_line =~ $MERGE_FORM ]]; then
          kind=merge
        elif [ -z "$multiline" ] && [ -n "$release_ok" ] && [[ $command_line =~ $RELEASE_FORM ]]; then
          kind=release
        else
          # Not a form: refused when it runs one in command position, else it passes.
          refuse_or_pass merge "gh pr merge <N> --squash --match-head-commit <SHA>"
          [ -z "$release_ok" ] || refuse_or_pass release "gh release create <tag> --verify-tag --notes-from-tag --title '<title>'"
        fi ;;
      pr-reviewer)
        [[ $command_line == *statuses/* ]] && { kind=review; refusable=review-github; } ;;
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
    form_text="glab api -X POST projects/$gl_path/statuses/<SHA> -f state=<success|failed> -f name=$context -f description='<one line>'"
    gl_path_re=${gl_path//./\\.}
    fields="-f (state=(success|failed)|name=$context_re|$description|$url)"
    status_form="^glab api -X POST projects/$gl_path_re/statuses/$SHA( $fields)+\$"
    has_name=" -f name=$context_re( |\$)"
  else
    repo='repos/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|\{owner\}/\{repo\})'
    fields="-f (state=(success|failure|error|pending)|context=$context_re|$description|$url)"
    status_form="^gh api (-X POST |--method POST )?$repo/statuses/$SHA( $fields)+\$"
    has_name=" -f context=$context_re( |\$)"
    form_text="gh api repos/{owner}/{repo}/statuses/<SHA> -f state=<success|failure> -f context=$context -f description='<one line>'"
  fi
  # The form says which fields may appear, not that the two which matter do.
  has_state=' -f state='
  if [ -n "$multiline" ] || ! [[ $command_line =~ $status_form ]] ||
     ! [[ $command_line =~ $has_state ]] || ! [[ $command_line =~ $has_name ]]; then
    refuse_or_pass "$refusable" "$form_text"
    exit 0
  fi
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
