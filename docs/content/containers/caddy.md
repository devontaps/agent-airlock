# Caddy

[Caddy](https://caddyserver.com/docs/) is the web server in the production image. It's written in Go, ships as a
single binary and is configured with a short `Caddyfile`. In this image it does one job: serve the static files
[Zensical](zensical.md) built.

## The image

```text
docker.io/library/caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0
```

The official image runs as root and listens on ports 80 and 443. The second stage of `docs/Containerfile` changes
that so it suits container platforms:

```dockerfile
FROM docker.io/library/caddy:2.11.9-alpine@sha256:…
RUN setcap -r /usr/bin/caddy
COPY Caddyfile /etc/caddy/Caddyfile
COPY --from=build /docs/site /srv
ENV XDG_CONFIG_HOME=/tmp/caddy/config XDG_DATA_HOME=/tmp/caddy/data
USER 10001:10001
EXPOSE 8080
```

| Line | Why |
|---|---|
| `setcap -r` | The binary ships with permission to bind ports below 1024. Port 8080 doesn't need it, and platforms that drop all capabilities can refuse to start a binary that asks for one. |
| `COPY Caddyfile` | Replaces the image's example config. |
| `COPY --from=build` | Takes only the built site from the Zensical stage. |
| `ENV XDG_*` | Caddy keeps state under these folders. Pointing them at `/tmp` lets the rest of the filesystem be read-only. |
| `USER 10001:10001` | A numeric non-root user, so Kubernetes' `runAsNonRoot` can verify it. |

The image's default command, `caddy run --config /etc/caddy/Caddyfile --adapter caddyfile`, is kept.

## The Caddyfile

`docs/Caddyfile` has two parts.

### Global options

```caddyfile
{
	admin off
	persist_config off
	auto_https off
}
```

- **`admin off`**: Caddy normally runs an API on port 2019 for changing its config at runtime. The config never
  changes after the image is built, so the API is turned off. A new config means a new image.
- **`persist_config off`**: don't save the active config to disk.
- **`auto_https off`**: Caddy's best-known feature is getting HTTPS certificates automatically. In a cluster or on
  Azure, HTTPS ends at the ingress or load balancer in front of the container, so the container speaks plain HTTP.

### The site

| Directive | What it does |
|---|---|
| `:8080` | Listen on port 8080, on all interfaces, IPv4 and IPv6. |
| `root * /srv` | Serve files from `/srv`, where the built site is copied. |
| `encode zstd gzip` | Compress responses. zstd is preferred, with gzip for clients that don't support it. |
| `log { … }` | Access logs as JSON on stdout, which container platforms collect. |
| `header { … }` | Remove the `Server` header and add `X-Content-Type-Options`, `Referrer-Policy` and `X-Frame-Options`. |
| `@hashed` / `@unhashed` | Files with a content hash in their name, like `bundle.9e76c64c.min.js`, are cached for a year: a new version gets a new name. Everything else gets `no-cache`, so a new deployment shows up straight away. |
| `respond /healthz "ok" 200` | The health check URL for liveness and readiness probes. `log_skip` keeps it out of the access logs. |
| `file_server` | Serve the files, using `index.html` for folders. |
| `handle_errors 404` | Show Zensical's `404.html` for pages that don't exist, still with status 404. |

## Expected log lines

On startup Caddy logs a few warnings that are expected with this config:

- `admin endpoint disabled`: from `admin off`.
- `HTTP/2 skipped because it requires TLS`: browsers only use HTTP/2 over HTTPS. The ingress in front of the
  container usually provides it.

## Changing the config

Check a changed `Caddyfile` without building the image:

```sh
podman run --rm -v "$PWD/docs/Caddyfile:/etc/caddy/Caddyfile:ro,Z" \
  docker.io/library/caddy:2.11.9-alpine caddy validate --config /etc/caddy/Caddyfile
```

Then rebuild and look at the result: see [Viewing the docs](../guides/viewing.md).

## Upgrading

1. Pick a version from the [`-alpine` tags on Docker Hub](https://hub.docker.com/_/caddy/tags?name=alpine).
2. Get its digest:

    ```sh
    podman pull docker.io/library/caddy:<version>-alpine
    podman image inspect docker.io/library/caddy:<version>-alpine --format '{{.Digest}}'
    ```

3. Replace the tag and digest in `docs/Containerfile`, and the tag in the validate command above.
4. Rebuild and check the startup logs for new warnings.
