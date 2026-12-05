-- 2026-12-06c_access_limit_case_admin_target.test.sql
--
-- Scratch-database test of 2026-12-06c_access_limit_case_admin_target.up.sql (Task 27 R1). The .down.sql is not run.
--
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates the tables the functions read (cut down, as 2026-12-05's test does), the
-- 2026-10-08 body of rt_entry_eligible, loads 2026-12-05_case_access_limit.up.sql, then this script's up script (unless
-- psql variable skip_up is set: the red run), then checks. Nothing is deleted; the only UPDATEs are the ones
-- et_case_accesslimit_set makes on the fixture's own rows.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06c_access_limit_case_admin_target.test.sql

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

-- People: u0 super admin; u1 Case Admin of c1 (the owner); u3 second Case Admin of c1; u2 ordinary member of c1;
-- u4 super admin and member of c1; u5 Case Admin of c1 on an INACTIVE row; u6 Case Admin of c2 only, ordinary member
-- of c1; u7 member of c1 in two teams, one row with the Case Admin role.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "isAdmin") VALUES
  (pg_temp.u(0), 'Sam', true), (pg_temp.u(1), 'Ann', false), (pg_temp.u(2), 'Bob', false), (pg_temp.u(3), 'Cara', false),
  (pg_temp.u(4), 'Dave', true), (pg_temp.u(5), 'Eve', false), (pg_temp.u(6), 'Fay', false), (pg_temp.u(7), 'Gus', false);
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (pg_temp.c(1), 'Alpha', 'A-1'), (pg_temp.c(2), 'Beta', 'B-2');
INSERT INTO public."RoleMaster" ("nRoleid", "cRole") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin'), ('40000000-0000-4000-8000-000000000001', 'Member');
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "nRoleid", "cStatus") VALUES
  (pg_temp.c(1), pg_temp.u(1), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (pg_temp.c(1), pg_temp.u(3), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (pg_temp.c(1), pg_temp.u(2), '40000000-0000-4000-8000-000000000001', 'A'),
  (pg_temp.c(1), pg_temp.u(4), '40000000-0000-4000-8000-000000000001', 'A'),
  (pg_temp.c(1), pg_temp.u(5), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'I'),
  (pg_temp.c(1), pg_temp.u(6), '40000000-0000-4000-8000-000000000001', 'A'),
  (pg_temp.c(2), pg_temp.u(6), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (pg_temp.c(1), pg_temp.u(7), '40000000-0000-4000-8000-000000000001', 'A'),
  (pg_temp.c(1), pg_temp.u(7), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A');

\if :{?skip_up}
\echo 'RED RUN: the up script is NOT loaded.'
\else
\ir 2026-12-06c_access_limit_case_admin_target.up.sql
\endif

CREATE TEMP TABLE t_snap AS SELECT pg_temp.snap() AS h;

-- R1a a Case Admin cannot set a limit on another Case Admin of the same case (nothing written)
SELECT pg_temp.check('R1a case admin -> other case admin: set refused, nothing written',
  pg_temp.set(1, 1, 3, '"2030-01-01T00:00:00Z"') = '{"msg": -1, "value": "A case admin cannot limit another case admin"}'::jsonb
  AND pg_temp.snap() = (SELECT h FROM t_snap), (pg_temp.set(1, 1, 3, '"2030-01-01T00:00:00Z"'))::text);
-- R1b ... nor clear one
SELECT pg_temp.check('R1b case admin -> other case admin: clear refused, nothing written',
  pg_temp.set(1, 1, 3, 'null') = '{"msg": -1, "value": "A case admin cannot limit another case admin"}'::jsonb
  AND pg_temp.snap() = (SELECT h FROM t_snap), (pg_temp.set(1, 1, 3, 'null'))::text);
-- R1c a Case Admin role on an inactive row still counts (the CASE_ADMIN_SQL notion: any cStatus)
SELECT pg_temp.check('R1c case admin -> case admin with an inactive row: refused',
  (pg_temp.set(1, 1, 5, '"2030-01-01T00:00:00Z"'))->>'value' = 'A case admin cannot limit another case admin'
  AND pg_temp.snap() = (SELECT h FROM t_snap), (pg_temp.set(1, 1, 5, '"2030-01-01T00:00:00Z"'))::text);
-- R1d a member with two rows, one of them Case Admin: refused
SELECT pg_temp.check('R1d case admin -> member holding the role on one of two rows: refused',
  (pg_temp.set(1, 1, 7, '"2030-01-01T00:00:00Z"'))->>'value' = 'A case admin cannot limit another case admin',
  (pg_temp.set(1, 1, 7, '"2030-01-01T00:00:00Z"'))::text);
-- R1e the other Case Admin cannot limit the owner either
SELECT pg_temp.check('R1e second case admin -> owner case admin: refused',
  (pg_temp.set(3, 1, 1, '"2030-01-01T00:00:00Z"'))->>'value' = 'A case admin cannot limit another case admin'
  AND pg_temp.snap() = (SELECT h FROM t_snap), (pg_temp.set(3, 1, 1, '"2030-01-01T00:00:00Z"'))::text);
-- R1f earlier refusals keep their order and words: self, super admin target
SELECT pg_temp.check('R1f case admin -> self: Cannot limit yourself',
  (pg_temp.set(1, 1, 1, '"2030-01-01T00:00:00Z"'))->>'value' = 'Cannot limit yourself', '');
SELECT pg_temp.check('R1f case admin -> super admin: Super admin cannot be limited',
  (pg_temp.set(1, 1, 4, '"2030-01-01T00:00:00Z"'))->>'value' = 'Super admin cannot be limited', '');
-- R1g a Case Admin of ANOTHER case is an ordinary member here: allowed
SELECT pg_temp.check('R1g case admin -> case admin of another case only (ordinary member here): set',
  (pg_temp.set(1, 1, 6, '"2030-01-01T00:00:00Z"'))->>'msg' = '1' AND pg_temp.end_of(6, 1) = '2030-01-01T00:00:00Z'
  AND pg_temp.end_of(6, 2) IS NULL, '');
-- R1h a Case Admin sets and clears an ordinary member
SELECT pg_temp.check('R1h case admin -> member: set',
  (pg_temp.set(1, 1, 2, '"2030-02-01T00:00:00Z"'))->>'msg' = '1' AND pg_temp.end_of(2, 1) = '2030-02-01T00:00:00Z', '');
SELECT pg_temp.check('R1h case admin -> member: clear',
  (pg_temp.set(1, 1, 2, 'null'))->>'msg' = '1' AND pg_temp.end_of(2, 1) IS NULL, '');
-- R1i a super admin may limit and clear a Case Admin
SELECT pg_temp.check('R1i super admin -> case admin: set',
  (pg_temp.set(0, 1, 3, '"2030-03-01T00:00:00Z"'))->>'msg' = '1' AND pg_temp.end_of(3, 1) = '2030-03-01T00:00:00Z', '');
SELECT pg_temp.check('R1i super admin -> case admin: clear',
  (pg_temp.set(0, 1, 3, 'null'))->>'msg' = '1' AND pg_temp.end_of(3, 1) IS NULL, '');
-- R1j the list says who holds the Case Admin role
SELECT pg_temp.check('R1j list rows carry bCaseAdmin',
  (SELECT jsonb_object_agg(r->>'nUserid', r->'bCaseAdmin')
     FROM jsonb_array_elements((pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)))->0)->'jRows') r)
  = jsonb_build_object(pg_temp.u(1), true, pg_temp.u(2), false, pg_temp.u(3), true, pg_temp.u(4), false,
                       pg_temp.u(5), true, pg_temp.u(6), false, pg_temp.u(7), true),
  (pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1))))::text);
SELECT pg_temp.check('R1j list rows keep nUserid, dAccessEnd, bEnded, bAdmin',
  (SELECT bool_and(r ?& ARRAY['nUserid', 'dAccessEnd', 'bEnded', 'bAdmin', 'bCaseAdmin'])
     FROM jsonb_array_elements((pg_temp.call('et_case_accesslimit_list', jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', pg_temp.c(1)))->0)->'jRows') r), '');

-- S2 a second run of the up script changes nothing and passes its own guard
CREATE TEMP TABLE t_fn AS SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) AS h FROM pg_proc p
  WHERE p.proname IN ('et_case_accesslimit_set', 'et_case_accesslimit_list');
\ir 2026-12-06c_access_limit_case_admin_target.up.sql
SELECT pg_temp.check('S2 second run: bodies unchanged',
  (SELECT md5(string_agg(p.prosrc, '|' ORDER BY p.proname)) FROM pg_proc p WHERE p.proname IN ('et_case_accesslimit_set', 'et_case_accesslimit_list'))
  = (SELECT h FROM t_fn), '');

\echo 'ALL R1 CASE ADMIN TARGET TESTS PASSED'
