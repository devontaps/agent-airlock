# shellcheck shell=bash
#
# platform.sh: finds out which kind of system this is and loads the matching
# "adapter" file from this folder (linux.sh or macos.sh).
#
# In plain words: most of agent-airlock works the same everywhere. A few small
# things do not: how to get a pretend terminal, and what to tell you when Podman
# cannot be reached. Those live in one adapter file per system, behind the same
# function names, so the rest of the scripts never ask "which system is this?".
#
# How to use it (this file is sourced, not run):
#   source "$SCRIPT_DIR/platform/platform.sh"
#
# Every adapter provides these functions:
#   platform_podman_hint                   prints what to do when Podman cannot be reached;
#                                          ends with a full stop, so a caller can add a sentence
#   platform_pretend_terminal_available    succeeds when a pretend terminal can be started here
#   platform_pretend_terminal_hint         prints how to get one; ends with a full stop
#   platform_run_in_pretend_terminal <log file> <command text>
#                                          runs the command text in a pretend terminal; keys come
#                                          from standard input, the screen goes to the log file;
#                                          returns 127 when there is no pretend terminal
#
# This file itself provides, for every system:
#   platform_now_ms                        prints the time in milliseconds
#
# Names that start with "_platform_" are helpers, not part of the list above.
#
# Systems that are not Linux or macOS (for example native Windows) stop here
# with a message that says to use WSL2.
#
# This file works with bash 3.2, the version macOS ships.

# Why: the folder of this file, as a real path, so the adapter and the helper
# program are found no matter where the calling script was started from.
PLATFORM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# Why: the Python program that gives a command a pretend terminal where the
# system's own "script" cannot (see tests/pty-run.py).
PLATFORM_PTY_HELPER="$(cd "$PLATFORM_DIR/../.." && pwd -P)/tests/pty-run.py"

# Why: "uname -s" is the one place that asks which system this is. Anything
# unknown is refused with a clear message, instead of failing in a strange way later.
case "$(uname -s)" in
  Darwin) PLATFORM_ADAPTER="macos" ;;
  Linux) PLATFORM_ADAPTER="linux" ;;
  *)
    printf 'agent-airlock: this system (%s) is not supported. Use Linux, macOS, or WSL2 (Windows Subsystem for Linux) on Windows.\n' "$(uname -s)" >&2
    return 1
    ;;
esac

# Why: the current time in milliseconds, for the one check that times omp's
# start-up. It is the same function for every system, because it works by trying:
# GNU "date" can print nanoseconds ("%N"); macOS "date" prints a letter N instead,
# so then Perl (installed on macOS and most Linux systems) reads the clock, and
# only without Perl is the time rounded to whole seconds.
platform_now_ms() {
  local nanoseconds
  nanoseconds="$(date +%s%N 2>/dev/null || true)"
  case "$nanoseconds" in
    "" | *[!0-9]*) ;;
    *)
      echo $((nanoseconds / 1000000))
      return 0
      ;;
  esac
  # Why: Perl is asked, and its answer is used only if it is all digits. A Perl
  # can be installed without the Time::HiRes module (small Debian images are
  # like that); it then prints an error and nothing else.
  local perl_ms=""
  if command -v perl >/dev/null 2>&1; then
    perl_ms="$(perl -MTime::HiRes=time -e 'printf "%d\n", time() * 1000' 2>/dev/null || true)"
  fi
  case "$perl_ms" in
    "" | *[!0-9]*) echo $(($(date +%s) * 1000)) ;;
    *) echo "$perl_ms" ;;
  esac
}

# Why: helpers both adapters can use, so the same code is not written twice.

# True when Python 3 is installed and has the parts the pretend-terminal helper needs.
_platform_python_pretend_terminal_available() {
  command -v python3 >/dev/null 2>&1 && python3 -I -c 'import pty, select' >/dev/null 2>&1
}

# Runs a command text in a pretend terminal made by tests/pty-run.py.
# Usage: _platform_run_in_python_pretend_terminal <log file> <command text>
_platform_run_in_python_pretend_terminal() {
  python3 -I "$PLATFORM_PTY_HELPER" "$1" bash -c "$2"
}

# shellcheck source=/dev/null
source "$PLATFORM_DIR/$PLATFORM_ADAPTER.sh"
