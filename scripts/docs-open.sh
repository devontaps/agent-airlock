#!/usr/bin/env bash
#
# docs-open.sh: waits until the docs site answers, then opens it in your browser.
#
# In plain words: after "podman-compose -f docs/compose.yaml up -d" the container
# needs a few seconds before it can serve the page. This script checks every second
# (for up to 60 seconds) and opens the page as soon as it answers. The VS Code tasks
# in .vscode/tasks.json run it; you can also run it yourself:
#   bash scripts/docs-open.sh
#
# Set DOCS_PORT to use another port, the same variable docs/compose.yaml reads.
# It needs curl, and xdg-open on Linux (macOS has "open"). It prints the address
# first, so you can open it by hand when no browser can be started.

# Why: stop on errors and unset variables, so a typo fails loudly, not silently.
set -euo pipefail

port="${DOCS_PORT:-8080}"
case "$port" in
  "" | *[!0-9]*)
    printf 'agent-airlock: DOCS_PORT is "%s", which is not a port number. Use digits only, for example 8080.\n' "$port" >&2
    exit 2
    ;;
esac
site="http://127.0.0.1:$port/"
# Why: /healthz is the page Caddy keeps out of its access log (docs/Caddyfile), so
# waiting does not fill the log with one line per second.
probe="${site}healthz"

# Why: the opener differs per system. Windows is not supported (use WSL2).
case "$(uname -s)" in
  Darwin) opener="open" ;;
  *) opener="xdg-open" ;;
esac

is_up="no"
for _ in $(seq 1 60); do
  if curl --silent --fail --output /dev/null "$probe"; then
    is_up="yes"
    break
  fi
  sleep 1
done

if [ "$is_up" != "yes" ]; then
  printf 'agent-airlock: the docs site did not answer at %s within 60 seconds. Run: podman-compose -f docs/compose.yaml logs\n' "$site" >&2
  exit 1
fi

printf 'Docs: %s\n' "$site"
"$opener" "$site"
