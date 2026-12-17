-- 2026-12-06e_case_admin_target_team.test.sql
--
-- Scratch-database test of 2026-12-06e_case_admin_target_team.up.sql (Task 27 fix round 2, I2). The .down.sql is not run.
--
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). Run it from the sql-migrations folder: it copies the 2026-12-04b bodies of
-- et_user_team_management and et_admin_case_teamsetup out of 2026-12-04b_role_team_independent.up.sql into
-- _06e_prev.sql in the current folder (awk) and loads them, and checks their hashes are the 2026-12-04b ones. It creates
-- the tables the two functions touch (cut down), stand-ins for et_role_valid_for_case and et_role_denials (2026-12-04),
-- then loads this script's up script (unless psql variable skip_up is set: the red run) and checks. Nothing is deleted
-- except by the two functions on the fixture's own rows (the allowed removals the checks expect).
-- Run:
--   cd assets/sql-migrations && psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06e_case_admin_target_team.test.sql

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
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cFname" character varying, "isAdmin" boolean DEFAULT false);
CREATE TABLE public."CaseMaster" (
  "nCaseid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cCasename" character varying, "cCaseno" character varying);
CREATE TABLE public."TeamMaster" (
  "nTeamid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "cTeamname" character varying, "cFlag" character varying(1));
CREATE TABLE public."RoleMaster" (
  "nRoleid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cRole" character varying, "cRStatus" character varying(1),
  "nSrno" integer);
CREATE TABLE public."TeamRelation" (
  "nTRid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "nTeamid" uuid, "nUserid" uuid,
  "nRoleid" uuid, "cStatus" character(1) DEFAULT 'A'::bpchar, "dModifyDt" timestamp without time zone DEFAULT now());
CREATE TABLE public."RolePermission" (
  "nRPid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nPMid" integer, "nCaseid" uuid, "nRoleid" uuid);
CREATE TABLE public."UserPermission" (
  "nUPid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nPMid" integer, "cType" character varying(2),
  "dCreateDt" timestamp without time zone, "nCaseid" uuid, "nUserid" uuid);
CREATE TABLE public."UserSetting" (
  "nUSid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nUserid" uuid, "nCaseid" uuid);

-- Stand-ins for the 2026-12-04 functions the two bodies call (this test does not exercise custom roles).
CREATE FUNCTION public.et_role_valid_for_case(p_role uuid, p_case uuid) RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT EXISTS (SELECT 1 FROM public."RoleMaster" r WHERE r."nRoleid" = p_role AND r."cRStatus" = 'A') $fn$;
CREATE FUNCTION public.et_role_denials(p_case uuid, p_role uuid) RETURNS TABLE("nPMid" int) LANGUAGE sql STABLE AS $fn$
  SELECT rp."nPMid" FROM public."RolePermission" rp WHERE rp."nCaseid" = p_case AND rp."nRoleid" = p_role $fn$;

-- The 2026-12-04b bodies (the live "before"), copied from that migration file.
\! awk '/^CREATE OR REPLACE FUNCTION public\.et_(admin_case_teamsetup|user_team_management)\(/{p=1} p{print} p && /^\$function\$;/{p=0}' 2026-12-04b_role_team_independent.up.sql > _06e_prev.sql
\i _06e_prev.sql

CREATE FUNCTION pg_temp.h(fn text) RETURNS text LANGUAGE sql AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.' || fn) $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;

SELECT pg_temp.check('P1 the 2026-12-04b bodies are loaded',
  pg_temp.h('et_user_team_management(json, refcursor)') = '94200b626528f40ce5cf909b7a69a92a'
  AND pg_temp.h('et_admin_case_teamsetup(json, refcursor)') = 'b0535075594745ab010d538a5f24b5a6',
  pg_temp.h('et_user_team_management(json, refcursor)') || ' / ' || pg_temp.h('et_admin_case_teamsetup(json, refcursor)'));

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.t(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('30000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur; RETURN out;
END $$;
CREATE FUNCTION pg_temp.call(fn text, body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'rt_call') USING body;
  RETURN pg_temp.fetch_all('rt_call')->0;
END $$;
CREATE FUNCTION pg_temp.snap() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nTRid") FROM public."TeamRelation" t), '')
          || COALESCE((SELECT string_agg(p::text, '|' ORDER BY p."nUPid") FROM public."UserPermission" p), '')
          || COALESCE((SELECT string_agg(s::text, '|' ORDER BY s."nUSid") FROM public."UserSetting" s), '')) $$;
-- et_user_team_management as team-setup/userbuilder calls it; team / role NULL = left out of the call.
CREATE FUNCTION pg_temp.utm(actor int, target int, team int, role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_user_team_management', jsonb_strip_nulls(jsonb_build_object(
    'nMasterid', CASE WHEN actor IS NULL THEN NULL ELSE pg_temp.u(actor) END, 'nCaseid', pg_temp.c(1),
    'nUserid', pg_temp.u(target), 'nTeamid', CASE WHEN team IS NULL THEN NULL ELSE pg_temp.t(team) END, 'nRoleid', role))) $$;
-- et_admin_case_teamsetup on case 2: jUsers = every member of case 2 except "leave_out", "moved" on team 4.
CREATE FUNCTION pg_temp.ts(actor int, leave_out int, moved int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_admin_case_teamsetup', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(2),
    'jUsers', (SELECT jsonb_agg(DISTINCT jsonb_build_object('u', r."nUserid",
                                  't', CASE WHEN r."nUserid" = pg_temp.u(moved) THEN pg_temp.t(4) ELSE r."nTeamid" END))::text
                 FROM public."TeamRelation" r WHERE r."nCaseid" = pg_temp.c(2) AND r."nUserid" IS DISTINCT FROM pg_temp.u(leave_out)))) $$;
-- et_admin_case_teamsetup on case 2: jUsers = every member of case 2, the id "who" written in UPPERCASE (m5).
CREATE FUNCTION pg_temp.ts_upper(actor int, who uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_admin_case_teamsetup', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(2),
    'jUsers', (SELECT jsonb_agg(DISTINCT jsonb_build_object(
                                  'u', CASE WHEN r."nUserid" = who THEN upper(r."nUserid"::text) ELSE r."nUserid"::text END,
                                  't', r."nTeamid"))::text
                 FROM public."TeamRelation" r WHERE r."nCaseid" = pg_temp.c(2)))) $$;
CREATE FUNCTION pg_temp.roles(target int, cs int) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(DISTINCT rm."cRole", ',' ORDER BY rm."cRole") FROM public."TeamRelation" t
    JOIN public."RoleMaster" rm ON rm."nRoleid" = t."nRoleid" WHERE t."nUserid" = pg_temp.u(target) AND t."nCaseid" = pg_temp.c(cs) $$;
CREATE FUNCTION pg_temp.member(target int, cs int) RETURNS boolean LANGUAGE sql AS $$
  SELECT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nUserid" = pg_temp.u(target) AND t."nCaseid" = pg_temp.c(cs)) $$;

\set CA '''8632ee5c-e854-411c-b83d-c21656ad39ac'''
\set MEMBER '''40000000-0000-4000-8000-000000000002'''
\set WITNESS '''40000000-0000-4000-8000-000000000003'''
\set UB '''abcdef00-0000-4000-8000-0000000000ab'''
\set REFUSED '''{"msg": -1, "value": "A case admin cannot change or remove another case admin"}'''

-- Roles: Case Admin (nSrno 1), Default User (2, "Member" here), Witness (3).
INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin', 'A', 1),
  ('40000000-0000-4000-8000-000000000002', 'Member', 'A', 2),
  ('40000000-0000-4000-8000-000000000003', 'Witness', 'A', 3);
-- People: u0 super admin; u1 Case Admin (the caller); u3 another Case Admin; u5 Case Admin on an INACTIVE row; u2, u8
-- ordinary members; u7 member with two rows in case 1, one of them Case Admin.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "isAdmin") VALUES
  (pg_temp.u(0), 'Sam', true), (pg_temp.u(1), 'Ann', false), (pg_temp.u(2), 'Bob', false), (pg_temp.u(3), 'Cara', false),
  (pg_temp.u(5), 'Eve', false), (pg_temp.u(7), 'Gus', false), (pg_temp.u(8), 'Hal', false);
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (pg_temp.c(1), 'Alpha', 'A-1'), (pg_temp.c(2), 'Beta', 'B-2');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname") VALUES
  (pg_temp.t(1), pg_temp.c(1), 'C1 one'), (pg_temp.t(2), pg_temp.c(1), 'C1 two'),
  (pg_temp.t(3), pg_temp.c(2), 'C2 one'), (pg_temp.t(4), pg_temp.c(2), 'C2 two');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(1), :CA, 'A'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(3), :CA, 'A'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(5), :CA, 'I'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(2), :MEMBER, 'A'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(7), :MEMBER, 'A'),
  (pg_temp.c(1), pg_temp.t(2), pg_temp.u(7), :CA, 'A'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(1), :CA, 'A'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(3), :CA, 'A'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(5), :CA, 'I'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(2), :MEMBER, 'A'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(8), :MEMBER, 'A');
-- m5 (fix round 3): a Case Admin of case 2 whose id has hex letters, so an UPPERCASE copy of it differs as text.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "isAdmin") VALUES (:UB, 'Ivy', false);
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES
  (pg_temp.c(2), pg_temp.t(3), :UB, :CA, 'A');

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- G1 drift: the up script over a changed et_user_team_management is refused and changes nothing (ERROR line expected).
\if :{?skip_up}
\else
CREATE OR REPLACE FUNCTION public.et_user_team_management(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql
AS $function$ BEGIN OPEN ref FOR SELECT 0 AS msg; RETURN ref; END $function$;
CREATE TEMP TABLE g1 AS SELECT pg_temp.h('et_user_team_management(json, refcursor)') AS hu, pg_temp.h('et_admin_case_teamsetup(json, refcursor)') AS hs;
\echo 'G1: an ERROR "Drift: et_user_team_management ..." is expected next.'
\set ON_ERROR_STOP off
\ir 2026-12-06e_case_admin_target_team.up.sql
\set ON_ERROR_STOP on
SELECT pg_temp.check('G1 drift refused, nothing replaced',
  pg_temp.h('et_user_team_management(json, refcursor)') = (SELECT hu FROM g1)
  AND pg_temp.h('et_admin_case_teamsetup(json, refcursor)') = 'b0535075594745ab010d538a5f24b5a6', 'a body changed');
\i _06e_prev.sql
\endif

\if :{?skip_up}
\echo 'RED RUN: the up script is NOT loaded.'
\else
\ir 2026-12-06e_case_admin_target_team.up.sql
SELECT pg_temp.check('U0 own hashes after the up script',
  pg_temp.h('et_user_team_management(json, refcursor)') = '45ed24f79a28c82b703889591b8f5f60'
  AND pg_temp.h('et_admin_case_teamsetup(json, refcursor)') = '22b65cda2c742c1b5eab416a546fc060',
  pg_temp.h('et_user_team_management(json, refcursor)') || ' / ' || pg_temp.h('et_admin_case_teamsetup(json, refcursor)'));
\ir 2026-12-06e_case_admin_target_team.up.sql
SELECT pg_temp.check('U1 a second run changes nothing',
  pg_temp.h('et_user_team_management(json, refcursor)') = '45ed24f79a28c82b703889591b8f5f60'
  AND pg_temp.h('et_admin_case_teamsetup(json, refcursor)') = '22b65cda2c742c1b5eab416a546fc060', 'hash changed');
\endif

CREATE TEMP TABLE s0 AS SELECT pg_temp.snap() AS h;

-- et_user_team_management: refusals (nothing written)
SELECT pg_temp.check('R1 case admin demotes another case admin: refused, nothing written',
  pg_temp.utm(1, 3, 1, :MEMBER) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.utm(1, 3, 1, :MEMBER)::text);
SELECT pg_temp.check('R2 case admin removes another case admin (no team): refused, nothing written',
  pg_temp.utm(1, 3, NULL, NULL) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.utm(1, 3, NULL, NULL)::text);
SELECT pg_temp.check('R3 case admin on an INACTIVE row still counts: demote refused',
  pg_temp.utm(1, 5, 1, :WITNESS) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.utm(1, 5, 1, :WITNESS)::text);
SELECT pg_temp.check('R4 member with one Case Admin row of two: demote refused',
  pg_temp.utm(1, 7, 1, :MEMBER) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.utm(1, 7, 1, :MEMBER)::text);
SELECT pg_temp.check('R5 no actor (direct call without nMasterid): refused',
  pg_temp.utm(NULL, 3, NULL, NULL) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.utm(NULL, 3, NULL, NULL)::text);

-- et_admin_case_teamsetup: refusals (nothing written)
SELECT pg_temp.check('R6 case admin leaves another case admin out of jUsers: refused, nothing written',
  pg_temp.ts(1, 3, NULL) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.ts(1, 3, NULL)::text);
SELECT pg_temp.check('R7 case admin leaves an INACTIVE case admin out: refused',
  pg_temp.ts(1, 5, NULL) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.ts(1, 5, NULL)::text);
SELECT pg_temp.check('R7b case admin sends another case admin''s id in UPPERCASE: refused (the SP matches ids as text)',
  pg_temp.ts_upper(1, :UB) = :REFUSED::jsonb AND pg_temp.snap() = (SELECT h FROM s0), pg_temp.ts_upper(1, :UB)::text);

-- R8 the refusals above wrote nothing (a statement of its own, so it sees every write the calls could have made)
SELECT pg_temp.check('R8 TeamRelation, UserPermission and UserSetting unchanged after R1-R7b', pg_temp.snap() = (SELECT h FROM s0), 'changed');

-- Allowed, unchanged behaviour. Each call runs in its own statement (pg_temp.keep stores its reply); the check is the next
-- statement, so it sees what the call wrote.
CREATE TEMP TABLE replies (n serial PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.keep(r jsonb) RETURNS void LANGUAGE sql AS $$ INSERT INTO replies (r) VALUES (r) $$;
CREATE FUNCTION pg_temp.ok() RETURNS boolean LANGUAGE sql AS $$ SELECT (SELECT r->>'msg' FROM replies ORDER BY n DESC LIMIT 1) = '1' $$;
CREATE FUNCTION pg_temp.on_team(target int, cs int, team int) RETURNS boolean LANGUAGE sql AS $$
  SELECT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nUserid" = pg_temp.u(target) AND t."nCaseid" = pg_temp.c(cs)
                    AND t."nTeamid" = pg_temp.t(team)) $$;

SELECT pg_temp.keep(pg_temp.utm(1, 3, 2, NULL));
SELECT pg_temp.check('A1 case admin moves another case admin, role absent: moved, still Case Admin',
  pg_temp.ok() AND pg_temp.roles(3, 1) = 'Case Admin' AND pg_temp.on_team(3, 1, 2), coalesce(pg_temp.roles(3, 1), '-'));
SELECT pg_temp.keep(pg_temp.utm(1, 3, 1, :CA));
SELECT pg_temp.check('A2 case admin re-sends Case Admin for another case admin: allowed',
  pg_temp.ok() AND pg_temp.roles(3, 1) = 'Case Admin' AND pg_temp.on_team(3, 1, 1), coalesce(pg_temp.roles(3, 1), '-'));
SELECT pg_temp.keep(pg_temp.utm(1, 2, 1, :WITNESS));
SELECT pg_temp.check('A3 case admin changes an ordinary member role: allowed',
  pg_temp.ok() AND pg_temp.roles(2, 1) = 'Witness', coalesce(pg_temp.roles(2, 1), '-'));
SELECT pg_temp.keep(pg_temp.utm(1, 2, 1, :CA));
SELECT pg_temp.check('A4 case admin promotes an ordinary member to Case Admin: allowed',
  pg_temp.ok() AND pg_temp.roles(2, 1) = 'Case Admin', coalesce(pg_temp.roles(2, 1), '-'));
SELECT pg_temp.keep(pg_temp.utm(0, 3, 1, :MEMBER));
SELECT pg_temp.check('A5 super admin demotes a case admin: allowed',
  pg_temp.ok() AND pg_temp.roles(3, 1) = 'Member', coalesce(pg_temp.roles(3, 1), '-'));
SELECT pg_temp.keep(pg_temp.utm(0, 5, NULL, NULL));
SELECT pg_temp.check('A6 super admin removes a case admin (no team): allowed', pg_temp.ok() AND NOT pg_temp.member(5, 1), 'still a member');
SELECT pg_temp.keep(pg_temp.utm(1, 1, 1, :MEMBER));
SELECT pg_temp.check('A7 case admin on themselves (demote): allowed, as today',
  pg_temp.ok() AND pg_temp.roles(1, 1) = 'Member', coalesce(pg_temp.roles(1, 1), '-'));

SELECT pg_temp.keep(pg_temp.ts(1, NULL, 3));
SELECT pg_temp.check('A8 case admin moves another case admin to another team (assignteam): allowed, role kept',
  pg_temp.ok() AND pg_temp.roles(3, 2) = 'Case Admin' AND pg_temp.on_team(3, 2, 4), coalesce(pg_temp.roles(3, 2), '-'));
SELECT pg_temp.keep(pg_temp.ts(1, 8, NULL));
SELECT pg_temp.check('A9 case admin removes an ordinary member (assignteam): allowed',
  pg_temp.ok() AND NOT pg_temp.member(8, 2) AND pg_temp.member(3, 2), 'u8 still in or u3 gone');
SELECT pg_temp.keep(pg_temp.ts(0, 3, NULL));
SELECT pg_temp.check('A10 super admin removes a case admin (assignteam): allowed', pg_temp.ok() AND NOT pg_temp.member(3, 2), 'u3 still in case 2');
SELECT pg_temp.keep(pg_temp.ts(1, 1, NULL));
SELECT pg_temp.check('A11 case admin leaves themselves out (assignteam): allowed, as today', pg_temp.ok() AND NOT pg_temp.member(1, 2), 'u1 still in case 2');

\echo 'ALL I2 CASE ADMIN TARGET TEAM TESTS PASSED'
