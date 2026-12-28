#!/usr/bin/env bash
# shellcheck disable=SC2016
#   Every `$` in a command line below is part of what is being tested.
# Runs hooks/session.sh, hooks/elevate.sh and hooks/lib/with-token.sh against simulated
# payloads, with a fake `security` on the PATH so that neither macOS nor a real keychain is
# needed. The commands under test are strings in JSON; only with-token.sh runs anything,
# and what it runs is `printenv`.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch tokens
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME"

# The fake keychain: one file per service for the default account, one per service and
# account for any other (the account's slashes written as %), holding the token. An item
# that exists and is empty is answered as such (exit 0, nothing on stdout), as the real one
# does, so that the code under test is the one that treats it as missing.
KEYCHAIN=$WORK/keychain
mkdir -p "$KEYCHAIN" "$WORK/bin"
cat >"$WORK/bin/security" <<EOF
#!/usr/bin/env bash
# add-generic-password prompts for the token, as the real one does: here, on the standard
# input, and never in an argument. delete-generic-password forgets it.
op=\$1
case \$op in find-generic-password|add-generic-password|delete-generic-password) ;; *) exit 2 ;; esac
shift
svc=""
acct=ola-workflow
while [ \$# -gt 0 ]; do
  case \$1 in -s) svc=\$2; shift 2 ;; -a) acct=\$2; printf '%s\\n' "\$2" >>"$WORK/accounts"; shift 2 ;; -l) shift 2 ;; *) shift ;; esac
done
[ "\$acct" = ola-workflow ] || svc=\$svc@\${acct//\//%}
case \$op in
  add-generic-password) read -r token || exit 1; printf '%s' "\$token" >"$KEYCHAIN/\$svc"; exit 0 ;;
  delete-generic-password) [ -e "$KEYCHAIN/\$svc" ] || exit 44; rm -f "$KEYCHAIN/\$svc"; echo "deleted \$svc" >>"$WORK/deleted"; exit 0 ;;
esac
[ -e "$KEYCHAIN/\$svc" ] || { echo "security: item not found" >&2; exit 44; }
cat "$KEYCHAIN/\$svc"
EOF
chmod +x "$WORK/bin/security"
export PATH="$WORK/bin:$PATH"
store() { printf '%s' "$2" >"$KEYCHAIN/ola-workflow-$1"; }
forget() { rm -f "$KEYCHAIN/ola-workflow-$1"; }
# store_at <kind> <account> <token>: the token of a GitLab account (host, group or project).
store_at() { printf '%s' "$3" >"$KEYCHAIN/ola-workflow-$1@${2//\//%}"; }
forget_all() { rm -f "$KEYCHAIN"/*; }

project() { # project <name> <profile json> → a repository with that committed profile
  local dir=$WORK/$1
  mkdir -p "$dir/.claude"
  git -C "$dir" -c init.defaultBranch=main init -q 2>/dev/null
  printf '%s\n' "$2" >"$dir/.claude/workflow.json"
  printf '%s' "$dir"
}
# remote_project <name> <profile json> <remote url> → the same, with an origin.
remote_project() {
  local dir
  dir=$(project "$1" "$2")
  git -C "$dir" remote add origin "$3"
  printf '%s' "$dir"
}
NOWHERE=$WORK/nowhere
mkdir -p "$NOWHERE"
# The commands under test that read the folder they run in (with-token.sh) run here, in no
# repository: the checkout this suite lives in has a GitHub remote, and so an owner.
cd "$NOWHERE" || exit 1
INTEGRATED=$(project integrated '{"mode":"integrated"}')
DISCREET=$(project discreet '{"mode":"discreet"}')
GITLAB=$(project gitlab '{"mode":"integrated","forge":"gitlab"}')
GITHUB=$(project github '{"mode":"integrated","forge":"github"}')
OFF=$(project off '{"mode":"integrated","github_tokens":"off"}')
CUSTOM=$(project custom '{"mode":"integrated","merge":{"review_status":"ci.review"}}')
ODD=$(project odd '{"mode":"integrated","merge":{"review_status":"c++-review"}}')
GL_JSON='{"mode":"integrated","forge":"gitlab"}'
GL=$(remote_project gl "$GL_JSON" git@gl.example.com:grp/sub/proj.git)
GL_DISCREET=$(remote_project gldiscreet '{"mode":"discreet","forge":"gitlab"}' git@gl.example.com:grp/sub/proj.git)
GH_REMOTE=$(remote_project ghremote '{"mode":"integrated","forge":"github"}' git@github.com:o/r.git)
PLUS=$(project plus '{"mode":"integrated","merge":{"review_status":"a+b"}}')
GL_CUSTOM=$(remote_project glcustom '{"mode":"integrated","forge":"gitlab","merge":{"review_status":"ci.review"}}' git@gl.example.com:grp/sub/proj.git)
GL_PLUS=$(remote_project glplus '{"mode":"integrated","forge":"gitlab","merge":{"review_status":"a+b"}}' git@gl.example.com:grp/sub/proj.git)
GL_DOT=$(remote_project gldot '{"mode":"integrated","forge":"gitlab"}' git@gl.example.com:grp/my.proj.git)
GL_OFF=$(remote_project gloff '{"mode":"integrated","forge":"gitlab","github_tokens":"off"}' git@gl.example.com:grp/sub/proj.git)
GL_ODDFORGE=$(remote_project gloddforge '{"mode":"integrated","forge":"gitlab;touch pwned"}' git@gl.example.com:grp/sub/proj.git)
GL_ODDPATH=$(remote_project gloddpath '{"mode":"integrated","forge":"gitlab"}' 'https://gl.example.com/grp/pro+j.git')

SHA=0123456789abcdef0123456789abcdef01234567

# ------------------------------------------------------------------- elevate.sh
elevate() { # elevate <dir> <agent_type> <command> → the hook's stdout
  jq -n --arg d "$1" --arg a "$2" --arg c "$3" \
    '{hook_event_name:"PreToolUse",tool_name:"Bash",session_id:"t",cwd:$d,
      tool_input:{command:$c,description:"kept"}} + (if $a == "" then {} else {agent_type:$a} end)' |
    bash "$ROOT/hooks/elevate.sh"
}

# elevated <kind> <dir> <agent_type> <command>: allowed, rewritten through with-token.sh
# with the forge (github) and that kind, the original command intact at the end, the other input fields kept.
elevated() {
  local kind=$1 dir=$2 agent=$3 cmd=$4 out err
  err=$WORK/err; : >"$err"
  out=$(elevate "$dir" "$agent" "$cmd" 2>"$err")
  if [ -s "$err" ]; then
    ko "elevated $kind: '$cmd' wrote to stderr: $(head -1 "$err")"
  elif [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" 2>/dev/null)" = allow ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput.command' <<<"$out")" = \
       "bash $(printf '%q' "$ROOT/hooks/lib/with-token.sh") github $kind $cmd" ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput.description' <<<"$out")" = kept ]; then
    ok "elevated $kind (${agent#ola-workflow:}): $cmd"
  else
    ko "elevated $kind (${agent#ola-workflow:}): $cmd — got: ${out:-nothing}"
  fi
}

# elevated_gl <kind> <dir> <agent_type> <command>: the same, in a GitLab project — the rewritten
# command names gitlab, and read as the shell reads it, it is these words and no others: the
# forge, the kind and the command's own words, each one word, nothing expanded.
elevated_gl() {
  local kind=$1 dir=$2 agent=$3 cmd=$4 out err words want
  err=$WORK/err; : >"$err"
  out=$(elevate "$dir" "$agent" "$cmd" 2>"$err")
  words=$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$out" 2>/dev/null)
  # `set --` only splits: nothing is run, and a word that would expand is the difference.
  want=$(eval "set -- bash $(printf '%q' "$ROOT/hooks/lib/with-token.sh") gitlab $kind $cmd"; printf '[%s]' "$@")
  words=$([ -n "$words" ] && { eval "set -- $words"; printf '[%s]' "$@"; })
  if [ -s "$err" ]; then
    ko "elevated gitlab $kind: '$cmd' wrote to stderr: $(head -1 "$err")"
  elif [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" 2>/dev/null)" = allow ] &&
     [ "$words" = "$want" ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput.command' <<<"$out")" = \
       "bash $(printf '%q' "$ROOT/hooks/lib/with-token.sh") gitlab $kind $cmd" ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput.description' <<<"$out")" = kept ]; then
    ok "elevated gitlab $kind (${agent#ola-workflow:}): $cmd"
  else
    ko "elevated gitlab $kind (${agent#ola-workflow:}): $cmd — got: ${out:-nothing}"
  fi
}

# untouched <dir> <agent_type> <command>: nothing on stdout or stderr, exit 0 — the
# command runs as written, with the session's base token.
untouched() {
  local dir=$1 agent=$2 cmd=$3 out rc err
  local shown=${cmd//$'\n'/\\n}
  err=$WORK/err; : >"$err"
  out=$(elevate "$dir" "$agent" "$cmd" 2>"$err"); rc=$?
  if [ -z "$out" ] && [ "$rc" = 0 ] && [ ! -s "$err" ]; then
    ok "untouched (${agent#ola-workflow:}): $shown"
  else
    ko "untouched (${agent#ola-workflow:}): $shown — exit $rc, got: ${out:-nothing} $(head -1 "$err")"
  fi
}

C=ola-workflow:coordinator
R=ola-workflow:pr-reviewer
D=ola-workflow:developer
MERGE="gh pr merge 12 --squash --match-head-commit $SHA"
STATUS="gh api repos/o/r/statuses/$SHA -f state=success -f context=agent-review"

# denied <dir> <agent_type> <command> <form>: refused, exit 0, nothing rewritten, and the reason
# quotes the exact form and says to send it alone in its own Bash call.
denied() {
  local dir=$1 agent=$2 cmd=$3 form=$4 out rc err reason shown
  shown=${cmd//$'\n'/\\n}
  err=$WORK/err; : >"$err"
  out=$(elevate "$dir" "$agent" "$cmd" 2>"$err"); rc=$?
  reason=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out" 2>/dev/null)
  if [ "$rc" = 0 ] && [ ! -s "$err" ] &&
     [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" 2>/dev/null)" = deny ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput // "none"' <<<"$out")" = none ] &&
     [[ $reason == *"$form"* ]] && [[ $reason == *"send it alone, in its own Bash call"* ]]; then
    ok "denied (${agent#ola-workflow:}): $shown"
  else
    ko "denied (${agent#ola-workflow:}): $shown — exit $rc, got: ${out:-nothing} $(head -1 "$err")"
  fi
}

# The two forms, and the spellings of them an agent writes.
elevated merge  "$INTEGRATED" "$C" "$MERGE"
elevated review "$INTEGRATED" "$R" "$STATUS"
elevated review "$INTEGRATED" "$R" "$STATUS -f description='0 blocking, 2 suggestions'"
elevated review "$INTEGRATED" "$R" "$STATUS -f description=\"0 blocking: ok (see #12)\""
elevated review "$INTEGRATED" "$R" "$STATUS -f target_url=https://github.com/o/r/pull/12#issuecomment-1"
elevated review "$INTEGRATED" "$R" "gh api -X POST repos/o/r/statuses/$SHA -f context=agent-review -f state=failure"
elevated review "$INTEGRATED" "$R" "gh api --method POST repos/{owner}/{repo}/statuses/$SHA -f state=pending -f context=agent-review"
elevated review "$INTEGRATED" "$R" "$STATUS -f description='\$(not run) \`literal\` ; | &'"
elevated review "$CUSTOM"     "$R" "gh api repos/o/r/statuses/$SHA -f state=success -f context=ci.review"

# The profile may name the forge; github is the default and the same answer.
elevated merge  "$GITHUB" "$C" "$MERGE"
elevated review "$GITHUB" "$R" "$STATUS"

# A GitHub form in a project hosted on GitLab is not that project's form: it passes untouched.
untouched "$GITLAB" "$C" "$MERGE"
untouched "$GITLAB" "$R" "$STATUS"
# GitLab's merge is not elevated, whatever the project: GitLab refuses it to the bot (401) and
# the human's token for it is another task's.
untouched "$GITLAB" "$C" "glab mr merge 12 --squash --sha $SHA"
untouched "$GL" "$C" "glab mr merge 12 --squash --sha $SHA"
untouched "$GL" "$C" "glab api -X PUT projects/grp%2Fsub%2Fproj/merge_requests/12/merge -F squash=true -f sha=$SHA"
# A GitLab project whose remote names no path has no project to name: nothing is elevated.
untouched "$GITLAB" "$R" "glab api -X POST projects/grp%2Fsub%2Fproj/statuses/$SHA -f state=success -f name=agent-review"
# And a GitLab form in a GitHub project is no GitHub form.
untouched "$INTEGRATED" "$C" "glab mr merge 12 --squash --sha $SHA"
untouched "$GITHUB"     "$R" "glab api projects/1/statuses/$SHA -f state=success -f name=agent-review"

# The pr-reviewer's GitLab form: the project's own path, encoded, then -f fields from a closed set.
GLP=projects/grp%2Fsub%2Fproj/statuses/$SHA
GLSTATUS="glab api -X POST $GLP -f state=success -f name=agent-review"
elevated_gl review "$GL" "$R" "$GLSTATUS"
elevated_gl review "$GL" "$R" "glab api -X POST $GLP -f state=failed -f name=agent-review"
elevated_gl review "$GL" "$R" "glab api -X POST $GLP -f name=agent-review -f state=success"
elevated_gl review "$GL" "$R" "$GLSTATUS -f description='0 blocking, 2 suggestions'"
elevated_gl review "$GL" "$R" "$GLSTATUS -f description=\"0 blocking: ok (see #12)\""
elevated_gl review "$GL" "$R" "$GLSTATUS -f description='\$(not run) \`literal\` ; | &'"
elevated_gl review "$GL" "$R" "$GLSTATUS -f target_url=https://gl.example.com/grp/sub/proj/-/merge_requests/12#note_1"
elevated_gl review "$GL_CUSTOM" "$R" "glab api -X POST $GLP -f state=success -f name=ci.review"
elevated_gl review "$GL_DOT" "$R" "glab api -X POST projects/grp%2Fmy.proj/statuses/$SHA -f state=success -f name=agent-review"

# Near misses, in a project of that forge: refused, with the exact form (they would run with the base
# token, and GitLab would answer).
for cmd in \
  "glab api -X POST $GLP -f state=success -f context=agent-review" \
  "glab api -X POST $GLP -f state=failure -f name=agent-review" \
  "glab api -X POST $GLP -f state=error -f name=agent-review" \
  "glab api -X POST $GLP -f state=pending -f name=agent-review" \
  "glab api -X POST projects/:id/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/other%2Fproj/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/grp%2Fsub%2Fproj%2Fmore/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/grp/sub/proj/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/grp%2fsub%2fproj/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/gl.example.com%2Fgrp%2Fsub%2Fproj/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/12345/statuses/$SHA -f state=success -f name=agent-review" \
  "glab api -X POST projects/grp%2Fsub%2Fproj/statuses/0123456 -f state=success -f name=agent-review" \
  "glab api -X POST projects/grp%2Fsub%2Fproj/statuses/main -f state=success -f name=agent-review" \
  "glab api -X POST $GLP -F state=success -f name=agent-review" \
  "glab api -X POST $GLP -f state=success -F name=agent-review" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f pipeline_id=12" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f ref=main" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f author_id=1" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f description='a' -f coverage=99" \
  "glab api -X POST $GLP -f state=success -f name=other-review" \
  "glab api -X POST $GLP -f state=success -f name=agent-review-x" \
  "glab api -X POST $GLP -f state=success" \
  "glab api -X POST $GLP -f name=agent-review" \
  "glab api -X POST $GLP" \
  "glab api $GLP -f state=success -f name=agent-review" \
  "glab api --method POST $GLP -f state=success -f name=agent-review" \
  "glab api --include -X POST $GLP -f state=success -f name=agent-review" \
  "glab api -X PUT $GLP -f state=success -f name=agent-review" \
  "glab api -X DELETE $GLP -f state=success -f name=agent-review" \
  "glab api -X POST $GLP --input body.json" \
  "glab api -X POST $GLP -f state=success -f name=agent-review --hostname evil.example.com" \
  "glab api -X POST $GLP -f state=success -f name=agent-review; glab mr merge 12" \
  "glab api -X POST $GLP -f state=success -f name=agent-review | tee log" \
  "glab api -X POST $GLP -f state=success -f name=agent-review &" \
  "glab api -X POST $GLP -f state=success -f name=agent-review > out" \
  "glab api -X POST $GLP -f state=success -f name=agent-review"' $(id)' \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f description=\"\$(id)\"" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f description=\"\`id\`\"" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f target_url=https://x.io/a;id" \
  "glab api -X POST $GLP -f state=success -f name=agent-review -f description='two"$'\n'"lines'" \
  " $GLSTATUS" \
  "GITLAB_TOKEN=x $GLSTATUS" \
  "$GLSTATUS"$'\n'"echo second line"; do
  denied "$GL" "$R" "$cmd" "glab api -X POST projects/grp%2Fsub%2Fproj/statuses/<SHA> -f state=<success|failed> -f name=agent-review"
done
# Not a status, or not a GitLab one: nothing to refuse.
untouched "$GL" "$R" "glab api projects/grp%2Fsub%2Fproj/merge_requests/12/notes -f state=success -f name=agent-review"
untouched "$GL" "$R" "gh api repos/o/r/statuses/$SHA -f state=success -f context=agent-review"
# A name that is not plain is elevated nowhere, and `.` is a point, not "any character".
untouched "$GL_PLUS"   "$R" "glab api -X POST $GLP -f state=success -f name=a+b"
untouched "$GL_PLUS"   "$R" "glab api -X POST $GLP -f state=success -f name=aab"
denied "$GL_CUSTOM" "$R" "glab api -X POST $GLP -f state=success -f name=ciXreview" "-f name=ci.review"
denied "$GL_DOT"    "$R" "glab api -X POST projects/grp%2FmyXproj/statuses/$SHA -f state=success -f name=agent-review" "projects/grp%2Fmy.proj/statuses/<SHA>"
denied "$GL_DOT"    "$R" "glab api -X POST $GLP -f state=success -f name=agent-review" "projects/grp%2Fmy.proj/statuses/<SHA>"
# Another role, no role, someone else's agent, a mode or a switch that says no.
untouched "$GL" "$C" "$GLSTATUS"
untouched "$GL" "$D" "$GLSTATUS"
untouched "$GL" ""   "$GLSTATUS"
untouched "$GL" "other-plugin:pr-reviewer" "$GLSTATUS"
untouched "$GL_DISCREET" "$R" "$GLSTATUS"
untouched "$GL_OFF" "$R" "$GLSTATUS"
# The same command in a GitHub project, or in one with no forge key, is not a GitHub form.
untouched "$GH_REMOTE" "$R" "$GLSTATUS"
untouched "$INTEGRATED" "$R" "$GLSTATUS"
# A path the hook will not put in a command, and a forge that is neither of the two: nothing.
untouched "$GL_ODDPATH" "$R" "glab api -X POST projects/grp%2Fprooj/statuses/$SHA -f state=success -f name=agent-review"
untouched "$GL_ODDPATH" "$R" "glab api -X POST projects/grp%2Fpro+j/statuses/$SHA -f state=success -f name=agent-review"
untouched "$GL_ODDFORGE" "$R" "$GLSTATUS"
untouched "$GL_ODDFORGE" "$R" "glab api -X POST $GLP -f state=success -f name=agent-review"
if [ ! -e "$NOWHERE/pwned" ] && [ ! -e "$GL_ODDFORGE/pwned" ]; then ok "a forge with a command in it ran nothing"; else ko "a forge with a command in it ran something"; fi

# A command that runs a form of this hook around other words is refused, with the exact form:
# it would leave with the base token and come back a 403 read as a missing right (#310).
MERGE_FORM_TEXT="gh pr merge <N> --squash --match-head-commit <SHA>"
denied "$INTEGRATED" "$C" "cd x && $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "$MERGE | tail -3" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "$MERGE 2>&1 | tail -3" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "gh pr edit 12 --add-label RFR && $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "gh pr edit 12 --add-label RFR; $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "false || $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "echo go & $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "(cd x; $MERGE)" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "echo \$($MERGE)" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "cd x"$'\n'"$MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "$MERGE"$'\n'"echo second line" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "GH_TOKEN=x $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "FOO='a b' BAR=1 $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "if true; then $MERGE; fi" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" " $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "$MERGE --admin" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "gh pr merge 12 --squash" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "gh pr merge 12 --squash --match-head-commit 0123456" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "$MERGE > out" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "cd x && $MERGE" "send it alone"
denied "$GITHUB" "$C" "cd x && $MERGE" "$MERGE_FORM_TEXT"
# A mention is not a command: in quotes, in a here-document, or as an argument.
untouched "$INTEGRATED" "$C" "gh issue create --title t --body \"gh pr merge 1\""
untouched "$INTEGRATED" "$C" "gh issue create --title t --body 'run: cd x && gh pr merge 1'"
untouched "$INTEGRATED" "$C" "gh issue create --body \"see
gh pr merge 1\""
untouched "$INTEGRATED" "$C" "gh issue comment 3 --body-file - <<'EOF'"$'\n'"    gh pr merge 12 --squash"$'\n'"EOF"
untouched "$INTEGRATED" "$C" "echo gh pr merge 12"
untouched "$INTEGRATED" "$C" "grep -rn 'gh pr merge' brief"
untouched "$INTEGRATED" "$C" "# gh pr merge 12"
# A comment runs nothing, whatever follows its `;`: this one fails when the `#` rule is gone.
untouched "$INTEGRATED" "$C" "gh pr view 12 # ; gh pr merge 12"
# The usual body of a pull request or of a review: a here-document in a command substitution
# in double quotes, with a lone double quote in the text and the forms in code spans (#310).
BODY_Q=$'"$(cat <<\'EOF\'\nIl a dit "ok et rien d autre\nLe merge passe par `gh pr merge 12 --squash` puis `gh api repos/o/r/statuses/'"$SHA"$'` -f state=success\ngh pr merge 12 --squash\nEOF\n)"'
untouched "$INTEGRATED" "$C" "gh pr create --title t --body $BODY_Q"
untouched "$INTEGRATED" "$R" "gh pr review 12 --comment --body $BODY_Q"
untouched "$INTEGRATED" "$R" "gh pr create --title t --body $BODY_Q && gh pr view 1"
# What follows the substitution is a command again, and a substitution runs its commands.
denied "$INTEGRATED" "$C" "gh pr create --title t --body $BODY_Q && $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "gh pr create --title t --body \"\$($MERGE)\"" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$C" "gh pr create --title t --body \"un \\\"x\" && $MERGE" "$MERGE_FORM_TEXT"
denied "$INTEGRATED" "$R" "gh pr create --title t --body $BODY_Q && $STATUS" "gh api repos/{owner}/{repo}/statuses/<SHA> -f state=<success|failure>"
untouched "$INTEGRATED" "$C" "git commit -m 'fix gh pr merge'"
# The exact form is still elevated, beside a profile with the forge named.
elevated merge "$GITHUB" "$C" "$MERGE"
# Where the form is not elevated, nothing is refused: another role, another mode, tokens off,
# no agent, someone else's agent, a forge whose merge is not elevated.
untouched "$INTEGRATED" "$D" "cd x && $MERGE"
untouched "$INTEGRATED" "$R" "cd x && $MERGE"
untouched "$INTEGRATED" ""   "cd x && $MERGE"
untouched "$INTEGRATED" "other-plugin:coordinator" "cd x && $MERGE"
untouched "$DISCREET" "$C" "cd x && $MERGE"
untouched "$OFF" "$C" "cd x && $MERGE"
untouched "$NOWHERE" "$C" "cd x && $MERGE"
untouched "$GL" "$C" "cd x && $MERGE"
untouched "$GL" "$C" "cd x && glab mr merge 12 --squash --sha $SHA"
untouched "$INTEGRATED" "$C" "cd x && glab mr merge 12 --squash --sha $SHA"

# Another role, or no role, or someone else's agent with the same name.
untouched "$INTEGRATED" "$D" "$MERGE"
untouched "$INTEGRATED" "$R" "$MERGE"
untouched "$INTEGRATED" ""   "$MERGE"
untouched "$INTEGRATED" "other-plugin:coordinator" "$MERGE"
untouched "$INTEGRATED" "coordinator" "$MERGE"
untouched "$INTEGRATED" "$D" "$STATUS"
untouched "$INTEGRATED" "$C" "$STATUS"

# Not the form: anything around it, any other flag, a short SHA.
for cmd in \
  "$MERGE; rm -rf ~" \
  "$MERGE && gh pr merge 13 --squash --admin" \
  "$MERGE | tee log" \
  "$MERGE > out" \
  "$MERGE &" \
  "$MERGE"' $(id)' \
  "$MERGE --admin" \
  "$MERGE --auto" \
  "gh pr merge 12 --admin --squash --match-head-commit $SHA" \
  "gh pr merge 12 --squash --match-head-commit 0123456" \
  "gh pr merge 12 --squash" \
  " $MERGE" \
  "GH_TOKEN=x $MERGE" \
  "$MERGE"$'\n'"echo second line"; do
  denied "$INTEGRATED" "$C" "$cmd" "$MERGE_FORM_TEXT"
done
for cmd in \
  "$STATUS; gh pr merge 12" \
  "$STATUS -f description=\"\$(gh pr merge 12)\"" \
  "$STATUS -f description=\"\`id\`\"" \
  "$STATUS -f description='a' -f description='b'\"" \
  "$STATUS -F state=@body" \
  "$STATUS --input body.json" \
  "gh api repos/o/r/statuses/$SHA -f state=success -f context=other-review" \
  "gh api repos/o/r/statuses/$SHA -f state=success -f context=agent-review-x" \
  "gh api repos/o/r/statuses/$SHA -f context=agent-review" \
  "gh api repos/o/r/statuses/$SHA -f state=success" \
  "gh api -X DELETE repos/o/r/statuses/$SHA -f state=success -f context=agent-review" \
  "$STATUS -f description='two"$'\n'"lines'" \
  "$STATUS -f target_url=https://x.io/a;id"; do
  denied "$INTEGRATED" "$R" "$cmd" "gh api repos/{owner}/{repo}/statuses/<SHA> -f state=<success|failure> -f context=agent-review"
done
# A write to another endpoint is no status: nothing to refuse.
untouched "$INTEGRATED" "$R" "gh api repos/o/r/pulls/12/merge -X PUT -f state=success -f context=agent-review"
# A read of a status is not a write.
untouched "$INTEGRATED" "$R" "gh api repos/o/r/statuses/$SHA"
untouched "$INTEGRATED" "$R" "gh api repos/o/r/statuses/$SHA --jq '.[].state' | head -3"
untouched "$INTEGRATED" "$R" "gh api repos/o/r/commits/$SHA/status --jq '.statuses[] | .context'"

# Where the profile says no: none, discreet, tokens off, a status name that is not plain.
untouched "$NOWHERE"  "$C" "$MERGE"
untouched "$DISCREET" "$C" "$MERGE"
untouched "$DISCREET" "$R" "$STATUS"
untouched "$OFF"      "$C" "$MERGE"
untouched "$OFF"      "$R" "$STATUS"
untouched "$ODD"      "$R" "gh api repos/o/r/statuses/$SHA -f state=success -f context=c++-review"
# A name with a regex metacharacter is not elevated at all, rather than read as a pattern.
untouched "$PLUS"     "$R" "gh api repos/o/r/statuses/$SHA -f state=success -f context=aab"
untouched "$PLUS"     "$R" "gh api repos/o/r/statuses/$SHA -f state=success -f context=a+b"
# `.` in a status name is a literal, not "any character".
denied "$CUSTOM"      "$R" "gh api repos/o/r/statuses/$SHA -f state=success -f context=ciXreview" "-f context=ci.review"

# The release: a third form, the coordinator's, with the merge token, only where the profile's
# approval.release is exactly "agent" or "human".
release_elevated() { # release_elevated <dir> <command> → allowed, run with the merge token
  local dir=$1 cmd=$2 out
  out=$(elevate "$dir" "$C" "$cmd" 2>&1)
  if [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" 2>/dev/null)" = allow ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput.command' <<<"$out")" = \
       "bash $(printf '%q' "$ROOT/hooks/lib/with-token.sh") github merge $cmd" ] &&
     [ "$(jq -r '.hookSpecificOutput.updatedInput.description' <<<"$out")" = kept ] &&
     [[ $(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out") == *release* ]]; then
    ok "elevated release (merge token): $cmd"
  else
    ko "elevated release (merge token): $cmd — got: ${out:-nothing}"
  fi
}
REL_AGENT=$(project relagent '{"mode":"integrated","approval":{"release":"agent"}}')
REL_HUMAN=$(project relhuman '{"mode":"integrated","approval":{"release":"human"}}')
REL="gh release create v1.2.3 --verify-tag --notes-from-tag --title 'v1.2.3: the release'"
release_elevated "$REL_AGENT" "$REL"
release_elevated "$REL_HUMAN" "$REL"
release_elevated "$REL_AGENT" "gh release create 0.10.0-rc.1 --verify-tag --notes-from-tag --title ''"
release_elevated "$REL_AGENT" "gh release create v1 --verify-tag --notes-from-tag --title 'a \$(id) \`b\` ; | & \"c\"'"
# The merge form is as it was, beside a profile with the key.
elevated merge "$REL_AGENT" "$C" "$MERGE"

# Where the profile does not say "agent" or "human": the command runs with the base token.
n=0
for json in '{"mode":"integrated"}' '{"mode":"integrated","approval":{}}' \
            '{"mode":"integrated","approval":{"merge":"agent"}}' \
            '{"mode":"integrated","approval":{"release":null}}' \
            '{"mode":"integrated","approval":{"release":"maybe"}}' \
            '{"mode":"integrated","approval":{"release":"Agent"}}' \
            '{"mode":"integrated","approval":{"release":["agent"]}}' \
            '{"mode":"integrated","approval":{"release":"agent\n"}}' \
            '{"mode":"integrated","approval":{"release":{"agent":true}}}' \
            '{"mode":"integrated","approval":"agent"}' '{"mode":"integrated","approval":["release"]}' \
            '{"mode":"integrated","approval":null}' \
            '{"mode":"discreet","approval":{"release":"agent"}}' \
            '{"mode":"discreet","approval":{"release":"human"}}' \
            '{"mode":"integrated","github_tokens":"off","approval":{"release":"agent"}}' \
            '{"mode":"integrated","github_tokens":"off","approval":{"release":"human"}}' \
            '{"mode":"integrated","forge":"gitlab","approval":{"release":"agent"}}' \
            '{"mode":"bogus","approval":{"release":"agent"}}'; do
  n=$((n + 1))
  untouched "$(project "rel$n" "$json")" "$C" "$REL"
done

# Another role, no role, someone else's agent.
untouched "$REL_AGENT" "$R" "$REL"
untouched "$REL_AGENT" "$D" "$REL"
untouched "$REL_AGENT" ""   "$REL"
untouched "$REL_AGENT" "other-plugin:coordinator" "$REL"

# Not the form: refused, with the exact form, where the profile elevates the release.
for cmd in \
  "gh release create v1 --notes-from-tag --title 'x'" \
  "gh release create v1 --verify-tag --title 'x'" \
  "gh release create v1 --verify-tag --notes-file x --title 'x'" \
  "gh release create v1 --verify-tag --notes-from-tag --notes-file x --title 'x'" \
  "gh release create v1 --verify-tag --notes-from-tag --target main --title 'x'" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' --target main" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' --draft" \
  "gh release create v1 --verify-tag --notes-from-tag --draft --title 'x'" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' dist.zip" \
  "gh release create v1 dist.zip --verify-tag --notes-from-tag --title 'x'" \
  "gh release create v1 --verify-tag --notes-from-tag" \
  "gh release create --verify-tag --notes-from-tag --title 'x'" \
  "gh release create -v1 --verify-tag --notes-from-tag --title 'x'" \
  "gh release create --draft --verify-tag --notes-from-tag --title 'x'" \
  "gh release create v1 --verify-tag --notes-from-tag --title \"x\"" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'it's'" \
  "gh release create v1 --verify-tag --notes-from-tag --title x" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x'; rm -rf ~" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' | tee log" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' > out" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' &" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'x' \$(id)" \
  "gh release create v1\$(id) --verify-tag --notes-from-tag --title 'x'" \
  "gh release create v1;id --verify-tag --notes-from-tag --title 'x'" \
  "gh release create v1/x --verify-tag --notes-from-tag --title 'x'" \
  " $REL" \
  "GH_TOKEN=x $REL" \
  "$REL"$'\n'"echo second line" \
  "gh release create v1 --verify-tag --notes-from-tag --title 'two"$'\n'"lines'"; do
  denied "$REL_AGENT" "$C" "$cmd" "gh release create <tag> --verify-tag --notes-from-tag --title '<title>'"
  denied "$REL_HUMAN" "$C" "$cmd" "gh release create <tag> --verify-tag --notes-from-tag --title '<title>'"
done
denied "$REL_AGENT" "$C" "gh release create v1 --verify-tag --notes-from-tag --title 'x' && gh pr merge 1 --admin" "gh pr merge <N>"
# Other release commands are not the form: nothing to refuse.
for cmd in "gh release delete v1 --yes" "gh release upload v1 dist.zip" "gh release edit v1 --draft=false"; do
  untouched "$REL_AGENT" "$C" "$cmd"
done
# A profile that does not elevate the release has no form to give: the command is not refused.
n=0
for json in '{"mode":"integrated"}' '{"mode":"integrated","approval":{"release":"maybe"}}' \
            '{"mode":"discreet","approval":{"release":"agent"}}'; do
  n=$((n + 1))
  untouched "$(project "relno$n" "$json")" "$C" "cd x && $REL"
done

# Another tool, and a payload with no command.
out=$(jq -n --arg d "$INTEGRATED" '{tool_name:"Edit",cwd:$d,agent_type:"ola-workflow:coordinator",tool_input:{file_path:"x"}}' |
  bash "$ROOT/hooks/elevate.sh" 2>&1)
if [ -z "$out" ]; then ok "untouched: a payload with no command"; else ko "untouched: a payload with no command — $out"; fi

# Without jq, nothing is elevated: the command runs with the base token.
mkdir -p "$WORK/nojq"
for tool in bash git cat dirname printf; do ln -sf "$(command -v "$tool")" "$WORK/nojq/$tool"; done
out=$(jq -n --arg d "$INTEGRATED" --arg c "$MERGE" '{cwd:$d,agent_type:"ola-workflow:coordinator",tool_input:{command:$c}}' >"$WORK/payload"
      PATH=$WORK/nojq bash "$ROOT/hooks/elevate.sh" <"$WORK/payload" 2>&1); rc=$?
if [ -z "$out" ] && [ "$rc" = 0 ]; then ok "untouched: without jq, nothing is elevated"; else ko "without jq: exit $rc, $out"; fi

# ----------------------------------------------------------------- with-token.sh
store merge merge-token-value
out=$(bash "$ROOT/hooks/lib/with-token.sh" github merge printenv GH_TOKEN 2>&1); rc=$?
if [ "$rc" = 0 ] && [ "$out" = merge-token-value ]; then
  ok "with-token: the command runs with that kind's token"
else
  ko "with-token: expected merge-token-value, exit $rc: $out"
fi
forget review
out=$(GH_TOKEN=session-token bash "$ROOT/hooks/lib/with-token.sh" github review printenv GH_TOKEN 2>"$WORK/err"); rc=$?
if [ "$rc" = 3 ] && [ -z "$out" ] && grep -q 'ola-workflow-tokens setup review' "$WORK/err"; then
  ok "with-token: no token, nothing runs, and the message names the fix"
else
  ko "with-token: with no review token, exit $rc, ran: '$out', said: $(cat "$WORK/err")"
fi
store review ""
out=$(bash "$ROOT/hooks/lib/with-token.sh" github review printenv GH_TOKEN 2>/dev/null); rc=$?
if [ "$rc" = 3 ] && [ -z "$out" ]; then
  ok "with-token: an empty token is a missing one"
else
  ko "with-token: an empty token ran the command (exit $rc, '$out')"
fi

# The forge comes first. One that is unknown, or missing, runs nothing.
for args in "merge printenv GH_TOKEN" "bitbucket merge printenv GH_TOKEN" "github"; do
  # shellcheck disable=SC2086
  out=$(bash "$ROOT/hooks/lib/with-token.sh" $args 2>/dev/null); rc=$?
  if [ "$rc" != 0 ] && [ -z "$out" ]; then
    ok "with-token: '$args' runs nothing"
  else
    ko "with-token: '$args' ran (exit $rc, '$out')"
  fi
done

# ola_token_read: the default account is unchanged, and another one can be asked for.
# shellcheck source=hooks/lib/github-tokens.sh
. "$ROOT/hooks/lib/github-tokens.sh"
store merge merge-token-value
: >"$WORK/accounts"
ola_token_read merge >/dev/null
ola_token_read merge other-account >/dev/null
if [ "$(tr '\n' ' ' <"$WORK/accounts")" = "ola-workflow other-account " ]; then
  ok "ola_token_read: the default account is ola-workflow, an account can be given"
else
  ko "ola_token_read: accounts asked for were: $(tr '\n' ' ' <"$WORK/accounts")"
fi

# ------------------------------------------------------------------- session.sh
session() { # session <dir> <env file or ""> → stdout of the hook
  local dir=$1 envfile=$2
  jq -n --arg d "$dir" '{hook_event_name:"SessionStart",session_id:"t",cwd:$d,source:"startup"}' |
    if [ -n "$envfile" ]; then CLAUDE_ENV_FILE=$envfile bash "$ROOT/hooks/session.sh"
    else env -u CLAUDE_ENV_FILE bash "$ROOT/hooks/session.sh"; fi
}
sourced_token() { # sourced_token <env file> → GH_TOKEN after sourcing it, as Claude Code does
  env -u GH_TOKEN bash -c '. "$1"; printf "%s" "$GH_TOKEN"' _ "$1"
}

store base base-token-value
for dir in "$NOWHERE" "$OFF"; do
  envfile=$WORK/env-$(basename "$dir"); : >"$envfile"
  out=$(session "$dir" "$envfile" 2>&1)
  if [ -z "$out" ] && [ ! -s "$envfile" ]; then
    ok "session: $(basename "$dir") — nothing written, nothing said"
  else
    ko "session: $(basename "$dir") should leave the session alone — said '$out', wrote: $(cat "$envfile")"
  fi
done

for dir in "$INTEGRATED" "$DISCREET"; do
  envfile=$WORK/env-$(basename "$dir"); : >"$envfile"
  out=$(session "$dir" "$envfile" 2>&1)
  got=$(sourced_token "$envfile")
  if [ -z "$out" ] && [ "$got" = base-token-value ] && ! grep -q base-token-value "$envfile"; then
    ok "session: $(basename "$dir") — every command gets the base token, and the file never holds it"
  else
    ko "session: $(basename "$dir") — said '$out', sourced GH_TOKEN='$got', file: $(cat "$envfile")"
  fi
done

forget base
envfile=$WORK/env-missing; : >"$envfile"
out=$(session "$INTEGRATED" "$envfile" 2>&1)
got=$(sourced_token "$envfile")
if [ "$got" = ola-workflow-has-no-base-token ] && printf '%s' "$out" | grep -q 'ola-workflow-tokens setup'; then
  ok "session: no base token — GH_TOKEN is a value GitHub rejects, never empty, and the session is told"
else
  ko "session: no base token — sourced GH_TOKEN='$got', said '$out'"
fi

out=$(session "$INTEGRATED" "" 2>&1)
if printf '%s' "$out" | grep -q "human's own GitHub login"; then
  ok "session: no CLAUDE_ENV_FILE — the session is told it runs with the human's login"
else
  ko "session: no CLAUDE_ENV_FILE should be said out loud, got '$out'"
fi

# ----------------------------------------------------------------------- GitLab
# shellcheck source=hooks/lib/profile.sh
. "$ROOT/hooks/lib/profile.sh"
# shellcheck source=hooks/lib/gitlab-tokens.sh
. "$ROOT/hooks/lib/gitlab-tokens.sh"
sourced_var() { # sourced_var <env file> <name> → that variable after sourcing the file
  # Claude Code sources the line in the user's shell, bash or zsh: under both when zsh is
  # installed, and a difference between them is an answer no check can match.
  local b z
  b=$(env -u GH_TOKEN -u GITLAB_TOKEN -u GITLAB_HOST bash -c '. "$1"; printf "%s" "${!2}"' _ "$1" "$2")
  if command -v zsh >/dev/null 2>&1; then
    z=$(env -u GH_TOKEN -u GITLAB_TOKEN -u GITLAB_HOST zsh -c '. "$1"; printf "%s" "${(P)2}"' _ "$1" "$2")
    [ "$b" = "$z" ] || b="DIFFERS bash='$b' zsh='$z'"
  fi
  printf '%s' "$b"
}
gitlab_session() { # gitlab_session <dir> → the env file the hook wrote; what it said is in $WORK/said
  local envfile=$WORK/env-gl-$RANDOM
  : >"$envfile"
  session "$1" "$envfile" >"$WORK/said" 2>&1
  printf '%s' "$envfile"
}
check() { # check <label> <0 when it holds>
  if [ "$2" = 0 ]; then ok "$1"; else ko "$1"; fi
}
is() { [ "$1" = "$2" ] && echo 0 || echo 1; } # is <got> <want> → 0 when equal

# The accounts, from the project up to the host.
got=$(ola_gitlab_accounts gl.example.com/grp/sub/proj | tr '\n' ' ')
check "gitlab: the accounts go from the project up to the host" \
  "$(is "$got" 'gitlab:gl.example.com/grp/sub/proj gitlab:gl.example.com/grp/sub gitlab:gl.example.com/grp gitlab:gl.example.com ')"
got=$(ola_gitlab_accounts gl.example.com/proj | tr '\n' ' ')
check "gitlab: a project at the root of the host has two accounts" \
  "$(is "$got" 'gitlab:gl.example.com/proj gitlab:gl.example.com ')"

# The project's own token goes before a group's, which goes before the host's.
forget_all
store base github-base
store_at base gitlab:gl.example.com host-token
env=$(gitlab_session "$GL")
check "gitlab: a token kept at the host serves the project" "$(is "$(sourced_var "$env" GITLAB_TOKEN)" host-token)"
store_at base gitlab:gl.example.com/grp group-token
store_at base gitlab:gl.example.com/grp/sub/proj project-token
env=$(gitlab_session "$GL")
check "gitlab: a project's token goes before the group's and the host's" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" project-token)"
forget_all; store base github-base
store_at base gitlab:gl.example.com/grp group-token
store_at base gitlab:gl.example.com host-token
env=$(gitlab_session "$GL")
check "gitlab: a group's token goes before the host's" "$(is "$(sourced_var "$env" GITLAB_TOKEN)" group-token)"
check "gitlab: GITLAB_HOST is the host of the remote" "$(is "$(sourced_var "$env" GITLAB_HOST)" gl.example.com)"
check "gitlab: the file never holds a token" "$(grep -qE 'group-token|host-token|project-token' "$env" && echo 1 || echo 0)"
check "gitlab: the GH_TOKEN line is still written" "$(is "$(sourced_var "$env" GH_TOKEN)" github-base)"
check "gitlab: the GH_TOKEN line comes first" "$(head -1 "$env" | grep -q '^export GH_TOKEN=' && echo 0 || echo 1)"

# No token: a value GitLab rejects, never an empty one (an empty GITLAB_TOKEN makes glab
# fall back to the human's own login), and the session is told.
forget_all
env=$(gitlab_session "$GL")
check "gitlab: no base token — GITLAB_TOKEN is a value GitLab rejects, never empty" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" ola-workflow-has-no-base-token)"
check "gitlab: no base token — the session is told, naming GitLab and the fix" \
  "$(grep -q 'every glab call of this session will fail with a 401' "$WORK/said" && grep -q 'ola-workflow-tokens setup' "$WORK/said" && echo 0 || echo 1)"
store_at base gitlab:gl.example.com ""
env=$(gitlab_session "$GL")
check "gitlab: an empty token is a missing one" "$(is "$(sourced_var "$env" GITLAB_TOKEN)" ola-workflow-has-no-base-token)"
# ... and the ascent goes on past it: an empty item at the project is not the end of the road.
store_at base gitlab:gl.example.com/grp/sub/proj ""
store_at base gitlab:gl.example.com host-token
env=$(gitlab_session "$GL")
check "gitlab: an empty token at the project is passed over, the host's serves" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" host-token)"

# A token kept for host A is never exported for host B, nor for a sibling or parent domain.
forget_all
store_at base gitlab:a.example.com host-a-token
store_at base gitlab:gl.example.com.evil host-evil-token
store_at base gitlab:example.com host-parent-token
env=$(gitlab_session "$GL")
check "gitlab: the token of another host is never exported" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" ola-workflow-has-no-base-token)"

# A path component with shell syntax stays inert in the sourced line, and is asked for as is.
forget_all
HOSTILE='gitlab:gl.example.com/g/a$(touch PWNED)"b c;`touch PWNED2`/p'
EVIL=$(remote_project evil "$GL_JSON" 'git@gl.example.com:g/a$(touch PWNED)"b c;`touch PWNED2`/p.git')
store_at base "$HOSTILE" evil-project-token
: >"$WORK/accounts"
env=$(gitlab_session "$EVIL")
got=$(cd "$WORK" && sourced_var "$env" GITLAB_TOKEN)
if [ "$got" = evil-project-token ] && [ ! -e "$WORK/PWNED" ] && [ ! -e "$WORK/PWNED2" ] &&
   grep -qxF "$HOSTILE" "$WORK/accounts"; then
  ok "gitlab: quotes, \$( ) and spaces in the path stay inert in the sourced line"
else
  ko "gitlab: a hostile path — got '$got', env: $(cat "$env")"
fi

# A host that starts with `=` is expanded by zsh (`==ls` is `/bin/ls`): the line escapes it,
# and the host stays the text of the remote, under bash and zsh alike.
forget_all; store base github-base
EQ=$(remote_project eqhost "$GL_JSON" 'git@=ls:grp/p.git')
store_at base 'gitlab:=ls' eq-host-token
env=$(gitlab_session "$EQ")
check "gitlab: a host starting with = stays that text in GITLAB_HOST" "$(is "$(sourced_var "$env" GITLAB_HOST)" '=ls')"
check "gitlab: a host starting with = is still asked for as is" "$(is "$(sourced_var "$env" GITLAB_TOKEN)" eq-host-token)"

# The ssh-over-443 host of gitlab.com is gitlab.com: a token is kept for it, and glab is
# sent to it, not to altssh.gitlab.com, which serves no API.
forget_all; store base github-base
ALT=$(remote_project altssh "$GL_JSON" 'ssh://git@altssh.gitlab.com:443/grp/p.git')
store_at base gitlab:gitlab.com/grp gl-com-token
env=$(gitlab_session "$ALT")
check "gitlab: altssh.gitlab.com exports GITLAB_HOST=gitlab.com" "$(is "$(sourced_var "$env" GITLAB_HOST)" gitlab.com)"
check "gitlab: altssh.gitlab.com reads the tokens kept for gitlab.com" "$(is "$(sourced_var "$env" GITLAB_TOKEN)" gl-com-token)"
store_at merge gitlab:gitlab.com merge-gl-com-token
out=$(cd "$ALT" && bash "$ROOT/hooks/lib/with-token.sh" gitlab merge sh -c 'printf "%s|%s" "$GITLAB_TOKEN" "$GITLAB_HOST"' 2>&1)
check "with-token gitlab: altssh.gitlab.com lends the token and the host of gitlab.com" "$(is "$out" 'merge-gl-com-token|gitlab.com')"

# GitHub projects: no GitLab line at all, whatever the keychain holds. The file is the one
# line GH_TOKEN has always been.
store base github-base
store_at base gitlab:github.com github-host-token
# A remote that names an owner adds the owner to the line, and nothing else.
for dir in "$INTEGRATED" "$GITHUB" "$GH_REMOTE"; do
  envfile=$WORK/env-gh-$RANDOM; : >"$envfile"
  session "$dir" "$envfile" >/dev/null 2>&1
  owner=""; [ "$dir" != "$GH_REMOTE" ] || owner=o
  if [ "$(wc -l <"$envfile" | tr -d ' ')" = 1 ] && ! grep -q GITLAB "$envfile" &&
     [ "$(cat "$envfile")" = "$(ola_token_env_line $owner)" ]; then
    ok "gitlab: $(basename "$dir") — one GH_TOKEN line, no GitLab line"
  else
    ko "gitlab: $(basename "$dir") — file: $(cat "$envfile")"
  fi
done

# Discreet GitLab: the agents act as the human through a granular token limited to the project,
# kept at the project's own account and nowhere above it.
forget_all
store_at base gitlab:gl.example.com/grp/sub/proj granular-token
: >"$WORK/accounts"
env=$(gitlab_session "$GL_DISCREET")
check "gitlab discreet: the line exports the base token of the project's own account" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" granular-token)"
check "gitlab discreet: GITLAB_HOST is the host of the remote" "$(is "$(sourced_var "$env" GITLAB_HOST)" gl.example.com)"
check "gitlab discreet: GH_TOKEN stays the first line" \
  "$([ "$(head -n 1 "$env")" = "$(ola_token_env_line)" ] && [ "$(wc -l <"$env" | tr -d ' ')" = 2 ] && echo 0 || echo 1)"
check "gitlab discreet: a token that is found says nothing" "$([ ! -s "$WORK/said" ] && echo 0 || echo 1)"

want_missing="ola-workflow: there is no GitLab token in the keychain for gl.example.com/grp/sub/proj. In discreet mode the agents act as you only through a granular token limited to this project, so every glab call of this session will fail with a 401. Tell the human to run: ola-workflow-tokens setup base"
# A token kept higher up is a classic or a group token: not limited to the project, never exported
# in discreet mode, while integrated mode still reads it (#164).
for acct in gitlab:gl.example.com/grp/sub gitlab:gl.example.com/grp gitlab:gl.example.com; do
  forget_all
  store_at base "$acct" higher-token
  : >"$WORK/accounts"
  env=$(gitlab_session "$GL_DISCREET")
  check "gitlab discreet: a token at $acct is never exported" \
    "$(is "$(sourced_var "$env" GITLAB_TOKEN)" ola-workflow-has-no-base-token)"
  # The project's own account is empty, the token is above it: the ascent would find it, so
  # asking for the project's account alone is what the accounts asked for show.
  check "gitlab discreet: with a token at $acct, the only account asked for is the project's" \
    "$([ "$(grep -vx ola-workflow "$WORK/accounts" | sort -u)" = gitlab:gl.example.com/grp/sub/proj ] && echo 0 || echo 1)"
  # ... and the session says the project has none, though one exists higher up.
  check "gitlab discreet: with a token at $acct, the session says there is none for the project" \
    "$(is "$(cat "$WORK/said")" "$want_missing")"
  env=$(gitlab_session "$GL")
  check "gitlab integrated: a token at $acct is still read" "$(is "$(sourced_var "$env" GITLAB_TOKEN)" higher-token)"
done

# No token: a value GitLab rejects, never an empty one, and the session is told why.
forget_all
env=$(gitlab_session "$GL_DISCREET")
check "gitlab discreet: no token — the rejected value, never an empty one" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" ola-workflow-has-no-base-token)"
check "gitlab discreet: no token — one line on stdout, naming the project" "$(is "$(cat "$WORK/said")" "$want_missing")"
store_at base gitlab:gl.example.com/grp/sub/proj ''
env=$(gitlab_session "$GL_DISCREET")
check "gitlab discreet: an empty token is a missing one" \
  "$(is "$(sourced_var "$env" GITLAB_TOKEN)" ola-workflow-has-no-base-token)"

# A path with shell syntax stays inert under bash and zsh, and is the one account asked for.
forget_all
EVIL_D=$(remote_project evild '{"mode":"discreet","forge":"gitlab"}' 'git@gl.example.com:g/a$(touch PWNED)"b c;`touch PWNED2`/p.git')
store_at base "$HOSTILE" evil-granular-token
: >"$WORK/accounts"
env=$(gitlab_session "$EVIL_D")
got=$(cd "$WORK" && sourced_var "$env" GITLAB_TOKEN)
if [ "$got" = evil-granular-token ] && [ ! -e "$WORK/PWNED" ] && [ ! -e "$WORK/PWNED2" ] &&
   [ "$(grep -vx ola-workflow "$WORK/accounts" | sort -u)" = "$HOSTILE" ]; then
  ok "gitlab discreet: quotes, \$( ) and spaces in the path stay inert"
else
  ko "gitlab discreet: a hostile path — got '$got', env: $(cat "$env")"
fi
# ... and the account asked for is that one alone, though a token is kept above it: the project's
# own is empty, so the ascent (which the hostile path would go through too) would find the parent's.
store_at base "$HOSTILE" ''
store_at base 'gitlab:gl.example.com/g' parent-token
: >"$WORK/accounts"
env=$(gitlab_session "$EVIL_D")
got=$(cd "$WORK" && sourced_var "$env" GITLAB_TOKEN)
if [ "$got" = ola-workflow-has-no-base-token ] && [ ! -e "$WORK/PWNED" ] && [ ! -e "$WORK/PWNED2" ] &&
   [ "$(grep -vx ola-workflow "$WORK/accounts" | sort -u)" = "$HOSTILE" ]; then
  ok "gitlab discreet: a hostile path is the one account asked for, with a token above it"
else
  ko "gitlab discreet: a hostile path with a token above — got '$got', accounts: $(tr '\n' ' ' <"$WORK/accounts")"
fi

# Without the second argument the line is the one of integrated mode, byte for byte: compared
# with the text main wrote (#164), not with the function itself, which the integrated session
# calls the same way and which would then agree with any change.
MAIN_LINE='export GITLAB_TOKEN="$(for a in gitlab:gl.example.com/grp/sub/proj gitlab:gl.example.com/grp/sub gitlab:gl.example.com/grp gitlab:gl.example.com; do t=$(security find-generic-password -s ola-workflow-base -a "$a" -w 2>/dev/null) && [ -n "$t" ] && { printf %s "$t"; break; }; done)"; [ -n "$GITLAB_TOKEN" ] || export GITLAB_TOKEN=ola-workflow-has-no-base-token; export GITLAB_HOST=gl.example.com'
check "gitlab: ola_gitlab_env_line with one argument is the line main wrote" \
  "$(is "$(ola_gitlab_env_line gl.example.com/grp/sub/proj)" "$MAIN_LINE")"
check "gitlab integrated: the session writes the line main wrote" \
  "$(is "$(sed -n 2p "$(gitlab_session "$GL")")" "$MAIN_LINE")"

# No remote: the rejected value alone, and the message of #164.
NOREMOTE_D=$(project noremoted '{"mode":"discreet","forge":"gitlab"}')
env=$(gitlab_session "$NOREMOTE_D")
check "gitlab discreet: with no remote, the rejected value and no host" \
  "$([ "$(sourced_var "$env" GITLAB_TOKEN)" = ola-workflow-has-no-base-token ] && ! grep -q GITLAB_HOST "$env" &&
     grep -q 'no remote the hook can read' "$WORK/said" && echo 0 || echo 1)"

# A GitHub project in discreet mode: the file is the one GH_TOKEN line, as ever.
envfile=$WORK/env-gh-discreet; : >"$envfile"
session "$DISCREET" "$envfile" >/dev/null 2>&1
check "gitlab: a discreet GitHub project writes the one GH_TOKEN line" \
  "$([ "$(cat "$envfile")" = "$(ola_token_env_line)" ] && echo 0 || echo 1)"

# "github_tokens": "off" in a discreet GitLab project: no line at all.
OFF_GLD=$(remote_project offgld '{"mode":"discreet","forge":"gitlab","github_tokens":"off"}' git@gl.example.com:grp/p.git)
envfile=$WORK/env-offgld; : >"$envfile"
out=$(session "$OFF_GLD" "$envfile" 2>&1)
check "gitlab discreet: github_tokens off writes no line" "$([ -z "$out" ] && [ ! -s "$envfile" ] && echo 0 || echo 1)"

# A GitLab project whose remote is unknown still never gets an empty token, and claims no host.
env=$(gitlab_session "$GITLAB")
check "gitlab: with no remote, GITLAB_TOKEN is the rejected value and no host is claimed" \
  "$([ "$(sourced_var "$env" GITLAB_TOKEN)" = ola-workflow-has-no-base-token ] && ! grep -q GITLAB_HOST "$env" && echo 0 || echo 1)"

# Tokens off, and no CLAUDE_ENV_FILE, in a GitLab project.
OFF_GL=$(remote_project offgl '{"mode":"integrated","forge":"gitlab","github_tokens":"off"}' git@gl.example.com:grp/p.git)
envfile=$WORK/env-offgl; : >"$envfile"
out=$(session "$OFF_GL" "$envfile" 2>&1)
check "gitlab: github_tokens off leaves the session alone" "$([ -z "$out" ] && [ ! -s "$envfile" ] && echo 0 || echo 1)"
out=$(session "$GL" "" 2>&1)
check "gitlab: no CLAUDE_ENV_FILE is said out loud, without naming GitHub" \
  "$(printf '%s' "$out" | grep -q "human's own glab login" && ! printf '%s' "$out" | grep -q GitHub && echo 0 || echo 1)"

# with-token.sh lends the token read by the same ascent, for the host of the project only.
forget_all
store_at merge gitlab:gl.example.com merge-host-token
store_at merge gitlab:other.example.com merge-other-token
out=$(cd "$GL" && env -u GITLAB_HOST GITLAB_TOKEN=session-token bash "$ROOT/hooks/lib/with-token.sh" gitlab merge \
  sh -c 'printf "%s|%s" "$GITLAB_TOKEN" "$GITLAB_HOST"' 2>&1); rc=$?
check "with-token gitlab: the token and GITLAB_HOST of the project's host (exit $rc: $out)" \
  "$([ "$rc" = 0 ] && [ "$out" = 'merge-host-token|gl.example.com' ] && echo 0 || echo 1)"
store_at merge gitlab:gl.example.com/grp/sub/proj merge-project-token
out=$(cd "$GL" && bash "$ROOT/hooks/lib/with-token.sh" gitlab merge printenv GITLAB_TOKEN 2>&1)
check "with-token gitlab: the project's token goes before the host's" "$(is "$out" merge-project-token)"
forget_all
store_at merge gitlab:other.example.com merge-other-token
out=$(cd "$GL" && GITLAB_TOKEN=session-token bash "$ROOT/hooks/lib/with-token.sh" gitlab merge printenv GITLAB_TOKEN 2>"$WORK/err"); rc=$?
check "with-token gitlab: no token for this host, nothing runs, the message names the fix" \
  "$([ "$rc" = 3 ] && [ -z "$out" ] && grep -q 'ola-workflow-tokens setup merge' "$WORK/err" && echo 0 || echo 1)"
store_at merge gitlab:gl.example.com ""
out=$(cd "$GL" && bash "$ROOT/hooks/lib/with-token.sh" gitlab merge printenv GITLAB_TOKEN 2>/dev/null); rc=$?
check "with-token gitlab: an empty token is a missing one" "$([ "$rc" = 3 ] && [ -z "$out" ] && echo 0 || echo 1)"
store_at merge gitlab:gl.example.com/grp/sub/proj ""
store_at merge gitlab:gl.example.com merge-host-token
out=$(cd "$GL" && bash "$ROOT/hooks/lib/with-token.sh" gitlab merge printenv GITLAB_TOKEN 2>&1)
check "with-token gitlab: an empty token at the project is passed over, the host's serves" "$(is "$out" merge-host-token)"
out=$(cd "$NOWHERE" && bash "$ROOT/hooks/lib/with-token.sh" gitlab merge printenv GITLAB_TOKEN 2>/dev/null); rc=$?
check "with-token gitlab: with no remote, no host is known and nothing runs" "$([ "$rc" != 0 ] && [ -z "$out" ] && echo 0 || echo 1)"
# The token never travels in an argument: the command is run as given.
store_at merge gitlab:gl.example.com merge-host-token
out=$(cd "$GL" && bash "$ROOT/hooks/lib/with-token.sh" gitlab merge sh -c 'printf "%s" "$*"' _ a b 2>&1)
check "with-token gitlab: the arguments are the command's own, no token among them" "$(is "$out" 'a b')"

# ------------------------------------------------------- ola-workflow-tokens, both forges
# The command runs in the project's clone, with the fake security, glab, gh and open of this
# suite. The setup reads its token from the standard input only because the fake `security`
# does: the real one prompts on the terminal, and OLA_TOKENS_TEST_NO_TTY skips only the check
# that there is one.
cat >"$WORK/bin/open" <<EOF
#!/usr/bin/env bash
printf '%s\\n' "\$*" >>"$WORK/opened"
EOF
cat >"$WORK/bin/gh" <<EOF
#!/usr/bin/env bash
case \$GH_TOKEN in gh-expired) exit 1 ;; gh-*) ;; *) exit 1 ;; esac
case " \$* " in
  *" -X POST "*)
    # The write probe: written down with its token, then answered as FAKE_WRITE says (422 by
    # default: a write that GitHub would refuse for want of a body), or as a gh offline.
    cat >/dev/null
    printf '%s|%s\\n' "\$GH_TOKEN" "\$*" >>"$WORK/writes"
    case \${FAKE_WRITE:-422} in
      offline) exit 1 ;;
      *) printf 'HTTP/2.0 %s Whatever\\r\\n\\r\\n{"message":"SECRET-FROM-GITHUB"}\\n' "\${FAKE_WRITE:-422}"; exit 1 ;;
    esac ;;
  *" -i "*) printf 'HTTP/2.0 200 OK\\r\\ngithub-authentication-token-expiration: 2099-01-01 00:00:00 UTC\\r\\n\\r\\n{}\\n' ;;
  *) echo octo ;;
esac
EOF
# glab answers by token and by endpoint, from a file holding the whole answer, headers
# included. A token found in an argument is a leak, and is written down.
GLAB_FIX=$WORK/glab-fix
mkdir -p "$GLAB_FIX"
export GLAB_FIX
cat >"$WORK/bin/glab" <<EOF
#!/usr/bin/env bash
printf '%s|%s\\n' "\$GITLAB_HOST" "\$*" >>"$WORK/glab.log"
case " \$* " in *" \$GITLAB_TOKEN "*) echo "\$GITLAB_TOKEN" >>"$WORK/glab.leak" ;; esac
[ "\$1" = api ] && [ "\$2" = --include ] || exit 2
f=\$GLAB_FIX/\$GITLAB_TOKEN@\${3//\\//%}
[ -f "\$f" ] || { printf 'HTTP/2.0 404 Not Found\\r\\n\\r\\n{"message":"404 Not found"}\\n'; exit 1; }
cat "\$f"
case \$(sed -n '1s/^HTTP\\/[0-9.]* \\([0-9]*\\).*/\\1/p' "\$f") in 2*) exit 0 ;; *) exit 1 ;; esac
EOF
chmod +x "$WORK/bin/open" "$WORK/bin/gh" "$WORK/bin/glab"

glab_say() { # glab_say <token> <endpoint> <code> <json body>
  printf 'HTTP/2.0 %s X\r\nContent-Type: application/json\r\n\r\n%s\n' "$3" "$4" >"$GLAB_FIX/$1@${2//\//%}"
}
self_say() { # self_say <token> <user id> <granular> <expires_at, empty for none> <token id>
  glab_say "$1" personal_access_tokens/self 200 "$(jq -nc --argjson u "$2" --argjson g "$3" --arg e "$4" --argjson i "$5" \
    '{id:$i,user_id:$u,granular:$g,expires_at:(if $e == "" then null else $e end),active:true,scopes:["api"]}')"
}
tokens() { # tokens <dir> <args…> → the command's output, standard error included
  local dir=$1
  shift
  (cd "$dir" && OLA_TOKENS_TEST_NO_TTY=1 bash "$ROOT/bin/ola-workflow-tokens" "$@" 2>&1)
}
setup_with() { # setup_with <dir> <token pasted> <kind> → OUT and RC
  OUT=$(printf '%s\n' "$2" | tokens "$1" setup "$3")
  RC=$?
}
held() { # held <kind> <account> → the token kept there, or nothing
  cat "$KEYCHAIN/ola-workflow-$1@${2//\//%}" 2>/dev/null
}
fresh() { forget_all; rm -f "$GLAB_FIX"/* "$WORK/glab.log" "$WORK/glab.leak" "$WORK/opened" "$WORK/deleted"; }
PROJ_ACCOUNT=gitlab:gl.example.com/grp/sub/proj
PROJ_ENC=grp%2Fsub%2Fproj

mentions() { # mentions <text> <needle…> → 0 when the text holds each of them
  local text=$1 needle
  shift
  for needle in "$@"; do
    printf '%s\n' "$text" | grep -qF -- "$needle" || { echo 1; return; }
  done
  echo 0
}

# --- GitHub: one set of tokens per owner (the fuller tests are with the owner's session, below).
fresh
check "tokens github: url base, for the owner of the project, with the form pre-filled for it" "$(is "$(tokens "$GH_REMOTE" url base)" 'https://github.com/settings/personal-access-tokens/new?name=ola-workflow+base+o&description=every+agent%3B+cannot+merge+or+write+a+status&target_name=o&expires_in=90&metadata=read&contents=read&pull_requests=write&issues=write&statuses=read&actions=read')"
check "tokens github: url merge, outside a project, for the owner given" "$(is "$(tokens "$NOWHERE" url merge --owner Acme)" "https://github.com/settings/personal-access-tokens/new?name=ola-workflow+merge+acme&description=the+coordinator%27s+gh+pr+merge+only&target_name=acme&expires_in=90&metadata=read&contents=write&pull_requests=write")"
check "tokens github: url review, --owner first or last" "$(is "$(tokens "$GH_REMOTE" --owner acme url review)" "https://github.com/settings/personal-access-tokens/new?name=ola-workflow+review+acme&description=the+pr-reviewer%27s+review+status+only&target_name=acme&expires_in=90&metadata=read&statuses=write")"
OUT=$(printf 'gh-merge-token\n' | tokens "$GH_REMOTE" setup merge)
RC=$?
WANT="== merge (owner: o) — the coordinator's gh pr merge only
   On the form, set 'Resource owner' to: o
   Then choose 'Only select repositories' and pick each project of o that has a profile.
   Permissions: metadata=read contents=write pull_requests=write
   https://github.com/settings/personal-access-tokens/new?name=ola-workflow+merge+o&description=the+coordinator%27s+gh+pr+merge+only&target_name=o&expires_in=90&metadata=read&contents=write&pull_requests=write
   Paste the token at the prompt (twice; nothing is echoed).
   stored as ola-workflow-merge-o.

Owner o (this project: o/r)
base    missing — ola-workflow-tokens setup --owner o base
merge   ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)
review  missing — ola-workflow-tokens setup --owner o review"
check "tokens github: setup merge prints, stores under the owner's service, and shows the owner's status" "$(is "$OUT" "$WANT")"
check "tokens github: the token is kept under the owner's service, and under no other" \
  "$([ "$(cat "$KEYCHAIN/ola-workflow-merge-o")" = gh-merge-token ] && [ ! -e "$KEYCHAIN/ola-workflow-merge" ] && echo 0 || echo 1)"
check "tokens github: no glab call" "$([ ! -e "$WORK/glab.log" ] && echo 0 || echo 1)"

# --- GitLab: the pages, for gitlab.com and for a self-hosted host, never a github.com URL.
GLCOM=$(remote_project glcom "$GL_JSON" git@gitlab.com:o/r.git)
GLDEEP=$(remote_project gldeep "$GL_JSON" git@git.example.com:a/b/c.git)
check "tokens gitlab: url base, gitlab.com" "$(is "$(tokens "$GLCOM" url base)" https://gitlab.com/o/r/-/settings/access_tokens)"
check "tokens gitlab: url base, a self-hosted host and a deep path" \
  "$(is "$(tokens "$GLDEEP" url base)" https://git.example.com/a/b/c/-/settings/access_tokens)"
check "tokens gitlab: url review, gitlab.com: the name only, no classic scope" \
  "$(is "$(tokens "$GLCOM" url review)" 'https://gitlab.com/-/user_settings/personal_access_tokens?name=ola-workflow+review')"
check "tokens gitlab: url merge, a self-hosted host: the same form" \
  "$(is "$(tokens "$GLDEEP" url merge)" 'https://git.example.com/-/user_settings/personal_access_tokens?name=ola-workflow+merge')"
check "tokens gitlab: url base, discreet: the personal page, as the token is the human's" \
  "$(is "$(tokens "$GL_DISCREET" url base)" 'https://gl.example.com/-/user_settings/personal_access_tokens?name=ola-workflow+base')"
check "tokens gitlab: no github.com in any page" \
  "$(for k in base merge review; do tokens "$GL" url $k; tokens "$GL_DISCREET" url $k; done | grep -q github && echo 1 || echo 0)"
check "tokens gitlab: an unknown kind is refused" "$(tokens "$GL" url nope >/dev/null; [ $? = 2 ] && echo 0 || echo 1)"

# --- setup review and merge: only a fine-grained token, kept at the project, never at the host.
fresh
self_say tok-granular 21899033 true 2099-01-01 7
setup_with "$GL" tok-granular review
check "tokens gitlab: setup review keeps a fine-grained token at the project's account" \
  "$([ "$(held review "$PROJ_ACCOUNT")" = tok-granular ] && [ -z "$(held review gitlab:gl.example.com)" ] && echo 0 || echo 1)"
check "tokens gitlab: setup review says the permissions, the project limit and what it does not check" \
  "$(mentions "$OUT" '"Commit Status: Create"' '"Personal Access Token: Read"' 'grp/sub/proj' '"Terraform State"' 'Not checked')"
check "tokens gitlab: setup review opens the page without scopes=api" \
  "$(grep -qF 'https://gl.example.com/-/user_settings/personal_access_tokens?name=ola-workflow+review' "$WORK/opened" && ! grep -q 'scopes=api' "$WORK/opened" && echo 0 || echo 1)"
check "tokens gitlab: setup asks the host of the project, and no github.com is named" \
  "$(grep -q '^gl.example.com|api --include personal_access_tokens/self' "$WORK/glab.log" && ! printf '%s' "$OUT" | grep -q github && echo 0 || echo 1)"
check "tokens gitlab: the token is in no argument of glab" "$([ ! -e "$WORK/glab.leak" ] && echo 0 || echo 1)"
setup_with "$GL" tok-granular merge
check "tokens gitlab: setup merge keeps it at the project's account, under its own kind" \
  "$([ "$(held merge "$PROJ_ACCOUNT")" = tok-granular ] && echo 0 || echo 1)"

fresh
self_say tok-classic 21899033 false "" 8
setup_with "$GL" tok-classic review
check "tokens gitlab: setup review refuses a classic token, and keeps nothing" \
  "$([ "$RC" != 0 ] && [ -z "$(held review "$PROJ_ACCOUNT")" ] && [ -z "$(held review gitlab:gl.example.com)" ] && echo 0 || echo 1)"
check "tokens gitlab: ... and says why" \
  "$(printf '%s' "$OUT" | grep -qF 'This is a classic token. Review and merge take a fine-grained token limited to grp/sub/proj: create one and paste it again.' && echo 0 || echo 1)"
glab_say tok-nofield personal_access_tokens/self 200 '{"id":9,"user_id":1}'
setup_with "$GL" tok-nofield merge
check "tokens gitlab: a token with no 'granular' field is a classic one" \
  "$([ "$RC" != 0 ] && [ -z "$(held merge "$PROJ_ACCOUNT")" ] && printf '%s' "$OUT" | grep -q 'classic token' && echo 0 || echo 1)"

fresh
glab_say tok-min personal_access_tokens/self 403 '{"error":"insufficient_granular_scope","error_description":"no"}'
setup_with "$GL" tok-min review
check "tokens gitlab: setup review refuses the 403 of a token without 'Personal Access Token: Read'" \
  "$([ "$RC" != 0 ] && [ -z "$(held review "$PROJ_ACCOUNT")" ] && echo 0 || echo 1)"
check "tokens gitlab: ... and says to add the permission" \
  "$(printf '%s' "$OUT" | grep -qF 'GitLab will not tell who this token is (403). Add the permission "Personal Access Token: Read" to it and paste it again.' && echo 0 || echo 1)"
glab_say tok-old personal_access_tokens/self 401 '{"message":"401 Unauthorized"}'
setup_with "$GL" tok-old review
check "tokens gitlab: setup review refuses a 401, keeps nothing" \
  "$([ "$RC" != 0 ] && [ -z "$(held review "$PROJ_ACCOUNT")" ] && printf '%s' "$OUT" | grep -q '401' && echo 0 || echo 1)"
glab_say tok-boom personal_access_tokens/self 500 '{"message":"boom-from-gitlab"}'
setup_with "$GL" tok-boom merge
check "tokens gitlab: setup merge refuses a 500, and copies what GitLab said" \
  "$([ "$RC" != 0 ] && [ -z "$(held merge "$PROJ_ACCOUNT")" ] && printf '%s' "$OUT" | grep -q '500.*boom-from-gitlab' && echo 0 || echo 1)"
check "tokens gitlab: a refused token is deleted from the keychain" "$([ -s "$WORK/deleted" ] && echo 0 || echo 1)"

# A refusal deletes the previous token of that kind too (one keychain item per account): it says so.
fresh
store_at review "$PROJ_ACCOUNT" tok-previous
self_say tok-classic 21899033 false "" 8
setup_with "$GL" tok-classic review
check "tokens gitlab: a refusal deletes the previous token of the kind, and says so" \
  "$([ -z "$(held review "$PROJ_ACCOUNT")" ] && printf '%s' "$OUT" | grep -qF 'The previous review token was deleted with it' && echo 0 || echo 1)"

# GitLab gave no answer: nobody knows the token is bad, so it stays, with a warning.
fresh
printf 'not an http answer\n' >"$GLAB_FIX/tok-silent@personal_access_tokens%self"
setup_with "$GL" tok-silent review
check "tokens gitlab: no answer from GitLab keeps the token" \
  "$([ "$(held review "$PROJ_ACCOUNT")" = tok-silent ] && [ ! -e "$WORK/deleted" ] && echo 0 || echo 1)"
check "tokens gitlab: ... and warns that it was not verified" \
  "$(mentions "$OUT" 'warning' 'GitLab gave no answer' 'not verified' 'ola-workflow-tokens status')"

# --- setup base: the bot in integrated mode, the human's read-only token in discreet mode.
fresh
setup_with "$GL" bot-token base
check "tokens gitlab: setup base, integrated, keeps the token at the project's account" \
  "$([ "$(held base "$PROJ_ACCOUNT")" = bot-token ] && echo 0 || echo 1)"
check "tokens gitlab: ... explains the one identity: Developer, scope api, project token or dedicated account" \
  "$(mentions "$OUT" Developer 'api' 'project access token' 'dedicated account')"
check "tokens gitlab: ... and opens the project's token page" \
  "$(grep -qxF 'https://gl.example.com/grp/sub/proj/-/settings/access_tokens' "$WORK/opened" && echo 0 || echo 1)"
fresh
glab_say tok-min personal_access_tokens/self 403 '{"error":"insufficient_granular_scope"}'
setup_with "$GL_DISCREET" tok-min base
check "tokens gitlab: setup base, discreet, accepts a fine-grained token that cannot read itself" \
  "$([ "$(held base "$PROJ_ACCOUNT")" = tok-min ] && printf '%s' "$OUT" | grep -q 'not readable' && echo 0 || echo 1)"
check "tokens gitlab: ... and says which permissions: read only, never Personal Access Token: Read nor Terraform State" \
  "$(mentions "$OUT" '"Merge Request: Read"' '"Work Item: Read"' '"Terraform State"')"
fresh
self_say tok-classic 21899033 false "" 8
setup_with "$GL_DISCREET" tok-classic base
check "tokens gitlab: setup base, discreet, refuses a classic token" \
  "$([ "$RC" != 0 ] && [ -z "$(held base "$PROJ_ACCOUNT")" ] && echo 0 || echo 1)"
glab_say tok-old personal_access_tokens/self 401 '{"message":"401 Unauthorized"}'
setup_with "$GL_DISCREET" tok-old base
check "tokens gitlab: setup base, discreet, refuses a 401" "$([ "$RC" != 0 ] && [ -z "$(held base "$PROJ_ACCOUNT")" ] && echo 0 || echo 1)"

# --- the shared helpers
check "gitlab: the project path is the profile's, without the host, '/' encoded" \
  "$(is "$(ola_gitlab_project_path gl.example.com/grp/sub/proj)" grp%2Fsub%2Fproj)"
check "gitlab: a project at the root has no separator to encode" "$(is "$(ola_gitlab_project_path gl.example.com/proj.x_y-z)" proj.x_y-z)"
for bad in gl.example.com gl.example.com/ 'gl.example.com/a b/c' 'gl.example.com/a$c' 'gl.example.com/a//b' 'gl.example.com/../x' \
           'gl.example.com/a/' 'gl.example.com/a?x=1' 'gl.example.com/a*' "gl.example.com/a
b"; do
  if ola_gitlab_project_path "$bad" >/dev/null 2>&1; then
    ko "gitlab: a path outside [A-Za-z0-9._-] is refused: $(printf %q "$bad")"
  else
    ok "gitlab: a path outside [A-Za-z0-9._-] is refused: $(printf %q "$bad")"
  fi
done
fresh
store_at review "$PROJ_ACCOUNT" tok-granular
self_say tok-granular 21899033 true 2099-01-01 7
got=$(ola_gitlab_token_self review gl.example.com/grp/sub/proj)
check "gitlab: ola_gitlab_token_self gives user_id granular expires_at token_id on one line" "$(is "$got" '21899033 true 2099-01-01 7')"
check "gitlab: ... with the token in the environment of glab, in no argument" \
  "$([ ! -e "$WORK/glab.leak" ] && grep -q 'personal_access_tokens/self' "$WORK/glab.log" && echo 0 || echo 1)"
self_say tok-granular 21899033 true "" 7
check "gitlab: a token that never expires says so" "$(is "$(ola_gitlab_token_self review gl.example.com/grp/sub/proj)" '21899033 true never 7')"
glab_say tok-granular personal_access_tokens/self 403 '{"error":"insufficient_granular_scope"}'
got=$(ola_gitlab_token_self review gl.example.com/grp/sub/proj)
rc=$?
check "gitlab: a refusal fails, with its code and what GitLab said" \
  "$([ "$rc" != 0 ] && printf '%s' "$got" | grep -q '^403 .*insufficient_granular_scope' && echo 0 || echo 1)"
forget_all
got=$(ola_gitlab_token_self review gl.example.com/grp/sub/proj)
check "gitlab: no token in the keychain fails, saying so" "$(printf '%s' "$got" | grep -q 'no review token' && echo 0 || echo 1)"

# --- status: who each token acts as, when it expires, and what is wrong.
date_in() { jq -rn --argjson d "$1" 'now + $d * 86400 | strftime("%Y-%m-%d")'; }
healthy() { # a project, its three tokens, a protected branch: nothing to warn about
  fresh
  store_at base "$PROJ_ACCOUNT" bot-tok
  store_at review "$PROJ_ACCOUNT" rev-tok
  store_at merge "$PROJ_ACCOUNT" mrg-tok
  self_say bot-tok 100 false 2099-01-01 1
  glab_say bot-tok user 200 '{"id":100,"username":"ola-bot","bot":true}'
  glab_say bot-tok "projects/$PROJ_ENC/members/all/100" 200 '{"id":100,"access_level":30}'
  self_say rev-tok 200 true 2099-06-01 2
  self_say mrg-tok 200 true 2099-07-01 3
  glab_say bot-tok users/200 200 '{"id":200,"username":"alice"}'
  glab_say mrg-tok "projects/$PROJ_ENC/protected_branches/main" 200 '{"name":"main","merge_access_levels":[{"access_level":40}]}'
}
status_of() { OUT=$(tokens "$1" status); RC=$?; }
warns() { printf '%s\n' "$OUT" | grep -c '^warning'; }
healthy
status_of "$GL"
check "tokens gitlab: status says, per token, who it acts as and when it expires" \
  "$(printf '%s\n' "$OUT" | grep -q '^base    ok, acts as ola-bot, expires 2099-01-01' &&
     printf '%s\n' "$OUT" | grep -q '^merge   ok, acts as alice, .*expires 2099-07-01' &&
     printf '%s\n' "$OUT" | grep -q '^review  ok, acts as alice, .*expires 2099-06-01' && echo 0 || echo 1)"
check "tokens gitlab: ... and says that the human's are fine-grained" "$(printf '%s\n' "$OUT" | grep '^review' | grep -q 'fine-grained' && echo 0 || echo 1)"
check "tokens gitlab: a healthy project has no warning, and status succeeds" "$([ "$(warns)" = 0 ] && [ "$RC" = 0 ] && echo 0 || echo 1)"
check "tokens gitlab: status names no github.com, and no token is in an argument" \
  "$(! printf '%s' "$OUT" | grep -q github && [ ! -e "$WORK/glab.leak" ] && echo 0 || echo 1)"
check "tokens gitlab: every call names the project explicitly, none leaves it to :id" "$(grep -q ':id' "$WORK/glab.log" && echo 1 || echo 0)"

healthy
self_say rev-tok 100 true 2099-06-01 2
glab_say bot-tok users/100 200 '{"id":100,"username":"someone-else"}'
status_of "$GL"
check "tokens gitlab: warning when the base token and the review token are one user (by user_id, whatever the names)" \
  "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'base.*review' && echo 0 || echo 1)"
healthy
self_say mrg-tok 100 true 2099-06-01 3
status_of "$GL"
check "tokens gitlab: ... and the base token and the merge token" "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'base.*merge' && echo 0 || echo 1)"

healthy
self_say mrg-tok 200 true 2099-07-01 2
status_of "$GL"
check "tokens gitlab: warning when review and merge are the same token (same token id)" \
  "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'review and merge' && echo 0 || echo 1)"

healthy
glab_say bot-tok "projects/$PROJ_ENC/members/all/100" 200 '{"id":100,"access_level":40}'
status_of "$GL"
check "tokens gitlab: warning when the bot is above Developer" \
  "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'above Developer' && echo 0 || echo 1)"
check "tokens gitlab: ... and not for a Developer" "$(healthy; status_of "$GL"; [ "$(warns)" = 0 ] && echo 0 || echo 1)"

healthy
glab_say mrg-tok "projects/$PROJ_ENC/protected_branches/main" 404 '{"message":"404 Not found"}'
status_of "$GL"
check "tokens gitlab: warning when no rule names the base branch (wildcards are not checked)" \
  "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'no rule protects main by its exact name' && printf '%s\n' "$OUT" | grep '^warning' | grep -q 'wildcard rules are not checked' && ! printf '%s\n' "$OUT" | grep -q 'main is not protected' && echo 0 || echo 1)"
healthy
glab_say mrg-tok "projects/$PROJ_ENC/protected_branches/main" 200 '{"name":"main","merge_access_levels":[{"access_level":30}]}'
status_of "$GL"
check "tokens gitlab: warning when Developers can merge the base branch" \
  "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'open to Developers' && echo 0 || echo 1)"
healthy
glab_say mrg-tok "projects/$PROJ_ENC/protected_branches/main" 403 '{"error":"insufficient_granular_scope"}'
status_of "$GL"
check "tokens gitlab: warning when the protection cannot be read, saying so as is" \
  "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'cannot be read.*403' && echo 0 || echo 1)"
healthy
printf '{"mode":"integrated","forge":"gitlab","base_branch":"release/1"}\n' >"$GL/.claude/workflow.json"
glab_say mrg-tok "projects/$PROJ_ENC/protected_branches/release%2F1" 200 '{"merge_access_levels":[{"access_level":40}]}'
status_of "$GL"
check "tokens gitlab: the protection read is that of the profile's base branch, encoded" "$([ "$(warns)" = 0 ] && echo 0 || echo 1)"
printf '%s\n' "$GL_JSON" >"$GL/.claude/workflow.json"

healthy
self_say rev-tok 200 true 2000-01-01 2
status_of "$GL"
check "tokens gitlab: warning for an expired token" "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'review.*expired' && echo 0 || echo 1)"
healthy
self_say mrg-tok 200 true "$(date_in 3)" 3
status_of "$GL"
check "tokens gitlab: warning for a token that expires within 7 days" "$(printf '%s\n' "$OUT" | grep '^warning' | grep -q 'merge.*expires in' && echo 0 || echo 1)"
healthy
self_say mrg-tok 200 true "$(date_in 30)" 3
status_of "$GL"
check "tokens gitlab: no warning at 30 days" "$([ "$(warns)" = 0 ] && echo 0 || echo 1)"

healthy
self_say rev-tok 200 false "" 2
status_of "$GL"
check "tokens gitlab: a classic token kept for review is reported as such, and status fails" \
  "$(printf '%s\n' "$OUT" | grep '^review' | grep -q 'classic' && [ "$RC" != 0 ] && echo 0 || echo 1)"
healthy
glab_say rev-tok personal_access_tokens/self 403 '{"error":"insufficient_granular_scope"}'
status_of "$GL"
check "tokens gitlab: a fine-grained token without Personal Access Token: Read says what it cannot tell" \
  "$(printf '%s\n' "$OUT" | grep '^review' | grep -qF 'expires: not readable (fine-grained token without Personal Access Token: Read)' && echo 0 || echo 1)"
healthy
glab_say rev-tok personal_access_tokens/self 401 '{"message":"401 Unauthorized"}'
status_of "$GL"
got401=$(printf '%s\n' "$OUT" | grep '^review')
rc401=$RC
healthy
glab_say rev-tok personal_access_tokens/self 403 '{"message":"403 Forbidden"}'
status_of "$GL"
check "tokens gitlab: a 401 and a 403 are the same 'unreadable', and status fails" \
  "$(printf '%s' "$got401" | grep -q unreadable && printf '%s\n' "$OUT" | grep '^review' | grep -q unreadable && [ "$rc401" != 0 ] && [ "$RC" != 0 ] && echo 0 || echo 1)"
healthy
forget_all
status_of "$GL"
check "tokens gitlab: a token missing is said, with the command that makes it" \
  "$(printf '%s\n' "$OUT" | grep -q '^review  missing — ola-workflow-tokens setup review' && [ "$RC" != 0 ] && echo 0 || echo 1)"

# discreet: the base token is the human's, and may not read itself.
healthy
glab_say bot-tok personal_access_tokens/self 403 '{"error":"insufficient_granular_scope"}'
status_of "$GL_DISCREET"
check "tokens gitlab: discreet, a base token that cannot read itself is not a warning, and says why" \
  "$(printf '%s\n' "$OUT" | grep '^base' | grep -qF 'expires: not readable' && [ "$(warns)" = 0 ] && echo 0 || echo 1)"

# ------------------------------------------------- GitHub: the token of the project's owner
# One set of tokens per owner: `ola-workflow-<kind>-<owner>`, the key with no owner kept as a
# fallback. A project's owner is read from its remote, validated, and written in lower case.
ORG=$(remote_project org '{"mode":"integrated"}' git@github.com:Incubateur-Territoires/foo.git)
PERSO=$(remote_project perso '{"mode":"integrated"}' git@github.com:olaurendeau/bar.git)
UNDERSCORE=$(remote_project underscore '{"mode":"integrated"}' git@github.com:o_x/r.git)
LOCALPATH=$(remote_project localpath '{"mode":"integrated"}' "$WORK/some/where")
SUBGROUP=$(remote_project subgroup '{"mode":"integrated"}' git@github.com:a/b/c.git)
ALIAS=$(remote_project alias '{"mode":"integrated"}' git@github-perso:Olaurendeau/bar.git)
ORG_DISCREET=$(remote_project orgdiscreet '{"mode":"discreet"}' git@github.com:Incubateur-Territoires/foo.git)
store_owner() { printf '%s' "$3" >"$KEYCHAIN/ola-workflow-$1-$2"; } # store_owner <kind> <owner> <token>

for case_ in "$ORG|incubateur-territoires foo" "$PERSO|olaurendeau bar" "$ALIAS|olaurendeau bar" \
             "$UNDERSCORE|" "$LOCALPATH|" "$SUBGROUP|" "$NOWHERE|"; do
  dir=${case_%%|*} want=${case_#*|}
  got=$(ola_github_owner_repo "$dir"); rc=$?
  if [ -z "$want" ]; then
    check "github owner: $(basename "$dir") names no owner" "$([ "$rc" != 0 ] && [ -z "$got" ] && echo 0 || echo 1)"
  else
    check "github owner: $(basename "$dir") is '$want', in lower case" "$(is "$got" "$want")"
  fi
done
check "github owner: ola_github_owner_ok takes letters, digits and dashes only" \
  "$(ola_github_owner_ok a-B-9 && ! ola_github_owner_ok o_x && ! ola_github_owner_ok '' && ! ola_github_owner_ok 'a b' && ! ola_github_owner_ok 'a/b' && echo 0 || echo 1)"
check "github owner: a service has the owner after the kind, and none without one" \
  "$([ "$(ola_token_service base)" = ola-workflow-base ] && [ "$(ola_token_service base acme)" = ola-workflow-base-acme ] && echo 0 || echo 1)"

# H2: each project sources the token of its own owner, and the file never holds one.
forget_all
store_owner base incubateur-territoires org-base
store_owner base olaurendeau perso-base
for pair in "$ORG|org-base" "$PERSO|perso-base" "$ORG_DISCREET|org-base"; do
  dir=${pair%%|*} want=${pair#*|}
  env=$(gitlab_session "$dir")
  check "github owner: $(basename "$dir") sources its owner's token, says nothing, and the file holds no token" \
    "$([ "$(sourced_var "$env" GH_TOKEN)" = "$want" ] && [ ! -s "$WORK/said" ] && ! grep -qE 'org-base|perso-base' "$env" && echo 0 || echo 1)"
done
env=$(gitlab_session "$ORG")
check "github owner: the owner is in lower case in the line" \
  "$(grep -q 'ola-workflow-base-incubateur-territoires ola-workflow-base' "$env" && ! grep -q Incubateur "$env" && echo 0 || echo 1)"

# H2: merge and review go through with-token.sh with the token of the owner of the folder.
store_owner merge incubateur-territoires org-merge
store_owner merge olaurendeau perso-merge
store_owner review incubateur-territoires org-review
store_owner review olaurendeau perso-review
for pair in "$ORG|merge|org-merge" "$PERSO|merge|perso-merge" "$ORG|review|org-review" "$PERSO|review|perso-review"; do
  IFS='|' read -r dir kind want <<<"$pair"
  out=$(cd "$dir" && GH_TOKEN=session-token bash "$ROOT/hooks/lib/with-token.sh" github "$kind" printenv GH_TOKEN 2>&1)
  check "github owner: with-token $kind in $(basename "$dir") lends $want" "$(is "$out" "$want")"
done

# H4: the key with no owner serves when the owner's is missing or empty, and loses to it otherwise.
forget_all
store base legacy-base
store merge legacy-merge
for dir in "$ORG" "$PERSO"; do
  env=$(gitlab_session "$dir")
  check "github owner: $(basename "$dir") with only the old key exports it and says nothing" \
    "$([ "$(sourced_var "$env" GH_TOKEN)" = legacy-base ] && [ ! -s "$WORK/said" ] && echo 0 || echo 1)"
done
out=$(cd "$ORG" && bash "$ROOT/hooks/lib/with-token.sh" github merge printenv GH_TOKEN 2>&1)
check "github owner: with-token with only the old key lends it" "$(is "$out" legacy-merge)"
store_owner base incubateur-territoires org-base
env=$(gitlab_session "$ORG")
check "github owner: with both keys the owner's wins" "$(is "$(sourced_var "$env" GH_TOKEN)" org-base)"
env=$(gitlab_session "$PERSO")
check "github owner: ... and another owner still gets the old key" "$(is "$(sourced_var "$env" GH_TOKEN)" legacy-base)"
store_owner base incubateur-territoires ""
store_owner merge incubateur-territoires ""
env=$(gitlab_session "$ORG")
check "github owner: an empty key of the owner yields to the old one, never an empty GH_TOKEN" \
  "$([ "$(sourced_var "$env" GH_TOKEN)" = legacy-base ] && [ ! -s "$WORK/said" ] && echo 0 || echo 1)"
out=$(cd "$ORG" && bash "$ROOT/hooks/lib/with-token.sh" github merge printenv GH_TOKEN 2>&1)
check "github owner: with-token, an empty key of the owner yields to the old one" "$(is "$out" legacy-merge)"
check "github owner: ola_github_token_which names the service that served, the old one here" \
  "$(is "$(ola_github_token_which merge incubateur-territoires)" ola-workflow-merge)"
store_owner merge incubateur-territoires org-merge
check "github owner: ... and the owner's once it holds a token" \
  "$(is "$(ola_github_token_which merge incubateur-territoires)" ola-workflow-merge-incubateur-territoires)"

# H3: no key at all, the sentinel and the exact text; with-token refuses and runs nothing.
forget_all
env=$(gitlab_session "$ORG")
check "github owner: no key, GH_TOKEN is the rejected value" "$(is "$(sourced_var "$env" GH_TOKEN)" ola-workflow-has-no-base-token)"
check "github owner: no key, the session says so, word for word" \
  "$(is "$(cat "$WORK/said")" "ola-workflow: there is no base GitHub token in the keychain for incubateur-territoires, so every gh call of this session will fail with a 401. Tell the human to run: ola-workflow-tokens setup --owner incubateur-territoires")"
out=$(cd "$ORG" && bash "$ROOT/hooks/lib/with-token.sh" github merge printenv GH_TOKEN 2>"$WORK/err"); rc=$?
check "github owner: with-token with no merge key runs nothing, exit 3, and says so word for word" \
  "$([ "$rc" = 3 ] && [ -z "$out" ] && [ "$(cat "$WORK/err")" = "ola-workflow: there is no 'merge' token in the keychain for incubateur-territoires, so this command was not run. The human runs: ola-workflow-tokens setup --owner incubateur-territoires merge" ] && echo 0 || echo 1)"

# No owner readable (no remote, an invalid name, a local path, a subgroup): the line and the
# messages are those of before, byte for byte.
OLD_LINE='export GH_TOKEN="$(security find-generic-password -s ola-workflow-base -a ola-workflow -w 2>/dev/null)"; [ -n "$GH_TOKEN" ] || export GH_TOKEN=ola-workflow-has-no-base-token'
for dir in "$INTEGRATED" "$DISCREET" "$UNDERSCORE" "$LOCALPATH" "$SUBGROUP"; do
  env=$(gitlab_session "$dir")
  check "github owner: $(basename "$dir") has no owner, the line is the old one and the message too" \
    "$([ "$(cat "$env")" = "$OLD_LINE" ] && [ "$(cat "$WORK/said")" = "ola-workflow: there is no base GitHub token in the keychain, so every gh call of this session will fail with a 401. Tell the human to run: ola-workflow-tokens setup" ] && echo 0 || echo 1)"
done
out=$(cd "$UNDERSCORE" && bash "$ROOT/hooks/lib/with-token.sh" github merge printenv GH_TOKEN 2>&1); rc=$?
check "github owner: with-token without an owner says the old text" \
  "$([ "$rc" = 3 ] && [ "$out" = "ola-workflow: there is no 'merge' token in the keychain, so this command was not run. The human runs: ola-workflow-tokens setup merge" ] && echo 0 || echo 1)"
store base legacy-base
env=$(gitlab_session "$UNDERSCORE")
check "github owner: an invalid owner gets the old key, and nothing of it reaches the line" \
  "$([ "$(sourced_var "$env" GH_TOKEN)" = legacy-base ] && ! grep -q 'o_x' "$env" && echo 0 || echo 1)"

# H3, in the brief: an agent reads it before its first gh call, so a missing base token of the
# owner is said under "What stops you", with the same words as the session (compared with
# what the session said, then with the text expected) and with no call to the network.
BRIEF=$ROOT/bin/ola-workflow-brief
ORG_OFF=$(remote_project orgoff '{"mode":"integrated","github_tokens":"off"}' git@github.com:Incubateur-Territoires/foo.git)
NOREMOTE=$(project noremote '{"mode":"integrated"}')
WANT_BRIEF='ola-workflow: there is no base GitHub token in the keychain for incubateur-territoires, so every gh call of this session will fail with a 401. Tell the human to run: ola-workflow-tokens setup --owner incubateur-territoires'
brief_says() { # brief_says <dir> → 0 when the brief of that project holds the sentence of a missing token
  "$BRIEF" "$1" 2>&1 | grep -qF 'there is no base GitHub token in the keychain'
}
brief_says_nothing() { # brief_says_nothing <dir> → 0 when the brief renders What stops you, without that sentence
  # Both halves: a brief that renders nothing (it refused, it broke) holds no sentence either,
  # and would pass a test that only looked for the sentence's absence.
  local out
  out=$("$BRIEF" "$1" 2>&1) && printf '%s\n' "$out" | grep -qx '## What stops you' &&
    ! printf '%s\n' "$out" | grep -qF 'there is no base GitHub token in the keychain'
}
forget_all
for dir in "$ORG" "$ORG_DISCREET"; do
  gitlab_session "$dir" >/dev/null
  said=$(cat "$WORK/said")
  out=$("$BRIEF" "$dir" 2>&1)
  check "brief: $(basename "$dir") with no key, What stops you opens on the sentence, the session's and the expected one" \
    "$([ "$said" = "$WANT_BRIEF" ] && [ "$(printf '%s\n' "$out" | grep -A1 -x '## What stops you' | tail -n 1)" = "$said" ] && [ "$(printf '%s\n' "$out" | grep -cxF "$said")" = 1 ] && echo 0 || echo 1)"
done
out=$("$BRIEF" "$ORG" 2>&1)
check "brief: the sentence is followed by a blank line, then the rules" \
  "$([ "$(printf '%s\n' "$out" | grep -A3 -x '## What stops you' | sed -n 3p)" = "" ] && printf '%s\n' "$out" | grep -A3 -x '## What stops you' | sed -n 4p | grep -q '^GitHub refuses' && echo 0 || echo 1)"
store_owner base incubateur-territoires org-base
check "brief: the owner's own key is there, no sentence" "$(brief_says_nothing "$ORG" && echo 0 || echo 1)"
forget_all
store base legacy-base
check "brief: only the old key, no sentence (the fallback serves)" "$(brief_says_nothing "$ORG" && echo 0 || echo 1)"
forget_all
store_owner merge incubateur-territoires org-merge
check "brief: another kind's key is not the base token, the sentence stays" "$(brief_says "$ORG" && echo 0 || echo 1)"
forget_all
check "brief: github_tokens off, no sentence" "$(brief_says_nothing "$ORG_OFF" && echo 0 || echo 1)"
# No test for a GitLab project here: the brief refuses one (exit 1, no What stops you), so a
# "no sentence" check on it could never fail, whatever the sentence does.
for dir in "$NOREMOTE" "$UNDERSCORE" "$LOCALPATH" "$SUBGROUP"; do
  check "brief: $(basename "$dir") names no owner, no sentence (the old one stays the session's)" "$(brief_says_nothing "$dir" && echo 0 || echo 1)"
done
# No call to the network: a gh, a curl and a glab that record they were called.
mkdir -p "$WORK/netbin"
for tool in gh curl glab; do
  printf '#!/usr/bin/env bash\necho "%s $*" >>"%s/netcalls"\nexit 1\n' "$tool" "$WORK" >"$WORK/netbin/$tool"
  chmod +x "$WORK/netbin/$tool"
done
: >"$WORK/netcalls"
PATH="$WORK/netbin:$PATH" "$BRIEF" "$ORG" >/dev/null 2>&1
PATH="$WORK/netbin:$PATH" "$BRIEF" "$ORG_DISCREET" >/dev/null 2>&1
check "brief: the sentence is read from the keychain, gh, curl and glab are never called" "$([ ! -s "$WORK/netcalls" ] && echo 0 || echo 1)"
# Only the presence of a token is read: the secret never reaches the brief.
store_owner base incubateur-territoires SECRET-VALUE-9
check "brief: a token present is not printed" "$("$BRIEF" "$ORG" 2>&1 | grep -q SECRET-VALUE-9 && echo 1 || echo 0)"
forget_all

# tests/run.sh gives every suite a keychain that holds nothing, so that the brief of a test
# project with a GitHub remote does not depend on the keychain of the machine running them.
# A suite that makes its own fake in front (this one does) keeps seeing its own.
RUNTREE=$WORK/runtree
mkdir -p "$RUNTREE/tests" "$RUNTREE/scripts" "$RUNTREE/own"
cp "$ROOT/tests/run.sh" "$RUNTREE/tests/run.sh"
cp "$ROOT/scripts/scratch.sh" "$RUNTREE/scripts/scratch.sh"
cat >"$RUNTREE/tests/a.test.sh" <<'EOF_SUITE'
#!/usr/bin/env bash
security find-generic-password -s ola-workflow-base -a ola-workflow -w >/dev/null 2>&1
echo "ok security finds nothing: exit $?"
echo "all 1 tests passed"
EOF_SUITE
cat >"$RUNTREE/tests/b.test.sh" <<'EOF_SUITE'
#!/usr/bin/env bash
printf '#!/bin/sh\necho own\n' >"$OWN/security"
chmod +x "$OWN/security"
echo "ok its own security is first: $(PATH="$OWN:$PATH" security)"
# What stands right behind it has to be the one run.sh put there: the order of a PATH is the
# shell's, and says nothing of whether run.sh put anything in it.
behind=$(PATH="$OWN:$PATH"; type -a security | sed -n 2p | sed 's/^security is //')
"$behind" >/dev/null 2>&1
echo "ok behind it, run.sh's security finds nothing: exit $?"
echo "all 2 tests passed"
EOF_SUITE
chmod +x "$RUNTREE/tests/"*.sh
store base machine-token
out=$(OWN=$RUNTREE/own bash "$RUNTREE/tests/run.sh" 2>&1); rc=$?
check "run.sh: a suite it runs finds nothing in the keychain, even when the machine holds a token" \
  "$([ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'ok security finds nothing: exit 44' && echo 0 || echo 1)"
check "run.sh: a suite's own fake security is still the first, with the one of run.sh right behind it" \
  "$(printf '%s\n' "$out" | grep -qx 'ok its own security is first: own' && printf '%s\n' "$out" | grep -qx "ok behind it, run.sh's security finds nothing: exit 44" && echo 0 || echo 1)"
forget_all

# ----------------------------------------- ola-workflow-tokens: setup, url and status per owner
# The command is the human's: the fake `security` stores what is pasted on its standard input,
# the fake `open` writes down the address it was given, the fake `gh` knows the tokens `gh-*`.
OWNER_ORG_URL='https://github.com/settings/personal-access-tokens/new?name=ola-workflow+base+incubateur-territoires&description=every+agent%3B+cannot+merge+or+write+a+status&target_name=incubateur-territoires&expires_in=90&metadata=read&contents=read&pull_requests=write&issues=write&statuses=read&actions=read'

# GitHub limits the name of a token to 40 characters. The one pre-filled is
# `ola-workflow <kind> <owner>`; an owner that does not fit is cut, and ends with a hash of the
# whole owner, so that two owners with the same beginning keep two names. The service in the
# keychain, which does not depend on the name, keeps the whole owner.
name_of() { # name_of <url> → the pre-filled name, spaces restored
  printf '%s' "$1" | sed -n 's/.*[?&]name=\([^&]*\).*/\1/p' | tr '+' ' '
}
for n in 20 21 22 23; do
  owner=$(printf 'abcdefghijklmnopqrstuvwxyz' | cut -c1-$n)
  for kind in base merge review; do
    URL=$(tokens "$NOWHERE" url "$kind" --owner "$owner")
    NAME=$(name_of "$URL")
    head="ola-workflow $kind "
    if [ $((${#head} + n)) -le 40 ]; then ok=$([ "$NAME" = "$head$owner" ] && echo 0 || echo 1)
    else cut=$(printf '%s' "$owner" | cut -c1-$((40 - ${#head} - 7)))
      ok=$(printf '%s' "$NAME" | grep -qE "^$head$cut-[0-9a-f]{6}\$" && echo 0 || echo 1); fi
    check "tokens owner: the name for $kind and an owner of $n characters fits in 40 ($(printf '%s' "$NAME" | wc -c | tr -d ' '))" \
      "$([ "${#NAME}" -le 40 ] && [ "$ok" = 0 ] && printf '%s' "$URL" | grep -qF "&target_name=$owner&" && echo 0 || echo 1)"
  done
done
# Two owners with the same beginning: two names, each of at most 40 characters, the resource
# owner whole, the name the same each time.
for kind in base merge review; do
  URL1=$(tokens "$NOWHERE" url "$kind" --owner incubateur-territoires)
  URL2=$(tokens "$NOWHERE" url "$kind" --owner incubateur-territoires-dev)
  URL3=$(tokens "$NOWHERE" url "$kind" --owner incubateur-territoires-dev)
  N1=$(name_of "$URL1"); N2=$(name_of "$URL2")
  check "tokens owner: $kind, two owners of the same beginning keep two names of 40 characters at most" \
    "$([ "$N1" != "$N2" ] && [ "${#N1}" -le 40 ] && [ "${#N2}" -le 40 ] && [ "$URL2" = "$URL3" ] && printf '%s' "$URL1" | grep -qF '&target_name=incubateur-territoires&' && printf '%s' "$URL2" | grep -qF '&target_name=incubateur-territoires-dev&' && echo 0 || echo 1)"
done
# A cut that falls right after a dash does not leave two dashes in a row before the hash.
URL=$(tokens "$NOWHERE" url merge --owner abcdefghijklm-opqrstuvwx)
check "tokens owner: url merge for an owner cut right after a dash keeps a single dash before the hash" \
  "$([ "$(name_of "$URL")" = 'ola-workflow merge abcdefghijklm-808f84' ] && printf '%s' "$URL" | grep -qF '&target_name=abcdefghijklm-opqrstuvwx&' && echo 0 || echo 1)"
URL=$(tokens "$NOWHERE" url review --owner incubateur-territoires)
check "tokens owner: url review for incubateur-territoires is cut to 40 characters, with its hash, the resource owner whole" \
  "$([ "$(name_of "$URL")" = 'ola-workflow review incubateur-te-e8a8a8' ] && printf '%s' "$URL" | grep -qF '&target_name=incubateur-territoires&' && echo 0 || echo 1)"
URL=$(tokens "$NOWHERE" url base --owner incubateur-territoires)
check "tokens owner: url base for incubateur-territoires fits whole in 40 characters" \
  "$([ "$(name_of "$URL")" = 'ola-workflow base incubateur-territoires' ] && echo 0 || echo 1)"
fresh
OUT=$(printf 'gh-x\n' | tokens "$NOWHERE" setup review --owner incubateur-territoires)
check "tokens owner: setup review for a 22-character owner opens the cut name and stores under the whole owner" \
  "$([ "$(name_of "$(cat "$WORK/opened")")" = 'ola-workflow review incubateur-te-e8a8a8' ] && [ "$(cat "$KEYCHAIN/ola-workflow-review-incubateur-territoires" 2>/dev/null)" = gh-x ] && printf '%s\n' "$OUT" | grep -qx '   stored as ola-workflow-review-incubateur-territoires.' && echo 0 || echo 1)"

# H1: the four lines, in order, the address, the service.
fresh
OUT=$(printf 'gh-org-base\n' | tokens "$ORG" setup base)
RC=$?
WANT="== base (owner: incubateur-territoires) — every agent; cannot merge or write a status
   On the form, set 'Resource owner' to: incubateur-territoires
   Then choose 'Only select repositories' and pick each project of incubateur-territoires that has a profile.
   Permissions: metadata=read contents=read pull_requests=write issues=write statuses=read actions=read
   $OWNER_ORG_URL
   Paste the token at the prompt (twice; nothing is echoed).
   stored as ola-workflow-base-incubateur-territoires.

Owner incubateur-territoires (this project: incubateur-territoires/foo)
base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC, can write to incubateur-territoires/foo
merge   missing — ola-workflow-tokens setup --owner incubateur-territoires merge
review  missing — ola-workflow-tokens setup --owner incubateur-territoires review"
check "tokens owner: setup base in a project of an organisation, word for word" "$(is "$OUT" "$WANT")"
check "tokens owner: the service created is the owner's, in lower case, and no other" \
  "$([ "$(cat "$KEYCHAIN/ola-workflow-base-incubateur-territoires")" = gh-org-base ] && [ "$(ls "$KEYCHAIN")" = ola-workflow-base-incubateur-territoires ] && echo 0 || echo 1)"
check "tokens owner: the form opened is pre-filled with the name and the resource owner" "$(is "$(cat "$WORK/opened")" "$OWNER_ORG_URL")"
check "tokens owner: the token is in no printed line" "$(printf '%s' "$OUT" | grep -q 'gh-org-base' && echo 1 || echo 0)"
check "tokens owner: the four lines of the specification come in its order" \
  "$(printf '%s\n' "$OUT" | grep -n '^== base\|Resource owner\|Then choose\|stored as' | cut -d: -f1 | tr '\n' ' ' | grep -q '^1 2 3 7 $' && echo 0 || echo 1)"

# --owner names the owner whatever the folder, in any case, anywhere among the arguments.
fresh
OUT=$(printf 'gh-x\n' | tokens "$ORG" setup --owner Olaurendeau merge)
check "tokens owner: --owner is lower-cased, stored for that owner, the header has no project" \
  "$([ "$(cat "$KEYCHAIN/ola-workflow-merge-olaurendeau" 2>/dev/null)" = gh-x ] && printf '%s\n' "$OUT" | grep -q '^Owner olaurendeau$' && echo 0 || echo 1)"
fresh
OUT=$(printf 'gh-x\n' | tokens "$NOWHERE" setup review --owner acme)
check "tokens owner: --owner after the kind, outside a project" \
  "$([ "$(cat "$KEYCHAIN/ola-workflow-review-acme" 2>/dev/null)" = gh-x ] && echo 0 || echo 1)"
fresh
OUT=$(printf 'gh-x\n' | tokens "$ORG" setup --owner incubateur-territoires merge)
check "tokens owner: --owner naming the project's owner keeps the project in the header" \
  "$(printf '%s\n' "$OUT" | grep -q '^Owner incubateur-territoires (this project: incubateur-territoires/foo)$' && echo 0 || echo 1)"

# Refusals: the text word for word, code 2, nothing stored, the form not opened.
fresh
for bad in 'a b' '../x' '' 'a/b' 'o_x' 'Ab c'; do
  OUT=$(printf 'gh-x\n' | tokens "$ORG" setup --owner "$bad" base)
  RC=$?
  check "tokens owner: setup --owner '$bad' is refused, code 2, nothing stored, nothing opened" \
    "$([ "$RC" = 2 ] && [ "$OUT" = "ola-workflow-tokens: '$bad' is not a GitHub owner name." ] && [ -z "$(ls "$KEYCHAIN")" ] && [ ! -e "$WORK/opened" ] && echo 0 || echo 1)"
  OUT=$(tokens "$ORG" url base --owner "$bad")
  RC=$?
  check "tokens owner: url --owner '$bad' is refused the same way" \
    "$([ "$RC" = 2 ] && [ "$OUT" = "ola-workflow-tokens: '$bad' is not a GitHub owner name." ] && echo 0 || echo 1)"
done
OUT=$(tokens "$ORG" status --owner 'a b')
RC=$?
check "tokens owner: status --owner 'a b' is refused the same way" "$([ "$RC" = 2 ] && [ "$OUT" = "ola-workflow-tokens: 'a b' is not a GitHub owner name." ] && echo 0 || echo 1)"
OUT=$(tokens "$ORG" setup base --owner)
RC=$?
check "tokens owner: --owner with no value is a usage error, code 2" "$([ "$RC" = 2 ] && [ -z "$(ls "$KEYCHAIN")" ] && echo 0 || echo 1)"

OUT=$(tokens "$ORG" bogus; echo "rc=$?")
RC=${OUT##*rc=}
OUT=${OUT%rc=*}
BLANK_END=0
case $OUT in *$'\n\n') BLANK_END=1 ;; esac
check "tokens owner: usage says the three commands and ends on text, not on an empty line, code 2" \
  "$([ "$RC" = 2 ] && [ "$BLANK_END" = 0 ] && printf '%s\n' "$OUT" | grep -q -- '--owner <owner>' && echo 0 || echo 1)"

NO_PROFILE="ola-workflow-tokens: no owner: this folder has no ola-workflow profile. Run it in a project, or pass --owner <owner>."
NO_REMOTE_OWNER="ola-workflow-tokens: no owner: this project's remote names no GitHub owner. Pass --owner <owner>."
OUT=$(printf 'gh-x\n' | tokens "$NOWHERE" setup base)
RC=$?
check "tokens owner: setup outside a project and without --owner is refused, code 2" \
  "$([ "$RC" = 2 ] && [ "$OUT" = "$NO_PROFILE" ] && [ -z "$(ls "$KEYCHAIN")" ] && [ ! -e "$WORK/opened" ] && echo 0 || echo 1)"
OUT=$(tokens "$NOWHERE" url base)
RC=$?
check "tokens owner: url outside a project and without --owner is refused, code 2" "$([ "$RC" = 2 ] && [ "$OUT" = "$NO_PROFILE" ] && echo 0 || echo 1)"
for dir in "$GITHUB" "$UNDERSCORE" "$LOCALPATH" "$SUBGROUP"; do
  OUT=$(printf 'gh-x\n' | tokens "$dir" setup base)
  RC=$?
  check "tokens owner: setup in $(basename "$dir"), whose remote names no owner, is refused, code 2, nothing stored" \
    "$([ "$RC" = 2 ] && [ "$OUT" = "$NO_REMOTE_OWNER" ] && [ -z "$(ls "$KEYCHAIN")" ] && [ ! -e "$WORK/opened" ] && echo 0 || echo 1)"
  OUT=$(tokens "$dir" url base)
  RC=$?
  check "tokens owner: url in $(basename "$dir") is refused the same way" "$([ "$RC" = 2 ] && [ "$OUT" = "$NO_REMOTE_OWNER" ] && echo 0 || echo 1)"
done
OUT=$(printf 'gh-x\n' | tokens "$GITHUB" setup --owner acme base)
check "tokens owner: --owner makes setup work in a project whose remote names no owner" \
  "$([ "$(cat "$KEYCHAIN/ola-workflow-base-acme" 2>/dev/null)" = gh-x ] && echo 0 || echo 1)"

# An interrupted setup stores nothing for that kind.
fresh
OUT=$(tokens "$ORG" setup base </dev/null)
RC=$?
check "tokens owner: an interrupted setup says 'not stored', code 1, and keeps nothing" \
  "$([ "$RC" = 1 ] && printf '%s\n' "$OUT" | tail -n 1 | grep -qx '   not stored' && [ -z "$(ls "$KEYCHAIN")" ] && echo 0 || echo 1)"

# GitLab: --owner is not for it.
for sub in "setup base" "url base" "status"; do
  # shellcheck disable=SC2086
  OUT=$(tokens "$GL" $sub --owner acme)
  RC=$?
  check "tokens owner: '$sub --owner' in a GitLab project is a usage error, code 2" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
done

# H4, H6: status says the truth per owner.
fresh
store_owner base incubateur-territoires gh-org-base
store_owner merge incubateur-territoires gh-expired
store base gh-legacy-base
store review gh-legacy-review
OUT=$(tokens "$ORG" status)
RC=$?
WANT="Owner incubateur-territoires (this project: incubateur-territoires/foo)
base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC, can write to incubateur-territoires/foo
merge   present, but GitHub rejects it (expired or revoked?)
review  missing — ola-workflow-tokens setup --owner incubateur-territoires review
base (no owner) ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)
review (no owner) ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)"
check "tokens owner: status in a project, the owner's keys first, then the old ones that exist, word for word" "$(is "$OUT" "$WANT")"
check "tokens owner: ... and fails when a line is missing or rejected" "$(is "$RC" 1)"

# A key missing for the owner is missing even when the old key serves as a fallback; and a
# healthy owner, with no old key at all, is silent about the old ones and succeeds.
fresh
store base gh-legacy-base
OUT=$(tokens "$ORG" status)
check "tokens owner: the owner's key missing is said, though the old one serves" \
  "$(printf '%s\n' "$OUT" | grep -qx 'base    missing — ola-workflow-tokens setup --owner incubateur-territoires base' && printf '%s\n' "$OUT" | grep -q '^base (no owner) ok' && echo 0 || echo 1)"
fresh
for kind in base merge review; do store_owner "$kind" olaurendeau gh-$kind; done
OUT=$(tokens "$PERSO" status)
RC=$?
WANT="Owner olaurendeau (this project: olaurendeau/bar)
base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC, can write to olaurendeau/bar
merge   ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)
review  ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)"
check "tokens owner: status of a healthy owner, no old key shown, code 0" "$([ "$OUT" = "$WANT" ] && [ "$RC" = 0 ] && echo 0 || echo 1)"

# --owner for another owner, in a project or outside: the header has no project.
OUT=$(tokens "$PERSO" status --owner Incubateur-Territoires)
check "tokens owner: status --owner for another owner has no project in the header, and checks that owner" \
  "$([ "$(printf '%s\n' "$OUT" | head -n 1)" = 'Owner incubateur-territoires' ] && printf '%s\n' "$OUT" | grep -qx 'base    missing — ola-workflow-tokens setup --owner incubateur-territoires base' && echo 0 || echo 1)"
OUT=$(tokens "$NOWHERE" status --owner olaurendeau)
RC=$?
check "tokens owner: status --owner works outside a project" \
  "$([ "$(printf '%s\n' "$OUT" | head -n 1)" = 'Owner olaurendeau' ] && [ "$RC" = 0 ] && echo 0 || echo 1)"

# Outside a project, without --owner: the old keys, then the sentence.
fresh
store base gh-legacy-base
OUT=$(tokens "$NOWHERE" status)
RC=$?
WANT="base (no owner) ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)
Run it in a project, or pass --owner <owner>, to check a token for an owner."
check "tokens owner: status outside a project shows the old keys and the sentence, code 0" "$([ "$OUT" = "$WANT" ] && [ "$RC" = 0 ] && echo 0 || echo 1)"
fresh
OUT=$(tokens "$NOWHERE" status)
RC=$?
check "tokens owner: ... with no old key, only the sentence" \
  "$([ "$OUT" = 'Run it in a project, or pass --owner <owner>, to check a token for an owner.' ] && [ "$RC" = 0 ] && echo 0 || echo 1)"
store base gh-expired
OUT=$(tokens "$NOWHERE" status)
RC=$?
check "tokens owner: ... an old key GitHub rejects fails status" \
  "$(printf '%s\n' "$OUT" | grep -qx 'base (no owner) present, but GitHub rejects it (expired or revoked?)' && [ "$RC" = 1 ] && echo 0 || echo 1)"
OUT=$(tokens "$GITHUB" status)
RC=$?
check "tokens owner: a project whose remote names no owner has no owner to check, and is told so, not to run it in a project" \
  "$([ "$(printf '%s\n' "$OUT" | tail -n 1)" = "This project's remote names no GitHub owner. Pass --owner <owner> to check a token for an owner." ] && ! printf '%s' "$OUT" | grep -q 'Run it in a project' && [ "$RC" = 1 ] && echo 0 || echo 1)"

# ------------------------------------------------- the write probe at the start of a session
# Docs/decisions/0019-github-write-probe-measured.md is the form: `gh api --hostname github.com
# -i -X POST repos/<owner>/<repo>/pulls --input -`, the body `{}` on the standard input, and
# its table: 422 can, 403 cannot, anything else (404 included) unknown. Its Evidence is where
# the absence of effect is proved, by a measurement against GitHub; this is where the form is
# pinned, argument by argument. The fake `gh` is driven by FAKE_GH and writes down what it
# receives; it sits in front of the fake of the section above for these calls only.
PROBE_BIN=$WORK/probe-bin
PROBE_LOG=$WORK/probe-log
mkdir -p "$PROBE_BIN" "$PROBE_LOG"
export PROBE_LOG
cat >"$PROBE_BIN/gh" <<'EOF'
#!/usr/bin/env bash
echo x >>"$PROBE_LOG/calls"
printf '%s\n' "$@" >"$PROBE_LOG/argv"
cat >"$PROBE_LOG/stdin"
printf '%s' "$PWD" >"$PROBE_LOG/pwd"
printf '%s|%s|%s|%s' "${GH_TOKEN-}" "${GH_PROMPT_DISABLED-}" "${GH_NO_UPDATE_NOTIFIER-}" "${GH_DEBUG-unset}" >"$PROBE_LOG/env"
case $FAKE_GH in
  offline) echo 'dial tcp: no route to host' >&2; exit 1 ;;
  sleep) echo $$ >"$PROBE_LOG/pids"; sleep 10 & echo $! >>"$PROBE_LOG/pids"; wait; exit 0 ;;
  *) printf 'HTTP/2.0 %s Whatever\r\nContent-Type: application/json\r\n\r\n{"message":"SECRET-FROM-GITHUB"}\n' "$FAKE_GH"; exit 1 ;;
esac
EOF
chmod +x "$PROBE_BIN/gh"

# A PATH with every tool the hook needs and no gh, for the case where gh is not installed.
NOGH_BIN=$WORK/nogh-bin
mkdir -p "$NOGH_BIN"
for tool in bash env jq git security cat dirname basename tr tail sed find kill sleep rm mktemp perl uname head readlink; do
  src=$(command -v "$tool") && ln -sf "$src" "$NOGH_BIN/$tool"
done
check "probe: the PATH without gh has no gh" "$(PATH=$NOGH_BIN command -v gh >/dev/null 2>&1 && echo 1 || echo 0)"

probe_session() { # probe_session <dir> [path] → what the hook said; the env file is $WORK/probe-env
  local dir=$1 path=${2:-$PROBE_BIN:$PATH}
  rm -f "$PROBE_LOG"/calls "$PROBE_LOG"/argv "$PROBE_LOG"/stdin "$PROBE_LOG"/pwd "$PROBE_LOG"/env "$PROBE_LOG"/pids
  : >"$WORK/probe-env"
  PATH=$path session "$dir" "$WORK/probe-env" 2>&1
}
probe_calls() { if [ -f "$PROBE_LOG/calls" ]; then wc -l <"$PROBE_LOG/calls" | tr -d ' '; else echo 0; fi; }
probe_said_is() { # probe_said_is <dir> <want> → 0 when the hook said exactly that
  local out
  out=$(probe_session "$1")
  if [ "$out" = "$2" ]; then echo 0; else echo "got: $out" >&2; echo 1; fi
}

OLD_403='ola-workflow: the base GitHub token of this session (ola-workflow-base, no owner) cannot write to incubateur-territoires/foo, so every gh write of this session will fail with a 403. Tell the human to run: ola-workflow-tokens setup --owner incubateur-territoires'
OWN_403='ola-workflow: the base GitHub token for incubateur-territoires cannot write to incubateur-territoires/foo (the organisation may not have approved it yet), so every gh write of this session will fail with a 403. Tell the human to run: ola-workflow-tokens status'

# The text, per key: the old one alone, then the owner's.
forget_all
store base probe-legacy-token
export FAKE_GH=403
check "probe: a 403 with the old key alone says the text of 'no owner', word for word" "$(probe_said_is "$ORG" "$OLD_403")"
forget_all
store_owner base incubateur-territoires probe-org-token
check "probe: a 403 with the key of the owner says 'may not have approved it', word for word" "$(probe_said_is "$ORG" "$OWN_403")"
check "probe: ... in discreet mode as in integrated (decision D1: both)" "$(probe_said_is "$ORG_DISCREET" "$OWN_403")"
store base probe-legacy-token
check "probe: both keys, the owner's is the one that served, so the text is the owner's" "$(probe_said_is "$ORG" "$OWN_403")"

# The table of decision 0019, row by row. 404 is unknown, not cannot.
forget_all
store_owner base incubateur-territoires probe-org-token
for code in 422 404 401 410 500 502 301 200; do
  export FAKE_GH=$code
  out=$(probe_session "$ORG")
  check "probe: a $code says nothing (decision 0019: only 403 is cannot)" \
    "$([ -z "$out" ] && [ "$(probe_calls)" = 1 ] && echo 0 || echo 1)"
done
export FAKE_GH=offline
out=$(probe_session "$ORG")
check "probe: offline (no status line, exit 1) says nothing" "$([ -z "$out" ] && [ "$(probe_calls)" = 1 ] && echo 0 || echo 1)"
out=$(probe_session "$ORG" "$NOGH_BIN")
check "probe: no gh on the PATH says nothing, and the session is still told nothing else" "$([ -z "$out" ] && echo 0 || echo 1)"
export FAKE_GH=403
out=$(probe_session "$ORG" "$NOGH_BIN")
check "probe: ... even where a 403 would have been said, and the session did run (it wrote the owner's line)" \
  "$([ -z "$out" ] && grep -q 'ola-workflow-base-incubateur-territoires' "$WORK/probe-env" && echo 0 || echo 1)"

# The form: argv, body, environment, folder. Decision 0019, "The probe is one call, in this
# exact form". A change to any of it is a new decision, not an edit.
export FAKE_GH=403
probe_session "$ORG" >/dev/null
WANT_ARGV='api
--hostname
github.com
-i
-X
POST
repos/incubateur-territoires/foo/pulls
--input
-'
check "probe: the argv is exactly that of decision 0019 (M06, candidate 3), the path built from owner and repo" \
  "$(is "$(cat "$PROBE_LOG/argv")" "$WANT_ARGV")"
check "probe: the body on the standard input is exactly {} (decision 0019)" "$(is "$(cat "$PROBE_LOG/stdin")" '{}')"
check "probe: the token is in gh's environment, never in its argv, and no field is added" \
  "$([ "$(cut -d'|' -f1 <"$PROBE_LOG/env")" = probe-org-token ] && ! grep -q probe-org-token "$PROBE_LOG/argv" && ! grep -qE '^-[fF]$|^--(raw-)?field$' "$PROBE_LOG/argv" && echo 0 || echo 1)"
# A process that is exec'd with the token among its arguments is written down by exec logging
# (eslogger, an EDR, ps), whatever gh then does with it. A recording `env` first on the PATH
# stands for any such program: it writes down every argument it is given, then does its job.
ENVREC_BIN=$WORK/envrec-bin
mkdir -p "$ENVREC_BIN"
cat >"$ENVREC_BIN/env" <<'EOF_ENV'
#!/bin/bash
printf '%s\n' "$@" >>"$PROBE_LOG/env-argv"
exec /usr/bin/env "$@"
EOF_ENV
chmod +x "$ENVREC_BIN/env"
rm -f "$PROBE_LOG/env-argv"
probe_session "$ORG" "$ENVREC_BIN:$PROBE_BIN:$PATH" >/dev/null
check "probe: the token is in the argument of no program the probe runs (a recording env first on the PATH sees none)" \
  "$([ "$(cut -d'|' -f1 <"$PROBE_LOG/env")" = probe-org-token ] && ! grep -q probe-org-token "$PROBE_LOG"/env-argv 2>/dev/null && echo 0 || echo 1)"
probe_session "$ORG" >/dev/null
check "probe: gh has no prompt and no notice of an update" "$(is "$(cut -d'|' -f2-3 <"$PROBE_LOG/env")" '1|1')"
check "probe: gh runs outside the project: its folder is / and not the project" \
  "$([ "$(cat "$PROBE_LOG/pwd")" = / ] && [ "$(cat "$PROBE_LOG/pwd")" != "$ORG" ] && echo 0 || echo 1)"
GH_DEBUG=api probe_session "$ORG" >/dev/null
check "probe: GH_DEBUG, which would print the token, does not reach gh" "$(is "$(cut -d'|' -f4 <"$PROBE_LOG/env")" unset)"
out=$(probe_session "$ORG")
check "probe: nothing GitHub says is printed, only the fixed message" \
  "$([ "$out" = "$OWN_403" ] && ! printf '%s' "$out" | grep -q 'SECRET-FROM-GITHUB\|probe-org-token' && echo 0 || echo 1)"
check "probe: one call per session" "$(is "$(probe_calls)" 1)"
check "probe: the file the session writes still holds no token, and the GH_TOKEN of the owner is sourced" \
  "$([ "$(sourced_var "$WORK/probe-env" GH_TOKEN)" = probe-org-token ] && ! grep -q 'probe-org-token' "$WORK/probe-env" && echo 0 || echo 1)"
check "probe: the line of GH_TOKEN is the one without a probe, byte for byte" \
  "$([ "$(cat "$WORK/probe-env")" = "$(ola_token_env_line incubateur-territoires)" ] && echo 0 || echo 1)"

# The names the probe puts in a path are checked again, whatever the caller did.
export FAKE_GH=403
for bad in 'a/b' '..' 'a b' '' 'o?x=1'; do
  rm -f "$PROBE_LOG/calls"
  got=$(PATH=$PROBE_BIN:$PATH ola_github_write_probe tok incubateur-territoires "$bad")
  check "probe: the repository '$bad' reaches no call and answers unknown" \
    "$([ "$got" = unknown ] && [ "$(probe_calls)" = 0 ] && echo 0 || echo 1)"
  rm -f "$PROBE_LOG/calls"
  got=$(PATH=$PROBE_BIN:$PATH ola_github_write_probe tok "$bad" foo)
  check "probe: the owner '$bad' reaches no call and answers unknown" \
    "$([ "$got" = unknown ] && [ "$(probe_calls)" = 0 ] && echo 0 || echo 1)"
done
got=$(PATH=$PROBE_BIN:$PATH ola_github_write_probe "" incubateur-territoires foo)
check "probe: no token reaches no call and answers unknown" "$([ "$got" = unknown ] && [ "$(probe_calls)" = 0 ] && echo 0 || echo 1)"

# No call at all: no owner, no token, off, no CLAUDE_ENV_FILE, a GitLab project.
for dir in "$NOREMOTE" "$UNDERSCORE" "$LOCALPATH" "$SUBGROUP"; do
  store base probe-legacy-token
  out=$(probe_session "$dir")
  check "probe: $(basename "$dir") names no owner, so no call" "$([ "$(probe_calls)" = 0 ] && [ -z "$out" ] && echo 0 || echo 1)"
done
forget_all
out=$(probe_session "$ORG")
check "probe: no token, no call, and only the sentence of the missing token" \
  "$([ "$(probe_calls)" = 0 ] && printf '%s' "$out" | grep -q 'there is no base GitHub token in the keychain for incubateur-territoires' && ! printf '%s' "$out" | grep -q 'cannot write' && echo 0 || echo 1)"
store_owner base incubateur-territoires probe-org-token
out=$(probe_session "$ORG_OFF")
check "probe: github_tokens off, no call, nothing said" "$([ "$(probe_calls)" = 0 ] && [ -z "$out" ] && echo 0 || echo 1)"
rm -f "$PROBE_LOG/calls"
out=$(PATH=$PROBE_BIN:$PATH session "$ORG" "" 2>&1)
check "probe: no CLAUDE_ENV_FILE, no call" "$([ "$(probe_calls)" = 0 ] && ! printf '%s' "$out" | grep -q 'cannot write' && echo 0 || echo 1)"
store base probe-legacy-token
out=$(probe_session "$GL")
check "probe: a GitLab project, no call" "$([ "$(probe_calls)" = 0 ] && ! printf '%s' "$out" | grep -q 'cannot write' && echo 0 || echo 1)"

# A gh that sleeps: the session ends within the watchdog, says nothing, and leaves no process.
export FAKE_GH=sleep
start=$(date +%s)
out=$(probe_session "$ORG")
elapsed=$(( $(date +%s) - start ))
sleep 0.5
alive=0
while read -r pid; do if kill -0 "$pid" 2>/dev/null; then alive=$((alive + 1)); fi; done <"$PROBE_LOG/pids"
check "probe: a gh that sleeps 10 s ends the session in under 5 s (${elapsed}s), says nothing" \
  "$([ "$elapsed" -lt 5 ] && [ -z "$out" ] && echo 0 || echo 1)"
check "probe: ... and neither the fake nor what it started survives ($alive alive of $(wc -l <"$PROBE_LOG/pids" | tr -d ' '))" \
  "$([ "$alive" = 0 ] && [ -s "$PROBE_LOG/pids" ] && echo 0 || echo 1)"
unset FAKE_GH
forget_all

# ---------------------------------------------- status: does the base token write to the project
# H6, H-e, H-f, H-g. The same probe as the session's (ola_github_write_probe, so the same
# argv, WANT_ARGV above): the fake `gh` of the status tests writes down each probe it receives,
# with the token it was sent, and answers as FAKE_WRITE says.
probe_writes() { if [ -f "$WORK/writes" ]; then wc -l <"$WORK/writes" | tr -d ' '; else echo 0; fi; }
write_status() { # write_status <dir> <args…> → OUT and RC; the probes of the call are in $WORK/writes
  local dir=$1
  shift
  rm -f "$WORK/writes"
  OUT=$(tokens "$dir" status "$@")
  RC=$?
}
WRITE_403='base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC, but cannot write to incubateur-territoires/foo — the organisation may not have approved it yet, or it was created for another owner: ola-workflow-tokens setup --owner incubateur-territoires base'

# The bug that started it: a token that reads, made for another owner, and a write that GitHub
# refuses. status no longer says ok, it fails, and it says which write.
fresh
for kind in base merge review; do store_owner "$kind" incubateur-territoires "gh-$kind"; done
export FAKE_WRITE=403
write_status "$ORG"
WANT="Owner incubateur-territoires (this project: incubateur-territoires/foo)
$WRITE_403
merge   ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)
review  ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)"
check "status write: a 403 on the probe says 'but cannot write', word for word, and fails" \
  "$([ "$OUT" = "$WANT" ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
check "status write: ... and nothing GitHub said is printed" "$(printf '%s' "$OUT" | grep -q SECRET-FROM-GITHUB && echo 1 || echo 0)"

# A write GitHub would refuse only for want of a body: it writes, and the rest decides the code.
export FAKE_WRITE=422
write_status "$ORG"
WANT="Owner incubateur-territoires (this project: incubateur-territoires/foo)
base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC, can write to incubateur-territoires/foo
merge   ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)
review  ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)"
check "status write: a 422 on the probe says 'can write to', and succeeds when the rest is ok" \
  "$([ "$OUT" = "$WANT" ] && [ "$RC" = 0 ] && echo 0 || echo 1)"
# The same probe as the session's: its argv, to the letter, and the token in no argument.
check "status write: the probe's argv is the one of the session, pinned above (WANT_ARGV)" \
  "$(is "$(cut -d'|' -f2- <"$WORK/writes")" "$(printf '%s' "$WANT_ARGV" | tr '\n' ' ')")"
check "status write: ... one probe, sent the base token of the owner and no other" \
  "$([ "$(probe_writes)" = 1 ] && [ "$(cut -d'|' -f1 <"$WORK/writes")" = gh-base ] && ! cut -d'|' -f2- <"$WORK/writes" | grep -q 'gh-' && echo 0 || echo 1)"
rm -f "$PROBE_LOG/env-argv"
PATH=$ENVREC_BIN:$PATH write_status "$ORG"
check "status write: the token is in the argument of no program the probe runs (a recording env first sees none)" \
  "$([ "$(probe_writes)" = 1 ] && ! grep -q 'gh-' "$PROBE_LOG"/env-argv 2>/dev/null && echo 0 || echo 1)"

# A probe that tells nothing is not a verdict: unknown (404, 401, 5xx) and offline.
for fake in 404 401 500 offline; do
  export FAKE_WRITE=$fake
  write_status "$ORG"
  check "status write: a probe answering '$fake' says '(write not checked)' for base, and succeeds" \
    "$([ "$(printf '%s\n' "$OUT" | sed -n 2p)" = 'base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)' ] && [ "$RC" = 0 ] && [ "$(probe_writes)" = 1 ] && echo 0 || echo 1)"
done

# merge and review are never probed, whatever the probe would say of them.
export FAKE_WRITE=403
fresh
for kind in merge review; do store_owner "$kind" incubateur-territoires "gh-$kind"; done
write_status "$ORG"
check "status write: with a merge and a review token and no base, no probe is made with theirs" \
  "$([ "$(probe_writes)" = 0 ] && printf '%s\n' "$OUT" | grep -qx 'merge   ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)' && printf '%s\n' "$OUT" | grep -qx 'review  ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)' && echo 0 || echo 1)"

# H-f: the repository is named only beside the project's own owner, and a project is needed.
fresh
for kind in base merge review; do store_owner "$kind" incubateur-territoires "gh-$kind"; done
export FAKE_WRITE=403
write_status "$NOWHERE" --owner incubateur-territoires
check "status write: --owner outside a project makes no probe, and says '(write not checked)'" \
  "$([ "$(probe_writes)" = 0 ] && [ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | head -n 1)" = 'Owner incubateur-territoires' ] && printf '%s\n' "$OUT" | grep -qx 'base    ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)' && echo 0 || echo 1)"
store_owner base olaurendeau gh-perso
write_status "$PERSO" --owner incubateur-territoires
check "status write: --owner for another owner than the project's makes no probe, and no project in the header" \
  "$([ "$(probe_writes)" = 0 ] && [ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | head -n 1)" = 'Owner incubateur-territoires' ] && echo 0 || echo 1)"
write_status "$ORG" --owner incubateur-territoires
check "status write: --owner for the project's own owner probes it, as with no --owner" \
  "$([ "$(probe_writes)" = 1 ] && [ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -qxF "$WRITE_403" && echo 0 || echo 1)"
write_status "$GITHUB"
check "status write: a project whose remote names no owner makes no probe" "$(is "$(probe_writes)" 0)"

# H-e: the old base key is probed where this project uses it, and not where it does not.
fresh
store base gh-legacy-base
write_status "$ORG"
check "status write: the old key alone in a project is the one the project uses, so it is probed, with its own token" \
  "$([ "$(probe_writes)" = 1 ] && [ "$(cut -d'|' -f1 <"$WORK/writes")" = gh-legacy-base ] && [ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q '^base (no owner) ok, acts as octo, expires 2099-01-01 00:00:00 UTC, but cannot write to incubateur-territoires/foo — ' && printf '%s\n' "$OUT" | grep -qx 'base    missing — ola-workflow-tokens setup --owner incubateur-territoires base' && echo 0 || echo 1)"
export FAKE_WRITE=422
write_status "$ORG"
check "status write: ... and it says 'can write to' where the old key writes, though the owner's key is still missing (code 1)" \
  "$([ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -qx 'base (no owner) ok, acts as octo, expires 2099-01-01 00:00:00 UTC, can write to incubateur-territoires/foo' && echo 0 || echo 1)"
store_owner base incubateur-territoires gh-org-base
export FAKE_WRITE=403
write_status "$ORG"
check "status write: the owner's key present, the old one is not probed: only the owner's token is sent" \
  "$([ "$(probe_writes)" = 1 ] && [ "$(cut -d'|' -f1 <"$WORK/writes")" = gh-org-base ] && printf '%s\n' "$OUT" | grep -qx 'base (no owner) ok, acts as octo, expires 2099-01-01 00:00:00 UTC (write not checked)' && echo 0 || echo 1)"
write_status "$NOWHERE"
check "status write: outside a project the old key is not probed" "$(is "$(probe_writes)" 0)"
unset FAKE_WRITE
rm -f "$WORK/writes"
forget_all

# ----------------------------------------------------- what the tokens may do
# The two rights that matter, read from the one table, so that a change to it is a change
# this suite sees.
for kind in base review; do
  case "&$(ola_token_permissions $kind)&" in
    *"&contents=write&"*) ko "the $kind token can merge (contents=write)" ;;
    *) ok "the $kind token cannot merge" ;;
  esac
done
for kind in base merge; do
  case "&$(ola_token_permissions $kind)&" in
    *"&statuses=write&"*) ko "the $kind token can write a status (statuses=write)" ;;
    *) ok "the $kind token cannot write a status" ;;
  esac
done

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total token test(s) failed"
  exit 1
fi
echo "all $total token tests passed"
