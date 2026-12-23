#!/usr/bin/env bash
# images-matrix.sh: print the list of images to build and scan, as JSON for a GitHub Actions matrix.
#
# In plain words: scripts/images.txt is the one list of images this project builds. This script
# turns that list into the JSON the image scan workflow needs, and adds the docs image, which
# setup.sh does not build. That way the workflow never has its own copy of the list to forget.
#
# Usage (from the repository root):
#   bash scripts/images-matrix.sh
# Output: one line, like {"include":[{"name":"agent-airlock","image":"localhost/agent-airlock",
#   "folder":".","target":"runtime"}, ...]}. A target of "-" means the folder has one result.
# Works with the stock macOS bash 3.2.

set -euo pipefail

list="scripts/images.txt"
if [ ! -f "$list" ]; then
  echo "agent-airlock: run this from the repository root ($list not found)." >&2
  exit 2
fi

entries=""

# Adds one entry to the JSON text. The values come from files in this repository.
add_entry() {
  local image="$1"
  local folder="$2"
  local target="$3"
  local name="${image##*/}"
  # Why: the values go into JSON without escaping, so refuse characters that would break it.
  case "${image}${folder}${target}" in
    *[\"\\]*)
      echo "agent-airlock: a quote or backslash in an image line would break the JSON: $image" >&2
      exit 2
      ;;
  esac
  if [ -n "$entries" ]; then
    entries="${entries},"
  fi
  entries="${entries}{\"name\":\"${name}\",\"image\":\"${image}\",\"folder\":\"${folder}\",\"target\":\"${target}\"}"
}

# Step 1: the images in images.txt. Columns: image, build folder, target. Skip comments and blanks.
# Why "|| [ -n $image ]": the last line is still read when the file has no final newline.
while read -r image folder target _rest || [ -n "$image" ]; do
  case "$image" in
    ""|"#"*) continue ;;
  esac
  if [ -z "$folder" ] || [ -z "$target" ]; then
    echo "agent-airlock: bad line in $list for image '$image' (need three columns)." >&2
    exit 2
  fi
  add_entry "$image" "$folder" "$target"
done < "$list"

# Step 2: the docs image. It has its own Containerfile in docs/.
add_entry "localhost/agent-airlock-docs" "docs" "-"

printf '{"include":[%s]}\n' "$entries"
