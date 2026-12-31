# shellcheck shell=bash disable=SC2016
# Sourced by tests/agents.test.sh, after its own blocks: ROOT, ok and ko are the suite's.
# --- merge.areas_catch_up: the paths that always force a catch-up (#358) ------------------
# The merge line of the configuration doc names the key, says it forces the catch-up, and says
# that it wins over merge.behind and over areas_ignore. Squeezed: the line wraps nowhere, but
# the table cell is long.
merge_row=$(grep -m1 '^| `merge` |' "$ROOT/docs/configuration.md" | tr -s '\n ' ' ')
case $merge_row in
  *'`areas_catch_up`'*'globs'*'catch up'*'whatever'*'`behind`'*'`areas_ignore`'*)
    ok "docs/configuration.md: the merge line names areas_catch_up and what it does" ;;
  *) ko "docs/configuration.md: the merge line does not say that areas_catch_up forces the catch-up whatever behind says, areas_ignore included" ;;
esac
