-- 2026-12-09_team_side_description.test.sql
--
-- Scratch-database test of 2026-12-09_team_side_description.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). The guard is the one of 2026-12-08d_team_permission_override.test.sql, which this file loads
--     first: that test builds the fixture (tables, roles, cases, teams, users, helpers), loads every migration up to
--     2026-12-08d in release order, runs its own checks and leaves the database migrated. This file then tests:
--       G0   the up script with etabella.expected_database naming another database: refused;
--       G1a, G1b  the up script over a foreign body of et_teambuilder / et_teams: refused, the body kept;
--       G2   the up script while a column "cSide" already exists: refused;
--       U01  the up script: two columns, two hashes, no other function and no row changed; a second run changes nothing;
--       S01  et_teams: every old column identical to before, plus cSide and cDescription (NULL on every existing team);
--       S02  et_teambuilder 'N': side and description stored; without the keys NULL; the answer as before;
--       S03  et_teambuilder 'E': keys absent = unchanged, null = cleared, a value = stored; a blank description = NULL;
--       S04  refusals ('Invalid side', 'Description too long'), nothing written;
--       S05  the default role key still works next to the new keys; only "TeamMaster" is written;
--       D1   the rollback without the session setting: refused; with it: previous bodies back, columns gone;
--       D2   the up script again: the same hashes.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-09_team_side_description.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-08d_team_permission_override.test.sql
\echo '---- 2026-12-09_team_side_description: the fixture is ready (2026-12-08d test passed) ----'

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

CREATE FUNCTION pg_temp.listed(p_team uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT x FROM jsonb_array_elements(pg_temp.call('et_teams', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)))) x
   WHERE x->>'nTeamid' = p_team::text $$;

CREATE TEMP TABLE t9_pre AS
SELECT pg_temp.state() AS st,
       pg_temp.call('et_teams', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1))) AS teams,
       pg_temp.h('public.et_teambuilder(json, refcursor)') AS tb, pg_temp.h('public.et_teams(json, refcursor)') AS ts;

-- G0 another database named: refused.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09_team_side_description.up.sql
ROLLBACK;
\set ON_ERROR_STOP on
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9_pre) THEN RAISE EXCEPTION 'FAIL G0 the refused load changed something: %', pg_temp.diff((SELECT st FROM t9_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS G0 wrong database: refused, nothing changed: OK';
END $$;

-- G1a, G1b a foreign body of a function the script replaces: refused, the foreign body kept.
CREATE TEMP TABLE t9_src AS SELECT pg_temp.src('public.et_teambuilder(json, refcursor)') AS tb, pg_temp.src('public.et_teams(json, refcursor)') AS ts;
SELECT pg_temp.set_body('public.et_teambuilder(json, refcursor)', (SELECT tb FROM t9_src) || ' -- hand edit');
\echo 'G1a: loading the up script over a hand-edited et_teambuilder. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09_team_side_description.up.sql
ROLLBACK;
\set ON_ERROR_STOP on
DO $$ BEGIN
  IF pg_temp.src('public.et_teambuilder(json, refcursor)') NOT LIKE '%-- hand edit' THEN RAISE EXCEPTION 'FAIL G1a the hand-edited body was replaced'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster' AND column_name IN ('cSide', 'cDescription')) THEN RAISE EXCEPTION 'FAIL G1a a column was added'; END IF;
END $$;
SELECT pg_temp.set_body('public.et_teambuilder(json, refcursor)', (SELECT tb FROM t9_src));
SELECT pg_temp.set_body('public.et_teams(json, refcursor)', (SELECT ts FROM t9_src) || ' -- hand edit');
\echo 'G1b: loading the up script over a hand-edited et_teams. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09_team_side_description.up.sql
ROLLBACK;
\set ON_ERROR_STOP on
DO $$ BEGIN
  IF pg_temp.src('public.et_teams(json, refcursor)') NOT LIKE '%-- hand edit' THEN RAISE EXCEPTION 'FAIL G1b the hand-edited body was replaced'; END IF;
END $$;
SELECT pg_temp.set_body('public.et_teams(json, refcursor)', (SELECT ts FROM t9_src));
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9_pre) THEN RAISE EXCEPTION 'FAIL G1 not back to the state before: %', pg_temp.diff((SELECT st FROM t9_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS G1a G1b a foreign body of et_teambuilder / et_teams: refused, the body kept, no column added: OK';
END $$;

-- G2 a column of that name made by someone else (the functions still have their previous bodies): refused.
ALTER TABLE public."TeamMaster" ADD COLUMN "cSide" text;
\echo 'G2: loading the up script while "TeamMaster"."cSide" already exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09_team_side_description.up.sql
ROLLBACK;
\set ON_ERROR_STOP on
DO $$ BEGIN
  IF pg_temp.h('public.et_teambuilder(json, refcursor)') IS DISTINCT FROM (SELECT tb FROM t9_pre) THEN RAISE EXCEPTION 'FAIL G2 et_teambuilder was replaced'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster' AND column_name = 'cDescription') THEN RAISE EXCEPTION 'FAIL G2 cDescription was added'; END IF;
END $$;
ALTER TABLE public."TeamMaster" DROP COLUMN "cSide";   -- the test's own empty column, in the scratch database
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9_pre) THEN RAISE EXCEPTION 'FAIL G2 not back to the state before'; END IF;
  RAISE NOTICE 'PASS G2 a column of that name already there: refused: OK';
END $$;

-- U01 the up script.
\ir 2026-12-09_team_side_description.up.sql
CREATE FUNCTION pg_temp.tm(p_team uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('side', tm."cSide", 'desc', tm."cDescription", 'name', tm."cTeamname", 'role', tm."nDefaultRoleid")
    FROM public."TeamMaster" tm WHERE tm."nTeamid" = p_team $$;
CREATE TEMP TABLE t9_up AS SELECT pg_temp.state() AS st;
DO $$
DECLARE pre jsonb := (SELECT st FROM t9_pre); up jsonb := (SELECT st FROM t9_up); changed text; cols text;
BEGIN
  SELECT string_agg(c.column_name || ':' || c.data_type || ':' || COALESCE(c.character_maximum_length::text, '-') || ':' || c.is_nullable || ':' || COALESCE(c.column_default, '-'), ',' ORDER BY c.column_name)
    INTO cols FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'TeamMaster' AND c.column_name IN ('cSide', 'cDescription');
  IF cols IS DISTINCT FROM 'cDescription:character varying:500:YES:-,cSide:character varying:1:YES:-' THEN RAISE EXCEPTION 'FAIL U01 columns: %', cols; END IF;
  SELECT string_agg(e.key, ', ' ORDER BY e.key) INTO changed FROM jsonb_each(up->'bodies') e WHERE e.value IS DISTINCT FROM pre->'bodies'->e.key;
  IF changed IS DISTINCT FROM 'et_teambuilder(json,refcursor), et_teams(json,refcursor)' THEN RAISE EXCEPTION 'FAIL U01 functions changed: %', changed; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(up->'bodies')) <> (SELECT count(*) FROM jsonb_object_keys(pre->'bodies')) THEN RAISE EXCEPTION 'FAIL U01 a function was added or dropped'; END IF;
  IF (up->'rows') - 'TeamMaster' IS DISTINCT FROM (pre->'rows') - 'TeamMaster' THEN RAISE EXCEPTION 'FAIL U01 a row of another table changed'; END IF;
  IF EXISTS (SELECT 1 FROM public."TeamMaster" WHERE "cSide" IS NOT NULL OR "cDescription" IS NOT NULL) THEN RAISE EXCEPTION 'FAIL U01 an existing team got a value'; END IF;
  RAISE NOTICE 'PASS U01 up: two nullable columns with no default, et_teambuilder and et_teams replaced, nothing else changed: OK';
END $$;
\ir 2026-12-09_team_side_description.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9_up) THEN RAISE EXCEPTION 'FAIL U01 the second run changed something'; END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- S01 et_teams: the same teams, every old column as before, plus the two new keys (NULL).
DO $$
DECLARE was jsonb := (SELECT teams FROM t9_pre); l jsonb := pg_temp.call('et_teams', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)));
BEGIN
  IF jsonb_array_length(was) = 0 THEN RAISE EXCEPTION 'setup S01 no team before'; END IF;
  IF (SELECT jsonb_agg(x - 'cSide' - 'cDescription') FROM jsonb_array_elements(l) x) IS DISTINCT FROM was THEN RAISE EXCEPTION 'FAIL S01 old columns changed: % (before %)', l, was; END IF;
  IF (SELECT bool_or(NOT (x ? 'cSide') OR NOT (x ? 'cDescription') OR x->>'cSide' IS NOT NULL OR x->>'cDescription' IS NOT NULL) FROM jsonb_array_elements(l) x) THEN RAISE EXCEPTION 'FAIL S01 new keys: %', l; END IF;
  RAISE NOTICE 'PASS S01 et_teams: old columns identical, cSide and cDescription present and NULL: OK';
END $$;

-- S02 'N'.
DO $$
DECLARE r jsonb; st jsonb := pg_temp.snap() - 'TeamMaster';
BEGIN
  r := pg_temp.mkteam('Sided', jsonb_build_object('cSide', 'R', 'cDescription', '  Counsel for the respondent  '));
  IF r IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Team created successful', 'nTeamid', pg_temp.t('Sided')) THEN RAISE EXCEPTION 'FAIL S02 N answer %', r; END IF;
  IF pg_temp.tm(pg_temp.t('Sided')) - 'name' - 'role' IS DISTINCT FROM jsonb_build_object('side', 'R', 'desc', 'Counsel for the respondent') THEN RAISE EXCEPTION 'FAIL S02 stored %', pg_temp.tm(pg_temp.t('Sided')); END IF;
  IF pg_temp.listed(pg_temp.t('Sided'))->>'cSide' IS DISTINCT FROM 'R' OR pg_temp.listed(pg_temp.t('Sided'))->>'cDescription' IS DISTINCT FROM 'Counsel for the respondent' THEN RAISE EXCEPTION 'FAIL S02 listed %', pg_temp.listed(pg_temp.t('Sided')); END IF;
  PERFORM pg_temp.mkteam('Plain');
  PERFORM pg_temp.mkteam('Nulls', jsonb_build_object('cSide', NULL, 'cDescription', NULL));
  IF pg_temp.tm(pg_temp.t('Plain'))->>'side' IS NOT NULL OR pg_temp.tm(pg_temp.t('Plain'))->>'desc' IS NOT NULL
     OR pg_temp.tm(pg_temp.t('Nulls'))->>'side' IS NOT NULL OR pg_temp.tm(pg_temp.t('Nulls'))->>'desc' IS NOT NULL THEN RAISE EXCEPTION 'FAIL S02 N without the keys / with null'; END IF;
  IF pg_temp.snap() - 'TeamMaster' IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL S02 another table was written'; END IF;
  RAISE NOTICE 'PASS S02 N: side and description stored (description trimmed); absent or null = NULL; answer as before: OK';
END $$;

-- S03 'E'.
DO $$
DECLARE t uuid := pg_temp.t('Sided'); r jsonb;
        ed jsonb := jsonb_build_object('permission', 'E', 'nTeamid', pg_temp.t('Sided'), 'cTeamname', 'Sided 2', 'cClr', 'red');
BEGIN
  r := pg_temp.tb(0, ed);
  IF r IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Team updated successful', 'nTeamid', t) THEN RAISE EXCEPTION 'FAIL S03 E answer %', r; END IF;
  IF pg_temp.tm(t) - 'role' IS DISTINCT FROM jsonb_build_object('side', 'R', 'desc', 'Counsel for the respondent', 'name', 'Sided 2') THEN RAISE EXCEPTION 'FAIL S03 E without the keys: %', pg_temp.tm(t); END IF;
  PERFORM pg_temp.ok('S03 E side only', pg_temp.tb(0, ed || jsonb_build_object('cSide', 'T')), 'Team updated successful');
  IF pg_temp.tm(t)->>'side' <> 'T' OR pg_temp.tm(t)->>'desc' <> 'Counsel for the respondent' THEN RAISE EXCEPTION 'FAIL S03 E side only: %', pg_temp.tm(t); END IF;
  PERFORM pg_temp.ok('S03 E description only', pg_temp.tb(0, ed || jsonb_build_object('cDescription', 'Panel')), 'Team updated successful');
  IF pg_temp.tm(t)->>'side' <> 'T' OR pg_temp.tm(t)->>'desc' <> 'Panel' THEN RAISE EXCEPTION 'FAIL S03 E description only: %', pg_temp.tm(t); END IF;
  PERFORM pg_temp.ok('S03 E blank description', pg_temp.tb(0, ed || jsonb_build_object('cDescription', '   ')), 'Team updated successful');
  IF pg_temp.tm(t)->>'desc' IS NOT NULL OR pg_temp.tm(t)->>'side' <> 'T' THEN RAISE EXCEPTION 'FAIL S03 E blank description: %', pg_temp.tm(t); END IF;
  PERFORM pg_temp.ok('S03 E nulls', pg_temp.tb(0, ed || jsonb_build_object('cSide', NULL, 'cDescription', NULL)), 'Team updated successful');
  IF pg_temp.tm(t)->>'side' IS NOT NULL OR pg_temp.tm(t)->>'desc' IS NOT NULL THEN RAISE EXCEPTION 'FAIL S03 E null did not clear: %', pg_temp.tm(t); END IF;
  PERFORM pg_temp.ok('S03 E each side', pg_temp.tb(0, ed || jsonb_build_object('cSide', 'C')), 'Team updated successful');
  PERFORM pg_temp.ok('S03 E each side', pg_temp.tb(0, ed || jsonb_build_object('cSide', 'S')), 'Team updated successful');
  PERFORM pg_temp.ok('S03 E 500 characters', pg_temp.tb(0, ed || jsonb_build_object('cDescription', repeat('x', 500))), 'Team updated successful');
  IF pg_temp.tm(t)->>'side' <> 'S' OR length(pg_temp.tm(t)->>'desc') <> 500 THEN RAISE EXCEPTION 'FAIL S03 E S / 500'; END IF;
  RAISE NOTICE 'PASS S03 E: keys absent = unchanged, a value = stored, null = cleared, a blank description = NULL, 500 characters fit: OK';
END $$;

-- S04 refusals: one row { msg -1 }, nothing written.
DO $$
DECLARE ed jsonb := jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'permission', 'E', 'nTeamid', pg_temp.t('Sided'), 'cTeamname', 'Sided 3', 'cClr', 'green');
        nw jsonb := jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'permission', 'N', 'cTeamname', 'Never made', 'cClr', 'red');
BEGIN
  PERFORM pg_temp.no('S04 E unknown side', 'et_teambuilder', ed || jsonb_build_object('cSide', 'X'), 'Invalid side');
  PERFORM pg_temp.no('S04 E lower case side', 'et_teambuilder', ed || jsonb_build_object('cSide', 'c'), 'Invalid side');
  PERFORM pg_temp.no('S04 E empty side', 'et_teambuilder', ed || jsonb_build_object('cSide', ''), 'Invalid side');
  PERFORM pg_temp.no('S04 E long side', 'et_teambuilder', ed || jsonb_build_object('cSide', 'Claimant'), 'Invalid side');
  PERFORM pg_temp.no('S04 N unknown side', 'et_teambuilder', nw || jsonb_build_object('cSide', 'W'), 'Invalid side');
  PERFORM pg_temp.no('S04 E 501 characters', 'et_teambuilder', ed || jsonb_build_object('cDescription', repeat('x', 501)), 'Description too long');
  PERFORM pg_temp.no('S04 N 501 characters', 'et_teambuilder', nw || jsonb_build_object('cDescription', repeat('x', 501)), 'Description too long');
  RAISE NOTICE 'PASS S04 refusals: Invalid side, Description too long; nothing written: OK';
END $$;

-- S05 the default role key next to the new keys; a team of another case is not touched.
DO $$
DECLARE par uuid := pg_temp.r('Paralegal'); st jsonb := pg_temp.snap() - 'TeamMaster'; t uuid;
BEGIN
  PERFORM pg_temp.mkteam('Both', jsonb_build_object('nDefaultRoleid', par, 'cSide', 'C', 'cDescription', 'Juniors'));
  t := pg_temp.t('Both');
  IF pg_temp.tm(t) IS DISTINCT FROM jsonb_build_object('side', 'C', 'desc', 'Juniors', 'name', 'Both', 'role', par) THEN RAISE EXCEPTION 'FAIL S05 N: %', pg_temp.tm(t); END IF;
  PERFORM pg_temp.no('S05 bad role wins nothing', 'et_teambuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'permission', 'E', 'nTeamid', t, 'cTeamname', 'Both', 'cClr', 'red', 'cSide', 'R', 'nDefaultRoleid', 'nope'), 'Invalid role');
  PERFORM pg_temp.no('S05 team of another case', 'et_teambuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(2), 'permission', 'E', 'nTeamid', t, 'cTeamname', 'Both', 'cClr', 'red', 'cSide', 'R'), 'Team not found');
  IF pg_temp.snap() - 'TeamMaster' IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL S05 another table was written'; END IF;
  RAISE NOTICE 'PASS S05 default role next to the new keys; Invalid role and Team not found as before; only "TeamMaster" written: OK';
END $$;

-- D1 the rollback: refused without the session setting; with it the previous bodies are back and the columns gone.
CREATE TEMP TABLE t9_before_down AS SELECT pg_temp.state() AS st;
\echo 'D1: loading the rollback without the session setting. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09_team_side_description.down.sql
ROLLBACK;
\set ON_ERROR_STOP on
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9_before_down) THEN RAISE EXCEPTION 'FAIL D1 the refused rollback changed something'; END IF;
  RAISE NOTICE 'PASS D1 rollback without the session setting: refused, nothing changed: OK';
END $$;
SELECT set_config('etabella.drop_team_side_description', 'yes', false) AS drop_setting;
\ir 2026-12-09_team_side_description.down.sql
SELECT set_config('etabella.drop_team_side_description', '', false) AS drop_setting;
DO $$
BEGIN
  IF pg_temp.h('public.et_teambuilder(json, refcursor)') IS DISTINCT FROM (SELECT tb FROM t9_pre) OR pg_temp.h('public.et_teams(json, refcursor)') IS DISTINCT FROM (SELECT ts FROM t9_pre) THEN RAISE EXCEPTION 'FAIL D1 the previous bodies are not back'; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t9_pre) THEN RAISE EXCEPTION 'FAIL D1 functions differ from before the up script'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster' AND column_name IN ('cSide', 'cDescription')) THEN RAISE EXCEPTION 'FAIL D1 a column is still there'; END IF;
  IF (pg_temp.state()->'rows') - 'TeamMaster' IS DISTINCT FROM ((SELECT st FROM t9_before_down)->'rows') - 'TeamMaster' THEN RAISE EXCEPTION 'FAIL D1 the rollback changed a row of another table'; END IF;
  IF (SELECT count(*) FROM public."TeamMaster" WHERE "cTeamname" IN ('Sided 2', 'Plain', 'Nulls', 'Both')) <> 4 THEN RAISE EXCEPTION 'FAIL D1 a team row is gone'; END IF;
  RAISE NOTICE 'PASS D1 rollback with the session setting: previous bodies back (hash check), two columns gone, every team row kept: OK';
END $$;

-- D2 the up script again.
\ir 2026-12-09_team_side_description.up.sql
DO $$ BEGIN
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t9_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from the first up'; END IF;
  IF EXISTS (SELECT 1 FROM public."TeamMaster" WHERE "cSide" IS NOT NULL OR "cDescription" IS NOT NULL) THEN RAISE EXCEPTION 'FAIL D2 a value came back'; END IF;
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hashes, the columns back and empty: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-09_team_side_description (G0 G1a G1b G2 U01 S01 S02 S03 S04 S05 D1 D2)'
