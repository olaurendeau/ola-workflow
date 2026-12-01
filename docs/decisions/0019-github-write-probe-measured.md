# The GitHub write probe is `POST repos/<owner>/<repo>/pulls` with an empty body, measured

## Status

accepted

## Date

2026-11-30

## Context

Epic #247 (one set of GitHub tokens per owner) has the session make one call at its start and say so when GitHub answers 403: the token it holds cannot write on the project's owner. That call must change nothing when the token can write, answer 403 when it cannot, and answer a code of its own when the write passes, so that "cannot" is never read from an absence. Such an absence of effect is not readable in the code: it is proved by a measurement, and this entry is where the proof lives, and what the tests of the implementation pin. `scripts/spike/github-write-probe.sh` (task #252, pull request #265) measured six candidates.

Where and when. github.com, `gh version 2.106.0 (2026-11-25)`, run by the human on 2026-11-30; the whole output is below. The conditions, as they were:

- the repository every token reaches is `olaurendeau/ola-workflow`, public; the base token acts as `olaurendeau`;
- the "readonly" token was the existing `ola-workflow-review` token, whose permissions are metadata read and statuses write, no pull requests (`hooks/lib/github-tokens.sh:33`; M01 only says it acts as `olaurendeau`). The script asks for a readonly token with Pull requests and Issues read (`scripts/spike/github-write-probe.sh:46`), which this token lacks: a token that covers them with `pull_requests=read` was never measured, and what it answers to the probe is not established here;
- no organisation token was given (M01). The organisation repository, `incubateur-territoires/vaultwarden-scalingo`, is public and not covered by the base token: it is the real case of the epic, a token made for another owner on a public repository of an organisation. M02 reproduced the refusal there: 403 "Resource not accessible by personal access token". Without an organisation token, no effect was established there with a token that can write;
- no private repository was measured;
- the last line of the output lists what the script does not measure: an organisation's pending approval of a token, and GitHub Enterprise.

## Decision

The probe is one call, in this exact form (argv of M06, candidate 3):

    gh api --hostname github.com -i -X POST repos/<owner>/<repo>/pulls --input -

with the body `{}` on its standard input. The path starts with `repos/<owner>/<repo>/`, the owner and the repository being those of the project. `--hostname github.com` and `-i` (the status line is read from the response headers) are part of the form, and no field is added with `-f` or `-F`.

The code of the status line is read this way:

| code | verdict | measured |
|---|---|---|
| 422 | `can` | M03: the base token on `olaurendeau/ola-workflow` answers 422 "Invalid request." |
| 403 | `cannot` | M03: the readonly token on `olaurendeau/ola-workflow` answers 403; the base token on `incubateur-territoires/vaultwarden-scalingo` answers 403 |
| anything else | `unknown` | no status line (M05: with a proxy to a closed port `gh` prints none and exits 1), 401, 404, 410, 5xx, a redirect |

404 stays `unknown`. It would be `cannot` only if the measure of base/r3 (the base token on the organisation repository) confirmed it, and that measure gave 403 for candidate 3, not 404: this run did not observe a 404 for the chosen form. The script also refused the candidates whose 404 cannot be told apart from a repository the token does not cover: four of the six (candidates 1, 4, 5 and 6) failed for that reason, and candidate 2 failed because the readonly token answered 422, not 403.

The absence of effect is established by M04 with a token that can write: the base token on `olaurendeau/ola-workflow` answered 422 and the snapshot before and after the call is "same" (issues and pull requests, labels, first event, `updated_at`). An empty body is refused as invalid before GitHub creates a pull request.

## Consequences

The session (task #256) and `status` (task #257) read the table above and nothing else: `can` and `unknown` say nothing to the human, `cannot` names the owner and the command that creates the token. Their tests pin the form (the argv, the body `{}`) and the three rows, and treat no status line, 401 and 404 as `unknown`.

What the measurement does not establish, and so holds for nobody until someone measures it:

- a private repository: what a token that does not cover it answers (GitHub may hide it behind a 404), so `cannot` for it;
- an organisation token on the organisation repository, and the absence of effect of the probe with a token that can write there;
- an organisation's pending approval of a token, and GitHub Enterprise.

If GitHub changes the answer of this endpoint to an empty body, the probe falls to `unknown`, which is silence, not a false `can`. Changing the form is a new entry that supersedes this one, measured again with the same script. The script itself showed no defect in this run and is unchanged.

## Evidence

Epic #247; the script, task #252, pull request #265; this measurement, task #253. The whole output of `scripts/spike/github-write-probe.sh`, run on 2026-11-30 with `gh version 2.106.0 (2026-11-25)`:

```
A real run: the only write that is meant to happen is M02, one issue in incubateur-territoires/vaultwarden-scalingo (closed again if it is created).
Everything else is read, or refused, or sent empty; M04 checks that nothing changed.
M01 base token (SPIKE_BASE_TOKEN) → acts as olaurendeau, expires 2027-11-23 23:00:00 UTC
M01 readonly token (SPIKE_READONLY_TOKEN) → acts as olaurendeau, expires 2027-11-23 23:00:00 UTC
M01 org token (SPIKE_ORG_TOKEN) → not given
M01 repository olaurendeau/ola-workflow as seen by base → public
M01 repository incubateur-territoires/vaultwarden-scalingo as seen by base → public
M02 POST repos/incubateur-territoires/vaultwarden-scalingo/issues with the base token (a real write, to see it refused) → 403 "Resource not accessible by personal access token" — as expected
M03 PATCH repos/o/r/issues/0 {} with base on olaurendeau/ola-workflow → 404 "Not Found"
M03 PATCH repos/o/r/issues/0 {} with readonly on olaurendeau/ola-workflow → 404 "Not Found"
M03 PATCH repos/o/r/issues/0 {} with base on incubateur-territoires/vaultwarden-scalingo → 404 "Not Found"
M03 POST repos/o/r/issues {} with base on olaurendeau/ola-workflow → 422 "Invalid request."
M03 POST repos/o/r/issues {} with readonly on olaurendeau/ola-workflow → 422 "Invalid request."
M03 POST repos/o/r/issues {} with base on incubateur-territoires/vaultwarden-scalingo → 403 "Resource not accessible by personal access token"
M03 POST repos/o/r/pulls {} with base on olaurendeau/ola-workflow → 422 "Invalid request."
M03 POST repos/o/r/pulls {} with readonly on olaurendeau/ola-workflow → 403 "Resource not accessible by personal access token"
M03 POST repos/o/r/pulls {} with base on incubateur-territoires/vaultwarden-scalingo → 403 "Resource not accessible by personal access token"
M03 POST repos/o/r/issues/0/labels {"labels":[]} with base on olaurendeau/ola-workflow → 404 "Not Found"
M03 POST repos/o/r/issues/0/labels {"labels":[]} with readonly on olaurendeau/ola-workflow → 404 "Not Found"
M03 POST repos/o/r/issues/0/labels {"labels":[]} with base on incubateur-territoires/vaultwarden-scalingo → 404 "Not Found"
M03 PATCH repos/o/r/pulls/0 {} with base on olaurendeau/ola-workflow → 404 "Not Found"
M03 PATCH repos/o/r/pulls/0 {} with readonly on olaurendeau/ola-workflow → 404 "Not Found"
M03 PATCH repos/o/r/pulls/0 {} with base on incubateur-territoires/vaultwarden-scalingo → 404 "Not Found"
M03 POST repos/o/r/issues/0/comments {} with base on olaurendeau/ola-workflow → 404 "Not Found"
M03 POST repos/o/r/issues/0/comments {} with readonly on olaurendeau/ola-workflow → 404 "Not Found"
M03 POST repos/o/r/issues/0/comments {} with base on incubateur-territoires/vaultwarden-scalingo → 404 "Not Found"
M04 no effect: a snapshot before and after each call that was not refused with a 401 or 403 (events can lag a write; the counts and updated_at are the proof)
M04 PATCH repos/o/r/issues/0 {} with base on olaurendeau/ola-workflow → same
M04 PATCH repos/o/r/issues/0 {} with readonly on olaurendeau/ola-workflow → same
M04 PATCH repos/o/r/issues/0 {} with base on incubateur-territoires/vaultwarden-scalingo → same
M04 POST repos/o/r/issues {} with base on olaurendeau/ola-workflow → same
M04 POST repos/o/r/issues {} with readonly on olaurendeau/ola-workflow → same
M04 POST repos/o/r/issues {} with base on incubateur-territoires/vaultwarden-scalingo → same (refused with 403)
M04 POST repos/o/r/pulls {} with base on olaurendeau/ola-workflow → same
M04 POST repos/o/r/pulls {} with readonly on olaurendeau/ola-workflow → same (refused with 403)
M04 POST repos/o/r/pulls {} with base on incubateur-territoires/vaultwarden-scalingo → same (refused with 403)
M04 POST repos/o/r/issues/0/labels {"labels":[]} with base on olaurendeau/ola-workflow → same
M04 POST repos/o/r/issues/0/labels {"labels":[]} with readonly on olaurendeau/ola-workflow → same
M04 POST repos/o/r/issues/0/labels {"labels":[]} with base on incubateur-territoires/vaultwarden-scalingo → same
M04 PATCH repos/o/r/pulls/0 {} with base on olaurendeau/ola-workflow → same
M04 PATCH repos/o/r/pulls/0 {} with readonly on olaurendeau/ola-workflow → same
M04 PATCH repos/o/r/pulls/0 {} with base on incubateur-territoires/vaultwarden-scalingo → same
M04 POST repos/o/r/issues/0/comments {} with base on olaurendeau/ola-workflow → same
M04 POST repos/o/r/issues/0/comments {} with readonly on olaurendeau/ola-workflow → same
M04 POST repos/o/r/issues/0/comments {} with base on incubateur-territoires/vaultwarden-scalingo → same
M05 POST repos/o/r/pulls {} on olaurendeau/ola-workflow with HTTPS_PROXY=http://127.0.0.1:1 → status line: none; exit 1; 0.06s; what gh says: "Post "https://api.github.com/repos/olaurendeau/ola-workflow/pulls": proxyconnect tcp: dial tcp 127.0.0.1:1: connect: con"
M06 gh --version → gh version 2.106.0 (2026-11-25)
M06 candidate 1 argv (o/r stands for the repository) → gh api --hostname github.com -i -X PATCH repos/o/r/issues/0 --input - (body: {})
M06 candidate 2 argv (o/r stands for the repository) → gh api --hostname github.com -i -X POST repos/o/r/issues --input - (body: {})
M06 candidate 3 argv (o/r stands for the repository) → gh api --hostname github.com -i -X POST repos/o/r/pulls --input - (body: {})
M06 candidate 4 argv (o/r stands for the repository) → gh api --hostname github.com -i -X POST repos/o/r/issues/0/labels --input - (body: {"labels":[]})
M06 candidate 5 argv (o/r stands for the repository) → gh api --hostname github.com -i -X PATCH repos/o/r/pulls/0 --input - (body: {})
M06 candidate 6 argv (o/r stands for the repository) → gh api --hostname github.com -i -X POST repos/o/r/issues/0/comments --input - (body: {})
Candidate 1: PATCH repos/o/r/issues/0 {} → fails: base on olaurendeau/ola-workflow answers 404, which is not distinct from a refusal or a repository the token does not cover
Candidate 2: POST repos/o/r/issues {} → fails: readonly on olaurendeau/ola-workflow answers 422, not 403
Candidate 3: POST repos/o/r/pulls {} → qualifies
Candidate 4: POST repos/o/r/issues/0/labels {"labels":[]} → fails: base on olaurendeau/ola-workflow answers 404, which is not distinct from a refusal or a repository the token does not cover
Candidate 5: PATCH repos/o/r/pulls/0 {} → fails: base on olaurendeau/ola-workflow answers 404, which is not distinct from a refusal or a repository the token does not cover
Candidate 6: POST repos/o/r/issues/0/comments {} → fails: base on olaurendeau/ola-workflow answers 404, which is not distinct from a refusal or a repository the token does not cover
Verdict: qualifies: 3
Not measured: an organisation's pending approval of a token, GitHub Enterprise.
```
