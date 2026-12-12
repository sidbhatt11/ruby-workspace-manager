[← Back to README](../README.md)

# Command Reference

## Commands

| Command | Description |
|---------|-------------|
| `rwm init [--vscode]` | Initialize a workspace. Creates dirs, Gemfile, Rakefile, .gitignore. Runs bootstrap. Idempotent. |
| `rwm bootstrap [pkg...]` | Install deps, build graph, install hooks, run bootstrap tasks. Scopes to named packages if given. Idempotent. |
| `rwm new <app\|lib> <name> [--test=FW]` | Scaffold a new package. `--test`: `rspec` (default), `minitest`, `none`. |
| `rwm info <name>` | Show package details: type, path, deps, dependents. |
| `rwm graph [--dot\|--mermaid]` | Rebuild dependency graph. Optionally output DOT or Mermaid. |
| `rwm check` | Validate conventions. Exit 0 on pass, 5 on a violation. |
| `rwm list` | List all packages. |
| `rwm run <task> [pkg...]` | Run a Rake task across packages. All if none given. |
| `rwm <task> [pkg...]` | Task shortcut: `rwm spec` = `rwm run spec`. |
| `rwm affected [--committed] [--base REF]` | Show affected packages. |
| `rwm cache clean [pkg]` | Clear cached task results. |
| `rwm help` | Show available commands. |
| `rwm version` | Show version. |

## Exit codes

Scripts and CI can tell failures apart by exit code. From 1.0 these codes are part of RWM's compatibility promise and will not change.

| Code | Meaning |
|------|---------|
| `0` | Success, including "nothing to run" (no affected packages, everything cached) |
| `1` | A task failed in at least one package, or an error not listed below |
| `2` | Usage error: unknown flag, missing or invalid argument |
| `3` | Dependency cycle among the packages to run |
| `4` | A package named on the command line does not exist |
| `5` | Convention violation: `rwm check` found one, or two packages share a name |
| `6` | The base ref for affected detection cannot be used (missing, or no merge base) |
| `7` | No package in the workspace defines the requested task |
| `130` | Interrupted: Ctrl+C, or, while tasks are running, Ctrl+\\, a closed terminal or SIGTERM ([#62](https://github.com/sidbhatt11/ruby-workspace-manager/issues/62)) |

If RWM's output stops being writable (`rwm run spec | head` once `head` exits, or a closed terminal), RWM stops printing, finishes the command, and exits with the code above for what actually happened: `0` if every task passed. If writing to stdout fails for any other reason (a full disk, for example), RWM still finishes the command, says so on stderr, and exits `1` instead of `0`, since part of its output is missing. A failure writing to stderr never changes the exit code or adds anything to stdout.

## `rwm run` flags

| Flag | Description |
|------|-------------|
| `--affected` | Only run on packages affected by current changes. |
| `--committed` | With `--affected`, only consider committed changes. |
| `--base REF` | With `--affected`, compare against REF instead of auto-detected base. |
| `--dry-run` | Show what would run without executing. |
| `--no-cache` | Bypass task caching. Force all tasks to run. |
| `--buffered` | Buffer output per-package and print on completion. |
| `--concurrency N` | Limit parallel workers. Default: number of CPU cores. |

## VSCode integration

```sh
rwm init --vscode
```

Generates a `.code-workspace` file that configures VSCode's multi-root workspace feature. Each package becomes a separate root folder in the sidebar. After initial creation, `rwm bootstrap` and `rwm new` keep the folder list updated automatically. RWM rewrites only the `folders` list; every other top-level key in the file is left as it was. Trailing commas are fine. If the file has comments, RWM leaves it unchanged and prints a warning, because rewriting it would drop them; update the folder list by hand or remove the comments. A file RWM cannot parse is also left unchanged with a warning.

## Shell completions

RWM ships with completion scripts for Bash and Zsh that provide command, flag, and package name completion.

### Bash

Add to `.bashrc` or `.bash_profile`:

```bash
source "$(gem contents ruby_workspace_manager | grep rwm.bash)"
```

### Zsh

Add to `.zshrc` (before `compinit`):

```zsh
fpath=($(gem contents ruby_workspace_manager | grep completions/_rwm | xargs dirname) $fpath)
autoload -Uz compinit && compinit
```

Both scripts find the workspace with `git rev-parse --show-toplevel`, the same way rwm does, and discover package names by scanning `libs/` and `apps/`, so tab completion always reflects your current workspace. Only plain directory names (letters, digits, `.`, `_` and `-`, not starting with `.` or `-`) are offered.
