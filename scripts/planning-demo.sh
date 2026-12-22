#!/usr/bin/env bash
# The planning demo (phase 2a), scripted: the demo steps for "a plan is previewed before it is
# applied, a stale one is refused, and an applied time says where it came from", walked on a
# loopback instance so a later change that breaks one fails here, loudly, before anyone clicks.
#
#   CLINIC_DEMO_DIR=<checkout> devenv shell -- scripts/planning-demo.sh
#
# What it walks, in order (each prints PASS or stops the run with FAIL and its reason):
#
#   0. Preflight: the Postgres on $PGPORT belongs to this repository's devenv, the port and the
#      database are the demo's own.
#   1. A fresh instance: its own database and model directory, migrated and seeded with the demo
#      tenant (the seed publishes the model and runs the plan through the real actions and the
#      check pipeline; the solve is a recorded answer), served on 127.0.0.1 only.
#   2. The seed is idempotent: a second fill returns the same rows and writes nothing.
#   3. Demo step 1, preview counts: the owner's candidate says how many times an apply would
#      schedule and unschedule, writes nothing, and a person with no grant sees no candidate.
#   4. Demo step 2, stale refusal: a source that moved after the snapshot reads stale with no
#      counts, and the apply is refused and settles the candidate as stale and rejected.
#   5. Demo step 3, why to snapshot inputs: an applied time carries its candidate, snapshot and
#      execution context, and its explanation reaches one used step per snapshot input; a person
#      who cannot read the task learns nothing of the plan.
#   6. Demo step 5, why on a provider-written value naming its outbound call: the coordinator asks
#      for a credential's activation, a committee member approves it, and the governed act calls
#      the registry (the demo's in-process fake) and records its reference with the call's own
#      id; the explanation of the reference names that call and the write that recorded it, and
#      a person with no credential grant learns nothing of either.
#   7. Demo step 4, the clinic's paired what-if: the clinic's own tests (from the checkout named
#      by CLINIC_DEMO_DIR) for the reproduced golden digest and for the paired difference with
#      its SIMULATION label and its listed dropped runs.
#
# Environment:
#   PLAN_PORT        the loopback port (default 4395)
#   PLAN_DB          the database, created fresh and dropped at the end; its name must contain
#                    "plandemo" (default ash_enterprise_plandemo)
#   CLINIC_DEMO_DIR  a checkout of the clinic demo at origin/main (required)
#   PLAN_KEEP        1 leaves the instance and database up at the end, for a manual look
#
# It never touches another instance, port or database, and stops only the server it started.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PORT="${PLAN_PORT:-4395}"
DB="${PLAN_DB:-ash_enterprise_plandemo}"
LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/planning-demo.XXXXXX")"
SERVER_LOG="$LOG_DIR/server.log"
SERVER_PID=""
STEP="preflight"

pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$STEP" "$1" >&2; exit 1; }

on_exit() {
  status=$?
  stop_server
  if [ "${PLAN_KEEP:-0}" != 1 ] && [ -n "${DB_CREATED:-}" ]; then
    mix ecto.drop --quiet >/dev/null 2>&1 || true
  fi
  if [ "$status" -ne 0 ]; then
    printf '\nThe planning demo FAILED at step: %s\nLogs: %s\n' "$STEP" "$LOG_DIR" >&2
  else
    printf '\nThe planning demo passed. Logs: %s\n' "$LOG_DIR"
  fi
}
trap on_exit EXIT

# Only the process this run started: the listener on our port, and only if it runs from this checkout.
stop_server() {
  [ -n "$SERVER_PID" ] || return 0
  [ "${PLAN_KEEP:-0}" != 1 ] || return 0
  local pid
  pid="$(listener_pid "$PORT")"
  if [ -n "$pid" ] && [ "$(readlink "/proc/$pid/cwd")" = "$ROOT" ]; then
    kill "$pid" 2>/dev/null || true
  fi
  kill "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=""
}

listener_pid() {
  ss -ltnpH "sport = :$1" 2>/dev/null | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -n1
}

# --- 0. preflight -----------------------------------------------------------------------------

STEP="0 preflight"
command -v mix >/dev/null || fail "mix is not on PATH: run this inside 'devenv shell --'"
[ -n "${PGPORT:-}" ] || fail "PGPORT is not set: run this inside 'devenv shell --'"
[ -n "${CLINIC_DEMO_DIR:-}" ] && [ -d "$CLINIC_DEMO_DIR" ] ||
  fail "CLINIC_DEMO_DIR must name a checkout of the clinic demo (step 7 runs there)"
case "$DB" in *plandemo*) ;; *) fail "PLAN_DB must contain \"plandemo\" so it can never be a shared database (got $DB)";; esac

pg_pid="$(listener_pid "$PGPORT")"
[ -n "$pg_pid" ] || fail "nothing listens on PGPORT=$PGPORT: 'devenv up -d' first"
pg_cwd="$(readlink "/proc/$pg_pid/cwd" || true)"
case "$pg_cwd" in
  */.devenv/state/postgres) ;;
  *) fail "the Postgres on :$PGPORT runs from '$pg_cwd', not a devenv cluster: another project may own the port";;
esac
[ -z "$(listener_pid "$PORT")" ] || fail "port $PORT is already taken: set PLAN_PORT"
pass "Postgres on :$PGPORT is a devenv cluster ($pg_cwd); port $PORT and database $DB are the demo's own"

# --- 1. a fresh loopback instance --------------------------------------------------------------

STEP="1 instance"
# The seed writes the demo model's three files here, and the instance and the steps read them.
export DB_NAME="$DB" PORT="$PORT" PHX_IP=127.0.0.1 PLANNING_MODEL_DIR="$LOG_DIR/planning-models"
{
  mix ecto.drop --quiet || true
  mix ecto.create --quiet
  DB_CREATED=1
  mix ash_enterprise.legacy.setup
  mix ash.setup
  mix ash_enterprise.demo
} >"$LOG_DIR/setup.log" 2>&1 || fail "database setup or demo seed failed; see $LOG_DIR/setup.log"
pass "database $DB migrated and seeded with the demo tenant"

mix phx.server >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!
up=""
for _ in $(seq 1 90); do
  if curl -fsS -o /dev/null "http://127.0.0.1:$PORT/sign-in" 2>/dev/null; then up=1; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || fail "the server exited at boot; see $SERVER_LOG"
  sleep 2
done
[ -n "$up" ] || fail "the server did not answer on 127.0.0.1:$PORT within 3 minutes; see $SERVER_LOG"
case "$(ss -ltnH "sport = :$PORT" | awk '{print $4}')" in
  127.0.0.1:"$PORT") ;;
  *) fail "the instance is not bound to loopback only";;
esac
pass "instance up on 127.0.0.1:$PORT, loopback only"

# --- 2-6. the steps ----------------------------------------------------------------------------

STEP="2-6 planning steps"
export PGHOST=127.0.0.1
mix run scripts/planning_demo.exs 2>&1 | tee "$LOG_DIR/steps.log"
[ "${PIPESTATUS[0]}" -eq 0 ] || fail "a step failed; see $LOG_DIR/steps.log"

# --- 7. the clinic -------------------------------------------------------------------------------

STEP="7 clinic"
(
  cd "$CLINIC_DEMO_DIR"
  MIX_TEST_PARTITION=_plandemo mix test \
    test/clinic_demo/planning/golden_digest_test.exs \
    test/clinic_demo/planning/what_if_test.exs \
    test/clinic_demo_web/live/what_if_no_history_test.exs --max-cases 4
) >"$LOG_DIR/clinic.log" 2>&1 || fail "the clinic tests failed; see $LOG_DIR/clinic.log"
pass "clinic: the golden digest is reproduced, and the what-if is a paired difference with its SIMULATION label and its dropped runs listed"
