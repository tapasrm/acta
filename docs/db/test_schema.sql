-- Behavioural tests for docs/db/schema.sql.
--
-- Run against a database where schema.sql has been applied:
--   psql -v ON_ERROR_STOP=1 -f docs/db/test_schema.sql
-- Everything runs in one transaction and is rolled back. Any failed
-- expectation raises and aborts the run. The concurrent-writer test needs
-- two sessions and lives in test_concurrency.sh.

\set QUIET on
\o /dev/null
BEGIN;

-- expect_error(sql, sqlstate): the statement must fail with exactly that code.
CREATE FUNCTION pg_temp.expect_error(stmt text, want text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE <> want THEN
      RAISE EXCEPTION 'expected % but got % (%) for: %', want, SQLSTATE, SQLERRM, stmt;
    END IF;
    RAISE NOTICE 'ok   % rejects: %', want, left(regexp_replace(stmt, '\s+', ' ', 'g'), 70);
    RETURN;
  END;
  RAISE EXCEPTION 'expected % but statement succeeded: %', want, stmt;
END $$;

CREATE FUNCTION pg_temp.expect(ok boolean, what text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT ok THEN RAISE EXCEPTION 'failed: %', what; END IF;
  RAISE NOTICE 'ok   %', what;
END $$;

-- Fixture ids: 0a = org A, 0b = org B, 1x = users, 2x = teams, 3x = matches.
INSERT INTO organizations (id, slug, name) VALUES
  ('0a000000-0000-4000-8000-000000000000', 'org-a', 'Org A'),
  ('0b000000-0000-4000-8000-000000000000', 'org-b', 'Org B');
INSERT INTO users (id, email, display_name) VALUES
  ('10000000-0000-4000-8000-000000000001', 'scorer@example.org', 'Scorer');
INSERT INTO teams (id, organization_id, name) VALUES
  ('20000000-0000-4000-8000-00000000000a', '0a000000-0000-4000-8000-000000000000', 'Team A'),
  ('20000000-0000-4000-8000-00000000000b', '0a000000-0000-4000-8000-000000000000', 'Team B'),
  ('20000000-0000-4000-8000-0000000000bb', '0b000000-0000-4000-8000-000000000000', 'Other org team');
INSERT INTO competitions (id, organization_id, slug, name, pack_id, pack_version) VALUES
  ('40000000-0000-4000-8000-00000000000b', '0b000000-0000-4000-8000-000000000000',
   'cup-b', 'Cup B', 'toy', '0.1.0');
INSERT INTO matches (id, organization_id, pack_id, pack_version, pack_config, team_a_id, team_b_id)
SELECT m::uuid, '0a000000-0000-4000-8000-000000000000', 'toy', '0.1.0',
       '{"periods":2,"period_seconds":30}',
       '20000000-0000-4000-8000-00000000000a', '20000000-0000-4000-8000-00000000000b'
FROM unnest(ARRAY['30000000-0000-4000-8000-000000000001',
                  '30000000-0000-4000-8000-000000000002']) AS m;
INSERT INTO ingest_batches (id, match_id, user_id, received_at, event_count, accepted, duplicates, rejected)
VALUES ('50000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001', now(), 3, 3, 0, 0),
       ('50000000-0000-4000-8000-000000000002', '30000000-0000-4000-8000-000000000002',
        '10000000-0000-4000-8000-000000000001', now(), 1, 1, 0, 0);

-- ev(match, seq, id, type, supersedes, payload): insert one event row.
CREATE FUNCTION pg_temp.ev(m text, s bigint, i text, t text, sup text DEFAULT NULL,
                           p jsonb DEFAULT '{"seconds":5}') RETURNS void
LANGUAGE sql AS $$
  INSERT INTO events (match_id, seq, id, type, payload, recorded_at, received_at,
                      scorer_id, supersedes, schema_version, batch_id)
  VALUES (m::uuid, s, i::uuid, t, p, '2026-12-05T10:00:00+05:30', now(),
          '10000000-0000-4000-8000-000000000001', sup::uuid, 1,
          ('50000000-0000-4000-8000-00000000000' || right(m, 1))::uuid);
$$;

\set m1 '''30000000-0000-4000-8000-000000000001'''
\set m2 '''30000000-0000-4000-8000-000000000002'''

-- Contiguous seq; a multi-row insert may correct an event from the same statement.
INSERT INTO events (match_id, seq, id, type, payload, recorded_at, received_at,
                    scorer_id, supersedes, schema_version, batch_id)
SELECT '30000000-0000-4000-8000-000000000001', s, ('e0000000-0000-4000-8000-00000000000' || s)::uuid,
       t, p::jsonb, '2026-12-05T10:00:00.1+05:30', now(),
       '10000000-0000-4000-8000-000000000001', sup::uuid, 1,
       '50000000-0000-4000-8000-000000000001'
FROM (VALUES (1, 'tick', '{"seconds":5}', NULL),
             (2, 'tick', '{"seconds":7}', NULL),
             (3, 'void', '{}', 'e0000000-0000-4000-8000-000000000001')) AS v(s, t, p, sup);
SELECT pg_temp.expect((SELECT last_seq FROM matches WHERE id = :m1) = 3,
                      'batch of 3 (incl. void of seq 1) accepted; last_seq advanced to 3');
SELECT pg_temp.expect((SELECT recorded_at FROM events WHERE match_id = :m1 AND seq = 1)
                      = '2026-12-05T10:00:00.1+05:30', 'recorded_at stored verbatim');

-- seq rules (single writer / contiguity).
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 5, %L, ''tick'')', :m1,
       'e0000000-0000-4000-8000-0000000000f5'), 'AC001');
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 3, %L, ''tick'')', :m1,
       'e0000000-0000-4000-8000-0000000000f3'), '23505');
SELECT pg_temp.expect_error(format($q$
  INSERT INTO events (match_id, seq, id, type, payload, recorded_at, received_at,
                      scorer_id, schema_version, batch_id)
  SELECT %L, s, gen_random_uuid(), 'tick', '{}', '2026-12-05T10:00:00Z', now(),
         '10000000-0000-4000-8000-000000000001', 1, '50000000-0000-4000-8000-000000000001'
  FROM unnest(ARRAY[4, 6]) s$q$, :m1), 'AC001');

-- Idempotency key is per match.
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 4, %L, ''tick'')', :m1,
       'e0000000-0000-4000-8000-000000000001'), '23505');
SELECT pg_temp.ev(:m2, 1, 'e0000000-0000-4000-8000-000000000001', 'tick');
SELECT pg_temp.expect(true, 'same event id accepted in a different match');

-- Corrections must target an event of the same match.
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 4, %L, ''void'', %L, ''{}'')', :m1,
       'e0000000-0000-4000-8000-0000000000a4', 'e0000000-0000-4000-8000-0000000000ff'), '23503');
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 2, %L, ''void'', %L, ''{}'')', :m2,
       'e0000000-0000-4000-8000-0000000000b2', 'e0000000-0000-4000-8000-000000000002'), '23503');
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 4, %L, ''void'', NULL, ''{}'')', :m1,
       'e0000000-0000-4000-8000-0000000000a5'), '23514');
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 4, %L, ''tick'', %L)', :m1,
       'e0000000-0000-4000-8000-0000000000a6', 'e0000000-0000-4000-8000-0000000000a6'), '23514');
SELECT pg_temp.expect_error(format('SELECT pg_temp.ev(%L, 4, %L, ''tick'', NULL, ''[1]'')', :m1,
       'e0000000-0000-4000-8000-0000000000a7'), '23514');

-- The log is append-only.
SELECT pg_temp.expect_error('UPDATE events SET payload = ''{}'' WHERE seq = 1', 'AC002');
SELECT pg_temp.expect_error('DELETE FROM events WHERE seq = 2', 'AC002');
SELECT pg_temp.expect_error('TRUNCATE events CASCADE', 'AC002');
SELECT pg_temp.expect_error('DELETE FROM ingest_batches', 'AC002');

-- matches: last_seq owned by the events trigger; pack pinned after first event.
SELECT pg_temp.expect_error(format('UPDATE matches SET last_seq = 10 WHERE id = %L', :m1), 'AC003');
SELECT pg_temp.expect_error(format(
  'UPDATE matches SET pack_config = ''{"periods":1,"period_seconds":30}'' WHERE id = %L', :m1), 'AC004');
INSERT INTO matches (id, organization_id, pack_id, pack_version, pack_config, team_a_id, team_b_id)
VALUES ('30000000-0000-4000-8000-000000000003', '0a000000-0000-4000-8000-000000000000', 'toy', '0.1.0',
        '{}', '20000000-0000-4000-8000-00000000000a', '20000000-0000-4000-8000-00000000000b');
UPDATE matches SET pack_version = '0.2.0' WHERE id = '30000000-0000-4000-8000-000000000003';
UPDATE matches SET status = 'live' WHERE id = :m1;
SELECT pg_temp.expect(true, 'pack editable before first event; status editable any time');

-- Rejections: only resolution columns change; never deleted.
INSERT INTO ingest_rejections (batch_id, match_id, position, raw, code, message)
VALUES ('50000000-0000-4000-8000-000000000001', :m1, 0, '{"id":"x"}', 'E_BAD_ENVELOPE', 'bad');
UPDATE ingest_rejections SET resolved_at = now(), resolution = 'discarded',
       resolved_by = '10000000-0000-4000-8000-000000000001';
SELECT pg_temp.expect(true, 'rejection resolved');
SELECT pg_temp.expect_error('UPDATE ingest_rejections SET raw = ''{}''', 'AC002');
SELECT pg_temp.expect_error('DELETE FROM ingest_rejections', 'AC002');
SELECT pg_temp.expect_error(
  'UPDATE ingest_rejections SET resolved_at = NULL', '23514');
UPDATE ingest_rejections SET resolved_at = now() - interval '181 days';
DELETE FROM ingest_rejections;
SELECT pg_temp.expect((SELECT count(*) FROM ingest_rejections) = 0,
                      'rejection resolved >180 days ago may be pruned (retention)');

-- Batch counters must add up.
SELECT pg_temp.expect_error(format($q$
  INSERT INTO ingest_batches (match_id, user_id, received_at, event_count, accepted, duplicates, rejected)
  VALUES (%L, '10000000-0000-4000-8000-000000000001', now(), 3, 1, 1, 0)$q$, :m1), '23514');

-- Role grants: one principal, valid scope, same tenant.
SELECT pg_temp.expect_error($q$
  INSERT INTO role_grants (organization_id, role, granted_by)
  VALUES ('0a000000-0000-4000-8000-000000000000', 'scorer', '10000000-0000-4000-8000-000000000001')$q$,
  '23514');
SELECT pg_temp.expect_error($q$
  INSERT INTO role_grants (organization_id, user_id, role, granted_by)
  VALUES ('0a000000-0000-4000-8000-000000000000', '10000000-0000-4000-8000-000000000001',
          'team_manager', '10000000-0000-4000-8000-000000000001')$q$, '23514');
SELECT pg_temp.expect_error($q$
  INSERT INTO role_grants (organization_id, user_id, role, competition_id, granted_by)
  VALUES ('0a000000-0000-4000-8000-000000000000', '10000000-0000-4000-8000-000000000001',
          'scorer', '40000000-0000-4000-8000-00000000000b',
          '10000000-0000-4000-8000-000000000001')$q$, '23503');
INSERT INTO role_grants (organization_id, user_id, role, match_id, granted_by)
VALUES ('0a000000-0000-4000-8000-000000000000', '10000000-0000-4000-8000-000000000001',
        'scorer', :m1, '10000000-0000-4000-8000-000000000001');
SELECT pg_temp.expect(true, 'match-scoped scorer grant accepted');

-- Matches cannot reference another tenant's team.
SELECT pg_temp.expect_error($q$
  INSERT INTO matches (organization_id, pack_id, pack_version, pack_config, team_a_id, team_b_id)
  VALUES ('0a000000-0000-4000-8000-000000000000', 'toy', '0.1.0', '{}',
          '20000000-0000-4000-8000-00000000000a', '20000000-0000-4000-8000-0000000000bb')$q$, '23503');

-- Registry constraints.
SELECT pg_temp.expect_error(
  'INSERT INTO users (email, display_name) VALUES (''Mixed@Example.org'', ''x'')', '23514');
SELECT pg_temp.expect_error($q$
  INSERT INTO players (organization_id, display_name, is_minor, visibility, photo_url)
  VALUES ('0a000000-0000-4000-8000-000000000000', 'Kid', true, 'public', 'https://x/p.jpg')$q$,
  '23514');

-- Lease history is append-only.
INSERT INTO lease_history (match_id, epoch, action, holder_user_id, actor_user_id)
VALUES (:m1, 1, 'acquire', '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001');
SELECT pg_temp.expect_error('UPDATE lease_history SET epoch = 2', 'AC002');

-- Defence in depth: the app role cannot mutate the log even without triggers.
SET LOCAL ROLE acta_app;
SELECT pg_temp.expect_error('UPDATE events SET type = ''x''', '42501');
SELECT pg_temp.expect_error('DELETE FROM audit_log', '42501');
RESET ROLE;

\echo 'schema tests: all expectations passed'
ROLLBACK;