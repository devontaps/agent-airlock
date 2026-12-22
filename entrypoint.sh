#!/bin/sh
# Runs every time the container starts, just before omp.
#   1. Stops if telemetry could carry your prompts and files
#   2. Stops if /home/omp/memory is not memory-backed (your session could reach disk)
#   3. Creates the folders omp needs inside that memory
#   4. Looks for your starter settings in /etc/omp/defaults
#   5. Copies each one into omp's settings folder, ONLY if it isn't there yet
#   6. Starts omp with whatever you typed after the image name
set -eu

# Why: content capture must always be exactly "none". A project .env could turn it
# back on, so we check the real value here and refuse to start otherwise.
# ${VAR-} gives an empty text instead of an error when the variable is unset.
CAPTURE="${OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT-}"
if [ "$CAPTURE" != "none" ]; then
    echo "agent-airlock: refusing to start omp, because OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT is \"$CAPTURE\" instead of \"none\", so telemetry could carry your prompts and files. Remove whatever sets it (for example a project .env) and start again." >&2
    exit 1
fi

# Why: sessions must only live in memory, never on disk. /proc/mounts lists every
# mount as "device mount-point type options ...". We want the exact mount point
# /home/omp/memory with type tmpfs (memory-backed), so /home/omp/memory2 won't match.
# The last matching line wins, because a later mount hides an earlier one.
MEMORY_FOLDER="/home/omp/memory"
MEMORY_TYPE=""
while read -r _ MOUNT_POINT MOUNT_TYPE _; do
    if [ "$MOUNT_POINT" = "$MEMORY_FOLDER" ]; then
        MEMORY_TYPE="$MOUNT_TYPE"
    fi
done </proc/mounts
if [ "$MEMORY_TYPE" != "tmpfs" ]; then
    echo "agent-airlock: refusing to start omp, because $MEMORY_FOLDER is not memory-backed storage, so your session could be written to disk. Start the agent with scripts/omp.sh, or mount a memory volume there (see kube/omp-agent.yaml)." >&2
    exit 1
fi

# Why: omp only uses $XDG_*_HOME/omp when that folder already exists. Without it,
# omp would quietly fall back to ~/.omp on disk. The image sets the three XDG
# variables to places inside the memory folder, so we create the omp folders there.

# Why: a failed mkdir would otherwise end the script with no explanation, so each
# one says what went wrong and what to do next.
for XDG_FOLDER in "${XDG_DATA_HOME-}" "${XDG_STATE_HOME-}" "${XDG_CACHE_HOME-}"; do
    if [ -n "$XDG_FOLDER" ] && ! mkdir --parents "$XDG_FOLDER/omp"; then
        echo "agent-airlock: refusing to start omp, because the folder $XDG_FOLDER/omp could not be created. Check that the memory volume at $MEMORY_FOLDER is writable by this user and start again." >&2
        exit 1
    fi
done

# Why: starter settings are copied into omp's settings folder, which lives under
# HOME, so HOME must be set. Without it the script would stop with a cryptic error.
if [ -z "${HOME-}" ]; then
    echo "agent-airlock: refusing to start omp, because HOME is not set, so omp has no settings folder. Start the container with HOME=/home/omp and try again." >&2
    exit 1
fi
DEFAULTS_FOLDER="/etc/omp/defaults"
OMP_SETTINGS_FOLDER="$HOME/.omp/agent"
if ! mkdir --parents "$OMP_SETTINGS_FOLDER"; then
    echo "agent-airlock: refusing to start omp, because the settings folder $OMP_SETTINGS_FOLDER could not be created. Check that $HOME is writable by this user and start again." >&2
    exit 1
fi

if [ -d "$DEFAULTS_FOLDER" ]; then
    # Names starting with a dot (like .env) are skipped, so secrets never get copied.
    for SOURCE in "$DEFAULTS_FOLDER"/*; do
        # An empty folder gives us the literal text "*". Skip it.
        if [ ! -e "$SOURCE" ]; then
            continue
        fi
        NAME="$(basename "$SOURCE")"
        DESTINATION="$OMP_SETTINGS_FOLDER/$NAME"
        # Messages go to stderr (>&2) so they never mix with omp's output.
        if [ -e "$DESTINATION" ]; then
            echo "agent-airlock: keeping your existing $NAME" >&2
        else
            echo "agent-airlock: adding starter $NAME" >&2
            cp --recursive "$SOURCE" "$DESTINATION"
        fi
    done
fi

# Why: starter files are copied once and then kept, so a models.yml from an older
# version may not list the model that PI_SMOL_MODEL or PI_SLOW_MODEL now names.
# omp's sub-agents use those two models, so they would fail with an error that
# is hard to trace back to this file. This only warns: your models.yml stays as
# it is. "$1" is the variable's name, "$2" its value, like model-proxy/qwen2.5:3b.
MODELS_FILE="$OMP_SETTINGS_FOLDER/models.yml"
check_helper_model() {
    if [ -z "$2" ] || [ ! -f "$MODELS_FILE" ]; then
        return 0
    fi
    MODEL_ID="${2#*/}"
    if ! grep --quiet --fixed-strings -- "id: $MODEL_ID" "$MODELS_FILE"; then
        echo "agent-airlock: $1 is $2, but $MODELS_FILE does not list the model $MODEL_ID, so sub-agents will fail. Add a line '- id: $MODEL_ID' to it, or delete it to get the new starter file, then start again." >&2
    fi
}
check_helper_model PI_SMOL_MODEL "${PI_SMOL_MODEL-}"
check_helper_model PI_SLOW_MODEL "${PI_SLOW_MODEL-}"

# exec: omp takes this script's place, so Ctrl+C and exit codes behave normally.
# "$@": everything typed after the image name, e.g. --version or -p "say hi".
exec omp "$@"
