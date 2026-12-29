#!/usr/bin/env bash
#
# omp.sh: runs omp (the coding agent) inside a locked-down container, on the
# project folder you are in. Use it exactly like omp:
#
#   cd ~/projects/my-app
#   /path/to/agent-airlock/scripts/omp.sh                 start an interactive session
#   /path/to/agent-airlock/scripts/omp.sh -p "say hi"     ask one question, print the answer, stop
#   /path/to/agent-airlock/scripts/omp.sh --version       print omp's version
#
# Before the first run, run "bash scripts/setup.sh" once: it builds the images
# and starts the model-proxy, the egress proxy and the telemetry collector. This
# script starts only the agent.
#
# Optional settings. Set them in your shell before running this script; they
# are read here, on your machine, and are not passed into the container. The one
# exception: the value of AGENT_AIRLOCK_HELPER_MODEL becomes PI_SMOL_MODEL and
# PI_SLOW_MODEL:
#   AGENT_AIRLOCK_SESSION_SIZE   memory for the session, e.g. 2g (default: 1g)
#   AGENT_AIRLOCK_STATE_VOLUME   the volume that keeps omp's settings (default: omp-state)
#   AGENT_AIRLOCK_HELPER_MODEL   the model for sub-agents and reviewers, e.g.
#                                model-proxy/qwen2.5:7b (default: model-proxy/qwen2.5:3b)
#   AGENT_AIRLOCK_IMAGE          the image to run (default: localhost/agent-airlock;
#                                a name with "browser" in it gets more shared memory)
#   AGENT_AIRLOCK_ALLOW_COMMITS  "yes" lets the agent commit, by making .git
#                                writable apart from hooks and config. This is less
#                                safe: see the .git step below (default: no)
#
# Your own starter settings: put config.yml, models.yml and so on in
#   ${XDG_CONFIG_HOME:-$HOME/.config}/agent-airlock/omp-defaults
# It is mounted read-only at /etc/omp/defaults, and its files are copied into
# omp's settings on the first run only (examples are in examples/omp-defaults/).
#
# It runs on Linux, on macOS (with the bash 3.2 that macOS ships) and inside WSL
# on Windows, and uses only options that every one of those systems understands.
# Messages from this script start with "agent-airlock:" and go to stderr.

# Why: stop on errors and unset variables, so a typo fails loudly, not silently.
set -euo pipefail

# Why: one place for the messages, so each one starts with "agent-airlock:" and
# goes to stderr, where it never mixes with omp's own output.
say() {
  printf 'agent-airlock: %s\n' "$1" >&2
}

# Why: find the folder this script is in, even when it is started through a
# link (for example one you put in ~/bin), because agent-flags.sh lives next to it.
# The loop follows the link one step at a time with plain "readlink", which works
# the same on Linux and macOS ("readlink --canonicalize" exists only on Linux).
# It gives up after 40 steps, so two links that point at each other cannot loop for ever.
script_path="${BASH_SOURCE[0]}"
link_steps=0
while [ -L "$script_path" ]; do
  link_steps=$((link_steps + 1))
  if [ "$link_steps" -gt 40 ]; then
    say "the link $script_path leads in a circle, so omp.sh could not find its own folder. Start it by its real path instead."
    exit 1
  fi
  link_target="$(readlink "$script_path")"
  case "$link_target" in
    /*) script_path="$link_target" ;;
    *) script_path="$(dirname "$script_path")/$link_target" ;;
  esac
done
SCRIPT_DIR="$(cd -P -- "$(dirname "$script_path")" && pwd -P)"

# Why: the few things that differ between Linux, WSL and macOS live in
# scripts/platform/. Here it is used for one thing: the hint shown when Podman
# cannot be reached. A system that is not supported stops right here, with a message.
# shellcheck source=scripts/platform/platform.sh
source "$SCRIPT_DIR/platform/platform.sh"

# ---------------------------------------------------------------------------
# Step 1: is Podman installed?
# ---------------------------------------------------------------------------

# Why: everything below uses Podman, so say so up front if it is missing.
if ! command -v podman >/dev/null 2>&1; then
  say "Podman was not found. Install it from https://podman.io/docs/installation, then run 'bash $SCRIPT_DIR/setup.sh' and try again."
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 2: refuse your home folder, the root folder and paths Podman cannot mount
# ---------------------------------------------------------------------------

# Why: the agent can read and change everything in the folder it runs in. In
# your home folder that would include your SSH keys, browser data and every
# other project; in / it would be the whole machine. "pwd -P" gives the real
# path (links resolved), so a link to your home folder is refused too.
current_folder="$(pwd -P)"
home_folder=""
if [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
  home_folder="$(cd "$HOME" && pwd -P)"
fi
if [ "$current_folder" = "/" ]; then
  say "refusing to run in the root folder (/), because the agent could read everything on this machine. Run omp.sh from inside a project folder instead."
  exit 1
fi
if [ -n "$home_folder" ] && [ "$current_folder" = "$home_folder" ]; then
  say "refusing to run in your home folder ($current_folder), because the agent could read everything in it. Run omp.sh from inside a project folder instead."
  exit 1
fi

# Why: Podman's --volume uses ":" to separate the folder from where it goes in
# the container, so a folder whose path contains ":" would be mounted wrongly.
if [[ "$current_folder" == *:* ]]; then
  say "refusing to run in $current_folder, because its path contains a colon (:), which Podman cannot mount. Rename the folder (or one above it) so its path has no colon, then try again."
  exit 1
fi

# Why: omp.sh mounts .git read-only (see the .git step below). If .git were a
# link, Podman would mount whatever it points to, anywhere on your machine, and
# the agent could read it.
if [ -L "$current_folder/.git" ]; then
  say "refusing to run in $current_folder, because its .git is a link, and mounting it would show the agent whatever it points to. Replace the link with a real .git folder, or run omp.sh from another folder."
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 3: has setup.sh run?
# ---------------------------------------------------------------------------

# Why: the agent only works on the private network omp-internal, and it needs
# the model-proxy to reach a model. Both are made by setup.sh.
if ! podman network exists omp-internal 2>/dev/null; then
  # Why: this command also fails when Podman cannot be reached at all (on macOS,
  # a Podman machine that is not running). That is checked only now, after a
  # failure, so a normal start pays nothing for it. Podman's own error message is
  # hidden above, because both cases below print a message that says what to do.
  if ! podman info >/dev/null 2>&1; then
    say "$(platform_podman_hint) Then run omp.sh again."
    exit 1
  fi
  say "the private network omp-internal does not exist, so setup has not run yet. Run 'bash $SCRIPT_DIR/setup.sh', then try again."
  exit 1
fi
if [ "$(podman pod inspect --format '{{.State}}' omp-model-proxy-pod 2>/dev/null || true)" != "Running" ]; then
  say "the model-proxy (pod omp-model-proxy-pod) is not running, so the agent could not reach a model. Run 'bash $SCRIPT_DIR/setup.sh', then try again."
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 4: check the session size and the state volume name
# ---------------------------------------------------------------------------

# Why: the agent's flags are kept in one file, shared with the smoke test, so
# they can never drift apart. It defines omp_agent_security_flags,
# omp_agent_environment, omp_agent_memory_flag and DEFAULT_SESSION_SIZE.
# shellcheck source=SCRIPTDIR/agent-flags.sh
source "$SCRIPT_DIR/agent-flags.sh"

# Why: the session lives in memory, and this is how much it may use. Podman's
# "size=" takes digits with an optional k, m or g (either case); anything else,
# including 0, is refused here with a plain message instead of a Podman error.
session_size="${AGENT_AIRLOCK_SESSION_SIZE:-$DEFAULT_SESSION_SIZE}"
if ! [[ "$session_size" =~ ^[1-9][0-9]*[kKmMgG]?$ ]]; then
  say "AGENT_AIRLOCK_SESSION_SIZE is \"$session_size\", which is not a size. Use a number with an optional k, m or g, for example 512m or 2g."
  exit 1
fi

# Why: the state volume must be a plain volume NAME. A path such as /etc would
# make Podman mount that folder from your machine instead, and ":U" would then
# change who owns its files.
state_volume="${AGENT_AIRLOCK_STATE_VOLUME:-omp-state}"
if ! [[ "$state_volume" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  say "AGENT_AIRLOCK_STATE_VOLUME is \"$state_volume\", which is not a volume name. Use letters, digits, '_', '.' or '-' (starting with a letter or digit), for example omp-state."
  exit 1
fi

# Why: a typo such as "ye" must not quietly leave you in the other mode.
allow_commits="${AGENT_AIRLOCK_ALLOW_COMMITS:-no}"
if [ "$allow_commits" != yes ] && [ "$allow_commits" != no ]; then
  say "AGENT_AIRLOCK_ALLOW_COMMITS is \"$allow_commits\", which is not a choice. Use yes or no, or leave it unset (no)."
  exit 1
fi

# ---------------------------------------------------------------------------
# Step 5: warn about keys and tokens in your shell
# ---------------------------------------------------------------------------

# Why: nothing from your shell is passed in except the short list in step 6, so
# keys and tokens never reach the agent. A warning tells you one was held back,
# so you are not surprised when the agent cannot use it. "compgen -e" lists the
# names of the exported variables, once each. "nocasematch" makes "case" ignore
# upper and lower case, so no extra program has to run for each name. ("${name^^}"
# would also work, but it needs bash 4, and macOS ships bash 3.2.) It is switched
# off again straight after the loop, because it would change every later match.
shopt -s nocasematch
for name in $(compgen -e); do
  case "$name" in
    *KEY* | *TOKEN* | *SECRET* | *PASSWORD* | *CREDENTIAL*)
      say "warning: $name is set in your shell. It looks like a key, token or password, so it will not be passed into the agent's container."
      ;;
  esac
done
shopt -u nocasematch

# ---------------------------------------------------------------------------
# Step 6: build the podman arguments
# ---------------------------------------------------------------------------

# Why: --rm removes the container when omp stops; --init forwards Ctrl+C and
# cleans up finished programs; the name lets you find it with "podman ps"
# ($$ is this script's process number, so two sessions get different names).
# The security flags, the memory folder and the environment come from
# agent-flags.sh, never typed out here.
# shellcheck disable=SC2154 # these names are defined by agent-flags.sh, sourced above
args=(
  run --rm --init --name "omp-agent-$$"
  "${omp_agent_security_flags[@]}"
  "$(omp_agent_memory_flag "$session_size")"
  "${omp_agent_environment[@]}"
)

# Why: lets you try another model for omp's helper jobs (sub-agents, reviewers)
# without editing agent-flags.sh or the kube/ files, which must keep matching
# each other. Podman uses the LAST --env for a name (checked with podman 5), so these two lines win over
# the ones from agent-flags.sh. The name must look like model-proxy/<model> and
# must be listed in omp's models.yml.
helper_model="${AGENT_AIRLOCK_HELPER_MODEL:-}"
if [ -n "$helper_model" ]; then
  if ! [[ "$helper_model" =~ ^model-proxy/[A-Za-z0-9][A-Za-z0-9_.:-]*$ ]]; then
    say "AGENT_AIRLOCK_HELPER_MODEL is \"$helper_model\", which is not a model name. Use model-proxy/ followed by the model's name, for example model-proxy/qwen2.5:7b."
    exit 1
  fi
  args+=(--env="PI_SMOL_MODEL=$helper_model" --env="PI_SLOW_MODEL=$helper_model")
fi

# Why: --interactive keeps omp's input open (for piped text too). --tty gives
# omp a terminal to draw its screen on, but only when input and output both are
# one: with piped input or output, Podman warns "The input device is not a TTY",
# mixes omp's errors into its output, ends lines with "\r\n" and echoes the
# piped input back, which corrupts what a script reads. So --tty is added only
# when both are a terminal.
args+=(--interactive)
if [ -t 0 ] && [ -t 1 ]; then
  args+=(--tty)
fi

# Why: omp's settings are kept on a volume, so they survive between runs. ":U"
# makes its files belong to the agent's user. The project folder is mounted at
# /workspace, where omp starts; ":Z" lets SELinux allow the access.
args+=(
  --volume="$state_volume:/home/omp/.omp:U"
  --volume="$current_folder:/workspace:Z"
)

# Why: your own starter settings, if you made some, replace the image's ones on
# the first run. They are mounted read-only, so the agent cannot change them.
defaults_folder="${XDG_CONFIG_HOME:-${HOME:-}/.config}/agent-airlock/omp-defaults"
if [ -d "$defaults_folder" ]; then
  # Why: like the project folder, a path with ":" cannot be mounted.
  if [[ "$defaults_folder" == *:* ]]; then
    say "your starter settings folder $defaults_folder has a colon (:) in its path, which Podman cannot mount. Move it (or set XDG_CONFIG_HOME) to a path without a colon, then try again."
    exit 1
  fi
  args+=(--volume="$defaults_folder:/etc/omp/defaults:ro,Z")
fi

# Why: git runs programs on YOUR machine that .git can name: hooks, settings in
# .git/config, and others reached through files such as .git/commondir. So all of
# .git is mounted read-only over its place in /workspace, and the agent cannot
# commit. With AGENT_AIRLOCK_ALLOW_COMMITS=yes only hooks and config are
# read-only (each only if it exists, because Podman cannot mount a path that is
# not there), which stops a direct change but not a determined agent.
# In a worktree or submodule .git is a small file that says where the real git
# folder is. It is always read-only, so it cannot be pointed somewhere else.
# What this does NOT cover: a folder with no .git, repositories and submodules in
# subfolders, and hooks kept in normal project folders (core.hooksPath). See
# "Git and commits" in docs/content/guides/running-omp.md.
# The real Git folder can also be inside the project (for example ".git" holding
# "gitdir: ./.bare"), so it is protected the same way. Layouts that cannot be
# protected are refused.

# Why: stop, with the reason why this .git layout cannot be locked.
refuse_git_layout() {
  say "refusing to run in $current_folder, because its Git folder cannot be protected: $1"
  exit 1
}

# Why: lock one Git folder. "$1" is its path inside the project, such as ".git".
protect_git_folder() {
  local inside="$1" part common_folder
  if [[ "$inside" == *:* ]]; then
    say "refusing to run, because the Git folder $inside has a colon (:) in its path, which Podman cannot mount. Rename it, then try again."
    exit 1
  fi
  # Why: a "commondir" file says hooks and config are in another folder. That is
  # fine outside the project or inside this one; elsewhere in the project they
  # would stay writable. An agent allowed to commit can leave such a file behind.
  if [ -f "$current_folder/$inside/commondir" ]; then
    common_folder="$(cd "$current_folder/$inside" && cd -P -- "$(head -n 1 commondir)" 2>/dev/null && pwd -P || true)"
    case "$common_folder" in
      "$current_folder/$inside" | "$current_folder/$inside"/*) ;;
      "" | "$current_folder" | "$current_folder"/*) refuse_git_layout "$inside shares a Git folder inside the project (commondir)." ;;
    esac
  fi
  # Why: a linked hooks or config is refused. With all of .git read-only its
  # target would still be writable; with commits allowed, Podman would follow the
  # link and show the agent whatever it points to.
  for part in hooks config; do
    if [ -L "$current_folder/$inside/$part" ]; then
      refuse_git_layout "$inside/$part is a link. Replace it with a real file or folder."
    fi
  done
  if [ "$allow_commits" = no ]; then
    args+=(--volume="$current_folder/$inside:/workspace/$inside:ro,Z")
    return 0
  fi
  for part in hooks config; do
    if [ -e "$current_folder/$inside/$part" ]; then
      args+=(--volume="$current_folder/$inside/$part:/workspace/$inside/$part:ro,Z")
    fi
  done
}

if [ -f "$current_folder/.git" ]; then
  args+=(--volume="$current_folder/.git:/workspace/.git:ro,Z")
  # Why: the file says "gitdir: <folder>". The path may be relative to the project.
  named_folder="$(sed -n '1s/^gitdir: //p' "$current_folder/.git")"
  git_folder=""
  if [ -n "$named_folder" ]; then
    # Why: "cd -P" resolves links and "..". A folder that is not there gives nothing.
    git_folder="$(cd "$current_folder" && cd -P -- "$named_folder" 2>/dev/null && pwd -P || true)"
    # Why: a folder that is not there yet could be made by the agent, with its own
    # hooks. Only a full path outside the project is certainly out of its reach.
    if [ -z "$git_folder" ]; then
      case "$named_folder" in
        "$current_folder" | "$current_folder"/*) refuse_git_layout ".git names $named_folder, which is not there." ;;
        /*) ;;
        *) refuse_git_layout ".git names $named_folder, which is not there." ;;
      esac
    fi
  fi
  if [ "$git_folder" = "$current_folder" ]; then
    refuse_git_layout ".git says the project folder itself is the Git folder."
  fi
  case "$git_folder" in
    "$current_folder"/*)
      inside="${git_folder#"$current_folder"/}"
      # Why: only the folder that is mounted cannot be renamed. A folder above it
      # could be, and the agent could then build a new Git folder in its place.
      if [[ "$inside" == */* ]]; then
        refuse_git_layout ".git names $inside, which is more than one folder deep."
      fi
      protect_git_folder "$inside"
      ;;
  esac
elif [ -d "$current_folder/.git" ]; then
  protect_git_folder .git
fi

# Why: only these variables come from your shell: how your terminal draws
# (TERM, COLORTERM) and who you are in git commits. Nothing else is passed, which
# keeps keys, tokens and omp's debug variables out of the agent.
for name in TERM COLORTERM GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL; do
  if value="$(printenv "$name")"; then
    args+=(--env="$name=$value")
  fi
done

# Why: the browser (in the with-browser image) needs more shared memory than
# Podman's small default, or Chromium crashes.
image="${AGENT_AIRLOCK_IMAGE:-localhost/agent-airlock}"
if [[ "$image" == *browser* ]]; then
  args+=(--shm-size=1g)
fi

# ---------------------------------------------------------------------------
# Step 7: start the agent
# ---------------------------------------------------------------------------

# Why: exec replaces this script with podman, so Ctrl+C and the exit code work
# exactly as with omp itself. "$@" is everything you typed after omp.sh.
exec podman "${args[@]}" "$image" "$@"
