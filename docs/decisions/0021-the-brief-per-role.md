# The brief is printed per role: each role leaves out the sections it never reads

## Status

accepted

## Date

2026-12-28

## Context

Entry [0006](0006-one-brief-for-every-agent.md) has every agent run one command that prints the same brief. Epic #323 measures what a session spends, and the brief is read in full by eight roles, each time it starts: the Merging section, the longest, is the coordinator's act alone, and the Security review and Design sections are read by few. This entry amends 0006 on one point, the whole brief for everyone, and keeps the rest: one source, written once, resolved from the profile.

## Decision

`ola-workflow-brief --role <name> [dir]` prints the brief without the sections the role does not read: the developer, the pr-reviewer, the product-designer and the design-reviewer without Security review and Merging, the security-reviewer without Merging and Design, the architect and the coordinator without anything less. Without `--role` the output is the one it always was, byte for byte. The table lives in the script, and a role it does not name is refused with exit 2 and the list of the roles.

## Consequences

A role that needs a section it was refused finds it by running the command without `--role`: nothing is hidden, a smaller brief is only the default of that role. A section the table declares is cut whole, from its heading to the next, so `brief/memory.integrated.md` is split in two and its Merging half is a template of its own. The proof is in `tests/brief.test.sh`, not in the table: for each role and on profiles of every shape, the brief of the role equals the full brief minus the sections declared for it, cut by a program of the test and not by the script's table. A new role, or a section a role newly stops reading, is a line of the table and a line of the test.

## Evidence

- [Issue 324, the task](https://github.com/olaurendeau/ola-workflow/issues/324)
- [Issue 323, the epic and its decisions](https://github.com/olaurendeau/ola-workflow/issues/323)
