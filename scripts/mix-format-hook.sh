#!/usr/bin/env bash
#
# The mix-format pre-commit hook (.githooks/pre-commit, bin/install-hooks). It formats the
# staged Elixir files it is given. A file it had to change refuses the commit, so the
# change can be reviewed and staged; a `mix format` that fails or does not finish in time
# refuses it too.
#
# Where it runs. Inside devenv, in the checkout being committed: that checkout's own
# `deps/` and `_build/`, with no build tree of its own. (It used to run the pinned
# `mix format` outside devenv with MIX_BUILD_ROOT=_build/hook. That tree was compiled against
# whatever deps/ held at the time, went stale when the lock moved, and then failed to compile
# a dependency (ash_operations' gettext/expo_po_parser, ash_signatures against a newer
# spark) on every commit in a fresh worktree.) From a devenv shell the hook formats
# directly. Otherwise it enters `devenv shell` of the main checkout, as scripts/pre-ci does,
# because devenv's state (Hex, MIX_HOME, the cluster's PGPORT) lives there and a fresh
# worktree has none, then changes into this checkout to format.
#
# When it cannot run: exit 0, and only when devenv is not on PATH or `deps/` is missing. It
# says so and says that formatting was NOT checked. CI's format check still fails an
# unformatted change. Everything else that goes wrong refuses the commit.
#
# Time bound: MIX_FORMAT_HOOK_TIMEOUT seconds (default 600; the first run in a worktree can
# compile dependencies). A hang, for example on the build directory's lock when another mix
# command holds it, refuses the commit; it never passes it.
#
# A limit of the check: Spark.Formatter (a formatter plugin of this project) returns a file
# it cannot parse unchanged, so a syntax error is not caught here. `mix compile` catches it.
set -uo pipefail

root="$(git rev-parse --show-toplevel)" || exit 1
cd "$root" || exit 1

skip() {
  printf 'mix-format hook: SKIPPED (%s).\n' "$1" >&2
  printf '  Formatting was NOT checked. Run `devenv shell -- mix format` before pushing;\n' >&2
  printf '  CI fails an unformatted change.\n' >&2
  exit 0
}

[ "$#" -gt 0 ] || exit 0
[ -d deps ] || skip "deps/ is missing: run \`devenv shell -- mix deps.get\` once in this checkout"

limit="${MIX_FORMAT_HOOK_TIMEOUT:-600}"
mapfile -t before < <(git hash-object -- "$@")

if [ -n "${DEVENV_ROOT:-}" ] && command -v mix >/dev/null 2>&1; then
  timeout -k 10 "$limit" mix format "$@"
elif command -v devenv >/dev/null 2>&1; then
  main="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
  cd "$main" || exit 1
  timeout -k 10 "$limit" devenv shell -- bash -c 'cd "$1" && shift && exec mix format "$@"' mix-format "$root" "$@" </dev/null
else
  skip "devenv is not on PATH"
fi
status=$?

cd "$root" || exit 1

if [ "$status" -eq 124 ]; then
  printf 'mix-format hook: `mix format` did not finish in %ss, so the commit is refused.\n' "$limit" >&2
  printf '  Look for another mix command holding this checkout'"'"'s build lock, or raise\n' >&2
  printf '  MIX_FORMAT_HOOK_TIMEOUT. `devenv shell -- mix format --check-formatted` shows the cause.\n' >&2
  exit 1
elif [ "$status" -ne 0 ]; then
  printf 'mix-format hook: `mix format` failed (exit %s, output above), so the commit is refused.\n' "$status" >&2
  printf '  A dependency that does not compile is an environment problem: `devenv shell -- mix deps.get`\n' >&2
  printf '  and `devenv shell -- mix compile` show it outside the hook.\n' >&2
  exit "$status"
fi

mapfile -t after < <(git hash-object -- "$@")
changed=0
i=0
for file in "$@"; do
  if [ "${before[$i]:-}" != "${after[$i]:-}" ]; then
    printf 'mix-format hook: reformatted %s\n' "$file" >&2
    changed=1
  fi
  i=$((i + 1))
done

if [ "$changed" -ne 0 ]; then
  printf '  The commit is refused so the change can be reviewed: `git add` it and commit again.\n' >&2
  exit 1
fi
