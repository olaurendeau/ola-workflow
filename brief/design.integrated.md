## Design — visual work
Documented in:    {{design_dir}}/<slug>/{{#context_design_absent}} (not in the profile — my default){{/context_design_absent}}
                  index.html, the page; README.md, its artifact URL, what it shows, its
                  words, its decisions and its revisions.
Written first in: {{home}}/.claude/ola-workflow-design/{{stage_id}}/<slug>/
                  outside the repository. A developer's task copies it into
                  {{design_dir}}/<slug>/.
Publishing:       allowed for visual work. One artifact per design: a design that already
                  has a URL is republished at that URL, never published again.
{{#approval}}
Approval:         {{#approval_design_human}}the human, after the design-reviewer: the coordinator stops until they say yes{{/approval_design_human}}{{#approval_design_agent}}the design-reviewer{{/approval_design_agent}}
{{/approval}}
