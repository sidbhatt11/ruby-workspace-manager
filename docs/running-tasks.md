[← Back to README](../README.md)

# Running Tasks

## Basic usage

```sh
rwm run <task>              # run in all packages
rwm run <task> auth         # run in one package
rwm run <task> auth billing # run in specific packages
rwm spec                    # shortcut for `rwm run spec`
rwm lint auth               # shortcut for `rwm run lint auth`
```

Any command that isn't a built-in subcommand is treated as a task name and forwarded to `rwm run`.

RWM runs `bundle exec rake <task>` in each package directory that has a Rakefile. Before running, it loads each package's Rakefile and asks rake whether it can resolve the task name: a defined task (with or without a `desc`), a `file` task, or a match for a `rule` all count. Packages that don't define it are skipped. A name that is only an existing file or directory, such as the `spec/` folder in a package with no `spec` task, does not count; plain `rake spec` would quietly succeed there without running anything. A task that exists and fails is always reported as failed.

If no package in the workspace defines the task, which is usually a typo such as `rwm specc`, RWM prints an error and exits 7. If the task exists only in packages outside the ones you selected (with `--affected` or by name), there is nothing to run and RWM exits 0.

## Parallel execution

RWM uses a DAG scheduler with a thread pool. Each package starts executing the instant all of its dependencies have completed. If A and B are independent, they run simultaneously. If C depends on A, C starts as soon as A finishes — it does not wait for B.

The default concurrency is `Etc.nprocessors` (number of CPU cores). Override with:

```sh
rwm run spec --concurrency 4
```

## Output modes

**Streaming (default)** — Each line is printed as soon as the task writes it, prefixed with the package name, so lines from packages running in parallel interleave. A program that buffers its output when it is not writing to a terminal may still deliver lines in batches; that is the program's choice, not RWM's.

With two packages:

```
[auth] 5 examples, 0 failures
[billing] 3 examples, 0 failures
```

**Buffered** — Each package's output is collected and printed as one labelled block (`==> [name]`) when that package finishes, and failed packages have their output sent to stderr:

```sh
rwm run spec --buffered
```

## Stopping a run

Ctrl+C, Ctrl+\\, closing the terminal, or SIGTERM sent to the `rwm` process (as CI systems do when a job is cancelled) stops the run. RWM sends SIGTERM to every running task, including the processes those tasks started; any still running after 2 seconds get SIGKILL. No new packages start, and RWM exits 130.

Ctrl+Z pauses the running tasks along with RWM, and `fg` (or SIGCONT) resumes them together.

A signal that was ignored when RWM started stays ignored, so `nohup rwm run spec &` keeps running after you log out.

In a terminal, tasks share RWM's process group, so they can prompt (an ssh passphrase, a password) and the terminal's own signals (Ctrl+C, Ctrl+\\, Ctrl+Z, closing the terminal) reach them and everything they started directly. A signal sent to RWM alone from elsewhere (`kill` from another shell) is passed on to each task but not to what the task started, and the SIGKILL after 2 seconds goes to the task only. Without a terminal, as in CI, each task runs in a process group of its own, and RWM passes signals to the whole group, so what a task started is stopped too. Outside a task run, interrupting RWM (during bootstrap's `bundle install` or `rake bootstrap`, or while it probes packages) sends those processes SIGTERM and exits 130. Without a terminal, as in CI, the processes they started get it too. They get no SIGKILL afterwards, so one that ignores SIGTERM keeps running. Without a terminal those processes also sit in process groups of their own, so a SIGKILL sent to RWM's whole process group (as `timeout -k` does) does not reach them; GitHub Actions stops the whole process tree when a job is cancelled.

## Failure handling

When a package fails, its transitive dependents are immediately skipped. Unrelated packages continue running. The exit code is 0 if all packages pass, 1 if any fail.

The summary distinguishes between skip reasons:

```
5 package(s): 2 passed, 1 failed, 1 skipped (dep failed), 1 skipped (no task).
```

- **skipped (dep failed)** — a dependency failed, so this package was not attempted
- **skipped (no task)** — the package's Rakefile doesn't define the requested task

## Task caching

### Why caching matters

In a monorepo with many packages, most runs touch only a few. Without caching, `rwm spec` re-runs everything even if nothing changed. Task caching skips packages whose inputs are unchanged.

### Content-hash caching

RWM's cache is inspired by [DJB's redo](https://cr.yp.to/redo.html). The core insight: **use content hashes, not timestamps, to decide what needs rebuilding.** Timestamps are fragile — `git checkout` changes them, rebasing rewrites them. Content hashes are deterministic: if the bytes haven't changed, the result is still valid.

For each (package, task) pair, RWM:

1. **Computes a content hash** — SHA256 of all source files in the package (sorted by path), plus the content hashes of all dependency packages.
2. **Compares with stored hash** — If the hash matches the last successful run and declared outputs exist, the task is skipped.
3. **Stores on success** — After a successful run, the hash is saved to `.rwm/cache/<package>-<task>`.

Source files are discovered via `git ls-files` (tracked + untracked-but-not-ignored), so anything in `.gitignore` is excluded from the hash.

> **The Ruby version is not part of the hash.** The cache key is built from the files git sees in the package (tracked, plus untracked files that are not ignored) plus the workspace dependency graph — not the Ruby interpreter. If you upgrade Ruby (for example, bumping a root `.ruby-version` from `3.3` to `3.4`), existing cache entries still match and tasks are skipped even though they have never run under the new Ruby. **After a Ruby upgrade, clear the cache once so everything re-runs:** `rwm cache clean` (or pass `--no-cache` for that run). A *package-local* `.ruby-version` is the exception — it lives inside the package directory, so it is hashed like any other source file and changing it invalidates that package automatically.

### Transitive invalidation

A package's content hash includes the content hashes of its dependencies, recursively:

```
hash(auth)    = SHA256(auth's files)
hash(billing) = SHA256(billing's files + hash(auth))
hash(api)     = SHA256(api's files + hash(billing) + hash(auth))
```

Change a single file in `auth` and the hashes of `billing` and `api` change automatically. No explicit invalidation logic needed.

### Where the cache is coarser than redo

True redo tracks exactly which files a build step read during execution. RWM hashes every file git sees in the package directory (tracked or untracked, minus anything ignored). This means editing a README invalidates the spec cache even though RSpec never reads it.

This is a deliberate tradeoff. File-level read tracking would require filesystem interception (`strace`, `dtrace`, FUSE), which contradicts the no-third-party-dependencies philosophy. Package-level hashing gives false invalidations (unnecessary re-runs). In exchange it does not miss a change to any git-visible file in the package or in its workspace dependencies, as long as the dependency graph is current (see [caching and staleness](getting-started.md#caching-and-staleness)).

What the hash does **not** cover:

- the Ruby version (see the note above)
- environment variables
- files outside the package, such as the root `Gemfile`
- installed gem versions, when a package's `Gemfile.lock` is gitignored

If a task's result depends on one of those, a change there does not invalidate the cache. Use `--no-cache` for that run, or `rwm cache clean`.

### Declaring cacheable tasks

Tasks are only cached if declared with `cacheable_task` in the Rakefile. This requires `rwm/rake`, which is already included in scaffolded Rakefiles:

```ruby
# libs/auth/Rakefile
require "rwm/rake"

cacheable_task :spec do
  sh "bundle exec rspec"
end

cacheable_task :build, output: "pkg/*.gem" do
  sh "gem build *.gemspec"
end
```

`cacheable_task` creates a normal Rake task — it works like `task` when run directly. The caching metadata is only used when RWM orchestrates the run.

The optional `output:` parameter declares a glob for expected output files. If declared outputs don't exist, the cache is invalid even if the input hash matches.

Tasks declared with plain `task` always run unconditionally.

### Bypassing and clearing the cache

Skip caching for a single run:

```sh
rwm run spec --no-cache
```

Clear stored cache entries entirely:

```sh
rwm cache clean          # clear all cached results
rwm cache clean auth     # clear cache for one package
```

### Sharing the cache

The `.rwm/` directory is gitignored by design — committing it would create constant merge conflicts as the cache and graph change with every task run. Instead, treat your main branch CI as the single source of truth and distribute the cache from there.

Cache entries (the files in `.rwm/cache/`) are content hashes with no absolute paths or machine-specific data, so they are portable across machines. A stale entry does not match the current hash and the task re-runs.

Share `.rwm/cache/` only, not the whole `.rwm/` directory. `.rwm/graph.json` is cheap to rebuild and is rebuilt automatically whenever it does not match the workspace's Gemfiles, so there is nothing to gain from sharing it.

**The pattern:**

1. Main branch CI runs the full test suite, producing a complete `.rwm/cache/`.
2. Feature branch CI restores main's cache, then runs only `--affected` packages.
3. Developer machines download the cache during `rwm bootstrap`, so new branches start pre-warmed.

The result: feature branch CI and local development only run what actually changed.

#### GitHub Actions

```yaml
name: CI

on:
  push:
    branches: [main]
  pull_request:

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0  # affected detection needs the merge base with main

      - name: Set up Ruby
        uses: ruby/setup-ruby@v1
        with:
          ruby-version: "3.4"
          bundler-cache: true

      - name: Restore RWM cache
        uses: actions/cache@v4
        with:
          path: .rwm/cache
          key: rwm-${{ runner.os }}-${{ github.sha }}
          restore-keys: rwm-${{ runner.os }}-

      - name: Bootstrap
        run: bundle exec rwm bootstrap

      - name: Run specs
        run: |
          if [ "${{ github.ref }}" = "refs/heads/main" ]; then
            bundle exec rwm run spec
          else
            bundle exec rwm run spec --affected --committed --base origin/main
          fi

      # Make cache available for local dev bootstrap
      - name: Upload RWM cache
        if: github.ref == 'refs/heads/main'
        uses: actions/upload-artifact@v4
        with:
          name: rwm-cache
          path: .rwm/cache/
          include-hidden-files: true  # .rwm is a dot-directory; skipped by default
          retention-days: 30
```

Key points (the reasons are in [Affected detection in CI](affected-detection.md#affected-detection-in-ci)):

- **`fetch-depth: 0`** — Affected detection runs `git diff origin/main...HEAD`, which needs the merge base between the two. The default single-commit checkout has no merge base, and neither does a `--depth=1` fetch of `main`; RWM exits with an error in both cases rather than report nothing affected.
- **`--base origin/main`** — A CI checkout is a detached HEAD with no local `main` branch, so the base cannot be auto-detected. Name the remote-tracking ref explicitly.
- **`--committed`** — Compare commits only. Without it, files that bootstrap generates and git does not ignore (an uncommitted `Gemfile.lock`, for instance) count as changes.
- **`actions/cache`** — Caches created on the default branch are accessible to all feature branches. The `restore-keys` prefix picks up the most recent main cache automatically.
- **Main runs everything**, populating a complete cache. Feature branches run only `--affected` and skip anything already cached from main.
- **`upload-artifact`** on main makes the cache downloadable for local dev bootstrap (see below).

#### Local developer cache (optional)

Add a cache download step to your root Rakefile so `rwm bootstrap` warms the local cache automatically:

```ruby
# Rakefile
task :bootstrap do
  restore_rwm_cache
end

def restore_rwm_cache
  return if File.directory?(".rwm/cache")
  return unless system("which gh > /dev/null 2>&1")

  puts "Downloading RWM cache from CI..."
  run_id = `gh run list --branch main --status success --workflow ci.yml --limit 1 --json databaseId --jq '.[0].databaseId'`.strip
  if run_id.empty?
    puts "No CI cache found. Skipping."
    return
  end

  system("gh", "run", "download", run_id, "--name", "rwm-cache", "--dir", ".rwm/cache")
  puts File.directory?(".rwm/cache") ? "Cache restored." : "Cache download failed. Continuing without cache."
end
```

The example above uses the [GitHub CLI](https://cli.github.com/) (`gh`) to download artifacts — your setup may look different depending on your CI provider or storage backend (S3, GCS, etc.). The idea is the same: download the `.rwm/cache/` directory from a known location during bootstrap.

After cloning and running `rwm bootstrap`, developers have a warm cache. Creating a feature branch from main and running `rwm run spec --affected` skips unchanged packages immediately.
