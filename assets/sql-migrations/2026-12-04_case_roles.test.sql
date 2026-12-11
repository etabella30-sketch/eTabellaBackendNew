-- 2026-12-04_case_roles.test.sql
--
-- Scratch-database test of 2026-12-04_case_roles.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small tables the functions read and write (column names and types as in the production schema
--     dump; only the columns the functions touch, plus the keys), the five default roles, the 16 modules and their
--     default denials (spec section 2). It loads the CURRENT bodies of et_rolelist, et_pm_rolepermission and
--     et_pm_reset_permission from sp-audit, so the up script replaces real functions (same names, parameter names and
--     return types) and the rollback can be compared with them. G1a-G1c load the up script over a changed body of each
--     of the three, G2 with one of them missing (all must be refused and create nothing, ERROR lines expected). Then
--     it loads the up script, runs R01-R11 (and the extra checks marked with a letter) and R30a-R30f (fix round 1: a
--     case is seeded for all default roles at once, under the per-case advisory lock),
--     loads the up script a second time (U1), applies 2026-12-04b on top (its seven sp-audit bodies, then its up
--     script), loads the up script again with B applied (AB1, accepted, nothing changes), runs the rollback with B
--     applied (AB2, must be refused, ERROR lines expected), rolls B back, runs the rollback while a scratch function
--     calls PUBLIC.ET_ROLE_BASE in upper case (AB2u, must be refused, ERROR lines expected), and runs the rollback: without
--     etabella.drop_case_roles (D1, must be refused, ERROR lines expected), with it over a changed body of each of the
--     three (G3a-G3c) and over a missing one (G4) (all must be refused, ERROR lines expected), then with it (D2).
--   * Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-04_case_roles.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'case roles test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'case roles test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump 2026-10-02), cut down to what the functions touch plus the keys.
CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
  "cFname" character varying(150), "cLname" character varying(150), "cProfile" character varying(60),
  "cStatus" character varying(1) DEFAULT 'A'::character varying, "isAdmin" boolean DEFAULT false);
CREATE TABLE public."CaseMaster" (
  "nCaseid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cCasename" character varying(250));
CREATE TABLE public."TeamMaster" (
  "nTeamid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid,
  "cTeamname" character varying(250), "cFlag" character varying(1));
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

-- u1 Case Admin in c1 and Witness in c2 (c2 row stored first); u2, u5, u6 Default User in c1; u6 and u7 Default User
-- in c2; u3 no membership; u4 a global admin with no membership.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "isAdmin") VALUES
  ('10000000-0000-4000-8000-000000000001', 'u1', 'case admin c1', false),
  ('10000000-0000-4000-8000-000000000002', 'u2', 'member c1', false),
  ('10000000-0000-4000-8000-000000000003', 'u3', 'no case', false),
  ('10000000-0000-4000-8000-000000000004', 'u4', 'super admin', true),
  ('10000000-0000-4000-8000-000000000005', 'u5', 'member c1', false),
  ('10000000-0000-4000-8000-000000000006', 'u6', 'member c1 c2', false),
  ('10000000-0000-4000-8000-000000000007', 'u7', 'member c2', false);
-- c1 and c3 were seeded at creation (RolePermission rows of the five defaults); c2 was never seeded.
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename") VALUES
  ('20000000-0000-4000-8000-000000000001', 'c1 seeded'),
  ('20000000-0000-4000-8000-000000000002', 'c2 not seeded'),
  ('20000000-0000-4000-8000-000000000003', 'c3 seeded, Default User also denied ED');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag") VALUES
  ('30000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000002', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000002', 'Witnesses', 'W');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid") VALUES
  ('20000000-0000-4000-8000-000000000002', '30000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'b1316999-8cc8-44e1-973c-04febcdc782b'),
  ('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '8632ee5c-e854-411c-b83d-c21656ad39ac'),
  ('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000002', 'acbac68b-0921-457d-8a6a-543197cfa312'),
  ('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000005', 'acbac68b-0921-457d-8a6a-543197cfa312'),
  ('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000006', 'acbac68b-0921-457d-8a6a-543197cfa312'),
  ('20000000-0000-4000-8000-000000000002', '30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000006', 'acbac68b-0921-457d-8a6a-543197cfa312'),
  ('20000000-0000-4000-8000-000000000002', '30000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000007', 'acbac68b-0921-457d-8a6a-543197cfa312');
-- Case seeding as et_admin_insertupdate_case does it, for c1 and c3; c3's Default User is also denied ED (10).
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
SELECT pd."nPMid", 'R', c.id, pd."nRoleid", now()
  FROM public."PermissionDefault" pd
  CROSS JOIN (VALUES ('20000000-0000-4000-8000-000000000001'::uuid), ('20000000-0000-4000-8000-000000000003'::uuid)) c(id)
 WHERE pd."bStatus" = false;
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
  VALUES (10, 'R', '20000000-0000-4000-8000-000000000003', 'acbac68b-0921-457d-8a6a-543197cfa312', now());
-- Each member's own denials, from their role's defaults.
INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
SELECT pd."nPMid", 'R', tr."nCaseid", tr."nUserid", now()
  FROM public."TeamRelation" tr JOIN public."PermissionDefault" pd ON pd."nRoleid" = tr."nRoleid" AND pd."bStatus" = false;

-- R11 baseline: the default roles and PermissionDefault before the up script.
CREATE TEMP TABLE t_before AS SELECT
  (SELECT count(*) FROM public."RoleMaster" WHERE "nSrno" IS NOT NULL) AS roles_n,
  (SELECT md5(string_agg(r::text, '|' ORDER BY r."nRoleid")) FROM public."RoleMaster" r WHERE r."nSrno" IS NOT NULL) AS roles_md5,
  (SELECT count(*) FROM public."PermissionDefault") AS pd_n,
  (SELECT md5(string_agg(p::text, '|' ORDER BY p."nRoleid", p."nPMid")) FROM public."PermissionDefault" p) AS pd_md5;

-- The current bodies of the three functions the up script replaces (sp-audit = production as dumped).
\ir ../../sp-audit/sp/public/et_rolelist.sql
\ir ../../sp-audit/sp/public/et_pm_rolepermission.sql
\ir ../../sp-audit/sp/public/et_pm_reset_permission.sql
CREATE TEMP TABLE t_old_bodies AS
  SELECT p.proname::text AS fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS h
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('et_rolelist', 'et_pm_rolepermission', 'et_pm_reset_permission');
DO $$ BEGIN
  IF (SELECT count(*) FROM t_old_bodies) <> 3 THEN RAISE EXCEPTION 'setup: the three current bodies were not loaded'; END IF;
END $$;

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 23) = 'etabella_scratch_roles_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;

-- Guard helpers (Task 3c: the up and down scripts check the live bodies before they change anything). The functions
-- whose text they watch: A = the three this migration replaces, N = the five it creates, B = the seven that
-- 2026-12-04b_role_team_independent replaces.
CREATE TEMP TABLE t_sigs (k text NOT NULL, n int NOT NULL, sig text NOT NULL);
INSERT INTO t_sigs VALUES
  ('A', 1, 'public.et_rolelist(json, refcursor)'), ('A', 2, 'public.et_pm_rolepermission(json, refcursor, refcursor)'),
  ('A', 3, 'public.et_pm_reset_permission(json, refcursor)'),
  ('N', 1, 'public.et_role_valid_for_case(uuid, uuid)'), ('N', 2, 'public.et_role_base(uuid)'),
  ('N', 3, 'public.et_role_denials(uuid, uuid)'), ('N', 4, 'public.et_case_seed_default_roles(uuid)'),
  ('N', 5, 'public.et_case_rolebuilder(json, refcursor)'),
  ('B', 1, 'public.et_admin_case_teamsetup(json, refcursor)'), ('B', 2, 'public.et_user_team_management(json, refcursor)'),
  ('B', 3, 'public.et_pm_get_case_permission(json, refcursor)'), ('B', 4, 'public.et_admin_case_assignedusers(json, refcursor)'),
  ('B', 5, 'public.et_admin_insertupdate_case(json, refcursor)'), ('B', 6, 'public.et_pm_role_modules(json, refcursor)'),
  ('B', 7, 'public.et_pm_update_modules(json, refcursor)');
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
-- The objects the up script creates that exist now (for messages).
CREATE FUNCTION pg_temp.new_objects() RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws(', ', CASE WHEN to_regclass('public."CaseRole"') IS NOT NULL THEN 'table CaseRole' END,
                         CASE WHEN to_regclass('public."CaseRole_nCaseid_idx"') IS NOT NULL THEN 'index CaseRole_nCaseid_idx' END,
                         (SELECT string_agg(s.sig, ', ' ORDER BY s.n) FROM t_sigs s WHERE s.k = 'N' AND to_regprocedure(s.sig) IS NOT NULL)) $$;
-- Everything the two scripts could change: the exact text of every function above (null = missing), the "CaseRole"
-- rows (null = no table) and its index.
CREATE FUNCTION pg_temp.state() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cr text;
BEGIN
  IF to_regclass('public."CaseRole"') IS NOT NULL THEN
    EXECUTE 'SELECT md5(COALESCE(string_agg(t::text, ''|'' ORDER BY t."nRoleid"), '''')) FROM public."CaseRole" t' INTO cr;
  END IF;
  RETURN jsonb_build_object('bodies', (SELECT jsonb_object_agg(s.sig, pg_temp.src(s.sig)) FROM t_sigs s),
                            'CaseRole rows', cr, 'index', to_regclass('public."CaseRole_nCaseid_idx"') IS NOT NULL);
END $$;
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
      UNION ALL SELECT 'CaseRole rows' WHERE s.st->'CaseRole rows' IS DISTINCT FROM st->'CaseRole rows'
      UNION ALL SELECT 'index' WHERE s.st->'index' IS DISTINCT FROM st->'index') x;
    RAISE EXCEPTION 'FAIL % the script was not refused, or changed something: % (objects of the up script now: %)',
      p_label, bad, COALESCE(NULLIF(pg_temp.new_objects(), ''), 'none');
  END IF;
  IF s.sig IS NOT NULL THEN PERFORM pg_temp.set_body(s.sig, s.was); END IF;
  RAISE NOTICE 'PASS % %', p_label, p_pass;
END $$;

-- G1 (Task 3c) one of the three functions the up script replaces is neither its sp-audit body nor this script's own
--    (here: its text with a comment line added, as a hand edit or a later migration would leave it). The up script must
--    refuse before it creates anything: no "CaseRole", no index, none of the five new functions, every body as it was
--    (the changed one too). Once for each of the three; each changed body is put back afterwards.
\echo 'G1: loading the up script three times, each time over one changed function. Each load must be refused: the ERROR lines below are expected.'
CALL pg_temp.mark('G1a', 'public.et_rolelist(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1a', 'up over a changed et_rolelist: refused, nothing created, every body kept (the changed one too)');
CALL pg_temp.mark('G1b', 'public.et_pm_rolepermission(json, refcursor, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1b', 'up over a changed et_pm_rolepermission: refused, nothing created, every body kept');
CALL pg_temp.mark('G1c', 'public.et_pm_reset_permission(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1c', 'up over a changed et_pm_reset_permission: refused, nothing created, every body kept');
\echo 'G1: end of the expected ERROR lines.'

-- G2 (Task 3c) a function the up script replaces does not exist (here: et_rolelist renamed aside for the check, then
--    renamed back; nothing is dropped). The up script must refuse and create nothing, also not et_rolelist.
ALTER FUNCTION public.et_rolelist(json, refcursor) RENAME TO et_rolelist_g2;
CALL pg_temp.mark('G2');
\echo 'G2: loading the up script with no et_rolelist(json, refcursor). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'up with no et_rolelist(json, refcursor): refused, nothing created (et_rolelist neither)');
ALTER FUNCTION public.et_rolelist_g2(json, refcursor) RENAME TO et_rolelist;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_old_bodies o
              WHERE o.h IS DISTINCT FROM (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                                           WHERE p.pronamespace = 'public'::regnamespace AND p.proname = o.fn))
     OR pg_temp.new_objects() <> '' THEN
    RAISE EXCEPTION 'setup: after G1 / G2 the three sp-audit bodies are not back, or an object of the up script exists (%)', pg_temp.new_objects();
  END IF;
END $$;

\ir 2026-12-04_case_roles.up.sql

-- Helpers. Every helper reads a cursor to the end and closes it.
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur;
  RETURN out;
END $$;
-- et_rolelist: all rows, in cursor order.
CREATE FUNCTION pg_temp.rolelist(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM * FROM public.et_rolelist(body::json, 'rt_rolelist');
  RETURN pg_temp.fetch_all('rt_rolelist');
END $$;
-- et_pm_rolepermission: {"ref1": [...], "ref2": [...]}.
CREATE FUNCTION pg_temp.rolepermission(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a jsonb;
BEGIN
  PERFORM * FROM public.et_pm_rolepermission(body::json, 'rt_rp1', 'rt_rp2');
  a := pg_temp.fetch_all('rt_rp1');
  RETURN jsonb_build_object('ref1', a, 'ref2', pg_temp.fetch_all('rt_rp2'));
END $$;
-- et_case_rolebuilder: its one row.
CREATE FUNCTION pg_temp.rb(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE rows jsonb;
BEGIN
  PERFORM public.et_case_rolebuilder(body::json, 'rt_rb');
  rows := pg_temp.fetch_all('rt_rb');
  IF jsonb_array_length(rows) <> 1 THEN RAISE EXCEPTION 'FAIL et_case_rolebuilder returned % rows: %', jsonb_array_length(rows), rows; END IF;
  IF NOT (rows->0 ?& ARRAY['msg', 'value', 'nRoleid', 'nUsers']) OR (SELECT count(*) FROM jsonb_object_keys(rows->0)) <> 4 THEN
    RAISE EXCEPTION 'FAIL et_case_rolebuilder row is not {msg, value, nRoleid, nUsers}: %', rows->0;
  END IF;
  RETURN rows->0;
END $$;
CREATE FUNCTION pg_temp.refused(label text, body jsonb, want text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.rb(body);
BEGIN
  IF (r->>'msg')::int IS DISTINCT FROM -1 OR r->>'value' IS DISTINCT FROM want THEN
    RAISE EXCEPTION 'FAIL % % -> % (expected msg -1, value "%")', label, body, r, want;
  END IF;
  RETURN r;
END $$;
CREATE FUNCTION pg_temp.ok(label text, body jsonb, want text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.rb(body);
BEGIN
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM want OR r->>'nRoleid' IS NULL THEN
    RAISE EXCEPTION 'FAIL % % -> % (expected msg 1, value "%")', label, body, r, want;
  END IF;
  RETURN (r->>'nRoleid')::uuid;
END $$;
-- et_pm_reset_permission: its one row.
CREATE FUNCTION pg_temp.reset(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM * FROM public.et_pm_reset_permission(body::json, 'rt_reset');
  RETURN pg_temp.fetch_all('rt_reset')->0;
END $$;
CREATE FUNCTION pg_temp.ids(rows jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(e->>'nRoleid' ORDER BY o), '{}') FROM jsonb_array_elements(rows) WITH ORDINALITY x(e, o) $$;
CREATE FUNCTION pg_temp.denials(p_case uuid, p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(d."nPMid" ORDER BY d."nPMid"), '{}') FROM public.et_role_denials(p_case, p_role) d $$;
-- RolePermission rows of a role in a case, every row (a duplicate shows).
CREATE FUNCTION pg_temp.rp(p_case uuid, p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x."nPMid" ORDER BY x."nPMid"), '{}') FROM public."RolePermission" x
   WHERE x."nCaseid" = p_case AND x."nRoleid" = p_role $$;
-- UserPermission of a user in a case, as a set.
CREATE FUNCTION pg_temp.up(p_case uuid, p_user uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(DISTINCT x."nPMid" ORDER BY x."nPMid"), '{}') FROM public."UserPermission" x
   WHERE x."nCaseid" = p_case AND x."nUserid" = p_user $$;
-- UserPermission of a user in a case, every row (a duplicate shows).
CREATE FUNCTION pg_temp.up_all(p_case uuid, p_user uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x."nPMid" ORDER BY x."nPMid"), '{}') FROM public."UserPermission" x
   WHERE x."nCaseid" = p_case AND x."nUserid" = p_user $$;
-- Every row the functions may write, as one hash.
CREATE FUNCTION pg_temp.snap() RETURNS text LANGUAGE sql AS $$
  SELECT md5(
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRoleid") FROM public."RoleMaster" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRoleid") FROM public."CaseRole" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nRPid") FROM public."RolePermission" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nUPid") FROM public."UserPermission" t), '') || '#' ||
    COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nTRid") FROM public."TeamRelation" t), '')) $$;
-- RolePermission rows of the DEFAULT roles in a case as 'role:module', every row (a duplicate shows).
CREATE FUNCTION pg_temp.default_rows(p_case uuid) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(x."nRoleid"::text || ':' || x."nPMid", ',' ORDER BY x."nRoleid", x."nPMid"), '')
    FROM public."RolePermission" x JOIN public."RoleMaster" m ON m."nRoleid" = x."nRoleid"
   WHERE x."nCaseid" = p_case AND m."nSrno" IS NOT NULL $$;
-- Every RolePermission row of a case (or, with p_outside, of every OTHER case), as one hash.
CREATE FUNCTION pg_temp.rp_md5(p_case uuid, p_outside boolean DEFAULT false) RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x."nRPid"), '')) FROM public."RolePermission" x
   WHERE CASE WHEN p_outside THEN x."nCaseid" IS DISTINCT FROM p_case ELSE x."nCaseid" = p_case END $$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b'; ew uuid := 'e286a210-e979-4491-a537-c8021976f657';
  pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  u1 uuid := '10000000-0000-4000-8000-000000000001'; u2 uuid := '10000000-0000-4000-8000-000000000002';
  u3 uuid := '10000000-0000-4000-8000-000000000003'; u4 uuid := '10000000-0000-4000-8000-000000000004';
  u5 uuid := '10000000-0000-4000-8000-000000000005'; u6 uuid := '10000000-0000-4000-8000-000000000006';
  u7 uuid := '10000000-0000-4000-8000-000000000007';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  nobody uuid := '90000000-0000-4000-8000-000000000099';
  witness_set int[] := ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15];
  defaults text[];
  a1 jsonb; a3 jsonb; r jsonb; rows jsonb; out jsonb; x jsonb; before text; ids text[]; expected text[]; keep int[]; keep2 int[];
  bad text; wp_now int[]; rp_wp int[]; rp_du int[];
  jc uuid; c3jc uuid; c3pl uuid; c3long uuid; jc2 uuid; sc uuid; op uuid; opc uuid; jcn uuid; wp uuid;
  -- R30 (fix round 1)
  c4 uuid := '20000000-0000-4000-8000-000000000004'; c5 uuid := '20000000-0000-4000-8000-000000000005';
  c6 uuid := '20000000-0000-4000-8000-000000000006';
  pd_text text; h text; n_rows int; cr5 uuid; lock_key bigint;
BEGIN
  defaults := ARRAY[ca, du, wi, ew, pr]::text[];
  a1 := jsonb_build_object('nMasterid', u4, 'nCaseid', c1);
  a3 := jsonb_build_object('nMasterid', u4, 'nCaseid', c3);

  -- R01 et_rolelist without nCaseid: exactly the five defaults (nSrno order), legacy keys plus bCustom and nBaseRoleid
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u3)), (jsonb_build_object('nMasterid', u4)), ('{}'::jsonb),
                                 (jsonb_build_object('nMasterid', u2, 'nCaseid', ''))) t(v) LOOP
    rows := pg_temp.rolelist(x);
    IF pg_temp.ids(rows) IS DISTINCT FROM defaults THEN RAISE EXCEPTION 'FAIL R01 % -> %', x, rows; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e
                WHERE NOT (e ?& ARRAY['nRoleid', 'cRole', 'cRStatus', 'bCustom', 'nBaseRoleid'])
                   OR (e->>'bCustom')::boolean IS DISTINCT FROM false OR e->'nBaseRoleid' IS DISTINCT FROM 'null'::jsonb) THEN
      RAISE EXCEPTION 'FAIL R01 row shape %', rows;
    END IF;
  END LOOP;
  IF rows->0->>'cRole' IS DISTINCT FROM 'Case Admin' OR rows->0->>'cRStatus' IS DISTINCT FROM 'A' THEN RAISE EXCEPTION 'FAIL R01 first row %', rows->0; END IF;
  RAISE NOTICE 'PASS R01 et_rolelist without nCaseid: the 5 defaults in nSrno order, keys nRoleid/cRole/cRStatus/bCustom/nBaseRoleid';

  -- R02 create in c1 copying Default User: msg 1, its c1 denials are exactly 5, 8, 15, base = Default User
  r := pg_temp.rb(a1 || jsonb_build_object('permission', 'N', 'cRole', '  Junior Counsel  ', 'nCopyRoleid', du));
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM 'Created' OR r->>'nRoleid' IS NULL
     OR (r->>'nUsers')::int IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FAIL R02 %', r; END IF;
  jc := (r->>'nRoleid')::uuid;
  IF pg_temp.rp(c1, jc) IS DISTINCT FROM ARRAY[5, 8, 15] THEN RAISE EXCEPTION 'FAIL R02 RolePermission %', pg_temp.rp(c1, jc); END IF;
  IF (SELECT count(*) FROM public."RolePermission" WHERE "nRoleid" = jc) <> 3 THEN RAISE EXCEPTION 'FAIL R02 rows outside c1'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = jc AND cr."nCaseid" = c1 AND cr."nBaseRoleid" = du
                    AND cr."nCreateid" = u4 AND cr."dCreateDt" IS NOT NULL) THEN RAISE EXCEPTION 'FAIL R02 CaseRole row'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" m WHERE m."nRoleid" = jc AND m."cRole" = 'Junior Counsel' AND m."cRStatus" = 'A'
                    AND m."nSrno" IS NULL AND m."ZnRoleid" IS NULL) THEN RAISE EXCEPTION 'FAIL R02 RoleMaster row'; END IF;
  IF to_regclass('public."CaseRole_nCaseid_idx"') IS NULL THEN RAISE EXCEPTION 'FAIL R02 index CaseRole_nCaseid_idx missing'; END IF;
  RAISE NOTICE 'PASS R02 created in c1 from Default User: name trimmed, nSrno NULL, RolePermission 5,8,15, base Default User';

  -- R02b the helpers: denials of a default role come from the case once the case was seeded, else from the defaults;
  --      a custom role has its own rows only; base and validity
  IF pg_temp.denials(c1, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c3, du) IS DISTINCT FROM ARRAY[5, 8, 10, 15]
     OR pg_temp.denials(c2, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c2, wi) IS DISTINCT FROM witness_set
     OR pg_temp.denials(c1, jc) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c2, jc) IS DISTINCT FROM '{}'::int[] THEN
    RAISE EXCEPTION 'FAIL R02b et_role_denials c1/du % c3/du % c2/du % c2/wi % c1/jc % c2/jc %', pg_temp.denials(c1, du), pg_temp.denials(c3, du),
      pg_temp.denials(c2, du), pg_temp.denials(c2, wi), pg_temp.denials(c1, jc), pg_temp.denials(c2, jc);
  END IF;
  IF public.et_role_base(du) IS DISTINCT FROM du OR public.et_role_base(jc) IS DISTINCT FROM du OR public.et_role_base(NULL) IS NOT NULL
     OR public.et_role_base(nobody) IS DISTINCT FROM nobody THEN RAISE EXCEPTION 'FAIL R02b et_role_base'; END IF;
  IF public.et_role_valid_for_case(du, c2) IS NOT TRUE OR public.et_role_valid_for_case(ca, c3) IS NOT TRUE
     OR public.et_role_valid_for_case(jc, c1) IS NOT TRUE OR public.et_role_valid_for_case(NULL, c1) IS NOT FALSE
     OR public.et_role_valid_for_case(nobody, c1) IS NOT FALSE OR public.et_role_valid_for_case(jc, NULL) IS NOT FALSE THEN
    RAISE EXCEPTION 'FAIL R02b et_role_valid_for_case';
  END IF;
  RAISE NOTICE 'PASS R02b et_role_denials / et_role_base / et_role_valid_for_case';

  -- R02c a copy of a default role takes the case's version of it (c3: Default User also denied ED)
  c3jc := pg_temp.ok('R02c', a3 || jsonb_build_object('permission', 'N', 'cRole', 'Junior Counsel', 'nCopyRoleid', du), 'Created');
  IF pg_temp.rp(c3, c3jc) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN RAISE EXCEPTION 'FAIL R02c %', pg_temp.rp(c3, c3jc); END IF;
  RAISE NOTICE 'PASS R02c copy of Default User in c3 takes c3''s denials 5,8,10,15';

  -- R03 every refusal of the table, with the exact value; nothing is written
  c3pl := pg_temp.ok('R03 setup', a3 || jsonb_build_object('permission', 'N', 'cRole', 'Paralegal', 'nCopyRoleid', wi), 'Created');
  before := pg_temp.snap();
  PERFORM pg_temp.refused('R03 N blank', a1 || jsonb_build_object('permission', 'N', 'cRole', '   ', 'nCopyRoleid', du), 'Name required');
  PERFORM pg_temp.refused('R03 N no name', a1 || jsonb_build_object('permission', 'N', 'nCopyRoleid', du), 'Name required');
  PERFORM pg_temp.refused('R03 N null name', a1 || jsonb_build_object('permission', 'N', 'cRole', NULL, 'nCopyRoleid', du), 'Name required');
  PERFORM pg_temp.refused('R03 N whitespace', a1 || jsonb_build_object('permission', 'N', 'cRole', E'\t \n', 'nCopyRoleid', du), 'Name required');
  PERFORM pg_temp.refused('R03 N 51', a1 || jsonb_build_object('permission', 'N', 'cRole', repeat('x', 51), 'nCopyRoleid', du), 'Name too long');
  PERFORM pg_temp.refused('R03 N 51 padded', a1 || jsonb_build_object('permission', 'N', 'cRole', '  ' || repeat('x', 51) || '  ', 'nCopyRoleid', du), 'Name too long');
  PERFORM pg_temp.refused('R03 E 51', a1 || jsonb_build_object('permission', 'E', 'nRoleid', jc, 'cRole', repeat('x', 51)), 'Name too long');
  PERFORM pg_temp.refused('R03 E blank', a1 || jsonb_build_object('permission', 'E', 'nRoleid', jc, 'cRole', ' '), 'Name required');
  PERFORM pg_temp.refused('R03 N custom name', a1 || jsonb_build_object('permission', 'N', 'cRole', 'JUNIOR COUNSEL', 'nCopyRoleid', du), 'Name already used');
  PERFORM pg_temp.refused('R03 N default name', a1 || jsonb_build_object('permission', 'N', 'cRole', ' witness ', 'nCopyRoleid', du), 'Name already used');
  PERFORM pg_temp.refused('R03 E custom name', a3 || jsonb_build_object('permission', 'E', 'nRoleid', c3pl, 'cRole', 'junior counsel'), 'Name already used');
  PERFORM pg_temp.refused('R03 E default name', a3 || jsonb_build_object('permission', 'E', 'nRoleid', c3pl, 'cRole', 'Presenter'), 'Name already used');
  PERFORM pg_temp.refused('R03 N unknown source', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', nobody), 'Copy source not found');
  PERFORM pg_temp.refused('R03 N no source', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Fresh Name'), 'Copy source not found');
  PERFORM pg_temp.refused('R03 N source of another case', jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', jc), 'Copy source not found');
  PERFORM pg_temp.refused('R03 E default', a1 || jsonb_build_object('permission', 'E', 'nRoleid', du, 'cRole', 'Fresh Name'), 'Default role cannot be changed');
  PERFORM pg_temp.refused('R03 D default', a1 || jsonb_build_object('permission', 'D', 'nRoleid', ca), 'Default role cannot be changed');
  PERFORM pg_temp.refused('R03 D default c2', jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'permission', 'D', 'nRoleid', pr), 'Default role cannot be changed');
  PERFORM pg_temp.refused('R03 E unknown', a1 || jsonb_build_object('permission', 'E', 'nRoleid', nobody, 'cRole', 'Fresh Name'), 'Role not found');
  PERFORM pg_temp.refused('R03 D no role', a1 || jsonb_build_object('permission', 'D'), 'Role not found');
  PERFORM pg_temp.refused('R03 E other case', jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'permission', 'E', 'nRoleid', jc, 'cRole', 'Fresh Name'), 'Role not found');
  PERFORM pg_temp.refused('R03 D other case', jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'permission', 'D', 'nRoleid', jc), 'Role not found');
  PERFORM pg_temp.refused('R03 D c3 role via c1', a1 || jsonb_build_object('permission', 'D', 'nRoleid', c3jc), 'Role not found');
  -- (Role has users is checked in R08.)
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL R03 a refusal wrote'; END IF;
  RAISE NOTICE 'PASS R03 23 refusals with the exact value (Name required / too long / already used, Copy source not found, Default role cannot be changed, Role not found); nothing written';

  -- R03b input that is not a request: refused as Invalid request, nothing written
  PERFORM pg_temp.refused('R03b permission X', a1 || jsonb_build_object('permission', 'X', 'cRole', 'Fresh Name', 'nCopyRoleid', du), 'Invalid request');
  PERFORM pg_temp.refused('R03b permission n', a1 || jsonb_build_object('permission', 'n', 'cRole', 'Fresh Name', 'nCopyRoleid', du), 'Invalid request');
  PERFORM pg_temp.refused('R03b no permission', a1 || jsonb_build_object('cRole', 'Fresh Name', 'nCopyRoleid', du), 'Invalid request');
  PERFORM pg_temp.refused('R03b no case', jsonb_build_object('nMasterid', u4, 'permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', du), 'Invalid request');
  PERFORM pg_temp.refused('R03b unknown case', jsonb_build_object('nMasterid', u4, 'nCaseid', nobody, 'permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', du), 'Invalid request');
  PERFORM pg_temp.refused('R03b bad case id', jsonb_build_object('nMasterid', u4, 'nCaseid', 'abc', 'permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', du), 'Invalid request');
  PERFORM pg_temp.refused('R03b bad role id', a1 || jsonb_build_object('permission', 'E', 'nRoleid', 'abc', 'cRole', 'Fresh Name'), 'Invalid request');
  PERFORM pg_temp.refused('R03b bad source id', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', 'not-a-uuid'), 'Invalid request');
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL R03b a refusal wrote'; END IF;
  RAISE NOTICE 'PASS R03b 8 malformed requests refused as Invalid request; nothing written';

  -- R03c 50 characters after trimming is accepted, and stored trimmed
  c3long := pg_temp.ok('R03c', a3 || jsonb_build_object('permission', 'N', 'cRole', '  ' || repeat('n', 50) || '  ', 'nCopyRoleid', du), 'Created');
  IF (SELECT "cRole" FROM public."RoleMaster" WHERE "nRoleid" = c3long) IS DISTINCT FROM repeat('n', 50) THEN RAISE EXCEPTION 'FAIL R03c stored name'; END IF;
  RAISE NOTICE 'PASS R03c a 50-character name is accepted and stored trimmed';

  -- R04 et_rolelist with nCaseid = c1: 6 rows for a member and for a super admin; 5 for a non-member, for no caller,
  --     for a member of c1 asking about c3, and for c2 (no custom role yet)
  expected := defaults || ARRAY[jc::text];
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u2, 'nCaseid', c1)), (jsonb_build_object('nMasterid', u4, 'nCaseid', c1))) t(v) LOOP
    rows := pg_temp.rolelist(x);
    IF pg_temp.ids(rows) IS DISTINCT FROM expected THEN RAISE EXCEPTION 'FAIL R04 % -> %', x, rows; END IF;
  END LOOP;
  IF (rows->5->>'bCustom')::boolean IS NOT TRUE OR rows->5->>'nBaseRoleid' IS DISTINCT FROM du::text
     OR rows->5->>'cRole' IS DISTINCT FROM 'Junior Counsel' OR rows->5->>'cRStatus' IS DISTINCT FROM 'A' THEN
    RAISE EXCEPTION 'FAIL R04 custom row %', rows->5;
  END IF;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u3, 'nCaseid', c1)), (jsonb_build_object('nCaseid', c1)),
                                 (jsonb_build_object('nMasterid', u2, 'nCaseid', c3)),
                                 (jsonb_build_object('nMasterid', u7, 'nCaseid', c2)), (jsonb_build_object('nMasterid', u4, 'nCaseid', c2))) t(v) LOOP
    IF pg_temp.ids(pg_temp.rolelist(x)) IS DISTINCT FROM defaults THEN RAISE EXCEPTION 'FAIL R04 defaults only for %', x; END IF;
  END LOOP;
  RAISE NOTICE 'PASS R04 et_rolelist c1: 6 for a member and a super admin, 5 for a non-member / no caller / other case; c2: 5';

  -- R05 the same name in c2 is accepted; a role of c1 is not valid in c2
  jc2 := pg_temp.ok('R05', jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'permission', 'N', 'cRole', 'Junior Counsel', 'nCopyRoleid', du), 'Created');
  IF pg_temp.rp(c2, jc2) IS DISTINCT FROM ARRAY[5, 8, 15] THEN RAISE EXCEPTION 'FAIL R05 c2 copy %', pg_temp.rp(c2, jc2); END IF;
  IF public.et_role_valid_for_case(jc, c2) IS NOT FALSE OR public.et_role_valid_for_case(jc, c1) IS NOT TRUE
     OR public.et_role_valid_for_case(jc2, c1) IS NOT FALSE OR public.et_role_valid_for_case(jc2, c2) IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL R05 et_role_valid_for_case across cases';
  END IF;
  IF pg_temp.ids(pg_temp.rolelist(jsonb_build_object('nMasterid', u7, 'nCaseid', c2))) IS DISTINCT FROM defaults || ARRAY[jc2::text]
     OR pg_temp.ids(pg_temp.rolelist(jsonb_build_object('nMasterid', u2, 'nCaseid', c1))) IS DISTINCT FROM defaults || ARRAY[jc::text] THEN
    RAISE EXCEPTION 'FAIL R05 a case lists the other case''s role';
  END IF;
  RAISE NOTICE 'PASS R05 same name accepted in c2; et_role_valid_for_case(c1 role, c2) is false; each case lists only its own';

  -- R05b c2 now holds RolePermission rows, but only of a custom role: c2 still counts as never seeded, so its default
  --      roles keep their PermissionDefault denials (they are not opened up by a custom role's rows)
  IF pg_temp.denials(c2, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c2, wi) IS DISTINCT FROM witness_set THEN
    RAISE EXCEPTION 'FAIL R05b c2 defaults after a custom role: du % wi %', pg_temp.denials(c2, du), pg_temp.denials(c2, wi);
  END IF;
  RAISE NOTICE 'PASS R05b a custom role''s rows do not make an unseeded case look seeded';

  -- R01b et_rolelist without nCaseid, now that custom roles exist in several cases (c1, c2, c3): still exactly the five
  --      defaults, for a member of c1, a member of c2, a super admin, a non-member and no caller
  IF (SELECT count(DISTINCT cr."nCaseid") FROM public."CaseRole" cr JOIN public."RoleMaster" m ON m."nRoleid" = cr."nRoleid"
       WHERE m."cRStatus" = 'A') < 2 THEN
    RAISE EXCEPTION 'FAIL R01b setup: active custom roles exist in fewer than two cases';
  END IF;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u2)), (jsonb_build_object('nMasterid', u7)),
                                 (jsonb_build_object('nMasterid', u4)), (jsonb_build_object('nMasterid', u3)), ('{}'::jsonb)) t(v) LOOP
    IF pg_temp.ids(pg_temp.rolelist(x)) IS DISTINCT FROM defaults THEN
      RAISE EXCEPTION 'FAIL R01b % -> %', x, pg_temp.ids(pg_temp.rolelist(x));
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS R01b et_rolelist without nCaseid, with custom roles in % cases: the 5 defaults only (members, super admin, non-member, no caller)',
    (SELECT count(DISTINCT "nCaseid") FROM public."CaseRole");

  -- R01c et_rolelist with an nCaseid that is not a uuid (a legacy caller's "undefined", "", "22" or 22) treats it as
  --      absent: the five defaults, no error, for a member of c1 and for a super admin
  bad := NULL;
  FOR x IN SELECT jsonb_build_object('nMasterid', m, 'nCaseid', v)
             FROM unnest(ARRAY[u2, u4]) m
            CROSS JOIN (VALUES ('"undefined"'::jsonb), ('""'::jsonb), ('"22"'::jsonb), ('22'::jsonb)) t(v) LOOP
    BEGIN
      ids := pg_temp.ids(pg_temp.rolelist(x));
      IF ids IS DISTINCT FROM defaults THEN bad := concat_ws('; ', bad, format('%s -> %s', x, ids)); END IF;
    EXCEPTION WHEN OTHERS THEN
      bad := concat_ws('; ', bad, format('%s -> ERROR %s', x, SQLERRM));
    END;
  END LOOP;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R01c %', bad; END IF;
  RAISE NOTICE 'PASS R01c et_rolelist with nCaseid "undefined" / "" / "22" / 22: the 5 defaults, no error';

  -- R06 copy from a custom role: base = the source's base; denials = the source's current denials in the case
  DELETE FROM public."RolePermission" WHERE "nCaseid" = c1 AND "nRoleid" = jc AND "nPMid" = 8;      -- UM allowed
  INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "dModifydt") VALUES (c1, 10, jc, now());  -- ED denied
  sc := pg_temp.ok('R06', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Senior Counsel', 'nCopyRoleid', jc), 'Created');
  IF (SELECT "nBaseRoleid" FROM public."CaseRole" WHERE "nRoleid" = sc) IS DISTINCT FROM du THEN RAISE EXCEPTION 'FAIL R06 base'; END IF;
  IF pg_temp.rp(c1, sc) IS DISTINCT FROM ARRAY[5, 10, 15] OR pg_temp.rp(c1, sc) IS DISTINCT FROM pg_temp.denials(c1, jc) THEN
    RAISE EXCEPTION 'FAIL R06 denials %', pg_temp.rp(c1, sc);
  END IF;
  -- rename: another active custom role's name is refused; the role's own name in other letters is accepted
  PERFORM pg_temp.refused('R06 E clash', a1 || jsonb_build_object('permission', 'E', 'nRoleid', sc, 'cRole', 'JUNIOR COUNSEL'), 'Name already used');
  PERFORM pg_temp.ok('R06 E own name', a1 || jsonb_build_object('permission', 'E', 'nRoleid', sc, 'cRole', 'senior counsel'), 'Renamed');
  keep := pg_temp.rp(c1, sc);
  r := pg_temp.rb(a1 || jsonb_build_object('permission', 'E', 'nRoleid', sc, 'cRole', '  Lead Counsel  '));
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM 'Renamed' OR r->>'nRoleid' IS DISTINCT FROM sc::text
     OR (r->>'nUsers')::int IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FAIL R06 rename %', r; END IF;
  IF (SELECT "cRole" FROM public."RoleMaster" WHERE "nRoleid" = sc) IS DISTINCT FROM 'Lead Counsel'
     OR (SELECT "cRStatus" FROM public."RoleMaster" WHERE "nRoleid" = sc) IS DISTINCT FROM 'A'
     OR pg_temp.rp(c1, sc) IS DISTINCT FROM keep THEN RAISE EXCEPTION 'FAIL R06 rename changed more than the name'; END IF;
  RAISE NOTICE 'PASS R06 copy of a custom role: base Default User, denials 5,10,15 = source''s; rename rules';

  -- R07 a custom role whose denials were all removed has none (not its base role's defaults); a copy of it has none
  op := pg_temp.ok('R07', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Open Role', 'nCopyRoleid', du), 'Created');
  DELETE FROM public."RolePermission" WHERE "nCaseid" = c1 AND "nRoleid" = op;
  IF (SELECT count(*) FROM public.et_role_denials(c1, op)) <> 0 THEN RAISE EXCEPTION 'FAIL R07 %', pg_temp.denials(c1, op); END IF;
  opc := pg_temp.ok('R07 copy', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Open Copy', 'nCopyRoleid', op), 'Created');
  IF pg_temp.rp(c1, opc) IS DISTINCT FROM '{}'::int[] OR public.et_role_base(opc) IS DISTINCT FROM du THEN RAISE EXCEPTION 'FAIL R07 copy'; END IF;
  RAISE NOTICE 'PASS R07 all denials removed: et_role_denials returns 0 rows; its copy has none either';

  -- R04b order with several custom roles in one case: the five defaults by nSrno, then c1's active custom roles by
  --      cRole: Junior Counsel, Lead Counsel, Open Copy, Open Role (Open Role was created before Open Copy). The names
  --      sort the same way in every collation (capitalised, different first letters or second words).
  expected := defaults || ARRAY[jc, sc, opc, op]::text[];
  IF (SELECT array_agg(m."cRole" ORDER BY o) FROM unnest(ARRAY[jc, sc, opc, op]) WITH ORDINALITY u(id, o)
        JOIN public."RoleMaster" m ON m."nRoleid" = u.id) IS DISTINCT FROM ARRAY['Junior Counsel', 'Lead Counsel', 'Open Copy', 'Open Role']::varchar[] THEN
    RAISE EXCEPTION 'FAIL R04b setup: c1 custom role names are not the expected ones';
  END IF;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u2, 'nCaseid', c1)), (jsonb_build_object('nMasterid', u4, 'nCaseid', c1))) t(v) LOOP
    ids := pg_temp.ids(pg_temp.rolelist(x));
    IF ids IS DISTINCT FROM expected THEN RAISE EXCEPTION 'FAIL R04b et_rolelist % -> % expected %', x, ids, expected; END IF;
  END LOOP;
  ids := pg_temp.ids(pg_temp.rolepermission(a1)->'ref1');
  IF ids IS DISTINCT FROM expected THEN RAISE EXCEPTION 'FAIL R04b et_pm_rolepermission -> % expected %', ids, expected; END IF;
  RAISE NOTICE 'PASS R04b et_rolelist (member, super admin) and et_pm_rolepermission list c1 in order: 5 defaults by nSrno, then Junior Counsel, Lead Counsel, Open Copy, Open Role';

  -- R08 remove: refused while a TeamRelation row of the case holds the role (any status); then a status change only
  UPDATE public."TeamRelation" SET "nRoleid" = jc WHERE "nCaseid" = c1 AND "nUserid" = u5;
  before := pg_temp.snap();
  r := pg_temp.refused('R08 holder', a1 || jsonb_build_object('permission', 'D', 'nRoleid', jc), 'Role has users');
  IF (r->>'nUsers')::int IS DISTINCT FROM 1 OR r->>'nRoleid' IS DISTINCT FROM jc::text THEN RAISE EXCEPTION 'FAIL R08 %', r; END IF;
  UPDATE public."TeamRelation" SET "cStatus" = 'I' WHERE "nCaseid" = c1 AND "nUserid" = u5;
  r := pg_temp.refused('R08 inactive holder', a1 || jsonb_build_object('permission', 'D', 'nRoleid', jc), 'Role has users');
  IF (r->>'nUsers')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'FAIL R08 inactive holder %', r; END IF;
  UPDATE public."TeamRelation" SET "cStatus" = 'A' WHERE "nCaseid" = c1 AND "nUserid" = u5;
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL R08 a refused remove wrote'; END IF;
  UPDATE public."TeamRelation" SET "nRoleid" = du WHERE "nCaseid" = c1 AND "nUserid" = u5;   -- the holder gets another role
  keep := pg_temp.rp(c1, jc);
  r := pg_temp.rb(a1 || jsonb_build_object('permission', 'D', 'nRoleid', jc));
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM 'Removed' OR r->>'nRoleid' IS DISTINCT FROM jc::text THEN
    RAISE EXCEPTION 'FAIL R08 remove %', r;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" WHERE "nRoleid" = jc AND "cRStatus" = 'D' AND "cRole" = 'Junior Counsel')
     OR NOT EXISTS (SELECT 1 FROM public."CaseRole" WHERE "nRoleid" = jc AND "nCaseid" = c1)
     OR pg_temp.rp(c1, jc) IS DISTINCT FROM keep THEN RAISE EXCEPTION 'FAIL R08 remove deleted or changed a row'; END IF;
  IF jc::text = ANY (pg_temp.ids(pg_temp.rolelist(jsonb_build_object('nMasterid', u2, 'nCaseid', c1))))
     OR jc::text = ANY (pg_temp.ids(pg_temp.rolepermission(a1)->'ref1')) THEN RAISE EXCEPTION 'FAIL R08 a removed role is still listed'; END IF;
  IF public.et_role_valid_for_case(jc, c1) IS NOT FALSE THEN RAISE EXCEPTION 'FAIL R08 a removed role is still valid'; END IF;
  before := pg_temp.snap();
  PERFORM pg_temp.refused('R08 remove again', a1 || jsonb_build_object('permission', 'D', 'nRoleid', jc), 'Role not found');
  PERFORM pg_temp.refused('R08 rename removed', a1 || jsonb_build_object('permission', 'E', 'nRoleid', jc, 'cRole', 'Fresh Name'), 'Role not found');
  PERFORM pg_temp.refused('R08 copy removed', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Fresh Name', 'nCopyRoleid', jc), 'Copy source not found');
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL R08 a refusal wrote'; END IF;
  jcn := pg_temp.ok('R08 name free again', a1 || jsonb_build_object('permission', 'N', 'cRole', 'junior counsel', 'nCopyRoleid', du), 'Created');
  RAISE NOTICE 'PASS R08 Role has users (nUsers 1, also for an inactive holder); then Removed: cRStatus D, rows kept, no longer listed or valid; name reusable';

  -- R09 reset of a custom role copied from Witness restores Witness's default denials, in RolePermission and in each
  --     holder's UserPermission (the existing reset rules with the base role substituted); other users and cases untouched
  wp := pg_temp.ok('R09', a1 || jsonb_build_object('permission', 'N', 'cRole', 'Witness Plus', 'nCopyRoleid', wi), 'Created');
  IF pg_temp.rp(c1, wp) IS DISTINCT FROM witness_set THEN RAISE EXCEPTION 'FAIL R09 copy %', pg_temp.rp(c1, wp); END IF;
  DELETE FROM public."RolePermission" WHERE "nCaseid" = c1 AND "nRoleid" = wp AND "nPMid" IN (1, 2);   -- WS, CT allowed
  INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "dModifydt") VALUES (c1, 6, wp, now());  -- FDW denied
  UPDATE public."TeamRelation" SET "nRoleid" = wp WHERE "nCaseid" = c1 AND "nUserid" = u6;
  DELETE FROM public."UserPermission" WHERE "nCaseid" = c1 AND "nUserid" = u6;
  INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt") SELECT c1, m, u6, now() FROM unnest(ARRAY[6, 9, 16]) m;
  keep := pg_temp.up(c1, u2); keep2 := pg_temp.up(c2, u6);
  r := pg_temp.reset(jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', wp, 'nUserid', NULL));
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM 'Updated' THEN RAISE EXCEPTION 'FAIL R09 reset %', r; END IF;
  IF pg_temp.rp(c1, wp) IS DISTINCT FROM witness_set THEN RAISE EXCEPTION 'FAIL R09 RolePermission %', pg_temp.rp(c1, wp); END IF;
  IF pg_temp.up(c1, u6) IS DISTINCT FROM witness_set THEN RAISE EXCEPTION 'FAIL R09 holder UserPermission %', pg_temp.up(c1, u6); END IF;
  IF pg_temp.up(c1, u2) IS DISTINCT FROM keep OR pg_temp.up(c2, u6) IS DISTINCT FROM keep2 THEN RAISE EXCEPTION 'FAIL R09 a non-holder or another case changed'; END IF;
  IF (SELECT "nBaseRoleid" FROM public."CaseRole" WHERE "nRoleid" = wp) IS DISTINCT FROM wi THEN RAISE EXCEPTION 'FAIL R09 CaseRole changed'; END IF;
  RAISE NOTICE 'PASS R09 reset of a Witness copy: RolePermission and the holder''s UserPermission = Witness defaults (% UserPermission rows, legacy re-seed)',
    (SELECT count(*) FROM public."UserPermission" WHERE "nCaseid" = c1 AND "nUserid" = u6);

  -- R09b reset of a default role is unchanged: its base is itself (c3 Default User loses its extra ED denial)
  r := pg_temp.reset(jsonb_build_object('nMasterid', u4, 'nCaseid', c3, 'nRoleid', du, 'nUserid', NULL));
  IF pg_temp.rp(c3, du) IS DISTINCT FROM ARRAY[5, 8, 15] THEN RAISE EXCEPTION 'FAIL R09b %', pg_temp.rp(c3, du); END IF;
  -- R09c reset of a user: a Default User holder in seeded c1 (c1's Default User rows untouched) gets 5, 8, 15 back,
  --      as before
  INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt") VALUES (c1, 10, u2, now());
  r := pg_temp.reset(jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', NULL, 'nUserid', u2));
  IF pg_temp.up(c1, u2) IS DISTINCT FROM ARRAY[5, 8, 15] THEN RAISE EXCEPTION 'FAIL R09c %', pg_temp.up(c1, u2); END IF;
  RAISE NOTICE 'PASS R09b/R09c reset of a default role, and of a Default User holder in a seeded case, behave as before';

  -- R09d reset of ONE USER (no nRoleid) seeds from et_role_denials of the user's role in the case:
  --   (a) a holder of a custom role copied from Witness gets exactly that role's CURRENT c1 denials (not Witness's
  --       defaults, and not none);
  --   (b) a Default User holder in a seeded case whose Default User case denials were changed gets the case's version;
  --   (c) a Default User holder in a never-seeded case (c2) gets the global defaults 5, 8, 15, and the reset does NOT
  --       seed c2 (afterwards c2 still holds no RolePermission row of any default role).
  --   Other users, other cases and RolePermission are untouched.
  DELETE FROM public."RolePermission" WHERE "nCaseid" = c1 AND "nRoleid" = wp AND "nPMid" = 3;               -- TS allowed
  INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "dModifydt") VALUES (c1, 6, wp, now());   -- FDW denied
  DELETE FROM public."RolePermission" WHERE "nCaseid" = c1 AND "nRoleid" = du AND "nPMid" = 8;               -- UM allowed
  INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "dModifydt") VALUES (c1, 10, du, now());  -- ED denied
  wp_now := ARRAY[1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
  IF pg_temp.denials(c1, wp) IS DISTINCT FROM wp_now OR pg_temp.denials(c1, du) IS DISTINCT FROM ARRAY[5, 10, 15]
     OR pg_temp.denials(c2, du) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = c1 AND "nUserid" = u6) IS DISTINCT FROM wp
     OR (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = c1 AND "nUserid" = u5) IS DISTINCT FROM du
     OR (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = c2 AND "nUserid" = u7) IS DISTINCT FROM du
     OR pg_temp.default_rows(c2) <> '' THEN
    RAISE EXCEPTION 'FAIL R09d setup: wp % du c1 % du c2 %, c2 default-role rows "%"', pg_temp.denials(c1, wp), pg_temp.denials(c1, du),
      pg_temp.denials(c2, du), pg_temp.default_rows(c2);
  END IF;
  -- each user's rows are wrong before the reset
  DELETE FROM public."UserPermission" WHERE ("nCaseid" = c1 AND "nUserid" IN (u5, u6)) OR ("nCaseid" = c2 AND "nUserid" = u7);
  INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt") VALUES (c1, 16, u6, now()), (c1, 16, u5, now()), (c2, 16, u7, now());
  keep := pg_temp.up_all(c1, u2); keep2 := pg_temp.up_all(c2, u6); rp_wp := pg_temp.rp(c1, wp); rp_du := pg_temp.rp(c1, du);
  bad := NULL;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', NULL, 'nUserid', u6)),
                                 (jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', NULL, 'nUserid', u5)),
                                 (jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'nRoleid', NULL, 'nUserid', u7))) t(v) LOOP
    r := pg_temp.reset(x);
    IF r IS DISTINCT FROM '{"msg": 1, "value": "Updated"}'::jsonb THEN bad := concat_ws('; ', bad, format('reset %s -> %s', x, r)); END IF;
  END LOOP;
  IF pg_temp.up_all(c1, u6) IS DISTINCT FROM wp_now THEN
    bad := concat_ws('; ', bad, format('(a) custom-role holder u6 in c1: %s, expected %s', pg_temp.up_all(c1, u6), wp_now));
  END IF;
  IF pg_temp.up_all(c1, u5) IS DISTINCT FROM ARRAY[5, 10, 15] THEN
    bad := concat_ws('; ', bad, format('(b) Default User u5 in seeded c1: %s, expected {5,10,15}', pg_temp.up_all(c1, u5)));
  END IF;
  IF pg_temp.up_all(c2, u7) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    bad := concat_ws('; ', bad, format('(c) Default User u7 in never-seeded c2: %s, expected {5,8,15}', pg_temp.up_all(c2, u7)));
  END IF;
  IF pg_temp.up_all(c1, u2) IS DISTINCT FROM keep OR pg_temp.up_all(c2, u6) IS DISTINCT FROM keep2 THEN
    bad := concat_ws('; ', bad, 'another user or case changed');
  END IF;
  IF pg_temp.rp(c1, wp) IS DISTINCT FROM rp_wp OR pg_temp.rp(c1, du) IS DISTINCT FROM rp_du THEN
    bad := concat_ws('; ', bad, 'a user reset changed RolePermission');
  END IF;
  IF pg_temp.default_rows(c2) <> '' THEN
    bad := concat_ws('; ', bad, format('(c) the user reset seeded never-seeded c2: RolePermission rows of default roles %s', pg_temp.default_rows(c2)));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R09d %', bad; END IF;
  RAISE NOTICE 'PASS R09d user reset seeds from et_role_denials: (a) Witness-copy holder = its current c1 denials (14 rows), (b) Default User in seeded c1 = 5,10,15, (c) Default User in never-seeded c2 = 5,8,15, and c2 is still not seeded';

  -- R09e reset of a role that is not valid in the case: one row { msg -1, value "Role not found" } and nothing written.
  --      A custom role of c1 sent with c2 (the ruling's case), a custom role of c2 sent with c1, a removed custom role
  --      (jc, R08) and an unknown id.
  before := pg_temp.snap();
  bad := NULL;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u4, 'nCaseid', c2, 'nRoleid', wp, 'nUserid', NULL)),
                                 (jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', jc2, 'nUserid', NULL)),
                                 (jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', jc, 'nUserid', NULL)),
                                 (jsonb_build_object('nMasterid', u4, 'nCaseid', c1, 'nRoleid', nobody, 'nUserid', NULL))) t(v) LOOP
    PERFORM * FROM public.et_pm_reset_permission(x::json, 'rt_reset');
    rows := pg_temp.fetch_all('rt_reset');
    IF rows IS DISTINCT FROM '[{"msg": -1, "value": "Role not found"}]'::jsonb THEN
      bad := concat_ws('; ', bad, format('%s -> %s', x, rows));
    END IF;
  END LOOP;
  IF pg_temp.snap() <> before THEN
    bad := concat_ws('; ', bad, format('tables changed (RolePermission rows of wp in c2: %s, of jc2 in c1: %s)', pg_temp.rp(c2, wp), pg_temp.rp(c1, jc2)));
  END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R09e %', bad; END IF;
  RAISE NOTICE 'PASS R09e reset of a role not valid in the case (c1 role with c2, c2 role with c1, removed, unknown): msg -1 Role not found, nothing written';

  -- R10 et_pm_rolepermission for c1: defaults then c1's active custom roles (nSrno, then cRole), with bCustom,
  --     nBaseRoleid and nUsers (TeamRelation rows of the case); never c2's or c3's roles or a removed one
  out := pg_temp.rolepermission(a1);
  rows := out->'ref1';
  SELECT array_agg(q.id ORDER BY q.srno NULLS LAST, q.name) INTO expected FROM (
      SELECT m."nRoleid"::text AS id, m."nSrno" AS srno, m."cRole" AS name FROM public."RoleMaster" m WHERE m."nSrno" IS NOT NULL
      UNION ALL
      SELECT m."nRoleid"::text, m."nSrno", m."cRole" FROM public."RoleMaster" m JOIN public."CaseRole" cr ON cr."nRoleid" = m."nRoleid"
       WHERE cr."nCaseid" = c1 AND m."cRStatus" = 'A') q;
  ids := pg_temp.ids(rows);
  IF ids IS DISTINCT FROM expected OR array_length(ids, 1) <> 10 OR ids[1:5] IS DISTINCT FROM defaults
     OR NOT (ARRAY[sc, op, opc, jcn, wp]::text[] <@ ids) OR ids && ARRAY[jc, jc2, c3jc, c3pl, c3long]::text[] THEN
    RAISE EXCEPTION 'FAIL R10 roles % expected %', ids, expected;
  END IF;
  FOR x IN SELECT e FROM jsonb_array_elements(rows) e LOOP
    IF NOT (x ?& ARRAY['nroleid', 'nRoleid', 'cRole', 'cStatus', 'dLastmodified', 'bCustom', 'nBaseRoleid', 'nUsers']) THEN
      RAISE EXCEPTION 'FAIL R10 keys %', x;
    END IF;
    IF (x->>'bCustom')::boolean IS DISTINCT FROM (NOT ((x->>'nRoleid') = ANY (defaults)))
       OR x->>'nBaseRoleid' IS DISTINCT FROM (SELECT cr."nBaseRoleid"::text FROM public."CaseRole" cr WHERE cr."nRoleid" = (x->>'nRoleid')::uuid)
       OR (x->>'nUsers')::int IS DISTINCT FROM (SELECT count(*)::int FROM public."TeamRelation" t WHERE t."nCaseid" = c1 AND t."nRoleid" = (x->>'nRoleid')::uuid) THEN
      RAISE EXCEPTION 'FAIL R10 row %', x;
    END IF;
  END LOOP;
  IF (SELECT (e->>'nUsers')::int FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = ca::text) IS DISTINCT FROM 1
     OR (SELECT (e->>'nUsers')::int FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = du::text) IS DISTINCT FROM 2
     OR (SELECT (e->>'nUsers')::int FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = wp::text) IS DISTINCT FROM 1
     OR (SELECT (e->>'nUsers')::int FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = sc::text) IS DISTINCT FROM 0
     OR (SELECT e->>'cStatus' FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = wp::text) IS DISTINCT FROM 'A'
     OR (SELECT e->>'cStatus' FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = sc::text) IS DISTINCT FROM 'I' THEN
    RAISE EXCEPTION 'FAIL R10 counts %', rows;
  END IF;
  IF jsonb_array_length(out->'ref2') <> 4 THEN RAISE EXCEPTION 'FAIL R10 ref2 (c1 memberships) %', out->'ref2'; END IF;
  IF pg_temp.ids(pg_temp.rolepermission(jsonb_build_object('nMasterid', u4, 'nCaseid', c2))->'ref1') IS DISTINCT FROM defaults || ARRAY[jc2::text] THEN
    RAISE EXCEPTION 'FAIL R10 c2 list';
  END IF;
  -- a non-admin caller does not see their own role row; the role looked up is the one IN THIS CASE
  rows := pg_temp.rolepermission(jsonb_build_object('nMasterid', u1, 'nCaseid', c1))->'ref1';
  IF ca::text = ANY (pg_temp.ids(rows)) OR NOT (wi::text = ANY (pg_temp.ids(rows))) OR jsonb_array_length(rows) <> 9
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE e->>'nroleid' IS DISTINCT FROM ca::text) THEN
    RAISE EXCEPTION 'FAIL R10 caller u1 in c1 %', pg_temp.ids(rows);
  END IF;
  rows := pg_temp.rolepermission(jsonb_build_object('nMasterid', u1, 'nCaseid', c2))->'ref1';
  IF wi::text = ANY (pg_temp.ids(rows)) OR NOT (ca::text = ANY (pg_temp.ids(rows))) THEN RAISE EXCEPTION 'FAIL R10 caller u1 in c2 %', pg_temp.ids(rows); END IF;
  RAISE NOTICE 'PASS R10 et_pm_rolepermission: c1 = 5 defaults + 5 active c1 roles with bCustom/nBaseRoleid/nUsers; c2 = defaults + its own; caller''s own role of this case hidden';

  -- R11 the default roles and PermissionDefault are unchanged
  IF (SELECT count(*) FROM public."RoleMaster" WHERE "nSrno" IS NOT NULL) <> (SELECT roles_n FROM t_before)
     OR (SELECT md5(string_agg(m::text, '|' ORDER BY m."nRoleid")) FROM public."RoleMaster" m WHERE m."nSrno" IS NOT NULL) <> (SELECT roles_md5 FROM t_before)
     OR (SELECT count(*) FROM public."PermissionDefault") <> (SELECT pd_n FROM t_before)
     OR (SELECT md5(string_agg(p::text, '|' ORDER BY p."nRoleid", p."nPMid")) FROM public."PermissionDefault" p) <> (SELECT pd_md5 FROM t_before) THEN
    RAISE EXCEPTION 'FAIL R11 a default role or PermissionDefault changed';
  END IF;
  RAISE NOTICE 'PASS R11 the 5 default RoleMaster rows and the % PermissionDefault rows are unchanged', (SELECT pd_n FROM t_before);

  -- R30 (fix round 1, F2) seeding is all-or-nothing. A case counts as seeded once it holds a RolePermission row of a
  --     DEFAULT role (et_role_denials). Before, the first role-level write in a never-seeded case (a reset or an edit of
  --     ONE default role) made the case "seeded" for that role only, and every other default role then read as "no
  --     denial" for new members and user resets. Now the first role-level write first seeds ALL five default roles from
  --     PermissionDefault (et_case_seed_default_roles). c4, c5 and c6 are new cases, so c2 stays a never-seeded case
  --     for the checks above. A read or a member change never seeds (R09d (c) above: a user reset in c2).
  SELECT string_agg(pd."nRoleid"::text || ':' || pd."nPMid", ',' ORDER BY pd."nRoleid", pd."nPMid") INTO pd_text
    FROM public."PermissionDefault" pd JOIN public."RoleMaster" m ON m."nRoleid" = pd."nRoleid"
   WHERE m."nSrno" IS NOT NULL AND pd."bStatus" = false;
  IF (SELECT count(*) FROM public."PermissionDefault" pd JOIN public."RoleMaster" m ON m."nRoleid" = pd."nRoleid"
       WHERE m."nSrno" IS NOT NULL AND pd."bStatus" = false) <> 35 THEN
    RAISE EXCEPTION 'FAIL R30 setup: the five default roles do not have 35 PermissionDefault denials';
  END IF;
  INSERT INTO public."CaseMaster" ("nCaseid", "cCasename") VALUES
    (c4, 'c4 never seeded'), (c5, 'c5 only custom-role rows'), (c6, 'c6 never seeded, seeded twice');

  -- R30a never-seeded c4: a reset of ONE default role (Witness, role branch) leaves c4 holding the PermissionDefault
  --      denials of EVERY default role (cType R, 35 rows, nothing else): Default User there is 5, 8, 15 (not "no
  --      denial"), Witness its 14; no other case changed
  before := pg_temp.rp_md5(c4, true);
  r := pg_temp.reset(jsonb_build_object('nMasterid', u4, 'nCaseid', c4, 'nRoleid', wi, 'nUserid', NULL));
  bad := NULL;
  IF r IS DISTINCT FROM '{"msg": 1, "value": "Updated"}'::jsonb THEN bad := concat_ws('; ', bad, format('reply %s', r)); END IF;
  IF pg_temp.default_rows(c4) IS DISTINCT FROM pd_text OR (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c4) <> 35 THEN
    bad := concat_ws('; ', bad, format('c4 RolePermission (%s rows): Case Admin %s, Default User %s, Witness %s, Expert Witness %s, Presenter %s (expected each role''s PermissionDefault denials, 35 rows)',
      (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c4), pg_temp.rp(c4, ca), pg_temp.rp(c4, du), pg_temp.rp(c4, wi), pg_temp.rp(c4, ew), pg_temp.rp(c4, pr)));
  END IF;
  IF EXISTS (SELECT 1 FROM public."RolePermission" WHERE "nCaseid" = c4 AND "cType" IS DISTINCT FROM 'R') THEN
    bad := concat_ws('; ', bad, format('%s c4 rows are not cType R', (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c4 AND "cType" IS DISTINCT FROM 'R')));
  END IF;
  IF pg_temp.denials(c4, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c4, wi) IS DISTINCT FROM witness_set
     OR pg_temp.denials(c4, pr) IS DISTINCT FROM ARRAY[8, 15] THEN
    bad := concat_ws('; ', bad, format('et_role_denials in c4: Default User %s (expected {5,8,15}), Witness %s, Presenter %s',
      pg_temp.denials(c4, du), pg_temp.denials(c4, wi), pg_temp.denials(c4, pr)));
  END IF;
  IF pg_temp.rp_md5(c4, true) <> before THEN bad := concat_ws('; ', bad, 'RolePermission of another case changed'); END IF;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL R30a reset of Witness in never-seeded c4: %', bad; END IF;
  RAISE NOTICE 'PASS R30a reset of one default role in a never-seeded case seeds all five default roles first (35 rows, cType R): Default User 5,8,15, Witness 14';

  -- R30b a seeded case whose rows were edited (c1: Default User 5,10,15 since R09d; Witness Plus edited) and the cases
  --      seeded in the fixture or by R30a: et_case_seed_default_roles changes nothing at all
  IF pg_temp.rp(c1, du) IS DISTINCT FROM ARRAY[5, 10, 15] THEN RAISE EXCEPTION 'FAIL R30b setup: c1 Default User rows %', pg_temp.rp(c1, du); END IF;
  before := pg_temp.snap();
  PERFORM public.et_case_seed_default_roles(c1);
  PERFORM public.et_case_seed_default_roles(c3);
  PERFORM public.et_case_seed_default_roles(c4);
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL R30b the helper changed a seeded case (c1 Default User now %)', pg_temp.rp(c1, du); END IF;
  RAISE NOTICE 'PASS R30b et_case_seed_default_roles on seeded cases (c1 with edited rows, c3, c4): no row changed';

  -- R30c never-seeded c6: the helper seeds it once; a second call adds nothing (same rows, no duplicate)
  -- R30f (checked here, around R30c's first call) the helper seeds under et_case_rolebuilder's per-case advisory lock:
  --      before the call this backend holds no advisory lock with c6's key, right after it holds a granted one, key
  --      hashtextextended('et_case_rolebuilder:' || c6, 0). In pg_locks a bigint advisory key is
  --      (classid << 32) | objid with objsubid 1 (checked on the scratch server, also for negative keys).
  lock_key := hashtextextended('et_case_rolebuilder:' || c6::text, 0);
  IF EXISTS (SELECT 1 FROM pg_locks l WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.objsubid = 1
              AND ((l.classid::bigint << 32) | l.objid::bigint) = lock_key) THEN
    RAISE EXCEPTION 'FAIL R30f setup: this backend already holds the advisory lock of c6 (%) before the helper runs', lock_key;
  END IF;
  PERFORM public.et_case_seed_default_roles(c6);
  IF NOT EXISTS (SELECT 1 FROM pg_locks l WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.granted AND l.objsubid = 1
                  AND ((l.classid::bigint << 32) | l.objid::bigint) = lock_key) THEN
    RAISE EXCEPTION 'FAIL R30f et_case_seed_default_roles(c6) did not take the advisory lock % (advisory locks this backend holds: %)', lock_key,
      (SELECT string_agg(((l.classid::bigint << 32) | l.objid::bigint)::text, ', ') FROM pg_locks l
        WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid());
  END IF;
  RAISE NOTICE 'PASS R30f et_case_seed_default_roles(c6) holds the per-case advisory lock % (not held before the call)', lock_key;
  h := pg_temp.rp_md5(c6);
  n_rows := (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c6);
  PERFORM public.et_case_seed_default_roles(c6);
  IF pg_temp.default_rows(c6) IS DISTINCT FROM pd_text OR n_rows <> 35 OR pg_temp.rp_md5(c6) <> h
     OR (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c6) <> 35 THEN
    RAISE EXCEPTION 'FAIL R30c c6 after one call: % rows; after two: % rows (expected 35 both times, the same rows)',
      n_rows, (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c6);
  END IF;
  RAISE NOTICE 'PASS R30c the helper called twice on a never-seeded case: 35 rows, the same rows, no duplicate';

  -- R30d c5 holds RolePermission rows of a CUSTOM role only (et_case_rolebuilder 'N' does not seed a case, and needs
  --      not: its rows are a custom role's, which never count as seeding): still unseeded, Default User reads the global
  --      defaults; the helper then seeds the five default roles and leaves the custom role's rows alone
  cr5 := pg_temp.ok('R30d', jsonb_build_object('nMasterid', u4, 'nCaseid', c5, 'permission', 'N', 'cRole', 'C5 Counsel', 'nCopyRoleid', du), 'Created');
  IF pg_temp.rp(c5, cr5) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.default_rows(c5) <> ''
     OR pg_temp.denials(c5, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c5, wi) IS DISTINCT FROM witness_set THEN
    RAISE EXCEPTION 'FAIL R30d setup: custom role rows %, default-role rows "%", Default User %, Witness %',
      pg_temp.rp(c5, cr5), pg_temp.default_rows(c5), pg_temp.denials(c5, du), pg_temp.denials(c5, wi);
  END IF;
  PERFORM public.et_case_seed_default_roles(c5);
  IF pg_temp.default_rows(c5) IS DISTINCT FROM pd_text OR pg_temp.rp(c5, cr5) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c5) <> 38
     OR pg_temp.denials(c5, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c5, cr5) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL R30d c5 after the helper: % rows, Default User rows %, custom role rows %',
      (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c5), pg_temp.rp(c5, du), pg_temp.rp(c5, cr5);
  END IF;
  RAISE NOTICE 'PASS R30d a case with custom-role rows only is unseeded (rolebuilder N does not seed it); the helper seeds the 5 defaults and keeps the custom rows';

  -- R30e a NULL case, or an id that is not a case: no row, no error
  before := pg_temp.snap();
  bad := NULL;
  BEGIN
    PERFORM public.et_case_seed_default_roles(NULL);
    PERFORM public.et_case_seed_default_roles(nobody);
  EXCEPTION WHEN OTHERS THEN
    bad := SQLERRM;
  END;
  IF bad IS NOT NULL OR pg_temp.snap() <> before OR EXISTS (SELECT 1 FROM public."RolePermission" WHERE "nCaseid" IS NULL OR "nCaseid" = nobody) THEN
    RAISE EXCEPTION 'FAIL R30e NULL / unknown case: error %, rows written %', bad, pg_temp.snap() <> before;
  END IF;
  RAISE NOTICE 'PASS R30e the helper with a NULL case or an unknown case id: no row, no error';
END $test$;

-- U1 the up script loaded a second time changes no row and keeps working
CREATE TEMP TABLE t_mid AS SELECT pg_temp.snap() AS s, (SELECT count(*) FROM public."RoleMaster") AS rm_n,
  (SELECT count(*) FROM public."RolePermission") AS rp_n, (SELECT count(*) FROM public."CaseRole") AS cr_n;
\ir 2026-12-04_case_roles.up.sql
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL U1 a second load changed a row'; END IF;
  IF jsonb_array_length(pg_temp.rolelist(jsonb_build_object('nMasterid', '10000000-0000-4000-8000-000000000004', 'nCaseid', '20000000-0000-4000-8000-000000000001'))) <> 10 THEN
    RAISE EXCEPTION 'FAIL U1 et_rolelist after a second load';
  END IF;
  RAISE NOTICE 'PASS U1 the up script loaded twice: no row changed';
END $$;

-- 2026-12-04b_role_team_independent (B) applied on top, as in the release: its seven previous bodies from sp-audit, then
-- its up script. Their sp-audit text (carriage returns aside) is kept to check B's rollback below.
\ir ../../sp-audit/sp/public/et_admin_case_teamsetup.sql
\ir ../../sp-audit/sp/public/et_user_team_management.sql
\ir ../../sp-audit/sp/public/et_pm_get_case_permission.sql
\ir ../../sp-audit/sp/public/et_admin_case_assignedusers.sql
\ir ../../sp-audit/sp/public/et_admin_insertupdate_case.sql
\ir ../../sp-audit/sp/public/et_pm_role_modules.sql
\ir ../../sp-audit/sp/public/et_pm_update_modules.sql
CREATE TEMP TABLE t_b_old AS SELECT s.sig, replace(pg_temp.src(s.sig), E'\r', '') AS src FROM t_sigs s WHERE s.k = 'B';
\ir 2026-12-04b_role_team_independent.up.sql
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_b_old o WHERE o.src IS NULL OR o.src = replace(pg_temp.src(o.sig), E'\r', '')) THEN
    RAISE EXCEPTION 'setup: 2026-12-04b_role_team_independent.up.sql did not replace its seven functions';
  END IF;
END $$;

-- AB1 (Task 3c) the up script loaded again with B applied. B replaces none of the three functions this script replaces
--     (it replaces seven others, which call this migration's new functions), so a re-run undoes nothing of B: it is
--     accepted and changes no row and no body, B's seven included. (A re-run over another version of one of the three,
--     a hand edit or a later migration's, is refused: G1.)
CALL pg_temp.mark('AB1');
CREATE TEMP TABLE t_ab AS SELECT pg_temp.snap() AS s;
\ir 2026-12-04_case_roles.up.sql
CALL pg_temp.same('AB1', 'up loaded again with B applied: accepted, no body changed (A''s eight, B''s seven), no CaseRole row changed');
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_ab) THEN RAISE EXCEPTION 'FAIL AB1 the up script loaded again with B applied changed a row'; END IF;
END $$;

-- AB2 (Task 3c) the rollback while B is applied. B's bodies call et_role_valid_for_case, et_role_base, et_role_denials
--     and et_case_seed_default_roles, which the rollback drops, so B must be rolled back first. With
--     etabella.drop_case_roles = 'yes' (so the "CaseRole" data guard cannot be what refuses) the rollback must refuse and
--     change nothing: "CaseRole" and its rows, the five new functions, A's three and B's seven bodies are kept.
SELECT set_config('etabella.drop_case_roles', 'yes', false) AS drop_case_roles;
CALL pg_temp.mark('AB2');
\echo 'AB2: loading the rollback while 2026-12-04b is applied. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
\echo 'AB2: end of the expected ERROR lines.'
CALL pg_temp.same('AB2', 'rollback with B applied: refused (also with etabella.drop_case_roles = yes), nothing changed');
SELECT set_config('etabella.drop_case_roles', '', false) AS drop_case_roles;

-- B rolled back with its own rollback, as the release order requires before this one.
\ir 2026-12-04b_role_team_independent.down.sql
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_b_old o WHERE o.src IS DISTINCT FROM replace(pg_temp.src(o.sig), E'\r', '')) THEN
    RAISE EXCEPTION 'setup: 2026-12-04b_role_team_independent.down.sql did not restore its seven sp-audit bodies';
  END IF;
END $$;

-- AB2u (Task 3c fix round 1) the release-order check ignores letter case. PostgreSQL folds unquoted names to lower case,
--     so a body that calls PUBLIC.ET_ROLE_BASE(...) calls et_role_base and breaks once the rollback drops it. With B
--     rolled back (this scratch caller is the only one left) and etabella.drop_case_roles = 'yes' (the "CaseRole" data
--     guard cannot be what refuses) the rollback must refuse and change nothing. The caller lives in public (pg_temp is
--     outside the check). Afterwards its body is replaced by one that calls nothing (it is not dropped), so the checks
--     below see no caller.
CREATE FUNCTION public.t_ab2u_caller(p_role uuid) RETURNS uuid LANGUAGE plpgsql AS $body$
BEGIN
  RETURN PUBLIC.ET_ROLE_BASE(p_role);
END $body$;
DO $$ BEGIN
  IF public.t_ab2u_caller('8632ee5c-e854-411c-b83d-c21656ad39ac') IS DISTINCT FROM '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid THEN
    RAISE EXCEPTION 'setup AB2u: the upper-case call did not reach et_role_base';
  END IF;
END $$;
SELECT set_config('etabella.drop_case_roles', 'yes', false) AS drop_case_roles;
CALL pg_temp.mark('AB2u');
\echo 'AB2u: loading the rollback while a function calls PUBLIC.ET_ROLE_BASE in upper case. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
\echo 'AB2u: end of the expected ERROR lines.'
CALL pg_temp.same('AB2u', 'rollback while public.t_ab2u_caller calls PUBLIC.ET_ROLE_BASE (upper case): refused (also with etabella.drop_case_roles = yes), nothing changed');
CREATE OR REPLACE FUNCTION public.t_ab2u_caller(p_role uuid) RETURNS uuid LANGUAGE plpgsql AS $body$
BEGIN
  RETURN p_role;  -- neutralised after AB2u: calls nothing of this migration
END $body$;
SELECT set_config('etabella.drop_case_roles', '', false) AS drop_case_roles;

-- D1 the rollback refuses to drop "CaseRole" while it holds rows, unless etabella.drop_case_roles = 'yes'
\echo 'D1: loading the rollback WITHOUT etabella.drop_case_roles. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
DO $$ BEGIN
  IF to_regclass('public."CaseRole"') IS NULL OR (SELECT count(*) FROM public."CaseRole") <> (SELECT cr_n FROM t_mid) THEN
    RAISE EXCEPTION 'FAIL D1 CaseRole was dropped without the confirmation';
  END IF;
  IF to_regprocedure('public.et_case_rolebuilder(json, refcursor)') IS NULL OR to_regprocedure('public.et_case_seed_default_roles(uuid)') IS NULL
     OR (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = 'public.et_rolelist(json, refcursor)'::regprocedure)
        = (SELECT h FROM t_old_bodies WHERE fn = 'et_rolelist') THEN
    RAISE EXCEPTION 'FAIL D1 the refused rollback changed a function';
  END IF;
  RAISE NOTICE 'PASS D1 rollback refused without etabella.drop_case_roles: CaseRole and the new functions kept';
END $$;

-- G3 (Task 3c) the rollback over a body the up script did not write (one of the three changed after the migration, as a
--    hand edit or a later migration would leave it). With etabella.drop_case_roles = 'yes' (only the drift guard can
--    refuse) the rollback must refuse and change nothing: "CaseRole" and its rows, the index, the five new functions
--    and every body (the changed one too) are kept. Once for each of the three; each is put back afterwards.
SELECT set_config('etabella.drop_case_roles', 'yes', false) AS drop_case_roles;
\echo 'G3: loading the rollback three times, each time over one changed function. Each load must be refused: the ERROR lines below are expected.'
CALL pg_temp.mark('G3a', 'public.et_rolelist(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3a', 'rollback over a changed et_rolelist: refused, CaseRole, its rows and the new functions kept, every body kept');
CALL pg_temp.mark('G3b', 'public.et_pm_rolepermission(json, refcursor, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3b', 'rollback over a changed et_pm_rolepermission: refused, nothing changed');
CALL pg_temp.mark('G3c', 'public.et_pm_reset_permission(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3c', 'rollback over a changed et_pm_reset_permission: refused, nothing changed');
\echo 'G3: end of the expected ERROR lines.'

-- G4 (Task 3c) the rollback with one of the three missing (et_pm_reset_permission renamed aside for the check, then
--    renamed back; nothing is dropped): refused, nothing changed, the function not created.
ALTER FUNCTION public.et_pm_reset_permission(json, refcursor) RENAME TO et_pm_reset_permission_g4;
CALL pg_temp.mark('G4');
\echo 'G4: loading the rollback with no et_pm_reset_permission(json, refcursor). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
\echo 'G4: end of the expected ERROR lines.'
CALL pg_temp.same('G4', 'rollback with no et_pm_reset_permission(json, refcursor): refused, nothing changed (the function not created)');
ALTER FUNCTION public.et_pm_reset_permission_g4(json, refcursor) RENAME TO et_pm_reset_permission;

-- D2 the rollback with the confirmation: the three old bodies are back, the five new functions and CaseRole are gone,
--    no other row is touched
SELECT set_config('etabella.drop_case_roles', 'yes', false) AS drop_case_roles;
\ir 2026-12-04_case_roles.down.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(o.fn, ', ') INTO bad FROM t_old_bodies o
   WHERE o.h IS DISTINCT FROM (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                                WHERE p.pronamespace = 'public'::regnamespace AND p.proname = o.fn);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 not the previous body: %', bad; END IF;
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
        AND p.proname IN ('et_rolelist', 'et_pm_rolepermission', 'et_pm_reset_permission')) <> 3 THEN
    RAISE EXCEPTION 'FAIL D2 an extra overload exists';
  END IF;
  IF to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NOT NULL OR to_regprocedure('public.et_role_base(uuid)') IS NOT NULL
     OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NOT NULL OR to_regprocedure('public.et_case_rolebuilder(json, refcursor)') IS NOT NULL
     OR to_regprocedure('public.et_case_seed_default_roles(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL D2 a new function is left';
  END IF;
  IF to_regclass('public."CaseRole"') IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 CaseRole is left'; END IF;
  IF (SELECT count(*) FROM public."RoleMaster") <> (SELECT rm_n FROM t_mid) OR (SELECT count(*) FROM public."RolePermission") <> (SELECT rp_n FROM t_mid) THEN
    RAISE EXCEPTION 'FAIL D2 the rollback changed RoleMaster or RolePermission rows';
  END IF;
  RAISE NOTICE 'PASS D2 rollback: et_rolelist, et_pm_rolepermission, et_pm_reset_permission are the sp-audit bodies again; 5 functions and CaseRole gone; RoleMaster/RolePermission rows kept';
END $$;
\echo ALL CASE ROLE CHECKS PASSED
