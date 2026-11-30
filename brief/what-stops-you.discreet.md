## What stops you
{{#base_token_missing}}
ola-workflow: there is no base GitHub token in the keychain for {{owner}}, so every gh call of this session will fail with a 401. Tell the human to run: ola-workflow-tokens setup --owner {{owner}}

{{/base_token_missing}}
GitHub refuses merging a pull request and writing a commit status to every role in this
project, however the command is written: every Bash command runs with a GitHub token that can
do neither, and in discreet mode no command gets a stronger one. What else this mode forbids
is in its own section below, and nothing refuses that.
