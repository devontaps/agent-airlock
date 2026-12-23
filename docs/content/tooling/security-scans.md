# Security scans

Two GitHub Actions workflows watch the repository for known problems. Neither one changes any file. They only report.

| Workflow | File | When it runs |
|---|---|---|
| `security` | `.github/workflows/security.yml` | Pull requests, pushes to `master`, daily at 05:17 UTC, by hand. |
| `collector-updates` | `.github/workflows/collector-updates.yml` | Every Monday at 06:43 UTC, and by hand. |

!!! note
    Neither workflow has run on GitHub yet, so what this page says about them comes from reading the files and
    from running the same tools on a laptop. Check the first runs.

!!! note
    In a public repository, GitHub pauses scheduled runs after 60 days without activity. "Daily" and "weekly" are
    goals, not promises.

## The `security` workflow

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

`.grype.yaml` lists findings that were looked at and accepted. Each entry has a reason and a date to look at it again.
Today there is one: `zod` 3.25.76 (`GHSA-mrhx-c7xc-m3w5`), which comes in through `puppeteer-core` and
`chromium-bidi`. Only zod 4.6.6 has the fix, and `chromium-bidi` asks for zod 3.x.

An accepted finding does not fail the run, but it still shows up in the report marked `(suppressed)`, so it is not
forgotten. On your computer, the same view is:

```sh
grype dir:. --only-fixed --show-suppressed
```

!!! note
    Whether the action's report shows the `(suppressed)` rows has not been checked on GitHub yet. Check the first
    run's summary.

## The `collector-updates` workflow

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

The Go builds use a pinned Go image: `docker.io/library/golang:1.26`, fixed by its digest in
`model-proxy/Containerfile` and `otel-collector/Containerfile`. The digest is the multi-architecture index, so one
line works on x86-64 and ARM. The comment above each pin says which Go release it holds and when it was checked.

To refresh it, follow the steps in the comment above the `GO_IMAGE` line in either file, and change both files in the
same commit. Then rebuild both images, and run the smoke test.

## Run the scans on your computer

```sh
syft dir:. -o spdx-json="${TMPDIR:-/tmp}/sbom.spdx.json"   # list the packages (kept out of the repository)
grype dir:. --only-fixed --show-suppressed                  # known vulnerabilities, accepted ones marked
trivy fs --scanners vuln,misconfig --severity HIGH,CRITICAL --ignore-unfixed .
trivy fs --scanners secret .
```

Install Syft, Grype and Trivy with your package manager. The results can differ a little from CI, because each
scanner updates its vulnerability list on its own schedule.
