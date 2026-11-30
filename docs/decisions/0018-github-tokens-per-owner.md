# Les jetons GitHub, un jeu par propriétaire, avec repli sur l'ancienne clé

## Status

accepted

## Date

2026-11-30

## Context

A fine-grained GitHub token has one resource owner: the human's account or one organisation. The keychain held one token per role under a fixed name, and the session lent it to every project. On a project of an organisation, with tokens created for the personal account, reads passed and every write failed with a 403, with no warning; the only way out was `"github_tokens": "off"`, which removes every guarantee. The boundary of what a role may do is its token, so which token a role holds for a project is a decision of this kind.

## Decision

The base, merge and review tokens are kept per owner, in the service `ola-workflow-<kind>-<owner>`, account `ola-workflow` unchanged. The owner is the second segment of the project's identity (`github.com/<owner>/<repo>`, from the remote), in lower case, and it must match `^[A-Za-z0-9-]+$` and the identity must have exactly three segments: a local path, a subgroup or an invalid name has no owner, and nothing of it is written anywhere.

The lookup tries the owner's service, then the old one with no owner, and only on a token that is missing or empty: an empty `GH_TOKEN` would make `gh` use the human's own login, so it is never exported. The session writes the owner, in literal, in the `GH_TOKEN` line it adds to `CLAUDE_ENV_FILE`, and the line looks the token up at each command: the secret stays in the keychain. `with-token.sh` reads the owner from the project of its working directory, as it already does for GitLab, and runs nothing without a token. With no owner readable, the line and both messages are those of before, byte for byte. The old keys are neither renamed nor deleted, and GitLab does not change.

Without a token for the owner, the session and `with-token.sh` name the owner and the command that creates it: `ola-workflow-tokens setup --owner <owner>`. No right is added to any token and no role changes what it may do.

## Consequences

A project of an organisation and one of the personal account work side by side, without `"github_tokens": "off"`. A token kept before this change keeps serving every owner until the owner's own is created, which is the behaviour of before, now with the owner's key taking precedence. `ola-workflow-tokens`, the early write probe, the brief and the documentation follow in the other tasks of the epic.

## Evidence

- [Epic 247](https://github.com/olaurendeau/ola-workflow/issues/247)
- [Task 254](https://github.com/olaurendeau/ola-workflow/issues/254)
