-- 2026-12-06g_inactive_row_no_case_access.test.sql
--
-- Scratch-database test of 2026-12-06g_inactive_row_no_case_access.up.sql (Task 30 R1). Also runs the .down.sql once
-- (round trip) inside the same scratch database.
--
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates the cut-down tables the functions read (as the 2026-12-06d test does),
-- loads 2026-12-05, 06c and 06d, then this script's up script (unless psql variable skip_up is set: the red run), then
-- checks. Nothing is deleted; the only writes are the fixture's own INSERTs and the UPDATEs et_case_accesslimit_set makes
-- on the fixture's own rows.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06g_inactive_row_no_case_access.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'refusing to run on database % (only etabella_scratch_acl_*)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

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
CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid,p_user uuid) RETURNS boolean
LANGUAGE sql STABLE AS $$
 SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" r JOIN public."UserMaster" u ON u."nUserid"=p_user
 WHERE r."nSesid"=p_session AND r."dDelDt" IS NULL AND
   (u."isAdmin" IS TRUE OR EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid"=r."nCaseid" AND t."nUserid"=p_user AND t."cStatus"='A')
    OR EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL)))
$$;

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
\ir 2026-12-05_case_access_limit.up.sql
\ir 2026-12-06c_access_limit_case_admin_target.up.sql
\ir 2026-12-06d_access_limit_super_admin_never_ended.up.sql

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur; RETURN out;
END $$;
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
CREATE FUNCTION pg_temp.snap() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(t::text, '|' ORDER BY t."nTRid"), '')) FROM public."TeamRelation" t $$;
CREATE FUNCTION pg_temp.set(actor int, cs int, target int, v jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_case_accesslimit_set',
    jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(cs), 'nUserid', pg_temp.u(target), 'dAccessEnd', v))->0 $$;
CREATE FUNCTION pg_temp.end_of(target int, cs int) RETURNS timestamptz LANGUAGE sql AS $$
  SELECT max(t."dAccessEnd") FROM public."TeamRelation" t WHERE t."nUserid" = pg_temp.u(target) AND t."nCaseid" = pg_temp.c(cs) $$;

-- People (c1): u0 super admin (caller); u1 Case Admin of c1 on an INACTIVE row; u3 Case Admin of c1 on an active row;
-- u2 active row with a passed limit + inactive row with no limit (the bypass); u5 only an inactive row with a passed
-- limit; u6 only an inactive row, no limit; u7 active row no limit + inactive row with a passed limit; u4 super admin
-- with a passed limit on an active row.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  (pg_temp.u(0), 'Sam', 'S', 's@x.test', true, 'A'), (pg_temp.u(1), 'Ann', 'A', 'a@x.test', false, 'A'),
  (pg_temp.u(2), 'Bob', 'B', 'b@x.test', false, 'A'), (pg_temp.u(3), 'Cat', 'C', 'c@x.test', false, 'A'),
  (pg_temp.u(4), 'Dave', 'D', 'd@x.test', true, 'A'), (pg_temp.u(5), 'Eve', 'E', 'e@x.test', false, 'A'),
  (pg_temp.u(6), 'Fay', 'F', 'f@x.test', false, 'A'), (pg_temp.u(7), 'Gus', 'G', 'g@x.test', false, 'A');
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (pg_temp.c(1), 'Alpha', 'A-1');
INSERT INTO public."RoleMaster" ("nRoleid", "cRole") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin'), ('40000000-0000-4000-8000-000000000001', 'Member');
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "nRoleid", "cStatus", "dAccessEnd") VALUES
  (pg_temp.c(1), pg_temp.u(0), '40000000-0000-4000-8000-000000000001', 'A', NULL),
  (pg_temp.c(1), pg_temp.u(1), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'I', NULL),
  (pg_temp.c(1), pg_temp.u(3), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A', NULL),
  (pg_temp.c(1), pg_temp.u(2), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(2), '40000000-0000-4000-8000-000000000001', 'I', NULL),
  (pg_temp.c(1), pg_temp.u(5), '40000000-0000-4000-8000-000000000001', 'I', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(6), '40000000-0000-4000-8000-000000000001', 'I', NULL),
  (pg_temp.c(1), pg_temp.u(7), '40000000-0000-4000-8000-000000000001', 'A', NULL),
  (pg_temp.c(1), pg_temp.u(7), '40000000-0000-4000-8000-000000000001', 'I', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(4), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z');

\if :{?skip_up}
\echo 'RED RUN: the up script is NOT loaded.'
\else
\ir 2026-12-06g_inactive_row_no_case_access.up.sql
\endif

CREATE TEMP TABLE t_rows AS SELECT pg_temp.snap() AS h;
CREATE FUNCTION pg_temp.list_as(actor int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1)))->0 $$;
CREATE FUNCTION pg_temp.state(target int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_case_access_state', jsonb_build_object('nUserid', pg_temp.u(target), 'nCaseid', pg_temp.c(1)))->0 $$;
CREATE FUNCTION pg_temp.ended(target int) RETURNS boolean LANGUAGE sql AS $$
  SELECT public.et_case_access_ended(pg_temp.u(target), pg_temp.c(1)) $$;

-- G1 the ended rule
SELECT pg_temp.check('G1 active row ended + inactive row unlimited: ended (the bypass is closed)', pg_temp.ended(2) IS TRUE, '');
SELECT pg_temp.check('G1 only an inactive row, passed limit: ended (unchanged)', pg_temp.ended(5) IS TRUE, '');
SELECT pg_temp.check('G1 only an inactive row, no limit: not ended (unchanged)', pg_temp.ended(6) IS FALSE, '');
SELECT pg_temp.check('G1 active row unlimited + inactive row with a passed limit: not ended (unchanged)', pg_temp.ended(7) IS FALSE, '');
SELECT pg_temp.check('G1 super admin with a passed limit: never ended', pg_temp.ended(4) IS FALSE, '');
SELECT pg_temp.check('G1 null arguments: false, never null',
  public.et_case_access_ended(NULL, pg_temp.c(1)) IS FALSE AND public.et_case_access_ended(pg_temp.u(2), NULL) IS FALSE, '');
-- G2 et_case_access_state: bMember = an active row
SELECT pg_temp.check('G2 state: inactive-only person is not a member', pg_temp.state(5) = '{"bMember": false, "bEnded": true}'::jsonb, pg_temp.state(5)::text);
SELECT pg_temp.check('G2 state: active member unchanged', pg_temp.state(7) = '{"bMember": true, "bEnded": false}'::jsonb, pg_temp.state(7)::text);
-- G3 et_case_accesslimit_list: the caller's Case Admin row must be active
SELECT pg_temp.check('G3 list: inactive Case Admin refused', pg_temp.list_as(1) = '{"msg": -1, "value": "Not allowed"}'::jsonb, pg_temp.list_as(1)::text);
SELECT pg_temp.check('G3 list: active Case Admin allowed', (pg_temp.list_as(3)->>'msg') = '1', '');
SELECT pg_temp.check('G3 list: super admin allowed', (pg_temp.list_as(0)->>'msg') = '1', '');
-- G4 et_case_accesslimit_set: the caller's Case Admin row must be active; targets unchanged
SELECT pg_temp.check('G4 set: inactive Case Admin refused, nothing written',
  (pg_temp.set(1, 1, 7, '"2031-01-01T00:00:00Z"'))->>'value' = 'Not allowed' AND pg_temp.snap() = (SELECT h FROM t_rows), '');
SELECT pg_temp.check('G4 set: active Case Admin may not limit the inactive Case Admin (target protection keeps any row)',
  (pg_temp.set(3, 1, 1, '"2031-01-01T00:00:00Z"'))->>'value' = 'A case admin cannot limit another case admin'
  AND pg_temp.snap() = (SELECT h FROM t_rows), '');
SELECT pg_temp.check('G4 set: super admin may still limit an inactive-only member (Not a member reads any row)',
  (pg_temp.set(0, 1, 6, '"2031-01-01T00:00:00Z"'))->>'msg' = '1' AND pg_temp.end_of(6, 1) = '2031-01-01T00:00:00Z', '');
SELECT pg_temp.check('G4 set: active Case Admin limits an ordinary active member (unchanged)',
  (pg_temp.set(3, 1, 7, '"2031-01-01T00:00:00Z"'))->>'msg' = '1' AND (pg_temp.set(3, 1, 7, 'null'))->>'msg' = '1', '');

-- S2 a second run changes nothing; then the down script restores the previous bodies and the up script applies again
CREATE TEMP TABLE t_fn AS SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) AS h FROM pg_proc p
  WHERE p.proname IN ('et_case_access_ended', 'et_case_access_state', 'et_case_accesslimit_list', 'et_case_accesslimit_set');
\ir 2026-12-06g_inactive_row_no_case_access.up.sql
SELECT pg_temp.check('S2 second run: bodies unchanged',
  (SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) FROM pg_proc p
    WHERE p.proname IN ('et_case_access_ended', 'et_case_access_state', 'et_case_accesslimit_list', 'et_case_accesslimit_set'))
  = (SELECT h FROM t_fn), '');
\ir 2026-12-06g_inactive_row_no_case_access.down.sql
SELECT pg_temp.check('S3 down: the old rule is back (inactive unlimited row outvotes the ended active row)', pg_temp.ended(2) IS FALSE, '');
SELECT pg_temp.check('S3 down: inactive Case Admin allowed again by the old list', (pg_temp.list_as(1)->>'msg') = '1', '');
\ir 2026-12-06g_inactive_row_no_case_access.up.sql
SELECT pg_temp.check('S4 up again after down: same bodies',
  (SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) FROM pg_proc p
    WHERE p.proname IN ('et_case_access_ended', 'et_case_access_state', 'et_case_accesslimit_list', 'et_case_accesslimit_set'))
  = (SELECT h FROM t_fn), '');

\echo 'ALL TASK 30 INACTIVE ROW TESTS PASSED'
