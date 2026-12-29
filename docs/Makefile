# docs/Makefile: the documentation site. Run "make" here (or "make -C <this folder>" from elsewhere) to list the targets.
# Targets only call a script or a podman command, so make is optional. Works with GNU make 3.81 (macOS).

.DEFAULT_GOAL := help
include ../colors.mk

# Why: none of these names is a file to build, so make must always run them.
.PHONY: help view start open stop logs build preview mermaid

help: ## Show this list
	@$(SET_COLORS); \
	awk -F ':.*## ' -v b="$$bold" -v c="$$cyan" -v r="$$reset" '/^##@/ {printf "\n%s%s%s\n", b, substr($$0, 5), r} /^[a-z-]+:.*## / {printf "  %s%-18s%s %s\n", c, $$1, r, $$2}' Makefile

##@ Docs site (DOCS_PORT and SITE_URL can be set)
view: start open ## Build and start the site, then open it

start: ## Build and start the site in the background
	podman-compose -f compose.yaml up --build -d

open: ## Open the running site in the browser
	bash ../scripts/docs-open.sh

stop: ## Stop and remove the container
	podman-compose -f compose.yaml down

logs: ## Follow the container logs
	podman-compose -f compose.yaml logs -f

build: ## Build the image, which also checks the docs for warnings
	podman build -f Containerfile -t agent-airlock-docs --build-arg SITE_URL="$$SITE_URL" .

##@ Writing
# Why these options: each one is explained in content/guides/live-preview.md.
preview: ## Live preview on http://localhost:8000, reloads on save (Ctrl+C stops)
	podman run --rm -it --name agent-airlock-docs-preview \
	  --network podman \
	  --userns=keep-id \
	  --read-only --tmpfs /tmp --tmpfs /docs:rw,mode=1777 \
	  --cap-drop=ALL --security-opt=no-new-privileges \
	  -p 127.0.0.1:8000:8000 -p '[::1]:8000:8000' \
	  -v "$(CURDIR)/zensical.toml:/docs/zensical.toml:ro,Z" \
	  -v "$(CURDIR)/content:/docs/content:ro,Z" \
	  docker.io/zensical/zensical:0.1.3@sha256:aee7a7e5506608ae9b9d7c3377265d6d5265c276ece23c2a5674ac24071e768f \
	  serve --dev-addr=0.0.0.0:8000

mermaid: ## Fetch the diagram script for the preview (needs bun)
	bash ../scripts/docs-mermaid.sh
