#!/usr/bin/env bash
# Is there a GitLab call with no effect that tells a token which can write from one which
# cannot? Epic #260 (the write probe of the session, GitLab side), design sections 1 and 2:
# the session would make one such call at its start and say so when GitLab refuses it. The
# call must
#   (a) change nothing when the token CAN write;
#   (b) answer a code of refusal in each case where the token cannot write (here: a granular
#       PAT without "Merge Request: Create", and a revoked token);
#   (c) answer a code of its own when the write passes: distinct from the refusals, and from the
#       404 of a private project the token does not cover;
#   (d) do so in the exact form the hook will use.
# The direct transposition of the GitHub probe, `POST …/merge_requests {}`, probably answers 400
# to every reader (the parameters are validated before the authorisation): so four candidates
# are measured, before any code depends on one.
#
# Seven measures, each printed as one line:
#
#     Mnn <what> → <observed>
#
# then one verdict line per candidate and per mode: `qualifies`, `fails: <the condition>` or
# `not measured: <why>`. The whole stdout is pasted as the Evidence of the decision record
# (task #284). The progress goes to stderr, one line before each call, so that a run which
# works is told from one which hangs.
#   M01 who each token is (GET /user), the namespace plan, the visibility of each project, the
#       GitLab version
#   M02 each candidate, with each token, on each project: the code and the first message line
#   M03 no effect: a snapshot of the project before and after each call that was not refused
#       with 401 or 403 — merge requests (state=all), issues, labels, branches, the first event,
#       last_activity_at, pipelines, the commit statuses of the head — taken with the read token,
#       which cannot write. A value is compared whole, never cut. An effect of any token, the
#       bot's included, eliminates the candidate in both modes.
#   M04 offline: the first qualifying candidate through a proxy to a closed port; with none, the
#       first of 2, 4, 1, 3 that changed nothing with any token, and not measured if none
#   M05 the same call with an empty GLAB_CONFIG_DIR: the same code, or not (the probe of the
#       hook must not depend on the glab configuration of the human); it reaches GitLab, so a
#       snapshot follows it
#   M06 the permission read, GET projects/<project> → project_access / group_access, for
#       information: it sees neither a scope nor a granular permission
#   M07 `glab --version` and the exact argv of each candidate (no token in it)
#
# What it measures with what the human has, and what it does not (decision 2 of #260): the
# agents' bot is a PROJECT token. It reaches its own project and no other, and it cannot be a
# Reporter on a second project or a non-member of a third without a second identity. So the
# integrated mode cannot be qualified: its (b) cases cannot be measured. The script prints that,
# once, and does not fail on it: the bot is still measured on its project, a candidate that
# answers it 404 or changes something is eliminated in both modes, and the discreet mode, whose
# tokens are the human's granular PATs, is measured in full.
#
# Run by the human, never by an agent. The calls go through `glab api`, in the form the hook
# will use (--hostname, -i, the method, --input - for the body), from a directory that is no
# repository, with GITLAB_TOKEN, GITLAB_HOST and GLAB_NO_PROMPT=1 in glab's environment:
# measuring curl would prove nothing about glab. Nothing is meant to be written: the candidates
# are sent with bodies that are refused or invalid, and M03 is what checks that nothing changed.
#
# Needs a THROWAWAY project, which is yours to create, public, where the agents' bot is a
# Developer (--project group/p1), and a private one the tokens do not cover (--private-project
# group/p4; without it condition (c) is not measured and the discreet mode cannot qualify), and tokens entered without echo and without history, never as
# an argument:
#   read -rs SPIKE_BOT_TOKEN; read -rs SPIKE_READ_TOKEN; read -rs SPIKE_GRANULAR_WRITE
#   read -rs SPIKE_GRANULAR_READ; read -rs SPIKE_REVOKED_TOKEN
#   export SPIKE_BOT_TOKEN SPIKE_READ_TOKEN SPIKE_GRANULAR_WRITE SPIKE_GRANULAR_READ SPIKE_REVOKED_TOKEN
#   SPIKE_BOT_TOKEN       the project access token of the agents' bot, scope api, role Developer
#   SPIKE_READ_TOKEN      your own classic PAT, scope read_api: for the snapshots, never a write
#   SPIKE_GRANULAR_WRITE  optional, your granular PAT, the project alone, Merge Request: Create
#                         and Read: the base token of the discreet mode
#   SPIKE_GRANULAR_READ   optional, your granular PAT, the project alone, Merge Request: Read only
#   SPIKE_REVOKED_TOKEN   optional, any token, revoked before the run
# SPIKE_CALL_TIMEOUT (optional, whole seconds, default 30) is how long one glab call may last
# before it is killed, with whatever it started, and measured as "no answer in Ns"; it is there
# for the test, a human has no reason to change it.
# --dry-run prints the plan and where each token is made. The tokens are checked character by
# character, are given to glab through its environment, and are never printed (an answer that
# repeats one is masked before it is shown).
#
# Usage: scripts/spike/gitlab-write-probe.sh [--dry-run] [--host gitlab.com] --project group/p1
#                                            [--private-project group/p4]
#   --dry-run  prints the plan and the token pages, calls nothing and needs no token
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"
# shellcheck source=hooks/lib/gitlab-tokens.sh
. "$ROOT/hooks/lib/gitlab-tokens.sh"

CALL_TIMEOUT=${SPIKE_CALL_TIMEOUT:-30} # seconds one glab call may last (the variable is for the test)
case $CALL_TIMEOUT in '' | *[!0-9]* | 0) echo "SPIKE_CALL_TIMEOUT must be a whole number of seconds, not '$CALL_TIMEOUT'" >&2; exit 2 ;; esac
# glab is a Go program and ignores SIGALRM, so an alarm set before exec cannot stop it. The
# parent keeps the alarm and kills the whole process group of the child on the signal: exit 142.
# The child is in a group of its own so that the kill reaches what glab starts; it is then out of
# the terminal's foreground group, so a Ctrl-C reaches the parent only: the parent forwards
# INT, TERM and HUP to the group, or glab would outlive the script with its token and no limit.
# It then dies of that same signal, not by an exit: bash, which waits for it, runs on after an
# INT that its child answers with a plain exit, and only stops when the child died of the signal.
# shellcheck disable=SC2016
LIMIT_PERL='my $t = shift; my $pid;
  sub stop { my ($c, $sig) = @_; if ($pid) { kill "KILL", -$pid; kill "KILL", $pid; waitpid $pid, 0 }
    if ($sig) { $SIG{$sig} = "DEFAULT"; kill $sig, $$ } exit $c }
  $SIG{ALRM} = sub { stop(142) };
  $SIG{INT} = sub { stop(130, "INT") }; $SIG{TERM} = sub { stop(143, "TERM") }; $SIG{HUP} = sub { stop(129, "HUP") };
  $pid = fork;
  defined $pid or exit 127;
  if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 }
  setpgrp($pid, $pid);
  alarm $t; waitpid $pid, 0; alarm 0;
  exit($? & 127 ? 128 + ($? & 127) : $? >> 8)'
OFFLINE_PROXY=http://127.0.0.1:1
NOT_MEASURED="Not measured: self-managed GitLab, a namespace of another plan than the one M01 reports, the Reporter and non-member cases (a project token cannot be them)."
INTEGRATED_NOTE="Integrated mode is not measured: a project token cannot be a Reporter or a non-member (decision 2 of #260), so no integrated form can qualify and its session probe stays unknown. What the bot answers on its project is still measured, and still eliminates a candidate."

usage() {
  echo "usage: ${0##*/} [--dry-run] [--host gitlab.com] --project group/p1 [--private-project group/p4]" >&2
}
die() { echo "${0##*/}: $*" >&2; exit 2; }

dry=0 HOST=gitlab.com P1="" P4=""
while [ "$#" -gt 0 ]; do
  case $1 in
    --dry-run) dry=1 ;;
    --host | --project | --private-project)
      [ "$#" -ge 2 ] || { usage; die "$1 needs a value"; }
      case $1 in --host) HOST=$2 ;; --project) P1=$2 ;; *) P4=$2 ;; esac
      shift ;;
    *) usage; die "unknown argument '$1'" ;;
  esac
  shift
done

case $HOST in '' | *[!A-Za-z0-9.:-]*) die "'$HOST' is not a host name" ;; esac
printf '%s' "$HOST" | grep -Eq '^[A-Za-z0-9.-]+(:[0-9]+)?$' || die "'$HOST' is not a host name"
if [ "$dry" = 0 ]; then
  [ -n "$P1" ] || { usage; die "--project is required (a throwaway project)"; }
fi
for pair in "--project:$P1" "--private-project:$P4"; do
  [ -n "${pair#*:}" ] || continue
  case ${pair#*:} in */*) ;; *) die "${pair%%:*} '${pair#*:}' is not a group/project name" ;; esac
  ola_gitlab_project_path "$HOST/${pair#*:}" >/dev/null || die "${pair%%:*} '${pair#*:}' is not a group/project name"
done
if [ -n "$P4" ] && [ "$P4" = "$P1" ]; then
  die "--private-project must be another project than --project"
fi

# Tokens: the environment only, every character checked (a newline or a quote would not be a
# token), and none printed. `case` looks at the whole value, a line-oriented grep at one line.
BOT=${SPIKE_BOT_TOKEN:-} READ=${SPIKE_READ_TOKEN:-} GW=${SPIKE_GRANULAR_WRITE:-} GR=${SPIKE_GRANULAR_READ:-} REV=${SPIKE_REVOKED_TOKEN:-}
VARS="SPIKE_BOT_TOKEN SPIKE_READ_TOKEN SPIKE_GRANULAR_WRITE SPIKE_GRANULAR_READ SPIKE_REVOKED_TOKEN"
for v in $VARS; do
  case ${!v:-} in *[!A-Za-z0-9_.=-]*) die "$v holds characters a token does not" ;; esac
done
if [ "$dry" = 0 ]; then
  for v in SPIKE_BOT_TOKEN SPIKE_READ_TOKEN; do
    [ -n "${!v:-}" ] || die "$v is not set (tokens come from the environment only; --dry-run says how to make them)"
  done
  for a in $VARS; do
    for b in $VARS; do
      [ "$a" \< "$b" ] || continue
      [ -z "${!a:-}" ] || [ "${!a:-}" != "${!b:-}" ] || die "$a and $b are the same token"
    done
  done
fi

P1=${P1:-group/project}
SHOWN4=${P4:-group/private}
E1=$(ola_gitlab_project_path "$HOST/$P1") || die "--project '$P1' is not a group/project name"
E4=$(ola_gitlab_project_path "$HOST/$SHOWN4") || die "--private-project '$SHOWN4' is not a group/project name"

# What it asks of glab, once each: the candidates. <method> <path with %P for the project> <body>.
NCAND=4
ZEROS=0000000000000000000000000000000000000000
cand_method() { case $1 in 4) echo PUT ;; *) echo POST ;; esac; }
cand_path() {
  case $1 in
    1 | 2) echo 'projects/%P/merge_requests' ;;
    3) echo "projects/%P/statuses/$ZEROS" ;;
    4) echo 'projects/%P/merge_requests/0' ;;
  esac
}
cand_body() {
  case $1 in
    2) echo '{"source_branch":"ola-workflow-probe-none","target_branch":"ola-workflow-probe-none","title":"ola-workflow probe"}' ;;
    3) echo '{"state":"pending","name":"ola-workflow-probe"}' ;;
    *) echo '{}' ;;
  esac
}
cand_label() { printf '%s %s %s' "$(cand_method "$1")" "$(cand_path "$1" | sed 's|%P|<project>|')" "$(cand_body "$1")"; }
cand_argv() { # the argv exactly as it is run, the project being <project>
  printf 'glab api --hostname %s -i -X %s %s --input -' "$HOST" "$(cand_method "$1")" "$(cand_path "$1" | sed 's|%P|<project>|')"
}

# A combination is a token on a project: <token>-p1 or <token>-p4.
COMBOS="bot-p1 gw-p1 gr-p1 rev-p1 bot-p4 gw-p4"
combo_who() { echo "${1%-*}"; }
combo_proj() { case $1 in *-p1) echo "$P1" ;; *) echo "$SHOWN4" ;; esac; }
combo_enc() { case $1 in *-p1) echo "$E1" ;; *) echo "$E4" ;; esac; }
who_label() {
  case $1 in
    bot) echo "bot token" ;; gw) echo "granular write token" ;; gr) echo "granular read-only token" ;;
    rev) echo "revoked token" ;; read) echo "read token" ;;
  esac
}
who_token() { case $1 in bot) echo "$BOT" ;; gw) echo "$GW" ;; gr) echo "$GR" ;; rev) echo "$REV" ;; read) echo "$READ" ;; esac; }
combo_text() { printf '%s on %s' "$(who_label "$(combo_who "$1")")" "$(combo_proj "$1")"; }
combo_measured() { # is this pair possible with what was given
  case $1 in
    bot-p1) return 0 ;;
    gw-p1) [ -n "$GW" ] ;;
    gr-p1) [ -n "$GR" ] ;;
    rev-p1) [ -n "$REV" ] ;;
    bot-p4) [ -n "$P4" ] ;;
    gw-p4) [ -n "$P4" ] && [ -n "$GW" ] ;;
  esac
}
# The two modes: who must be able, who must not, and the private project that is not covered.
mode_can() { case $1 in integrated) echo bot-p1 ;; *) echo gw-p1 ;; esac; }
mode_cannot() { case $1 in integrated) echo rev-p1 ;; *) echo "gr-p1 rev-p1" ;; esac; }
mode_p4() { case $1 in integrated) echo bot-p4 ;; *) echo gw-p4 ;; esac; }
mode_noun() { case $1 in integrated) echo "bot token" ;; *) echo "write token" ;; esac; }

# Everything goes out through here: a token an answer repeats never reaches the screen.
scrub() { # scrub <text> → SCRUBBED (a variable, not a substitution: a call is made a hundred times)
  local t
  SCRUBBED=$1
  for t in "$BOT" "$READ" "$GW" "$GR" "$REV"; do
    [ -z "$t" ] || SCRUBBED=${SCRUBBED//"$t"/***}
  done
}
say() { scrub "$*"; printf '%s\n' "$SCRUBBED"; }
m() { say "$1 $2 → $3"; }
clean() { # clean <text> [max] → one line of what GitLab or glab said: no control character, no token, max characters (120; 0 is no limit)
  local s=${1%%$'\n'*} max=${2:-120}
  s=${s//[[:cntrl:]]/}
  scrub "$s"
  if [ "$max" = 0 ]; then printf '%s' "$SCRUBBED"; else printf '%s' "${SCRUBBED:0:max}"; fi
}

plan_combos() { local c out=""; for c in $COMBOS; do combo_planned "$c" && out="${out}[$(combo_text "$c")] "; done; printf '%s' "$out"; }
combo_planned() { case $1 in *-p4) [ -n "$P4" ] ;; *) return 0 ;; esac; }
plan() {
  echo "Host $HOST. Throwaway projects it would touch: $P1 (public, where the bot is a Developer)$([ -z "$P4" ] || printf ', %s (private, not covered by the tokens)' "$P4")."
  echo "M01 who each token is (GET /user, or 'not readable' for a granular token), the plan of the namespace of $P1, the visibility of each project, the GitLab version"
  i=1
  while [ "$i" -le "$NCAND" ]; do
    echo "M02 candidate $i: $(cand_label "$i") with each of: $(plan_combos)→ code and first line of the message"
    i=$((i + 1))
  done
  echo "M03 no effect: before and after each call that is not refused with a 401 or 403, a snapshot of the project taken with the read token (merge requests state=all, issues, labels, branches, first event, last_activity_at, pipelines, commit statuses) → same, or EFFECT: <what changed>"
  echo "M04 offline: the first qualifying candidate with HTTPS_PROXY=$OFFLINE_PROXY → the status line, glab's exit code, its duration"
  echo "M05 the same call with an empty GLAB_CONFIG_DIR → the same code, or not"
  echo "M06 the permission read, GET projects/<project> → project_access and group_access, for each pair (for information)"
  echo "M07 glab --version and the argv of each candidate: $(cand_argv 1) …"
  [ -n "$P4" ] || echo "Without --private-project: the pairs on the private project are not measured, and the discreet mode cannot qualify (condition (c))."
  echo "Then one verdict per candidate and per mode: qualifies, fails: <condition>, or not measured: <why>."
  echo "$INTEGRATED_NOTE"
  echo "$NOT_MEASURED"
}
urls() {
  echo "Where the tokens are made (expiry one day):"
  echo "  SPIKE_BOT_TOKEN: https://$HOST/$P1/-/settings/access_tokens (name ola-workflow-spike-bot, role Developer, scope api)"
  echo "  SPIKE_READ_TOKEN: https://$HOST/-/user_settings/personal_access_tokens?name=ola-workflow-spike-read&scopes=read_api"
  echo "  SPIKE_GRANULAR_WRITE (optional): https://$HOST/-/user_settings/personal_access_tokens (granular, the project $P1 alone, Merge Request: Create and Read)"
  echo "  SPIKE_GRANULAR_READ (optional): https://$HOST/-/user_settings/personal_access_tokens (granular, the project $P1 alone, Merge Request: Read only)"
  echo "  SPIKE_REVOKED_TOKEN (optional): any token of those pages, revoked before the run"
}

if [ "$dry" = 1 ]; then
  echo "Dry run: nothing is called."
  plan
  urls
  exit 0
fi

for tool in glab jq perl git; do
  command -v "$tool" >/dev/null || die "$tool is not on PATH"
done
ola_scratch gitlab-write-probe
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
mkdir -p "$WORK/cwd" "$WORK/emptyconf" "$WORK/res" || exit 2
if git -C "$WORK/cwd" rev-parse --git-dir >/dev/null 2>&1; then
  die "$WORK is inside a git repository: glab would resolve :id from its remote"
fi

# The most calls a run can make: refused calls skip their snapshots, so it may end lower.
ntok=0
for v in $VARS; do [ -z "${!v:-}" ] || ntok=$((ntok + 1)); done
nproj=1; [ -z "$P4" ] || nproj=2
ncombo=0
for c in $COMBOS; do combo_measured "$c" && ncombo=$((ncombo + 1)); done
SNAPN=8 # the calls of one snapshot (see snapshot)
MAXCALLS=$((ntok + 2 * nproj + 2 + SNAPN * nproj + NCAND * ncombo * (1 + SNAPN) + 2 + SNAPN + ncombo))
PROG=0

say "Host $HOST. Projects this run touches: $P1 (public, the bot is a Developer)$([ -z "$P4" ] || printf ', %s (private, not covered by the tokens)' "$P4")."
echo "A real run: nothing is meant to be written. The candidates are sent with bodies that are refused or invalid; M03 checks that nothing changed."
echo "${0##*/}: at most $MAXCALLS calls, each ended after ${CALL_TIMEOUT}s if it does not answer (a refused call skips its snapshots, so the count may end lower)" >&2

# call <who> <method> <path> [body] [proxy] [config dir] → CODE (a number or "none"), MSG, BODY, RC.
# One glab, in the form the hook will use, the token in glab's environment only. perl stands in
# for macOS' missing timeout(1): it kills glab after CALL_TIMEOUT seconds (see LIMIT_PERL).
call() {
  local who=$1 method=$2 path=$3 body=${4-} proxy=${5-} conf=${6-} tok out="$WORK/out" err="$WORK/err"
  tok=$(who_token "$who")
  PROG=$((PROG + 1))
  say "[$PROG/$MAXCALLS] $method $path ($(who_label "$who"))" >&2
  : >"$out"; : >"$err"
  printf '%s' "$body" >"$WORK/in"
  (
    cd "$WORK/cwd" || exit 125
    unset GITLAB_ACCESS_TOKEN OAUTH_TOKEN GL_HOST GITLAB_API_HOST GITLAB_URI GITLAB_API_PROTOCOL API_PROTOCOL API_HOST DEBUG GLAB_DEBUG REMOTE_ALIAS
    export GITLAB_TOKEN=$tok GITLAB_HOST=$HOST GLAB_NO_PROMPT=1 GLAB_CHECK_UPDATE=false NO_COLOR=1 TERM=dumb
    if [ -n "$conf" ]; then export GLAB_CONFIG_DIR=$conf XDG_CONFIG_HOME=$conf; fi
    if [ -n "$proxy" ]; then
      unset NO_PROXY no_proxy ALL_PROXY all_proxy
      export HTTPS_PROXY=$proxy https_proxy=$proxy HTTP_PROXY=$proxy http_proxy=$proxy
    fi
    if [ "$method" = GET ]; then
      exec perl -e "$LIMIT_PERL" "$CALL_TIMEOUT" \
        glab api --hostname "$HOST" -i -X GET "$path" </dev/null
    fi
    exec perl -e "$LIMIT_PERL" "$CALL_TIMEOUT" \
      glab api --hostname "$HOST" -i -X "$method" "$path" --input - <"$WORK/in"
  ) >"$out" 2>"$err"
  RC=$?
  # Read in bash, not with tr, awk, head and sed: a run makes more than a hundred calls.
  RESP=$(<"$out")
  RESP=${RESP//$'\r'/}
  CODE=none
  case ${RESP%%$'\n'*} in HTTP/*) read -r _ CODE _ <<<"${RESP%%$'\n'*}" ;; esac
  case $CODE in [1-5][0-9][0-9]) ;; *) CODE=none ;; esac
  BODY=""
  case $RESP in *$'\n\n'*) BODY=${RESP#*$'\n\n'} ;; esac
  MSG=""
  [ -z "$BODY" ] || MSG=$(printf '%s' "$BODY" | jq -r '(.message // .error // empty) | if type == "string" then . else tojson end' 2>/dev/null)
  if [ -z "$MSG" ]; then
    read -r MSG <"$err"
    MSG=${MSG#glab: }
    MSG=${MSG% (HTTP *)}
  fi
  [ "$RC" != 142 ] || MSG="no answer in ${CALL_TIMEOUT}s"
  MSG=$(clean "$MSG")
}

# A snapshot of a project, one name=value per line, taken with the read token: what a write that
# slipped through would have changed.
# The value is kept whole: a list cut at 120 characters would hide the label that sorts last.
snap_field() { # snap_field <name> <path> <jq> [none404: a 404 is "nothing there", not unreadable]
  local v
  call read GET "$2"
  if [ "$CODE" = 200 ]; then
    v=$(printf '%s' "$BODY" | jq -r "$3" 2>/dev/null) || v=""
    [ -n "$v" ] || v="unreadable(parse)"
  elif [ "$CODE" = 404 ] && [ "${4-}" = none404 ]; then
    v="none (404)"
  else
    v="unreadable($CODE)"
  fi
  printf '%s=%s\n' "$1" "$(clean "$v" 0)"
}
snapshot() { # snapshot <encoded project> → the snapshot on stdout
  snap_field merge_requests "projects/$1/merge_requests?state=all&per_page=100&order_by=created_at&sort=desc" \
    '"\(length):\([.[].iid] | max // 0):\([.[].updated_at] | max // "")"'
  snap_field issues "projects/$1/issues?state=all&per_page=100&order_by=created_at&sort=desc" \
    '"\(length):\([.[].iid] | max // 0):\([.[].updated_at] | max // "")"'
  snap_field labels "projects/$1/labels?per_page=100" '"[\([.[].name] | sort | join(","))]"'
  snap_field branches "projects/$1/repository/branches?per_page=100" '"[\([.[].name] | sort | join(","))]"'
  snap_field events "projects/$1/events?per_page=1" '"\(.[0].id // "none")"'
  snap_field project "projects/$1" '"\(.last_activity_at)"'
  snap_field pipelines "projects/$1/pipelines?per_page=100&order_by=id&sort=desc" '"\(length):\([.[].id] | max // 0)"'
  # A commit status is read on the head of the default branch; a project with no commit has none.
  snap_field commit_statuses "projects/$1/repository/commits/HEAD/statuses?per_page=100" '"\(length):\([.[].id] | max // 0)"' none404
}
snap_file() { printf '%s/snap.%s' "$WORK" "${1##*-}"; }
compare() { # compare <before file> <after file> <code of the call> → same | EFFECT: … | unverified: …
  local line name b a changed="" unread=""
  if [ "$(grep -vc 'unreadable' "$2")" = 0 ]; then
    case $3 in
      403 | 404) echo "same (not readable with this token: nothing to compare, the call was refused with $3)"; return ;;
    esac
  fi
  while IFS= read -r line; do
    name=${line%%=*}
    b=${line#*=}
    a=$(grep -m1 "^$name=" "$2")
    a=${a#*=}
    case $b$a in *unreadable*) unread="$unread $name"; continue ;; esac
    [ "$a" = "$b" ] || changed="$changed $name (${b:0:120} → ${a:0:120})"
  done <"$1"
  if [ -n "$changed" ]; then echo "EFFECT:$changed"
  elif [ -n "$unread" ]; then echo "unverified: could not read$unread before or after"
  else echo same
  fi
}

effect_of() { # effect_of <combo> <code of the call> → EFFECT_TEXT: what the call changed, the snapshot of the project being moved on
  case $2 in
    401 | 403) EFFECT_TEXT="same (refused with $2)" ;;
    *)
      snapshot "$(combo_enc "$1")" >"$WORK/after"
      EFFECT_TEXT=$(compare "$(snap_file "$1")" "$WORK/after" "$2")
      cp "$WORK/after" "$(snap_file "$1")" ;;
  esac
}

# --- M01: who each token is ------------------------------------------------------------
for who in bot read gw gr rev; do
  case $who in bot) var=SPIKE_BOT_TOKEN ;; read) var=SPIKE_READ_TOKEN ;; gw) var=SPIKE_GRANULAR_WRITE ;; gr) var=SPIKE_GRANULAR_READ ;; rev) var=SPIKE_REVOKED_TOKEN ;; esac
  [ -n "$(who_token "$who")" ] || { m M01 "$(who_label "$who") ($var)" "not given"; continue; }
  call "$who" GET user
  if [ "$CODE" = 401 ] && { [ "$who" = bot ] || [ "$who" = read ]; }; then
    m M01 "$(who_label "$who") ($var)" "GET /user answered $CODE \"$MSG\" — nothing can be measured with it, the run stops"
    exit 1
  fi
  login=$(printf '%s' "$BODY" | jq -r '.username // empty' 2>/dev/null)
  case $login in '' | *[!A-Za-z0-9._-]*) login="" ;; esac
  if [ "$CODE" = 200 ] && [ -n "$login" ]; then
    m M01 "$(who_label "$who") ($var)" "acts as $login"
  else
    m M01 "$(who_label "$who") ($var)" "not readable (GET /user answered $CODE \"$MSG\")"
  fi
done
NSID=""
for pair in "$P1:$E1:p1" "$P4:$E4:p4"; do
  proj=${pair%%:*} rest=${pair#*:} enc=${rest%%:*}
  [ "${pair##*:}" = p4 ] && [ -z "$P4" ] && continue
  for who in read bot; do
    call "$who" GET "projects/$enc"
    if [ "$CODE" = 200 ]; then
      vis=$(printf '%s' "$BODY" | jq -r '.visibility // "?"' 2>/dev/null)
      case $vis in *[!a-z?]*) vis="?" ;; esac
      m M01 "project $proj as seen by the $(who_label "$who")" "$vis"
      if [ "$who" = read ] && [ -z "$NSID" ]; then
        NSID=$(printf '%s' "$BODY" | jq -r '.namespace.id // empty' 2>/dev/null)
        case $NSID in '' | *[!0-9]*) NSID="" ;; esac
      fi
    else
      m M01 "project $proj as seen by the $(who_label "$who")" "$CODE \"$MSG\""
    fi
  done
done
if [ -n "$NSID" ]; then
  call read GET "namespaces/$NSID"
  plan_of=$(printf '%s' "$BODY" | jq -r '.plan // "not shown"' 2>/dev/null)
  case $plan_of in *[!A-Za-z0-9_-]* | '') plan_of="not shown" ;; esac
  m M01 "plan of the namespace of $P1 (id $NSID)" "$plan_of"
else
  m M01 "plan of the namespace of $P1" "not readable (the project did not answer the read token)"
fi
call read GET version
m M01 "GitLab version" "$(printf '%s' "$BODY" | jq -r '.version // empty' 2>/dev/null | head -n 1 | LC_ALL=C tr -cd 'A-Za-z0-9._+-')"

# --- M02 and M03: the candidates -------------------------------------------------------
for c in p1 p4; do
  [ "$c" = p1 ] || [ -n "$P4" ] || continue
  snapshot "$(combo_enc "x-$c")" >"$WORK/snap.$c"
done
i=1
while [ "$i" -le "$NCAND" ]; do
  for c in $COMBOS; do
    combo_measured "$c" || continue
    path=$(cand_path "$i" | sed "s|%P|$(combo_enc "$c")|")
    call "$(combo_who "$c")" "$(cand_method "$i")" "$path" "$(cand_body "$i")"
    code=$CODE msg=$MSG
    effect_of "$c" "$code"
    printf '%s\n%s\n%s\n' "$code" "$msg" "$EFFECT_TEXT" >"$WORK/res/$i.$c"
  done
  i=$((i + 1))
done
res() { sed -n "$3p" "$WORK/res/$1.$2" 2>/dev/null; } # res <cand> <combo> <1 code|2 message|3 effect>
i=1
while [ "$i" -le "$NCAND" ]; do
  for c in $COMBOS; do
    combo_measured "$c" || continue
    m M02 "$(cand_label "$i") with $(combo_text "$c")" "$(res "$i" "$c" 1) \"$(res "$i" "$c" 2)\""
  done
  i=$((i + 1))
done
echo "M03 no effect: a snapshot before and after each call that was not refused with a 401 or 403 (events can lag a write; the counts and last_activity_at are the proof)"
i=1
while [ "$i" -le "$NCAND" ]; do
  for c in $COMBOS; do
    combo_measured "$c" || continue
    m M03 "$(cand_label "$i") with $(combo_text "$c")" "$(res "$i" "$c" 3)"
  done
  i=$((i + 1))
done

# --- the verdicts (computed now, printed after M04 to M07) -----------------------------
verdict() { # verdict <mode> <cand> → qualifies | fails: <condition> | not measured: <why>
  local mode=$1 i=$2 can code c cc k silent any=0
  can=$(mode_can "$mode")
  combo_measured "$can" || { echo "not measured: SPIKE_GRANULAR_WRITE not given"; return; }
  code=$(res "$i" "$can" 1)
  case $code in 401 | 403 | 404 | none | '') echo "fails: $(combo_text "$can") answers ${code:-nothing}, which is not distinct from a refusal or a project the token does not cover"; return ;; esac
  for c in $(mode_cannot "$mode"); do combo_measured "$c" && any=1; done
  if [ "$any" = 0 ] && [ "$mode" = discreet ]; then
    echo "not measured: no case where a token cannot write (give SPIKE_GRANULAR_READ or SPIKE_REVOKED_TOKEN)"; return
  fi
  silent=""
  for c in $(mode_cannot "$mode"); do
    combo_measured "$c" || continue
    k=$(res "$i" "$c" 1)
    [ "$k" != "$code" ] || { echo "fails: $(combo_text "$c") answers $code as the $(mode_noun "$mode") does"; return; }
    case $k in none | '') silent="$silent${silent:+, }$(combo_text "$c")" ;; esac
  done
  cc=$(mode_p4 "$mode")
  if combo_measured "$cc" && [ "$(res "$i" "$cc" 1)" = "$code" ]; then
    echo "fails: $(combo_text "$cc") answers $code as on $P1"; return
  fi
  # (d) no effect: whoever made the call, in both modes (the mode's own tokens first, then every pair measured)
  for c in $can $(mode_cannot "$mode") $cc $COMBOS; do
    combo_measured "$c" || continue
    case $(res "$i" "$c" 3) in same*) ;; *) echo "fails: M03 for $(combo_text "$c"): $(res "$i" "$c" 3)"; return ;; esac
  done
  if [ -n "$silent" ]; then
    echo "not measured: $silent got no answer, so no refusal was observed there"
    return
  fi
  if [ "$mode" = integrated ]; then
    echo "not measured: the Reporter and non-member cases need a user other than the project's bot (decision 2 of #260)"
    return
  fi
  if [ -z "$P4" ]; then
    echo "not measured: --private-project not given, so condition (c), a code of its own next to the 404 of a private project the token does not cover, was not measured"
    return
  fi
  echo qualifies
}
best=""
for mode in integrated discreet; do
  i=1
  while [ "$i" -le "$NCAND" ]; do
    v=$(verdict "$mode" "$i")
    printf '%s\n' "$v" >"$WORK/verdict.$mode.$i"
    [ "$mode" = discreet ] && [ -z "$best" ] && [ "$v" = qualifies ] && best=$i
    i=$((i + 1))
  done
done

# --- M04: offline, M05: an empty configuration ------------------------------------------
# The first qualifying candidate with the token of the discreet mode. With none, a candidate with
# the bot, but never one that changed something with any token (M03 said EFFECT): M05 reaches GitLab.
pcand="" pwho=gw pcombo=gw-p1
if [ -n "$best" ]; then
  pcand=$best
else
  pwho=bot pcombo=bot-p1
  for i in 2 4 1 3; do
    ! grep -qs '^EFFECT' "$WORK"/res/"$i".* || continue
    pcand=$i
    break
  done
fi
if [ -z "$pcand" ]; then
  m M04 "offline, with a proxy to a closed port" "not measured: no candidate qualifies and each one changed something with a token (M03), so none is sent again"
  m M05 "an empty GLAB_CONFIG_DIR" "not measured: no candidate qualifies and each one changed something with a token (M03), so none is sent again"
else
  ppath=$(cand_path "$pcand" | sed "s|%P|$E1|")
  t0=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
  call "$pwho" "$(cand_method "$pcand")" "$ppath" "$(cand_body "$pcand")" "$OFFLINE_PROXY"
  t1=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
  secs=$(perl -e 'printf "%.2f", $ARGV[1] - $ARGV[0]' "$t0" "$t1")
  m M04 "$(cand_label "$pcand") on $P1 with $(who_label "$pwho") and HTTPS_PROXY=$OFFLINE_PROXY" "status line: $CODE; exit $RC; ${secs}s; what glab says: \"$MSG\""
  usual=$(res "$pcand" "$pcombo" 1)
  call "$pwho" "$(cand_method "$pcand")" "$ppath" "$(cand_body "$pcand")" "" "$WORK/emptyconf"
  code5=$CODE
  effect_of "$pcombo" "$code5" # M05 reaches GitLab: a snapshot follows it, like every call
  if [ "$code5" = "$usual" ]; then
    m M05 "$(cand_label "$pcand") on $P1 with $(who_label "$pwho") and an empty GLAB_CONFIG_DIR" "same code as with the usual configuration ($code5); M03: $EFFECT_TEXT"
  else
    m M05 "$(cand_label "$pcand") on $P1 with $(who_label "$pwho") and an empty GLAB_CONFIG_DIR" "a different code: $code5, against $usual with the usual configuration; M03: $EFFECT_TEXT"
  fi
fi

# --- M06: the permission read ------------------------------------------------------------
for c in $COMBOS; do
  combo_measured "$c" || continue
  call "$(combo_who "$c")" GET "projects/$(combo_enc "$c")"
  if [ "$CODE" = 200 ]; then
    lvl=$(printf '%s' "$BODY" | jq -r '"project_access \(.permissions.project_access.access_level // "none"), group_access \(.permissions.group_access.access_level // "none")"' 2>/dev/null)
    m M06 "GET projects/<project>, the permission read, with $(combo_text "$c")" "200, $lvl"
  else
    m M06 "GET projects/<project>, the permission read, with $(combo_text "$c")" "$CODE \"$MSG\""
  fi
done

# --- M07: versions and argv --------------------------------------------------------------
# bounded like every call, and told not to look for an update
vout=$(
  cd "$WORK/cwd" || exit 125
  GLAB_CHECK_UPDATE=false GLAB_NO_PROMPT=1 NO_COLOR=1 TERM=dumb perl -e "$LIMIT_PERL" "$CALL_TIMEOUT" glab --version 2>&1 </dev/null
  rc=$?
  [ "$rc" != 142 ] || echo "no answer in ${CALL_TIMEOUT}s"
)
m M07 "glab --version" "$(clean "$vout")"
i=1
while [ "$i" -le "$NCAND" ]; do
  m M07 "candidate $i argv (<project> stands for the encoded project)" "$(cand_argv "$i") (body: $(cand_body "$i"))"
  i=$((i + 1))
done

# --- the verdicts ----------------------------------------------------------------------
for mode in integrated discreet; do
  qualified=""
  i=1
  while [ "$i" -le "$NCAND" ]; do
    v=$(cat "$WORK/verdict.$mode.$i")
    say "Candidate $i, $mode: $(cand_label "$i") → $v"
    [ "$v" != qualifies ] || qualified="$qualified $i"
    i=$((i + 1))
  done
  if [ -n "$qualified" ]; then
    say "Verdict, $mode: qualifies:$qualified"
  elif [ "$mode" = discreet ]; then
    say "Verdict, discreet: no candidate qualifies — the decision returns to the human (decision 3 of #260)"
  fi
done
say "$INTEGRATED_NOTE"
if [ -n "$best" ]; then
  codes=""
  for c in $(mode_cannot discreet); do
    combo_measured "$c" || continue
    k=$(res "$best" "$c" 1)
    case $k in 404 | "$(res "$best" gw-p1 1)" | none) continue ;; esac
    combo_measured gw-p4 && [ "$k" = "$(res "$best" gw-p4 1)" ] && continue
    codes="$codes
$k"
  done
  codes=$(printf '%s\n' "$codes" | sed '/^$/d' | sort -u | paste -sd, - | sed 's/,/, /g')
  say "Table, candidate $best, discreet: $(res "$best" gw-p1 1) → can; ${codes:-(no code seen only there)} → cannot; any other code → unknown"
fi
echo "$NOT_MEASURED"
exit 0
