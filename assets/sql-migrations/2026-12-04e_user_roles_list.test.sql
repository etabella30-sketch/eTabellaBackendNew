-- 2026-12-04e_user_roles_list.test.sql
--
-- Scratch-database test of 2026-12-04e_user_roles_list.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small tables the functions read and write (column names and types as in the production schema
--     dump; only the columns the functions touch, plus the keys; the same fixture tables as
--     2026-12-04d_global_roles.test.sql, with "cEmail" added to "UserMaster"), the five default roles, the 16 modules and
--     their default denials, three cases with teams, and users. It loads migrations A, B and C over their sp-audit bodies
--     (release order), then:
--       G0a the up script BEFORE migration D (no "GlobalRole"): refused, nothing created or changed;
--     loads D, makes a global role (et_global_rolebuilder), a case role (et_case_rolebuilder) and the memberships, then:
--       G0b the up script on a database the guard does not expect: refused;
--       G1  the up script over a foreign et_global_userroles: refused, the foreign body kept;
--       T01 the up script: one new function (STABLE, its own hash), no row changed, no other function changed;
--       T02-T12 the behaviour (authorisation, rows and order, filters, paging, refusals, disabled users, super admins,
--           excluded memberships, duplicate rows, role kinds, no cross-effect on any table);
--       U1  the up script a second time: nothing changed;
--       DE  D's rollback while this migration is applied: refused (release order);
--       G3, G4, RO  this rollback over a changed body, with the function missing, and while another function calls it:
--           refused, nothing changed;
--       D2  the rollback: the function gone, nothing else changed;
--       D3  the up script again: the same body.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-04e_user_roles_list.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'user roles list test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'user roles list test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump 2026-10-02 plus later migrations), cut down to what the functions touch
-- plus the keys (the fixture tables of 2026-12-04d_global_roles.test.sql; "UserMaster" also has "cEmail").
CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
  "cFname" character varying(150), "cLname" character varying(150), "cEmail" character varying,
  "cProfile" character varying(60), "cStatus" character varying(1) DEFAULT 'A'::character varying,
  "isAdmin" boolean DEFAULT false);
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
CREATE TABLE public."UserSetting" (
  "nUSid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nUserid" uuid, "nCaseid" uuid);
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

-- The five default roles (spec section 2), and a legacy role that is none of default / global / case (lg).
INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin', 'A', 1),
  ('acbac68b-0921-457d-8a6a-543197cfa312', 'Default User', 'A', 2),
  ('b1316999-8cc8-44e1-973c-04febcdc782b', 'Witness', 'A', 3),
  ('e286a210-e979-4491-a537-c8021976f657', 'Expert Witness', 'A', 4),
  ('dd234aaf-82bb-475c-a5e4-777f6a347039', 'Presenter', 'A', 5),
  ('40000000-0000-4000-8000-000000000001', 'Legacy Role', 'A', NULL);

-- The 16 modules, nPMid = cType as in production, and one PermissionDefault row per default role and module.
INSERT INTO public."PermissionModule" ("nPMid", "cType", "cModule", "nSerial") VALUES
  (1, 'WS', 'Workspace', 1), (2, 'CT', 'Contact', 2), (3, 'TS', 'Task', 3), (4, 'SN', 'Share / notification', 4),
  (5, 'PT', 'Presentation', 5), (6, 'FDW', 'Create Facts, QFacts, DocLinks, web links', 6), (7, 'UL', 'Upload', 7),
  (8, 'UM', 'Upload to master bundle', 8), (9, 'AM', 'Marks', 9), (10, 'ED', 'Export', 10), (11, 'PR', 'Print', 11),
  (12, 'EP', 'Edit profile', 12), (13, 'PB', 'Properties button', 13), (14, 'CP', 'Copy / paste', 14),
  (15, 'RT', 'Realtime', 15), (16, 'VC', 'View case', 16);
INSERT INTO public."PermissionDefault" ("nRoleid", "nPMid", "bStatus")
SELECT d.id, m."nPMid", NOT (m."nPMid" = ANY (d.denied))
  FROM (VALUES
    ('8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid, ARRAY[5, 15]),
    ('acbac68b-0921-457d-8a6a-543197cfa312'::uuid, ARRAY[5, 8, 15]),
    ('b1316999-8cc8-44e1-973c-04febcdc782b'::uuid, ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15]),
    ('e286a210-e979-4491-a537-c8021976f657'::uuid, ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15]),
    ('dd234aaf-82bb-475c-a5e4-777f6a347039'::uuid, ARRAY[8, 15])) d(id, denied)
  CROSS JOIN public."PermissionModule" m;

-- Users. Id of uN: 10000000-0000-4000-8000-0000000000NN.
--   u0 Ada Admin (super admin, the actor), u10 Kim Kerr (a second super admin);
--   u4 Eve Evans: disabled account (cStatus 'D'); u5 Finn Ford: cStatus NULL (disabled too: only 'A' is enabled);
--   u2 has a lower-case first name (order ignores letter case); u3's email holds "_", u9's the same letters with "x"
--   (search treats "_" as a character); u4's email holds "%";
--   u6 has only an inactive membership, u7 only one in a case that does not exist, u12 none: none of them is listed.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  ('10000000-0000-4000-8000-000000000000', 'Ada', 'Admin', 'ada.admin@example.test', true, 'A'),
  ('10000000-0000-4000-8000-000000000001', 'Bob', 'Baker', 'bob@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000002', 'carol', 'Cole', 'carol.cole@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000003', 'Dan', 'Drew', 'dan_drew@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000004', 'Eve', 'Evans', 'eve%evans@example.test', false, 'D'),
  ('10000000-0000-4000-8000-000000000005', 'Finn', 'Ford', 'finn@example.test', false, NULL),
  ('10000000-0000-4000-8000-000000000006', 'Gina', 'Gray', 'gina@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000007', 'Hal', 'Hart', 'hal@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000008', 'Ivy', 'Ives', 'ivy@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000009', 'Jon', 'Jones', 'danxdrew@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000010', 'Kim', 'Kerr', 'kim@example.test', true, 'A'),
  ('10000000-0000-4000-8000-000000000011', 'Lou', 'Lane', 'lou@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000012', 'Max', 'Moss', 'max@example.test', false, 'A');

-- Cases (c1 seeded at creation; c2 and c3 never seeded) and teams. Case names sort alpha < epsilon < gamma, so a person's
-- cases are listed by name, not by id.
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES
  ('20000000-0000-4000-8000-000000000001', 'Alpha v Beta', 'C1'),
  ('20000000-0000-4000-8000-000000000002', 'Gamma v Delta', 'C2'),
  ('20000000-0000-4000-8000-000000000003', 'Epsilon', 'C3');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag") VALUES
  ('30000000-0000-4000-8000-000000000011', '20000000-0000-4000-8000-000000000001', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000013', '20000000-0000-4000-8000-000000000001', 'Witnesses', 'W'),
  ('30000000-0000-4000-8000-000000000021', '20000000-0000-4000-8000-000000000002', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000022', '20000000-0000-4000-8000-000000000002', 'Respondent', 'R'),
  ('30000000-0000-4000-8000-000000000031', '20000000-0000-4000-8000-000000000003', 'Claimant', 'C');
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
SELECT pd."nPMid", 'R', '20000000-0000-4000-8000-000000000001', pd."nRoleid", now()
  FROM public."PermissionDefault" pd WHERE pd."bStatus" = false;

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 23) = 'etabella_scratch_roles_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;
-- Release order: A over the sp-audit bodies of the three functions it replaces, B over the sp-audit bodies of its seven,
-- C over the sp-audit body of et_pm_get_user_permission (each script's drift guard needs them). D comes after G0a.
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
\ir ../../sp-audit/sp/public/et_pm_get_user_permission.sql
\ir 2026-12-04c_permission_enforce.up.sql

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it.
CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur;
  RETURN out;
END $$;
-- Any (json, refcursor) function: every row of its cursor.
CREATE FUNCTION pg_temp.call(p_fn text, body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format('SELECT * FROM public.%I($1::json, %L)', p_fn, 'rt_call') USING body;
  RETURN pg_temp.fetch_all('rt_call');
END $$;
-- The same, when exactly one row is expected: that row.
CREATE FUNCTION pg_temp.one(p_fn text, body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE rows jsonb := pg_temp.call(p_fn, body);
BEGIN
  IF jsonb_array_length(rows) <> 1 THEN RAISE EXCEPTION 'FAIL % % returned % rows: %', p_fn, body, jsonb_array_length(rows), rows; END IF;
  RETURN rows->0;
END $$;
-- One table's rows as a hash (order independent).
CREATE FUNCTION pg_temp.tmd5(p_table text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE h text;
BEGIN
  EXECUTE format('SELECT md5(COALESCE(string_agg(x::text, ''|'' ORDER BY x::text), '''')) FROM public.%I x', p_table) INTO h;
  RETURN h;
END $$;
-- Every row of EVERY table of the public schema, as one hash (a new or dropped table shows too).
CREATE FUNCTION pg_temp.snap() RETURNS text LANGUAGE plpgsql AS $$
DECLARE s text := ''; t text;
BEGIN
  FOR t IN SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') ORDER BY c.relname COLLATE "C" LOOP
    s := s || t || ':' || pg_temp.tmd5(t) || '#';
  END LOOP;
  RETURN md5(s);
END $$;
-- The text of every function of the public schema (signature -> body).
CREATE FUNCTION pg_temp.bodies() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_object_agg(p.oid::regprocedure::text, p.prosrc), '{}'::jsonb)
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' $$;
CREATE FUNCTION pg_temp.src(p_sig text) RETURNS text LANGUAGE sql AS $$
  SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure(p_sig) $$;
CREATE FUNCTION pg_temp.h(p_sig text) RETURNS text LANGUAGE sql AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure(p_sig) $$;
CREATE FUNCTION pg_temp.set_body(p_sig text, p_src text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
  SELECT n.nspname, p.proname, pg_get_function_arguments(p.oid) AS args, pg_get_function_result(p.oid) AS res, l.lanname
    INTO STRICT r
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
   WHERE p.oid = to_regprocedure(p_sig);
  EXECUTE format('CREATE OR REPLACE FUNCTION %I.%I(%s) RETURNS %s LANGUAGE %I AS %L', r.nspname, r.proname, r.args, r.res, r.lanname, p_src);
END $$;
-- Everything a script could change: every function's text and every row of every table.
CREATE FUNCTION pg_temp.state() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('bodies', pg_temp.bodies(), 'rows', pg_temp.snap()) $$;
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
      UNION ALL SELECT e.key FROM jsonb_each(st->'bodies') e WHERE NOT (s.st->'bodies') ? e.key
      UNION ALL SELECT 'rows' WHERE s.st->'rows' IS DISTINCT FROM st->'rows') x;
    RAISE EXCEPTION 'FAIL % the script was not refused, or changed something: %', p_label, bad;
  END IF;
  IF s.sig IS NOT NULL THEN PERFORM pg_temp.set_body(s.sig, s.was); END IF;
  RAISE NOTICE 'PASS % %', p_label, p_pass;
END $$;

-- G0a the up script before migration D ("GlobalRole" missing): refused, nothing created or changed.
CALL pg_temp.mark('G0a');
\echo 'G0a: loading the up script before 2026-12-04d_global_roles. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04e_user_roles_list.up.sql
\set ON_ERROR_STOP on
\echo 'G0a: end of the expected ERROR lines.'
DO $$ BEGIN
  IF to_regprocedure('public.et_global_userroles(json, refcursor)') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL G0a the up script created et_global_userroles before migration D';
  END IF;
END $$;
CALL pg_temp.same('G0a', 'up before migration D: refused, nothing created or changed');

\ir 2026-12-04d_global_roles.up.sql

-- Setup after D: a global role (gp "Paralegal", copy of Default User) and a case role of c1 (jc "Junior Counsel", copy of
-- Case Admin), made through the migrations' own functions, then the memberships:
--   c1: u1 Case Admin, u2 Default User, u3 Junior Counsel, u4 Default User (disabled account), u8 two active rows (an
--       older Default User row on Claimant, a newer Witness row on Witnesses: the newer is listed), a row of a user that
--       does not exist (not listed);
--   c2: u1 Paralegal, u5 Default User (cStatus NULL), u10 Case Admin (super admin), u11 Legacy Role, u6 Default User with
--       an INACTIVE row (not listed);
--   c3: u0 Case Admin (the actor, super admin), u2 Presenter, u9 Default User, u11 no role (NULL);
--   a case that does not exist: u7 (not listed).
CREATE TEMP TABLE t_role (k text PRIMARY KEY, id uuid NOT NULL);
CREATE FUNCTION pg_temp.r(p_k text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM t_role WHERE k = p_k $$;
DO $setup$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b'; pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  lg uuid := '40000000-0000-4000-8000-000000000001';
  tc1 uuid := '30000000-0000-4000-8000-000000000011'; tw1 uuid := '30000000-0000-4000-8000-000000000013';
  tc2 uuid := '30000000-0000-4000-8000-000000000021'; tr2 uuid := '30000000-0000-4000-8000-000000000022';
  tc3 uuid := '30000000-0000-4000-8000-000000000031';
  gp uuid; jc uuid; r jsonb;
BEGIN
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'N', 'cRole', 'Paralegal', 'nCopyRoleid', du));
  IF (r->>'msg')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'setup: global role not created: %', r; END IF;
  gp := (r->>'nRoleid')::uuid;
  r := pg_temp.one('et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'permission', 'N', 'cRole', 'Junior Counsel', 'nCopyRoleid', ca));
  IF (r->>'msg')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'setup: case role not created: %', r; END IF;
  jc := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('ca', ca), ('du', du), ('wi', wi), ('pr', pr), ('lg', lg), ('gp', gp), ('jc', jc);
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt") VALUES
    (pg_temp.c(1), tc1, pg_temp.u(1), ca, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(2), du, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(3), jc, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(4), du, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(8), du, 'A', '2026-01-01'),
    (pg_temp.c(1), tw1, pg_temp.u(8), wi, 'A', '2026-06-01'),
    (pg_temp.c(1), tc1, '10000000-0000-4000-8000-000000000099', du, 'A', '2026-12-01'),
    (pg_temp.c(2), tc2, pg_temp.u(1), gp, 'A', '2026-12-01'),
    (pg_temp.c(2), tc2, pg_temp.u(5), du, 'A', '2026-12-01'),
    (pg_temp.c(2), tr2, pg_temp.u(10), ca, 'A', '2026-12-01'),
    (pg_temp.c(2), tc2, pg_temp.u(11), lg, 'A', '2026-12-01'),
    (pg_temp.c(2), tc2, pg_temp.u(6), du, 'I', '2026-12-01'),
    (pg_temp.c(3), tc3, pg_temp.u(0), ca, 'A', '2026-12-01'),
    (pg_temp.c(3), tc3, pg_temp.u(2), pr, 'A', '2026-12-01'),
    (pg_temp.c(3), tc3, pg_temp.u(9), du, 'A', '2026-12-01'),
    (pg_temp.c(3), tc3, pg_temp.u(11), NULL, 'A', '2026-12-01'),
    ('20000000-0000-4000-8000-000000000099', NULL, pg_temp.u(7), du, 'A', '2026-12-01');
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
  SELECT d."nPMid", 'R', tr."nCaseid", tr."nUserid", now()
    FROM public."TeamRelation" tr CROSS JOIN LATERAL public.et_role_denials(tr."nCaseid", tr."nRoleid") d
   WHERE tr."nRoleid" IS NOT NULL;
END $setup$;

-- Test helpers for the list.
-- list(body): the one row of et_global_userroles called by the super admin u0 with these filters; must be msg 1.
CREATE FUNCTION pg_temp.list(p_label text, body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.one('et_global_userroles', jsonb_build_object('nMasterid', pg_temp.u(0)) || body);
BEGIN
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM 'Users' THEN
    RAISE EXCEPTION 'FAIL % et_global_userroles % -> % (expected msg 1, value Users)', p_label, body, r;
  END IF;
  RETURN r;
END $$;
-- pairs(r): the rows of a page as 'uN/cM', in order.
CREATE FUNCTION pg_temp.pairs(r jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg('u' || right(e->>'nUserid', 2)::int || '/c' || right(e->>'nCaseid', 2)::int ORDER BY o), '{}')
    FROM jsonb_array_elements(r->'jRows') WITH ORDINALITY x(e, o) $$;
-- row_of(r, user, case): one row of a page.
CREATE FUNCTION pg_temp.row_of(r jsonb, p_user int, p_case int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT e FROM jsonb_array_elements(r->'jRows') e
   WHERE e->>'nUserid' = pg_temp.u(p_user)::text AND e->>'nCaseid' = pg_temp.c(p_case)::text $$;
-- expect(label, r, total, pairs): nTotal and the page's rows.
CREATE FUNCTION pg_temp.expect(p_label text, r jsonb, p_total int, p_pairs text[]) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (r->>'nTotal')::int IS DISTINCT FROM p_total OR pg_temp.pairs(r) IS DISTINCT FROM p_pairs THEN
    RAISE EXCEPTION 'FAIL % expected total % rows % -> total % rows %', p_label, p_total, p_pairs, r->'nTotal', pg_temp.pairs(r);
  END IF;
END $$;
-- refused(label, body, value): exactly one row { msg -1, value }, and no row of any table changed.
CREATE FUNCTION pg_temp.refused(p_label text, body jsonb, p_value text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE before text := pg_temp.snap(); r jsonb := pg_temp.one('et_global_userroles', body);
BEGIN
  IF r IS DISTINCT FROM jsonb_build_object('msg', -1, 'value', p_value) THEN
    RAISE EXCEPTION 'FAIL % et_global_userroles % -> % (expected msg -1, value %)', p_label, body, r, p_value;
  END IF;
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL % refused but changed a row', p_label; END IF;
END $$;
CREATE FUNCTION pg_temp.sorted(a text[]) RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(x ORDER BY x COLLATE "C") FROM unnest(a) x $$;

-- G0b the up script on a database the guard does not expect (etabella.expected_database names another database):
--     refused, nothing created or changed.
CALL pg_temp.mark('G0b');
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0b: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04e_user_roles_list.up.sql
\set ON_ERROR_STOP on
\echo 'G0b: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('G0b', 'up on a database the guard does not expect: refused, nothing created or changed');

-- G1 et_global_userroles already exists with another body (a hand-made or another migration's function): the up script
--    must refuse instead of replacing it, and change nothing. The stand-in is dropped afterwards (a function this test
--    created; no data).
CREATE FUNCTION public.et_global_userroles(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $$
BEGIN OPEN ref FOR SELECT 'someone else''s function' AS value; RETURN ref; END $$;
CALL pg_temp.mark('G1');
\echo 'G1: loading the up script over a foreign et_global_userroles. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04e_user_roles_list.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same('G1', 'up over a foreign et_global_userroles: refused, the foreign body kept, nothing changed');
DROP FUNCTION public.et_global_userroles(json, refcursor);

-- T01 the up script: exactly one new function (et_global_userroles, STABLE, returning refcursor, with the hash the up and
--     down scripts expect), no row of any table changed, no other function changed.
CREATE TEMP TABLE t_pre AS SELECT pg_temp.snap() AS s, pg_temp.bodies() AS b;
\ir 2026-12-04e_user_roles_list.up.sql
DO $$
DECLARE added text[]; changed text;
BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_pre) THEN RAISE EXCEPTION 'FAIL T01 the up script changed a row'; END IF;
  SELECT array_agg(k ORDER BY k) INTO added FROM jsonb_object_keys(pg_temp.bodies()) k WHERE NOT (SELECT b FROM t_pre) ? k;
  IF added IS DISTINCT FROM ARRAY['et_global_userroles(json,refcursor)'] THEN RAISE EXCEPTION 'FAIL T01 functions added: %', added; END IF;
  SELECT string_agg(e.key, ', ') INTO changed FROM jsonb_each((SELECT b FROM t_pre)) e WHERE e.value IS DISTINCT FROM pg_temp.bodies()->e.key;
  IF changed IS NOT NULL THEN RAISE EXCEPTION 'FAIL T01 changed or dropped: %', changed; END IF;
  IF pg_temp.h('public.et_global_userroles(json, refcursor)') IS DISTINCT FROM '8bb0f0b482288af6e208eb60f8278a95' THEN
    RAISE EXCEPTION 'FAIL T01 body hash % is not the one the scripts expect', pg_temp.h('public.et_global_userroles(json, refcursor)');
  END IF;
  IF (SELECT p.provolatile FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_global_userroles(json, refcursor)')) IS DISTINCT FROM 's'
     OR (SELECT p.prorettype::regtype::text FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_global_userroles(json, refcursor)')) IS DISTINCT FROM 'refcursor' THEN
    RAISE EXCEPTION 'FAIL T01 et_global_userroles must be STABLE and return refcursor';
  END IF;
  RAISE NOTICE 'PASS T01 up: one new function et_global_userroles (STABLE, refcursor, hash 8bb0f0b4...), no row and no other function changed';
END $$;

-- The table every behaviour check below must leave unchanged (T12 compares it at the end).
CREATE TEMP TABLE t_before_calls AS SELECT pg_temp.snap() AS s;

DO $test$
DECLARE x jsonb; r jsonb;
BEGIN
  -- T02 super admin only. Anyone else, a disabled ordinary user, a user that does not exist, no nMasterid, an empty or a
  --     malformed one: one row { msg -1, value 'Not allowed' }, also when the other arguments are invalid (checked
  --     first). The second super admin u10 is allowed.
  FOR x IN SELECT v FROM (VALUES
      (jsonb_build_object('nMasterid', pg_temp.u(1))), (jsonb_build_object('nMasterid', pg_temp.u(4))),
      (jsonb_build_object('nMasterid', pg_temp.u(12))), (jsonb_build_object('nMasterid', '10000000-0000-4000-8000-000000000098')),
      ('{}'::jsonb), (jsonb_build_object('nMasterid', '')), (jsonb_build_object('nMasterid', 'x')),
      (jsonb_build_object('nMasterid', 'null')), (jsonb_build_object('nMasterid', pg_temp.u(1), 'pageSize', 'abc', 'nRoleid', 'x')),
      (jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', pg_temp.c(1)))) t(v) LOOP
    PERFORM pg_temp.refused('T02', x, 'Not allowed');
  END LOOP;
  r := pg_temp.one('et_global_userroles', jsonb_build_object('nMasterid', pg_temp.u(10)));
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR (r->>'nTotal')::int IS DISTINCT FROM 13 THEN RAISE EXCEPTION 'FAIL T02 second super admin: %', r; END IF;
  RAISE NOTICE 'PASS T02 super admin only: 10 callers refused with Not allowed (non-admin, disabled, unknown, missing / empty / malformed actor, admin check before argument checks), nothing written; a second super admin allowed';
END $test$;

DO $test$
DECLARE r jsonb; e jsonb; all13 text[] := ARRAY['u0/c3', 'u1/c1', 'u1/c2', 'u2/c1', 'u2/c3', 'u3/c1', 'u4/c1', 'u5/c2', 'u8/c1', 'u9/c3', 'u10/c2', 'u11/c3', 'u11/c2'];
BEGIN
  -- T03 no filter: the one-row envelope with exactly these keys; 13 person-case rows in the stable order (first name,
  --     last name, email letter case ignored, then case name: Lou's Epsilon before Gamma); defaults page 1 / 50; every row
  --     with exactly these keys and the right values.
  r := pg_temp.list('T03', '{}');
  IF (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(r) k) IS DISTINCT FROM
     pg_temp.sorted(ARRAY['msg', 'value', 'nTotal', 'nPageNumber', 'nPageSize', 'jRows']) THEN
    RAISE EXCEPTION 'FAIL T03 envelope keys %', r;
  END IF;
  IF jsonb_typeof(r->'nTotal') <> 'number' OR jsonb_typeof(r->'jRows') <> 'array' OR (r->>'nPageNumber')::int <> 1 OR (r->>'nPageSize')::int <> 50 THEN
    RAISE EXCEPTION 'FAIL T03 envelope %', r;
  END IF;
  PERFORM pg_temp.expect('T03', r, 13, all13);
  FOR e IN SELECT v FROM jsonb_array_elements(r->'jRows') v LOOP
    IF (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(e) k) IS DISTINCT FROM
       pg_temp.sorted(ARRAY['nUserid', 'cFname', 'cLname', 'cEmail', 'bSuperAdmin', 'cUserStatus', 'nCaseid', 'cCasename', 'cCaseno',
                            'nTeamid', 'cTeamname', 'nRoleid', 'cRole', 'cRoleKind']) THEN
      RAISE EXCEPTION 'FAIL T03 row keys %', e;
    END IF;
    IF jsonb_typeof(e->'bSuperAdmin') <> 'boolean' THEN RAISE EXCEPTION 'FAIL T03 bSuperAdmin not boolean %', e; END IF;
  END LOOP;
  IF pg_temp.row_of(r, 1, 2) IS DISTINCT FROM jsonb_build_object(
       'nUserid', pg_temp.u(1), 'cFname', 'Bob', 'cLname', 'Baker', 'cEmail', 'bob@example.test', 'bSuperAdmin', false,
       'cUserStatus', 'enabled', 'nCaseid', pg_temp.c(2), 'cCasename', 'Gamma v Delta', 'cCaseno', 'C2',
       'nTeamid', '30000000-0000-4000-8000-000000000021', 'cTeamname', 'Claimant', 'nRoleid', pg_temp.r('gp'),
       'cRole', 'Paralegal', 'cRoleKind', 'global') THEN
    RAISE EXCEPTION 'FAIL T03 u1/c2 %', pg_temp.row_of(r, 1, 2);
  END IF;
  IF pg_temp.row_of(r, 0, 3) IS DISTINCT FROM jsonb_build_object(
       'nUserid', pg_temp.u(0), 'cFname', 'Ada', 'cLname', 'Admin', 'cEmail', 'ada.admin@example.test', 'bSuperAdmin', true,
       'cUserStatus', 'enabled', 'nCaseid', pg_temp.c(3), 'cCasename', 'Epsilon', 'cCaseno', 'C3',
       'nTeamid', '30000000-0000-4000-8000-000000000031', 'cTeamname', 'Claimant', 'nRoleid', pg_temp.r('ca'),
       'cRole', 'Case Admin', 'cRoleKind', 'default') THEN
    RAISE EXCEPTION 'FAIL T03 u0/c3 %', pg_temp.row_of(r, 0, 3);
  END IF;
  IF pg_temp.row_of(r, 3, 1)->>'cRoleKind' IS DISTINCT FROM 'case' OR pg_temp.row_of(r, 3, 1)->>'cRole' IS DISTINCT FROM 'Junior Counsel'
     OR pg_temp.row_of(r, 3, 1)->>'nRoleid' IS DISTINCT FROM pg_temp.r('jc')::text THEN
    RAISE EXCEPTION 'FAIL T03 u3/c1 %', pg_temp.row_of(r, 3, 1);
  END IF;
  RAISE NOTICE 'PASS T03 no filter: envelope { msg, value, nTotal 13, nPageNumber 1, nPageSize 50, jRows }; 13 rows in name / email / case-name order (letter case ignored); 14 keys per row; values of u1/c2 (global), u0/c3 (default, super admin), u3/c1 (case)';
END $test$;

DO $test$
DECLARE r jsonb;
BEGIN
  -- T04 filters. cSearch: trimmed, letter case ignored, part of "first last" or of the email; % and _ are plain
  --     characters (u9's email danxdrew does not match dan_d; only u4's email holds %). nRoleid: a default, the global,
  --     the case and the legacy role (the listed row's role: u8's older Default User row does not count). nCaseid,
  --     a case that does not exist, and the filters combined.
  PERFORM pg_temp.expect('T04 BOB', pg_temp.list('T04', '{"cSearch": "BOB"}'), 2, ARRAY['u1/c1', 'u1/c2']);
  PERFORM pg_temp.expect('T04 full name', pg_temp.list('T04', '{"cSearch": "bob baker"}'), 2, ARRAY['u1/c1', 'u1/c2']);
  PERFORM pg_temp.expect('T04 trimmed', pg_temp.list('T04', '{"cSearch": "  carol  "}'), 2, ARRAY['u2/c1', 'u2/c3']);
  PERFORM pg_temp.expect('T04 last name', pg_temp.list('T04', '{"cSearch": "lane"}'), 2, ARRAY['u11/c3', 'u11/c2']);
  PERFORM pg_temp.expect('T04 email', pg_temp.list('T04', '{"cSearch": "KIM@EXAMPLE"}'), 1, ARRAY['u10/c2']);
  PERFORM pg_temp.expect('T04 every email', pg_temp.list('T04', '{"cSearch": "example.test"}'), 13,
    ARRAY['u0/c3', 'u1/c1', 'u1/c2', 'u2/c1', 'u2/c3', 'u3/c1', 'u4/c1', 'u5/c2', 'u8/c1', 'u9/c3', 'u10/c2', 'u11/c3', 'u11/c2']);
  PERFORM pg_temp.expect('T04 underscore', pg_temp.list('T04', '{"cSearch": "dan_d"}'), 1, ARRAY['u3/c1']);
  PERFORM pg_temp.expect('T04 percent', pg_temp.list('T04', '{"cSearch": "%"}'), 1, ARRAY['u4/c1']);
  PERFORM pg_temp.expect('T04 quote', pg_temp.list('T04', jsonb_build_object('cSearch', 'o''brien')), 0, '{}');
  PERFORM pg_temp.expect('T04 no match', pg_temp.list('T04', '{"cSearch": "zzz"}'), 0, '{}');
  PERFORM pg_temp.expect('T04 empty search', pg_temp.list('T04', '{"cSearch": ""}'), 13,
    ARRAY['u0/c3', 'u1/c1', 'u1/c2', 'u2/c1', 'u2/c3', 'u3/c1', 'u4/c1', 'u5/c2', 'u8/c1', 'u9/c3', 'u10/c2', 'u11/c3', 'u11/c2']);
  PERFORM pg_temp.expect('T04 Default User', pg_temp.list('T04', jsonb_build_object('nRoleid', pg_temp.r('du'))), 4, ARRAY['u2/c1', 'u4/c1', 'u5/c2', 'u9/c3']);
  PERFORM pg_temp.expect('T04 Case Admin', pg_temp.list('T04', jsonb_build_object('nRoleid', pg_temp.r('ca'))), 3, ARRAY['u0/c3', 'u1/c1', 'u10/c2']);
  PERFORM pg_temp.expect('T04 Witness', pg_temp.list('T04', jsonb_build_object('nRoleid', pg_temp.r('wi'))), 1, ARRAY['u8/c1']);
  PERFORM pg_temp.expect('T04 global', pg_temp.list('T04', jsonb_build_object('nRoleid', pg_temp.r('gp'))), 1, ARRAY['u1/c2']);
  PERFORM pg_temp.expect('T04 case role', pg_temp.list('T04', jsonb_build_object('nRoleid', pg_temp.r('jc'))), 1, ARRAY['u3/c1']);
  PERFORM pg_temp.expect('T04 legacy role', pg_temp.list('T04', jsonb_build_object('nRoleid', pg_temp.r('lg'))), 1, ARRAY['u11/c2']);
  PERFORM pg_temp.expect('T04 unknown role', pg_temp.list('T04', jsonb_build_object('nRoleid', '40000000-0000-4000-8000-000000000077')), 0, '{}');
  PERFORM pg_temp.expect('T04 c2', pg_temp.list('T04', jsonb_build_object('nCaseid', pg_temp.c(2))), 4, ARRAY['u1/c2', 'u5/c2', 'u10/c2', 'u11/c2']);
  PERFORM pg_temp.expect('T04 missing case', pg_temp.list('T04', jsonb_build_object('nCaseid', '20000000-0000-4000-8000-000000000099')), 0, '{}');
  PERFORM pg_temp.expect('T04 combined', pg_temp.list('T04', jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.r('du'), 'cSearch', 'CAROL')), 1, ARRAY['u2/c1']);
  PERFORM pg_temp.expect('T04 combined none', pg_temp.list('T04', jsonb_build_object('nCaseid', pg_temp.c(1), 'cSearch', 'kim')), 0, '{}');
  PERFORM pg_temp.expect('T04 empty ids', pg_temp.list('T04', '{"nRoleid": "", "nCaseid": "", "cSearch": "carol"}'), 2, ARRAY['u2/c1', 'u2/c3']);
  PERFORM pg_temp.expect('T04 null ids', pg_temp.list('T04', '{"nRoleid": null, "nCaseid": null, "cSearch": null}'), 13,
    ARRAY['u0/c3', 'u1/c1', 'u1/c2', 'u2/c1', 'u2/c3', 'u3/c1', 'u4/c1', 'u5/c2', 'u8/c1', 'u9/c3', 'u10/c2', 'u11/c3', 'u11/c2']);
  RAISE NOTICE 'PASS T04 filters: search (case, trim, full name, last name, email, %% and _ literal, quote, none, empty), role (default, global, case, legacy, unknown), case (existing, missing), combined, empty / null ids = no filter';
END $test$;

DO $test$
DECLARE r jsonb; all13 text[] := ARRAY['u0/c3', 'u1/c1', 'u1/c2', 'u2/c1', 'u2/c3', 'u3/c1', 'u4/c1', 'u5/c2', 'u8/c1', 'u9/c3', 'u10/c2', 'u11/c3', 'u11/c2'];
BEGIN
  -- T05 paging: pages of 5 are consecutive slices of the full order, the total on every page; a page past the end is
  --     empty and still reports the total; pageSize over 100 is capped at 100; '' = the default; numbers as JSON numbers
  --     or digit strings; a very large page number does not overflow; filters page too.
  r := pg_temp.list('T05', '{"pageSize": 5}');
  PERFORM pg_temp.expect('T05 p1', r, 13, all13[1:5]);
  IF (r->>'nPageNumber')::int <> 1 OR (r->>'nPageSize')::int <> 5 THEN RAISE EXCEPTION 'FAIL T05 p1 envelope %', r; END IF;
  r := pg_temp.list('T05', '{"pageNumber": 2, "pageSize": 5}');
  PERFORM pg_temp.expect('T05 p2', r, 13, all13[6:10]);
  r := pg_temp.list('T05', '{"pageNumber": "3", "pageSize": "5"}');
  PERFORM pg_temp.expect('T05 p3', r, 13, all13[11:13]);
  IF (r->>'nPageNumber')::int <> 3 OR (r->>'nPageSize')::int <> 5 THEN RAISE EXCEPTION 'FAIL T05 p3 envelope %', r; END IF;
  r := pg_temp.list('T05', '{"pageNumber": 4, "pageSize": 5}');
  PERFORM pg_temp.expect('T05 p4', r, 13, '{}');
  IF r->'jRows' <> '[]'::jsonb THEN RAISE EXCEPTION 'FAIL T05 p4 jRows %', r->'jRows'; END IF;
  r := pg_temp.list('T05', '{"pageSize": 101}');
  PERFORM pg_temp.expect('T05 cap', r, 13, all13);
  IF (r->>'nPageSize')::int <> 100 THEN RAISE EXCEPTION 'FAIL T05 pageSize 101 not capped: %', r->'nPageSize'; END IF;
  r := pg_temp.list('T05', '{"pageSize": "999999999"}');
  IF (r->>'nPageSize')::int <> 100 THEN RAISE EXCEPTION 'FAIL T05 pageSize 999999999 not capped: %', r->'nPageSize'; END IF;
  r := pg_temp.list('T05', '{"pageSize": 100}');
  IF (r->>'nPageSize')::int <> 100 THEN RAISE EXCEPTION 'FAIL T05 pageSize 100: %', r->'nPageSize'; END IF;
  r := pg_temp.list('T05', '{"pageNumber": "", "pageSize": ""}');
  PERFORM pg_temp.expect('T05 defaults', r, 13, all13);
  IF (r->>'nPageNumber')::int <> 1 OR (r->>'nPageSize')::int <> 50 THEN RAISE EXCEPTION 'FAIL T05 defaults %', r; END IF;
  r := pg_temp.list('T05', '{"pageNumber": " 2 ", "pageSize": "007"}');
  PERFORM pg_temp.expect('T05 spaces / zeros', r, 13, all13[8:13]);
  r := pg_temp.list('T05', '{"pageNumber": 999999999, "pageSize": 100}');
  PERFORM pg_temp.expect('T05 huge page', r, 13, '{}');
  r := pg_temp.list('T05', jsonb_build_object('nRoleid', pg_temp.r('du'), 'pageNumber', 2, 'pageSize', 3));
  PERFORM pg_temp.expect('T05 filtered page', r, 4, ARRAY['u9/c3']);
  RAISE NOTICE 'PASS T05 paging: pages of 5 = slices 1-5 / 6-10 / 11-13, page 4 empty with nTotal 13; pageSize 101 and 999999999 capped at 100; '''' = defaults 1 / 50; spaces and leading zeros; page 999999999 no overflow; a filtered page';
END $test$;

DO $test$
DECLARE x jsonb;
BEGIN
  -- T06 invalid arguments (super admin): one row { msg -1, value 'Invalid request' }, nothing written.
  FOR x IN SELECT v FROM (VALUES
      ('{"pageNumber": 0}'::jsonb), ('{"pageNumber": -1}'), ('{"pageNumber": "x"}'), ('{"pageNumber": 1.5}'),
      ('{"pageNumber": "1e2"}'), ('{"pageNumber": "1000000000"}'), ('{"pageNumber": true}'), ('{"pageNumber": [1]}'),
      ('{"pageSize": 0}'), ('{"pageSize": "abc"}'), ('{"pageSize": "10000000000"}'), ('{"pageSize": -5}'),
      ('{"nRoleid": "x"}'), ('{"nRoleid": "1234"}'), ('{"nCaseid": "not-a-uuid"}'), ('{"nCaseid": "20000000-0000-4000-8000-00000000000Z"}'),
      ('{"nCaseid": 7}')) t(v) LOOP
    PERFORM pg_temp.refused('T06', jsonb_build_object('nMasterid', pg_temp.u(0)) || x, 'Invalid request');
  END LOOP;
  RAISE NOTICE 'PASS T06 17 invalid arguments refused with Invalid request (page number / size not a whole number of 1..9 digits or below 1, ids not uuids), nothing written';
END $test$;

DO $test$
DECLARE r jsonb := pg_temp.list('T07', '{}');
BEGIN
  -- T07 disabled accounts are listed with cUserStatus 'disabled' (cStatus 'D', and NULL); everyone else 'enabled'.
  IF pg_temp.row_of(r, 4, 1)->>'cUserStatus' IS DISTINCT FROM 'disabled' OR pg_temp.row_of(r, 5, 2)->>'cUserStatus' IS DISTINCT FROM 'disabled'
     OR (SELECT count(*) FROM jsonb_array_elements(r->'jRows') e WHERE e->>'cUserStatus' = 'enabled') <> 11
     OR (SELECT count(*) FROM jsonb_array_elements(r->'jRows') e WHERE e->>'cUserStatus' = 'disabled') <> 2 THEN
    RAISE EXCEPTION 'FAIL T07 statuses %', r->'jRows';
  END IF;
  RAISE NOTICE 'PASS T07 disabled accounts listed: u4 (cStatus D) and u5 (cStatus NULL) disabled, the other 11 rows enabled';
END $test$;

DO $test$
DECLARE r jsonb := pg_temp.list('T08', '{}');
BEGIN
  -- T08 super admins' own memberships are listed, flagged bSuperAdmin (u0 in c3, u10 in c2); nobody else is flagged.
  IF (pg_temp.row_of(r, 0, 3)->>'bSuperAdmin')::boolean IS DISTINCT FROM true OR (pg_temp.row_of(r, 10, 2)->>'bSuperAdmin')::boolean IS DISTINCT FROM true
     OR (SELECT count(*) FROM jsonb_array_elements(r->'jRows') e WHERE (e->>'bSuperAdmin')::boolean) <> 2
     OR pg_temp.row_of(r, 10, 2)->>'cTeamname' IS DISTINCT FROM 'Respondent' THEN
    RAISE EXCEPTION 'FAIL T08 super admins %', r->'jRows';
  END IF;
  RAISE NOTICE 'PASS T08 super admins'' own memberships listed with bSuperAdmin true (u0/c3, u10/c2), no one else flagged';
END $test$;

DO $test$
DECLARE r jsonb := pg_temp.list('T09', '{}');
BEGIN
  -- T09 not listed: u6 (only an inactive membership), u7 (only a membership in a case that does not exist), u12 (no
  --     membership), the row of a user that does not exist. Searching for them finds nothing.
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(r->'jRows') e
              WHERE e->>'nUserid' IN (pg_temp.u(6)::text, pg_temp.u(7)::text, pg_temp.u(12)::text, '10000000-0000-4000-8000-000000000099')
                 OR e->>'nCaseid' = '20000000-0000-4000-8000-000000000099') THEN
    RAISE EXCEPTION 'FAIL T09 listed an inactive / orphan / missing membership: %', r->'jRows';
  END IF;
  PERFORM pg_temp.expect('T09 gina', pg_temp.list('T09', '{"cSearch": "gina"}'), 0, '{}');
  PERFORM pg_temp.expect('T09 hal', pg_temp.list('T09', '{"cSearch": "hal@"}'), 0, '{}');
  PERFORM pg_temp.expect('T09 max', pg_temp.list('T09', '{"cSearch": "max"}'), 0, '{}');
  RAISE NOTICE 'PASS T09 not listed: inactive membership (u6), case that does not exist (u7), no membership (u12), a user that does not exist';
END $test$;

DO $test$
DECLARE r jsonb := pg_temp.list('T10', jsonb_build_object('cSearch', 'ivy'));
BEGIN
  -- T10 a person with two active rows in one case (u8 in c1) is listed once, with the most recently changed row
  --     (Witness on Witnesses, not the older Default User row on Claimant).
  PERFORM pg_temp.expect('T10', r, 1, ARRAY['u8/c1']);
  IF pg_temp.row_of(r, 8, 1)->>'nRoleid' IS DISTINCT FROM pg_temp.r('wi')::text OR pg_temp.row_of(r, 8, 1)->>'cTeamname' IS DISTINCT FROM 'Witnesses'
     OR pg_temp.row_of(r, 8, 1)->>'nTeamid' IS DISTINCT FROM '30000000-0000-4000-8000-000000000013' OR pg_temp.row_of(r, 8, 1)->>'cRoleKind' IS DISTINCT FROM 'default' THEN
    RAISE EXCEPTION 'FAIL T10 %', pg_temp.row_of(r, 8, 1);
  END IF;
  RAISE NOTICE 'PASS T10 two active rows of u8 in c1: one row, the newer (Witness, Witnesses)';
END $test$;

DO $test$
DECLARE r jsonb := pg_temp.list('T11', jsonb_build_object('cSearch', 'lou'));
BEGIN
  -- T11 role kind: default / global / case (T03), and NULL for a role that is none of them (u11's Legacy Role in c2, name
  --     shown) and for a membership without a role (u11 in c3: role, name and kind NULL).
  IF pg_temp.row_of(r, 11, 2)->>'cRole' IS DISTINCT FROM 'Legacy Role' OR pg_temp.row_of(r, 11, 2)->'cRoleKind' IS DISTINCT FROM 'null'::jsonb
     OR pg_temp.row_of(r, 11, 3)->'nRoleid' IS DISTINCT FROM 'null'::jsonb OR pg_temp.row_of(r, 11, 3)->'cRole' IS DISTINCT FROM 'null'::jsonb
     OR pg_temp.row_of(r, 11, 3)->'cRoleKind' IS DISTINCT FROM 'null'::jsonb THEN
    RAISE EXCEPTION 'FAIL T11 %', r->'jRows';
  END IF;
  RAISE NOTICE 'PASS T11 role kind null for a legacy role (name shown) and for a membership without a role';
END $test$;

-- T12 no cross-effect: every call above (T02-T11, about 70) left every row of every table exactly as it was; and the
--     function cannot write at all (STABLE: PostgreSQL refuses a write inside it; checked in T01).
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_before_calls) THEN RAISE EXCEPTION 'FAIL T12 a call changed a row'; END IF;
  RAISE NOTICE 'PASS T12 no row of any table changed by the calls of T02-T11';
END $$;

-- U1 the up script loaded a second time changes no row and no body.
CREATE TEMP TABLE t_mid AS SELECT pg_temp.snap() AS s, pg_temp.bodies() AS b;
\ir 2026-12-04e_user_roles_list.up.sql
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL U1 a second load changed a row'; END IF;
  IF pg_temp.bodies() IS DISTINCT FROM (SELECT b FROM t_mid) THEN RAISE EXCEPTION 'FAIL U1 a second load changed a body'; END IF;
  RAISE NOTICE 'PASS U1 the up script loaded twice: no row and no body changed';
END $$;

-- DE D's rollback while this migration is applied: refused by D's release-order check (et_global_userroles reads
--    "GlobalRole"), even with D's drop confirmation set, and nothing changed. This rollback must run first.
SELECT set_config('etabella.drop_global_roles', 'yes', false) AS drop_global_roles;
CALL pg_temp.mark('DE');
\echo 'DE: loading the rollback of 2026-12-04d_global_roles while this migration is applied. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
\echo 'DE: end of the expected ERROR lines.'
CALL pg_temp.same('DE', 'D''s rollback while E is applied: refused (release order), nothing changed');
SELECT set_config('etabella.drop_global_roles', '', false) AS drop_global_roles;

-- G3 this rollback over a body this script did not write: refused, the changed body and every row kept.
CALL pg_temp.mark('G3', 'public.et_global_userroles(json, refcursor)');
\echo 'G3: loading the rollback over a changed et_global_userroles. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04e_user_roles_list.down.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('G3', 'rollback over a changed et_global_userroles: refused, every body and row kept');

-- G4 this rollback with the function missing (renamed aside for the check, then renamed back): refused.
ALTER FUNCTION public.et_global_userroles(json, refcursor) RENAME TO et_global_userroles_g4;
CALL pg_temp.mark('G4');
\echo 'G4: loading the rollback with no et_global_userroles(json, refcursor). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04e_user_roles_list.down.sql
\set ON_ERROR_STOP on
\echo 'G4: end of the expected ERROR lines.'
CALL pg_temp.same('G4', 'rollback with et_global_userroles missing: refused, nothing changed');
ALTER FUNCTION public.et_global_userroles_g4(json, refcursor) RENAME TO et_global_userroles;

-- RO release order: while another function still calls et_global_userroles (here a stand-in that names it in upper
--    case, to show the check ignores letter case), the rollback must refuse and change nothing. The stand-in is dropped
--    afterwards (a function this test created; no data).
CREATE FUNCTION public.t14b_probe() RETURNS refcursor LANGUAGE plpgsql AS $$
BEGIN RETURN PUBLIC.ET_GLOBAL_USERROLES('{}'::json, 't14b_probe'); END $$;
CALL pg_temp.mark('RO');
\echo 'RO: loading the rollback while public.t14b_probe() calls et_global_userroles. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04e_user_roles_list.down.sql
\set ON_ERROR_STOP on
\echo 'RO: end of the expected ERROR lines.'
CALL pg_temp.same('RO', 'rollback while another function calls et_global_userroles: refused, nothing changed');
DROP FUNCTION public.t14b_probe();

-- D2 the rollback: et_global_userroles is gone; every other function's text and every row of every table unchanged.
CREATE TEMP TABLE t_d2 AS SELECT pg_temp.snap() AS s, pg_temp.bodies() AS b, pg_temp.src('public.et_global_userroles(json, refcursor)') AS e;
\ir 2026-12-04e_user_roles_list.down.sql
DO $$ BEGIN
  IF to_regprocedure('public.et_global_userroles(json, refcursor)') IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 the function is still there'; END IF;
  IF pg_temp.bodies() IS DISTINCT FROM (SELECT b - 'et_global_userroles(json,refcursor)' FROM t_d2) THEN RAISE EXCEPTION 'FAIL D2 another function changed'; END IF;
  IF pg_temp.snap() <> (SELECT s FROM t_d2) THEN RAISE EXCEPTION 'FAIL D2 the rollback changed a row'; END IF;
  RAISE NOTICE 'PASS D2 rollback: et_global_userroles dropped, no other function and no row changed';
END $$;

-- D3 the up script again after the rollback: the same body as the first load, no row changed.
\ir 2026-12-04e_user_roles_list.up.sql
DO $$ BEGIN
  IF pg_temp.src('public.et_global_userroles(json, refcursor)') IS DISTINCT FROM (SELECT e FROM t_d2) THEN
    RAISE EXCEPTION 'FAIL D3 the body after up / down / up differs from the first load';
  END IF;
  IF pg_temp.bodies() IS DISTINCT FROM (SELECT b FROM t_d2) THEN RAISE EXCEPTION 'FAIL D3 the functions differ from before the rollback'; END IF;
  IF pg_temp.snap() <> (SELECT s FROM t_d2) THEN RAISE EXCEPTION 'FAIL D3 a row changed'; END IF;
  RAISE NOTICE 'PASS D3 up after the rollback: the same body as the first load, no row changed';
END $$;
\echo ALL USER ROLE LIST CHECKS PASSED
