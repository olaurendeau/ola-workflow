# La release GitHub, troisième forme élevée, sur le jeton de fusion

## Status

accepted

## Date

2026-11-28

## Context

The `approval.release` key says whether the human or the coordinator decides on a release. Publishing the GitHub release needs `contents: write`, which the base token does not hold, so without a form for it the human had to publish it by hand even once they had asked for the release.

## Decision

The elevation hook recognises a third form, `gh release create <tag> --verify-tag --notes-from-tag --title '<title>'`, for the coordinator, in integrated mode with the tokens on, when `approval.release` is exactly `"agent"` or `"human"`. It runs with the merge token, which already holds `contents: write`: no token is created or widened. There is no `--notes-file`, since it would publish any file the coordinator names, and no `--target`, `--draft` or attached file; `--verify-tag` refuses a tag that does not exist. At `"human"`, the brief keeps the coordinator from releasing until the human has asked.

## Consequences

The merge token now serves two commands, and the merge token can write contents, so a ruleset that blocks direct pushes to the base branch and the deletion of release tags is recommended in `docs/github-tokens.md`. A profile without the key, a discreet project and any other role elevate nothing: the command runs with the base token and GitHub answers 403.

## Evidence

- [Epic 229](https://github.com/olaurendeau/ola-workflow/issues/229)
- [Task 237](https://github.com/olaurendeau/ola-workflow/issues/237)
