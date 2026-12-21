#!/usr/bin/env bash
# Runs the ChronoVault Supabase migrations + tests against plain PostgreSQL.
#
#   PGHOST=127.0.0.1 PGPORT=54329 PGUSER=postgres ./run_local.sh
#
# Creates a fresh cv_test_<random> database (superuser required: it creates
# roles), loads the test-only Supabase stubs, migrations, seed, then runs every
# tests/NN_*.sql with ON_ERROR_STOP, prints PASS/FAIL, and drops the database.
# If no server is reachable and CV_START_TEMP_CLUSTER=1, a throwaway cluster is
# started in a temp dir (port 54329) and removed afterwards.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUP="$(dirname "$HERE")"
PGBIN="${PGBIN:-$(ls -d /opt/homebrew/opt/postgresql@17/bin /usr/lib/postgresql/*/bin 2>/dev/null | head -1)}"
[ -n "$PGBIN" ] && export PATH="$PGBIN:$PATH"
export PGPORT="${PGPORT:-5432}"

TMPCLUSTER=""
if ! pg_isready -q && [ "${CV_START_TEMP_CLUSTER:-0}" = "1" ]; then
  TMPCLUSTER="$(mktemp -d /tmp/cvpg.XXXXXX)"
  initdb -D "$TMPCLUSTER/data" -U postgres --auth=trust >/dev/null
  export PGPORT=54329 PGHOST=127.0.0.1 PGUSER=postgres
  pg_ctl -D "$TMPCLUSTER/data" -o "-p $PGPORT -c listen_addresses=127.0.0.1 -k ''" -l "$TMPCLUSTER/log" -w start >/dev/null
fi
if ! pg_isready -q; then
  echo "No PostgreSQL reachable (PGHOST=${PGHOST:-local socket} PGPORT=$PGPORT). Set PGHOST/PGPORT/PGUSER or CV_START_TEMP_CLUSTER=1." >&2
  exit 2
fi

DB="cv_test_$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 8)"
cleanup() {
  psql -q -d postgres -c "drop database if exists $DB with (force)" >/dev/null 2>&1
  if [ -n "$TMPCLUSTER" ]; then pg_ctl -D "$TMPCLUSTER/data" -m fast stop >/dev/null 2>&1; rm -rf "$TMPCLUSTER"; fi
}
trap cleanup EXIT

PSQL=(psql -X -q -o /dev/null -v ON_ERROR_STOP=1 -d "$DB")
createdb "$DB" || exit 2
echo "== database $DB"

run() { # label file
  if out=$("${PSQL[@]}" -f "$2" 2>&1); then return 0; else echo "$out" | sed 's/^/   /'; return 1; fi
}

fail=0
echo "== setup"
for f in "$HERE/stubs/supabase_stubs.sql" "$SUP"/migrations/*.sql "$HERE/_helpers.sql" "$SUP/seed.sql"; do
  if run setup "$f"; then echo "  ok   $(basename "$f")"; else echo "  FAIL $(basename "$f")"; fail=1; break; fi
done

pass=0; failed=0
if [ $fail -eq 0 ]; then
  echo "== tests"
  # Seed sanity (also proves seed + migrations co-exist).
  for f in "$HERE"/[0-9][0-9]_*.sql; do
    name="$(basename "$f")"
    if run test "$f"; then echo "  PASS $name"; pass=$((pass+1)); else echo "  FAIL $name"; failed=$((failed+1)); fi
  done
fi
echo "== summary: $pass passed, $failed failed$([ $fail -ne 0 ] && echo ', setup failed')"
[ $fail -eq 0 ] && [ $failed -eq 0 ] && { echo "RESULT: PASS"; exit 0; }
echo "RESULT: FAIL"; exit 1
