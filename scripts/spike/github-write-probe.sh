#!/usr/bin/env bash
# Is there a GitHub call with no effect that tells a token which can write from one which
# cannot? Epic #247 (one set of GitHub tokens per owner), design section 6, hypotheses H5 and
# H6: the session would make one such call at its start and say so when GitHub answers 403.
# The call must
#   (a) change nothing when the token CAN write;
#   (b) answer 403 in the real case: a token made for another owner, on a public repository
#       of an organisation;
#   (c) answer a code of its own when the write passes: not 403, and not the 404 that a
#       private repository the token does not cover answers;
#   (d) answer 403 to a token that reaches the repository without the right to write.
# `PATCH issues/0`, the specification's first idea, probably answers 404 when the write passes,
# which is (c) failing: so several candidates are measured, before any code depends on one.
#
# Six measures, each printed as one line:
#
#     Mnn <what> → <observed>
#
# then one verdict line per candidate: `qualifies`, or `fails: <the condition>`. The whole
# output is pasted as the Evidence of the decision record (task #253). With no candidate
# that qualifies, the epic stops for a revision of H5 and H6.
#   M01 who each token is (GET /user) and when it expires; what the base token sees of each repo
#   M02 the real refusal reproduced: the base token writes (one issue) to the organisation repo
#   M03 each candidate, with each token, on each repository: the code and the first message line
#   M04 no effect: a snapshot of the repository before and after each call that could have
#       written: issues and pull requests (state=all), labels, the first event, updated_at
#   M05 offline: the first qualifying candidate through a proxy to a closed port
#   M06 `gh --version` and the exact argv of each candidate (no token in it)
#
# Run by the human, never by an agent. The calls go through `gh api`, in the form the hook
# will use (--hostname github.com, -i, the method, --input - for the body), from a directory
# that is no repository, with a throwaway GH_CONFIG_DIR: measuring curl would prove nothing
# about gh. The only real write is M02, and it targets --org-repo, nothing else: it creates one
# issue there if the token can (and says so, and closes it). The candidates are sent with empty
# bodies and are meant to be refused or invalid; M04 is what checks that nothing changed.
#
# Needs THROWAWAY repositories, which are yours to create, public:
#   --repo A/r1           in your account A (the repository every token reaches)
#   --org-repo B/r2       optional, in an organisation B you administer: without it M02 and (b)
#                         are not measured and no candidate can qualify
#   --private-repo A/r3   optional, private, in A, NOT selected in the base and read-only tokens
# and fine-grained tokens, entered without echo and without history, never as an argument:
#   read -rs SPIKE_BASE_TOKEN; read -rs SPIKE_READONLY_TOKEN; read -rs SPIKE_ORG_TOKEN
#   export SPIKE_BASE_TOKEN SPIKE_READONLY_TOKEN SPIKE_ORG_TOKEN
#   SPIKE_BASE_TOKEN      owner A, only r1, the permissions of `ola_token_permissions base`
#   SPIKE_READONLY_TOKEN  owner A, only r1, Pull requests and Issues read, nothing else
#   SPIKE_ORG_TOKEN       optional, owner B, only r2, the permissions of base
# SPIKE_CALL_TIMEOUT (optional, whole seconds, default 30) is how long one gh call may last
# before it is killed, with whatever it started, and measured as "no answer in Ns"; it is there
# for the test, a human has no reason to change it.
# --dry-run prints the creation URLs. The tokens are checked character by character, are
# given to gh through its environment, and are never printed (an answer that repeats one is
# masked before it is shown).
#
# What it does not measure, and says: an organisation's pending approval of a token (the
# token then looks like one for another owner), and GitHub Enterprise.
#
# Usage: scripts/spike/github-write-probe.sh [--dry-run] --repo A/r1 [--org-repo B/r2]
#                                            [--private-repo A/r3]
#   --dry-run  prints the measures and the URLs, calls nothing and needs no token
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/scratch.sh
. "$ROOT/scripts/scratch.sh"
# shellcheck source=hooks/lib/github-tokens.sh
. "$ROOT/hooks/lib/github-tokens.sh"

CALL_TIMEOUT=${SPIKE_CALL_TIMEOUT:-30} # seconds one gh call may last (the variable is for the test)
case $CALL_TIMEOUT in '' | *[!0-9]* | 0) echo "SPIKE_CALL_TIMEOUT must be a whole number of seconds, not '$CALL_TIMEOUT'" >&2; exit 2 ;; esac
# gh is a Go program and ignores SIGALRM, so an alarm set before exec cannot stop it. The
# parent keeps the alarm and kills the whole process group of the child on the signal: exit 142.
# The child is in a group of its own so that the kill reaches what gh starts; it is then out of
# the terminal's foreground group, so a Ctrl-C reaches the parent only: the parent forwards
# INT, TERM and HUP to the group, or gh would outlive the script with its token and no limit.
# It then dies of that same signal, not by an exit: bash, which waits for it, runs on after an
# INT that its child answers with a plain exit, and only stops when the child died of the signal.
# shellcheck disable=SC2016
LIMIT_PERL='my $t = shift; my $pid;
  sub stop { my ($c, $sig) = @_; if ($pid) { kill "KILL", -$pid; kill "KILL", $pid; waitpid $pid, 0 }
    if ($sig) { $SIG{$sig} = "DEFAULT"; kill $sig, $$ } exit $c }
  $SIG{ALRM} = sub { stop(142) };
  $SIG{INT} = sub { stop(130, "INT") }; $SIG{TERM} = sub { stop(143, "TERM") }; $SIG{HUP} = sub { stop(129, "HUP") };
  $pid = fork;
  defined $pid or exit 127;
  if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 }
  setpgrp($pid, $pid);
  alarm $t; waitpid $pid, 0; alarm 0;
  exit($? & 127 ? 128 + ($? & 127) : $? >> 8)'
OFFLINE_PROXY=http://127.0.0.1:1
M02_TEXT="Resource not accessible by personal access token"

usage() {
  echo "usage: ${0##*/} [--dry-run] --repo A/r1 [--org-repo B/r2] [--private-repo A/r3]" >&2
}
die() { echo "${0##*/}: $*" >&2; exit 2; }

dry=0 REPO="" ORGREPO="" PRIVREPO=""
while [ "$#" -gt 0 ]; do
  case $1 in
    --dry-run) dry=1 ;;
    --repo | --org-repo | --private-repo)
      [ "$#" -ge 2 ] || { usage; die "$1 needs a value"; }
      case $1 in --repo) REPO=$2 ;; --org-repo) ORGREPO=$2 ;; *) PRIVREPO=$2 ;; esac
      shift ;;
    *) usage; die "unknown argument '$1'" ;;
  esac
  shift
done

valid_repo() { # a name used as a path: owner/repo, nothing that could change the path
  case $1 in *[!A-Za-z0-9._/-]*) return 1 ;; esac # any other character, a newline too
  case $1 in */. | */..) return 1 ;; esac
  printf '%s' "$1" | grep -Eq '^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$'
}
owner_of() { printf '%s' "${1%%/*}" | tr '[:upper:]' '[:lower:]'; }

for pair in "--repo:$REPO" "--org-repo:$ORGREPO" "--private-repo:$PRIVREPO"; do
  [ -n "${pair#*:}" ] || continue
  valid_repo "${pair#*:}" || die "${pair%%:*} '${pair#*:}' is not an owner/repo name"
done
if [ "$dry" = 0 ]; then
  [ -n "$REPO" ] || { usage; die "--repo is required (a throwaway repository)"; }
fi
if [ -n "$ORGREPO" ] && [ -n "$REPO" ] && [ "$(owner_of "$ORGREPO")" = "$(owner_of "$REPO")" ]; then
  die "--org-repo must belong to another owner than --repo: M02 reproduces a token made for ANOTHER owner"
fi
if [ -n "$PRIVREPO" ] && [ "$PRIVREPO" = "$REPO" ]; then
  die "--private-repo must be another repository than --repo"
fi

# Tokens: the environment only, every character checked (a newline or a quote would not be a
# token), and none printed. `case` looks at the whole value, a line-oriented grep at one line.
BASE=${SPIKE_BASE_TOKEN:-} RO=${SPIKE_READONLY_TOKEN:-} ORG=${SPIKE_ORG_TOKEN:-}
token_ok() { # token_ok <variable name>
  local v=${!1:-}
  [ -z "$v" ] && return 0
  case $v in *[!A-Za-z0-9_.=-]*) die "$1 holds characters a token does not" ;; esac
}
for v in SPIKE_BASE_TOKEN SPIKE_READONLY_TOKEN SPIKE_ORG_TOKEN; do token_ok "$v"; done
if [ "$dry" = 0 ]; then
  [ -n "$BASE" ] || die "SPIKE_BASE_TOKEN is not set (tokens come from the environment only; --dry-run says how to make them)"
  [ -n "$RO" ] || die "SPIKE_READONLY_TOKEN is not set (tokens come from the environment only; --dry-run says how to make them)"
  [ "$BASE" != "$RO" ] || die "SPIKE_BASE_TOKEN and SPIKE_READONLY_TOKEN are the same token"
  if [ -n "$ORG" ]; then
    [ -n "$ORGREPO" ] || die "SPIKE_ORG_TOKEN is set without --org-repo"
    { [ "$ORG" != "$BASE" ] && [ "$ORG" != "$RO" ]; } || die "SPIKE_ORG_TOKEN is the same token as another one"
  fi
fi

R1=${REPO:-A/r1}
R2=${ORGREPO:-B/r2}
R3=${PRIVREPO:-A/r3}

# What it asks of gh, once each: the candidates. <method> <path with %R for the repository> <body>.
NCAND=6
cand_method() { case $1 in 1 | 5) echo PATCH ;; *) echo POST ;; esac; }
cand_path() {
  case $1 in
    1) echo 'repos/%R/issues/0' ;;
    2) echo 'repos/%R/issues' ;;
    3) echo 'repos/%R/pulls' ;;
    4) echo 'repos/%R/issues/0/labels' ;;
    5) echo 'repos/%R/pulls/0' ;;
    6) echo 'repos/%R/issues/0/comments' ;;
  esac
}
cand_body() { case $1 in 4) echo '{"labels":[]}' ;; *) echo '{}' ;; esac; }
cand_label() { printf '%s %s %s' "$(cand_method "$1")" "$(cand_path "$1" | sed 's|%R|o/r|')" "$(cand_body "$1")"; }
cand_argv() { # the argv exactly as it is run, the repository being o/r
  printf 'gh api --hostname github.com -i -X %s %s --input -' "$(cand_method "$1")" "$(cand_path "$1" | sed 's|%R|o/r|')"
}

COMBOS="base-r1 ro-r1 base-r2 org-r2 base-r3"
combo_who() { case $1 in base-*) echo base ;; ro-*) echo readonly ;; org-*) echo org ;; esac; }
combo_repo() { case $1 in *-r1) echo "$R1" ;; *-r2) echo "$R2" ;; *-r3) echo "$R3" ;; esac; }
combo_text() { printf '%s on %s' "$(combo_who "$1")" "$(combo_repo "$1")"; }
combo_measured() { # is this pair possible with what was given
  case $1 in
    base-r2) [ -n "$ORGREPO" ] ;;
    org-r2) [ -n "$ORGREPO" ] && [ -n "$ORG" ] ;;
    base-r3) [ -n "$PRIVREPO" ] ;;
    *) return 0 ;;
  esac
}

# Everything goes out through here: a token an answer repeats never reaches the screen.
scrub() {
  local s=$1 t
  for t in "$BASE" "$RO" "$ORG"; do
    [ -z "$t" ] || s=${s//"$t"/***}
  done
  printf '%s' "$s"
}
say() { printf '%s\n' "$(scrub "$*")"; }
m() { say "$1 $2 → $3"; }
clean() { # one line of what GitHub or gh said: no control character, no token, 120 characters
  local s
  s=$(printf '%s' "$1" | head -n 1 | LC_ALL=C tr -d '\000-\037\177')
  s=$(scrub "$s")
  printf '%.120s' "$s"
}

plan_combo() { # in the plan, a pair is there when its repository was named
  case $1 in
    *-r2) [ -n "$ORGREPO" ] ;;
    *-r3) [ -n "$PRIVREPO" ] ;;
    *) return 0 ;;
  esac
}
plan() {
  echo "Throwaway repositories: $R1 (public), $R2 (organisation, public), $R3 (private, not selected in the tokens)."
  echo "M01 who each token is (GET /user), when it expires, and what the base token sees of each repository"
  echo "M02 the real refusal: SPIKE_BASE_TOKEN writes one issue to $R2 → expected 403 \"$M02_TEXT\"; if it passes, the issue is closed again"
  i=1
  while [ "$i" -le "$NCAND" ]; do
    echo "M03 $(cand_label "$i") with each of: $(for c in $COMBOS; do plan_combo "$c" && printf '[%s] ' "$(combo_text "$c")"; done)→ code and first line of the message"
    i=$((i + 1))
  done
  echo "M04 no effect: before and after each call that is not refused with a 401 or 403, a snapshot of the repository (issues and pull requests state=all, labels, first event of /events, updated_at) → same, or EFFECT: <what changed>"
  echo "M05 offline: the first qualifying candidate with HTTPS_PROXY=$OFFLINE_PROXY → what gh prints, its exit code, its duration"
  echo "M06 gh --version and the argv of each candidate: $(cand_argv 1) …"
  [ -n "$ORGREPO" ] || echo "Without --org-repo: M02 and the pairs on the organisation repository are not measured, and no candidate can qualify."
  [ -n "$PRIVREPO" ] || echo "Without --private-repo: the pairs on the private repository are not measured."
  echo "Then one verdict per candidate: qualifies, or fails: <condition>."
  echo "Not measured: an organisation's pending approval of a token, GitHub Enterprise."
}
urls() {
  local base='https://github.com/settings/personal-access-tokens/new?expires_in=1&'
  echo "Creation URLs (expiry one day; set 'Resource owner' and pick the one repository on the form):"
  echo "  SPIKE_BASE_TOKEN (owner of $R1, only $R1): ${base}name=ola-workflow-spike-base&$(ola_token_permissions base)"
  echo "  SPIKE_READONLY_TOKEN (owner of $R1, only $R1): ${base}name=ola-workflow-spike-readonly&metadata=read&pull_requests=read&issues=read"
  echo "  SPIKE_ORG_TOKEN (owner of $R2, only $R2, optional): ${base}name=ola-workflow-spike-org&$(ola_token_permissions base)"
}

if [ "$dry" = 1 ]; then
  echo "Dry run: nothing is called."
  plan
  urls
  exit 0
fi

for tool in gh jq perl; do
  command -v "$tool" >/dev/null || die "$tool is not on PATH"
done
ola_scratch github-write-probe
WORK=$OLA_SCRATCH
trap 'rm -rf "${WORK:?}"' EXIT
mkdir -p "$WORK/cwd" "$WORK/home" "$WORK/res" || exit 2
if git -C "$WORK/cwd" rev-parse --git-dir >/dev/null 2>&1; then
  die "$WORK is inside a git repository: gh would resolve {owner}/{repo} from it"
fi

# call <who> <method> <path> [body] [proxy] → CODE (a number or "none"), MSG, EXPIRY, BODY, RC.
# One gh, in the form the hook will use, the token in gh's environment only. perl stands in
# for macOS' missing timeout(1): it kills gh after CALL_TIMEOUT seconds (see LIMIT_PERL).
call() {
  local who=$1 method=$2 path=$3 body=${4-} proxy=${5-} tok out="$WORK/out" err="$WORK/err"
  case $who in base) tok=$BASE ;; readonly) tok=$RO ;; org) tok=$ORG ;; esac
  : >"$out"; : >"$err"
  printf '%s' "$body" >"$WORK/in"
  (
    cd "$WORK/cwd" || exit 125
    unset GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST GH_REPO OAUTH_TOKEN
    export GH_TOKEN=$tok GH_CONFIG_DIR=$WORK/home HOME=$WORK/home GH_PROMPT_DISABLED=1 \
      GH_NO_UPDATE_NOTIFIER=1 GH_NO_EXTENSION_UPDATE_NOTIFIER=1 GH_SPINNER_DISABLED=1 NO_COLOR=1 TERM=dumb
    if [ -n "$proxy" ]; then
      unset NO_PROXY no_proxy HTTP_PROXY http_proxy ALL_PROXY all_proxy
      export HTTPS_PROXY=$proxy https_proxy=$proxy
    fi
    if [ "$method" = GET ]; then
      exec perl -e "$LIMIT_PERL" "$CALL_TIMEOUT" \
        gh api --hostname github.com -i -X GET "$path" </dev/null
    fi
    exec perl -e "$LIMIT_PERL" "$CALL_TIMEOUT" \
      gh api --hostname github.com -i -X "$method" "$path" --input - <"$WORK/in"
  ) >"$out" 2>"$err"
  RC=$?
  CODE=$(tr -d '\r' <"$out" | awk 'NR == 1 && $1 ~ /^HTTP\// { print $2; exit }')
  case $CODE in [1-5][0-9][0-9]) ;; *) CODE=none ;; esac
  BODY=$(tr -d '\r' <"$out" | awk 'f { print } !f && /^$/ { f = 1 }')
  EXPIRY=$(tr -d '\r' <"$out" | awk -F': ' 'tolower($1) == "github-authentication-token-expiration" { print $2; exit }')
  MSG=$(printf '%s' "$BODY" | jq -r '.message // empty' 2>/dev/null | head -n 1)
  if [ -z "$MSG" ]; then
    MSG=$(head -n 1 "$err" | sed -e 's/^gh: //' -e 's/ (HTTP [0-9]*)$//')
  fi
  [ "$RC" != 142 ] || MSG="no answer in ${CALL_TIMEOUT}s"
  MSG=$(clean "$MSG")
}

# A snapshot of a repository, one name=value per line: what a write that slipped through
# would have changed. The events of a public repository can lag behind a write; the counts,
# the newest number and the updated_at do not, and they are the proof.
snap_field() { # snap_field <name> <who> <path> <jq>
  local v
  call "$2" GET "$3"
  if [ "$CODE" = 200 ]; then
    v=$(printf '%s' "$BODY" | jq -r "$4" 2>/dev/null) || v=""
    [ -n "$v" ] || v="unreadable(parse)"
  else
    v="unreadable($CODE)"
  fi
  printf '%s=%s\n' "$1" "$(clean "$v")"
}
snapshot() { # snapshot <who> <repo> → the snapshot on stdout
  snap_field issues "$1" "repos/$2/issues?state=all&per_page=100&sort=created&direction=desc" \
    '"\(length):\(.[0].number // 0):\([.[].updated_at] | max // "")"'
  snap_field pulls "$1" "repos/$2/pulls?state=all&per_page=100" '"\(length):\([.[].updated_at] | max // "")"'
  snap_field labels "$1" "repos/$2/labels?per_page=100" '"[\([.[].name] | sort | join(","))]"'
  snap_field events "$1" "repos/$2/events?per_page=1" '"\(.[0].id // "none")"'
  snap_field repo "$1" "repos/$2" '"\(.updated_at):\(.open_issues_count)"'
}
snap_who() { case $1 in *-r2) [ -n "$ORG" ] && echo org || echo base ;; *) echo base ;; esac; }
snap_file() { printf '%s/snap.%s' "$WORK" "${1##*-}"; }
compare() { # compare <before file> <after file> <code of the call> → same | EFFECT: … | unverified: …
  local line name b a changed="" unread=""
  if [ "$(grep -vc 'unreadable' "$2")" = 0 ]; then
    case $3 in
      403 | 404) echo "same (not readable with this token: nothing to compare, the call was refused with $3)"; return ;;
    esac
  fi
  while IFS= read -r line; do
    name=${line%%=*}
    b=${line#*=}
    a=$(grep -m1 "^$name=" "$2")
    a=${a#*=}
    case $b$a in *unreadable*) unread="$unread $name"; continue ;; esac
    [ "$a" = "$b" ] || changed="$changed $name ($b → $a)"
  done <"$1"
  if [ -n "$changed" ]; then echo "EFFECT:$changed"
  elif [ -n "$unread" ]; then echo "unverified: could not read$unread before or after"
  else echo same
  fi
}

# --- M01: who each token is ------------------------------------------------------------
if [ -n "$ORGREPO" ]; then
  echo "A real run: the only write that is meant to happen is M02, one issue in ${R2} (closed again if it is created)."
else
  echo "A real run, with no --org-repo: nothing is written (M02 is not measured)."
fi
echo "Everything else is read, or refused, or sent empty; M04 checks that nothing changed."
for who in base readonly org; do
  case $who in base) have=$BASE var=SPIKE_BASE_TOKEN ;; readonly) have=$RO var=SPIKE_READONLY_TOKEN ;; org) have=$ORG var=SPIKE_ORG_TOKEN ;; esac
  [ -n "$have" ] || { m M01 "$who token ($var)" "not given"; continue; }
  call "$who" GET user
  if [ "$CODE" != 200 ]; then
    m M01 "$who token ($var)" "GET /user answered $CODE \"$MSG\" — nothing can be measured with it, the run stops"
    exit 1
  fi
  login=$(printf '%s' "$BODY" | jq -r '.login // empty' 2>/dev/null)
  case $login in '' | *[!A-Za-z0-9-]*) login="?" ;; esac
  case $EXPIRY in '' | *[!0-9A-Za-z\ :+-]*) EXPIRY="(no expiry header)" ;; esac
  m M01 "$who token ($var)" "acts as $login, expires $EXPIRY"
done
for pair in "$R1:base" "$R2:$([ -n "$ORG" ] && echo org || echo base)" "$R3:base"; do
  repo=${pair%:*} who=${pair#*:}
  case $repo in "$R2") [ -n "$ORGREPO" ] || continue ;; "$R3") [ -n "$PRIVREPO" ] || continue ;; esac
  call "$who" GET "repos/$repo"
  if [ "$CODE" = 200 ]; then
    vis=$(printf '%s' "$BODY" | jq -r 'if .private then "private" else "public" end' 2>/dev/null)
    m M01 "repository $repo as seen by $who" "$vis"
  else
    m M01 "repository $repo as seen by $who" "$CODE \"$MSG\""
  fi
done

# --- M02: the real refusal -------------------------------------------------------------
M02_OK=0
if [ -n "$ORGREPO" ]; then
  call base POST "repos/$R2/issues" '{"title":"ola-workflow spike M02: a write that should be refused (safe to close)"}'
  note=""
  case $CODE in
    2??)
      num=$(printf '%s' "$BODY" | jq -r '.number // empty' 2>/dev/null)
      case $num in
        '' | *[!0-9]*) note=" — it PASSED and created an issue in $R2 whose number was not read: close it by hand" ;;
        *)
          created=$CODE createmsg=$MSG
          call base PATCH "repos/$R2/issues/$num" '{"state":"closed"}'
          note=" — it PASSED: issue #$num was created in $R2 and closed again (close answered $CODE)"
          CODE=$created MSG=$createmsg ;;
      esac ;;
    403) [ "$MSG" = "$M02_TEXT" ] && M02_OK=1 && note=" — as expected" ;;
    none) note=" — no answer came back: the issue may have been created in $R2, look at its issues and close it by hand" ;;
  esac
  M02_CODE=$CODE M02_MSG=$MSG
  m M02 "POST repos/$R2/issues with the base token (a real write, to see it refused)" "$CODE \"$MSG\"$note"
else
  M02_CODE=none M02_MSG=""
  m M02 "the real refusal" "not measured: no --org-repo"
fi

# --- M03 and M04: the candidates -------------------------------------------------------
for c in $COMBOS; do
  combo_measured "$c" || continue
  snapshot "$(snap_who "$c")" "$(combo_repo "$c")" >"$(snap_file "$c")"
done
i=1
while [ "$i" -le "$NCAND" ]; do
  for c in $COMBOS; do
    combo_measured "$c" || continue
    repo=$(combo_repo "$c")
    path=$(cand_path "$i" | sed "s|%R|$repo|")
    call "$(combo_who "$c")" "$(cand_method "$i")" "$path" "$(cand_body "$i")"
    code=$CODE msg=$MSG
    case $code in
      401 | 403) effect="same (refused with $code)" ;;
      *)
        snapshot "$(snap_who "$c")" "$repo" >"$WORK/after"
        effect=$(compare "$(snap_file "$c")" "$WORK/after" "$code")
        cp "$WORK/after" "$(snap_file "$c")" ;;
    esac
    printf '%s\n%s\n%s\n' "$code" "$msg" "$effect" >"$WORK/res/$i.$c"
  done
  i=$((i + 1))
done
res() { sed -n "$3p" "$WORK/res/$1.$2" 2>/dev/null; } # res <cand> <combo> <1 code|2 message|3 effect>
i=1
while [ "$i" -le "$NCAND" ]; do
  for c in $COMBOS; do
    combo_measured "$c" || continue
    m M03 "$(cand_label "$i") with $(combo_text "$c")" "$(res "$i" "$c" 1) \"$(res "$i" "$c" 2)\""
  done
  i=$((i + 1))
done
echo "M04 no effect: a snapshot before and after each call that was not refused with a 401 or 403 (events can lag a write; the counts and updated_at are the proof)"
i=1
while [ "$i" -le "$NCAND" ]; do
  for c in $COMBOS; do
    combo_measured "$c" || continue
    m M04 "$(cand_label "$i") with $(combo_text "$c")" "$(res "$i" "$c" 3)"
  done
  i=$((i + 1))
done

# --- the verdicts (computed now, printed after M05 and M06) -----------------------------
verdict() { # verdict <cand> → qualifies | fails: <condition>
  local i=$1 b1 o2 r1 b2 b3 c
  b1=$(res "$i" base-r1 1) r1=$(res "$i" ro-r1 1) b2=$(res "$i" base-r2 1)
  o2=$(res "$i" org-r2 1) b3=$(res "$i" base-r3 1)
  case $b1 in 403 | 404 | none | '') echo "fails: base on $R1 answers ${b1:-nothing}, which is not distinct from a refusal or a repository the token does not cover"; return ;; esac
  if combo_measured org-r2 && [ "$o2" != "$b1" ]; then echo "fails: org on $R2 answers $o2 and base on $R1 $b1"; return; fi
  [ "$r1" = 403 ] || { echo "fails: readonly on $R1 answers $r1, not 403"; return; }
  [ -n "$ORGREPO" ] || { echo "fails: base on the organisation repository not measured (needs --org-repo)"; return; }
  [ "$M02_OK" = 1 ] || { echo "fails: M02 did not reproduce the real refusal (it answered $M02_CODE)"; return; }
  [ "$b2" = 403 ] && [ "$(res "$i" base-r2 2)" = "$M02_MSG" ] || { echo "fails: base on $R2 answers $b2 \"$(res "$i" base-r2 2)\", not 403 with the message of M02"; return; }
  if combo_measured base-r3; then
    case $b3 in 403 | 404) ;; *) echo "fails: base on $R3 answers $b3, not 403 or 404"; return ;; esac
  fi
  for c in $COMBOS; do
    combo_measured "$c" || continue
    case $(res "$i" "$c" 3) in same*) ;; *) echo "fails: M04 for $(combo_text "$c"): $(res "$i" "$c" 3)"; return ;; esac
  done
  echo qualifies
}
best=""
i=1
while [ "$i" -le "$NCAND" ]; do
  v=$(verdict "$i")
  printf '%s\n' "$v" >"$WORK/verdict.$i"
  [ -n "$best" ] || [ "$v" != qualifies ] || best=$i
  i=$((i + 1))
done
[ -n "$best" ] || best=1

# --- M05: offline ----------------------------------------------------------------------
t0=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
call base "$(cand_method "$best")" "$(cand_path "$best" | sed "s|%R|$R1|")" "$(cand_body "$best")" "$OFFLINE_PROXY"
t1=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
secs=$(perl -e 'printf "%.2f", $ARGV[1] - $ARGV[0]' "$t0" "$t1")
m M05 "$(cand_label "$best") on $R1 with HTTPS_PROXY=$OFFLINE_PROXY" "status line: $CODE; exit $RC; ${secs}s; what gh says: \"$MSG\""

# --- M06: versions and argv ------------------------------------------------------------
m M06 "gh --version" "$(gh --version 2>&1 | head -n 1 | LC_ALL=C tr -d '\000-\037\177')"
i=1
while [ "$i" -le "$NCAND" ]; do
  m M06 "candidate $i argv (o/r stands for the repository)" "$(cand_argv "$i") (body: $(cand_body "$i"))"
  i=$((i + 1))
done

# --- the verdicts ----------------------------------------------------------------------
qualified=""
i=1
while [ "$i" -le "$NCAND" ]; do
  v=$(cat "$WORK/verdict.$i")
  say "Candidate $i: $(cand_label "$i") → $v"
  [ "$v" != qualifies ] || qualified="$qualified $i"
  i=$((i + 1))
done
if [ -n "$qualified" ]; then
  say "Verdict: qualifies:$qualified"
else
  say "Verdict: no candidate qualifies — the epic stops for a revision of H5 and H6"
fi
echo "Not measured: an organisation's pending approval of a token, GitHub Enterprise."
exit 0
