# Live preview

While writing, run the [Zensical container](../containers/zensical.md) directly. Its preview server rebuilds the
site and reloads the browser every time you save a file, with no image to rebuild.

## Before the first start

The diagrams need the Mermaid script, which the image build installs but the preview does not. Run this once, and again
after `docs/package.json` or `docs/bun.lock` change (it needs [bun](https://bun.sh/)):

```sh
bash scripts/docs-mermaid.sh
```

It installs only what `docs/bun.lock` lists, runs no package scripts, and copies the script into
`docs/content/javascripts/`, a folder git ignores. Without it, the preview still builds, but the page downloads
Mermaid from `unpkg.com` (offline, diagrams show as plain text).

## Start

From the repository root:

`make docs-preview` runs the command below, and `make docs-mermaid` the script above.

```sh
podman run --rm -it --name agent-airlock-docs-preview \
  --network podman \
  --userns=keep-id \
  --read-only --tmpfs /tmp --tmpfs /docs:rw,mode=1777 \
  --cap-drop=ALL --security-opt=no-new-privileges \
  -p 127.0.0.1:8000:8000 -p '[::1]:8000:8000' \
  -v "$PWD/docs/zensical.toml:/docs/zensical.toml:ro,Z" \
  -v "$PWD/docs/content:/docs/content:ro,Z" \
  docker.io/zensical/zensical:0.1.3@sha256:aee7a7e5506608ae9b9d7c3377265d6d5265c276ece23c2a5674ac24071e768f \
  serve --dev-addr=0.0.0.0:8000
```

Then open <http://localhost:8000>. Stop it with `Ctrl+C`; `--rm` removes the container.

!!! note
    The preview serves the site under the path of `site_url` in `zensical.toml`, so <http://localhost:8000>
    redirects to <http://localhost:8000/agent-airlock/>.

## What each option does

| Option | Why |
|---|---|
| `--rm`, `-it` | Remove the container on exit; keep it in the foreground so `Ctrl+C` stops it. |
| `--network podman` | Use Podman's bridge network. The default network for rootless `podman run` doesn't forward the `[::1]` port, so `localhost` would fail wherever it resolves to IPv6 first. |
| `--userns=keep-id` | Run as your own user instead of root. |
| `--read-only`, `--tmpfs /tmp` | Read-only container filesystem, with an in-memory `/tmp` for scratch files. |
| `--tmpfs /docs:rw,mode=1777` | Zensical writes `site/` and `.cache/` into its project folder, `/docs`. Keeping it in memory means nothing is written to your disk. `mode=1777` makes it writable for your user. |
| `--cap-drop=ALL`, `--security-opt=no-new-privileges` | Remove every extra privilege; the preview needs none. |
| `-p 127.0.0.1:8000:8000 -p '[::1]:8000:8000'` | Reachable as `localhost` over IPv4 and IPv6, from your machine only. |
| `-v …:ro,Z` | Mount only the inputs, read-only. See below. |
| `serve --dev-addr=0.0.0.0:8000` | Listen on all interfaces inside the container, so the port mapping can reach it. |

## What gets reloaded

- **`docs/content/`** is mounted as a folder, so any change is picked up, including new and deleted pages.
- **`docs/zensical.toml`** is mounted as a single file. That mount keeps pointing to the original file, so a change
  is only seen when your editor saves the file in place, as VS Code does. Tools that replace the file instead, like
  `sed -i`, need a restart.

## Before publishing

The preview doesn't use Caddy, so check the result with the production image too: see
[Viewing the docs](viewing.md).
