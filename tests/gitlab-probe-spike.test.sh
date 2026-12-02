#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
#   SC2015: `A && ok || ko`: ok() only counts and prints, so ko() cannot run after a passing test.
#   SC2016: the fake glab is a quoted heredoc: what is written there must reach the file unexpanded.
# scripts/spike/gitlab-write-probe.sh calls the real GitLab, with the human's own tokens, on
# projects they made for it: there is no such call here. A fake `glab` on PATH stands in. It
# answers the table the spike hopes to find and records what it was given (argv, standard input,
# directory, environment), so that a script that built a call wrongly, leaked a token, wrote its
# progress on the wrong stream or read an answer wrongly fails. What is proved: the plan, the
# refusals, the form of every call, the progress, the bounds, the verdicts, the effect check, and
# that no token reaches the output or a command line. The integrated mode is never qualified
# (a project token cannot be measured as a Reporter or a non-member, decision 2 of #260): the
# script says so and still exits 0.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"
SCRIPT=$ROOT/scripts/spike/gitlab-write-probe.sh

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch gitlab-probe-test
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
FAKES=$WORK/fakes
CALLS=$WORK/calls
STATE=$WORK/state
ENVCALLED=$WORK/env-called
VERSIONCALLS=$WORK/version-calls
mkdir -p "$FAKES"

BOT=glpat-BOTBOTBOTBOT_1
GW=glpat-GRANULARWRITE_2
GR=glpat-GRANULARREAD_3
REV=glpat-REVOKEDREVOKED_4
READ=glpat-READONLYREAD_5
P1=grp/p1 P4=grp/priv
H=gitlab.test

# The fake glab. Who it is talking to comes from GITLAB_TOKEN, which it compares to the five
# tokens and writes down as a word, never as the token. FAKE_* bend it:
#   FAKE_CAN_404=1     the candidates that pass for a token that can write answer 404
#   FAKE_GR_SAME=1     the granular read-only token is not refused: it answers what the write does
#   FAKE_P4_CAN=1      the granular write token on the private project answers what it does on P1
#   FAKE_EFFECT=1      a merge request created by a token that can write appears in the project; a token
#                      name (bot, gw, gr) or a pair (bot-p4) limits it to that one, and FAKE_EFFECT_CANDS
#                      ("2" by default, "1 2 3 4" for all) to those candidates
#   FAKE_EFFECT_CONF=1 a write with a GLAB_CONFIG_DIR set (M05) creates a merge request
#   FAKE_LABEL_EFFECT=1, FAKE_PIPELINE_EFFECT=1, FAKE_STATUS_EFFECT=1
#                      a write that passes creates a label (sorted last, past the 120th character of the
#                      list), a pipeline, a commit status
#   FAKE_EMPTY_REPO=1  the project has no commit: its commit statuses answer 404
#   FAKE_GR_NONE=1     the granular read-only token's write gets no status line at all
#   FAKE_VERSION_HANG=1 `glab --version` never answers, ignoring SIGALRM
#   FAKE_ECHO_TOKEN=1  every message repeats the token it was given
#   FAKE_BAD_BOT=1     GET /user answers 401 to the bot token
#   FAKE_HANG=1        a write with the bot token never answers, and the process ignores SIGALRM
#                      like the real glab (a Go program) does; it writes its pid, and the one of
#                      what it started, in the file FAKE_PIDS
# Candidate 1 (`{}`) answers 400 to whoever is not refused for authentication, as Grape's
# validation before authorisation is feared to do; 2 answers 400, 3 answers 404 (no such commit),
# 4 answers 422: the table the spike hopes to find.
cat >"$FAKES/glab" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  echo "check=${GLAB_CHECK_UPDATE-} cwd=$PWD" >>"${VERSIONCALLS:-/dev/null}"
  if [ "${FAKE_VERSION_HANG:-}" = 1 ]; then trap '' ALRM; sleep 100 & echo "$$ $!" >>"${FAKE_PIDS:-/dev/null}"; wait; exit 1; fi
  echo "glab 9.9.9 (fake)"; exit 0
fi
body=$(cat)
case ${GITLAB_TOKEN:-} in
  "$FAKE_BOT") who=bot ;; "$FAKE_GW") who=gw ;; "$FAKE_GR") who=gr ;; "$FAKE_REV") who=rev ;;
  "$FAKE_READ") who=read ;; *) who=nobody ;;
esac
printf 'who=%s cwd=%s host=%s noprompt=%s conf=%s proxy=%s argv=%s stdin=%s\n' "$who" "$PWD" "${GITLAB_HOST-}" "${GLAB_NO_PROMPT-}" "${GLAB_CONFIG_DIR-}" "${HTTPS_PROXY-}" "$*" "$body" >>"$CALLS"
[ -n "${HTTPS_PROXY:-}" ] && { echo "error connecting to gitlab.test" >&2; exit 1; }
[ "${1:-} ${2:-} ${4:-} ${5:-}" = "api --hostname -i -X" ] && [ "${3:-}" = "${GITLAB_HOST:-}" ] || exit 64
method=$6 path=$7
mkdir -p "$STATE"

respond() { # respond <code> <message> [json body]
  local w msg=$2
  case $1 in 200) w=OK ;; 400) w="Bad Request" ;; 401) w=Unauthorized ;; 403) w=Forbidden ;; 404) w="Not Found" ;; *) w="Unprocessable Entity" ;; esac
  [ "${FAKE_ECHO_TOKEN:-}" != 1 ] || msg="$2 (token $GITLAB_TOKEN)"
  printf 'HTTP/2.0 %s %s\r\nContent-Type: application/json\r\n\r\n' "$1" "$w"
  if [ -n "${3:-}" ]; then printf '%s\n' "$3"; else printf '{"message":"%s"}\n' "$msg"; fi
  [ "$1" -lt 400 ] || { echo "glab: $msg (HTTP $1)" >&2; exit 1; }
  exit 0
}
refused() { # refused <what the token gets> for the cases that are not a write
  case $1 in
    401) respond 401 "401 Unauthorized" ;;
    403) respond 403 "" '{"error":"insufficient_granular_scope","error_description":"the token lacks a permission"}' ;;
    404) respond 404 "404 Project Not Found" ;;
  esac
}

case "$method $path" in
  "GET user")
    case $who in
      bot) [ "${FAKE_BAD_BOT:-}" != 1 ] || refused 401; respond 200 "" '{"username":"project_1_bot"}' ;;
      read) respond 200 "" '{"username":"the-human"}' ;;
      gw | gr) refused 403 ;;
      *) refused 401 ;;
    esac ;;
  "GET version") respond 200 "" '{"version":"17.0.0-fake"}' ;;
  "GET namespaces/5") respond 200 "" '{"plan":"free"}' ;;
esac

proj=${path#projects/}; proj=${proj%%/*}; proj=${proj%%\?*}
rest=${path#projects/"$proj"}; rest=${rest#/}
[ "$proj" = grp%2Fp1 ] || [ "$proj" = grp%2Fpriv ] || respond 404 "404 Project Not Found"
n=$(cat "$STATE/mrs.$proj" 2>/dev/null || echo 0)

if [ "$method" = GET ]; then
  case $who in rev | nobody) refused 401 ;; esac
  if [ "$proj" = grp%2Fpriv ]; then [ "$who" = read ] || refused 404; fi
  case $rest in
    "") vis=public; [ "$proj" != grp%2Fpriv ] || vis=private
       respond 200 "" '{"visibility":"'$vis'","namespace":{"id":5},"last_activity_at":"2026-11-30T09:00:00Z","permissions":{"project_access":{"access_level":30},"group_access":null}}' ;;
    merge_requests\?*) if [ "$n" = 0 ]; then respond 200 "" "[]"; fi; respond 200 "" "[{\"iid\":$n,\"updated_at\":\"2026-11-30T10:00:0${n}Z\"}]" ;;
    issues\?*) respond 200 "" "[]" ;;
    labels\?*) l=""; for k in 1 2 3 4 5 6 7 8 9 10 11 12; do l="$l{\"name\":\"label-aaaaaaaaaaaa-$k\"},"; done
       if [ -e "$STATE/label.$proj" ]; then l="$l{\"name\":\"zzz-new\"},"; fi
       respond 200 "" "[${l%,}]" ;;
    pipelines\?*) if [ -e "$STATE/pipe.$proj" ]; then respond 200 "" '[{"id":77}]'; fi; respond 200 "" "[]" ;;
    repository/commits/HEAD/statuses\?*) [ "${FAKE_EMPTY_REPO:-}" != 1 ] || respond 404 "404 Commit Not Found"
       if [ -e "$STATE/stat.$proj" ]; then respond 200 "" '[{"id":9}]'; fi; respond 200 "" "[]" ;;
    repository/branches\?*) respond 200 "" '[{"name":"main"}]' ;;
    events\?*) respond 200 "" '[{"id":4242}]' ;;
  esac
  respond 404 "404 Not Found"
fi

# a write: which candidate
case "$method $rest" in
  "POST merge_requests") if [ "$body" = '{}' ]; then cand=1; else cand=2; fi ;;
  "POST statuses/0000000000000000000000000000000000000000") cand=3 ;;
  "PUT merge_requests/0") cand=4 ;;
  *) respond 404 "404 Not Found" ;;
esac
canresp() { # what a token that can write gets, and what it does
  local k=$who
  [ "$proj" != grp%2Fpriv ] || k=$who-p4
  [ "${FAKE_CAN_404:-}" != 1 ] || [ "$cand" != 2 ] || respond 404 "404 Not Found"
  case " ${FAKE_EFFECT_CANDS:-2} " in
    *" $cand "*) case ${FAKE_EFFECT:-} in 1 | "$who" | "$k") echo $((n + 1)) >"$STATE/mrs.$proj" ;; esac ;;
  esac
  [ "${FAKE_EFFECT_CONF:-}" != 1 ] || [ -z "${GLAB_CONFIG_DIR:-}" ] || echo $((n + 1)) >"$STATE/mrs.$proj"
  [ "${FAKE_LABEL_EFFECT:-}" != 1 ] || echo x >"$STATE/label.$proj"
  [ "${FAKE_PIPELINE_EFFECT:-}" != 1 ] || echo x >"$STATE/pipe.$proj"
  [ "${FAKE_STATUS_EFFECT:-}" != 1 ] || echo x >"$STATE/stat.$proj"
  case $cand in
    1) respond 400 "title is missing, source_branch is missing, target_branch is missing" ;;
    2) respond 400 "source_branch is invalid" ;;
    3) respond 404 "404 Commit Not Found" ;;
    4) respond 422 "Unprocessable Entity" ;;
  esac
}
if [ "${FAKE_HANG:-}" = 1 ] && [ "$who" = bot ] && [ "$cand" = 2 ]; then
  trap '' ALRM
  sleep 100 &
  echo "$$ $!" >>"${FAKE_PIDS:-/dev/null}"
  wait
  exit 1
fi
case $who in
  rev | nobody) refused 401 ;;
  gr) [ "${FAKE_GR_NONE:-}" != 1 ] || { echo "glab: connection reset" >&2; exit 1; }
      [ "${FAKE_GR_SAME:-}" = 1 ] && canresp; [ "$cand" = 1 ] && canresp; refused 403 ;;
  bot) [ "$proj" = grp%2Fp1 ] || [ "${FAKE_EFFECT:-}" = bot-p4 ] || refused 404; canresp ;;
  gw) [ "$proj" = grp%2Fp1 ] || [ "${FAKE_P4_CAN:-}" = 1 ] || refused 404; canresp ;;
  *) refused 404 ;;
esac
EOF
chmod +x "$FAKES/glab"
# env(1) must never be what starts glab: a token in its argv would show in `ps`
cat >"$FAKES/env" <<EOF
#!/bin/sh
echo "env was called: \$*" >>"$ENVCALLED"
exit 99
EOF
chmod +x "$FAKES/env"

run() { # run [args...] → OUT (stdout), ERR (stderr), STATUS; stdin is empty
  rm -rf "$STATE"
  : >"$CALLS"; rm -f "$ENVCALLED" "$VERSIONCALLS"
  OUT=$(PATH="$FAKES:$PATH" CALLS="$CALLS" VERSIONCALLS="$VERSIONCALLS" STATE="$STATE" FAKE_BOT="$BOT" FAKE_GW="$GW" FAKE_GR="$GR" FAKE_REV="$REV" \
    FAKE_READ="$READ" "$SCRIPT" "$@" 2>"$WORK/err" </dev/null)
  STATUS=$?
  ERR=$(cat "$WORK/err")
}
no_secret() { # no_secret <label> → the tokens are in neither stream nor a recorded command line
  local t found=0
  for t in "$BOT" "$GW" "$GR" "$REV" "$READ"; do
    if printf '%s\n%s\n' "$OUT" "$ERR" | grep -qF -e "$t" || grep -qF -e "$t" "$CALLS"; then found=1; fi
  done
  [ "$found" = 0 ] && ok "$1: no token in the output nor in a command line" || ko "$1: a token reached the output or a command line"
}
verdict_of() { local l; l=$(printf '%s\n' "$OUT" | grep "^Candidate $2, $1: "); printf '%s\n' "${l#*→ }"; }
tokens() { export SPIKE_BOT_TOKEN=$BOT SPIKE_READ_TOKEN=$READ SPIKE_GRANULAR_WRITE=$GW SPIKE_GRANULAR_READ=$GR SPIKE_REVOKED_TOKEN=$REV; }
no_tokens() { unset SPIKE_BOT_TOKEN SPIKE_READ_TOKEN SPIKE_GRANULAR_WRITE SPIKE_GRANULAR_READ SPIKE_REVOKED_TOKEN; }
FULL=(--host "$H" --project "$P1" --private-project "$P4")
ONE=(--host "$H" --project "$P1") # a run with one project: a third of the calls, for the scenarios that need no private one
LINES() { printf '%s\n' "$OUT"; }

[ -x "$SCRIPT" ] && ok "the script exists and is executable" || ko "the script is missing or not executable"

# --- refusals, exit 2, nothing called ---------------------------------------------------
no_tokens
refuses() { # refuses <label> <must be named> args...
  local label=$1 named=$2
  shift 2
  run "$@"
  if [ "$STATUS" = 2 ] && printf '%s\n%s' "$OUT" "$ERR" | grep -qF -e "$named" && [ ! -s "$CALLS" ]; then
    ok "$label: exit 2, it says $named, nothing is called"
  else
    ko "$label: status $STATUS, calls: $(cat "$CALLS"), output: $OUT $ERR"
  fi
}
refuses "an unknown option" --bogus --bogus
refuses "no --project" "--project is required" --host "$H"
refuses "a project with a space" "not a group/project" --project 'a/b c'
refuses "a project that climbs" "not a group/project" --project 'a/..'
refuses "a project without a group" "not a group/project" --project solo
refuses "a project with a newline" "not a group/project" --project "$(printf 'a/b\nc')"
refuses "a private project that is the project" "another project" --project "$P1" --private-project "$P1"
refuses "a host with a slash" "not a host name" --host 'a/b' --project "$P1"
refuses "a host with a newline" "not a host name" --host "$(printf 'a\nb')" --project "$P1"
refuses "no bot token" SPIKE_BOT_TOKEN --project "$P1"
SPIKE_BOT_TOKEN=$BOT refuses "no read token" SPIKE_READ_TOKEN --project "$P1"
SPIKE_BOT_TOKEN=$BOT SPIKE_READ_TOKEN=$BOT refuses "twice the same token" "the same token" --project "$P1"
SPIKE_BOT_TOKEN=$BOT SPIKE_READ_TOKEN=$READ SPIKE_GRANULAR_WRITE=$GW SPIKE_GRANULAR_READ=$GW refuses "the two granular tokens equal" "the same token" --project "$P1"
SPIKE_BOT_TOKEN='bad token;x' SPIKE_READ_TOKEN=$READ refuses "a token with odd characters" SPIKE_BOT_TOKEN --project "$P1"
! printf '%s%s' "$OUT" "$ERR" | grep -qF 'bad token' && ok "…and the odd token is not printed" || ko "the odd token was printed: $OUT $ERR"
SPIKE_BOT_TOKEN=$(printf '%s\nx' "$BOT") SPIKE_READ_TOKEN=$READ refuses "a token with a newline" SPIKE_BOT_TOKEN --project "$P1"
! printf '%s%s' "$OUT" "$ERR" | grep -qF "$BOT" && ok "…and nothing of that token is printed" || ko "part of a token was printed: $OUT $ERR"
# a scratch directory inside a repository: glab would resolve :id from its remote
REPO=$WORK/arepo
mkdir -p "$REPO/tmp" && git -C "$REPO" init -q
SPIKE_BOT_TOKEN=$BOT SPIKE_READ_TOKEN=$READ TMPDIR=$REPO/tmp refuses "a working directory inside a git repository" "git repository" --project "$P1"

# --- --dry-run: offline -----------------------------------------------------------------
no_tokens
run --dry-run
missing=""
for i in 1 2 3 4 5 6 7; do LINES | grep -q "^M0$i " || missing="$missing M0$i"; done
[ "$STATUS" = 0 ] && [ -z "$missing" ] && ok "--dry-run needs no token nor project and prints M01 to M07" || ko "--dry-run exited $STATUS, no line for:$missing: $OUT $ERR"
[ ! -s "$CALLS" ] && ok "--dry-run does not call glab" || ko "--dry-run called glab: $(cat "$CALLS")"
LINES | grep -q 'merge_requests {}' && LINES | grep -q 'ola-workflow-probe-none' && LINES | grep -q 'statuses/0000000000000000000000000000000000000000' && LINES | grep -q 'PUT projects/<project>/merge_requests/0' && ok "--dry-run names the four candidates" || ko "candidates missing from the plan: $OUT"
LINES | grep -q 'personal_access_tokens' && LINES | grep -q 'read_api' && LINES | grep -q 'access_tokens' && ok "--dry-run says where each token is made" || ko "no creation page: $OUT"
LINES | grep -qi 'integrated' && LINES | grep -q 'not measured' && ok "--dry-run says the integrated mode is not measured, and why" || ko "no integrated notice in the plan: $OUT"
[ -z "$ERR" ] && ok "--dry-run writes nothing on stderr: it calls nothing, so it has no progress to tell" || ko "stderr in a dry run: $ERR"
run --dry-run "${FULL[@]}"
LINES | grep -qF "$P1" && LINES | grep -qF "$P4" && LINES | grep -qF "$H" && ok "--dry-run names the host and the projects it would touch" || ko "no project in the plan: $OUT"
tokens
run --dry-run "${FULL[@]}"
no_secret "--dry-run"

# --- a run against the fake: the table the spike hopes to find --------------------------
tokens
run "${FULL[@]}"
[ "$STATUS" = 0 ] && ok "a run exits 0 when every measure was reported" || ko "run exited $STATUS: $OUT $ERR"
missing=""
for i in 1 2 3 4 5 6 7; do LINES | grep -q "^M0$i " || missing="$missing M0$i"; done
[ -z "$missing" ] && ok "every measure has a line" || ko "no line for:$missing: $OUT"
no_secret "full run"
first=$(LINES | grep -n -m1 -e "$H" | cut -d: -f1)
[ "$first" = 1 ] && ok "the host and the projects are printed first, before any measure" || ko "first line naming the host: $first"
[ "$(verdict_of discreet 2)" = qualifies ] && [ "$(verdict_of discreet 4)" = qualifies ] && ok "in discreet mode the candidates that answer 400 and 422 to the write token and refuse the others qualify" || ko "verdicts: $(LINES | grep '^Candidate')"
v=$(verdict_of discreet 1)
case $v in "fails: "*"granular read-only"*"answers 400"*) ok "candidate 1 fails: a read-only token answers what the write does" ;; *) ko "candidate 1: $v" ;; esac
v=$(verdict_of discreet 3)
case $v in "fails: "*"granular write"*"answers 404"*) ok "a candidate that answers 404 to a token that can write fails, and says why" ;; *) ko "candidate 3: $v" ;; esac
LINES | grep -q '^Verdict, discreet: qualifies: 2 4$' && ok "the summary lists the qualifying candidates of the discreet mode" || ko "summary: $(LINES | grep '^Verdict')"
v2=$(verdict_of integrated 2) v4=$(verdict_of integrated 4)
case $v2 in "not measured: "*"decision 2 of #260"*) case $v4 in "not measured: "*) ok "the integrated mode qualifies nothing: the candidates that pass are 'not measured', with the reason" ;; *) ko "integrated 4: $v4" ;; esac ;; *) ko "integrated 2: $v2" ;; esac
case $(verdict_of integrated 3) in "fails: bot token on $P1 answers 404"*) ok "…while a candidate the bot already sees refused or lost is eliminated in the integrated mode too" ;; *) ko "integrated 3: $(verdict_of integrated 3)" ;; esac
LINES | grep -q '^Integrated mode is not measured: a project token cannot be a Reporter or a non-member' && ok "the script says once why the integrated mode is not measured" || ko "no integrated notice: $(LINES | grep -i integrated | head -n 3)"
LINES | grep -q '^Table, candidate 2, discreet: 400 → can; 401, 403 → cannot; any other code → unknown$' && ok "the table code → verdict names can, cannot and unknown" || ko "table: $(LINES | grep '^Table')"
LINES | grep '^M03 ' | grep -q 'EFFECT' && ko "M03 reports an effect where there is none" || ok "M03 says same everywhere when nothing changed"
LINES | grep -q '^M03 .* → same' && ok "M03 has its lines" || ko "M03: $(LINES | grep '^M03' | head -n 3)"
LINES | grep -q '^M01 bot token (SPIKE_BOT_TOKEN) → acts as project_1_bot' && LINES | grep -q '^M01 granular write token (SPIKE_GRANULAR_WRITE) → not readable' && ok "M01 says who a token is, or that a granular one cannot be read" || ko "M01: $(LINES | grep '^M01')"
LINES | grep -q '^M01 project grp/priv .* → private' && LINES | grep -q '^M01 .*plan.* → free' && LINES | grep -q '^M01 .*version.* → 17.0.0-fake' && ok "M01 gives the visibility, the plan and the version" || ko "M01: $(LINES | grep '^M01')"
LINES | grep -q '^M01 project grp/priv as seen by the bot token → 404' && ok "M01 shows the private project is not seen by the bot" || ko "M01 priv: $(LINES | grep '^M01 project')"
LINES | grep '^M04 ' | grep -q 'status line: none; exit 1;' && LINES | grep '^M04 ' | grep -q 'error connecting to gitlab.test' && ok "M04 reports what glab does offline: no status line, its exit code, its message" || ko "M04: $(LINES | grep '^M04')"
LINES | grep '^M04 ' | grep -q 'merge_requests {"source_branch"' && ok "M04 uses the first qualifying candidate" || ko "M04 candidate: $(LINES | grep '^M04')"
LINES | grep '^M05 ' | grep -q 'same code as with the usual configuration (400)' && ok "M05 compares with an empty configuration directory" || ko "M05: $(LINES | grep '^M05')"
LINES | grep -q '^M06 .*bot token on grp/p1 → 200, project_access 30' && ok "M06 reads the permission of the bot on the project" || ko "M06: $(LINES | grep '^M06')"
LINES | grep -q '^M07 glab --version → glab 9.9.9' && LINES | grep -q '^M07 candidate 2 argv .* → glab api --hostname gitlab.test -i -X POST projects/<project>/merge_requests --input - (body: {"source_branch"' && ok "M07 prints the version and the exact argv" || ko "M07: $(LINES | grep '^M07' | head -n 3)"
LINES | grep -q '^Not measured: .*self-managed' && ok "it says what it does not measure" || ko "no 'Not measured' line"

# the form of every call: glab api, the host, -i, the method, the body on stdin
bad=$(grep -vE "argv=api --hostname $H -i -X (GET [^ ]+|(PATCH|POST|PUT) [^ ]+ --input -) stdin=" "$CALLS" | head -n 3)
[ -z "$bad" ] && [ -s "$CALLS" ] && ok "every call has the form the hook will use" || ko "a call of another form: $bad"
grep -q 'argv=api --hostname gitlab.test -i -X POST projects/grp%2Fp1/merge_requests --input - stdin={}$' "$CALLS" \
  && grep -q 'argv=api --hostname gitlab.test -i -X POST projects/grp%2Fp1/merge_requests --input - stdin={"source_branch":"ola-workflow-probe-none","target_branch":"ola-workflow-probe-none","title":"ola-workflow probe"}$' "$CALLS" \
  && grep -q 'argv=api --hostname gitlab.test -i -X POST projects/grp%2Fp1/statuses/0000000000000000000000000000000000000000 --input - stdin={"state":"pending","name":"ola-workflow-probe"}$' "$CALLS" \
  && grep -q 'argv=api --hostname gitlab.test -i -X PUT projects/grp%2Fp1/merge_requests/0 --input - stdin={}$' "$CALLS" \
  && ok "the four candidates go with their methods, encoded paths and bodies" || ko "candidate calls: $(grep -c 'merge_requests' "$CALLS") on merge_requests"
grep -q 'who=gr .*-X POST projects/grp%2Fp1/' "$CALLS" && grep -q 'who=rev .*-X PUT projects/grp%2Fp1/' "$CALLS" && grep -q 'who=gw .*-X POST projects/grp%2Fpriv/' "$CALLS" && grep -q 'who=bot .*-X POST projects/grp%2Fpriv/' "$CALLS" && ok "each token is tried on its pairs: read-only and revoked on P1, write and bot on the private project" || ko "pairs missing from the calls"
grep -q 'who=read .*-X GET projects/grp%2Fp1/merge_requests?' "$CALLS" && ! grep 'who=read' "$CALLS" | grep -qE -e '-X (POST|PUT)' && ok "the snapshots are read with the read token, which never writes" || ko "read token misused"
grep -E 'who=(bot|gw|gr|rev) ' "$CALLS" | grep -qE -e '-X GET projects/[^ ]*/(merge_requests|issues|labels|repository|events)' && ko "a snapshot was taken with a writing token" || ok "no snapshot is taken with a token that can write"
inside=$(grep -vE "cwd=[^ ]*/ola-gitlab-write-probe\.[A-Za-z0-9]+/cwd " "$CALLS" | head -n 1)
[ -z "$inside" ] && ok "glab runs in the script's own scratch directory, outside any repository" || ko "a call ran elsewhere: $inside"
! grep -qv "host=$H noprompt=1 " "$CALLS" && ok "GITLAB_HOST and GLAB_NO_PROMPT=1 are set for every call" || ko "a call without them: $(grep -v "host=$H noprompt=1 " "$CALLS" | head -n 1)"
[ ! -e "$ENVCALLED" ] && ok "env(1) never starts glab" || ko "env was called: $(cat "$ENVCALLED")"
grep -q 'who=gw cwd=[^ ]* host=[^ ]* noprompt=1 conf= proxy=http://127.0.0.1:1 ' "$CALLS" && ok "the offline call goes through a proxy to a closed port" || ko "no proxied call"
[ "$(grep -c 'proxy=http' "$CALLS")" = 1 ] && ok "only that one call is proxied" || ko "$(grep -c 'proxy=http' "$CALLS") proxied calls"
grep -q 'conf=[^ ]*/emptyconf ' "$CALLS" && [ "$(grep -c 'conf=[^ ]' "$CALLS")" = 1 ] && ok "only M05's call has a GLAB_CONFIG_DIR: an empty one" || ko "config dirs: $(grep -c 'conf=[^ ]' "$CALLS")"

# --- progress: one line on stderr per call, none on stdout ---------------------------------
ncalls=$(wc -l <"$CALLS" | tr -d ' ')
nprog=$(printf '%s\n' "$ERR" | grep -cE '^\[[0-9]+/[0-9]+\] ')
[ "$nprog" = "$ncalls" ] && [ "$ncalls" -gt 20 ] && ok "one progress line on stderr per call ($ncalls)" || ko "$nprog progress lines for $ncalls calls"
! printf '%s\n' "$OUT" | grep -qE '^\[[0-9]+/[0-9]+\]' && ok "no progress line on stdout, which stays the output to paste" || ko "progress on stdout"
printf '%s\n' "$ERR" | head -n 1 | grep -qE 'at most [0-9]+ calls, each ended after 30s' && ok "the first stderr line gives the number of calls and the bound" || ko "first stderr line: $(printf '%s\n' "$ERR" | head -n 1)"
printf '%s\n' "$ERR" | grep -qE '^\[1/[0-9]+\] GET user \(bot token\)$' && ok "a progress line says the method, the path and whose token" || ko "progress: $(printf '%s\n' "$ERR" | sed -n 2p)"

# --- only the project bot token and the read token ----------------------------------------
export SPIKE_BOT_TOKEN=$BOT SPIKE_READ_TOKEN=$READ
unset SPIKE_GRANULAR_WRITE SPIKE_GRANULAR_READ SPIKE_REVOKED_TOKEN
run --host "$H" --project "$P1"
[ "$STATUS" = 0 ] && ok "with the bot token and the read token alone, the run goes to its end and exits 0" || ko "bot alone exited $STATUS: $OUT $ERR"
LINES | grep -q '^Integrated mode is not measured' && ok "…and says the integrated mode is not measured" || ko "no integrated notice"
case $(verdict_of discreet 2) in "not measured: SPIKE_GRANULAR_WRITE"*) ok "…and the discreet mode is 'not measured' without its tokens, not a failure" ;; *) ko "discreet without tokens: $(verdict_of discreet 2)" ;; esac
LINES | grep -q '^Verdict, discreet: no candidate qualifies' && ok "…and no candidate qualifies" || ko "verdict: $(LINES | grep '^Verdict')"
no_secret "bot alone"
tokens
SPIKE_GRANULAR_READ='' SPIKE_REVOKED_TOKEN='' run --host "$H" --project "$P1"
case $(verdict_of discreet 2) in "not measured: no case where a token cannot write"*) ok "the discreet mode without a 'cannot' case is not measured either" ;; *) ko "no cannot case: $(verdict_of discreet 2)" ;; esac

# --- a call that never answers, from a glab that ignores SIGALRM ---------------------------
running() { # running <pid> → 0 when the process runs: a zombie, dead and not yet reaped, does not
  local st
  kill -0 "$1" 2>/dev/null || return 1
  st=$(ps -o stat= -p "$1" 2>/dev/null)
  case $st in Z* | '') return 1 ;; esac
  return 0
}
alive() { # alive <pidfile> → 0 when one of the processes written in it still runs after a second
  local i p pids
  for i in 1 2 3 4 5 6 7 8 9 10; do
    pids=$(cat "$1" 2>/dev/null)
    for p in $pids; do running "$p" && { sleep 0.1; continue 2; }; done
    return 1
  done
  return 0
}
reap() { local -a pids=(); read -ra pids <"$1" 2>/dev/null; [ "${#pids[@]}" = 0 ] || kill -KILL "${pids[@]}" 2>/dev/null; return 0; }
PIDS=$WORK/hang.pids
: >"$PIDS"
start=$SECONDS
FAKE_PIDS=$PIDS FAKE_HANG=1 SPIKE_CALL_TIMEOUT=1 run "${ONE[@]}"
elapsed=$((SECONDS - start))
[ "$elapsed" -lt 60 ] && ok "a glab that ignores SIGALRM is stopped by the limit (${elapsed}s, not 100)" || ko "the hung glab ran ${elapsed}s"
[ -s "$PIDS" ] && ! alive "$PIDS" && ok "…and neither that glab nor what it started is still running" || { ko "the hung glab, or its child, survived the limit"; reap "$PIDS"; }
LINES | grep '^M02 ' | grep -q 'none "no answer in 1s"' && ok "…and the measure says there was no answer in 1s" || ko "M02 on a hang: $(LINES | grep '^M02' | head -n 3)"
printf '%s\n' "$ERR" | grep -q 'each ended after 1s' && ok "…and the bound announced is the one in force" || ko "bound: $(printf '%s\n' "$ERR" | head -n 1)"
[ "$STATUS" = 0 ] && ok "…and the run still exits 0" || ko "hang run exited $STATUS"

# --- Ctrl-C (or a kill) while glab hangs: no glab left behind with the token ---------------
# The run is a job of its own (set -m), so its process group is the script's and perl's, as a
# terminal's foreground group is; glab is in a group of its own and does not get the signal:
# only the parent can pass it on. The default limit stays (30 s): the signal must stop glab.
nlines() { wc -l <"$CALLS" | tr -d " "; } # the calls glab has received so far
interrupt() { # interrupt <signal name> → the run got the signal while glab hung
  local sig=$1 job i before st
  : >"$PIDS"; rm -rf "$STATE"; : >"$CALLS"
  set -m
  (
    PATH="$FAKES:$PATH" CALLS="$CALLS" STATE="$STATE" FAKE_BOT="$BOT" FAKE_GW="$GW" FAKE_GR="$GR" FAKE_REV="$REV" \
      FAKE_READ="$READ" FAKE_PIDS="$PIDS" FAKE_HANG=1 \
      exec "$SCRIPT" "${ONE[@]}" >"$WORK/interrupted.out" 2>&1 </dev/null
  ) &
  job=$!
  set +m
  for i in $(seq 1 300); do [ -s "$PIDS" ] && break; sleep 0.1; done
  [ -s "$PIDS" ] || { ko "$sig: glab was never reached"; kill -KILL -- "-$job" 2>/dev/null; { wait "$job"; } 2>/dev/null; return; }
  before=$(nlines)
  kill "-$sig" -- "-$job" 2>/dev/null
  for i in $(seq 1 100); do kill -0 "$job" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$job" 2>/dev/null; then
    ko "$sig: the run did not stop"; kill -KILL -- "-$job" 2>/dev/null
  fi
  { wait "$job"; } 2>/dev/null; st=$?
  # a script that carries on after the signal makes its remaining calls, with every token
  [ "$(nlines)" = "$before" ] && [ "$st" != 0 ] && ok "$sig: the run stops, no call after the signal (exit $st)" || ko "$sig: $(( $(nlines) - before )) call(s) after the signal, exit $st"
  ! alive "$PIDS" && ok "…and no glab, nor what it started, outlives it with the token" || { ko "$sig: glab survived the run"; reap "$PIDS"; }
}
interrupt INT 2>/dev/null
interrupt TERM 2>/dev/null
interrupt HUP 2>/dev/null

# --- verdicts, one scenario each -----------------------------------------------------------
FAKE_CAN_404=1 run "${FULL[@]}"
case $(verdict_of discreet 2) in "fails: granular write token on $P1 answers 404"*) ok "a candidate that answers 404 to a token that can write fails in discreet mode" ;; *) ko "404 for can: $(verdict_of discreet 2)" ;; esac
case $(verdict_of integrated 2) in "fails: bot token on $P1 answers 404"*) ok "…and in integrated mode, where that failure is measurable" ;; *) ko "404 for the bot: $(verdict_of integrated 2)" ;; esac
[ "$(verdict_of discreet 4)" = qualifies ] && ok "…while another candidate still qualifies" || ko "candidate 4: $(verdict_of discreet 4)"

FAKE_GR_SAME=1 run "${ONE[@]}"
case $(verdict_of discreet 2) in "fails: granular read-only token on $P1 answers 400 as the write token does"*) ok "a 'cannot' case that answers the code of the 'can' case fails the candidate" ;; *) ko "same code: $(verdict_of discreet 2)" ;; esac
case $(verdict_of integrated 2) in "not measured: "*) ok "…and the integrated mode stays 'not measured', not a failure" ;; *) ko "integrated, same code: $(verdict_of integrated 2)" ;; esac
[ "$STATUS" = 0 ] && ok "…and the run exits 0" || ko "run exited $STATUS"

FAKE_P4_CAN=1 run "${FULL[@]}"
case $(verdict_of discreet 2) in "fails: granular write token on $P4 answers 400 as on $P1"*) ok "a private project the token does not cover that answers the 'can' code fails the candidate" ;; *) ko "P4: $(verdict_of discreet 2)" ;; esac

FAKE_EFFECT=1 run "${FULL[@]}"
LINES | grep '^M03 ' | grep -q 'EFFECT: merge_requests' && ok "a call that opens a merge request is reported as EFFECT" || ko "no EFFECT in M03: $(LINES | grep '^M03' | head -n 4)"
case $(verdict_of discreet 2) in "fails: M03 for granular write token on $P1: EFFECT"*) ok "…and that candidate is not qualified" ;; *) ko "candidate 2 with an effect: $(verdict_of discreet 2)" ;; esac
[ "$(verdict_of discreet 4)" = qualifies ] && ok "…while a candidate with no effect still qualifies" || ko "candidate 4: $(verdict_of discreet 4)"


# an effect of the bot alone, or of any token that is not the one of the mode, eliminates too
FAKE_EFFECT=bot run "${FULL[@]}"
case $(verdict_of discreet 2) in "fails: M03 for bot token on $P1: EFFECT"*) ok "an effect of the bot alone eliminates a candidate in discreet mode too" ;; *) ko "effect of the bot only: $(verdict_of discreet 2)" ;; esac
[ "$(verdict_of discreet 4)" = qualifies ] && ok "…while a candidate with no effect still qualifies" || ko "candidate 4: $(verdict_of discreet 4)"
FAKE_EFFECT=bot-p4 run "${FULL[@]}"
case $(verdict_of discreet 2) in "fails: M03 for bot token on $P4: EFFECT"*) ok "an effect of the bot on the private project eliminates it as well" ;; *) ko "effect of the bot on P4: $(verdict_of discreet 2)" ;; esac

# a 'cannot' case that gets no answer proves no refusal
FAKE_GR_NONE=1 run "${FULL[@]}"
case $(verdict_of discreet 2) in "not measured: "*"granular read-only token on $P1"*"no answer"*) ok "a 'cannot' case that gets no answer is not measured: no refusal was observed" ;; *) ko "no answer for a cannot case: $(verdict_of discreet 2)" ;; esac
SPIKE_REVOKED_TOKEN='' FAKE_GR_NONE=1 run "${FULL[@]}"
case $(verdict_of discreet 2) in "not measured: "*) ok "…also when it is the only 'cannot' case" ;; *) ko "the only cannot case without answer: $(verdict_of discreet 2)" ;; esac

# condition (c) needs the private project
run "${ONE[@]}"
case $(verdict_of discreet 2) in "not measured: --private-project"*) ok "without --private-project the discreet mode says condition (c) is not measured, it does not qualify" ;; *) ko "no private project: $(verdict_of discreet 2)" ;; esac

# a label that sorts past the 120th character of the list is still an effect
FAKE_LABEL_EFFECT=1 run "${ONE[@]}"
LINES | grep '^M03 ' | grep -q 'EFFECT: labels' && ok "a new label is seen however long the list of labels is" || ko "no label effect: $(LINES | grep '^M03' | head -n 3)"
# the effects of the status candidate: a pipeline, a commit status
FAKE_PIPELINE_EFFECT=1 run "${ONE[@]}"
LINES | grep '^M03 ' | grep -q 'EFFECT: pipelines' && ok "a new pipeline is an effect" || ko "no pipeline effect: $(LINES | grep '^M03' | head -n 3)"
FAKE_STATUS_EFFECT=1 run "${ONE[@]}"
LINES | grep '^M03 ' | grep -q 'EFFECT: commit_statuses' && ok "a new commit status is an effect" || ko "no status effect: $(LINES | grep '^M03' | head -n 3)"
FAKE_EMPTY_REPO=1 run "${ONE[@]}"
! LINES | grep '^M03 ' | grep -qE 'EFFECT|unverified' && ok "a project with no commit has no commit status to read: that is not an unverified measure" || ko "empty repository: $(LINES | grep '^M03' | head -n 3)"

# M04 and M05 never reach GitLab with a candidate that had an effect, and M05 is followed by a snapshot
export SPIKE_BOT_TOKEN=$BOT SPIKE_READ_TOKEN=$READ
unset SPIKE_GRANULAR_WRITE SPIKE_GRANULAR_READ SPIKE_REVOKED_TOKEN
FAKE_EFFECT=bot run "${ONE[@]}"
LINES | grep '^M04 ' | grep -q 'PUT projects' && ok "with no qualifying candidate, M04 takes one that had no effect" || ko "M04 after an effect: $(LINES | grep '^M04')"
! grep -E 'proxy=http|conf=[^ ]' "$CALLS" | grep -q 'source_branch' && ok "…and the candidate that had an effect is not sent again by M04 or M05" || ko "M04 or M05 sent the candidate with an effect again"
FAKE_EFFECT=bot FAKE_EFFECT_CANDS="1 2 3 4" run "${ONE[@]}"
LINES | grep '^M04 ' | grep -q 'not measured' && LINES | grep '^M05 ' | grep -q 'not measured' && ok "when every candidate had an effect, M04 and M05 are not measured" || ko "M04/M05 with effects everywhere: $(LINES | grep -E '^M0[45]')"
! grep -qE 'proxy=http|conf=[^ ]' "$CALLS" && ok "…and glab is not called for them" || ko "a call for M04 or M05: $(grep -E 'proxy=http|conf=[^ ]' "$CALLS" | head -n 1)"
run "${ONE[@]}"
l=$(grep -n 'conf=[^ ]' "$CALLS" | head -n 1 | cut -d: -f1)
[ -n "$l" ] && sed -n "$((l + 1))p" "$CALLS" | grep -q '^who=read ' && ok "M05 is followed by a snapshot with the read token" || ko "after the M05 call: $(sed -n "$((l + 1))p" "$CALLS")"
FAKE_EFFECT_CONF=1 run "${ONE[@]}"
LINES | grep '^M05 ' | grep -q 'EFFECT: merge_requests' && ok "an effect of the M05 call is reported on its line" || ko "M05 with an effect: $(LINES | grep '^M05')"
tokens

# glab --version is bounded and does not check for an update
run "${ONE[@]}"
grep -q '^check=false cwd=.*/cwd$' "$VERSIONCALLS" && ok "glab --version runs with GLAB_CHECK_UPDATE=false, from the scratch directory" || ko "version call: $(cat "$VERSIONCALLS" 2>&1)"
: >"$PIDS"
start=$SECONDS
FAKE_PIDS=$PIDS FAKE_VERSION_HANG=1 SPIKE_CALL_TIMEOUT=1 run "${ONE[@]}"
elapsed=$((SECONDS - start))
[ "$elapsed" -lt 60 ] && LINES | grep '^M07 glab --version' | grep -q 'no answer in 1s' && ok "a glab --version that never answers is stopped by the limit" || ko "version hang: ${elapsed}s, $(LINES | grep '^M07 glab')"
! alive "$PIDS" && ok "…and nothing it started survives" || { ko "the hung glab --version survived"; reap "$PIDS"; }

# --- a GitLab that repeats the token -------------------------------------------------------
FAKE_ECHO_TOKEN=1 run "${ONE[@]}"
printf '%s\n' "$OUT" | grep -qF '***' && ok "a message that repeats a token is masked" || ko "no mask in: $(LINES | grep '^M02' | head -n 3)"
no_secret "glab repeating the token"
! printf '%s\n%s\n' "$OUT" "$ERR" | grep -qF "glpat-" && ok "…on both streams" || ko "a token-like string on a stream"

# --- a token GitLab rejects stops the run --------------------------------------------------
FAKE_BAD_BOT=1 run "${FULL[@]}"
if [ "$STATUS" = 1 ] && LINES | grep -q '^M01 bot token .*401' && ! LINES | grep -q '^M02 '; then
  ok "a token that GitLab rejects stops the run at M01 with exit 1"
else
  ko "bad bot token: status $STATUS: $OUT"
fi
no_secret "rejected token"

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total gitlab-probe-spike test(s) failed"
  exit 1
fi
echo "all $total gitlab-probe-spike tests passed"
