# Zensical

[Zensical](https://zensical.org/docs/) is the static site generator that turns the Markdown in `docs/content/` into
the website. It's made by the team behind Material for MkDocs. We only ever run it from its official container
image, so nothing has to be installed locally.

## The image

```text
docker.io/zensical/zensical:0.1.3@sha256:4fbe05e563d739f85cbb07a4f3f4802f0d2636d65dd7322a8d367882315db3a8
```

| Property | Value |
|---|---|
| Entrypoint | `zensical`, started through `tini` so signals like `Ctrl+C` reach it |
| Default command | `serve --dev-addr=0.0.0.0:8000` |
| Working directory | `/docs`, the project folder holding `zensical.toml` |
| Port | `8000` |

Anything after the image name replaces the default command, so the same image is used for both commands:

- `serve`: the preview server with live reload. See [Live preview](../guides/live-preview.md).
- `build`: writes the static site to `site/`. Used in the first stage of `docs/Containerfile`.

!!! warning
    Zensical's documentation says the image isn't meant for hosting a site. `serve` is a development server, which is
    why the production image serves the built files with [Caddy](caddy.md) instead.

## Project layout

Zensical works on the folder that holds `zensical.toml`, called the project root:

```text
docs/
├── zensical.toml   # site configuration
└── content/        # pages, set with docs_dir = "content"
```

The pages can't live next to `zensical.toml` (`docs_dir` can't be `.`), which is why they're in `content/`.

## What it writes

A build creates two folders in the project root, and Zensical won't write them anywhere else:

- **`site/`**: the generated website.
- **`.cache/`**: results from earlier builds, so the next build only redoes what changed. It contains its own
  `.gitignore`.

We never let these reach the repository. In the image build they stay inside the build stage, and the live preview
keeps the project root in memory.

## Building in the Containerfile

```dockerfile
FROM docker.io/zensical/zensical:0.1.3@sha256:… AS build
ARG SITE_URL=""
WORKDIR /docs
COPY zensical.toml ./
COPY content ./content
RUN if [ -n "$SITE_URL" ]; then sed -i "s|^site_url = .*|site_url = \"$SITE_URL\"|" zensical.toml; fi \
 && zensical build --strict
```

- `COPY` takes only the inputs; `.containerignore` keeps everything else out of the build.
- `SITE_URL`, if given, replaces `site_url` in the copy of `zensical.toml` inside the build. Your file isn't touched.
- `--strict` turns warnings into errors, so a broken link fails the image build.

Only `/docs/site` is copied into the final image; Zensical and Python aren't part of it.

## Configuration

`docs/zensical.toml` started as the file `zensical new` generates and was adapted for this repository. Everything
sits under `[project]`:

- `site_name`, `site_url`, `repo_url`, `repo_name`, `edit_uri`: site identity and links to GitHub.
- `docs_dir = "content"`: where the pages are.
- `nav`: the navigation. Every page must be listed, or `--strict` fails the build.
- `[project.theme]`: theme features (code copy buttons, instant navigation, search highlighting, …) and the
  light/dark palette.
- `[project.markdown_extensions]`: admonitions, tabs, code highlighting, Mermaid diagrams and more.

## Upgrading

1. Pick a version from the [tags on Docker Hub](https://hub.docker.com/r/zensical/zensical/tags).
2. Get its digest:

    ```sh
    podman pull docker.io/zensical/zensical:<version>
    podman image inspect docker.io/zensical/zensical:<version> --format '{{.Digest}}'
    ```

3. Replace the tag and digest in `docs/Containerfile` and in the command on the
   [Live preview](../guides/live-preview.md) page.
4. Rebuild and check the site: see [Viewing the docs](../guides/viewing.md).
