# Same steps as the CI jobs, so `make check` is the CI.
# Nothing has to be installed on the host: shellcheck runs in its own container.
SHELLCHECK_IMAGE ?= koalaman/shellcheck:v0.11.0
# Derived, not enumerated. The list was once written out by hand under a target whose help
# text says "every shell script", and it had stopped being that: two scripts were missing,
# one of them able to delete the repository. An enumeration that drifts from the claim above
# it is the defect this repository keeps finding, and a Makefile can ask git instead of
# remembering.
# The tree is the Makefile's own, not the current directory: `make -C`, `make -f` and a shell
# left in another worktree all make CURDIR somebody else's tree, and `make check` then judged
# it without a word (#264: shellcheck mounted another agent's worktree, `validate` named its
# marketplace.json). Every step below goes through $(JUDGED_TREE), and `tree` refuses the one
# case left, a caller standing in a different tree from the one it asked to judge.
ROOT := $(patsubst %/,%,$(dir $(abspath $(firstword $(MAKEFILE_LIST)))))
SHELL_FILES := $(shell git -C "$(ROOT)" ls-files '*.sh' 'bin/*')
# $(PWD) is the caller's shell, which `make -C` and `make -f` leave as it was; empty under
# `env -i`, where there is nobody to contradict. Physical paths on both sides: macOS /tmp is
# a symlink. The caller's tree is the git toplevel of where it stands, so that a subdirectory
# is accepted, and a worktree nested in another checkout is not taken for that checkout.
CALLER_TREE := $(shell [ -n "$(PWD)" ] && cd "$(PWD)" 2>/dev/null && cd "$$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null && pwd -P)
JUDGED_TREE := $(shell cd "$(ROOT)" && pwd -P)

help: ## Shows this help
	@grep -hE '^[a-z-]+:.*##' $(MAKEFILE_LIST) | sed 's/:.*##/\t/' | expand -t24

tree: ## Says which tree the checks judge, and refuses when it is not the caller's
	@if [ -n "$(CALLER_TREE)" ] && [ "$(CALLER_TREE)" != "$(JUDGED_TREE)" ]; then \
	  echo "make: this Makefile judges $(JUDGED_TREE), but you are in $(CALLER_TREE): cd there, or run make from it" >&2; \
	  exit 1; \
	fi
	@echo "judging $(JUDGED_TREE)"

lint: tree ## Runs shellcheck on every shell script (job `lint`)
	docker run --rm -v "$(JUDGED_TREE):/mnt" -w /mnt $(SHELLCHECK_IMAGE) --shell=bash --external-sources $(SHELL_FILES)

test: tree ## Runs the bash test suites (job `tests`)
	$(JUDGED_TREE)/tests/run.sh

validate: tree ## Validates the plugin and marketplace manifests (job `manifests`)
# `validate <dir>` stops at marketplace.json, so the plugin manifest is validated by path too.
# Both by absolute path, so that the output says which tree was judged.
	claude plugin validate --strict $(JUDGED_TREE)
	claude plugin validate --strict $(JUDGED_TREE)/.claude-plugin/plugin.json

check: lint test validate ## Everything the CI runs

spike: ## Replays the agent-identity spike and prints the measured values
	scripts/spike/agent-identity.sh

spike-artifact: ## Prints how to replay the artifact spike in an interactive session
	scripts/spike/agent-artifact.sh --interactive

.PHONY: help tree lint test validate check spike spike-artifact
