# The hook refuses an elevated form with something around it, and names the exact form

## Status

accepted

## Date

2026-12-28

## Context

The elevation hook let through, untouched, any command that was not exactly one of its forms, as [0003](0003-hook-rewrites-two-forms.md) decided: it ran with the base token and the forge answered 403. An agent that wrote `cd x && gh pr merge …`, `gh pr edit … && gh pr merge …` or a merge piped into `tail` got that 403 and concluded that its token no longer allowed the merge. On a project followed over two weeks, the coordinator reached that conclusion twice and handed about twenty pull requests to the human, while about forty merges in the exact form had all worked. A merge the human ran with `!` in the session had the same fate, since it inherits the agents' token.

## Decision

For the coordinator (merge, GitHub release) and the pr-reviewer (review status), a command that is not the exact form but runs one of those commands in command position is refused with a `deny`, and the message gives the exact form and says to send it alone, in its own Bash call. Command position is the start, or after `&&`, `||`, `;`, `|`, `&`, a newline, `(` or a backtick, with assignments, `if`, `then` or `time` in front. A mention inside quotes, after a `#` or in a here-document is not a command and is not refused. A refusal exists only where the form does: an integrated project with the tokens on, the role that owns the form, a profile whose `approval.release` is `"agent"` or `"human"` for the release, GitHub for the merge. The status is refused only when it writes (it sets fields); a read of a status is not.

## Consequences

The hook now answers `deny` in one case, where it never did: its boundary moves from "never decides" to "decides only to refuse a command that would have taken a 403". It still never allows more than the exact form, so a mistake in the scan costs a refusal that an exact resend cures, or a missed refusal that costs what it always cost, a 403. The scan reads words and runs nothing. The brief tells the agents that a 403 on a form that is not exact is not a missing right. A merge by the human is run in their own terminal.

## Evidence

- [Task 310](https://github.com/olaurendeau/ola-workflow/issues/310)
