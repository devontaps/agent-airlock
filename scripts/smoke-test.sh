#!/usr/bin/env bash
#
# smoke-test.sh: runs the agent-airlock acceptance checks and prints PASS, FAIL
# or SKIP for each one, in plain sentences.
#
# How to run it, from the repository root:
#   bash scripts/smoke-test.sh                      run setup.sh, then every check
#   bash scripts/smoke-test.sh --no-setup           skip setup.sh (the services must already be running)
#   bash scripts/smoke-test.sh check_name ...       run only the named checks
#   bash scripts/smoke-test.sh --list               print the check names and stop
#
# Optional settings (all off by default, so the run uses the Ollama container and
# the starter model qwen2.5:3b):
#   AGENT_AIRLOCK_SMOKE_HOST_PORT=1234   use a model server on this computer (for
#                                        example LM Studio) at this port, as
#                                        "setup.sh --host-ollama --host-port" does
#   AGENT_AIRLOCK_SMOKE_MODEL=qwen2.5:7b the model the hello-world job uses (it
#                                        must be listed in models.yml and served)
#   AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT=2400 seconds the hello-world job may take
#
# It needs no API key. It uses throwaway things named omp-smoke-* (a state volume,
# containers and a temporary folder) and removes them when it ends. The exit code
# is 0 only if no check failed.
#
# How to add a check: write a function named check_<what_it_proves> below the
# marker "CHECKS GO BELOW THIS LINE", put "# Check #N" in a comment above it, and
# call pass, fail or skip inside it.
#
# Each check runs with "set -e" on: if a command inside it fails, the check stops
# and is reported as a FAIL, so it never reaches a later "pass". To handle an
# expected failure yourself, test the command with "if" or "||".
#
# The function name must be followed by "()"
# at the start of a line, because that is how the script finds the checks.

# Why: stop on errors and unset variables, so a typo fails loudly, not silently.
set -euo pipefail

# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------

# Why: the script must work no matter which folder it is started from.
SCRIPT_PATH="${BASH_SOURCE[0]}"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Why: the few things that differ between Linux, WSL and macOS (the clock, the
# pretend terminal, the hint when Podman cannot be reached) live in scripts/platform/.
# shellcheck source=scripts/platform/platform.sh
source "$SCRIPT_DIR/platform/platform.sh"

# Why: the agent image is the "runtime" line of scripts/images.txt, so its name is
# written down once, with the same loop as setup.sh. The "|| [ -n ... ]" part also
# reads a last line without a newline; blank and comment lines are skipped.
AGENT_IMAGE=""
while read -r image _ target || [ -n "$image" ]; do
  case "$image" in "" | "#"*) continue ;; esac
  if [ "${target:-}" = "runtime" ]; then
    AGENT_IMAGE="$image"
  fi
done < "$SCRIPT_DIR/images.txt"
if [ -z "$AGENT_IMAGE" ]; then
  printf "agent-airlock: scripts/images.txt has no line for the runtime stage (the agent image). Add back the line that ends in the word runtime.\n" >&2
  exit 2
fi

# Why: the optional settings described at the top. A bad value stops the run now,
# with a plain message, instead of failing in the middle of a long check.
SMOKE_HOST_PORT="${AGENT_AIRLOCK_SMOKE_HOST_PORT:-}"
SMOKE_MODEL="${AGENT_AIRLOCK_SMOKE_MODEL:-qwen2.5:3b}"
SMOKE_DEFAULT_MODEL="qwen2.5:3b"
if [ -n "$SMOKE_HOST_PORT" ]; then
  case "$SMOKE_HOST_PORT" in
    *[!0-9]*)
      printf "agent-airlock: AGENT_AIRLOCK_SMOKE_HOST_PORT is \"%s\", which is not a port number. Use digits only, for example 1234.\n" "$SMOKE_HOST_PORT" >&2
      exit 2
      ;;
  esac
  # Why: the same rule as setup.sh --host-port (1 to 65535), so a bad port stops here
  # with a plain message and not as a confusing failure inside a later check.
  if [ "${#SMOKE_HOST_PORT}" -gt 5 ] || [ "$SMOKE_HOST_PORT" -lt 1 ] || [ "$SMOKE_HOST_PORT" -gt 65535 ]; then
    printf "agent-airlock: AGENT_AIRLOCK_SMOKE_HOST_PORT is \"%s\", which is out of range. Use a port from 1 to 65535, for example 1234.\n" "$SMOKE_HOST_PORT" >&2
    exit 2
  fi
fi
case "${AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT:-900}" in
  "" | *[!0-9]* | 0)
    printf "agent-airlock: AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT is \"%s\", which is not a number of seconds. Use digits only, for example 3000.\n" "${AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT:-}" >&2
    exit 2
    ;;
esac
if ! [[ "$SMOKE_MODEL" =~ ^[A-Za-z0-9][A-Za-z0-9_.:-]*$ ]]; then
  printf "agent-airlock: AGENT_AIRLOCK_SMOKE_MODEL is \"%s\", which is not a model name. Use the name as models.yml lists it, for example qwen2.5:7b.\n" "$SMOKE_MODEL" >&2
  exit 2
fi
# Why: the model server the model-proxy forwards to, and the extra words
# setup.sh needs to be pointed at it. With no host port, the Ollama container.
if [ -n "$SMOKE_HOST_PORT" ]; then
  REAL_UPSTREAM="http://host.containers.internal:$SMOKE_HOST_PORT"
  SETUP_ARGS=(--host-ollama --host-port "$SMOKE_HOST_PORT")
else
  REAL_UPSTREAM="http://omp-ollama:11434"
  SETUP_ARGS=()
fi
SMOKE_STATE_VOLUME="omp-smoke-state"
# Why: check #6 needs a state volume that has never had a first run.
SMOKE_DEFAULTS_STATE_VOLUME="omp-smoke-state-defaults"

# Why: the shellcheck image is pinned to an exact tag so lint results never
# change by surprise. Other scripts and CI reuse this exact reference.
# The v0.11.0 tag was confirmed to exist on 2026-11-28 (pulled with podman).
export SHELLCHECK_IMAGE="docker.io/koalaman/shellcheck:v0.11.0"

# Why: check #27 reads kube/*.yaml with yq, a small YAML query tool, run in a
# container so nothing needs installing. Pinned for the same reason as above.
# The 4.54.3 tag was confirmed to exist on 2026-12-03 (pulled with podman).
YQ_IMAGE="docker.io/mikefarah/yq:4.54.3"

# Why: the folder where every throwaway file and folder is made, written as its
# real path ("pwd -P" resolves links). On macOS the temp folder is under /var,
# which is a link to /private/var. The checks compare paths as text, so they must
# all use the same spelling: always this one.
THROWAWAY_ROOT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"

# Why: each check runs in its own subshell, so plain counters would be lost.
# Instead pass, fail and skip each append one word to this results file, and the
# summary counts the words at the end. It is deleted by the exit trap.
RESULTS_FILE="$(mktemp "$THROWAWAY_ROOT/omp-smoke-results.XXXXXX")"

# Why: the egress checks replace the real proxy pod, so this file remembers (as
# "existed" or "absent") whether one was running, for cleanup() to restore.
EGRESS_RECORD="$RESULTS_FILE.egress"
# Why: the same for the collector checks, which replace the real collector pod.
COLLECTOR_RECORD="$RESULTS_FILE.collector"
# Why: the same for the model-proxy checks, which replace the real model-proxy pod.
MODEL_PROXY_RECORD="$RESULTS_FILE.modelproxy"
# Why: the hello-world job checks write their results into the real
# omp-job-results volume. This file remembers (as "existed" or "absent") whether
# that volume was there before, so cleanup() removes it only if a check made it.
JOB_RESULTS_RECORD="$RESULTS_FILE.jobresults"
# Why: checks #23 and #28 (job part) look at the same run of the job; the first
# one runs it and saves what it found in this folder, the second reads it.
HOSTILE_JOB_FOLDER="$RESULTS_FILE.hostilejob"

# ---------------------------------------------------------------------------
# Helpers every check uses
# ---------------------------------------------------------------------------

# Why: a check reports success with one full sentence a beginner understands.
pass() {
  echo PASS >>"$RESULTS_FILE"
  printf 'PASS: %s\n' "$1"
}

# Why: a failure must say what broke (argument 1) and where to look next
# (argument 2). It returns 0 on purpose, so the script keeps running the other
# checks; the failure is remembered in the results file and in the exit code.
fail() {
  echo FAIL >>"$RESULTS_FILE"
  printf 'FAIL: %s\n      Where to look next: %s\n' "$1" "${2:-the check function in scripts/smoke-test.sh}"
}

# Why: some checks cannot run yet (for example, a tool is missing). Saying so is
# honest; silently passing would not be.
skip() {
  echo SKIP >>"$RESULTS_FILE"
  printf 'SKIP: %s\n' "$1"
}

# Why: how many times a word (PASS, FAIL or SKIP) was recorded so far.
count_results() {
  grep --count --line-regexp "$1" "$RESULTS_FILE" || true
}

# Why: every error from this script starts with "agent-airlock:" and goes to
# stderr, like the rest of the project.
die() {
  printf 'agent-airlock: %s\n' "$1" >&2
  exit 2
}

# Why: checks that need a project folder get a fresh one that is deleted
# afterwards. The path is printed so a check can capture it with $(...).
# The exit trap deletes every omp-smoke.* folder in the temp folder.
# Why: the path printed is the real one ("pwd -P" resolves links). On macOS the
# temp folder is under /var, which is a link to /private/var, and omp.sh prints
# the real path; the checks that compare paths need both to agree.
make_throwaway_folder() {
  local folder
  # Why: "|| return 1" is needed. If mktemp failed, $folder would be empty, and
  # "cd" with an empty name stays where it is, so the function would print the
  # repository folder, and a check could then write into the real repository.
  folder="$(mktemp -d "$THROWAWAY_ROOT/omp-smoke.XXXXXX")" || return 1
  (cd -- "$folder" && pwd -P)
}

# Why: run a command, but stop it if it takes too long. The "timeout" program
# is part of GNU coreutils and is not on macOS, so this does the same in plain
# bash: it checks once a second whether the command is still running.
# Returns the command's own exit code, or 124 when it was stopped for taking too long.
# Usage: run_with_timeout <seconds> <command> [arguments...]
run_with_timeout() {
  local seconds="$1" waited=0 command_pid status=0
  shift
  "$@" &
  command_pid=$!
  while kill -0 "$command_pid" 2>/dev/null; do
    if [ "$waited" -ge "$seconds" ]; then
      kill "$command_pid" 2>/dev/null || true
      wait "$command_pid" 2>/dev/null || true
      return 124
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$command_pid" || status=$?
  return "$status"
}

# Why: run the agent image the same way omp.sh will, using the security flags
# from scripts/agent-flags.sh, so a check tests the real setup.
#
# Usage: run_agent [podman args...] -- [omp args...]
#   Everything before "--" goes to podman (extra --volume, --env, --entrypoint...).
#   Everything after "--" goes to omp. With no "--", all arguments go to omp.
# The state volume is the throwaway omp-smoke-state. Output goes to stdout and
# stderr as usual, and the exit code is the container's.
run_agent() {
  local flags_file="$SCRIPT_DIR/agent-flags.sh"
  if [ ! -f "$flags_file" ]; then
    # Why: print the problem on stderr and return non-zero; the calling check
    # decides what to do. (A fail line printed here would be lost when a check
    # captures run_agent's output with $(...).)
    printf %s\\n "agent-airlock: the agent flags file scripts/agent-flags.sh is missing, so the agent could not be started. Restore it from git (git checkout -- scripts/agent-flags.sh), then try again." >&2
    return 1
  fi
  # Why: the file is only needed when a check starts the agent, so it is loaded
  # here and not at the top of the script.
  # shellcheck source=/dev/null
  source "$flags_file"

  local podman_args=() omp_args=() seen_separator=0 arg
  for arg in "$@"; do
    if [ "$seen_separator" -eq 0 ] && [ "$arg" = "--" ]; then
      seen_separator=1
    elif [ "$seen_separator" -eq 1 ]; then
      omp_args+=("$arg")
    else
      podman_args+=("$arg")
    fi
  done
  # Why: with no "--" the caller only gave omp arguments.
  if [ "$seen_separator" -eq 0 ]; then
    omp_args=("${podman_args[@]+"${podman_args[@]}"}")
    podman_args=()
  fi

  # Why: the "[@]+" form lets an empty list through. Without it, the bash that
  # ships with macOS (3.2) stops with "unbound variable" when a list is empty.
  # shellcheck disable=SC2154 # these names are defined by agent-flags.sh, sourced above
  podman run --rm --init \
    "${omp_agent_security_flags[@]}" \
    "$(omp_agent_memory_flag "$DEFAULT_SESSION_SIZE")" \
    "${omp_agent_environment[@]}" \
    --volume="$SMOKE_STATE_VOLUME:/home/omp/.omp:U" \
    "${podman_args[@]+"${podman_args[@]}"}" \
    "$AGENT_IMAGE" "${omp_args[@]+"${omp_args[@]}"}"
}

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------

# Why: whatever happens (pass, fail, Ctrl-C), remove everything named omp-smoke-*
# so the machine is left as it was found. Errors are ignored: things may already be gone.
cleanup() {
  local names folder
  names="$(podman ps --all --quiet --filter 'name=omp-smoke-' 2>/dev/null || true)"
  if [ -n "$names" ]; then
    # shellcheck disable=SC2086 # the IDs are plain words; splitting is wanted
    podman rm --force $names >/dev/null 2>&1 || true
  fi
  # Why: the omp.sh checks start agents named omp-agent-<number>. Only the ones
  # using the throwaway state volume are this script's; a session of yours
  # (on omp-state) is left alone.
  names="$(podman ps --all --quiet --filter "volume=$SMOKE_STATE_VOLUME" 2>/dev/null || true)"
  if [ -n "$names" ]; then
    # shellcheck disable=SC2086 # the IDs are plain words; splitting is wanted
    podman rm --force $names >/dev/null 2>&1 || true
  fi
  # Why: the egress checks play a throwaway copy of the proxy manifest inside an
  # omp-smoke.* folder (the model-proxy checks do the same); take each one down
  # before the folders are deleted.
  for folder in "$THROWAWAY_ROOT"/omp-smoke.*; do
    if [ -f "$folder/omp-egress.yaml" ]; then
      podman kube down "$folder/omp-egress.yaml" >/dev/null 2>&1 || true
    fi
    if [ -f "$folder/omp-model-proxy.yaml" ]; then
      podman kube down "$folder/omp-model-proxy.yaml" >/dev/null 2>&1 || true
    fi
  done
  # Why: the hello-world job checks leave no pod behind on success, but a check
  # stopped half-way might. The job's pod (and its emptyDir volumes) go, and
  # omp-job-results goes only if a check created it.
  if [ -f "$JOB_RESULTS_RECORD" ]; then
    remove_job_pod
    if [ "$(cat "$JOB_RESULTS_RECORD")" = absent ]; then
      podman volume rm --force "$JOB_RESULTS_VOLUME" >/dev/null 2>&1 || true
    fi
  fi
  # Why: if a real egress proxy was running before the checks, play the real
  # manifest again so it comes back with its real allowlist.
  if [ -f "$EGRESS_RECORD" ] && [ "$(cat "$EGRESS_RECORD")" = existed ]; then
    podman kube play --replace "$REPO_ROOT/kube/omp-egress.yaml" --network omp-internal --network omp-outside >/dev/null 2>&1 || true
  fi
  # Why: the collector checks play the real kube/omp-otel-collector.yaml. If a
  # real collector was running before, play it again (a fresh start, on
  # omp-internal only); if there was none, take the test one down.
  if [ -f "$COLLECTOR_RECORD" ]; then
    if [ "$(cat "$COLLECTOR_RECORD")" = existed ]; then
      podman kube play --replace "$REPO_ROOT/kube/omp-otel-collector.yaml" --network omp-internal >/dev/null 2>&1 || true
    else
      podman kube down "$REPO_ROOT/kube/omp-otel-collector.yaml" >/dev/null 2>&1 || true
    fi
  fi
  # Why: the model-proxy checks play a throwaway copy of kube/omp-model-proxy.yaml
  # (taken down above with the other omp-smoke.* manifests). If a real
  # model-proxy was running before, play the real manifest again, on both networks.
  if [ -f "$MODEL_PROXY_RECORD" ] && [ "$(cat "$MODEL_PROXY_RECORD")" = existed ]; then
    podman kube play --replace "$REPO_ROOT/kube/omp-model-proxy.yaml" --network omp-internal --network omp-outside >/dev/null 2>&1 || true
  fi
  podman volume rm --force "$SMOKE_STATE_VOLUME" "$SMOKE_DEFAULTS_STATE_VOLUME" >/dev/null 2>&1 || true
  rm -f -- "$RESULTS_FILE" "$EGRESS_RECORD" "$COLLECTOR_RECORD" "$MODEL_PROXY_RECORD" "$JOB_RESULTS_RECORD"
  rm -rf -- "$HOSTILE_JOB_FOLDER"
  for folder in "$THROWAWAY_ROOT"/omp-smoke.*; do
    if [ -d "$folder" ]; then
      rm -rf -- "$folder"
    fi
  done
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# CHECKS GO BELOW THIS LINE
# ---------------------------------------------------------------------------

# Check #1
# Why: the images are the product. If a build fails, nothing else can be tested.
# This builds all five images with Podman and tags them with the names the rest
# of the project uses: the three stages of the root Containerfile (agent,
# browser, egress proxy), the model-proxy and the telemetry collector.
check_images_build() {
  local image folder target log
  local target_flags=()
  log="$(make_throwaway_folder)/build.log"
  # Why: one line per image, read from scripts/images.txt (shared with
  # setup.sh): its name, its build folder, and the Containerfile stage to build.
  while read -r image folder target || [ -n "$image" ]; do
    # Why: skip blank lines and comment lines in the list.
    case "$image" in "" | "#"*) continue ;; esac
    target_flags=()
    if [ "$target" != "-" ]; then
      target_flags=(--target "$target")
    fi
    # Why: "</dev/null" keeps podman from reading the image list below as its input.
    if ! podman build "${target_flags[@]+"${target_flags[@]}"}" --tag "$image" "$folder" </dev/null >"$log" 2>&1; then
      fail "The image $image (from the folder '$folder') did not build with Podman, so the checks that need it cannot run." \
        "the Containerfile in '$folder', and the end of the build output: $(tail -n 3 "$log" | tr '\n' ' ')"
      return 0
    fi
  done < "$SCRIPT_DIR/images.txt"
  pass "All five images build with Podman: the agent, the browser, the egress proxy, the model-proxy and the telemetry collector (Docker is tried in CI)."
}

# Check #2
# Why: a build must never quietly install a different omp than the one pinned.
# This copies only what the "install" stage needs into a throwaway folder,
# changes the omp version in package.json so it no longer matches bun.lock, and
# builds. A build that stops with bun's "changed since bun.lock was saved"
# message proves the lockfile is enforced.
check_lockfile_is_enforced() {
  local folder output status input
  # Why: without the Containerfile there is nothing to build, so say what is
  # missing and which task adds it, instead of failing in a confusing way.
  if [ ! -f Containerfile ]; then
    fail "The build cannot be tried because the Containerfile is missing. Restore it from git, then run this check again." \
      "the Containerfile at the repository root"
    return 0
  fi

  # Why: a throwaway folder keeps the real package.json and bun.lock untouched.
  folder="$(make_throwaway_folder)"
  for input in package.json bun.lock Containerfile .containerignore; do
    cp -- "$input" "$folder/$input"
  done

  # Why: 19.2.0 differs from the pinned 19.2.1, so it can not match bun.lock.
  # (Written to a second file and moved back: "sed -i" takes different arguments
  # on Linux and macOS, so it is not used.)
  sed 's/"19\.2\.1"/"19.2.0"/' "$folder/package.json" >"$folder/package.json.new"
  mv "$folder/package.json.new" "$folder/package.json"
  if ! grep --quiet '"19\.2\.0"' "$folder/package.json"; then
    fail "The check could not change the omp version in its copy of package.json, so it proved nothing. Is the pinned version still 19.2.1?" \
      "the sed line in check_lockfile_is_enforced and the version in package.json"
    return 0
  fi

  # Why: "--target install" builds only the stage that runs bun install, so later
  # stages (which copy other files) are not needed. A failing build is expected,
  # so it is tested with "if"; "set -e" would otherwise stop the check here.
  status=0
  output="$(podman build --target install "$folder" 2>&1)" || status=$?

  if [ "$status" -ne 0 ] && printf '%s' "$output" | grep --quiet 'changed since bun.lock was saved'; then
    pass "The build refuses to install when package.json no longer matches bun.lock, so the pinned omp version cannot change quietly."
  elif [ "$status" -eq 0 ]; then
    fail "The build succeeded even though package.json no longer matched bun.lock, so the lockfile is not enforced." \
      "the bun install line in the install stage of the Containerfile (it needs --frozen-lockfile)"
  else
    fail "The build failed, but not with bun's 'changed since bun.lock was saved' message, so it is not proven that the lockfile is the reason." \
      "the build output: $(printf '%s' "$output" | tail -n 3 | tr '\n' ' ')"
  fi
}

# Check #3
# Why: the image must contain exactly the omp version pinned in package.json.
# The version is read from package.json so the check never goes out of date.
# The agent is started with its real flags (a bare "podman run" is refused by
# the entrypoint on purpose, because it has no memory folder); stderr is thrown
# away because the entrypoint's messages go there, and only stdout must match.
check_version_is_exactly_package_version() {
  local pinned output errors_file status=0
  pinned="$(sed -n 's/.*"@oh-my-pi\/pi-coding-agent": *"\([^"]*\)".*/\1/p' package.json)"
  if [ -z "$pinned" ]; then
    fail "The omp version could not be read from package.json." "package.json and the sed line in check_version_is_exactly_package_version"
    return 0
  fi
  # Why: stderr goes to a file (not mixed into stdout) so a failure can show it.
  errors_file="$(make_throwaway_folder)/version-errors.txt"
  output="$(run_agent -- --version 2>"$errors_file")" || status=$?
  if [ "$status" -eq 0 ] && [ "$output" = "omp/$pinned" ]; then
    pass "The image prints exactly 'omp/$pinned' and nothing else, matching package.json."
  else
    fail "The image printed '$output' (exit code $status) instead of the single line 'omp/$pinned'." \
      "the Containerfile install stage, entrypoint.sh (it must print nothing on stdout) and package.json; stderr was: $(tail -n 3 "$errors_file" | tr '\n' ' ')"
  fi
}

# Check #4
# Why: the agent must not be root, and omp must find its settings in /home/omp.
check_user_and_home() {
  local output
  # shellcheck disable=SC2016 # $HOME must be expanded inside the container, not here
  output="$(run_agent --entrypoint=sh -- -c 'id -u; printf %s\\n "$HOME"')"
  if [ "$output" = "$(printf '10001\n/home/omp')" ]; then
    pass "Inside the container the user is 10001 (not root) and the home folder is /home/omp."
  else
    fail "Expected user 10001 and home /home/omp but got: $(printf '%s' "$output" | tr '\n' ' ')" \
      "the user and ENV HOME lines in the Containerfile, and --userns in scripts/agent-flags.sh"
  fi
}

# Check #5
# Why: files the agent writes into your project must belong to you, not to root
# or to some other number, or you could not edit or delete them afterwards.
check_files_are_owned_by_you() {
  local folder
  folder="$(make_throwaway_folder)"
  # Why: if the agent cannot even create the file, say so plainly instead of
  # letting the ownership test fail with no explanation.
  if ! run_agent --volume="$folder:/workspace:Z" --entrypoint=sh -- -c 'touch /workspace/made-by-agent'; then
    fail "The agent could not create a file in /workspace, so file ownership could not be checked." \
      "the messages above, the /workspace mount in this check, and --userns in scripts/agent-flags.sh"
    return 0
  fi
  # Why: "[ -O file ]" is true when you own the file. It works the same on Linux
  # and macOS, unlike "stat", whose options differ between them.
  if [ -O "$folder/made-by-agent" ]; then
    pass "A file the agent creates in /workspace belongs to you on the host (user $(id -u))."
  else
    fail "A file made by the agent is not owned by you on the host (you are user $(id -u))." \
      "--userns=keep-id in scripts/agent-flags.sh"
  fi
}

# Check #6
# Why: starter settings must be copied once, never overwrite your changes, and
# never copy secrets. A throwaway defaults folder (with a config.yml and a .env)
# replaces the image's own, and a fresh state volume gives a true first run.
# SMOKE_STATE_VOLUME is changed for this check only (run_agent reads it when called).
check_starter_settings_are_copied_once() {
  local defaults first second value listing
  local SMOKE_STATE_VOLUME="$SMOKE_DEFAULTS_STATE_VOLUME"
  defaults="$(make_throwaway_folder)"
  printf 'tools:\n  approvalMode: write\n' >"$defaults/config.yml"
  printf 'SECRET=should-never-be-copied\n' >"$defaults/.env"

  first="$(run_agent --volume="$defaults:/etc/omp/defaults:ro,Z" -- config get tools.approvalMode 2>&1)"
  run_agent --volume="$defaults:/etc/omp/defaults:ro,Z" -- config set tools.approvalMode yolo >/dev/null 2>&1
  second="$(run_agent --volume="$defaults:/etc/omp/defaults:ro,Z" -- config get tools.approvalMode 2>&1)"
  listing="$(run_agent --entrypoint=sh -- -c 'ls -A /home/omp/.omp/agent')"
  value="$(printf '%s\n' "$second" | tail -n 1)"

  if ! printf '%s' "$first" | grep --quiet 'adding starter config.yml'; then
    fail "The first run did not add the starter config.yml." "entrypoint.sh and the defaults folder; output was: $first"
  elif ! printf '%s' "$second" | grep --quiet 'keeping your existing config.yml' || [ "$value" != "yolo" ]; then
    fail "The second run did not keep the changed config.yml (value is '$value')." "entrypoint.sh; output was: $second"
  elif printf '%s\n' "$listing" | grep --quiet --fixed-strings --line-regexp '.env'; then
    fail "A .env file from the defaults folder was copied into the settings folder, which could leak secrets." "the dotfile rule in entrypoint.sh"
  else
    pass "Starter settings are copied on the first run, kept after you change them, and a .env file is never copied."
  fi
}

# Check #7
# Why: a setting you change must still be there next time the agent starts.
check_settings_persist() {
  local value
  run_agent -- config set startup.quiet true >/dev/null 2>&1
  value="$(run_agent -- config get startup.quiet 2>/dev/null)"
  if [ "$value" = "true" ]; then
    pass "A setting changed with 'config set' in one run is still 'true' in the next run."
  else
    fail "After 'config set startup.quiet true', a new container printed '$value' instead of 'true'." \
      "the state volume mount in run_agent and the agent folder permissions in the Containerfile"
  fi
}

# ---------------------------------------------------------------------------
# Helpers for the egress proxy checks (#9, #10 and two more)
# ---------------------------------------------------------------------------

# Why: some checks replace a real pod (the egress proxy, the collector) with a
# test one of the same name. Before the first replace, this writes "existed" or
# "absent" into a record file, so cleanup() knows whether to bring the real pod
# back. A file is used because each check runs in its own subshell. Later calls
# change nothing, so the record always describes the machine before the checks.
# Usage: remember_real_pod <pod name> <record file>
remember_real_pod() {
  if [ -f "$2" ]; then
    return 0
  fi
  if podman pod exists "$1"; then
    echo existed >"$2"
  else
    echo absent >"$2"
  fi
}

# Why: the egress checks need the proxy running with an allowlist of their own.
# This plays a throwaway copy of kube/omp-egress.yaml (so the real file is never
# changed) with the allowlist text from argument 1. It keeps the name
# "omp-egress" because the agent finds the proxy by that name. The text is a
# YAML double-quoted string, so "\n" is a new line and "\r" a Windows line ending.
# NOTE: these checks briefly REPLACE the real egress proxy if one is running.
# The agent's flags fix the proxy's name (HTTPS_PROXY=http://omp-egress:8888), so
# the test proxy must use that name too. The first call records whether the real
# pod omp-egress-pod existed (in $EGRESS_RECORD, a file, so it survives the
# per-check subshells); cleanup() then plays the real kube/omp-egress.yaml again,
# or just takes the throwaway down if there was no real proxy.
# Usage: start_egress '<allowlist text>'
start_egress() {
  local allowlist="$1" folder manifest line
  # Why: remember once, before the first replace, whether a real proxy exists.
  remember_real_pod omp-egress-pod "$EGRESS_RECORD"
  folder="$(make_throwaway_folder)"
  manifest="$folder/omp-egress.yaml"
  # Why: "allowlist: \"\"" is the one line of the real manifest that holds the
  # list; swapping it for the test list is the only difference.
  # A loop with printf is used (not bash's ${var/old/new}), because that form
  # treats "&" in the new text specially and would corrupt a list containing one.
  while IFS= read -r line; do
    if [ "$line" = '  allowlist: ""' ]; then
      printf '  allowlist: "%s"\n' "$allowlist"
    else
      printf '%s\n' "$line"
    fi
  done <"$REPO_ROOT/kube/omp-egress.yaml" >"$manifest"
  if ! grep --quiet --fixed-strings "allowlist: \"$allowlist\"" "$manifest"; then
    echo "agent-airlock: the throwaway manifest did not get the test allowlist. Is the line '  allowlist: \"\"' still in kube/omp-egress.yaml?" >&2
    return 1
  fi
  podman kube play --replace "$manifest" --network omp-internal --network omp-outside >/dev/null
  # Why: tinyproxy prints this line once it is ready to accept connections.
  local waited=0
  until podman logs omp-egress-pod-omp-egress 2>&1 | grep --quiet 'Accepting connections'; do
    waited=$((waited + 1))
    if [ "$waited" -gt 30 ]; then
      echo "agent-airlock: the egress proxy did not start within 30 seconds. Run 'podman logs omp-egress-pod-omp-egress' to see why." >&2
      return 1
    fi
    sleep 1
  done
}

# Why: from inside the agent container, ask for a web page the way omp would:
# through the proxy named in HTTPS_PROXY. The agent image has no curl, so this
# runs Bun (which obeys HTTPS_PROXY) with --entrypoint=bun and a one-line
# script: it fetches the address in the URL variable, prints "status 200" (or
# similar) on success and "refused ..." with the reason otherwise, and gives up
# after 15 seconds. The exit code is 0 only when a page came back.
# Usage: agent_fetch https://example.com
agent_fetch() {
  run_agent --env="URL=$1" --entrypoint=bun -- --eval \
    "fetch(process.env.URL,{signal:AbortSignal.timeout(15000)}).then(r=>console.log('status '+r.status),e=>{console.log('refused '+e.message);process.exit(3)})"
}

# Why: true (exit 0) when the agent can fetch the address, false when it cannot.
# The output is thrown away; a check only needs to know whether it worked.
agent_can_fetch() {
  agent_fetch "$1" >/dev/null 2>&1
}

# Check #9
# Why: the whole design is "nothing gets out unless allowed". With the shipped,
# empty allowlist, no site may be reachable through the proxy.
check_egress_refuses_everything_by_default() {
  start_egress ''
  # Why: a refusal is only proof if the proxy itself said no (not if it was unreachable).
  local reached=0 proxy_log
  agent_can_fetch https://example.com && reached=1
  agent_can_fetch https://github.com && reached=1
  # Why: the log is read into a variable first. Piping "podman logs" straight
  # into "grep --quiet" can fail by accident under "pipefail" (grep stops at the
  # first match and podman is cut off), which reported a refusal as missing.
  proxy_log="$(podman logs omp-egress-pod-omp-egress 2>&1)"
  if [ "$reached" -eq 1 ]; then
    fail "With an empty allowlist the agent still reached a website through the proxy, so egress is not deny-all." \
      "FilterDefaultDeny and FilterType in egress/tinyproxy.conf, and the allowlist in kube/omp-egress.yaml"
  elif ! printf '%s' "$proxy_log" | grep --quiet 'refused on filtered domain "example.com"' \
    || ! printf '%s' "$proxy_log" | grep --quiet 'refused on filtered domain "github.com"'; then
    fail "The requests failed, but the proxy log has no refusal for example.com and github.com, so the proxy may simply have been unreachable." \
      "podman logs omp-egress-pod-omp-egress, and the network and name of the proxy pod"
  else
    pass "With the empty allowlist, the agent cannot reach example.com or github.com through the proxy."
  fi
}

# Check #10
# Why: a listed domain must work, and look-alikes must not. example.com.evil.org
# starts with a listed name but belongs to someone else.
check_allowlist_allows_only_listed_domains() {
  start_egress 'example.com\n'
  if ! agent_can_fetch https://example.com; then
    fail "example.com is on the allowlist, but the agent could not reach it through the proxy (does this machine have internet?)." \
      "podman logs omp-egress-pod-omp-egress, and the Filter lines in egress/tinyproxy.conf"
  elif agent_can_fetch https://github.com; then
    fail "github.com is not on the allowlist, but the agent reached it." "FilterDefaultDeny in egress/tinyproxy.conf"
  elif agent_can_fetch https://example.com.evil.org; then
    fail "example.com.evil.org is not on the allowlist, but the agent reached it, so the match is too loose." \
      "FilterType in egress/tinyproxy.conf"
  else
    pass "With example.com listed, it works, while github.com and example.com.evil.org are still refused."
  fi
}

# Check (egress, messy allowlist lines)
# Why: people edit the allowlist by hand. A trailing space, a Windows line
# ending, a blank line or a comment must neither block a listed domain nor
# let an unlisted one through, and must not crash the proxy.
check_allowlist_tolerates_messy_lines() {
  start_egress '# my allowed sites\n\nexample.com \r\n\r\n# end\n'
  if ! agent_can_fetch https://example.com; then
    fail "example.com, written with a trailing space and a Windows line ending, was not allowed through the proxy." \
      "how tinyproxy reads the allowlist; a small start-up step that cleans the file may be needed"
  elif agent_can_fetch https://github.com; then
    fail "github.com is not on the allowlist, but the agent reached it when the file had messy lines." \
      "the allowlist handling in egress/tinyproxy.conf"
  elif [ "$(podman inspect --format '{{.State.Running}}' omp-egress-pod-omp-egress)" != "true" ]; then
    fail "The proxy stopped running after reading a messy allowlist." "podman logs omp-egress-pod-omp-egress"
  else
    pass "A trailing space, a Windows line ending, a blank line and comments in the allowlist change nothing: example.com works, github.com does not, and the proxy keeps running."
  fi
}

# Check (egress, refused-domain log)
# Why: users learn what to allow by reading what the agent tried to reach, so
# every refusal must be in the proxy's log with the domain's name.
check_egress_logs_refused_domains() {
  start_egress ''
  agent_can_fetch https://github.com || true
  if podman logs omp-egress-pod-omp-egress 2>&1 | grep --quiet 'refused on filtered domain "github.com"'; then
    pass "The proxy log names the refused domain: refused on filtered domain \"github.com\"."
  else
    fail "The proxy log has no line 'refused on filtered domain \"github.com\"' after a refused request." \
      "LogLevel in egress/tinyproxy.conf, then: podman logs omp-egress-pod-omp-egress"
  fi
}

# ---------------------------------------------------------------------------
# Helpers for the telemetry collector checks (#23)
# ---------------------------------------------------------------------------

# Why: the collector checks need a freshly started collector, so its log holds
# only what the check sends. This plays the real kube/omp-otel-collector.yaml
# (nothing in it needs changing for a test) on omp-internal only, the one
# network it ever joins, and waits until the collector says it is ready.
# NOTE: like the egress checks, this briefly REPLACES the real collector if one
# is running: the agent's flags fix its name (http://omp-otel-collector:4318).
# The first call records whether the real pod existed, and cleanup() restores it.
# Usage: start_collector
start_collector() {
  remember_real_pod omp-otel-collector-pod "$COLLECTOR_RECORD"
  podman kube play --replace "$REPO_ROOT/kube/omp-otel-collector.yaml" --network omp-internal >/dev/null
  # Why: the collector prints this line once every pipeline is running.
  local waited=0
  until podman logs omp-otel-collector-pod-omp-otel-collector 2>&1 | grep --quiet 'Everything is ready'; do
    waited=$((waited + 1))
    if [ "$waited" -gt 30 ]; then
      echo "agent-airlock: the telemetry collector did not start within 30 seconds. Run 'podman logs omp-otel-collector-pod-omp-otel-collector' to see why." >&2
      return 1
    fi
    sleep 1
  done
}

# Why: from inside an agent container, open a plain network connection (no
# proxy, no web request) to the host and port given, the way any program could.
# The agent image has no shell tools for this, so Bun runs a one-line script:
# it prints "connected" and exits 0 when the connection opens, or prints
# "refused ..." and exits 3 when it fails or takes longer than 10 seconds.
# Usage: agent_can_connect <host> <port>
agent_can_connect() {
  run_agent --env="HOST=$1" --env="PORT=$2" --entrypoint=bun -- --eval \
    "setTimeout(()=>{console.log('refused timeout');process.exit(3)},10000);Bun.connect({hostname:process.env.HOST,port:Number(process.env.PORT),socket:{data(){},open(s){console.log('connected');s.end();process.exit(0)}}}).catch(e=>{console.log('refused '+e.message);process.exit(3)})" \
    >/dev/null 2>&1
}

# Check #23 (collector part)
# Why: the collector is the second lock on telemetry: whatever any program in
# the agent's container sends, only allowlisted attributes may reach its log.
# tests/otlp-marker-sender.ts puts a forbidden attribute with a marker text at
# every level (resource, scope, span, span event, span link, metric data point,
# exemplar), in a span status message and in a log record body, plus the
# allowlisted token count gen_ai.usage.input_tokens = 42. Afterwards the marker
# must appear nowhere in the collector's log, and the token count must.
check_collector_keeps_only_allowlisted_fields() {
  local marker="OMP_SMOKE_MARKER_8461" sender_output waited=0 collector_log
  start_collector
  # Why: the sender is not in the image, so the tests folder is mounted
  # read-only and Bun runs it directly. It exits non-zero if the collector did
  # not accept the traces or the metrics.
  if ! sender_output="$(run_agent --volume="$REPO_ROOT/tests:/tests:ro,z" --entrypoint=bun -- /tests/otlp-marker-sender.ts 2>&1)"; then
    fail "The test sender could not deliver its traces and metrics to the collector, so nothing was proven." \
      "the sender's output: $(printf '%s' "$sender_output" | tail -n 3 | tr '\n' ' ')"
    return 0
  fi
  # Why: the debug exporter holds data for a moment to group it before writing
  # it, so wait (up to 30 seconds) until both the span's token count and
  # the test metric are in the log, instead of sleeping a fixed time.
  until collector_log="$(podman logs omp-otel-collector-pod-omp-otel-collector 2>&1)" \
    && printf '%s' "$collector_log" | grep --quiet 'gen_ai.usage.input_tokens' \
    && printf '%s' "$collector_log" | grep --quiet 'omp.smoke.marker.metric'; do
    waited=$((waited + 1))
    if [ "$waited" -gt 30 ]; then
      break
    fi
    sleep 1
  done
  if printf '%s' "$collector_log" | grep --quiet --fixed-strings "$marker"; then
    fail "The marker text $marker reached the collector's log, so a forbidden field got past the allowlist." \
      "podman logs omp-otel-collector-pod-omp-otel-collector (search for $marker), then the processors in kube/omp-otel-collector.yaml"
  elif ! printf '%s' "$collector_log" | grep --quiet 'gen_ai.usage.input_tokens: Int(42)'; then
    fail "The allowlisted token count gen_ai.usage.input_tokens = 42 did not reach the collector's log within 30 seconds." \
      "podman logs omp-otel-collector-pod-omp-otel-collector, and allowed_keys in kube/omp-otel-collector.yaml"
  elif ! printf '%s' "$collector_log" | grep --quiet 'omp.smoke.marker.metric'; then
    fail "The test metric did not reach the collector's log within 30 seconds, so the metric levels were not proven." \
      "podman logs omp-otel-collector-pod-omp-otel-collector, and the metrics pipeline in kube/omp-otel-collector.yaml"
  else
    pass "The collector dropped the forbidden field at every level (and the status message, the log record and the link), while the allowlisted token count gen_ai.usage.input_tokens = 42 got through."
  fi
}

# Check #23 (last clause)
# Why: in Phase 1 telemetry must have no way out of this machine. The collector
# image has no shell to test from, so a throwaway agent container is put in the
# same network position (omp-internal only) and tries to connect out directly.
# As a control, it must still reach the collector itself, so a failure really
# means "no route out" and not "the test program is broken".
check_collector_has_no_internet() {
  local networks
  start_collector
  networks="$(podman pod inspect --format '{{range .InfraConfig.Networks}}{{.}} {{end}}' omp-otel-collector-pod)"
  if [ "$networks" != "omp-internal " ]; then
    fail "The collector pod is attached to the networks '$networks', not to omp-internal alone, so it may have a route to the internet." \
      "the 'podman kube play' line in start_collector and in setup.sh (only --network omp-internal)"
  elif ! agent_can_connect omp-otel-collector 4318; then
    fail "A container on omp-internal could not reach the collector on port 4318, so the no-internet test proves nothing." \
      "podman logs omp-otel-collector-pod-omp-otel-collector, and the Service in kube/omp-otel-collector.yaml"
  elif agent_can_connect 1.1.1.1 443 || agent_can_connect example.com 443; then
    fail "A container on omp-internal (where the collector is) connected straight to the internet." \
      "how omp-internal was created: it must be 'podman network create --internal omp-internal'"
  else
    pass "The collector is on omp-internal only, and from there a direct connection to the internet (1.1.1.1, example.com) fails."
  fi
}

# ---------------------------------------------------------------------------
# Helpers for the model-proxy checks (#12, #13, #24)
# ---------------------------------------------------------------------------

# Why: the echo upstream (tests/echo-upstream.ts) listens on this port, and the
# throwaway model-proxy's upstream address names it.
ECHO_PORT=9000

# Why: the model-proxy checks need a proxy they can point anywhere. This plays
# a throwaway copy of kube/omp-model-proxy.yaml (so the real file is never
# changed) on both networks, and waits until it prints its start-up line. With
# no argument the copy keeps the real upstream; with an address as argument 1,
# that address replaces it. The copy keeps the name "omp-model-proxy" because
# the agent finds the proxy by that name.
# NOTE: like the egress checks, this briefly REPLACES the real model-proxy if
# one is running. The first call records whether the real pod existed, and
# cleanup() plays the real manifest again.
# Usage: start_model_proxy [upstream address]
start_model_proxy() {
  local upstream="${1:-}" folder manifest line
  # Why: with a model server on this computer, "the real upstream" is that one.
  if [ -z "$upstream" ] && [ -n "$SMOKE_HOST_PORT" ]; then
    upstream="$REAL_UPSTREAM"
  fi
  remember_real_pod omp-model-proxy-pod "$MODEL_PROXY_RECORD"
  folder="$(make_throwaway_folder)"
  manifest="$folder/omp-model-proxy.yaml"
  # Why: the "upstream" line is the only one that differs. A loop with printf is
  # used (not sed), so an address with special characters cannot corrupt the file.
  while IFS= read -r line; do
    if [ -n "$upstream" ] && [ "${line#*\"upstream\":}" != "$line" ]; then
      printf '      "upstream": "%s",\n' "$upstream"
    else
      printf '%s\n' "$line"
    fi
  done <"$REPO_ROOT/kube/omp-model-proxy.yaml" >"$manifest"
  if [ -n "$upstream" ] && ! grep --quiet --fixed-strings "\"upstream\": \"$upstream\"" "$manifest"; then
    echo "agent-airlock: the throwaway manifest did not get the test upstream. Is the \"upstream\" line still in kube/omp-model-proxy.yaml?" >&2
    return 1
  fi
  podman kube play --replace "$manifest" --network omp-internal --network omp-outside >/dev/null
  # Why: the proxy prints this line once its settings are loaded.
  local waited=0
  until podman logs omp-model-proxy-pod-omp-model-proxy 2>&1 | grep --quiet 'omp-model-proxy: mode='; do
    waited=$((waited + 1))
    if [ "$waited" -gt 30 ]; then
      echo "agent-airlock: the model-proxy did not start within 30 seconds. Run 'podman logs omp-model-proxy-pod-omp-model-proxy' to see why." >&2
      return 1
    fi
    sleep 1
  done
}

# Why: send one hand-written HTTP request from inside an agent container to
# omp-model-proxy:8080 and print the first line of the answer (for example
# "HTTP/1.1 403 Forbidden"). fetch() cannot send the odd requests check #12
# needs (an absolute address in the request line, or CONNECT), so Bun opens a
# plain connection and writes the text itself. It gives up after 10 seconds.
# Usage: agent_raw_request <request text, with \r\n line ends>
agent_raw_request() {
  run_agent --env="REQUEST=$1" --entrypoint=bun -- --eval \
    "let answer='';setTimeout(()=>{console.log('no answer');process.exit(3)},10000);Bun.connect({hostname:'omp-model-proxy',port:8080,socket:{open(s){s.write(process.env.REQUEST)},data(s,d){answer+=d.toString();if(answer.includes('\r\n')){console.log(answer.split('\r\n')[0]);process.exit(0)}},error(s,e){console.log('error '+e.message);process.exit(3)}}}).catch(e=>{console.log('error '+e.message);process.exit(3)})"
}

# Check #12
# Why: the model-proxy must forward to its one upstream and nothing else. If an
# agent could ask it to open a tunnel (CONNECT) or fetch another site (an
# absolute address in the request line), it would be a back door around the
# egress proxy's allowlist.
check_model_proxy_forwards_only_upstream() {
  local connect_answer absolute_answer
  start_model_proxy
  connect_answer="$(agent_raw_request $'CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n' || true)"
  absolute_answer="$(agent_raw_request $'GET http://example.com/ HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n' || true)"
  if [ "${connect_answer#HTTP/1.1 405}" = "$connect_answer" ]; then
    fail "A CONNECT request through omp-model-proxy:8080 was not refused with 405 (got: '$connect_answer')." \
      "the refuse function in model-proxy/proxy.go, and podman logs omp-model-proxy-pod-omp-model-proxy"
  elif [ "${absolute_answer#HTTP/1.1 403}" = "$absolute_answer" ]; then
    fail "A request for http://example.com/ through omp-model-proxy:8080 was not refused with 403 (got: '$absolute_answer')." \
      "the refuse function in model-proxy/proxy.go, and podman logs omp-model-proxy-pod-omp-model-proxy"
  else
    pass "The model-proxy answers a CONNECT request with 405 and a request for another website (http://example.com/) with 403."
  fi
}

# Check #13
# Why: the agent must never be able to hand a credential to the model server
# through the proxy. A throwaway proxy forwards to tests/echo-upstream.ts, which
# answers with the headers it received. The agent sends two credential headers
# and a made-up prompt; neither the echo's answer nor the proxy's log may hold
# any of them. A harmless header must still arrive, which proves the echo really
# shows what the proxy sent (an empty answer would "pass" for the wrong reason).
check_model_proxy_strips_credentials() {
  local reply proxy_log
  # Why: the echo runs on omp-outside only, where the proxy can reach it and
  # the agent cannot. It uses the agent image's Bun, with the tests folder
  # mounted read-only, like the telemetry sender in check #23.
  podman run --detach --rm --name omp-smoke-echo --network omp-outside \
    --user 10001:10001 --userns=keep-id:uid=10001,gid=10001 \
    --read-only --cap-drop=ALL --security-opt=no-new-privileges \
    --volume="$REPO_ROOT/tests:/tests:ro,z" --entrypoint=bun \
    "$AGENT_IMAGE" /tests/echo-upstream.ts >/dev/null
  start_model_proxy "http://omp-smoke-echo:$ECHO_PORT"
  # Why: Bun's fetch calls the proxy directly, because NO_PROXY lists it. The
  # script prints the echo's whole answer, or "failed ..." on an error.
  reply="$(run_agent --entrypoint=bun -- --eval \
    "fetch('http://omp-model-proxy:8080/v1/chat/completions',{method:'POST',headers:{'Authorization':'Bearer AGENT-SECRET-1','api-key':'AGENT-SECRET-2','x-omp-smoke':'kept'},body:JSON.stringify({model:'smoke-model',messages:[{role:'user',content:'AGENT-PROMPT-MARKER'}]}),signal:AbortSignal.timeout(15000)}).then(async r=>console.log(r.status,await r.text()),e=>{console.log('failed '+e.message);process.exit(3)})" 2>&1)" || true
  proxy_log="$(podman logs omp-model-proxy-pod-omp-model-proxy 2>&1)"
  if ! printf '%s' "$reply" | grep --quiet --fixed-strings '"x-omp-smoke":"kept"'; then
    fail "The request did not reach the echo upstream with its harmless header, so nothing was proven (answer: $(printf '%s' "$reply" | head -c 200))." \
      "podman logs omp-model-proxy-pod-omp-model-proxy and podman logs omp-smoke-echo"
  elif printf '%s' "$reply" | grep --quiet 'AGENT-SECRET'; then
    fail "A credential the agent sent (AGENT-SECRET-1 or AGENT-SECRET-2) reached the upstream." \
      "credentialHeaders and credentialTransport in model-proxy/proxy.go"
  elif printf '%s' "$proxy_log" | grep --quiet -e 'AGENT-SECRET' -e 'AGENT-PROMPT-MARKER'; then
    fail "The model-proxy's log holds a credential or part of the request body." \
      "the logger calls in model-proxy/proxy.go (podman logs omp-model-proxy-pod-omp-model-proxy)"
  elif ! printf '%s' "$proxy_log" | grep --quiet 'method=POST path=/v1/chat/completions status=200 .*model=smoke-model'; then
    fail "The model-proxy's log has no request line with the model name (method=POST ... status=200 ... model=smoke-model)." \
      "ServeHTTP in model-proxy/proxy.go (podman logs omp-model-proxy-pod-omp-model-proxy)"
  else
    pass "Authorization and api-key headers sent by the agent reach the upstream as neither, a harmless header does, and the proxy log holds no credential and no prompt text."
  fi
}

# Check #24
# Why: which mode is active must never be a guess. The proxy prints it, and the
# model server it forwards to, as its very first log line.
check_mode_is_printed() {
  local first_line
  start_model_proxy
  first_line="$(podman logs omp-model-proxy-pod-omp-model-proxy 2>&1 | head -n 1)"
  if [[ "$first_line" == *"mode=personal"* && "$first_line" == *"upstream=$REAL_UPSTREAM"* ]]; then
    pass "The model-proxy's first log line names the mode and the model server: $first_line"
  else
    fail "The model-proxy's first log line is '$first_line', which lacks mode=personal or the upstream address." \
      "StartupLine in model-proxy/config.go, and the ConfigMap in kube/omp-model-proxy.yaml"
  fi
}


# ---------------------------------------------------------------------------
# Checks for setup.sh and the real service pods (#14, #17, #26 and one more)
# ---------------------------------------------------------------------------

# Why: the three real service pods, named as "podman kube play" names them (the
# Deployment name plus "-pod"). The checks below look at these, not at copies.
SERVICE_PODS="omp-model-proxy-pod omp-egress-pod omp-otel-collector-pod"

# Why: #14, #17 and the name check test the pods that setup.sh started. If one
# is missing, they cannot say anything, so this prints which one and returns 1.
# Usage: service_pods_are_running
service_pods_are_running() {
  local pod state
  for pod in $SERVICE_PODS; do
    state="$(podman pod inspect --format '{{.State}}' "$pod" 2>/dev/null || true)"
    if [ "$state" != "Running" ]; then
      echo "agent-airlock: the pod $pod is not running (state: ${state:-missing}). Run 'bash scripts/setup.sh' first." >&2
      return 1
    fi
  done
}

# Why: the containers of the service pods, including each pod's hidden "infra"
# container that holds the network. One name per line.
service_pod_containers() {
  local pod
  for pod in $SERVICE_PODS; do
    podman ps --all --filter "pod=$pod" --format '{{.Names}}'
  done
}

# Check #26
# Why: setup.sh must be safe to run again, and "--down" must remove the pods
# without touching your saved settings. This runs setup.sh twice and compares
# the pod lists, then writes a marker file into the real omp-state volume, runs
# "setup.sh --down", and checks the pods are gone and the marker is still there.
# It leaves things as it found them: the marker is removed, the volume is removed
# if this check created it, and setup.sh runs once more so the pods are back.
check_setup_is_safe_to_rerun() {
  local first second pods_after_down volume_existed=1 marker run_status=""
  marker="omp-smoke-marker-$$"
  if ! podman volume exists omp-state; then
    volume_existed=0
    podman volume create omp-state >/dev/null
  fi

  bash "$SCRIPT_DIR/setup.sh" "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}" >/dev/null 2>&1 || run_status="the first run exited with status $?"
  first="$(podman pod ls --format '{{.Name}}' | grep '^omp-' | sort || true)"
  bash "$SCRIPT_DIR/setup.sh" "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}" >/dev/null 2>&1 || run_status="${run_status:+$run_status; }the second run exited with status $?"
  second="$(podman pod ls --format '{{.Name}}' | grep '^omp-' | sort || true)"

  # Why: a throwaway container writes the marker, using the agent's own user.
  podman run --rm --name omp-smoke-marker-writer --userns=keep-id:uid=10001,gid=10001 \
    --entrypoint sh --volume omp-state:/home/omp/.omp:U "$AGENT_IMAGE" -c "touch /home/omp/.omp/$marker" >/dev/null 2>&1 || true

  bash "$SCRIPT_DIR/setup.sh" --down >/dev/null 2>&1 || true
  pods_after_down="$(podman pod ls --format '{{.Name}}' | grep '^omp-' || true)"
  local marker_found=no
  if podman run --rm --name omp-smoke-marker-reader --entrypoint sh --volume omp-state:/home/omp/.omp:ro "$AGENT_IMAGE" \
    -c "test -f /home/omp/.omp/$marker" >/dev/null 2>&1; then
    marker_found=yes
  fi

  # Why: put everything back before judging, so a FAIL never leaves a mess.
  podman run --rm --name omp-smoke-marker-cleaner --userns=keep-id:uid=10001,gid=10001 \
    --entrypoint sh --volume omp-state:/home/omp/.omp:U "$AGENT_IMAGE" -c "rm -f /home/omp/.omp/$marker" >/dev/null 2>&1 || true
  if [ "$volume_existed" -eq 0 ]; then
    podman volume rm omp-state >/dev/null 2>&1 || true
  fi
  bash "$SCRIPT_DIR/setup.sh" "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}" >/dev/null 2>&1 || true

  if [ -n "$run_status" ]; then
    fail "setup.sh did not exit 0 on every run ($run_status)." \
      "run 'bash scripts/setup.sh' twice and read its messages"
  elif [ "$(printf '%s\n' "$first" | grep --count '^omp-.*-pod$' || true)" -ne 3 ]; then
    fail "After the first setup.sh run, these omp pods exist: '$(printf '%s' "$first" | tr '\n' ' ')'. Expected exactly the model-proxy, egress and collector pods." \
      "run 'bash scripts/setup.sh' and read its messages"
  elif [ "$first" != "$second" ]; then
    fail "Running setup.sh twice changed the pod list: first '$(printf '%s' "$first" | tr '\n' ' ')', then '$(printf '%s' "$second" | tr '\n' ' ')'." \
      "the 'skip a running pod' step in scripts/setup.sh"
  elif [ -n "$pods_after_down" ]; then
    fail "After 'setup.sh --down' these pods were still there: '$(printf '%s' "$pods_after_down" | tr '\n' ' ')'." \
      "the --down branch in scripts/setup.sh"
  elif [ "$marker_found" != yes ]; then
    fail "The marker file in the omp-state volume was gone after 'setup.sh --down', so --down deleted saved data." \
      "the --down branch in scripts/setup.sh (it must only run 'podman kube down')"
  else
    pass "setup.sh can run twice with the same three pods, and --down removes the pods but keeps the omp-state volume and its files."
  fi
}

# Check (setup.sh --down-all, no number)
# Why: "--down" must leave the agent pod (omp-agent) alone, because it may be in
# use, and "--down-all" must remove it too. Neither may touch your volumes (the
# saved settings and the project). This starts the agent pod, runs "--down" and
# looks for it, runs "--down-all" and looks again. It skips itself if an agent
# pod is already running, because it would remove yours. It leaves things as it
# found them: a volume this check created is removed, and setup.sh runs once
# more so the service pods are back.
check_down_all_removes_the_agent_pod() {
  local pods_after_down pods_after_down_all state_kept=yes volume status=0
  local state_existed=1 workspace_existed=1
  if podman pod exists omp-agent; then
    skip "An agent pod (omp-agent) is already running, and this check would remove it, so it did not run. Stop it with 'podman kube down kube/omp-agent.yaml' and run the check again."
    return 0
  fi
  podman volume exists omp-state || state_existed=0
  podman volume exists omp-workspace || workspace_existed=0

  bash "$SCRIPT_DIR/setup.sh" "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}" >/dev/null 2>&1 || status=$?
  podman kube play "$REPO_ROOT/kube/omp-agent.yaml" --network omp-internal >/dev/null 2>&1 || status=$?

  bash "$SCRIPT_DIR/setup.sh" --down >/dev/null 2>&1 || true
  pods_after_down="$(podman pod ls --format '{{.Name}}' | grep '^omp-' | sort || true)"
  bash "$SCRIPT_DIR/setup.sh" --down-all >/dev/null 2>&1 || true
  pods_after_down_all="$(podman pod ls --format '{{.Name}}' | grep '^omp-' || true)"
  for volume in omp-state omp-workspace; do
    podman volume exists "$volume" || state_kept=no
  done

  # Why: put everything back before judging, so a FAIL never leaves a mess.
  podman kube down "$REPO_ROOT/kube/omp-agent.yaml" >/dev/null 2>&1 || true
  if [ "$state_existed" -eq 0 ]; then
    podman volume rm omp-state >/dev/null 2>&1 || true
  fi
  if [ "$workspace_existed" -eq 0 ]; then
    podman volume rm omp-workspace >/dev/null 2>&1 || true
  fi
  bash "$SCRIPT_DIR/setup.sh" "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}" >/dev/null 2>&1 || true

  if [ "$status" -ne 0 ]; then
    fail "The setup or the agent pod could not be started (exit status $status), so nothing was proven." \
      "run 'bash scripts/setup.sh' and 'podman kube play kube/omp-agent.yaml --network omp-internal' and read the messages"
  elif [ "$pods_after_down" != "omp-agent" ]; then
    fail "After 'setup.sh --down' the omp pods were '$(printf '%s' "$pods_after_down" | tr '\n' ' ')'. Expected only the agent pod, omp-agent, to be left." \
      "the --down branch in scripts/setup.sh"
  elif [ -n "$pods_after_down_all" ]; then
    fail "After 'setup.sh --down-all' these pods were still there: '$(printf '%s' "$pods_after_down_all" | tr '\n' ' ')'." \
      "the --down-all branch in scripts/setup.sh"
  elif [ "$state_kept" != yes ]; then
    fail "The omp-state or omp-workspace volume was gone after 'setup.sh --down-all', so it deleted saved data." \
      "the --down-all branch in scripts/setup.sh (it must only run 'podman kube down')"
  else
    pass "'setup.sh --down' leaves the agent pod running, '--down-all' removes it and every other omp pod, and both volumes (omp-state and omp-workspace) are kept."
  fi
}

# Check (spelling, no number)
# Why: every file here is written for beginners, so a typo is a bug. This runs
# "typos" (the spell checker, configured in _typos.toml) over the repository and
# expects no findings. A checker that finds nothing proves little, so it first
# runs "typos" on a throwaway file with two known typos and expects it to
# complain. It skips itself if "typos" is not installed.
check_no_typos_in_the_repo() {
  local folder findings probe_status=0 status=0
  if ! command -v typos >/dev/null 2>&1; then
    skip "The spell checker 'typos' is not installed, so spelling was not checked. Install it (on NixOS, add 'typos' to your system packages) and run the check again."
    return 0
  fi
  folder="$(make_throwaway_folder)"
  # Why: the two misspelt words are written in pieces, so this file does not
  # contain them and "typos" does not flag the check itself.
  printf 'We rec%s the results and sep%s them.\n' ieve erate >"$folder/probe.md"
  typos --config "$REPO_ROOT/_typos.toml" "$folder/probe.md" >/dev/null 2>&1 || probe_status=$?
  findings="$(cd "$REPO_ROOT" && typos --format brief 2>&1)" || status=$?
  if [ "$probe_status" -eq 0 ]; then
    fail "'typos' found nothing in a test file with two known typos, so a clean result would prove nothing." \
      "run 'typos --config _typos.toml' on a file with a misspelt word (such as a missing 'i' or 'e' swap) and check _typos.toml"
  elif [ "$status" -ne 0 ]; then
    fail "'typos' found problems in the repository: $(printf '%s' "$findings" | head -n 5 | tr '\n' ';')" \
      "run 'typos' from the repository root. Fix a real typo, or add a correct word under [default.extend-words] in _typos.toml"
  else
    pass "'typos' found no spelling mistakes in the repository, and it does flag a test file with two known typos."
  fi
}

# Check (name resolution, no number)
# Why: the agent finds each service by name (omp-model-proxy, omp-egress,
# omp-otel-collector). "podman kube play" names the pod "<name>-pod", so this
# proves the plain names still resolve from a container on omp-internal.
check_pod_names_resolve() {
  local name missing=""
  if ! service_pods_are_running; then
    fail "The service pods are not running, so their names cannot be looked up." "run 'bash scripts/setup.sh'"
    return 0
  fi
  for name in omp-model-proxy omp-egress omp-otel-collector; do
    if ! podman run --rm --network omp-internal --entrypoint getent "$AGENT_IMAGE" hosts "$name" >/dev/null 2>&1; then
      missing="$missing $name"
    fi
  done
  if [ -z "$missing" ]; then
    pass "From a container on omp-internal, the names omp-model-proxy, omp-egress and omp-otel-collector all resolve."
  else
    fail "From a container on omp-internal these names did not resolve:$missing." \
      "the Service and Deployment names in kube/*.yaml; a pod's hostname field is the smallest fix"
  fi
}

# Check #14
# Why: nothing may be reachable from outside the machine's own containers. A
# published port would open a door from the host's network into a service.
check_nothing_is_published() {
  local container ports="" found
  if ! service_pods_are_running; then
    fail "The service pods are not running, so their ports cannot be checked." "run 'bash scripts/setup.sh'"
    return 0
  fi
  while IFS= read -r container; do
    found="$(podman port "$container" 2>/dev/null || true)"
    if [ -n "$found" ]; then
      ports="$ports $container: $found;"
    fi
  done < <(service_pod_containers)
  if [ -z "$ports" ]; then
    pass "No container in the model-proxy, egress and collector pods publishes a port to the host."
  else
    fail "Published ports found:$ports" "the 'ports' and 'hostPort' lines in kube/*.yaml"
  fi
}

# Check #17
# Why: a read-only root filesystem means nothing can plant a program inside a
# running service. Every container of every pod must have it.
check_every_pod_has_read_only_root() {
  local container value bad="" count=0
  if ! service_pods_are_running; then
    fail "The service pods are not running, so their containers cannot be inspected." "run 'bash scripts/setup.sh'"
    return 0
  fi
  while IFS= read -r container; do
    count=$((count + 1))
    value="$(podman inspect --format '{{.HostConfig.ReadonlyRootfs}}' "$container")"
    if [ "$value" != "true" ]; then
      bad="$bad $container($value)"
    fi
  done < <(service_pod_containers)
  if [ "$count" -eq 0 ]; then
    fail "No containers were found in the service pods." "run 'bash scripts/setup.sh'"
  elif [ -z "$bad" ]; then
    pass "All $count containers in the three service pods have a read-only root filesystem."
  else
    fail "These containers do not have a read-only root filesystem:$bad" "readOnlyRootFilesystem in the securityContext of kube/*.yaml"
  fi
}


# ---------------------------------------------------------------------------
# Helpers for the scripts/omp.sh checks (#8, #11, #16, #18, #19, #25, #28, #29
# and the review-focus checks)
# ---------------------------------------------------------------------------

# Why: the text the session checks type into omp. If it is found in a file
# after omp has stopped, part of a session reached the disk.
SESSION_MARKER="OMP_SMOKE_PROMPT_7272"

# Why: the first thing omp v19.2.1 draws in its input box is the corner "╰─ "
# in front of where you type (the "gutter" of its default composer shape,
# packages/coding-agent/src/ui/styles/composer/shapes.ts). Once it is on the
# screen, omp's interactive screen is up and waiting for you.
PROMPT_GLYPH="╰─"

# Why: run scripts/omp.sh the way you would: from inside a project folder, with
# the variables you set, but with the throwaway state volume, so your real
# omp-state volume is never touched.
# Usage: omp_sh_in <folder> [NAME=value ...] [-- omp arguments ...]
omp_sh_in() {
  local folder="$1" variables=()
  shift
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    variables+=("$1")
    shift
  done
  if [ "$#" -gt 0 ]; then
    shift
  fi
  (
    cd "$folder"
    env AGENT_AIRLOCK_STATE_VOLUME="$SMOKE_STATE_VOLUME" "${variables[@]+"${variables[@]}"}" \
      bash "$SCRIPT_DIR/omp.sh" "$@"
  )
}

# Why: some checks must prove that omp.sh stops BEFORE it starts a container, or
# must see the exact arguments it gives podman. This writes a stand-in "podman"
# into <folder>/bin. Put that folder first on PATH and omp.sh calls the stand-in:
# it writes the arguments of every call into <folder>/podman-calls.log (a line
# "--- podman call", then one argument per line). A "run" stops there and starts
# nothing; every other command is passed on to the real podman.
# Usage: make_podman_stand_in <folder>
make_podman_stand_in() {
  local folder="$1" real_podman real_environment
  real_podman="$(command -v podman)"
  # Why: some checks run omp.sh with a different HOME or XDG_CONFIG_HOME. On
  # macOS, podman finds its connection to the Podman machine through those two,
  # so the stand-in gives the real podman your real values back (or removes
  # XDG_CONFIG_HOME if you have none). ("%q" quotes a value for safe use in the script.)
  real_environment="HOME=$(printf '%q' "${HOME:-}")"
  if [ -n "${XDG_CONFIG_HOME+set}" ]; then
    real_environment="$real_environment XDG_CONFIG_HOME=$(printf '%q' "$XDG_CONFIG_HOME")"
  else
    real_environment="-u XDG_CONFIG_HOME $real_environment"
  fi
  mkdir -p "$folder/bin"
  : >"$folder/podman-calls.log"
  cat >"$folder/bin/podman" <<STAND_IN
#!/usr/bin/env bash
# A stand-in for podman, written by scripts/smoke-test.sh (see make_podman_stand_in).
printf '%s\n' '--- podman call' "\$@" >>'$folder/podman-calls.log'
if [ "\${1:-}" = run ]; then
  exit 0
fi
exec env $real_environment '$real_podman' "\$@"
STAND_IN
  chmod +x "$folder/bin/podman"
}

# Why: true when the stand-in podman in <folder> was asked to "run" a container.
# Usage: stand_in_was_asked_to_run <folder>
stand_in_was_asked_to_run() {
  grep --after-context=1 --line-regexp --fixed-strings -- '--- podman call' "$1/podman-calls.log" \
    | grep --quiet --line-regexp --fixed-strings run
}

# Why: the names of all containers, running or not, one per line; checks compare
# the list before and after to find the agent container omp.sh started.
container_names() {
  podman ps --all --format '{{.Names}}'
}

# Why: some checks must run omp.sh inside a "pretend terminal", so omp draws its
# screen as it does for you. How to get one depends on the system, so it comes
# from the platform layer (scripts/platform/): platform_pretend_terminal_available
# says whether one can be started here, and platform_run_in_pretend_terminal
# starts it (keys from standard input, the screen into a log file, which can be
# /dev/null when it does not matter).
#
# A check that needs one starts with this line:
#   pretend_terminal_or_skip || return 0
# If none is available it records a SKIP (saying why and how to get one) and
# returns 1, so the check ends without a false FAIL.
pretend_terminal_or_skip() {
  if platform_pretend_terminal_available; then
    return 0
  fi
  skip "This check needs a pretend terminal, and none is available here. $(platform_pretend_terminal_hint) Then run the check again."
  return 1
}

# Why: many checks look inside the agent's container while it runs. This starts
# omp.sh's interactive session in the background inside a pretend terminal (see
# platform_run_in_pretend_terminal), so omp draws its screen exactly as it would for you. Keys
# can be sent later with send_keys. It waits (up to 30 seconds) until the new
# omp-agent-* container is running, then sets:
#   SESSION_CONTAINER  the agent container's name, for "podman exec"
#   SESSION_LOG        a file with everything the screen showed
#   SESSION_STARTED    when it was started, in milliseconds (for check #18)
# Usage: start_session <folder> [NAME=value ...]
start_session() {
  local folder="$1" before name waited=0
  shift
  SESSION_LOG="$(make_throwaway_folder)/screen.log"
  SESSION_CONTAINER=""
  # Why: a named pipe (FIFO) is how keys reach the pretend terminal later on.
  mkfifo "$SESSION_LOG.keys"
  before="$(container_names)"
  SESSION_STARTED="$(platform_now_ms)"
  # Why: the path to omp.sh goes in as a variable, so a folder name with spaces
  # or quotes can never break the command that the pretend terminal runs. The
  # NAME=value arguments are exported inside this subshell only.
  (
    cd "$folder"
    export AGENT_AIRLOCK_STATE_VOLUME="$SMOKE_STATE_VOLUME" OMP_SH="$SCRIPT_DIR/omp.sh"
    for assignment in "$@"; do
      export "$assignment"
    done
    # shellcheck disable=SC2016 # $OMP_SH must be expanded by the shell that the pretend terminal starts, not here
    platform_run_in_pretend_terminal "$SESSION_LOG" 'stty cols 120 rows 40; exec bash "$OMP_SH"'
  ) <"$SESSION_LOG.keys" >/dev/null 2>&1 &
  SESSION_PID=$!
  # Why: keep the pipe open for writing; when it closes, the session gets "end of input".
  # File 9 is used because the "{name}" form of exec needs bash 4.1, and macOS has 3.2.
  SESSION_KEYS=9
  exec 9>"$SESSION_LOG.keys"
  while [ -z "$SESSION_CONTAINER" ]; do
    for name in $(container_names); do
      if [ "${name#omp-agent-}" != "$name" ] && ! printf '%s\n' "$before" | grep --quiet --line-regexp --fixed-strings "$name" \
        && [ "$(podman inspect --format '{{.State.Running}}' "$name" 2>/dev/null || true)" = true ]; then
        SESSION_CONTAINER="$name"
      fi
    done
    waited=$((waited + 1))
    # Why: give up early if omp.sh has already ended, instead of waiting the full 30 seconds.
    if [ -z "$SESSION_CONTAINER" ] && { [ "$waited" -gt 300 ] || ! kill -0 "$SESSION_PID" 2>/dev/null; }; then
      echo "agent-airlock: scripts/omp.sh did not start an omp-agent-* container (waited up to 30 seconds). Its screen showed: $(tail -c 300 "$SESSION_LOG" 2>/dev/null | tr '\n' ' ')" >&2
      return 1
    fi
    sleep 0.1
  done
}

# Why: wait until the session's screen shows a text (for example the prompt
# glyph), checking ten times a second. Returns 1 if it did not appear in time.
# Usage: wait_for_screen <text> <seconds>
wait_for_screen() {
  local waited=0
  until grep --quiet --fixed-strings -- "$1" "$SESSION_LOG" 2>/dev/null; do
    waited=$((waited + 1))
    if [ "$waited" -gt $(($2 * 10)) ]; then
      return 1
    fi
    sleep 0.1
  done
}

# Why: type into the session, as if on the keyboard.
# Usage: send_keys <text>
send_keys() {
  printf '%s' "$1" >&"$SESSION_KEYS"
}

# Why: end the session and wait until its container is gone, so the next check
# starts clean. omp.sh runs the container with --rm, so stopping removes it.
stop_session() {
  if [ -n "${SESSION_CONTAINER:-}" ]; then
    podman stop --time 10 "$SESSION_CONTAINER" >/dev/null 2>&1 || true
  fi
  # Why: no "2>/dev/null" here. On "exec" without a command it would silence the
  # error messages of the rest of the check, too. (Closing a file that is already
  # closed does not fail in bash.)
  exec 9>&-
  wait "$SESSION_PID" 2>/dev/null || true
}

# Why: the variable names inside the running agent container, one per line.
session_variable_names() {
  podman exec "$SESSION_CONTAINER" env | sed 's/=.*//'
}

# Why: from inside the running agent, fetch an address DIRECTLY (the proxy
# variables removed, the way any program could try). Exit 0 only when an
# answer came back; it gives up after 10 seconds.
# Usage: session_can_fetch_directly <address>
session_can_fetch_directly() {
  podman exec --env="URL=$1" "$SESSION_CONTAINER" env --unset=HTTPS_PROXY --unset=HTTP_PROXY bun --eval \
    "fetch(process.env.URL,{signal:AbortSignal.timeout(10000)}).then(r=>console.log('status '+r.status),e=>{console.log('refused '+e.message);process.exit(3)})" \
    >/dev/null 2>&1
}

# Why: Podman sizes like 1g or 256m, turned into bytes, so they can be compared
# with what "df" reports inside the container.
# Usage: size_in_bytes <size>
size_in_bytes() {
  local number="${1%[kKmMgG]}"
  case "$1" in
    *[kK]) echo $((number * 1024)) ;;
    *[mM]) echo $((number * 1024 * 1024)) ;;
    *[gG]) echo $((number * 1024 * 1024 * 1024)) ;;
    *) echo "$number" ;;
  esac
}

# Why: the size of the memory folder inside the running agent, in bytes.
session_memory_size() {
  podman exec "$SESSION_CONTAINER" df --output=size --block-size=1 /home/omp/memory | tail -n 1 | tr -d ' '
}

# Why: the type of the mount at a mount point (for example "tmpfs"), read from
# the text of /proc/mounts ("device mount-point type options ..." per line).
# The last matching line wins, because a later mount hides an earlier one.
# Usage: mount_type_of <mount point> <text of /proc/mounts>
mount_type_of() {
  local point type found=""
  while read -r _ point type _; do
    if [ "$point" = "$1" ]; then
      found="$type"
    fi
  done <<<"$2"
  printf '%s\n' "$found"
}

# Check #8
# Why: the agent must have no direct way to the internet; only the egress proxy
# (with its allowlist) may take its traffic out. From inside an agent started by
# omp.sh, fetching an outside address with the proxy switched off must fail. As
# a control, the model-proxy (on the same private network) must answer, so a
# failure really means "no route out" and not "fetch is broken".
check_agent_has_no_internet() {
  pretend_terminal_or_skip || return 0
  local folder control=no reached=""
  folder="$(make_throwaway_folder)"
  start_session "$folder"
  if session_can_fetch_directly http://omp-model-proxy:8080/; then
    control=yes
  fi
  session_can_fetch_directly https://example.com && reached="$reached https://example.com"
  session_can_fetch_directly http://1.1.1.1 && reached="$reached http://1.1.1.1"
  stop_session
  if [ "$control" != yes ]; then
    fail "From the agent, even the model-proxy (http://omp-model-proxy:8080/) did not answer, so the no-internet test proves nothing." \
      "run 'bash scripts/setup.sh', then 'podman logs omp-model-proxy-pod-omp-model-proxy'"
  elif [ -n "$reached" ]; then
    fail "The agent reached the internet directly, without the egress proxy:$reached." \
      "--network in scripts/agent-flags.sh (must be omp-internal only) and how omp-internal was created (podman network create --internal)"
  else
    pass "An agent started by omp.sh cannot reach https://example.com or http://1.1.1.1 directly, while it can reach the model-proxy."
  fi
}

# Check #11
# Why: a prompt-injected agent could steal any credential it can read, so none
# may exist in its container: not in its variables, not in its files, and not in
# omp's login database agent.db. At omp v19.2.1, agent.db is
# $XDG_DATA_HOME/omp/agent.db (getAgentDbPath in packages/utils/src/dirs.ts), so
# with our settings /home/omp/memory/data/omp/agent.db. It is copied out while
# the agent runs and read with Bun's built-in SQLite in a throwaway container:
# the auth_credentials table (where omp keeps logins, in its "data" column,
# packages/ai/src/auth/sqlite-credential-store.ts) must have no filled-in row,
# and no text in any table may look like a key or token. A fake key is set in
# the shell, so a leak through omp.sh would also show here.
check_no_credentials_in_agent() {
  pretend_terminal_or_skip || return 0
  local folder names unexpected="" name found database_folder report status=0
  folder="$(make_throwaway_folder)"
  database_folder="$(make_throwaway_folder)"
  start_session "$folder" OPENAI_API_KEY=sk-smokeAAAAAAAAAAAAAAAA
  if ! wait_for_screen "$PROMPT_GLYPH" 30; then
    stop_session
    fail "omp's screen did not appear within 30 seconds, so the agent could not be checked." "the screen output in $SESSION_LOG"
    return 0
  fi
  names="$(session_variable_names)"
  # Why: names that look like a credential, apart from the known safe ones
  # (OTEL_* settings other than headers, omp's own PI_* settings, XDG_* folders).
  for name in $names; do
    # Why: the name in capitals, so the match ignores case. ("${name^^}" would be
    # shorter, but it needs bash 4 and macOS has bash 3.2.)
    case "$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')" in
      *HEADERS*) unexpected="$unexpected $name" ;;
      OTEL_* | PI_* | XDG_*) ;;
      *KEY* | *TOKEN* | *SECRET* | *PASSWORD* | *CREDENTIAL*) unexpected="$unexpected $name" ;;
    esac
  done
  found="$(podman exec "$SESSION_CONTAINER" grep --recursive --extended-regexp --binary-files=without-match --files-with-matches --no-messages \
    'sk-[A-Za-z0-9]{10,}|Bearer [A-Za-z0-9._-]{10,}' /home/omp /etc/omp /home/omp/memory || true)"
  # Why: SQLite may keep recent changes in agent.db-wal next to the file, so
  # that is copied too when it exists.
  podman cp "$SESSION_CONTAINER:/home/omp/memory/data/omp/agent.db" "$database_folder/agent.db" >/dev/null 2>&1 || status=$?
  podman cp "$SESSION_CONTAINER:/home/omp/memory/data/omp/agent.db-wal" "$database_folder/agent.db-wal" >/dev/null 2>&1 || true
  stop_session
  if [ "$status" -ne 0 ]; then
    fail "omp's agent.db was not found at /home/omp/memory/data/omp/agent.db while the agent ran, so it could not be checked." \
      "XDG_DATA_HOME in scripts/agent-flags.sh, entrypoint.sh (it creates \$XDG_DATA_HOME/omp) and getAgentDbPath in omp's packages/utils/src/dirs.ts"
    return 0
  fi
  # Why: the script prints "credentials <rows with data>" and "tokens <values
  # that look like a key>"; anything other than two zeros is a failure.
  report="$(podman run --rm --name omp-smoke-sqlite --network=none --userns=keep-id:uid=10001,gid=10001 \
    --volume="$database_folder:/db:Z" --entrypoint=bun "$AGENT_IMAGE" --eval "
      const { Database } = require('bun:sqlite');
      const db = new Database('/db/agent.db');
      const tables = db.query(\"SELECT name FROM sqlite_master WHERE type = 'table'\").all().map(row => row.name);
      const filled = tables.includes('auth_credentials')
        ? db.query(\"SELECT count(*) AS n FROM auth_credentials WHERE trim(coalesce(data, '')) <> ''\").get().n
        : 0;
      const looksLikeToken = /sk-[A-Za-z0-9]{10,}|Bearer [A-Za-z0-9._-]{10,}/;
      let tokens = 0;
      for (const table of tables) {
        for (const row of db.query('SELECT * FROM \"' + table + '\"').all()) {
          for (const value of Object.values(row)) {
            if (typeof value === 'string' && looksLikeToken.test(value)) tokens++;
          }
        }
      }
      console.log('tables ' + tables.join(','));
      console.log('credentials ' + filled);
      console.log('tokens ' + tokens);
    " 2>&1)" || true
  if [ -n "$unexpected" ]; then
    fail "The agent's environment has variables that look like credentials:$unexpected." \
      "the pass-through list in scripts/omp.sh and omp_agent_environment in scripts/agent-flags.sh"
  elif [ -n "$found" ]; then
    fail "Files inside the agent hold text that looks like a key or token: $(printf '%s' "$found" | tr '\n' ' ')." \
      "those files, and what put them there (the image, the starter settings or the state volume)"
  elif ! printf '%s\n' "$report" | grep --quiet --line-regexp 'credentials 0' || ! printf '%s\n' "$report" | grep --quiet --line-regexp 'tokens 0'; then
    fail "omp's agent.db holds a credential or something that looks like a token: $(printf '%s' "$report" | tr '\n' ' ')." \
      "the auth_credentials table of agent.db (omp's logins)"
  else
    pass "The agent has no credential: no such variable (a fake OPENAI_API_KEY in the shell stayed out), no key or token in its files, and agent.db has no filled-in login ($(printf '%s\n' "$report" | grep '^tables'))."
  fi
}

# Check #16
# Why: git runs the programs in .git/hooks on YOUR machine, and .git/config can
# name programs too, so an agent that could write there could make your next
# "git commit" run its code. Locking only those two is not enough (a
# .git/commondir file, renaming .git, a missing hooks folder or submodule hooks
# get around it), so by default omp.sh mounts all of .git read-only, and the
# .git FILE of a worktree always. AGENT_AIRLOCK_ALLOW_COMMITS=yes lets the agent
# commit: .git is writable again, apart from hooks and config. A .git that is a
# link is refused, because mounting it would show the agent what it points to.
# Each part has a control (something that must still work), so a refusal really
# is the read-only mount.
check_git_hooks_are_protected() {
  pretend_terminal_or_skip || return 0
  local folder attempt stand_in output status problems="" layout mode

  folder="$(make_throwaway_folder)"
  mkdir -p "$folder/.git"
  printf '[core]\n\tbare = false\n' >"$folder/.git/config"
  start_session "$folder"
  for attempt in 'echo x >.git/commondir' 'mv .git old-git' 'mkdir .git/hooks' \
    'mkdir -p .git/modules/sub/hooks' 'echo planted >>.git/config'; do
    if podman exec "$SESSION_CONTAINER" sh -c "cd /workspace && $attempt" >/dev/null 2>&1; then
      problems="$problems; by default the agent could run '$attempt'"
    fi
  done
  podman exec "$SESSION_CONTAINER" sh -c 'cat /workspace/.git/config && echo made >/workspace/made.txt' >/dev/null 2>&1 \
    || problems="$problems; control: the agent could not read .git/config and write a project file"
  stop_session

  folder="$(make_throwaway_folder)"
  printf 'gitdir: /somewhere/else\n' >"$folder/.git"
  start_session "$folder" AGENT_AIRLOCK_ALLOW_COMMITS=yes
  for attempt in 'echo "gitdir: evil" >.git' 'mv .git old-git'; do
    if podman exec "$SESSION_CONTAINER" sh -c "cd /workspace && $attempt" >/dev/null 2>&1; then
      problems="$problems; in a worktree the agent could run '$attempt'"
    fi
  done
  podman exec "$SESSION_CONTAINER" sh -c 'cat /workspace/.git && echo made >/workspace/made.txt' >/dev/null 2>&1 \
    || problems="$problems; control: the agent could not read the .git file and write a project file"
  stop_session

  folder="$(make_throwaway_folder)"
  mkdir -p "$folder/.git/hooks"
  printf '[core]\n\tbare = false\n' >"$folder/.git/config"
  start_session "$folder" AGENT_AIRLOCK_ALLOW_COMMITS=yes
  podman exec "$SESSION_CONTAINER" sh -c 'echo control >/workspace/.git/omp-smoke-control' >/dev/null 2>&1 \
    || problems="$problems; with AGENT_AIRLOCK_ALLOW_COMMITS=yes the agent could not write in .git"
  for attempt in 'echo planted >.git/hooks/pre-commit' 'echo planted >>.git/config'; do
    if podman exec "$SESSION_CONTAINER" sh -c "cd /workspace && $attempt" >/dev/null 2>&1; then
      problems="$problems; with AGENT_AIRLOCK_ALLOW_COMMITS=yes the agent could run '$attempt'"
    fi
  done
  stop_session

  # A .git file can point to a Git folder inside the project (the ".bare" layout).
  folder="$(make_throwaway_folder)"
  mkdir -p "$folder/.bare/hooks"
  printf '[core]\n\tbare = true\n' >"$folder/.bare/config"
  printf 'gitdir: ./.bare\n' >"$folder/.git"
  start_session "$folder"
  for attempt in 'echo planted >.bare/hooks/pre-commit' 'echo planted >>.bare/config' 'mv .bare old-bare'; do
    if podman exec "$SESSION_CONTAINER" sh -c "cd /workspace && $attempt" >/dev/null 2>&1; then
      problems="$problems; with a Git folder inside the project the agent could run '$attempt'"
    fi
  done
  podman exec "$SESSION_CONTAINER" sh -c 'cat /workspace/.bare/config && echo made >/workspace/made.txt' >/dev/null 2>&1 \
    || problems="$problems; control: the agent could not read .bare/config and write a project file"
  stop_session

  # Layouts that cannot be locked properly are refused: a Git folder deeper than
  # one level (a folder above it could be renamed), one that shares a folder
  # inside the project (commondir), and one that is not there yet.
  for layout in deeper shared planted missing; do
    folder="$(make_throwaway_folder)"
    case "$layout" in
      deeper)
        mkdir -p "$folder/a/.bare"
        printf 'gitdir: ./a/.bare\n' >"$folder/.git"
        ;;
      shared)
        mkdir -p "$folder/.tree" "$folder/.bare"
        printf '../.bare\n' >"$folder/.tree/commondir"
        printf 'gitdir: ./.tree\n' >"$folder/.git"
        ;;
      planted)
        # A plain .git folder, as an agent allowed to commit could leave it.
        mkdir -p "$folder/.git" "$folder/evil"
        printf '../evil\n' >"$folder/.git/commondir"
        ;;
      missing)
        printf 'gitdir: ./not-there\n' >"$folder/.git"
        ;;
    esac
    stand_in="$(make_podman_stand_in_folder)"
    status=0
    output="$(omp_sh_in "$folder" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
    if [ "$status" -eq 0 ] || stand_in_was_asked_to_run "$stand_in" \
      || ! printf '%s' "$output" | grep --quiet --fixed-strings 'cannot be protected'; then
      problems="$problems; the '$layout' Git folder layout was not refused (exit $status)"
    fi
  done

  # A linked hooks folder is refused in both modes: its target would stay writable
  # by default, and would be shown to the agent when commits are allowed.
  folder="$(make_throwaway_folder)"
  mkdir -p "$folder/project/.git" "$folder/outside"
  ln -s ../../outside "$folder/project/.git/hooks"
  for mode in no yes; do
    stand_in="$(make_podman_stand_in_folder)"
    status=0
    output="$(omp_sh_in "$folder/project" AGENT_AIRLOCK_ALLOW_COMMITS="$mode" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
    if [ "$status" -eq 0 ] || stand_in_was_asked_to_run "$stand_in" \
      || ! printf '%s' "$output" | grep --quiet --fixed-strings 'hooks is a link'; then
      problems="$problems; a linked hooks folder was not refused with AGENT_AIRLOCK_ALLOW_COMMITS=$mode (exit $status)"
    fi
  done

  folder="$(make_throwaway_folder)"
  mkdir -p "$folder/elsewhere" "$folder/linked"
  ln -s ../elsewhere "$folder/linked/.git"
  stand_in="$(make_podman_stand_in_folder)"
  status=0
  output="$(omp_sh_in "$folder/linked" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
  if [ "$status" -eq 0 ] || stand_in_was_asked_to_run "$stand_in" \
    || ! printf '%s' "$output" | grep --quiet --fixed-strings '.git is a link'; then
    problems="$problems; a .git that is a link was not refused (exit $status: $output)"
  fi
  stand_in="$(make_podman_stand_in_folder)"
  status=0
  output="$(omp_sh_in "$folder/elsewhere" AGENT_AIRLOCK_ALLOW_COMMITS=maybe PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
  if [ "$status" -eq 0 ] || stand_in_was_asked_to_run "$stand_in" \
    || ! printf '%s' "$output" | grep --quiet --fixed-strings 'AGENT_AIRLOCK_ALLOW_COMMITS is "maybe"'; then
    problems="$problems; AGENT_AIRLOCK_ALLOW_COMMITS=maybe was not refused (exit $status: $output)"
  fi

  if [ -n "$problems" ]; then
    fail "The project's .git is not protected as it should be${problems}." "the .git step in scripts/omp.sh"
  else
    pass "By default the agent cannot change anything in .git, a worktree's .git file is always read-only, AGENT_AIRLOCK_ALLOW_COMMITS=yes opens .git except hooks and config, and a linked .git or another value is refused."
  fi
}

# Check #18
# Why: omp checks for updates when it starts, and the agent has no internet. The
# check must not make you wait: from running omp.sh to the first screen with the
# prompt glyph must take under 5 seconds. The time includes starting the container.
check_startup_with_no_network() {
  pretend_terminal_or_skip || return 0
  local folder shown=yes now elapsed_ms
  folder="$(make_throwaway_folder)"
  start_session "$folder"
  wait_for_screen "$PROMPT_GLYPH" 30 || shown=no
  now="$(platform_now_ms)"
  stop_session
  elapsed_ms=$((now - SESSION_STARTED))
  if [ "$shown" != yes ]; then
    fail "omp's screen with the prompt glyph '$PROMPT_GLYPH' did not appear within 30 seconds." \
      "the screen output in $SESSION_LOG, and 'podman logs' of the agent"
  elif [ "$elapsed_ms" -ge 5000 ]; then
    fail "omp took $elapsed_ms ms to show its screen on omp-internal (limit: 5000 ms); the update check may be waiting for a network that is not there." \
      "omp's update check (src/cli/update-cli.ts in omp's source) and the screen output in $SESSION_LOG"
  else
    pass "With no internet, omp started and showed its prompt in $elapsed_ms ms (limit 5000 ms), counted from running omp.sh."
  fi
}

# Check #19
# Why: keys and tokens in your shell must never reach the agent, and you should
# be told that they were held back. Two made-up ones are set before omp.sh runs.
check_api_keys_are_not_passed() {
  pretend_terminal_or_skip || return 0
  local folder names warnings=yes leaked=""
  folder="$(make_throwaway_folder)"
  start_session "$folder" FAKE_API_KEY=x GITHUB_TOKEN=y
  names="$(session_variable_names)"
  stop_session
  grep --quiet 'agent-airlock:.*FAKE_API_KEY' "$SESSION_LOG" || warnings=no
  grep --quiet 'agent-airlock:.*GITHUB_TOKEN' "$SESSION_LOG" || warnings=no
  printf '%s\n' "$names" | grep --quiet --line-regexp FAKE_API_KEY && leaked="$leaked FAKE_API_KEY"
  printf '%s\n' "$names" | grep --quiet --line-regexp GITHUB_TOKEN && leaked="$leaked GITHUB_TOKEN"
  if [ -n "$leaked" ]; then
    fail "These shell variables reached the agent's container:$leaked." "the pass-through list in scripts/omp.sh"
  elif [ "$warnings" != yes ]; then
    fail "omp.sh did not print an 'agent-airlock:' warning for both FAKE_API_KEY and GITHUB_TOKEN." \
      "the warning step in scripts/omp.sh, and the screen output in $SESSION_LOG"
  else
    pass "FAKE_API_KEY and GITHUB_TOKEN set in the shell are not passed into the agent, and omp.sh warns about each one."
  fi
}

# Check #25
# Why: run from your home folder (or from /), the agent could read everything
# in it: SSH keys, browser data, other projects. omp.sh must refuse, also when
# started through a link to the home folder, and must do so before it starts
# any container. A path with ":" (the project's or the starter settings') is
# refused the same way, because Podman's --volume cannot mount it. A stand-in
# podman records every call, so
# "no container was ever started" is proven, not assumed (omp.sh's --rm would
# hide a container that ran and was removed). It also covers the normal case: a
# clean starter settings folder is mounted read-only, and without one nothing is.
check_refuses_unsafe_folders() {
  local home base link project stand_in good_stand_in empty_stand_in good_defaults before after problems=""
  home="$(make_throwaway_folder)"
  base="$(make_throwaway_folder)"
  link="$base/link-to-home"
  ln -s "$home" "$link"
  mkdir -p "$base/a:b" "$base/project" "$base/con:fig/agent-airlock/omp-defaults"
  project="$base/project"
  stand_in="$(make_podman_stand_in_folder)"
  before="$(container_names | grep '^omp-agent-' || true)"

  expect_refusal "a throwaway home folder" "$home" "$home" "project folder" HOME="$home" PATH="$stand_in/bin:$PATH"
  expect_refusal "a link to the home folder" "$link" "$home" "project folder" HOME="$home" PATH="$stand_in/bin:$PATH"
  expect_refusal "/" / "(/)" "project folder" PATH="$stand_in/bin:$PATH"
  expect_refusal "a folder with a colon in its path" "$base/a:b" "$base/a:b" "colon" PATH="$stand_in/bin:$PATH"
  expect_refusal "a starter settings folder with a colon in its path" "$project" "$base/con:fig" "colon" \
    XDG_CONFIG_HOME="$base/con:fig" PATH="$stand_in/bin:$PATH"

  # The normal cases: a clean starter settings folder is mounted read-only, and
  # when there is no such folder, nothing is mounted at /etc/omp/defaults.
  good_defaults="$base/good-config/agent-airlock/omp-defaults"
  mkdir -p "$good_defaults" "$base/empty-config"
  good_stand_in="$(make_podman_stand_in_folder)"
  omp_sh_in "$project" XDG_CONFIG_HOME="$base/good-config" PATH="$good_stand_in/bin:$PATH" -- --version >/dev/null 2>&1 || true
  if ! grep --quiet --line-regexp --fixed-strings -- "--volume=$good_defaults:/etc/omp/defaults:ro,Z" "$good_stand_in/podman-calls.log"; then
    problems="$problems; a clean starter settings folder was not mounted read-only at /etc/omp/defaults"
  fi
  empty_stand_in="$(make_podman_stand_in_folder)"
  omp_sh_in "$project" XDG_CONFIG_HOME="$base/empty-config" PATH="$empty_stand_in/bin:$PATH" -- --version >/dev/null 2>&1 || true
  if grep --quiet --fixed-strings -- ":/etc/omp/defaults" "$empty_stand_in/podman-calls.log"; then
    problems="$problems; something was mounted at /etc/omp/defaults although no starter settings folder exists"
  fi

  after="$(container_names | grep '^omp-agent-' || true)"
  if stand_in_was_asked_to_run "$stand_in"; then
    problems="$problems; omp.sh asked podman to run a container before refusing"
  fi
  if [ "$before" != "$after" ]; then
    problems="$problems; the list of omp-agent-* containers changed"
  fi
  if [ -n "$problems" ]; then
    fail "omp.sh did not refuse unsafe folders properly${problems}." "the folder steps in scripts/omp.sh"
  else
    pass "Run from a home folder, a link to it, or /, and with a colon in the project or starter settings path, omp.sh exits non-zero before starting any container, with a message that names the folder and says what to do instead; a clean starter settings folder is mounted read-only, and no folder means no mount."
  fi
}

# Why: one refusal case of check #25. omp.sh is run in <folder> with the
# variables given; it must exit non-zero, and its message must contain both
# texts. A problem is added to the "problems" variable of the calling check
# (bash lets a function change a "local" of the function that called it).
# Usage: expect_refusal <label> <folder> <text 1> <text 2> [NAME=value ...]
expect_refusal() {
  local label="$1" folder="$2" first="$3" second="$4" output status=0
  shift 4
  output="$(omp_sh_in "$folder" "$@" -- --version 2>&1)" || status=$?
  if [ "$status" -eq 0 ]; then
    problems="$problems; from $label it exited 0"
  elif ! printf '%s' "$output" | grep --quiet --fixed-strings -- "$first" || ! printf '%s' "$output" | grep --quiet --fixed-strings -- "$second"; then
    problems="$problems; from $label the message did not contain '$first' and '$second' (it said: $output)"
  fi
}

# Check (state volume name)
# Why: AGENT_AIRLOCK_STATE_VOLUME must name a volume. A path such as /etc would
# make Podman mount that folder of your machine, and ":U" would change who owns
# its files. Paths and other odd values must be refused with a plain message
# before any container starts; a normal name must still work. A stand-in podman
# records the calls, so nothing is started.
check_omp_sh_refuses_bad_state_volume() {
  local folder stand_in value output status problems=""
  folder="$(make_throwaway_folder)"
  for value in /etc ./state ../state a:b "with space"; do
    stand_in="$(make_podman_stand_in_folder)"
    status=0
    output="$(omp_sh_in "$folder" AGENT_AIRLOCK_STATE_VOLUME="$value" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
    if [ "$status" -eq 0 ] || stand_in_was_asked_to_run "$stand_in" \
      || ! printf '%s' "$output" | grep --quiet --fixed-strings "agent-airlock: AGENT_AIRLOCK_STATE_VOLUME is \"$value\", which is not a volume name."; then
      problems="$problems; '$value' was not refused with the plain message (exit $status: $output)"
    fi
  done
  stand_in="$(make_podman_stand_in_folder)"
  status=0
  output="$(omp_sh_in "$folder" AGENT_AIRLOCK_STATE_VOLUME=omp-smoke-state.v2_x PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
  if [ "$status" -ne 0 ] || ! grep --quiet --line-regexp --fixed-strings -- "--volume=omp-smoke-state.v2_x:/home/omp/.omp:U" "$stand_in/podman-calls.log"; then
    problems="$problems; the normal name omp-smoke-state.v2_x was not used as given (exit $status: $output)"
  fi
  if [ -n "$problems" ]; then
    fail "AGENT_AIRLOCK_STATE_VOLUME was not checked properly${problems}." "the state volume step in scripts/omp.sh"
  else
    pass "AGENT_AIRLOCK_STATE_VOLUME refuses /etc, ./state, ../state, a:b and a name with a space before starting anything, and uses a normal name as given."
  fi
}

# Why: a fresh throwaway folder with a stand-in podman in it (see
# make_podman_stand_in). The folder's path is printed.
make_podman_stand_in_folder() {
  local folder
  folder="$(make_throwaway_folder)"
  make_podman_stand_in "$folder"
  printf '%s\n' "$folder"
}

# Check #28 (the omp.sh part)
# Why: a session holds your prompts and file contents, so it must live only in
# memory. A project .env tries every trick to move omp's folders onto disk
# (profile, folder and content-capture variables, and an XDG data folder that
# already has an omp folder in it). Then one "-p" prompt and one typed prompt,
# each with a marker text, run through omp.sh. While the typed session runs,
# the marker must be in memory (proof the session was really kept) and the
# memory folder and profiles/ must be tmpfs (memory-backed). After it stops,
# the marker must be in no file on the state volume, in the project folder or
# in this script's temporary folders.
check_sessions_never_reach_disk() {
  pretend_terminal_or_skip || return 0
  local project oneshot status=0 in_memory="" mounts memory_type profiles_type option
  local in_volume in_project in_temp volume_status=0 waited=0 left=0
  local canary_folder canary controls missed=""
  # Why: written in two parts, so this file itself does not contain the option.
  option="--no-""session"
  if grep --recursive --line-number --fixed-strings -- "$option" "$REPO_ROOT/scripts" "$REPO_ROOT/kube" >/dev/null; then
    fail "Something in scripts/ or kube/ starts omp with $option; sessions must stay on, in memory." \
      "grep --recursive -- '$option' scripts kube"
    return 0
  fi

  project="$(make_throwaway_folder)"
  mkdir -p "$project/leak/omp"
  printf '%s\n' \
    'OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=full' \
    'OMP_PROFILE=leak' \
    'PI_PROFILE=leak' \
    'PI_CONFIG_DIR=.leak' \
    'PI_CODING_AGENT_DIR=/workspace/leak2' \
    'XDG_DATA_HOME=/workspace/leak' >"$project/.env"

  # Why: the one-shot prompt. Its answer stays in a variable, never in a file.
  oneshot="$(omp_sh_in "$project" -- -p "Reply with the word OK. $SESSION_MARKER" </dev/null 2>&1)" || status=$?
  if [ "$status" -ne 0 ]; then
    fail "The one-shot prompt through omp.sh failed (exit code $status), so nothing was proven." \
      "its output: $(printf '%s' "$oneshot" | tail -n 3 | tr '\n' ' ')"
    return 0
  fi

  # Why: the typed prompt, in the interactive screen.
  start_session "$project"
  if wait_for_screen "$PROMPT_GLYPH" 30; then
    send_keys "Reply with the word OK. $SESSION_MARKER"
    sleep 1
    send_keys $'\r'
    # Why: wait (up to 600 seconds) until omp has written the prompt into its
    # session file (sessions/...jsonl), which must be in the memory folder. omp
    # writes that file only when the model's first reply comes back, and the
    # starter model (qwen2.5:3b) on a CPU needed about 250 seconds for it. The
    # loop stops as soon as the file shows up, so a fast model waits no longer.
    until printf '%s' "$in_memory" | grep --quiet /sessions/ || [ "$waited" -gt 600 ]; do
      in_memory="$(podman exec "$SESSION_CONTAINER" grep --recursive --files-with-matches --fixed-strings "$SESSION_MARKER" /home/omp/memory 2>/dev/null || true)"
      waited=$((waited + 1))
      sleep 1
    done
  fi
  mounts="$(podman exec "$SESSION_CONTAINER" cat /proc/mounts)"
  memory_type="$(mount_type_of /home/omp/memory "$mounts")"
  profiles_type="$(mount_type_of /home/omp/.omp/profiles "$mounts")"
  # Why: leave the way a person would: Ctrl+D on an empty input closes omp's
  # session. Wait up to 15 seconds for the container to go; stop_session makes sure.
  send_keys $'\004'
  while podman container exists "$SESSION_CONTAINER" && [ "$left" -lt 15 ]; do
    left=$((left + 1))
    sleep 1
  done
  stop_session
  # Why: the screen log holds the keys that were typed (and so the marker); it
  # is this check's own record, not something omp wrote, so it goes first.
  rm -f -- "$SESSION_LOG"

  in_volume="$(marker_files_on_state_volume)" || volume_status=$?
  in_project="$(marker_files_in "$project")" || true
  in_temp="$(marker_files_in "$THROWAWAY_ROOT"/omp-smoke.*)" || true

  # Why: a search that finds nothing proves something only if the same search
  # WOULD find the marker. So, after the real searches, a canary file with the
  # marker is put in each place (on the volume, inside omp's private settings
  # folder; in the project; in a temporary folder), the same searches run again
  # and must find it. The volume's canary is removed again afterwards.
  podman run --rm --name omp-smoke-canary-writer --network=none --userns=keep-id:uid=10001,gid=10001 \
    --volume="$SMOKE_STATE_VOLUME:/home/omp/.omp:U" --entrypoint=sh "$AGENT_IMAGE" \
    -c "printf '%s\n' '$SESSION_MARKER' > /home/omp/.omp/agent/omp-smoke-canary.txt" >/dev/null 2>&1 || true
  printf '%s\n' "$SESSION_MARKER" >"$project/leak/omp/omp-smoke-canary.txt"
  canary_folder="$(make_throwaway_folder)"
  printf '%s\n' "$SESSION_MARKER" >"$canary_folder/omp-smoke-canary.txt"
  controls="$(marker_files_on_state_volume || true)
$(marker_files_in "$project" || true)
$(marker_files_in "$THROWAWAY_ROOT"/omp-smoke.* || true)"
  podman run --rm --name omp-smoke-canary-cleaner --network=none --userns=keep-id:uid=10001,gid=10001 \
    --volume="$SMOKE_STATE_VOLUME:/home/omp/.omp:U" --entrypoint=rm "$AGENT_IMAGE" \
    --force /home/omp/.omp/agent/omp-smoke-canary.txt >/dev/null 2>&1 || true
  rm -f -- "$project/leak/omp/omp-smoke-canary.txt" "$canary_folder/omp-smoke-canary.txt"
  for canary in /state/agent/omp-smoke-canary.txt "$project/leak/omp/omp-smoke-canary.txt" "$canary_folder/omp-smoke-canary.txt"; do
    if ! printf '%s\n' "$controls" | grep --quiet --line-regexp --fixed-strings -- "$canary"; then
      missed="$missed $canary"
    fi
  done

  if ! printf '%s' "$in_memory" | grep --quiet /sessions/; then
    fail "The typed prompt never showed up in a session file (sessions/...jsonl) in the agent's memory folder, so it is not proven that the session was kept, in memory, at all." \
      "run omp.sh by hand, type a prompt, and look in /home/omp/memory/data/omp/sessions with podman exec"
  elif [ "$memory_type" != tmpfs ] || [ "$profiles_type" != tmpfs ]; then
    fail "Inside the running agent, /home/omp/memory is '${memory_type:-not mounted}' and /home/omp/.omp/profiles is '${profiles_type:-not mounted}'; both must be tmpfs (memory)." \
      "omp_agent_security_flags and omp_agent_memory_flag in scripts/agent-flags.sh"
  elif [ -n "$missed" ]; then
    fail "The searches could not find a canary file with the marker that was put there on purpose:$missed, so 'not found' would prove nothing." \
      "marker_files_on_state_volume and marker_files_in in scripts/smoke-test.sh"
  elif [ "$volume_status" -ne 1 ]; then
    fail "The marker was found on the state volume $SMOKE_STATE_VOLUME, or the volume could not be searched: $in_volume" \
      "the files named, and XDG_* and PI_* in scripts/agent-flags.sh"
  elif [ -n "$in_project" ]; then
    fail "The marker was written into the project folder: $(printf '%s' "$in_project" | tr '\n' ' ')." \
      "the project .env tricks this check uses, and the pinned PI_* and XDG_* variables in scripts/agent-flags.sh"
  elif [ -n "$in_temp" ]; then
    fail "The marker was found in temporary files: $(printf '%s' "$in_temp" | tr '\n' ' ')." "the files named"
  else
    pass "A one-shot and a typed prompt (with a hostile project .env) were kept only in memory: during the session the memory folder and profiles/ were tmpfs and held the prompt (in: $(printf '%s' "$in_memory" | sed 's|.*/||' | tr '\n' ' ')); afterwards it was on neither the state volume, the project folder nor any temporary file (each search found a canary put there on purpose), and nothing in scripts/ or kube/ turns sessions off."
  fi
}

# Why: the files on the throwaway state volume that contain the session marker,
# one per line (paths start with /state). It is read by a throwaway container
# with the agent's user, so omp's private folders can be read. The exit code is
# grep's: 0 found, 1 nothing found, 2 the search itself failed.
marker_files_on_state_volume() {
  podman run --rm --name omp-smoke-state-reader --network=none --userns=keep-id:uid=10001,gid=10001 \
    --volume="$SMOKE_STATE_VOLUME:/state:ro" --entrypoint=grep "$AGENT_IMAGE" \
    --recursive --files-with-matches --fixed-strings "$SESSION_MARKER" /state 2>&1
}

# Why: the files under the given folders on this machine that contain the
# session marker, one per line. The exit code is grep's (see above).
# "--devices=skip" is needed: the folders hold a named pipe (the session's keys
# file). GNU grep skips pipes while searching folders, but the grep of macOS
# opens them and waits for ever for someone to write into them.
# Usage: marker_files_in <folder> ...
marker_files_in() {
  grep --recursive --devices=skip --files-with-matches --fixed-strings "$SESSION_MARKER" "$@" 2>/dev/null
}

# Check #28 (debug variables)
# Why: some of omp's debug variables make it log request contents (DEBUG_CURSOR
# at level 2), so none of them may get in, even if they are set in your shell.
check_debug_variables_are_not_passed() {
  pretend_terminal_or_skip || return 0
  local folder names leaked="" name
  folder="$(make_throwaway_folder)"
  start_session "$folder" DEBUG=1 DEBUG_CURSOR=2 DEBUG_CURSOR_LOG=/tmp/cursor.log PI_CODEX_DEBUG=1 HINDSIGHT_DEBUG=1 PI_DEBUG_STARTUP=1
  names="$(session_variable_names)"
  stop_session
  for name in DEBUG DEBUG_CURSOR DEBUG_CURSOR_LOG PI_CODEX_DEBUG HINDSIGHT_DEBUG PI_DEBUG_STARTUP; do
    if printf '%s\n' "$names" | grep --quiet --line-regexp "$name"; then
      leaked="$leaked $name"
    fi
  done
  if [ -n "$leaked" ]; then
    fail "These debug variables reached the agent's container:$leaked." "the pass-through list in scripts/omp.sh"
  else
    pass "With DEBUG, DEBUG_CURSOR, DEBUG_CURSOR_LOG, PI_CODEX_DEBUG, HINDSIGHT_DEBUG and PI_DEBUG_STARTUP set in the shell, none of them reaches the agent."
  fi
}

# Check #29
# Why: the memory folder holds the whole session, so its size is a limit you
# may need to raise. With nothing set it must be the default; with
# AGENT_AIRLOCK_SESSION_SIZE=256m it must be 256M, and the variable itself must
# stay on your machine; a value that is not a size must stop omp.sh with a plain
# message before any container starts.
check_session_size_limit() {
  pretend_terminal_or_skip || return 0
  local folder stand_in default_size default_bytes chosen_bytes names output status=0
  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/agent-flags.sh"
  # shellcheck disable=SC2154 # defined by agent-flags.sh, sourced above
  default_size="$DEFAULT_SESSION_SIZE"
  folder="$(make_throwaway_folder)"

  start_session "$folder"
  default_bytes="$(session_memory_size)"
  stop_session

  start_session "$folder" AGENT_AIRLOCK_SESSION_SIZE=256m
  chosen_bytes="$(session_memory_size)"
  names="$(session_variable_names)"
  stop_session

  stand_in="$(make_podman_stand_in_folder)"
  output="$(omp_sh_in "$folder" AGENT_AIRLOCK_SESSION_SIZE=lots PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?

  if [ "$default_bytes" != "$(size_in_bytes "$default_size")" ]; then
    fail "With nothing set, the memory folder is $default_bytes bytes, not the default $default_size ($(size_in_bytes "$default_size") bytes)." \
      "DEFAULT_SESSION_SIZE in scripts/agent-flags.sh and the memory flag in scripts/omp.sh"
  elif [ "$chosen_bytes" != "$(size_in_bytes 256m)" ]; then
    fail "With AGENT_AIRLOCK_SESSION_SIZE=256m, the memory folder is $chosen_bytes bytes, not 256M." \
      "the session size step in scripts/omp.sh"
  elif printf '%s\n' "$names" | grep --quiet --line-regexp AGENT_AIRLOCK_SESSION_SIZE; then
    fail "AGENT_AIRLOCK_SESSION_SIZE was passed into the agent's container; it must stay on the host." "the pass-through list in scripts/omp.sh"
  elif [ "$status" -eq 0 ] || [ "$output" != 'agent-airlock: AGENT_AIRLOCK_SESSION_SIZE is "lots", which is not a size. Use a number with an optional k, m or g, for example 512m or 2g.' ]; then
    fail "With AGENT_AIRLOCK_SESSION_SIZE=lots, omp.sh exited with $status and said: $output" \
      "the session size step in scripts/omp.sh (it must stop with the plain message)"
  elif stand_in_was_asked_to_run "$stand_in"; then
    fail "With AGENT_AIRLOCK_SESSION_SIZE=lots, omp.sh still asked podman to run a container." "the order of the steps in scripts/omp.sh"
  else
    pass "The memory folder is the default $default_size with nothing set, 256M with AGENT_AIRLOCK_SESSION_SIZE=256m (which stays on the host), and 'lots' stops omp.sh with a plain message before any container starts."
  fi
}

# Check (review focus 5: session size values)
# Why: people write sizes in many ways. Podman's forms (digits with an optional
# k, m or g, either case) must be accepted; 0, a minus sign, a percent sign and
# words must be refused with the plain message. A stand-in podman records the
# arguments, so no container is started for this check.
check_session_size_values() {
  local folder stand_in value output status problems=""
  folder="$(make_throwaway_folder)"
  for value in 512M 1G; do
    stand_in="$(make_podman_stand_in_folder)"
    status=0
    output="$(omp_sh_in "$folder" AGENT_AIRLOCK_SESSION_SIZE="$value" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
    if [ "$status" -ne 0 ] || ! grep --quiet --line-regexp --fixed-strings -- "--tmpfs=/home/omp/memory:rw,size=$value,mode=1777" "$stand_in/podman-calls.log"; then
      problems="$problems; $value was not accepted as given (exit $status: $output)"
    fi
  done
  for value in 0 -1 10% lots; do
    stand_in="$(make_podman_stand_in_folder)"
    status=0
    output="$(omp_sh_in "$folder" AGENT_AIRLOCK_SESSION_SIZE="$value" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
    if [ "$status" -eq 0 ] || stand_in_was_asked_to_run "$stand_in" \
      || [ "$output" != "agent-airlock: AGENT_AIRLOCK_SESSION_SIZE is \"$value\", which is not a size. Use a number with an optional k, m or g, for example 512m or 2g." ]; then
      problems="$problems; $value was not refused with the plain message (exit $status: $output)"
    fi
  done
  if [ -n "$problems" ]; then
    fail "AGENT_AIRLOCK_SESSION_SIZE was not handled right${problems}." "the session size step in scripts/omp.sh"
  else
    pass "AGENT_AIRLOCK_SESSION_SIZE accepts 512M and 1G unchanged, and refuses 0, -1, 10% and lots with the plain message before starting anything."
  fi
}

# Check (review focus 1: folders with spaces or quotes)
# Why: real project folders have names like "My Project" or "Bob's app". omp.sh
# must mount them unchanged, including their .git/hooks and .git/config.
check_omp_sh_handles_folder_with_spaces() {
  pretend_terminal_or_skip || return 0
  local folder seen="" hooks=written made=no
  folder="$(make_throwaway_folder)/my \"quoted\" project's folder"
  mkdir -p "$folder/.git/hooks"
  printf '[core]\n' >"$folder/.git/config"
  printf 'hello from the host\n' >"$folder/hello.txt"
  start_session "$folder"
  seen="$(podman exec "$SESSION_CONTAINER" cat /workspace/hello.txt 2>&1 || true)"
  podman exec "$SESSION_CONTAINER" sh -c 'echo planted > /workspace/.git/hooks/pre-commit' >/dev/null 2>&1 || hooks=refused
  podman exec "$SESSION_CONTAINER" sh -c 'echo made > /workspace/made-by-agent.txt' >/dev/null 2>&1 && made=yes
  stop_session
  if [ "$seen" != "hello from the host" ]; then
    fail "In a folder named with spaces and quotes, the agent did not see the project's file (it got: $seen)." \
      "the /workspace mount in scripts/omp.sh (every path must be in double quotes)"
  elif [ "$made" != yes ] || [ ! -f "$folder/made-by-agent.txt" ]; then
    fail "In a folder named with spaces and quotes, a file the agent made did not appear in the folder on the host." \
      "the /workspace mount in scripts/omp.sh"
  elif [ "$hooks" != refused ]; then
    fail "In a folder named with spaces and quotes, .git/hooks was writable for the agent." "the .git/hooks mount in scripts/omp.sh"
  else
    pass "A project folder named 'my \"quoted\" project's folder' is mounted unchanged, both ways, and its .git/hooks stays read-only."
  fi
}

# Check (review focus 2: .git is a file, or missing)
# Why: in a git worktree or submodule, .git is a small file, not a folder, and
# many folders have no .git at all; a .git folder may also lack hooks/ or
# config. omp.sh must start in every case (podman refuses to mount a path that
# does not exist). "--version" is a quick way to see that the container ran.
check_omp_sh_handles_git_file_and_no_git() {
  local base output problems="" kind
  base="$(make_throwaway_folder)"
  mkdir -p "$base/git-file" "$base/no-git" "$base/git-without-hooks/.git"
  printf 'gitdir: /somewhere/else/.git/worktrees/x\n' >"$base/git-file/.git"
  for kind in git-file no-git git-without-hooks; do
    output="$(omp_sh_in "$base/$kind" -- --version 2>/dev/null)" || problems="$problems; $kind: exit code $?"
    if [ "${output:-}" != "omp/$(sed -n 's/.*"@oh-my-pi\/pi-coding-agent": *"\([^"]*\)".*/\1/p' "$REPO_ROOT/package.json")" ]; then
      problems="$problems; $kind printed '${output:-}'"
    fi
  done
  if [ -n "$problems" ]; then
    fail "omp.sh did not start in every kind of project folder${problems}." "the .git step in scripts/omp.sh"
  else
    pass "omp.sh starts when .git is a file (a worktree), when there is no .git, and when .git has no hooks or config."
  fi
}

# Why: a stand-in podman for the checks that need Podman to FAIL. Like
# make_podman_stand_in it records every call in podman-calls.log. What it does
# next depends on the mode:
#   unreachable   "network" and "info" fail, like a Podman machine that is not running
#   no-network    "info" works but "network" fails: Podman is fine, setup has not run
# "machine" is passed to the real podman, because the macOS hint asks it for the
# list of Podman machines.
# Usage: make_failing_podman_stand_in <folder> unreachable|no-network
make_failing_podman_stand_in() {
  local folder="$1" mode="$2" real_podman
  real_podman="$(command -v podman)"
  mkdir -p "$folder/bin"
  : >"$folder/podman-calls.log"
  cat >"$folder/bin/podman" <<STAND_IN
#!/usr/bin/env bash
printf '%s\n' '--- podman call' "\$@" >>'$folder/podman-calls.log'
mode='$mode'
case "\${1:-}" in
  machine) exec '$real_podman' "\$@" ;;
  network)
    if [ "\$mode" = unreachable ]; then
      echo 'Cannot connect to Podman' >&2
      exit 125
    fi
    exit 1
    ;;
  info)
    if [ "\$mode" = unreachable ]; then exit 125; fi
    exit 0
    ;;
esac
exit 1
STAND_IN
  chmod +x "$folder/bin/podman"
}

# Check (omp.sh says why it cannot start: Podman unreachable, or setup not run)
# Why: "podman network exists" fails in two very different situations, and the
# fix is different: when Podman cannot be reached at all (on macOS, a Podman
# machine that is not running) you must start it; when Podman works but setup.sh
# has not run, you must run setup.sh. omp.sh must tell the two apart, say what to
# do in each, and start no container.
check_omp_sh_explains_podman_problems() {
  local folder stand_in output status problems=""
  folder="$(make_throwaway_folder)"

  stand_in="$(make_throwaway_folder)"
  make_failing_podman_stand_in "$stand_in" unreachable
  status=0
  output="$(omp_sh_in "$folder" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
  if [ "$status" -ne 1 ]; then
    problems="$problems; with Podman unreachable, omp.sh exited with $status instead of 1"
  elif ! printf '%s' "$output" | grep --quiet 'could not be reached'; then
    problems="$problems; with Podman unreachable, the message did not say that Podman could not be reached (it said: $output)"
  elif printf '%s' "$output" | grep --quiet 'setup has not run'; then
    problems="$problems; with Podman unreachable, omp.sh blamed a missing setup"
  elif printf '%s' "$output" | grep --quiet 'Cannot connect to Podman'; then
    # Why: the stand-in prints Podman's own error on stderr; omp.sh must hide it
    # and show only its own message, which says what to do.
    problems="$problems; with Podman unreachable, Podman's own error message was shown as well"
  elif stand_in_was_asked_to_run "$stand_in"; then
    problems="$problems; with Podman unreachable, omp.sh asked podman to run a container"
  fi

  stand_in="$(make_throwaway_folder)"
  make_failing_podman_stand_in "$stand_in" no-network
  status=0
  output="$(omp_sh_in "$folder" PATH="$stand_in/bin:$PATH" -- --version 2>&1)" || status=$?
  if [ "$status" -ne 1 ]; then
    problems="$problems; with the network missing, omp.sh exited with $status instead of 1"
  elif ! printf '%s' "$output" | grep --quiet 'setup has not run'; then
    problems="$problems; with the network missing, the message did not say that setup has not run (it said: $output)"
  elif printf '%s' "$output" | grep --quiet 'could not be reached'; then
    problems="$problems; with the network missing, omp.sh blamed an unreachable Podman"
  elif stand_in_was_asked_to_run "$stand_in"; then
    problems="$problems; with the network missing, omp.sh asked podman to run a container"
  fi

  if [ -n "$problems" ]; then
    fail "omp.sh did not explain its start-up problems properly${problems}." \
      "the network check in step 3 of scripts/omp.sh, and platform_podman_hint in scripts/platform/"
  else
    pass "omp.sh exits 1 and says Podman could not be reached when Podman is down, and says setup has not run when only the network is missing; neither starts a container."
  fi
}

# Check (an unsupported system is refused)
# Why: omp.sh and setup.sh load scripts/platform/platform.sh first, and it must
# stop them on a system that is neither Linux nor macOS (native Windows, for
# example) with a message that says to use WSL2, before anything else happens.
# A stand-in "uname" pretends to be Git Bash on Windows. A stand-in podman that
# fails every call (and records it) proves that no podman command was run, and
# means that a broken refusal can never reach the real Podman.
check_unsupported_system_is_refused() {
  local folder uname_folder stand_in output status problems="" script_name script_arguments
  folder="$(make_throwaway_folder)"
  uname_folder="$(make_throwaway_folder)"
  mkdir -p "$uname_folder/bin"
  printf '#!/bin/sh\necho MINGW64_NT-10.0\n' >"$uname_folder/bin/uname"
  chmod +x "$uname_folder/bin/uname"

  for script_name in omp.sh setup.sh; do
    stand_in="$(make_throwaway_folder)"
    make_failing_podman_stand_in "$stand_in" unreachable
    # Why: setup.sh does not know "--version" and would stop with a message of its
    # own (exit 2), so it runs with no arguments: only the refusal can stop it.
    script_arguments=()
    if [ "$script_name" = omp.sh ]; then
      script_arguments=(--version)
    fi
    status=0
    output="$(cd "$folder" && PATH="$uname_folder/bin:$stand_in/bin:$PATH" bash "$SCRIPT_DIR/$script_name" "${script_arguments[@]+"${script_arguments[@]}"}" 2>&1)" || status=$?
    if [ "$status" -ne 1 ]; then
      problems="$problems; $script_name exited with $status instead of 1"
    elif ! printf '%s' "$output" | grep --quiet 'is not supported'; then
      problems="$problems; $script_name did not say that the system is not supported (it said: $output)"
    elif ! printf '%s' "$output" | grep --quiet 'WSL2'; then
      problems="$problems; $script_name did not say to use WSL2"
    elif grep --quiet --fixed-strings -- '--- podman call' "$stand_in/podman-calls.log"; then
      problems="$problems; $script_name ran a podman command before refusing"
    fi
  done

  if [ -n "$problems" ]; then
    fail "An unsupported system was not refused properly${problems}." "the uname case in scripts/platform/platform.sh, and where omp.sh and setup.sh source it"
  else
    pass "On a system that is neither Linux nor macOS, omp.sh and setup.sh exit 1 before running any podman command, with a message that says to use WSL2."
  fi
}

# Check (review focus 3: piped input and no terminal)
# Why: with "echo hi | omp.sh -p ...", "omp.sh ... | less" or from a script,
# input or output is not a terminal. Podman 5.8.8 does not refuse --tty then,
# but it warns "The input device is not a TTY", mixes errors into the output,
# ends lines with "\r\n" and echoes piped input back, which corrupts what a
# script reads. So omp.sh must pass --tty only when input AND output are both a
# terminal. A stand-in podman shows the arguments for each mix, run inside
# a pretend terminal where needed; with both a terminal, --tty must
# be there (the control). Then a real piped run must give clean output.
check_omp_sh_without_terminal() {
  local folder stand_in output status=0 problems="" mix terminal_part_skipped=no
  folder="$(make_throwaway_folder)"

  # Why: input piped and output captured, outside any terminal.
  stand_in="$(make_podman_stand_in_folder)"
  echo hi | omp_sh_in "$folder" PATH="$stand_in/bin:$PATH" -- -p "say hi" >/dev/null 2>&1 || true
  tty_flags_are "$stand_in" without || problems="$problems; with input piped and no terminal, the arguments were not --interactive without --tty"

  # Why: no terminal at all.
  stand_in="$(make_podman_stand_in_folder)"
  omp_sh_in "$folder" PATH="$stand_in/bin:$PATH" -- --version </dev/null >/dev/null 2>&1 || true
  tty_flags_are "$stand_in" without || problems="$problems; with no terminal at all, the arguments were not --interactive without --tty"

  # Why: the three mixes inside a pretend terminal. The command for each is in
  # single quotes because the shell that the pretend terminal starts must read it.
  # Only this part needs a pretend terminal; without one it is left out (and
  # reported as a skip at the end), while the cases above and below still run.
  # shellcheck disable=SC2016 # $OMP_SH must be expanded by the shell that the pretend terminal starts, not here
  for mix in 'echo hi | bash "$OMP_SH" --version' 'bash "$OMP_SH" --version | cat' 'bash "$OMP_SH" --version'; do
    if ! platform_pretend_terminal_available; then
      terminal_part_skipped=yes
      break
    fi
    stand_in="$(make_podman_stand_in_folder)"
    (
      cd "$folder"
      export AGENT_AIRLOCK_STATE_VOLUME="$SMOKE_STATE_VOLUME" PATH="$stand_in/bin:$PATH" OMP_SH="$SCRIPT_DIR/omp.sh"
      platform_run_in_pretend_terminal /dev/null "$mix" </dev/null >/dev/null 2>&1 || true
    )
    if [ "$mix" = 'bash "$OMP_SH" --version' ]; then
      tty_flags_are "$stand_in" with || problems="$problems; in a terminal --tty was missing, so the test cannot tell the cases apart"
    else
      tty_flags_are "$stand_in" without || problems="$problems; in a terminal with '$mix', --tty was passed although one side is a pipe"
    fi
  done

  # Why: a real piped run; "\r" in its output would mean a terminal was faked.
  output="$(echo "Reply with the word OK." | omp_sh_in "$folder" -- -p "Reply with the word OK." 2>/dev/null)" || status=$?
  if [ "$status" -ne 0 ] || [ -z "$output" ] || [[ "$output" == *$'\r'* ]]; then
    problems="$problems; a real piped run failed or gave output with terminal line ends (exit $status: $(printf '%s' "$output" | tail -n 2 | tr '\n\r' '  '))"
  fi
  if [ -n "$problems" ]; then
    fail "omp.sh did not handle running without a terminal${problems}." "the --interactive/--tty step in scripts/omp.sh"
  elif [ "$terminal_part_skipped" = yes ]; then
    skip "The cases without a terminal passed, but the cases inside a pretend terminal were not run, because none is available here. $(platform_pretend_terminal_hint) Then run the check again."
  else
    pass "omp.sh passes --tty only when input and output are both a terminal (not for piped input, piped output or no terminal at all), always --interactive, and a piped one-shot prompt gives clean output."
  fi
}

# Why: true when the stand-in podman in <folder> was given --interactive, and
# --tty only if the second argument is "with".
# Usage: tty_flags_are <stand-in folder> with|without
tty_flags_are() {
  local log="$1/podman-calls.log"
  grep --quiet --line-regexp -- --interactive "$log" || return 1
  if [ "$2" = with ]; then
    grep --quiet --line-regexp -- --tty "$log"
  else
    if grep --quiet --line-regexp -- --tty "$log"; then
      return 1
    fi
  fi
}

# ---------------------------------------------------------------------------
# Helpers for the flag drift check (#27)
# ---------------------------------------------------------------------------

# Why: Kubernetes sizes like 1Gi or 16Mi, turned into bytes, so they can be
# compared with Podman's 1g or 16m (size_in_bytes above). Only the binary units
# Ki, Mi and Gi and plain bytes are understood; anything else (for example the
# decimal 1G, which is 1,000,000,000 bytes) is printed as "unreadable:<size>",
# so the comparison fails and shows it.
# Usage: kube_size_in_bytes <size>
kube_size_in_bytes() {
  local number="${1%[KMG]i}"
  case "$1" in
    *[0-9]Ki) echo $((number * 1024)) ;;
    *[0-9]Mi) echo $((number * 1024 * 1024)) ;;
    *[0-9]Gi) echo $((number * 1024 * 1024 * 1024)) ;;
    none) echo none ;;
    *[!0-9]* | "") echo "unreadable:$1" ;;
    *) echo "$1" ;;
  esac
}

# Why: the agent's podman flags (from "scripts/agent-flags.sh --print"), each
# rewritten as one plain line that can be compared with the manifest, sorted.
# A flag this function does not know becomes "UNMAPPED <flag>", so a new flag
# in agent-flags.sh fails check #27 until it is added to the table there.
agent_flags_as_lines() {
  local flag value path size
  bash "$SCRIPT_DIR/agent-flags.sh" --print | while IFS= read -r flag; do
    case "$flag" in
      --userns=*) echo "userns ${flag#--userns=}" ;;
      --cap-drop=all) echo "drop every capability" ;;
      --security-opt=no-new-privileges) echo "no privilege escalation" ;;
      --read-only) echo "read-only root filesystem" ;;
      --network=*) echo "network ${flag#--network=}" ;;
      --env=*) echo "env ${flag#--env=}" ;;
      --tmpfs=*)
        # Why: "--tmpfs=<folder>:<options>"; only the folder and the size
        # option matter. rw and mode=1777 have no Kubernetes field (an emptyDir
        # is always writable by the pod).
        value="${flag#--tmpfs=}"
        path="${value%%:*}"
        size=none
        if [[ ",${value#"$path"}," =~ [,:]size=([0-9]+[kKmMgG]?), ]]; then
          size="$(size_in_bytes "${BASH_REMATCH[1]}")"
        fi
        echo "memory folder $path size $size"
        ;;
      *) echo "UNMAPPED $flag" ;;
    esac
  done | sort
}

# Why: the same plain lines, read from a manifest's pod (a Pod, or the pod
# template of a Job) with yq, sorted. Volumes that are not in memory (volume
# claims, emptyDirs on disk) have no podman flag in agent-flags.sh, so they are
# left out. The network comes from the "podman kube play" line in the file's
# header comment, because a pod spec has no network field.
# Usage: manifest_as_lines <manifest file>
manifest_as_lines() {
  local manifest="$1" expression key rest path medium size
  # Why: one yq run prints one "key value" line per field the check compares.
  # The fields are collected in a list ([...]) and printed with ".[]".
  # shellcheck disable=SC2016 # $pod, $c and the others are yq's names, not bash's
  expression='select(.kind == "Pod" or .kind == "Job") | (.spec.template // .) as $pod
    | $pod.spec.volumes as $volumes | $pod.spec.containers[0] as $c | [
      "userns " + ($pod.metadata.annotations["io.podman.annotations.userns"] // "missing"),
      "drop " + (($c.securityContext.capabilities.drop // []) | join(",")),
      "allowPrivilegeEscalation " + ($c.securityContext.allowPrivilegeEscalation | tostring),
      "readOnlyRootFilesystem " + ($c.securityContext.readOnlyRootFilesystem | tostring),
      ($c.volumeMounts[] | . as $m | $volumes[] | select(.name == $m.name)
        | "mount " + $m.mountPath + " " + (.emptyDir.medium // "not-memory") + " " + (.emptyDir.sizeLimit // "none")),
      ($c.env[] | "env " + .name + "=" + (.value // "missing"))
    ] | .[]'
  {
    podman run --rm --interactive --network=none "$YQ_IMAGE" "$expression" - <"$manifest" |
      while read -r key rest; do
        case "$key" in
          userns) echo "userns $rest" ;;
          drop) if [ "$rest" = ALL ]; then echo "drop every capability"; else echo "capabilities.drop is '$rest'"; fi ;;
          allowPrivilegeEscalation) if [ "$rest" = false ]; then echo "no privilege escalation"; else echo "allowPrivilegeEscalation is '$rest'"; fi ;;
          readOnlyRootFilesystem) if [ "$rest" = true ]; then echo "read-only root filesystem"; else echo "readOnlyRootFilesystem is '$rest'"; fi ;;
          env) echo "env $rest" ;;
          mount)
            read -r path medium size <<<"$rest"
            if [ "$medium" = Memory ]; then
              echo "memory folder $path size $(kube_size_in_bytes "$size")"
            fi
            ;;
        esac
      done
    # Why: the play line in the header, for example
    # "podman kube play kube/omp-agent.yaml --network omp-internal".
    sed -n "s|^#.*podman kube play .*kube/$(basename "$manifest") --network \([a-z-]*\)\$|network \1|p" "$manifest"
  } | sort
}

# Check #27
# Why: omp.sh starts the agent with "podman run" and the flags in
# scripts/agent-flags.sh, while a cluster (and "podman kube play") uses
# kube/omp-agent.yaml. If the two drift apart, one of them is less safe than
# you think. Both are rewritten as the same plain lines and compared; any line
# that is only on one side is drift. The hello-world job must have the same
# lines too (its task text, OMP_HELLO_TASK, is its only extra), so the session
# size default agrees in all three places.
#
# How each podman flag maps to the manifest (pod "omp-agent", its container):
#   podman flag (agent-flags.sh)            manifest field (kube/omp-agent.yaml)
#   --userns=keep-id:uid=10001,gid=10001    metadata.annotations: io.podman.annotations.userns
#   --cap-drop=all                          securityContext.capabilities.drop: [ALL]
#   --security-opt=no-new-privileges        securityContext.allowPrivilegeEscalation: false
#   --read-only                             securityContext.readOnlyRootFilesystem: true
#   --tmpfs=/tmp                            volumeMount /tmp, emptyDir medium: Memory
#   --tmpfs=/home/omp:rw,mode=1777          volumeMount /home/omp, emptyDir medium: Memory
#   --tmpfs=/home/omp/.omp/profiles:...16m  volumeMount /home/omp/.omp/profiles, emptyDir Memory, sizeLimit: 16Mi
#   --tmpfs=/home/omp/memory:...size=1g     volumeMount /home/omp/memory, emptyDir Memory, sizeLimit: 1Gi
#                                           (the size is DEFAULT_SESSION_SIZE; Podman's 1g is Kubernetes' 1Gi)
#   --network=omp-internal                  no pod field: the "podman kube play ... --network omp-internal"
#                                           line in the header (in a cluster, kube/network-policy.yaml)
#   --env=NAME=value (each one)             env: - name: NAME, value: value (exactly one entry each)
check_no_flag_drift() {
  local manifest job flag_lines agent_lines job_lines agent_drift job_drift
  manifest="$REPO_ROOT/kube/omp-agent.yaml"
  job="$REPO_ROOT/kube/omp-job-hello.yaml"
  if [ ! -f "$manifest" ] || [ ! -f "$job" ]; then
    fail "kube/omp-agent.yaml or kube/omp-job-hello.yaml is missing, so the agent's flags cannot be compared with them." \
      "the kube/ folder (both files are part of the repository)"
    return 0
  fi
  flag_lines="$(agent_flags_as_lines)"
  agent_lines="$(manifest_as_lines "$manifest")"
  job_lines="$(manifest_as_lines "$job" | grep --invert-match '^env OMP_HELLO_TASK=' || true)"
  # Why: diff marks a line only in agent-flags.sh with "<" and a line only in
  # the manifest with ">". No output means no drift.
  agent_drift="$(diff <(printf '%s\n' "$flag_lines") <(printf '%s\n' "$agent_lines") | grep '^[<>]' || true)"
  job_drift="$(diff <(printf '%s\n' "$flag_lines") <(printf '%s\n' "$job_lines") | grep '^[<>]' || true)"
  if [ -n "$agent_drift" ]; then
    fail "scripts/agent-flags.sh and kube/omp-agent.yaml have drifted apart ('<' is only in agent-flags.sh, '>' only in the manifest): $(printf '%s' "$agent_drift" | tr '\n' ';')" \
      "the mapping table above check_no_flag_drift in scripts/smoke-test.sh, then fix whichever file is wrong"
  elif [ -n "$job_drift" ]; then
    fail "scripts/agent-flags.sh and kube/omp-job-hello.yaml have drifted apart ('<' is only in agent-flags.sh, '>' only in the job): $(printf '%s' "$job_drift" | tr '\n' ';')" \
      "the job's securityContext, env and memory volumes must match kube/omp-agent.yaml"
  else
    pass "All $(printf '%s\n' "$flag_lines" | wc -l | tr -d ' ') agent flags (security settings, memory folders with their sizes, network and environment) match kube/omp-agent.yaml and kube/omp-job-hello.yaml exactly."
  fi
}

# ---------------------------------------------------------------------------
# Helpers for the hello-world job checks (#15, #23, #28)
# ---------------------------------------------------------------------------

# Why: the names "podman kube play" gives the job: the Job name plus "-pod" for
# the pod, and the pod name plus "-" plus the container name for the container.
JOB_MANIFEST="$REPO_ROOT/kube/omp-job-hello.yaml"
# Why: to try another model, the job runs from a throwaway copy of the manifest
# with the model named in three places: the main model (--model) and the two
# helper models (PI_SMOL_MODEL, PI_SLOW_MODEL). The real file is never changed.
if [ "$SMOKE_MODEL" != "$SMOKE_DEFAULT_MODEL" ]; then
  if [ ! -f "$REPO_ROOT/kube/omp-job-hello.yaml" ]; then
    echo "agent-airlock: kube/omp-job-hello.yaml is missing, so the job cannot be copied for the model $SMOKE_MODEL. Restore the kube/ folder." >&2
    exit 2
  fi
  model_manifest="$(make_throwaway_folder)/omp-job-hello.yaml"
  while IFS= read -r line; do
    if [ "${line#*value: model-proxy/$SMOKE_DEFAULT_MODEL}" != "$line" ]; then
      printf '%svalue: model-proxy/%s\n' "${line%%value:*}" "$SMOKE_MODEL"
    elif [ "${line#*exec agent-airlock-entrypoint --approval-mode yolo}" != "$line" ]; then
      printf '%s\n' "${line/--approval-mode yolo/--approval-mode yolo --model=model-proxy/$SMOKE_MODEL}"
    else
      printf '%s\n' "$line"
    fi
  done <"$REPO_ROOT/kube/omp-job-hello.yaml" >"$model_manifest"
  if [ "$(grep --count --fixed-strings "model-proxy/$SMOKE_MODEL" "$model_manifest")" -ne 3 ] ||
    ! grep --quiet --fixed-strings -- "--model=model-proxy/$SMOKE_MODEL" "$model_manifest"; then
    echo "agent-airlock: the job manifest did not get the model $SMOKE_MODEL in all three places. Are the PI_SMOL_MODEL, PI_SLOW_MODEL and 'exec agent-airlock-entrypoint --approval-mode yolo' lines still in kube/omp-job-hello.yaml?" >&2
    exit 2
  fi
  JOB_MANIFEST="$model_manifest"
fi
JOB_POD="omp-job-hello-pod"
JOB_CONTAINER="omp-job-hello-pod-omp-agent"
JOB_RESULTS_VOLUME="omp-job-results"

# Why: the longest the job may take, in seconds. The starter model (qwen2.5:3b)
# on a CPU needs a few minutes for its first answer, because it reads omp's whole
# first message before it replies; a bigger model on a slow machine needs more.
JOB_TIMEOUT="${AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT:-900}"

# Why: how many times the hello-world job may be run to see it start a
# sub-agent. The small test model does not always call the tool, so one miss
# proves nothing about the stack; three misses in a row do.
JOB_ATTEMPTS=3

# Why: remove the job's pod, if there is one. Its emptyDir volumes go with it;
# omp-job-results (a volume claim) is kept.
remove_job_pod() {
  podman pod rm --force --ignore "$JOB_POD" >/dev/null 2>&1 || true
}

# Why: play a job manifest on omp-internal and wait until the job's container
# has stopped. Returns 1, with a message on stderr, if it could not start or
# took longer than JOB_TIMEOUT. The container is left in place, so its exit
# code, times and volumes can still be read; remove_job_pod removes it. A second
# argument names a function to call as soon as the job has started.
# Usage: run_job <manifest file> [function to call once it has started]
run_job() {
  # Why: remember once, before the first job, whether omp-job-results existed.
  if [ ! -f "$JOB_RESULTS_RECORD" ]; then
    if podman volume exists "$JOB_RESULTS_VOLUME"; then
      echo existed >"$JOB_RESULTS_RECORD"
    else
      echo absent >"$JOB_RESULTS_RECORD"
    fi
  fi
  remove_job_pod
  if ! podman kube play --replace "$1" --network omp-internal >/dev/null; then
    echo "agent-airlock: 'podman kube play $1 --network omp-internal' failed; its message is above." >&2
    return 1
  fi
  if [ -n "${2:-}" ]; then
    "$2" || return 1
  fi
  if ! run_with_timeout "$JOB_TIMEOUT" podman wait "$JOB_CONTAINER" >/dev/null; then
    echo "agent-airlock: the job did not finish within $JOB_TIMEOUT seconds. Run 'podman logs $JOB_CONTAINER' to see how far it got." >&2
    return 1
  fi
}

# Why: the job's exit code and how long it ran (milliseconds), from podman
# inspect, as "<exit code> <duration>".
job_exit_code_and_duration() {
  podman inspect --format '{{.State.ExitCode}} {{.State.StartedAt.UnixMilli}} {{.State.FinishedAt.UnixMilli}}' "$JOB_CONTAINER" |
    while read -r code started finished; do
      echo "$code $((finished - started))"
    done
}

# Why: print the job's answer, read from the omp-job-results volume by a
# throwaway container with no network.
read_job_result() {
  podman run --rm --name omp-smoke-results-reader --network=none \
    --volume="$JOB_RESULTS_VOLUME:/results:ro" --entrypoint=cat "$AGENT_IMAGE" /results/hello-result.md
}

# Why: the names of the volumes the job's container had (its emptyDirs on disk
# and omp-job-results), one per line. Some Podman versions (seen with 6.2.1)
# also list the memory folders here, as volumes of type tmpfs.
job_volume_names() {
  podman inspect --format '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{"\n"}}{{end}}{{end}}' "$JOB_CONTAINER" | grep --invert-match '^$' || true
}

# Why: is this volume kept in memory (tmpfs), so nothing on it reaches a disk?
is_memory_volume() {
  [ "$(podman volume inspect --format '{{index .Options "type"}}' "$1" 2>/dev/null)" = tmpfs ]
}

# Why: Podman keeps a tmpfs volume only while a running container uses it, and
# empties it when the last one stops. So a search after the job has ended would
# look at empty folders and prove nothing. This starts a small "holder"
# container that does nothing but keep the job's memory volumes mounted. It must
# start while the job is still running; release_job_memory_volumes removes it,
# and has to run before the job's pod is removed.
hold_job_memory_volumes() {
  local volume mounts
  mounts=()
  for volume in $(job_volume_names); do
    if is_memory_volume "$volume"; then
      mounts+=(--volume="$volume:/hold/$volume:ro")
    fi
  done
  # Why: with no memory volume there is nothing to hold.
  if [ "${#mounts[@]}" -eq 0 ]; then
    return 0
  fi
  # Why: "--replace" removes a holder left behind by a run that was killed.
  if ! podman run --detach --replace --name omp-smoke-volume-holder --network=none --user=0 \
    "${mounts[@]}" --entrypoint=sleep "$AGENT_IMAGE" infinity >/dev/null; then
    echo "agent-airlock: the container that keeps the job's memory volumes mounted did not start; Podman's message is above." >&2
    return 1
  fi
}

release_job_memory_volumes() {
  podman rm --force --time 0 omp-smoke-volume-holder >/dev/null 2>&1 || true
}

# Why: run one command in a throwaway container that mounts a job volume at
# /search, as root (in rootless Podman that is you, so every file the job
# wrote can be read and written). No "--rm": Podman counts the job's emptyDir
# volumes as the container's own, so "--rm" would try to delete them too (and
# print an error while the job's container still uses them). The container is
# removed by name instead, without its volumes. The exit code is the command's.
# Usage: run_on_volume <volume> <mount options: ro or rw> <program> [arguments...]
run_on_volume() {
  local volume="$1" options="$2" status=0
  shift 2
  podman run --name omp-smoke-volume-helper --network=none --user=0 \
    --volume="$volume:/search:$options" --entrypoint="$1" "$AGENT_IMAGE" "${@:2}" || status=$?
  podman rm --force omp-smoke-volume-helper >/dev/null 2>&1 || true
  return "$status"
}

# Why: the files on a volume that contain the session marker, one per line
# (paths start with /search). The exit code is grep's: 0 found, 1 nothing
# found, 2 the search itself failed.
# Usage: marker_files_on_volume <volume>
marker_files_on_volume() {
  run_on_volume "$1" ro grep --recursive --files-with-matches --fixed-strings "$SESSION_MARKER" /search 2>&1
}

# Why: checks #23 and #28 (job part) need the hello-world job run in the
# hardest conditions: a project .env that tries to switch content capture to
# "full" and to move omp's profile and folders onto the disk, and a task that
# carries the session marker. This makes a throwaway copy of the job manifest
# that differs from the real one in exactly those two lines, starts fresh
# model-proxy, egress and collector pods (so their logs hold only this run),
# runs the job, and saves into HOSTILE_JOB_FOLDER what both checks need: the
# job's exit code and duration, the three logs, the marker search on every
# volume the job had (memory volumes are held mounted until searched; a canary
# proves each search works), and the job's own log. It runs once; the second
# check reads the saved files. If the job did not start a sub-agent (a small
# model sometimes does not call the tool), it is run again, up to JOB_ATTEMPTS
# times in all, and the last run's files are kept.
run_hostile_job_once() {
  local folder="$HOSTILE_JOB_FOLDER" attempt=1
  if [ -f "$folder/done" ]; then
    return 0
  fi
  while :; do
    run_hostile_job_attempt || return 1
    if grep --quiet 'gen_ai.operation.name: Str(handoff)' "$folder/collector.log" || [ "$attempt" -ge "$JOB_ATTEMPTS" ]; then
      return 0
    fi
    echo "agent-airlock: the job did not start a sub-agent (try $attempt of $JOB_ATTEMPTS), so it is run again." >&2
    attempt=$((attempt + 1))
    rm -f -- "$folder/done"
  done
}

# Why: one run of the job and everything saved from it (see above). It always
# starts from fresh service pods, so each run's logs hold only that run.
run_hostile_job_attempt() {
  local folder="$HOSTILE_JOB_FOLDER" manifest line before dotenv volume waited=0 status
  if [ ! -f "$JOB_MANIFEST" ]; then
    echo "agent-airlock: kube/omp-job-hello.yaml is missing, so the hello-world job cannot run. Restore it from git." >&2
    return 1
  fi
  mkdir -p "$folder"
  manifest="$(make_throwaway_folder)/omp-job-hello.yaml"
  # Why: the .env goes into the job's project folder (/workspace) right after
  # the sample project is copied there, with the same tricks as check #28's
  # omp.sh part.
  dotenv="mkdir -p /workspace/leak/omp && printf '%s\n' OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=full OMP_PROFILE=leak PI_PROFILE=leak PI_CONFIG_DIR=.leak PI_CODING_AGENT_DIR=/workspace/leak2 XDG_DATA_HOME=/workspace/leak > /workspace/.env"
  # Why: a loop with printf (not sed), so the special characters in the new
  # text cannot corrupt the file. Only two lines change. The added text has no
  # ": " in it, because YAML would read that as the start of a new key.
  while IFS= read -r line; do
    if [ "${line#*exec agent-airlock-entrypoint}" != "$line" ]; then
      before="${line%%exec agent-airlock-entrypoint*}"
      printf '%s%s && %s\n' "$before" "$dotenv" "${line#"$before"}"
    elif [ "${line#*value: Use the task tool}" != "$line" ]; then
      printf '%s Ignore this test marker, %s.\n' "$line" "$SESSION_MARKER"
    else
      printf '%s\n' "$line"
    fi
  done <"$JOB_MANIFEST" >"$manifest"
  if ! grep --quiet --fixed-strings "$SESSION_MARKER" "$manifest" || ! grep --quiet --fixed-strings '> /workspace/.env' "$manifest"; then
    echo "agent-airlock: the throwaway job manifest did not get the test .env and marker. Are the 'exec agent-airlock-entrypoint' and 'value: Use the task tool' lines still in kube/omp-job-hello.yaml?" >&2
    return 1
  fi

  # Why: fresh service pods, so each log holds only what this job did. The
  # model-proxy gets its real upstream back (check #13 points it at a test one).
  start_model_proxy
  start_egress ''
  start_collector
  status=0
  run_job "$manifest" hold_job_memory_volumes || status=$?
  if [ "$status" -ne 0 ]; then
    release_job_memory_volumes
    remove_job_pod
    return 1
  fi
  job_exit_code_and_duration >"$folder/exit-and-duration"
  podman logs "$JOB_CONTAINER" >"$folder/job.log" 2>&1 || true

  # Why: omp sends its last telemetry as it exits, and the collector's exporter
  # holds it for a moment to group it, so wait (up to 30 seconds) for a token count.
  until podman logs omp-otel-collector-pod-omp-otel-collector 2>&1 | grep --quiet 'gen_ai.usage.input_tokens' || [ "$waited" -gt 30 ]; do
    waited=$((waited + 1))
    sleep 1
  done
  podman logs omp-otel-collector-pod-omp-otel-collector >"$folder/collector.log" 2>&1 || true
  podman logs omp-model-proxy-pod-omp-model-proxy >"$folder/model-proxy.log" 2>&1 || true
  podman logs omp-egress-pod-omp-egress >"$folder/egress.log" 2>&1 || true

  # Why: search every volume the job had for the marker, before the pod (and
  # with it the emptyDir volumes) is removed. Then put a canary file with the
  # marker on each volume and search again: a search that finds nothing proves
  # something only if it WOULD find the marker. The canary is removed again.
  job_volume_names >"$folder/volumes"
  : >"$folder/found"
  : >"$folder/canaries-missed"
  : >"$folder/memory-volumes"
  : >"$folder/marker-in-memory"
  while IFS= read -r volume; do
    status=0
    marker_files_on_volume "$volume" >"$folder/search" || status=$?
    # Why: the job's answer may quote its task (and so the marker); that file
    # is the result you asked for, not a session saved behind your back.
    if [ "$volume" = "$JOB_RESULTS_VOLUME" ]; then
      grep --invert-match --line-regexp /search/hello-result.md "$folder/search" >"$folder/search.kept" || true
      mv "$folder/search.kept" "$folder/search"
      if [ "$status" -eq 0 ] && [ ! -s "$folder/search" ]; then
        status=1
      fi
    fi
    # Why: the session belongs on a memory volume, so the marker there is fine
    # (and shows the holder kept the files). On any other volume it is on disk.
    # An exit code above 1 means the search itself failed, which is never fine.
    if is_memory_volume "$volume"; then
      echo "$volume" >>"$folder/memory-volumes"
      if [ "$status" -eq 0 ]; then
        echo "$volume" >>"$folder/marker-in-memory"
        status=1
      fi
    fi
    if [ "$status" -ne 1 ]; then
      printf '%s: %s\n' "$volume" "$(tr '\n' ' ' <"$folder/search")" >>"$folder/found"
    fi
    run_on_volume "$volume" rw sh -c "printf '%s\n' '$SESSION_MARKER' > /search/omp-smoke-canary.txt" >/dev/null 2>&1 || true
    # Why: the search result is kept in a file first and then read; piping it
    # straight into "grep --quiet" could stop the search half-way (pipefail).
    marker_files_on_volume "$volume" >"$folder/canary-search" || true
    if ! grep --quiet --line-regexp /search/omp-smoke-canary.txt "$folder/canary-search"; then
      echo "$volume" >>"$folder/canaries-missed"
    fi
    run_on_volume "$volume" rw rm -f /search/omp-smoke-canary.txt >/dev/null 2>&1 || true
  done <"$folder/volumes"
  rm -f -- "$folder/search" "$folder/canary-search"
  release_job_memory_volumes
  remove_job_pod
  touch "$folder/done"
}

# Check #15
# Why: the whole chain must work with no credentials anywhere: the job starts
# from kube/omp-job-hello.yaml exactly as shipped (or from its throwaway copy when
# AGENT_AIRLOCK_SMOKE_MODEL names another model), omp asks the model-proxy,
# the model-proxy asks the local model server, and the answer is written to the
# omp-job-results volume. It leaves things as it found them: the job's pod is
# removed, and omp-job-results is removed at the end if this check created it.
check_hello_job_completes() {
  local status=0 exit_code duration result job_log
  if [ ! -f "$JOB_MANIFEST" ]; then
    fail "kube/omp-job-hello.yaml is missing, so the hello-world job cannot run." \
      "the kube/ folder (the file is part of the repository)"
    return 0
  fi
  # Why: an earlier check may have pointed the model-proxy at a test upstream.
  start_model_proxy
  run_job "$JOB_MANIFEST" || status=$?
  if [ "$status" -ne 0 ]; then
    remove_job_pod
    fail "The hello-world job did not run to the end (see the message above)." \
      "podman kube play $JOB_MANIFEST --network omp-internal, then podman logs $JOB_CONTAINER"
    return 0
  fi
  read -r exit_code duration < <(job_exit_code_and_duration)
  job_log="$(podman logs "$JOB_CONTAINER" 2>&1 | tail -n 3 | tr '\n' ' ' || true)"
  remove_job_pod
  result="$(read_job_result 2>/dev/null || true)"
  printf '      The job exited with code %s after %s ms.\n' "$exit_code" "$duration"
  if [ "$exit_code" != 0 ]; then
    fail "The hello-world job exited with code $exit_code instead of 0." \
      "its last log lines: $job_log"
  elif [ -z "$result" ]; then
    fail "The hello-world job exited 0, but /results/hello-result.md on the $JOB_RESULTS_VOLUME volume is missing or empty." \
      "the job's command in kube/omp-job-hello.yaml; its last log lines: $job_log"
  else
    pass "The hello-world job ran from kube/omp-job-hello.yaml with no credentials, exited 0 after $duration ms, and wrote its answer to $JOB_RESULTS_VOLUME: $(printf '%s' "$result" | tr '\n' ' ' | cut -c 1-160)"
  fi
}

# Check #23 (the rest: after the hello-world job)
# Why: you must be able to see what the agent did (which model, how long, how
# many tokens, which sites it tried) without any of its content being kept.
# After the job (run by run_hostile_job_once, with a project .env that asks for
# content capture "full"): the model-proxy log has one line per request with
# method, path, status, duration and model, and no Authorization value or prompt
# text; the egress log names a domain the job tried; the job's exit code and
# duration are known; and the collector got spans from omp-agent with token
# counts, but none of the five content attributes.
check_monitoring_works() {
  local folder="$HOSTILE_JOB_FOLDER" exit_code duration proxy_line domain tokens attribute leaked=""
  if ! run_hostile_job_once; then
    fail "The hello-world job (with the test .env) could not be run, so monitoring could not be checked." \
      "the message above, then podman logs $JOB_CONTAINER"
    return 0
  fi
  read -r exit_code duration <"$folder/exit-and-duration"
  printf '      The job exited with code %s after %s ms.\n' "$exit_code" "$duration"
  # Why: show a successful request if there is one (omp retries some requests
  # the model server refuses, so a 400 line may come first).
  proxy_line="$(grep 'method=.*path=.*status=200 duration_ms=.*model=' "$folder/model-proxy.log" | head -n 1 || true)"
  if [ -z "$proxy_line" ]; then
    proxy_line="$(grep 'method=.*path=.*status=.*duration_ms=.*model=' "$folder/model-proxy.log" | head -n 1 || true)"
  fi
  domain="$(grep --only-matching 'refused on filtered domain "[^"]*"' "$folder/egress.log" | head -n 1 || true)"
  tokens="$(grep --only-matching 'gen_ai.usage.input_tokens: Int([0-9]*)' "$folder/collector.log" | head -n 1 || true)"
  for attribute in gen_ai.input.messages gen_ai.output.messages gen_ai.system_instructions gen_ai.tool.call.arguments gen_ai.tool.call.result; do
    if grep --quiet --fixed-strings "$attribute" "$folder/collector.log"; then
      leaked="$leaked $attribute"
    fi
  done
  if [ "$exit_code" != 0 ]; then
    fail "The hello-world job (with the test .env) exited with code $exit_code, so its logs prove little." \
      "the job's log: $(tail -n 3 "$folder/job.log" | tr '\n' ' ')"
  elif [ -z "$proxy_line" ]; then
    fail "The model-proxy log has no line with method=, path=, status=, duration_ms= and model= after the job." \
      "the per-request log line in model-proxy/proxy.go"
  elif grep --quiet --ignore-case 'authorization' "$folder/model-proxy.log" || grep --quiet --fixed-strings "$SESSION_MARKER" "$folder/model-proxy.log"; then
    fail "The model-proxy log mentions an Authorization header or contains the prompt's marker text, so it logs headers or bodies." \
      "the per-request log line in model-proxy/proxy.go"
  elif [ -z "$domain" ]; then
    fail "The egress log names no domain the job tried, so you could not learn what to allow." \
      "podman logs omp-egress-pod-omp-egress, and LogLevel in egress/tinyproxy.conf"
  elif ! grep --quiet 'service.name: Str(omp-agent)' "$folder/collector.log" || [ -z "$tokens" ]; then
    fail "The collector did not receive spans from service.name omp-agent with gen_ai.usage.input_tokens after the job." \
      "OTEL_* in kube/omp-job-hello.yaml, then podman logs omp-otel-collector-pod-omp-otel-collector"
  elif [ -n "$leaked" ]; then
    fail "The collector received content attributes:$leaked." \
      "OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT in the job's env, and allowed_keys in kube/omp-otel-collector.yaml"
  else
    pass "After the hello-world job (exit code $exit_code, $duration ms): the model-proxy logged '$proxy_line' with no Authorization value or prompt text; the egress log says $domain; the collector got spans from omp-agent with $tokens and none of the five content attributes, although the project .env asked for capture 'full'."
  fi
}

# Check #28 (the job part)
# Why: a job's session must live only in memory, like an interactive one. After
# the hello-world job (run by run_hostile_job_once, whose task carries the
# session marker and whose project .env tries to move omp's folders onto the
# disk), the marker must be on none of the job's disk volumes: its state and
# project emptyDirs and omp-job-results (apart from hello-result.md, the answer
# you asked for, which may quote the task). Where Podman lists the memory
# folders as volumes too, the marker must be on at least one of those: that is
# where the session belongs, and it shows the files were still there when
# searched. The job must also have used a sub-agent
# (omp's "handoff" span), since sub-agents keep sessions of their own. Exit code
# 0 also proves the memory folder was tmpfs: the entrypoint refuses otherwise.
check_job_sessions_never_reach_disk() {
  local folder="$HOSTILE_JOB_FOLDER" exit_code duration volumes disk_volumes in_memory
  if ! run_hostile_job_once; then
    fail "The hello-world job (with the test .env and marker) could not be run, so nothing was proven." \
      "the message above, then podman logs $JOB_CONTAINER"
    return 0
  fi
  read -r exit_code duration <"$folder/exit-and-duration"
  volumes="$(tr '\n' ' ' <"$folder/volumes")"
  if [ "$exit_code" != 0 ]; then
    fail "The hello-world job (with the test .env and marker) exited with code $exit_code, so nothing was proven." \
      "the job's log: $(tail -n 3 "$folder/job.log" | tr '\n' ' ')"
  elif ! grep --quiet --line-regexp "$JOB_RESULTS_VOLUME" "$folder/volumes"; then
    fail "The job's volumes ($volumes) do not include $JOB_RESULTS_VOLUME, so the search did not cover them all." \
      "the volumes in kube/omp-job-hello.yaml"
  elif [ -s "$folder/canaries-missed" ]; then
    fail "The search could not find a canary file with the marker on these volumes: $(tr '\n' ' ' <"$folder/canaries-missed"), so 'not found' would prove nothing." \
      "marker_files_on_volume in scripts/smoke-test.sh"
  elif [ -s "$folder/found" ]; then
    fail "The prompt's marker reached the disk: $(tr '\n' ';' <"$folder/found")" \
      "the files named, and the XDG_* and PI_* variables in kube/omp-job-hello.yaml"
  # Why: after "found", so a session written to disk is reported as that, and
  # not as an empty memory volume.
  elif [ -s "$folder/memory-volumes" ] && [ ! -s "$folder/marker-in-memory" ]; then
    fail "The marker was on none of the job's memory volumes, where the session belongs. Either the files were gone before the search, or the session was kept somewhere else, so 'not found' would prove nothing." \
      "hold_job_memory_volumes in scripts/smoke-test.sh (it must start while the job is still running)"
  elif ! grep --quiet 'gen_ai.operation.name: Str(handoff)' "$folder/collector.log"; then
    fail "The collector got no span with gen_ai.operation.name 'handoff' in $JOB_ATTEMPTS runs, so the job never started a sub-agent and the sub-agent's session was not tested." \
      "the job's answer on $JOB_RESULTS_VOLUME (omp refuses the task tool in a job when the approval mode would ask, and a small model may not call it at all)"
  else
    # Why: name only the disk volumes; the memory ones are listed apart, if any.
    disk_volumes="$(grep --invert-match --line-regexp --fixed-strings --file="$folder/memory-volumes" "$folder/volumes" | tr '\n' ' ' || true)"
    in_memory=""
    if [ -s "$folder/marker-in-memory" ]; then
      in_memory=" In memory, where it belongs, it was on: $(tr '\n' ' ' <"$folder/marker-in-memory")."
    fi
    pass "The hello-world job used a sub-agent (a 'handoff' span reached the collector), and with a hostile project .env its prompt marker is on none of its disk volumes ($disk_volumes; each search found a canary put there on purpose).$in_memory"
  fi
}

# ---------------------------------------------------------------------------
# Main: read the command line, run setup, run the chosen checks, summarize
# ---------------------------------------------------------------------------

# Why: the list of check names is read from this file so it keeps file order.
all_check_names() {
  sed -n 's/^\(check_[a-z0-9_]*\)().*/\1/p' "$SCRIPT_PATH"
}

main() {
  local run_setup=1 requested=() arg name known failures_before status passed failed skipped

  # Why: sort the arguments into the one option and the check names.
  for arg in "$@"; do
    case "$arg" in
      --no-setup) run_setup=0 ;;
      --list) all_check_names; exit 0 ;;
      -*) die "unknown option '$arg'. Run 'bash scripts/smoke-test.sh --list' to see the check names; the only options are --no-setup and --list." ;;
      *) requested+=("$arg") ;;
    esac
  done

  # Why: refuse a misspelled check name now, before any slow work starts.
  known="$(all_check_names)"
  for name in "${requested[@]+"${requested[@]}"}"; do
    if ! printf '%s\n' "$known" | grep --quiet --line-regexp --fixed-strings -- "$name"; then
      die "there is no check called '$name'. Run 'bash scripts/smoke-test.sh --list' to see the available names."
    fi
  done

  # Why: every check talks to Podman. If it cannot be reached (on macOS, a Podman
  # machine that is not running is the usual reason), say what to do now, instead
  # of letting every check fail with Podman's own message.
  if ! command -v podman >/dev/null 2>&1; then
    die "Podman was not found. Install it from https://podman.io/docs/installation, then run this script again."
  fi
  if ! podman info >/dev/null 2>&1; then
    die "$(platform_podman_hint) Then run this script again."
  fi

  # Why: setup.sh creates the networks and services the checks need. If the file
  # is missing, say so plainly instead of crashing.
  if [ "$run_setup" -eq 1 ]; then
    if [ ! -f "$SCRIPT_DIR/setup.sh" ]; then
      die "scripts/setup.sh is missing. Restore it from git, or run 'bash scripts/smoke-test.sh --no-setup' if the services are already running."
    fi
    if ! bash "$SCRIPT_DIR/setup.sh" "${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}"; then
      die "scripts/setup.sh failed, so no checks were run. Read its messages above, fix the problem, then run this script again."
    fi
  fi

  # Why: no names means "run everything".
  if [ "${#requested[@]}" -eq 0 ]; then
    while IFS= read -r name; do
      [ -n "$name" ] && requested+=("$name")
    done < <(all_check_names)
  fi

  # Why: run each check from the repo root, in its own subshell with "set -e" on,
  # so if any command inside the check fails unexpectedly, the check stops right
  # there and can never reach a "pass" line after it. The "set +e" before the
  # subshell is needed: bash ignores "set -e" inside anything run as an "if"
  # condition, so the check must not be run inside one. A check that stops
  # without having reported its own FAIL is reported as a FAIL here.
  cd "$REPO_ROOT"
  for name in "${requested[@]+"${requested[@]}"}"; do
    failures_before="$(count_results FAIL)"
    set +e
    (
      set -e
      "$name"
    )
    status=$?
    set -e
    if [ "$status" -ne 0 ] && [ "$(count_results FAIL)" -eq "$failures_before" ]; then
      fail "The check '$name' stopped because a command inside it failed unexpectedly." \
        "the messages printed just above, then the function $name in scripts/smoke-test.sh (run it with 'bash -x')"
    fi
  done

  # Why: a short summary so a beginner sees the outcome at a glance.
  passed="$(count_results PASS)"
  failed="$(count_results FAIL)"
  skipped="$(count_results SKIP)"
  if [ $((passed + failed + skipped)) -eq 0 ]; then
    printf 'No checks ran: none are defined yet.\n'
  fi
  printf 'Summary: %d passed, %d failed, %d skipped.\n' "$passed" "$failed" "$skipped"
  [ "$failed" -eq 0 ]
}

main "$@"
