#!/usr/bin/env bash
# Concurrent-writer test for docs/db/schema.sql (ADR-109).
#
# Scenario 1: two sessions append seq 1 to the same match at once. The
# first commits; the second blocks on the primary key, then fails (23505).
# Scenario 2: a writer appends seq 5 while another holds seq 2 uncommitted;
# it waits on the match row lock, then fails with AC001.
# Either way the log never forks. Uses a throwaway database.
#
# Usage: PSQL="psql -h localhost -U postgres" docs/db/test_concurrency.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
PSQL="${PSQL:-psql}"
db="acta_concurrency_$$"

$PSQL -d postgres -qc "CREATE DATABASE $db"
trap '$PSQL -d postgres -qc "DROP DATABASE IF EXISTS $db" >/dev/null' EXIT
$PSQL -d "$db" -q -v ON_ERROR_STOP=1 -f "$here/schema.sql"

$PSQL -d "$db" -q -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO organizations (id, slug, name) VALUES ('0a000000-0000-4000-8000-000000000000', 'org-a', 'A');
INSERT INTO users (id, email, display_name) VALUES ('10000000-0000-4000-8000-000000000001', 's@example.org', 'S');
INSERT INTO teams (id, organization_id, name) VALUES
  ('20000000-0000-4000-8000-00000000000a', '0a000000-0000-4000-8000-000000000000', 'A'),
  ('20000000-0000-4000-8000-00000000000b', '0a000000-0000-4000-8000-000000000000', 'B');
INSERT INTO matches (id, organization_id, pack_id, pack_version, pack_config, team_a_id, team_b_id)
VALUES ('30000000-0000-4000-8000-000000000001', '0a000000-0000-4000-8000-000000000000', 'toy', '0.1.0',
        '{}', '20000000-0000-4000-8000-00000000000a', '20000000-0000-4000-8000-00000000000b');
INSERT INTO ingest_batches (id, match_id, user_id, received_at, event_count, accepted, duplicates, rejected)
VALUES ('50000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001', now(), 1, 1, 0, 0);
SQL

append() { # $1 = event id suffix, $2 = seconds to hold open, $3 = seq
  $PSQL -d "$db" -q -v ON_ERROR_STOP=1 <<SQL
BEGIN;
INSERT INTO events (match_id, seq, id, type, payload, recorded_at, received_at,
                    scorer_id, schema_version, batch_id)
VALUES ('30000000-0000-4000-8000-000000000001', $3, 'e0000000-0000-4000-8000-0000000000$1',
        'tick', '{}', '2026-12-05T10:00:00Z', now(),
        '10000000-0000-4000-8000-000000000001', 1, '50000000-0000-4000-8000-000000000001');
SELECT pg_sleep($2);
COMMIT;
SQL
}

fail() { echo "FAIL: $*"; exit 1; }

race() { # $1 = A's seq, $2 = B's seq, $3 = expected SQLSTATE/message fragment for B
  local t0 t1 a b_out b_status a_status
  t0=$(date +%s)
  append "${1}1" 2 "$1" > /dev/null 2>&1 & a=$!
  sleep 0.5
  set +e
  b_out="$(append "${2}2" 0 "$2" 2>&1)"; b_status=$?
  wait "$a"; a_status=$?
  set -e
  t1=$(date +%s)
  [ "$a_status" -eq 0 ] || fail "writer A (seq $1) should commit"
  [ "$b_status" -ne 0 ] || fail "writer B (seq $2) should fail"
  grep -q "$3" <<<"$b_out" || fail "writer B (seq $2) wrong error: $b_out"
  [ $((t1 - t0)) -ge 2 ] || fail "writer B did not wait for A"
  echo "ok   A committed seq $1; B (seq $2) waited, then failed: $(grep -m1 -o 'ERROR: .*' <<<"$b_out")"
}

race 1 1 "duplicate key value violates unique constraint \"events_pkey\""
race 2 5 "expects seq 3 next"

state="$($PSQL -d "$db" -Atc "SELECT count(*) || ':' || max(seq) || ':' || (SELECT last_seq FROM matches) FROM events")"
[ "$state" = "2:2:2" ] || fail "expected events seq 1..2 and last_seq 2, got $state"
echo "ok   log is seq 1..2 with last_seq 2 (no fork)"
echo "concurrency test: passed"
