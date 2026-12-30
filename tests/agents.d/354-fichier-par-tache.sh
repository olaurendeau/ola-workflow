# shellcheck shell=bash disable=SC2016
# Sourced by tests/agents.test.sh, after its own blocks: ROOT, ok and ko are the suite's.
# --- A task writes its tests and its intended differences in files of its own (#354) -------
# A block appended to the end of tests/agents.test.sh or of scripts/brief-intended-differences
# puts every other open pull request in conflict at each merge. The rule is said where a
# contributor reads it, and in the developer prompt, where the agent that opens most of the
# pull requests reads it. Squeezed: both wrap.
contrib=$(tr -s '\n ' ' ' <"$ROOT/docs/contributing.md")
case $contrib in
  *'`tests/agents.d/<issue>-<slug>.sh`'*'`scripts/brief-intended-differences.d/<issue>`'*'never'*'end of'*'`tests/agents.test.sh`'*'`scripts/brief-intended-differences`'*)
    ok "docs/contributing.md: a task adds its tests and intended differences in files of its own, never at the end of the common ones" ;;
  *) ko "docs/contributing.md does not send a new task to tests/agents.d/<issue>-<slug>.sh and scripts/brief-intended-differences.d/<issue>, never the end of the common files" ;;
esac
dev=$(tr -s '\n ' ' ' <"$ROOT/agents/developer.md")
case $dev in
  *'`tests/agents.d/<issue>-<slug>.sh`'*'`scripts/brief-intended-differences.d/<issue>`'*'never'*'end of'*'`tests/agents.test.sh`'*'`scripts/brief-intended-differences`'*)
    ok "developer: the tests and intended differences of a task go in files of its own, never at the end of the common ones" ;;
  *) ko "developer: the prompt does not send a task's tests and intended differences to their own files, away from the end of the common ones" ;;
esac
