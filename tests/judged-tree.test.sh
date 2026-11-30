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
# same answer under make and from a shell.
mk() { env -u MAKEFLAGS -u MAKELEVEL -u MAKEFILES make "$@"; }
# What a step runs, without the `tree` recipe that names the caller on purpose.
steps() { mk -n "$@" 2>&1 | grep -E "^(docker|claude|/.*run\.sh)"; }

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
# itself; what was wrong is that nothing said which, and a tree other than the caller's
# was judged without a word.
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
  *"$B/tests/run.sh"*) ok "test: runs the suites of the Makefile's tree, by absolute path" ;;
  *) ko "test: does not run B's tests/run.sh by absolute path: $tst" ;;
esac

val=$(cd "$A" && steps -f "$B/Makefile" validate)
case $val in
  *"validate --strict $B"*"validate --strict $B/.claude-plugin/plugin.json"*) ok "validate: names the Makefile's tree for both manifests" ;;
  *) ko "validate: does not name B for both manifests: $val" ;;
esac
case $val in
  *"$A"*) ko "validate: names A: $val" ;;
  *) ok "validate: never names the other tree" ;;
esac

# --- A step run from another tree refuses, naming both --------------------------------------
out=$(cd "$A" && mk -f "$B/Makefile" tree 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then ok "tree: B's Makefile run from A refuses"; else ko "tree: B's Makefile run from A is accepted: $out"; fi
case $out in
  *"$A"*"$B"* | *"$B"*"$A"*) ok "tree: the refusal names both trees" ;;
  *) ko "tree: the refusal does not name both trees: $out" ;;
esac

out=$(cd "$A" && mk -C "$B" tree 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then ok "tree: make -C B run from A refuses"; else ko "tree: make -C B run from A is accepted: $out"; fi

out=$(cd "$A" && mk -f "$B/Makefile" lint 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then ok "lint: a refused tree stops the step before docker"; else ko "lint: a refused tree does not stop the step: $out"; fi
case $out in
  *"docker run"*) ko "lint: a refused tree still reached docker" ;;
  *) ok "lint: a refused tree never reached docker" ;;
esac

# --- And accepts its own, from the top or from a subdirectory, saying which ------------------
out=$(cd "$A" && mk tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: A from A is accepted"; else ko "tree: A from A is refused: $out"; fi
case $out in
  *"$A"*) ok "tree: says which tree is judged" ;;
  *) ko "tree: does not say which tree is judged: $out" ;;
esac
out=$(cd "$A/sub" && mk -f ../Makefile tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: A from one of its subdirectories is accepted"; else ko "tree: A from A/sub is refused: $out"; fi
# No PWD, no caller to compare with: that is a run from cron or `env -i`, not a wrong tree.
out=$(cd "$A" && env -i PATH="$PATH" make tree 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then ok "tree: without PWD there is nothing to contradict"; else ko "tree: refuses without PWD: $out"; fi

# --- The runner: a FAIL line ends the run, whatever the suite said after it -------------------
mkdir -p "$WORK/R/tests"
cp "$ROOT/tests/run.sh" "$WORK/R/tests/run.sh"
chmod +x "$WORK/R/tests/run.sh"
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
