#!/usr/bin/env bash
#
# setup.sh: gets agent-airlock ready on this machine, in one command.
#
# It builds the images, creates the two private networks, checks that a local
# model server (Ollama) is reachable, and starts the three service pods: the
# model-proxy, the egress proxy and the telemetry collector. It explains each
# step as it goes. It is safe to run again: it skips whatever already exists.
#
# How to run it, from the repository root:
#   bash scripts/setup.sh          set everything up (or check that it is up)
#   bash scripts/setup.sh --down   remove the three pods; your saved data stays
#   bash scripts/setup.sh --down-all   the same, and remove the agent pod too
#   bash scripts/setup.sh --host-ollama   use Ollama running on this Mac (not in a container)
#   bash scripts/setup.sh --host-ollama --host-port 1234   another model server on this Mac, e.g. LM Studio
#
# Messages go to stderr and start with "agent-airlock:".

# Why: stop on errors and unset variables, so a typo fails loudly, not silently.
set -euo pipefail

# Why: the script must work no matter which folder it is started from.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Why: the few things that differ between Linux, WSL and macOS live in
# scripts/platform/. Here it is used for the hint shown when Podman cannot be
# reached. A system that is not supported stops right here, with a message.
# shellcheck source=scripts/platform/platform.sh
source "$SCRIPT_DIR/platform/platform.sh"

# Why: the model server's image, pinned to the version this project was tested
# with, so the instructions below never pull a surprise version.
OLLAMA_IMAGE="docker.io/ollama/ollama:0.40.19"

# Why: one place for the messages, so each one starts with "agent-airlock:" and
# goes to stderr, where a beginner expects to see script output.
say() {
  printf 'agent-airlock: %s\n' "$1" >&2
}

# ---------------------------------------------------------------------------
# Options for choosing the model server
# ---------------------------------------------------------------------------

# Why: by default the model server is the Ollama container (omp-ollama). With
# --host-ollama it is a server running on THIS computer instead (for example
# Ollama installed on a Mac, which can use the Mac's GPU, unlike a container in
# the Podman VM). Only this computer is allowed on purpose: the model-proxy
# sends your prompts and project code to the upstream, so the flag cannot point
# at any other address by mistake. --down and --down-all take no other option.
if { [ "${1:-}" = "--down" ] || [ "${1:-}" = "--down-all" ]; } && [ "$#" -gt 1 ]; then
  printf "agent-airlock: %s takes no other option, but got '%s'. Run it on its own.\n" "$1" "$2" >&2
  exit 2
fi
use_host_model="no"
host_port="11434"
if [ "${1:-}" != "--down" ] && [ "${1:-}" != "--down-all" ]; then
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --host-ollama)
        use_host_model="yes"
        shift
        ;;
      --host-port)
        # Why: a port is digits only, 1 to 65535; anything else would give a
        # confusing error later.
        if [ "$#" -lt 2 ] || ! [[ "$2" =~ ^[0-9]{1,5}$ ]] || [ "$2" -lt 1 ] || [ "$2" -gt 65535 ]; then
          printf 'agent-airlock: --host-port needs a port number from 1 to 65535, for example: --host-ollama --host-port 1234\n' >&2
          exit 2
        fi
        host_port="$2"
        shift 2
        ;;
      *)
        printf "agent-airlock: unknown option '%s'. Run 'bash scripts/setup.sh' to set up, with --host-ollama (and optionally --host-port N) to use a model server on this computer, 'bash scripts/setup.sh --down' to remove the three service pods, or 'bash scripts/setup.sh --down-all' to remove the agent pod too.\n" "$1" >&2
        exit 2
        ;;
    esac
  done
  if [ "$use_host_model" = "no" ] && [ "$host_port" != "11434" ]; then
    printf 'agent-airlock: --host-port only works together with --host-ollama.\n' >&2
    exit 2
  fi
fi

# Why: the one address the model-proxy forwards to. host.containers.internal is
# the name Podman gives to the computer the Podman VM runs on.
model_upstream="http://omp-ollama:11434"
if [ "$use_host_model" = "yes" ]; then
  model_upstream="http://host.containers.internal:$host_port"
fi

# ---------------------------------------------------------------------------
# --down: remove the pods, keep the data
# ---------------------------------------------------------------------------

# Why: "podman kube down" removes the pods and nothing else. It never removes
# volumes, so omp's saved settings (the omp-state volume) survive.
# Why: --down-all does the same and also removes the agent pod (omp-agent), which
# you start yourself with "podman kube play kube/omp-agent.yaml". Plain --down
# leaves it alone, because it may be in use.
if [ "${1:-}" = "--down" ] || [ "${1:-}" = "--down-all" ]; then
  manifests=(omp-model-proxy omp-egress omp-otel-collector)
  if [ "$1" = "--down-all" ]; then
    manifests+=(omp-agent)
    say "removing the model-proxy, egress, collector and agent pods. Your volumes (saved settings, project and results) are kept."
  else
    say "removing the model-proxy, egress and collector pods. Your volumes (saved settings and results) are kept."
  fi
  for manifest in "${manifests[@]}"; do
    podman kube down "$REPO_ROOT/kube/$manifest.yaml" >/dev/null 2>&1 || true
  done
  say "done. Run 'bash scripts/setup.sh' to start the service pods again."
  exit 0
fi

# ---------------------------------------------------------------------------
# Step 1: is Podman installed?
# ---------------------------------------------------------------------------

# Why: everything below uses Podman, so say so up front if it is missing.
say "step 1 of 6: checking that Podman is installed."
if ! command -v podman >/dev/null 2>&1; then
  say "Podman was not found. Install it from https://podman.io/docs/installation, then run 'bash scripts/setup.sh' again."
  exit 1
fi
# Why: Podman can be installed but not reachable. On macOS that usually means
# the Podman machine is not running. Say what to do now, not with Podman's own
# message further down.
if ! podman info >/dev/null 2>&1; then
  say "$(platform_podman_hint) Then run 'bash scripts/setup.sh' again."
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 2: build the five images that are missing
# ---------------------------------------------------------------------------

# Why: the pods and the agent run from images built on this machine (there is no
# registry yet). Building only the missing ones keeps a re-run fast. This list
# matches check_images_build in scripts/smoke-test.sh.
say "step 2 of 6: building any missing images (the first build can take a few minutes)."
# Why: the list lives in scripts/images.txt, shared with the smoke test.
while read -r image folder target || [ -n "$image" ]; do
  # Why: skip blank lines and comment lines in the list.
  case "$image" in "" | "#"*) continue ;; esac
  if podman image exists "$image"; then
    say "  $image already exists, skipping."
    continue
  fi
  say "  building $image ..."
  target_flags=()
  if [ "$target" != "-" ]; then
    target_flags=(--target "$target")
  fi
  # Why: "</dev/null" keeps podman from reading the image list (images.txt) as input.
  if ! podman build "${target_flags[@]+"${target_flags[@]}"}" --tag "$image" "$REPO_ROOT/$folder" </dev/null >&2; then
    say "the build of $image failed. Read the build output above, fix the problem, then run 'bash scripts/setup.sh' again."
    exit 1
  fi
done < "$SCRIPT_DIR/images.txt"

# ---------------------------------------------------------------------------
# Step 3: create the two networks
# ---------------------------------------------------------------------------

# Why: omp-internal has no way out to the internet (--internal), so the agent
# can only talk to the services on it. omp-outside is a normal network; only the
# model-proxy, the egress proxy and the model server are on it.
say "step 3 of 6: creating the networks omp-internal (no internet) and omp-outside, if missing."
if ! podman network exists omp-internal; then
  podman network create --internal omp-internal >/dev/null
fi
if ! podman network exists omp-outside; then
  podman network create omp-outside >/dev/null
fi

# ---------------------------------------------------------------------------
# Step 4: is the model server reachable?
# ---------------------------------------------------------------------------

# Why: without a model server the agent has nothing to talk to. This asks it for
# its list of models, from a throwaway container on omp-outside, which is the
# network the model-proxy will use. setup.sh does not start Ollama itself: its
# image runs as root and writes to its own home folder, so it cannot follow this
# project's pod rules (non-root, read-only), and it is not part of the product.
# (NO_PROXY makes the check go straight to Ollama, not through the egress proxy
# that the image is set up to use.)
if [ "$use_host_model" = "yes" ]; then
  say "step 4 of 6: checking that the model server on this computer answers at $model_upstream."
else
  say "step 4 of 6: checking that the model server (Ollama) answers at http://omp-ollama:11434."
fi
# Why: the check runs in the agent image (it has bun), whose name is the "runtime"
# line of scripts/images.txt, so the name is not written down twice.
agent_image=""
# Why: the "|| [ -n ... ]" part also reads a last line that has no newline at its end.
while read -r image folder target || [ -n "$image" ]; do
  case "$image" in "" | "#"*) continue ;; esac
  if [ "${target:-}" = "runtime" ]; then
    agent_image="$image"
  fi
done < "$SCRIPT_DIR/images.txt"
# Why: without a runtime line there is no image to check from; say so plainly
# instead of blaming the model server.
if [ -z "$agent_image" ]; then
  say "scripts/images.txt has no line for the runtime stage (the agent image), so the model server check cannot run. Add back the line that ends in the word runtime, then run this script again."
  exit 1
fi
if [ "$use_host_model" = "yes" ]; then
  # Why: this asks the server on this computer for its model list, from a
  # throwaway container on omp-outside (the network the model-proxy uses).
  # /v1/models is answered by Ollama and by LM Studio alike.
  if ! podman run --rm --network omp-outside --env=NO_PROXY=host.containers.internal --entrypoint bun "$agent_image" \
    --eval "const r=await fetch('$model_upstream/v1/models',{signal:AbortSignal.timeout(10000)});if(!r.ok)process.exit(1)" >/dev/null 2>&1; then
    say "no model server answered at $model_upstream. Start one on this computer, then run this script again. For Ollama:"
    say "  1. Install it from https://ollama.com/download (or: brew install ollama)."
    say "  2. OLLAMA_CONTEXT_LENGTH=16384 OLLAMA_KEEP_ALIVE=30m ollama serve"
    say "  3. In another terminal, download a model: ollama pull qwen2.5:7b"
    say "For LM Studio, start its local server and run this script with: --host-ollama --host-port 1234"
    say "The agent cannot reach this server directly: only the model-proxy can, so it still only asks the proxy."
    exit 1
  fi
elif ! podman run --rm --network omp-outside --env=NO_PROXY=omp-ollama --entrypoint bun "$agent_image" \
  --eval 'const r=await fetch("http://omp-ollama:11434/api/tags",{signal:AbortSignal.timeout(10000)});if(!r.ok)process.exit(1)' >/dev/null 2>&1; then
  say "no model server answered at http://omp-ollama:11434. Start Ollama like this, then run this script again:"
  say "  1. podman run --detach --name omp-ollama --network omp-outside --env OLLAMA_CONTEXT_LENGTH=16384 --env OLLAMA_KEEP_ALIVE=30m --volume omp-ollama-models:/root/.ollama $OLLAMA_IMAGE"
  say "  2. Download the starter model (1.9 GB): podman exec omp-ollama ollama pull qwen2.5:3b"
  say "     For real work, pull a bigger model instead (see https://ollama.com/library)."
  say "Ollama is only on the omp-outside network, so the agent cannot reach it directly: it can only ask the model-proxy."
  say "Or use Ollama installed on this computer: run this script with --host-ollama."
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 5: start the three service pods
# ---------------------------------------------------------------------------

# Why: "podman kube play" reads a Kubernetes file and starts what it describes.
# --replace starts a fresh copy if an old one exists. A pod that is already
# running is left alone, so re-running this script does not interrupt anything.
# Arguments: the manifest name, then the networks to attach (the collector gets
# omp-internal only, so it has no route to the internet).
start_pod() {
  local name="$1"
  shift
  local network_flags=() network
  for network in "$@"; do
    network_flags+=(--network "$network")
  done
  if [ "$(podman pod inspect --format '{{.State}}' "$name-pod" 2>/dev/null || true)" = "Running" ]; then
    say "  $name is already running, skipping."
    return 0
  fi
  say "  starting $name ..."
  if ! podman kube play --replace "$REPO_ROOT/kube/$name.yaml" "${network_flags[@]}" >/dev/null; then
    say "starting $name failed. Run 'podman logs $name-pod-$name' to see why, then run this script again."
    exit 1
  fi
}

# Why: the model-proxy is the one pod whose settings can differ between runs (its
# upstream), so it gets its own start function. The proxy prints "upstream=..."
# in its first log line; if the running proxy already forwards to the address
# wanted now it is left alone, otherwise it is replaced (a running session loses
# the proxy for a few seconds). With a non-default upstream the manifest is
# changed on the fly and piped in, so kube/omp-model-proxy.yaml stays as it is.
start_model_proxy() {
  local pod_state running_upstream proxy_manifest
  pod_state="$(podman pod inspect --format '{{.State}}' omp-model-proxy-pod 2>/dev/null || true)"
  if [ "$pod_state" = "Running" ]; then
    running_upstream="$(podman logs omp-model-proxy-pod-omp-model-proxy 2>&1 | sed -n 's/.*omp-model-proxy: mode=.* upstream=\([^ ]*\) listen=.*/\1/p' | head -n 1)"
    if [ "$running_upstream" = "$model_upstream" ]; then
      say "  omp-model-proxy is already running and forwards to $model_upstream, skipping."
      return 0
    fi
    if [ -n "$running_upstream" ] || [ "$use_host_model" = "yes" ]; then
      say "  omp-model-proxy forwards to '${running_upstream:-an unknown address}', but $model_upstream is wanted, so it is replaced."
    else
      say "  omp-model-proxy is already running, skipping."
      return 0
    fi
  fi
  say "  starting omp-model-proxy (upstream $model_upstream) ..."
  # Why: if the "upstream" line in the manifest is ever reformatted, sed would
  # change nothing and the proxy would start with the WRONG upstream while this
  # script claims otherwise. So the result is checked before it is used.
  proxy_manifest="$(sed "s#\"upstream\": \"http://omp-ollama:11434\"#\"upstream\": \"$model_upstream\"#" "$REPO_ROOT/kube/omp-model-proxy.yaml")"
  if ! printf '%s\n' "$proxy_manifest" | grep --quiet --fixed-strings "\"upstream\": \"$model_upstream\""; then
    say "could not set the upstream in kube/omp-model-proxy.yaml: its \"upstream\" line has changed. Fix the sed line in start_model_proxy in this script, then run it again."
    exit 1
  fi
  if ! printf '%s\n' "$proxy_manifest" | podman kube play --replace - --network omp-internal --network omp-outside >/dev/null; then
    say "starting omp-model-proxy failed. Run 'podman logs omp-model-proxy-pod-omp-model-proxy' to see why, then run this script again."
    exit 1
  fi
}

say "step 5 of 6: starting the model-proxy, the egress proxy and the telemetry collector."
start_model_proxy
start_pod omp-egress omp-internal omp-outside
start_pod omp-otel-collector omp-internal

# ---------------------------------------------------------------------------
# Step 6: say what exists and what to do next
# ---------------------------------------------------------------------------

# Why: a beginner needs to see the result and the next step, not guess it.
say "step 6 of 6: done. These pods are running:"
podman pod ls --filter 'name=omp-' --format '  {{.Name}} ({{.Status}})' >&2
say "next step: 'cd' into a project folder and run 'scripts/omp.sh' to start the agent. To remove the pods later: 'bash scripts/setup.sh --down'."
