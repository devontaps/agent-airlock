# Spell check

Everything here is written for beginners, so a typo counts as a bug. The project uses
[typos](https://github.com/crate-ci/typos), a fast spell checker made for source code and prose.

## Running it

From the repository root:

```sh
typos                   # list every finding
typos --write-changes   # fix the unambiguous ones; review the result with git diff
```

No output and exit code `0` means no problems. The [smoke test](smoke-test.md) runs it too, so a typo fails the smoke
test.

## What it can and cannot do

typos holds a list of **known misspellings**. It is not a dictionary, so it never flags a word it has not seen
misspelled before. A clean run means "no known typos", not "every word is valid".

## Configuration

`_typos.toml` at the repository root holds the settings:

| Setting | What it does |
|---|---|
| `locale = "en-us"` | One English spelling for the whole repository, American (`color`, `license`, `summarize`). Remove the line to allow British spelling as well. |
| `ignore-hidden = false` | Also checks hidden files such as `.gitignore`, `.containerignore` and `.vscode/`. They are skipped by default. |
| `extend-exclude` | Paths that are not prose or not ours: `.git`, `bun.lock`, `package.json` and `node_modules`. |
| `[default.extend-words]` | Correct words that typos flags by mistake. Today it holds `alikes`, from "look-alikes". |

If typos flags a word that is correct (a tool name, or a real word it does not know), add it under
`[default.extend-words]`. **Never add a real typo just to quiet the tool**; read the finding first.

## Installing it

| Where | How |
|---|---|
| NixOS | Add `typos` to `environment.systemPackages` in your configuration. |
| macOS | Install it with Homebrew: `brew install typos-cli`. |
| Windows | Use WSL2, then follow the Linux instructions inside it (for example the installation guide below). |
| Elsewhere | See the [typos installation guide](https://github.com/crate-ci/typos#install). |

In VS Code or VSCodium, `.vscode/extensions.json` recommends the Code Spell Checker extension
(`streetsidesoftware.code-spell-checker`), which underlines mistakes as you type. It has its own dictionary and
settings, separate from `_typos.toml`.
