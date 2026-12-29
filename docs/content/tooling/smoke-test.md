# Smoke test

`scripts/smoke-test.sh` runs the acceptance checks for agent-airlock and prints `PASS`, `FAIL` or `SKIP` for each
one, in plain sentences. It needs no API key.

## Running it

From the repository root:

```sh
bash scripts/smoke-test.sh                      # run setup.sh, then every check
bash scripts/smoke-test.sh --no-setup           # skip setup.sh (the stack is already up)
bash scripts/smoke-test.sh --list               # print the check names and stop
bash scripts/smoke-test.sh check_name ...       # run only the named checks
```

`make smoke` and `make smoke-list` are shortcuts; pass options with `make smoke ARGS="--no-setup"`.

It needs a model server: follow [Running omp](../guides/running-omp.md) first. A full run takes several minutes.
The exit code is `0` only if no check failed, and a summary line at the end counts passes, failures and skips.

It uses throwaway things named `omp-smoke-*` (containers and a temporary folder) and removes them when it ends.
Checks that replace a real pod or volume put it back afterward.

## Choosing the model server and model

By default the run uses the Ollama container and `qwen2.5:3b`. Three optional settings change that. Each one is a
plain environment variable, and none of them changes which checks run or what they assert.

- `AGENT_AIRLOCK_SMOKE_HOST_PORT=1234`: use a model server on this computer (such as LM Studio on port 1234)
  instead of the Ollama container. The script passes `--host-ollama --host-port` to `setup.sh`.
- `AGENT_AIRLOCK_SMOKE_MODEL=qwen2.5:7b`: the model the hello-world job asks for. It must be served, and listed in
  `models.yml`. Only the hello-world job uses it: the other checks still use `qwen2.5:3b`, so serve that model too.
- `AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT=3000`: seconds the hello-world job may take (default 900). Bigger models on a CPU
  need much more.

```sh
AGENT_AIRLOCK_SMOKE_HOST_PORT=1234 bash scripts/smoke-test.sh                      # LM Studio, qwen2.5:3b
AGENT_AIRLOCK_SMOKE_MODEL=qwen2.5:7b AGENT_AIRLOCK_SMOKE_JOB_TIMEOUT=3000 \
  bash scripts/smoke-test.sh                                                       # container, qwen2.5:7b
```

With a different model, the script runs a throwaway copy of `kube/omp-job-hello.yaml` with that model name. It stops
with a message if the name is not found in all three places it replaces. With LM Studio, the model must already be
loaded under the same name (for example `lms load <model> --identifier qwen2.5:3b --context-length 16384`).

## Running it on macOS, Linux and Windows

The script uses only options that both GNU (Linux) and BSD (macOS) tools understand, so it needs no GNU coreutils on
macOS. It also works with the bash 3.2 that macOS ships. On Windows, run it inside WSL2.

The few things that truly differ between systems live in `scripts/platform/`. `platform.sh` asks `uname -s` which
system this is and loads `linux.sh` (also used inside WSL2) or `macos.sh`. Any other system, such as native Windows,
stops with a message that says to use Linux, macOS or WSL2. The 42 checks and the other scripts are shared.

Ten of the 42 checks run `scripts/omp.sh` inside a "pretend terminal", because omp expects to talk to a person at
a keyboard. The adapter for your system decides how to get one:

| System | Where the pretend terminal comes from |
|---|---|
| Linux and WSL | `script` from util-linux if it is installed, otherwise `tests/pty-run.py` (needs Python 3). |
| macOS | Always `tests/pty-run.py` (needs Python 3), because macOS `script` can't take keys from a pipe. |

If none is available, 9 of these 10 checks are skipped. The 10th, the no-terminal check
(`check_omp_sh_without_terminal`), still runs its cases that need no terminal, and it reports `SKIP` only when those
pass. A skip is shown with a message, never as a `FAIL`. To fix it, install Python 3 (macOS, Linux) or the util-linux
`script` program (Linux, WSL), or run the smoke test inside WSL, then run the checks again. The skip message comes
from the adapter and says what to install for your system.

If Podman can't be reached, the smoke test prints a hint for your system instead of Podman's own message (see
[Running omp](../guides/running-omp.md#supported-systems)).

!!! note
    **Verified:** on macOS (Apple Silicon, Podman machine with 6 CPUs and 10 GiB, stock bash 3.2, BSD tools) the full
    smoke test passes: 42 passed, 0 failed, 0 skipped, out of 42 checks (run on 2026-12-22 from a clean start: every
    image rebuilt, the models volume empty and `qwen2.5:3b` pulled again, Ollama started with the command in
    [Running omp](../guides/running-omp.md#if-step-4-stops), running in a container inside the Podman machine). A
    model server on the Mac (`--host-ollama`) was not part of that run. Later the same day, four more full runs each
    passed 42 of 42: LM Studio on the Mac with `qwen2.5:3b` and with `qwen2.5:7b`, and the Ollama container with
    `qwen2.5:3b` and with `qwen2.5:7b` (the last one only on the rerun with `OLLAMA_MAX_LOADED_MODELS=1`; the first try
    failed the hello job). The Podman hints were tested with a stand-in `podman`.

    **Linux:** on NixOS 26.05 (rootless Podman 5.8.8, bash 5.3.9, `typos` and util-linux `script` installed) every one
    of the 42 checks has passed: 41 in the full run, and the spelling check on its own after a fix. The one failure was
    a spelling mistake in a scratch file, not a Linux problem. The hello job took 147 to 188 seconds. The Python
    pretend-terminal helper was not used there, because `script` was available. Nobody has run it on WSL yet.

## What it checks

There are 42 checks. They cover, among other things:

- the images build, and the pinned omp version can't change quietly;
- the agent runs as a normal user, and files it creates belong to you;
- the agent has no credential and no route to the internet;
- the egress allowlist, the model-proxy and the telemetry collector do what their comments say;
- sessions live only in memory and never reach a disk;
- `setup.sh` is safe to run twice, and `--down` and `--down-all` keep your data;
- the flags in `scripts/omp.sh` match the manifests in `kube/`;
- the hello job works, and the repository has no known typos.

Two of the checks prove the start-up messages: `check_omp_sh_explains_podman_problems` tells "Podman can't be reached"
apart from "setup has not been run", and `check_unsupported_system_is_refused` proves that an unsupported system is
refused.

Run `--list` for the full set of names.

## The sub-agent check is retried

The hello job must start a sub-agent. The tiny test model doesn't always call the tool, so one miss proves nothing
about the stack. The check runs the job up to **three** times and fails only if all three miss. You will see
`the job did not start a sub-agent (try 1 of 3), so it is run again.` when that happens.

## Skips

A check skips itself, with a message saying why, when it can't run safely:

- the spelling check, if `typos` isn't installed;
- the 10 checks that need a pretend terminal, if neither util-linux's `script` nor Python 3 is available: 9 are
  skipped, and the no-terminal check (`check_omp_sh_without_terminal`) is skipped only in part, after its
  no-terminal cases pass;
- the `--down-all` check, if an agent pod (`omp-agent`) is already running, because the check would remove it.

## Adding a check

1. Write a function named `check_<what_it_proves>` below the line `CHECKS GO BELOW THIS LINE` in
   `scripts/smoke-test.sh`.
2. Put a `# Check #N` comment above it and a `# Why:` comment that says what it proves.
3. Call `pass`, `fail` or `skip` inside it. A `fail` message should say what to look at next.

Put system-specific helpers in `scripts/platform/`, not in the check.

Each check runs with `set -e` on, so a command that fails stops the check and reports a `FAIL`. To handle an expected
failure yourself, test the command with `if` or `||`. A check that finds nothing proves little, so where it can, prove
it *can* fail first (for example by planting a known problem and expecting a complaint).
