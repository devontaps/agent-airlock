# Makefile: project-wide commands. Run "make" to list them, together with the targets of the other folders.
# "make <prefix>-<target>" runs a target of another folder's Makefile, for example "make docs-view".
# Targets only call a script or a podman command, so make is optional. Works with GNU make 3.81 (macOS).

.DEFAULT_GOAL := help
include colors.mk
# Why: the folders that have their own Makefile, each with the prefix of its targets here (folder:prefix).
FOLDERS := docs:docs model-proxy:proxy otel-collector:otel tests:tests
# Why: keeps "Entering directory" lines out of the output when a target is forwarded.
MAKEFLAGS += --no-print-directory

# Why: none of these names is a file to build, so make must always run them.
.PHONY: help setup down down-all smoke smoke-list images-matrix image-archive report-summary

help: ## Show this list
	@$(SET_COLORS); \
	awk -F ':.*## ' -v b="$$bold" -v c="$$cyan" -v r="$$reset" '/^##@/ {printf "\n%s%s%s\n", b, substr($$0, 5), r} /^[a-z-]+:.*## / {printf "  make %s%-30s%s %s\n", c, $$1, r, $$2}' Makefile; \
	for pair in $(FOLDERS); do \
	  folder=$${pair%:*}; \
	  printf '\n%sIn %s/%s\n' "$$bold" "$$folder" "$$reset"; \
	  awk -F ':.*## ' -v b="$$bold" -v c="$$cyan" -v r="$$reset" -v p="$${pair#*:}" '/^[a-z-]+:.*## / && $$1 != "help" {printf "  make %s%-30s%s %s\n", c, p "-" $$1, r, $$2}' "$$folder/Makefile"; \
	done

##@ The stack
setup: ## Build the images and start the proxies and collector (options: ARGS="--host-ollama")
	bash scripts/setup.sh $(ARGS)

down: ## Remove the service pods, keep your data
	bash scripts/setup.sh --down

down-all: ## The same, and remove the agent pod too
	bash scripts/setup.sh --down-all

##@ The whole-stack test
smoke: ## Run the smoke test (options: ARGS="--no-setup check_name")
	bash scripts/smoke-test.sh $(ARGS)

smoke-list: ## List the smoke test checks
	bash scripts/smoke-test.sh --list

##@ Used by CI (values come from the environment)
images-matrix: ## Print the images to scan as JSON
	@bash scripts/images-matrix.sh

image-archive: ## Build and save one image (IMAGE, FOLDER, TARGET, ARCHIVE)
	bash scripts/build-image-archive.sh "$$IMAGE" "$$FOLDER" "$$TARGET" "$$ARCHIVE"

report-summary: ## Add the scan reports of image NAME to the run summary
	bash scripts/report-to-summary.sh "$$NAME" "grype-$$NAME.txt" "trivy-critical-$$NAME.txt" "trivy-high-$$NAME.txt"


# Why pattern rules: a new target in a folder works here at once, with no copy to keep up to date.
# Why they are not in .PHONY: make does not apply pattern rules to phony names.
docs-%:
	@$(MAKE) -C docs $*

proxy-%:
	@$(MAKE) -C model-proxy $*

otel-%:
	@$(MAKE) -C otel-collector $*

tests-%:
	@$(MAKE) -C tests $*
