-- Acta server database schema (reference DDL).
--
-- Target: PostgreSQL 16+. Ecto migrations in server/priv/repo/migrations
-- must reproduce this file; CI diffs `pg_dump --schema-only` of a migrated
-- database against it (plan-server.md, step S1.1).
--
-- Conventions
--   * uuid primary keys (gen_random_uuid()); event ids are client-generated.
--   * No extensions required (stock PostgreSQL). Emails and slugs are
--     stored lowercase (CHECKed) instead of using citext.
--   * timestamptz everywhere; text + CHECK instead of enum types (cheap to
--     extend without a migration lock).
--   * Tenancy: every org-owned row carries organization_id; composite FKs
--     (organization_id, id) keep cross-table references inside one tenant.
--   * Append-only tables (events, ingest_batches, ingest_rejections core
--     columns, lease_history, audit_log) are guarded by triggers and by
--     REVOKE on the application role.
--   * Event payloads reference players/teams by id only, never by name, so
--     privacy controls (players.visibility) apply at publish time and a
--     player can be anonymized without touching the immutable log.
--
-- Decisions: ADR-102 (amended by ADR-109), ADR-109..ADR-114.

-- ---------------------------------------------------------------------------
-- Shared trigger functions
-- ---------------------------------------------------------------------------

-- Reject UPDATE/DELETE/TRUNCATE on append-only tables.
CREATE FUNCTION forbid_mutation() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '% is append-only (% rejected)', TG_TABLE_NAME, TG_OP
    USING ERRCODE = 'AC002';
END $$;

-- ---------------------------------------------------------------------------
-- Tenancy, identity, access
-- ---------------------------------------------------------------------------

CREATE TABLE organizations (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug        text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  name        text NOT NULL CHECK (name <> ''),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE users (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email              text NOT NULL UNIQUE CHECK (email = lower(email) AND email LIKE '%_@_%'),
  display_name       text NOT NULL CHECK (display_name <> ''),
  hashed_password    text,                      -- null for OAuth-only users
  email_confirmed_at timestamptz,
  disabled_at        timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);

-- OAuth identities (spec §11: email/OAuth).
CREATE TABLE user_identities (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  provider      text NOT NULL,
  provider_uid  text NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider, provider_uid)
);

-- Session / email-confirmation / reset tokens (phx.gen.auth layout).
-- Only hashes are stored.
CREATE TABLE user_tokens (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token_hash  bytea NOT NULL,
  context     text NOT NULL CHECK (context IN ('session', 'confirm', 'reset', 'change_email')),
  sent_to     text,
  created_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (context, token_hash)
);
CREATE INDEX user_tokens_user_idx ON user_tokens (user_id);

-- Owners and members of an organization. Narrower roles live in role_grants.
CREATE TABLE organization_members (
  organization_id uuid NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role            text NOT NULL CHECK (role IN ('owner', 'member')),
  created_at      timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (organization_id, user_id)
);
CREATE INDEX organization_members_user_idx ON organization_members (user_id);

-- ---------------------------------------------------------------------------
-- Registry: venues, teams, players (shared across sports, spec §5)
-- ---------------------------------------------------------------------------

CREATE TABLE venues (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  name            text NOT NULL CHECK (name <> ''),
  city            text,
  country_code    char(2) CHECK (country_code ~ '^[A-Z]{2}$'),
  timezone        text,                              -- IANA name
  latitude        numeric(9, 6) CHECK (latitude BETWEEN -90 AND 90),
  longitude       numeric(9, 6) CHECK (longitude BETWEEN -180 AND 180),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id)
);

CREATE TABLE teams (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  name            text NOT NULL CHECK (name <> ''),
  short_name      text CHECK (char_length(short_name) BETWEEN 1 AND 8),
  sport           text,                              -- pack id, null = any
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id)
);

-- Minor-player privacy is part of the v1 model (spec §11): publishing reads
-- `visibility`; `is_minor` forces a non-public default in the app.
CREATE TABLE players (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  given_name      text,
  family_name     text,
  display_name    text NOT NULL CHECK (display_name <> ''),
  date_of_birth   date,
  is_minor        boolean NOT NULL DEFAULT false,
  visibility      text NOT NULL DEFAULT 'public'
                  CHECK (visibility IN ('public', 'initials', 'hidden')),
  photo_url       text,
  merged_into_id  uuid REFERENCES players(id),       -- dedupe (spec §15 Q5)
  anonymized_at   timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id),
  CHECK (merged_into_id IS DISTINCT FROM id),
  CHECK (NOT is_minor OR visibility <> 'public' OR photo_url IS NULL)
);

CREATE TABLE memberships (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  team_id     uuid NOT NULL REFERENCES teams(id),
  player_id   uuid NOT NULL REFERENCES players(id),
  role        text NOT NULL DEFAULT 'player'
              CHECK (role IN ('player', 'captain', 'vice_captain', 'keeper', 'coach')),
  shirt_number integer CHECK (shirt_number BETWEEN 0 AND 999),
  valid_from  date NOT NULL DEFAULT current_date,
  valid_to    date,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (valid_to IS NULL OR valid_to >= valid_from),
  UNIQUE (team_id, player_id, valid_from)
);
CREATE INDEX memberships_player_idx ON memberships (player_id);

-- ---------------------------------------------------------------------------
-- Competitions, stages, fixtures (spec §7)
-- ---------------------------------------------------------------------------

CREATE TABLE competitions (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  slug            text NOT NULL CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,62}$'),
  name            text NOT NULL CHECK (name <> ''),
  pack_id         text NOT NULL,                     -- e.g. 'cricket'
  pack_version    text NOT NULL,                     -- default for new matches
  default_config  jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(default_config) = 'object'),
  points_rules    jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(points_rules) = 'object'),
  -- Ordered tiebreaker list, e.g. ["points","head_to_head","net_run_rate"].
  tiebreakers     jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(tiebreakers) = 'array'),
  status          text NOT NULL DEFAULT 'draft'
                  CHECK (status IN ('draft', 'published', 'in_progress', 'completed', 'archived')),
  visibility      text NOT NULL DEFAULT 'public'
                  CHECK (visibility IN ('public', 'unlisted', 'private')),
  season          text,
  starts_on       date,
  ends_on         date,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, slug),
  UNIQUE (organization_id, id),
  CHECK (ends_on IS NULL OR starts_on IS NULL OR ends_on >= starts_on)
);

CREATE TABLE stages (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  competition_id  uuid NOT NULL REFERENCES competitions(id) ON DELETE CASCADE,
  name            text NOT NULL CHECK (name <> ''),
  kind            text NOT NULL
                  CHECK (kind IN ('round_robin', 'groups', 'knockout', 'league_playoffs')),
  ordinal         integer NOT NULL CHECK (ordinal >= 1),
  config          jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(config) = 'object'),
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (competition_id, ordinal)
);

-- Teams entered in a stage; group_label '' when the stage has no groups.
CREATE TABLE stage_entries (
  stage_id     uuid NOT NULL REFERENCES stages(id) ON DELETE CASCADE,
  team_id      uuid NOT NULL REFERENCES teams(id),
  group_label  text NOT NULL DEFAULT '',
  seed         integer CHECK (seed >= 1),
  PRIMARY KEY (stage_id, team_id)
);

CREATE TABLE fixtures (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  competition_id        uuid NOT NULL REFERENCES competitions(id),
  stage_id              uuid NOT NULL REFERENCES stages(id),
  round                 integer NOT NULL CHECK (round >= 1),
  group_label           text NOT NULL DEFAULT '',
  home_team_id          uuid REFERENCES teams(id),   -- null until known (knockout)
  away_team_id          uuid REFERENCES teams(id),
  -- Knockout progression: "winner/loser of fixture X" fills a side.
  home_from_fixture_id  uuid REFERENCES fixtures(id),
  home_from_outcome     text CHECK (home_from_outcome IN ('winner', 'loser')),
  away_from_fixture_id  uuid REFERENCES fixtures(id),
  away_from_outcome     text CHECK (away_from_outcome IN ('winner', 'loser')),
  venue_id              uuid REFERENCES venues(id),
  scheduled_at          timestamptz,
  status                text NOT NULL DEFAULT 'scheduled'
                        CHECK (status IN ('scheduled', 'postponed', 'cancelled', 'played')),
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CHECK (home_team_id IS DISTINCT FROM away_team_id OR home_team_id IS NULL),
  CHECK ((home_from_fixture_id IS NULL) = (home_from_outcome IS NULL)),
  CHECK ((away_from_fixture_id IS NULL) = (away_from_outcome IS NULL))
);
CREATE INDEX fixtures_competition_idx ON fixtures (competition_id, stage_id, round);
CREATE INDEX fixtures_scheduled_idx ON fixtures (scheduled_at) WHERE status = 'scheduled';

-- ---------------------------------------------------------------------------
-- Matches
-- ---------------------------------------------------------------------------

-- pack_id/pack_version/pack_config are pinned once the first event lands
-- (ADR-114): replay must run the same rules forever. last_seq is owned by
-- the events trigger and is the single-writer guard (ADR-109).
CREATE TABLE matches (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  competition_id  uuid,
  fixture_id      uuid UNIQUE REFERENCES fixtures(id),  -- null = friendly
  pack_id         text NOT NULL,
  pack_version    text NOT NULL,
  pack_config     jsonb NOT NULL CHECK (jsonb_typeof(pack_config) = 'object'),
  team_a_id       uuid NOT NULL,
  team_b_id       uuid NOT NULL,
  venue_id        uuid,
  scheduled_at    timestamptz,
  -- not_started | live | completed come from the pack's views (ADR-111);
  -- abandoned is set by an organizer.
  status          text NOT NULL DEFAULT 'not_started'
                  CHECK (status IN ('not_started', 'live', 'completed', 'abandoned')),
  last_seq        bigint NOT NULL DEFAULT 0 CHECK (last_seq >= 0),
  started_at      timestamptz,
  ended_at        timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id),
  CHECK (team_a_id <> team_b_id),
  FOREIGN KEY (organization_id, competition_id) REFERENCES competitions (organization_id, id),
  FOREIGN KEY (organization_id, team_a_id) REFERENCES teams (organization_id, id),
  FOREIGN KEY (organization_id, team_b_id) REFERENCES teams (organization_id, id),
  FOREIGN KEY (organization_id, venue_id) REFERENCES venues (organization_id, id)
);
CREATE INDEX matches_competition_idx ON matches (competition_id);
CREATE INDEX matches_live_idx ON matches (status) WHERE status = 'live';

CREATE FUNCTION matches_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  -- last_seq may only move via the events trigger (nested trigger depth).
  IF NEW.last_seq IS DISTINCT FROM OLD.last_seq AND pg_trigger_depth() < 2 THEN
    RAISE EXCEPTION 'matches.last_seq is maintained by the events table'
      USING ERRCODE = 'AC003';
  END IF;
  IF OLD.last_seq > 0 AND (NEW.pack_id, NEW.pack_version, NEW.pack_config)
       IS DISTINCT FROM (OLD.pack_id, OLD.pack_version, OLD.pack_config) THEN
    RAISE EXCEPTION 'match % has events; pack_id/pack_version/pack_config are pinned', OLD.id
      USING ERRCODE = 'AC004';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER matches_guard BEFORE UPDATE ON matches
  FOR EACH ROW EXECUTE FUNCTION matches_guard();

CREATE TABLE match_officials (
  id        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  match_id  uuid NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
  user_id   uuid REFERENCES users(id),
  name      text NOT NULL CHECK (name <> ''),
  role      text NOT NULL CHECK (role IN ('umpire', 'referee', 'assistant_referee',
                                          'fourth_official', 'match_referee', 'other'))
);
CREATE INDEX match_officials_match_idx ON match_officials (match_id);

-- ---------------------------------------------------------------------------
-- Device/embed tokens and scoped roles (spec §5, §11; ADR-107)
-- ---------------------------------------------------------------------------

CREATE TABLE api_tokens (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  user_id         uuid REFERENCES users(id),        -- device tokens act for a user
  kind            text NOT NULL CHECK (kind IN ('device', 'embed', 'service')),
  name            text NOT NULL CHECK (name <> ''),
  token_hash      bytea NOT NULL UNIQUE,
  competition_id  uuid,
  match_id        uuid,
  created_by      uuid NOT NULL REFERENCES users(id),
  expires_at      timestamptz,
  revoked_at      timestamptz,
  last_used_at    timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization_id, id),
  CHECK (kind <> 'device' OR user_id IS NOT NULL),
  CHECK (kind <> 'embed' OR user_id IS NULL),
  FOREIGN KEY (organization_id, competition_id) REFERENCES competitions (organization_id, id),
  FOREIGN KEY (organization_id, match_id) REFERENCES matches (organization_id, id)
);

-- One grant = one principal (user or token), one role, one scope. A grant
-- with no competition/match/team is organization-wide.
CREATE TABLE role_grants (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  organization_id uuid NOT NULL REFERENCES organizations(id),
  user_id         uuid REFERENCES users(id),
  api_token_id    uuid,
  role            text NOT NULL
                  CHECK (role IN ('organizer', 'scorer', 'team_manager', 'viewer')),
  competition_id  uuid,
  match_id        uuid,
  team_id         uuid,
  granted_by      uuid NOT NULL REFERENCES users(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  revoked_at      timestamptz,
  CHECK (num_nonnulls(user_id, api_token_id) = 1),
  CHECK (num_nonnulls(competition_id, match_id, team_id) <= 1),
  CHECK (role <> 'team_manager' OR team_id IS NOT NULL),
  CHECK (role NOT IN ('scorer', 'organizer') OR team_id IS NULL),
  FOREIGN KEY (organization_id, api_token_id) REFERENCES api_tokens (organization_id, id),
  FOREIGN KEY (organization_id, competition_id) REFERENCES competitions (organization_id, id),
  FOREIGN KEY (organization_id, match_id) REFERENCES matches (organization_id, id),
  FOREIGN KEY (organization_id, team_id) REFERENCES teams (organization_id, id)
);
CREATE INDEX role_grants_user_idx ON role_grants (user_id) WHERE revoked_at IS NULL;
CREATE INDEX role_grants_token_idx ON role_grants (api_token_id) WHERE revoked_at IS NULL;
CREATE INDEX role_grants_match_idx ON role_grants (match_id) WHERE revoked_at IS NULL;

-- ---------------------------------------------------------------------------
-- Scorer lease (spec §8 step 5; ADR-110)
-- ---------------------------------------------------------------------------

-- Current lease, one row per match. `epoch` increases only on takeover;
-- the same holder renewing or re-acquiring after expiry keeps its epoch, so
-- an offline scorer's queued events stay valid unless someone took over.
CREATE TABLE scorer_leases (
  match_id        uuid PRIMARY KEY REFERENCES matches(id),
  epoch           bigint NOT NULL CHECK (epoch >= 1),
  holder_user_id  uuid NOT NULL REFERENCES users(id),
  holder_token_id uuid REFERENCES api_tokens(id),
  acquired_at     timestamptz NOT NULL,
  renewed_at      timestamptz NOT NULL,
  expires_at      timestamptz NOT NULL,
  released_at     timestamptz,
  CHECK (expires_at > renewed_at)
);

CREATE TABLE lease_history (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  match_id        uuid NOT NULL REFERENCES matches(id),
  epoch           bigint NOT NULL,
  action          text NOT NULL CHECK (action IN ('acquire', 'takeover', 'release', 'expire')),
  holder_user_id  uuid NOT NULL REFERENCES users(id),
  holder_token_id uuid REFERENCES api_tokens(id),
  actor_user_id   uuid NOT NULL REFERENCES users(id),
  reason          text,
  at              timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX lease_history_match_idx ON lease_history (match_id, id);
CREATE TRIGGER lease_history_append_only BEFORE UPDATE OR DELETE ON lease_history
  FOR EACH ROW EXECUTE FUNCTION forbid_mutation();
CREATE TRIGGER lease_history_no_truncate BEFORE TRUNCATE ON lease_history
  FOR EACH STATEMENT EXECUTE FUNCTION forbid_mutation();

-- ---------------------------------------------------------------------------
-- Event store (spec §6.1; ADR-102 amended by ADR-109)
-- ---------------------------------------------------------------------------

-- One row per ingest request: who sent it, under which lease, with what
-- result. Links every stored event to a principal (audit, spec §11).
CREATE TABLE ingest_batches (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  match_id        uuid NOT NULL REFERENCES matches(id),
  user_id         uuid REFERENCES users(id),
  api_token_id    uuid REFERENCES api_tokens(id),
  lease_epoch     bigint,
  received_at     timestamptz NOT NULL,
  event_count     integer NOT NULL CHECK (event_count >= 0),
  accepted        integer NOT NULL CHECK (accepted >= 0),
  duplicates      integer NOT NULL CHECK (duplicates >= 0),
  rejected        integer NOT NULL CHECK (rejected >= 0),
  client_ip       inet,
  user_agent      text,
  CHECK (accepted + duplicates + rejected = event_count),
  CHECK (num_nonnulls(user_id, api_token_id) >= 1)
);
CREATE INDEX ingest_batches_match_idx ON ingest_batches (match_id, received_at);
CREATE TRIGGER ingest_batches_append_only BEFORE UPDATE OR DELETE ON ingest_batches
  FOR EACH ROW EXECUTE FUNCTION forbid_mutation();
CREATE TRIGGER ingest_batches_no_truncate BEFORE TRUNCATE ON ingest_batches
  FOR EACH STATEMENT EXECUTE FUNCTION forbid_mutation();

-- Canonical envelopes as produced by the engine (ADR-007). Columns map 1:1
-- to envelope fields so the server can rebuild the exact JSON the engine
-- stored:
--   recorded_at  verbatim client text (a fact; never reformatted);
--   received_at  server-stamped, always formatted
--                YYYY-MM-DDTHH:MM:SS.ffffffZ (microseconds, UTC), which
--                timestamptz round-trips exactly.
-- Partitioning by hash(match_id) later keeps the (match_id, ...) keys valid.
CREATE TABLE events (
  match_id        uuid NOT NULL REFERENCES matches(id),
  seq             bigint NOT NULL CHECK (seq >= 1),
  id              uuid NOT NULL,
  type            text NOT NULL CHECK (type <> ''),
  payload         jsonb NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
  clock           jsonb CHECK (clock IS NULL OR jsonb_typeof(clock) = 'object'),
  recorded_at     text NOT NULL,
  received_at     timestamptz NOT NULL,
  scorer_id       uuid NOT NULL,   -- no FK: the log outlives user rows
  supersedes      uuid,
  schema_version  integer NOT NULL CHECK (schema_version >= 1),
  batch_id        uuid NOT NULL REFERENCES ingest_batches(id),
  PRIMARY KEY (match_id, seq),
  UNIQUE (match_id, id),
  -- A correction must name an event already in this match's log.
  FOREIGN KEY (match_id, supersedes) REFERENCES events (match_id, id),
  CHECK (supersedes IS DISTINCT FROM id),
  CHECK (type <> 'void' OR supersedes IS NOT NULL)
);
CREATE INDEX events_batch_idx ON events (batch_id);

-- Enforce contiguous seq and a single writer, once per statement: lock each
-- touched match row, require the inserted seqs to be exactly
-- last_seq+1 .. last_seq+n (the primary key already rules out repeats), and
-- advance last_seq. Racing writers either collide on the primary key
-- (23505) or wait on the row lock and then fail here (AC001); the log never
-- forks. Statement-level so a large offline sync stays linear.
CREATE FUNCTION events_check_seq() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  r        record;
  current  bigint;
BEGIN
  FOR r IN
    SELECT match_id, min(seq) AS lo, max(seq) AS hi, count(*) AS n
    FROM new_events GROUP BY match_id ORDER BY match_id   -- stable lock order
  LOOP
    SELECT last_seq INTO current FROM matches WHERE id = r.match_id FOR UPDATE;
    IF r.lo <> current + 1 OR r.n <> r.hi - r.lo + 1 THEN
      RAISE EXCEPTION 'match % expects seq % next (contiguous), got % rows in %..%',
        r.match_id, current + 1, r.n, r.lo, r.hi
        USING ERRCODE = 'AC001';
    END IF;
    UPDATE matches SET last_seq = r.hi WHERE id = r.match_id;
  END LOOP;
  RETURN NULL;
END $$;

CREATE TRIGGER events_check_seq AFTER INSERT ON events
  REFERENCING NEW TABLE AS new_events
  FOR EACH STATEMENT EXECUTE FUNCTION events_check_seq();
CREATE TRIGGER events_append_only BEFORE UPDATE OR DELETE ON events
  FOR EACH ROW EXECUTE FUNCTION forbid_mutation();
CREATE TRIGGER events_no_truncate BEFORE TRUNCATE ON events
  FOR EACH STATEMENT EXECUTE FUNCTION forbid_mutation();

-- Rejected events are never silently dropped (spec §8; ADR-113). Raw input
-- is kept for scorer/organizer review; only the resolution columns change.
CREATE TABLE ingest_rejections (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  batch_id      uuid NOT NULL REFERENCES ingest_batches(id),
  match_id      uuid NOT NULL REFERENCES matches(id),
  position      integer NOT NULL CHECK (position >= 0),   -- index in batch
  event_id      uuid,                                      -- if parseable
  raw           jsonb NOT NULL,
  code          text NOT NULL,
  message       text NOT NULL,
  field         text,
  created_at    timestamptz NOT NULL DEFAULT now(),
  resolved_at   timestamptz,
  resolved_by   uuid REFERENCES users(id),
  resolution    text CHECK (resolution IN ('resubmitted', 'discarded', 'superseded')),
  UNIQUE (batch_id, position),
  CHECK ((resolved_at IS NULL) = (resolution IS NULL))
);
CREATE INDEX ingest_rejections_open_idx ON ingest_rejections (match_id)
  WHERE resolved_at IS NULL;

CREATE FUNCTION ingest_rejections_guard() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    -- Retention (ADR-113): only rows resolved more than 180 days ago.
    IF OLD.resolved_at IS NOT NULL AND OLD.resolved_at < now() - interval '180 days' THEN
      RETURN OLD;
    END IF;
    RAISE EXCEPTION 'ingest_rejections rows may only be deleted 180 days after resolution'
      USING ERRCODE = 'AC002';
  END IF;
  IF (NEW.batch_id, NEW.match_id, NEW.position, NEW.event_id, NEW.raw,
      NEW.code, NEW.message, NEW.field, NEW.created_at)
     IS DISTINCT FROM
     (OLD.batch_id, OLD.match_id, OLD.position, OLD.event_id, OLD.raw,
      OLD.code, OLD.message, OLD.field, OLD.created_at) THEN
    RAISE EXCEPTION 'only resolution columns of ingest_rejections may change'
      USING ERRCODE = 'AC002';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER ingest_rejections_guard BEFORE UPDATE OR DELETE ON ingest_rejections
  FOR EACH ROW EXECUTE FUNCTION ingest_rejections_guard();

-- ---------------------------------------------------------------------------
-- Read models (ADR-106, ADR-112)
-- ---------------------------------------------------------------------------

-- Latest engine views per match, written in the ingest transaction, so the
-- public snapshot is always consistent with the log. ETag = "<match>:<seq>".
CREATE TABLE match_views (
  match_id    uuid PRIMARY KEY REFERENCES matches(id),
  seq         bigint NOT NULL CHECK (seq >= 0),
  views       jsonb NOT NULL CHECK (jsonb_typeof(views) = 'object'),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

-- Durable change feed for async consumers: one row per committed batch.
-- PubSub is the fast path; consumers that must not miss anything read here.
CREATE TABLE outbox (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  match_id    uuid NOT NULL REFERENCES matches(id),
  first_seq   bigint NOT NULL CHECK (first_seq >= 1),
  last_seq    bigint NOT NULL,
  has_correction boolean NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (last_seq >= first_seq)
);
CREATE INDEX outbox_match_idx ON outbox (match_id, id);

-- Per-consumer position in the outbox (at-least-once, ordered). Rows below
-- min(last_outbox_id) may be pruned.
CREATE TABLE projection_cursors (
  projection      text PRIMARY KEY,
  last_outbox_id  bigint NOT NULL DEFAULT 0,
  updated_at      timestamptz NOT NULL DEFAULT now()
);

-- Match result in the pack's standard `result` view shape (prerequisite E3),
-- recomputed whenever a batch touches the match.
CREATE TABLE match_results (
  match_id        uuid PRIMARY KEY REFERENCES matches(id),
  competition_id  uuid REFERENCES competitions(id),
  fixture_id      uuid REFERENCES fixtures(id),
  seq             bigint NOT NULL,
  is_final        boolean NOT NULL,
  winner_team_id  uuid REFERENCES teams(id),          -- null = tie/no result
  outcome         text NOT NULL CHECK (outcome IN ('win', 'tie', 'no_result', 'abandoned')),
  -- Integer-only standings inputs per team, e.g. goals or runs/balls.
  team_stats      jsonb NOT NULL CHECK (jsonb_typeof(team_stats) = 'object'),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX match_results_competition_idx ON match_results (competition_id) WHERE is_final;

CREATE TABLE standings (
  stage_id        uuid NOT NULL REFERENCES stages(id) ON DELETE CASCADE,
  group_label     text NOT NULL DEFAULT '',
  team_id         uuid NOT NULL REFERENCES teams(id),
  position        integer NOT NULL CHECK (position >= 1),
  played          integer NOT NULL DEFAULT 0,
  won             integer NOT NULL DEFAULT 0,
  drawn           integer NOT NULL DEFAULT 0,
  lost            integer NOT NULL DEFAULT 0,
  no_result       integer NOT NULL DEFAULT 0,
  points          integer NOT NULL DEFAULT 0,
  -- Sport-specific tiebreak inputs as integers (ADR-005), e.g.
  -- {"goals_for":7,"goals_against":3} or {"runs_for":..., "balls_faced":...}.
  tiebreak        jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(tiebreak) = 'object'),
  computed_at     timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (stage_id, group_label, team_id),
  UNIQUE (stage_id, group_label, position) DEFERRABLE INITIALLY DEFERRED
);

-- ---------------------------------------------------------------------------
-- Audit of non-scoring actions (scoring is audited by events/batches)
-- ---------------------------------------------------------------------------

CREATE TABLE audit_log (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  organization_id uuid REFERENCES organizations(id),
  actor_user_id   uuid REFERENCES users(id),
  actor_token_id  uuid REFERENCES api_tokens(id),
  action          text NOT NULL,                      -- e.g. 'role_grant.create'
  subject_type    text NOT NULL,
  subject_id      uuid,
  details         jsonb NOT NULL DEFAULT '{}',
  client_ip       inet,
  at              timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_log_org_idx ON audit_log (organization_id, at);
CREATE INDEX audit_log_subject_idx ON audit_log (subject_type, subject_id);
CREATE TRIGGER audit_log_append_only BEFORE UPDATE OR DELETE ON audit_log
  FOR EACH ROW EXECUTE FUNCTION forbid_mutation();
CREATE TRIGGER audit_log_no_truncate BEFORE TRUNCATE ON audit_log
  FOR EACH STATEMENT EXECUTE FUNCTION forbid_mutation();

-- ---------------------------------------------------------------------------
-- Application role: defence in depth on top of the triggers.
-- ---------------------------------------------------------------------------

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'acta_app') THEN
    CREATE ROLE acta_app NOLOGIN;
  END IF;
END $$;

GRANT USAGE ON SCHEMA public TO acta_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO acta_app;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO acta_app;
REVOKE UPDATE, DELETE, TRUNCATE ON events, ingest_batches, lease_history, audit_log
  FROM acta_app;
REVOKE DELETE, TRUNCATE ON ingest_rejections FROM acta_app;