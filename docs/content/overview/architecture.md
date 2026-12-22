# Architecture

This page explains how agent-airlock is put together, in plain words. For how the pieces talk to each other, see
[Networking](networking.md).

## The idea in one minute

omp is a coding agent. You ask it to do something in your project, and it reads files, edits files, runs commands
and asks an AI model for help. That is useful, but it is also a lot of power for a program to have on your computer.

So agent-airlock puts omp in a **locked room**. The room has no door to the outside world. It has three mail slots,
and a clerk behind each slot checks every letter before it goes anywhere:

- one slot for asking the **AI model**;
- one slot for visiting **websites**;
- one slot for sending **reports** about what omp did (numbers only, never your code or your questions).

omp also never holds a password or an API key. Even if something went wrong inside the room, there would be nothing
valuable to steal and no way to carry it out.

## The big picture

```text
                  ┌─────────────────────────────────────────────────┐
                  │            YOUR MACHINE  (rootless Podman)      │
                  │                                                 │
  your project ───┼──►  ┌─────────────────────────────────────┐     │
  folder          │     │  AGENT  (omp)                       │     │
                  │     │  no keys · no internet · read-only  │     │
                  │     └───┬───────────────┬───────────┬─────┘     │
                  │         │ "ask the AI"  │ "a website"│ "report" │
                  │         ▼               ▼           ▼           │
                  │    ┌─────────┐    ┌──────────┐  ┌───────────┐   │
                  │    │  MODEL  │    │  EGRESS  │  │ COLLECTOR │   │
                  │    │  PROXY  │    │  PROXY   │  │ keeps the │   │
                  │    └────┬────┘    └────┬─────┘  │ numbers   │   │
                  │         ▼              │        └───────────┘   │
                  │    ┌─────────┐         │                        │
                  │    │ OLLAMA  │         │                        │
                  │    │ (model) │         │                        │
                  │    └─────────┘         │                        │
                  └────────────────────────┼────────────────────────┘
                                           ▼
                                     the internet
                              (only websites on the allowlist)
```

Read it top to bottom: the agent is on top, and everything it does goes down through one of the three clerks. The
agent is never connected to Ollama or to the internet directly.

## What each part does

| Part | In one sentence |
|---|---|
| **Agent** | omp itself, running in a container. It works on your project folder. |
| **Model-proxy** | Passes the agent's questions to the AI model and removes anything that looks like a password. |
| **Egress proxy** | Lets the agent visit a website only if you have put that website on a list. The list starts empty. |
| **Collector** | Receives reports about what the agent did and keeps only the safe fields. |
| **Ollama** | The AI model, running on your own machine. In this version it needs no key. |

More detail, and how to change each one, is on [The stack](../containers/stack.md).

## What happens when you ask a question

```text
 you        agent            model-proxy          Ollama
  │           │                   │                  │
  │ "fix the  │                   │                  │
  │  bug"     │                   │                  │
  ├──────────►│                   │                  │
  │           │ ask the AI        │                  │
  │           ├──────────────────►│                  │
  │           │                   │ pass it on       │
  │           │                   │  (no passwords)  │
  │           │                   ├─────────────────►│
  │           │                   │ the answer       │
  │           │                   │◄─────────────────┤
  │           │ the answer        │                  │
  │           │◄──────────────────┤                  │
  │ omp edits │                   │                  │
  │ your files│                   │                  │
  │◄──────────┤                   │                  │
```

1. You run `scripts/omp.sh` in your project folder. omp starts inside the container, and your folder appears inside
   it as `/workspace`.
2. You type your question. omp sends it to the model-proxy (`http://omp-model-proxy:8080`).
3. The model-proxy passes it to Ollama and brings the answer back (the middle of the picture above).
4. omp changes files in `/workspace`. That is your real project folder, so the changes are on your machine.
5. In the background, omp sends numbers (which model, how many tokens, how long it took) to the collector.
6. If omp needs a website, it asks the egress proxy, which checks the allowlist. If the website is not listed, the
   request is refused and the proxy writes the domain in its log.
7. When you quit, the session is gone: it only ever lived in memory.

## The locks

There is not one lock but many, so if one fails the others still hold.

| Lock | What it stops | How it works |
|---|---|---|
| **No credentials** | Anything valuable to steal. | Keys in your shell are not passed in, and `omp.sh` warns if it sees one. The model-proxy also strips credentials. |
| **No internet route** | The agent calling out by itself. | The agent is only on a network with no way out (see [Networking](networking.md)). |
| **Not root** | Damage to your system. | The container runs as an ordinary user, matched to your own, so files it creates belong to you. |
| **Read-only program** | The agent changing its own tools. | The container's files are read-only. Only the project folder and a few scratch folders are writable. |
| **No extra powers** | Special Linux abilities. | All Linux "capabilities" are dropped, and the agent can't gain more rights than it started with. |
| **Memory-only sessions** | Your prompts and code being left on disk. | Sessions live in a memory-backed folder (default 1 GB). When the container stops, they vanish. omp refuses to start if that folder is not in memory. |
| **Protected Git hooks** | A planted hook that runs on your machine later. | `.git/hooks` and `.git/config` in your project are mounted read-only. |
| **Telemetry allowlist** | Content leaking through reports. | The collector drops every field that is not on its list. |

## Two ways to start it

| Way | When to use it |
|---|---|
| `scripts/omp.sh` | On your own machine. It starts the agent with `podman run` on the project folder you are in. |
| `kube/omp-agent.yaml` | In a Kubernetes cluster, or with `podman kube play` to look at it. See [Kubernetes](../tooling/kubernetes.md). |

Both use the same safety settings. The smoke test checks that the two never disagree.

## What is in the repository

| Folder or file | What it is |
|---|---|
| `Containerfile`, `entrypoint.sh` | Build the agent image and start omp safely. |
| `model-proxy/` | The model-proxy, a small Go program. |
| `egress/` | The settings for the egress proxy (tinyproxy). |
| `otel-collector/` | A custom build of the OpenTelemetry collector that keeps only allowlisted fields. |
| `kube/` | The Kubernetes YAML for every piece. |
| `scripts/` | `setup.sh`, `omp.sh` and the [smoke test](../tooling/smoke-test.md). |
| `scripts/platform/` | Small per-system adapters (Linux and WSL2, macOS) for the few things that differ between systems. |
| `examples/` | Starter settings for omp, and a sample project for the hello job. |
| `docs/` | These pages. |

## Today and later

Today the model is a local one (Ollama) and needs no key. The model-proxy always sends requests to one upstream, so
a later version can point it at another model service without changing the agent.
