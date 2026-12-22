# Viewing the docs

The quickest way to see the docs is to run the production image locally. It's the same image that gets deployed,
so what you see is what will be published.

All commands run from the repository root and only need [Podman](../tooling/podman.md) with `podman-compose`.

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
