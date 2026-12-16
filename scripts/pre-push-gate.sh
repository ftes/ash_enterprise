#!/usr/bin/env bash
#
# The fast local gate, before the push. Each check below has cost a CI round
# trip after the push at least once this week:
#
#   hex.audit           the advisories go red on every branch at once; found
#                       here, the bump travels with your change (2026-12-10,
#                       the ash 3.40.1 / phoenix 1.8.18 / plv 1.2.16 round)
#   battery-pins-check  the battery must resolve what the host resolves; the
#                       skipped sync is a red battery-pins job (2026-12-10,
#                       #303's part-14 failure)
#   usage-rules         a mix.lock bump changes what AGENTS.md should say
#                       (the usage-rules audit commit convention, checked)
#
# Escape hatch: `git push --no-verify` skips the whole gate.
#
# Usage: scripts/pre-push-gate.sh

set -o pipefail
cd "$(git rev-parse --show-toplevel)"

fail=0
step() { printf '\n=== %s\n' "$1"; }

step "hex.audit (advisories)"
if ! MIX_ENV=test mix hex.audit; then
  echo "  fix: mix deps.update <pkg> and re-run this gate"
  fail=1
fi

step "battery pins (the battery resolves what the host resolves)"
if ! MIX_ENV=test elixir scripts/battery-pins-check.exs; then
  echo "  fix: MIX_ENV=test elixir scripts/battery-pins-check.exs --sync"
  echo "       then (cd battery && MIX_ENV=test mix deps.get) and commit battery/mix.lock"
  fail=1
fi

step "usage-rules (AGENTS.md matches the locked deps)"
if MIX_ENV=test mix usage_rules.sync --check 2>/dev/null | grep -q . ; then
  echo "  fix: mix usage_rules.sync --yes and commit AGENTS.md"
  fail=1
fi

if [ "$fail" = "1" ]; then
  echo
  echo "pre-push gate: FAILED — fix the steps above, or push with --no-verify this once."
  exit 1
fi
echo
echo "pre-push gate: ok"
