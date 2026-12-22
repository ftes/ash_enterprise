#!/usr/bin/env bash
# Run from the repository root against a disposable dev database. Both activation
# scenarios need committed records that the app's background workers can read.
set -euo pipefail

if [[ ${MIX_ENV:-dev} != dev ]]; then
  echo "Playwright scenarios require MIX_ENV=dev" >&2
  exit 1
fi

mix ecto.create --quiet
mix ash_enterprise.legacy.setup
mix ash.setup
mix ash_enterprise.seed
mix ash_enterprise.bpmn.publish

if [[ -n ${E2E_DEMO_PASSWORD_FILE:-} ]]; then
  mix ash_enterprise.demo --password-file "$E2E_DEMO_PASSWORD_FILE"
else
  mix ash_enterprise.demo
fi

for flag in ont_why ont_steward_why ont_missions; do
  mix ash_enterprise.flags --org clinic-demo --as demo-admin@example.com on "$flag"
done
for flag in ont_explore ont_record_page; do
  mix ash_enterprise.flags --org legacy --as admin@legacy.example on "$flag"
done
mix ash_enterprise.compliance.seed
