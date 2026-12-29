# Security scans

Three GitHub Actions workflows watch the repository for known problems. None of them changes any file. They only
report.

| Workflow | File | When it runs |
|---|---|---|
| Scan source files | `.github/workflows/security.yml` | Pull requests, pushes to `master`, daily 05:17 UTC, by hand. |
| Scan built images | `.github/workflows/image-scans.yml` | Daily 05:47 UTC, by hand, and when image inputs change. |
| Collector update reminder | `.github/workflows/collector-updates.yml` | Every Monday at 06:43 UTC, and by hand. |

!!! note
    "Scan source files" and "Scan built images" have run on GitHub for pull requests. "Collector update reminder"
    has not run yet, so what this page says about it comes from reading the files. Check its first run.

!!! note
    In a public repository, GitHub pauses scheduled runs after 60 days without activity. "Daily" and "weekly" are
    goals, not promises.

## Scan source files (`security.yml`)

It checks the files in the repository, not the built images. The scan steps run one after the other, and each one
runs even when an earlier scan fails, so one problem never hides another. Grype is the exception: it reads the list
that Syft writes, so it needs Syft to succeed.

1. **Syft** lists every package named in the lockfiles (the SBOM, a parts list).
2. **Grype** checks that list against known vulnerabilities. It fails the run for a High or Critical finding that
   has a fix.
3. **Trivy** scans the files for High and Critical vulnerabilities that have a fix, and for risky settings in the
   Containerfiles and the Kubernetes YAML. It also runs a second, separate scan for leaked secrets of any severity.
4. The reports are shown in the run summary and kept as an artifact called `security-reports` for 30 days.

Every action is pinned by its full commit SHA, and the token can only read the repository.

### Accepted findings

Two files list findings that were looked at and accepted, each with a reason and a date to look at it again:
`.grype.yaml` for Grype and `.trivyignore.yaml` for Trivy. Trivy does not read `.grype.yaml`, so the same finding is
in both. Keep them in step: change one, change the other.
Today there is one: `zod` 3.25.76 (`GHSA-mrhx-c7xc-m3w5`), which comes in through `puppeteer-core` and
`chromium-bidi`. Only zod 4.6.6 has the fix, and `chromium-bidi` asks for zod 3.x.

An accepted finding does not fail the run. Grype still shows it in the report marked `(suppressed)`, so it is not
forgotten. Trivy hides an ignored finding from its table report, so the Grype report is where it stays visible.
On your computer, the Grype view is:

```sh
grype dir:. --only-fixed --show-suppressed
```

!!! note
    Whether the action's report shows the `(suppressed)` rows has not been checked on GitHub yet. Check the first
    run's summary.

## Scan built images (`image-scans.yml`)

The "Scan source files" workflow reads files. This one builds the images and checks what is inside them: the
operating system packages and the programs. It covers the five images in `scripts/images.txt` and the docs image.

- `scripts/images-matrix.sh` turns `scripts/images.txt` into the list of images, so the workflow has no list
  of its own.
- Each image gets its own job, all at the same time. A failing image does not stop the others.
- `scripts/build-image-archive.sh` builds the image with Podman, the way `setup.sh` does, and saves it as a file.
- The workflow calls these scripts through `make` targets, so `make images-matrix` shows you the same list.
  The collector reminder uses `otel-collector/Makefile`.
- Syft lists the packages. Grype and Trivy check them.
- A **Critical** vulnerability that has a fix fails the run. **High** findings are only listed in the run summary,
  because each build already upgrades the base image's packages, so what is left
  has no fix there yet or is inside a program. Grype's table lists every finding that has a fix, at any severity.
- `.grype.yaml` applies to Grype only, so the accepted `zod` finding is marked there. Trivy does not read it and still
  lists that finding. It is High, so it does not fail the run.

On pull requests and pushes it runs only when something an image is built from changes. The third-party images
(Ollama and so on) are not scanned yet.

!!! note
    A first run will probably show High findings in the egress and agent images. Treat the list as a to-do for
    later. Whether Syft and Grype accept the saved image file the way the workflow passes it has not
    been checked on GitHub yet.

## Collector update reminder (`collector-updates.yml`)

The `otel-collector/` image is built from a list of parts in `otel-collector/builder-config.yaml`, each pinned to a
version. This workflow compares those versions, and the builder version in `otel-collector/Containerfile`, with the
newest releases on GitHub.

- If something is behind, it opens one issue called "Collector upgrade available" with a table, or rewrites that
  issue if it is already open.
- If everything is current, it closes the issue.

It is a reminder and not an automatic update, because the versions must move together, stable parts get new version
numbers (v0.x becomes v1.x), and someone has to build the image and run the [smoke test](smoke-test.md).

Run the check yourself from the repository root (it needs the GitHub command line tool, `gh`, logged in):

```sh
bash scripts/check-collector-updates.sh
```

It prints one line per part and ends with the number of parts that are behind.

## Pinned base images

The base images are pinned, but the packages in the images that ship are not. The agent image and the
egress proxy's files come from one shared stage that upgrades Debian's packages, and the model-proxy upgrades the
certificate list it copies. The egress image is `scratch` plus `tinyproxy`, the libraries it loads, and their package
records, which let scanners see the versions. The docs image is `scratch` plus the Caddy program, so only a newer Caddy
image changes it. So two builds on different days can differ. Build-only stages are not upgraded, because nothing from
their system is shipped. Podman and Docker cache these steps: build with `--no-cache` to take new fixes.

The Go builds use a pinned Go image: `docker.io/library/golang:1.26`, fixed by its digest in
`model-proxy/Containerfile` and `otel-collector/Containerfile`. The digest is the multi-architecture index, so one
line works on x86-64 and ARM. The comment above each pin says which Go release it holds and when it was checked.

To refresh it, follow the steps in the comment above the `GO_IMAGE` line in either file, and change both files in the
same commit. Then rebuild both images, and run the smoke test.

## Run the scans on your computer

```sh
syft dir:. -o spdx-json="${TMPDIR:-/tmp}/sbom.spdx.json"   # list the packages (kept out of the repository)
grype dir:. --only-fixed --show-suppressed                  # known vulnerabilities, accepted ones marked
trivy fs --scanners vuln,misconfig --severity HIGH,CRITICAL --ignore-unfixed \
  --ignorefile .trivyignore.yaml .
trivy fs --scanners secret .
```

Install Syft, Grype and Trivy with your package manager. The results can differ a little from CI, because each
scanner updates its vulnerability list on its own schedule.
