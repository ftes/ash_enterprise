# Flaky tests

A flaky test fails and then passes on the same code. CI does not let one turn a run red, and does not let it
hide either: it reruns the shard, records the flake, and proposes to take the test out of the suite until someone
fixes it. A person decides.

## What CI does

1. **Rerun the whole shard once, same seed.** When a suite shard's `mix test` fails, the shard reruns its whole
   command once with the first run's seed (`--seed <n>`, through `lukegalea/ci-kit/flaky-rerun`): the same files,
   order and load. If that rerun passes, the shard passes, and each test that failed the first time is a flake. If
   it fails, the shard is red. A test that fails only alongside the rest of its shard (another test leaking global
   state, a timeout under load) fails again in the rerun, so it stays red rather than being taken for a flake. More
   than ten failures in one shard, a suite that did not load, or output with no seed is not flakiness: the shard is
   red without a rerun. The rerun costs one more shard run, on red shards only; the step summary says how long it
   took. Same seed is also same state: before the rerun the shard drops its database (`reset-command: mix
   ecto.drop --quiet --force-drop`), and the `test` alias creates and migrates it again, so the rerun does not see
   rows the first run committed outside the sandbox. The durability tier reruns the same way; `mix
   test.durability` drops its own database first.
2. **Report.** Each flake gets a warning annotation and a line in the shard's step summary.
   - On a **pull request**, the `Report flaky tests` job keeps one comment on the pull request listing the flakes,
     and files nothing. A flake there may be a race the pull request itself adds; fix it there if so. Dependabot and
     fork runs have a read-only token: they get the annotation and a warning, not the comment. `ci/**` pushes file
     nothing either.
   - On a push to **`main`**, it opens one GitHub issue per test, labelled `flaky-test` and titled
     `Flaky test: <file>: <test name>`, or comments on the open one with the run's link.
3. **Quarantine.** From `main` only, the same job opens one pull request, branch `flaky-quarantine`, that adds the
   tests to `test/flaky_tests.tsv`, or adds to that pull request while it is open. **A person reviews and merges
   it: read each failure first.** Quarantining a test that is broken, not flaky, hides a real failure. It is never
   merged automatically. The workflow's own token opens it, and such a pull request starts no workflows, so the job
   dispatches `ci.yml` on the branch for its checks. Opening it needs the repository setting that lets GitHub
   Actions create pull requests; when it cannot be opened or the dispatch fails, the job fails, with a link to open
   the pull request by hand. Once it lands, `test/test_helper.exs` excludes the listed tests from every run.
   A flake whose name another test file also uses is left out of that pull request (the quarantine would exclude
   the other test too): its issue says so, and the job fails until one of the two is renamed.
4. **Nightly.** `Flaky tests nightly` (`.github/workflows/flaky-nightly.yml`) runs each quarantined test inside its
   whole test file, with the rest of that file, under five seeds, and comments on its issue. It goes **red** when:
   - a quarantined test failed under every seed (it is broken, not flaky);
   - one did not run at all (renamed, moved or deleted);
   - its name also selects a test in another file, which the quarantine then excludes too;
   - an entry's issue is closed or missing;
   - more than 20 tests are quarantined.

   A red run keeps one issue open (`main-red`, through `lukegalea/ci-kit/main-red-issue`), closed by the next
   green night. Passing nights are reported, not counted: they are not a fix.

## Releasing a test

Fix the test, delete its line from `test/flaky_tests.tsv`, and close its issue, in one pull request. Passing
nights are not proof the cause is gone: find it in the failure first.

## Details

- **The list.** One test per line, tab-separated: file, test name (with the `test ` prefix and any `describe`
  name, as ExUnit names it), issue URL, date added. Lines starting with `#` are comments.
- **The filter matches the name, not the file.** ExUnit's filters cannot match a name and a file together, so
  another module's test with exactly the same full name is excluded too. The nightly's presence check finds that
  and goes red; rename one of the two tests.
- **Include wins over exclude in ExUnit.** A run with `--include <tag>` or `--only <tag>` still runs a quarantined
  test that carries the tag. The suite's shards pass neither.
- **To run a quarantined test yourself:** `mix test test/the_file_test.exs --include "test:test the full name"`
  runs it with the rest of its file, as the nightly does.
- **Timings and the ran list.** Both come from the file `AshEnterprise.TestTimings` writes when a run ends
  (`TEST_TIMINGS_OUT`). The rerun runs the whole shard again and rewrites it, so after a rerun they are the
  rerun's. Neither decides the result.
- **Scope.** The suite's shards (`Test shard n of N`) and the durability tier (`Durability tier (...)`,
  `Durability shard n of N`) rerun; the integration job and the browser tests do not. The durability tier selects
  its tests with `include: [:durability]` (`AshEnterprise.Durability`), and include wins over exclude, so the list
  cannot take a durability test out of it. Its flakes are reported by their own job, `Report flaky durability
  tests`: an issue per test from `main` (a comment on a pull request), and no quarantine entry. The rerun keeps
  absorbing such a flake, and each new one comments on its issue, until it is fixed.
