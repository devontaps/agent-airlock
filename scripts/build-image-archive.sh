#!/usr/bin/env bash
# build-image-archive.sh: build one image with Podman and save it as a tar file for the scanners.
#
# In plain words: the image scan workflow builds each image the same way setup.sh does, then
# saves it to a file so Syft, Grype and Trivy can read it without a running container.
#
# Usage (from the repository root):
#   bash scripts/build-image-archive.sh <image name> <build folder> <target or -> <output.tar>
# Example:
#   bash scripts/build-image-archive.sh localhost/agent-airlock . runtime /tmp/agent-airlock.tar
# A target of "-" means the folder's Containerfile has one result (no --target).
# Needs Podman. Works with the stock macOS bash 3.2.

set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: bash scripts/build-image-archive.sh <image> <folder> <target or -> <output.tar>" >&2
  exit 2
fi

image="$1"
folder="$2"
target="$3"
output="$4"

if [ ! -d "$folder" ]; then
  echo "agent-airlock: build folder '$folder' does not exist." >&2
  exit 2
fi

# Step 1: build. A target picks one stage of a Containerfile that has several.
if [ "$target" = "-" ]; then
  podman build --tag "$image" "$folder"
else
  podman build --target "$target" --tag "$image" "$folder"
fi

# Step 2: save the image as a Docker-format archive, which all three scanners can read.
podman save --format docker-archive --output "$output" "$image"
echo "saved $image to $output"
