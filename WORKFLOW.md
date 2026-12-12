# AI-Assisted Development Workflow

This document describes how this project is developed using AI-assisted pair programming (Claude Code). It serves as a reference for maintainers, contributors, reviewers, and auditors who want to understand the process.

## Philosophy

The human is the architect. The AI is the builder. The human decides *what* to build and *why*. The AI handles *how* — writing code, running tests, managing git — but every meaningful decision is made or approved by the human.

AI-generated code is held to the same standard as human-written code. It goes through the same tests, the same review, and the same CI pipeline. See [How to read the commit history](#how-to-read-the-commit-history) for how AI contributions show up in the log.

## Roles

**Human (maintainer):**
- Sets direction, priorities, and constraints
- Reviews all code and documentation changes
- Makes architectural decisions (these are non-negotiable once made)
- Catches inconsistencies, unclear wording, and edge cases
- Approves releases

**AI (Claude Code):**
- Writes implementation code and tests
- Runs the test suite and fixes failures
- Manages git operations (commits, tags, pushes)
- Drafts documentation and changelogs
- Proofreads and identifies issues
- Provides technical analysis and trade-off assessments

## Workflow stages

### 1. Planning

Large changes start with a plan. The process varies by scope:

**Small changes** (typos, one-line fixes, doc tweaks): No plan needed. The human describes the change, the AI implements it directly.

**Medium changes** (new flag, bug fix, refactor): Brief discussion. The human describes the goal, the AI may ask clarifying questions or propose an approach, then implements.

**Large changes** (new commands, architectural changes, multi-file refactors): A written plan is created first, either in Claude Code's plan mode or as a GitHub issue. The plan includes:
- What files will be changed and how
- What tests will be added
- What the verification steps are

The plan is reviewed and approved by the human before implementation begins. Plan-mode plans are temporary and are not kept. Issues are closed when the work lands.

**Feature exploration** (future work, not yet committed to): Ideas are filed as GitHub issues outside the current milestone, with the open questions written down. These are picked up in future sessions.

### 2. Implementation

Changes are implemented incrementally:

- **One logical change per commit.** A bug fix is one commit. A new feature with tests is one commit. Documentation for that feature may be a separate commit.
- **Tests are written alongside code.** No implementation is considered complete without tests. The AI writes tests as part of the same change, not as a follow-up.
- **The full test suite runs before every push.** Not just the tests for the changed files — the entire `bundle exec rspec` suite. This catches regressions.
- **Commits happen frequently.** After each logical piece of work is done and tests pass, it's committed and pushed. This keeps the history granular and makes it easy to bisect or revert.

### 3. Review

Review happens conversationally during development, not as a separate stage:

- The human reads the AI's output (code, docs, test results) as it's produced
- The human flags issues immediately: "this sentence is misleading", "use spec not test here", "that flag order is wrong"
- The AI fixes and re-commits
- For documentation, the human often does a final read-through and catches inconsistencies that the AI missed

This is more like pair programming than a PR review. The feedback loop is tight — usually seconds between "that's wrong" and the fix being committed.

### 4. Testing

The test suite is the source of truth for correctness:

- **Every feature has tests.** New commands, new flags, new behavior — all tested.
- **Edge cases are tested.** Empty inputs, missing files, concurrent access, error paths.
- **Tests run in random order** (`--order rand`) to catch hidden dependencies between tests.
- **The full suite must pass before any push.** No exceptions. If a test fails, it's fixed before moving on.
- **Coverage is gated.** The suite fails below 90% line or 80% branch coverage (`spec/spec_helper.rb`).
- **The end-to-end suite checks what users get.** `bundle exec rspec e2e` builds the gem from the checkout, installs it into a throwaway gem home, and runs the installed `rwm` through the documented workflows: scaffolding, bootstrap, task runs and the cache, affected detection, the CI recipe, hooks, and the integrations. Each answer is checked against one worked out by hand. It runs offline: `bundle install` resolves from the gems in `e2e/packs`, which `e2e/packs/refresh` updates. It is slower than the unit suite, so it is not part of `bundle exec rspec` or the pre-push hook, but CI runs it on every push. A documented behaviour that does not work yet is a `pending` example naming its issue.

### 5. Documentation

Documentation is treated as a first-class deliverable:

- **README is the entry point.** It covers core concepts and links to focused guides in `docs/`. Each doc covers one topic well.
- **The CHANGELOG follows [Keep a Changelog](https://keepachangelog.com/) format.** Every release has a detailed entry with Added/Changed/Fixed sections.
- **Code changes that affect user-facing behavior update the relevant documentation in the same session.** Not "we'll document it later" — it happens immediately.
- **The human proofreads documentation carefully.** The AI is good at generating comprehensive docs but can miss inconsistencies (e.g., using `rwm test` in examples when the default scaffold creates `spec`). The human catches these.

### 6. Releases

The release process:

1. Version bump in `lib/rwm/version.rb`
2. CHANGELOG.md updated with all changes since the last release, including the compare links at the bottom (`spec/rwm/changelog_spec.rb` checks them)
3. Full test suite passes
4. Commit and push
5. Git tag created and pushed
6. Gem built with `gem build`
7. GitHub release created with release notes and the `.gem` file attached
8. Human pushes to RubyGems manually with MFA (not automated — this is a deliberate supply chain security measure)

The AI handles steps 1-7. The human handles step 8. This keeps the human in control of what gets published to the public registry.

## Conventions

### Git

- Commits carry no trailers. Commits up to 12 July 2026 include a `Co-Authored-By: Claude ... <noreply@anthropic.com>` trailer naming the model used
- Commits are signed with the maintainer's SSH signing key (`gpg.format ssh` in git config). Never pass `--no-gpg-sign`.
- Commit messages are concise: imperative subject line, optional body explaining *why*
- Related commits may be squashed if the history is noisy (e.g., 9 iterative README edits → 1 clean commit)
- Force pushes to main are avoided unless explicitly requested for squashing

### Code style

- Follow existing patterns in the codebase. Don't introduce new conventions without discussion.
- No over-engineering. Only build what's needed now.
- No speculative abstractions. Three similar lines is better than a premature helper.
- Tests use the same patterns as existing tests. New test files follow the existing spec structure.

### Decision making

Some decisions are non-negotiable once made by the human. Examples from this project:
- Convention over configuration (no `.rwm.yml`)
- `libs/` and `apps/` directory structure
- No `rwm_app` helper (apps are leaf nodes)
- No third-party runtime dependencies

The AI respects these constraints and does not re-propose alternatives unless explicitly asked for a fresh perspective.

## How to read the commit history

Up to 12 July 2026 (`cf5e769`), every commit produced in an AI-assisted session carries a `Co-Authored-By` trailer. Commits from that period without one were made by the human independently or by Dependabot.

After that date no trailers are added, so a missing trailer says nothing about how a commit was made.

In both periods the human reviewed and approved each change before it was committed. The commit message describes what changed; the conversation that led to it is not preserved in the repo.

## Local setup

After cloning, install git hooks:

```sh
script/setup-hooks
```

This installs a **pre-push** hook that runs the full test suite before every push. If tests fail, the push is aborted. The hook shows only the summary line to keep output quiet.

## Tools

- **Claude Code** (CLI) — the AI pair programming tool used for all AI-assisted work
- **RSpec** — test framework
- **GitHub Actions** — CI pipeline
- **GitHub CLI (`gh`)** — release management
