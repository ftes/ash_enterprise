#!/usr/bin/env bash
# The verifiable-credential explain demo, scripted: a credential read in the W3C Verifiable
# Credentials 2.0 vocabulary, its valid_until corrected through it and explained down to that
# write, on a loopback instance, so a later change that breaks a step fails here.
#
#   devenv shell -- scripts/vc-explain-demo.sh
#
# What it walks, in order (each prints PASS or stops the run with FAIL and its reason):
#
#   0. Preflight: the Postgres on $PGPORT belongs to this repository's devenv, the port and the
#      database are the demo's own.
#   1. A fresh instance: its own database, migrated and seeded with the demo tenant, served on
#      127.0.0.1 only.
#   2. The coordinator reads a seeded credential as a verifiable_credential, licence number
#      included (she holds its grant), and its issuer, the credential's issuing body. The seed
#      approves no activation, and the run says so.
#   3. She corrects valid_until through the vocabulary: one audit row, `correct`, on the
#      credential.
#   4. The administrator explains valid_until: derived from the credential's expires_on, set by that correction's
#      audit row, by her, with its correlation id. Then issuer: derived from the credential's
#      issuer, set by the audit row that recorded the credential, by her; the correction
#      sent only valid_until, so it is not the issuer's write.
#   5. A status write is refused with its reason, and writes nothing.
#   6. A committee member without the licence number's grant reads it hidden, a filter on it
#      matches nothing, and explaining it is an unreadable gap naming no source row.
#
# Environment:
#   VC_DEMO_PORT  the loopback port (default 4396)
#   VC_DEMO_DB    the database, created fresh and dropped at the end; its name must contain
#                 "vcdemo" (default ash_enterprise_vcdemo)
#   VC_DEMO_KEEP  1 leaves the instance and database up at the end, for a manual look
#
# It never touches another instance, port or database, and stops only the server it started.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PORT="${VC_DEMO_PORT:-4396}"
DB="${VC_DEMO_DB:-ash_enterprise_vcdemo}"
LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vc-explain-demo.XXXXXX")"
SERVER_LOG="$LOG_DIR/server.log"
SERVER_PID=""
STEP="preflight"

pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$STEP" "$1" >&2; exit 1; }

on_exit() {
  status=$?
  stop_server
  if [ "${VC_DEMO_KEEP:-0}" != 1 ] && [ -n "${DB_CREATED:-}" ]; then
    mix ecto.drop --quiet >/dev/null 2>&1 || true
  fi
  if [ "$status" -ne 0 ]; then
    printf '\nThe verifiable-credential explain demo FAILED at step: %s\nLogs: %s\n' "$STEP" "$LOG_DIR" >&2
  else
    printf '\nThe verifiable-credential explain demo passed. Logs: %s\n' "$LOG_DIR"
  fi
}
trap on_exit EXIT

# Only the process this run started: the listener on our port, and only if it runs from this checkout.
stop_server() {
  [ -n "$SERVER_PID" ] || return 0
  [ "${VC_DEMO_KEEP:-0}" != 1 ] || return 0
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
case "$DB" in *vcdemo*) ;; *) fail "VC_DEMO_DB must contain \"vcdemo\" so it can never be a shared database (got $DB)";; esac

pg_pid="$(listener_pid "$PGPORT")"
[ -n "$pg_pid" ] || fail "nothing listens on PGPORT=$PGPORT: 'devenv up -d' first"
pg_cwd="$(readlink "/proc/$pg_pid/cwd" || true)"
case "$pg_cwd" in
  */.devenv/state/postgres) ;;
  *) fail "the Postgres on :$PGPORT runs from '$pg_cwd', not a devenv cluster: another project may own the port";;
esac
[ -z "$(listener_pid "$PORT")" ] || fail "port $PORT is already taken: set VC_DEMO_PORT"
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

# --- 2-6. the steps ----------------------------------------------------------------------------

STEP="2-6 verifiable credential steps"
export PGHOST=127.0.0.1
mix run scripts/vc_explain_demo.exs 2>&1 | tee "$LOG_DIR/steps.log"
[ "${PIPESTATUS[0]}" -eq 0 ] || fail "a step failed; see $LOG_DIR/steps.log"
