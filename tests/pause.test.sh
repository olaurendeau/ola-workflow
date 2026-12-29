#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
#   SC2015, `A && ok || ko`: ok() only counts and prints, so ko() cannot run after a passing test.
#   SC2016: `${CLAUDE_PLUGIN_ROOT}` in single quotes is the text of hooks.json being compared.
# hooks/pause.sh: on the first prompt after a pause of more than an hour, one line goes into
# the context so that the coordinator offers a fresh session. The pause is read in the
# session's own log: the timestamp of the last served call (`type: assistant`), compared to
# now, past 3600 s. It never blocks the prompt, and never says anything it cannot ground.
#
# The logs are fixtures whose timestamps are computed by jq from the time of the test, in the
# shape Claude Code writes them (ISO 8601 with milliseconds, UTC).
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch pause
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME"

PROJECT=$WORK/project
mkdir -p "$PROJECT/.claude"
git -C "$PROJECT" -c init.defaultBranch=main init -q 2>/dev/null
printf '{"mode":"integrated"}\n' >"$PROJECT/.claude/workflow.json"
NOWHERE=$WORK/nowhere
mkdir -p "$NOWHERE"

ago() { # ago <seconds> → an ISO 8601 timestamp with milliseconds, that long ago
  jq -nr --argjson s "$1" '(now - $s) | strftime("%Y-%m-%dT%H:%M:%S") + ".123Z"'
}
entry() { # entry <type> <seconds ago> → one line of the log
  jq -nc --arg t "$1" --arg ts "$(ago "$2")" '{type:$t,timestamp:$ts,message:{}}'
}

run() { # run <cwd> <transcript path or ""> [prompt] → stdout; stderr to $WORK/err; exit code to $WORK/rc
  local dir=$1 tp=$2 prompt=${3:-hello}
  jq -n --arg d "$dir" --arg t "$tp" --arg p "$prompt" \
    '{hook_event_name:"UserPromptSubmit",session_id:"t",cwd:$d,prompt:$p}
     + (if $t == "" then {} else {transcript_path:$t} end)' |
    bash "$ROOT/hooks/pause.sh" 2>"$WORK/err"
  echo $? >"$WORK/rc"
}
silent() { # silent <label> <out> → ok when nothing on stdout or stderr and exit 0
  if [ -z "$2" ] && [ ! -s "$WORK/err" ] && [ "$(cat "$WORK/rc")" = 0 ]; then ok "$1"
  else ko "$1 — stdout '$2', stderr '$(cat "$WORK/err")', exit $(cat "$WORK/rc")"; fi
}

# The exact sentence, for a pause of N minutes.
line() { # line <minutes>
  printf 'ola-workflow: the last reply of this session was %s min ago, past the one-hour prompt cache, so this turn rewrote the whole context. Offer the human to continue in a fresh session.' "$1"
}

# --- a pause past the hour says it ---------------------------------------------------
log=$WORK/two-hours.jsonl
{ entry user 7300; entry assistant 7200; } >"$log"
out=$(run "$PROJECT" "$log")
if [ "$out" = "$(line 120)" ] && [ ! -s "$WORK/err" ] && [ "$(cat "$WORK/rc")" = 0 ]; then
  ok "2 h: the line, with the minutes, exit 0, nothing on stderr"
else
  ko "2 h: got '$out' (exit $(cat "$WORK/rc"), stderr '$(cat "$WORK/err")')"
fi

# --- a background agent's report is not the human coming back -------------------------
# The harness delivers it as a prompt that opens with a task-notification tag. The human is
# not there, so the hook says nothing: the coordinator must not stop to offer a fresh session.
log=$WORK/notification.jsonl
{ entry user 4300; entry assistant 4200; } >"$log"
notification='<task-notification>
<task-id>a1</task-id>
<status>completed</status>
</task-notification>'
silent "a task-notification prompt after 70 min: nothing" "$(run "$PROJECT" "$log" "$notification")"
silent "a task-notification prompt after leading whitespace: nothing" "$(run "$PROJECT" "$log" "
  $notification")"
out=$(run "$PROJECT" "$log" "what is <task-notification> in this log?")
[ "$out" = "$(line 70)" ] && ok "the tag in the middle of a typed prompt: the line (only a prompt that starts with it is silent)" ||
  ko "the tag in the middle of a typed prompt: got '$out'"

out=$(run "$PROJECT" "$log" " what is <task-notification> in this log?")
[ "$out" = "$(line 70)" ] && ok "a typed prompt that starts with a space, the tag later: the line (the tag must open the prompt)" ||
  ko "a typed prompt with a leading space, the tag later: got '$out'"

# --- under the hour, nothing ---------------------------------------------------------
log=$WORK/fifty-nine.jsonl
{ entry assistant 3540; entry user 3530; } >"$log"
silent "59 min: nothing" "$(run "$PROJECT" "$log")"

# --- the served call counts, not the last line ---------------------------------------
log=$WORK/user-after.jsonl
{ entry assistant 7200; entry user 5; } >"$log"
out=$(run "$PROJECT" "$log")
[ "$out" = "$(line 120)" ] && ok "an old assistant then a recent user: the line (the served call counts)" ||
  ko "an old assistant then a recent user: got '$out'"

# --- the lines that are not a call are skipped, the log is only read at its end -------
log=$WORK/noise.jsonl
{ entry assistant 7200; printf '{"type":"data-flow-records","v":1}\n'; entry system 10; } >"$log"
out=$(run "$PROJECT" "$log")
[ "$out" = "$(line 120)" ] && ok "records of other types after the call are skipped" ||
  ko "records of other types: got '$out'"

log=$WORK/long.jsonl
{ entry assistant 7200; for _ in $(seq 1 3000); do entry user 5; done; } >"$log"
out=$(run "$PROJECT" "$log")
[ -z "$out" ] && [ "$(cat "$WORK/rc")" = 0 ] && ok "only the end of the log is read: a call past it is not seen" ||
  ko "a very long log: got '$out'"

# --- what it cannot ground, it does not say ------------------------------------------
log=$WORK/old.jsonl
{ entry assistant 7200; } >"$log"
silent "no profile: nothing" "$(run "$NOWHERE" "$log")"
silent "no transcript_path in the payload: nothing" "$(run "$PROJECT" "")"
silent "a log that is not there: nothing" "$(run "$PROJECT" "$WORK/absent.jsonl")"

log=$WORK/half.jsonl
{ entry assistant 7200; printf '{"type":"assistant","timest'; } >"$log"
out=$(run "$PROJECT" "$log")
[ "$out" = "$(line 120)" ] && [ ! -s "$WORK/err" ] && ok "a last line half written is ignored, the one before it counts" ||
  ko "half written last line: got '$out' (stderr '$(cat "$WORK/err")')"

log=$WORK/half-only.jsonl
printf '{"type":"assistant","timest' >"$log"
silent "only a half written line: nothing" "$(run "$PROJECT" "$log")"

log=$WORK/unreadable.jsonl
printf '{"type":"assistant","timestamp":"yesterday"}\n' >"$log"
silent "an unreadable timestamp: nothing" "$(run "$PROJECT" "$log")"

log=$WORK/no-assistant.jsonl
{ entry user 7200; } >"$log"
silent "no served call in the log: nothing" "$(run "$PROJECT" "$log")"

: >"$WORK/empty.jsonl"
silent "an empty log: nothing" "$(run "$PROJECT" "$WORK/empty.jsonl")"

# A timestamp in the future (clock skew) is not a pause.
log=$WORK/future.jsonl
{ entry assistant -600; } >"$log"
silent "a timestamp in the future: nothing" "$(run "$PROJECT" "$log")"

# No jq on the PATH: nothing, and no error. The hook is run with a PATH that holds bash and
# the basic tools but not jq.
mkdir -p "$WORK/nojq"
for t in bash cat tail sed grep awk tr head dirname date printf git; do
  p=$(command -v "$t") && ln -sf "$p" "$WORK/nojq/$t"
done
log=$WORK/nojq.jsonl
{ entry assistant 7200; } >"$log"
out=$(printf '%s' "{\"cwd\":\"$PROJECT\",\"transcript_path\":\"$log\"}" | PATH=$WORK/nojq /bin/bash "$ROOT/hooks/pause.sh" 2>"$WORK/err"; echo "rc=$?")
if [ "$out" = "rc=0" ] && [ ! -s "$WORK/err" ]; then ok "no jq: nothing, exit 0"
else ko "no jq: got '$out', stderr '$(cat "$WORK/err")'"; fi

# --- the wiring ----------------------------------------------------------------------
cmd=$(jq -r '.hooks.UserPromptSubmit[0].hooks[0] | "\(.type) \(.command) \(.args | join(" ")) \(.timeout)"' "$ROOT/hooks/hooks.json")
if [ "$cmd" = 'command bash ${CLAUDE_PLUGIN_ROOT}/hooks/pause.sh 10' ]; then
  ok "hooks.json links UserPromptSubmit to hooks/pause.sh, timeout 10"
else
  ko "hooks.json: UserPromptSubmit is '$cmd'"
fi
if jq -e '.description | test("pause")' "$ROOT/hooks/hooks.json" >/dev/null; then
  ok "the description of hooks.json names the new hook"
else
  ko "the description of hooks.json does not name the pause hook"
fi

# The two forms tests/run.sh reads: it checks the announced count against the verdicts printed.
if [ "$failures" -gt 0 ]; then
  echo "$failures of $total pause test(s) failed"
  exit 1
fi
echo "all $total pause tests passed"
