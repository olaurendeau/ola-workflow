#!/usr/bin/env bash
# shellcheck disable=SC2015
#   SC2015, `A && ok || ko`: ok() only counts and prints, so ko() cannot run after a passing test.
# The `approval` key in the Escalation section of the brief, in both modes: what a profile
# without it prints (nothing new), what each step and each value prints, and what a value the
# schema refuses is read as. Throwaway repositories and a throwaway HOME, no network.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch approval
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME"
unset GH_TOKEN GITHUB_TOKEN

# One repository per mode. Integrated reads the profile the project commits, discreet the one
# in HOME, so a profile is written where its mode says.
INT=$WORK/integrated
DIS=$WORK/discreet
for r in "$INT" "$DIS"; do
  mkdir -p "$r"
  git -C "$r" -c init.defaultBranch=main init -q
  git -C "$r" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
done
git -C "$INT" remote add origin https://github.com/someone/integrated.git
git -C "$DIS" remote add origin https://github.com/someone/discreet.git
mkdir -p "$INT/.claude" "$HOME/.claude/workflow-profiles/github.com/someone/discreet"

# A brief takes about a second, and the same profile is asked for by several checks: each
# one is rendered once and kept.
mkdir -p "$WORK/cache"
escalation() { # escalation <mode> <profile json> → the Escalation section of the brief
  local mode=$1 json=$2 repo=$INT file=$INT/.claude/workflow.json cached
  cached=$WORK/cache/$(printf '%s %s' "$mode" "$json" | cksum | tr ' ' _)
  if [ ! -f "$cached" ]; then
    if [ "$mode" = discreet ]; then
      repo=$DIS
      file=$HOME/.claude/workflow-profiles/github.com/someone/discreet/profile.json
    fi
    printf '%s\n' "$json" >"$file"
    "$ROOT/bin/ola-workflow-brief" "$repo" 2>&1 |
      awk '/^## Escalation/ { on = 1 } on { print } /^Record a decision/ { on = 0 }' >"$cached"
  fi
  cat "$cached"
}

has() { # has <text> <line> → 0 when the line is in the text, whole
  printf '%s\n' "$1" | grep -qxF -- "$2"
}
mentions() { # mentions <text> <fragment>
  printf '%s\n' "$1" | grep -qF -- "$2"
}
check() { # check <label> <command...>
  local label=$1
  shift
  if "$@"; then ok "$label"; else ko "$label"; fi
}
lacks() { ! "$@"; }
lineno() { # lineno <text> <line> → the number of the first line equal to it, 0 when none
  printf '%s\n' "$1" | awk -v want="$2" '$0 == want { print NR; found = 1; exit } END { if (!found) print 0 }'
}

# The Design section of the brief, whole, for the line that says who approves the design.
design_section() { # design_section <mode> <profile json> → the Design section of the brief
  local mode=$1 json=$2 repo=$INT file=$INT/.claude/workflow.json cached
  cached=$WORK/cache/design_$(printf '%s %s' "$mode" "$json" | cksum | tr ' ' _)
  if [ ! -f "$cached" ]; then
    if [ "$mode" = discreet ]; then
      repo=$DIS
      file=$HOME/.claude/workflow-profiles/github.com/someone/discreet/profile.json
    fi
    printf '%s\n' "$json" >"$file"
    "$ROOT/bin/ola-workflow-brief" "$repo" 2>&1 |
      awk '/^## Design/ { on = 1 } on && /^## / && !/^## Design/ { on = 0 } on { print }' >"$cached"
  fi
  cat "$cached"
}

FIXED_1='- Loosening a check or a quality threshold.'
FIXED_2='- Ruling that a security finding is a false positive.'
FIXED_3='- Widening a token, or what a token may do.'
FIXED_4='- Changing the settings or the rulesets of the repository.'
RELEASE_CURRENT="- Release: whether to release, and the version. The release itself is the human's act."
RELEASE_HUMAN='- Release: the human decides whether to release, and the version. Once they have asked, the coordinator does the whole chain: the release pull request, the annotated tag, the GitHub release.'

for mode in integrated discreet; do
  base='"mode": "'$mode'"'

  # --- Without the key, nothing of the new texts ------------------------------------------
  out=$(escalation "$mode" "{$base}")
  check "$mode: without approval, the release line is the current one" has "$out" "$RELEASE_CURRENT"
  for text in "$FIXED_1" "$FIXED_2" "$FIXED_3" "$FIXED_4" 'Who approves each step' 'the whole chain' 'my default'; do
    check "$mode: without approval, no \"$text\"" lacks mentions "$out" "$text"
  done
  withextra=$(escalation "$mode" "{$base, \"escalation_extra\": [\"changing the billing provider\"]}")
  check "$mode: without approval, escalation_extra still follows the list" has "$withextra" '- changing the billing provider'

  # --- The four fixed lines, whatever the values ------------------------------------------
  for approval in '{}' '{"design": "human"}' '{"design": "agent"}' '{"architecture": "human"}' \
                  '{"architecture": "agent"}' '{"merge": "human"}' '{"merge": "agent"}' \
                  '{"merge": {"human_when": {"paths": ["infra/**"]}}}' '{"release": "human"}' \
                  '{"release": "agent"}' '{"design": "maybe"}' '{"merge": {}}' '{"release": "maybe"}'; do
    out=$(escalation "$mode" "{$base, \"approval\": $approval}")
    for line in "$FIXED_1" "$FIXED_2" "$FIXED_3" "$FIXED_4"; do
      check "$mode: approval $approval keeps \"${line#- }\"" has "$out" "$line"
    done
    check "$mode: approval $approval prints who approves each step" mentions "$out" 'Who approves each step:'
  done

  # --- escalation_extra lengthens the list and removes none of it -------------------------
  plain=$(escalation "$mode" "{$base, \"approval\": {}}")
  extended=$(escalation "$mode" "{$base, \"approval\": {}, \"escalation_extra\": [\"changing the billing provider\", \"anything under legal/\"]}")
  for line in "$FIXED_1" "$FIXED_2" "$FIXED_3" "$FIXED_4" "$RELEASE_CURRENT" '- changing the billing provider' '- anything under legal/'; do
    check "$mode: with escalation_extra, \"${line#- }\" is there" has "$extended" "$line"
  done
  without_extra=$(printf '%s\n' "$extended" | grep -vxF -e '- changing the billing provider' -e '- anything under legal/')
  [ "$without_extra" = "$plain" ] &&
    ok "$mode: escalation_extra adds its lines and changes nothing else" ||
    ko "$mode: escalation_extra changed more than its own lines"
  first=$(lineno "$extended" "$FIXED_4")
  last=$(lineno "$extended" '- anything under legal/')
  block=$(lineno "$extended" 'Who approves each step:')
  order="$first,$last,$block"
  { [ "$first" -gt 0 ] && [ "$first" -lt "$last" ] && [ "$last" -lt "$block" ]; } &&
    ok "$mode: the fixed lines, then escalation_extra, then who approves ($order)" ||
    ko "$mode: the order is not fixed lines, escalation_extra, who approves ($order)"

  # --- The Design section: who approves the design ----------------------------------------
  APPROVAL_HUMAN='Approval:         the human, after the design-reviewer: the coordinator stops until they say yes'
  APPROVAL_AGENT='Approval:         the design-reviewer'
  out=$(design_section "$mode" "{$base}")
  check "$mode: without approval, the Design section is there" has "$out" '## Design — visual work'
  check "$mode: without approval, no Approval line in Design" lacks mentions "$out" 'Approval:'
  out=$(design_section "$mode" "{$base, \"approval\": {\"design\": \"human\"}}")
  check "$mode: design human, the Approval line of the human" has "$out" "$APPROVAL_HUMAN"
  check "$mode: design human, not the design-reviewer alone" lacks has "$out" "$APPROVAL_AGENT"
  check "$mode: design human, the Approval line ends the section, aligned with the labels" \
    mentions "$(printf '%s\n' "$out" | tail -n 1)" 'Approval:         the human'
  for approval in '{"design": "agent"}' '{}' '{"merge": "human"}'; do
    out=$(design_section "$mode" "{$base, \"approval\": $approval}")
    check "$mode: design $approval, the Approval line of the design-reviewer" has "$out" "$APPROVAL_AGENT"
    check "$mode: design $approval, not the human" lacks mentions "$out" 'the coordinator stops'
  done
  for bad in '"maybe"' '["agent"]' 'null'; do
    out=$(design_section "$mode" "{$base, \"approval\": {\"design\": $bad}}")
    check "$mode: design $bad is read as human, in the Design section too" has "$out" "$APPROVAL_HUMAN"
  done

  # --- Release ----------------------------------------------------------------------------
  out=$(escalation "$mode" "{$base, \"approval\": {\"release\": \"agent\"}}")
  check "$mode: release agent, no Release line in the list" lacks mentions "${out%%Who approves each step:*}" '- Release:'
  case $mode in
    integrated)
      check "$mode: release agent, the block says the coordinator decides" \
        has "$out" '- Release: the coordinator decides whether to release, and the version' ;;
    discreet)
      check "$mode: release agent, the block says nothing is published here" \
        has "$out" '- Release: nothing is published on the forge here' ;;
  esac
  out=$(escalation "$mode" "{$base, \"approval\": {\"release\": \"human\"}}")
  if [ "$mode" = integrated ]; then
    check "$mode: release human, the line of the whole chain" has "$out" "$RELEASE_HUMAN"
    check "$mode: release human, no line of the current text" lacks has "$out" "$RELEASE_CURRENT"
    check "$mode: release human, no longer the human's act" lacks mentions "$out" "is the human's act"
  else
    # Nothing is published on the forge here, and the hook accepts no release command: the line
    # promises neither the annotated tag nor the GitHub release, whatever the key says.
    check "$mode: release human, the current line, as nothing is published" has "$out" "$RELEASE_CURRENT"
    check "$mode: release human, not the whole chain" lacks has "$out" "$RELEASE_HUMAN"
    check "$mode: release human, the block says nothing is published here" \
      has "$out" '- Release: nothing is published on the forge here'
  fi
  if [ "$mode" = discreet ]; then
    for release in '"agent"' '"human"'; do
      out=$(escalation "$mode" "{$base, \"approval\": {\"release\": $release}}")
      check "$mode: release $release, no word of a tag" lacks mentions "$out" 'annotated tag'
      check "$mode: release $release, no word of a GitHub release" lacks mentions "$out" 'GitHub release'
      check "$mode: release $release, no word of the whole chain" lacks mentions "$out" 'the whole chain'
    done
  fi
  for approval in '{}' '{"release": "maybe"}' '{"release": ["agent"]}' '{"release": ["human"]}' \
                  '{"release": "agent\n"}' '{"release": "human\n"}' '{"release": null}'; do
    out=$(escalation "$mode" "{$base, \"approval\": $approval}")
    check "$mode: release $approval, the current line" has "$out" "$RELEASE_CURRENT"
    check "$mode: release $approval, not the whole chain" lacks has "$out" "$RELEASE_HUMAN"
  done
  out=$(escalation "$mode" "{$base, \"approval\": {}}")
  [ "$mode" = integrated ] &&
    check "$mode: release omitted is marked as a default" \
      has "$out" '- Release: the human decides, and acts (not in the profile — my default)'
  out=$(escalation "$mode" "{$base, \"approval\": {\"release\": \"human\"}}")
  [ "$mode" = integrated ] &&
    check "$mode: release human is not marked as a default" \
      has "$out" '- Release: the human decides; once they have asked, the coordinator does the whole chain'

  # --- Design and architecture ------------------------------------------------------------
  for step in Design Architecture; do
    key=$(printf '%s' "$step" | tr '[:upper:]' '[:lower:]')
    out=$(escalation "$mode" "{$base, \"approval\": {}}")
    check "$mode: $key omitted is marked as a default" mentions "$out" "- $step: "
    case $key in
      design) agent='the design-reviewer, with no stop for the human' ;;
      *) agent='no stop for the human' ;;
    esac
    check "$mode: $key omitted reads as an agent, marked" has "$out" "- $step: $agent (not in the profile — my default)"
    out=$(escalation "$mode" "{$base, \"approval\": {\"$key\": \"agent\"}}")
    check "$mode: $key agent, not marked" has "$out" "- $step: $agent"
    out=$(escalation "$mode" "{$base, \"approval\": {\"$key\": \"human\"}}")
    check "$mode: $key human" has "$out" "- $step: the human"
    # What the schema refuses is the most restrictive, however close to a valid value it is:
    # an array of one valid string, a valid string and a newline, null, an object.
    for bad in '"maybe"' '3' '["agent"]' '["human"]' '"agent\n"' '"agent "' '"Agent"' 'null' '{}' '{"human_when": {}}'; do
      out=$(escalation "$mode" "{$base, \"approval\": {\"$key\": $bad}}")
      check "$mode: $key $bad is read as human" has "$out" "- $step: the human"
    done
  done

  # --- Merge ------------------------------------------------------------------------------
  if [ "$mode" = discreet ]; then
    for approval in '{}' '{"merge": "human"}' '{"merge": "agent"}'; do
      out=$(escalation "$mode" "{$base, \"approval\": $approval}")
      check "$mode: merge $approval, nothing is merged here" has "$out" '- Merge: nothing is merged here'
    done
  else
    out=$(escalation "$mode" "{$base, \"approval\": {\"merge\": \"human\"}}")
    check "$mode: merge human" has "$out" '- Merge: the human merges every pull request'
    out=$(escalation "$mode" "{$base, \"approval\": {\"merge\": \"agent\"}}")
    check "$mode: merge agent" has "$out" '- Merge: the coordinator merges a pull request whose gate holds'
    out=$(escalation "$mode" "{$base, \"approval\": {\"merge\": {\"human_when\": {\"paths\": [\"infra/**\"]}}}}")
    check "$mode: merge human_when" mentions "$out" '- Merge: the human merges a pull request that touches a path or matches a pattern of approval.merge.human_when'
    out=$(escalation "$mode" "{$base, \"approval\": {}}")
    check "$mode: merge omitted reads merge.sensitive_*, marked" mentions "$out" 'merge.sensitive_paths or matches merge.sensitive_patterns, the coordinator any other whose gate holds (not in the profile — my default)'
    # The object form only when the schema accepts the whole object: a typo of `paths`, a key
    # beside human_when, a path that is no list, a pattern that is no pattern, all read as human.
    for bad in '"maybe"' '{}' '["agent"]' '["human"]' '"agent\n"' '"human\n"' 'null' \
               '{"human_when": {"path": ["infra/**"]}}' '{"human_when": {"paths": ["a"]}, "also": 1}' \
               '{"human_when": {"paths": "infra/**"}}' '{"human_when": {"paths": [3]}}' \
               '{"human_when": {"patterns": [3]}}' '{"human_when": {"patterns": [{"file": "a"}]}}' \
               '{"human_when": {"patterns": [{"regex": "x", "glob": "a"}]}}' \
               '{"human_when": {"patterns": [{"regex": "x", "exclude": "a"}]}}' \
               '{"human_when": []}' '{"human_when": null}'; do
      out=$(escalation "$mode" "{$base, \"approval\": {\"merge\": $bad}}")
      check "$mode: merge $bad is read as human" has "$out" '- Merge: the human merges every pull request'
    done
    for good in '{"human_when": {}}' '{"human_when": {"paths": ["a"], "patterns": ["x", {"regex": "y", "file": "f", "exclude": ["z"]}]}}'; do
      out=$(escalation "$mode" "{$base, \"approval\": {\"merge\": $good}}")
      check "$mode: merge $good is read as human_when" mentions "$out" '- Merge: the human merges a pull request that touches a path or matches a pattern of approval.merge.human_when'
    done
  fi
  # An approval that is no object refuses every step, so each is read as the most restrictive.
  for bad in '"agent"' '["agent"]' '3'; do
    out=$(escalation "$mode" "{$base, \"approval\": $bad}")
    check "$mode: approval $bad, design is the human" has "$out" '- Design: the human'
    check "$mode: approval $bad, architecture is the human" has "$out" '- Architecture: the human'
    check "$mode: approval $bad, release is the current line" has "$out" "$RELEASE_CURRENT"
    [ "$mode" = integrated ] &&
      check "$mode: approval $bad, merge is the human" has "$out" '- Merge: the human merges every pull request'
  done
done

# --- The Merging section ------------------------------------------------------------------
# What each value of approval.merge makes of the gate and of the RFR paragraph in the brief of
# the integrated mode; the discreet one has no gate, and says nobody merges.
merging() { # merging <mode> <profile json> → the Merging section, the last of the brief
  local mode=$1 json=$2 repo=$INT file=$INT/.claude/workflow.json cached
  cached=$WORK/cache/merging-$(printf '%s %s' "$mode" "$json" | cksum | tr ' ' _)
  if [ ! -f "$cached" ]; then
    if [ "$mode" = discreet ]; then
      repo=$DIS
      file=$HOME/.claude/workflow-profiles/github.com/someone/discreet/profile.json
    fi
    printf '%s\n' "$json" >"$file"
    "$ROOT/bin/ola-workflow-brief" "$repo" 2>&1 | awk '/^## Merging|^- Merging\./ { on = 1 } on { print }' >"$cached"
  fi
  cat "$cached"
}
INTB='"mode": "integrated"'
SENS='"sensitive_paths": ["secret/**"], "sensitive_patterns": [{"regex": "TOKEN"}]'
MERGE_CMD='gh pr merge <N> --squash --match-head-commit <SHA>'
humans() { # humans <text> → 0 when the text says every pull request is the human's, on its two lines
  has "$1" "Every pull request is the human's to merge: once the gate holds, add RFR and tell them;" &&
    has "$1" 'never run the merge command.'
}
GATE_PATHS='- no file touched under: secret/**'
GATE_PATTERN='- no sensitive pattern in the patch'

# Without approval.merge, the text it always had: merge.sensitive_* decide who merges.
out=$(merging integrated "{$INTB, \"merge\": {$SENS}}")
check "merging: default, the sensitive paths" has "$out" "$GATE_PATHS"
check "merging: default, the sensitive pattern" has "$out" "$GATE_PATTERN"
check "merging: default, the command" has "$out" "    $MERGE_CMD"
check "merging: default, the human merges a sensitive pull request" \
  has "$out" 'A file in a sensitive path, or a sensitive pattern in the patch, means the human merges.'
check "merging: default, RFR aside the sensitive paths" mentions "$out" 'the sensitive paths and patterns aside'
check "merging: default, not every pull request is the human's" lacks mentions "$out" "the human's to merge"
out=$(merging integrated "{$INTB, \"merge\": {$SENS}, \"approval\": {\"design\": \"human\"}}")
check "merging: approval without merge reads as the default" has "$out" "$GATE_PATHS"

# approval.merge beside merge.sensitive_*, in any form, is read as invalid, so as human: the
# schema refuses the pair, and Escalation and Merging must not contradict each other.
for merge in '"human"' '"agent"' '{"human_when": {"paths": ["x"]}}' '"maybe"'; do
  profile="{$INTB, \"merge\": {$SENS}, \"approval\": {\"merge\": $merge}}"
  out=$(merging integrated "$profile")
  check "merging: approval.merge $merge beside merge.sensitive_*, every pull request is the human's" humans "$out"
  check "merging: approval.merge $merge beside merge.sensitive_*, no merge command" lacks mentions "$out" 'gh pr merge'
  check "merging: approval.merge $merge beside merge.sensitive_*, no sensitive path listed" lacks mentions "$out" 'secret/**'
  esc=$(escalation integrated "$profile")
  check "merging: approval.merge $merge beside merge.sensitive_*, Escalation agrees" has "$esc" '- Merge: the human merges every pull request'
done
out=$(merging integrated "{$INTB, \"merge\": {\"sensitive_paths\": null}, \"approval\": {\"merge\": \"agent\"}}")
check "merging: a null sensitive_paths is still a conflict" humans "$out"
out=$(merging integrated "{$INTB, \"merge\": {\"review_status\": \"x\"}, \"approval\": {\"merge\": \"agent\"}}")
check "merging: merge without sensitive_*, agent is no conflict" mentions "$out" 'gh pr merge'

# human: no sensitive line, no command, every pull request is the human's.
out=$(merging integrated "{$INTB, \"approval\": {\"merge\": \"human\"}}")
check "merging: human, every pull request is the human's" humans "$out"
check "merging: human, no instruction to run the merge" lacks mentions "$out" 'gh pr merge'
check "merging: human, no sensitive line" lacks mentions "$out" 'sensitive'
check "merging: human, no file line" lacks mentions "$out" 'no file touched under'
check "merging: human, the rest of the gate stays" has "$out" '- the branch is not behind main'
check "merging: human, the status stays" has "$out" '- status agent-review successful on that same SHA'
check "merging: human, RFR then tell the human" has "$out" '- Ready: add it, then tell the human the merge is theirs.'
check "merging: human, the RFR commands stay" mentions "$out" 'gh pr edit <N> --add-label RFR'

# agent: the gate without the sensitive lines and without the paragraph on who merges.
out=$(merging integrated "{$INTB, \"approval\": {\"merge\": \"agent\"}}")
check "merging: agent, the command" has "$out" "    $MERGE_CMD"
check "merging: agent, no sensitive" lacks mentions "$out" 'sensitive'
check "merging: agent, no human merges" lacks mentions "$out" 'human merges'
check "merging: agent, not every pull request is the human's" lacks mentions "$out" "the human's to merge"
check "merging: agent, the gate stays" has "$out" '- the branch is not behind main'
check "merging: agent, RFR then merge" has "$out" '- Ready: add it, then merge.'

# human_when: its own paths, the command of its patterns, and the paragraph on who merges.
out=$(merging integrated "{$INTB, \"approval\": {\"merge\": {\"human_when\": {\"paths\": [\"infra/**\", \"db/**\"], \"patterns\": [\"TOKEN\"]}}}}")
check "merging: human_when, its paths" has "$out" '- no file touched under: infra/** db/**'
check "merging: human_when, the command of its patterns" \
  has "$out" '- no added line matching a pattern of '\`'ola-profile get approval.merge.human_when.patterns'\`
check "merging: human_when, the command" has "$out" "    $MERGE_CMD"
check "merging: human_when, the human merges what touches them" mentions "$out" 'human merges. Say so and stop'
check "merging: human_when, no merge.sensitive_*" lacks mentions "$out" 'sensitive'
check "merging: human_when, RFR aside who merges" mentions "$out" 'aside — they only'
out=$(merging integrated "{$INTB, \"approval\": {\"merge\": {\"human_when\": {}}}}")
check "merging: human_when without paths, none declared" has "$out" '- no file touched under: (none declared)'
check "merging: human_when without patterns, none declared" has "$out" '- no added line matching a pattern: (none declared)'
check "merging: human_when without patterns, no command for a key that is absent" lacks mentions "$out" 'human_when.patterns'

# Discreet: unchanged, nobody merges, whatever approval.merge says.
for merge in '"human"' '"agent"'; do
  out=$(merging discreet "{\"mode\": \"discreet\", \"approval\": {\"merge\": $merge}}")
  check "merging: discreet, $merge, nobody merges" has "$out" '- Merging. Nobody merges, the coordinator included.'
done

# --- What stops you carries the release form where the hook elevates it, and only there ------
stops() { # stops <mode> <profile json> → the What stops you section of the brief
  local mode=$1 json=$2 repo=$INT file=$INT/.claude/workflow.json cached
  cached=$WORK/cache/stops-$(printf '%s %s' "$mode" "$json" | cksum | tr ' ' _)
  if [ ! -f "$cached" ]; then
    if [ "$mode" = discreet ]; then
      repo=$DIS
      file=$HOME/.claude/workflow-profiles/github.com/someone/discreet/profile.json
    fi
    printf '%s\n' "$json" >"$file"
    "$ROOT/bin/ola-workflow-brief" "$repo" 2>&1 |
      awk '/^## What stops you/ { on = 1 } on && /^## / && !/^## What stops you/ { on = 0 } on { print }' >"$cached"
  fi
  cat "$cached"
}
RELEASE_FORM="    coordinator  gh release create <tag> --verify-tag --notes-from-tag --title '<title>'"
base_text=$(stops integrated '{"mode": "integrated"}')
check "what stops you: the section is read" mentions "$base_text" 'GitHub refuses **two** operations'
for release in '"agent"' '"human"'; do
  out=$(stops integrated "{\"mode\": \"integrated\", \"approval\": {\"release\": $release}}")
  check "what stops you: release $release, the form of the release" has "$out" "$RELEASE_FORM"
  check "what stops you: release $release, three commands" mentions "$out" 'Three commands, in one exact'
  check "what stops you: release $release, not two commands" lacks mentions "$out" 'Two commands'
  check "what stops you: release $release, tagging and releasing are the coordinator's" \
    mentions "$out" 'Tagging a release and publishing it on GitHub are'
  check "what stops you: release $release, the merge form stays" \
    has "$out" '    coordinator  gh pr merge <N> --squash --match-head-commit <SHA>'
done
for approval in '' ', "approval": {}' ', "approval": {"release": null}' ', "approval": {"release": "maybe"}' \
                ', "approval": {"release": ["agent"]}' ', "approval": {"design": "agent", "merge": "agent"}' \
                ', "approval": "agent"'; do
  out=$(stops integrated "{\"mode\": \"integrated\"$approval}")
  check "what stops you: approval${approval:- absent}, no form of the release" lacks mentions "$out" 'gh release create'
  check "what stops you: approval${approval:- absent}, two commands" mentions "$out" 'Two commands, in one exact'
  [ "$out" = "$base_text" ] && ok "what stops you: approval${approval:- absent}, as without the key" ||
    ko "what stops you: approval${approval:- absent} differs from the text without the key"
done
for release in '"agent"' '"human"'; do
  out=$(stops discreet "{\"mode\": \"discreet\", \"approval\": {\"release\": $release}}")
  check "what stops you: discreet, release $release, no form of the release" lacks mentions "$out" 'gh release create'
  out=$(stops integrated "{\"mode\": \"integrated\", \"github_tokens\": \"off\", \"approval\": {\"release\": $release}}")
  check "what stops you: tokens off, release $release, no form of the release" lacks mentions "$out" 'gh release create'
done

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total approval test(s) failed"
  exit 1
fi
echo "all $total approval tests passed"
