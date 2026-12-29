# Running omp

This page takes you from a fresh clone to an omp session in a locked-down container. Everything runs under
[Podman](../tooling/podman.md); nothing is installed on your machine apart from Podman and a local model server.

## What you get

`scripts/omp.sh` starts the omp coding agent inside a container that:

- sees **only the project folder** you start it from;
- holds **no credentials**: it never has an API key, and keys in your shell are not passed in;
- has **no route to the internet**: it can only reach the model through the model-proxy and websites through the
  egress proxy (see [The stack](../containers/stack.md));
- keeps every session **in memory only**, so nothing about it is on disk once it stops.

## Supported systems

`scripts/omp.sh`, `scripts/setup.sh` and `scripts/agent-flags.sh` run on Linux, on macOS and inside WSL2 (Windows
Subsystem for Linux, version 2). On macOS they work with the bash 3.2 that macOS ships, so you don't need a newer bash
from Homebrew.

| System | What it needs | Status |
|---|---|---|
| Linux | [Podman](../tooling/podman.md) and bash. | Tested on NixOS with rootless Podman (see the note below). |
| macOS | Podman and the stock bash 3.2. | Tested on Apple Silicon with a Podman machine (see the note below). |
| Windows (WSL2) | WSL2 with Podman installed inside the WSL distribution. Run every command inside WSL. | Expected to work. Not run here. |

!!! note
    **macOS:** Podman runs containers in a small Linux virtual machine. Create it once with `podman machine init`, and
    start it with `podman machine start` after each reboot. Keep your project folder in a location the machine shares
    (by default, under `/Users`). For details, see the [Podman installation guide](https://podman.io/docs/installation).

!!! warning
    Native Windows (PowerShell or Git Bash) is not supported. Use WSL2.

The few parts that differ between systems live in `scripts/platform/`. If Podman can't be reached, `omp.sh`,
`setup.sh` and `smoke-test.sh` print a hint for your system instead of Podman's own message. On macOS the hint tells
you to run `podman machine init` and then `podman machine start`, or only `podman machine start` if a machine already
exists. On Linux it points at `podman info` and the rootless subuid and subgid entries. In WSL it tells you to install
Podman inside the WSL distribution. On any other system the scripts stop with a message that says to use Linux, macOS
or WSL2.

!!! note
    **Verified:** on macOS (Apple Silicon, Podman machine with 6 CPUs and 10 GiB, stock bash 3.2, BSD tools) the full
    smoke test passes: 42 passed, 0 failed, 0 skipped, out of 42 checks (run on 2026-12-22 from a clean start: every
    image rebuilt, the models volume empty and `qwen2.5:3b` pulled again, Ollama started with the command on this
    page, running in a container inside the Podman machine). A model server on the Mac (`--host-ollama`) was not part
    of that run. Later the same day, four more full runs each passed 42 of 42: LM Studio on the Mac with `qwen2.5:3b`
    and with `qwen2.5:7b`, and the Ollama container with `qwen2.5:3b` and with `qwen2.5:7b` (the last one only on the
    rerun with `OLLAMA_MAX_LOADED_MODELS=1`; the first try failed the hello job). The Podman hints were tested with a
    stand-in `podman`.

    **Linux:** on NixOS 26.05 (rootless Podman 5.8.8, bash 5.3.9, `typos` and util-linux `script` installed) every one
    of the 42 checks has passed: 41 in the full run, and the spelling check on its own after a fix. The one failure was
    a spelling mistake in a scratch file, not a Linux problem. Nobody has run it on WSL yet.

The repository's `.gitattributes` forces LF line endings on every system, so a Windows checkout doesn't turn the
scripts, `scripts/images.txt` or files copied into the container images into CRLF (which would break them).

## 1. Set up once

From the repository root:

```sh
bash scripts/setup.sh
```

`make setup` does the same, and `make` lists the other shortcuts.

The script explains each of its six steps as it goes:

1. checks that Podman is installed;
2. builds any of the five images that are missing (the first build can take a few minutes);
3. creates the networks `omp-internal` (no internet) and `omp-outside`;
4. checks that a model server (Ollama) answers at `http://omp-ollama:11434` (or, with `--host-ollama`, on this
   computer);
5. starts the model-proxy, the egress proxy and the telemetry collector;
6. lists the pods that are running.

It is safe to run again: it skips whatever already exists.

### If step 4 stops

The first time, no model server is running, so the script stops and prints what to do. Start Ollama on the
`omp-outside` network, download the starter model, then run the script again:

```sh
podman run --detach --name omp-ollama --network omp-outside \
  --env OLLAMA_CONTEXT_LENGTH=16384 \
  --env OLLAMA_KEEP_ALIVE=30m \
  --volume omp-ollama-models:/root/.ollama docker.io/ollama/ollama:0.40.19
podman exec omp-ollama ollama pull qwen2.5:3b
```

`OLLAMA_CONTEXT_LENGTH=16384` sets how much text the model can read at once. Ollama's default (4096) is too small
for omp's first message, so Ollama would cut most of it off and then fail.

`OLLAMA_KEEP_ALIVE=30m` keeps the model in memory for 30 minutes after its last request. Ollama's default is 5 minutes,
and loading a model again on a CPU can take several minutes, so a short pause would make the next answer very slow.

`qwen2.5:3b` (1.9 GB) is the smallest model tested that uses omp's tools and starts sub-agents. It runs on a CPU, but
slowly: expect minutes for the first answer. A smaller model, `qwen2.5:0.5b`, is faster but only prints a tool call as
text instead of using it. Pull a bigger model for real work (see the [Ollama library](https://ollama.com/library)),
then list it in `models.yml`: omp uses the first model in that list. Ollama is only on `omp-outside`, so the agent can't
reach it directly.

`qwen2.5:7b` (4.7 GB) also passes the smoke test in the container. In one 7b run in a 10 GiB Podman machine, Ollama's
runners were killed (`signal: killed`) and the job exited 1. A rerun with `--env OLLAMA_MAX_LOADED_MODELS=1` added to
the `podman run` command above passed. Running out of memory with the 3b and 7b models loaded together is the likely
cause, but one run does not prove it.

### Use a model server on your Mac instead

The Ollama container runs inside the Podman VM, on CPU only. On an Apple Silicon Mac you can run Ollama (or LM Studio)
on the Mac itself, where it can use the GPU and the whole of the Mac's memory instead of the VM's share. Install and
start it, download a model, then tell `setup.sh`:

```sh
OLLAMA_CONTEXT_LENGTH=16384 OLLAMA_KEEP_ALIVE=30m ollama serve   # in its own terminal
ollama pull qwen2.5:7b
bash scripts/setup.sh --host-ollama                              # LM Studio: add --host-port 1234
```

Only the model-proxy can reach the Mac, as `host.containers.internal`. The agent still can't: it is on the internal
network and only talks to the proxy. The flag allows this computer only, never another address, because the proxy
sends your prompts and project code to its upstream. Running `setup.sh` again without the flag points the proxy back at
the Ollama container, which must be running, or step 4 stops. The smoke test uses that container unless you set
`AGENT_AIRLOCK_SMOKE_HOST_PORT`, as
[Smoke test](../tooling/smoke-test.md#choosing-the-model-server-and-model) explains. A model you want to use must be
listed in `models.yml`.

## 2. Start the agent

`cd` into the project you want omp to work on, then run the script by its path:

```sh
cd ~/projects/my-app
/path/to/agent-airlock/scripts/omp.sh                # an interactive session
/path/to/agent-airlock/scripts/omp.sh -p "say hi"    # one question, print the answer, stop
/path/to/agent-airlock/scripts/omp.sh --version      # omp's version
```

Use it exactly like `omp`. Your project is mounted at `/workspace`, and omp's settings live in a Podman volume
called `omp-state`, so a setting you change is still there next time.

### Optional settings

Set these in your shell before running the script. They are read on your machine. Only the value of
`AGENT_AIRLOCK_HELPER_MODEL` goes in, as the helper model names. The others are never passed into the container.

| Variable | What it does | Default |
|---|---|---|
| `AGENT_AIRLOCK_SESSION_SIZE` | Memory for the session, for example `2g`. | `1g` |
| `AGENT_AIRLOCK_STATE_VOLUME` | The volume that keeps omp's settings. | `omp-state` |
| `AGENT_AIRLOCK_HELPER_MODEL` | The model for sub-agents and reviewers, as `model-proxy/<model>`. | `model-proxy/qwen2.5:3b` |
| `AGENT_AIRLOCK_IMAGE` | The image to run. A name with `browser` in it gets more shared memory. | `localhost/agent-airlock` |
| `AGENT_AIRLOCK_ALLOW_COMMITS` | `yes` lets the agent commit. Read [Git and commits](#git-and-commits) first. | `no` |

The session lives in memory, so `AGENT_AIRLOCK_SESSION_SIZE` sets how much it can hold. A value that isn't a size,
such as `lots`, stops the script with a plain message before anything starts.

#### Git and commits

Git runs programs on your machine that a project's `.git` folder can name, such as hooks. So by default `omp.sh`
mounts `.git` read-only: the agent can read the history and see what changed, but it can't commit, and you commit its
work yourself.

To let the agent commit, set `AGENT_AIRLOCK_ALLOW_COMMITS=yes`:

```sh
AGENT_AIRLOCK_ALLOW_COMMITS=yes /path/to/agent-airlock/scripts/omp.sh
```

Then only `.git/hooks` and `.git/config` are read-only. That stops a direct change, but an agent can get around it,
for example with a `.git/commondir` file, so use it only when you trust the task and the code.

!!! warning
    The read-only mount does not cover every case:

    - a project folder with no `.git`: the agent can run `git init` and add hooks;
    - a new repository the agent makes in a subfolder;
    - submodules and repositories that are already in subfolders. Their `.git` stays writable, and `git status` at the
      top of the project can run what the agent puts there;
    - a folder that Git treats as a repository although it has no `.git` (it holds `HEAD`, `objects` and `refs`). To
      make Git on your machine refuse these, run `git config --global safe.bareRepository explicit`;
    - hooks kept in normal project folders through `core.hooksPath`, such as `.githooks/` or `.husky/`. The agent can
      edit those files. The same goes for a
      single hook in `.git/hooks` that is a link to a file in the project.

    Before you run `git` after a session in a project like these, check what the agent changed in those places. A shell
    prompt that shows Git status runs `git` for you.

In a worktree or submodule, `.git` is a small file that says where the real Git folder is. The file is always
read-only. If the real folder is outside the project, the agent can't see it, so it can't commit. A real folder
directly inside the project, such as `.bare`, is protected like a `.git` folder. `omp.sh` refuses to start when it is
deeper than that, shares another folder inside the project (`commondir`), or is not there. A `.git` that is a link is
refused, and so is a linked `.git/hooks` or `.git/config`.

This is about `scripts/omp.sh`. In a cluster the project is on a volume, not on your machine.

#### Your own starter settings

To change the settings omp starts with (for example `config.yml` or the list of models in `models.yml`), put your own
copies in this folder on your machine:

```text
${XDG_CONFIG_HOME:-$HOME/.config}/agent-airlock/omp-defaults
```

The folder is mounted read-only at `/etc/omp/defaults`, so the agent cannot change it. Its files are copied into omp's
settings on the first run only, and a file that already exists there is kept. If you want a changed starter file to
take effect later, remove the state volume first (`AGENT_AIRLOCK_STATE_VOLUME`, `omp-state` by default). The folder's
path must not contain a colon (`:`), because Podman cannot mount it. Start from the files in
`examples/omp-defaults/`.

The model named in `AGENT_AIRLOCK_HELPER_MODEL` must be listed in `models.yml` and pulled into Ollama, or sub-agents
fail.

## 3. Stop

| Command | What it does |
|---|---|
| `bash scripts/setup.sh --down` | Removes the model-proxy, egress and collector pods. |
| `bash scripts/setup.sh --down-all` | The same, and also removes the agent pod (`omp-agent`) if you started one with `podman kube play`. |

Both keep your volumes (settings, project and results). Plain `--down` leaves the agent pod alone because it may be
in use. Ollama is not touched by either; stop it with `podman stop omp-ollama`.

## If something goes wrong

Messages from the scripts start with `agent-airlock:` and go to stderr, and each one says what to do next. To check
the whole setup, run the [smoke test](../tooling/smoke-test.md).
