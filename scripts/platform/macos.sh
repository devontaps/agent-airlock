# shellcheck shell=bash
#
# macos.sh: the macOS part of agent-airlock's platform layer. platform.sh loads
# it; see platform.sh for the list of functions every adapter provides.
#
# What is different on macOS: containers run inside a small Linux virtual
# machine (the "Podman machine"), and the system tools are the BSD versions.

# Why: the most common problem on macOS is a Podman machine that is not running
# (for example after a reboot). Podman's own message for it, "Cannot connect to
# Podman", does not say what to do, so the hint looks at the machines and does.
platform_podman_hint() {
  local machines
  # Why: a list that FAILS is not the same as a list that is empty. Telling you
  # to create a machine when one exists would only add a second error.
  if ! machines="$(podman machine list --format '{{.Name}}' 2>/dev/null)"; then
    echo "Podman could not be reached, and 'podman machine list' failed too. Run 'podman machine list' to see why, and check that Podman is installed correctly (https://podman.io/docs/installation)."
  elif [ -z "$machines" ]; then
    echo "Podman could not be reached, and no Podman machine exists. Run 'podman machine init', then 'podman machine start'. See https://podman.io/docs/installation."
  else
    echo "Podman could not be reached. The Podman machine is probably not running: run 'podman machine start'."
  fi
}

# Why: macOS "script" cannot take keys from a pipe, so the pretend terminal
# always comes from the Python helper.
platform_pretend_terminal_available() {
  _platform_python_pretend_terminal_available
}

platform_pretend_terminal_hint() {
  echo "Install Python 3 (for example with Homebrew: 'brew install python')."
}

platform_run_in_pretend_terminal() {
  if _platform_python_pretend_terminal_available; then
    _platform_run_in_python_pretend_terminal "$1" "$2"
  else
    return 127
  fi
}
