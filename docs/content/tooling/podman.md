# Podman

[Podman](https://podman.io/) runs every container in this project. It works like Docker and accepts the same
commands, but has no background daemon and runs containers as your own user by default (rootless).

## What you need

- `podman`: runs containers and builds images.
- `podman-compose`: runs `docs/compose.yaml`.

Nothing else is installed for the docs. Zensical and Caddy only exist inside images.

## Rootless containers

Podman runs containers without root privileges on the host. Inside a container a process may be `root`, but on your
machine it's your own user. That's why files a container creates in a mounted folder belong to you, and why a
container can't do more on your machine than you can.

Two options in this project build on that:

- **`--userns=keep-id`**: inside the container, run as your own user ID instead of `root`. The
  [live preview](../guides/live-preview.md) uses it.
- **`USER 10001:10001`** in the `Containerfile`: the production image always runs as an unprivileged user,
  wherever it runs.

## Containerfile

`Containerfile` is Podman's name for a `Dockerfile`; the syntax is the same, and Podman reads either name. A
`.containerignore` file works like `.dockerignore`: it keeps files out of the build.

```sh
podman build -f docs/Containerfile -t agent-airlock-docs docs
```

The last argument, `docs`, is the build context: the folder whose files `COPY` can use.

## Compose

`podman-compose` reads the same compose files as `docker compose`. Commands for `docs/compose.yaml`:

The targets in `docs/Makefile` wrap these (`make` lists them as `docs-*`).

| Command | What it does |
|---|---|
| `podman-compose -f docs/compose.yaml up --build` | Build the image and start the container. |
| `podman-compose -f docs/compose.yaml up -d` | Start in the background. |
| `podman-compose -f docs/compose.yaml logs -f` | Follow the logs of a background container. |
| `podman-compose -f docs/compose.yaml down` | Stop and remove the container and its network. |

The compose file sets `name: agent-airlock-docs`. Without it, the project would be named after its folder, `docs`,
and would clash with any other repository that has a `docs/compose.yaml`.

### From VS Code

`.vscode/tasks.json` has tasks for the same commands. See [VS Code tasks](../guides/vscode-tasks.md).

## Everyday commands

| Command | What it does |
|---|---|
| `podman ps` | Running containers. Add `-a` for stopped ones too. |
| `podman logs <container>` | A container's output. |
| `podman exec -it <container> sh` | A shell inside a running container. |
| `podman rm -f <container>` | Stop and remove a container. |
| `podman images` | Local images. |
| `podman rmi <image>` | Remove an image. |
| `podman image inspect <image>` | Details such as the digest, user, ports and default command. |

!!! warning
    `podman image prune` and `podman system prune` remove unused images and data for **every** project, not just
    this one. Remove this project's image by name instead:
    `podman rmi localhost/agent-airlock-docs:dev`.

## Things to know

### Full image names

Images are referenced with their registry, e.g. `docker.io/library/caddy` rather than `caddy`. Podman can be set up
with several registries, and a short name would make it ask which one to use.

### Pinned digests

Images are pinned by tag and digest, e.g. `caddy:2.11.9-alpine@sha256:…`. When a digest is present, Podman uses it,
so you always get exactly the tested image even if the tag is republished.

### `:Z` on mounts

`:Z` on a volume, e.g. `-v …:/docs/content:ro,Z`, relabels the files so the container may read them on systems with
SELinux, such as Fedora and RHEL. On systems without SELinux it has no effect.

### `localhost` and IPv6

The compose file publishes the port on `127.0.0.1` only. `localhost` can resolve to `[::1]` first, but browsers and
`curl` then fall back to `127.0.0.1`. Publishing `[::1]:8080` and `127.0.0.1:8080` together failed on Podman 6.2.1 with
`rootlessport conflict with ID 1`, so the compose file doesn't do it.

### Docker

The `Containerfile` and `compose.yaml` work with Docker too, e.g.
`docker compose -f docs/compose.yaml up --build`. The live preview command is Podman-specific: Docker has no
`--userns=keep-id` or `podman` network.
