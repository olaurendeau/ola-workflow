#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2015
#   SC2016: the stub brief below is written through a single-quoted heredoc on purpose.
#   SC2015: `A && ok || ko`: ok() only counts and prints, so ko() cannot run after a passing
#   test.
# scripts/brief-equivalence.sh against a stub brief, in a throwaway repository: the matrix
# itself takes minutes with the real brief, and what is tested here is its verdict — the
# exit status, and the way a difference is marked as intended — not the brief. No network.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch brief-equivalence-test
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

R=$WORK/repo
mkdir -p "$R/scripts" "$R/bin" "$R/hooks" "$R/schema"
cp "$ROOT/scripts/brief-equivalence.sh" "$ROOT/scripts/scratch.sh" "$R/scripts/"
# A brief that renders 25 lines, refuses the two cases that have to refuse, and adds a line
# to the case named in bin/tweak when that file exists: a change to one case, on demand. Like
# the real brief since #272, it reads the keychain: the line only shows when `security` finds
# no token, so a host whose keychain holds one hides the change, unless the matrix hides the host.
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
# The matrix copies the profile of the repository it runs in, as the case of this project.
mkdir "$R/.claude"
echo '{"mode":"integrated"}' >"$R/.claude/workflow.json"
touch "$R/hooks/.keep" "$R/schema/.keep"
g() { git -C "$R" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
g init -q -b main
g add -A
g commit -q -m base
g branch -q reference
g checkout -q -b change

run() { # run → the verdict in $out and $rc, against the branch `reference`
  out=$(cd "$R" && scripts/brief-equivalence.sh reference 2>&1)
  rc=$?
}

run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '32 comparisons, 0 different'; } \
  && ok "nothing changed: exit 0, 32 comparisons, 0 different" \
  || ko "nothing changed should exit 0 (got $rc): $out"

echo discreet-defaults >"$R/bin/tweak"
run
{ [ "$rc" = 1 ] && printf '%s\n' "$out" | grep -q '== C05 discreet-defaults (caller) differs'; } \
  && ok "an unmarked difference fails, and names the case" \
  || ko "an unmarked difference should exit 1 naming C05 (got $rc): $out"

printf '%s\n' 'C05 le brief discret change voulu' >"$R/scripts/brief-intended-differences"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q 'C05 discreet-defaults (caller) differs' \
  && printf '%s\n' "$out" | grep -q 'intended'; } \
  && ok "a difference marked as intended passes, and is still shown" \
  || ko "a marked difference should exit 0 and still be printed (got $rc): $out"

printf '%s\n' 'C06 un autre cas' >"$R/scripts/brief-intended-differences"
run
[ "$rc" = 1 ] \
  && ok "a marker for another case excuses nothing" \
  || ko "a marker for C06 must not excuse C05 (got $rc): $out"

printf '%s\n' 'C99 un cas qui n existe pas' >"$R/scripts/brief-intended-differences"
run
{ [ "$rc" = 2 ] && printf '%s\n' "$out" | grep -q 'C99'; } \
  && ok "a marker for a case that does not exist stops the matrix (exit 2)" \
  || ko "an unknown case in the markers should exit 2 naming it (got $rc): $out"

printf '%s\n' 'C05' >"$R/scripts/brief-intended-differences"
run
[ "$rc" = 2 ] \
  && ok "a marker without a reason stops the matrix (exit 2)" \
  || ko "a marker with no reason should exit 2 (got $rc): $out"

# The matrix does not read the keychain of the machine that runs it: a host `security` that
# finds a token, in front of the PATH, changes nothing in the verdict (#273).
rm -f "$R/scripts/brief-intended-differences"
mkdir "$WORK/host"
printf '#!/bin/sh\necho secret\nexit 0\n' >"$WORK/host/security"
chmod +x "$WORK/host/security"
SAVED_PATH=$PATH
PATH="$WORK/host:$PATH"
run
PATH=$SAVED_PATH
{ [ "$rc" = 1 ] && printf '%s\n' "$out" | grep -q '== C05 discreet-defaults (caller) differs'; } \
  && ok "a host keychain that holds a token does not hide a difference" \
  || ko "a host security finding a token must not change the verdict (got $rc): $out"

# Once the pull request is merged the marker is part of <rev>: it excuses nothing more.
printf '%s\n' '# un commentaire' '' 'C05 le brief discret change voulu' >"$R/scripts/brief-intended-differences"
g add -A
g commit -q -m "intended change"
g branch -q -f reference
echo no-profile >"$R/bin/tweak"   # another case drifts, later
run
{ [ "$rc" = 1 ] && printf '%s\n' "$out" | grep -q '== C05 '; } \
  && ok "a marker already in <rev> excuses nothing, and comments and blank lines are ignored" \
  || ko "a marker present in <rev> must not excuse a later difference (got $rc): $out"

# A later pull request changes C05 on purpose again, with <rev> already holding a C05 line:
# what it adds is a line, not a code. A new reason replaces the old line, or a second line
# is appended: either way the line is new, and excuses.
printf '%s\n' '# un commentaire' '' 'C05 un second changement voulu' >"$R/scripts/brief-intended-differences"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '== C05 .*(intended: un second changement voulu)'; } \
  && ok "a replaced marker line for a case already marked in <rev> excuses it" \
  || ko "a new C05 line replacing the one of <rev> should pass (got $rc): $out"

printf '%s\n' 'C05 le brief discret change voulu' 'C05 un second changement voulu' >"$R/scripts/brief-intended-differences"
run
{ [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q '== C05 .*(intended: un second changement voulu)'; } \
  && ok "a C05 line added beside the one of <rev> excuses it too" \
  || ko "a C05 line added beside the one of <rev> should pass (got $rc): $out"

[ "$failures" = 0 ] && { echo "all $total brief-equivalence tests passed"; exit 0; }
echo "$failures of $total brief-equivalence tests failed"
exit 1
