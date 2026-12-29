#!/usr/bin/env bash
# UserPromptSubmit: after more than an hour without a reply, the prompt cache is gone and the
# turn that starts now rewrites the whole context. This hook says so, in one line on stdout,
# which goes into the context: the coordinator then offers the human to continue in a fresh
# session, the forge being the memory.
#
# The pause is read in the session's own log (`transcript_path` of the payload): the
# timestamp of the last served call, a record of `type: assistant`, against the current time.
# That is the age of the cache, it needs nothing stored, and only the first prompt after the
# pause sees it, since that prompt makes a newer call.
#
# It speaks only to a human's prompt, not to one the harness generates (a background agent's
# report). It never blocks the prompt (always exit 0: an exit 2 would erase it and make the
# human send it again) and never says what it cannot ground. Outside a project with a profile,
# without jq, without a readable log or timestamp, it says nothing at all, stderr included.
#
# Only the end of the log is read, and the time is computed by jq (`now`, then
# `fromdateiso8601` once the milliseconds are cut), which holds on bash 3.2 and macOS where
# `date -d` does not exist.
set -uo pipefail

SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=hooks/lib/profile.sh
. "$SELF_DIR/lib/profile.sh"

# How much of the end of the log is read, in bytes. A served call is a short line; the lines
# that follow it are tool results, which can be long, so this is generous, not a whole log.
TAIL_BYTES=200000
# The cache lives one hour.
PAUSE_SECONDS=3600

command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] || cwd=$(pwd)
ola_profile_path "$cwd" >/dev/null 2>&1 || exit 0

# A background agent's report reaches the session as a prompt the harness writes, opening with
# a task-notification tag: the human is not there, and a coordinator that stopped to offer a
# fresh session would leave that report unhandled (and a /clear would lose the reports of the
# agents still running). The payload carries nothing else that tells such a prompt from a typed
# one, so the opening tag is the test; the same tag in the middle of a typed prompt is not.
prompt=$(printf '%s' "$input" | jq -r '.prompt // empty' 2>/dev/null)
# Leading whitespace is dropped first, so the tag has to come right after it: a pattern with
# `[[:space:]]*` before the tag would also match a typed prompt with the tag anywhere later.
case "${prompt#"${prompt%%[![:space:]]*}"}" in
  '<task-notification>'*) exit 0 ;;
esac

transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null)
[ -n "$transcript" ] && [ -r "$transcript" ] || exit 0

# `fromjson?` drops the line the cut fell in the middle of, and one still being written.
last=$(tail -c "$TAIL_BYTES" "$transcript" 2>/dev/null |
  jq -Rr 'fromjson? | select(type == "object" and .type == "assistant") | .timestamp // empty' 2>/dev/null |
  tail -n 1)
[ -n "$last" ] || exit 0

minutes=$(jq -nr --arg ts "$last" --argjson limit "$PAUSE_SECONDS" '
  try (now - ($ts | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)) catch empty
  | select(. > $limit) | (. / 60 | floor)' 2>/dev/null)
[ -n "$minutes" ] || exit 0

echo "ola-workflow: the last reply of this session was $minutes min ago, past the one-hour prompt cache, so this turn rewrote the whole context. Offer the human to continue in a fresh session."
exit 0
