## Memory — integrated mode

The forge is the memory. An epic is a GitHub issue labelled `epic`, a task is an issue
labelled `task`, a review is a PR comment plus a commit status. Nothing important lives
only in an agent's report: if it matters tomorrow, it is written on an issue or a PR today.

To take the state back, one line per item, bounded:

    gh issue list --label epic --state open --json number,title --jq '.[] | "epic #\(.number) \(.title)"'
    gh issue list --label task --state open --limit 100 --json number,title,parent --jq '.[] | "task #\(.number) epic #\(.parent.number // "-") \(.title)"'
{{#base_default}}
    gh pr list --state open --json number,headRefOid,labels,closingIssuesReferences --jq '.[] | "PR #\(.number) \(.headRefOid) \(if any(.labels[]; .name == "RFR") then "RFR" else "-" end) closes \([.closingIssuesReferences[].number | "#\(.)"] | join(","))"'
{{/base_default}}
{{#base_not_default}}
    gh pr list --state open --json number,headRefOid,labels,closingIssuesReferences,body --jq '.[] | "PR #\(.number) \(.headRefOid) \(if any(.labels[]; .name == "RFR") then "RFR" else "-" end) closes \(if (.closingIssuesReferences | length) > 0 then [.closingIssuesReferences[].number | "#\(.)"] else [(.body // "") | scan("Closes #([0-9]+)") | "#\(.[0])"] end | join(","))"'
    gh pr list --state merged --base {{base}} --limit 30 --search "sort:updated-desc" --json number,body --jq '.[] | [(.body // "") | scan("Closes #([0-9]+)") | "#\(.[0])"] as $c | select(($c | length) > 0) | "merged PR #\(.number) closes \($c | join(","))"'
{{/base_not_default}}

That is the open epics, the open tasks with their epic, and the open pull requests with
their head SHA, whether they carry `RFR`, and the task it closes. No issue body and no
comment at this stage: read the detail when you pick an item up.
{{#base_not_default}}

{{base}} is not the default branch of the repository ({{default_branch}}), so GitHub links no
pull request to the task it closes: `closingIssuesReferences` is empty. The command above
reads the `Closes #<task>` lines of the description instead, whenever that list is empty.

The last command lists the 30 pull requests merged into {{base}} most recently updated, and the tasks they
close. The human may have merged while no coordinator was there, so a task cited there may be a merge
nobody followed up. The list of open tasks above is bounded and may not show it: read the state of each
task cited, on the task itself,

    gh issue view <task> --json state --jq .state

and close it as described under the merge command below when it prints OPEN.
{{/base_not_default}}

Create each task as a sub-issue of its epic, with the `--parent <epic>` option of the issue
creation: the task-to-epic link then lives on the forge, whatever language the issues are
in, and the second command above has it to show.

## Merging — integrated mode

Checked on the forge for the PR's current head SHA, never taken from a report{{#tokens_on}}
— read as What stops you says, since `gh pr checks` cannot{{/tokens_on}}:
{{#merge_required_checks_absent}}- check: (none declared){{/merge_required_checks_absent}}{{required_checks_list}}
- status {{review_status}} successful on that same SHA
{{#merge_behind_never}}
- the branch is not behind {{base}}
{{/merge_behind_never}}
{{#merge_behind_rule}}
- the branch is not behind {{base}}, or all of these hold, after `git fetch -q`:
  - it merges without conflict: `git merge-tree --write-tree origin/{{base}} <SHA>` exits 0
  - no file is both in what the pull request changes and in what {{base}} received since their merge base{{#areas_declared}}, apart from the paths of `merge.areas_ignore`{{/areas_declared}}: this exits 0 and prints nothing

        pr_files=$(git diff --name-only --no-renames origin/{{base}}...<SHA> --{{areas_pathspec}}) && base_files=$(git diff --name-only --no-renames $(git merge-base origin/{{base}} <SHA>) origin/{{base}} --{{areas_pathspec}}) && comm -12 <(printf '%s' "$pr_files" | sort) <(printf '%s' "$base_files" | sort)

  - the required checks are green on {{base}}'s own head, {{#tokens_on}}read as What stops you says{{/tokens_on}}{{#tokens_off}}read with the commands below{{/tokens_off}}; none declared means not green
{{/merge_behind_rule}}
{{#approval_merge_omitted}}
- no file touched under: {{merge_sensitive_paths}}{{#merge_sensitive_paths_absent}}(none declared){{/merge_sensitive_paths_absent}}
- no sensitive pattern in the patch
{{/approval_merge_omitted}}
{{#approval_merge_when}}
- no file touched under: {{approval_merge_human_when_paths}}{{#approval_merge_human_when_paths_absent}}(none declared){{/approval_merge_human_when_paths_absent}}
- no added line matching a pattern{{#approval_merge_human_when_patterns_absent}}: (none declared){{/approval_merge_human_when_patterns_absent}}{{#approval_merge_human_when_patterns_present}} of `ola-profile get approval.merge.human_when.patterns`{{/approval_merge_human_when_patterns_present}}
{{/approval_merge_when}}
{{#merge_behind_rule}}

Accepted risk: the combined code is tested only once it is on {{base}}; the CI of the pull request ran on {{base}} as it was at its last push.
{{#tokens_off}}

The checks of {{base}}'s own head are read with these commands, <SHA> being `git rev-parse origin/{{base}}`; a check is a job of that name or a status of that context:

{{sha_checks}}
{{/tokens_off}}
{{/merge_behind_rule}}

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
{{#base_not_default}}

A merge into {{base}} closes nothing: `Closes #<task>` only acts on the default branch of the repository, {{default_branch}}.
Whoever merged, the human or the coordinator, the coordinator closes the task right after, with a comment that cites the pull request:

    gh issue close <task> --comment "Closed by #<N>, merged into {{base}}."

It then closes the epic when no open task has it as its parent. The first command prints the
epic of the task (nothing when it has none), the second counts the open sub-issues of that epic,
every page of them, whatever their number:

    gh issue view <task> --json parent --jq '.parent.number // empty'
    gh api --paginate --slurp "repos/{owner}/{repo}/issues/<epic>/sub_issues?per_page=100" | jq '[.[][] | select(.state == "open")] | length'

When it prints 0 (and when it prints nothing, the command failed: run it again, do not close), close the epic with a comment that names the last pull request:

    gh issue close <epic> --comment "Last task closed by #<N>."
{{/base_not_default}}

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

- No longer ready: remove it at once — a new head SHA, a branch behind {{base}}{{#merge_behind_rule}} that does not meet the rule above{{/merge_behind_rule}}, a review that
  blocks. A label left on an old SHA would have the human merge code nobody read.

      gh pr edit <N> --remove-label RFR

The name is fixed; the profile has no key for it.
