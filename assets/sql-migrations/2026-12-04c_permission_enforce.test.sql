-- 2026-12-04c_permission_enforce.test.sql
--
-- Scratch-database test of 2026-12-04c_permission_enforce.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small tables the functions read (column names and types as in the production schema dump; only
--     the columns the functions and migrations 2026-12-04 / 2026-12-04b touch, plus the keys), the 16 modules, two
--     cases and their members. It loads 2026-12-04_case_roles.up.sql and 2026-12-04b_role_team_independent.up.sql
--     (applied before this migration), then the CURRENT body of et_pm_get_user_permission from sp-audit, and records
--     what that body returns for twelve callers, so the "before" behaviour exists and the rollback can be compared
--     with it. G1 and G2 load the up script over a changed and over a missing et_pm_get_user_permission (both must be
--     refused and create nothing, ERROR lines expected). Then it loads the up script, runs E01-E08 (and the extra
--     checks marked with a letter), loads the up script a second time (U1), runs the rollback three times: without
--     etabella.drop_permission_enforce (D1, must be refused, ERROR lines expected), with it but over a changed
--     et_pm_get_user_permission (G3, must be refused, ERROR lines expected), then with it (D2), and loads the up script
--     once more (D3).
--   * Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-04c_permission_enforce.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'permission switch test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'permission switch test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump 2026-10-02 plus later migrations), cut down to what the functions
-- touch plus the keys.
CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
  "cFname" character varying(150), "cLname" character varying(150), "cProfile" character varying(60),
  "cStatus" character varying(1) DEFAULT 'A'::character varying, "isAdmin" boolean DEFAULT false);
CREATE TABLE public."CaseMaster" (
  "nCaseid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cCasename" character varying(250));
CREATE TABLE public."TeamRelation" (
  "nTRid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "nTeamid" uuid, "nUserid" uuid,
  "nRoleid" uuid, "cStatus" character(1) DEFAULT 'A'::bpchar, "dModifyDt" timestamp without time zone DEFAULT now());
CREATE TABLE public."RoleMaster" (
  "nRoleid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cRole" character varying(100),
  "cRStatus" character varying(1), "ZnRoleid" integer, "nSrno" integer);
CREATE TABLE public."PermissionModule" (
  "nPMid" integer NOT NULL, "cModule" character varying(150), "cType" character varying(10), "nSerial" integer);
CREATE TABLE public."PermissionDefault" ("nPMid" integer, "bStatus" boolean DEFAULT true, "nRoleid" uuid);
CREATE TABLE public."RolePermission" (
  "nRPid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nPMid" integer, "cType" character varying(2),
  "dModifydt" timestamp without time zone, "nCaseid" uuid, "nRoleid" uuid);
CREATE TABLE public."UserPermission" (
  "nUPid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nPMid" integer, "cType" character varying(2),
  "dCreateDt" timestamp without time zone, "nCaseid" uuid, "nUserid" uuid);

-- Ids: uN = 10000000-0000-4000-8000-0000000000NN, cN = 20000000-0000-4000-8000-00000000000N.
CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-00000000000' || n::text)::uuid $$;

-- The 16 modules, nPMid = cType as in production. The nSerial of WS (1) and VC (16) are swapped here on purpose, so
-- that nSerial order (VC first, WS last) differs from nPMid order and E01 / E06b can tell the two apart.
INSERT INTO public."PermissionModule" ("nPMid", "cType", "cModule", "nSerial") VALUES
  (1, 'WS', 'Workspace', 16), (2, 'CT', 'Contact', 2), (3, 'TS', 'Task', 3), (4, 'SN', 'Share / notification', 4),
  (5, 'PT', 'Presentation', 5), (6, 'FDW', 'Create Facts, QFacts, DocLinks, web links', 6), (7, 'UL', 'Upload', 7),
  (8, 'UM', 'Upload to master bundle', 8), (9, 'AM', 'Marks', 9), (10, 'ED', 'Export', 10), (11, 'PR', 'Print', 11),
  (12, 'EP', 'Edit profile', 12), (13, 'PB', 'Properties button', 13), (14, 'CP', 'Copy / paste', 14),
  (15, 'RT', 'Realtime', 15), (16, 'VC', 'View case', 1);

-- u0 and u4 are super admins (u0 the actor, in no case; u4 a member of c1 with denials). u6 has isAdmin NULL, which is
-- not a super admin.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "isAdmin") VALUES
  (pg_temp.u(0), 'u0', 'super admin', true),
  (pg_temp.u(1), 'u1', 'member c1', false),
  (pg_temp.u(2), 'u2', 'member c1 and c2', false),
  (pg_temp.u(3), 'u3', 'inactive member c1', false),
  (pg_temp.u(4), 'u4', 'super admin, member c1', true),
  (pg_temp.u(5), 'u5', 'rows in c1, no membership', false),
  (pg_temp.u(6), 'u6', 'member c2, isAdmin NULL', NULL),
  (pg_temp.u(7), 'u7', 'c1: one active and one inactive row', false),
  (pg_temp.u(8), 'u8', 'member c1, rows in c2', false),
  (pg_temp.u(9), 'u9', 'member c1, no denial', false),
  (pg_temp.u(10), 'u10', 'no case', false),
  (pg_temp.u(11), 'u11', 'member of c3, a case missing from CaseMaster', false);
-- Disabled accounts (owner, 2026-12-04: left out of nBlocked, counted apart in nBlockedDisabled). Disabled = cStatus is
-- not exactly 'A' (sign-in, et_signin, returns only "cStatus" = 'A' accounts), NULL included. Every user above is 'A'
-- (the column default).
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "isAdmin", "cStatus") VALUES
  (pg_temp.u(12), 'u12', 'disabled (I), member c1', false, 'I'),
  (pg_temp.u(13), 'u13', 'disabled (D), member c1 and c2', false, 'D'),
  (pg_temp.u(14), 'u14', 'disabled super admin, member c1', true, 'I'),
  (pg_temp.u(15), 'u15', 'disabled, inactive member c1 only', false, 'I'),
  (pg_temp.u(16), 'u16', 'disabled, member of c3 (missing from CaseMaster) only', false, 'I'),
  (pg_temp.u(17), 'u17', 'cStatus NULL, member c2', false, NULL);
-- c3 has members and denials but no CaseMaster row (a case id left behind).
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename") VALUES (pg_temp.c(1), 'c1'), (pg_temp.c(2), 'c2');
-- Memberships (cStatus 'A' = active, 'I' = inactive). Teams: 3...11 and 3...12 in c1, 3...21 in c2, 3...31 in c3.
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "cStatus") VALUES
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(1), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(2), 'A'),
  (pg_temp.c(2), '30000000-0000-4000-8000-000000000021', pg_temp.u(2), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(3), 'I'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(4), 'A'),
  (pg_temp.c(2), '30000000-0000-4000-8000-000000000021', pg_temp.u(6), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(7), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000012', pg_temp.u(7), 'I'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(8), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(9), 'A'),
  (pg_temp.c(3), '30000000-0000-4000-8000-000000000031', pg_temp.u(11), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(12), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(13), 'A'),
  (pg_temp.c(2), '30000000-0000-4000-8000-000000000021', pg_temp.u(13), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(14), 'A'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(15), 'I'),
  (pg_temp.c(3), '30000000-0000-4000-8000-000000000031', pg_temp.u(16), 'A'),
  (pg_temp.c(2), '30000000-0000-4000-8000-000000000021', pg_temp.u(17), 'A');
-- Denials (UserPermission). Both counts are of people, not memberships, in cases that exist; nBlocked the enabled ones,
-- nBlockedDisabled the disabled ones. RT (15): 18 rows, 17 distinct (case, user) pairs, 15 distinct users:
--   nBlocked 4          u1 (c1), u2 (c1 AND c2: denied in two cases, an active member of both, counted once), u6 (c2,
--                       isAdmin NULL), u7 (c1: two RT rows, one active and one inactive membership row)
--   nBlockedDisabled 3  u12 (c1), u13 (c1 AND c2, counted once), u17 (c2, cStatus NULL)
--   in neither          u3 (c1, inactive membership only), u4 (c1, super admin), u5 (c1, no membership), u8 (c2, a
--                       member of c1 only), u11 (c3: an active member, but c3 is not in CaseMaster), and the disabled
--                       u14 (super admin), u15 (inactive membership only), u16 (c3 only)
-- PT (5): u1 (c1), u2 (c2), u7 (c1) counted, u3 and u4 left out: 3. CT (2): u8 (c1): 1. UM (8): u1 (c1): 1.
-- TS (3): only the disabled u12 (c1): nBlocked 0, nBlockedDisabled 1. Others (SN, ...): nobody denied, both 0.
-- u1's rows are stored out of nPMid order, so jPermission's order is not the trivial one.
INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt") VALUES
  (15, 'R', pg_temp.c(1), pg_temp.u(1), now()), (5, 'R', pg_temp.c(1), pg_temp.u(1), now()), (8, 'R', pg_temp.c(1), pg_temp.u(1), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(2), now()), (15, 'R', pg_temp.c(2), pg_temp.u(2), now()), (5, 'R', pg_temp.c(2), pg_temp.u(2), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(3), now()), (5, 'R', pg_temp.c(1), pg_temp.u(3), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(4), now()), (5, 'R', pg_temp.c(1), pg_temp.u(4), now()),
  (15, 'U', pg_temp.c(1), pg_temp.u(5), now()),
  (15, 'R', pg_temp.c(2), pg_temp.u(6), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(7), now()), (15, 'U', pg_temp.c(1), pg_temp.u(7), now()), (5, 'R', pg_temp.c(1), pg_temp.u(7), now()),
  (2, 'U', pg_temp.c(1), pg_temp.u(8), now()), (15, 'R', pg_temp.c(2), pg_temp.u(8), now()),
  (15, 'R', pg_temp.c(3), pg_temp.u(11), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(12), now()), (3, 'R', pg_temp.c(1), pg_temp.u(12), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(13), now()), (15, 'R', pg_temp.c(2), pg_temp.u(13), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(14), now()),
  (15, 'R', pg_temp.c(1), pg_temp.u(15), now()),
  (15, 'R', pg_temp.c(3), pg_temp.u(16), now()),
  (15, 'R', pg_temp.c(2), pg_temp.u(17), now());

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 23) = 'etabella_scratch_roles_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;
-- Migrations 2026-12-04 (custom roles) and 2026-12-04b (role independent of team), applied before this one, each over
-- the sp-audit bodies of the functions it replaces (their drift guards refuse to run when one of them is missing).
\ir ../../sp-audit/sp/public/et_rolelist.sql
\ir ../../sp-audit/sp/public/et_pm_rolepermission.sql
\ir ../../sp-audit/sp/public/et_pm_reset_permission.sql
\ir 2026-12-04_case_roles.up.sql
\ir ../../sp-audit/sp/public/et_admin_case_teamsetup.sql
\ir ../../sp-audit/sp/public/et_user_team_management.sql
\ir ../../sp-audit/sp/public/et_pm_get_case_permission.sql
\ir ../../sp-audit/sp/public/et_admin_case_assignedusers.sql
\ir ../../sp-audit/sp/public/et_admin_insertupdate_case.sql
\ir ../../sp-audit/sp/public/et_pm_role_modules.sql
\ir ../../sp-audit/sp/public/et_pm_update_modules.sql
\ir 2026-12-04b_role_team_independent.up.sql

-- The current body of the function the up script replaces (sp-audit = production as dumped).
\ir ../../sp-audit/sp/public/et_pm_get_user_permission.sql
-- Its text without carriage returns (the working copy may have CRLF line ends; the rollback is LF).
CREATE TEMP TABLE t_old_bodies AS
  SELECT p.proname::text AS fn, replace(p.prosrc, E'\r', '') AS src
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_pm_get_user_permission';
DO $$ BEGIN
  IF (SELECT count(*) FROM t_old_bodies) <> 1 THEN RAISE EXCEPTION 'setup: the current body of et_pm_get_user_permission was not loaded'; END IF;
END $$;

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it.
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur;
  RETURN out;
END $$;
-- et_pm_get_user_permission: all rows, in cursor order.
CREATE FUNCTION pg_temp.gup(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_pm_get_user_permission(body::json, 'rt_gup');
  RETURN pg_temp.fetch_all('rt_gup');
END $$;

-- The callers whose answers are compared before and after, and what the previous body answers each of them.
CREATE TEMP TABLE t_callers (k int PRIMARY KEY, what text NOT NULL, body jsonb NOT NULL);
INSERT INTO t_callers VALUES
  (1, 'member u1 in c1 (RT, PT, UM)', jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', pg_temp.c(1))),
  (2, 'member u2 in c2 (RT, PT)', jsonb_build_object('nMasterid', pg_temp.u(2), 'nCaseid', pg_temp.c(2))),
  (3, 'member u9 in c1, no denial', jsonb_build_object('nMasterid', pg_temp.u(9), 'nCaseid', pg_temp.c(1))),
  (4, 'inactive member u3 in c1', jsonb_build_object('nMasterid', pg_temp.u(3), 'nCaseid', pg_temp.c(1))),
  (5, 'member u6 in c2, isAdmin NULL', jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', pg_temp.c(2))),
  (6, 'non-member u10 in c1', jsonb_build_object('nMasterid', pg_temp.u(10), 'nCaseid', pg_temp.c(1))),
  (7, 'super admin u0 in c1 (not a member)', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1))),
  (8, 'super admin u4 in c1 (a member with RT and PT rows)', jsonb_build_object('nMasterid', pg_temp.u(4), 'nCaseid', pg_temp.c(1))),
  (9, 'u1 with an unknown case', jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', '20000000-0000-4000-8000-000000000099')),
  (10, 'an unknown user in c1', jsonb_build_object('nMasterid', '90000000-0000-4000-8000-000000000099', 'nCaseid', pg_temp.c(1))),
  (11, 'u1 without nCaseid', jsonb_build_object('nMasterid', pg_temp.u(1))),
  (12, 'an empty body', '{}'::jsonb);
CREATE TEMP TABLE t_before AS SELECT k, pg_temp.gup(body) AS was FROM t_callers;
-- The previous body answers every caller with exactly one row (also a super admin and a missing case: an aggregate
-- without GROUP BY): u1 gets three denials, u9 none (jPermission null), a super admin jPermission null.
DO $$ BEGIN
  IF (SELECT count(*) FROM t_before) <> 12 OR EXISTS (SELECT 1 FROM t_before WHERE jsonb_array_length(was) <> 1)
     OR (SELECT jsonb_array_length(was->0->'jPermission') FROM t_before WHERE k = 1) IS DISTINCT FROM 3
     OR (SELECT was FROM t_before WHERE k = 3) IS DISTINCT FROM '[{"msg": 1, "jPermission": null}]'::jsonb
     OR (SELECT was FROM t_before WHERE k = 8) IS DISTINCT FROM '[{"msg": 1, "jPermission": null}]'::jsonb THEN
    RAISE EXCEPTION 'setup: the previous body did not answer as expected: %', (SELECT jsonb_object_agg(k, was) FROM t_before);
  END IF;
END $$;

-- The live body of et_pm_get_user_permission(json, refcursor) (NULL when there is none), and a way to give it any body
-- (to simulate a hand edit or a later migration).
CREATE FUNCTION pg_temp.gup_src() RETURNS text LANGUAGE sql AS $$
  SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_get_user_permission(json, refcursor)') $$;
CREATE FUNCTION pg_temp.set_gup_body(src text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format('CREATE OR REPLACE FUNCTION public.et_pm_get_user_permission(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS %L', src);
END $$;
-- Nothing of the up script exists: no "PermissionEnforce", no et_pm_enforcement_list / _set.
CREATE FUNCTION pg_temp.c_objects() RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws(', ', CASE WHEN to_regclass('public."PermissionEnforce"') IS NOT NULL THEN 'table PermissionEnforce' END,
                         CASE WHEN to_regprocedure('public.et_pm_enforcement_list(json, refcursor)') IS NOT NULL THEN 'et_pm_enforcement_list' END,
                         CASE WHEN to_regprocedure('public.et_pm_enforcement_set(json, refcursor)') IS NOT NULL THEN 'et_pm_enforcement_set' END) $$;

-- G1 (review finding F1) the live et_pm_get_user_permission is neither the sp-audit body nor this script's own (here:
--    the sp-audit body with a comment added, as a hand edit or another migration would leave it). The up script must
--    refuse before it creates anything: no "PermissionEnforce", no new function, the changed body kept.
SELECT pg_temp.set_gup_body(E'\n-- changed by hand (test G1)' || (SELECT src FROM t_old_bodies));
CREATE TEMP TABLE t_g1 AS SELECT pg_temp.gup_src() AS src;
\echo 'G1: loading the up script over a changed et_pm_get_user_permission. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04c_permission_enforce.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
DO $$ BEGIN
  IF pg_temp.c_objects() <> '' THEN
    RAISE EXCEPTION 'FAIL G1 the up script ran over a changed et_pm_get_user_permission and created: %', pg_temp.c_objects();
  END IF;
  IF pg_temp.gup_src() IS DISTINCT FROM (SELECT src FROM t_g1)
     OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_pm_get_user_permission') <> 1 THEN
    RAISE EXCEPTION 'FAIL G1 the up script replaced the changed et_pm_get_user_permission';
  END IF;
  RAISE NOTICE 'PASS G1 up over a changed et_pm_get_user_permission: refused, no PermissionEnforce, no new function, the changed body kept';
END $$;

-- G2 (F1) et_pm_get_user_permission(json, refcursor) does not exist (here: renamed aside for the check, then renamed
--    back; nothing is dropped). The up script must refuse and create nothing, also not the function.
ALTER FUNCTION public.et_pm_get_user_permission(json, refcursor) RENAME TO et_pm_get_user_permission_g2;
\echo 'G2: loading the up script with no et_pm_get_user_permission. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04c_permission_enforce.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
DO $$ BEGIN
  IF pg_temp.c_objects() <> '' OR pg_temp.gup_src() IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL G2 the up script ran with no et_pm_get_user_permission and created: %',
      concat_ws(', ', NULLIF(pg_temp.c_objects(), ''), CASE WHEN pg_temp.gup_src() IS NOT NULL THEN 'et_pm_get_user_permission' END);
  END IF;
  RAISE NOTICE 'PASS G2 up with no et_pm_get_user_permission: refused, nothing created';
END $$;
ALTER FUNCTION public.et_pm_get_user_permission_g2(json, refcursor) RENAME TO et_pm_get_user_permission;

-- The sp-audit body back in place for the real run.
\ir ../../sp-audit/sp/public/et_pm_get_user_permission.sql
DO $$ BEGIN
  IF replace(pg_temp.gup_src(), E'\r', '') IS DISTINCT FROM (SELECT src FROM t_old_bodies) THEN
    RAISE EXCEPTION 'setup: the sp-audit body of et_pm_get_user_permission is not back after G1 / G2';
  END IF;
END $$;

\ir 2026-12-04c_permission_enforce.up.sql

-- Helpers that need the up script's objects.
CREATE FUNCTION pg_temp.elist(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_pm_enforcement_list(body::json, 'rt_el');
  RETURN pg_temp.fetch_all('rt_el');
END $$;
CREATE FUNCTION pg_temp.eset(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_pm_enforcement_set(body::json, 'rt_es');
  RETURN pg_temp.fetch_all('rt_es');
END $$;
-- The SQL types of the first row's columns, as the client gets them (node-pg returns a bigint as text); a missing
-- column is reported as its error text.
CREATE FUNCTION pg_temp.elist_types(p_actor uuid) RETURNS text LANGUAGE plpgsql AS $$
DECLARE cur refcursor := 'rt_elt'; rec record; out text;
BEGIN
  PERFORM public.et_pm_enforcement_list(jsonb_build_object('nMasterid', p_actor)::json, 'rt_elt');
  FETCH cur INTO rec;
  CLOSE cur;
  BEGIN
    out := concat_ws(',', pg_typeof(rec."nPMid"), pg_typeof(rec."cModule"), pg_typeof(rec."cType"), pg_typeof(rec."bEnforce"), pg_typeof(rec."nBlocked"),
                     pg_typeof(rec."nBlockedDisabled"));
  EXCEPTION WHEN undefined_column THEN out := SQLERRM;
  END;
  RETURN out;
END $$;
-- The column names of the list's first row, in cursor order (to_json keeps the order of the record's columns).
CREATE FUNCTION pg_temp.elist_cols(p_actor uuid) RETURNS text LANGUAGE plpgsql AS $$
DECLARE cur refcursor := 'rt_elc'; rec record; out text;
BEGIN
  PERFORM public.et_pm_enforcement_list(jsonb_build_object('nMasterid', p_actor)::json, 'rt_elc');
  FETCH cur INTO rec;
  CLOSE cur;
  SELECT string_agg(j.k, ',' ORDER BY j.o) INTO out FROM json_object_keys(to_json(rec)) WITH ORDINALITY j(k, o);
  RETURN out;
END $$;
CREATE FUNCTION pg_temp.gup_types(body jsonb) RETURNS text LANGUAGE plpgsql AS $$
DECLARE cur refcursor := 'rt_gupt'; rec record; out text;
BEGIN
  PERFORM public.et_pm_get_user_permission(body::json, 'rt_gupt');
  FETCH cur INTO rec;
  CLOSE cur;
  BEGIN
    out := concat_ws(',', pg_typeof(rec.msg), pg_typeof(rec."jPermission"), pg_typeof(rec."jEnforced"));
  EXCEPTION WHEN undefined_column THEN out := SQLERRM;
  END;
  RETURN out;
END $$;
-- nPMid of the list rows whose switch is on, sorted.
CREATE FUNCTION pg_temp.on_ids(rows jsonb) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg((e->>'nPMid')::int ORDER BY (e->>'nPMid')::int), '{}') FROM jsonb_array_elements(rows) e
   WHERE e->'bEnforce' = 'true'::jsonb $$;
-- nBlocked of the list rows, as { cType: nBlocked }.
CREATE FUNCTION pg_temp.blocked(rows jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_object_agg(e->>'cType', e->'nBlocked') FROM jsonb_array_elements(rows) e $$;
-- nBlockedDisabled of the list rows, as { cType: nBlockedDisabled } (a missing key shows as JSON null).
CREATE FUNCTION pg_temp.blocked_disabled(rows jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_object_agg(e->>'cType', COALESCE(e->'nBlockedDisabled', 'null'::jsonb)) FROM jsonb_array_elements(rows) e $$;
-- Every "PermissionEnforce" row, all columns, as one text.
CREATE FUNCTION pg_temp.pe_rows() RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(t::text, '|' ORDER BY t."nPMid"), '') FROM public."PermissionEnforce" t $$;
-- Every other row of the fixture (and of migrations A and B), as one hash.
CREATE FUNCTION pg_temp.snap_other() RETURNS text LANGUAGE sql AS $$
  SELECT md5(
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nUserid") FROM public."UserMaster" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nCaseid") FROM public."CaseMaster" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nTRid") FROM public."TeamRelation" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nUPid") FROM public."UserPermission" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nPMid") FROM public."PermissionModule" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRPid") FROM public."RolePermission" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRoleid") FROM public."RoleMaster" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRoleid") FROM public."CaseRole" t), '')) $$;
-- et_pm_get_user_permission for every caller of t_callers, against what the previous body answered: the same number
-- of rows, each row the same once "jEnforced" is taken out (jPermission also compared as text, byte for byte), and
-- "jEnforced" = p_enforced on every row. NULL when all agree, else what differs.
CREATE FUNCTION pg_temp.gup_vs_before(p_enforced jsonb) RETURNS text LANGUAGE plpgsql AS $$
DECLARE c record; got jsonb; bad text;
BEGIN
  FOR c IN SELECT t.k, t.what, t.body, b.was FROM t_callers t JOIN t_before b USING (k) ORDER BY t.k LOOP
    got := pg_temp.gup(c.body);
    IF jsonb_array_length(got) <> jsonb_array_length(c.was)
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(got) WITH ORDINALITY g(e, o)
                   WHERE (g.e - 'jEnforced') IS DISTINCT FROM c.was->(g.o::int - 1)
                      OR (g.e->'jPermission')::text IS DISTINCT FROM (c.was->(g.o::int - 1)->'jPermission')::text
                      OR g.e->'jEnforced' IS DISTINCT FROM p_enforced) THEN
      bad := concat_ws('; ', bad, format('%s: %s (before %s, expected jEnforced %s)', c.what, got, c.was, p_enforced));
    END IF;
  END LOOP;
  RETURN bad;
END $$;

DO $test$
DECLARE
  u0 uuid := pg_temp.u(0); u1 uuid := pg_temp.u(1); u3 uuid := pg_temp.u(3); u4 uuid := pg_temp.u(4);
  u6 uuid := pg_temp.u(6); u9 uuid := pg_temp.u(9); u10 uuid := pg_temp.u(10);
  nobody uuid := '90000000-0000-4000-8000-000000000099';
  not_allowed jsonb := '[{"msg": -1, "value": "Not allowed"}]';
  unknown_pm jsonb := '[{"msg": -1, "value": "Unknown permission"}]';
  invalid_value jsonb := '[{"msg": -1, "value": "Invalid value"}]';
  updated jsonb := '[{"msg": 1, "value": "Updated"}]';
  admin jsonb;
  rows jsonb; r jsonb; v jsonb; bad text; before text; keep text; blocked0 jsonb; want jsonb; ck int; pm int;
  blocked_dis0 jsonb; want_dis jsonb;
BEGIN
  admin := jsonb_build_object('nMasterid', u0);

  -- E01 the list as a super admin: 16 rows in nSerial order (VC first, WS last), each exactly { nPMid, cModule, cType,
  --     bEnforce, nBlocked, nBlockedDisabled }, columns in that order, with the module's cModule and cType, typed int /
  --     varchar / varchar / boolean / int / int; every switch off; the up script wrote no "PermissionEnforce" row
  rows := pg_temp.elist(admin);
  bad := NULL;
  IF jsonb_array_length(rows) <> 16 THEN bad := concat_ws('; ', bad, format('%s rows', jsonb_array_length(rows))); END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e
              WHERE jsonb_typeof(e) <> 'object' OR NOT (e ?& ARRAY['nPMid', 'cModule', 'cType', 'bEnforce', 'nBlocked', 'nBlockedDisabled'])
                 OR (SELECT count(*) FROM jsonb_object_keys(e)) <> 6) THEN
    bad := concat_ws('; ', bad, 'a row is not { nPMid, cModule, cType, bEnforce, nBlocked, nBlockedDisabled }');
  END IF;
  IF pg_temp.elist_cols(u0) IS DISTINCT FROM 'nPMid,cModule,cType,bEnforce,nBlocked,nBlockedDisabled' THEN
    bad := concat_ws('; ', bad, format('column order %s', pg_temp.elist_cols(u0)));
  END IF;
  IF (SELECT array_agg(e->>'nPMid' ORDER BY o) FROM jsonb_array_elements(rows) WITH ORDINALITY q(e, o))
     IS DISTINCT FROM ARRAY['16', '2', '3', '4', '5', '6', '7', '8', '9', '10', '11', '12', '13', '14', '15', '1'] THEN
    bad := concat_ws('; ', bad, 'not in nSerial order');
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e LEFT JOIN public."PermissionModule" m ON m."nPMid"::text = e->>'nPMid'
              WHERE m."nPMid" IS NULL OR e->>'cModule' IS DISTINCT FROM m."cModule" OR e->>'cType' IS DISTINCT FROM m."cType") THEN
    bad := concat_ws('; ', bad, 'cModule or cType is not the module''s');
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE e->'bEnforce' IS DISTINCT FROM 'false'::jsonb) THEN
    bad := concat_ws('; ', bad, 'a switch is not off');
  END IF;
  IF pg_temp.elist_types(u0) IS DISTINCT FROM 'integer,character varying,character varying,boolean,integer,integer' THEN
    bad := concat_ws('; ', bad, format('column types %s', pg_temp.elist_types(u0)));
  END IF;
  IF (SELECT count(*) FROM public."PermissionEnforce") <> 0 THEN bad := concat_ws('; ', bad, 'PermissionEnforce has rows after the up script'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E01 %: %', bad, rows; END IF;
  RAISE NOTICE 'PASS E01 list as a super admin: 16 rows in nSerial order, { nPMid int, cModule, cType, bEnforce boolean, nBlocked int, nBlockedDisabled int } in that column order, every switch off, no PermissionEnforce row';

  -- E02 nBlocked = the number of distinct USERS (people, not memberships) who have a UserPermission row for the module
  --     in a case that exists in CaseMaster and where they also have an active membership, who are not super admins,
  --     and whose account is ENABLED (cStatus exactly 'A'). nBlockedDisabled = the same rule for DISABLED accounts
  --     (cStatus anything else, NULL included; owner, 2026-12-04); each person is in exactly one of the two.
  --     RT: 18 rows / 17 pairs / 15 users. nBlocked 4: u2 is denied RT in two cases, an active member of both, and
  --     counts once (counting (case, user) pairs would give 5). An inactive membership (u3), a super admin (u4), a user
  --     with no membership (u5), a member of another case only (u8) and an active member of a case missing from
  --     CaseMaster (u11, review finding F2: would give 5) are left out; two rows of one member (u7) count once; the
  --     disabled u12, u13 and u17 are not in it (would give 7). nBlockedDisabled 3: u12, u13 (denied in two cases,
  --     counts once; pairs would give 4) and u17 (cStatus NULL); the disabled super admin u14, the disabled inactive
  --     member u15 and the disabled member of the missing case c3 u16 are in neither (each would give 4).
  --     PT 3 / 0, CT 1 / 0, UM 1 / 0, TS 0 / 1 (only the disabled u12), every other module 0 / 0 (numbers, not null).
  IF (SELECT count(*) FROM public."UserPermission" WHERE "nPMid" = 15) <> 18
     OR (SELECT count(DISTINCT ("nCaseid", "nUserid")) FROM public."UserPermission" WHERE "nPMid" = 15) <> 17
     OR (SELECT count(DISTINCT "nUserid") FROM public."UserPermission" WHERE "nPMid" = 15) <> 15
     OR (SELECT count(DISTINCT up."nCaseid") FROM public."UserPermission" up
           JOIN public."TeamRelation" tr ON tr."nCaseid" = up."nCaseid" AND tr."nUserid" = up."nUserid" AND tr."cStatus" = 'A'
          WHERE up."nPMid" = 15 AND up."nUserid" = pg_temp.u(2)) <> 2
     OR NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                      JOIN public."TeamRelation" tr ON tr."nCaseid" = up."nCaseid" AND tr."nUserid" = up."nUserid" AND tr."cStatus" = 'A'
                      JOIN public."UserMaster" u ON u."nUserid" = up."nUserid" AND u."isAdmin" IS NOT TRUE
                     WHERE up."nPMid" = 15 AND up."nUserid" = pg_temp.u(11) AND up."nCaseid" = pg_temp.c(3))
     OR EXISTS (SELECT 1 FROM public."CaseMaster" WHERE "nCaseid" = pg_temp.c(3)) THEN
    RAISE EXCEPTION 'FAIL E02 setup: the fixture''s RT rows are not 18 rows / 17 pairs / 15 users, or u2 is not denied RT in two cases where u2 is an active member, or u11 is not an active, non-admin member denied RT in c3, or c3 is in CaseMaster';
  END IF;
  -- The disabled fixture: exactly u12-u17 are not 'A'; u13 is denied RT in two cases where u13 is an active member; u14
  -- is a super admin and an active member of c1 denied RT; u15 has no active membership; u16's only active membership is
  -- in c3; u12, u13 and u17 are active, non-admin members denied RT in a case that exists.
  IF (SELECT string_agg(u."cFname" || '=' || COALESCE(u."cStatus", 'NULL'), ',' ORDER BY u."nUserid") FROM public."UserMaster" u
       WHERE u."cStatus" IS DISTINCT FROM 'A') IS DISTINCT FROM 'u12=I,u13=D,u14=I,u15=I,u16=I,u17=NULL'
     OR (SELECT count(DISTINCT up."nCaseid") FROM public."UserPermission" up
           JOIN public."TeamRelation" tr ON tr."nCaseid" = up."nCaseid" AND tr."nUserid" = up."nUserid" AND tr."cStatus" = 'A'
           JOIN public."CaseMaster" c ON c."nCaseid" = up."nCaseid"
          WHERE up."nPMid" = 15 AND up."nUserid" = pg_temp.u(13)) <> 2
     OR NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                      JOIN public."TeamRelation" tr ON tr."nCaseid" = up."nCaseid" AND tr."nUserid" = up."nUserid" AND tr."cStatus" = 'A'
                      JOIN public."CaseMaster" c ON c."nCaseid" = up."nCaseid"
                      JOIN public."UserMaster" u ON u."nUserid" = up."nUserid" AND u."isAdmin"
                     WHERE up."nPMid" = 15 AND up."nUserid" = pg_temp.u(14))
     OR EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nUserid" = pg_temp.u(15) AND tr."cStatus" = 'A')
     OR NOT EXISTS (SELECT 1 FROM public."UserPermission" up WHERE up."nPMid" = 15 AND up."nUserid" = pg_temp.u(15))
     OR (SELECT string_agg(tr."nCaseid"::text, ',') FROM public."TeamRelation" tr WHERE tr."nUserid" = pg_temp.u(16) AND tr."cStatus" = 'A')
        IS DISTINCT FROM pg_temp.c(3)::text
     OR NOT EXISTS (SELECT 1 FROM public."UserPermission" up WHERE up."nPMid" = 15 AND up."nUserid" = pg_temp.u(16))
     OR (SELECT count(DISTINCT up."nUserid") FROM public."UserPermission" up
           JOIN public."TeamRelation" tr ON tr."nCaseid" = up."nCaseid" AND tr."nUserid" = up."nUserid" AND tr."cStatus" = 'A'
           JOIN public."CaseMaster" c ON c."nCaseid" = up."nCaseid"
           JOIN public."UserMaster" u ON u."nUserid" = up."nUserid" AND u."isAdmin" IS NOT TRUE
          WHERE up."nPMid" = 15 AND up."nUserid" IN (pg_temp.u(12), pg_temp.u(13), pg_temp.u(17))) <> 3 THEN
    RAISE EXCEPTION 'FAIL E02 setup: the disabled fixture (u12-u17) is not as described';
  END IF;
  SELECT jsonb_object_agg(m."cType", COALESCE(w.n, 0)) INTO want
    FROM public."PermissionModule" m LEFT JOIN (VALUES ('RT', 4), ('PT', 3), ('CT', 1), ('UM', 1)) w(t, n) ON w.t = m."cType";
  SELECT jsonb_object_agg(m."cType", COALESCE(w.n, 0)) INTO want_dis
    FROM public."PermissionModule" m LEFT JOIN (VALUES ('RT', 3), ('TS', 1)) w(t, n) ON w.t = m."cType";
  blocked0 := pg_temp.blocked(rows);
  blocked_dis0 := pg_temp.blocked_disabled(rows);
  bad := NULL;
  IF blocked0 IS DISTINCT FROM want THEN
    bad := concat_ws('; ', bad, format('nBlocked %s, expected %s (enabled people only, not (case, user) pairs; only cases in CaseMaster)', blocked0, want));
  END IF;
  IF blocked_dis0 IS DISTINCT FROM want_dis THEN
    bad := concat_ws('; ', bad, format('nBlockedDisabled %s, expected %s (disabled people only, once each; not super admins, inactive members or cases missing from CaseMaster)', blocked_dis0, want_dis));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E02 %', bad; END IF;
  RAISE NOTICE 'PASS E02 nBlocked counts enabled people in existing cases: RT 4 (u2, denied in two cases, counts once; inactive membership, super admin, no membership, another case only, a case missing from CaseMaster and disabled accounts left out; two rows of one member count once), PT 3, CT 1, UM 1, others 0. nBlockedDisabled counts disabled people apart: RT 3 (u13, denied in two cases, counts once; cStatus NULL counts; disabled super admin, inactive member and missing case left out), TS 1, others 0 (SN: 0 and 0, not null)';

  -- E03 anyone but a super admin is refused by the list and by the set with one row { msg -1, value 'Not allowed' },
  --     no error and nothing written: members (u1, u9), an inactive member (u3), isAdmin NULL (u6), a non-member (u10),
  --     an unknown id, and a missing, null, empty or malformed nMasterid. The set refuses a non-admin before it looks at
  --     the other inputs (u1 with an unknown module and a bad value).
  before := pg_temp.pe_rows() || pg_temp.snap_other();
  bad := NULL;
  FOR v IN SELECT b FROM (VALUES (jsonb_build_object('nMasterid', u1)), (jsonb_build_object('nMasterid', u9)),
                                 (jsonb_build_object('nMasterid', u3)), (jsonb_build_object('nMasterid', u6)),
                                 (jsonb_build_object('nMasterid', u10)), (jsonb_build_object('nMasterid', nobody)),
                                 ('{}'::jsonb), ('{"nMasterid": null}'), ('{"nMasterid": ""}'), ('{"nMasterid": "abc"}'),
                                 ('{"nMasterid": 12}'), ('{"nMasterid": {"nUserid": 1}}')) t(b) LOOP
    BEGIN
      r := pg_temp.elist(v);
      IF r IS DISTINCT FROM not_allowed THEN bad := concat_ws('; ', bad, format('list %s -> %s', v, left(r::text, 120))); END IF;
      r := pg_temp.eset(v || '{"nPMid": 15, "bEnforce": true}');
      IF r IS DISTINCT FROM not_allowed THEN bad := concat_ws('; ', bad, format('set %s -> %s', v, r)); END IF;
    EXCEPTION WHEN OTHERS THEN
      bad := concat_ws('; ', bad, format('%s -> ERROR %s', v, SQLERRM));
    END;
  END LOOP;
  r := pg_temp.eset(jsonb_build_object('nMasterid', u1, 'nPMid', 99, 'bEnforce', 'yes'));
  IF r IS DISTINCT FROM not_allowed THEN bad := concat_ws('; ', bad, format('set by u1 with nPMid 99 and bEnforce yes -> %s', r)); END IF;
  IF pg_temp.pe_rows() || pg_temp.snap_other() <> before THEN bad := concat_ws('; ', bad, format('a refusal wrote: PermissionEnforce %s', pg_temp.pe_rows())); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E03 %', bad; END IF;
  RAISE NOTICE 'PASS E03 list and set by anyone but a super admin (members, inactive, isAdmin NULL, non-member, unknown, missing / null / malformed nMasterid): Not allowed, no error, nothing written';

  -- E06a right after the up script (no switch row yet) et_pm_get_user_permission gives every caller the rows of the
  --      previous body plus "jEnforced": [] (never NULL); column types int, jsonb, jsonb
  bad := pg_temp.gup_vs_before('[]'::jsonb);
  IF pg_temp.gup_types((SELECT body FROM t_callers WHERE k = 1)) IS DISTINCT FROM 'integer,jsonb,jsonb' THEN
    bad := concat_ws('; ', bad, format('column types %s', pg_temp.gup_types((SELECT body FROM t_callers WHERE k = 1))));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E06a %', bad; END IF;
  RAISE NOTICE 'PASS E06a no switch on: all 12 callers get the previous body''s rows plus jEnforced [] (jsonb, not NULL)';

  -- E04 u0 turns RT on (a JSON boolean): Updated; the list shows RT on and every other switch off, nBlocked unchanged;
  --     one PermissionEnforce row (15, true, u0, now). u4, another super admin, sends the same value again as text with
  --     nPMid as text: Updated, still one row, nModifyid u4 and dModifyDt set again. Off (text 'false'): every switch
  --     off, still one row. On again (u4). Then u0 turns WS on and off: a second row; the RT row is not touched.
  bad := NULL;
  r := pg_temp.eset(admin || '{"nPMid": 15, "bEnforce": true}');
  rows := pg_temp.elist(admin);
  IF r IS DISTINCT FROM updated OR pg_temp.on_ids(rows) IS DISTINCT FROM ARRAY[15] OR pg_temp.blocked(rows) IS DISTINCT FROM blocked0
     OR pg_temp.blocked_disabled(rows) IS DISTINCT FROM blocked_dis0
     OR (SELECT count(*) FROM public."PermissionEnforce") <> 1
     OR NOT EXISTS (SELECT 1 FROM public."PermissionEnforce" e WHERE e."nPMid" = 15 AND e."bEnforce" AND e."nModifyid" = u0
                       AND e."dModifyDt" = now()::timestamp) THEN
    bad := concat_ws('; ', bad, format('RT on: reply %s, switches on %s, nBlocked %s, rows %s', r, pg_temp.on_ids(rows), pg_temp.blocked(rows), pg_temp.pe_rows()));
  END IF;
  UPDATE public."PermissionEnforce" SET "dModifyDt" = '2000-01-01' WHERE "nPMid" = 15;   -- to see it set again
  r := pg_temp.eset(jsonb_build_object('nMasterid', u4, 'nPMid', '15', 'bEnforce', 'true'));
  IF r IS DISTINCT FROM updated OR pg_temp.on_ids(pg_temp.elist(admin)) IS DISTINCT FROM ARRAY[15]
     OR (SELECT count(*) FROM public."PermissionEnforce") <> 1
     OR NOT EXISTS (SELECT 1 FROM public."PermissionEnforce" e WHERE e."nPMid" = 15 AND e."bEnforce" AND e."nModifyid" = u4
                       AND e."dModifyDt" = now()::timestamp) THEN
    bad := concat_ws('; ', bad, format('RT on again by u4 (text): reply %s, rows %s', r, pg_temp.pe_rows()));
  END IF;
  r := pg_temp.eset(admin || '{"nPMid": 15, "bEnforce": "false"}');
  rows := pg_temp.elist(admin);
  IF r IS DISTINCT FROM updated OR jsonb_array_length(rows) <> 16 OR pg_temp.on_ids(rows) IS DISTINCT FROM '{}'::int[]
     OR (SELECT count(*) FROM public."PermissionEnforce") <> 1
     OR NOT EXISTS (SELECT 1 FROM public."PermissionEnforce" e WHERE e."nPMid" = 15 AND NOT e."bEnforce" AND e."nModifyid" = u0) THEN
    bad := concat_ws('; ', bad, format('RT off (text): reply %s, switches on %s, rows %s', r, pg_temp.on_ids(rows), pg_temp.pe_rows()));
  END IF;
  r := pg_temp.eset(jsonb_build_object('nMasterid', u4, 'nPMid', 15, 'bEnforce', true));
  IF r IS DISTINCT FROM updated OR pg_temp.on_ids(pg_temp.elist(admin)) IS DISTINCT FROM ARRAY[15]
     OR NOT EXISTS (SELECT 1 FROM public."PermissionEnforce" e WHERE e."nPMid" = 15 AND e."bEnforce" AND e."nModifyid" = u4) THEN
    bad := concat_ws('; ', bad, format('RT on again by u4: reply %s, rows %s', r, pg_temp.pe_rows()));
  END IF;
  -- RT was last set by u4; an old dModifyDt makes any later write to the RT row show (now() is fixed in a transaction)
  UPDATE public."PermissionEnforce" SET "dModifyDt" = '2001-01-01' WHERE "nPMid" = 15;
  keep := (SELECT e::text FROM public."PermissionEnforce" e WHERE e."nPMid" = 15);
  r := pg_temp.eset(admin || '{"nPMid": 1, "bEnforce": true}');
  IF r IS DISTINCT FROM updated OR pg_temp.on_ids(pg_temp.elist(admin)) IS DISTINCT FROM ARRAY[1, 15]
     OR (SELECT e::text FROM public."PermissionEnforce" e WHERE e."nPMid" = 15) IS DISTINCT FROM keep THEN
    bad := concat_ws('; ', bad, format('WS on: reply %s, rows %s', r, pg_temp.pe_rows()));
  END IF;
  r := pg_temp.eset(admin || '{"nPMid": 1, "bEnforce": false}');
  rows := pg_temp.elist(admin);
  IF r IS DISTINCT FROM updated OR pg_temp.on_ids(rows) IS DISTINCT FROM ARRAY[15] OR pg_temp.blocked(rows) IS DISTINCT FROM blocked0
     OR pg_temp.blocked_disabled(rows) IS DISTINCT FROM blocked_dis0
     OR (SELECT count(*) FROM public."PermissionEnforce") <> 2
     OR (SELECT e::text FROM public."PermissionEnforce" e WHERE e."nPMid" = 15) IS DISTINCT FROM keep
     OR NOT EXISTS (SELECT 1 FROM public."PermissionEnforce" e WHERE e."nPMid" = 1 AND NOT e."bEnforce") THEN
    bad := concat_ws('; ', bad, format('WS off: reply %s, switches on %s, rows %s', r, pg_temp.on_ids(rows), pg_temp.pe_rows()));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E04 %', bad; END IF;
  RAISE NOTICE 'PASS E04 RT on (boolean), on again by another super admin (text), off (text), on again: Updated each time, one row with who and when; WS on/off leaves the RT row alone; nBlocked and nBlockedDisabled unchanged';

  -- E05 an nPMid that is not a module, or not an integer, is refused as Unknown permission, no error, nothing written
  before := pg_temp.pe_rows() || pg_temp.snap_other();
  bad := NULL;
  FOR v IN SELECT b FROM (VALUES ('{"nPMid": 99}'::jsonb), ('{"nPMid": 0}'), ('{"nPMid": -1}'), ('{"nPMid": 17}'), ('{"nPMid": null}'),
                                 ('{}'), ('{"nPMid": ""}'), ('{"nPMid": "abc"}'), ('{"nPMid": "RT"}'), ('{"nPMid": "1.5"}'),
                                 ('{"nPMid": 1.5}'), ('{"nPMid": 99999999999}'), ('{"nPMid": [15]}')) t(b) LOOP
    BEGIN
      r := pg_temp.eset(admin || '{"bEnforce": true}' || v);
      IF r IS DISTINCT FROM unknown_pm THEN bad := concat_ws('; ', bad, format('%s -> %s', v, r)); END IF;
    EXCEPTION WHEN OTHERS THEN
      bad := concat_ws('; ', bad, format('%s -> ERROR %s', v, SQLERRM));
    END;
  END LOOP;
  IF pg_temp.pe_rows() || pg_temp.snap_other() <> before THEN bad := concat_ws('; ', bad, format('a refusal wrote: PermissionEnforce %s', pg_temp.pe_rows())); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E05 %', bad; END IF;
  RAISE NOTICE 'PASS E05 unknown or malformed nPMid (99, 0, -1, 17, null, missing, "", "abc", "RT", "1.5", 1.5, out of range, [15]): Unknown permission, no error, nothing written';

  -- E06 with RT on every caller gets the previous body's rows plus "jEnforced": ["RT"]; the member u1's jPermission is
  --     the same text as before, byte for byte, and still lists RT (the switch does not change the denials)
  bad := pg_temp.gup_vs_before('["RT"]'::jsonb);
  IF (SELECT (pg_temp.gup(body)->0->'jPermission')::text FROM t_callers WHERE k = 1)
     IS DISTINCT FROM (SELECT (was->0->'jPermission')::text FROM t_before WHERE k = 1)
     OR NOT ((SELECT was->0->'jPermission' FROM t_before WHERE k = 1) ? 'RT') THEN
    bad := concat_ws('; ', bad, 'u1''s jPermission is not the same text as before');
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E06 %', bad; END IF;
  RAISE NOTICE 'PASS E06 RT on: all 12 callers get the previous body''s rows plus jEnforced ["RT"]; u1''s jPermission is % before and after',
    (SELECT (was->0->'jPermission')::text FROM t_before WHERE k = 1);

  -- E06b several switches on: jEnforced is in nSerial order (VC, RT, WS here; nPMid order would be WS, RT, VC); a switch
  --      turned off again leaves it
  bad := NULL;
  IF pg_temp.eset(admin || '{"nPMid": 16, "bEnforce": true}') IS DISTINCT FROM updated
     OR pg_temp.eset(admin || '{"nPMid": 1, "bEnforce": true}') IS DISTINCT FROM updated THEN
    bad := 'setup: VC or WS on was refused';
  END IF;
  bad := concat_ws('; ', bad, pg_temp.gup_vs_before('["VC", "RT", "WS"]'::jsonb));
  IF pg_temp.eset(admin || '{"nPMid": 16, "bEnforce": false}') IS DISTINCT FROM updated
     OR pg_temp.eset(admin || '{"nPMid": 1, "bEnforce": false}') IS DISTINCT FROM updated THEN
    bad := concat_ws('; ', bad, 'VC or WS off was refused');
  END IF;
  bad := concat_ws('; ', bad, pg_temp.gup_vs_before('["RT"]'::jsonb));
  IF bad IS NOT NULL AND bad <> '' THEN RAISE EXCEPTION 'FAIL E06b %', bad; END IF;
  RAISE NOTICE 'PASS E06b VC, RT and WS on: jEnforced ["VC", "RT", "WS"] (nSerial order); VC and WS off again: ["RT"]';

  -- E07 super admins are never limited: u0 (in no case) and u4 (a member of c1 with RT and PT rows) still get one row
  --     with msg 1 and jPermission null, as from the previous body (which returns that row, not "no row"), now with
  --     jEnforced
  bad := NULL;
  FOR ck IN 7..8 LOOP
    r := pg_temp.gup((SELECT body FROM t_callers WHERE k = ck));
    IF r IS DISTINCT FROM '[{"msg": 1, "jPermission": null, "jEnforced": ["RT"]}]'::jsonb
       OR (SELECT was FROM t_before WHERE k = ck) IS DISTINCT FROM '[{"msg": 1, "jPermission": null}]'::jsonb THEN
      bad := concat_ws('; ', bad, format('%s -> %s (before %s)', (SELECT what FROM t_callers WHERE k = ck), r,
                                         (SELECT was FROM t_before WHERE k = ck)));
    END IF;
  END LOOP;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E07 %', bad; END IF;
  RAISE NOTICE 'PASS E07 super admins u0 and u4: one row { msg 1, jPermission null, jEnforced ["RT"] }, as before plus jEnforced: never limited';

  -- E08 bEnforce must be a JSON boolean or the text 'true' / 'false'. Anything else is refused as Invalid value, with no
  --     error and nothing written, for a module with a row (RT, on) and one without (CT): missing, null, 'yes', 1, 0,
  --     'TRUE', 'True', 't', '1', '', ' true', [], {}, [true]
  before := pg_temp.pe_rows() || pg_temp.snap_other();
  bad := NULL;
  FOR v IN SELECT b FROM (VALUES ('{}'::jsonb), ('{"bEnforce": null}'), ('{"bEnforce": "yes"}'), ('{"bEnforce": 1}'), ('{"bEnforce": 0}'),
                                 ('{"bEnforce": "TRUE"}'), ('{"bEnforce": "True"}'), ('{"bEnforce": "t"}'), ('{"bEnforce": "1"}'),
                                 ('{"bEnforce": ""}'), ('{"bEnforce": " true"}'), ('{"bEnforce": []}'), ('{"bEnforce": {}}'),
                                 ('{"bEnforce": [true]}')) t(b) LOOP
    FOR pm IN SELECT unnest(ARRAY[15, 2]) LOOP
      BEGIN
        r := pg_temp.eset(admin || jsonb_build_object('nPMid', pm) || v);
        IF r IS DISTINCT FROM invalid_value THEN bad := concat_ws('; ', bad, format('nPMid %s %s -> %s', pm, v, r)); END IF;
      EXCEPTION WHEN OTHERS THEN
        bad := concat_ws('; ', bad, format('nPMid %s %s -> ERROR %s', pm, v, SQLERRM));
      END;
    END LOOP;
  END LOOP;
  IF pg_temp.pe_rows() || pg_temp.snap_other() <> before THEN bad := concat_ws('; ', bad, format('a refusal wrote: PermissionEnforce %s', pg_temp.pe_rows())); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL E08 %', bad; END IF;
  RAISE NOTICE 'PASS E08 bEnforce missing, null, "yes", 1, 0, "TRUE", "True", "t", "1", "", " true", [], {}, [true]: Invalid value, no error, nothing written (RT with a row, CT without)';
END $test$;

-- U1 the up script loaded a second time (its drift guard accepts its own body of et_pm_get_user_permission; a refusal
--    stops this file here) changes no row and no body, and keeps working
CREATE TEMP TABLE t_mid AS SELECT pg_temp.pe_rows() AS pe, pg_temp.snap_other() AS s;
CREATE TEMP TABLE t_new_bodies AS
  SELECT p.proname::text AS fn, p.prosrc AS src FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace
     AND p.proname IN ('et_pm_get_user_permission', 'et_pm_enforcement_list', 'et_pm_enforcement_set');
\ir 2026-12-04c_permission_enforce.up.sql
DO $$ BEGIN
  IF pg_temp.pe_rows() <> (SELECT pe FROM t_mid) OR pg_temp.snap_other() <> (SELECT s FROM t_mid) THEN
    RAISE EXCEPTION 'FAIL U1 a second load changed a row';
  END IF;
  IF (SELECT count(*) FROM t_new_bodies) <> 3 OR EXISTS (SELECT 1 FROM t_new_bodies n WHERE n.src IS DISTINCT FROM
        (SELECT p.prosrc FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = n.fn)) THEN
    RAISE EXCEPTION 'FAIL U1 a second load changed a body';
  END IF;
  IF pg_temp.on_ids(pg_temp.elist(jsonb_build_object('nMasterid', pg_temp.u(0)))) IS DISTINCT FROM ARRAY[15]
     OR pg_temp.gup_vs_before('["RT"]'::jsonb) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL U1 the functions after a second load';
  END IF;
  RAISE NOTICE 'PASS U1 the up script loaded twice (accepted over its own body): no row and no body changed; RT still on';
END $$;

-- D1 the rollback refuses to drop "PermissionEnforce" while it holds rows, unless etabella.drop_permission_enforce = 'yes'
\echo 'D1: loading the rollback WITHOUT etabella.drop_permission_enforce. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04c_permission_enforce.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
DO $$ BEGIN
  IF to_regclass('public."PermissionEnforce"') IS NULL THEN
    RAISE EXCEPTION 'FAIL D1 PermissionEnforce was dropped without the confirmation';
  END IF;
  IF pg_temp.pe_rows() <> (SELECT pe FROM t_mid) THEN
    RAISE EXCEPTION 'FAIL D1 PermissionEnforce rows changed without the confirmation';
  END IF;
  IF to_regprocedure('public.et_pm_enforcement_list(json, refcursor)') IS NULL OR to_regprocedure('public.et_pm_enforcement_set(json, refcursor)') IS NULL
     OR EXISTS (SELECT 1 FROM t_new_bodies n WHERE n.src IS DISTINCT FROM
                 (SELECT p.prosrc FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = n.fn)) THEN
    RAISE EXCEPTION 'FAIL D1 the refused rollback changed a function';
  END IF;
  RAISE NOTICE 'PASS D1 rollback refused without etabella.drop_permission_enforce: PermissionEnforce, its rows and the three functions kept';
END $$;

-- G3 (F1) et_pm_get_user_permission was changed after this migration (here: this script's body with a comment added, as
--    a later migration would leave it). The rollback must refuse and change nothing, also WITH
--    etabella.drop_permission_enforce = 'yes' (so the data guard lets it through and the refusal is the body check): it
--    must never put the sp-audit body over a later version.
SELECT set_config('etabella.drop_permission_enforce', 'yes', false) AS drop_permission_enforce;
SELECT pg_temp.set_gup_body(E'\n-- changed by a later migration (test G3)' || (SELECT src FROM t_new_bodies WHERE fn = 'et_pm_get_user_permission'));
CREATE TEMP TABLE t_g3 AS SELECT pg_temp.gup_src() AS src;
\echo 'G3: loading the rollback (with etabella.drop_permission_enforce = yes) over a changed et_pm_get_user_permission. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04c_permission_enforce.down.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
DO $$ BEGIN
  IF to_regclass('public."PermissionEnforce"') IS NULL THEN
    RAISE EXCEPTION 'FAIL G3 the rollback ran over a changed et_pm_get_user_permission: PermissionEnforce was dropped';
  END IF;
  IF pg_temp.pe_rows() <> (SELECT pe FROM t_mid) OR pg_temp.snap_other() <> (SELECT s FROM t_mid) THEN
    RAISE EXCEPTION 'FAIL G3 the refused rollback changed a row';
  END IF;
  IF pg_temp.gup_src() IS DISTINCT FROM (SELECT src FROM t_g3) THEN
    RAISE EXCEPTION 'FAIL G3 the rollback replaced the changed et_pm_get_user_permission';
  END IF;
  IF to_regprocedure('public.et_pm_enforcement_list(json, refcursor)') IS NULL OR to_regprocedure('public.et_pm_enforcement_set(json, refcursor)') IS NULL
     OR EXISTS (SELECT 1 FROM t_new_bodies n WHERE n.fn <> 'et_pm_get_user_permission' AND n.src IS DISTINCT FROM
                 (SELECT p.prosrc FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = n.fn)) THEN
    RAISE EXCEPTION 'FAIL G3 the refused rollback changed et_pm_enforcement_list or et_pm_enforcement_set';
  END IF;
  RAISE NOTICE 'PASS G3 rollback over a changed et_pm_get_user_permission (confirmation set): refused, the changed body, PermissionEnforce, its rows and the two functions kept';
END $$;
-- This script's body back in place for D2.
SELECT pg_temp.set_gup_body((SELECT src FROM t_new_bodies WHERE fn = 'et_pm_get_user_permission'));
DO $$ BEGIN
  IF pg_temp.gup_src() IS DISTINCT FROM (SELECT src FROM t_new_bodies WHERE fn = 'et_pm_get_user_permission') THEN
    RAISE EXCEPTION 'setup: this script''s body of et_pm_get_user_permission is not back after G3';
  END IF;
END $$;

-- D2 the rollback with the confirmation over this script's own body (its drift guard lets it through): the previous
--    body is back (exact text, carriage returns aside, one function),
--    the two new functions and "PermissionEnforce" are gone, no other row is touched, and every caller gets exactly what
--    the previous body answered before
SELECT set_config('etabella.drop_permission_enforce', 'yes', false) AS drop_permission_enforce;
\ir 2026-12-04c_permission_enforce.down.sql
DO $$
DECLARE bad text; c record;
BEGIN
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_pm_get_user_permission') <> 1 THEN
    RAISE EXCEPTION 'FAIL D2 an extra overload exists';
  END IF;
  IF (SELECT src FROM t_old_bodies) IS DISTINCT FROM (SELECT replace(p.prosrc, E'\r', '') FROM pg_proc p
                                                      WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_pm_get_user_permission') THEN
    RAISE EXCEPTION 'FAIL D2 et_pm_get_user_permission is not the previous body';
  END IF;
  IF to_regprocedure('public.et_pm_enforcement_list(json, refcursor)') IS NOT NULL OR to_regprocedure('public.et_pm_enforcement_set(json, refcursor)') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL D2 a new function is left';
  END IF;
  IF to_regclass('public."PermissionEnforce"') IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 PermissionEnforce is left'; END IF;
  IF pg_temp.snap_other() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL D2 the rollback changed another row'; END IF;
  FOR c IN SELECT t.what, t.body, b.was FROM t_callers t JOIN t_before b USING (k) ORDER BY t.k LOOP
    IF pg_temp.gup(c.body) IS DISTINCT FROM c.was THEN bad := concat_ws('; ', bad, format('%s: %s (before %s)', c.what, pg_temp.gup(c.body), c.was)); END IF;
  END LOOP;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 et_pm_get_user_permission does not answer as before: %', bad; END IF;
  RAISE NOTICE 'PASS D2 rollback: et_pm_get_user_permission is the sp-audit body again and answers all 12 callers as before; 2 functions and PermissionEnforce gone; no other row changed';
END $$;

-- D3 the up script loaded again after the rollback gives the same bodies as the first load, an empty switch table
--    (every switch off) and changes no other row
\ir 2026-12-04c_permission_enforce.up.sql
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_new_bodies n WHERE n.src IS DISTINCT FROM
        (SELECT p.prosrc FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = n.fn)) THEN
    RAISE EXCEPTION 'FAIL D3 the bodies after up / down / up differ from the first load';
  END IF;
  IF to_regclass('public."PermissionEnforce"') IS NULL THEN RAISE EXCEPTION 'FAIL D3 PermissionEnforce is missing'; END IF;
  IF (SELECT count(*) FROM public."PermissionEnforce") <> 0 THEN RAISE EXCEPTION 'FAIL D3 PermissionEnforce is not empty'; END IF;
  IF jsonb_array_length(pg_temp.elist(jsonb_build_object('nMasterid', pg_temp.u(0)))) <> 16
     OR pg_temp.on_ids(pg_temp.elist(jsonb_build_object('nMasterid', pg_temp.u(0)))) IS DISTINCT FROM '{}'::int[]
     OR pg_temp.gup_vs_before('[]'::jsonb) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL D3 not every switch is off after up / down / up';
  END IF;
  IF pg_temp.snap_other() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL D3 a row changed'; END IF;
  RAISE NOTICE 'PASS D3 up after the rollback: the same bodies as the first load, every switch off, no other row changed';
END $$;
\echo ALL PERMISSION SWITCH CHECKS PASSED
