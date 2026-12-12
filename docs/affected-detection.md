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

Auto-detection is for local work. On CI it usually has nothing to find; see the next section.

## Affected detection in CI

A CI checkout is not like a developer's clone, and RWM will not guess around the difference: if it cannot compare against the base branch, it stops with an error instead of reporting nothing affected. Set up these three things.

1. **Fetch full history.** Affected detection compares your branch with the base from their merge base (`git diff <base>...HEAD`). CI checkouts normally fetch a single commit, which shares no history with anything. With GitHub's `actions/checkout`, set `fetch-depth: 0`. Fetching just the tip of the base branch as well (`git fetch origin main --depth=1`) is not enough: the two tips still have no merge base.
2. **Name the base as a remote-tracking ref.** A CI checkout is a detached HEAD with no local `main`, and usually no `origin/HEAD`, so there is nothing to auto-detect. Pass `--base origin/main`, or your default branch.
3. **Compare commits only.** Pass `--committed`, so that files `rwm bootstrap` generates and git does not ignore (an uncommitted `Gemfile.lock`, for instance) do not count as changes.

On GitHub Actions:

```yaml
- uses: actions/checkout@v4
  with:
    fetch-depth: 0

- name: Bootstrap
  run: bundle exec rwm bootstrap

- name: Run specs on affected packages
  run: bundle exec rwm run spec --affected --committed --base origin/main
```

On other CI systems the requirements are the same: clone with enough history for the merge base to be present (your CI's clone-depth setting, or `git fetch --unshallow` after checkout), make sure `origin/main` exists, and pass the same flags.

Run the full suite on the base branch itself: there, `--affected` compares the branch with itself and finds nothing. [Running Tasks](running-tasks.md#github-actions) has a complete workflow that does this and also shares the task cache.

If the setup is incomplete, the error says which part is missing:

| Error mentions | Missing |
|---|---|
| `Base ref 'main' does not exist, but 'origin/main' does` | step 2: pass `--base origin/main` |
| `no merge base`, `fetch-depth: 0` | step 1: fetch full history |
