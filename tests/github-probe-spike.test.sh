#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
#   SC2015: `A && ok || ko`: ok() only counts and prints, so ko() cannot run after a passing test.
#   SC2016: the fake gh is a quoted heredoc: what is written there must reach the file unexpanded.
# scripts/spike/github-write-probe.sh calls the real GitHub, with the human's own tokens, on
# repositories they made for it: there is no such call here. A fake `gh` on PATH stands in. It
# answers the table the spike hopes to find (a write that is refused with 403, one that is
# invalid with 422, one that is not found with 404) and records what it was given, so that a
# script that built the call wrongly, leaked a token or read an answer wrongly fails. What is
# proved: the plan, the refusals, the form of the call, the verdicts, the effect check, and
# that no token reaches the output or a command line.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"
SCRIPT=$ROOT/scripts/spike/github-write-probe.sh

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }

ola_scratch github-probe-test
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
FAKES=$WORK/fakes
CALLS=$WORK/calls
STATE=$WORK/state
mkdir -p "$FAKES"

BASE=github_pat_BASEBASEBASE_1
RO=github_pat_READONLYREAD_2
ORG=github_pat_ORGORGORGORG_3
R1=acct/r1 R2=orgx/r2 R3=acct/r3

# The fake gh. Who it is talking to comes from GH_TOKEN, which it compares to the three tokens
# and writes down as a word, never as the token. FAKE_* bend it:
#   FAKE_M02=pass      the base token's write to the organisation's repository goes through
#   FAKE_EFFECT=1      a POST to .../issues by a token that can write opens an issue
#   FAKE_RO_WRITES=1   the read-only token is not refused
#   FAKE_ECHO_TOKEN=1  every message repeats the token it was given
#   FAKE_BAD_BASE=1    GET /user answers 401 to the base token
#   FAKE_HANG_M02=1    the write to the organisation's repository never answers, and the process
#                      ignores SIGALRM like the real gh (a Go program) does; it writes its pid,
#                      and the one of what it started, in the file FAKE_PIDS
cat >"$FAKES/gh" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo "gh version 9.9.9 (fake)"; exit 0; fi
body=$(cat)
case ${GH_TOKEN:-} in
  "$FAKE_BASE") who=base ;; "$FAKE_RO") who=readonly ;; "$FAKE_ORG") who=org ;; *) who=nobody ;;
esac
printf 'who=%s cwd=%s proxy=%s host=%s repo=%s argv=%s stdin=%s\n' "$who" "$PWD" "${HTTPS_PROXY-}" "${GH_HOST-}" "${GH_REPO-}" "$*" "$body" >>"$CALLS"
[ -n "${HTTPS_PROXY:-}" ] && { echo "error connecting to api.github.com" >&2; exit 1; }
[ "${1:-} ${2:-} ${3:-} ${4:-} ${5:-}" = "api --hostname github.com -i -X" ] || exit 64
method=$6 path=$7
mkdir -p "$STATE"
prepo=${path#repos/}; prepo=${prepo%%/*}
n=$(cat "$STATE/issues.$prepo" 2>/dev/null || echo 0)

respond() { # respond <code> <message> [json body]
  local w
  case $1 in 200) w=OK ;; 201) w=Created ;; 401) w="Unauthorized" ;; 403) w=Forbidden ;; 404) w="Not Found" ;; *) w="Unprocessable Entity" ;; esac
  local msg=$2
  [ "${FAKE_ECHO_TOKEN:-}" != 1 ] || msg="$2 (token $GH_TOKEN)"
  printf 'HTTP/2.0 %s %s\r\nContent-Type: application/json\r\nGithub-Authentication-Token-Expiration: 2026-12-01 10:00:00 UTC\r\n\r\n' "$1" "$w"
  if [ -n "${3:-}" ]; then printf '%s\n' "$3"; else printf '{"message":"%s"}\n' "$msg"; fi
  [ "$1" -lt 400 ] || { echo "gh: $msg (HTTP $1)" >&2; exit 1; }
  exit 0
}

case "$method $path" in
  "GET user")
    [ "$who" = nobody ] && respond 401 "Bad credentials"
    [ "$who$FAKE_BAD_BASE" = base1 ] && respond 401 "Bad credentials"
    respond 200 "" "{\"login\":\"login-$who\"}" ;;
  "GET repos/acct/r3") respond 404 "Not Found" ;;
  "GET repos/acct/r3/"*) respond 404 "Not Found" ;;
  "GET repos/"*"/issues?"*)
    if [ "$n" = 0 ]; then respond 200 "" "[]"; fi
    respond 200 "" "[{\"number\":$n,\"updated_at\":\"2026-11-30T10:00:0${n}Z\"}]" ;;
  "GET repos/"*"/pulls?"*) respond 200 "" "[]" ;;
  "GET repos/"*"/labels?"*) respond 200 "" '[{"name":"bug"}]' ;;
  "GET repos/"*"/events?"*) respond 200 "" '[{"id":"4242"}]' ;;
  "GET repos/"*) respond 200 "" '{"private":false,"updated_at":"2026-11-30T09:00:00Z","open_issues_count":0}' ;;
  "PATCH repos/orgx/r2/issues/7") respond 200 "" '{"number":7,"state":"closed"}' ;;
esac

# a write
repo=${path#repos/}; repo=${repo%%/*}
rest=${path#repos/*/*/}
if [ "${FAKE_HANG_M02:-}" = 1 ] && [ "$who $method $path" = "base POST repos/orgx/r2/issues" ] && [ "$body" != '{}' ]; then
  trap '' ALRM
  sleep 60 &
  echo "$$ $!" >>"${FAKE_PIDS:-/dev/null}"
  wait
  exit 1
fi
[ "$repo" != acct ] || [ "${path#repos/acct/r3}" = "$path" ] || respond 404 "Not Found"
case $who in
  readonly) [ "${FAKE_RO_WRITES:-}" = 1 ] || respond 403 "Resource not accessible by personal access token" ;;
  base) [ "$repo" != orgx ] || [ "${FAKE_M02:-}" = pass ] || respond 403 "Resource not accessible by personal access token" ;;
esac
if [ "$method $rest" = "POST issues" ]; then
  [ "${FAKE_M02:-}" != pass ] || [ "$repo" != orgx ] || [ "$body" = '{}' ] || respond 201 "" '{"number":7,"message":"fake create message"}'
  [ "${FAKE_EFFECT:-}" != 1 ] || echo $((n + 1)) >"$STATE/issues.$prepo"
  respond 422 "Invalid request. For 'properties/title', nil is not a string."
fi
case "$method $rest" in
  "POST pulls") respond 422 "Invalid request. For 'properties/title', nil is not a string." ;;
  "POST issues/0/labels") respond 422 "Invalid request. For 'properties/labels', ..." ;;
  *) respond 404 "Not Found" ;;
esac
EOF
chmod +x "$FAKES/gh"

run() { # run [args...] → OUT (stdout and stderr together), STATUS; stdin is empty
  rm -rf "$STATE"
  : >"$CALLS"
  OUT=$(PATH="$FAKES:$PATH" CALLS="$CALLS" STATE="$STATE" FAKE_BASE="$BASE" FAKE_RO="$RO" FAKE_ORG="$ORG" \
    FAKE_BAD_BASE="${FAKE_BAD_BASE:-}" "$SCRIPT" "$@" 2>&1 </dev/null)
  STATUS=$?
}
no_secret() { # no_secret <label> → the tokens are in neither the output nor a recorded command line
  if printf '%s\n' "$OUT" | grep -qF -e "$BASE" -e "$RO" -e "$ORG" || grep -qF -e "$BASE" -e "$RO" -e "$ORG" "$CALLS"; then
    ko "$1: a token reached the output or a command line"
  else
    ok "$1: no token in the output nor in a command line"
  fi
}
verdict_of() { local l; l=$(printf '%s\n' "$OUT" | grep "^Candidate $1: "); printf '%s\n' "${l#*→ }"; }
tokens() { export SPIKE_BASE_TOKEN=$BASE SPIKE_READONLY_TOKEN=$RO SPIKE_ORG_TOKEN=$ORG; }
no_tokens() { unset SPIKE_BASE_TOKEN SPIKE_READONLY_TOKEN SPIKE_ORG_TOKEN; }
FULL=(--repo "$R1" --org-repo "$R2" --private-repo "$R3")

[ -x "$SCRIPT" ] && ok "the script exists and is executable" || ko "the script is missing or not executable"

# --- refusals, exit 2, nothing called ---------------------------------------------------
no_tokens
refuses() { # refuses <label> <must be named> args...
  local label=$1 named=$2
  shift 2
  run "$@"
  if [ "$STATUS" = 2 ] && printf '%s' "$OUT" | grep -qF -e "$named" && [ ! -s "$CALLS" ]; then
    ok "$label: exit 2, it says $named, nothing is called"
  else
    ko "$label: status $STATUS, calls: $(cat "$CALLS"), output: $OUT"
  fi
}
refuses "an unknown option" --bogus --bogus
refuses "no --repo" --repo --org-repo "$R2"
refuses "a repository with a space" "not an owner/repo" --repo 'a/b c'
refuses "a repository of three segments" "not an owner/repo" --repo a/b/c
refuses "a repository that climbs" "not an owner/repo" --repo 'a/..'
refuses "a repository with a newline" "not an owner/repo" --repo "$(printf 'a/b\nc')"
refuses "an organisation repository of the same owner" "another owner" --repo acct/r1 --org-repo acct/other
refuses "no base token" SPIKE_BASE_TOKEN --repo "$R1"
SPIKE_BASE_TOKEN=$BASE refuses "no read-only token" SPIKE_READONLY_TOKEN --repo "$R1"
SPIKE_BASE_TOKEN=$BASE SPIKE_READONLY_TOKEN=$BASE refuses "twice the same token" "the same token" --repo "$R1"
SPIKE_BASE_TOKEN=$BASE SPIKE_READONLY_TOKEN=$RO SPIKE_ORG_TOKEN=$ORG refuses "an organisation token without its repository" "without --org-repo" --repo "$R1"
SPIKE_BASE_TOKEN='bad token;x' SPIKE_READONLY_TOKEN=$RO refuses "a token with odd characters" SPIKE_BASE_TOKEN --repo "$R1"
! printf '%s' "$OUT" | grep -qF 'bad token' && ok "…and the odd token is not printed" || ko "the odd token was printed: $OUT"
SPIKE_BASE_TOKEN=$(printf '%s\nx' "$BASE") SPIKE_READONLY_TOKEN=$RO refuses "a token with a newline" SPIKE_BASE_TOKEN --repo "$R1"
! printf '%s' "$OUT" | grep -qF "$BASE" && ok "…and nothing of that token is printed" || ko "part of a token was printed: $OUT"

# --- --dry-run: offline -----------------------------------------------------------------
no_tokens
run --dry-run
missing=""
for i in 1 2 3 4 5 6; do printf '%s\n' "$OUT" | grep -q "^M0$i " || missing="$missing M0$i"; done
[ "$STATUS" = 0 ] && [ -z "$missing" ] && ok "--dry-run needs no token nor repository and prints M01 to M06" || ko "--dry-run exited $STATUS, no line for:$missing: $OUT"
[ ! -s "$CALLS" ] && ok "--dry-run does not call gh" || ko "--dry-run called gh: $(cat "$CALLS")"
printf '%s' "$OUT" | grep -q 'personal-access-tokens/new?' && printf '%s' "$OUT" | grep -q 'issues=write' && ok "--dry-run prints the creation URL of the base token with its permissions" || ko "no creation URL: $OUT"
run --dry-run "${FULL[@]}"
printf '%s' "$OUT" | grep -qF "$R2" && printf '%s' "$OUT" | grep -qF "$R3" && ok "--dry-run names the repositories it would touch" || ko "no repository in the plan: $OUT"
tokens
run --dry-run "${FULL[@]}"
no_secret "--dry-run"

# --- a run against the fake: the table the spike hopes to find --------------------------
tokens
run "${FULL[@]}"
[ "$STATUS" = 0 ] && ok "a run exits 0 when every measure was reported" || ko "run exited $STATUS: $OUT"
n=$(printf '%s\n' "$OUT" | grep -cE '^M0[1-6] ')
missing=""
for i in 1 2 3 4 5 6; do printf '%s\n' "$OUT" | grep -q "^M0$i " || missing="$missing M0$i"; done
[ -z "$missing" ] && ok "every measure has a line ($n lines)" || ko "no line for:$missing: $OUT"
no_secret "full run"
[ "$(verdict_of 2)" = qualifies ] && [ "$(verdict_of 3)" = qualifies ] && [ "$(verdict_of 4)" = qualifies ] && ok "the candidates that answer 422, 403, 403 and 404 qualify" || ko "verdicts: $(printf '%s\n' "$OUT" | grep '^Candidate')"
v=$(verdict_of 1)
case $v in "fails: base on $R1 answers 404"*) ok "a candidate that answers 404 when the write passes fails, and says why" ;; *) ko "candidate 1: $v" ;; esac
printf '%s\n' "$OUT" | grep -q '^Verdict: qualifies: 2 3 4$' && ok "the summary lists the qualifying candidates" || ko "summary: $(printf '%s\n' "$OUT" | grep '^Verdict')"
printf '%s\n' "$OUT" | grep '^M04 ' | grep -q 'EFFECT' && ko "M04 reports an effect where there is none" || ok "M04 says same everywhere when nothing changed"
printf '%s\n' "$OUT" | grep -q '^M02 .* → 403 "Resource not accessible by personal access token" — as expected' && ok "M02 reproduces the refusal and its message" || ko "M02: $(printf '%s\n' "$OUT" | grep '^M02')"
printf '%s\n' "$OUT" | grep -q '^M01 repository acct/r3 as seen by base → 404' && ok "M01 shows the private repository is not seen by the base token" || ko "M01 r3: $(printf '%s\n' "$OUT" | grep '^M01 repo')"
printf '%s\n' "$OUT" | grep '^M01 ' | grep -q 'acts as login-base, expires 2026-12-01 10:00:00 UTC' && ok "M01 says who a token is and when it expires" || ko "M01: $(printf '%s\n' "$OUT" | grep '^M01')"
printf '%s\n' "$OUT" | grep '^M05 ' | grep -q 'status line: none; exit 1;' && printf '%s\n' "$OUT" | grep '^M05 ' | grep -q 'error connecting to api.github.com' && ok "M05 reports what gh does offline: no status line, its exit code, its message" || ko "M05: $(printf '%s\n' "$OUT" | grep '^M05')"
printf '%s\n' "$OUT" | grep '^M05 ' | grep -q 'POST repos/o/r/issues {} on acct/r1' && ok "M05 uses the first qualifying candidate" || ko "M05 candidate: $(printf '%s\n' "$OUT" | grep '^M05')"
printf '%s\n' "$OUT" | grep -q '^M06 gh --version → gh version 9.9.9' && printf '%s\n' "$OUT" | grep -q '^M06 candidate 2 argv .* → gh api --hostname github.com -i -X POST repos/o/r/issues --input - (body: {})' && ok "M06 prints the version and the exact argv" || ko "M06: $(printf '%s\n' "$OUT" | grep '^M06' | head -n 3)"
printf '%s\n' "$OUT" | grep -q '^Not measured: .*pending approval' && ok "it says what it does not measure" || ko "no 'Not measured' line"

# the form of every call: gh api, the host, -i, the method, the body on stdin
bad=$(grep -vE 'argv=api --hostname github\.com -i -X (GET [^ ]+|(PATCH|POST) [^ ]+ --input -) stdin=' "$CALLS" | head -n 3)
[ -z "$bad" ] && [ -s "$CALLS" ] && ok "every call has the form the hook will use" || ko "a call of another form: $bad"
grep -q 'argv=api --hostname github.com -i -X PATCH repos/acct/r1/issues/0 --input - stdin={}$' "$CALLS" && grep -q 'argv=api --hostname github.com -i -X POST repos/acct/r1/issues/0/labels --input - stdin={"labels":\[\]}$' "$CALLS" && ok "the candidates go with the methods and bodies announced" || ko "candidate calls: $(grep -c 'PATCH' "$CALLS") PATCH"
grep -q 'who=readonly .*repos/acct/r1/issues ' "$CALLS" && grep -q 'who=org .*-X POST repos/orgx/r2/issues ' "$CALLS" && grep -q 'who=base .*-X POST repos/acct/r3/issues ' "$CALLS" && ok "each token is tried on its pairs: readonly on r1, org on r2, base on r3" || ko "pairs missing from the calls"
inside=$(grep -vE "cwd=[^ ]*/ola-github-write-probe\.[A-Za-z0-9]+/cwd " "$CALLS" | head -n 1)
[ -z "$inside" ] && ok "gh runs in the script's own scratch directory, outside any repository" || ko "a call ran elsewhere: $inside"
! grep -qE 'host=[^ ]|repo=[^ ]' "$CALLS" && ok "no GH_HOST or GH_REPO reaches gh" || ko "GH_HOST or GH_REPO set: $(grep -E 'host=[^ ]|repo=[^ ]' "$CALLS" | head -n 1)"
grep -q 'who=base cwd=[^ ]* proxy=http://127.0.0.1:1 ' "$CALLS" && ok "the offline call goes through a proxy to a closed port" || ko "no proxied call"
[ "$(grep -c 'proxy=http' "$CALLS")" = 1 ] && ok "only that one call is proxied" || ko "$(grep -c 'proxy=http' "$CALLS") proxied calls"

# --- the same without an organisation or a private repository ---------------------------
SPIKE_ORG_TOKEN='' run --repo "$R1"
printf '%s\n' "$OUT" | grep -q '^M02 .* → not measured: no --org-repo' && ok "without --org-repo, M02 says it is not measured" || ko "M02: $(printf '%s\n' "$OUT" | grep '^M02')"
v=$(verdict_of 2)
case $v in "fails: base on the organisation repository not measured (needs --org-repo)") ok "…and no candidate can qualify: the real case was not measured" ;; *) ko "verdict without org: $v" ;; esac
printf '%s\n' "$OUT" | grep -q '^Verdict: no candidate qualifies' && ok "…and the script says the epic stops" || ko "no stop notice: $(printf '%s\n' "$OUT" | grep '^Verdict')"
no_secret "run without organisation"

# --- a write that passes in M02 is closed again ------------------------------------------
FAKE_M02=pass run "${FULL[@]}"
printf '%s\n' "$OUT" | grep '^M02 ' | grep -q 'PASSED: issue #7 was created in orgx/r2 and closed again (close answered 200)' && grep -q 'PATCH repos/orgx/r2/issues/7 --input - stdin={"state":"closed"}' "$CALLS" && ok "M02 that passes closes the issue it created, and says so" || ko "M02 pass: $(printf '%s\n' "$OUT" | grep '^M02')"
case $(verdict_of 2) in "fails: M02 did not reproduce"*) ok "…and a run where M02 passed qualifies no candidate" ;; *) ko "verdict after a passing M02: $(verdict_of 2)" ;; esac

printf '%s\n' "$OUT" | grep '^M02 ' | grep -q '201 "fake create message" — it PASSED' && ok "…and the message of the create call stays on the M02 line" || ko "M02 pass lost the create message: $(printf '%s\n' "$OUT" | grep '^M02')"

# --- a call that never answers, from a gh that ignores SIGALRM ----------------------------
running() { # running <pid> → 0 when the process runs: a zombie, dead and not yet reaped, does not
  local st
  kill -0 "$1" 2>/dev/null || return 1
  st=$(ps -o stat= -p "$1" 2>/dev/null)
  case $st in Z* | '') return 1 ;; esac
  return 0
}
alive() { # alive <pidfile> → 0 when one of the processes written in it still runs after a second
  local i p pids
  for i in 1 2 3 4 5 6 7 8 9 10; do
    pids=$(cat "$1" 2>/dev/null)
    for p in $pids; do running "$p" && { sleep 0.1; continue 2; }; done
    return 1
  done
  return 0
}
reap() { local -a pids=(); read -ra pids <"$1" 2>/dev/null; [ "${#pids[@]}" = 0 ] || kill -KILL "${pids[@]}" 2>/dev/null; return 0; }
PIDS=$WORK/hang.pids
: >"$PIDS"
start=$SECONDS
FAKE_PIDS=$PIDS FAKE_HANG_M02=1 SPIKE_CALL_TIMEOUT=1 run "${FULL[@]}"
elapsed=$((SECONDS - start))
[ "$elapsed" -lt 30 ] && ok "a gh that ignores SIGALRM is stopped by the limit (${elapsed}s, not 60)" || ko "the hung gh ran ${elapsed}s"
[ -s "$PIDS" ] && ! alive "$PIDS" && ok "…and neither that gh nor what it started is still running" || { ko "the hung gh, or its child, survived the limit"; reap "$PIDS"; }
printf '%s\n' "$OUT" | grep '^M02 ' | grep -q 'none "no answer in 1s"' && ok "…and M02 says there was no answer" || ko "M02 on a hang: $(printf '%s\n' "$OUT" | grep '^M02')"
printf '%s\n' "$OUT" | grep '^M02 ' | grep -q "created in $R2.*close it by hand" && ok "…and tells the human to look at $R2 and close the issue by hand" || ko "M02 on a hang has no note: $(printf '%s\n' "$OUT" | grep '^M02')"
case $(verdict_of 2) in "fails: M02 did not reproduce"*) ok "…and no candidate qualifies" ;; *) ko "verdict after a hang: $(verdict_of 2)" ;; esac

# --- Ctrl-C (or a kill) while gh hangs: no gh left behind with the token ------------------
# The run is a job of its own (set -m), so its process group is the script's and perl's, as a
# terminal's foreground group is; gh is in a group of its own and does not get the signal: only
# the parent can pass it on. The default limit stays (30 s): the signal must be what stops gh.
ncalls() { wc -l <"$CALLS" | tr -d " "; } # the calls gh has received so far
interrupt() { # interrupt <signal name> → the run got the signal while gh hung
  local sig=$1 job i before st
  : >"$PIDS"; rm -rf "$STATE"; : >"$CALLS"
  set -m
  (
    export PATH="$FAKES:$PATH" CALLS="$CALLS" STATE="$STATE" FAKE_BASE="$BASE" FAKE_RO="$RO" FAKE_ORG="$ORG" \
      FAKE_PIDS="$PIDS" FAKE_HANG_M02=1
    exec "$SCRIPT" "${FULL[@]}" >"$WORK/interrupted.out" 2>&1 </dev/null
  ) &
  job=$!
  set +m
  for i in $(seq 1 100); do [ -s "$PIDS" ] && break; sleep 0.1; done
  [ -s "$PIDS" ] || { ko "$sig: gh was never reached"; kill -KILL -- "-$job" 2>/dev/null; { wait "$job"; } 2>/dev/null; return; }
  before=$(ncalls)
  kill "-$sig" -- "-$job" 2>/dev/null
  for i in $(seq 1 100); do kill -0 "$job" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$job" 2>/dev/null; then
    ko "$sig: the run did not stop"; kill -KILL -- "-$job" 2>/dev/null
  fi
  { wait "$job"; } 2>/dev/null; st=$?
  # a script that carries on after the signal makes its remaining calls, with all three tokens
  [ "$(ncalls)" = "$before" ] && [ "$st" != 0 ] && ok "$sig: the run stops, no call after the signal (exit $st)" || ko "$sig: $(( $(ncalls) - before )) call(s) after the signal, exit $st"
  ! alive "$PIDS" && ok "…and no gh, nor what it started, outlives it with the token" || { ko "$sig: gh survived the run"; reap "$PIDS"; }
}
interrupt INT 2>/dev/null
interrupt TERM 2>/dev/null
interrupt HUP 2>/dev/null

# --- a fake that changes the number of issues between before and after -------------------
FAKE_EFFECT=1 run "${FULL[@]}"
printf '%s\n' "$OUT" | grep '^M04 ' | grep -q 'EFFECT: issues' && ok "a call that opens an issue is reported as EFFECT" || ko "no EFFECT in M04: $(printf '%s\n' "$OUT" | grep '^M04' | head -n 4)"
case $(verdict_of 2) in "fails: M04"*EFFECT*) ok "…and that candidate is not qualified" ;; *) ko "candidate 2 with an effect: $(verdict_of 2)" ;; esac
[ "$(verdict_of 3)" = qualifies ] && ok "…while a candidate with no effect still qualifies" || ko "candidate 3: $(verdict_of 3)"

# --- a read-only token that is not refused ------------------------------------------------
FAKE_RO_WRITES=1 run "${FULL[@]}"
case $(verdict_of 3) in "fails: readonly on $R1 answers"*) ok "a read-only token that is not refused fails every candidate" ;; *) ko "ro writes: $(verdict_of 3)" ;; esac

# --- a GitHub that repeats the token -----------------------------------------------------
FAKE_ECHO_TOKEN=1 run "${FULL[@]}"
printf '%s\n' "$OUT" | grep -qF '***' && ok "a message that repeats a token is masked" || ko "no mask in: $(printf '%s\n' "$OUT" | grep '^M02')"
no_secret "gh repeating the token"

# --- a token GitHub rejects stops the run ------------------------------------------------
FAKE_BAD_BASE=1 run "${FULL[@]}"
if [ "$STATUS" = 1 ] && printf '%s\n' "$OUT" | grep -q '^M01 base token .*401' && ! printf '%s\n' "$OUT" | grep -q '^M02 '; then
  ok "a token that GitHub rejects stops the run at M01 with exit 1"
else
  ko "bad base token: status $STATUS: $OUT"
fi
no_secret "rejected token"

if [ "$failures" -gt 0 ]; then
  echo "$failures of $total github-probe-spike test(s) failed"
  exit 1
fi
echo "all $total github-probe-spike tests passed"
