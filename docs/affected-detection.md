[← Back to README](../README.md)

# Affected Detection

## What "affected" means

When you change code on a feature branch, the affected packages are those you directly changed plus every package that depends on them, transitively. If you change `libs/auth/` and `libs/billing/` depends on `auth` and `apps/api/` depends on `billing`, all three are affected.

## Viewing affected packages

```sh
rwm affected
```

## Running tasks on affected packages

```sh
rwm run spec --affected
```

This is the most useful command for feature branch CI. It combines affected detection with task execution — only affected packages are tested, in correct dependency order with full parallelism.

## How change detection works

By default, RWM considers all uncommitted work plus committed branch changes. It detects changes from four sources, combined:

1. **Committed changes** — `git diff --name-only <base>...HEAD`
2. **Staged changes** — `git diff --name-only --cached`
3. **Unstaged changes** — `git diff --name-only`
4. **Untracked files** — `git ls-files --others --exclude-standard` (new files that git does not ignore)

Changed files are mapped to packages by path prefix. This means `rwm affected` run locally will include your in-progress edits. Use `--committed` to only consider committed changes (ignoring staged, unstaged and untracked) — useful in CI:

```sh
rwm run spec --affected --committed
```

## Root-level changes

Changes to files outside any package directory are treated conservatively. Most inert root files are automatically ignored — the following patterns never trigger affected detection:


- `*.md`, `LICENSE*`, `CHANGELOG*`
- `.github/**`, `.vscode/**`, `.idea/**`, `*.code-workspace`
- `docs/**`, `.rwm/**`

Any other root-level change (like the root `Gemfile` or `Rakefile`) marks all packages as affected, since these files can influence the entire workspace.

This includes new untracked files. A scratch file at the root that git does not ignore marks every package as affected until it is committed, ignored, or matched by a pattern.

You can add custom patterns in `.rwm/affected_ignore` (one glob per line, `#` for comments).

## Base branch auto-detection

RWM detects the base branch by reading `git symbolic-ref refs/remotes/origin/HEAD`, falling back to checking for `main` or `master` locally. Override with:

```sh
rwm affected --base develop
rwm run spec --affected --base develop
```

If the base ref doesn't exist — whether passed with `--base` or auto-detected — RWM errors immediately instead of silently returning no affected packages. The same goes for a base it cannot diff against, such as a shallow clone with no merge base.

**On CI, pass `--base` explicitly.** A CI checkout is typically a detached HEAD with no local `main` and no `origin/HEAD`, so auto-detection has nothing to find. Use `--base origin/main` and fetch full history — see the [GitHub Actions example](running-tasks.md#github-actions).
