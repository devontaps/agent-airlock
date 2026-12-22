# shellcheck shell=bash
#
# linux.sh: the Linux part of agent-airlock's platform layer, also used inside
# WSL2 (Windows Subsystem for Linux), which is Linux too. platform.sh loads it;
# see platform.sh for the list of functions every adapter provides.

# Why: WSL2 is Linux with a Windows host around it. It needs a different hint,
# because a Podman installed on Windows itself cannot be seen from inside WSL.
_platform_is_wsl() {
  grep -qi microsoft /proc/version 2>/dev/null
}

platform_podman_hint() {
  if _platform_is_wsl; then
    echo "Podman could not be reached. Install Podman inside this WSL distribution (a Podman installed on Windows is not visible here), then check that 'podman info' works."
  else
    echo "Podman could not be reached. Check that 'podman info' works for your user. Rootless Podman needs subuid and subgid entries for you; see https://podman.io/docs/installation."
  fi
}

# Why: util-linux's "script" is the usual way to get a pretend terminal on Linux.
# Its --version text names util-linux; busybox and other versions do not and are
# not used. The text is captured first and then searched, because piping into
# "grep -q" can fail by accident under "pipefail".
_platform_util_linux_script_available() {
  local version_text
  version_text="$(script --version 2>&1 || true)"
  [[ "$version_text" == *util-linux* ]]
}

platform_pretend_terminal_available() {
  _platform_util_linux_script_available || _platform_python_pretend_terminal_available
}

platform_pretend_terminal_hint() {
  echo "Install the util-linux package (it provides 'script') or Python 3."
}

platform_run_in_pretend_terminal() {
  local log="$1" command_text="$2"
  if _platform_util_linux_script_available; then
    script --quiet --flush --command "$command_text" "$log"
  elif _platform_python_pretend_terminal_available; then
    _platform_run_in_python_pretend_terminal "$log" "$command_text"
  else
    return 127
  fi
}
