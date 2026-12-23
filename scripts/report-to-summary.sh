#!/usr/bin/env bash
# report-to-summary.sh: copy report files into the GitHub Actions run summary.
#
# In plain words: scanners write their findings to files. This puts each file's text on the
# page you see when you open a workflow run, so you do not have to download anything.
#
# Usage (inside a workflow step):
#   bash scripts/report-to-summary.sh "<heading>" <report file> [<report file> ...]
# Files that are missing or empty are skipped. Outside GitHub Actions it prints to the screen.
# Works with the stock macOS bash 3.2.

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: bash scripts/report-to-summary.sh \"<heading>\" <report file> [<report file> ...]" >&2
  exit 2
fi

heading="$1"
shift

# Why: GITHUB_STEP_SUMMARY is set by GitHub. Without it, write to the screen.
destination="${GITHUB_STEP_SUMMARY:-/dev/stdout}"

for report in "$@"; do
  if [ -s "$report" ]; then
    {
      echo "### ${heading}: ${report##*/}"
      echo '```text'
      cat "$report"
      echo '```'
    } >> "$destination"
  fi
done
