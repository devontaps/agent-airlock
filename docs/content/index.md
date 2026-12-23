# agent-airlock

Documentation for agent-airlock: a container image that runs the [omp](https://github.com/can1357/oh-my-pi) coding
agent under rootless Podman, so the agent sees only the project folder it is given.

## Start here

New to the project? Read [Running omp](guides/running-omp.md): it takes you from a fresh clone to an agent session.
[Architecture](overview/architecture.md) explains how it fits together and why the agent can't do harm, and
[Networking](overview/networking.md) shows who can talk to whom. Both have diagrams and are written for beginners.

## About these docs

The docs are built with [Zensical](containers/zensical.md) and served by [Caddy](containers/caddy.md), all in
containers run by [Podman](tooling/podman.md). Nothing needs to be installed apart from Podman and
`podman-compose`.

| Section | Pages |
|---|---|
| Overview | [Architecture](overview/architecture.md): how the pieces fit together, with a diagram.<br>[Networking](overview/networking.md): the two networks and who can reach whom, with diagrams. |
| Guides | [Running omp](guides/running-omp.md): set up the stack and start the agent.<br>[Viewing the docs](guides/viewing.md): run the production image locally.<br>[Live preview](guides/live-preview.md): reload as you write. |
| Containers | [The stack](containers/stack.md): the agent, the proxies, the collector and the model server, and how to change them.<br>[Zensical](containers/zensical.md): the site generator and how the site is built.<br>[Caddy](containers/caddy.md): the web server in the production image. |
| Tooling | [Podman](tooling/podman.md): how the containers are run, and everyday commands.<br>[Kubernetes](tooling/kubernetes.md): the `kube/` files, the hello job and a local cluster.<br>[Smoke test](tooling/smoke-test.md): the acceptance checks.<br>[Spell check](tooling/spell-check.md): `typos` and its settings.<br>[Security scans](tooling/security-scans.md): the daily scans and the weekly collector check. |

Everything docs-related lives in `docs/`:

```text
docs/
├── zensical.toml     # site configuration
├── content/          # these pages
├── Containerfile     # production image: Zensical builds, Caddy serves
├── Caddyfile         # Caddy configuration
├── .containerignore  # files kept out of the image build
└── compose.yaml      # runs the production image locally
```
