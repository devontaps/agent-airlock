# VS Code tasks

`.vscode/tasks.json` has four tasks that start, open and stop the docs site from inside VS Code. They run the same
commands as [Viewing the docs](viewing.md), so you don't have to type them.

## Run a task

1. Open the Command Palette: `Cmd+Shift+P` on macOS, `Ctrl+Shift+P` on Linux.
2. Choose `Tasks: Run Task`.
3. Pick one of the tasks below.

Each task opens in its own terminal panel, so you can read its output.

## The tasks

| Task | What it does |
|---|---|
| `Docs: start and open` | Builds and starts the docs container, waits for the site, then opens it in your browser. |
| `Docs: start` | Builds and starts the container in the background. |
| `Docs: open` | Waits for the site (up to 60 seconds), then opens it in your browser. |
| `Docs: stop` | Stops the container and removes it and its network. |

`Docs: start and open` is the two tasks `Docs: start` and `Docs: open`, run one after the other. Run `Docs: open`
on its own when the container is already running and you only want the page.

What they run underneath:

| Task | Command |
|---|---|
| `Docs: start` | `podman-compose -f docs/compose.yaml up --build -d` |
| `Docs: open` | `bash scripts/docs-open.sh` |
| `Docs: stop` | `podman-compose -f docs/compose.yaml down` |

The site is at <http://127.0.0.1:8080/>. `scripts/docs-open.sh` checks `/healthz` once a second until the container
answers, so the browser never opens on a "can't connect" page.

## What you need

- [Podman](../tooling/podman.md) with `podman-compose`.
- `curl`, which macOS has and most Linux systems have.
- On Linux, `xdg-open` to open the browser. macOS uses `open`. Without `xdg-open`, the task prints the address and
  then fails, and you open the address yourself.

Native Windows isn't supported. Use WSL2, as for the rest of the project.

## Use another port

The tasks read `DOCS_PORT` from the environment VS Code was started in, like the compose file does. To use port 8081,
start VS Code from a terminal that has it set:

```sh
DOCS_PORT=8081 code .
```

!!! note
    A task can't see a variable you set after VS Code started. If a change doesn't take effect, quit VS Code
    completely and start it again.

## If something goes wrong

- **`podman-compose` is not found.** Install it (`brew install podman-compose` on macOS, or your distribution's
  package on Linux), then run the task again.
- **`the docs site did not answer at ... within 60 seconds`.** The container didn't start. Run
  `podman-compose -f docs/compose.yaml logs` to see why.
- **The build stops at the `mermaid` stage.** `docs/bun.lock` is missing from your checkout. Create it
  with the command in [Viewing the docs](viewing.md#create-or-update-the-lockfile).
- **`rootlessport conflict with ID 1`.** The compose file publishes only `127.0.0.1` because of this. See
  [Podman](../tooling/podman.md#localhost-and-ipv6).
- **`address already in use`.** Something else uses the port (8080 unless you set
  `DOCS_PORT`). Stop it, or use another port as above.

## How the tasks are built

The tasks are plain VS Code shell tasks. The two `Docs: start` and `Docs: open` tasks do the work, and
`Docs: start and open` only lists them with `dependsOn` and `dependsOrder: sequence`. To add a task, copy one of the
entries in `.vscode/tasks.json`, give it a new `label` and `command`, and it shows up in the same list. Keep the long
logic in a script under `scripts/`, as `docs-open.sh` does, so it stays readable and works in any shell.
