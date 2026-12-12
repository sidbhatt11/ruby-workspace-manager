[← Back to README](../README.md)

# Conventions and Git Hooks

## Convention enforcement

```sh
rwm check
```

Three rules:

1. **No library depending on an application.** Libraries are shared building blocks and must not be coupled to deployment targets.
2. **No application depending on another application.** Applications are independent deployment units. Shared code should be extracted into a library.
3. **No circular dependencies.** Cycles make build ordering impossible and indicate tangled responsibilities.

Exits 0 on pass, 5 on a violation (see [exit codes](command-reference.md#exit-codes)). The pre-push hook runs this automatically.

## Git hooks

RWM installs two hooks during `rwm bootstrap`:

- **pre-push** — Runs `rwm check` to validate conventions before pushing. Blocks the push on failure.
- **post-commit** — Runs `rwm graph` if any Gemfile was changed in the commit. Keeps the cached graph in sync.

## Overcommit integration

If `.overcommit.yml` exists, RWM integrates with [Overcommit](https://github.com/sds/overcommit): it adds a `RwmCheck` hook under `PrePush` that runs `rwm check`, and a `RwmGraph` hook under `PostCommit` that runs `rwm graph` when a commit changes a Gemfile. Overcommit runs no hook until a changed configuration has been signed, and RWM does not sign for you: signing approves every unsigned change of that kind, including any a teammate made. When bootstrap changes `.overcommit.yml` it prints the commands to run once you have reviewed the change: `bundle exec overcommit --sign`, `bundle exec overcommit --sign pre-push` and `bundle exec overcommit --sign post-commit` (each lists what it approves). If Overcommit's hooks are not installed yet, bootstrap runs `overcommit --install` once, before adding its own hooks. By Overcommit's design that approves `.overcommit.yml` as it was, so it never covers RWM's change, or a teammate's change on a later bootstrap. If another tool later replaces Overcommit's `pre-push` or `post-commit` hook, bootstrap does not reinstall, which would approve the file again: it warns, and you run `bundle exec overcommit --install` after reviewing `.overcommit.yml`. It edits the file by inserting lines, so your comments and layout are kept. If a hook can't be added that way (for example you set `RwmCheck` to `enabled: false`, or wrote the section in flow style), RWM leaves the file unchanged and prints the lines to add. Without Overcommit, RWM writes directly to `.git/hooks/`, appending to existing hooks rather than overwriting.
