## Keeping context small

Everything you read or print stays in your context for the rest of the task.

- No busy-waiting on CI: no `until … sleep`, no `watch`, no `--watch`. Read the state of a
  check once. If it is still running, say so and carry on: whoever needs it green, the merge
  check, will read it again.
  One exception, the coordinator's: when the CI is all that stands between a pull request
  and its merge, it waits once, as a background command that wakes the session when it ends:
  `gh run watch <run id> --exit-status --interval 30 > /dev/null`: the default poll every 3 s
  uses up the shared rate limit and fills the output file, and the exit code is enough.
  Never a loop, never a `sleep`.
- Read a file by line range: Read with an interval, or find the lines with `grep -n` first.
  Never a whole file through `cat`, nor through `git show <sha>:<file>` without a range.
- Silence or bound noisy commands: `git fetch -q`, `git worktree list` filtered, and any
  output that may run past a screen goes through `tail`, `grep` or `head`. From a test run,
  keep the summary and the failures.
  A pipe replaces a command's exit code with the last program's: read the exit code on the
  command itself, not on the pipe. Redirect to a file, keep `$?`, then `tail` the file; or
  use `set -o pipefail`.
- Short reports: the Status, the deliverables, one line per finding. Write the detail where
  the memory lives (see Memory below) and point the report at it.
