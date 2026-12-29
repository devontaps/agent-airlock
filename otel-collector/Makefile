# otel-collector/Makefile: the telemetry collector. Run "make" here (or "make -C <this folder>" from elsewhere) to list the targets.
# Targets only call a script or a podman command, so make is optional. Works with GNU make 3.81 (macOS).

.DEFAULT_GOAL := help
include ../colors.mk

# Why: none of these names is a file to build, so make must always run them.
.PHONY: help build check-updates update-issue

help: ## Show this list
	@$(SET_COLORS); \
	awk -F ':.*## ' -v b="$$bold" -v c="$$cyan" -v r="$$reset" '/^##@/ {printf "\n%s%s%s\n", b, substr($$0, 5), r} /^[a-z-]+:.*## / {printf "  %s%-18s%s %s\n", c, $$1, r, $$2}' Makefile

build: ## Build the image
	podman build --tag localhost/omp-otel-collector .

# Why "cd ..": the workflow keeps collector-report.txt in the repository root.
check-updates: ## Compare the pinned versions with the newest releases
	@cd .. && bash scripts/check-collector-updates.sh

update-issue: ## Open, update or close the reminder issue (CI; reads collector-report.txt)
	cd .. && bash scripts/update-reminder-issue.sh "Collector upgrade available" collector-report.txt
