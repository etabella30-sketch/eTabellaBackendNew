-- 2026-12-06d_access_limit_super_admin_never_ended.test.sql
--
-- Scratch-database test of 2026-12-06d_access_limit_super_admin_never_ended.up.sql (Task 27 R2). The .down.sql is not run.
--
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates the tables the functions read (cut down, as 2026-12-05's test does), the
-- 2026-10-08 body of rt_entry_eligible, loads 2026-12-05_case_access_limit.up.sql and 2026-12-06c, then this script's up script (unless
-- psql variable skip_up is set: the red run), then checks. Nothing is deleted; the only UPDATEs are the ones
-- et_case_accesslimit_set makes on the fixture's own rows.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06d_access_limit_super_admin_never_ended.test.sql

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

-- People: u0 super admin (caller), member of c1 with a passed limit; u1 Case Admin of c1; u2 member of c1 with a passed
-- limit (the control: ended); u4 super admin, member of c1 with a passed limit (was limited, then promoted); u8 super admin
-- with a passed limit who is demoted in E7; u9 super admin with a passed limit (refusal checks).
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  (pg_temp.u(0), 'Sam', 'S', 's@x.test', true, 'A'), (pg_temp.u(1), 'Ann', 'A', 'a@x.test', false, 'A'),
  (pg_temp.u(2), 'Bob', 'B', 'b@x.test', false, 'A'), (pg_temp.u(4), 'Dave', 'D', 'd@x.test', true, 'A'),
  (pg_temp.u(8), 'Hal', 'H', 'h@x.test', true, 'A'), (pg_temp.u(9), 'Ivy', 'I', 'i@x.test', true, 'A');
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (pg_temp.c(1), 'Alpha', 'A-1');
INSERT INTO public."RoleMaster" ("nRoleid", "cRole") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin'), ('40000000-0000-4000-8000-000000000001', 'Member');
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "nRoleid", "cStatus", "dAccessEnd") VALUES
  (pg_temp.c(1), pg_temp.u(0), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(1), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A', NULL),
  (pg_temp.c(1), pg_temp.u(2), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(4), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(4), '40000000-0000-4000-8000-000000000001', 'A', '2020-06-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(8), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.u(9), '40000000-0000-4000-8000-000000000001', 'A', '2020-01-01T00:00:00Z');
INSERT INTO public."RSessionMaster" ("nSesid", "nCaseid") VALUES ('50000000-0000-4000-8000-000000000001', pg_temp.c(1));

\if :{?skip_up}
\echo 'RED RUN: the up script is NOT loaded.'
\else
\ir 2026-12-06d_access_limit_super_admin_never_ended.up.sql
\endif

CREATE TEMP TABLE t_rows AS SELECT pg_temp.snap() AS h;
CREATE FUNCTION pg_temp.list_row(target int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT r FROM jsonb_array_elements((pg_temp.call('et_case_accesslimit_list',
           jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)))->0)->'jRows') r
   WHERE r->>'nUserid' = pg_temp.u(target)::text $$;
CREATE FUNCTION pg_temp.userlist_row(target int, filt text DEFAULT 'all') RETURNS jsonb LANGUAGE sql AS $$
  SELECT r FROM jsonb_array_elements((pg_temp.call('et_admin_userlist',
           jsonb_build_object('nMasterid', pg_temp.u(0), 'cFilter', filt))->0)->'jRows') r
   WHERE r->>'nUserid' = pg_temp.u(target)::text $$;

-- E1 the rule itself
SELECT pg_temp.check('E1 a current super admin with passed limits is not ended', public.et_case_access_ended(pg_temp.u(4), pg_temp.c(1)) IS FALSE, '');
SELECT pg_temp.check('E1 control: an ordinary member with a passed limit is ended', public.et_case_access_ended(pg_temp.u(2), pg_temp.c(1)) IS TRUE, '');
SELECT pg_temp.check('E1 null arguments: false, never null',
  public.et_case_access_ended(NULL, pg_temp.c(1)) IS FALSE AND public.et_case_access_ended(pg_temp.u(4), NULL) IS FALSE, '');
-- E2 et_case_access_state
SELECT pg_temp.check('E2 et_case_access_state: super admin bEnded false',
  (pg_temp.call('et_case_access_state', jsonb_build_object('nUserid', pg_temp.u(4), 'nCaseid', pg_temp.c(1)))->0)
    = '{"bMember": true, "bEnded": false}'::jsonb, '');
-- E3 the case list
SELECT pg_temp.check('E3 et_case_accesslimit_list: super admin bEnded false, member true',
  (pg_temp.list_row(4)->>'bEnded') = 'false' AND (pg_temp.list_row(2)->>'bEnded') = 'true', '');
-- E4 own ended cases
SELECT pg_temp.check('E4 et_user_endedcases: super admin has none',
  (pg_temp.call('et_user_endedcases', jsonb_build_object('nMasterid', pg_temp.u(4)))->0->'jRows') = '[]'::jsonb, '');
-- E5 the admin users list: count, per-case flag and the "ended" filter
SELECT pg_temp.check('E5 et_admin_userlist: super admin nEnded 0, bEnded false, not under the ended filter',
  (pg_temp.userlist_row(4)->>'nEnded') = '0'
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.userlist_row(4)->'jCases') c WHERE (c->>'bEnded')::boolean)
  AND pg_temp.userlist_row(4, 'ended') IS NULL AND pg_temp.userlist_row(2, 'ended') IS NOT NULL, '');
-- E6 Realtime entry
SELECT pg_temp.check('E6 rt_entry_eligible: super admin true, ended member false',
  public.rt_entry_eligible('50000000-0000-4000-8000-000000000001', pg_temp.u(4)) IS TRUE
  AND public.rt_entry_eligible('50000000-0000-4000-8000-000000000001', pg_temp.u(2)) IS FALSE, '');
-- E8 reading wrote nothing
SELECT pg_temp.check('E8 reads wrote nothing: stored dAccessEnd untouched', pg_temp.snap() = (SELECT h FROM t_rows), '');
-- E7 demoted again: the stored value counts again (fixture change in the scratch database)
UPDATE public."UserMaster" SET "isAdmin" = false WHERE "nUserid" = pg_temp.u(8);
SELECT pg_temp.check('E7 demoted: ended again from the stored value', public.et_case_access_ended(pg_temp.u(8), pg_temp.c(1)) IS TRUE, '');

-- C1 a super admin clears a super admin's stale limit (all rows)
SELECT pg_temp.check('C1 super admin clears a super-admin target',
  pg_temp.set(0, 1, 4, 'null') = '{"msg": 1, "value": "Updated", "dAccessEnd": null}'::jsonb
  AND pg_temp.end_of(4, 1) IS NULL,
  (pg_temp.set(0, 1, 4, 'null'))::text);
CREATE TEMP TABLE t_rows2 AS SELECT pg_temp.snap() AS h;
-- C2 a non-null value on a super-admin target stays refused, also from a super admin
SELECT pg_temp.check('C2 super admin sets a date on a super-admin target: refused, nothing written',
  (pg_temp.set(0, 1, 9, '"2031-01-01T00:00:00Z"'))->>'value' = 'Super admin cannot be limited' AND pg_temp.snap() = (SELECT h FROM t_rows2), '');
-- C3 a Case Admin cannot clear a super admin's limit
SELECT pg_temp.check('C3 case admin clears a super-admin target: refused',
  (pg_temp.set(1, 1, 9, 'null'))->>'value' = 'Super admin cannot be limited' AND pg_temp.snap() = (SELECT h FROM t_rows2), '');
-- C4 nobody clears their own (the earlier rule)
SELECT pg_temp.check('C4 super admin clears own limit: Cannot limit yourself',
  (pg_temp.set(0, 1, 0, 'null'))->>'value' = 'Cannot limit yourself' AND pg_temp.snap() = (SELECT h FROM t_rows2), '');
-- C5 a missing key is not a clear
SELECT pg_temp.check('C5 super admin, super-admin target, no dAccessEnd key: refused',
  (pg_temp.call('et_case_accesslimit_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(9)))->0->>'value')
    = 'Super admin cannot be limited', '');
-- C6 ordinary members: unchanged behaviour
SELECT pg_temp.check('C6 super admin sets and clears an ordinary member',
  (pg_temp.set(0, 1, 2, '"2031-01-01T00:00:00Z"'))->>'msg' = '1' AND pg_temp.end_of(2, 1) = '2031-01-01T00:00:00Z'
  AND (pg_temp.set(0, 1, 2, 'null'))->>'msg' = '1' AND pg_temp.end_of(2, 1) IS NULL, '');

-- S2 a second run changes nothing
CREATE TEMP TABLE t_fn AS SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) AS h FROM pg_proc p
  WHERE p.proname IN ('et_case_accesslimit_set', 'et_case_access_ended');
\ir 2026-12-06d_access_limit_super_admin_never_ended.up.sql
SELECT pg_temp.check('S2 second run: bodies unchanged',
  (SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) FROM pg_proc p WHERE p.proname IN ('et_case_accesslimit_set', 'et_case_access_ended'))
  = (SELECT h FROM t_fn), '');

\echo 'ALL R2 SUPER ADMIN TESTS PASSED'
