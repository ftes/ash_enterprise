#!/usr/bin/env bash
# The MDM why demo (phase 1b), scripted: demo steps 1 to 4, "where did this person's value come
# from", walked on a loopback instance so a later change that breaks one fails here, loudly,
# before anyone clicks.
#
#   devenv shell -- scripts/mdm-why-demo.sh
#
# What it walks, in order (each prints PASS or stops the run with FAIL and its reason):
#
#   0. Preflight: the Postgres on $PGPORT belongs to this repository's devenv, the port and the
#      database are the demo's own.
#   1. A fresh instance: its own database, migrated and seeded with the demo tenant (the seed
#      ingests through the real path), served on 127.0.0.1 only.
#   2. The seed is idempotent: a second fill returns the same rows and writes nothing.
#   3. Demo step 1: why on a golden name: the survivorship step under the rule set's hash, the
#      source that stands, the competing statements by source and date only.
#   4. Demo step 2: why on an email, with and without scope: the sealed address is never shown;
#      the person without the rule-set grant gets one gap that names nothing; the person with
#      no grant gets what a missing value gets.
#   5. Demo step 3: a merge read from the absorbed record's recorded provenance.
#   6. Demo step 4: why on a match candidate: the scoring under the rule set the batch pinned,
#      compared values as digests only.
#   7. The steward's way in: the link on the golden record and the candidate, behind its flags,
#      opens the same answer; the assistant's explain tool on /mcp agrees.
#
# Environment:
#   WHY_PORT   the loopback port (default 4394)
#   WHY_DB     the database, created fresh and dropped at the end; its name must contain
#              "mdmwhydemo" (default ash_enterprise_mdmwhydemo)
#   WHY_KEEP   1 leaves the instance and database up at the end, for a manual look
#
# It never touches another instance, port or database, and stops only the server it started.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PORT="${WHY_PORT:-4394}"
DB="${WHY_DB:-ash_enterprise_mdmwhydemo}"
LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mdm-why-demo.XXXXXX")"
SERVER_LOG="$LOG_DIR/server.log"
SERVER_PID=""
STEP="preflight"

pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$STEP" "$1" >&2; exit 1; }

on_exit() {
  status=$?
  stop_server
  if [ "${WHY_KEEP:-0}" != 1 ] && [ -n "${DB_CREATED:-}" ]; then
    mix ecto.drop --quiet >/dev/null 2>&1 || true
  fi
  if [ "$status" -ne 0 ]; then
    printf '\nThe MDM why demo FAILED at step: %s\nLogs: %s\n' "$STEP" "$LOG_DIR" >&2
  else
    printf '\nThe MDM why demo passed. Logs: %s\n' "$LOG_DIR"
  fi
}
trap on_exit EXIT

# Only the process this run started: the listener on our port, and only if it runs from this checkout.
stop_server() {
  [ -n "$SERVER_PID" ] || return 0
  [ "${WHY_KEEP:-0}" != 1 ] || return 0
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
case "$DB" in *mdmwhydemo*) ;; *) fail "WHY_DB must contain \"provdemo\" so it can never be a shared database (got $DB)";; esac

pg_pid="$(listener_pid "$PGPORT")"
[ -n "$pg_pid" ] || fail "nothing listens on PGPORT=$PGPORT: 'devenv up -d' first"
pg_cwd="$(readlink "/proc/$pg_pid/cwd" || true)"
case "$pg_cwd" in
  */.devenv/state/postgres) ;;
  *) fail "the Postgres on :$PGPORT runs from '$pg_cwd', not a devenv cluster: another project may own the port";;
esac
[ -z "$(listener_pid "$PORT")" ] || fail "port $PORT is already taken: set WHY_PORT"
pass "Postgres on :$PGPORT is a devenv cluster ($pg_cwd); port $PORT and database $DB are the demo's own"

# --- 1. a fresh loopback instance --------------------------------------------------------------

STEP="1 instance"
export DB_NAME="$DB" PORT="$PORT" PHX_IP=127.0.0.1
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

# --- 2-7. the steps ----------------------------------------------------------------------------

STEP="2-7 why steps"
export PGHOST=127.0.0.1
mix run scripts/mdm_why_demo.exs 2>&1 | tee "$LOG_DIR/steps.log"
[ "${PIPESTATUS[0]}" -eq 0 ] || fail "a step failed; see $LOG_DIR/steps.log"
