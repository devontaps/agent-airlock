# Viewing the docs

The quickest way to see the docs is to run the production image locally. It's the same image that gets deployed,
so what you see is what will be published.

All commands run from the repository root and only need [Podman](../tooling/podman.md) with `podman-compose`.

## Create or update the lockfile

The docs draw diagrams with the Mermaid script, which the image build installs from `docs/bun.lock`. That file records
the exact packages and their checksums, and it is committed to the repository. You only need to create it again when
it is missing, or after you change the Mermaid version in `docs/package.json`. Run the command below from the
repository root, then commit `docs/bun.lock`:

```sh
W="$(mktemp -d)" && cp docs/package.json "$W/" && \
podman run --rm --userns=keep-id --user "$(id -u):$(id -g)" \
  --read-only --tmpfs /tmp --cap-drop=ALL --security-opt=no-new-privileges \
  --pids-limit=128 --memory=1g \
  -e HOME=/tmp -e BUN_INSTALL_CACHE_DIR=/tmp/bun-cache \
  -v "$W:/w:Z" -w /w \
  docker.io/oven/bun:1.4.5-distroless@sha256:3a210956422ad81cf7532e1fc1f2eb9275d6ef4c2337a9d25d530f798e80726a \
  install --ignore-scripts --lockfile-only \
&& cp "$W/bun.lock" docs/bun.lock && echo "docs/bun.lock written"
```

What the command does:

- It copies only `package.json` into a new temporary folder (`$W`) and mounts that folder, so the container sees
  nothing else from your project.
- It runs [bun](https://bun.sh/) in a container, so nothing is installed on your computer. `--lockfile-only` makes bun
  write `bun.lock` without downloading the packages, and `--ignore-scripts` stops any package from running code.
- The container has a read-only root, no Linux capabilities, a limit on processes and memory, and runs as you. It has
  no shell: the image's entrypoint is `bun`, so the arguments start at `install`.
- It needs network access to the npm registry. Then it copies the new `bun.lock` into `docs/`.

!!! note
    The temporary folder `$W` stays behind after the command. Delete it yourself if you want it gone. The command was
    run on macOS; on Linux it is not yet verified.

!!! tip
    With `make` installed, `make docs-view` builds, starts and opens the site, `make docs-stop` removes it and
    `make docs-build` checks that it builds. The commands below are what those targets run.

## Start

```sh
podman-compose -f docs/compose.yaml up --build
```

Then open <http://localhost:8080>. The command:

1. Builds the image from `docs/Containerfile`: [Zensical](../containers/zensical.md) builds the site, then
   [Caddy](../containers/caddy.md) is set up to serve it.
2. Starts the container in the foreground with its logs in your terminal.

`--build` rebuilds the image from your current files every time. Without it, the last built image is reused.

## See your changes

The site is baked into the image, so edits to `docs/content/` or `docs/zensical.toml` only show up after a rebuild.
Stop the container and run `up --build` again.

!!! tip
    For writing, use the [live preview](live-preview.md) instead: it reloads the page as soon as you save.

## Stop

Press `Ctrl+C`, then remove the container and its network:

```sh
podman-compose -f docs/compose.yaml down
```

## Options

Both are environment variables, set in front of the command:

| Variable | Default | Purpose |
|---|---|---|
| `DOCS_PORT` | `8080` | The local port, e.g. when 8080 is already in use. |
| `SITE_URL` | `site_url` from `zensical.toml` | The address the docs will be published at. Used for the sitemap and canonical links. |

```sh
DOCS_PORT=8081 podman-compose -f docs/compose.yaml up --build
```

## Check the docs build cleanly

The image build runs Zensical with `--strict`, so any warning, such as a broken link or a page missing from the
navigation, fails the build. Building the image is the check:

```sh
podman build -f docs/Containerfile docs
```

## Nothing is written to `docs/`

The site is built inside the image, so no `site/` or `.cache/` folders appear in the repository.
