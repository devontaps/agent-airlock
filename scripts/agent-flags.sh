#!/usr/bin/env bash
#
# agent-flags.sh: the agent's security flags, written once.
#
# Why this file exists: every place that starts the agent with "podman run"
# (scripts/omp.sh, the smoke test) uses the arrays below, so the flags can never
# drift apart. "scripts/agent-flags.sh --print" lets a check compare them with
# the securityContext and volumes in kube/omp-agent.yaml.
#
# How to use it:
#   source scripts/agent-flags.sh      defines the names below and does nothing else
#   scripts/agent-flags.sh --print     prints every flag, one per line, and stops
#
# About shell options: "set -euo pipefail" is switched on only when this file is
# RUN. When it is SOURCED, the options of the script that sources it are left
# alone, because turning "set -e" on in someone else's shell can make it exit in
# surprising places. The file only defines things, so it needs no safety net.

# Why: the size of the memory folder (where omp keeps its sessions) when the user
# has not chosen one. The value is a starting point that may change; the same value also
# lives in the sizeLimit of kube/omp-agent.yaml and kube/omp-job-hello.yaml.
# Same format as Podman's "--tmpfs size=" (digits plus k, m or g).
DEFAULT_SESSION_SIZE="1g"

# Why: the flags that lock the agent's container down. Each one has a comment
# saying what it protects.
# shellcheck disable=SC2054 # the commas are part of Podman's flag values, not separators
omp_agent_security_flags=(
  # Protects your files: the agent runs as user 10001, and keep-id maps that user
  # to you on the host, so files it creates in your project belong to you.
  --userns=keep-id:uid=10001,gid=10001

  # Protects the machine: the agent gets no Linux special powers (capabilities),
  # such as changing file owners or opening raw network sockets.
  --cap-drop=all

  # Protects against privilege gain: no program inside can become more powerful
  # than it started, for example through a setuid program.
  --security-opt=no-new-privileges

  # Protects the image: the program files cannot be changed while it runs, so
  # nothing can plant a program there. Only the mounts below are writable.
  --read-only

  # Protects the disk: temporary files live in memory and vanish on exit.
  --tmpfs=/tmp

  # Protects the disk: the agent's home folder lives in memory, so stray files
  # (caches, history) are never written to disk.
  --tmpfs=/home/omp:rw,mode=1777

  # Protects against a project .env that picks another omp profile: whatever is
  # filed under profiles/ lives in memory and is gone on exit.
  --tmpfs=/home/omp/.omp/profiles:rw,size=16m,mode=1777

  # Protects against data leaving: the agent can only reach other containers on
  # this internal network (the model-proxy, the egress proxy, the collector),
  # never the internet directly.
  --network=omp-internal
)

# Why: the environment baseline for the agent. These repeat the values in the
# Containerfile so a container started without the image's defaults is safe too.
# shellcheck disable=SC2054 # the commas are part of the NO_PROXY value, not separators
omp_agent_environment=(
  # Send all outside web traffic through the egress proxy, which has an allowlist.
  --env=HTTPS_PROXY=http://omp-egress:8888
  --env=HTTP_PROXY=http://omp-egress:8888
  # Except these names, which are reached directly on the internal network.
  --env=NO_PROXY=omp-model-proxy,omp-otel-collector,localhost,127.0.0.1

  # Send telemetry (numbers only, never content) to our own collector.
  --env=OTEL_EXPORTER_OTLP_ENDPOINT=http://omp-otel-collector:4318
  --env=OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
  --env=OTEL_SERVICE_NAME=omp-agent
  --env=OTEL_LOGS_EXPORTER=none
  # Never put prompts, replies or file contents into telemetry.
  --env=OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=none

  # Keep omp's data, state and cache in the memory folder, not on disk.
  --env=XDG_DATA_HOME=/home/omp/memory/data
  --env=XDG_STATE_HOME=/home/omp/memory/state
  --env=XDG_CACHE_HOME=/home/omp/memory/cache

  # Pin omp's profile and folders so a project .env cannot move them.
  --env=OMP_PROFILE=default
  --env=PI_PROFILE=default
  --env=PI_CONFIG_DIR=.omp
  --env=PI_CODING_AGENT_DIR=/home/omp/.omp/agent

  # Switch off omp's Python tool (the image has no Python).
  --env=PI_PY=0

  # Keep omp's helper models local. Sub-agents such as "scout" use the "smol"
  # (small, fast) model and the reviewers use "slow". Left alone, omp points both
  # at a hosted model the agent has no key for and no route to, so the sub-agent
  # fails and the answer is wrong. Both must name a model listed in models.yml.
  --env=PI_SMOL_MODEL=model-proxy/qwen2.5:3b
  --env=PI_SLOW_MODEL=model-proxy/qwen2.5:3b
)

# Why: the memory folder is the one flag whose size the user may change, so it is
# a function. It prints the flag for the size given as the first argument.
# Protects the disk: sessions and omp's data live here, in memory only.
omp_agent_memory_flag() {
  if [ "$#" -ne 1 ] || [ -z "$1" ]; then
    printf '%s\n' "agent-airlock: omp_agent_memory_flag needs one size, for example 1g. Pass the size as its first argument and try again." >&2
    return 1
  fi
  printf '%s\n' "--tmpfs=/home/omp/memory:rw,size=$1,mode=1777"
}

# Why: run only when the file is executed, not when it is sourced. When sourced,
# BASH_SOURCE[0] (this file) differs from $0 (the caller), so nothing below runs.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail

  if [ "$#" -eq 1 ] && [ "$1" = "--print" ]; then
    printf '%s\n' "${omp_agent_security_flags[@]}"
    omp_agent_memory_flag "$DEFAULT_SESSION_SIZE"
    printf '%s\n' "${omp_agent_environment[@]}"
  else
    printf '%s\n' "agent-airlock: this file is meant to be sourced by other scripts. To see the flags it holds, run: scripts/agent-flags.sh --print" >&2
    exit 2
  fi
fi
