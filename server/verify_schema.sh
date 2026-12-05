#!/bin/sh
# S1.1 exit test: Ecto migrations must reproduce docs/db/schema.sql exactly.
#
#  1. Apply docs/db/schema.sql to a reference database.
#  2. Apply Ecto migrations to the MIX_ENV=test database (dropped first).
#  3. docs/db/test_schema.sql (35 checks) must pass against BOTH databases.
#  4. `pg_dump --schema-only` of both databases must be identical.
#
# Usage (from anywhere): sh server/verify_schema.sh
# Env: PGHOST, PGPORT, PGUSER, PGPASSWORD (like psql).
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/server"

ref_db="acta_ref_$$"
mig_db_env="test"   # acta_test from config/test.exs

cleanup() {
  dropdb --if-exists "$ref_db" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "==> reference database: apply docs/db/schema.sql"
createdb "$ref_db"
psql -d "$ref_db" -v ON_ERROR_STOP=1 -q -f "$root/docs/db/schema.sql"

echo "==> migrated database: mix ecto.migrate (test env)"
MIX_ENV=$mig_db_env mix ecto.drop --quiet
MIX_ENV=$mig_db_env mix ecto.create --quiet
MIX_ENV=$mig_db_env mix ecto.migrate

echo "==> behavioural checks (docs/db/test_schema.sql) against reference"
psql -d "$ref_db" -v ON_ERROR_STOP=1 -f "$root/docs/db/test_schema.sql" >/dev/null

echo "==> behavioural checks (docs/db/test_schema.sql) against migrations"
MIX_ENV=$mig_db_env psql -d acta_test -v ON_ERROR_STOP=1 -f "$root/docs/db/test_schema.sql" >/dev/null

echo "==> pg_dump --schema-only diff"
# --exclude-table: Ecto's schema_migrations bookkeeping lives only in the
#   migrated database and is not part of the reference schema.
# awk: pg_dump >= 17.12 emits random \restrict / \unrestrict tokens.
pg_dump --schema-only --no-owner --exclude-table=schema_migrations "$ref_db" |
  awk '!/^(\\restrict|\\unrestrict)/' > /tmp/acta_ref_$$.sql
pg_dump --schema-only --no-owner --exclude-table=schema_migrations acta_test |
  awk '!/^(\\restrict|\\unrestrict)/' > /tmp/acta_mig_$$.sql
if diff -u /tmp/acta_ref_$$.sql /tmp/acta_mig_$$.sql; then
  echo "schema check: migrated schema is identical to docs/db/schema.sql"
else
  echo "schema check FAILED: migrated schema differs from docs/db/schema.sql" >&2
  cp /tmp/acta_ref_$$.sql /tmp/acta_mig_$$.sql . 2>/dev/null || true
  exit 1
fi
rm -f /tmp/acta_ref_$$.sql /tmp/acta_mig_$$.sql
