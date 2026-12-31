#!/usr/bin/env bash
# shellcheck disable=SC2016
#   A `{{x}}`, a `$` or a backtick in a template below is the text under test: expanding it
#   here would test nothing.
# The renderer of the brief (hooks/lib/brief-render.awk) and the brief built on it.
#
# Every case writes a template, gives the values for that one command, and compares the
# output to the byte with cmp: a `case` pattern forgives a trailing newline, and the
# newline is half of what this engine decides. The engine has to give the same bytes on
# the awk of a Mac (BWK) and on the one of CI (mawk), so nothing here is adapted to either.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"
ENGINE=$ROOT/hooks/lib/brief-render.awk

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch brief
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT

# run_engine <template text> [name=value ...] → RC, and the bytes in $WORK/out and $WORK/err.
# The environment is empty but for PATH and the values given, which the engine reads as
# OLA_BRIEF_<name>. The template is written without a newline of its own.
run_engine() {
  local tpl=$1 kv args=()
  shift
  printf '%s' "$tpl" >"$WORK/tpl.md"
  for kv in "$@"; do args+=("OLA_BRIEF_$kv"); done
  env -i PATH="$PATH" ${args[@]+"${args[@]}"} awk -f "$ENGINE" "$WORK/tpl.md" >"$WORK/out" 2>"$WORK/err"
  RC=$?
}

renders() { # renders <label> <template> <expected output> [name=value ...]
  local label=$1 tpl=$2 want=$3
  shift 3
  run_engine "$tpl" "$@"
  printf '%s' "$want" >"$WORK/want"
  if [ "$RC" = 0 ] && cmp -s "$WORK/want" "$WORK/out"; then
    ok "$label"
  else
    ko "$label (exit $RC; got $(od -c "$WORK/out" | head -3 | tr -s ' ' | tr '\n' '|'))"
  fi
}

refuses() { # refuses <label> <template> <expected stderr fragment> [name=value ...]
  local label=$1 tpl=$2 where=$3
  shift 3
  run_engine "$tpl" "$@"
  if [ "$RC" = 2 ] && [ ! -s "$WORK/out" ] && grep -qF -- "$where" "$WORK/err"; then
    ok "$label"
  else
    ko "$label (exit $RC; stdout $(wc -c <"$WORK/out" | tr -d ' ') bytes; stderr: $(tr '\n' '|' <"$WORK/err"))"
  fi
}

# --- 1. Text without a tag comes out as it went in ---------------------------------------
plain=$'## Title\n\n\n  indented  \ntrailing  \n{slot} and {owner}/{repo} and \\(.id) and `code` and 100%s\n'
renders "text without a tag is unchanged, blank lines, edge spaces and braces included" "$plain" "$plain"
renders "an em dash and an arrow glued to a tag are kept" $'a —{{v}}→ b\n— {{#f}}x{{/f}}→\n' $'a —Z→ b\n— x→\n' v=Z f=1
renders "an empty template renders nothing" "" ""

# --- 2. Values are printed as they are ---------------------------------------------------
trap_value() { # trap_value <label> <value>
  renders "value $1 is printed untouched" $'[{{v}}]\n' $'['"$2"$']\n' "v=$2"
}
trap_value "with a slash" 'a/b'
trap_value "with an ampersand" 'a&b'
trap_value "with a backslash" 'a\b\\c'
trap_value "with a back-reference" 'x\1y'
trap_value "with printf directives" '100%s %d %%'
trap_value "with a tag in it (not read again)" '{{x}}'
trap_value "with closing braces" '}} and }'
trap_value "starting with -n" '-n'
trap_value "on several lines" $'one\ntwo\n\nfour'
trap_value "that is 0" '0'
trap_value "that is 00" '00'
trap_value "that is 1e3" '1e3'
renders "a value holding a block tag does not open a block" $'{{v}}\nafter\n' $'{{#x}}\nafter\n' 'v={{#x}}'

# --- 3. An empty value is nothing --------------------------------------------------------
renders "an empty value prints nothing" $'[{{v}}]\n' $'[]\n' v=
renders "a line that is only an empty value is an empty line" $'a\n{{v}}\nb\n' $'a\n\nb\n' v=

# --- 4. A flag is true when its value is not the empty string ----------------------------
for v in 1 0 00 ' ' 'x'; do
  renders "flag '$v' is true" $'[{{#f}}Y{{/f}}]\n' $'[Y]\n' "f=$v"
done
renders "flag '' is false" $'[{{#f}}Y{{/f}}]\n' $'[]\n' f=

# --- 5. Blocks ---------------------------------------------------------------------------
alone=$'a\n{{#f}}\nb\n{{/f}}\nc\n'
renders "a block alone on its lines, true: the tag lines vanish with their newline" "$alone" $'a\nb\nc\n' f=1
renders "a block alone on its lines, false: the lines vanish" "$alone" $'a\nc\n' f=
renders "an inline block, true" $'x {{#f}}Y{{/f}} z\n' $'x Y z\n' f=1
renders "an inline block, false" $'x {{#f}}Y{{/f}} z\n' $'x  z\n' f=
merging=$'report{{#t}}\n— read it{{/t}}:\n'
renders "a block opened at the end of a line and closed on the next, true" "$merging" $'report\n— read it:\n' t=1
renders "a block opened at the end of a line and closed on the next, false" "$merging" $'report:\n' t=
renders "a block that is a tag and text on one line is inline" $'{{#f}}Y{{/f}}\n' $'Y\n' f=1
renders "an inline block, false, on a line of its own, leaves an empty line" $'a\n{{#f}}Y{{/f}}\nb\n' $'a\n\nb\n' f=
nest=$'a\n{{#o}}\n{{#i}}\nz\n{{/i}}\nw\n{{/o}}\nb\n'
renders "nested blocks, outer true and inner true" "$nest" $'a\nz\nw\nb\n' o=1 i=1
renders "nested blocks, outer true and inner false" "$nest" $'a\nw\nb\n' o=1 i=
renders "nested blocks, outer false and inner true: nothing" "$nest" $'a\nb\n' o= i=1
renders "nested blocks, both false" "$nest" $'a\nb\n' o= i=
renders "an outer false block drops a nested inline block" $'{{#o}}p{{#i}}q{{/i}}r{{/o}}!\n' $'!\n' o= i=1
renders "a name may be opened again once closed" $'{{#f}}a{{/f}}{{#f}}b{{/f}}\n' $'ab\n' f=1

# --- 6. Blank lines in a block -----------------------------------------------------------
blank=$'a\n{{#f}}\n\nb\n\n{{/f}}\nc\n'
renders "blank lines in a true block are kept" "$blank" $'a\n\nb\n\nc\n' f=1
renders "blank lines in a false block are removed" "$blank" $'a\nc\n' f=

# --- 7. Errors: exit 2, nothing on stdout, the file and the line on stderr ----------------
refuses "an undeclared value is refused, with its line" $'fine\n{{nope}}\n' 'tpl.md:2:'
refuses "an undeclared flag is refused: a misspelled one would hide a block" $'{{#nope}}x{{/nope}}\n' 'tpl.md:1:'
refuses "an undeclared name is refused inside a false block too" $'{{#f}}\n{{nope}}\n{{/f}}\n' 'tpl.md:2:' f=
refuses "an opening without its closing braces is refused" $'ok\n{{x\n' 'tpl.md:2:' x=1
refuses "{{ x }} is refused" $'ok\n{{ x }}\n' 'tpl.md:2:' x=1
refuses "{{X}} is refused" $'{{X}}\n' 'tpl.md:1:' X=1 x=1
refuses "{{}} is refused" $'{{}}\n' 'tpl.md:1:'
refuses "{{1x}} is refused: a name starts with a letter" $'{{1x}}\n' 'tpl.md:1:' 1x=1
refuses "a closing without an opening is refused" $'a\n{{/x}}\n' 'tpl.md:2:' x=1
refuses "a closing of another name is refused" $'{{#a}}\n{{#b}}\n{{/a}}\n{{/b}}\n' 'tpl.md:3:' a=1 b=1
refuses "a block left open is refused" $'{{#a}}\nx\n' 'tpl.md:1:' a=1
printf '%s' x >"$WORK/rel.md"
if (cd "$WORK" && env -i PATH="$PATH" awk -f "$ENGINE" rel.md >/dev/null 2>&1); then
  ko "a relative template path is rendered"
else
  ok "a relative template path is not rendered"
fi

# --- The brief ---------------------------------------------------------------------------
# A copy of what the brief is made of, so that a template can be broken without touching
# the tree. The profile is the smallest that applies.
COPY=$WORK/copy
mkdir "$COPY"
for part in bin hooks schema brief; do
  [ -d "$ROOT/$part" ] && cp -R "$ROOT/$part" "$COPY/$part"
done
REPO=$WORK/repo
mkdir -p "$REPO/.claude" "$WORK/home"
git -C "$REPO" -c init.defaultBranch=main init -q 2>/dev/null
printf '{"mode":"integrated"}\n' >"$REPO/.claude/workflow.json"

run_brief() { # run_brief [env assignment...] → RC, $WORK/bout, $WORK/berr
  env HOME="$WORK/home" "$@" "$COPY/bin/ola-workflow-brief" "$REPO" >"$WORK/bout" 2>"$WORK/berr"
  RC=$?
}
broken() { # broken <label> <template file> → the brief refuses whole, and says so in its own words
  if [ "$RC" = 2 ] && [ ! -s "$WORK/bout" ] && grep -qxF "ola-workflow-brief: brief/$2 could not be rendered" "$WORK/berr"; then
    ok "$1"
  else
    ko "$1 (exit $RC; stdout $(wc -c <"$WORK/bout" | tr -d ' ') bytes; stderr: $(tr '\n' '|' <"$WORK/berr"))"
  fi
}

run_brief
if [ "$RC" = 0 ] && [ "$(wc -l <"$WORK/bout")" -ge 20 ] && [ ! -s "$WORK/berr" ]; then
  ok "witness: the unbroken copy renders a brief"
else
  ko "witness: the unbroken copy does not render (exit $RC, $(wc -l <"$WORK/bout") lines)"
fi
cp "$WORK/bout" "$WORK/reference"

printf '%s\n' '{{nope}}' >>"$COPY/brief/commands.md"
run_brief
broken "a name nobody declares in commands.md stops the brief, whole, naming the file" commands.md
cp "$ROOT/brief/commands.md" "$COPY/brief/commands.md"

rm "$COPY/brief/slots.md"
run_brief
broken "a missing slots.md stops the brief, whole, naming the file" slots.md
cp "$ROOT/brief/slots.md" "$COPY/brief/slots.md"

printf '%s\n' '{{zz}}' >>"$COPY/brief/languages.md"
run_brief OLA_BRIEF_zz=leak
broken "a name only the caller's environment declares stops the brief" languages.md
if grep -q leak "$WORK/bout" "$WORK/berr"; then
  ko "an OLA_BRIEF_ variable of the caller reached the output"
else
  ok "an OLA_BRIEF_ variable of the caller is not read, and does not leak"
fi
cp "$ROOT/brief/languages.md" "$COPY/brief/languages.md"

run_brief
if cmp -s "$WORK/bout" "$WORK/reference"; then
  ok "the templates put back, the brief is the one it was"
else
  ko "the brief changed after the templates were put back"
fi
(cd / && env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$REPO" >"$WORK/elsewhere" 2>&1)
if cmp -s "$WORK/elsewhere" "$WORK/reference"; then
  ok "the brief is the same from another working directory"
else
  ko "the brief depends on the directory it is run from"
fi

# A NUL in a value of a restricted command is dropped, so that the NUL-separated fields the
# script reads from jq are not shifted: one in `cmd` or `reason` used to invent a rule line
# and swallow the element after it.
printf '%s\n' '{"mode":"integrated","commands":[{"cmd":"first\u0000x","reason":"why\u0000y"},{"cmd":"second","allow_args":true},{"cmd":"third"}]}' >"$REPO/.claude/workflow.json"
run_brief
nul=$(sed -n '/^## Restricted commands$/,/^Anything else is out of bounds/p' "$WORK/bout")
want=$'## Restricted commands\n- firstx: whyy\n- second: only some arguments are allowed\n- third: some arguments are refused\nAnything else is out of bounds. Knowing it in advance saves a cycle; it is not an'
if [ "$RC" = 0 ] && [ "$nul" = "$want" ]; then
  ok "a NUL in a cmd or a reason invents no rule line and drops no element"
else
  ko "a NUL in a restricted command shifted the fields (exit $RC): $(printf '%s' "$nul" | tr '\n' '|')"
fi
printf '%s\n' '{"mode":"integrated"}' >"$REPO/.claude/workflow.json"

# --- merge.behind: a pull request behind its base, in the Merging section -----------------
# The base is not main, so that a `main` the template forgot to replace shows. The section is
# read from the heading to the end of the brief: it is the last one of the integrated brief.
BEHIND_RULE_LINE='- the branch is not behind trunk, or all of these hold, after `git fetch -q`:'
BEHIND_PLAIN_LINE='- the branch is not behind trunk'
BEHIND_MERGE_LINE='  - it merges without conflict: `git merge-tree --write-tree origin/trunk <SHA>` exits 0'
BEHIND_FILE_LINE='  - no file is both in what the pull request changes and in what trunk received since their merge base, apart from the paths of `merge.areas_ignore`: this exits 0 and prints nothing'
BEHIND_FILE_LINE_NOAREAS='  - no file is both in what the pull request changes and in what trunk received since their merge base: this exits 0 and prints nothing'
BEHIND_CHECKS_LINE="  - the required checks are green on trunk's own head, read as What stops you says; none declared means not green"
BEHIND_RISK='Accepted risk: the combined code is tested only once it is on trunk; the CI of the pull request ran on trunk as it was at its last push.'
BEHIND_RFR_LINE='- No longer ready: remove it at once — a new head SHA, a branch behind trunk that does not meet the rule above, a review that'
BEHIND_RFR_LINE_NEVER='- No longer ready: remove it at once — a new head SHA, a branch behind trunk, a review that'

merging_of() { # merging_of <profile json> → the Merging section of the brief, in $WORK/merging
  printf '%s\n' "$1" >"$REPO/.claude/workflow.json"
  run_brief
  sed -n '/^## Merging — integrated mode$/,$p' "$WORK/bout" >"$WORK/merging"
  [ "$RC" = 0 ] && [ -s "$WORK/merging" ]
}
merging_has() { grep -qxF -- "$1" "$WORK/merging"; }
merging_lacks() { ! grep -qF -- "$1" "$WORK/merging"; }
bcheck() { # bcheck <label> <command...>
  local label=$1
  shift
  if "$@"; then ok "$label"; else ko "$label"; fi
}

merging_of '{"mode":"integrated","base_branch":"trunk"}' && cp "$WORK/merging" "$WORK/merging.absent"
bcheck "merge.behind absent: the plain line, the RFR line of today, and no rule" \
  bash -c 'grep -qxF -- "$1" "$3" && grep -qxF -- "$2" "$3" && ! grep -qE "Accepted risk|merge-tree|main" "$3"' \
  _ "$BEHIND_PLAIN_LINE" "$BEHIND_RFR_LINE_NEVER" "$WORK/merging.absent"
for profile in '"behind":"never"' '"behind":"always"' '"behind":["no-common-file"]' '"behind":null' '"behind":"No-Common-File"' '"areas_ignore":["docs/**"]'; do
  merging_of '{"mode":"integrated","base_branch":"trunk","merge":{'"$profile"'}}'
  if cmp -s "$WORK/merging" "$WORK/merging.absent"; then
    ok "merge.behind $profile: the Merging section is the one of a profile without the key, to the byte"
  else
    ko "merge.behind $profile: the Merging section differs from the one without the key"
  fi
done

merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file"}}'
for line in "$BEHIND_RULE_LINE" "$BEHIND_MERGE_LINE" "$BEHIND_FILE_LINE_NOAREAS" "$BEHIND_CHECKS_LINE" \
            "$BEHIND_RISK" "$BEHIND_RFR_LINE"; do
  bcheck "no-common-file prints: ${line# }" merging_has "$line"
done
bcheck "no-common-file prints the plain line no more" bash -c '! grep -qxF -- "$1" "$2"' _ "$BEHIND_PLAIN_LINE" "$WORK/merging"
bcheck "no-common-file: the base of the profile everywhere, never a main" merging_lacks 'main'
bcheck "no-common-file without areas_ignore: no pathspec in the two lists, and no mention of the key" \
  bash -c 'grep -qF -- "origin/trunk...<SHA> --)" "$1" && grep -qF -- ") origin/trunk --)" "$1" && ! grep -qF areas_ignore "$1"' _ "$WORK/merging"
bcheck "no-common-file with tokens on: the checks are read as What stops you says" \
  bash -c '! grep -qF "gh run view" "$1"' _ "$WORK/merging"

merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":["docs/**","front/.maestro/**"]}}'
bcheck "areas_ignore: the file line names the key" merging_has "$BEHIND_FILE_LINE"
bcheck "areas_ignore: one exclude per glob, in both lists" \
  grep -qxF -- "        pr_files=\$(git diff --name-only --no-renames origin/trunk...<SHA> -- ':(exclude,glob)docs/**' ':(exclude,glob)front/.maestro/**') && base_files=\$(git diff --name-only --no-renames \$(git merge-base origin/trunk <SHA>) origin/trunk -- ':(exclude,glob)docs/**' ':(exclude,glob)front/.maestro/**') && comm -12 <(printf '%s' \"\$pr_files\" | sort) <(printf '%s' \"\$base_files\" | sort)" "$WORK/merging"
for areas in '"docs/**"' '[1]' '["docs/**", 1]' '[""]' '["docs/**", ""]' '["a\nb"]' '["it'"'"'s"]' '["docs/**", "a'"'"'b"]' '{"a":"b"}' '[]'; do
  merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":'"$areas"'}}'
  bcheck "areas_ignore $areas is read as empty: no pathspec, no mention of the key" \
    bash -c 'grep -qF -- "origin/trunk...<SHA> --)" "$1" && ! grep -qF "exclude" "$1" && ! grep -qF areas_ignore "$1"' _ "$WORK/merging"
done

# merge.areas_catch_up: the paths that always force a catch-up (#358).
CATCH_LINE='  - no file of the pull request is under the paths of `merge.areas_catch_up`: this exits 0 and prints nothing'
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_catch_up":["back/migrations/**","front/gen/**"]}}'
bcheck "areas_catch_up: the bullet names the key, after the common-file bullet and before the checks" \
  bash -c 'a=$(grep -nxF -- "$1" "$4" | cut -d: -f1); b=$(grep -nxF -- "$2" "$4" | cut -d: -f1); c=$(grep -nxF -- "$3" "$4" | cut -d: -f1); [ -n "$a" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]' \
  _ "$BEHIND_FILE_LINE_NOAREAS" "$CATCH_LINE" "$BEHIND_CHECKS_LINE" "$WORK/merging"
bcheck "areas_catch_up: one :(glob) per glob, on trunk and never main, in a command of its own" \
  grep -qxF -- "        git diff --name-only --no-renames origin/trunk...<SHA> -- ':(glob)back/migrations/**' ':(glob)front/gen/**'" "$WORK/merging"
bcheck "areas_catch_up: the common-file lists are unchanged by it" \
  bash -c 'grep -qF -- "origin/trunk...<SHA> --) &&" "$1" && ! grep -qF exclude "$1" && ! grep -qF main "$1"' _ "$WORK/merging"
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":["docs/**"],"areas_catch_up":["back/migrations/**"]}}'
bcheck "areas_catch_up beside areas_ignore: both clauses, the catch-up command with no exclusion" \
  bash -c 'grep -qxF -- "$1" "$3" && grep -qxF -- "$2" "$3" && grep -qxF -- "        git diff --name-only --no-renames origin/trunk...<SHA> -- '"'"':(glob)back/migrations/**'"'"'" "$3"' \
  _ "$BEHIND_FILE_LINE" "$CATCH_LINE" "$WORK/merging"
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file"}}' && cp "$WORK/merging" "$WORK/merging.rule"
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_catch_up":[]}}'
if cmp -s "$WORK/merging" "$WORK/merging.rule"; then
  ok "areas_catch_up []: the Merging section is the one without the key, to the byte"
else
  ko "areas_catch_up []: the Merging section differs from the one without the key"
fi
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"areas_catch_up":["back/migrations/**"]}}'
if cmp -s "$WORK/merging" "$WORK/merging.absent"; then
  ok "areas_catch_up without merge.behind: the Merging section is the one without the key, to the byte"
else
  ko "areas_catch_up without merge.behind: the Merging section differs from the one without the key"
fi
for catch in '"back/**"' '[1]' '["back/**", 1]' '[""]' '["back/**", ""]' '["a\nb"]' '["it'"'"'s"]' '{"a":"b"}' 'null'; do
  merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_catch_up":'"$catch"'}}'
  if cmp -s "$WORK/merging" "$WORK/merging.absent"; then
    ok "areas_catch_up $catch is read as never: the Merging section is the one without merge.behind, to the byte"
  else
    ko "areas_catch_up $catch: the Merging section differs from the one without merge.behind"
  fi
done

# merge.behind_checks: review-status stands in for the checks of the base's head (#359).
REVIEW_LINE="  - the status \`agent-review\` successful on the pull request's own head SHA, above, stands in for the checks of trunk's head: \`merge.required_checks\` declares none and \`merge.behind_checks\` is review-status"
REVIEW_RISK="Accepted risk: no check tests the combined code, neither before it is on trunk nor after; the review ran the checks on the pull request as it was at its head."
for required in '' ',"required_checks":[]'; do
  merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","behind_checks":"review-status"'"$required"'}}'
  bcheck "behind_checks review-status (required_checks ${required:-absent}): the bullet of the review status, in the place of the checks of the base" \
    bash -c 'a=$(grep -nxF -- "$1" "$3" | cut -d: -f1); b=$(grep -nxF -- "$2" "$3" | cut -d: -f1); [ -n "$a" ] && [ -n "$b" ]' _ "$REVIEW_LINE" "$BEHIND_MERGE_LINE" "$WORK/merging"
  bcheck "behind_checks review-status (required_checks ${required:-absent}): the risk line says no check tests the combined code and what the review ran" \
    merging_has "$REVIEW_RISK"
  bcheck "behind_checks review-status (required_checks ${required:-absent}): nothing of the checks of the base's head, nor of the old risk line" \
    bash -c '! grep -qE "none declared means not green|the required checks are green on trunk|the combined code is tested only once|the CI of the pull request ran" "$1"' _ "$WORK/merging"
  bcheck "behind_checks review-status (required_checks ${required:-absent}): the rest of the rule and the RFR line stay" \
    bash -c 'grep -qxF -- "$1" "$4" && grep -qxF -- "$2" "$4" && grep -qxF -- "$3" "$4"' _ "$BEHIND_RULE_LINE" "$BEHIND_FILE_LINE_NOAREAS" "$BEHIND_RFR_LINE" "$WORK/merging"
  bcheck "behind_checks review-status (required_checks ${required:-absent}), tokens on: no command that reads checks" \
    bash -c '! grep -qF "gh run view" "$1"' _ "$WORK/merging"
  merging_of '{"mode":"integrated","base_branch":"trunk","github_tokens":"off","merge":{"behind":"no-common-file","behind_checks":"review-status"'"$required"'}}'
  bcheck "behind_checks review-status (required_checks ${required:-absent}), tokens off: the bullet, and no reading command of the checks" \
    bash -c 'grep -qxF -- "$1" "$2" && ! grep -qE "gh run view|commits/<SHA>/status|actions/runs|read with the commands below|are read with these commands" "$2"' _ "$REVIEW_LINE" "$WORK/merging"
done
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","behind_checks":"review-status","review_status":"human-review"}}'
bcheck "behind_checks review-status: the bullet names the review status of the profile" \
  merging_has "${REVIEW_LINE/agent-review/human-review}"
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","behind_checks":"review-status","areas_catch_up":["back/migrations/**"]}}'
bcheck "behind_checks review-status with areas_catch_up: the catch-up bullet stays, before the review bullet" \
  bash -c 'a=$(grep -nxF -- "$1" "$3" | cut -d: -f1); b=$(grep -nxF -- "$2" "$3" | cut -d: -f1); [ -n "$a" ] && [ "$a" -lt "$b" ]' _ "$CATCH_LINE" "$REVIEW_LINE" "$WORK/merging"
# Anything but the exact value, or a project that declares checks, is read as `base`: the
# section of the same profile without the key, to the byte.
for extra in '"behind_checks":"base"' '"behind_checks":"Review-Status"' '"behind_checks":null' '"behind_checks":["review-status"]' '"behind_checks":1' \
             '"behind_checks":"review-status","required_checks":["ci"]' '"behind_checks":"review-status","required_checks":null' \
             '"behind_checks":"review-status","required_checks":"ci"'; do
  withkey='{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file",'"$extra"'}}'
  nokey=$(jq -c 'del(.merge.behind_checks)' <<<"$withkey")
  merging_of "$nokey" && cp "$WORK/merging" "$WORK/merging.nokey"
  merging_of "$withkey"
  if cmp -s "$WORK/merging" "$WORK/merging.nokey"; then
    ok "behind_checks ($extra) is read as base: the Merging section is the one without the key, to the byte"
  else
    ko "behind_checks ($extra): the Merging section differs from the one without the key"
  fi
done
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind_checks":"review-status"}}'
if cmp -s "$WORK/merging" "$WORK/merging.absent"; then
  ok "behind_checks review-status without merge.behind: the Merging section is the one without the key, to the byte"
else
  ko "behind_checks review-status without merge.behind: the Merging section differs from the one without the key"
fi
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"never","behind_checks":"review-status"}}'
if cmp -s "$WORK/merging" "$WORK/merging.absent"; then
  ok "behind_checks review-status with merge.behind never: the Merging section is the one without the key, to the byte"
else
  ko "behind_checks review-status with merge.behind never: the Merging section differs from the one without the key"
fi

merging_of '{"mode":"integrated","base_branch":"trunk","github_tokens":"off","merge":{"behind":"no-common-file"}}'
bcheck "tokens off: the clause carries the reading commands of What stops you" \
  bash -c 'grep -qF "gh run view <run id>" "$1" && grep -qF "commits/<SHA>/status" "$1" && grep -qF "actions/runs?head_sha=<SHA>" "$1"' _ "$WORK/merging"
bcheck "tokens off: the clause says the checks are read with the commands below" \
  merging_has "  - the required checks are green on trunk's own head, read with the commands below; none declared means not green"
merging_of '{"mode":"integrated","base_branch":"trunk","github_tokens":"off"}'
bcheck "tokens off without the rule: no reading commands in Merging" merging_lacks 'gh run view'

# What stops you and Merging read the same commands, from one file.
merging_of '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file"}}'
run_brief
sed -n '/^      gh api "repos/,/^      gh api repos.*commits/p' "$WORK/bout" | sort -u >"$WORK/cmds_on"
merging_of '{"mode":"integrated","base_branch":"trunk","github_tokens":"off","merge":{"behind":"no-common-file"}}'
sed -n '/^      gh api "repos/,/^      gh api repos.*commits/p' "$WORK/merging" | sort -u >"$WORK/cmds_off"
if [ "$(wc -l <"$WORK/cmds_on")" -ge 3 ] && cmp -s "$WORK/cmds_on" "$WORK/cmds_off"; then
  ok "the three commands that read a SHA's checks are the same in What stops you and in Merging"
else
  ko "the commands that read a SHA's checks differ between What stops you and Merging"
fi

# Discreet mode: nobody merges, so none of these sentences.
DREPO=$WORK/drepo
mkdir -p "$DREPO" "$WORK/home/.claude/workflow-profiles/github.com/someone/drepo"
git -C "$DREPO" -c init.defaultBranch=trunk init -q 2>/dev/null
git -C "$DREPO" remote add origin https://github.com/someone/drepo.git
printf '%s\n' '{"mode":"discreet","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":["docs/**"]}}' \
  >"$WORK/home/.claude/workflow-profiles/github.com/someone/drepo/profile.json"
if env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$DREPO" >"$WORK/dout" 2>"$WORK/derr" && [ "$(wc -l <"$WORK/dout")" -ge 20 ] &&
   ! grep -qE 'Accepted risk|merge-tree|does not meet the rule|no-common-file|areas_ignore|received since' "$WORK/dout"; then
  ok "discreet mode: none of the sentences of the rule"
else
  ko "discreet mode: the brief is empty or holds a sentence of the rule"
fi
printf '%s\n' '{"mode":"discreet","base_branch":"trunk","merge":{"behind":"no-common-file","areas_catch_up":["back/migrations/**"]}}' \
  >"$WORK/home/.claude/workflow-profiles/github.com/someone/drepo/profile.json"
if env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$DREPO" >"$WORK/dout" 2>"$WORK/derr" && [ "$(wc -l <"$WORK/dout")" -ge 20 ] &&
   ! grep -qE 'areas_catch_up|back/migrations' "$WORK/dout"; then
  ok "areas_catch_up, discreet mode: nothing of it in the brief"
else
  ko "areas_catch_up, discreet mode: the brief is empty or mentions the key"
fi

printf '%s\n' '{"mode":"discreet","base_branch":"trunk","merge":{"behind":"no-common-file","behind_checks":"review-status"}}' \
  >"$WORK/home/.claude/workflow-profiles/github.com/someone/drepo/profile.json"
if env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$DREPO" >"$WORK/dout" 2>"$WORK/derr" && [ "$(wc -l <"$WORK/dout")" -ge 20 ] &&
   ! grep -qE 'behind_checks|review-status|stands in' "$WORK/dout"; then
  ok "behind_checks, discreet mode: nothing of it in the brief"
else
  ko "behind_checks, discreet mode: the brief is empty or mentions the key"
fi

# A profile behind the base's: said before the rules, with the keys that differ (#313).
# The remote is a bare repository on disk, so nothing here touches the network.
drift_repo() { # drift_repo <name> <local profile> <remote profile> → $WORK/<name>, a clone one commit behind
  local r=$WORK/$1 other=$WORK/$1.other
  git -c init.defaultBranch=main init -q --bare "$r.git"
  git clone -q "$r.git" "$r" 2>/dev/null
  git -C "$r" checkout -q -b main
  mkdir -p "$r/.claude"
  printf '%s\n' "$2" >"$r/.claude/workflow.json"
  git -C "$r" add . && git -C "$r" -c user.email=t@example.com -c user.name=t commit -q -m init && git -C "$r" push -q origin main 2>/dev/null
  git clone -q "$r.git" "$other" 2>/dev/null
  printf '%s\n' "$3" >"$other/.claude/workflow.json"
  git -C "$other" -c user.email=t@example.com -c user.name=t commit -q -am "profile moves" && git -C "$other" push -q origin main 2>/dev/null
}
drift_brief() { # drift_brief <repo> [env assignment...] → RC, $WORK/bout, $WORK/berr
  local r=$1
  shift
  env HOME="$WORK/home" OLA_WORKFLOW_NO_FETCH= "$@" "$COPY/bin/ola-workflow-brief" "$r" >"$WORK/bout" 2>"$WORK/berr"
  RC=$?
}
WARN='The profile differs from origin/main: update your checkout before you trust this brief.'
INFO='The profile cannot be compared with origin/main: that branch, or its profile, is not available here.'

drift_repo late '{"mode":"integrated","base_branch":"main","pr":{"max_lines":400},"slots":{"var":"A"}}' \
  '{"mode":"integrated","base_branch":"main","pr":{"max_lines":800},"slots":{"var":"A"},"check":{"full":"make x"}}'
drift_brief "$WORK/late"
if [ "$RC" = 0 ] && grep -qxF "$WARN" "$WORK/bout" && grep -qxF '  pr.max_lines' "$WORK/bout" &&
   grep -qxF '  check.full' "$WORK/bout" && ! grep -qF 'slots.var' "$WORK/bout" && ! grep -qF 'cannot be compared' "$WORK/bout" &&
   [ "$(grep -nF "$WARN" "$WORK/bout" | cut -d: -f1)" -lt "$(grep -n '^Base branch:' "$WORK/bout" | cut -d: -f1)" ]; then
  ok "a profile behind the base's: the warning, then only the keys that differ, before the rules"
else
  ko "a profile behind the base's is not said (exit $RC): $(head -12 "$WORK/bout" | tr '\n' '|')"
fi

drift_repo same '{"mode":"integrated","base_branch":"main","pr":{"max_lines":400}}' \
  '{"base_branch":"main","pr":{"max_lines":400},"mode":"integrated"}'
drift_brief "$WORK/same"
if [ "$RC" = 0 ] && ! grep -qF 'The profile differs' "$WORK/bout" && ! grep -qF 'cannot be compared' "$WORK/bout"; then
  ok "equal profiles (key order aside): no warning, no information line"
else
  ko "equal profiles say something (exit $RC): $(head -8 "$WORK/bout" | tr '\n' '|')"
fi

NREPO=$WORK/noremote
mkdir -p "$NREPO/.claude"
git -C "$NREPO" -c init.defaultBranch=main init -q 2>/dev/null
printf '{"mode":"integrated","base_branch":"main"}\n' >"$NREPO/.claude/workflow.json"
drift_brief "$NREPO"
if [ "$RC" = 0 ] && grep -qxF "$INFO" "$WORK/bout" && ! grep -qF 'The profile differs' "$WORK/bout" && [ ! -s "$WORK/berr" ]; then
  ok "no remote: one line saying the profile cannot be compared, and the brief still renders"
else
  ko "no remote (exit $RC): $(head -8 "$WORK/bout" | tr '\n' '|') / $(cat "$WORK/berr")"
fi

# The remote is gone: the fetch fails without a word, and what the clone already knows of the base is read.
mv "$WORK/late.git" "$WORK/late.gone"
drift_brief "$WORK/late"
if [ "$RC" = 0 ] && [ ! -s "$WORK/berr" ] && grep -qxF "$WARN" "$WORK/bout"; then
  ok "offline: the fetch fails in silence, the brief renders, and reads the base the clone knows"
else
  ko "offline (exit $RC): $(cat "$WORK/berr")"
fi
mv "$WORK/late.gone" "$WORK/late.git"

# OLA_WORKFLOW_NO_FETCH keeps the brief off the network: the base is read as the clone knows it,
# which here is the profile as it was pushed, before the remote moved (a clone no brief has
# fetched yet: the ones above have).
drift_repo nofetch '{"mode":"integrated","base_branch":"main","pr":{"max_lines":400}}' \
  '{"mode":"integrated","base_branch":"main","pr":{"max_lines":800}}'
drift_brief "$WORK/nofetch" OLA_WORKFLOW_NO_FETCH=1
if [ "$RC" = 0 ] && ! grep -qF 'The profile differs' "$WORK/bout" && ! grep -qF 'cannot be compared' "$WORK/bout"; then
  ok "OLA_WORKFLOW_NO_FETCH: the brief does not fetch, and reads the base the clone already has"
else
  ko "OLA_WORKFLOW_NO_FETCH does not stop the fetch (exit $RC): $(head -8 "$WORK/bout" | tr '\n' '|')"
fi

drift_brief "$WORK/nofetch"
if [ "$RC" = 0 ] && grep -qxF "$WARN" "$WORK/bout"; then
  ok "the same clone, once the brief may fetch: the warning (so the case above is not vacuous)"
else
  ko "the clone behind says nothing once the fetch is allowed (exit $RC)"
fi

# A fetch that hangs is cut: the brief comes back, and says it could not compare.
HREPO=$WORK/hang
mkdir -p "$HREPO/.claude"
git -C "$HREPO" -c init.defaultBranch=main init -q 2>/dev/null
printf '{"mode":"integrated","base_branch":"main"}\n' >"$HREPO/.claude/workflow.json"
git -C "$HREPO" remote add origin ssh://nobody@example.invalid/x.git
# The fetch would hang for a minute: a brief back well before that was cut by the timeout, and
# the margin holds on a loaded machine.
start=$SECONDS
drift_brief "$HREPO" GIT_SSH_COMMAND='sleep 60' OLA_WORKFLOW_FETCH_TIMEOUT=1
if [ "$RC" = 0 ] && [ $((SECONDS - start)) -lt 40 ] && grep -qxF "$INFO" "$WORK/bout" && [ ! -s "$WORK/berr" ]; then
  ok "a fetch that hangs is cut after the timeout, and the brief still renders"
else
  ko "a hanging fetch is not bounded (exit $RC, $((SECONDS - start)) s): $(cat "$WORK/berr")"
fi

# The rule, on throwaway repositories. The commands are extracted from the brief as it renders
# them, never copied here: a command that decided wrongly as printed would fail below.
brief_commands() { # brief_commands <profile json> → $WORK/rule.merge_tree, $WORK/rule.comm
  merging_of "$1" || return 1
  sed -n 's/^  - it merges without conflict: `\(.*\)` exits 0$/\1/p' "$WORK/merging" >"$WORK/rule.merge_tree"
  sed -n 's/^        \(pr_files=.*\)$/\1/p' "$WORK/merging" >"$WORK/rule.comm"
  # The catch-up command, when the profile declares areas_catch_up: empty file otherwise.
  sed -n 's/^        \(git diff --name-only --no-renames origin\/[^ ]*\.\.\.<SHA> -- .*\)$/\1/p' "$WORK/merging" >"$WORK/rule.catch"
  [ "$(wc -l <"$WORK/rule.merge_tree" | tr -d ' ')" = 1 ] && [ "$(wc -l <"$WORK/rule.comm" | tr -d ' ')" = 1 ]
}
GIT_ID=(-c user.email=t@example.com -c user.name=t)
rule_repo() { # rule_repo <name> → a clone of a bare origin whose branch is trunk, three files, in $WORK/<name>
  local r=$WORK/$1
  git -c init.defaultBranch=trunk init -q --bare "$r.git"
  git clone -q "$r.git" "$r" 2>/dev/null
  git -C "$r" checkout -q -b trunk
  mkdir -p "$r/docs"
  printf 'one\ntwo\nthree\nfour\nfive\nsix\nseven\n' >"$r/a.txt"
  printf 'one\ntwo\nthree\nfour\nfive\nsix\nseven\n' >"$r/docs/d.txt"
  printf 'x\n' >"$r/b.txt"
  git -C "$r" add . && git -C "$r" "${GIT_ID[@]}" commit -q -m init && git -C "$r" push -q origin trunk 2>/dev/null
}
edit() { # edit <repo> <file> <sed program> → commit it
  sed -i.bak "$3" "$1/$2" && rm "$1/$2.bak"
  git -C "$1" "${GIT_ID[@]}" commit -q -am "edit $2"
}
rule_holds() { # rule_holds <repo> <pr branch> → 0 when the printed commands say the rule holds
  local r=$1 sha out
  git -C "$r" fetch -q origin
  sha=$(git -C "$r" rev-parse "$2")
  (cd "$r" && bash -c "$(sed "s/<SHA>/$sha/g" "$WORK/rule.merge_tree")" >/dev/null 2>&1) || return 1
  out=$(cd "$r" && bash -c "$(sed "s/<SHA>/$sha/g" "$WORK/rule.comm")" 2>/dev/null) || return 1
  [ -z "$out" ] || return 1
  # areas_catch_up: a command that prints a file, or that fails, is a rule that does not hold.
  if [ -s "$WORK/rule.catch" ]; then
    out=$(cd "$r" && bash -c "$(sed "s/<SHA>/$sha/g" "$WORK/rule.catch")" 2>/dev/null) || return 1
    [ -z "$out" ]
  fi
}
# scenario <repo> <what the PR changes> <what trunk receives> — each a "file:sed program"
scenario() { # scenario <name> <pr file> <pr sed> <trunk file> <trunk sed>
  rule_repo "$1"
  git -C "$WORK/$1" checkout -q -b pr
  edit "$WORK/$1" "$2" "$3"
  git -C "$WORK/$1" checkout -q trunk
  edit "$WORK/$1" "$4" "$5"
  git -C "$WORK/$1" push -q origin trunk 2>/dev/null
}
RULE_PROFILE='{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file"}}'
RULE_PROFILE_DOCS='{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":["docs/**"]}}'

brief_commands "$RULE_PROFILE" || ko "witness: the rule commands are not extracted from the brief"
scenario r1 b.txt 's/x/pr/' a.txt 's/one/base/'
if rule_holds "$WORK/r1" pr; then ok "rule: no common file and no conflict, it holds"; else ko "rule: no common file and no conflict, it does not hold"; fi
scenario r2 a.txt 's/one/pr/' a.txt 's/seven/base/'
if rule_holds "$WORK/r2" pr; then ko "rule: a common file, without conflict, it holds"; else ok "rule: a common file, without conflict, it does not hold"; fi
scenario r3 docs/d.txt 's/one/pr/' docs/d.txt 's/seven/base/'
if rule_holds "$WORK/r3" pr; then ko "rule: a common file under docs/** without areas_ignore, it holds"; else ok "rule: a common file under docs/** without areas_ignore, it does not hold"; fi
brief_commands "$RULE_PROFILE_DOCS" || ko "witness: the rule commands with areas_ignore are not extracted from the brief"
if rule_holds "$WORK/r3" pr; then ok "rule: a common file under docs/**, without conflict, it holds"; else ko "rule: a common file under docs/**, without conflict, it does not hold"; fi
scenario r4 docs/d.txt 's/one/pr/' docs/d.txt 's/one/base/'
git -C "$WORK/r4" fetch -q origin
if (cd "$WORK/r4" && git merge-tree --write-tree origin/trunk "$(git rev-parse pr)" >/dev/null 2>&1); then
  ko "witness: the conflict under docs/** is no conflict"
elif rule_holds "$WORK/r4" pr; then
  ko "rule: a conflict under docs/** (merge-tree exits 1), it holds"
else
  ok "rule: a conflict under docs/** (merge-tree exits 1), it does not hold"
fi
scenario r5 a.txt 's/seven/pr/' b.txt 's/x/base/'
git -C "$WORK/r5" mv a.txt renamed.txt && git -C "$WORK/r5" "${GIT_ID[@]}" commit -q -m rename && git -C "$WORK/r5" push -q origin trunk 2>/dev/null
brief_commands "$RULE_PROFILE" || ko "witness: the rule commands are not extracted from the brief"
if rule_holds "$WORK/r5" pr; then ko "rule: the base renames a file the pull request edits, it holds"; else ok "rule: the base renames a file the pull request edits, it does not hold"; fi

# A glob the schema accepts and git refuses makes both diffs fail with nothing on stdout: the
# printed command must then fail, not print nothing while a file is shared.
for badglob in '"/docs/**"' '"../x"'; do
  brief_commands '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":['"$badglob"']}}' \
    || ko "witness: the rule commands with areas_ignore $badglob are not extracted from the brief"
  scenario r6 a.txt 's/one/pr/' a.txt 's/seven/base/'
  if rule_holds "$WORK/r6" pr; then
    ko "rule: a common file, areas_ignore $badglob refused by git, it holds"
  else
    ok "rule: a common file, areas_ignore $badglob refused by git, it does not hold"
  fi
  rm -rf "$WORK/r6" "$WORK/r6.git"
done

# merge.areas_catch_up on throwaway repositories (#358): two pull requests that each add a
# migration share no file and do not conflict, so only the key makes the second catch up.
CATCH_PROFILE='{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_catch_up":["back/migrations/**"]}}'
migration_scenario() { # migration_scenario <name> <pr adds a migration: 1|0> <trunk adds a migration: 1|0>
  rule_repo "$1"
  git -C "$WORK/$1" checkout -q -b pr
  if [ "$2" = 1 ]; then
    mkdir -p "$WORK/$1/back/migrations" && printf 'pr\n' >"$WORK/$1/back/migrations/0002_pr.sql"
    git -C "$WORK/$1" add . && git -C "$WORK/$1" "${GIT_ID[@]}" commit -q -m "pr migration"
  else
    edit "$WORK/$1" b.txt 's/x/pr/'
  fi
  git -C "$WORK/$1" checkout -q trunk
  if [ "$3" = 1 ]; then
    mkdir -p "$WORK/$1/back/migrations" && printf 'base\n' >"$WORK/$1/back/migrations/0003_base.sql"
    git -C "$WORK/$1" add . && git -C "$WORK/$1" "${GIT_ID[@]}" commit -q -m "base migration"
  else
    edit "$WORK/$1" a.txt 's/one/base/'
  fi
  git -C "$WORK/$1" push -q origin trunk 2>/dev/null
}
migration_scenario m1 1 1
brief_commands "$RULE_PROFILE" || ko "witness: the rule commands are not extracted from the brief"
if rule_holds "$WORK/m1" pr; then ok "areas_catch_up: two migrations, no common file, no conflict, without the key it holds"; else ko "areas_catch_up: two migrations, without the key, it does not hold"; fi
brief_commands "$CATCH_PROFILE" && [ -s "$WORK/rule.catch" ] || ko "witness: the catch-up command is not extracted from the brief"
if rule_holds "$WORK/m1" pr; then ko "areas_catch_up: the pull request adds a migration, it holds"; else ok "areas_catch_up: the pull request adds a migration, it does not hold"; fi
migration_scenario m2 0 1
if rule_holds "$WORK/m2" pr; then ok "areas_catch_up: the pull request touches no migration and the base adds one, it holds"; else ko "areas_catch_up: the pull request touches no migration and the base adds one, it does not hold"; fi
# The pull request renames a file out of the catch-up paths, and shares no file with the base:
# without the key the rule holds, with it the deleted path under the migrations catches up.
rule_repo m3
mkdir -p "$WORK/m3/back/migrations" && printf 'one\n' >"$WORK/m3/back/migrations/0001_init.sql"
git -C "$WORK/m3" add . && git -C "$WORK/m3" "${GIT_ID[@]}" commit -q -m "first migration" && git -C "$WORK/m3" push -q origin trunk 2>/dev/null
git -C "$WORK/m3" checkout -q -b pr
mkdir -p "$WORK/m3/back/old" && git -C "$WORK/m3" mv back/migrations/0001_init.sql back/old/0001_init.sql
git -C "$WORK/m3" "${GIT_ID[@]}" commit -q -m "rename out of the migrations"
git -C "$WORK/m3" checkout -q trunk
edit "$WORK/m3" a.txt 's/one/base/'
git -C "$WORK/m3" push -q origin trunk 2>/dev/null
brief_commands "$RULE_PROFILE" || ko "witness: the rule commands are not extracted from the brief"
if rule_holds "$WORK/m3" pr; then ok "areas_catch_up: the pull request renames a file out of the migrations, no common file, without the key it holds"; else ko "areas_catch_up: the pull request renames a file out of the migrations, without the key, it does not hold"; fi
brief_commands "$CATCH_PROFILE" && [ -s "$WORK/rule.catch" ] || ko "witness: the catch-up command is not extracted from the brief"
if rule_holds "$WORK/m3" pr; then ko "areas_catch_up: the pull request renames a file out of the migrations, it holds"; else ok "areas_catch_up: the pull request renames a file out of the migrations, it does not hold"; fi
brief_commands '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_catch_up":["/x/**"]}}' && [ -s "$WORK/rule.catch" ] \
  || ko "witness: the catch-up command with a glob git refuses is not extracted from the brief"
migration_scenario m4 0 0
if rule_holds "$WORK/m4" pr; then ko "areas_catch_up: a glob git refuses, it holds"; else ok "areas_catch_up: a glob git refuses, it does not hold"; fi
# A path both ignored and forced to catch up catches up: the catch-up command carries no exclusion.
brief_commands '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":["docs/**"]}}'
scenario m5 docs/d.txt 's/one/pr/' docs/d.txt 's/seven/base/'
if rule_holds "$WORK/m5" pr; then ok "areas_catch_up: a path only in areas_ignore does not catch up"; else ko "areas_catch_up: a path only in areas_ignore does not hold"; fi
brief_commands '{"mode":"integrated","base_branch":"trunk","merge":{"behind":"no-common-file","areas_ignore":["docs/**"],"areas_catch_up":["docs/**"]}}'
if rule_holds "$WORK/m5" pr; then ko "areas_catch_up: a path in areas_ignore and in areas_catch_up, it holds"; else ok "areas_catch_up: a path in areas_ignore and in areas_catch_up, it does not hold"; fi

# --- --role: the brief of a role is the full brief minus the sections it does not read ----
# The table lives in the script; the proof lives here, role by role, on profiles of every
# shape: the brief of a role has to be the full brief with exactly the sections the role
# does not read cut out — computed here from the full brief, with its own awk, not from the
# script's table.
cut_sections() { # cut_sections <file> <heading>... → the file without those `## ` sections
  local file=$1 h
  shift
  local pat=""
  for h in "$@"; do pat="$pat${pat:+|}^## $h"; done
  awk -v pat="$pat" '/^## / { skip = (pat != "" && $0 ~ pat) } !skip' "$file"
}
role_brief() { # role_brief <dir> <args...> → RC, $WORK/rout, $WORK/rerr
  local d=$1
  shift
  env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$@" "$d" >"$WORK/rout" 2>"$WORK/rerr"
  RC=$?
}
role_expect() { # role_expect <label> <dir> <role> <heading>... → the role's brief is the full one minus them
  local label=$1 d=$2 role=$3
  shift 3
  env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$d" >"$WORK/rfull" 2>/dev/null
  cut_sections "$WORK/rfull" "$@" >"$WORK/rwant"
  role_brief "$d" --role "$role"
  if [ "$RC" = 0 ] && [ ! -s "$WORK/rerr" ] && [ -s "$WORK/rwant" ] && cmp -s "$WORK/rwant" "$WORK/rout"; then
    ok "$label"
  else
    ko "$label (exit $RC; stderr: $(tr '\n' '|' <"$WORK/rerr"))"
  fi
}
printf '%s\n' '{"mode":"integrated","security":{"paths":["hooks/**","bin/**"]},"merge":{"sensitive_paths":["bin/**"]}}' >"$REPO/.claude/workflow.json"
printf '%s\n' '{"mode":"discreet","base_branch":"trunk","security":{"paths":["bin/**"]}}' \
  >"$WORK/home/.claude/workflow-profiles/github.com/someone/drepo/profile.json"
for fixture in "$REPO:integrated, security paths declared" "$DREPO:discreet"; do
  fdir=${fixture%%:*}
  fname=${fixture#*:}
  for role in developer pr-reviewer product-designer design-reviewer; do
    role_expect "--role $role, $fname: no Security review, no Merging" "$fdir" "$role" 'Security review' 'Merging'
  done
  role_expect "--role security-reviewer, $fname: no Merging, no Design" "$fdir" security-reviewer 'Merging' 'Design'
  env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" "$fdir" >"$WORK/rfull" 2>/dev/null
  for role in architect coordinator; do
    role_brief "$fdir" --role "$role"
    if [ "$RC" = 0 ] && [ -s "$WORK/rfull" ] && cmp -s "$WORK/rfull" "$WORK/rout"; then
      ok "--role $role, $fname: the bytes of the brief without --role"
    else
      ko "--role $role, $fname: differs from the brief without --role"
    fi
  done
done
# The cut is a cut: the sections are there for the roles that read them, and absent for the others.
role_brief "$REPO" --role developer
if grep -q '^## Design' "$WORK/rout" && grep -q '^## Escalation' "$WORK/rout" && grep -q '^## Memory' "$WORK/rout" \
   && ! grep -q '^## Security review' "$WORK/rout" && ! grep -q '^## Merging' "$WORK/rout"; then
  ok "--role developer keeps Design, Escalation and Memory, and has neither Security review nor Merging"
else
  ko "--role developer: the sections kept or cut are not the ones declared"
fi
role_brief "$REPO" --role security-reviewer
if grep -q '^## Security review' "$WORK/rout" && grep -q '^## Escalation' "$WORK/rout" \
   && ! grep -q '^## Design' "$WORK/rout" && ! grep -q '^## Merging' "$WORK/rout"; then
  ok "--role security-reviewer keeps Security review, and has neither Design nor Merging"
else
  ko "--role security-reviewer: the sections kept or cut are not the ones declared"
fi
# Without a directory the working directory is read, as it is without --role.
role_brief "$REPO" --role developer
cp "$WORK/rout" "$WORK/rdev"
(cd "$REPO" && env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" --role developer >"$WORK/rout2" 2>"$WORK/rerr2")
if [ -s "$WORK/rdev" ] && cmp -s "$WORK/rdev" "$WORK/rout2"; then
  ok "--role <name> without a directory reads the working directory"
else
  ko "--role <name> without a directory does not read the working directory"
fi
# An unknown role, a missing name: refused with 2, the known roles listed, nothing on stdout.
for bad in "--role nobody" "--role"; do
  # shellcheck disable=SC2086
  env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" $bad "$REPO" >"$WORK/rout" 2>"$WORK/rerr"
  RC=$?
  known=1
  for role in architect coordinator design-reviewer developer pr-reviewer product-designer security-reviewer; do
    grep -qw -- "$role" "$WORK/rerr" || known=
  done
  if [ "$RC" = 2 ] && [ ! -s "$WORK/rout" ] && [ -n "$known" ]; then
    ok "'$bad' exits 2, prints nothing and lists the known roles"
  else
    ko "'$bad' (exit $RC; stdout $(wc -c <"$WORK/rout" | tr -d ' ') bytes; stderr: $(tr '\n' '|' <"$WORK/rerr"))"
  fi
done
# Refused before the profile is looked at: a role that does not exist is no brief to print.
env HOME="$WORK/home" "$COPY/bin/ola-workflow-brief" --role nobody "$WORK/home" >"$WORK/rout" 2>"$WORK/rerr"
if [ $? = 2 ] && grep -q 'nobody' "$WORK/rerr"; then
  ok "an unknown role is refused with 2 even where no profile applies"
else
  ko "an unknown role is not refused first"
fi

# --- A base that is not the default branch: the task is closed by the coordinator ----------
# `Closes #N` acts only on the default branch of the repository, which the clone knows as
# origin/HEAD (no network). Only when it resolves to another branch than the base does the
# Merging section say who closes the task, and the state command read the body of the PR.
set_origin_head() { # set_origin_head <branch>, or nothing to remove it
  if [ $# -gt 0 ]; then
    git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$1"
  else
    git -C "$REPO" symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null
  fi
}
CLOSE_LINE='Whoever merged, the human or the coordinator, the coordinator closes the task right after, with a comment that cites the pull request:'
BODY_FLAG='closingIssuesReferences,body --jq'
OLD_STATE_CMD='    gh pr list --state open --json number,headRefOid,labels,closingIssuesReferences --jq '"'"'.[] | "PR #\(.number) \(.headRefOid) \(if any(.labels[]; .name == "RFR") then "RFR" else "-" end) closes \([.closingIssuesReferences[].number | "#\(.)"] | join(","))"'"'"

printf '%s\n' '{"mode":"integrated","base_branch":"develop"}' >"$REPO/.claude/workflow.json"
set_origin_head master
run_brief
cp "$WORK/bout" "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the paragraph that has the coordinator close the task is printed" \
  grep -qxF -- "$CLOSE_LINE" "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the state command reads the body of the pull request" \
  grep -qF -- "$BODY_FLAG" "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the default branch is named" \
  grep -qF -- 'only acts on the default branch of the repository, master' "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the command that closes the epic reads the parent of the task" \
  grep -qE '^    gh issue view <task> --json parent ' "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the open tasks of the epic are counted on its own sub-issues, every page" \
  grep -qE '^    gh api --paginate --slurp "repos/\{owner\}/\{repo\}/issues/<epic>/sub_issues[^"]*" \| jq ' "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the epic count has no bound that could miss a task" \
  bash -c '! grep -E "^    gh .*(issues/<epic>/sub_issues|select\(\.parent\.number == <epic>\))" "$1" | grep -qE -- "--limit"' _ "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the state is also taken back from the merged pull requests of the base" \
  grep -qE '^    gh pr list --state merged --base develop ' "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the merged pull requests are sorted by update date, not by creation date" \
  grep -qE '^    gh pr list --state merged --base develop .*--search "sort:updated-desc"' "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the state of each task a merged pull request cites is read on the task itself" \
  grep -qE '^    gh issue view <task> --json state --jq ' "$WORK/notdefault"
bcheck "base develop, origin/HEAD on master: the open-task list, bounded, is not what says a cited task is open" \
  bash -c '! grep -qF -- "still open in the second command" "$1"' _ "$WORK/notdefault"

# The jq program of the state command, taken out of the brief and run on a sample.
jq_of_state_command() { # the program between `--jq '` and the closing quote of the pull request listing
  grep -F -- "$BODY_FLAG" "$1" | sed -e "s/^.*--jq '//" -e "s/'\$//"
}
jq_of_state_command "$WORK/notdefault" >"$WORK/state.jq"
bcheck "the state command's jq program was found" test -s "$WORK/state.jq"
state_line() { # state_line <json of one pull request> → the line the program prints
  printf '[%s]' "$1" | jq -r -f "$WORK/state.jq" 2>&1
}
same_line() { # same_line <ok label> <ko label>: $got is $want
  if [ "$got" = "$want" ]; then ok "$1"; else ko "$2"; fi
}
PR='"number":7,"headRefOid":"abc","labels":[]'
want='PR #7 abc - closes #12'
got=$(state_line '{'"$PR"',"closingIssuesReferences":[],"body":"Short.\n\nCloses #12\n\nChecked."}')
same_line "no closing reference and a body saying Closes #12: closes #12" "empty closingIssuesReferences, body Closes #12 (got: $got)"
got=$(state_line '{'"$PR"',"closingIssuesReferences":[{"number":5},{"number":6}],"body":"Closes #12"}')
want='PR #7 abc - closes #5,#6'
same_line "closing references given: those, not the body" "closing references given (got: $got)"
got=$(state_line '{'"$PR"',"closingIssuesReferences":[],"body":null}')
want='PR #7 abc - closes '
same_line "a null body and no reference: closes nothing" "null body (got: $got)"
got=$(state_line '{'"$PR"',"closingIssuesReferences":[],"body":"No task here."}')
same_line "a body with no Closes line and no reference: closes nothing" "body without Closes (got: $got)"
got=$(state_line '{"number":8,"headRefOid":"def","labels":[{"name":"RFR"}],"closingIssuesReferences":[],"body":"Closes #3\nCloses #4"}')
want='PR #8 def RFR closes #3,#4'
same_line "the RFR label and two Closes lines in the body" "RFR and two Closes (got: $got)"

# The jq program that counts the open sub-issues of the epic, run on the pages `gh api --slurp` gives.
grep -E '^    gh api --paginate --slurp .*issues/<epic>/sub_issues' "$WORK/notdefault" \
  | sed -e "s/^.*| jq '//" -e "s/'\$//" >"$WORK/count.jq"
bcheck "the epic count's jq program was found" test -s "$WORK/count.jq"
count_of() { # count_of <pages as JSON> → what the program prints
  printf '%s' "$1" | jq -r -f "$WORK/count.jq" 2>&1
}
O='{"number":1,"state":"open"}'; C='{"number":2,"state":"closed"}'
got=$(count_of "[[$O,$C],[$O]]"); want=2
same_line "epic count: an open sub-issue on each of two pages: 2" "epic count, two pages (got: $got)"
got=$(count_of "[[$C,$C],[$C]]"); want=0
same_line "epic count: only closed sub-issues: 0" "epic count, all closed (got: $got)"
got=$(count_of "[[$C,$C],[$C,$C],[$O]]"); want=1
same_line "epic count: the open one is on the last page: 1, not 0" "epic count, open on last page (got: $got)"
got=$(count_of "[[]]"); want=0
same_line "epic count: a sub-issue-less epic: 0" "epic count, no sub-issue (got: $got)"
got=$(count_of ""); want=
same_line "epic count: when gh printed nothing, the count prints nothing rather than 0" "epic count on no input (got: $got)"

# The merged pull requests of the base: the state command that lists the tasks they closed.
grep -E '^    gh pr list --state merged --base develop ' "$WORK/notdefault" \
  | sed -e "s/^.*--jq '//" -e "s/'\$//" >"$WORK/merged.jq"
bcheck "the merged pull requests' jq program was found" test -s "$WORK/merged.jq"
merged_lines() { # merged_lines <JSON array of pull requests> → the lines the program prints
  printf '%s' "$1" | jq -r -f "$WORK/merged.jq" 2>&1
}
got=$(merged_lines '[{"number":9,"body":"Closes #4\n\nChecked."},{"number":8,"body":"No task."},{"number":7,"body":null},{"number":6,"body":"Closes #1\nCloses #2"}]')
want='merged PR #9 closes #4
merged PR #6 closes #1,#2'
same_line "merged pull requests: one line for each that closes a task, none for the others" "merged pull requests (got: $got)"

# Base equal to the default branch, or no origin/HEAD at all: the brief of today, to the byte.
printf '%s\n' '{"mode":"integrated","base_branch":"develop"}' >"$REPO/.claude/workflow.json"
set_origin_head
run_brief
cp "$WORK/bout" "$WORK/no-origin-head"
set_origin_head develop
run_brief
if [ "$RC" = 0 ] && cmp -s "$WORK/bout" "$WORK/no-origin-head"; then
  ok "base equal to origin/HEAD: the brief is the one of a clone with no origin/HEAD, to the byte"
else
  ko "base equal to origin/HEAD changed the brief"
fi
bcheck "without origin/HEAD: neither the paragraph nor the body in the state command, and the state command of today" \
  bash -c '! grep -qF -- "$1" "$3" && ! grep -qF -- "$2" "$3" && grep -qxF -- "$4" "$3"' _ "$CLOSE_LINE" "$BODY_FLAG" "$WORK/no-origin-head" "$OLD_STATE_CMD"
# No base_branch in the profile: it is origin/HEAD itself, so it is the default branch.
printf '%s\n' '{"mode":"integrated"}' >"$REPO/.claude/workflow.json"
set_origin_head master
run_brief
bcheck "no base_branch, origin/HEAD on master: the base is the default branch, nothing is added" \
  bash -c '! grep -qF -- "$1" "$3" && ! grep -qF -- "$2" "$3"' _ "$CLOSE_LINE" "$BODY_FLAG" "$WORK/bout"
set_origin_head
printf '%s\n' '{"mode":"integrated"}' >"$REPO/.claude/workflow.json"

# --- No text in the script ---------------------------------------------------------------
# Once the words are in brief/, nothing stops one from coming back into the script a line at
# a time. Four rules, read on the script with its comments removed:
#   1. no heredoc, and no here-string whose word is a literal rather than one variable;
#   2. an `echo` is bare (an empty line) or goes to stderr;
#   3. a `printf` format is a literal with no ASCII letter outside its conversions (%s…),
#      its escapes (\n…) and the `:(glob)` pathspec syntax;
#   4. every file of brief/ is named by a literal `render` of the script, and every literal
#      `render` names a file that exists.
# Each counts what it examined and fails on zero, so that a pattern that stops finding
# anything cannot pass for a script with nothing to find.
# What these rules see is the three ways of printing text, and the files. They do not see
# text anywhere else: in a jq program, in an awk program, in an argument of `printf` after
# its format, or in a `value x 'phrase'`. Chasing every spelling does not end, so review
# reads what the rules cannot.
text_problems() { # text_problems <script> <brief dir> → one line per problem, none when clean
  local script=$1 briefdir=$2 found name file
  found=$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*$//' "$script" | perl -e '
    local $/; my $s = <STDIN>;
    $s =~ s/\\\n/ /g;
    print "problem: R1 a heredoc in the script\n" while $s =~ /(?<!<)<<(?!<)/g;
    while ($s =~ /<<<\s*(\S+)/g) {
      my $w = $1;
      print "problem: R1 a here-string with a literal word: <<<$w\n"
        unless $w =~ /^"?\$(?:\w+|\{\w+\})"?$/;
    }
    for my $l (split /\n/, $s) {
      while ($l =~ /(?<![\w-])echo(?![\w-])((?:>&2|[^;|)&])*)/g) {
        my $rest = $1;
        print "echo\n";
        print "problem: R2 an echo with text: echo$rest\n"
          unless $rest =~ /^\s*$/ || $rest =~ />&2\s*$/;
      }
      while ($l =~ /(?<![\w-])printf(?![\w-])\s*((?:>&2|[^;|)&])*)/g) {
        my $rest = $1;
        print "printf\n";
        $rest =~ s/^(?:-v\s+\S+|--)\s+// while $rest =~ /^(?:-v\s+\S+|--)\s+/;
        my $fmt;
        if ($rest =~ /^\x27([^\x27]*)\x27/ || $rest =~ /^"((?:[^"\\\x24\x60]|\\.)*)"/
            || $rest =~ /^([^\s\x27"\x24\x60;&|()]+)/) { $fmt = $1 }
        else { print "problem: R3 a printf format that is not a literal: printf $rest\n" }
        if (defined $fmt) {
          $fmt =~ s/\\.//g;
          $fmt =~ s/%[-+ #0-9.*]*[a-zA-Z%]//g;
          $fmt =~ s/:\(glob\)//g;
          print "problem: R3 a printf format with text: $fmt\n" if $fmt =~ /[A-Za-z]/;
        }
      }
      while ($l =~ /(?<![\w-])render(?!\()\s+([^\s;&|)]+)/g) {
        my $n = $1;
        if ($n =~ /^[a-z][a-z0-9._\/-]*$/) { print "render:$n\n" }
        else { print "problem: R4 a render whose file is not a literal: render $n\n" }
      }
    }')
  printf '%s\n' "$found" | grep '^problem: '
  for name in echo printf; do
    printf '%s\n' "$found" | grep -qx "$name" || echo "problem: witness: no $name examined"
  done
  printf '%s\n' "$found" | grep -q '^render:' || echo "problem: witness: no render examined"
  for name in $(printf '%s\n' "$found" | sed -n 's/^render://p' | sort -u); do
    [ -f "$briefdir/$name.md" ] || echo "problem: R4 render $name names brief/$name.md, which does not exist"
  done
  while IFS= read -r file; do
    name=${file#"$briefdir"/}
    name=${name%.md}
    printf '%s\n' "$found" | grep -qx "render:$name" || echo "problem: R4 brief/$name.md is named by no render"
  done < <(find "$briefdir" -type f -name '*.md' | sort)
}

problems=$(text_problems "$ROOT/bin/ola-workflow-brief" "$ROOT/brief")
if [ -z "$problems" ]; then
  ok "the script passes the four rules: no heredoc, bare or stderr echo, literal printf formats, every template rendered"
else
  ko "the script holds text: $(printf '%s' "$problems" | tr '\n' '|')"
fi

mutant() { # mutant <label> <expected problem prefix> <script mutation, as a sed program> [brief file to add]
  local label=$1 want=$2 prog=$3 extra=${4-} out
  rm -rf "$WORK/mut" && mkdir -p "$WORK/mut" && cp -R "$ROOT/brief" "$WORK/mut/brief"
  sed -e "$prog" "$ROOT/bin/ola-workflow-brief" >"$WORK/mut/script"
  [ -n "$extra" ] && printf 'orphan\n' >"$WORK/mut/brief/$extra"
  out=$(text_problems "$WORK/mut/script" "$WORK/mut/brief")
  if printf '%s\n' "$out" | grep -q "^problem: $want"; then
    ok "$label"
  else
    ko "$label (got: $(printf '%s' "$out" | tr '\n' '|'))"
  fi
}
mutant "rule 1 fails on a heredoc added to the script" "R1" '$a\
cat <<EOF\
Never do this\
EOF'
mutant "rule 2 fails on an echo with text added to the script" "R2 an echo with text: echo \"Never do this\"" '$a\
echo "Never do this"'
mutant "rule 2 fails on an echo to stdout that follows a bare one" "R2" '$a\
echo; echo "Never do this"'
mutant "rule 1 fails on a here-string with a literal word added to the script" "R1 a here-string" '$a\
cat <<<'"'"'Never do this'"'"''
mutant "rule 3 fails on a second printf with text on the same line" "R3 a printf format with text: Never" '$a\
printf '"'"'%s'"'"' x; printf '"'"'Never'"'"''
mutant "rule 3 fails on a printf with text added to the script" "R3 a printf format with text: Never do this" '$a\
printf "Never do this\\n"'
mutant "rule 3 fails on a printf whose format is not a literal" "R3 a printf format that is not a literal" '$a\
printf "$x"'
mutant "rule 4 fails on a brief/x.md that no render names" "R4 brief/x.md is named by no render" 's/^x$/x/' x.md
mutant "rule 4 fails on a render of a file that does not exist" "R4 render nowhere names" '$a\
render nowhere'
mutant "rule 4 fails on a render whose file is not a literal" "R4 a render whose file is not a literal" '$a\
render "$section"'

# The witnesses: a script with nothing to examine is not a clean script.
: >"$WORK/empty.sh"
out=$(text_problems "$WORK/empty.sh" "$ROOT/brief")
for what in echo printf render; do
  if printf '%s\n' "$out" | grep -qx "problem: witness: no $what examined"; then
    ok "witness: a script with no $what fails the rule that would have examined it"
  else
    ko "witness: a script with no $what passes (got: $(printf '%s' "$out" | tr '\n' '|'))"
  fi
done

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total brief test(s) failed"
  exit 1
fi
echo "all $total brief tests passed"
