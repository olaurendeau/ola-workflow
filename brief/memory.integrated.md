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

