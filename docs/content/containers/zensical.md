# Zensical

[Zensical](https://zensical.org/docs/) is the static site generator that turns the Markdown in `docs/content/` into
the website. It's made by the team behind Material for MkDocs. We only ever run it from its official container
image, so nothing has to be installed locally.

## The image

```text
docker.io/zensical/zensical:0.1.3@sha256:aee7a7e5506608ae9b9d7c3377265d6d5265c276ece23c2a5674ac24071e768f
```

| Property | Value |
|---|---|
| Entrypoint | `zensical`, started through `tini` so signals like `Ctrl+C` reach it |
| Default command | `serve --dev-addr=0.0.0.0:8000` |
| Working directory | `/docs`, the project folder holding `zensical.toml` |
| Port | `8000` |

Anything after the image name replaces the default command, so the same image is used for both commands:

- `serve`: the preview server with live reload. See [Live preview](../guides/live-preview.md).
- `build`: writes the static site to `site/`. Used in the `build` stage of `docs/Containerfile`.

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
FROM docker.io/oven/bun:…-slim@sha256:… AS mermaid
WORKDIR /mermaid
COPY package.json bun.lock ./
RUN bun install --frozen-lockfile --ignore-scripts --production

FROM docker.io/zensical/zensical:0.1.3@sha256:… AS build
ARG SITE_URL=""
WORKDIR /docs
COPY zensical.toml ./
COPY content ./content
COPY --from=mermaid /mermaid/node_modules/mermaid/dist/mermaid.min.js ./content/javascripts/mermaid.min.js
COPY --from=mermaid /mermaid/node_modules/mermaid/LICENSE ./content/javascripts/mermaid.LICENSE.txt
RUN if [ -n "$SITE_URL" ]; then sed -i "s|^site_url = .*|site_url = \"$SITE_URL\"|" zensical.toml; fi \
 && zensical build --strict
```

- The `mermaid` stage is described in [Mermaid](#mermaid) below.
- `COPY` takes only the inputs; `.containerignore` keeps everything else out of the build.
- `SITE_URL`, if given, replaces `site_url` in the copy of `zensical.toml` inside the build. Your file isn't touched.
- `--strict` turns warnings into errors, so a broken link fails the image build.

Only `/docs/site` is copied into the final image. Zensical, Python, bun and `node_modules` stay in the build stages.

## Mermaid

The docs draw diagrams with [Mermaid](https://mermaid.js.org/) (a fenced block that starts with `mermaid`). The
Zensical page bundle downloads the Mermaid script from `unpkg.com` in the reader's browser, unless a script called
`mermaid` is already loaded. To keep the site free of that outside request, the script is installed as a normal
dependency and served from the site itself:

- `docs/package.json` lists `mermaid` at an exact version, and `docs/bun.lock` records the exact packages and their
  checksums. Tools that scan lockfiles, such as Trivy, Grype and Syft, can read both.
- The image build has a first stage that runs `bun install --frozen-lockfile --ignore-scripts --production` and copies
  `mermaid.min.js` and the license into the site. `--frozen-lockfile` installs only what the lockfile says, and
  `--ignore-scripts` stops any package from running code during the install.
- `extra_javascript` in `docs/zensical.toml` loads the script on every page.
- The copy in `docs/content/javascripts/` is generated and ignored by git. The live preview needs it there, see
  [Live preview](../guides/live-preview.md#before-the-first-start).

Keep the major version at 12: the page bundle sets up Mermaid for that version. To update, change the version in
`docs/package.json`, recreate the lockfile with the container command in
[Viewing the docs](../guides/viewing.md#create-or-update-the-lockfile), commit `docs/package.json` and
`docs/bun.lock`, and run `bash scripts/docs-mermaid.sh` again for the live preview.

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
