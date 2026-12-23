#!/usr/bin/env bash
# check-collector-updates.sh: say which parts of our OpenTelemetry collector have a newer release.
#
# In plain words: otel-collector/builder-config.yaml lists every part of the collector with its
# version. This script asks GitHub for the newest release of each part and of the builder, and
# prints a table. It only reads. It never changes a file.
#
# Run it from the repository root (needs the GitHub command line tool "gh", logged in):
#   bash scripts/check-collector-updates.sh
#
# Output: one line per part, then "UPDATE AVAILABLE" lines for the ones that are behind.
# The exit code is 0 even when updates exist, so a caller decides what to do with the answer.
# Works with the stock macOS bash 3.2.

set -euo pipefail

config="otel-collector/builder-config.yaml"
containerfile="otel-collector/Containerfile"

if ! command -v gh >/dev/null 2>&1; then
  echo "agent-airlock: the GitHub command line tool (gh) is not installed." >&2
  exit 2
fi
if [ ! -f "$config" ] || [ ! -f "$containerfile" ]; then
  echo "agent-airlock: run this from the repository root ($config not found)." >&2
  exit 2
fi

# Why: print the newest plain release (like v0.167.0, no -rc or -beta) among the tags that
# start with the given prefix. The version numbers are sorted number by number, so v1.73.0
# comes after v0.167.0 and v0.99.0 comes before v0.100.0. This uses only POSIX options.
# Why "|| true" on grep: a part with no plain tag must give an empty answer, not stop the
# script. A real failure of "gh api" (rate limit, no network) makes this function return 1,
# and "set -e" then stops the script, so a broken check is never reported as "no tag".
newest_tag() {
  local repo="$1"
  local prefix="$2"
  local newest
  newest="$(gh api --paginate "repos/${repo}/git/matching-refs/tags/${prefix}" --jq '.[].ref' \
    | sed "s|^refs/tags/${prefix}||" \
    | { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; } \
    | sed 's/^v//' \
    | sort -t. -k1,1n -k2,2n -k3,3n \
    | tail -n 1)" || return 1
  if [ -n "$newest" ]; then
    echo "v${newest}"
  fi
}

updates=0

# Prints one table line, and counts it when the pinned version is not the newest one.
report_line() {
  local name="$1"
  local pinned="$2"
  local newest="$3"
  if [ -z "$newest" ]; then
    printf '%-46s pinned %-9s newest ?        (no release tag found)\n' "$name" "$pinned"
  elif [ "$pinned" = "$newest" ]; then
    printf '%-46s pinned %-9s newest %-9s up to date\n' "$name" "$pinned" "$newest"
  else
    printf '%-46s pinned %-9s newest %-9s UPDATE AVAILABLE\n' "$name" "$pinned" "$newest"
    updates=$((updates + 1))
  fi
}

# Step 1: the builder (ocb). Its version is in the Containerfile.
builder_pinned="$(sed -n 's/^ARG OCB_VERSION=\(v[0-9.]*\)$/\1/p' "$containerfile" | head -n 1)"
builder_newest="$(newest_tag open-telemetry/opentelemetry-collector "cmd/builder/")"
if [ -z "$builder_pinned" ]; then
  echo "agent-airlock: could not read the line 'ARG OCB_VERSION=vX.Y.Z' in $containerfile." >&2
  exit 2
fi
report_line "builder (ocb)" "$builder_pinned" "$builder_newest"

# Step 2: every part listed as "gomod:" in the builder config.
# Each line looks like:  - gomod: <module path> <version>
# Why "< <(...)": the loop then runs in this shell, so the count of updates is kept.
while read -r _dash _key module pinned _rest; do
  case "$module" in
    go.opentelemetry.io/collector/*)
      repo="open-telemetry/opentelemetry-collector"
      subpath="${module#go.opentelemetry.io/collector/}"
      ;;
    github.com/open-telemetry/opentelemetry-collector-contrib/*)
      repo="open-telemetry/opentelemetry-collector-contrib"
      subpath="${module#github.com/open-telemetry/opentelemetry-collector-contrib/}"
      ;;
    *)
      echo "agent-airlock: skipping $module (not a collector or contrib module)" >&2
      continue
      ;;
  esac
  newest="$(newest_tag "$repo" "${subpath}/" </dev/null)"
  report_line "$subpath" "$pinned" "$newest"
done < <(grep -E '^[[:space:]]*-[[:space:]]*gomod:' "$config")

# Step 3: remind us of workarounds that an upgrade may make unnecessary.
if grep -q '^replaces:' "$config"; then
  echo
  echo "REMINDER: $config has a replaces: block. After an upgrade, check whether it is still needed."
fi

echo
echo "Parts behind: $updates"
