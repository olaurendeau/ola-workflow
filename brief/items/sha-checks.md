      gh api "repos/{owner}/{repo}/actions/runs?head_sha=<SHA>" --jq '.workflow_runs[] | "\(.id) \(.name) \(.status) \(.conclusion)"'
      gh run view <run id> --json jobs --jq '.jobs[] | "\(.name) \(.status) \(.conclusion)"'
      gh api repos/{owner}/{repo}/commits/<SHA>/status --jq '.statuses[] | "\(.context) \(.state)"'
