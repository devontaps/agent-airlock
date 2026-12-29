# agent-airlock

omp (the `@oh-my-pi/pi-coding-agent` coding agent, version pinned in `package.json`) runs inside a locked-down Podman
container. It sees only your project folder, holds no credentials, has no route to the internet, and keeps sessions in
memory. It reaches a model, websites and telemetry only through three small proxies. Today the model is a local Ollama
`qwen2.5:3b`, so no API key is needed.

## Read these first, in order

1. `docs/content/overview/architecture.md`: the parts, the locks, how a question flows, what is in the repo.
2. `docs/content/overview/networking.md`: the two networks and who can reach what.
3. `docs/content/containers/stack.md`: the five pieces, their YAML, pod and container names.
4. `docs/content/guides/running-omp.md`: set up, start, stop, supported systems and what was verified where.
5. `docs/content/tooling/smoke-test.md`: the 42 acceptance checks, skips, how to add a check.
6. `docs/content/tooling/kubernetes.md`: the same manifests in `kube/` used in a cluster.

The docs are written in plain words and are the source of truth for how it works. This file only adds what they do
not say.

## Where the code is

| Path | What |
|---|---|
| `Containerfile`, `entrypoint.sh` | The agent image and its safe start-up. |
| `model-proxy/` | The model-proxy (Go, with tests). |
| `egress/`, `otel-collector/` | Egress proxy settings (tinyproxy) and the custom OpenTelemetry collector build. |
| `kube/` | Kubernetes YAML for every piece. |
| `Makefile` (root, `docs/`, `model-proxy/`, `otel-collector/`, `tests/`) | Each holds its folder's commands; the root forwards `make docs-*`, `proxy-*` (`model-proxy/`), `otel-*` (`otel-collector/`) and `tests-*`. `colors.mk` colors the help lists. CI uses some. |
| `scripts/` | `setup.sh`, `omp.sh`, `agent-flags.sh`, `smoke-test.sh`, and `images.txt` (the image list). |
| `scripts/images-matrix.sh`, `scripts/build-image-archive.sh`, `scripts/report-to-summary.sh` | Helpers for `image-scans.yml`: image list as JSON, build and save one image, copy reports into the run summary. |
| `scripts/check-collector-updates.sh`, `scripts/update-reminder-issue.sh` | Compare the collector's pinned versions with the newest releases; open, update or close the reminder issue. |
| `.github/workflows/` | `security.yml` (daily file scans; accepted findings in `.grype.yaml`), `image-scans.yml` (builds and scans the images) and `collector-updates.yml` (weekly reminder). |
| `scripts/docs-*.sh` | `docs-open.sh` opens the docs site; `docs-mermaid.sh` installs the docs' Mermaid script. |
| `docs/` | The Zensical docs site, with its own `Containerfile` and `compose.yaml`. |
| `scripts/platform/` | `platform.sh` picks `linux.sh` or `macos.sh` by `uname -s`. Linux and WSL2 share `linux.sh`. |
| `tests/` | `entrypoint-test.sh`, the Python pretend terminal `pty-run.py`, and helper programs for the smoke test. |

## Decisions and why

- **Linux, macOS and Windows through WSL2 only.** Native Windows (PowerShell, Git Bash) is not supported. Where bash
  runs, such as Git Bash, the scripts stop with a "use WSL2" message.
- **The agent's security flags are written once**, in `scripts/agent-flags.sh`, and used by `scripts/omp.sh` and the
  smoke test. `check_no_flag_drift` fails if they stop matching `kube/omp-agent.yaml`. Edit them there.
- **One shared core and a thin per-OS platform layer**, not duplicated script sets. Only things that truly differ
  (clock, pretend terminal, Podman hints) go in `scripts/platform/`.
- **bash 3.2 safe and POSIX flags**, so stock macOS works with no GNU tools. `.gitattributes` forces LF line endings.
- **Local model only for now.** The model-proxy always sends to one fixed upstream, so another model service can be
  added later without touching the agent.
- **Shipped images stay minimal but take current fixes** (the user's choice, 2026-12-29). Upgrade once per base, in
  what ships (`debian-updated`, the proxy's certificates), not in throwaway build stages. The docs and egress images are
  `scratch` with only what they run; the egress image keeps package records so scanners can see it.
- **`OLLAMA_CONTEXT_LENGTH=16384` is required.** With the default (4096) omp's first message is cut off and the job
  fails. `OLLAMA_KEEP_ALIVE=30m` avoids slow reloads on a CPU.

## Status (2026-12-29)

<IMPORTANT>
This is a snapshot. Check it against `git log`, the docs and a fresh smoke-test run before you rely on it, and update
it when you change something it states.
</IMPORTANT>

- The project was renamed from its old working name to `agent-airlock`. Image names, environment variables
  (`AGENT_AIRLOCK_*`), error prefixes and docs URLs all use the new name. Pods, networks and volumes keep their `omp-*`
  names.
- `scripts/setup.sh --host-ollama` (and `--host-port`) points the model-proxy at a model server running on the host
  computer instead of the `omp-ollama` container. See `docs/content/guides/running-omp.md`.
- **macOS** (Apple Silicon, Podman machine 6 CPUs and 10 GiB, bash 3.2): the latest full run, on 2026-12-22 after the
  rename and from a clean start, passed 42 checks with 0 failed and 0 skipped. Ollama ran in a container in the Podman
  machine (started with the documented command, including `OLLAMA_KEEP_ALIVE=30m`); `--host-ollama` was not part of it.
  Later that day four more full runs each passed 42 checks: LM Studio on the Mac with `qwen2.5:3b` and `qwen2.5:7b`
  (`AGENT_AIRLOCK_SMOKE_HOST_PORT=1234`), and the Ollama container with `qwen2.5:3b` and `qwen2.5:7b`. The 7b container
  run first failed the hello job (Ollama runners killed, probably memory with two models loaded) and passed on a rerun
  with `OLLAMA_MAX_LOADED_MODELS=1`; one run, so the cause is likely but not proven.
  `tests/entrypoint-test.sh` (the smoke test never runs it): 9 passed, 0 failed, run the same day.
- **Linux** (NixOS 26.05, rootless Podman 5.8.8): all 42 checks passed, but over two runs (41 passed and 1 failed on a
  typo in a scratch file, then the spelling check on its own). Hello job 147 to 188 s.
- **Linux, 2026-12-29** (same machine, now Podman 6.2.1, all five images rebuilt with `--no-cache` from `7e65a7a`):
  the full run gave 41 passed, 1 failed, 0 skipped, two times. The failure was
  `check_job_sessions_never_reach_disk`: Podman keeps a memory-backed job volume only while a container uses it, so
  the check searched emptied folders. The check now holds those volumes mounted until searched. It passed when run by
  itself and failed with the holder switched off.
  Later the same day, with that fix and the Git protection below, one full run passed: 42 passed, 0 failed, 0 skipped
  (on `7e65a7a` plus the changes later committed as `f56fa7a`; images not rebuilt again).
  `tests/entrypoint-test.sh`: 9 passed, 0 failed, run the same day. The Go tests need `CGO_ENABLED=0` here (no `gcc`).
- **Git protection (changed 2026-12-29).** `scripts/omp.sh` now mounts all of `.git` read-only (a worktree's `.git`
  file always), refuses a `.git` that is a link, and `AGENT_AIRLOCK_ALLOW_COMMITS=yes` goes back to locking only
  `hooks` and `config`. Before this, programs planted from inside the container ran on the host through
  `.git/commondir`, renaming `.git`, a missing `hooks` folder, submodule hooks, and a worktree's `.git` file.
  A Git folder directly inside the project that `.git` points to is locked too. Linked `hooks` or `config`, deeper or
  missing Git folders, and a `commondir` that shares another folder in the project are refused.
  `check_git_hooks_are_protected` covers these (it failed before the change and passed after).
- **Still open, security:** a folder with no `.git`, new or existing repos and submodules in subfolders, bare-style
  folders, and tracked `core.hooksPath` folders stay writable, so programs in them can run on the host. So can the
  opt-in mode. See `running-omp.md`, "Git and commits".
- **Still open, security (found 2026-12-30):** `tinyproxy` 1.11.2-1 has CVE-2026-54387 (request smuggling, Critical),
  still unfixed in Debian 13 (marked minor, no security advisory), so the image scan does not fail on it. Debian sid has
  1.11.3-1.1 with the fix; no upstream release does yet. Whether it gets past the allowlist is not tested.
- **WSL2: never run.** It will be tested at the first install on a Windows machine. Keep the docs saying "not run"
  until then.
- Still open: check what the first Linux run left in the `omp-*` volumes (on 2026-12-29 no `omp-*` pod or the odd
  "Exited 292 years ago" proxy container was found before setup).

## Model performance (`qwen2.5:3b`, CPU only, single runs on a 4-CPU Mac VM)

- Cold start about 21 s (loading). Warm answers: 25 to 56 tokens per second. Reading the prompt (110 to 130 tokens per
  second) is the slow part for an agent; the hello job sent about 7,200 input tokens.
- Quality was not measured. A 3B model is fine for smoke tests, not for real coding.
- Ideas, none started: more CPUs for the Podman VM; GPU through `libkrun` (experimental, would lose the models volume);
  native Ollama on the Mac (faster, but weaker isolation, so not recommended).

## Resume and clean up

```sh
bash scripts/setup.sh                 # build, create networks, start the three service pods
bash scripts/smoke-test.sh --list     # should list 42 checks
bash scripts/smoke-test.sh            # runs setup.sh first, then every check
bash scripts/setup.sh --down          # remove the service pods, keep volumes
```

`setup.sh` does not start Ollama. Use the command in `docs/content/guides/running-omp.md`. Never delete the
`omp-ollama-models` volume unless the user says so: it holds the 1.9 GB model. The smoke test creates `omp-smoke-*`
things and some checks replace and restore a real pod or volume, so do not run it on a machine whose `omp-*` pods or
volumes you cannot afford to disturb. Read the exit code from the `exit=` line you write to your log, not from a
background task's own "completed" message.

## Working rules

<IMPORTANT>
- Verification jobs do not edit code, checks or docs to make a failure go away. Report it with evidence.
- Report plainly, including what you did not run. Never write "should pass".
- Run the code-review skill after every code or docs change and report its findings.
- Commits use Conventional Commits with a body (`{type}[(scope)]: {description}`). Do not push; the user pushes.
- Code is written "for dummies": plain words, small named steps, a short "in plain words" header on scripts, and
  `# Why:` comments on smoke-test checks.
- Docs lines stay under 120 characters and `typos` must pass (the smoke test checks it). Callouts in `docs/` use
  `!!! note` (Zensical shows GitHub-style `> [!NOTE]` as a plain quote); `README.md` uses `> [!NOTE]`, which GitHub
  renders.
</IMPORTANT>
