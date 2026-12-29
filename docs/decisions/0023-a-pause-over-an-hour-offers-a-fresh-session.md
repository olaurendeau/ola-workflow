# A pause of more than an hour offers a fresh session, through a hook that never blocks

## Status

accepted

## Date

2026-12-28

## Context

The prompt cache of a session lives one hour. After a longer pause, the next turn rewrites the
whole context, about 130k tokens for a coordinator, where a fresh session starts at about 6k
and loses nothing, the forge being the memory ([Resume or start fresh](../../agents/coordinator.md)).
Epic #323, lever 7, looks for this saving. The human decided on 2026-12-28 that a
`UserPromptSubmit` hook offers it.

## Decision

`hooks/pause.sh` reads the pause in the session's own log: the timestamp of the last served
call (a record of `type: assistant`) in the end of `transcript_path`, against the current time,
past 3 600 s. It prints one line, which enters the context, and the coordinator offers the
human, in their language, to continue in a fresh session. The hook never blocks the prompt
(always exit 0): the decision says "offer", and an exit 2 would make the human send the
message again. It says nothing, stderr included, outside a project with a profile, without
`jq`, without a readable `transcript_path` or timestamp. `transcript_path` is
one of the common input fields of every hook event, `UserPromptSubmit` included, and the plain
text a `UserPromptSubmit` hook prints on exit 0 is added to the context, both in the Claude Code
hooks documentation read on 2026-12-29; the silence covers a version that would not give the
path.

## Consequences

Nothing is stored: the age of the cache is read where it is written, and only the first prompt
after the pause sees it, since that prompt makes a newer call. A log whose format changes
makes the hook silent, not wrong. A pause is not an error: the human can answer that they
continue here. The documentation says the log is written asynchronously, so the last record can
lag the current turn; the call it lags behind is the one before, which is the one that counts.
The event also fires when a background agent reports back, in a prompt the harness writes and
that opens with a task-notification tag. The human is not there, so the hook says nothing for
it: a coordinator that stopped to offer a fresh session would leave the report unhandled, and
a `/clear` would lose the reports of the agents still running. The payload carries nothing
else that tells such a prompt from a typed one, so the opening tag is the test.

## Evidence

Epic #323; task #341. The decision is the human's, 2026-12-28, recorded in #341. The
behaviour is pinned by `tests/pause.test.sh`, on logs whose timestamps are computed from the
time of the test.
