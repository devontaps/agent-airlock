#
# Containerfile: builds the omp agent image and its variants.
#
# Why this file exists: the agent must run in a small, locked-down image that
# holds omp, Bun (omp's runtime), git and ripgrep, and nothing else.
#
# Stages (a stage is one "FROM" block; --target picks which one to build):
#   install       downloads omp from the committed lockfile
#   debian-updated  Debian with its latest fixes; base and egress start from it
#   base          the agent image's inside: Debian + tools + omp, non-root user
#   with-browser  base plus Chromium, for the optional browser tool
#   egress-files  installs tinyproxy and collects the files it needs
#   egress        the allowlist proxy (tinyproxy, default-deny) on an empty image
#   runtime       the plain agent image (last, so a plain build gives this one)
#
# How to build, from the repository root:
#   podman build --target runtime      --tag localhost/agent-airlock .
#   podman build --target with-browser --tag localhost/agent-airlock-browser .
# (Docker works the same way; CI builds with Docker, this machine has Podman.)

# Why: the tool versions live in one place. The omp version lives in package.json.
ARG BUN_VERSION=1.4.5

# Why: base images are pinned by digest (the fingerprint of the exact image
# contents), so a rebuild can never pick up a changed image by surprise. The
# digest is the multi-architecture "index" digest, so the same line works on
# x86-64 and ARM machines. Checked on 2026-11-28.
# The packages inside are NOT pinned: the images that ship upgrade them, so a fresh build
# (for example with --no-cache) takes the fixes published since the image was made.
# To refresh a digest, from a machine with Podman:
#   podman pull docker.io/library/debian:13-slim
#   podman image inspect --format '{{.RepoDigests}}' docker.io/library/debian:13-slim
# Two digests are printed; the right one is the one for which
#   podman manifest inspect docker.io/library/debian@sha256:<digest>
# prints "application/vnd.oci.image.index.v1+json" on its first mediaType line.
# Do the same for docker.io/oven/bun:<BUN_VERSION>-slim. When BUN_VERSION changes,
# the bun digest below must be refreshed too, or the build fails on a mismatch.
ARG BUN_IMAGE=docker.io/oven/bun:${BUN_VERSION}-slim@sha256:b780593f3e10918cbdaec3d5a08d52224b9198069a65eb47812085c2ec007643
ARG DEBIAN_IMAGE=docker.io/library/debian:13-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

# ---------------------------------------------------------------------------
# Stage install: download omp exactly as the lockfile says
# ---------------------------------------------------------------------------
# Why: Bun's own image has the package installer. Nothing from this stage is
# shipped except the files we copy out of it.
FROM ${BUN_IMAGE} AS install
WORKDIR /opt/omp
# Why: the lockfile pins omp and every sub-dependency, with integrity hashes.
# --frozen-lockfile: fail instead of silently changing a version.
# --ignore-scripts:  never run install scripts from downloaded packages.
# Then: omp --version proves the install works, and a copy of the bun program is
# kept so the next stage can take it.
COPY package.json bun.lock ./
RUN bun install --frozen-lockfile --ignore-scripts --production \
 && ./node_modules/.bin/omp --version \
 && cp "$(command -v bun)" /opt/bun-binary \
 && rm --recursive --force /root/.bun /root/.omp

# ---------------------------------------------------------------------------
# Stage debian-updated: the pinned Debian with the latest fixes
# ---------------------------------------------------------------------------
# Why: everything Debian that ships (the agent image and the egress proxy's files) starts here,
# so the fixes published after the pinned image was made are taken in one place.
FROM ${DEBIAN_IMAGE} AS debian-updated
RUN apt-get update \
 && apt-get upgrade -y \
 && apt-get autoremove -y \
 && rm --recursive --force /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Stage base: the agent's inside
# ---------------------------------------------------------------------------
# Why: Debian (glibc) is needed because omp's native addon is built for glibc.
FROM debian-updated AS base

# Why: git and ripgrep are tools the agent uses; ca-certificates lets it check
# HTTPS certificates. --no-install-recommends keeps the image small, and
# removing the package lists afterwards saves more space.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates git ripgrep \
 && rm --recursive --force /var/lib/apt/lists/*

# Why: omp needs Bun at run time, and the installed omp packages to run.
COPY --from=install /opt/bun-binary /usr/local/bin/bun
COPY --from=install /opt/omp /opt/omp

# Why: the entrypoint runs before omp: it refuses unsafe starts and copies the
# starter settings. It must be readable and runnable by everyone.
COPY entrypoint.sh /usr/local/bin/agent-airlock-entrypoint
RUN chmod 0755 /usr/local/bin/agent-airlock-entrypoint

# Why: the starter settings and the sample project are copied into the image.
# The entrypoint copies the settings into the user's settings folder once.
COPY examples/omp-defaults/ /etc/omp/defaults/
COPY examples/hello-repo/ /opt/agent-airlock/hello-repo/

# Why: omp is MIT licensed and its license notice must stay with the copy we
# ship. npm puts it inside the package; this fails the build if it is missing.
RUN test -s /opt/omp/node_modules/@oh-my-pi/pi-coding-agent/LICENSE

# Why: the non-root user must exist before PATH is changed below, because the
# group and user tools live in /usr/sbin, which the new PATH leaves out.
# User 10001 owns nothing; --no-create-home because /home/omp is made below.
RUN groupadd --gid 10001 omp \
 && useradd --uid 10001 --gid 10001 --no-create-home --home-dir /home/omp --shell /bin/bash omp

# Why: mount points must already exist, or Podman creates them owned by root and
# the agent cannot write to them. Mode 1777 means "everyone can write, but only
# the owner can delete their own files". The settings folder holds config and is
# private to the agent user (mode 0700).
RUN install -d -m 1777 /home/omp /home/omp/.omp /home/omp/memory /workspace /results \
 && install -d -m 0700 -o 10001 -g 10001 /home/omp/.omp/agent \
 && install -d -m 1777 /home/omp/.omp/profiles

# Why: a baseline of the agent's environment, so even a bare "podman run" has the
# safe values. The run flags set the same values again (scripts/agent-flags.sh).
#   HTTPS_PROXY and friends  all outside traffic goes through the egress proxy
#   OTEL_*                   telemetry goes to our collector; content capture is none
#   XDG_*                    omp keeps its data, state and cache in memory
#   OMP_PROFILE and PI_*     pin omp's folders so a project .env cannot move them
ENV HOME=/home/omp \
    PATH=/opt/omp/node_modules/.bin:/usr/local/bin:/usr/bin:/bin \
    SHELL=/bin/bash \
    HTTPS_PROXY=http://omp-egress:8888 \
    HTTP_PROXY=http://omp-egress:8888 \
    NO_PROXY=omp-model-proxy,omp-otel-collector,localhost,127.0.0.1 \
    OTEL_EXPORTER_OTLP_ENDPOINT=http://omp-otel-collector:4318 \
    OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf \
    OTEL_SERVICE_NAME=omp-agent \
    OTEL_LOGS_EXPORTER=none \
    OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=none \
    XDG_DATA_HOME=/home/omp/memory/data \
    XDG_STATE_HOME=/home/omp/memory/state \
    XDG_CACHE_HOME=/home/omp/memory/cache \
    OMP_PROFILE=default \
    PI_PROFILE=default \
    PI_CONFIG_DIR=.omp \
    PI_CODING_AGENT_DIR=/home/omp/.omp/agent \
    PI_PY=0 \
    PI_SMOL_MODEL=model-proxy/qwen2.5:3b \
    PI_SLOW_MODEL=model-proxy/qwen2.5:3b

# Why: never run as root. The folder the agent starts in is the project mount.
USER 10001:10001
WORKDIR /workspace
ENTRYPOINT ["/usr/local/bin/agent-airlock-entrypoint"]

# ---------------------------------------------------------------------------
# Stage with-browser: base plus Chromium
# ---------------------------------------------------------------------------
# Why: only people who turn on omp's browser tool need Chromium, which is big.
FROM base AS with-browser
# Why: installing packages needs root; the next line returns to the safe user.
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends chromium fonts-liberation \
 && rm --recursive --force /var/lib/apt/lists/*
USER 10001:10001
# Why: tell omp where Chromium is, and stop it downloading WebKit at run time.
ENV PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium \
    PI_BROWSER_WEBKIT=0

# ---------------------------------------------------------------------------
# Stage egress: the allowlist proxy
# ---------------------------------------------------------------------------
# Why: the agent has no internet route; this proxy is its only way out. It runs
# tinyproxy with default-deny, so only domains listed in the allowlist (a file
# mounted from kube/omp-egress.yaml) are reachable. It runs as user 10001 and
# writes no files, so it works on a read-only root filesystem.
# Stage egress-files: install tinyproxy, then collect only what it needs into /rootfs
FROM debian-updated AS egress-files

# Why: tinyproxy is the proxy. --no-install-recommends keeps extra packages out.
RUN apt-get update \
    && apt-get install --yes --no-install-recommends tinyproxy-bin \
    && rm --recursive --force /var/lib/apt/lists/*

# Why: the final image is empty, so copy in the program and the libraries it loads. "ldd" lists
# them, so this also works on ARM, where the paths differ. The package records (what dpkg knows
# about each copied file's package) let vulnerability scanners see which versions are shipped.
RUN set -eu; \
    files="/usr/bin/tinyproxy $(ldd /usr/bin/tinyproxy | grep -o '/[^ ]*')"; \
    mkdir --parents /rootfs/etc /rootfs/var/lib/dpkg/status.d; \
    cp /usr/lib/os-release /rootfs/etc/os-release; \
    for file in $files; do \
      cp --parents --dereference "$file" /rootfs; \
      package=$(dpkg-query --search "$(readlink --canonicalize "$file")" | cut --delimiter=: --fields=1); \
      dpkg-query --status "$package" >"/rootfs/var/lib/dpkg/status.d/$package"; \
      cp --parents "/usr/share/doc/$package/copyright" /rootfs; \
    done

# Stage egress: the proxy on an empty image
# Why: "scratch" has no shell, no package manager and nothing to attack but the proxy.
FROM scratch AS egress
COPY --from=egress-files /rootfs/ /

# Why: the proxy's settings. The allowlist itself is not in the image; it is
# mounted at /etc/omp-egress/allowlist when the container starts.
COPY egress/tinyproxy.conf /etc/tinyproxy/tinyproxy.conf

# Why: never run as root. 10001 is the same user number every image here uses.
USER 10001:10001

# Why: the port the proxy listens on (see Port in tinyproxy.conf).
EXPOSE 8888

# Why: "-d" keeps tinyproxy in the foreground so it is the container's main
# process and its log goes to the console, where "podman logs" shows it.
ENTRYPOINT ["/usr/bin/tinyproxy", "-d", "-c", "/etc/tinyproxy/tinyproxy.conf"]

# ---------------------------------------------------------------------------
# Stage runtime: the plain agent image
# ---------------------------------------------------------------------------
# Why: last on purpose, so "podman build ." gives the agent image. The agent and
# every headless job run this image with different commands.
FROM base AS runtime
