# model-proxy/Makefile: the model-proxy. Run "make" here (or "make -C <this folder>" from elsewhere) to list the targets.
# Targets only call a script or a podman command, so make is optional. Works with GNU make 3.81 (macOS).

.DEFAULT_GOAL := help
include ../colors.mk

# Why: none of these names is a file to build, so make must always run them.
.PHONY: help test build

help: ## Show this list
	@$(SET_COLORS); \
	awk -F ':.*## ' -v b="$$bold" -v c="$$cyan" -v r="$$reset" '/^##@/ {printf "\n%s%s%s\n", b, substr($$0, 5), r} /^[a-z-]+:.*## / {printf "  %s%-18s%s %s\n", c, $$1, r, $$2}' Makefile

test: ## Run the Go tests (needs Go)
	CGO_ENABLED=0 go test ./...

build: ## Build the image
	podman build --tag localhost/omp-model-proxy .
