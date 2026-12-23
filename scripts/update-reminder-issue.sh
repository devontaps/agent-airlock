#!/usr/bin/env bash
# update-reminder-issue.sh: open, update or close one reminder issue, based on a report file.
#
# In plain words: you give it an issue title and the report written by
# scripts/check-collector-updates.sh. If the report says something is behind ("UPDATE AVAILABLE"),
# it opens an issue with that title, or rewrites the text of the one that is already open. If
# nothing is behind, it closes the open issue, if there is one. It never makes a second copy.
#
# Usage:
#   bash scripts/update-reminder-issue.sh "<issue title>" <report file>
# Example:
#   bash scripts/update-reminder-issue.sh "Collector upgrade available" collector-report.txt
#
# Needs the GitHub command line tool "gh", logged in, or GH_TOKEN set (the workflow does this).
# The token needs permission to write issues. Works with the stock macOS bash 3.2.

set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: bash scripts/update-reminder-issue.sh \"<issue title>\" <report file>" >&2
  exit 2
fi

title="$1"
report="$2"

if ! command -v gh >/dev/null 2>&1; then
  echo "agent-airlock: the GitHub command line tool (gh) is not installed." >&2
  exit 2
fi
if [ ! -f "$report" ]; then
  echo "agent-airlock: the report file '$report' does not exist." >&2
  exit 2
fi

# Step 1: find the open issue with exactly this title, if there is one.
# Why no search: GitHub's search can lag behind a new issue by minutes, so a second run right
# after the first could miss it and open a copy. A plain list of open issues has no such delay.
# Why the issues API with --paginate: it reads every page of open issues, so a busy repo cannot
# push our issue past the first page. This API also returns pull requests, so those are skipped.
# Why TITLE as an environment variable: the filter then reads the title as plain text, so a
# quote or backslash in the title cannot break it.
# Why sed -n 1p: --paginate runs the filter once per page, so there can be more than one line.
# (sed reads everything, unlike head, so gh is never cut off early under pipefail.)
# {owner}/{repo} comes from GH_REPO or from the git remote of the checked-out folder, so run this
# inside a checkout or set GH_REPO.
open_number="$(TITLE="$title" gh api --paginate "repos/{owner}/{repo}/issues?state=open&per_page=100" \
  --jq '.[] | select(.pull_request == null and .title == env.TITLE) | .number' | sed -n 1p)"

# Step 2: nothing is behind, so close the issue if it is open, and stop.
# Why the status check: grep answers 0 (found), 1 (not found) or 2 (could not read). Only 1
# means "nothing is behind"; an unreadable report must not close the issue.
grep_status=0
grep -q 'UPDATE AVAILABLE' "$report" || grep_status=$?
if [ "$grep_status" -eq 2 ]; then
  echo "agent-airlock: could not read the report file '$report'." >&2
  exit 2
fi
if [ "$grep_status" -ne 0 ]; then
  echo "Everything is up to date."
  if [ -n "$open_number" ]; then
    gh issue close "$open_number" --comment "Everything is up to date now. Closing."
  fi
  exit 0
fi

# Step 3: write the issue text, and send it to gh on standard input (no temporary file).
write_body() {
  echo "The weekly check found newer releases for the OpenTelemetry collector parts."
  echo
  echo '```text'
  cat "$report"
  echo '```'
  echo
  echo "To upgrade, change every version in otel-collector/builder-config.yaml (including"
  echo "dist.version) and the builder version in otel-collector/Containerfile in one change."
  echo "Stable parts may have a new version line (v0.x became v1.x). Then build the image and run"
  echo "the smoke test. If builder-config.yaml has a replaces: block, check if it is still needed."
  echo
  echo "This issue is kept up to date by .github/workflows/collector-updates.yml."
}

# Step 4: update the open issue, or create it.
if [ -n "$open_number" ]; then
  write_body | gh issue edit "$open_number" --body-file -
else
  write_body | gh issue create --title "$title" --body-file -
fi
