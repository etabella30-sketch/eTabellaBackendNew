-- 2026-12-04b_role_team_independent.test.sql
--
-- Scratch-database test of 2026-12-04b_role_team_independent.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small tables the functions read and write (column names and types as in the production schema
--     dump; only the columns the functions touch, plus the keys), the five default roles, the 16 modules and their
--     default denials, two cases with teams and members. It loads the sp-audit bodies of the three functions
--     2026-12-04_case_roles.up.sql replaces (its guard requires them), that script (which this migration needs), then
--     the CURRENT bodies of the seven functions this migration replaces, from sp-audit, so the "before" behaviour exists
--     and the rollback can be compared with it. It creates three custom roles with et_case_rolebuilder. G1a-G1g load
--     the up script over a changed body of each of the seven, G2 with one of them missing (all must be refused and
--     change nothing, ERROR lines expected). Then it loads the up script, runs R12-R23 (and the extra checks marked
--     with a letter) and the fix round 1 checks R24-R26 (a team move that re-sends the current role, all-or-nothing
--     seeding, test gaps), loads the up script a second time (U1), runs the rollback over a changed body of each of the
--     seven (G3a-G3g, all must be refused, ERROR lines expected), runs the rollback (D1, D2) and loads the up script
--     once more (D3).
--   * Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-04b_role_team_independent.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'role/team test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'role/team test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump 2026-10-02 plus later migrations), cut down to what the functions
-- touch plus the keys.
CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
  "cFname" character varying(150), "cLname" character varying(150), "cProfile" character varying(60),
  "cStatus" character varying(1) DEFAULT 'A'::character varying, "isAdmin" boolean DEFAULT false);
CREATE TABLE public."CaseMaster" (
  "nCaseid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cCasename" character varying, "cCaseno" character varying,
  "cDesc" character varying, "cClaimant" character varying, "cRespondent" character varying,
  "cTClaimant" character varying, "cTRespondent" character varying, "cIndexheader" character varying,
  "dCreateDt" timestamp without time zone, "dUpdateDt" timestamp without time zone, "nCreateId" uuid, "nUpdateId" uuid,
  "cTranscriptMode" character varying DEFAULT 'HTML'::character varying NOT NULL,
  "dHearingDt" timestamp without time zone, "cHearingTimezone" character varying, "nHearingDays" integer);
CREATE TABLE public."TeamMaster" (
  "nTeamid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid,
  "cTeamname" character varying(250), "cFlag" character varying(1), "cClr" character varying,
  "dCreateDt" timestamp without time zone, "nCreateId" uuid);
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
-- Removed from by et_user_team_management's remove branch.
CREATE TABLE public."UserSetting" (
  "nUSid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nUserid" uuid, "nCaseid" uuid);
-- Read or written by et_admin_insertupdate_case ('N', create a case).
CREATE TABLE public."Codemaster" (
  "nCodeid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCategoryid" integer, "cCodename" character varying,
  "jOther" jsonb, "nSerialno" integer);
CREATE TABLE public."SectionMaster" (
  "nSectionid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cFolder" character varying, "cIcon" character varying,
  "nCaseid" uuid, "nUserid" uuid, "cFoldertype" character varying, "cMsg" character varying);
CREATE TABLE public."IssueCategory" (
  "nICid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "cCategory" character varying,
  "nUserid" uuid, "dCreateDt" timestamp without time zone, "cICtype" character varying);
CREATE TABLE public."RIssueMaster" (
  "nIid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cIName" character varying, "cColor" character varying,
  "nICid" uuid, "nUserid" uuid, "dCreatedt" timestamp without time zone, "nCaseid" uuid);
CREATE TABLE public."LogCaseMaster" (
  "nCLogid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nLCatid" integer, "nCaseid" uuid,
  "cCasename" character varying, "cCaseno" character varying, "nMasterid" uuid);

-- The five default roles (spec section 2).
INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin', 'A', 1),
  ('acbac68b-0921-457d-8a6a-543197cfa312', 'Default User', 'A', 2),
  ('b1316999-8cc8-44e1-973c-04febcdc782b', 'Witness', 'A', 3),
  ('e286a210-e979-4491-a537-c8021976f657', 'Expert Witness', 'A', 4),
  ('dd234aaf-82bb-475c-a5e4-777f6a347039', 'Presenter', 'A', 5);

-- The 16 modules, nPMid = cType as in production.
INSERT INTO public."PermissionModule" ("nPMid", "cType", "cModule", "nSerial") VALUES
  (1, 'WS', 'Workspace', 1), (2, 'CT', 'Contact', 2), (3, 'TS', 'Task', 3), (4, 'SN', 'Share / notification', 4),
  (5, 'PT', 'Presentation', 5), (6, 'FDW', 'Create Facts, QFacts, DocLinks, web links', 6), (7, 'UL', 'Upload', 7),
  (8, 'UM', 'Upload to master bundle', 8), (9, 'AM', 'Marks', 9), (10, 'ED', 'Export', 10), (11, 'PR', 'Print', 11),
  (12, 'EP', 'Edit profile', 12), (13, 'PB', 'Properties button', 13), (14, 'CP', 'Copy / paste', 14),
  (15, 'RT', 'Realtime', 15), (16, 'VC', 'View case', 16);

-- One PermissionDefault row per role and module; bStatus = false is a default denial.
-- Case Admin: PT, RT. Default User: PT, UM, RT. Presenter: UM, RT. Witness and Expert Witness: all but FDW and VC.
INSERT INTO public."PermissionDefault" ("nRoleid", "nPMid", "bStatus")
SELECT d.id, m."nPMid", NOT (m."nPMid" = ANY (d.denied))
  FROM (VALUES
    ('8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid, ARRAY[5, 15]),
    ('acbac68b-0921-457d-8a6a-543197cfa312'::uuid, ARRAY[5, 8, 15]),
    ('b1316999-8cc8-44e1-973c-04febcdc782b'::uuid, ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15]),
    ('e286a210-e979-4491-a537-c8021976f657'::uuid, ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15]),
    ('dd234aaf-82bb-475c-a5e4-777f6a347039'::uuid, ARRAY[8, 15])) d(id, denied)
  CROSS JOIN public."PermissionModule" m;

-- u0 is a super admin (the actor of every call); u1-u18 are ordinary users. Id of uN: 10000000-0000-4000-8000-0000000000NN.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "isAdmin")
SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'u' || n, 'test user', n = 0
  FROM generate_series(0, 18) n;

-- c1 was seeded at creation (RolePermission rows of the five defaults) and an admin has since also denied ED (10) to
-- Default User in c1. c2 was never seeded (its default roles use PermissionDefault).
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES
  ('20000000-0000-4000-8000-000000000001', 'c1 seeded', 'C1'),
  ('20000000-0000-4000-8000-000000000002', 'c2 not seeded', 'C2');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag") VALUES
  ('30000000-0000-4000-8000-000000000011', '20000000-0000-4000-8000-000000000001', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000012', '20000000-0000-4000-8000-000000000001', 'Respondent', 'R'),
  ('30000000-0000-4000-8000-000000000013', '20000000-0000-4000-8000-000000000001', 'Witnesses', 'W'),
  ('30000000-0000-4000-8000-000000000021', '20000000-0000-4000-8000-000000000002', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000023', '20000000-0000-4000-8000-000000000002', 'Witnesses', 'W');
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
SELECT pd."nPMid", 'R', '20000000-0000-4000-8000-000000000001', pd."nRoleid", now()
  FROM public."PermissionDefault" pd WHERE pd."bStatus" = false;
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
  VALUES (10, 'R', '20000000-0000-4000-8000-000000000001', 'acbac68b-0921-457d-8a6a-543197cfa312', now());
-- The team and folder templates et_admin_insertupdate_case copies into a new case (R20).
INSERT INTO public."Codemaster" ("nCategoryid", "cCodename", "jOther", "nSerialno") VALUES
  (11, 'Claimant', '{"flag": "C", "cClr": "1F77B4"}', 1), (11, 'Respondent', '{"flag": "R", "cClr": "D62728"}', 2),
  (11, 'Witnesses', '{"flag": "W", "cClr": "2CA02C"}', 3),
  (13, 'Master Bundle', '{"cFlag": "MB", "icon": "mb.svg"}', 1), (13, 'Transcripts', '{"cFlag": "TS", "icon": "ts.svg"}', 2),
  (13, 'Private', '{"cFlag": "PB", "icon": "pb.svg"}', 3);

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 23) = 'etabella_scratch_roles_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;
-- Migration A (custom roles), which this migration needs, over the sp-audit bodies of the three functions it replaces
-- (A's drift guard refuses to run when one of them is missing).
\ir ../../sp-audit/sp/public/et_rolelist.sql
\ir ../../sp-audit/sp/public/et_pm_rolepermission.sql
\ir ../../sp-audit/sp/public/et_pm_reset_permission.sql
\ir 2026-12-04_case_roles.up.sql

-- The current bodies of the seven functions the up script replaces (sp-audit = production as dumped).
\ir ../../sp-audit/sp/public/et_admin_case_teamsetup.sql
\ir ../../sp-audit/sp/public/et_user_team_management.sql
\ir ../../sp-audit/sp/public/et_pm_get_case_permission.sql
\ir ../../sp-audit/sp/public/et_admin_case_assignedusers.sql
\ir ../../sp-audit/sp/public/et_admin_insertupdate_case.sql
\ir ../../sp-audit/sp/public/et_pm_role_modules.sql
\ir ../../sp-audit/sp/public/et_pm_update_modules.sql
-- Their text without carriage returns (the working copy may have CRLF line ends; the rollback is LF).
CREATE TEMP TABLE t_old_bodies AS
  SELECT p.proname::text AS fn, replace(p.prosrc, E'\r', '') AS src
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace
     AND p.proname IN ('et_admin_case_teamsetup', 'et_user_team_management', 'et_pm_get_case_permission', 'et_admin_case_assignedusers',
                       'et_admin_insertupdate_case', 'et_pm_role_modules', 'et_pm_update_modules');
DO $$ BEGIN
  IF (SELECT count(*) FROM t_old_bodies) <> 7 THEN RAISE EXCEPTION 'setup: the seven current bodies were not loaded'; END IF;
END $$;

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it.
CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur;
  RETURN out;
END $$;
-- et_case_rolebuilder (migration A), for the setup: its one row, which must be msg 1.
CREATE FUNCTION pg_temp.rb(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE rows jsonb;
BEGIN
  PERFORM public.et_case_rolebuilder(body::json, 'rt_rb');
  rows := pg_temp.fetch_all('rt_rb');
  IF jsonb_array_length(rows) <> 1 OR (rows->0->>'msg')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'setup: et_case_rolebuilder % -> %', body, rows; END IF;
  RETURN rows->0;
END $$;
CREATE FUNCTION pg_temp.utm(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_user_team_management(body::json, 'rt_utm');
  RETURN pg_temp.fetch_all('rt_utm');
END $$;
CREATE FUNCTION pg_temp.teamsetup(p_case uuid, p_users jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_admin_case_teamsetup(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', p_case, 'jUsers', p_users)::json, 'rt_ts');
  RETURN pg_temp.fetch_all('rt_ts');
END $$;
CREATE FUNCTION pg_temp.casepermission(p_case uuid, p_user uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_pm_get_case_permission(jsonb_build_object('nMasterid', p_user, 'nCaseid', p_case)::json, 'rt_cp');
  RETURN pg_temp.fetch_all('rt_cp');
END $$;
CREATE FUNCTION pg_temp.assigned(p_case uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_admin_case_assignedusers(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', p_case)::json, 'rt_au');
  RETURN pg_temp.fetch_all('rt_au');
END $$;
CREATE FUNCTION pg_temp.insertcase(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.et_admin_insertupdate_case(body::json, 'rt_ic');
  RETURN pg_temp.fetch_all('rt_ic');
END $$;
CREATE FUNCTION pg_temp.rolemodules(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM * FROM public.et_pm_role_modules(body::json, 'rt_rm');
  RETURN pg_temp.fetch_all('rt_rm');
END $$;
CREATE FUNCTION pg_temp.updatemodule(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM * FROM public.et_pm_update_modules(body::json, 'rt_um');
  RETURN pg_temp.fetch_all('rt_um');
END $$;
-- jUsers for et_admin_case_teamsetup: every current member of the case as { u, t } (one item per user), minus p_drop;
-- p_set { "<user id>": { "t": ..., "r": ... } } overrides a member's item or adds a user who is not in the case.
CREATE FUNCTION pg_temp.jusers(p_case uuid, p_set jsonb DEFAULT '{}', p_drop uuid[] DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(x.item ORDER BY x.u), '[]'::jsonb) FROM (
    SELECT m.u, jsonb_build_object('u', m.u, 't', m.t) || COALESCE(p_set -> m.u::text, '{}'::jsonb) AS item
      FROM (SELECT DISTINCT ON (tr."nUserid") tr."nUserid" AS u, tr."nTeamid" AS t FROM public."TeamRelation" tr
             WHERE tr."nCaseid" = p_case ORDER BY tr."nUserid", tr."nTRid") m
     WHERE NOT (m.u = ANY (p_drop))
    UNION ALL
    SELECT e.k::uuid, jsonb_build_object('u', e.k) || e.v FROM jsonb_each(p_set) e(k, v)
     WHERE NOT EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = p_case AND tr."nUserid" = e.k::uuid)) x $$;
-- A user's TeamRelation rows in a case, [{ t, r }] in row order.
CREATE FUNCTION pg_temp.member(p_case uuid, p_user uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('t', t."nTeamid", 'r', t."nRoleid") ORDER BY t."nTRid"), '[]'::jsonb)
    FROM public."TeamRelation" t WHERE t."nCaseid" = p_case AND t."nUserid" = p_user $$;
-- The same as a sorted set of 'team:role' (for a user with two rows).
CREATE FUNCTION pg_temp.member_set(p_case uuid, p_user uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(t."nTeamid"::text || ':' || COALESCE(t."nRoleid"::text, 'null')
                            ORDER BY t."nTeamid"::text || ':' || COALESCE(t."nRoleid"::text, 'null')), '{}')
    FROM public."TeamRelation" t WHERE t."nCaseid" = p_case AND t."nUserid" = p_user $$;
CREATE FUNCTION pg_temp.denials(p_case uuid, p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(d."nPMid" ORDER BY d."nPMid"), '{}') FROM public.et_role_denials(p_case, p_role) d $$;
-- RolePermission rows of a role in a case, every row (a duplicate shows).
CREATE FUNCTION pg_temp.rp(p_case uuid, p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x."nPMid" ORDER BY x."nPMid"), '{}') FROM public."RolePermission" x
   WHERE x."nCaseid" = p_case AND x."nRoleid" IS NOT DISTINCT FROM p_role $$;
-- UserPermission of a user in a case, every row (a duplicate shows).
CREATE FUNCTION pg_temp.up_all(p_case uuid, p_user uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x."nPMid" ORDER BY x."nPMid"), '{}') FROM public."UserPermission" x
   WHERE x."nCaseid" = p_case AND x."nUserid" = p_user $$;
-- The UserPermission rows themselves (ids and dates too): equal means not touched, not even deleted and re-inserted.
CREATE FUNCTION pg_temp.up_rows(p_case uuid, p_user uuid) RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x."nUPid"), '')) FROM public."UserPermission" x
   WHERE x."nCaseid" = p_case AND x."nUserid" = p_user $$;
-- TeamRelation and UserPermission rows of a case, except those of the given users.
CREATE FUNCTION pg_temp.case_md5(p_case uuid, p_except uuid[] DEFAULT '{}') RETURNS text LANGUAGE sql AS $$
  SELECT md5(
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nTRid") FROM public."TeamRelation" t
               WHERE t."nCaseid" = p_case AND NOT (t."nUserid" = ANY (p_except))), '') || '#' ||
    COALESCE((SELECT string_agg(x::text, '|' ORDER BY x."nUPid") FROM public."UserPermission" x
               WHERE x."nCaseid" = p_case AND NOT (x."nUserid" = ANY (p_except))), '')) $$;
-- Every row the functions may write, as one hash.
CREATE FUNCTION pg_temp.snap() RETURNS text LANGUAGE sql AS $$
  SELECT md5(
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRoleid") FROM public."RoleMaster" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRoleid") FROM public."CaseRole" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRPid") FROM public."RolePermission" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nUPid") FROM public."UserPermission" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nTRid") FROM public."TeamRelation" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nUSid") FROM public."UserSetting" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nCaseid") FROM public."CaseMaster" t), '')) $$;
-- Rows of et_pm_role_modules sorted by module (its query has no ORDER BY).
CREATE FUNCTION pg_temp.by_module(rows jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_agg(e ORDER BY (e->>'nPMid')::int) FROM jsonb_array_elements(rows) e $$;

-- Custom roles (through migration A's et_case_rolebuilder) and the members of c1 and c2.
CREATE TEMP TABLE t_role (k text PRIMARY KEY, id uuid NOT NULL);
DO $setup$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  tc1 uuid := '30000000-0000-4000-8000-000000000011'; tr1 uuid := '30000000-0000-4000-8000-000000000012';
  tw1 uuid := '30000000-0000-4000-8000-000000000013'; tc2 uuid := '30000000-0000-4000-8000-000000000021';
  tw2 uuid := '30000000-0000-4000-8000-000000000023';
  jc uuid; oc2 uuid; rm1 uuid; r jsonb;
BEGIN
  -- jc "Junior Counsel" in c1: a copy of Case Admin (5, 15) whose RT denial an admin turned into ED: exactly 5, 10.
  jc := (pg_temp.rb(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1, 'permission', 'N', 'cRole', 'Junior Counsel', 'nCopyRoleid', ca))->>'nRoleid')::uuid;
  UPDATE public."RolePermission" SET "nPMid" = 10 WHERE "nCaseid" = c1 AND "nRoleid" = jc AND "nPMid" = 15;
  -- oc2 "Junior Counsel" in c2 (the same name, another case): a copy of Default User.
  oc2 := (pg_temp.rb(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c2, 'permission', 'N', 'cRole', 'Junior Counsel', 'nCopyRoleid', du))->>'nRoleid')::uuid;
  -- rm1 "Old Role" in c1: created, then removed (cRStatus 'D').
  rm1 := (pg_temp.rb(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1, 'permission', 'N', 'cRole', 'Old Role', 'nCopyRoleid', du))->>'nRoleid')::uuid;
  r := pg_temp.rb(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1, 'permission', 'D', 'nRoleid', rm1));
  IF pg_temp.denials(c1, jc) IS DISTINCT FROM ARRAY[5, 10] OR pg_temp.denials(c1, du) IS DISTINCT FROM ARRAY[5, 8, 10, 15]
     OR pg_temp.denials(c2, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR r->>'value' IS DISTINCT FROM 'Removed'
     OR public.et_role_valid_for_case(rm1, c1) OR public.et_role_valid_for_case(oc2, c1) OR NOT public.et_role_valid_for_case(jc, c1) THEN
    RAISE EXCEPTION 'setup: roles not as expected (jc c1 %, du c1 %, du c2 %, remove %)', pg_temp.denials(c1, jc), pg_temp.denials(c1, du), pg_temp.denials(c2, du), r;
  END IF;
  INSERT INTO t_role VALUES ('jc', jc), ('oc2', oc2), ('rm1', rm1);

  -- c1: u1 Case Admin, u2 Witness (witness team), u3 Junior Counsel, u4 and u5 Default User (Claimant), u12 Default
  -- User (Respondent). c2: u5 and u12 Default User, u6 Witness.
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid") VALUES
    (c1, tc1, pg_temp.u(1), ca), (c1, tw1, pg_temp.u(2), wi), (c1, tc1, pg_temp.u(3), jc), (c1, tc1, pg_temp.u(4), du),
    (c1, tc1, pg_temp.u(5), du), (c1, tr1, pg_temp.u(12), du),
    (c2, tc2, pg_temp.u(5), du), (c2, tc2, pg_temp.u(12), du), (c2, tw2, pg_temp.u(6), wi);
  -- Each member's UserPermission: their role's denials in the case, plus VC (16) as a per-user change an admin made.
  -- No role denies 16, so a re-seed of a member's rows drops it and shows.
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
  SELECT d."nPMid", 'R', tr."nCaseid", tr."nUserid", now()
    FROM public."TeamRelation" tr CROSS JOIN LATERAL public.et_role_denials(tr."nCaseid", tr."nRoleid") d
  UNION ALL
  SELECT 16, 'U', tr."nCaseid", tr."nUserid", now() FROM public."TeamRelation" tr;
END $setup$;

-- Guard helpers (Task 3c: the up and down scripts check the live bodies before they change anything). The functions
-- whose text they watch: B = the seven this migration replaces, A = the eight of 2026-12-04_case_roles (the three it
-- replaced and the five it created), which this migration must never touch.
CREATE TEMP TABLE t_sigs (k text NOT NULL, n int NOT NULL, sig text NOT NULL);
INSERT INTO t_sigs VALUES
  ('B', 1, 'public.et_admin_case_teamsetup(json, refcursor)'), ('B', 2, 'public.et_user_team_management(json, refcursor)'),
  ('B', 3, 'public.et_pm_get_case_permission(json, refcursor)'), ('B', 4, 'public.et_admin_case_assignedusers(json, refcursor)'),
  ('B', 5, 'public.et_admin_insertupdate_case(json, refcursor)'), ('B', 6, 'public.et_pm_role_modules(json, refcursor)'),
  ('B', 7, 'public.et_pm_update_modules(json, refcursor)'),
  ('A', 1, 'public.et_rolelist(json, refcursor)'), ('A', 2, 'public.et_pm_rolepermission(json, refcursor, refcursor)'),
  ('A', 3, 'public.et_pm_reset_permission(json, refcursor)'), ('A', 4, 'public.et_role_valid_for_case(uuid, uuid)'),
  ('A', 5, 'public.et_role_base(uuid)'), ('A', 6, 'public.et_role_denials(uuid, uuid)'),
  ('A', 7, 'public.et_case_seed_default_roles(uuid)'), ('A', 8, 'public.et_case_rolebuilder(json, refcursor)');
-- The live text of a function (NULL when it does not exist), and a way to give it any text (same name, parameters,
-- result and language: what a hand edit or a later migration would leave).
CREATE FUNCTION pg_temp.src(p_sig text) RETURNS text LANGUAGE sql AS $$
  SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure(p_sig) $$;
CREATE FUNCTION pg_temp.set_body(p_sig text, p_src text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
  SELECT n.nspname, p.proname, pg_get_function_arguments(p.oid) AS args, pg_get_function_result(p.oid) AS res, l.lanname
    INTO STRICT r
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
   WHERE p.oid = to_regprocedure(p_sig);
  EXECUTE format('CREATE OR REPLACE FUNCTION %I.%I(%s) RETURNS %s LANGUAGE %I AS %L', r.nspname, r.proname, r.args, r.res, r.lanname, p_src);
END $$;
-- Everything the two scripts could change: the exact text of every function above (null = missing) and every row the
-- functions may write (snap).
CREATE FUNCTION pg_temp.state() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('bodies', (SELECT jsonb_object_agg(s.sig, pg_temp.src(s.sig)) FROM t_sigs s), 'rows', pg_temp.snap()) $$;
-- mark(label[, sig]): give sig a changed body (its text with a comment line added at the top), then record the state.
-- same(label, pass): after a script load that must have been refused, the state must be exactly the recorded one; then
-- sig's own text is put back.
CREATE TEMP TABLE t_state (n serial PRIMARY KEY, label text NOT NULL, sig text, was text, st jsonb NOT NULL);
CREATE PROCEDURE pg_temp.mark(p_label text, p_sig text DEFAULT NULL) LANGUAGE plpgsql AS $$
DECLARE was text;
BEGIN
  IF p_sig IS NOT NULL THEN
    was := pg_temp.src(p_sig);
    IF was IS NULL THEN RAISE EXCEPTION 'setup %: % does not exist', p_label, p_sig; END IF;
    PERFORM pg_temp.set_body(p_sig, E'\n-- changed by hand (test ' || p_label || ')' || was);
  END IF;
  INSERT INTO t_state (label, sig, was, st) VALUES (p_label, p_sig, was, pg_temp.state());
END $$;
CREATE PROCEDURE pg_temp.same(p_label text, p_pass text) LANGUAGE plpgsql AS $$
DECLARE s record; st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT * INTO STRICT s FROM t_state t WHERE t.label = p_label ORDER BY t.n DESC LIMIT 1;
  IF st IS DISTINCT FROM s.st THEN
    SELECT string_agg(x.k, ', ') INTO bad FROM (
      SELECT e.key AS k FROM jsonb_each(s.st->'bodies') e WHERE e.value IS DISTINCT FROM st->'bodies'->e.key
      UNION ALL SELECT 'rows' WHERE s.st->'rows' IS DISTINCT FROM st->'rows') x;
    RAISE EXCEPTION 'FAIL % the script was not refused, or changed something: %', p_label, bad;
  END IF;
  IF s.sig IS NOT NULL THEN PERFORM pg_temp.set_body(s.sig, s.was); END IF;
  RAISE NOTICE 'PASS % %', p_label, p_pass;
END $$;

-- G1 (Task 3c) one of the seven functions the up script replaces is neither its sp-audit body nor this script's own
--    (here: its text with a comment line added, as a hand edit or a later migration would leave it). The up script must
--    refuse before it replaces anything: every body as it was (the changed one too, and migration A's), no row changed.
--    Once for each of the seven; each changed body is put back afterwards.
\echo 'G1: loading the up script seven times, each time over one changed function. Each load must be refused: the ERROR lines below are expected.'
CALL pg_temp.mark('G1a', 'public.et_admin_case_teamsetup(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1a', 'up over a changed et_admin_case_teamsetup: refused, every body kept (the changed one too), no row changed');
CALL pg_temp.mark('G1b', 'public.et_user_team_management(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1b', 'up over a changed et_user_team_management: refused, nothing changed');
CALL pg_temp.mark('G1c', 'public.et_pm_get_case_permission(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1c', 'up over a changed et_pm_get_case_permission: refused, nothing changed');
CALL pg_temp.mark('G1d', 'public.et_admin_case_assignedusers(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1d', 'up over a changed et_admin_case_assignedusers: refused, nothing changed');
CALL pg_temp.mark('G1e', 'public.et_admin_insertupdate_case(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1e', 'up over a changed et_admin_insertupdate_case: refused, nothing changed');
CALL pg_temp.mark('G1f', 'public.et_pm_role_modules(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1f', 'up over a changed et_pm_role_modules: refused, nothing changed');
CALL pg_temp.mark('G1g', 'public.et_pm_update_modules(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1g', 'up over a changed et_pm_update_modules: refused, nothing changed');
\echo 'G1: end of the expected ERROR lines.'

-- G2 (Task 3c) a function the up script replaces does not exist (here: et_pm_role_modules renamed aside for the check,
--    then renamed back; nothing is dropped). The up script must refuse and change nothing, also not create it.
ALTER FUNCTION public.et_pm_role_modules(json, refcursor) RENAME TO et_pm_role_modules_g2;
CALL pg_temp.mark('G2');
\echo 'G2: loading the up script with no et_pm_role_modules(json, refcursor). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'up with no et_pm_role_modules(json, refcursor): refused, nothing changed (et_pm_role_modules not created)');
ALTER FUNCTION public.et_pm_role_modules_g2(json, refcursor) RENAME TO et_pm_role_modules;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_old_bodies o
              WHERE o.src IS DISTINCT FROM (SELECT replace(p.prosrc, E'\r', '') FROM pg_proc p
                                             WHERE p.pronamespace = 'public'::regnamespace AND p.proname = o.fn)) THEN
    RAISE EXCEPTION 'setup: after G1 / G2 the seven sp-audit bodies are not back';
  END IF;
END $$;

\ir 2026-12-04b_role_team_independent.up.sql

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  tc1 uuid := '30000000-0000-4000-8000-000000000011'; tr1 uuid := '30000000-0000-4000-8000-000000000012';
  tw1 uuid := '30000000-0000-4000-8000-000000000013'; tc2 uuid := '30000000-0000-4000-8000-000000000021';
  nobody uuid := '90000000-0000-4000-8000-000000000099';
  u0 uuid := pg_temp.u(0); u1 uuid := pg_temp.u(1); u2 uuid := pg_temp.u(2); u3 uuid := pg_temp.u(3);
  u4 uuid := pg_temp.u(4); u5 uuid := pg_temp.u(5); u6 uuid := pg_temp.u(6); u7 uuid := pg_temp.u(7);
  u8 uuid := pg_temp.u(8); u9 uuid := pg_temp.u(9); u10 uuid := pg_temp.u(10); u11 uuid := pg_temp.u(11);
  u12 uuid := pg_temp.u(12); u13 uuid := pg_temp.u(13); u14 uuid := pg_temp.u(14); u15 uuid := pg_temp.u(15);
  u16 uuid := pg_temp.u(16); u17 uuid := pg_temp.u(17); u18 uuid := pg_temp.u(18);
  witness_set int[] := ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15];
  du_c1 int[] := ARRAY[5, 8, 10, 15];   -- Default User in c1 (seeded; ED also denied there)
  du_c2 int[] := ARRAY[5, 8, 15];       -- Default User in c2 (never seeded: the global defaults)
  success jsonb := '[{"msg": 1, "value": "Success"}]';
  invalid_role jsonb := '[{"msg": -1, "value": "Invalid role"}]';
  role_not_found jsonb := '[{"msg": -1, "value": "Role not found"}]';
  updated jsonb := '[{"msg": 1, "value": "Updated"}]';
  jc uuid; oc2 uuid; rm1 uuid; c3 uuid;
  r jsonb; rows jsonb; want jsonb; ts_reply jsonb; before text; keep text; keep1 text; keep2 text; keep3 text;
  others text; other_case text; bad text; got text; wtext text; x record; keep_rp int[];
  -- fix round 1 (R24-R26)
  ew uuid := 'e286a210-e979-4491-a537-c8021976f657'; pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  tw2 uuid := '30000000-0000-4000-8000-000000000023';
  lr uuid := '40000000-0000-4000-8000-000000000001';   -- a legacy role: RoleMaster row, nSrno NULL, no CaseRole row
  u19 uuid := pg_temp.u(19); u20 uuid := pg_temp.u(20); u21 uuid := pg_temp.u(21); u22 uuid := pg_temp.u(22);
  u23 uuid := pg_temp.u(23); u24 uuid := pg_temp.u(24); u25 uuid := pg_temp.u(25); u26 uuid := pg_temp.u(26);
  u27 uuid := pg_temp.u(27);
  rp_out text; jc_c1 int[];
BEGIN
  SELECT id INTO jc FROM t_role WHERE k = 'jc';
  SELECT id INTO oc2 FROM t_role WHERE k = 'oc2';
  SELECT id INTO rm1 FROM t_role WHERE k = 'rm1';
  ts_reply := jsonb_build_array(jsonb_build_object('msg', 1, 'nCaseid', c1, 'cCasename', 'c1 seeded', 'cCaseno', 'C1'));

  -- R12 et_user_team_management with no nRoleid (absent, then the zero uuid): Witness member u2 moves from the witness
  --     team to Claimant and back; keeps Witness and the very same UserPermission rows (with the per-user VC change)
  keep := pg_temp.up_rows(c1, u2);
  others := pg_temp.case_md5(c1, ARRAY[u2]); other_case := pg_temp.case_md5(c2);
  FOR x IN SELECT * FROM (VALUES (1, tc1, NULL::text), (2, tw1, '00000000-0000-0000-0000-000000000000')) v(n, team, role) LOOP
    r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u2, 'nTeamid', x.team)
                     || CASE WHEN x.role IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('nRoleid', x.role) END);
    IF r IS DISTINCT FROM success OR pg_temp.member(c1, u2) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', x.team, 'r', wi))
       OR pg_temp.up_rows(c1, u2) IS DISTINCT FROM keep THEN
      RAISE EXCEPTION 'FAIL R12 move % (nRoleid %): reply %, TeamRelation % (expected team %, role Witness %), UserPermission % (expected the same rows: %)',
        x.n, COALESCE(x.role, 'absent'), r, pg_temp.member(c1, u2), x.team, wi, pg_temp.up_all(c1, u2), witness_set || 16;
    END IF;
  END LOOP;
  IF pg_temp.case_md5(c1, ARRAY[u2]) <> others OR pg_temp.case_md5(c2) <> other_case THEN RAISE EXCEPTION 'FAIL R12 another member or case changed'; END IF;
  RAISE NOTICE 'PASS R12 et_user_team_management without nRoleid: a Witness moving team (and back) keeps Witness and the same UserPermission rows';

  -- R13 et_admin_case_teamsetup moves a Witness (u2) from the witness team to Claimant, a Case Admin (u1) and a custom-
  --     role holder (u3) from Claimant to the witness team, then all three back (with an "r" for each, which is ignored
  --     for a user already in the case): roles unchanged both times, UserPermission rows untouched, nobody else changed
  keep1 := pg_temp.up_rows(c1, u1); keep2 := pg_temp.up_rows(c1, u2); keep3 := pg_temp.up_rows(c1, u3);
  others := pg_temp.case_md5(c1, ARRAY[u1, u2, u3]); other_case := pg_temp.case_md5(c2);
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES
      ('out', jsonb_build_object(u2, jsonb_build_object('t', tc1), u1, jsonb_build_object('t', tw1), u3, jsonb_build_object('t', tw1)), tc1, tw1),
      ('back', jsonb_build_object(u2, jsonb_build_object('t', tw1, 'r', du), u1, jsonb_build_object('t', tc1, 'r', wi), u3, jsonb_build_object('t', tc1, 'r', du)), tw1, tc1)
    ) v(leg, moves, t_u2, t_u1u3) LOOP
    r := pg_temp.teamsetup(c1, pg_temp.jusers(c1, x.moves));
    IF r IS DISTINCT FROM ts_reply THEN bad := concat_ws('; ', bad, format('%s: reply %s', x.leg, r)); END IF;
    IF pg_temp.member(c1, u2) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', x.t_u2, 'r', wi)) THEN
      bad := concat_ws('; ', bad, format('%s: Witness u2 %s', x.leg, pg_temp.member(c1, u2)));
    END IF;
    IF pg_temp.member(c1, u1) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', x.t_u1u3, 'r', ca)) THEN
      bad := concat_ws('; ', bad, format('%s: Case Admin u1 %s', x.leg, pg_temp.member(c1, u1)));
    END IF;
    IF pg_temp.member(c1, u3) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', x.t_u1u3, 'r', jc)) THEN
      bad := concat_ws('; ', bad, format('%s: Junior Counsel u3 %s', x.leg, pg_temp.member(c1, u3)));
    END IF;
    IF pg_temp.up_rows(c1, u1) <> keep1 OR pg_temp.up_rows(c1, u2) <> keep2 OR pg_temp.up_rows(c1, u3) <> keep3 THEN
      bad := concat_ws('; ', bad, format('%s: UserPermission changed (u1 %s, u2 %s, u3 %s)', x.leg, pg_temp.up_all(c1, u1), pg_temp.up_all(c1, u2), pg_temp.up_all(c1, u3)));
    END IF;
  END LOOP;
  IF pg_temp.case_md5(c1, ARRAY[u1, u2, u3]) <> others OR pg_temp.case_md5(c2) <> other_case THEN bad := concat_ws('; ', bad, 'another member or case changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R13 (Witness %, Case Admin %, Junior Counsel %) %', wi, ca, jc, bad; END IF;
  RAISE NOTICE 'PASS R13 et_admin_case_teamsetup: Witness, Case Admin and a custom-role holder moved between the witness team and Claimant and back keep their role and UserPermission rows; r ignored for members';

  -- R14 teamsetup with new users and r: a custom role of the case is used (and its denials seeded); a role of another
  --     case, a removed role and an unknown id fall back to the team's default (Default User; Witness on the witness team)
  others := pg_temp.case_md5(c1); other_case := pg_temp.case_md5(c2);
  r := pg_temp.teamsetup(c1, pg_temp.jusers(c1, jsonb_build_object(
         u7, jsonb_build_object('t', tc1, 'r', jc), u8, jsonb_build_object('t', tc1, 'r', oc2),
         u9, jsonb_build_object('t', tw1, 'r', rm1), u10, jsonb_build_object('t', tc1, 'r', nobody))));
  bad := NULL;
  IF r IS DISTINCT FROM ts_reply THEN bad := concat_ws('; ', bad, format('reply %s', r)); END IF;
  FOR x IN SELECT * FROM (VALUES ('u7 r = custom role of c1', u7, tc1, jc, ARRAY[5, 10]),
                                 ('u8 r = role of c2', u8, tc1, du, du_c1),
                                 ('u9 r = removed role, witness team', u9, tw1, wi, witness_set),
                                 ('u10 r = unknown id', u10, tc1, du, du_c1)) v(what, usr, team, role, dn) LOOP
    IF pg_temp.member(c1, x.usr) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', x.team, 'r', x.role))
       OR pg_temp.up_all(c1, x.usr) IS DISTINCT FROM x.dn THEN
      bad := concat_ws('; ', bad, format('%s: TeamRelation %s UserPermission %s, expected role %s with %s', x.what, pg_temp.member(c1, x.usr), pg_temp.up_all(c1, x.usr), x.role, x.dn));
    END IF;
  END LOOP;
  IF pg_temp.case_md5(c1, ARRAY[u7, u8, u9, u10]) <> others OR pg_temp.case_md5(c2) <> other_case THEN bad := concat_ws('; ', bad, 'an existing member or another case changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R14 %', bad; END IF;
  RAISE NOTICE 'PASS R14 teamsetup, new user with r: the case''s custom role is used with its denials 5,10; another case''s / removed / unknown r falls back (Default User, Witness on the witness team)';

  -- R15 teamsetup with new users and no r (legacy callers): Witness on the witness team, Default User elsewhere, each
  --     seeded with that role's denials in c1
  others := pg_temp.case_md5(c1);
  r := pg_temp.teamsetup(c1, pg_temp.jusers(c1, jsonb_build_object(u11, jsonb_build_object('t', tw1), u13, jsonb_build_object('t', tr1))));
  IF r IS DISTINCT FROM ts_reply
     OR pg_temp.member(c1, u11) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tw1, 'r', wi)) OR pg_temp.up_all(c1, u11) IS DISTINCT FROM witness_set
     OR pg_temp.member(c1, u13) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tr1, 'r', du)) OR pg_temp.up_all(c1, u13) IS DISTINCT FROM du_c1
     OR pg_temp.case_md5(c1, ARRAY[u11, u13]) <> others THEN
    RAISE EXCEPTION 'FAIL R15 reply %, u11 % %, u13 % %', r, pg_temp.member(c1, u11), pg_temp.up_all(c1, u11), pg_temp.member(c1, u13), pg_temp.up_all(c1, u13);
  END IF;
  RAISE NOTICE 'PASS R15 teamsetup, new user without r: Witness on the witness team, Default User on Respondent, with their c1 denials';

  -- R15b teamsetup still removes a member missing from jUsers, with their UserPermission rows of the case only
  others := pg_temp.case_md5(c1, ARRAY[u12]); other_case := pg_temp.case_md5(c2);
  r := pg_temp.teamsetup(c1, pg_temp.jusers(c1, '{}', ARRAY[u12]));
  IF r IS DISTINCT FROM ts_reply OR pg_temp.member(c1, u12) <> '[]'::jsonb OR pg_temp.up_all(c1, u12) <> '{}'::int[]
     OR pg_temp.case_md5(c1, ARRAY[u12]) <> others OR pg_temp.case_md5(c2) <> other_case
     OR pg_temp.member(c2, u12) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc2, 'r', du)) THEN
    RAISE EXCEPTION 'FAIL R15b removal: u12 c1 % %, c2 %', pg_temp.member(c1, u12), pg_temp.up_all(c1, u12), pg_temp.member(c2, u12);
  END IF;
  RAISE NOTICE 'PASS R15b teamsetup removes a member missing from jUsers (TeamRelation and UserPermission of that case only), as before';

  -- R16 et_user_team_management changes u4's role Default User -> Junior Counsel (c1 denials 5, 10): UserPermission
  --     becomes exactly 5, 10 (the per-user VC change goes with the old role)
  others := pg_temp.case_md5(c1, ARRAY[u4]); other_case := pg_temp.case_md5(c2);
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u4, 'nTeamid', tc1, 'nRoleid', jc));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u4) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc1, 'r', jc))
     OR pg_temp.up_all(c1, u4) IS DISTINCT FROM ARRAY[5, 10] THEN
    RAISE EXCEPTION 'FAIL R16 role change to a custom role: reply %, TeamRelation %, UserPermission % (expected exactly {5,10})', r, pg_temp.member(c1, u4), pg_temp.up_all(c1, u4);
  END IF;
  -- R16b the same role again with another team: UserPermission not touched
  keep := pg_temp.up_rows(c1, u4);
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u4, 'nTeamid', tr1, 'nRoleid', jc));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u4) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tr1, 'r', jc))
     OR pg_temp.up_rows(c1, u4) <> keep THEN
    RAISE EXCEPTION 'FAIL R16b same role: reply %, TeamRelation %, UserPermission % (expected untouched)', r, pg_temp.member(c1, u4), pg_temp.up_all(c1, u4);
  END IF;
  -- R16c back to a default role: Default User's denials in c1
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u4, 'nTeamid', tc1, 'nRoleid', du));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u4) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc1, 'r', du))
     OR pg_temp.up_all(c1, u4) IS DISTINCT FROM du_c1 THEN
    RAISE EXCEPTION 'FAIL R16c back to Default User: TeamRelation %, UserPermission % (expected %)', pg_temp.member(c1, u4), pg_temp.up_all(c1, u4), du_c1;
  END IF;
  IF pg_temp.case_md5(c1, ARRAY[u4]) <> others OR pg_temp.case_md5(c2) <> other_case THEN RAISE EXCEPTION 'FAIL R16 another member or case changed'; END IF;
  RAISE NOTICE 'PASS R16 role change Default User -> custom role: UserPermission exactly 5,10; R16b same role: untouched; R16c back: Default User''s c1 denials';

  -- R17 Default User's denials were changed in c1 (ED also denied): a new member with Default User in c1 gets
  --     5, 8, 10, 15; in c2 (never seeded) 5, 8, 15. Through et_user_team_management (role given, and no role: Default
  --     User) and through teamsetup.
  others := pg_temp.case_md5(c1); other_case := pg_temp.case_md5(c2);
  bad := NULL;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u14, 'nTeamid', tc1, 'nRoleid', du));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u14) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc1, 'r', du))
     OR pg_temp.up_all(c1, u14) IS DISTINCT FROM du_c1 THEN
    bad := concat_ws('; ', bad, format('utm new u14 in c1: reply %s TeamRelation %s UserPermission %s', r, pg_temp.member(c1, u14), pg_temp.up_all(c1, u14)));
  END IF;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c2, 'nUserid', u14, 'nTeamid', tc2, 'nRoleid', du));
  IF r IS DISTINCT FROM success OR pg_temp.member(c2, u14) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc2, 'r', du))
     OR pg_temp.up_all(c2, u14) IS DISTINCT FROM du_c2 THEN
    bad := concat_ws('; ', bad, format('utm new u14 in c2: reply %s TeamRelation %s UserPermission %s', r, pg_temp.member(c2, u14), pg_temp.up_all(c2, u14)));
  END IF;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u15, 'nTeamid', tc1));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u15) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc1, 'r', du))
     OR pg_temp.up_all(c1, u15) IS DISTINCT FROM du_c1 THEN
    bad := concat_ws('; ', bad, format('utm new u15 in c1 without nRoleid: reply %s TeamRelation %s UserPermission %s', r, pg_temp.member(c1, u15), pg_temp.up_all(c1, u15)));
  END IF;
  r := pg_temp.teamsetup(c2, pg_temp.jusers(c2, jsonb_build_object(u16, jsonb_build_object('t', tc2))));
  IF pg_temp.member(c2, u16) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc2, 'r', du)) OR pg_temp.up_all(c2, u16) IS DISTINCT FROM du_c2 THEN
    bad := concat_ws('; ', bad, format('teamsetup new u16 in c2: TeamRelation %s UserPermission %s', pg_temp.member(c2, u16), pg_temp.up_all(c2, u16)));
  END IF;
  IF pg_temp.case_md5(c1, ARRAY[u14, u15]) <> others OR pg_temp.case_md5(c2, ARRAY[u14, u16]) <> other_case THEN
    bad := concat_ws('; ', bad, 'an existing member changed');
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R17 %', bad; END IF;
  RAISE NOTICE 'PASS R17 new Default User member: 5,8,10,15 in c1 (its changed case denials), 5,8,15 in c2 (utm with and without nRoleid, teamsetup)';

  -- R18 et_user_team_management with a role that is not valid in the case (another case's, removed, unknown; and c1's
  --     own role sent with c2): Invalid role, for a member and for a new user, and nothing written
  before := pg_temp.snap();
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES ('role of c2', c1, tc1, u4, oc2), ('role of c2', c1, tc1, u18, oc2),
                                 ('removed role', c1, tc1, u4, rm1), ('removed role', c1, tc1, u18, rm1),
                                 ('unknown id', c1, tc1, u4, nobody), ('unknown id', c1, tc1, u18, nobody),
                                 ('role of c1 sent with c2', c2, tc2, u5, jc)) v(what, cs, team, usr, role) LOOP
    r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', x.cs, 'nUserid', x.usr, 'nTeamid', x.team, 'nRoleid', x.role));
    IF r IS DISTINCT FROM invalid_role THEN bad := concat_ws('; ', bad, format('%s for %s -> %s', x.what, x.usr, r)); END IF;
  END LOOP;
  IF pg_temp.snap() <> before THEN
    bad := concat_ws('; ', bad, format('tables changed (u4 c1 %s %s, u18 c1 %s, u5 c2 %s)', pg_temp.member(c1, u4), pg_temp.up_all(c1, u4), pg_temp.member(c1, u18), pg_temp.member(c2, u5)));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R18 %', bad; END IF;
  RAISE NOTICE 'PASS R18 et_user_team_management refuses another case''s, a removed and an unknown role with Invalid role, for a member and a new user; nothing written';

  -- R18b the NULL-team branch is unchanged: it removes the user from the case (TeamRelation, UserSetting,
  --      UserPermission of that case)
  INSERT INTO public."UserSetting" ("nUserid", "nCaseid") VALUES (u15, c1), (u15, c2);
  others := pg_temp.case_md5(c1, ARRAY[u15]); other_case := pg_temp.case_md5(c2);
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u15));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u15) <> '[]'::jsonb OR pg_temp.up_all(c1, u15) <> '{}'::int[]
     OR EXISTS (SELECT 1 FROM public."UserSetting" WHERE "nUserid" = u15 AND "nCaseid" = c1)
     OR NOT EXISTS (SELECT 1 FROM public."UserSetting" WHERE "nUserid" = u15 AND "nCaseid" = c2)
     OR pg_temp.case_md5(c1, ARRAY[u15]) <> others OR pg_temp.case_md5(c2) <> other_case THEN
    RAISE EXCEPTION 'FAIL R18b remove branch: reply %, TeamRelation %, UserPermission %', r, pg_temp.member(c1, u15), pg_temp.up_all(c1, u15);
  END IF;
  RAISE NOTICE 'PASS R18b et_user_team_management without nTeamid still removes the user from that case only';

  -- R19 et_pm_get_case_permission: a member gets { msg 1, nRoleid, nBaseRoleid } (base only for a custom role); a
  --     non-member { msg -1 }
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES
      ('custom-role holder', u3, c1, jsonb_build_array(jsonb_build_object('msg', 1, 'nRoleid', jc, 'nBaseRoleid', ca))),
      ('Case Admin', u1, c1, jsonb_build_array(jsonb_build_object('msg', 1, 'nRoleid', ca, 'nBaseRoleid', NULL::uuid))),
      ('Witness', u2, c1, jsonb_build_array(jsonb_build_object('msg', 1, 'nRoleid', wi, 'nBaseRoleid', NULL::uuid))),
      ('Witness in c2', u6, c2, jsonb_build_array(jsonb_build_object('msg', 1, 'nRoleid', wi, 'nBaseRoleid', NULL::uuid))),
      ('non-member', u18, c1, '[{"msg": -1}]'::jsonb),
      ('member of c1 asking about c2', u3, c2, '[{"msg": -1}]'::jsonb)) v(what, usr, cs, want) LOOP
    rows := pg_temp.casepermission(x.cs, x.usr);
    IF rows IS DISTINCT FROM x.want THEN bad := concat_ws('; ', bad, format('%s: %s, expected %s', x.what, rows, x.want)); END IF;
  END LOOP;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R19 %', bad; END IF;
  -- R19b et_admin_case_assignedusers: each row { t, u, r, b }, b = the base default role of a custom role, else NULL
  rows := pg_temp.assigned(c1);
  IF jsonb_array_length(rows) <> (SELECT count(*) FROM public."TeamRelation" WHERE "nCaseid" = c1)
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e
                 WHERE NOT (e ?& ARRAY['t', 'u', 'r', 'b']) OR (SELECT count(*) FROM jsonb_object_keys(e)) <> 4
                    OR e->>'b' IS DISTINCT FROM (SELECT cr."nBaseRoleid"::text FROM public."CaseRole" cr WHERE cr."nRoleid" = (e->>'r')::uuid))
     OR (SELECT e->>'b' FROM jsonb_array_elements(rows) e WHERE e->>'u' = u3::text) IS DISTINCT FROM ca::text
     OR (SELECT e->'b' FROM jsonb_array_elements(rows) e WHERE e->>'u' = u1::text) IS DISTINCT FROM 'null'::jsonb THEN
    RAISE EXCEPTION 'FAIL R19b assignedusers %', rows;
  END IF;
  RAISE NOTICE 'PASS R19 casepermission: nRoleid, and nBaseRoleid for a custom role only; {msg:-1} for a non-member. R19b assignedusers rows {t,u,r,b}';

  -- R20 et_admin_insertupdate_case creates c3 while custom roles exist in c1 and c2, one of them (jc) even with a stray
  --     PermissionDefault denial: RolePermission of c3 holds the PermissionDefault denials of the five default roles only
  INSERT INTO public."PermissionDefault" ("nRoleid", "nPMid", "bStatus") VALUES (jc, 7, false);
  r := pg_temp.insertcase(jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cCasename', 'c3 new', 'cCaseno', 'C3', 'cDesc', 'R20'));
  IF jsonb_array_length(r) <> 1 OR (r->0->>'msg')::int IS DISTINCT FROM 1 OR r->0->>'value' IS DISTINCT FROM 'Case Created' OR r->0->>'nCaseid' IS NULL THEN
    RAISE EXCEPTION 'FAIL R20 reply %', r;
  END IF;
  c3 := (r->0->>'nCaseid')::uuid;
  SELECT string_agg(format('%s:%s', pd."nRoleid", pd."nPMid"), ',' ORDER BY pd."nRoleid", pd."nPMid") INTO wtext
    FROM public."PermissionDefault" pd JOIN public."RoleMaster" m ON m."nRoleid" = pd."nRoleid"
   WHERE m."nSrno" IS NOT NULL AND pd."bStatus" = false;
  SELECT string_agg(format('%s:%s', rp."nRoleid", rp."nPMid"), ',' ORDER BY rp."nRoleid", rp."nPMid") INTO got
    FROM public."RolePermission" rp WHERE rp."nCaseid" = c3;
  bad := NULL;
  IF got IS DISTINCT FROM wtext OR (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c3) <> 35 THEN
    bad := concat_ws('; ', bad, format('RolePermission of the new case: %s rows; rows of non-default roles: %s',
      (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c3),
      (SELECT string_agg(format('%s (%s):%s', rp."nRoleid", m."cRole", rp."nPMid"), ', ') FROM public."RolePermission" rp
         JOIN public."RoleMaster" m ON m."nRoleid" = rp."nRoleid" WHERE rp."nCaseid" = c3 AND m."nSrno" IS NULL)));
  END IF;
  IF EXISTS (SELECT 1 FROM public."RolePermission" WHERE "nCaseid" = c3 AND "cType" IS DISTINCT FROM 'R') THEN bad := concat_ws('; ', bad, 'a seeded row is not cType R'); END IF;
  -- the rest of case creation is as before
  IF (SELECT string_agg("cTeamname" || ':' || "cFlag", ',' ORDER BY "cTeamname") FROM public."TeamMaster" WHERE "nCaseid" = c3) IS DISTINCT FROM 'Claimant:C,Respondent:R,Witnesses:W'
     OR (SELECT string_agg("cFoldertype", ',' ORDER BY "cFoldertype") FROM public."SectionMaster" WHERE "nCaseid" = c3) IS DISTINCT FROM 'MB,TS'
     OR (SELECT count(*) FROM public."IssueCategory" WHERE "nCaseid" = c3 AND "cCategory" = 'Unassigned' AND "cICtype" = 'U') <> 1
     OR (SELECT count(*) FROM public."RIssueMaster" WHERE "nCaseid" = c3 AND "cIName" = 'Unassigned') <> 1
     OR (SELECT count(*) FROM public."LogCaseMaster" WHERE "nCaseid" = c3 AND "nLCatid" = 7) <> 1
     OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" WHERE "nCaseid" = c3 AND "cCasename" = 'c3 new' AND "cCaseno" = 'C3' AND "nCreateId" = u0) THEN
    bad := concat_ws('; ', bad, 'case creation outside RolePermission changed');
  END IF;
  IF pg_temp.denials(c3, du) IS DISTINCT FROM du_c2 OR pg_temp.denials(c3, jc) <> '{}'::int[] THEN
    bad := concat_ws('; ', bad, format('denials in c3: Default User %s, jc %s', pg_temp.denials(c3, du), pg_temp.denials(c3, jc)));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R20 %', bad; END IF;
  RAISE NOTICE 'PASS R20 a new case is seeded for the five default roles only (35 rows), even with a custom role that has a stray PermissionDefault row';

  -- R21 u5 is a member of c1 and c2: changing the role in c1 leaves the c2 TeamRelation and UserPermission rows unchanged
  other_case := pg_temp.case_md5(c2); others := pg_temp.case_md5(c1, ARRAY[u5]);
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u5, 'nTeamid', tc1, 'nRoleid', jc));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u5) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc1, 'r', jc))
     OR pg_temp.up_all(c1, u5) IS DISTINCT FROM ARRAY[5, 10]
     OR pg_temp.case_md5(c2) <> other_case OR pg_temp.case_md5(c1, ARRAY[u5]) <> others
     OR pg_temp.member(c2, u5) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc2, 'r', du)) OR pg_temp.up_all(c2, u5) IS DISTINCT FROM du_c2 || 16 THEN
    RAISE EXCEPTION 'FAIL R21 c1 % %, c2 % %', pg_temp.member(c1, u5), pg_temp.up_all(c1, u5), pg_temp.member(c2, u5), pg_temp.up_all(c2, u5);
  END IF;
  RAISE NOTICE 'PASS R21 a role change in c1 leaves the user''s c2 TeamRelation and UserPermission rows unchanged';

  -- R21b a user with two TeamRelation rows in one case (legacy data: Default User on Claimant, Witness on the witness
  --      team): a team move keeps each row's own role and the UserPermission rows; casepermission returns one row; a
  --      role change gives both rows the new role and its denials once
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid") VALUES (c1, tc1, u17, du), (c1, tw1, u17, wi);
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
    SELECT m, 'R', c1, u17, now() FROM unnest(du_c1 || 16) m;
  keep := pg_temp.up_rows(c1, u17); others := pg_temp.case_md5(c1, ARRAY[u17]);
  bad := NULL;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u17, 'nTeamid', tr1));
  IF r IS DISTINCT FROM success OR pg_temp.member_set(c1, u17) IS DISTINCT FROM ARRAY[tr1::text || ':' || du::text, tr1::text || ':' || wi::text]
     OR pg_temp.up_rows(c1, u17) <> keep THEN
    bad := concat_ws('; ', bad, format('utm move without nRoleid: %s %s', pg_temp.member_set(c1, u17), pg_temp.up_all(c1, u17)));
  END IF;
  r := pg_temp.teamsetup(c1, pg_temp.jusers(c1, jsonb_build_object(u17, jsonb_build_object('t', tc1, 'r', jc))));
  IF pg_temp.member_set(c1, u17) IS DISTINCT FROM ARRAY[tc1::text || ':' || du::text, tc1::text || ':' || wi::text] OR pg_temp.up_rows(c1, u17) <> keep THEN
    bad := concat_ws('; ', bad, format('teamsetup move: %s %s', pg_temp.member_set(c1, u17), pg_temp.up_all(c1, u17)));
  END IF;
  rows := pg_temp.casepermission(c1, u17);
  IF jsonb_array_length(rows) <> 1 OR (rows->0->>'msg')::int IS DISTINCT FROM 1 OR NOT (rows->0->>'nRoleid' = ANY (ARRAY[du::text, wi::text])) THEN
    bad := concat_ws('; ', bad, format('casepermission %s', rows));
  END IF;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u17, 'nTeamid', tc1, 'nRoleid', jc));
  IF r IS DISTINCT FROM success OR pg_temp.member_set(c1, u17) IS DISTINCT FROM ARRAY[tc1::text || ':' || jc::text, tc1::text || ':' || jc::text]
     OR pg_temp.up_all(c1, u17) IS DISTINCT FROM ARRAY[5, 10] THEN
    bad := concat_ws('; ', bad, format('utm role change: %s %s', pg_temp.member_set(c1, u17), pg_temp.up_all(c1, u17)));
  END IF;
  IF pg_temp.case_md5(c1, ARRAY[u17]) <> others THEN bad := concat_ws('; ', bad, 'another member changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R21b %', bad; END IF;
  RAISE NOTICE 'PASS R21b two TeamRelation rows in one case: moves keep each row''s role and the UserPermission rows; one casepermission row; a role change gives both rows the role and 5,10 once';

  -- R22 et_pm_role_modules refuses a role that is not valid in the case with Role not found and writes nothing; a
  --     default role, the case's own custom role and no role list the modules as before
  before := pg_temp.snap();
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES ('role of c2', c1, oc2), ('removed role', c1, rm1), ('unknown id', c1, nobody),
                                 ('role of c1 sent with c2', c2, jc)) v(what, cs, role) LOOP
    rows := pg_temp.rolemodules(jsonb_build_object('nMasterid', u0, 'nCaseid', x.cs, 'nRoleid', x.role));
    IF rows IS DISTINCT FROM role_not_found THEN bad := concat_ws('; ', bad, format('%s -> %s rows: %s', x.what, jsonb_array_length(rows), left(rows::text, 120))); END IF;
  END LOOP;
  IF pg_temp.snap() <> before THEN bad := concat_ws('; ', bad, 'tables changed'); END IF;
  FOR x IN SELECT * FROM (VALUES ('Default User c1', c1, du), ('Junior Counsel c1', c1, jc), ('Witness c1', c1, wi),
                                 ('Default User c2', c2, du), ('Junior Counsel c2', c2, oc2), ('no role', c1, NULL::uuid)) v(what, cs, role) LOOP
    rows := pg_temp.rolemodules(jsonb_build_object('nMasterid', u0, 'nCaseid', x.cs, 'nRoleid', x.role));
    SELECT jsonb_agg(jsonb_build_object('nPMid', p."nPMid", 'cModule', p."cModule", 'bValue',
             NOT EXISTS (SELECT 1 FROM public."RolePermission" rp WHERE rp."nCaseid" = x.cs AND rp."nRoleid" = x.role AND rp."nPMid" = p."nPMid"))
             ORDER BY p."nPMid") INTO want FROM public."PermissionModule" p;
    IF pg_temp.by_module(rows) IS DISTINCT FROM want THEN bad := concat_ws('; ', bad, format('%s -> %s', x.what, left(rows::text, 160))); END IF;
  END LOOP;
  IF (SELECT array_agg((e->>'nPMid')::int ORDER BY (e->>'nPMid')::int) FROM jsonb_array_elements(pg_temp.rolemodules(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nRoleid', jc))) e
       WHERE NOT (e->>'bValue')::boolean) IS DISTINCT FROM ARRAY[5, 10] THEN
    bad := concat_ws('; ', bad, 'Junior Counsel in c1 does not list exactly 5, 10 as denied');
  END IF;
  IF pg_temp.snap() <> before THEN bad := concat_ws('; ', bad, 'tables changed by a listing'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R22 %', bad; END IF;
  RAISE NOTICE 'PASS R22 et_pm_role_modules: another case''s / removed / unknown role -> Role not found, nothing written; default, own custom and no role list the 16 modules as before';

  -- R23 et_pm_update_modules refuses a role that is not valid in the case with Role not found and writes nothing (deny
  --     and allow); the case's own custom role, a default role and the user branch work as before (deny UL, allow it
  --     again: the holders' UserPermission follows, and the round trip restores every row)
  before := pg_temp.snap();
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES ('role of c2', c1, oc2), ('removed role', c1, rm1), ('unknown id', c1, nobody),
                                 ('role of c1 sent with c2', c2, jc)) v(what, cs, role)
                 CROSS JOIN (VALUES (false), (true)) b(val) LOOP
    rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', x.cs, 'nRoleid', x.role, 'nPMid', 7, 'bValue', x.val));
    IF rows IS DISTINCT FROM role_not_found THEN bad := concat_ws('; ', bad, format('%s bValue %s -> %s', x.what, x.val, rows)); END IF;
  END LOOP;
  IF pg_temp.snap() <> before THEN
    bad := concat_ws('; ', bad, format('tables changed (RolePermission UL rows of c2''s role in c1: %s, of jc in c2: %s)',
      (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c1 AND "nRoleid" = oc2), (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c2 AND "nRoleid" = jc)));
  END IF;
  FOR x IN SELECT * FROM (VALUES ('Junior Counsel', jc), ('Default User', du)) v(what, role) LOOP
    keep_rp := pg_temp.rp(c1, x.role);
    rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nRoleid', x.role, 'nPMid', 7, 'bValue', false));
    IF rows IS DISTINCT FROM updated OR pg_temp.rp(c1, x.role) IS DISTINCT FROM (SELECT array_agg(m ORDER BY m) FROM unnest(keep_rp || 7) m)
       OR NOT EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = c1 AND tr."nRoleid" = x.role)
       OR EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = c1 AND tr."nRoleid" = x.role AND NOT (7 = ANY (pg_temp.up_all(c1, tr."nUserid")))) THEN
      bad := concat_ws('; ', bad, format('%s deny UL: %s, RolePermission %s', x.what, rows, pg_temp.rp(c1, x.role)));
    END IF;
    rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nRoleid', x.role, 'nPMid', 7, 'bValue', true));
    IF rows IS DISTINCT FROM updated OR pg_temp.rp(c1, x.role) IS DISTINCT FROM keep_rp
       OR EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = c1 AND tr."nRoleid" = x.role AND 7 = ANY (pg_temp.up_all(c1, tr."nUserid"))) THEN
      bad := concat_ws('; ', bad, format('%s allow UL: %s, RolePermission %s', x.what, rows, pg_temp.rp(c1, x.role)));
    END IF;
  END LOOP;
  rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nRoleid', NULL::uuid, 'nUserid', u2, 'nPMid', 6, 'bValue', false));
  IF rows IS DISTINCT FROM updated OR NOT (6 = ANY (pg_temp.up_all(c1, u2))) THEN bad := concat_ws('; ', bad, format('user branch deny: %s %s', rows, pg_temp.up_all(c1, u2))); END IF;
  rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nRoleid', NULL::uuid, 'nUserid', u2, 'nPMid', 6, 'bValue', true));
  IF rows IS DISTINCT FROM updated OR 6 = ANY (pg_temp.up_all(c1, u2)) THEN bad := concat_ws('; ', bad, format('user branch allow: %s %s', rows, pg_temp.up_all(c1, u2))); END IF;
  IF pg_temp.snap() <> before THEN bad := concat_ws('; ', bad, 'the deny / allow round trips did not restore every row'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R23 %', bad; END IF;
  RAISE NOTICE 'PASS R23 et_pm_update_modules: another case''s / removed / unknown role -> Role not found, nothing written; own custom role, default role and user branch work as before';

  -- ---- fix round 1 ----
  INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "isAdmin")
  SELECT pg_temp.u(n), 'u' || n, 'test user', false FROM generate_series(19, 27) n;

  -- R24 (F1) coreapi sends nRoleid = body.nRoleid || the member's CURRENT role on every team move. A member whose rows
  --     ALL hold the role sent is treated exactly like "no nRoleid = keep": no lock, no validity check, no
  --     UserPermission write, role untouched, team updated. So a member holding a role that is no longer valid in the
  --     case (a legacy role without a CaseRole row, a removed custom role) can still be moved. Anything else is validated
  --     as before. u19 holds the legacy role lr, u20 the removed custom role rm1, u21 two rows (lr, Default User).
  INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES (lr, 'Legacy Role', 'A', NULL);
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid") VALUES
    (c1, tc1, u19, lr), (c1, tc1, u20, rm1), (c1, tc1, u21, lr), (c1, tc1, u21, du);
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
    SELECT m, 'U', c1, u19, now() FROM unnest(ARRAY[5, 16]) m
    UNION ALL SELECT m, 'R', c1, u20, now() FROM unnest(ARRAY[5, 8, 15, 16]) m
    UNION ALL SELECT m, 'R', c1, u21, now() FROM unnest(ARRAY[5, 8, 15]) m;
  IF public.et_role_valid_for_case(lr, c1) OR public.et_role_valid_for_case(rm1, c1) THEN
    RAISE EXCEPTION 'FAIL R24 setup: the legacy role and the removed role must not be valid in c1';
  END IF;

  -- R24a moved with nRoleid = their current (invalid) role: Success, team changed, role unchanged, the very same
  --      UserPermission rows; other members and the other case untouched
  keep1 := pg_temp.up_rows(c1, u19); keep2 := pg_temp.up_rows(c1, u20);
  others := pg_temp.case_md5(c1, ARRAY[u19, u20]); other_case := pg_temp.case_md5(c2);
  bad := NULL;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u19, 'nTeamid', tr1, 'nRoleid', lr));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u19) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tr1, 'r', lr))
     OR pg_temp.up_rows(c1, u19) <> keep1 THEN
    bad := concat_ws('; ', bad, format('legacy role (no CaseRole row) u19: reply %s, TeamRelation %s, UserPermission %s (expected Success, team %s, role %s, the same rows)',
      r, pg_temp.member(c1, u19), pg_temp.up_all(c1, u19), tr1, lr));
  END IF;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u20, 'nTeamid', tr1, 'nRoleid', rm1));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u20) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tr1, 'r', rm1))
     OR pg_temp.up_rows(c1, u20) <> keep2 THEN
    bad := concat_ws('; ', bad, format('removed custom role u20: reply %s, TeamRelation %s, UserPermission %s (expected Success, team %s, role %s, the same rows)',
      r, pg_temp.member(c1, u20), pg_temp.up_all(c1, u20), tr1, rm1));
  END IF;
  IF pg_temp.case_md5(c1, ARRAY[u19, u20]) <> others OR pg_temp.case_md5(c2) <> other_case THEN bad := concat_ws('; ', bad, 'another member or case changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R24a %', bad; END IF;
  RAISE NOTICE 'PASS R24a a member moved with nRoleid = their current role that is no longer valid (legacy role, removed custom role): moved, role and UserPermission rows unchanged';

  -- R24b the same members sent a DIFFERENT role that is not valid: Invalid role, nothing written
  before := pg_temp.snap();
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES ('u19 (legacy role) sent the removed role', u19, rm1), ('u19 (legacy role) sent a role of c2', u19, oc2),
                                 ('u20 (removed role) sent the legacy role', u20, lr), ('u20 (removed role) sent an unknown id', u20, nobody)) v(what, usr, role) LOOP
    r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', x.usr, 'nTeamid', tc1, 'nRoleid', x.role));
    IF r IS DISTINCT FROM invalid_role THEN bad := concat_ws('; ', bad, format('%s -> %s', x.what, r)); END IF;
  END LOOP;
  IF pg_temp.snap() <> before THEN bad := concat_ws('; ', bad, format('tables changed (u19 %s, u20 %s)', pg_temp.member(c1, u19), pg_temp.member(c1, u20))); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R24b %', bad; END IF;
  RAISE NOTICE 'PASS R24b a member sent a different role that is not valid: Invalid role, nothing written';

  -- R24c u21 has two rows holding different roles (legacy lr, Default User). Sent lr, which only one row holds: that is
  --      not "the same role on every row", so lr is validated and refused; nothing written
  before := pg_temp.snap();
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u21, 'nTeamid', tr1, 'nRoleid', lr));
  IF r IS DISTINCT FROM invalid_role OR pg_temp.snap() <> before THEN
    RAISE EXCEPTION 'FAIL R24c two rows (lr, Default User) sent lr: reply %, rows %, UserPermission % (expected Invalid role, nothing written)',
      r, pg_temp.member_set(c1, u21), pg_temp.up_all(c1, u21);
  END IF;
  RAISE NOTICE 'PASS R24c a member with two rows holding different roles sent the invalid role of one row: Invalid role, nothing written';

  -- R24d a member re-sent a VALID current role (Case Admin u1; R16b did the same with a custom role): moved, role and
  --      UserPermission rows untouched, as before
  keep := pg_temp.up_rows(c1, u1); others := pg_temp.case_md5(c1, ARRAY[u1]);
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES (1, tr1), (2, tc1)) v(n, team) LOOP
    r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u1, 'nTeamid', x.team, 'nRoleid', ca));
    IF r IS DISTINCT FROM success OR pg_temp.member(c1, u1) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', x.team, 'r', ca))
       OR pg_temp.up_rows(c1, u1) <> keep THEN
      bad := concat_ws('; ', bad, format('move %s: reply %s, TeamRelation %s, UserPermission %s', x.n, r, pg_temp.member(c1, u1), pg_temp.up_all(c1, u1)));
    END IF;
  END LOOP;
  IF pg_temp.case_md5(c1, ARRAY[u1]) <> others THEN bad := concat_ws('; ', bad, 'another member changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R24d %', bad; END IF;
  RAISE NOTICE 'PASS R24d a member re-sent a valid current role (Case Admin): moved and back, role and UserPermission rows untouched';

  -- R25 (F2) c2 has never been seeded (it holds RolePermission rows of its custom role oc2 only). From here on, the first
  --     role-level write in c2 seeds it (that is the point of R25a); nothing after R25 needs c2 unseeded.
  IF EXISTS (SELECT 1 FROM public."RolePermission" rp JOIN public."RoleMaster" m ON m."nRoleid" = rp."nRoleid"
              WHERE rp."nCaseid" = c2 AND m."nSrno" IS NOT NULL) OR pg_temp.rp(c2, oc2) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL R25 setup: c2 must hold RolePermission rows of its custom role only';
  END IF;

  -- R25b (run first, while c2 is still unseeded) et_pm_update_modules refused with Role not found writes nothing at all,
  --      not even the seeding of c2
  before := pg_temp.snap();
  bad := NULL;
  FOR x IN SELECT * FROM (VALUES ('role of c1', jc), ('removed role', rm1), ('legacy role', lr), ('unknown id', nobody)) v(what, role)
                 CROSS JOIN (VALUES (false), (true)) b(val) LOOP
    rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', c2, 'nRoleid', x.role, 'nPMid', 10, 'bValue', x.val));
    IF rows IS DISTINCT FROM role_not_found THEN bad := concat_ws('; ', bad, format('%s bValue %s -> %s', x.what, x.val, rows)); END IF;
  END LOOP;
  IF pg_temp.snap() <> before OR EXISTS (SELECT 1 FROM public."RolePermission" rp JOIN public."RoleMaster" m ON m."nRoleid" = rp."nRoleid"
                                          WHERE rp."nCaseid" = c2 AND m."nSrno" IS NOT NULL) THEN
    bad := concat_ws('; ', bad, format('tables changed (c2 RolePermission rows: %s)', (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c2)));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R25b %', bad; END IF;
  RAISE NOTICE 'PASS R25b et_pm_update_modules refused (Role not found) in a never-seeded case writes nothing, no seeding either';

  -- R25a never-seeded c2: et_pm_update_modules denies ED (10) to Default User (role branch). The case is first seeded
  --      for ALL default roles: Default User 5, 8, 10, 15; Witness its 14 (not "no denial"); Case Admin, Expert Witness
  --      and Presenter their defaults; the custom role's rows, the Witness holder's UserPermission and the other cases
  --      untouched; the Default User holders get 10 as before. Then new members of c2 get those denials: a Witness through
  --      teamsetup (witness team, no r) and through user_team_management, a Default User through user_team_management.
  keep := pg_temp.up_rows(c2, u6);
  SELECT md5(COALESCE(string_agg(q::text, '|' ORDER BY q."nRPid"), '')) INTO rp_out FROM public."RolePermission" q WHERE q."nCaseid" IS DISTINCT FROM c2;
  bad := NULL;
  rows := pg_temp.updatemodule(jsonb_build_object('nMasterid', u0, 'nCaseid', c2, 'nRoleid', du, 'nPMid', 10, 'bValue', false));
  IF rows IS DISTINCT FROM updated THEN bad := concat_ws('; ', bad, format('reply %s', rows)); END IF;
  IF pg_temp.rp(c2, ca) IS DISTINCT FROM ARRAY[5, 15] OR pg_temp.rp(c2, du) IS DISTINCT FROM ARRAY[5, 8, 10, 15]
     OR pg_temp.rp(c2, wi) IS DISTINCT FROM witness_set OR pg_temp.rp(c2, ew) IS DISTINCT FROM witness_set
     OR pg_temp.rp(c2, pr) IS DISTINCT FROM ARRAY[8, 15] THEN
    bad := concat_ws('; ', bad, format('c2 RolePermission: Case Admin %s, Default User %s, Witness %s, Expert Witness %s, Presenter %s (expected {5,15}, {5,8,10,15}, the 14, the 14, {8,15})',
      pg_temp.rp(c2, ca), pg_temp.rp(c2, du), pg_temp.rp(c2, wi), pg_temp.rp(c2, ew), pg_temp.rp(c2, pr)));
  END IF;
  IF pg_temp.denials(c2, du) IS DISTINCT FROM ARRAY[5, 8, 10, 15] OR pg_temp.denials(c2, wi) IS DISTINCT FROM witness_set THEN
    bad := concat_ws('; ', bad, format('et_role_denials in c2: Default User %s, Witness %s', pg_temp.denials(c2, du), pg_temp.denials(c2, wi)));
  END IF;
  IF pg_temp.rp(c2, oc2) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.up_rows(c2, u6) <> keep
     OR pg_temp.up_all(c2, u14) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN
    bad := concat_ws('; ', bad, format('custom role rows %s, Witness holder u6 %s, Default User holder u14 %s', pg_temp.rp(c2, oc2), pg_temp.up_all(c2, u6), pg_temp.up_all(c2, u14)));
  END IF;
  IF (SELECT md5(COALESCE(string_agg(q::text, '|' ORDER BY q."nRPid"), '')) FROM public."RolePermission" q WHERE q."nCaseid" IS DISTINCT FROM c2) <> rp_out THEN
    bad := concat_ws('; ', bad, 'RolePermission of another case changed');
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R25a deny ED to Default User in never-seeded c2: %', bad; END IF;
  others := pg_temp.case_md5(c2);
  r := pg_temp.teamsetup(c2, pg_temp.jusers(c2, jsonb_build_object(u22, jsonb_build_object('t', tw2))));
  IF pg_temp.member(c2, u22) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tw2, 'r', wi)) OR pg_temp.up_all(c2, u22) IS DISTINCT FROM witness_set THEN
    bad := concat_ws('; ', bad, format('teamsetup new Witness u22: TeamRelation %s UserPermission %s', pg_temp.member(c2, u22), pg_temp.up_all(c2, u22)));
  END IF;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c2, 'nUserid', u23, 'nTeamid', tw2, 'nRoleid', wi));
  IF r IS DISTINCT FROM success OR pg_temp.member(c2, u23) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tw2, 'r', wi))
     OR pg_temp.up_all(c2, u23) IS DISTINCT FROM witness_set THEN
    bad := concat_ws('; ', bad, format('utm new Witness u23: reply %s TeamRelation %s UserPermission %s', r, pg_temp.member(c2, u23), pg_temp.up_all(c2, u23)));
  END IF;
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c2, 'nUserid', u24, 'nTeamid', tc2));
  IF r IS DISTINCT FROM success OR pg_temp.member(c2, u24) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc2, 'r', du))
     OR pg_temp.up_all(c2, u24) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN
    bad := concat_ws('; ', bad, format('utm new Default User u24: reply %s TeamRelation %s UserPermission %s', r, pg_temp.member(c2, u24), pg_temp.up_all(c2, u24)));
  END IF;
  IF pg_temp.case_md5(c2, ARRAY[u22, u23, u24]) <> others THEN bad := concat_ws('; ', bad, 'an existing member of c2 changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R25a new members after the seeding: %', bad; END IF;
  RAISE NOTICE 'PASS R25a update_modules in a never-seeded case seeds all default roles first: Default User 5,8,10,15, Witness 14; new Witness (teamsetup, utm) and Default User members get them';

  -- R26 (F3) test gaps
  -- R26a teamsetup, a NEW user on the witness team (cFlag W) of c1 with r = c1's custom role jc: gets jc and its
  --      denials, not Witness (r comes before the witness-team default)
  jc_c1 := pg_temp.denials(c1, jc);
  IF jc_c1 IS DISTINCT FROM ARRAY[5, 10] OR (SELECT "cFlag" FROM public."TeamMaster" WHERE "nTeamid" = tw1) IS DISTINCT FROM 'W' THEN
    RAISE EXCEPTION 'FAIL R26a setup: jc in c1 %, team flag %', jc_c1, (SELECT "cFlag" FROM public."TeamMaster" WHERE "nTeamid" = tw1);
  END IF;
  others := pg_temp.case_md5(c1); other_case := pg_temp.case_md5(c2);
  r := pg_temp.teamsetup(c1, pg_temp.jusers(c1, jsonb_build_object(u25, jsonb_build_object('t', tw1, 'r', jc))));
  IF r IS DISTINCT FROM ts_reply OR pg_temp.member(c1, u25) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tw1, 'r', jc))
     OR pg_temp.up_all(c1, u25) IS DISTINCT FROM jc_c1
     OR pg_temp.case_md5(c1, ARRAY[u25]) <> others OR pg_temp.case_md5(c2) <> other_case THEN
    RAISE EXCEPTION 'FAIL R26a teamsetup new user on the witness team with r = jc: reply %, TeamRelation %, UserPermission % (expected role %, %)',
      r, pg_temp.member(c1, u25), pg_temp.up_all(c1, u25), jc, jc_c1;
  END IF;
  RAISE NOTICE 'PASS R26a teamsetup, new user on the witness team with a valid custom r: gets r and its denials 5,10, not Witness';

  -- R26b et_user_team_management adds a NEW member with a custom nRoleid: role stored, UserPermission = its c1 denials
  others := pg_temp.case_md5(c1);
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u26, 'nTeamid', tc1, 'nRoleid', jc));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u26) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tc1, 'r', jc))
     OR pg_temp.up_all(c1, u26) IS DISTINCT FROM jc_c1 OR pg_temp.case_md5(c1, ARRAY[u26]) <> others THEN
    RAISE EXCEPTION 'FAIL R26b utm new member with jc: reply %, TeamRelation %, UserPermission % (expected %)', r, pg_temp.member(c1, u26), pg_temp.up_all(c1, u26), jc_c1;
  END IF;
  RAISE NOTICE 'PASS R26b utm, new member with a custom nRoleid: role stored, UserPermission = its case denials 5,10';

  -- R26c a member whose role is NULL (left by the old body called without nRoleid) is given Default User: role stored,
  --      UserPermission REPLACED by Default User's c1 denials (pins the current behaviour: NULL -> a role is a change)
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid") VALUES (c1, tc1, u27, NULL);
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
    SELECT m, 'U', c1, u27, now() FROM unnest(ARRAY[1, 16]) m;
  IF pg_temp.denials(c1, du) IS DISTINCT FROM du_c1 THEN RAISE EXCEPTION 'FAIL R26c setup: Default User in c1 %', pg_temp.denials(c1, du); END IF;
  others := pg_temp.case_md5(c1, ARRAY[u27]);
  r := pg_temp.utm(jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', u27, 'nTeamid', tr1, 'nRoleid', du));
  IF r IS DISTINCT FROM success OR pg_temp.member(c1, u27) IS DISTINCT FROM jsonb_build_array(jsonb_build_object('t', tr1, 'r', du))
     OR pg_temp.up_all(c1, u27) IS DISTINCT FROM du_c1 OR pg_temp.case_md5(c1, ARRAY[u27]) <> others THEN
    RAISE EXCEPTION 'FAIL R26c NULL-role member given Default User: reply %, TeamRelation %, UserPermission % (expected %)', r, pg_temp.member(c1, u27), pg_temp.up_all(c1, u27), du_c1;
  END IF;
  RAISE NOTICE 'PASS R26c a member with a NULL role given Default User: role stored, UserPermission replaced by 5,8,10,15';
END $test$;

-- U1 the up script loaded a second time changes no row and no body, and keeps working
CREATE TEMP TABLE t_mid AS SELECT pg_temp.snap() AS s;
CREATE TEMP TABLE t_new_bodies AS
  SELECT p.proname::text AS fn, p.prosrc AS src FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN (SELECT fn FROM t_old_bodies);
\ir 2026-12-04b_role_team_independent.up.sql
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL U1 a second load changed a row'; END IF;
  IF (SELECT count(*) FROM t_new_bodies) <> 7 OR EXISTS (SELECT 1 FROM t_new_bodies n WHERE n.src IS DISTINCT FROM
        (SELECT p.prosrc FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = n.fn)) THEN
    RAISE EXCEPTION 'FAIL U1 a second load changed a body';
  END IF;
  IF pg_temp.casepermission('20000000-0000-4000-8000-000000000001', pg_temp.u(3))
     IS DISTINCT FROM jsonb_build_array(jsonb_build_object('msg', 1, 'nRoleid', (SELECT id FROM t_role WHERE k = 'jc'), 'nBaseRoleid', '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)) THEN
    RAISE EXCEPTION 'FAIL U1 et_pm_get_case_permission after a second load';
  END IF;
  RAISE NOTICE 'PASS U1 the up script loaded twice: no row and no body changed';
END $$;

-- G3 (Task 3c) the rollback over a body the up script did not write (one of the seven changed after the migration, as a
--    hand edit or a later migration would leave it). It must refuse and change nothing: every body kept (the changed
--    one too, and migration A's), no row changed. Once for each of the seven; each is put back afterwards.
\echo 'G3: loading the rollback seven times, each time over one changed function. Each load must be refused: the ERROR lines below are expected.'
CALL pg_temp.mark('G3a', 'public.et_admin_case_teamsetup(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3a', 'rollback over a changed et_admin_case_teamsetup: refused, every body kept (the changed one too), no row changed');
CALL pg_temp.mark('G3b', 'public.et_user_team_management(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3b', 'rollback over a changed et_user_team_management: refused, nothing changed');
CALL pg_temp.mark('G3c', 'public.et_pm_get_case_permission(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3c', 'rollback over a changed et_pm_get_case_permission: refused, nothing changed');
CALL pg_temp.mark('G3d', 'public.et_admin_case_assignedusers(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3d', 'rollback over a changed et_admin_case_assignedusers: refused, nothing changed');
CALL pg_temp.mark('G3e', 'public.et_admin_insertupdate_case(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3e', 'rollback over a changed et_admin_insertupdate_case: refused, nothing changed');
CALL pg_temp.mark('G3f', 'public.et_pm_role_modules(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3f', 'rollback over a changed et_pm_role_modules: refused, nothing changed');
CALL pg_temp.mark('G3g', 'public.et_pm_update_modules(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3g', 'rollback over a changed et_pm_update_modules: refused, nothing changed');
\echo 'G3: end of the expected ERROR lines.'

-- D1 the rollback changes no row and leaves migration A in place
\ir 2026-12-04b_role_team_independent.down.sql
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL D1 the rollback changed a row'; END IF;
  IF to_regclass('public."CaseRole"') IS NULL OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_base(uuid)') IS NULL OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_case_rolebuilder(json, refcursor)') IS NULL OR to_regprocedure('public.et_case_seed_default_roles(uuid)') IS NULL THEN
    RAISE EXCEPTION 'FAIL D1 the rollback removed an object of migration A';
  END IF;
  RAISE NOTICE 'PASS D1 rollback: no row changed; CaseRole and the migration A functions kept';
END $$;

-- D2 the seven previous bodies are back, character for character (carriage returns aside), one function each
DO $$
DECLARE bad text;
BEGIN
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN (SELECT fn FROM t_old_bodies)) <> 7 THEN
    RAISE EXCEPTION 'FAIL D2 an extra overload exists';
  END IF;
  SELECT string_agg(o.fn, ', ') INTO bad FROM t_old_bodies o
   WHERE o.src IS DISTINCT FROM (SELECT replace(p.prosrc, E'\r', '') FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = o.fn);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 not the previous body: %', bad; END IF;
  IF pg_temp.casepermission('20000000-0000-4000-8000-000000000001', pg_temp.u(3)) IS DISTINCT FROM '[{"msg": 1}]'::jsonb THEN
    RAISE EXCEPTION 'FAIL D2 et_pm_get_case_permission does not answer as before';
  END IF;
  RAISE NOTICE 'PASS D2 rollback: the seven functions are the sp-audit bodies again (exact text)';
END $$;

-- D3 the up script loaded again after the rollback gives the same bodies as the first load
\ir 2026-12-04b_role_team_independent.up.sql
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_new_bodies n WHERE n.src IS DISTINCT FROM
        (SELECT p.prosrc FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = n.fn)) THEN
    RAISE EXCEPTION 'FAIL D3 the bodies after up / down / up differ from the first load';
  END IF;
  IF pg_temp.snap() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL D3 a row changed'; END IF;
  RAISE NOTICE 'PASS D3 up after the rollback: the same bodies as the first load, no row changed';
END $$;
\echo ALL ROLE / TEAM CHECKS PASSED
