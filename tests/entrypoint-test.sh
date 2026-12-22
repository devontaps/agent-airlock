#!/usr/bin/env bash
# Tests for entrypoint.sh, the helper that runs just before omp in the image.
#
# Each test starts a throwaway Debian container, mounts entrypoint.sh and a fake
# "omp" into it, and checks what the entrypoint did. Nothing touches your own
# files: every container is removed, and every temporary folder is deleted.
#
# Run it from the repository root:
#   bash tests/entrypoint-test.sh
#
# It uses Docker when found, otherwise Podman. To force one, set CONTAINER_TOOL:
#   CONTAINER_TOOL=podman bash tests/entrypoint-test.sh
set -euo pipefail

# Why: tests must work no matter which folder you run them from.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="docker.io/library/debian:13-slim"

# Why: the same tests should run with Docker or Podman, whichever is installed.
if [ -z "${CONTAINER_TOOL:-}" ]; then
    if command -v docker >/dev/null 2>&1; then
        CONTAINER_TOOL=docker
    else
        CONTAINER_TOOL=podman
    fi
fi

# Why: every test makes a temporary folder here, and one cleanup removes them all
# even when a test fails half way.
WORK_FOLDER="$(mktemp -d "${TMPDIR:-/tmp}/omp-entrypoint-test.XXXXXX")"
CONTAINER_NAMES=()
cleanup() {
    for NAME in "${CONTAINER_NAMES[@]+"${CONTAINER_NAMES[@]}"}"; do
        "$CONTAINER_TOOL" rm --force "$NAME" >/dev/null 2>&1 || true
    done
    rm -rf "$WORK_FOLDER"
}
trap cleanup EXIT

PASSED=0
FAILED=0

# Why: one place decides how a result looks, so every test reports the same way.
pass() {
    echo "PASS: $1"
    PASSED=$((PASSED + 1))
}
fail() {
    echo "FAIL: $1"
    FAILED=$((FAILED + 1))
}

# Why: the fake omp lets us see exactly which arguments the entrypoint passed on,
# without needing the real omp. The "x" folders are readable by the container user.
FAKE_BIN="$WORK_FOLDER/fake-bin"
mkdir -p "$FAKE_BIN"
cat >"$FAKE_BIN/omp" <<'FAKE'
#!/bin/sh
for ARGUMENT in "$@"; do
    echo "fake-omp-argument: $ARGUMENT"
done
echo "fake-omp-started"
FAKE
chmod 755 "$FAKE_BIN" "$FAKE_BIN/omp"

# Why: starter files like the ones the image ships, including a secret-like
# dotfile that must never be copied.
make_defaults() {
    DEFAULTS="$WORK_FOLDER/defaults-$1"
    mkdir -p "$DEFAULTS/rules"
    echo "model: starter" >"$DEFAULTS/config.yml"
    echo "be kind" >"$DEFAULTS/rules/style.md"
    echo "SECRET=1" >"$DEFAULTS/.env"
    chmod -R a+rX "$DEFAULTS"
}

# Why: one function builds the container the way the real image runs it: a
# non-root user (10001) whose HOME is /home/omp, the same XDG folders, and a
# memory-backed /home/omp/memory. Pass --no-memory to leave the tmpfs out.
# Everything after "--" is the command to run inside. Output includes stderr.
start_container() {
    local WITH_MEMORY=yes
    if [ "$1" = "--no-memory" ]; then
        WITH_MEMORY=no
        shift
    fi
    local EXTRA_FLAGS=()
    while [ "$1" != "--" ]; do
        EXTRA_FLAGS+=("$1")
        shift
    done
    shift
    local MEMORY_FLAGS=()
    if [ "$WITH_MEMORY" = yes ]; then
        MEMORY_FLAGS=(--tmpfs /home/omp/memory)
    fi
    local NAME="omp-entrypoint-test-$$-$RANDOM"
    CONTAINER_NAMES+=("$NAME")
    # --tmpfs /home/omp:mode=1777 gives the non-root user a writable HOME.
    "$CONTAINER_TOOL" run --name "$NAME" --rm \
        --user 10001:10001 \
        --read-only \
        --cap-drop ALL \
        --security-opt label=disable \
        --env HOME=/home/omp \
        --env XDG_DATA_HOME=/home/omp/memory/data \
        --env XDG_STATE_HOME=/home/omp/memory/state \
        --env XDG_CACHE_HOME=/home/omp/memory/cache \
        --env PATH="/fake-bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        --tmpfs /home/omp:mode=1777 \
        "${MEMORY_FLAGS[@]+"${MEMORY_FLAGS[@]}"}" \
        --volume "$REPO_ROOT/entrypoint.sh:/usr/local/bin/agent-airlock-entrypoint:ro" \
        --volume "$FAKE_BIN:/fake-bin:ro" \
        "${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}" \
        "$IMAGE" "$@" 2>&1
}

# Why: the usual flags for a run that should start omp successfully.
GOOD_ENV=(--env OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=none)
ENTRYPOINT=/usr/local/bin/agent-airlock-entrypoint

test_first_run_adds_starter_files() {
    make_defaults first
    local OUTPUT
    # sh -c runs the entrypoint as a child process, so we can print its exit code after omp ends.
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT; echo exit=\$?" || true)"
    if echo "$OUTPUT" | grep --quiet "adding starter config.yml" &&
        echo "$OUTPUT" | grep --quiet "adding starter rules" &&
        echo "$OUTPUT" | grep --quiet --line-regexp "exit=0"; then
        pass "The first run adds the starter files to the settings folder."
    else
        fail "The first run should add the starter files, but the output was: $OUTPUT"
    fi
}

test_second_run_keeps_changed_config() {
    make_defaults second
    local OUTPUT
    # One sh -c runs the entrypoint twice as child processes, so both runs share the same
    # container (and its files) while the edit happens in between.
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT >/dev/null 2>&1; echo 'model: mine' >/home/omp/.omp/agent/config.yml; $ENTRYPOINT >/dev/null 2>&1; cat /home/omp/.omp/agent/config.yml" || true)"
    if echo "$OUTPUT" | grep --quiet --line-regexp "model: mine"; then
        pass "The second run keeps a config.yml you changed."
    else
        fail "The second run should keep your changed config.yml, but the output was: $OUTPUT"
    fi
}

test_warns_when_helper_model_is_not_listed() {
    make_defaults helper-missing
    printf '%s\n' "providers:" "  model-proxy:" "    models:" "      - id: qwen2.5:0.5b" >"$DEFAULTS/models.yml"
    chmod a+r "$DEFAULTS/models.yml"
    local OUTPUT
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --env PI_SMOL_MODEL=model-proxy/qwen2.5:3b \
        --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT; echo exit=\$?" || true)"
    if echo "$OUTPUT" | grep --quiet "PI_SMOL_MODEL is model-proxy/qwen2.5:3b, but .* does not list the model qwen2.5:3b" &&
        echo "$OUTPUT" | grep --quiet --line-regexp "exit=0"; then
        pass "The entrypoint warns, and still starts omp, when PI_SMOL_MODEL names a model that models.yml does not list."
    else
        fail "A missing helper model should give a warning and exit 0, but the output was: $OUTPUT"
    fi
}

test_no_warning_when_helper_models_are_listed() {
    make_defaults helper-listed
    printf '%s\n' "providers:" "  model-proxy:" "    models:" "      - id: qwen2.5:3b" >"$DEFAULTS/models.yml"
    chmod a+r "$DEFAULTS/models.yml"
    local OUTPUT
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --env PI_SMOL_MODEL=model-proxy/qwen2.5:3b \
        --env PI_SLOW_MODEL=model-proxy/qwen2.5:3b --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT; echo exit=\$?" || true)"
    if ! echo "$OUTPUT" | grep --quiet "does not list the model" && echo "$OUTPUT" | grep --quiet --line-regexp "exit=0"; then
        pass "The entrypoint stays quiet when models.yml lists the models PI_SMOL_MODEL and PI_SLOW_MODEL name."
    else
        fail "No warning was expected, but the output was: $OUTPUT"
    fi
}

test_dotfiles_are_never_copied() {
    make_defaults dotfiles
    local OUTPUT
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT >/dev/null 2>&1; ls --almost-all /home/omp/.omp/agent" || true)"
    if echo "$OUTPUT" | grep --quiet --line-regexp "config.yml" && ! echo "$OUTPUT" | grep --quiet --line-regexp --fixed-strings ".env"; then
        pass "A dotfile such as .env is never copied into the settings folder."
    else
        fail "The .env dotfile must not be copied, but the settings folder holds: $OUTPUT"
    fi
}

test_arguments_pass_through() {
    make_defaults arguments
    local OUTPUT
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        "$ENTRYPOINT" -p "say hi" --version || true)"
    if echo "$OUTPUT" | grep --quiet --line-regexp "fake-omp-argument: -p" &&
        echo "$OUTPUT" | grep --quiet --line-regexp "fake-omp-argument: say hi" &&
        echo "$OUTPUT" | grep --quiet --line-regexp "fake-omp-argument: --version"; then
        pass "Arguments typed after the image name reach omp unchanged."
    else
        fail "omp should receive -p, 'say hi' and --version, but the output was: $OUTPUT"
    fi
}

test_refuses_when_capture_is_not_none() {
    make_defaults capture
    local CASE OUTPUT SHOWN
    local ALL_OK=yes
    # Each case is a flag that sets the variable, or nothing at all for "unset".
    for CASE in unset empty full; do
        local FLAGS=()
        SHOWN=""
        case "$CASE" in
        empty) FLAGS=(--env OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=) ;;
        full)
            FLAGS=(--env OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=full)
            SHOWN="full"
            ;;
        esac
        local EXPECTED="agent-airlock: refusing to start omp, because OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT is \"$SHOWN\" instead of \"none\", so telemetry could carry your prompts and files. Remove whatever sets it (for example a project .env) and start again."
        OUTPUT="$(start_container "${FLAGS[@]+"${FLAGS[@]}"}" --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
            sh -c "$ENTRYPOINT; echo exit=\$?" || true)"
        if ! echo "$OUTPUT" | grep --quiet --line-regexp --fixed-strings "$EXPECTED" || ! echo "$OUTPUT" | grep --quiet --line-regexp "exit=1" ||
            echo "$OUTPUT" | grep --quiet "fake-omp-started"; then
            ALL_OK=no
            echo "  case '$CASE' gave: $OUTPUT"
        fi
    done
    if [ "$ALL_OK" = yes ]; then
        pass "The entrypoint refuses to start omp when content capture is unset, empty or full."
    else
        fail "The entrypoint should refuse to start omp unless content capture is exactly none."
    fi
}

test_refuses_without_memory_folder() {
    make_defaults nomemory
    local OUTPUT
    local EXPECTED="agent-airlock: refusing to start omp, because /home/omp/memory is not memory-backed storage, so your session could be written to disk. Start the agent with scripts/omp.sh, or mount a memory volume there (see kube/omp-agent.yaml)."
    # /home/omp/memory2 is a memory folder too, but not the exact one that counts.
    OUTPUT="$(start_container --no-memory "${GOOD_ENV[@]}" --tmpfs /home/omp/memory2 \
        --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT; echo exit=\$?" || true)"
    if echo "$OUTPUT" | grep --quiet --line-regexp --fixed-strings "$EXPECTED" && echo "$OUTPUT" | grep --quiet --line-regexp "exit=1" &&
        ! echo "$OUTPUT" | grep --quiet "fake-omp-started"; then
        pass "The entrypoint refuses to start omp when /home/omp/memory is not a tmpfs."
    else
        fail "The entrypoint should refuse without a tmpfs at /home/omp/memory, but the output was: $OUTPUT"
    fi
}

test_creates_xdg_omp_folders() {
    make_defaults xdg
    local OUTPUT
    # omp only uses $XDG_*_HOME/omp when that folder already exists, so the
    # entrypoint must create all three before omp starts.
    OUTPUT="$(start_container "${GOOD_ENV[@]}" --volume "$DEFAULTS:/etc/omp/defaults:ro" -- \
        sh -c "$ENTRYPOINT >/dev/null 2>&1; ls --directory /home/omp/memory/data/omp /home/omp/memory/state/omp /home/omp/memory/cache/omp" || true)"
    if [ "$(echo "$OUTPUT" | grep --count '^/home/omp/memory/.*/omp$')" = 3 ]; then
        pass "The entrypoint creates the omp folder under the data, state and cache folders."
    else
        fail "The three XDG omp folders should exist, but the output was: $OUTPUT"
    fi
}

# Why: a pull may be needed once; after that the tests run offline.
if ! "$CONTAINER_TOOL" image exists "$IMAGE" 2>/dev/null && ! "$CONTAINER_TOOL" image inspect "$IMAGE" >/dev/null 2>&1; then
    "$CONTAINER_TOOL" pull "$IMAGE" >/dev/null
fi

for TEST in test_first_run_adds_starter_files test_second_run_keeps_changed_config \
    test_dotfiles_are_never_copied test_arguments_pass_through \
    test_refuses_when_capture_is_not_none test_refuses_without_memory_folder \
    test_creates_xdg_omp_folders test_warns_when_helper_model_is_not_listed \
    test_no_warning_when_helper_models_are_listed; do
    "$TEST"
done

echo "$PASSED passed, $FAILED failed."
if [ "$FAILED" -ne 0 ]; then
    exit 1
fi
