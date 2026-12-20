# Flaky tests

A flaky test fails and then passes on the same code. CI does not let one turn a run red, and does not let it
hide either: it reruns it, records it, and takes it out of the suite until someone fixes it.

## What CI does

1. **Rerun once.** When a suite shard's `mix test` fails, the shard reruns only its own failed tests, once
   (`mix test --failed`, through `lukegalea/ci-kit/flaky-rerun`). If they all pass, the shard passes. If any fails
   again, the shard is red as before. More than ten failures in one shard, or a suite that did not load, is not
   flakiness: the shard is red without a rerun.
2. **Report.** Each test that failed and then passed gets a warning annotation and a line in the shard's step
   summary. The `Report flaky tests` job then opens one GitHub issue per test, labelled `flaky-test` and titled
   `Flaky test: <file>: <test name>`, or comments on the open one with the run's link.
3. **Quarantine.** The same job opens one pull request, branch `flaky-quarantine`, that adds the tests to
   `test/flaky_tests.tsv`, or adds to that pull request while it is open. The workflow's own token opens it, and
   such a pull request starts no workflows, so the job dispatches `ci.yml` on the branch for its checks. A person
   reviews and merges it: a failure that shows only when the whole shard runs can pass the rerun alone, so read the
   failure before you merge. Only push runs on `main` file flakes; on a pull request a flake is an annotation, so a
   race a branch brings in quarantines nothing. Opening it needs the repository setting that lets GitHub Actions create
   pull requests; without it the job warns, with a link to open the pull request by hand. Once it lands, `test/test_helper.exs` excludes the listed tests from every run.
4. **Nightly.** `Flaky tests nightly` (`.github/workflows/flaky-nightly.yml`) runs the quarantined tests every
   night and comments the result on each issue, with the number of green nights in a row.

Runs on `main` behave the same way: a test that passed on its rerun is a pass, and it is reported.

## Releasing a test

Fix the test, delete its line from `test/flaky_tests.tsv`, and close its issue, in one pull request. A run of
green nights on the issue suggests the cause may have gone, but it is not proof: read the failure first.

## Details

- **The list.** One test per line, tab-separated: file, test name (with the `test ` prefix and any `describe`
  name, as ExUnit names it), issue URL, date added. Lines starting with `#` are comments.
- **The filter matches the name, not the module.** Another module's test with exactly the same full name is
  excluded too.
- **Include wins over exclude in ExUnit.** A run with `--include <tag>` or `--only <tag>` still runs a quarantined
  test that carries the tag. The suite's shards pass neither.
- **To run the quarantined tests yourself:** `mix test test/the_file_test.exs --only "test:test the full name"`.
- **Timings and the ran list.** Both runs' output goes to the shard's `test.log`, so the files the rerun ran are
  listed once more (the list is deduplicated), and the timings blend sees the rerun's modules too. Neither decides
  the result.
- **Scope.** Only the suite's shards (`Test shard n of N`) rerun their failures. The durability tier, the
  integration job and the browser tests do not, and the durability tier selects its tests with `--only
  durability`, so the list does not apply there.
