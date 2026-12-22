# The stack

agent-airlock is five small pieces. The agent can reach only the pieces it needs, and each piece does one job.

| Piece | What it does | Networks | Defined in |
|---|---|---|---|
| **Agent** (omp) | The coding agent. Has no credentials and no internet route. | `omp-internal` | `scripts/omp.sh`, or `kube/omp-agent.yaml` |
| **Model-proxy** | The agent's only door to a model. Forwards to one fixed upstream. | `omp-internal`, `omp-outside` | `kube/omp-model-proxy.yaml` |
| **Egress proxy** | The agent's only door to websites. Only allowlisted domains pass. | `omp-internal`, `omp-outside` | `kube/omp-egress.yaml` |
| **Telemetry collector** | Receives omp's numbers and keeps only allowlisted fields. | `omp-internal` | `kube/omp-otel-collector.yaml` |
| **Ollama** | The local model server. | `omp-outside` | a Podman container named `omp-ollama`; `kube/omp-ollama.yaml` in a cluster |

## The two networks

- **`omp-internal`** is created with `--internal`, so it has **no way out to the internet**. The agent is only on
  this network.
- **`omp-outside`** is a normal network. Only the proxies and Ollama are on it.

So the agent can't reach anything by itself. A request has to go through a proxy, and the proxy decides.

## Model-proxy

The agent never talks to a model server directly; it calls the model-proxy, which forwards the request to **one**
upstream and removes any credential the agent sent. It refuses to be used as a general proxy: a `CONNECT` request gets
`405`, and a request for any other host gets `403`.

The upstream is set in the `omp-model-proxy-config` ConfigMap in `kube/omp-model-proxy.yaml`. To use another local
model server, change `upstream` there (the server must be on `omp-outside`, so the proxy can reach it by name), then
reload the proxy:

```sh
podman kube play --replace kube/omp-model-proxy.yaml --network omp-internal --network omp-outside
```

## Egress proxy

The **allowlist starts empty**, so by default no website is reachable. To allow a domain, add one line to the
`allowlist` in `kube/omp-egress.yaml` (for example `example.com`, or `*.example.com` to include subdomains), then
reload:

```sh
podman kube play --replace kube/omp-egress.yaml --network omp-internal --network omp-outside
```

One domain per line; a line that starts with `#` is a comment. The proxy's log names every refused domain.

## Telemetry collector

omp reports what it did (which model, how many tokens, how long it took) using OpenTelemetry. The collector keeps only
the fields on its allowlist and writes them to its own log; **nothing leaves your machine**. omp is set never to send
prompts, replies or file contents, and the allowlist is a second lock in case anything else tries. Read what it
received with:

```sh
podman logs omp-otel-collector-pod-omp-otel-collector
```

Only add a field to `allowed_keys` after checking, in omp's source, that it never holds free text such as a prompt, a
file path or a command.

## Pod and container names

`podman kube play` names each pod `<name>-pod` and each container `<pod>-<container>`. For example, the egress proxy
is the pod `omp-egress-pod` with the container `omp-egress-pod-omp-egress`. The agent pod is called `omp-agent`.
Inside the networks, other pieces reach a service by its plain name (`omp-model-proxy`, `omp-egress`,
`omp-otel-collector`).

For the big picture, see [Architecture](../overview/architecture.md) and [Networking](../overview/networking.md). See
[Kubernetes](../tooling/kubernetes.md) for how the same files are used in a cluster.
