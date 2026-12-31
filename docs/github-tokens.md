# GitHub tokens

The agents never hold your GitHub login. In a project with a profile, every Bash command of
the session — the coordinator's and each subagent's — runs with `GH_TOKEN` set to a **base**
token. It reads the code, writes pull requests and issues and reads statuses, and it can
neither merge nor write a commit status. GitHub refuses those two with a 403, however the
command is written: `gh pr merge`, `gh api -X PUT …/merge`, `curl`, a script, an alias.

Three commands, in one exact form each, run with a stronger token:

| who | the command, exactly | token | its permissions |
|---|---|---|---|
| coordinator | `gh pr merge <N> --squash --match-head-commit <SHA>` | merge | contents: write, pull requests: write |
| coordinator, if `approval.release` is `"agent"` or `"human"` | `gh release create <tag> --verify-tag --notes-from-tag --title '<title>'` | merge | contents: write, pull requests: write |
| pr-reviewer | `gh api repos/{owner}/{repo}/statuses/<SHA> -f state=… -f context=<review_status> [-f description='…'] [-f target_url=…]` | review | commit statuses: write |
| everyone | anything else | base | contents: read, pull requests: write, issues: write, commit statuses: read, actions: read |

`<SHA>` is the full 40 characters, and nothing may come before, after or around the command.

The release is the third form and takes no token of its own: it runs with the merge token,
which already holds `contents: write`, the permission a release needs. The hook elevates it
only in integrated mode, with `github_tokens` on, for the coordinator, and when the profile's
`approval.release` is exactly `"agent"` or `"human"`; with the key absent, in discreet mode or
for another role, the command runs with the base token and GitHub refuses it. At `"human"`
the brief, not the hook, keeps the coordinator from releasing until you have asked.

The form is narrow on purpose. `--verify-tag` makes GitHub refuse a tag that does not exist,
instead of creating one from the head of a branch: the tag is the annotated one the
coordinator pushed. `--notes-from-tag` takes the notes from that tag, so the command reads no
file: with `--notes-file <path>` the coordinator would publish any file it names (a `.env`, a
key). `--target`, `--draft` and an attached file are not in the form either, and a tag that
starts with `-` is not read as one.

Because the merge token can write contents, a ruleset is worth setting: block direct pushes to
the base branch and the deletion or the update of release tags, so that a release cannot
publish anything that was not reviewed.

In a project whose profile says `forge: gitlab`, the hook elevates one command, the
pr-reviewer's review status, and nothing else; the merge is not elevated (GitLab refuses it
to the agents' bot with a 401):

| who | the command, exactly | token |
|---|---|---|
| pr-reviewer | `glab api -X POST projects/<path>/statuses/<SHA> -f state=<success\|failed> -f name=<review_status> [-f description='…'] [-f target_url=…]` | review |

`<path>` is this project's own path, from its remote, with each `/` written `%2F` (`grp%2Fsub%2Fproj`).
Not `:id`, which glab resolves against whichever remote it prefers, and not another project: the
review token writes as you, so a form that named any project would write there too. `<SHA>` is
the full 40 characters; `-F`, `pipeline_id`, `ref`, `--include`, `state=failure` or a field more
are not the form, and the command runs with the base token. A `gh` form is not elevated in a
GitLab project, nor a `glab` form in a GitHub one.

Who wrote a GitLab status is not something the status itself vouches for, and the base bot can
write one of the same name. `ola-workflow-review-status <SHA>` reads the statuses of that name
across the whole history of the commit, takes the latest, and prints one line: `success by
<user>` (and exits 0) only when that status is a success written by the owner of the review
token, compared by user id; `not by the review identity (<user>)`, `failed`, `none`, `ci job named
<name>` (a CI job of that name is not a review) or `unreadable: <why>` otherwise. It asks GitLab
who the review token is once (`GET /personal_access_tokens/self`, which needs "Personal Access
Token: Read" on that token), reads everything else with the base token, and never prints a
token. `ola-workflow-check-status <SHA> <name>` reads a required check the same way, without the
author, and prints its state. A list of 100 statuses is refused rather than read as a page that
is the whole list.

The base token cannot read check runs: GitHub gives the Checks API to no fine-grained token
(a classic one with `repo` can read it), so `gh pr checks` fails with "Resource not
accessible by personal access token". The brief has the agents read a SHA's GitHub Actions
jobs and its commit statuses instead, which carry the same names. A check posted by an app
other than GitHub Actions is in neither, and the agents are told to ask you about a required
check they cannot find.

How it is wired:

- [`hooks/session.sh`](../hooks/session.sh), on `SessionStart`, appends one line to
  `CLAUDE_ENV_FILE`. Claude Code sources that file before each Bash command, subagents
  included (measured on 2.1.302). The line looks the base token up in the keychain each
  time, so the token is never written to a file.
- [`hooks/elevate.sh`](../hooks/elevate.sh), on `PreToolUse` for Bash, recognises the three forms
  with one regular expression each, over a character set with no shell metacharacter in it.
  It checks that the role owns the form (from `agent_type`) and that the project is
  `integrated`, then rewrites the command to run through `hooks/lib/with-token.sh` and allows
  it.
- A command that runs one of those forms with anything around it (`cd x && gh pr merge …`, a
  pipe into `tail`, `2>&1`) is refused, and the refusal gives the exact form to send alone, in
  its own Bash call: it would otherwise leave with the base token and come back a 403 that
  reads as a missing right. A mention in quotes (an issue body) is not refused.
- Every other command passes untouched: no rewrite, no decision, and your permission rules
  apply as written. That is deliberate, because a rewritten command is the one the
  permission rules are matched against (measured), so rewriting every command would turn
  every allowlisted one into a question.
- When anything goes wrong, a right is lost and never gained. A form the hook does not
  recognise runs with the base token, and GitHub refuses it.

This replaces a guard that read command lines looking for the same two operations. It had to
undo every spelling a shell accepts, and each spelling it missed was a merge it let through:
0.3.2 alone fixed fifty-seven of them, and three more were still open. A token cannot be
misspelled.

## Setting them up

The tokens live in the macOS keychain, so for now this works on macOS only. Run these in a
terminal, not in a Claude Code session, where `setup` refuses for lack of a keyboard. A
terminal does not have the plugin's commands on its `PATH`: the `export` line of
[Getting started](getting-started.md#2-install-the-plugin) adds them.

```bash
ola-workflow-tokens setup     # opens GitHub's form pre-filled, once per token, and stores what you paste
ola-workflow-tokens status    # who each token acts as, and when it expires
```

On each form, choose **Only select repositories** and pick the projects that have a
profile. A token expires after 90 days unless you change it on the form; `status` says when.

With no base token, every gh call of the session fails with a 401, and the session is told
why when it starts. `"github_tokens": "off"` in a profile turns all of this off, and the
agents then use your own login.

## Draft pull requests and the ready mark

Measured on 2026-11-06 with `gh` 2.102.0, for `"publish": "draft"` (#177): can the identity a
session holds open a draft pull request with `gh pr create --draft` and mark it ready with
`gh pr ready`? **The base token opens the draft and cannot mark it ready.**

- **A, a repository the token covers: opening works, the ready mark is refused.** The
  session's `GH_TOKEN` was a fine-grained token (`github_pat_…`), the base one the session
  hook sets, and `gh api user --jq .login` answered with the human's own login, the token's
  owner. Neither command was elevated: `hooks/elevate.sh` rewrites only the merge and the
  review status. Pull request 185 was opened and then refused its mark, on itself:

  ```
  $ gh pr create --draft --base main --head docs/tokens-draft-ready --title … --body …
  https://github.com/olaurendeau/ola-workflow/pull/185
  $ gh pr ready 185
  API call failed: GraphQL: Resource not accessible by personal access token (markPullRequestReadyForReview)
  $ gh pr view 185 --json isDraft,state
  {"isDraft":true,"state":"OPEN"}
  ```

- **B, a repository outside the token owner's: not measured.** It is the human's to run, from
  a terminal.
- **C, a private repository on GitHub Free: not measured.** The exact message of a refused
  draft is not known.

What follows for `"publish": "draft"`: with the base token, the coordinator cannot mark a
request ready, so the request stays a draft and the refusal above is what it reports. Opening
the draft works on a covered repository. Letting the coordinator mark it ready means giving it
a token that may, which changes what a token may do: that is the human's decision, and no
token was changed here.

## What it does not stop

- **An agent that sets out to get around it.** The tokens live in your keychain, under your
  user. An agent that runs `security find-generic-password` itself, or sets its own
  `GH_TOKEN`, gets them. This stops mistakes and misreadings, not an agent determined to
  break the rules.
- **`git push`.** Git authenticates with your own credentials (keychain or SSH), not with
  `GH_TOKEN`, so an agent can push to the base branch. On a free plan with a private
  repository, nothing on GitHub's side can refuse that. Branch protection or a ruleset can,
  on a public repository or a paid plan. And if `gh auth git-credential` is your only git
  credential helper, git uses the base token and pushing fails: configure another helper,
  or SSH.
- **The merge gate's conditions.** GitHub checks *who* merges. Whether the checks and the
  review status are green on the head SHA is still the coordinator's to verify.
- **The main session with no agent.** It has no `agent_type`, so it holds the base token and
  nothing is elevated. Merge from your own terminal, not with `!` in the session, which has the
  same base token.
