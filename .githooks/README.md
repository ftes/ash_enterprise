# Git hooks

`bin/install-hooks` points git at this directory (`core.hooksPath .githooks`). `mix setup` and
entering a devenv shell run it; it needs neither.

- `pre-commit` runs `scripts/mix-format-hook.sh` on the staged `.ex`, `.exs` and `.heex` files.
- `pre-push` runs `scripts/pre-push-gate.sh`: `scripts/pre-ci --only push`, the same list CI runs
  before it starts the suites, against each commit the push sends. A commit that is not HEAD, or HEAD
  with uncommitted changes, is checked in a temporary worktree of that commit
  (`scripts/gate-pushed-commits`), so the gate's verdict is about what was pushed.

Every push passes the gate, a person's or an agent's: never `git push --no-verify`. A checkout
with no hook runs `scripts/pre-push-gate.sh` by hand before the push.

The hooks are committed, not generated, so they name no machine's paths, and the relative
`core.hooksPath` makes each worktree run its own branch's copy.
