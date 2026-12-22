#!/usr/bin/env bash
#
# docs-mermaid.sh: puts the Mermaid script where the live preview can find it.
#
# In plain words: the docs draw diagrams with the Mermaid script. The image build
# (docs/Containerfile) installs it by itself. The live preview (see
# docs/content/guides/live-preview.md) does not build an image, so run this once
# before it, and again after docs/package.json or docs/bun.lock change:
#   bash scripts/docs-mermaid.sh
#
# It needs bun. It installs exactly what docs/bun.lock lists and runs no package
# scripts, then copies two files into docs/content/javascripts/ (a folder git
# ignores, because the files are generated):
#   mermaid.min.js         the script
#   mermaid.LICENSE.txt    its license, which must travel with it

# Why: stop on errors and unset variables, so a typo fails loudly, not silently.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCS_DIR="$(cd "$SCRIPT_DIR/../docs" && pwd)"

if ! command -v bun >/dev/null 2>&1; then
  printf 'agent-airlock: bun is not installed. Install it (brew install bun) and run this again.\n' >&2
  exit 1
fi
if [ ! -f "$DOCS_DIR/bun.lock" ]; then
  printf 'agent-airlock: docs/bun.lock is missing. Run "bun install --ignore-scripts" in docs/ once to create it, and commit it.\n' >&2
  exit 1
fi

# Why: --frozen-lockfile installs only what bun.lock says and fails if package.json
# disagrees; --ignore-scripts stops any package from running code while installing.
cd "$DOCS_DIR"
bun install --frozen-lockfile --ignore-scripts --production

mkdir -p content/javascripts
cp node_modules/mermaid/dist/mermaid.min.js content/javascripts/mermaid.min.js
cp node_modules/mermaid/LICENSE content/javascripts/mermaid.LICENSE.txt
mermaid_version="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' node_modules/mermaid/package.json | head -1)"
printf 'Copied Mermaid %s into docs/content/javascripts/\n' "$mermaid_version"
