# agent-airlock

[![Scan source files][security-badge]][security-link]
[![Scan built images][images-badge]][images-link]
[![License: Apache 2.0][license-badge]][license-link]

[security-badge]: https://github.com/devontaps/agent-airlock/actions/workflows/security.yml/badge.svg?branch=master
[security-link]: https://github.com/devontaps/agent-airlock/actions/workflows/security.yml?query=branch%3Amaster
[images-badge]: https://github.com/devontaps/agent-airlock/actions/workflows/image-scans.yml/badge.svg?branch=master
[images-link]: https://github.com/devontaps/agent-airlock/actions/workflows/image-scans.yml?query=branch%3Amaster
[license-badge]: https://img.shields.io/badge/License-Apache_2.0-blue.svg
[license-link]: LICENSE

agent-airlock runs the omp coding agent (`@oh-my-pi/pi-coding-agent`) inside a locked-down
[Podman](https://podman.io/) container. The agent sees only your project folder, holds no credentials, has no route to
the internet, and keeps its sessions in memory. It reaches a model, websites and telemetry only through
three small proxies that check every request. Today the model is a local one (Ollama), so no API key is needed.

## Quick start

You need Podman and bash. It runs on Linux, on macOS and inside WSL2 (Windows Subsystem for Linux, version 2).
From the repository root:

```sh
bash scripts/setup.sh    # build the images, create the networks, start the proxies (it explains each step)
```

The first run stops and tells you how to start the local model server. Then, from the project you want omp to work on:

```sh
/path/to/agent-airlock/scripts/omp.sh
```

[Running omp](docs/content/guides/running-omp.md) has the full steps and the settings. To check the whole setup, run
`bash scripts/smoke-test.sh` (see [Smoke test](docs/content/tooling/smoke-test.md)).

> [!NOTE]
> Every smoke-test check has passed on macOS and on Linux. WSL2 has not been tested yet.

## How it works

[Architecture](docs/content/overview/architecture.md) explains the parts and the safety locks in plain words.
[Networking](docs/content/overview/networking.md) and [The stack](docs/content/containers/stack.md) cover the details.

## Documentation

The documentation lives in [`docs/`](docs/) and is built with [Zensical](https://zensical.org/docs/). Everything
runs in containers, so the only requirement is [podman](https://podman.io/) with `podman-compose`.

[`docs/Containerfile`](docs/Containerfile) builds the site and packages it into an image that serves it with
[Caddy](https://caddyserver.com/docs/) as a non-root user. The build runs with `--strict`, so building the image
also checks the docs for warnings.

The docs themselves explain the setup in detail: how to view them and preview changes live, how the Zensical and
Caddy containers work, and how Podman runs them. Start with the steps below, then read them at
<http://localhost:8080>.

## Shortcuts with make

Run `make` in the repository root to list short names for the common commands, such as `make setup`, `make smoke` and
`make docs-view`. Each folder keeps its own targets in its own `Makefile`, and the root forwards
`make <prefix>-<target>` to them: the prefixes are `docs`, `proxy` (for `model-proxy/`), `otel` (for
`otel-collector/`) and `tests`. Each target only runs a script or a Podman command, so `make` is optional.
macOS has it with Apple's command line tools
(`xcode-select --install`); on Ubuntu, including WSL2, install it with `sudo apt install make`.

### Viewing the docs locally

From the repository root:

```sh
podman-compose -f docs/compose.yaml up --build
```

Then open <http://localhost:8080>. After editing files in `docs/content/` or `docs/zensical.toml`, run the command
again; `--build` rebuilds the image from the current files. Stop it with:

```sh
podman-compose -f docs/compose.yaml down
```

Set `DOCS_PORT` to use another port, e.g. `DOCS_PORT=8081`. Nothing is written to `docs/`: the site is built inside
the image.

### Deploying

The image is suitable for Kubernetes, Azure Container Apps or Azure App Service. It runs as a non-root user on port
`8080`, works with a read-only filesystem (given a writable `/tmp`) and answers health checks at `/healthz`. The
compose file above runs it with those same restrictions.

To build the image on its own, e.g. in CI:

```sh
podman build -f docs/Containerfile -t agent-airlock-docs --build-arg SITE_URL=https://docs.example.com/ docs
```

`SITE_URL` is the address the docs will be published at. It also works with the compose command above when set as
an environment variable. Without it, the `site_url` from `docs/zensical.toml` is used.

| Platform | Settings |
|---|---|
| Kubernetes | `containerPort: 8080`, liveness and readiness probes on `/healthz`, `runAsNonRoot: true`, `readOnlyRootFilesystem: true` with an `emptyDir` at `/tmp` |
| Azure Container Apps | Ingress target port `8080`, health probes on `/healthz` |
| Azure App Service | App setting `WEBSITES_PORT=8080`, health check path `/healthz` |

Azure runs `linux/amd64` images, so add `--platform linux/amd64` when building on an ARM machine.

## License

Apache-2.0. See [LICENSE](LICENSE), [NOTICE](NOTICE) and [THIRD-PARTY.md](THIRD-PARTY.md).
