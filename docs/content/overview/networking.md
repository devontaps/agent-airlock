# Networking

This page explains the network setup in plain words: who is connected to whom, and why the agent can't reach
anything by itself. For what each piece does, see [Architecture](architecture.md).

## Two networks, like two streets

Picture two streets.

- **`omp-internal`** is a private street with **no exit**. You can walk up and down it, but you can't leave.
- **`omp-outside`** is a normal street. It leads to the rest of the world.

The agent lives on the private street, so it can never walk out. Two helpers, the **model-proxy** and the **egress
proxy**, each have one foot on both streets. They are the only way across, and they decide what may pass.

```text
 ┌──────── omp-internal  (no way out) ────────────┐    ┌── omp-outside (normal) ──┐
 │                                                │    │                          │
 │   AGENT ───────► MODEL-PROXY ══════════════════╪════╪═══════► OLLAMA           │
 │     │                                          │    │         (the AI model)   │
 │     ├──────────► EGRESS PROXY ═════════════════╪════╪═══════► the internet     │
 │     │                                          │    │         (allowlist only) │
 │     └──────────► COLLECTOR   (stops here)      │    │                          │
 │                                                │    │                          │
 └────────────────────────────────────────────────┘    └──────────────────────────┘
```

A single line (`───`) is a connection inside one network. A double line (`═══`) crosses to the other network, and only
the two proxies can do that.

## Who is on which network

| Piece | `omp-internal` | `omp-outside` |
|---|:---:|:---:|
| Agent | yes | no |
| Model-proxy | yes | yes |
| Egress proxy | yes | yes |
| Telemetry collector | yes | no |
| Ollama | no | yes |

`omp-internal` is created with the `--internal` flag, which is what removes the exit. `setup.sh` creates both
networks, and does nothing if they already exist.

## Finding each other by name

Nobody uses numbers like `10.89.0.4`. Every piece has a name, and Podman's networks have name lookup (DNS) turned on, so
the agent just uses the name:

| Name | What it is | Port |
|---|---|---|
| `omp-model-proxy` | The model-proxy | `8080` |
| `omp-egress` | The egress proxy | `8888` |
| `omp-otel-collector` | The telemetry collector | `4318` |
| `omp-ollama` | Ollama, reached only by the model-proxy | `11434` |

## How the agent knows where to go

The agent is given its destinations as settings, in `scripts/agent-flags.sh` and `kube/omp-agent.yaml`:

| Setting | Value | What it means |
|---|---|---|
| `HTTPS_PROXY`, `HTTP_PROXY` | `http://omp-egress:8888` | Send all web traffic through the egress proxy. |
| `NO_PROXY` | `omp-model-proxy`, `omp-otel-collector`, `localhost`, `127.0.0.1` | Go straight to these. They are on the same private street. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://omp-otel-collector:4318` | Send reports to the collector. |
| `baseUrl` in `models.yml` | `http://omp-model-proxy:8080/v1` | Ask the AI model through the model-proxy. |

## What can the agent reach?

| The agent tries to reach... | Result | Why |
|---|---|---|
| The model-proxy | Works | They share `omp-internal`. |
| The collector | Works | They share `omp-internal`. |
| A website on the allowlist | Works | It goes through the egress proxy, which allows it. |
| A website **not** on the allowlist | Refused | The egress proxy says no, and logs the domain. The list starts empty. |
| The internet directly, with no proxy | Fails | `omp-internal` has no exit. |
| Ollama directly | Fails | Ollama is not on `omp-internal`. |

Here is what happens when the agent asks for a website:

```text
 agent ── "I want example.com" ──► EGRESS PROXY ── is example.com on the list?
                                                        │
                                       ┌─ yes ──────────┴────────── no ─┐
                                       ▼                                ▼
                            forwards it to the internet        "refused" and the domain
                                                               is written to its log
```

Nothing is reachable from your machine either: none of the service containers publishes a port to the host, and the
smoke test checks that.

## In a Kubernetes cluster

A cluster doesn't have Podman's two networks. Instead, `kube/network-policy.yaml` does the same job with rules.
First it **blocks everything** between all pods ("default deny"). Then it opens only what each piece needs:

| From | To | Port |
|---|---|---|
| Agent (and the hello job) | Model-proxy | `8080` |
| Agent (and the hello job) | Egress proxy | `8888` |
| Agent (and the hello job) | Collector | `4318` |
| Agent, proxies | The cluster's name lookup (DNS) | `53` |
| Egress proxy | The internet, HTTPS only | `443` |
| Model-proxy | Its one upstream model server | `11434` |
| Model-proxy | Ollama (Ollama accepts only the model-proxy) | `11434` |

The collector may not call out at all, and nothing else is allowed. `podman kube play` ignores these rules, because
Podman's networks already do the work there. A cluster only enforces them if its network plugin supports
`NetworkPolicy`. See [Kubernetes](../tooling/kubernetes.md).

## Checking it yourself

List the networks and confirm `omp-internal` has no exit:

```sh
podman network ls
podman network inspect omp-internal --format 'internal={{.Internal}}'
```

You should see `internal=true`. Then try the two things the agent tries, from a throwaway container on
`omp-internal`. The first must fail and the second must work:

```sh
podman run --rm --network omp-internal --entrypoint bun localhost/agent-airlock --eval '
const t = async (url) => {
  try { return (await fetch(url, { signal: AbortSignal.timeout(5000) })).status; }
  catch { return "blocked"; }
};
console.log("internet:", await t("https://example.com"));
console.log("model-proxy:", await t("http://omp-model-proxy:8080/"));
'
```

Expect `internet: blocked` and `model-proxy:` followed by a number. (The agent image has no `curl`, so the test uses
`bun`.) The [smoke test](../tooling/smoke-test.md) runs checks like this for you.

## When something doesn't connect

| What you see | Likely cause | What to do |
|---|---|---|
| The agent can't reach a website | It is not on the allowlist. | Add the domain to `kube/omp-egress.yaml` and reload the egress proxy (see [The stack](../containers/stack.md)). The proxy's log names refused domains: `podman logs omp-egress-pod-omp-egress`. |
| The agent can't reach the model | Ollama is stopped, or the proxy points at the wrong name. | `podman ps` should list `omp-ollama`. Check `upstream` in `kube/omp-model-proxy.yaml`. |
| A name such as `omp-model-proxy` is not found | The service pods are not running. | Run `bash scripts/setup.sh`. |
| It works with Podman but not in a cluster | The images are not in the cluster, or a policy is missing. | See [Kubernetes](../tooling/kubernetes.md). |
