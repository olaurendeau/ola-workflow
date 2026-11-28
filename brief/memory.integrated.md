## Memory — integrated mode

The forge is the memory. An epic is a GitHub issue labelled `epic`, a task is an issue
labelled `task`, a review is a PR comment plus a commit status. Nothing important lives
only in an agent's report: if it matters tomorrow, it is written on an issue or a PR today.

To take the state back, one line per item, bounded:

    gh issue list --label epic --state open --json number,title --jq '.[] | "epic #\(.number) \(.title)"'
    gh issue list --label task --state open --limit 100 --json number,title,parent --jq '.[] | "task #\(.number) epic #\(.parent.number // "-") \(.title)"'
    gh pr list --state open --json number,headRefOid,labels,closingIssuesReferences --jq '.[] | "PR #\(.number) \(.headRefOid) \(if any(.labels[]; .name == "RFR") then "RFR" else "-" end) closes \([.closingIssuesReferences[].number | "#\(.)"] | join(","))"'

That is the open epics, the open tasks with their epic, and the open pull requests with
their head SHA, whether they carry `RFR`, and the task it closes. No issue body and no
comment at this stage: read the detail when you pick an item up.

Create each task as a sub-issue of its epic, with the `--parent <epic>` option of the issue
creation: the task-to-epic link then lives on the forge, whatever language the issues are
in, and the second command above has it to show.

## Merging — integrated mode

Checked on the forge for the PR's current head SHA, never taken from a report{{#tokens_on}}
— read as What stops you says, since `gh pr checks` cannot{{/tokens_on}}:
{{#merge_required_checks_absent}}- check: (none declared){{/merge_required_checks_absent}}{{required_checks_list}}
- status {{review_status}} successful on that same SHA
- the branch is not behind {{base}}
{{#approval_merge_omitted}}
- no file touched under: {{merge_sensitive_paths}}{{#merge_sensitive_paths_absent}}(none declared){{/merge_sensitive_paths_absent}}
- no sensitive pattern in the patch
{{/approval_merge_omitted}}
{{#approval_merge_when}}
- no file touched under: {{approval_merge_human_when_paths}}{{#approval_merge_human_when_paths_absent}}(none declared){{/approval_merge_human_when_paths_absent}}
- no added line matching a pattern{{#approval_merge_human_when_patterns_absent}}: (none declared){{/approval_merge_human_when_patterns_absent}}{{#approval_merge_human_when_patterns_present}} of `ola-profile get approval.merge.human_when.patterns`{{/approval_merge_human_when_patterns_present}}
{{/approval_merge_when}}

{{#approval_merge_human}}
Every pull request is the human's to merge: once the gate holds, add RFR and tell them;
never run the merge command.
{{/approval_merge_human}}
{{#approval_merge_command}}
Then, in exactly this form, with the full SHA you checked:

    gh pr merge <N> --squash --match-head-commit <SHA>
{{/approval_merge_command}}
{{#approval_merge_omitted}}

A file in a sensitive path, or a sensitive pattern in the patch, means the human merges.
Say so and stop; do not look for a way around it.
{{/approval_merge_omitted}}
{{#approval_merge_when}}

A file under one of those paths, or an added line matching one of those patterns, means the
human merges. Say so and stop; do not look for a way around it.
{{/approval_merge_when}}

### The RFR label

`RFR` — ready for review, by the human — is how the human sees at a glance which pull
requests they can merge. The coordinator owns it. A pull request is ready when the gate
above holds for its current head SHA, {{#approval_merge_omitted}}the sensitive paths and patterns{{/approval_merge_omitted}}{{#approval_merge_when}}the paths and patterns of approval.merge.human_when{{/approval_merge_when}}{{#approval_merge_gated}} aside — they only
decide who merges — {{/approval_merge_gated}}and what the coordinator already waits for as well: the security
review in, its findings verified, the suggestions sorted.

{{#approval_merge_gated}}
- Ready: add it, then merge, or tell the human the merge is theirs. It goes on a pull
  request that returns to the human as much as on one the coordinator merges next.
{{/approval_merge_gated}}
{{#approval_merge_human}}
- Ready: add it, then tell the human the merge is theirs.
{{/approval_merge_human}}
{{#approval_merge_agent}}
- Ready: add it, then merge.
{{/approval_merge_agent}}

      gh pr edit <N> --add-label RFR

  If the repository has no such label, create it first, once:

      gh label create RFR

- No longer ready: remove it at once — a new head SHA, a branch behind {{base}}, a review that
  blocks. A label left on an old SHA would have the human merge code nobody read.

      gh pr edit <N> --remove-label RFR

The name is fixed; the profile has no key for it.
