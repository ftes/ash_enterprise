#!/usr/bin/env bash
#
# The pre-push gate (.githooks/pre-push). The checks themselves are
# `scripts/pre-ci --only push`, CI's own commands and the list CI runs before
# it starts the suites, so there is one list.
#
# What is pushed is what is checked. scripts/gate-pushed-commits (vendored
# from ci-kit) runs the checks once per commit the push sends: in place when
# it is HEAD and the working tree is clean, otherwise in a temporary worktree
# of that commit, seeded with this checkout's deps/ and _build/ and removed
# afterwards. So `git push origin other-branch`, a commit fetched into a branch
# that is not checked out, and a fix on disk over a broken commit (including a
# migration, snapshot or catalog generated but not committed) are all checked
# as pushed. In a temporary worktree the app compiles again (a build records
# its directory); the dependencies do not.
#
# Every push passes this gate, a person's or an agent's: never skip it with
# `git push --no-verify`. A checkout with no hook gets one from
# bin/install-hooks; until then, run this script by hand before the push. By
# hand it checks HEAD as committed.
#
# Usage: scripts/pre-push-gate.sh [--stdin]
#        (the pre-push hook passes --stdin and git's ref lines)

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# An advisory published upstream does not stop a push: hex.audit reports it
# and passes (scripts/pre-ci, PRE_CI_AUDIT). Main still fails on it.
export PRE_CI_AUDIT="${PRE_CI_AUDIT:-advisory}"

if ! scripts/gate-pushed-commits "$@" -- scripts/pre-ci --keep-going --only push; then
  echo
  echo "pre-push gate: FAILED: fix the steps above, commit, then push again."
  exit 1
fi
echo "pre-push gate: ok"
