# Same steps as the CI jobs, so `make check` is the CI — all of it but `equivalence`, which
# is its own target (see below).
# Nothing has to be installed on the host: shellcheck runs in its own container.

# The tree is the Makefile's own, not the current directory: `make -f <other>/Makefile` and a
# launcher that sets CURDIR by itself make CURDIR somebody else's tree, and `make check` then
# judged it without a word (#264: shellcheck mounted another agent's worktree, `validate`
# named its marketplace.json). Every step below goes through $(ROOT), and `tree` says which
# one it is. It only says: `make -C <worktree> check` from elsewhere is a legitimate way to
# judge that worktree, and the shell's $PWD is no proof of where the caller stands (a launcher
# that sets the working directory without a shell leaves it stale), so nothing is refused.
# Read first, before an included file or MAKEFILES can add to MAKEFILE_LIST: the last word of
# the list is then this file. The directory is resolved by the shell, because make's own path
# functions split a path on its spaces. A path with a space works for `make` and `make -C`;
# `make -f` with one does not, the list being split on the same spaces.
THIS_MAKEFILE := $(lastword $(MAKEFILE_LIST))
ROOT := $(shell cd "$$(dirname "$(THIS_MAKEFILE)")" && pwd -P)

SHELLCHECK_IMAGE ?= koalaman/shellcheck:v0.11.0
# Derived, not enumerated. The list was once written out by hand under a target whose help
# text says "every shell script", and it had stopped being that: two scripts were missing,
# one of them able to delete the repository. An enumeration that drifts from the claim above
# it is the defect this repository keeps finding, and a Makefile can ask git instead of
# remembering.
SHELL_FILES := $(shell git -C "$(ROOT)" ls-files '*.sh' 'bin/*')

help: ## Shows this help
	@grep -hE '^[a-z-]+:.*##' "$(THIS_MAKEFILE)" | sed 's/:.*##/\t/' | expand -t24

tree: ## Says which tree the checks judge
	@echo "judging $(ROOT)"

lint: tree ## Runs shellcheck on every shell script (job `lint`)
	docker run --rm -v "$(ROOT):/mnt" -w /mnt $(SHELLCHECK_IMAGE) --shell=bash --external-sources $(SHELL_FILES)

test: tree ## Runs the bash test suites (job `tests`)
	"$(ROOT)/tests/run.sh"

validate: tree ## Validates the plugin and marketplace manifests (job `manifests`)
# `validate <dir>` stops at marketplace.json, so the plugin manifest is validated by path too.
# Both by absolute path, so that the output says which tree was judged.
	claude plugin validate --strict "$(ROOT)"
	claude plugin validate --strict "$(ROOT)/.claude-plugin/plugin.json"

check: lint test validate ## The CI jobs lint, tests and manifests (not `equivalence`)

# Not in `check`: it renders the brief of 16 profiles twice, in two locales, and takes about
# 2 minutes (1 min 57 s measured on a laptop, in the pull request that added it), which would
# add that to `make check` for every agent. The CI runs it as its own job, in parallel, and
# the `checks` job waits for it.
REV ?= origin/main
# The script judges the repository it is started in, so it is started in the Makefile's tree,
# by that tree's path: `make -f <worktree>/Makefile equivalence` judges that worktree (#264).
equivalence: tree ## Compares the brief of this worktree with that of REV (default origin/main) (job `equivalence`)
	cd "$(ROOT)" && "$(ROOT)/scripts/brief-equivalence.sh" "$(REV)"

spike: ## Replays the agent-identity spike and prints the measured values
	scripts/spike/agent-identity.sh

spike-artifact: ## Prints how to replay the artifact spike in an interactive session
	scripts/spike/agent-artifact.sh --interactive

.PHONY: help tree lint test validate check equivalence spike spike-artifact
