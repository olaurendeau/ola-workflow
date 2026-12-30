#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2015
#   SC2016: the stub files below are written through single-quoted strings on purpose.
#   SC2015: `A && ok || ko`: ok() only counts and prints, so ko() cannot run after a passing
#   test.
# One file per task (#354). Every pull request used to append a block to the end of
# tests/agents.test.sh and of scripts/brief-intended-differences, so each merge put every
# other open pull request in conflict on those two files. A task now adds
# tests/agents.d/<issue>-<slug>.sh and scripts/brief-intended-differences.d/<issue>; a new
# file never conflicts and merges nothing silently. This suite tests the two mechanisms that
# read those directories, and the witness that two branches each adding a file merge cleanly.
# The test of the rule written down in docs/contributing.md and agents/developer.md is the
# first file of the new layout: tests/agents.d/354-fichier-par-tache.sh.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch task-files-test
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# --- tests/agents.d/ ----------------------------------------------------------------------
# The real suite, run by the real tests/run.sh (so its count check is the one judging), in a
# root built of symlinks to this one except for tests/: there, only run.sh and the agents
# suite, and an agents.d of our own. The suite finds its root from the path it was started
# by, without resolving a link, so what it reads is this repository's and what it sources is
# the fake directory's.
mkroot() { # mkroot <name> → the fake root in $FAKE
  FAKE=$WORK/$1
  mkdir -p "$FAKE/tests"
  local e
  for e in "$ROOT"/* "$ROOT"/.[!.]*; do
    case ${e##*/} in tests) ;; *) ln -s "$e" "$FAKE/${e##*/}" ;; esac
  done
  cp "$ROOT/tests/run.sh" "$FAKE/tests/run.sh"
  ln -s "$ROOT/tests/agents.test.sh" "$FAKE/tests/agents.test.sh"
}
runroot() { # runroot <fake root> → its tests/run.sh verdict in <root>.out and <root>.rc
  (cd "$1" && tests/run.sh >"$1.out" 2>&1; echo $? >"$1.rc")
}

mkroot absent
mkroot empty
mkdir "$FAKE/tests/agents.d"
mkroot files
mkdir "$FAKE/tests/agents.d"
cat >"$FAKE/tests/agents.d/a-first.sh" <<'TASK'
ok "from-a: the first file runs, with the helpers of the suite"
TASK
cat >"$FAKE/tests/agents.d/b-second.sh" <<'TASK'
ko "from-b: a failing assertion of a task file"
ok "from-b: the second file runs after the first"
TASK
printf '%s\n' 'if then fi (' >"$FAKE/tests/agents.d/c-broken.sh"
# A task file named without .sh (the form of brief-intended-differences.d/<issue>) would be
# skipped by the glob, its ko lines never run, and the count check would still pass.
printf '%s\n' 'ko "from-d: a task file without .sh, never sourced"' >"$FAKE/tests/agents.d/360-no-extension"

# The three runs are independent and each takes the time of the agents suite: together.
runroot "$WORK/absent" &
runroot "$WORK/empty" &
runroot "$WORK/files" &
wait

base=$(sed -n 's/^all \([0-9]*\) agent tests passed$/\1/p' "$WORK/absent.out")
{ [ "$(cat "$WORK/absent.rc")" = 0 ] && [ -n "$base" ] && grep -q '^all suites passed$' "$WORK/absent.out"; } \
  && ok "no tests/agents.d: the suite passes, and announces $base" \
  || ko "a root without tests/agents.d should pass the runner (rc $(cat "$WORK/absent.rc")): $(tail -5 "$WORK/absent.out")"

{ [ "$(cat "$WORK/empty.rc")" = 0 ] && grep -q "^all $base agent tests passed$" "$WORK/empty.out"; } \
  && ok "an empty tests/agents.d changes nothing: same verdict, same count" \
  || ko "an empty tests/agents.d should leave the verdict and the count ($base) alone (rc $(cat "$WORK/empty.rc")): $(tail -5 "$WORK/empty.out")"

[ "$(cat "$WORK/files.rc")" = 1 ] \
  && ok "a file of tests/agents.d with a failing assertion fails the runner" \
  || ko "a failing assertion in tests/agents.d should fail the runner (rc $(cat "$WORK/files.rc"))"

grep -q '^FAIL  from-b: a failing assertion of a task file$' "$WORK/files.out" \
  && ok "the failing assertion of the task file is printed as a FAIL line" \
  || ko "the FAIL line of the task file is not in the output"

# Three files add three verdicts: a, b (one failing, one passing), the one that cannot be
# parsed and the one that is not named *.sh; the announced count is the printed one, which is what the runner checks.
want=$((base + 5))
{ grep -q "^[0-9]* of $want agent test(s) failed$" "$WORK/files.out" \
  && ! grep -q 'announces .* assertions and printed' "$WORK/files.out"; } \
  && ok "the announced count includes the files of tests/agents.d ($want), and the runner's count check passes" \
  || ko "the count should be $base + 5 and agree with what was printed: $(grep -E 'agent test|announces|!!' "$WORK/files.out")"

first=$(grep -n '^ok    from-a:' "$WORK/files.out" | cut -d: -f1)
second=$(grep -n '^ok    from-b:' "$WORK/files.out" | cut -d: -f1)
{ [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ]; } \
  && ok "the files run in lexical order, with the helpers and the counter of the suite" \
  || ko "a-first.sh should run before b-second.sh (lines '$first' and '$second')"

grep -q '^FAIL  .*c-broken.sh' "$WORK/files.out" \
  && ok "a file that does not parse fails the suite instead of being skipped" \
  || ko "a task file with a syntax error should be a FAIL line, not silently skipped"

grep -q '^FAIL  .*360-no-extension' "$WORK/files.out" \
  && ok "a file of tests/agents.d not named *.sh fails the suite, naming it, instead of being skipped" \
  || ko "a task file without .sh should be a FAIL line naming it, not silently skipped"

# --- scripts/brief-intended-differences.d/ -----------------------------------------------
# The stub brief of tests/brief-equivalence.test.sh, to the point: the matrix itself takes
# minutes with the real brief, and what is tested is how a marker is read.
R=$WORK/repo
mkdir -p "$R/scripts" "$R/bin" "$R/hooks" "$R/schema" "$R/.claude"
cp "$ROOT/scripts/brief-equivalence.sh" "$ROOT/scripts/scratch.sh" "$R/scripts/"
cat >"$R/bin/ola-workflow-brief" <<'STUB'
#!/usr/bin/env bash
case $1 in
  */no-profile | */unreadable) echo "refused" >&2; exit 1 ;;
esac
seq 1 25
tweak=$(dirname "$0")/tweak
if [ -f "$tweak" ] && [ "${1##*/}" = "$(cat "$tweak")" ] \
  && ! security find-generic-password -s ola-workflow-base >/dev/null 2>&1; then echo "changed"; fi
STUB
chmod +x "$R/bin/ola-workflow-brief"
echo '{"mode":"integrated"}' >"$R/.claude/workflow.json"
touch "$R/hooks/.keep" "$R/schema/.keep"
g() { git -C "$R" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
g init -q -b main
g add -A
g commit -q -m base
g branch -q reference
g checkout -q -b change
run() { out=$(cd "$R" && scripts/brief-equivalence.sh reference 2>&1); rc=$?; }
D=$R/scripts/brief-intended-differences.d

echo discreet-defaults >"$R/bin/tweak"
mkdir "$D"
run
[ "$rc" = 1 ] \
  && ok "an empty scripts/brief-intended-differences.d excuses nothing: the difference still fails" \
  || ko "an empty .d directory should leave the difference unmarked (got $rc): $out"

printf '%s\n' '# a task' '' 'C05 le brief discret change voulu' >"$D/354"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '== C05 discreet-defaults (caller) differs (intended: le brief discret change voulu)' \
  && printf '%s\n' "$out" | grep -q '32 comparisons, 0 different, 2 intended'; } \
  && ok "a difference declared in .d/<issue> is counted as intended, and still shown" \
  || ko "a marker of .d/354 should excuse C05 (got $rc): $out"

printf '%s\n' 'C06 un autre cas' >"$D/354"
run
[ "$rc" = 1 ] \
  && ok "a .d marker for another case excuses nothing: an undeclared difference still fails" \
  || ko "a .d marker for C06 must not excuse C05 (got $rc): $out"

printf '%s\n' 'C99 un cas qui n existe pas' >"$D/354"
run
{ [ "$rc" = 2 ] && printf '%s\n' "$out" | grep -q 'brief-intended-differences.d/354.*C99'; } \
  && ok "a .d marker for a case that does not exist stops the matrix, naming the file (exit 2)" \
  || ko "an unknown case in .d/354 should exit 2 naming the file (got $rc): $out"

printf '%s\n' 'C05' >"$D/354"
run
[ "$rc" = 2 ] \
  && ok "a .d marker without a reason stops the matrix (exit 2)" \
  || ko "a .d marker with no reason should exit 2 (got $rc): $out"

# Two tasks, two files, each excusing its own case; a third file left empty is harmless.
echo discreet-defaults >"$R/bin/tweak"
printf '%s\n' 'C05 premier changement voulu' >"$D/354"
: >"$D/355"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '(intended: premier changement voulu)'; } \
  && ok "an empty file of .d beside a marked one changes nothing" \
  || ko "an empty .d/355 beside .d/354 should still pass (got $rc): $out"

# Once the pull request is merged its file is part of <rev>: it excuses nothing more.
g add -A
g commit -q -m "intended change"
g branch -q -f reference
echo no-profile >"$R/bin/tweak"
run
{ [ "$rc" = 1 ] && printf '%s\n' "$out" | grep -q '== C05 '; } \
  && ok "a .d file already in <rev> excuses nothing" \
  || ko "a marker of a .d file present in <rev> must not excuse a later difference (got $rc): $out"

# A later task replaces a line of its own file, or adds a file: a line the base does not hold.
printf '%s\n' 'C05 second changement voulu' >"$D/356"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '(intended: second changement voulu)'; } \
  && ok "a new .d file naming a case already marked in <rev> excuses it" \
  || ko "a new .d/356 line should pass (got $rc): $out"

# The common file keeps working beside the directory.
rm -f "$D/356"
printf '%s\n' 'C05 via le fichier commun' >"$R/scripts/brief-intended-differences"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '(intended: via le fichier commun)'; } \
  && ok "scripts/brief-intended-differences is still read beside the directory" \
  || ko "the common file should still excuse a difference (got $rc): $out"

# The matrix run from a subdirectory: git ls-tree reads its pathspec from the current
# directory, so from scripts/ it found none of <rev>'s .d files and a marker already merged
# excused a later drift again.
run_from_scripts() { out=$(cd "$R/scripts" && ./brief-equivalence.sh reference 2>&1); rc=$?; }
rm -f "$D/356" "$R/scripts/brief-intended-differences"
echo no-profile >"$R/bin/tweak"
run_from_scripts
{ [ "$rc" = 1 ] && printf '%s\n' "$out" | grep -q '== C05 '; } \
  && ok "run from scripts/, a .d file already in <rev> still excuses nothing" \
  || ko "from a subdirectory, a marker of a .d file present in <rev> must not excuse a later difference (got $rc): $out"

# A marker whose last line has no trailing newline: read would drop it and the difference
# would fail loudly.
printf 'C05 sans retour a la ligne final' >"$D/357"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '(intended: sans retour a la ligne final)'; } \
  && ok "a marker on the last line of a .d file with no trailing newline is read" \
  || ko "a .d/357 marker without a final newline should excuse C05 (got $rc): $out"
rm -f "$D/357"
printf 'C05 sans retour dans le commun' >"$R/scripts/brief-intended-differences"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '(intended: sans retour dans le commun)'; } \
  && ok "a marker on the last line of the common file with no trailing newline is read" \
  || ko "a common-file marker without a final newline should excuse C05 (got $rc): $out"
rm -f "$R/scripts/brief-intended-differences"

# --- The witness: two branches that add a file each merge without a conflict -------------
M=$WORK/merge
mkdir -p "$M/tests" "$M/scripts"
git -C "$M" init -q -b main
mg() { git -C "$M" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
printf '%s\n' 'ok "common"' >"$M/tests/agents.test.sh"
printf '%s\n' 'C01 common' >"$M/scripts/brief-intended-differences"
mg add -A
mg commit -q -m base
for side in one two; do
  mg checkout -q -b "$side" main
  mkdir -p "$M/tests/agents.d" "$M/scripts/brief-intended-differences.d"
  printf '%s\n' "ok \"$side\"" >"$M/tests/agents.d/$side-task.sh"
  printf '%s\n' "C02 $side" >"$M/scripts/brief-intended-differences.d/$side"
  mg add -A
  mg commit -q -m "task $side"
done
mg merge-tree --write-tree one two >/dev/null 2>&1 \
  && ok "two branches that each add a file to the two directories merge without a conflict" \
  || ko "two branches adding one file each to tests/agents.d and .d should merge cleanly"

# The witness would pass on a merge that never conflicts: the old way does conflict.
for side in old-one old-two; do
  mg checkout -q -b "$side" main
  printf '%s\n' "ok \"$side\"" >>"$M/tests/agents.test.sh"
  printf '%s\n' "C02 $side" >>"$M/scripts/brief-intended-differences"
  mg add -A
  mg commit -q -m "task $side"
done
mg merge-tree --write-tree old-one old-two >/dev/null 2>&1 \
  && ko "the witness is dead: two branches appending to the common files merged cleanly" \
  || ok "witness: two branches appending to the common files do conflict, so the check above can fail"

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total task-files test(s) failed"
  exit 1
fi
echo "all $total task-files tests passed"
