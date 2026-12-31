# shellcheck shell=bash disable=SC2016
# Sourced by tests/agents.test.sh, after its own blocks: ROOT, ok and ko are the suite's.
# --- merge.behind_checks: a project with no CI on its base (#359) -------------------------
# The merge line of the configuration doc names the key, its two values, and says that
# review-status stands in for the checks of the base's head, with no required_checks.
merge_row=$(grep -m1 '^| `merge` |' "$ROOT/docs/configuration.md" | tr -s '\n ' ' ')
case $merge_row in
  *'`behind_checks`'*'`base`'*'`review-status`'*'status'*'stands in'*'`required_checks`'*)
    ok "docs/configuration.md: the merge line names behind_checks, its two values and what review-status stands in for" ;;
  *) ko "docs/configuration.md: the merge line does not say that behind_checks review-status stands in for the checks of the base's head, with no required_checks" ;;
esac
