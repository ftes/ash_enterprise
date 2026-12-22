---
name: ship-a-change
description: "Use when taking a change from a worktree to main in this repository: the worktree pre-flight, which checks to run locally, a ci/** branch and its pull request with CI as the full-suite gate, merging main in when other work lands first, and working beside other sessions on a shared host."
---

# Shipping a change

Every change reaches `main` through a pull request from a `ci/**` branch, squash-merged once CI is green.
Nobody pushes to `main` directly, and nobody force-pushes. CI decides whether a change is finished.
The whole test suite runs one test at a time on a developer host and takes about two hours. CI runs
it on parallel shards (balanced by recorded timings) in about 25 minutes, together with every other
blocking check. So CI is the
full-suite gate, and a change reaches CI before it reaches `main` through its pull request.

## 1. Work in your own worktree

The main checkout often holds someone else's uncommitted or stashed work. Never commit from it.

```bash
git fetch -q origin
git worktree add --detach .claude/worktrees/<name> origin/main
cp -a --reflink=auto deps _build .claude/worktrees/<name>/   # seed the build, then `mix deps.get`
```

Give each worktree its own `DB_NAME`, `MIX_TEST_PARTITION` and, if it runs a server, `PORT`.

Before the first test run, do the pre-flight:

- **Postgres.** The process listening on `$PGPORT` must be this checkout's cluster:
  `readlink /proc/<pid>/cwd` is `.devenv/state/postgres` under the main checkout. When that cluster is
  down, the port can belong to another project's database. Inside a worktree, export `PGPORT`
  explicitly; devenv falls back to 5432 there. If the port belongs to someone else, stop. Never start,
  stop or move another project's cluster.
- **Disk.** Check that at least 20 GB is free (`df -h`). Each worktree carries its own `_build`, and
  a full disk has crashed both the cluster and the runs that depended on it.
- **Deps.** If `mix.lock` changed since the worktree was seeded, run `mix deps.get`.

**Hooks.** The hooks are committed in `.githooks/`; `bin/install-hooks` turns them on (`mix setup` and
entering a devenv shell run it; it needs neither). The pre-push hook runs `scripts/pre-push-gate.sh`:
`scripts/pre-ci --only push`, the same list CI's `static` job runs before it starts any suite, against each
commit the push sends (a commit that is not HEAD, or HEAD with uncommitted changes, in a temporary worktree
of that commit, where the app compiles again). Every push passes it, a person's or an agent's: never
`git push --no-verify`. In a checkout with no hook, run
`scripts/pre-push-gate.sh` by hand before every push.

The pre-commit hook (`scripts/mix-format-hook.sh`) formats the staged Elixir files inside devenv, in the
worktree being committed, using that worktree's `deps/` and `_build/`. It refuses the commit for an
unformatted file, a failing `mix format` (a dependency that does not compile, a stale lock: run
`mix deps.get`) or one that does not finish within `MIX_FORMAT_HOOK_TIMEOUT` seconds (default 600). It
skips, saying formatting was NOT checked, only when devenv or `deps/` is missing. A syntax error is not
caught by it (Spark.Formatter returns a file it cannot parse unchanged); compiling catches that.

## 2. Run the local checks, not the whole suite

```bash
scripts/pre-ci                    # CI's static steps, in CI's order; --keep-going runs them all
scripts/pre-ci --only push        # the push subset: what the pre-push hook and CI's `static` job run
mix test <the test files you added or affected>
mix precommit                     # the static checks, then the tests the change affects (mix test.changed), then ast.check
mix test.durability <the durability files you added or affected>   # by file, see docs/DURABILITY-TESTS.md
E2E_PORT=<a free port> npm --prefix assets run test:e2e -- <the specs you added or affected>
```

`scripts/pre-ci` is the one list of static checks: CI's `test` job runs all of it, CI's `static` job and the
pre-push hook its push subset, and `devenv shell -- check` all of it before the tests. Add a check there,
never to one of them alone. It runs the checks that need no test run (format, the compile gate, Credo,
the codegen, Gettext and roadmap checks, Sobelow, the migration replay into a non-public schema, the
agent docs, the laws judge, the usage rules), the shard assignment and the battery pins check. It
prints one line per step, stops at the first failure with the end of that step's output, and keeps
every step's full log. Outside devenv it re-runs itself under `devenv shell` from the main checkout.

If you touched a seam between substrates or a dependency pin, also run the battery (`mix platform_battery`
in `battery/`, see `battery/README.md`). Every run uses the one `platform_battery_test` database, so
run it one at a time.

Do not run the whole `mix test` or the whole `mix test.durability` locally to prove a change. CI does
that faster, and on a shared host a whole-suite run holds the machine for hours.

When several worktrees test at once, they share the cluster's connection limit. Each of the two test
repos opens `TEST_POOL_SIZE` connections, twice the scheduler count when it is unset, and one suite at
the default has held 97 of the cluster's 200. On a shared host, cap it and keep runs modest:
`TEST_POOL_SIZE=8`, `ELIXIR_ERL_OPTIONS="+S 4"` and `--max-cases 4`. CI leaves it unset.

**New strings.** A change that adds or edits user-visible text runs `mix gettext.extract --merge`, then
`mix l10n.generate --locale fr` (ADR 0060, section 3 and its 2026-12-03 amendment). The task fills every
empty message and marks it `# review: machine <model> <date>`; commit the catalogs with the change. Never
wait for a translation review: a machine translation is served at once, and a fluent reviewer works through
the one queue later (`mix l10n.review_queue`). `#, fuzzy` is for a changed source only. The catalog test
fails on an empty message in a non-English catalog.

## 3. Open a pull request from a `ci/**` branch

```bash
git fetch origin && git merge origin/main         # bring main in; never rebase a pushed branch
git push origin HEAD:refs/heads/ci/<name>         # full refname: a detached HEAD cannot create the branch otherwise
gh pr create --base main --head ci/<name>         # title names the ticket; the body says what and why
gh pr checks <n> --watch --interval 60            # the pull-request run is the gate
```

- **Never push to `main` and never force-push**, not even your own `ci/` branch. To update a branch,
  merge `origin/main` into it and push again.
- **A job goes red.** Reproduce that file locally with `mix test <file>`, fix it, commit, and push to the
  same `ci/` branch. The browser end-to-end job gates like the others: a red spec is a red
  run. The `quick` and `integration` jobs each hold several checks; every step name says which
  check it belongs to, and one red check does not stop the others from running.
- **A shard passed on a rerun.** A test that failed and then passed when its shard reran it is flaky: CI
  files an issue and a pull request that quarantines it (docs/FLAKY-TESTS.md). Do not rerun a red run
  hoping for green; a shard that stayed red after its rerun failed twice.
- **Dialyzer** is advisory and runs only on pushes to `main`, so a pull-request run never shows it. Add
  no new warnings: look at main's run of your change.
- **The shards drift apart.** The `Test suite (all shards)` job rebuilds the shard timings on every
  green run; its summary says how many test files the committed `test/support/ci_timings.json`
  has no timing for. When that grows, or one shard runs far longer than the rest, commit the
  rebuilt file: `gh run download <run-id> -n ci-timings -D test/support`. The same artifact holds the
  durability tier's timings (`ci_durability_timings.json`), which CI plans from as committed.
- **"test files were run by no shard".** Each shard lists the files its recorded timings say ran
  (`AshEnterprise.TestTimings`), and
  `Test suite (all shards)` fails when a file is in no list. Every shard must plan from the timings the
  `route` job fetched (`needs.route.outputs.timings`); a shard that planned from other ones leaves files
  between the plans. Rerunning failed jobs keeps that output, so it keeps the plan.
- **Everything is green.** If `main` moved and touches files you changed, merge it in, push, and wait
  again. Otherwise squash-merge; the branch goes with it:

```bash
gh pr merge <n> --squash --delete-branch          # never --admin to get past a red or missing check
```

**Fail fast.** Every suite waits for the `static` job (`scripts/pre-ci --only push`, a few minutes). When it
fails, the suites skip and the run is red in minutes: `Compile, test, and check generated code` and `Test
suite (all shards)` both fail. Fix it locally; the pre-push gate would have caught it.

**Tree dedupe.** A run whose git tree a green run of `ci.yml` already tested skips its jobs (the `route`
job's summary names the vouching run). A squash merge of a pull request that was up to date with `main`
has the tree its last pull-request run tested, so `main`'s push run of it skips. That is why merging
`main` in before the last green run saves a whole run. Dispatch (`gh workflow run ci.yml --ref main`)
never skips.

With a pull request open on the branch, the push run skips its jobs and the pull-request run is the
gate (the `route` job in `ci.yml` says why).

Waiting means blocking on `gh run watch` (or a bounded `until` loop), not checking a log every few
seconds. A run can sit queued for a while when several branches are in CI at once; that is still far
shorter than a local whole-suite run.

### Self-hosted runners

Every job in `ci.yml`, and the SBOM job in `supply-chain.yml`, can run on the runner host
(`lukegalea/ci-runner-host`) instead of GitHub's runners. It is off until the
`SELF_HOSTED_JOBS` repository variable lists the job's id, as a JSON array:

```bash
gh variable set SELF_HOSTED_JOBS --body '["test-shards","durability"]'
gh variable delete SELF_HOSTED_JOBS          # everything back on GitHub's runners
```

The ids are the job keys: `test`, `test-shards` (all the suite's shards), `tests`,
`durability` (the `durability-shards` job too), `e2e`, `quick`, `dialyzer`, and `sbom` in
`supply-chain.yml`. `integration` always runs on
ubuntu-latest: the scale budget's wall-clock ceilings were measured there. Routed: a push
to this repository, or a pull request whose head is this repository, by lukegalea. Never
routed: a fork's pull request (the repository is public, and a fork's pull request must
never reach a self-hosted runner) or anyone else's event. `test-shards` runs on runners
labelled `shard`; every other routed job on runners labelled `homelab`. A runner that takes
them needs Docker (each job's Postgres is a service container on host port 5432 of its own
Docker host), passwordless sudo for apt on Ubuntu, and Chromium for `e2e` and `quick`.
The note at the top of `ci.yml` is the reference.

## 4. When other work lands first

- **`mix.lock` conflict.** Take `main`'s lock and redo your `mix deps.update`. Re-sync the battery pins
  (`elixir scripts/battery-pins-check.exs --sync`, then `mix deps.get` in `battery/`). If a
  dependency's usage rules changed, run `mix usage_rules.sync --yes` and commit `AGENTS.md` and
  `.claude/skills` with the lock.
- **Migration or resource-snapshot conflict.** Drop *your* generated migration and snapshots, finish
  the merge, and run `mix ash.codegen <name>` again. Never hand-edit a generated migration.
- **Documentation index conflict.** Keep both rows.

### Pin bumps

A pin bump (`mix deps.update` of one of our own packages or a fork) moves what every other branch
builds against, so it lands through a pull request, never a direct push to `main`. In the same commit:

```bash
mix ash_enterprise.package_refs                   # docs/packages.json refs from mix.lock
elixir scripts/battery-pins-check.exs --sync      # then `mix deps.get` in battery/
```

Re-read each moved row's `version` and `stated_status` at the new commit. `scripts/pre-ci` fails while
a ref is behind; pushed anyway, the site data test turns `main` red for everyone.

After a merge from `main` that touched your area, recompile and rerun your tests before pushing.

## 5. Sharing the host

Other sessions, long-running services and their databases run on the same machine.

- Stop only processes you started, by PID, after checking what the PID is. Never kill by pattern
  (`pkill`, `killall`).
- Never stop services you did not create.
- Remove your worktree when your work has landed, and drop the test databases it created.
- Cap your test pool (`TEST_POOL_SIZE`, section 2).
- **A PR blocked by its own branch's cancelled push run.** A cancelled run marks its required checks
  `cancelled`, and that blocks the merge even when the PR run passed. Rerun that push run
  (`gh run rerun <id>`) until the `route` job has shown it prevents this on `main`.
- **`main` is red.** One session owns the fix: the first to see it says so where the sessions
  coordinate, and the others wait for that fix instead of opening their own. Parallel unblock PRs
  overlap and conflict with each other.

## 6. The pre-flight gate (opt-in)

`priv/decisions/agent_gate_rules.dmn` holds this page's rules as data: no force-push to any
branch, `mix` only inside `devenv shell --`, no `ecto.drop` without your own `DB_NAME`, no
hand-edited migrations, no edits to the vendored CDM corpus, no killing by pattern. Its hook is not
enabled in `.claude/settings.json`. To check your own calls against it, start
`devenv shell -- mix ash_agent.serve --port 4197` and add to `.claude/settings.local.json`:

```json
{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "timeout": 5,
  "command": "\"${CLAUDE_PROJECT_DIR:-.}/.claude/hooks/pretooluse-gate.sh\""}]}]}}
```

While the daemon is down every call except a read is asked. See `docs/system-one/pre-flight-gate.md`.
