--
-- PostgreSQL database dump
--

\restrict umS9UxCV9liesXGtvqEGov3XVxFPnMarSJCIfhT3WFQtSmx2jrTz65gsPAqZe70

-- Dumped from database version 17.12 (Homebrew)
-- Dumped by pg_dump version 17.12 (Homebrew)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: events_check_seq(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.events_check_seq() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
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


--
-- Name: forbid_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.forbid_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
RAISE EXCEPTION '% is append-only (% rejected)', TG_TABLE_NAME, TG_OP
USING ERRCODE = 'AC002';
END $$;


--
-- Name: ingest_rejections_guard(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ingest_rejections_guard() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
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


--
-- Name: matches_guard(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.matches_guard() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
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


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: api_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.api_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    user_id uuid,
    kind text NOT NULL,
    name text NOT NULL,
    token_hash bytea NOT NULL,
    competition_id uuid,
    match_id uuid,
    created_by uuid NOT NULL,
    expires_at timestamp with time zone,
    revoked_at timestamp with time zone,
    last_used_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT api_tokens_check CHECK (((kind <> 'device'::text) OR (user_id IS NOT NULL))),
    CONSTRAINT api_tokens_check1 CHECK (((kind <> 'embed'::text) OR (user_id IS NULL))),
    CONSTRAINT api_tokens_kind_check CHECK ((kind = ANY (ARRAY['device'::text, 'embed'::text, 'service'::text]))),
    CONSTRAINT api_tokens_name_check CHECK ((name <> ''::text))
);


--
-- Name: audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_log (
    id bigint NOT NULL,
    organization_id uuid,
    actor_user_id uuid,
    actor_token_id uuid,
    action text NOT NULL,
    subject_type text NOT NULL,
    subject_id uuid,
    details jsonb DEFAULT '{}'::jsonb NOT NULL,
    client_ip inet,
    at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: audit_log_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.audit_log ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.audit_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: competitions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.competitions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    slug text NOT NULL,
    name text NOT NULL,
    pack_id text NOT NULL,
    pack_version text NOT NULL,
    default_config jsonb DEFAULT '{}'::jsonb NOT NULL,
    points_rules jsonb DEFAULT '{}'::jsonb NOT NULL,
    tiebreakers jsonb DEFAULT '[]'::jsonb NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    visibility text DEFAULT 'public'::text NOT NULL,
    season text,
    starts_on date,
    ends_on date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT competitions_check CHECK (((ends_on IS NULL) OR (starts_on IS NULL) OR (ends_on >= starts_on))),
    CONSTRAINT competitions_default_config_check CHECK ((jsonb_typeof(default_config) = 'object'::text)),
    CONSTRAINT competitions_name_check CHECK ((name <> ''::text)),
    CONSTRAINT competitions_points_rules_check CHECK ((jsonb_typeof(points_rules) = 'object'::text)),
    CONSTRAINT competitions_slug_check CHECK ((slug ~ '^[a-z0-9][a-z0-9-]{1,62}$'::text)),
    CONSTRAINT competitions_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'in_progress'::text, 'completed'::text, 'archived'::text]))),
    CONSTRAINT competitions_tiebreakers_check CHECK ((jsonb_typeof(tiebreakers) = 'array'::text)),
    CONSTRAINT competitions_visibility_check CHECK ((visibility = ANY (ARRAY['public'::text, 'unlisted'::text, 'private'::text])))
);


--
-- Name: events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.events (
    match_id uuid NOT NULL,
    seq bigint NOT NULL,
    id uuid NOT NULL,
    type text NOT NULL,
    payload jsonb NOT NULL,
    clock jsonb,
    recorded_at text NOT NULL,
    received_at timestamp with time zone NOT NULL,
    scorer_id uuid NOT NULL,
    supersedes uuid,
    schema_version integer NOT NULL,
    batch_id uuid NOT NULL,
    CONSTRAINT events_check CHECK ((supersedes IS DISTINCT FROM id)),
    CONSTRAINT events_check1 CHECK (((type <> 'void'::text) OR (supersedes IS NOT NULL))),
    CONSTRAINT events_clock_check CHECK (((clock IS NULL) OR (jsonb_typeof(clock) = 'object'::text))),
    CONSTRAINT events_payload_check CHECK ((jsonb_typeof(payload) = 'object'::text)),
    CONSTRAINT events_schema_version_check CHECK ((schema_version >= 1)),
    CONSTRAINT events_seq_check CHECK ((seq >= 1)),
    CONSTRAINT events_type_check CHECK ((type <> ''::text))
);


--
-- Name: fixtures; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.fixtures (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    competition_id uuid NOT NULL,
    stage_id uuid NOT NULL,
    round integer NOT NULL,
    group_label text DEFAULT ''::text NOT NULL,
    home_team_id uuid,
    away_team_id uuid,
    home_from_fixture_id uuid,
    home_from_outcome text,
    away_from_fixture_id uuid,
    away_from_outcome text,
    venue_id uuid,
    scheduled_at timestamp with time zone,
    status text DEFAULT 'scheduled'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT fixtures_away_from_outcome_check CHECK ((away_from_outcome = ANY (ARRAY['winner'::text, 'loser'::text]))),
    CONSTRAINT fixtures_check CHECK (((home_team_id IS DISTINCT FROM away_team_id) OR (home_team_id IS NULL))),
    CONSTRAINT fixtures_check1 CHECK (((home_from_fixture_id IS NULL) = (home_from_outcome IS NULL))),
    CONSTRAINT fixtures_check2 CHECK (((away_from_fixture_id IS NULL) = (away_from_outcome IS NULL))),
    CONSTRAINT fixtures_home_from_outcome_check CHECK ((home_from_outcome = ANY (ARRAY['winner'::text, 'loser'::text]))),
    CONSTRAINT fixtures_round_check CHECK ((round >= 1)),
    CONSTRAINT fixtures_status_check CHECK ((status = ANY (ARRAY['scheduled'::text, 'postponed'::text, 'cancelled'::text, 'played'::text])))
);


--
-- Name: ingest_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ingest_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    match_id uuid NOT NULL,
    user_id uuid,
    api_token_id uuid,
    lease_epoch bigint,
    received_at timestamp with time zone NOT NULL,
    event_count integer NOT NULL,
    accepted integer NOT NULL,
    duplicates integer NOT NULL,
    rejected integer NOT NULL,
    client_ip inet,
    user_agent text,
    CONSTRAINT ingest_batches_accepted_check CHECK ((accepted >= 0)),
    CONSTRAINT ingest_batches_check CHECK ((((accepted + duplicates) + rejected) = event_count)),
    CONSTRAINT ingest_batches_check1 CHECK ((num_nonnulls(user_id, api_token_id) >= 1)),
    CONSTRAINT ingest_batches_duplicates_check CHECK ((duplicates >= 0)),
    CONSTRAINT ingest_batches_event_count_check CHECK ((event_count >= 0)),
    CONSTRAINT ingest_batches_rejected_check CHECK ((rejected >= 0))
);


--
-- Name: ingest_rejections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ingest_rejections (
    id bigint NOT NULL,
    batch_id uuid NOT NULL,
    match_id uuid NOT NULL,
    "position" integer NOT NULL,
    event_id uuid,
    raw jsonb NOT NULL,
    code text NOT NULL,
    message text NOT NULL,
    field text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    resolved_at timestamp with time zone,
    resolved_by uuid,
    resolution text,
    CONSTRAINT ingest_rejections_check CHECK (((resolved_at IS NULL) = (resolution IS NULL))),
    CONSTRAINT ingest_rejections_position_check CHECK (("position" >= 0)),
    CONSTRAINT ingest_rejections_resolution_check CHECK ((resolution = ANY (ARRAY['resubmitted'::text, 'discarded'::text, 'superseded'::text])))
);


--
-- Name: ingest_rejections_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.ingest_rejections ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.ingest_rejections_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: lease_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.lease_history (
    id bigint NOT NULL,
    match_id uuid NOT NULL,
    epoch bigint NOT NULL,
    action text NOT NULL,
    holder_user_id uuid NOT NULL,
    holder_token_id uuid,
    actor_user_id uuid NOT NULL,
    reason text,
    at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT lease_history_action_check CHECK ((action = ANY (ARRAY['acquire'::text, 'takeover'::text, 'release'::text, 'expire'::text])))
);


--
-- Name: lease_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.lease_history ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.lease_history_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: match_officials; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.match_officials (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    match_id uuid NOT NULL,
    user_id uuid,
    name text NOT NULL,
    role text NOT NULL,
    CONSTRAINT match_officials_name_check CHECK ((name <> ''::text)),
    CONSTRAINT match_officials_role_check CHECK ((role = ANY (ARRAY['umpire'::text, 'referee'::text, 'assistant_referee'::text, 'fourth_official'::text, 'match_referee'::text, 'other'::text])))
);


--
-- Name: match_results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.match_results (
    match_id uuid NOT NULL,
    competition_id uuid,
    fixture_id uuid,
    seq bigint NOT NULL,
    is_final boolean NOT NULL,
    winner_team_id uuid,
    outcome text NOT NULL,
    team_stats jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT match_results_outcome_check CHECK ((outcome = ANY (ARRAY['win'::text, 'tie'::text, 'no_result'::text, 'abandoned'::text]))),
    CONSTRAINT match_results_team_stats_check CHECK ((jsonb_typeof(team_stats) = 'object'::text))
);


--
-- Name: match_views; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.match_views (
    match_id uuid NOT NULL,
    seq bigint NOT NULL,
    views jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT match_views_seq_check CHECK ((seq >= 0)),
    CONSTRAINT match_views_views_check CHECK ((jsonb_typeof(views) = 'object'::text))
);


--
-- Name: matches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.matches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    competition_id uuid,
    fixture_id uuid,
    pack_id text NOT NULL,
    pack_version text NOT NULL,
    pack_config jsonb NOT NULL,
    team_a_id uuid NOT NULL,
    team_b_id uuid NOT NULL,
    venue_id uuid,
    scheduled_at timestamp with time zone,
    status text DEFAULT 'not_started'::text NOT NULL,
    last_seq bigint DEFAULT 0 NOT NULL,
    started_at timestamp with time zone,
    ended_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT matches_check CHECK ((team_a_id <> team_b_id)),
    CONSTRAINT matches_last_seq_check CHECK ((last_seq >= 0)),
    CONSTRAINT matches_pack_config_check CHECK ((jsonb_typeof(pack_config) = 'object'::text)),
    CONSTRAINT matches_status_check CHECK ((status = ANY (ARRAY['not_started'::text, 'live'::text, 'completed'::text, 'abandoned'::text])))
);


--
-- Name: memberships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.memberships (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    team_id uuid NOT NULL,
    player_id uuid NOT NULL,
    role text DEFAULT 'player'::text NOT NULL,
    shirt_number integer,
    valid_from date DEFAULT CURRENT_DATE NOT NULL,
    valid_to date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT memberships_check CHECK (((valid_to IS NULL) OR (valid_to >= valid_from))),
    CONSTRAINT memberships_role_check CHECK ((role = ANY (ARRAY['player'::text, 'captain'::text, 'vice_captain'::text, 'keeper'::text, 'coach'::text]))),
    CONSTRAINT memberships_shirt_number_check CHECK (((shirt_number >= 0) AND (shirt_number <= 999)))
);


--
-- Name: organization_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organization_members (
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT organization_members_role_check CHECK ((role = ANY (ARRAY['owner'::text, 'member'::text])))
);


--
-- Name: organizations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organizations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT organizations_name_check CHECK ((name <> ''::text)),
    CONSTRAINT organizations_slug_check CHECK ((slug ~ '^[a-z0-9][a-z0-9-]{1,62}$'::text))
);


--
-- Name: outbox; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.outbox (
    id bigint NOT NULL,
    match_id uuid NOT NULL,
    first_seq bigint NOT NULL,
    last_seq bigint NOT NULL,
    has_correction boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT outbox_check CHECK ((last_seq >= first_seq)),
    CONSTRAINT outbox_first_seq_check CHECK ((first_seq >= 1))
);


--
-- Name: outbox_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.outbox ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.outbox_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: players; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.players (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    given_name text,
    family_name text,
    display_name text NOT NULL,
    date_of_birth date,
    is_minor boolean DEFAULT false NOT NULL,
    visibility text DEFAULT 'public'::text NOT NULL,
    photo_url text,
    merged_into_id uuid,
    anonymized_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT players_check CHECK ((merged_into_id IS DISTINCT FROM id)),
    CONSTRAINT players_check1 CHECK (((NOT is_minor) OR (visibility <> 'public'::text) OR (photo_url IS NULL))),
    CONSTRAINT players_display_name_check CHECK ((display_name <> ''::text)),
    CONSTRAINT players_visibility_check CHECK ((visibility = ANY (ARRAY['public'::text, 'initials'::text, 'hidden'::text])))
);


--
-- Name: projection_cursors; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.projection_cursors (
    projection text NOT NULL,
    last_outbox_id bigint DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: role_grants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.role_grants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    user_id uuid,
    api_token_id uuid,
    role text NOT NULL,
    competition_id uuid,
    match_id uuid,
    team_id uuid,
    granted_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    revoked_at timestamp with time zone,
    CONSTRAINT role_grants_check CHECK ((num_nonnulls(user_id, api_token_id) = 1)),
    CONSTRAINT role_grants_check1 CHECK ((num_nonnulls(competition_id, match_id, team_id) <= 1)),
    CONSTRAINT role_grants_check2 CHECK (((role <> 'team_manager'::text) OR (team_id IS NOT NULL))),
    CONSTRAINT role_grants_check3 CHECK (((role <> ALL (ARRAY['scorer'::text, 'organizer'::text])) OR (team_id IS NULL))),
    CONSTRAINT role_grants_role_check CHECK ((role = ANY (ARRAY['organizer'::text, 'scorer'::text, 'team_manager'::text, 'viewer'::text])))
);


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version bigint NOT NULL,
    inserted_at timestamp(0) without time zone
);


--
-- Name: scorer_leases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.scorer_leases (
    match_id uuid NOT NULL,
    epoch bigint NOT NULL,
    holder_user_id uuid NOT NULL,
    holder_token_id uuid,
    acquired_at timestamp with time zone NOT NULL,
    renewed_at timestamp with time zone NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    released_at timestamp with time zone,
    CONSTRAINT scorer_leases_check CHECK ((expires_at > renewed_at)),
    CONSTRAINT scorer_leases_epoch_check CHECK ((epoch >= 1))
);


--
-- Name: stage_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stage_entries (
    stage_id uuid NOT NULL,
    team_id uuid NOT NULL,
    group_label text DEFAULT ''::text NOT NULL,
    seed integer,
    CONSTRAINT stage_entries_seed_check CHECK ((seed >= 1))
);


--
-- Name: stages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    competition_id uuid NOT NULL,
    name text NOT NULL,
    kind text NOT NULL,
    ordinal integer NOT NULL,
    config jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT stages_config_check CHECK ((jsonb_typeof(config) = 'object'::text)),
    CONSTRAINT stages_kind_check CHECK ((kind = ANY (ARRAY['round_robin'::text, 'groups'::text, 'knockout'::text, 'league_playoffs'::text]))),
    CONSTRAINT stages_name_check CHECK ((name <> ''::text)),
    CONSTRAINT stages_ordinal_check CHECK ((ordinal >= 1))
);


--
-- Name: standings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.standings (
    stage_id uuid NOT NULL,
    group_label text DEFAULT ''::text NOT NULL,
    team_id uuid NOT NULL,
    "position" integer NOT NULL,
    played integer DEFAULT 0 NOT NULL,
    won integer DEFAULT 0 NOT NULL,
    drawn integer DEFAULT 0 NOT NULL,
    lost integer DEFAULT 0 NOT NULL,
    no_result integer DEFAULT 0 NOT NULL,
    points integer DEFAULT 0 NOT NULL,
    tiebreak jsonb DEFAULT '{}'::jsonb NOT NULL,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT standings_position_check CHECK (("position" >= 1)),
    CONSTRAINT standings_tiebreak_check CHECK ((jsonb_typeof(tiebreak) = 'object'::text))
);


--
-- Name: teams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teams (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    name text NOT NULL,
    short_name text,
    sport text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT teams_name_check CHECK ((name <> ''::text)),
    CONSTRAINT teams_short_name_check CHECK (((char_length(short_name) >= 1) AND (char_length(short_name) <= 8)))
);


--
-- Name: user_identities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_identities (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    provider text NOT NULL,
    provider_uid text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: user_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_hash bytea NOT NULL,
    context text NOT NULL,
    sent_to text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_tokens_context_check CHECK ((context = ANY (ARRAY['session'::text, 'confirm'::text, 'reset'::text, 'change_email'::text])))
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text NOT NULL,
    display_name text NOT NULL,
    hashed_password text,
    email_confirmed_at timestamp with time zone,
    disabled_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT users_display_name_check CHECK ((display_name <> ''::text)),
    CONSTRAINT users_email_check CHECK (((email = lower(email)) AND (email ~~ '%_@_%'::text)))
);


--
-- Name: venues; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.venues (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    organization_id uuid NOT NULL,
    name text NOT NULL,
    city text,
    country_code character(2),
    timezone text,
    latitude numeric(9,6),
    longitude numeric(9,6),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT venues_country_code_check CHECK ((country_code ~ '^[A-Z]{2}$'::text)),
    CONSTRAINT venues_latitude_check CHECK (((latitude >= ('-90'::integer)::numeric) AND (latitude <= (90)::numeric))),
    CONSTRAINT venues_longitude_check CHECK (((longitude >= ('-180'::integer)::numeric) AND (longitude <= (180)::numeric))),
    CONSTRAINT venues_name_check CHECK ((name <> ''::text))
);


--
-- Name: api_tokens api_tokens_organization_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_organization_id_id_key UNIQUE (organization_id, id);


--
-- Name: api_tokens api_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_pkey PRIMARY KEY (id);


--
-- Name: api_tokens api_tokens_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: audit_log audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (id);


--
-- Name: competitions competitions_organization_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitions
    ADD CONSTRAINT competitions_organization_id_id_key UNIQUE (organization_id, id);


--
-- Name: competitions competitions_organization_id_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitions
    ADD CONSTRAINT competitions_organization_id_slug_key UNIQUE (organization_id, slug);


--
-- Name: competitions competitions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitions
    ADD CONSTRAINT competitions_pkey PRIMARY KEY (id);


--
-- Name: events events_match_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_match_id_id_key UNIQUE (match_id, id);


--
-- Name: events events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (match_id, seq);


--
-- Name: fixtures fixtures_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_pkey PRIMARY KEY (id);


--
-- Name: ingest_batches ingest_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_batches
    ADD CONSTRAINT ingest_batches_pkey PRIMARY KEY (id);


--
-- Name: ingest_rejections ingest_rejections_batch_id_position_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_rejections
    ADD CONSTRAINT ingest_rejections_batch_id_position_key UNIQUE (batch_id, "position");


--
-- Name: ingest_rejections ingest_rejections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_rejections
    ADD CONSTRAINT ingest_rejections_pkey PRIMARY KEY (id);


--
-- Name: lease_history lease_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.lease_history
    ADD CONSTRAINT lease_history_pkey PRIMARY KEY (id);


--
-- Name: match_officials match_officials_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_officials
    ADD CONSTRAINT match_officials_pkey PRIMARY KEY (id);


--
-- Name: match_results match_results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_results
    ADD CONSTRAINT match_results_pkey PRIMARY KEY (match_id);


--
-- Name: match_views match_views_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_views
    ADD CONSTRAINT match_views_pkey PRIMARY KEY (match_id);


--
-- Name: matches matches_fixture_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_fixture_id_key UNIQUE (fixture_id);


--
-- Name: matches matches_organization_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_organization_id_id_key UNIQUE (organization_id, id);


--
-- Name: matches matches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_pkey PRIMARY KEY (id);


--
-- Name: memberships memberships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_pkey PRIMARY KEY (id);


--
-- Name: memberships memberships_team_id_player_id_valid_from_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_team_id_player_id_valid_from_key UNIQUE (team_id, player_id, valid_from);


--
-- Name: organization_members organization_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_members
    ADD CONSTRAINT organization_members_pkey PRIMARY KEY (organization_id, user_id);


--
-- Name: organizations organizations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_pkey PRIMARY KEY (id);


--
-- Name: organizations organizations_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_slug_key UNIQUE (slug);


--
-- Name: outbox outbox_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.outbox
    ADD CONSTRAINT outbox_pkey PRIMARY KEY (id);


--
-- Name: players players_organization_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.players
    ADD CONSTRAINT players_organization_id_id_key UNIQUE (organization_id, id);


--
-- Name: players players_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.players
    ADD CONSTRAINT players_pkey PRIMARY KEY (id);


--
-- Name: projection_cursors projection_cursors_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.projection_cursors
    ADD CONSTRAINT projection_cursors_pkey PRIMARY KEY (projection);


--
-- Name: role_grants role_grants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: scorer_leases scorer_leases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.scorer_leases
    ADD CONSTRAINT scorer_leases_pkey PRIMARY KEY (match_id);


--
-- Name: stage_entries stage_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stage_entries
    ADD CONSTRAINT stage_entries_pkey PRIMARY KEY (stage_id, team_id);


--
-- Name: stages stages_competition_id_ordinal_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stages
    ADD CONSTRAINT stages_competition_id_ordinal_key UNIQUE (competition_id, ordinal);


--
-- Name: stages stages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stages
    ADD CONSTRAINT stages_pkey PRIMARY KEY (id);


--
-- Name: standings standings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.standings
    ADD CONSTRAINT standings_pkey PRIMARY KEY (stage_id, group_label, team_id);


--
-- Name: standings standings_stage_id_group_label_position_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.standings
    ADD CONSTRAINT standings_stage_id_group_label_position_key UNIQUE (stage_id, group_label, "position") DEFERRABLE INITIALLY DEFERRED;


--
-- Name: teams teams_organization_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_organization_id_id_key UNIQUE (organization_id, id);


--
-- Name: teams teams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_pkey PRIMARY KEY (id);


--
-- Name: user_identities user_identities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_identities
    ADD CONSTRAINT user_identities_pkey PRIMARY KEY (id);


--
-- Name: user_identities user_identities_provider_provider_uid_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_identities
    ADD CONSTRAINT user_identities_provider_provider_uid_key UNIQUE (provider, provider_uid);


--
-- Name: user_tokens user_tokens_context_token_hash_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tokens
    ADD CONSTRAINT user_tokens_context_token_hash_key UNIQUE (context, token_hash);


--
-- Name: user_tokens user_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tokens
    ADD CONSTRAINT user_tokens_pkey PRIMARY KEY (id);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: venues venues_organization_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.venues
    ADD CONSTRAINT venues_organization_id_id_key UNIQUE (organization_id, id);


--
-- Name: venues venues_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.venues
    ADD CONSTRAINT venues_pkey PRIMARY KEY (id);


--
-- Name: audit_log_org_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_log_org_idx ON public.audit_log USING btree (organization_id, at);


--
-- Name: audit_log_subject_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_log_subject_idx ON public.audit_log USING btree (subject_type, subject_id);


--
-- Name: events_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX events_batch_idx ON public.events USING btree (batch_id);


--
-- Name: fixtures_competition_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX fixtures_competition_idx ON public.fixtures USING btree (competition_id, stage_id, round);


--
-- Name: fixtures_scheduled_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX fixtures_scheduled_idx ON public.fixtures USING btree (scheduled_at) WHERE (status = 'scheduled'::text);


--
-- Name: ingest_batches_match_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ingest_batches_match_idx ON public.ingest_batches USING btree (match_id, received_at);


--
-- Name: ingest_rejections_open_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX ingest_rejections_open_idx ON public.ingest_rejections USING btree (match_id) WHERE (resolved_at IS NULL);


--
-- Name: lease_history_match_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX lease_history_match_idx ON public.lease_history USING btree (match_id, id);


--
-- Name: match_officials_match_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX match_officials_match_idx ON public.match_officials USING btree (match_id);


--
-- Name: match_results_competition_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX match_results_competition_idx ON public.match_results USING btree (competition_id) WHERE is_final;


--
-- Name: matches_competition_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX matches_competition_idx ON public.matches USING btree (competition_id);


--
-- Name: matches_live_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX matches_live_idx ON public.matches USING btree (status) WHERE (status = 'live'::text);


--
-- Name: memberships_player_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX memberships_player_idx ON public.memberships USING btree (player_id);


--
-- Name: organization_members_user_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX organization_members_user_idx ON public.organization_members USING btree (user_id);


--
-- Name: outbox_match_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX outbox_match_idx ON public.outbox USING btree (match_id, id);


--
-- Name: role_grants_match_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX role_grants_match_idx ON public.role_grants USING btree (match_id) WHERE (revoked_at IS NULL);


--
-- Name: role_grants_token_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX role_grants_token_idx ON public.role_grants USING btree (api_token_id) WHERE (revoked_at IS NULL);


--
-- Name: role_grants_user_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX role_grants_user_idx ON public.role_grants USING btree (user_id) WHERE (revoked_at IS NULL);


--
-- Name: user_tokens_user_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_tokens_user_idx ON public.user_tokens USING btree (user_id);


--
-- Name: audit_log audit_log_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_log_append_only BEFORE DELETE OR UPDATE ON public.audit_log FOR EACH ROW EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: audit_log audit_log_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_log_no_truncate BEFORE TRUNCATE ON public.audit_log FOR EACH STATEMENT EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: events events_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER events_append_only BEFORE DELETE OR UPDATE ON public.events FOR EACH ROW EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: events events_check_seq; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER events_check_seq AFTER INSERT ON public.events REFERENCING NEW TABLE AS new_events FOR EACH STATEMENT EXECUTE FUNCTION public.events_check_seq();


--
-- Name: events events_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER events_no_truncate BEFORE TRUNCATE ON public.events FOR EACH STATEMENT EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: ingest_batches ingest_batches_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER ingest_batches_append_only BEFORE DELETE OR UPDATE ON public.ingest_batches FOR EACH ROW EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: ingest_batches ingest_batches_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER ingest_batches_no_truncate BEFORE TRUNCATE ON public.ingest_batches FOR EACH STATEMENT EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: ingest_rejections ingest_rejections_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER ingest_rejections_guard BEFORE DELETE OR UPDATE ON public.ingest_rejections FOR EACH ROW EXECUTE FUNCTION public.ingest_rejections_guard();


--
-- Name: lease_history lease_history_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER lease_history_append_only BEFORE DELETE OR UPDATE ON public.lease_history FOR EACH ROW EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: lease_history lease_history_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER lease_history_no_truncate BEFORE TRUNCATE ON public.lease_history FOR EACH STATEMENT EXECUTE FUNCTION public.forbid_mutation();


--
-- Name: matches matches_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER matches_guard BEFORE UPDATE ON public.matches FOR EACH ROW EXECUTE FUNCTION public.matches_guard();


--
-- Name: api_tokens api_tokens_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id);


--
-- Name: api_tokens api_tokens_organization_id_competition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_organization_id_competition_id_fkey FOREIGN KEY (organization_id, competition_id) REFERENCES public.competitions(organization_id, id);


--
-- Name: api_tokens api_tokens_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: api_tokens api_tokens_organization_id_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_organization_id_match_id_fkey FOREIGN KEY (organization_id, match_id) REFERENCES public.matches(organization_id, id);


--
-- Name: api_tokens api_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.api_tokens
    ADD CONSTRAINT api_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: audit_log audit_log_actor_token_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_actor_token_id_fkey FOREIGN KEY (actor_token_id) REFERENCES public.api_tokens(id);


--
-- Name: audit_log audit_log_actor_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_actor_user_id_fkey FOREIGN KEY (actor_user_id) REFERENCES public.users(id);


--
-- Name: audit_log audit_log_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: competitions competitions_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.competitions
    ADD CONSTRAINT competitions_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: events events_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.ingest_batches(id);


--
-- Name: events events_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: events events_match_id_supersedes_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_match_id_supersedes_fkey FOREIGN KEY (match_id, supersedes) REFERENCES public.events(match_id, id);


--
-- Name: fixtures fixtures_away_from_fixture_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_away_from_fixture_id_fkey FOREIGN KEY (away_from_fixture_id) REFERENCES public.fixtures(id);


--
-- Name: fixtures fixtures_away_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_away_team_id_fkey FOREIGN KEY (away_team_id) REFERENCES public.teams(id);


--
-- Name: fixtures fixtures_competition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_competition_id_fkey FOREIGN KEY (competition_id) REFERENCES public.competitions(id);


--
-- Name: fixtures fixtures_home_from_fixture_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_home_from_fixture_id_fkey FOREIGN KEY (home_from_fixture_id) REFERENCES public.fixtures(id);


--
-- Name: fixtures fixtures_home_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_home_team_id_fkey FOREIGN KEY (home_team_id) REFERENCES public.teams(id);


--
-- Name: fixtures fixtures_stage_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_stage_id_fkey FOREIGN KEY (stage_id) REFERENCES public.stages(id);


--
-- Name: fixtures fixtures_venue_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.fixtures
    ADD CONSTRAINT fixtures_venue_id_fkey FOREIGN KEY (venue_id) REFERENCES public.venues(id);


--
-- Name: ingest_batches ingest_batches_api_token_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_batches
    ADD CONSTRAINT ingest_batches_api_token_id_fkey FOREIGN KEY (api_token_id) REFERENCES public.api_tokens(id);


--
-- Name: ingest_batches ingest_batches_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_batches
    ADD CONSTRAINT ingest_batches_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: ingest_batches ingest_batches_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_batches
    ADD CONSTRAINT ingest_batches_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: ingest_rejections ingest_rejections_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_rejections
    ADD CONSTRAINT ingest_rejections_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.ingest_batches(id);


--
-- Name: ingest_rejections ingest_rejections_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_rejections
    ADD CONSTRAINT ingest_rejections_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: ingest_rejections ingest_rejections_resolved_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ingest_rejections
    ADD CONSTRAINT ingest_rejections_resolved_by_fkey FOREIGN KEY (resolved_by) REFERENCES public.users(id);


--
-- Name: lease_history lease_history_actor_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.lease_history
    ADD CONSTRAINT lease_history_actor_user_id_fkey FOREIGN KEY (actor_user_id) REFERENCES public.users(id);


--
-- Name: lease_history lease_history_holder_token_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.lease_history
    ADD CONSTRAINT lease_history_holder_token_id_fkey FOREIGN KEY (holder_token_id) REFERENCES public.api_tokens(id);


--
-- Name: lease_history lease_history_holder_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.lease_history
    ADD CONSTRAINT lease_history_holder_user_id_fkey FOREIGN KEY (holder_user_id) REFERENCES public.users(id);


--
-- Name: lease_history lease_history_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.lease_history
    ADD CONSTRAINT lease_history_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: match_officials match_officials_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_officials
    ADD CONSTRAINT match_officials_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id) ON DELETE CASCADE;


--
-- Name: match_officials match_officials_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_officials
    ADD CONSTRAINT match_officials_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: match_results match_results_competition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_results
    ADD CONSTRAINT match_results_competition_id_fkey FOREIGN KEY (competition_id) REFERENCES public.competitions(id);


--
-- Name: match_results match_results_fixture_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_results
    ADD CONSTRAINT match_results_fixture_id_fkey FOREIGN KEY (fixture_id) REFERENCES public.fixtures(id);


--
-- Name: match_results match_results_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_results
    ADD CONSTRAINT match_results_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: match_results match_results_winner_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_results
    ADD CONSTRAINT match_results_winner_team_id_fkey FOREIGN KEY (winner_team_id) REFERENCES public.teams(id);


--
-- Name: match_views match_views_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.match_views
    ADD CONSTRAINT match_views_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: matches matches_fixture_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_fixture_id_fkey FOREIGN KEY (fixture_id) REFERENCES public.fixtures(id);


--
-- Name: matches matches_organization_id_competition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_organization_id_competition_id_fkey FOREIGN KEY (organization_id, competition_id) REFERENCES public.competitions(organization_id, id);


--
-- Name: matches matches_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: matches matches_organization_id_team_a_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_organization_id_team_a_id_fkey FOREIGN KEY (organization_id, team_a_id) REFERENCES public.teams(organization_id, id);


--
-- Name: matches matches_organization_id_team_b_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_organization_id_team_b_id_fkey FOREIGN KEY (organization_id, team_b_id) REFERENCES public.teams(organization_id, id);


--
-- Name: matches matches_organization_id_venue_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT matches_organization_id_venue_id_fkey FOREIGN KEY (organization_id, venue_id) REFERENCES public.venues(organization_id, id);


--
-- Name: memberships memberships_player_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_player_id_fkey FOREIGN KEY (player_id) REFERENCES public.players(id);


--
-- Name: memberships memberships_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id);


--
-- Name: organization_members organization_members_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_members
    ADD CONSTRAINT organization_members_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id) ON DELETE CASCADE;


--
-- Name: organization_members organization_members_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_members
    ADD CONSTRAINT organization_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: outbox outbox_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.outbox
    ADD CONSTRAINT outbox_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: players players_merged_into_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.players
    ADD CONSTRAINT players_merged_into_id_fkey FOREIGN KEY (merged_into_id) REFERENCES public.players(id);


--
-- Name: players players_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.players
    ADD CONSTRAINT players_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: role_grants role_grants_granted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES public.users(id);


--
-- Name: role_grants role_grants_organization_id_api_token_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_organization_id_api_token_id_fkey FOREIGN KEY (organization_id, api_token_id) REFERENCES public.api_tokens(organization_id, id);


--
-- Name: role_grants role_grants_organization_id_competition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_organization_id_competition_id_fkey FOREIGN KEY (organization_id, competition_id) REFERENCES public.competitions(organization_id, id);


--
-- Name: role_grants role_grants_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: role_grants role_grants_organization_id_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_organization_id_match_id_fkey FOREIGN KEY (organization_id, match_id) REFERENCES public.matches(organization_id, id);


--
-- Name: role_grants role_grants_organization_id_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_organization_id_team_id_fkey FOREIGN KEY (organization_id, team_id) REFERENCES public.teams(organization_id, id);


--
-- Name: role_grants role_grants_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.role_grants
    ADD CONSTRAINT role_grants_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: scorer_leases scorer_leases_holder_token_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.scorer_leases
    ADD CONSTRAINT scorer_leases_holder_token_id_fkey FOREIGN KEY (holder_token_id) REFERENCES public.api_tokens(id);


--
-- Name: scorer_leases scorer_leases_holder_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.scorer_leases
    ADD CONSTRAINT scorer_leases_holder_user_id_fkey FOREIGN KEY (holder_user_id) REFERENCES public.users(id);


--
-- Name: scorer_leases scorer_leases_match_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.scorer_leases
    ADD CONSTRAINT scorer_leases_match_id_fkey FOREIGN KEY (match_id) REFERENCES public.matches(id);


--
-- Name: stage_entries stage_entries_stage_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stage_entries
    ADD CONSTRAINT stage_entries_stage_id_fkey FOREIGN KEY (stage_id) REFERENCES public.stages(id) ON DELETE CASCADE;


--
-- Name: stage_entries stage_entries_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stage_entries
    ADD CONSTRAINT stage_entries_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id);


--
-- Name: stages stages_competition_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stages
    ADD CONSTRAINT stages_competition_id_fkey FOREIGN KEY (competition_id) REFERENCES public.competitions(id) ON DELETE CASCADE;


--
-- Name: standings standings_stage_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.standings
    ADD CONSTRAINT standings_stage_id_fkey FOREIGN KEY (stage_id) REFERENCES public.stages(id) ON DELETE CASCADE;


--
-- Name: standings standings_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.standings
    ADD CONSTRAINT standings_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id);


--
-- Name: teams teams_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: user_identities user_identities_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_identities
    ADD CONSTRAINT user_identities_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: user_tokens user_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tokens
    ADD CONSTRAINT user_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: venues venues_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.venues
    ADD CONSTRAINT venues_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(id);


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA public TO acta_app;


--
-- Name: TABLE api_tokens; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.api_tokens TO acta_app;


--
-- Name: TABLE audit_log; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.audit_log TO acta_app;


--
-- Name: SEQUENCE audit_log_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.audit_log_id_seq TO acta_app;


--
-- Name: TABLE competitions; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.competitions TO acta_app;


--
-- Name: TABLE events; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.events TO acta_app;


--
-- Name: TABLE fixtures; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.fixtures TO acta_app;


--
-- Name: TABLE ingest_batches; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.ingest_batches TO acta_app;


--
-- Name: TABLE ingest_rejections; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.ingest_rejections TO acta_app;


--
-- Name: SEQUENCE ingest_rejections_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.ingest_rejections_id_seq TO acta_app;


--
-- Name: TABLE lease_history; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT ON TABLE public.lease_history TO acta_app;


--
-- Name: SEQUENCE lease_history_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.lease_history_id_seq TO acta_app;


--
-- Name: TABLE match_officials; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.match_officials TO acta_app;


--
-- Name: TABLE match_results; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.match_results TO acta_app;


--
-- Name: TABLE match_views; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.match_views TO acta_app;


--
-- Name: TABLE matches; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.matches TO acta_app;


--
-- Name: TABLE memberships; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.memberships TO acta_app;


--
-- Name: TABLE organization_members; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.organization_members TO acta_app;


--
-- Name: TABLE organizations; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.organizations TO acta_app;


--
-- Name: TABLE outbox; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.outbox TO acta_app;


--
-- Name: SEQUENCE outbox_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.outbox_id_seq TO acta_app;


--
-- Name: TABLE players; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.players TO acta_app;


--
-- Name: TABLE projection_cursors; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.projection_cursors TO acta_app;


--
-- Name: TABLE role_grants; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.role_grants TO acta_app;


--
-- Name: TABLE schema_migrations; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.schema_migrations TO acta_app;


--
-- Name: TABLE scorer_leases; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.scorer_leases TO acta_app;


--
-- Name: TABLE stage_entries; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.stage_entries TO acta_app;


--
-- Name: TABLE stages; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.stages TO acta_app;


--
-- Name: TABLE standings; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.standings TO acta_app;


--
-- Name: TABLE teams; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.teams TO acta_app;


--
-- Name: TABLE user_identities; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.user_identities TO acta_app;


--
-- Name: TABLE user_tokens; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.user_tokens TO acta_app;


--
-- Name: TABLE users; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.users TO acta_app;


--
-- Name: TABLE venues; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.venues TO acta_app;


--
-- PostgreSQL database dump complete
--

\unrestrict umS9UxCV9liesXGtvqEGov3XVxFPnMarSJCIfhT3WFQtSmx2jrTz65gsPAqZe70

