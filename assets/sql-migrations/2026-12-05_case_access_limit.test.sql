-- 2026-12-05_case_access_limit.test.sql
--
-- Scratch-database test of 2026-12-05_case_access_limit.up.sql (per-case access limit). The rollback (.down.sql) is
-- NOT run by this test: dropping the column would lose every limit that was set.
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small tables the functions read (column names and types as in the production schema dump; only
--     the columns the functions touch plus the keys), the PREVIOUS body of rt_entry_eligible (copied from
--     2026-10-08_realtime_entry.up.sql), and its own fixture rows. It never deletes anything; the only UPDATE is the one
--     the function under test makes (et_case_accesslimit_set) on the fixture's own TeamRelation rows.
--   * G1 / G2 load the up script over a changed and over a missing rt_entry_eligible (both must be refused and change
--     nothing, ERROR lines expected). Then the up script is loaded, S1..S3, A, B, L, U, E, R, T are run, the up script is
--     loaded a second time (S2, must change nothing).
--   * Nothing is rolled back: leave the scratch database behind.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-05_case_access_limit.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'access limit test: refusing to run on database % (only a database whose name starts with etabella_scratch_acl_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'access limit test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump), cut down to what the functions touch plus the keys.
CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
  "cFname" character varying, "cLname" character varying, "cEmail" character varying, "cProfile" character varying,
  "cStatus" character varying DEFAULT 'A', "isAdmin" boolean DEFAULT false, "dLastlogindt" timestamp without time zone,
  "dCreateDt" timestamp without time zone DEFAULT now(), "nTZid" integer);
CREATE TABLE public."CaseMaster" (
  "nCaseid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cCasename" character varying, "cCaseno" character varying);
CREATE TABLE public."TeamMaster" (
  "nTeamid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "cTeamname" character varying);
CREATE TABLE public."RoleMaster" (
  "nRoleid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cRole" character varying);
CREATE TABLE public."TeamRelation" (
  "nTRid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "nTeamid" uuid, "nUserid" uuid,
  "nRoleid" uuid, "cStatus" character(1) DEFAULT 'A'::bpchar, "dModifyDt" timestamp without time zone DEFAULT now());
CREATE TABLE public."RSessionMaster" (
  "nSesid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "dDelDt" timestamp without time zone);
CREATE TABLE public."RSessionDetail" (
  "nSDid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nSesid" uuid, "nUserid" uuid, "dDelDt" timestamp without time zone);

-- The previous body of rt_entry_eligible, copied from 2026-10-08_realtime_entry.up.sql (the migration the up script's
-- drift guard is written against).
CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid,p_user uuid) RETURNS boolean
LANGUAGE sql STABLE AS $$
 SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" r JOIN public."UserMaster" u ON u."nUserid"=p_user
 WHERE r."nSesid"=p_session AND r."dDelDt" IS NULL AND
   (u."isAdmin" IS TRUE OR EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid"=r."nCaseid" AND t."nUserid"=p_user AND t."cStatus"='A')
    OR EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL)))
$$;

-- Ids: uN = 10000000-0000-4000-8000-0000000000NN, cN = 20000000-0000-4000-8000-00000000000N, tN = 3..., sN = 5...
CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.t(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('30000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.s(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('50000000-0000-4000-8000-00000000000' || n::text)::uuid $$;

-- Fixture that does not depend on the new column.
-- Users. u0 and u4 are super admins; u7 is disabled (cStatus I), u8 has cStatus NULL (also disabled).
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus", "cProfile", "nTZid") VALUES
  (pg_temp.u(0), 'Sam', 'Super', 'sam.super@x.test', true, 'A', 'p0', 1),
  (pg_temp.u(1), 'Ann', 'Admin', 'ann@x.test', false, 'A', NULL, NULL),
  (pg_temp.u(2), 'Bob', 'Member', 'bob@x.test', false, 'A', NULL, NULL),
  (pg_temp.u(3), 'Cara', 'Two', 'cara@x.test', false, 'A', NULL, NULL),
  (pg_temp.u(4), 'Dave', 'Superm', 'dave@x.test', true, 'A', NULL, NULL),
  (pg_temp.u(5), 'Eve', 'Nocase', 'eve@x.test', false, 'A', NULL, NULL),
  (pg_temp.u(6), 'Fay', 'EndedAdmin', 'fay@x.test', false, 'A', NULL, NULL),
  (pg_temp.u(7), 'Gus', 'Disabled', 'gus@x.test', false, 'I', NULL, NULL),
  (pg_temp.u(8), 'Nina', 'Nullstatus', 'nina@x.test', false, NULL, NULL, NULL),
  (pg_temp.u(9), 'Hal', 'Admin2', 'hal@y.test', false, 'A', NULL, NULL),
  (pg_temp.u(10), 'Ivy', 'Partial', 'ivy@x.test', false, 'A', NULL, NULL),
  (pg_temp.u(20), 'Tess', 'N20', 't20@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(21), 'Tess', 'N21', 't21@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(22), 'Tess', 'N22', 't22@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(23), 'Tess', 'N23', 't23@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(24), 'Tess', 'N24', 't24@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(25), 'Tess', 'N25', 't25@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(26), 'Tess', 'N26', 't26@z.test', false, 'A', NULL, NULL),
  (pg_temp.u(30), 'Pat', '100%_x', 'pat@w.test', false, 'A', NULL, NULL);
-- 110 more people so that the page-size cap (100) can be seen.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus")
  SELECT ('60000000-0000-4000-8000-' || lpad(g::text, 12, '0'))::uuid, 'Bulk', 'B' || lpad(g::text, 3, '0'),
         'bulk' || g || '@b.test', false, 'A'
    FROM generate_series(1, 110) g;
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES
  (pg_temp.c(1), 'Alpha', 'A-1'), (pg_temp.c(2), 'Beta', 'B-2'), (pg_temp.c(5), 'Delta', 'D-5');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname") VALUES
  (pg_temp.t(1), pg_temp.c(1), 'Claimant'), (pg_temp.t(2), pg_temp.c(1), 'Respondent'),
  (pg_temp.t(3), pg_temp.c(2), 'Claimant'), (pg_temp.t(5), pg_temp.c(5), 'Panel');
INSERT INTO public."RoleMaster" ("nRoleid", "cRole") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin'), ('40000000-0000-4000-8000-000000000001', 'Member');
INSERT INTO public."RSessionMaster" ("nSesid", "nCaseid", "dDelDt") VALUES
  (pg_temp.s(1), pg_temp.c(1), NULL), (pg_temp.s(2), pg_temp.c(2), NULL), (pg_temp.s(3), pg_temp.c(1), now());

-- Helpers.
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur;
  RETURN out;
END $$;
-- Calls public.<fn>(body, cursor) and returns every row it gives, as a jsonb array.
CREATE FUNCTION pg_temp.call(fn text, body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'rt_call') USING body;
  RETURN pg_temp.fetch_all('rt_call');
END $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;
-- Every TeamRelation row as one hash, optionally leaving out one person's rows in one case.
CREATE FUNCTION pg_temp.snap(p_skip_user uuid DEFAULT NULL, p_skip_case uuid DEFAULT NULL) RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(t::text, '|' ORDER BY t."nTRid"), '')) FROM public."TeamRelation" t
   WHERE NOT (t."nUserid" IS NOT DISTINCT FROM p_skip_user AND t."nCaseid" IS NOT DISTINCT FROM p_skip_case) $$;
-- The six new functions, the old rt_entry_eligible, as one hash of their bodies (to see that a second run changes nothing).
CREATE FUNCTION pg_temp.fn_hash() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg(p.proname || ':' || p.prosrc || ':' || pg_get_function_identity_arguments(p.oid), '|' ORDER BY p.proname))
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
     AND p.proname IN ('et_case_access_ended', 'et_case_access_state', 'et_case_accesslimit_list', 'et_case_accesslimit_set',
                       'et_admin_userlist', 'et_user_endedcases', 'rt_entry_eligible') $$;
CREATE FUNCTION pg_temp.new_objects() RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws(', ',
    CASE WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd') THEN 'column dAccessEnd' END,
    (SELECT string_agg(p.proname, ', ') FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
      AND p.proname IN ('et_case_access_ended', 'et_case_access_state', 'et_case_accesslimit_list', 'et_case_accesslimit_set', 'et_admin_userlist', 'et_user_endedcases'))) $$;
CREATE FUNCTION pg_temp.rt_src() RETURNS text LANGUAGE sql AS $$
  SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)') $$;

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 21) = 'etabella_scratch_acl_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;

-- The previous body, as the up script's guard sees it.
CREATE TEMP TABLE t_old_rt AS SELECT pg_temp.rt_src() AS src;

-- G1 the live rt_entry_eligible is neither the 2026-10-08 body nor the up script's own (here: the old body with a
--    comment, as a hand edit or a later migration would leave it). The up script must refuse before it changes anything:
--    no column, no function, the changed body kept.
CREATE FUNCTION pg_temp.set_rt_body(src text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format('CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid, p_user uuid) RETURNS boolean LANGUAGE sql STABLE AS %L', src);
END $$;
SELECT pg_temp.set_rt_body(E'\n-- changed by hand (test G1)' || (SELECT src FROM t_old_rt));
CREATE TEMP TABLE t_g1 AS SELECT pg_temp.rt_src() AS src;
\echo 'G1: loading the up script over a changed rt_entry_eligible. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-05_case_access_limit.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
SELECT pg_temp.check('G1 up over a changed rt_entry_eligible: refused, nothing created, the changed body kept',
  pg_temp.new_objects() = '' AND pg_temp.rt_src() IS NOT DISTINCT FROM (SELECT src FROM t_g1),
  'created: ' || pg_temp.new_objects());

-- G2 rt_entry_eligible does not exist (renamed aside for the check, then back; nothing is dropped).
ALTER FUNCTION public.rt_entry_eligible(uuid, uuid) RENAME TO rt_entry_eligible_g2;
\echo 'G2: loading the up script with no rt_entry_eligible. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-05_case_access_limit.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
SELECT pg_temp.check('G2 up with no rt_entry_eligible: refused, nothing created',
  pg_temp.new_objects() = '' AND pg_temp.rt_src() IS NULL, 'created: ' || pg_temp.new_objects());
ALTER FUNCTION public.rt_entry_eligible_g2(uuid, uuid) RENAME TO rt_entry_eligible;
SELECT pg_temp.set_rt_body((SELECT src FROM t_old_rt));
SELECT pg_temp.check('G setup: the 2026-10-08 body is back', pg_temp.rt_src() = (SELECT src FROM t_old_rt), 'body differs');

-- The real run.
\ir 2026-12-05_case_access_limit.up.sql

-- S1 the column: timestamptz, nullable, no default.
SELECT pg_temp.check('S1 column "dAccessEnd" is timestamp with time zone, nullable, no default',
  (SELECT count(*) FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd'
      AND data_type = 'timestamp with time zone' AND is_nullable = 'YES' AND column_default IS NULL) = 1,
  'the column is missing or has another shape');

-- Fixture rows that name the new column or follow it. Memberships (CA = case admin role, M = member).
--   c1: u1 admin; u2 member; u3 member in two teams (two rows); u4 super admin; u6 admin whose access ENDED (2020);
--       u10 member, ENDED in c1 (2020) and not limited in c2 (member of c2 too).
--   c2: u9 admin; u10 member.
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "dAccessEnd") VALUES
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(1), '8632ee5c-e854-411c-b83d-c21656ad39ac', NULL),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(2), '40000000-0000-4000-8000-000000000001', NULL),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(3), '40000000-0000-4000-8000-000000000001', NULL),
  (pg_temp.c(1), pg_temp.t(2), pg_temp.u(3), '40000000-0000-4000-8000-000000000001', NULL),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(4), '40000000-0000-4000-8000-000000000001', NULL),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(6), '8632ee5c-e854-411c-b83d-c21656ad39ac', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(10), '40000000-0000-4000-8000-000000000001', '2020-01-01T00:00:00Z'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(9), '8632ee5c-e854-411c-b83d-c21656ad39ac', NULL),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(10), '40000000-0000-4000-8000-000000000001', NULL);

-- A et_case_access_ended in case c5: no row (u20); one row NULL (u21), past (u22), now() (u23), future (u24); two rows
--   past + NULL (u25), both past (u26). u23's row gets now() and the check runs in the same transaction, so the end date
--   equals the check time: ended (the boundary is inclusive).
DO $a$
DECLARE c5 uuid := pg_temp.c(5); m uuid := '40000000-0000-4000-8000-000000000001';
BEGIN
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "dAccessEnd") VALUES
    (c5, pg_temp.t(5), pg_temp.u(21), m, NULL),
    (c5, pg_temp.t(5), pg_temp.u(22), m, '2020-01-01T00:00:00Z'),
    (c5, pg_temp.t(5), pg_temp.u(23), m, now()),
    (c5, pg_temp.t(5), pg_temp.u(24), m, now() + interval '1 hour'),
    (c5, pg_temp.t(5), pg_temp.u(25), m, '2020-01-01T00:00:00Z'),
    (c5, pg_temp.t(5), pg_temp.u(25), m, NULL),
    (c5, pg_temp.t(5), pg_temp.u(26), m, '2020-01-01T00:00:00Z'),
    (c5, pg_temp.t(5), pg_temp.u(26), m, '2021-06-01T00:00:00Z');
  PERFORM pg_temp.check('A1 no row in the case: not ended', public.et_case_access_ended(pg_temp.u(20), c5) IS FALSE, 'u20');
  PERFORM pg_temp.check('A2 one row, NULL: not ended', public.et_case_access_ended(pg_temp.u(21), c5) IS FALSE, 'u21');
  PERFORM pg_temp.check('A3 one row, past: ended', public.et_case_access_ended(pg_temp.u(22), c5) IS TRUE, 'u22');
  PERFORM pg_temp.check('A4 one row, exactly now(): ended (inclusive boundary)', public.et_case_access_ended(pg_temp.u(23), c5) IS TRUE, 'u23');
  PERFORM pg_temp.check('A5 one row, future: not ended', public.et_case_access_ended(pg_temp.u(24), c5) IS FALSE, 'u24');
  PERFORM pg_temp.check('A6 two rows, past + NULL: not ended', public.et_case_access_ended(pg_temp.u(25), c5) IS FALSE, 'u25');
  PERFORM pg_temp.check('A7 two rows, both past: ended', public.et_case_access_ended(pg_temp.u(26), c5) IS TRUE, 'u26');
  PERFORM pg_temp.check('A8 NULL arguments: false, not NULL',
    public.et_case_access_ended(NULL, c5) IS FALSE AND public.et_case_access_ended(pg_temp.u(22), NULL) IS FALSE
    AND public.et_case_access_ended(NULL, NULL) IS FALSE, 'NULL arguments');
  PERFORM pg_temp.check('A9 the ended rule is per case: u10 ended in c1, not in c2',
    public.et_case_access_ended(pg_temp.u(10), pg_temp.c(1)) IS TRUE AND public.et_case_access_ended(pg_temp.u(10), pg_temp.c(2)) IS FALSE, 'u10');
  PERFORM pg_temp.check('A10 et_case_access_ended is STABLE',
    (SELECT p.provolatile FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_case_access_ended(uuid, uuid)')) = 's', 'volatility');
END $a$;

-- S2 a second run of the up script changes nothing: same rows, same function bodies, one column.
CREATE TEMP TABLE t_s2 AS SELECT pg_temp.snap() AS rows_hash, pg_temp.fn_hash() AS fn_hash;
\ir 2026-12-05_case_access_limit.up.sql
SELECT pg_temp.check('S2 the up script run twice is a no-op (rows, six functions and rt_entry_eligible unchanged, one column)',
  pg_temp.snap() = (SELECT rows_hash FROM t_s2) AND pg_temp.fn_hash() = (SELECT fn_hash FROM t_s2)
  AND (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd') = 1,
  'a second run changed something');

-- B et_case_accesslimit_set
DO $b$
DECLARE
  c1 uuid := pg_temp.c(1); c2 uuid := pg_temp.c(2);
  u0 uuid := pg_temp.u(0); u1 uuid := pg_temp.u(1); u2 uuid := pg_temp.u(2); u3 uuid := pg_temp.u(3); u4 uuid := pg_temp.u(4);
  u5 uuid := pg_temp.u(5); u6 uuid := pg_temp.u(6); u9 uuid := pg_temp.u(9); u10 uuid := pg_temp.u(10);
  before text; r jsonb; v jsonb; bad text;
  na jsonb := '[{"msg": -1, "value": "Not allowed"}]';
BEGIN
  before := pg_temp.snap();
  -- B1 Not allowed: a plain member, a non-member, a case admin of another case, an ended case admin, an unknown or
  --    missing caller. Checked first: the other inputs are bad as well and are not looked at.
  bad := NULL;
  FOR v IN SELECT b FROM (VALUES
      (jsonb_build_object('nMasterid', u2, 'nCaseid', c1, 'nUserid', u5, 'dAccessEnd', 'rubbish')),
      (jsonb_build_object('nMasterid', u5, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-01-01T00:00:00Z')),
      (jsonb_build_object('nMasterid', u9, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-01-01T00:00:00Z')),
      (jsonb_build_object('nMasterid', u6, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-01-01T00:00:00Z')),
      (jsonb_build_object('nMasterid', '90000000-0000-4000-8000-000000000099', 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-01-01T00:00:00Z')),
      (jsonb_build_object('nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-01-01T00:00:00Z')),
      ('{"nMasterid": "abc", "nCaseid": "x", "nUserid": "y"}'::jsonb)) t(b) LOOP
    r := pg_temp.call('et_case_accesslimit_set', v);
    IF r IS DISTINCT FROM na THEN bad := concat_ws('; ', bad, format('%s -> %s', v, r)); END IF;
  END LOOP;
  PERFORM pg_temp.check('B1 not allowed: plain member, non-member, admin of another case, ended admin, unknown / missing caller; nothing written',
    bad IS NULL AND pg_temp.snap() = before, concat_ws('; ', bad, 'rows changed'));

  -- B2 Not a member: the target has no row in the case (u5 in c1; u0, a super admin with no row, also reads Not a member)
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u5, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B2a not a member', r = '[{"msg": -1, "value": "Not a member"}]', r::text);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u0, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B2b a super admin who is no member: Not a member (membership first)', r = '[{"msg": -1, "value": "Not a member"}]', r::text);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u9, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B2c a member of another case only: Not a member', r = '[{"msg": -1, "value": "Not a member"}]', r::text);

  -- B3 Super admin cannot be limited (u4 is a member of c1); also when the caller is a super admin, and when the target is the caller
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u4, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B3a case admin limiting a super admin', r = '[{"msg": -1, "value": "Super admin cannot be limited"}]', r::text);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u4, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B3b super admin limiting another super admin', r = '[{"msg": -1, "value": "Super admin cannot be limited"}]', r::text);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nUserid', u4, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B3c super admin limiting himself: the super admin refusal comes first', r = '[{"msg": -1, "value": "Super admin cannot be limited"}]', r::text);

  -- B4 Cannot limit yourself (a case admin)
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u1, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B4 case admin limiting himself', r = '[{"msg": -1, "value": "Cannot limit yourself"}]', r::text);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u1, 'dAccessEnd', NULL));
  PERFORM pg_temp.check('B4b case admin clearing his own limit is refused too', r = '[{"msg": -1, "value": "Cannot limit yourself"}]', r::text);

  -- B5 Invalid date: not a string, not a timestamp, empty, infinity, the key missing. No error, nothing written.
  bad := NULL;
  FOR v IN SELECT b FROM (VALUES
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', 'not a date')),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '')),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-13-45')),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', 123)),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', true)),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', 'infinity')),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '-infinity')),
      (jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u2))) t(b) LOOP
    r := pg_temp.call('et_case_accesslimit_set', v);
    IF r IS DISTINCT FROM '[{"msg": -1, "value": "Invalid date"}]'::jsonb THEN bad := concat_ws('; ', bad, format('%s -> %s', v, r)); END IF;
  END LOOP;
  PERFORM pg_temp.check('B5 invalid date: text that is no timestamp, empty, a number, a boolean, infinity, a missing key; nothing written',
    bad IS NULL AND pg_temp.snap() = before, concat_ws('; ', bad, 'rows changed'));

  -- B6 success by a case admin: u3 has two rows in c1; both change; no other row changes; the reply carries the value.
  before := pg_temp.snap(u3, c1);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u3, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B6a success reply', r->0->>'msg' = '1' AND r->0->>'value' = 'Updated'
    AND (r->0->>'dAccessEnd')::timestamptz = '2030-01-01T00:00:00Z', r::text);
  PERFORM pg_temp.check('B6b both rows of u3 in c1 written, every other row untouched',
    (SELECT count(*) FROM public."TeamRelation" t WHERE t."nUserid" = u3 AND t."nCaseid" = c1 AND t."dAccessEnd" = '2030-01-01T00:00:00Z') = 2
    AND pg_temp.snap(u3, c1) = before, 'rows');
  -- B7 a limit in one case does not touch the person's rows in another case (u10: c1 ended 2020, c2 open), set by c2's admin
  before := pg_temp.snap(u10, c2);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u9, 'nCaseid', c2, 'nUserid', u10, 'dAccessEnd', '2031-02-03T04:05:06Z'));
  PERFORM pg_temp.check('B7 u9 (admin of c2) limits u10 in c2; u10''s c1 row and every other row untouched',
    r->0->>'value' = 'Updated' AND pg_temp.snap(u10, c2) = before
    AND (SELECT count(*) FROM public."TeamRelation" t WHERE t."nUserid" = u10 AND t."nCaseid" = c2 AND t."dAccessEnd" = '2031-02-03T04:05:06Z') = 1, r::text);
  -- B8 a super admin (no row in the case) may set; a past date is allowed and ends access now
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2020-05-05T00:00:00Z'));
  PERFORM pg_temp.check('B8 super admin sets a past date: stored, the person is ended now',
    r->0->>'value' = 'Updated' AND public.et_case_access_ended(u2, c1) IS TRUE, r::text);
  -- B9 null clears (JSON null), all rows of the person in the case
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', NULL));
  PERFORM pg_temp.check('B9a JSON null clears: Updated, dAccessEnd null in the reply, the person is not ended',
    r->0->>'msg' = '1' AND r->0->>'value' = 'Updated' AND r->0 ? 'dAccessEnd' AND r->0->'dAccessEnd' = 'null'::jsonb
    AND public.et_case_access_ended(u2, c1) IS FALSE, r::text);
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nUserid', u3, 'dAccessEnd', NULL));
  PERFORM pg_temp.check('B9b null clears both rows of u3',
    r->0->>'value' = 'Updated' AND (SELECT count(*) FROM public."TeamRelation" t WHERE t."nUserid" = u3 AND t."nCaseid" = c1 AND t."dAccessEnd" IS NULL) = 2, r::text);
  -- B10 a case admin whose own access has ended may not set or list (u6 is a case admin of c1, ended 2020)
  r := pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', u6, 'nCaseid', c1, 'nUserid', u2, 'dAccessEnd', '2030-01-01T00:00:00Z'));
  PERFORM pg_temp.check('B10a ended case admin: set is Not allowed', r = na, r::text);
  r := pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', u6, 'nCaseid', c1));
  PERFORM pg_temp.check('B10b ended case admin: list is Not allowed', r = na, r::text);
END $b$;

-- L et_case_accesslimit_list
DO $l$
DECLARE
  c1 uuid := pg_temp.c(1); u0 uuid := pg_temp.u(0); u1 uuid := pg_temp.u(1); u2 uuid := pg_temp.u(2); u3 uuid := pg_temp.u(3);
  u6 uuid := pg_temp.u(6); u9 uuid := pg_temp.u(9); u10 uuid := pg_temp.u(10);
  r jsonb; rows jsonb; bad text;
BEGIN
  r := pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', u1, 'nCaseid', c1));
  rows := r->0->'jRows';
  PERFORM pg_temp.check('L1 case admin gets msg 1 and one entry per member of c1 (u1 u2 u3 u4 u6 u10 = 6; u3 has two rows, one entry)',
    jsonb_array_length(r) = 1 AND r->0->>'msg' = '1' AND jsonb_array_length(rows) = 6
    AND (SELECT count(DISTINCT e->>'nUserid') FROM jsonb_array_elements(rows) e) = 6
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE (SELECT count(*) FROM jsonb_object_keys(e)) <> 4 OR NOT (e ?& ARRAY['nUserid', 'dAccessEnd', 'bEnded', 'bAdmin'])), r::text);
  PERFORM pg_temp.check('L2 bEnded: u6 and u10 ended, the rest not; dAccessEnd null for no limit',
    (SELECT string_agg(e->>'nUserid', ',' ORDER BY e->>'nUserid') FROM jsonb_array_elements(rows) e WHERE e->'bEnded' = 'true'::jsonb)
      = u6::text || ',' || u10::text
    AND (SELECT e->'dAccessEnd' FROM jsonb_array_elements(rows) e WHERE e->>'nUserid' = u2::text) = 'null'::jsonb
    AND (SELECT (e->>'dAccessEnd')::timestamptz FROM jsonb_array_elements(rows) e WHERE e->>'nUserid' = u10::text) = '2020-01-01T00:00:00Z', rows::text);
  r := pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', u0, 'nCaseid', c1));
  PERFORM pg_temp.check('L3 super admin may list', r->0->>'msg' = '1' AND jsonb_array_length(r->0->'jRows') = 6, r::text);
  r := pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', u0, 'nCaseid', pg_temp.c(4)));
  PERFORM pg_temp.check('L4 a case with no members: jRows is [] not NULL', r->0->>'msg' = '1' AND r->0->'jRows' = '[]'::jsonb, r::text);
  bad := NULL;
  FOR r IN SELECT pg_temp.call('et_case_accesslimit_list', b) FROM (VALUES
      (jsonb_build_object('nMasterid', u2, 'nCaseid', c1)), (jsonb_build_object('nMasterid', u9, 'nCaseid', c1)),
      (jsonb_build_object('nMasterid', pg_temp.u(5), 'nCaseid', c1)), (jsonb_build_object('nCaseid', c1)),
      ('{"nMasterid": "abc"}'::jsonb)) t(b) LOOP
    IF r IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb THEN bad := concat_ws('; ', bad, r::text); END IF;
  END LOOP;
  PERFORM pg_temp.check('L5 plain member, admin of another case, non-member, missing / malformed caller: Not allowed', bad IS NULL, bad);
  -- a person with one ended and one open row (u3 after a later team add) is not ended and shows no date
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "dAccessEnd")
    VALUES (pg_temp.c(2), pg_temp.t(3), pg_temp.u(40), '40000000-0000-4000-8000-000000000001', '2020-01-01T00:00:00Z'),
           (pg_temp.c(2), pg_temp.t(3), pg_temp.u(40), '40000000-0000-4000-8000-000000000001', NULL);
  r := pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', u0, 'nCaseid', pg_temp.c(2)));
  PERFORM pg_temp.check('L6b bAdmin false for a member with no UserMaster row',
    (SELECT e->'bAdmin' FROM jsonb_array_elements(r->0->'jRows') e WHERE e->>'nUserid' = pg_temp.u(40)::text) = 'false'::jsonb, r::text);
  PERFORM pg_temp.check('L6 past + open row: one entry, not ended, no date',
    (SELECT count(*) FROM jsonb_array_elements(r->0->'jRows') e WHERE e->>'nUserid' = pg_temp.u(40)::text) = 1
    AND (SELECT e->'bEnded' FROM jsonb_array_elements(r->0->'jRows') e WHERE e->>'nUserid' = pg_temp.u(40)::text) = 'false'::jsonb
    AND (SELECT e->'dAccessEnd' FROM jsonb_array_elements(r->0->'jRows') e WHERE e->>'nUserid' = pg_temp.u(40)::text) = 'null'::jsonb, r::text);
  -- u4 is a super admin and a member of c1 (every other member of c1 is ordinary)
  r := pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', u0, 'nCaseid', c1));
  PERFORM pg_temp.check('L7 a super admin member has bAdmin true, every other member false',
    (SELECT count(*) FROM jsonb_array_elements(r->0->'jRows') e WHERE e->'bAdmin' = 'true'::jsonb) = 1
    AND (SELECT e->'bAdmin' FROM jsonb_array_elements(r->0->'jRows') e WHERE e->>'nUserid' = pg_temp.u(4)::text) = 'true'::jsonb, r::text);
END $l$;
-- u40 (L6) has no UserMaster row; the list does not need one.

-- U et_admin_userlist. People: 19 named + 110 bulk = 129 (u40 of L6 has no UserMaster row and is not listed).
DO $u$
DECLARE
  u0 uuid := pg_temp.u(0); u1 uuid := pg_temp.u(1); u2 uuid := pg_temp.u(2);
  admin jsonb; r jsonb; rows jsonb; bad text; ids text; want text;
BEGIN
  admin := jsonb_build_object('nMasterid', u0);
  -- U1 not a super admin
  r := pg_temp.call('et_admin_userlist', jsonb_build_object('nMasterid', u1));
  PERFORM pg_temp.check('U1a case admin refused', r = '[{"msg": -1, "value": "Not allowed"}]', left(r::text, 100));
  r := pg_temp.call('et_admin_userlist', jsonb_build_object('nMasterid', u2));
  PERFORM pg_temp.check('U1b plain member refused', r = '[{"msg": -1, "value": "Not allowed"}]', left(r::text, 100));
  r := pg_temp.call('et_admin_userlist', '{}'::jsonb);
  PERFORM pg_temp.check('U1c missing caller refused', r = '[{"msg": -1, "value": "Not allowed"}]', left(r::text, 100));
  r := pg_temp.call('et_admin_userlist', '{"nMasterid": "abc"}'::jsonb);
  PERFORM pg_temp.check('U1d malformed caller refused', r = '[{"msg": -1, "value": "Not allowed"}]', left(r::text, 100));

  -- U2 shape: one row, the headline fields, 50 per page by default, total 129, jRows never NULL, row keys exactly as agreed
  r := pg_temp.call('et_admin_userlist', admin);
  rows := r->0->'jRows';
  PERFORM pg_temp.check('U2a one row { msg 1, value Users, nTotal 129, nPageNumber 1, nPageSize 50, jRows (50) }',
    jsonb_array_length(r) = 1 AND r->0->>'msg' = '1' AND r->0->>'value' = 'Users' AND (r->0->>'nTotal')::int = 129
    AND (r->0->>'nPageNumber')::int = 1 AND (r->0->>'nPageSize')::int = 50 AND jsonb_array_length(rows) = 50
    AND (SELECT count(*) FROM jsonb_object_keys(r->0)) = 6, left(r::text, 300));
  PERFORM pg_temp.check('U2b every jRows entry has exactly the 13 agreed keys, jCases an array, nCases / nEnded numbers',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e
                 WHERE (SELECT count(*) FROM jsonb_object_keys(e)) <> 13
                    OR NOT (e ?& ARRAY['nUserid', 'cFname', 'cLname', 'cEmail', 'cProfile', 'nTZid', 'cStatus', 'isAdmin', 'dLastlogindt', 'dCreateDt', 'nCases', 'nEnded', 'jCases'])
                    OR jsonb_typeof(e->'jCases') <> 'array' OR jsonb_typeof(e->'nCases') <> 'number' OR jsonb_typeof(e->'nEnded') <> 'number'
                    OR jsonb_typeof(e->'isAdmin') <> 'boolean'), left(rows::text, 300));
  PERFORM pg_temp.check('U2c order: cFname, cLname, nUserid',
    (SELECT array_agg(e->>'nUserid' ORDER BY o) FROM jsonb_array_elements(rows) WITH ORDINALITY q(e, o))
    = (SELECT array_agg("nUserid"::text ORDER BY "cFname", "cLname", "nUserid") FROM (SELECT * FROM public."UserMaster" ORDER BY "cFname", "cLname", "nUserid" LIMIT 50) s), 'order');

  -- U3 a person with no case is listed with nCases 0, nEnded 0, jCases [] (never NULL); everyone's jCases is an array
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "eve"}');
  rows := r->0->'jRows';
  PERFORM pg_temp.check('U3 u5 (no case): listed, nCases 0, nEnded 0, jCases []',
    jsonb_array_length(rows) = 1 AND rows->0->>'nUserid' = pg_temp.u(5)::text AND (rows->0->>'nCases')::int = 0
    AND (rows->0->>'nEnded')::int = 0 AND rows->0->'jCases' = '[]'::jsonb, rows::text);

  -- U4 cases: u10 has c1 (ended) and c2 (open): nCases 2, nEnded 1, jCases with the 10 agreed keys, in case-name order
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "ivy@x.test"}');
  rows := r->0->'jRows';
  PERFORM pg_temp.check('U4a u10: nCases 2, nEnded 1, two jCases entries of 10 keys, Alpha then Beta',
    jsonb_array_length(rows) = 1 AND (rows->0->>'nCases')::int = 2 AND (rows->0->>'nEnded')::int = 1
    AND jsonb_array_length(rows->0->'jCases') = 2
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rows->0->'jCases') e
                     WHERE (SELECT count(*) FROM jsonb_object_keys(e)) <> 10
                        OR NOT (e ?& ARRAY['nCaseid', 'cCasename', 'cCaseno', 'nTeamid', 'cTeamname', 'nRoleid', 'cRole', 'cStatus', 'dAccessEnd', 'bEnded']))
    AND rows->0->'jCases'->0->>'cCasename' = 'Alpha' AND rows->0->'jCases'->1->>'cCasename' = 'Beta', rows::text);
  PERFORM pg_temp.check('U4b jCases entry: Alpha is ended with its date, role Member, team Claimant, case no A-1; Beta open (dAccessEnd set by B7 but in the future)',
    (rows->0->'jCases'->0->>'bEnded')::boolean IS TRUE AND (rows->0->'jCases'->0->>'dAccessEnd')::timestamptz = '2020-01-01T00:00:00Z'
    AND rows->0->'jCases'->0->>'cRole' = 'Member' AND rows->0->'jCases'->0->>'cTeamname' = 'Claimant' AND rows->0->'jCases'->0->>'cCaseno' = 'A-1'
    AND rows->0->'jCases'->0->>'cStatus' = 'A' AND rows->0->'jCases'->0->>'nCaseid' = pg_temp.c(1)::text
    AND (rows->0->'jCases'->1->>'bEnded')::boolean IS FALSE AND (rows->0->'jCases'->1->>'dAccessEnd')::timestamptz = '2031-02-03T04:05:06Z', rows::text);
  -- u3 has two rows in c1: one case (nCases 1), two jCases entries; u25 past + open: not ended, nEnded 0
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "cara"}');
  rows := r->0->'jRows';
  PERFORM pg_temp.check('U4c u3 (two rows in one case): nCases 1, nEnded 0, two jCases entries',
    (rows->0->>'nCases')::int = 1 AND (rows->0->>'nEnded')::int = 0 AND jsonb_array_length(rows->0->'jCases') = 2, rows::text);
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "t25@z"}');
  rows := r->0->'jRows';
  PERFORM pg_temp.check('U4d u25 (past + open row): not ended, nEnded 0, both entries bEnded false',
    (rows->0->>'nCases')::int = 1 AND (rows->0->>'nEnded')::int = 0
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rows->0->'jCases') e WHERE e->'bEnded' <> 'false'::jsonb), rows::text);

  -- U5 filters. ended = ended in at least one case: u6, u10, u22, u23, u26; disabled = cStatus not 'A' (NULL included): u7, u8
  r := pg_temp.call('et_admin_userlist', admin || '{"cFilter": "ended"}');
  ids := (SELECT string_agg(e->>'nUserid', ',' ORDER BY e->>'nUserid') FROM jsonb_array_elements(r->0->'jRows') e);
  want := (SELECT string_agg(x::text, ',' ORDER BY x::text) FROM unnest(ARRAY[pg_temp.u(6), pg_temp.u(10), pg_temp.u(22), pg_temp.u(23), pg_temp.u(26)]) x);
  PERFORM pg_temp.check('U5a cFilter ended: u6 u10 u22 u23 u26 only, nTotal 5', ids = want AND (r->0->>'nTotal')::int = 5, concat_ws(' / ', ids, want));
  r := pg_temp.call('et_admin_userlist', admin || '{"cFilter": "disabled"}');
  ids := (SELECT string_agg(e->>'nUserid', ',' ORDER BY e->>'nUserid') FROM jsonb_array_elements(r->0->'jRows') e);
  want := (SELECT string_agg(x::text, ',' ORDER BY x::text) FROM unnest(ARRAY[pg_temp.u(7), pg_temp.u(8)]) x);
  PERFORM pg_temp.check('U5b cFilter disabled: u7 (I) and u8 (NULL status) only, nTotal 2', ids = want AND (r->0->>'nTotal')::int = 2, concat_ws(' / ', ids, want));
  r := pg_temp.call('et_admin_userlist', admin || '{"cFilter": "all"}');
  PERFORM pg_temp.check('U5c cFilter all: everyone, nTotal 129', (r->0->>'nTotal')::int = 129, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cFilter": "something else"}');
  PERFORM pg_temp.check('U5d an unknown cFilter reads as all', (r->0->>'nTotal')::int = 129, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cFilter": "ended", "cSearch": "tess"}');
  PERFORM pg_temp.check('U5e filter and search together: ended among the Tess people = u22 u23 u26', (r->0->>'nTotal')::int = 3, r->0->>'nTotal');

  -- U6 search: first name, last name, e-mail, "first last", case-insensitive, no wildcard from the caller
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "CARA"}');
  PERFORM pg_temp.check('U6a search on first name, upper case', (r->0->>'nTotal')::int = 1 AND r->0->'jRows'->0->>'nUserid' = pg_temp.u(3)::text, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "endedADMIN"}');
  PERFORM pg_temp.check('U6b search on last name, mixed case', (r->0->>'nTotal')::int = 1 AND r->0->'jRows'->0->>'nUserid' = pg_temp.u(6)::text, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "HAL@Y.TEST"}');
  PERFORM pg_temp.check('U6c search on e-mail, upper case', (r->0->>'nTotal')::int = 1 AND r->0->'jRows'->0->>'nUserid' = pg_temp.u(9)::text, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "ann admin"}');
  PERFORM pg_temp.check('U6d search on "first last"', (r->0->>'nTotal')::int = 1 AND r->0->'jRows'->0->>'nUserid' = pg_temp.u(1)::text, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "%"}');
  PERFORM pg_temp.check('U6e a "%" in the search is a character, not a wildcard (only u30 has one)', (r->0->>'nTotal')::int = 1 AND r->0->'jRows'->0->>'nUserid' = pg_temp.u(30)::text, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "_"}');
  PERFORM pg_temp.check('U6f an "_" in the search is a character, not a wildcard', (r->0->>'nTotal')::int = 1 AND r->0->'jRows'->0->>'nUserid' = pg_temp.u(30)::text, r->0->>'nTotal');
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "no such person"}');
  PERFORM pg_temp.check('U6g no match: nTotal 0 and jRows [] (not NULL)', (r->0->>'nTotal')::int = 0 AND r->0->'jRows' = '[]'::jsonb AND r->0->>'msg' = '1', r::text);
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "  "}');
  PERFORM pg_temp.check('U6h a blank search is no search', (r->0->>'nTotal')::int = 129, r->0->>'nTotal');

  -- U7 paging: default 50, cap 100, page 2, bad values read as the defaults
  r := pg_temp.call('et_admin_userlist', admin || '{"pageSize": 500}');
  PERFORM pg_temp.check('U7a pageSize 500 returns at most 100 rows and reports nPageSize 100',
    jsonb_array_length(r->0->'jRows') = 100 AND (r->0->>'nPageSize')::int = 100 AND (r->0->>'nTotal')::int = 129, r->0->>'nPageSize');
  r := pg_temp.call('et_admin_userlist', admin || '{"pageSize": 100, "pageNumber": 2}');
  PERFORM pg_temp.check('U7b page 2 of 100: the last 29', jsonb_array_length(r->0->'jRows') = 29 AND (r->0->>'nPageNumber')::int = 2, r->0->>'nPageNumber');
  r := pg_temp.call('et_admin_userlist', admin || '{"pageSize": "10", "pageNumber": "3"}');
  PERFORM pg_temp.check('U7c page size and number as text', jsonb_array_length(r->0->'jRows') = 10 AND (r->0->>'nPageNumber')::int = 3 AND (r->0->>'nPageSize')::int = 10, r->0->>'nPageSize');
  r := pg_temp.call('et_admin_userlist', admin || '{"pageSize": 0, "pageNumber": -4}');
  PERFORM pg_temp.check('U7d size 0 / page -4 read as the defaults (50, page 1)', (r->0->>'nPageSize')::int = 50 AND (r->0->>'nPageNumber')::int = 1 AND jsonb_array_length(r->0->'jRows') = 50, r->0->>'nPageSize');
  r := pg_temp.call('et_admin_userlist', admin || '{"pageSize": "abc", "pageNumber": "x"}');
  PERFORM pg_temp.check('U7e non-numeric size / page read as the defaults', (r->0->>'nPageSize')::int = 50 AND (r->0->>'nPageNumber')::int = 1, r->0->>'nPageSize');
  r := pg_temp.call('et_admin_userlist', admin || '{"pageNumber": 99}');
  PERFORM pg_temp.check('U7f a page past the end: no rows, jRows [] (not NULL), the total is still right', r->0->'jRows' = '[]'::jsonb AND (r->0->>'nTotal')::int = 129, r::text);
  r := pg_temp.call('et_admin_userlist', admin || '{"pageNumber": 99999999999999}');
  PERFORM pg_temp.check('U7g an absurd page number does not raise', r->0->>'msg' = '1', left(r::text, 100));
  -- jCases is an array on every row of a full page
  r := pg_temp.call('et_admin_userlist', admin || '{"pageSize": 100}');
  PERFORM pg_temp.check('U7h jCases is never NULL, on any of 100 rows',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r->0->'jRows') e WHERE jsonb_typeof(e->'jCases') IS DISTINCT FROM 'array'), 'jCases');
  -- the super admin is listed too, isAdmin true
  r := pg_temp.call('et_admin_userlist', admin || '{"cSearch": "sam.super"}');
  PERFORM pg_temp.check('U8 a super admin is listed, isAdmin true, with cProfile and nTZid',
    (r->0->'jRows'->0->>'isAdmin')::boolean IS TRUE AND r->0->'jRows'->0->>'cProfile' = 'p0' AND (r->0->'jRows'->0->>'nTZid')::int = 1, r::text);
END $u$;

-- E et_user_endedcases
DO $e$
DECLARE r jsonb; u0 uuid := pg_temp.u(0);
BEGIN
  r := pg_temp.call('et_user_endedcases', jsonb_build_object('nMasterid', pg_temp.u(10)));
  PERFORM pg_temp.check('E1 u10: only the ended case (Alpha), with the four keys and the end date',
    jsonb_array_length(r) = 1 AND r->0->>'msg' = '1' AND jsonb_array_length(r->0->'jRows') = 1
    AND r->0->'jRows'->0->>'nCaseid' = pg_temp.c(1)::text AND r->0->'jRows'->0->>'cCasename' = 'Alpha' AND r->0->'jRows'->0->>'cCaseno' = 'A-1'
    AND (r->0->'jRows'->0->>'dAccessEnd')::timestamptz = '2020-01-01T00:00:00Z' AND (SELECT count(*) FROM jsonb_object_keys(r->0->'jRows'->0)) = 4, r::text);
  r := pg_temp.call('et_user_endedcases', jsonb_build_object('nMasterid', pg_temp.u(26)));
  PERFORM pg_temp.check('E2 u26 (two past rows in a case): one entry, the latest end (2021-06-01)',
    jsonb_array_length(r->0->'jRows') = 1 AND (r->0->'jRows'->0->>'dAccessEnd')::timestamptz = '2021-06-01T00:00:00Z', r::text);
  r := pg_temp.call('et_user_endedcases', jsonb_build_object('nMasterid', pg_temp.u(25)));
  PERFORM pg_temp.check('E3 u25 (past + open row): not ended, []', r->0->>'msg' = '1' AND r->0->'jRows' = '[]'::jsonb, r::text);
  r := pg_temp.call('et_user_endedcases', jsonb_build_object('nMasterid', pg_temp.u(2)));
  PERFORM pg_temp.check('E4 a member who is not ended: [] (not NULL)', r->0->>'msg' = '1' AND r->0->'jRows' = '[]'::jsonb, r::text);
  -- a super admin who also has an ended row gets [] (make one: u4 is a super admin member of c1; his row is open, so use u0 with a row)
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "dAccessEnd")
    VALUES (pg_temp.c(2), pg_temp.t(3), u0, '40000000-0000-4000-8000-000000000001', '2020-01-01T00:00:00Z');
  r := pg_temp.call('et_user_endedcases', jsonb_build_object('nMasterid', u0));
  PERFORM pg_temp.check('E5 a super admin gets [] even with an ended row', r->0->>'msg' = '1' AND r->0->'jRows' = '[]'::jsonb, r::text);
  r := pg_temp.call('et_user_endedcases', '{}'::jsonb);
  PERFORM pg_temp.check('E6 a missing caller: [] (nobody is ended)', r->0->>'msg' = '1' AND r->0->'jRows' = '[]'::jsonb, r::text);
END $e$;

-- T et_case_access_state
DO $t$
DECLARE r jsonb;
BEGIN
  r := pg_temp.call('et_case_access_state', jsonb_build_object('nUserid', pg_temp.u(10), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.check('T1 member, ended', r = '[{"bMember": true, "bEnded": true}]', r::text);
  r := pg_temp.call('et_case_access_state', jsonb_build_object('nUserid', pg_temp.u(10), 'nCaseid', pg_temp.c(2)));
  PERFORM pg_temp.check('T2 member, not ended', r = '[{"bMember": true, "bEnded": false}]', r::text);
  r := pg_temp.call('et_case_access_state', jsonb_build_object('nUserid', pg_temp.u(5), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.check('T3 not a member', r = '[{"bMember": false, "bEnded": false}]', r::text);
  r := pg_temp.call('et_case_access_state', '{"nUserid": "abc"}'::jsonb);
  PERFORM pg_temp.check('T4 malformed ids: not a member, not ended, no error', r = '[{"bMember": false, "bEnded": false}]', r::text);
END $t$;

-- R rt_entry_eligible. s1 = live-capable session of c1, s2 of c2, s3 of c1 but deleted.
DO $r$
DECLARE s1 uuid := pg_temp.s(1); s2 uuid := pg_temp.s(2); s3 uuid := pg_temp.s(3);
BEGIN
  PERFORM pg_temp.check('R1 member not ended: eligible as before', public.rt_entry_eligible(s1, pg_temp.u(2)) IS TRUE, 'u2 s1');
  PERFORM pg_temp.check('R2 member ended in the session''s case: not eligible', public.rt_entry_eligible(s1, pg_temp.u(10)) IS FALSE, 'u10 s1');
  PERFORM pg_temp.check('R3 the same person, a session of the case where he is not ended: eligible', public.rt_entry_eligible(s2, pg_temp.u(10)) IS TRUE, 'u10 s2');
  INSERT INTO public."RSessionDetail" ("nSesid", "nUserid", "dDelDt") VALUES (s1, pg_temp.u(10), NULL), (s1, pg_temp.u(5), NULL);
  PERFORM pg_temp.check('R4 ended member who is also assigned to the session: still not eligible (D8)', public.rt_entry_eligible(s1, pg_temp.u(10)) IS FALSE, 'u10 assigned');
  PERFORM pg_temp.check('R5 a non-member who is assigned (never in the case): eligible as before', public.rt_entry_eligible(s1, pg_temp.u(5)) IS TRUE, 'u5 assigned');
  PERFORM pg_temp.check('R6 a non-member not assigned: not eligible as before', public.rt_entry_eligible(s1, pg_temp.u(7)) IS FALSE, 'u7');
  PERFORM pg_temp.check('R7 super admin: eligible (never limited), also with an ended row of his own',
    public.rt_entry_eligible(s1, pg_temp.u(0)) IS TRUE AND public.rt_entry_eligible(s2, pg_temp.u(0)) IS TRUE, 'u0');
  PERFORM pg_temp.check('R8 case admin whose access ended: not eligible', public.rt_entry_eligible(s1, pg_temp.u(6)) IS FALSE, 'u6');
  PERFORM pg_temp.check('R9 a deleted session: nobody (as before)', public.rt_entry_eligible(s3, pg_temp.u(2)) IS FALSE AND public.rt_entry_eligible(s3, pg_temp.u(0)) IS FALSE, 's3');
  PERFORM pg_temp.check('R10 NULL arguments: false, not NULL', public.rt_entry_eligible(NULL, pg_temp.u(2)) IS FALSE AND public.rt_entry_eligible(s1, NULL) IS FALSE, 'NULL');
  -- two statements: a STABLE function does not see the writes of the statement that calls it
  PERFORM pg_temp.check('R11a clear the limit of u10 in c1',
    (pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(10), 'dAccessEnd', NULL)))->0->>'value' = 'Updated', 'set');
  PERFORM pg_temp.check('R11b clearing the limit restores eligibility (membership and assignment)', public.rt_entry_eligible(s1, pg_temp.u(10)) IS TRUE, 'u10 cleared');
END $r$;

\echo 'ALL ACCESS LIMIT TESTS PASSED'
