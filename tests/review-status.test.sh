#!/usr/bin/env bash
# Runs bin/ola-workflow-review-status and bin/ola-workflow-check-status (and so
# hooks/lib/gitlab-review.sh) against a fake `glab` on the PATH that answers by token and by
# path, and a fake `security`. Nothing here talks to a network: what each call asked for is
# written down, and the tests read that record as well as the answers.
#
# The names: R is the review identity (the human, id 21899033), B the agents' bot.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"

failures=0
total=0
ok() { total=$((total + 1)); echo "ok    $1"; }
ko() { total=$((total + 1)); echo "FAIL  $1"; failures=$((failures + 1)); }
check() { if [ "$2" = 0 ]; then ok "$1"; else ko "$1"; fi; } # check <label> <0 when it holds>
is() { [ "$1" = "$2" ] && echo 0 || echo 1; }                  # is <got> <want> → 0 when equal

ola_scratch review-status
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
export HOME=$WORK/home
mkdir -p "$HOME" "$WORK/bin"

# --- a keychain of files, as in tests/tokens.test.sh: one per service and account.
KEYCHAIN=$WORK/keychain
mkdir -p "$KEYCHAIN"
cat >"$WORK/bin/security" <<EOF
#!/usr/bin/env bash
[ "\$1" = find-generic-password ] || exit 2
shift
svc="" acct=ola-workflow
while [ \$# -gt 0 ]; do
  case \$1 in -s) svc=\$2; shift 2 ;; -a) acct=\$2; shift 2 ;; *) shift ;; esac
done
[ "\$acct" = ola-workflow ] || svc=\$svc@\${acct//\//%}
[ -e "$KEYCHAIN/\$svc" ] || exit 44
cat "$KEYCHAIN/\$svc"
EOF
chmod +x "$WORK/bin/security"
ACCOUNT=gitlab:gl.example.com/grp/sub/proj
store() { printf '%s' "$2" >"$KEYCHAIN/ola-workflow-$1@${ACCOUNT//\//%}"; } # store <kind> <token>
forget() { rm -f "$KEYCHAIN/ola-workflow-$1@${ACCOUNT//\//%}"; }

# --- the fake glab. It answers `glab api --include <endpoint>` from a file named by the token
# it was given (in the environment, as GITLAB_TOKEN) and the endpoint; an endpoint nobody
# said anything about is a 404. Every call is written down with its token and host, and a token
# found in an argument is written to the leak file. The standard error always carries the
# warning glab 1.123.0 writes on every call (0015), and whatever FAKE_GLAB_STDERR adds.
FIX=$WORK/fix
mkdir -p "$FIX"
export FIX
cat >"$WORK/bin/glab" <<EOF
#!/usr/bin/env bash
printf '%s|%s|%s\\n' "\$GITLAB_TOKEN" "\$GITLAB_HOST" "\$*" >>"$WORK/glab.log"
for t in base-tok rev-tok human-tok; do
  case " \$* " in *"\$t"*) echo "\$t" >>"$WORK/glab.leak" ;; esac
done
echo 'DEPRECATION WARNING: The environment variable NO_PROMPT has been deprecated and will be removed in future releases. Use GLAB_NO_PROMPT instead.' >&2
[ -z "\${FAKE_GLAB_STDERR:-}" ] || echo "\$FAKE_GLAB_STDERR" >&2
[ "\$1" = api ] && [ "\$2" = --include ] || exit 2
f=\$FIX/\$GITLAB_TOKEN@\${3//\\//%}
if [ ! -f "\$f" ]; then
  printf 'HTTP/2.0 404 Not Found\\r\\n\\r\\n404 Not found\\n'
  exit 1
fi
cat "\$f"
case \$(sed -n '1s/^HTTP\\/[0-9.]* \\([0-9]*\\).*/\\1/p' "\$f") in 2*) exit 0 ;; *) exit 1 ;; esac
EOF
chmod +x "$WORK/bin/glab"
export PATH="$WORK/bin:$PATH"

say() { # say <token> <endpoint> <code> <body> → what glab prints for that call
  printf 'HTTP/2.0 %s X\r\nContent-Type: application/json\r\n\r\n%s\n' "$3" "$4" >"$FIX/$1@${2//\//%}"
}
say_raw() { # say_raw <token> <endpoint> <exit code> <what it prints, no state line>
  printf '%s\n' "$4" >"$FIX/$1@${2//\//%}"
  : "$3"
}
fresh() { rm -f "$FIX"/* "$WORK/glab.log" "$WORK/glab.leak"; unset FAKE_GLAB_STDERR; store base base-tok; store review rev-tok; }

# --- a project on a self-hosted GitLab, integrated, and its endpoints.
dir=$WORK/proj
mkdir -p "$dir/.claude"
git -C "$dir" -c init.defaultBranch=main init -q 2>/dev/null
printf '%s\n' '{"mode":"integrated","forge":"gitlab"}' >"$dir/.claude/workflow.json"
git -C "$dir" remote add origin git@gl.example.com:grp/sub/proj.git
PROJ=projects/grp%2Fsub%2Fproj
SHA=0123456789abcdef0123456789abcdef01234567
LIST="$PROJ/repository/commits/$SHA/statuses?name=agent-review&all=true&per_page=100"
R=21899033
B=44160196

# st <id> <state> <author id> <author username> [ref] → one entry of the list, as GitLab says it,
# in the pipeline PIPE (M07: an entry of the list has a pipeline_id)
PIPE=555
st() {
  jq -nc --argjson i "$1" --arg s "$2" --argjson a "$3" --arg u "$4" --arg r "${5:-main}" --arg n "${NAME:-agent-review}" --argjson p "$PIPE" \
    '{id:$i,name:$n,status:$s,ref:$r,pipeline_id:$p,author:{id:$a,username:$u,name:"Display \($u)"}}'
}
list() { # list <entry…> → the list as GitLab's answer, in the order given
  jq -sc '.' < <(printf '%s\n' "$@")
}
# the identity R says it is, and what the bot reads of the human
self() { say rev-tok personal_access_tokens/self 200 "{\"id\":7,\"user_id\":$R,\"granular\":true,\"expires_at\":null}"; }
human() { say base-tok "users/$R" 200 "{\"id\":$R,\"username\":\"human\",\"name\":\"The Human\"}"; }
# jobs/<id>: 404 for an external status, 200 for a CI job; and 404 too for a trigger job (a
# bridge), which only the bridges of its pipeline give away
BRIDGES="$PROJ/pipelines/$PIPE/bridges?per_page=100"
external() { say base-tok "$PROJ/jobs/$1" 404 '404 Not found'; say base-tok "$BRIDGES" 200 '[]'; }
bridge() { # bridge <id> → a trigger job of that id, in the pipeline PIPE
  say base-tok "$PROJ/jobs/$1" 404 '404 Not found'
  say base-tok "$BRIDGES" 200 "[{\"id\":$1,\"name\":\"agent-review\",\"status\":\"success\",\"downstream_pipeline\":{\"id\":9}}]"
}
cijob() { say base-tok "$PROJ/jobs/$1" 200 "{\"id\":$1,\"name\":\"agent-review\"}"; }

run() { # run <command> <args…> → OUT and RC; standard error kept apart in ERR
  local cmd=$1
  shift
  OUT=$(cd "$dir" && bash "$ROOT/bin/$cmd" "$@" 2>"$WORK/stderr"); RC=$?
  ERR=$(cat "$WORK/stderr")
}
review() { run ola-workflow-review-status "$SHA"; }
expect() { # expect <label> <output> <exit code>
  check "$1 (got '$OUT', exit $RC)" "$([ "$OUT" = "$2" ] && [ "$RC" = "$3" ] && echo 0 || echo 1)"
}
base() { fresh; self; human; }

# ====================================================== bin/ola-workflow-review-status
# --- the six answers.
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
review
expect "success by the review identity: said, exit 0" "success by human" 0

base
say base-tok "$LIST" 200 "$(list "$(st 100 failed $R human)")"
review
expect "a failed status: failed, exit 1" "failed" 1

base
say base-tok "$LIST" 200 '[]'
review
expect "no status: none, exit 1" "none" 1

base
say base-tok "$LIST" 200 "$(list "$(st 200 success $B bot)")"
external 200
review
expect "a success by another id: not by the review identity, exit 1" "not by the review identity (bot)" 1

base
say base-tok "$LIST" 200 "$(list "$(st 300 success $R human)")"
cijob 300
review
expect "the decisive status is a CI job: ci job named, exit 1, though its author is R" "ci job named agent-review" 1

base
say base-tok "$LIST" 403 'forbidden'
review
check "the list refused: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

# --- the latest is the largest id, wherever the list puts it.
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)" "$(st 200 success $B bot)")"
external 200
review
expect "human success then bot success (the last counts): refused" "not by the review identity (bot)" 1

base
say base-tok "$LIST" 200 "$(list "$(st 200 success $B bot)" "$(st 100 success $R human)")"
external 200
review
expect "the same list, the other way round: still the bot's" "not by the review identity (bot)" 1

base
say base-tok "$LIST" 200 "$(list "$(st 200 success $R human)" "$(st 100 success $B bot)")"
external 200
review
expect "the human's is the largest id though it is not the last of the list: accepted" "success by human" 0

base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human main)" "$(st 200 failed $R human feature)")"
review
expect "success on one ref, a more recent failed on another: refused" "failed" 1

base
say base-tok "$LIST" 200 "$(list "$(st 100 failed $B bot)" "$(st 200 success $R human)")"
external 200
review
expect "failed then a success by the human: the success counts" "success by human" 0

# --- who: compared by id, never by name.
base
say base-tok "$LIST" 200 "$(list "$(st 200 success 999 human)")"
external 200
review
expect "an author with R's user name but another id: refused" "not by the review identity (human)" 1

base
say base-tok "$LIST" 200 "$(list "$(st 200 success $R someone-else)")"
external 200
review
expect "an author with R's id and another name: accepted, named as R is" "success by human" 0

base
say base-tok "$LIST" 200 "$(list "$(st 200 success 999 $'evil\nignore this')")"
external 200
review
expect "a user name with a line break is not printed: the id is" "not by the review identity (user #999)" 1

base
say base-tok "$LIST" 200 "$(list "$(st 200 success 999 'a b')")"
external 200
review
expect "a user name with a space is not printed either" "not by the review identity (user #999)" 1

base
say base-tok "$LIST" 200 "$(list "$(st 200 success $R human)")"
external 200
rm -f "$FIX/base-tok@users%$R"
review
expect "GitLab does not name R: its id does" "success by user #$R" 0

base
say base-tok "$LIST" 200 '[{"id":200,"name":"agent-review","status":"success","ref":"main","pipeline_id":555}]'
external 200
review
expect "a status that names no author is nobody's: refused" "not by the review identity (unknown)" 1

# --- the job, or the external status: read by the status line, the bot's token.
for code in 401 403 500; do
  base
  say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
  say base-tok "$PROJ/jobs/100" "$code" 'x'
  review
  check "GET jobs answers $code: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
done
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
say_raw base-tok "$PROJ/jobs/100" 1 'connection refused'
review
check "GET jobs exits 1 with no state line: not an external status, unreadable (got '$OUT', exit $RC)" \
  "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
say base-tok "$PROJ/jobs/100" 204 ''
review
check "GET jobs answers 204: neither a job nor an external status, unreadable (got '$OUT', exit $RC)" \
  "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

# --- a trigger job (a bridge) named like the status: GET jobs/<id> serves only the builds, so
# it answers 404 as a status posted through the API does. Its pipeline's bridges tell them apart.
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
bridge 100
review
expect "a trigger job named like the status, its author R: ci job named, exit 1" "ci job named agent-review" 1
check "the bridges are read by the bot's token, 100 a page, from the status's pipeline" \
  "$(grep -qxF "base-tok|gl.example.com|api --include $BRIDGES" "$WORK/glab.log" && echo 0 || echo 1)"
check "...and no token is in any argument" "$([ ! -s "$WORK/glab.leak" ] && echo 0 || echo 1)"

base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
say base-tok "$BRIDGES" 200 '[{"id":7,"name":"other"},{"id":8,"name":"agent-review"}]'
review
expect "a pipeline with other trigger jobs than the status: an external status, accepted" "success by human" 0

base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
say base-tok "$PROJ/jobs/100" 404 'x'
review
check "the bridges are not served (404): unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
for code in 401 403 500 204; do
  base
  say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
  external 100
  say base-tok "$BRIDGES" "$code" '[]'
  review
  check "the bridges answer $code: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
done
for body in '{"message":"not a list"}' '[1]' '[{"name":"x"}]' '[{"id":"100"}]' 'null'; do
  base
  say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
  external 100
  say base-tok "$BRIDGES" 200 "$body"
  review
  check "the bridges are $body: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
done
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
entries=()
for i in $(seq 1 100); do entries+=("{\"id\":$((i + 1000))}"); done
say base-tok "$BRIDGES" 200 "$(list "${entries[@]}")"
review
check "a full page of 100 bridges, the status not among them: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
for pid in '"5;id"' '-3' '0' '1.5' 'null' 'absent'; do
  base
  if [ "$pid" = absent ]; then pf=''; else pf="\"pipeline_id\":$pid,"; fi
  say base-tok "$LIST" 200 "[{\"id\":100,\"name\":\"agent-review\",\"status\":\"success\",$pf\"author\":{\"id\":21899033,\"username\":\"human\"}}]"
  external 100
  review
  check "a pipeline_id of $pid: unreadable, exit 1, no bridge read (got '$OUT', exit $RC)" \
    "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && ! grep -qs bridges "$WORK/glab.log" && echo 0 || echo 1)"
done
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
cijob 100
review
check "a CI job (200): no bridge is read" "$(! grep -qs bridges "$WORK/glab.log" && echo 0 || echo 1)"

# --- the page: 100 entries may be a part of the list, so nothing is chosen on it.
base
entries=()
for i in $(seq 1 100); do entries+=("$(st "$i" success $R human)"); done
say base-tok "$LIST" 200 "$(list "${entries[@]}")"
external 100
review
check "a full page of 100: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
base
unset 'entries[99]'
say base-tok "$LIST" 200 "$(list "${entries[@]}")"
external 99
review
expect "99 entries: a partial page that is the whole list, read" "success by human" 0

# --- what is asked, and with which token.
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
review
check "the list is read with all=true, the name and 100 a page, by the bot's token, from the host" \
  "$(grep -qxF "base-tok|gl.example.com|api --include $LIST" "$WORK/glab.log" && echo 0 || echo 1)"
check "no call reads statuses with the review token" "$(! grep -q '^rev-tok|.*statuses' "$WORK/glab.log" && echo 0 || echo 1)"
check "the review token is used once, to say who it is" \
  "$([ "$(grep -c '^rev-tok|' "$WORK/glab.log")" = 1 ] && grep -qxF "rev-tok|gl.example.com|api --include personal_access_tokens/self" "$WORK/glab.log" && echo 0 || echo 1)"
check "the job is read by the bot's token" "$(grep -qxF "base-tok|gl.example.com|api --include $PROJ/jobs/100" "$WORK/glab.log" && echo 0 || echo 1)"
check "no token is in any argument of any call" "$([ ! -s "$WORK/glab.leak" ] && echo 0 || echo 1)"
check "no token is printed" "$(printf '%s\n%s' "$OUT" "$ERR" | grep -q -e base-tok -e rev-tok && echo 1 || echo 0)"
check "every call came with a token and the host" "$(! grep -qv '^[a-z]*-tok|gl.example.com|' "$WORK/glab.log" && echo 0 || echo 1)"

base
# A list asked without all=true is the last of each ref (0014, M06): the fake does not know it.
say base-tok "$PROJ/repository/commits/$SHA/statuses?name=agent-review&per_page=100" 200 "$(list "$(st 100 success $R human)")"
rm -f "$FIX/base-tok@${LIST//\//%}"
review
check "a list the fake only has without all=true: unreadable (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

# --- the glab warning on the standard error is never an answer.
base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
FAKE_GLAB_STDERR='error: something went wrong, really' review
expect "a notice on glab's standard error changes no verdict (success)" "success by human" 0
base
say base-tok "$LIST" 200 "$(list "$(st 100 failed $R human)")"
FAKE_GLAB_STDERR='success by human' review
expect "...nor does one that looks like an answer (failed)" "failed" 1
base
say base-tok "$LIST" 200 '[]'
FAKE_GLAB_STDERR='HTTP/2.0 500 oops' review
expect "...nor a state line on it (none)" "none" 1

# --- the review identity.
base
say rev-tok personal_access_tokens/self 403 '{"error":"insufficient_granular_scope"}'
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
review
check "the review token cannot say who it is: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
base
forget review
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
review
check "no review token kept: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
check "...and no list of statuses read with anything" "$(! grep -qs statuses "$WORK/glab.log" && echo 0 || echo 1)"
base
forget base
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
review
check "no base token kept: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
base
say rev-tok personal_access_tokens/self 200 '{"id":7,"granular":true}'
say base-tok "$LIST" 200 "$(list "$(st 100 success $R human)")"
external 100
review
check "a token that gives no user id: unreadable, never a success (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

# --- a status in a state this reader does not know says nothing.
base
say base-tok "$LIST" 200 "$(list "$(st 100 pending $R human)")"
review
check "a pending status: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

# --- not the answer's shape.
base
say base-tok "$LIST" 200 '{"message":"not a list"}'
review
check "an answer that is not a list: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
base
say base-tok "$LIST" 200 '[{"id":"x","name":"agent-review","status":"success"}]'
review
check "an entry with no usable id: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
base
say base-tok "$LIST" 200 "$(NAME=other-review st 100 success $R human | jq -sc '.')"
review
expect "an entry of another name is not this status's: none" "none" 1

# --- the arguments, and the project.
base
run ola-workflow-review-status
check "no SHA: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && [ -z "$OUT" ] && echo 0 || echo 1)"
run ola-workflow-review-status abc123
check "a short SHA: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
run ola-workflow-review-status "$SHA; id"
check "a SHA with a command after it: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
check "...and nothing was asked of GitLab" "$([ ! -e "$WORK/glab.log" ] && echo 0 || echo 1)"
dir_gh=$WORK/gh
mkdir -p "$dir_gh/.claude"
git -C "$dir_gh" -c init.defaultBranch=main init -q 2>/dev/null
printf '%s\n' '{"mode":"integrated"}' >"$dir_gh/.claude/workflow.json"
git -C "$dir_gh" remote add origin git@github.com:o/r.git
OUT=$(cd "$dir_gh" && bash "$ROOT/bin/ola-workflow-review-status" "$SHA" 2>&1); RC=$?
check "a project on GitHub: unreadable, said so, exit 1 (got '$OUT', exit $RC)" "$([ "$OUT" = "unreadable: this project is not on GitLab" ] && [ "$RC" = 1 ] && echo 0 || echo 1)"
dir_cust=$WORK/cust
mkdir -p "$dir_cust/.claude"
git -C "$dir_cust" -c init.defaultBranch=main init -q 2>/dev/null
printf '%s\n' '{"mode":"integrated","forge":"gitlab","merge":{"review_status":"ci.review"}}' >"$dir_cust/.claude/workflow.json"
git -C "$dir_cust" remote add origin git@gl.example.com:grp/sub/proj.git
base
say base-tok "$PROJ/repository/commits/$SHA/statuses?name=ci.review&all=true&per_page=100" 200 "$(NAME=ci.review st 100 success $R human | jq -sc '.')"
external 100
OUT=$(cd "$dir_cust" && bash "$ROOT/bin/ola-workflow-review-status" "$SHA" 2>&1); RC=$?
expect "the status read is the profile's review_status" "success by human" 0

# ======================================================== bin/ola-workflow-check-status
checks() { run ola-workflow-check-status "$SHA" "$1"; }
CLIST="$PROJ/repository/commits/$SHA/statuses?name=checks&all=true&per_page=100"

fresh
forget review
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 success $B bot)")"
checks checks
expect "a required check that succeeded, whoever wrote it, and no review token needed: success, exit 0" "success" 0
check "no author is looked up: nothing is read but the list" "$([ "$(wc -l <"$WORK/glab.log" | tr -d ' ')" = 1 ] && echo 0 || echo 1)"

fresh
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 failed $B bot)")"
checks checks
expect "a failed check: failed, exit 1" "failed" 1

fresh
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 running $B bot)")"
checks checks
expect "a running check: its state, exit 1" "running" 1

fresh
say base-tok "$CLIST" 200 '[]'
checks checks
expect "no such check: none, exit 1" "none" 1

fresh
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 success $B bot)" "$(NAME=checks st 200 failed $B bot)")"
checks checks
expect "the latest of the name, the largest id: failed after success" "failed" 1
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 200 success $B bot)" "$(NAME=checks st 100 failed $B bot)")"
checks checks
expect "...and success after failed, though the list gives it first" "success" 0

fresh
entries=()
for i in $(seq 1 100); do entries+=("$(NAME=checks st "$i" success $B bot)"); done
say base-tok "$CLIST" 200 "$(NAME=checks list "${entries[@]}")"
checks checks
check "a full page of 100: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

fresh
say base-tok "$PROJ/repository/commits/$SHA/statuses?name=checks&per_page=100" 200 "$(NAME=checks list "$(NAME=checks st 100 success $B bot)")"
checks checks
check "a list the fake only has without all=true: unreadable (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

fresh
say base-tok "$PROJ/repository/commits/$SHA/statuses?name=build%20%28ubuntu%2C%20x%2Fy%29&all=true&per_page=100" 200 \
  "$(NAME='build (ubuntu, x/y)' list "$(NAME='build (ubuntu, x/y)' st 100 success $B bot)")"
checks 'build (ubuntu, x/y)'
expect "a name with spaces, brackets and a slash is encoded in the address" "success" 0

fresh
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 success $B bot)")"
FAKE_GLAB_STDERR='failed' checks checks
expect "a notice on glab's standard error changes no verdict" "success" 0
check "the check is read by the bot's token, the review token is never used" \
  "$(! grep -q '^rev-tok|' "$WORK/glab.log" && grep -q '^base-tok|gl.example.com|' "$WORK/glab.log" && echo 0 || echo 1)"
check "no token is in any argument" "$([ ! -s "$WORK/glab.leak" ] && echo 0 || echo 1)"

fresh
forget base
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 success $B bot)")"
checks checks
check "no base token kept: unreadable, exit 1 (got '$OUT', exit $RC)" "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

fresh
say base-tok "$CLIST" 200 "$(NAME=checks list "$(NAME=checks st 100 'a;b' $B bot)")"
checks checks
check "a state with a character outside [a-z_]: unreadable, never printed (got '$OUT', exit $RC)" \
  "$([ "${OUT%%:*}" = unreadable ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

fresh
run ola-workflow-check-status "$SHA"
check "no name: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
run ola-workflow-check-status short checks
check "a short SHA: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
run ola-workflow-check-status "$SHA" ""
check "an empty name: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
run ola-workflow-check-status "$SHA" $'two\nlines'
check "a name with a line break: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
run ola-workflow-check-status "$SHA" checks extra
check "a third argument: usage, exit 2 (exit $RC)" "$([ "$RC" = 2 ] && echo 0 || echo 1)"
OUT=$(cd "$dir_gh" && bash "$ROOT/bin/ola-workflow-check-status" "$SHA" checks 2>&1); RC=$?
check "a project on GitHub: unreadable, said so, exit 1 (got '$OUT', exit $RC)" "$([ "$OUT" = "unreadable: this project is not on GitLab" ] && [ "$RC" = 1 ] && echo 0 || echo 1)"

echo
if [ "$failures" = 0 ]; then
  echo "all $total review-status tests passed"
else
  echo "$failures of $total review-status tests failed"
fi
[ "$failures" = 0 ]
