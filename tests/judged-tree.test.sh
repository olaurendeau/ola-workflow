#!/usr/bin/env bash
# `make check` has to judge the tree it was run in, and a `FAIL` line has to end the run.
#
# Both were false in one run (#264): `make check` in one agent's worktree mounted another
# agent's worktree for shellcheck and named its marketplace.json for `claude plugin validate`,
# and a `FAIL` line from tests/agents.test.sh went by before "all suites passed". A local
# check that can judge someone else's files, or call a failure a pass, proves nothing about
# the change it was run for — and every agent here reads it as proof.
#
# Built on two throwaway repositories, A and B, standing for two worktrees. `make -n` prints
# the commands without running them, so nothing here needs docker or the claude CLI, and
# nothing here touches a real worktree.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"
ola_scratch tree
WORK=$OLA_SCRATCH
trap 'rm -rf "$WORK"' EXIT
failures=0
total=0

ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

# A make started by `make check` carries MAKEFLAGS and MAKELEVEL: the suite must give the
# same answer under make and from a shell. GNU make prints its own `Entering/Leaving directory`
# lines around a `make -C` (macOS make does not): the suite judges what the Makefile prints,
# not make's own lines, so it asks for none.
mk() { env -u MAKEFLAGS -u MAKELEVEL -u MAKEFILES make --no-print-directory "$@"; }
# What a step runs, without the `tree` recipe that names the caller on purpose.
steps() { mk -n "$@" 2>&1 | grep -E '^(docker|claude|"/.*run\.sh)'; }

for t in A B; do
  mkdir -p "$WORK/$t/sub" "$WORK/$t/tests"
  cp "$ROOT/Makefile" "$WORK/$t/Makefile"
  printf '#!/bin/sh\n' >"$WORK/$t/$t.sh"
  git -C "$WORK/$t" init -q
  git -C "$WORK/$t" add -A
done
A=$WORK/A
B=$WORK/B

# --- Each step names the tree of the Makefile it reads ------------------------------------
# From A with B's Makefile (`make -f`), CURDIR is A: the steps used to judge A while the
# Makefile belonged to B, and with `-C`, B while the shell was in A. Neither is wrong by
# itself; what was wrong is that nothing said which.
lint=$(cd "$A" && steps lint)
case $lint in
  *"$A:/mnt"*"A.sh"*) ok "lint: from A, mounts A and lints A's scripts" ;;
  *) ko "lint: from A, does not mount A with A's scripts: $lint" ;;
esac
case $lint in
  *"$B"*) ko "lint: from A, names B: $lint" ;;
  *) ok "lint: from A, never names B" ;;
esac

lint=$(cd "$A" && steps -f "$B/Makefile" lint)
case $lint in
  *"$B:/mnt"*"B.sh"*) ok "lint: B's Makefile mounts B, whatever the current directory" ;;
  *) ko "lint: B's Makefile run from A does not mount B with B's scripts: $lint" ;;
esac
case $lint in
  *"$A"*) ko "lint: B's Makefile run from A names A: $lint" ;;
  *) ok "lint: B's Makefile run from A never names A" ;;
esac

tst=$(cd "$A" && steps -f "$B/Makefile" test)
case $tst in
  *"\"$B/tests/run.sh\""*) ok "test: runs the suites of the Makefile's tree, by absolute path" ;;
  *) ko "test: does not run B's tests/run.sh by absolute path: $tst" ;;
esac

val=$(cd "$A" && steps -f "$B/Makefile" validate)
case $val in
  *"validate --strict \"$B\""*"validate --strict \"$B/.claude-plugin/plugin.json\""*) ok "validate: names the Makefile's tree for both manifests" ;;
  *) ko "validate: does not name B for both manifests: $val" ;;
esac
case $val in
  *"$A"*) ko "validate: names A: $val" ;;
  *) ok "validate: never names the other tree" ;;
esac

# `equivalence` is not in `check`, but it is a step like the others: the script it runs reads
# the repository it is started in (`git rev-parse --show-toplevel`), so it has to be started
# in the Makefile's tree, by that tree's path — a relative `scripts/brief-equivalence.sh`
# judged A's brief under B's Makefile, the #264 defect again.
eq=$(cd "$A" && mk -n -f "$B/Makefile" equivalence REV=abc123 2>&1 | grep -F 'brief-equivalence.sh')
case $eq in
  *"cd \"$B\" &&"*"\"$B/scripts/brief-equivalence.sh\" \"abc123\""*) ok "equivalence: starts the script of the Makefile's tree, in that tree, with REV" ;;
  *) ko "equivalence: B's Makefile run from A does not run B's script in B: $eq" ;;
esac
case $eq in
  *"$A"*) ko "equivalence: B's Makefile run from A names A: $eq" ;;
  *) ok "equivalence: B's Makefile run from A never names A" ;;
esac
eq=$(cd "$B" && mk -n equivalence 2>&1 | grep -F 'brief-equivalence.sh')
case $eq in
  *"\"$B/scripts/brief-equivalence.sh\" \"origin/main\""*) ok "equivalence: REV defaults to origin/main (what the CI job and the doc run, from the root)" ;;
  *) ko "equivalence: from the root, does not default REV to origin/main: $eq" ;;
esac
# .PHONY, so that a file of that name never makes it "up to date". Read from make's database,
# since `tree` as a prerequisite would remake it anyway and hide the omission.
phony=$(cd "$B" && mk -pn 2>/dev/null | grep -E '^\.PHONY:')
case " $phony " in
  *" equivalence "*) ok "equivalence: is .PHONY" ;;
  *) ko "equivalence: is not .PHONY: $phony" ;;
esac

# --- `tree` says which tree is judged, and refuses nobody ------------------------------------
# `make -C <worktree> check` from another checkout is a legitimate way to judge that worktree
# (it worked before #264), and a launcher that sets the working directory without a shell
# leaves $PWD stale: neither is a wrong tree, so `tree` announces and never refuses.
out=$(cd "$A" && mk tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: A from A is accepted"; else ko "tree: A from A is refused: $out"; fi
case $out in
  "judging $A") ok "tree: says which tree is judged" ;;
  *) ko "tree: does not say which tree is judged: $out" ;;
esac
out=$(cd "$A/sub" && mk -f ../Makefile tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: A from one of its subdirectories is accepted"; else ko "tree: A from A/sub is refused: $out"; fi
out=$(cd "$A" && mk -C "$B" tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: make -C B run from A is accepted"; else ko "tree: make -C B run from A is refused: $out"; fi
case $out in
  *"judging $B") ok "tree: make -C B run from A says it judges B" ;;
  *) ko "tree: make -C B run from A does not say B: $out" ;;
esac
out=$(cd "$A" && mk -f "$B/Makefile" tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: make -f B/Makefile run from A is accepted"; else ko "tree: make -f B/Makefile run from A is refused: $out"; fi
case $out in
  *"judging $B") ok "tree: make -f B/Makefile run from A says it judges B" ;;
  *) ko "tree: make -f B/Makefile run from A does not say B: $out" ;;
esac
# A stale PWD: a launcher that sets the cwd without a shell (Python subprocess, an agent
# harness) leaves PWD as it was, and the tree judged is still the Makefile's.
out=$(cd "$A" && PWD="$B" mk tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: a stale PWD is not a refusal"; else ko "tree: a stale PWD is refused: $out"; fi
case $out in
  *"judging $A") ok "tree: a stale PWD still judges the Makefile's tree" ;;
  *) ko "tree: a stale PWD changes the tree judged: $out" ;;
esac
out=$(cd "$A" && env -i PATH="$PATH" make tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: without PWD it is accepted"; else ko "tree: refuses without PWD: $out"; fi

# --- A file in MAKEFILES does not become the Makefile ----------------------------------------
printf 'extra:\n\t@true\n' >"$WORK/extra.mk"
out=$(cd "$A" && MAKEFILES="$WORK/extra.mk" env -u MAKEFLAGS -u MAKELEVEL make tree 2>&1); rc=$?
case $out in
  "judging $A") ok "tree: a file listed in MAKEFILES does not change the tree judged" ;;
  *) ko "tree: a file listed in MAKEFILES changes the tree judged (rc $rc): $out" ;;
esac

# --- A path with a space, as it worked before: the steps quote it ------------------------------
S="$WORK/with space"
mkdir -p "$S/tests"
cp "$ROOT/Makefile" "$S/Makefile"
printf '#!/bin/sh\n' >"$S/S.sh"
git -C "$S" init -q
git -C "$S" add -A
out=$(cd "$S" && mk tree 2>&1); rc=$?
case $out in
  "judging $S") ok "space: make in the tree says which tree is judged" ;;
  *) ko "space: make in the tree does not name it (rc $rc): $out" ;;
esac
out=$(cd "$A" && mk -C "$S" tree 2>&1); rc=$?
case $out in
  *"judging $S") ok "space: make -C names the tree" ;;
  *) ko "space: make -C does not name the tree (rc $rc): $out" ;;
esac
lint=$(cd "$S" && steps lint)
case $lint in
  *"-v \"$S:/mnt\""*"S.sh"*) ok "space: lint mounts the tree, quoted, with its scripts" ;;
  *) ko "space: lint does not mount the tree with its scripts: $lint" ;;
esac
tst=$(cd "$S" && steps test)
case $tst in
  "\"$S/tests/run.sh\"") ok "space: test runs one quoted run.sh" ;;
  *) ko "space: test does not run one quoted run.sh: $tst" ;;
esac
val=$(cd "$A" && steps -C "$S" validate)
case $val in
  *"validate --strict \"$S\""*"validate --strict \"$S/.claude-plugin/plugin.json\""*) ok "space: validate quotes both manifests" ;;
  *) ko "space: validate does not quote both manifests: $val" ;;
esac
# And really run, not only printed: a tests/run.sh that says where it ran.
# shellcheck disable=SC2016 # the script written must expand it, not this one
printf '%s\n' '#!/bin/sh' 'echo "ran in $(pwd)"' >"$S/tests/run.sh"
chmod +x "$S/tests/run.sh"
out=$(cd "$A" && mk -C "$S" test 2>&1); rc=$?
case $out in
  *"ran in $S"*) ok "space: make test runs the suites of the tree" ;;
  *) ko "space: make test does not run the suites (rc $rc): $out" ;;
esac

# --- The runner: a FAIL line ends the run, whatever the suite said after it -------------------
mkdir -p "$WORK/R/tests"
cp "$ROOT/tests/run.sh" "$WORK/R/tests/run.sh"
chmod +x "$WORK/R/tests/run.sh"
# run.sh puts a keychain that finds nothing in front of the suites, and builds it with the scratch helper.
mkdir -p "$WORK/R/scripts"
cp "$ROOT/scripts/scratch.sh" "$WORK/R/scripts/scratch.sh"
write_suite() { # write_suite <name> <body…> — a suite that says what it is told to
  local name=$1
  shift
  { printf '#!/usr/bin/env bash\n'; printf '%s\n' "$@"; } >"$WORK/R/tests/$name.test.sh"
  chmod +x "$WORK/R/tests/$name.test.sh"
}
rm -f "$WORK"/R/tests/*.test.sh
write_suite fake 'echo "ok    a"' 'echo "FAIL  b"' 'echo "all 2 fake tests passed"' 'exit 0'
out=$("$WORK/R/tests/run.sh" 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then ok "runner: a FAIL line with exit 0 and a matching count fails the run"; else ko "runner: a FAIL line with exit 0 ends in a pass (rc $rc)"; fi
case $out in
  *"all suites passed"*) ko "runner: says all suites passed over a FAIL line" ;;
  *) ok "runner: never says all suites passed over a FAIL line" ;;
esac
case $out in
  *"failing suite: tests/fake.test.sh"*) ok "runner: names the suite that printed the FAIL line" ;;
  *) ko "runner: does not name the suite: $out" ;;
esac

write_suite fake 'echo "ok    a"' 'echo "ok    b"' 'echo "all 2 fake tests passed"' 'exit 0'
out=$("$WORK/R/tests/run.sh" 2>&1); rc=$?
case $out in
  *"all suites passed"*)
    if [ "$rc" -eq 0 ]; then ok "runner: witness, a suite without FAIL passes"; else ko "runner: a clean suite exits $rc"; fi ;;
  *) ko "runner: a clean suite does not pass: $out" ;;
esac

# The runner judges its own tree, not the directory it is started from.
mkdir -p "$WORK/other"
out=$(cd "$WORK/other" && "$WORK/R/tests/run.sh" 2>&1)
case $out in
  *"==> tests/fake.test.sh"*) ok "runner: started from elsewhere, runs its own suites" ;;
  *) ko "runner: started from elsewhere, does not run its own suites: $out" ;;
esac

# And through make, which is what an agent runs: the exit status has to arrive.
cp "$ROOT/Makefile" "$WORK/R/Makefile"
git -C "$WORK/R" init -q
write_suite fake 'echo "ok    a"' 'echo "FAIL  b"' 'echo "all 2 fake tests passed"' 'exit 0'
out=$(cd "$WORK/R" && mk test 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then ok "make test: a FAIL line ends in a non-zero exit"; else ko "make test: a FAIL line ends in exit 0: $out"; fi

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total judged-tree test(s) failed"
  exit 1
fi
echo "all $total judged-tree tests passed"
