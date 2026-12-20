#!/usr/bin/env bash
#
# The pre-push gate (.githooks/pre-push). The checks themselves are
# `scripts/pre-ci --only push`, CI's own commands and the list CI runs before
# it starts the suites, so there is one list. This script adds the two things
# only a push hook knows:
#
#   1. What is pushed is what is checked. The checks read the working tree, so
#      a push of a commit other than HEAD (`git push origin other-branch`) is
#      not checked: the gate says so and lets it through.
#   2. Generated files on disk count only once committed. An untracked or
#      modified migration, resource snapshot or catalog passes the checks here
#      and fails in CI, so the gate fails first.
#
# Every push passes this gate, a person's or an agent's: never skip it with
# `git push --no-verify`. A checkout with no hook gets one from
# bin/install-hooks; until then, run this script by hand before the push.
#
# Usage: scripts/pre-push-gate.sh
#        (the pre-push hook passes PRE_PUSH_SHAS, the commits being pushed)

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# An advisory published upstream does not stop a push: hex.audit reports it
# and passes (scripts/pre-ci, PRE_CI_AUDIT). Main still fails on it.
export PRE_CI_AUDIT="${PRE_CI_AUDIT:-advisory}"

head="$(git rev-parse HEAD)"
for sha in ${PRE_PUSH_SHAS:-}; do
  if [ "$sha" != "$head" ]; then
    echo "pre-push gate: skipped: the pushed commit ${sha:0:12} is not HEAD, and the checks read the working tree."
    echo "  check out what you push and run scripts/pre-push-gate.sh to gate it."
    exit 0
  fi
done

loose="$(git status --porcelain -- priv/repo/migrations priv/resource_snapshots priv/gettext)"
if [ -n "$loose" ]; then
  echo "pre-push gate: FAILED: generated files are on disk but not committed, so CI will not see them:"
  printf '%s\n' "$loose" | sed 's/^/  /'
  echo "  commit them (or remove them), then push again."
  exit 1
fi

if ! scripts/pre-ci --keep-going --only push; then
  echo
  echo "pre-push gate: FAILED: fix the steps above, commit, then push again."
  exit 1
fi
echo "pre-push gate: ok"
