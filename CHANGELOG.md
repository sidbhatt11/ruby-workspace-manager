# Changelog

All notable changes to Ruby Workspace Manager are documented in this file.

## [Unreleased]

## [0.6.7] - 2026-12-13

### Fixed
- Exit code 130 for an interrupted command held only while tasks ran. Outside a task run, SIGTERM, SIGHUP or Ctrl+\\ (during bootstrap's `bundle install`, the task probes or graph building) killed RWM by the signal, so a CI job cancelled during `rwm bootstrap` exited 143, and the `bundle install` or probe it had started kept running. Those signals, and Ctrl+C, now exit 130 and send SIGTERM to bootstrap's `bundle install` and `rake bootstrap` and to the package probes, and without a terminal to what those started ([#62](https://github.com/sidbhatt11/ruby-workspace-manager/issues/62))
- Shell completions now work when set up as documented. Bash completion returned nothing unless the separate bash-completion package was loaded (not the case on a stock macOS bash); it now works without it. Zsh completion was never registered: `compinit` only picks up files named `_*`, and the script was `rwm.zsh`. It is now `completions/_rwm`; update the `fpath` line in your `.zshrc` to `grep completions/_rwm` ([#59](https://github.com/sidbhatt11/ruby-workspace-manager/issues/59))
- `rwm bootstrap` no longer signs `.overcommit.yml` for you. It used to run `overcommit --sign` after editing the file, and `overcommit --install` on every run, both of which approve the file as it stands, so a change a teammate made was approved without you seeing it, defeating Overcommit's check that you have reviewed hook changes. Bootstrap now runs `overcommit --install` only when Overcommit's hooks are not installed yet, and before adding its own hooks. When it changes the file it prints the `overcommit --sign` commands to run after you review it; Overcommit runs no hooks until then
- With Overcommit, rwm's hooks never ran: the `CustomScript` entries `rwm bootstrap` added to `.overcommit.yml` had no command, so Overcommit skipped them silently, and a push breaking the conventions went through. Bootstrap now adds a `RwmCheck` pre-push hook running `bundle exec rwm check` and a `RwmGraph` post-commit hook running `bundle exec rwm graph` when a commit adds, changes or deletes a Gemfile. Both its post-commit hooks, with and without Overcommit, now also notice a Gemfile change in a repository's first commit or in a merge commit finished after a conflict. The `CustomScript` entries and `.git-hooks/` scripts earlier versions created did nothing and can be deleted ([#58](https://github.com/sidbhatt11/ruby-workspace-manager/issues/58))
- `Rwm.require_libs` raised `NoMethodError` (undefined method `debug`) unless something had already loaded the whole gem, which is the case in development under `Bundler.require` but not in the setups it is documented for: no `Bundler.require`, a non-Rails app, or production without the development group. `rwm/rails` now loads what it uses ([#60](https://github.com/sidbhatt11/ruby-workspace-manager/issues/60))
- `rwm_lib` passed an absolute path to `gem ..., path:`, so each package's `Gemfile.lock` recorded one machine's path. A committed lockfile changed on every other checkout, and a frozen or deployment `bundle install` there failed. The path is now relative to the Gemfile (`../core`, or `../../libs/core` from an app). Lockfiles already committed with absolute paths change once, on the next `bundle install` ([#57](https://github.com/sidbhatt11/ruby-workspace-manager/issues/57))
- On Ruby 3.2, every package `rwm new` scaffolded failed `bundle install`, so `rwm bootstrap` failed right after `rwm new`: the gemspec's author and summary started with `TODO`, which RubyGems refuses and Ruby 3.2's Bundler checks. The author is now the name in `git config user.name` (or `Your name`), and the summary names the package ([#61](https://github.com/sidbhatt11/ruby-workspace-manager/issues/61))
- `rwm_lib` found the workspace root from the current directory instead of from the Gemfile. Running Bundler from outside the repository with `BUNDLE_GEMFILE` (cron, Docker, editor tooling) failed with `rwm: not inside a git repository`, and running it from inside another repository resolved `libs/` there. The root is now the repository that contains the Gemfile ([#48](https://github.com/sidbhatt11/ruby-workspace-manager/issues/48))
- Stopping a run no longer leaves task processes running. Ctrl+C or SIGTERM sent to `rwm` alone (CI cancellation, a timeout wrapper) used to orphan every running `rake` and anything it started, and SIGTERM killed RWM with no cleanup at all. Without a terminal, as in CI, each task now runs in its own process group, so what it started is stopped too; with one, tasks stay in RWM's group, so they can still prompt on the terminal (#63). On Ctrl+C, Ctrl+\\, a closed terminal (SIGHUP) or SIGTERM, RWM sends SIGTERM to every group, SIGKILL after 2 seconds to every group it signalled, and exits 130. Ctrl+Z pauses the tasks with RWM and SIGCONT resumes them ([#15](https://github.com/sidbhatt11/ruby-workspace-manager/issues/15))
- When RWM's output stopped being writable (a closed terminal, or `rwm run spec | head` after `head` exits), every task started afterwards failed with `Errno::EPIPE` or `Errno::EIO` before it ran, and RWM then exited 1 with `Error: Broken pipe` even if every task passed. RWM now stops printing, runs every task, and exits with the code the tasks earned ([#56](https://github.com/sidbhatt11/ruby-workspace-manager/issues/56))
- Task output is streamed: each line is printed as the task writes it, instead of every package's output appearing at once when it finished, including when output goes to a pipe such as a CI log ([#16](https://github.com/sidbhatt11/ruby-workspace-manager/issues/16))
- On Ruby 3.2 and 3.3, commands that write `.rwm/graph.json` (`list`, `run`, `check`, `affected`, `graph`, `bootstrap`, and others) could fail with ``undefined method `iso8601' for Time``. `Time#iso8601` is only part of core Ruby from 3.4, and rwm relied on something else having loaded the `time` library. Present since 0.2.0; it went unnoticed because every spec ran inside the test process, where `time` was already loaded
- Two packages with the same name (`libs/core` and `apps/core`) are now an error naming both paths. Everything keyed by package name kept only one of them, and not always the same one, so affected detection and the task cache could act on the wrong package ([#55](https://github.com/sidbhatt11/ruby-workspace-manager/issues/55))
- When `--affected` cannot compare against the base on CI, the error now says how to fix the setup: pass `--base origin/main` when only the remote-tracking branch exists, or set `fetch-depth: 0` when a shallow clone has no merge base. `docs/affected-detection.md` has a new "Affected detection in CI" section with the setup and the reason for each part ([#44](https://github.com/sidbhatt11/ruby-workspace-manager/issues/44))
- `rwm bootstrap` no longer rewrites `.overcommit.yml` and destroys its comments and layout. It now adds its two hooks by inserting lines; a hook it cannot add that way (a `CustomScript` you turned off, a flow-style section) is left for you, with a warning showing what to add. A file that is not valid YAML is left alone with a warning instead of crashing bootstrap ([#20](https://github.com/sidbhatt11/ruby-workspace-manager/issues/20))
- No rwm command can hang on `.rwm/graph.json` any more. Reads and writes took a blocking file lock with no timeout, so any process holding a lock on the file (another user on a shared host, or a stuck rwm process) made `run`, `list`, `info`, `check`, `affected`, `graph`, `bootstrap` and the pre-push hook wait forever. The file is now written to a temporary file and renamed into place, so readers always see a complete file and nothing waits ([#53](https://github.com/sidbhatt11/ruby-workspace-manager/issues/53))
- A task that exists and fails is always reported as failed. RWM used to decide "task not found" by matching rake's error text in stderr, so a failing task whose output mentioned a missing rake task (for example a nested `rake db:mygrate`) was reported as `skipped (no task)` with exit 0 and its output discarded. RWM now asks rake up front whether each package defines the task, resolving the name the way rake does (tasks, `file` tasks and `rule` matches), except that a name which is only an existing path does not count ([#8](https://github.com/sidbhatt11/ruby-workspace-manager/issues/8))
- A task that no package defines, usually a typo, now exits 1 with an error instead of 0 with "skipped (no task)" for every package ([#10](https://github.com/sidbhatt11/ruby-workspace-manager/issues/10))
- `rwm bootstrap` (and so `rwm init`) no longer fails in a repository whose existing root Rakefile has no `bootstrap` task. Its task check used `rake -T`, which exits 0 whether or not anything matches. A root Rakefile that rake cannot load still fails bootstrap with an error ([#14](https://github.com/sidbhatt11/ruby-workspace-manager/issues/14))
- The dependency-graph cache (`.rwm/graph.json`) now checks Gemfile contents, not modification times. A Gemfile that changed but was older than the cache (after a CI cache restore, `cp -p`, or clock skew) left stale edges in the graph, so `--affected` missed dependents and the task cache could report a stale hit. The cache also rebuilds when a package is added or removed. `graph.json` moves to format version 2, so existing caches are rebuilt once on first run ([#9](https://github.com/sidbhatt11/ruby-workspace-manager/issues/9))
- Under Bundler 4, `bundle exec rwm <task>` (and `bootstrap`) no longer overwrites the root `Gemfile.lock` with a package's resolution. Bundler 4 exports `BUNDLE_LOCKFILE` to child processes, so each package's `bundle exec rake` paired its own Gemfile with the root lockfile. `Rwm.bundle_env` now unsets the inherited value ([#43](https://github.com/sidbhatt11/ruby-workspace-manager/issues/43))
- `rwm affected` and `--affected` now count untracked files that git does not ignore. A brand-new file (a new failing spec, say) previously left its package unaffected ([#11](https://github.com/sidbhatt11/ruby-workspace-manager/issues/11))
- Affected detection maps files whose names contain non-ASCII or special characters to their package. git quoted those names, so they matched no package and every package was reported as affected
- A file moved from one package to another now marks both packages as affected. git's rename detection listed only the new path, so the package that lost the file was skipped under `--affected` ([#50](https://github.com/sidbhatt11/ruby-workspace-manager/issues/50))
- Under a C/POSIX locale (`LC_ALL=C`, common in CI containers), non-ASCII characters no longer crash rwm with `ArgumentError: invalid byte sequence in US-ASCII`. Previously a non-ASCII workspace path broke `list`, `info`, `graph` and `affected`, a non-ASCII file name broke the task cache, and a failing task whose output contained non-ASCII text was reported as an rwm error with its output discarded. git output is now read as UTF-8 regardless of locale ([#49](https://github.com/sidbhatt11/ruby-workspace-manager/issues/49))
- `rwm bootstrap` and `rwm run <task> --no-cache` no longer hang at full CPU when the workspace has a dependency cycle. A cycle among the packages being run is now reported as `Rwm::CycleError` before anything starts, naming only those cycles; it used to run everything outside the cycle first. A cycle elsewhere in the workspace no longer blocks a run that does not include it, with or without the task cache ([#51](https://github.com/sidbhatt11/ruby-workspace-manager/issues/51))
- The task scheduler no longer spins when every worker slot is busy and packages are still queued. It used a full core for the length of the run ([#12](https://github.com/sidbhatt11/ruby-workspace-manager/issues/12))
- `--concurrency 0` and negative values are rejected with an error instead of hanging. `TaskRunner.new(concurrency: 0)` raises `ArgumentError` ([#13](https://github.com/sidbhatt11/ruby-workspace-manager/issues/13))
- `rwm graph --dot` and `--mermaid` write only the graph to stdout; the "Graph saved" status line goes to stderr, so the output can be piped or redirected ([#17](https://github.com/sidbhatt11/ruby-workspace-manager/issues/17))
- Dependency cycles are reported as the cycle (`alpha → beta → alpha`) instead of TSort's message wrapped in arrays. One loop is listed per group of mutually dependent packages ([#18](https://github.com/sidbhatt11/ruby-workspace-manager/issues/18))
- Regenerating the `.code-workspace` file keeps every top-level key except `folders`. It used to keep four known keys and delete the rest ([#20](https://github.com/sidbhatt11/ruby-workspace-manager/issues/20))
- Regenerating the `.code-workspace` file no longer destroys it or its comments. A file with comments was parsed (newer json gems accept them) and rewritten without them; it is now left unchanged with a warning, since a rewrite would drop them. A file that is not a JSON object, or that rwm cannot parse, is also left unchanged with a warning instead of being overwritten with a near-empty file. Trailing commas, which VS Code accepts, are handled, and an empty file is filled in ([#20](https://github.com/sidbhatt11/ruby-workspace-manager/issues/20), [#52](https://github.com/sidbhatt11/ruby-workspace-manager/issues/52))
- The shallow-clone hint in the "could not compute changes against base" error is now a command that runs for any form of base ref (`git fetch --unshallow`) ([#44](https://github.com/sidbhatt11/ruby-workspace-manager/issues/44))

### Security
- The Bash and Zsh completion scripts now find the workspace root with `git rev-parse --show-toplevel`, as rwm itself does, instead of walking up to the first directory holding a `.git` folder, and offer only plain package directory names. The Bash script no longer passes package names through `compgen -W`. Upgrading the gem updates the scripts; nothing else is needed.

### Changed
- Because untracked files now count as changes, files that `rwm bootstrap` generates and git does not ignore (an uncommitted `Gemfile.lock`, for instance) mark their package as affected. An untracked file outside every package, such as a scratch file at the root, marks all packages as affected, like any other root-level change. Pass `--committed` in CI, or commit or ignore those files.
- `*.code-workspace` joins the built-in root patterns that affected detection ignores, alongside `.vscode/**`.
- Documentation corrected where it claimed more than the code does:
  - The GitHub Actions recipe in `docs/running-tasks.md` could not work (a `--depth=1` fetch has no merge base, and a detached CI checkout has no local `main`). It now uses `fetch-depth: 0` and `--affected --committed --base origin/main`, and shares `.rwm/cache` only instead of all of `.rwm` ([#44](https://github.com/sidbhatt11/ruby-workspace-manager/issues/44), [#45](https://github.com/sidbhatt11/ruby-workspace-manager/issues/45))
  - "Never false cache hits" is replaced by a list of what the cache hash does not cover: Ruby version, environment, files outside the package, unlocked gem versions ([#45](https://github.com/sidbhatt11/ruby-workspace-manager/issues/45))
  - The default output mode is described as per-package output printed on completion, not live streaming ([#16](https://github.com/sidbhatt11/ruby-workspace-manager/issues/16))
  - "Zero runtime dependencies" is now "no third-party dependencies", with the reason `tsort` appears in the gemspec ([#19](https://github.com/sidbhatt11/ruby-workspace-manager/issues/19))
  - `rwm_lib` finds the workspace root from the current directory, so it works inside the repository, not "regardless of where you run the command" ([#48](https://github.com/sidbhatt11/ruby-workspace-manager/issues/48))
  - `WORKFLOW.md`: coverage is gated, plans live in GitHub issues, and commit trailers stopped on 12 July 2026 ([#47](https://github.com/sidbhatt11/ruby-workspace-manager/issues/47))

### Added
- Distinct exit codes: 2 usage error, 3 dependency cycle, 4 package not found, 5 convention violation, 6 unusable base ref, 7 task defined in no package; 1 stays for task failures and other errors, 130 for Ctrl+C. The table is in `docs/command-reference.md` and is a compatibility promise from 1.0 ([#23](https://github.com/sidbhatt11/ruby-workspace-manager/issues/23))
- `DependencyGraph#cycles` — one cycle per group of mutually dependent packages, as an ordered list of names — and `CycleError.describe` for rendering one.
- The packaged gem now ships the `docs/` guides and `CHANGELOG.md` alongside the code. Vendored or offline copies carry the full documentation, and the README's relative links to `docs/*.md` resolve inside the installed gem instead of dangling.
- `documentation_uri` gem metadata — RubyGems.org now links directly to the guides.

## [0.6.6] - 2026-05-30

### Fixed
- `rwm affected` and `rwm <task> --affected` now raise `Rwm::InvalidBaseRefError` instead of silently reporting "nothing affected" and exiting 0 when they cannot compare against the base branch — a false-green that previously hit shallow CI clones, fork PRs, non-`main` default branches, and even the documented `git fetch origin main --depth=1` recipe (which leaves no local `main`). The resolved base ref is now validated whether it was auto-detected or passed via `--base`, and a failed base diff (`<base>...HEAD` — e.g. a shallow clone with no reachable merge-base) errors with a hint to fetch more history or pass a valid `--base`. Staged and unstaged working-tree diff failures stay non-fatal.

### Added
- Documentation (`docs/running-tasks.md`): the task cache content hash excludes the Ruby interpreter version, so after upgrading a root `.ruby-version` you should run `rwm cache clean` once for tasks to re-run under the new Ruby. A package-local `.ruby-version` is hashed like any other source file and invalidates automatically.

## [0.6.5] - 2026-05-06

> **Heads up — your task cache will be recomputed once on first run after upgrading.**
> 0.6.5 introduces a versioned salt on the content-hash scheme (`CACHE_HASH_VERSION`).
> Every entry already on disk under `.rwm/cache/` from 0.6.4 will be treated as a miss
> exactly once; the next run repopulates the cache with the new digest format and
> normal hit/miss behaviour resumes from then on. No manual `rm -rf .rwm/cache` is
> needed and no data is lost — the first post-upgrade `rwm run` will simply do as
> much work as it would on a fresh checkout. CI runners that persist `.rwm/cache/`
> across builds will see one slow run, then steady state.

### Fixed
- `TaskCache#content_hash` now iterates the dep graph in topological order with memoisation — deep dep chains no longer risk `SystemStackError` from the natural recursive formulation
- `TaskCache#content_hash` streams source files into the SHA-256 digest in 64 KiB chunks instead of loading each file whole — multi-MB fixtures or generated assets no longer balloon memory during cache computation

### Added
- Typed error classes: `Rwm::InvalidBaseRefError`, `Rwm::GemfileParseError`, `Rwm::CacheError` (all inherit from `Rwm::Error`). `AffectedDetector`, `GemfileParser` and `TaskCache` now raise these instead of generic `Rwm::Error` or untyped runtime errors. Existing rescues of `Rwm::Error` continue to catch them.
- `TaskCache::CACHE_HASH_VERSION` — salts the content hash so future hashing-scheme changes can invalidate old caches cleanly instead of producing wrong cache hits. (See notice above for the one-time effect on upgrade.)
- SECURITY.md "Trust boundary" section documenting that `Bundler::Dsl#eval_gemfile` executes arbitrary Ruby — RWM is for code you already trust; do not point it at untrusted Gemfiles or Rakefiles.

### Changed
- `DependencyGraph#to_json_data` takes `workspace_root:` as a keyword argument. The internal `@workspace_root` ivar (previously set as a side effect of `save`) is gone; `save` passes the root through. Calling `to_json_data(workspace_root: dir)` directly now produces correct paths without first calling `save`.

## [0.6.4] - 2026-04-05

### Fixed
- `cacheable_task` now supports Rake dependency syntax — `cacheable_task seed: :environment` works like `task` does ([#1](https://github.com/sidbhatt11/ruby-workspace-manager/issues/1))
- `cacheable_task` replaces existing task actions instead of stacking — no more double spec runs with rspec-rails ([#2](https://github.com/sidbhatt11/ruby-workspace-manager/issues/2))
- Default `rwm graph` output now correctly shows `lib/` prefix for libraries instead of `app/` for everything ([#3](https://github.com/sidbhatt11/ruby-workspace-manager/issues/3))
- Task runner and cache declaration discovery now set `BUNDLE_GEMFILE` to the package's own Gemfile, preventing the root bundle environment from leaking into child processes

### Added
- Multi-package targeting — `rwm run spec auth billing` and `rwm spec auth billing` run on exactly those packages
- Selective bootstrap — `rwm bootstrap auth billing` bootstraps named packages plus their transitive dependencies
- `DependencyGraph#transitive_dependencies` — returns all packages a given package transitively depends on
- `Rwm.bundle_env(dir)` helper for setting `BUNDLE_GEMFILE` when spawning child processes in package directories
- Mutual exclusion between `--affected` and explicit package names (errors if both given)

### Changed
- `cacheable_task` signature changed from `(name, output:)` to `(*args, **opts)` to support all Rake task definition patterns
- CLI help updated to show `[pkg...]` syntax for `run` and `bootstrap`
- README restructured — concise intro/pitch linking to 7 focused docs in `docs/`
- SECURITY.md rewritten with clearer versioning guidance
- WORKFLOW.md updated to reflect documentation split

## [0.6.3] - 2026-03-01

### Fixed
- Exit code always returned 0 even on failure — `bin/rwm` now propagates command return codes to the shell via `exit()`
- `rwm_lib` silently ignored non-existent libraries — now raises a clear error if `libs/<name>` doesn't exist
- `rwm affected --base <invalid-ref>` silently returned no affected packages — now raises `Rwm::Error` when the ref doesn't exist
- Task run summary now distinguishes "skipped (dep failed)" from "skipped (no task)" instead of combining them

### Added
- Subprocess-level tests for `bin/rwm` exit codes
- Default `rwm graph` output now lists each package with its dependencies (when no `--dot`/`--mermaid` flag is given)
- Documentation for Bundler lock contention during parallel bootstrap

## [0.6.2] - 2026-02-28

### Fixed
- Corrected "Rails and Zeitwerk" documentation — `Bundler.require` already auto-requires workspace libs (including transitive deps); manual `Rwm.require_libs` before `require "rails"` was never necessary for standard Rails apps
- Corrected inaccurate claim that Zeitwerk overrides `Kernel#require` — it uses `Module#autoload` and `const_missing`
- Created missing `lib/ruby_workspace_manager.rb` entry point so `Bundler.require` can auto-load the gem
- `Rwm.require_libs` is now idempotent — safe to call multiple times without double-loading
- Thread-safety: `TaskCache#content_hash` now uses a mutex to protect the memoization hash from concurrent access
- `DependencyGraph.load` now gracefully handles deleted or corrupt `graph.json` (catches `Errno::ENOENT` and `JSON::ParserError`) and falls back to rebuilding instead of crashing
- `DependencyGraph.load` now skips stale edges referencing packages that no longer exist in the workspace, instead of creating ghost entries in the graph
- `TaskRunner` now suppresses `IOError` noise when threads are killed during Ctrl+C — previously printed confusing `stream closed in another thread` messages to stderr

### Added
- `Rwm.workspace_root` — module-level accessor, cached during Gemfile evaluation
- `Rwm.lib_path(name)` — returns the load path for a workspace lib (e.g. for `config.autoload_paths` in Rails)
- `Rwm.libs_required?` — predicate to check if workspace libs have been loaded
- Comprehensive Rails guide in README covering traditional vs Zeitwerk-compatible lib structure, the practical extraction workflow, and trade-offs for each approach

## [0.6.1] - 2026-02-20

### Changed
- Lowered Ruby version floor from 3.4 to 3.2 — no code changes needed, CI passes on 3.2, 3.3, 3.4, and 4.0
- CI now tests against Ruby 3.2, 3.3, 3.4, and 4.0

## [0.6.0] - 2026-02-20

### Added
- `--test` option for `rwm new` — choose between `rspec` (default), `minitest`, or `none` for scaffolded test infrastructure
- Parallel cache declaration discovery — preloads task declarations across packages using threads for faster `rwm run` startup
- File locking on `.rwm/graph.json` — shared locks for reads, exclusive locks for writes, safe for concurrent `rwm` processes
- Custom affected ignore patterns via `.rwm/affected_ignore` — one glob per line, merged with built-in defaults
- Built-in ignore patterns for affected detection — `*.md`, `LICENSE*`, `CHANGELOG*`, `.github/**`, `.vscode/**`, `.idea/**`, `docs/**`, `.rwm/**` no longer trigger full workspace runs

### Changed
- `rwm init` now detects the git root via `git rev-parse --show-toplevel` instead of using the current directory — works correctly from subdirectories
- `execution_levels` uses `Set` instead of `Array` for O(V+E) performance instead of O(V^3)
- CLI flags (`--no-cache`, `--affected`, etc.) now work in any position — `rwm run spec --no-cache` and `rwm --no-cache run spec` are both valid
- Root Gemfile template from `rwm init` now includes `rake` for consistency with package Gemfiles
- Consolidated README and GUIDE into a single comprehensive README
- Security policy updated: only latest release supported until 1.0

### Fixed
- CLI now catches `Interrupt` (exit 130) and unexpected `StandardError` (friendly message, backtrace in verbose mode) instead of printing raw backtraces
- `NO_TASK_PATTERN` broadened to handle case variations and locale differences in Rake's "task not found" message
- `Rwm.resolved_libs` no longer leaks duplicate entries from `scan_transitive_deps` sandbox
- Thread deadlock in DAG scheduler — replaced `Result` boolean fields with status enum

## [0.5.0] - 2026-02-15

### Added
- Transitive dependency resolution in `rwm_lib` — declaring `rwm_lib "auth"` now automatically adds auth's workspace dependencies (e.g. `core`) to the bundle
- `Rwm.require_libs` helper (`require "rwm/rails"`) — one-liner for Rails `config/application.rb` that requires all workspace libs before Zeitwerk loads

## [0.4.0] - 2026-02-15

### Added
- `rwm run` summary line after task execution showing passed/failed/skipped counts (e.g. `3 package(s): 2 passed, 1 skipped.`)
- Verbose debug output lists individual package names for passed and skipped categories
- Shell completions for Bash and Zsh (`completions/rwm.bash`, `completions/rwm.zsh`)
- `--dry-run` flag for `rwm run` to preview which packages would be executed
- `--base REF` flag for `rwm run --affected` and `rwm affected` to override the auto-detected base branch
- `--verbose` flag and `RWM_DEBUG=1` env var for debug logging across all subsystems
- `rwm cache clean [pkg]` command to clear cached task results
- Ctrl+C signal trapping in the DAG scheduler with clean thread teardown
- Command-level integration tests for all command files (list, info, check, graph, new, cache, affected, run, init)

### Changed
- Any unrecognized command is now treated as a task name: `rwm test` = `rwm run test`, `rwm lint` = `rwm run lint` (replaces fixed `test`/`spec`/`build` shortcuts)
- App scaffolding (`rwm new app`) now uses `app/` instead of `lib/` for source code, with `require_paths = ["app"]` in the generated gemspec
- Task cache now uses `git ls-files` for source file discovery instead of directory globbing, automatically respecting `.gitignore`
- Task runner now uses try-and-handle approach: runs all packages with a Rakefile and gracefully skips those missing the requested task, instead of pre-checking with `rake -P`
- Removed dead code: `Package#rake_tasks`, `Package#has_rake_task?`, `Package#gemspec_path`, `Package#to_s`, `Workspace#libs_dir`, `Workspace#apps_dir`, `DependencyGraph.load_from_file`

### Fixed
- `CycleError` raised with wrong argument format from `topological_order` and `execution_levels`, causing `NoMethodError` on cyclic dependency graphs
- Race condition in DAG scheduler where `pending.empty?` was checked outside the mutex
- `gem build` warning about duplicate `homepage_uri` / `source_code_uri` metadata

## [0.3.0] - 2025-05-01

### Added
- Startup checks for required tools (`git`, `bundle`) with clear error messages
- Specs for error paths and edge cases across the codebase
- SECURITY.md with supported versions and vulnerability reporting instructions

### Changed
- All backtick shell commands replaced with `Open3.capture3` for safety and proper error handling
- CodeQL action upgraded from v3 to v4

### Fixed
- Silent cache corruption when a dependency package is missing from the workspace

## [0.2.0] - 2025-04-01

### Added
- DAG-based parallel scheduler replacing level-based execution
- Opt-in task caching with content hashing and transitive invalidation
- Gemfile DSL (`rwm_lib`) and Rake DSL (`cacheable_task`) for workspace conventions
- Affected package detection with `rwm affected` and `rwm run --affected`
- `--committed` flag to limit affected detection to committed changes only
- `--buffered` flag for per-package output buffering
- Single-package runs: `rwm test <name>`
- Graph visualization: `rwm graph --dot` and `rwm graph --mermaid`
- VSCode `.code-workspace` file generation
- Overcommit integration and plain git hooks fallback
- Auto-loading cached dependency graph with staleness detection
- Comprehensive usage guide (consolidated into README in v0.6.0)
- CI pipeline with security scanning (bundler-audit, CodeQL)

### Changed
- Gem renamed from `rwm` to `ruby_workspace_manager`
- Target Ruby version set to 3.4+
- Scaffolded packages include rake and rspec as dev dependencies

### Fixed
- `has_rake_task?` now uses `rake -P` instead of nonexistent `--task-check` flag
- Missing `require "fileutils"` in `DependencyGraph#save`
- Various documentation inconsistencies

## [0.1.0] - 2025-03-01

### Added
- Initial release
- Core workspace detection using git root
- Package discovery in `libs/` and `apps/` directories
- Dependency graph built from Gemfile path references
- Convention checker for structural validation
- CLI with `init`, `bootstrap`, `new`, `info`, `graph`, `check`, `list`, and `run` commands
- Task shortcuts: `rwm test`, `rwm spec`, `rwm build`

[Unreleased]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.7...HEAD
[0.6.7]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.6...v0.6.7
[0.6.6]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.5...v0.6.6
[0.6.5]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.4...v0.6.5
[0.6.4]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.3...v0.6.4
[0.6.3]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.2...v0.6.3
[0.6.2]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/sidbhatt11/ruby-workspace-manager/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/sidbhatt11/ruby-workspace-manager/releases/tag/v0.1.0
