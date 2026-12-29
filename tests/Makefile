# tests/Makefile: tests that run on their own. Run "make" here (or "make -C <this folder>" from elsewhere) to list the targets.
# Targets only call a script or a podman command, so make is optional. Works with GNU make 3.81 (macOS).

.DEFAULT_GOAL := help
include ../colors.mk

# Why: none of these names is a file to build, so make must always run them.
.PHONY: help entrypoint

help: ## Show this list
	@$(SET_COLORS); \
	awk -F ':.*## ' -v b="$$bold" -v c="$$cyan" -v r="$$reset" '/^##@/ {printf "\n%s%s%s\n", b, substr($$0, 5), r} /^[a-z-]+:.*## / {printf "  %s%-18s%s %s\n", c, $$1, r, $$2}' Makefile

entrypoint: ## Test entrypoint.sh in a throwaway Debian container
	bash entrypoint-test.sh
