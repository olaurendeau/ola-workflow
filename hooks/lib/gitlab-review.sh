# shellcheck shell=bash
# Reading a commit status on GitLab, and who wrote it. Sourced, never run.
#
# bin/ola-workflow-review-status says whether the review status of a SHA was written by the
# review identity; bin/ola-workflow-check-status says what state a required check is in.
# Both are the same read of the same list, and what they need to trust is the same: the
# decisive status is the one with the largest id among the statuses of that name, read from
# the whole history of the SHA, from a list that is known to be complete.
#
# The tokens. The agents' bot (the `base` token, hooks/lib/gitlab-tokens.sh) reads everything.
# The review token (the human's fine-grained token, which writes the status) is used once, to
# ask GitLab who it is: nothing else is read with it, and no list of statuses is ever asked of
# it. Both go to glab in its environment (ola_gitlab_get), never in an argument.
#
# What each answer rests on (0014, 0015):
#   - `all=true` on the list. Without it GitLab gives the last status of each reference, or a
#     single one, and "the largest id" would not be the last posted.
#   - A page of 100 is a page that may have more behind it, and nothing is chosen on it.
#   - The author is `author.id`, compared with the review identity's `user_id`. A name is
#     only for the messages, and only a plain one is printed: it comes from GitLab, and a
#     display name with a sentence in it would be read by an agent as an instruction.
#   - A CI job named like the review status writes a status of that name whose author is
#     whoever pushed. `GET jobs/<id of the status>` is 200 for a job and 404 for a status
#     posted through the API (M16): a 200 is no review, and anything else but a 404 is no
#     answer. The result is read from glab's exit code and from the state line `--include`
#     prints, never from its standard error, which carries a notice on every call.
#   - A trigger job (a bridge) is listed with the statuses and written by whoever pushed, but
#     the Jobs API does not serve it: `GET jobs/<id>` is a 404 for it as for a status posted
#     through the API. So a 404 is read no further than this: the bridges of the status's own
#     pipeline (`GET pipelines/<pipeline_id>/bridges`, a page of 100) are listed, and the
#     status is external only if its id is not among them. A pipeline_id that is not a plain
#     number, a bridges list that cannot be read, is not a list of a pipeline, or may have more
#     behind it, is no answer.
#
# Every function prints one line and returns 0 when the answer is a good one; a line that
# starts with `unreadable: ` says the question could not be answered, and is never an
# approval: callers refuse on it.

# shellcheck source=hooks/lib/profile.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/profile.sh"
# shellcheck source=hooks/lib/gitlab-tokens.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/gitlab-tokens.sh"

# The page the list is asked for. A list of this many entries may be a part of the whole.
OLA_REVIEW_PAGE=100

# ola_gitlab_review_project <dir> → <host>/<path> of the project, when it is a GitLab project
# whose remote is known. On failure, 1 and the `unreadable: …` line.
ola_gitlab_review_project() {
  local id
  [ "$(ola_profile_get forge "${1:-$PWD}" "" github 2>/dev/null)" = gitlab ] || {
    echo "unreadable: this project is not on GitLab"
    return 1
  }
  id=$(ola_gitlab_id "${1:-$PWD}") || { echo "unreadable: this project has no remote to read a GitLab host from"; return 1; }
  ola_gitlab_project_path "$id" >/dev/null || { echo "unreadable: the project path is not one this command will put in an address"; return 1; }
  printf '%s' "$id"
}

# ola_gitlab_plain_name <text> → 0 when it is a user name GitLab can have given, and one that
# is safe to print.
ola_gitlab_plain_name() {
  case $1 in
    ''|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
}

# ola_gitlab_status_latest <host/path> <SHA> <name> → the decisive status of that name, as
# `<id> <state> <author id> <author user name> <pipeline id>` (`-` for what GitLab did not say or
# said in a way that is not printed), or `none`; or 1 and `unreadable: …`.
ola_gitlab_status_latest() {
  local id=$1 sha=$2 name=$3 enc token query line row sid state aid user pid
  enc=$(ola_gitlab_project_path "$id") || { echo "unreadable: the project path is not one this command will put in an address"; return 1; }
  token=$(ola_gitlab_token_read base "$id") || { echo "unreadable: there is no base token in the keychain for this project"; return 1; }
  query=$(jq -rn --arg n "$name" '$n | @uri') || { echo "unreadable: jq could not encode the name"; return 1; }
  line=$(ola_gitlab_get "${id%%/*}" "$token" \
    "projects/$enc/repository/commits/$sha/statuses?name=$query&all=true&per_page=$OLA_REVIEW_PAGE") || {
    echo "unreadable: GitLab answered ${line%% *} to the list of statuses"
    return 1
  }
  row=$(jq -r --arg n "$name" --argjson page "$OLA_REVIEW_PAGE" '
    if type != "array" then "bad\tthe list of statuses is not a list"
    elif length >= $page then "bad\tthe list of statuses is a full page, which may not be the whole list"
    else
      [.[] | select(type == "object" and .name == $n)] as $m
      | if ($m | length) == 0 then "none"
        elif ($m | map(.id | type == "number" and . == floor and . > 0) | all) | not then "bad\ta status has no usable id"
        else
          ($m | max_by(.id)) as $s
          | ["ok", ($s.id | tostring), (($s.status // "-") | tostring),
             (($s.author.id // "-") | tostring), (($s.author.username // "-") | tostring),
             ($s.pipeline_id | if type == "number" and . == floor and . > 0 then tostring else "-" end)] | @tsv
        end
    end' <<<"${line#* }" 2>/dev/null) || { echo "unreadable: the list of statuses is not readable"; return 1; }
  case $row in
    none) echo none; return 0 ;;
    bad*) echo "unreadable: ${row#bad$'\t'}"; return 1 ;;
    ok*) ;;
    *) echo "unreadable: the list of statuses is not readable"; return 1 ;;
  esac
  IFS=$'\t' read -r _ sid state aid user pid <<<"$row"
  case $state in ''|*[!a-z_]*) echo "unreadable: a status is in a state that is not a word"; return 1 ;; esac
  case $aid in ''|-) aid=- ;; *[!0-9]*) aid=- ;; esac
  ola_gitlab_plain_name "$user" || user=-
  case $pid in ''|*[!0-9]*) pid=- ;; esac
  printf '%s %s %s %s %s\n' "$sid" "$state" "$aid" "$user" "$pid"
}

# ola_gitlab_status_origin <host/path> <status id> <pipeline id or -> → `job` (a CI job of that
# id exists, a trigger job included) or `external` (neither: the status was posted through the
# API); or 1 and `unreadable: …`.
ola_gitlab_status_origin() {
  local id=$1 sid=$2 pid=$3 enc token line rc listed
  enc=$(ola_gitlab_project_path "$id") || { echo "unreadable: the project path is not one this command will put in an address"; return 1; }
  token=$(ola_gitlab_token_read base "$id") || { echo "unreadable: there is no base token in the keychain for this project"; return 1; }
  line=$(ola_gitlab_get "${id%%/*}" "$token" "projects/$enc/jobs/$sid"); rc=$?
  case ${line%% *}:$rc in
    200:0) echo job; return 0 ;;
    404:1) ;;
    *) echo "unreadable: GitLab answered ${line%% *} to whether the status is a CI job"; return 1 ;;
  esac
  # A 404 is also what a trigger job answers: look among the bridges of the status's pipeline.
  case $pid in
    ''|0*|*[!0-9]*) echo "unreadable: the status names no pipeline to look for a trigger job in"; return 1 ;;
  esac
  line=$(ola_gitlab_get "${id%%/*}" "$token" "projects/$enc/pipelines/$pid/bridges?per_page=$OLA_REVIEW_PAGE") || {
    echo "unreadable: GitLab answered ${line%% *} to the list of trigger jobs of the pipeline"
    return 1
  }
  [ "${line%% *}" = 200 ] || { echo "unreadable: GitLab answered ${line%% *} to the list of trigger jobs of the pipeline"; return 1; }
  listed=$(jq -r --arg s "$sid" --argjson page "$OLA_REVIEW_PAGE" '
    if type != "array" then "bad"
    elif length >= $page then "bad"
    elif ([.[] | type == "object" and (.id | type == "number")] | all) | not then "bad"
    elif any(.[]; .id == ($s | tonumber)) then "bridge"
    else "none" end' <<<"${line#* }" 2>/dev/null) || listed=bad
  case $listed in
    bridge) echo job ;;
    none) echo external ;;
    *) echo "unreadable: the list of trigger jobs of the pipeline is not one that can be relied on"; return 1 ;;
  esac
}

# ola_gitlab_review_identity <host/path> → `<user id> <user name or "user #id">` of the review
# identity: whose token it is, by GitLab's own answer; or 1 and `unreadable: …`.
ola_gitlab_review_identity() {
  local id=$1 self uid name token line user
  ola_gitlab_token_read review "$id" >/dev/null || { echo "unreadable: there is no review token in the keychain for this project"; return 1; }
  self=$(ola_gitlab_token_self review "$id") || { echo "unreadable: the review token cannot say who it is (${self%% *})"; return 1; }
  read -r uid _ <<<"$self"
  case $uid in ''|-|*[!0-9]*) echo "unreadable: the review token gave no user id"; return 1 ;; esac
  name="user #$uid"
  if token=$(ola_gitlab_token_read base "$id") &&
     line=$(ola_gitlab_get "${id%%/*}" "$token" "users/$uid"); then
    user=$(jq -r '.username // empty' <<<"${line#* }" 2>/dev/null)
    ola_gitlab_plain_name "$user" && name=$user
  fi
  printf '%s %s\n' "$uid" "$name"
}

# ola_gitlab_review_status <SHA> [dir] → one line, and 0 only when it is `success by <user>`:
#   success by <user>                      the latest status of that name is a success and the
#                                          review identity wrote it
#   not by the review identity (<user>)    a success, somebody else wrote it
#   failed                                 the latest status is a failure
#   none                                   there is none
#   ci job named <name>                    the latest status is a CI job's (a trigger job's too), whoever wrote it
#   unreadable: <why>                      it could not be known
ola_gitlab_review_status() {
  local sha=$1 dir=${2:-$PWD} id name who rid rname latest sid state aid user pid origin
  id=$(ola_gitlab_review_project "$dir") || { echo "$id"; return 1; }
  name=$(ola_profile_get merge.review_status "$dir" "" agent-review 2>/dev/null)
  case $name in
    ''|*[!A-Za-z0-9._/-]*) echo "unreadable: the review status name in the profile is not a plain one"; return 1 ;;
  esac
  who=$(ola_gitlab_review_identity "$id") || { echo "$who"; return 1; }
  rid=${who%% *}
  rname=${who#* }
  latest=$(ola_gitlab_status_latest "$id" "$sha" "$name") || { echo "$latest"; return 1; }
  [ "$latest" != none ] || { echo none; return 1; }
  read -r sid state aid user pid <<<"$latest"
  case $state in
    failed) echo failed; return 1 ;;
    success) ;;
    *) echo "unreadable: the latest status is $state, neither a success nor a failure"; return 1 ;;
  esac
  origin=$(ola_gitlab_status_origin "$id" "$sid" "$pid") || { echo "$origin"; return 1; }
  if [ "$origin" = job ]; then
    echo "ci job named $name"
    return 1
  fi
  if [ "$aid" = "$rid" ]; then
    echo "success by $rname"
    return 0
  fi
  [ "$user" != - ] || user="user #${aid}"
  [ "$aid" != - ] || user=unknown
  echo "not by the review identity ($user)"
  return 1
}

# ola_gitlab_check_status <SHA> <name> [dir] → the state of the latest status of that name
# (`success`, `failed`, `running`, …), `none`, or `unreadable: …`; 0 only for `success`. Nobody's
# author is looked at: a required check is a CI job as often as not, and a job's status is
# listed beside the others (M07).
ola_gitlab_check_status() {
  local sha=$1 name=$2 dir=${3:-$PWD} id latest sid state
  id=$(ola_gitlab_review_project "$dir") || { echo "$id"; return 1; }
  latest=$(ola_gitlab_status_latest "$id" "$sha" "$name") || { echo "$latest"; return 1; }
  [ "$latest" != none ] || { echo none; return 1; }
  read -r _ state _ <<<"$latest"
  echo "$state"
  [ "$state" = success ]
}
