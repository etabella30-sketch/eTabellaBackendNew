-- 2026-12-08c_team_default_role.test.sql
--
-- Scratch-database test of 2026-12-08c_team_default_role.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * The fixture is the one of 2026-12-08_user_permission_override.test.sql (same tables, roles, modules, cases, teams,
--     users, helpers; migrations A to E, 2026-12-06e, 2026-12-06f loaded in release order), plus the two columns
--     et_teambuilder 'E' writes, more users, the sp-audit bodies of et_teams and et_combo_teams, then Migration A
--     (2026-12-08_user_permission_override.up.sql) and Migration B (2026-12-08b_override_survives_role_writes.up.sql).
--       GB   the up script before Migration B: refused;
--       G0   the up script on a database the guard does not expect: refused;
--       G1a..G1e  the up script over a foreign body of each of the five replaced functions: refused, the body kept;
--       G1f  the up script over a foreign et_team_default_role: refused;
--       G2   the up script while a column of that name already exists: refused;
--       U01  the up script: the column, six hashes, no other function and no row changed; a second run changes nothing;
--       CY   up / down / up: every row and function equal before up and after down;
--       S30  et_teams / et_combo_teams: old columns identical, plus nDefaultRoleid;
--       S22  (T06) et_teambuilder: key absent = unchanged, null = cleared, a role = stored;
--       S27  et_teambuilder refusals ('Invalid role', nothing written); Case Admin only by a super admin;
--       S23  (T07, T08) a new member with no role gets the team's default role and its permissions; five in one call;
--       S25  a role that is sent wins;
--       S24  a default role that is no longer valid: lists show NULL, new members fall back to today's behaviour;
--       S26  (T10) changing the default role changes no existing member; a moved member keeps their role;
--       S28  et_user_team_management: new member with no role sent;
--       S29  (T09) an individual change on one member of the team; drift empty;
--       U    the up script again at the end: nothing changed;
--       G3   the rollback over a changed body: refused;  RO  the rollback while another function reads the column: refused;
--       D1   the rollback without the session setting: refused; with it: bodies back, function and column gone;
--       D2   the up script again: the same hashes.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-08c_team_default_role.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'team default role test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'team default role test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump 2026-10-02 plus later migrations), cut down to what the functions touch
-- plus the keys (the fixture tables of 2026-12-04e_user_roles_list.test.sql).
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

-- The five default roles.
INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'Case Admin', 'A', 1),
  ('acbac68b-0921-457d-8a6a-543197cfa312', 'Default User', 'A', 2),
  ('b1316999-8cc8-44e1-973c-04febcdc782b', 'Witness', 'A', 3),
  ('e286a210-e979-4491-a537-c8021976f657', 'Expert Witness', 'A', 4),
  ('dd234aaf-82bb-475c-a5e4-777f6a347039', 'Presenter', 'A', 5);

-- The 16 modules, nPMid = cType as in production, and one PermissionDefault row per default role and module.
-- Witness: denied everything but FDW (6) and VC (16). Default User: denied PT (5), UM (8), RT (15).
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
--   u0 Ada Admin: super admin, the actor, in no case;
--   u1..u5 W1..W5: Witness in c1;  u6: Default User in c1;
--   u7: two active rows in c1 (Witness on Witnesses, Default User on Claimant);
--   u8: Default User in c2 only (a user of another case);  u9: in no case;
--   u10 Kim Kerr: a super admin who is a member of c1 (Case Admin);
--   u11: only an INACTIVE row in c1 (Witness): a row in the case, so individual changes may be recorded.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  ('10000000-0000-4000-8000-000000000000', 'Ada', 'Admin', 'ada.admin@example.test', true, 'A'),
  ('10000000-0000-4000-8000-000000000001', 'Wit', 'One', 'w1@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000002', 'Wit', 'Two', 'w2@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000003', 'Wit', 'Three', 'w3@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000004', 'Wit', 'Four', 'w4@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000005', 'Wit', 'Five', 'w5@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000006', 'Dee', 'Default', 'dee@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000007', 'Tom', 'Tworoles', 'tom@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000008', 'Ivy', 'Other', 'ivy@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000009', 'Jon', 'Nocase', 'jon@example.test', false, 'A'),
  ('10000000-0000-4000-8000-000000000010', 'Kim', 'Kerr', 'kim@example.test', true, 'A'),
  ('10000000-0000-4000-8000-000000000011', 'Lou', 'Left', 'lou@example.test', false, 'A');

-- Cases (both seeded at creation: RolePermission holds the default denials) and teams.
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES
  ('20000000-0000-4000-8000-000000000001', 'Alpha v Beta', 'C1'),
  ('20000000-0000-4000-8000-000000000002', 'Gamma v Delta', 'C2');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag") VALUES
  ('30000000-0000-4000-8000-000000000011', '20000000-0000-4000-8000-000000000001', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000013', '20000000-0000-4000-8000-000000000001', 'Witnesses', 'W'),
  ('30000000-0000-4000-8000-000000000021', '20000000-0000-4000-8000-000000000002', 'Claimant', 'C');
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
SELECT pd."nPMid", 'R', c."nCaseid", pd."nRoleid", now()
  FROM public."PermissionDefault" pd CROSS JOIN public."CaseMaster" c WHERE pd."bStatus" = false;

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 23) = 'etabella_scratch_roles_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;
-- Release order: A, B, C, D, E, then 2026-12-06e and 2026-12-06f, each over the sp-audit bodies its drift guard needs;
-- then the sp-audit body of et_pm_user_modules (no migration replaced it before this one).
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
\ir 2026-12-04d_global_roles.up.sql
\ir 2026-12-04e_user_roles_list.up.sql
\ir 2026-12-06e_case_admin_target_team.up.sql
\ir ../../sp-audit/sp/public/et_teambuilder.sql
\ir 2026-12-06f_teambuilder_case_scope.up.sql
\ir ../../sp-audit/sp/public/et_pm_user_modules.sql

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
-- Every row of EVERY table of the public schema: table name -> hash of its rows (a new or dropped table shows too).
CREATE FUNCTION pg_temp.snap() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_object_agg(c.relname, pg_temp.tmd5(c.relname)), '{}'::jsonb)
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') $$;
-- Every function of the public schema: signature -> the hash of its body as the drift guards take it (runs of white
-- space count as one space: this migration's files have LF line ends, the older ones CRLF, so a body the down script
-- restores differs from the loaded one in its line ends only).
CREATE FUNCTION pg_temp.bodies() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_object_agg(p.oid::regprocedure::text, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g')))), '{}'::jsonb)
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' $$;
CREATE FUNCTION pg_temp.src(p_sig text) RETURNS text LANGUAGE sql AS $$
  SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure(p_sig) $$;
CREATE FUNCTION pg_temp.h(p_sig text) RETURNS text LANGUAGE sql AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure(p_sig) $$;
CREATE FUNCTION pg_temp.set_body(p_sig text, p_src text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
  SELECT n.nspname, p.proname, pg_get_function_arguments(p.oid) AS args, pg_get_function_result(p.oid) AS res, l.lanname,
         CASE p.provolatile WHEN 's' THEN 'STABLE' WHEN 'i' THEN 'IMMUTABLE' ELSE 'VOLATILE' END AS vol
    INTO STRICT r
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
   WHERE p.oid = to_regprocedure(p_sig);
  EXECUTE format('CREATE OR REPLACE FUNCTION %I.%I(%s) RETURNS %s LANGUAGE %I %s AS %L', r.nspname, r.proname, r.args, r.res, r.lanname, r.vol, p_src);
END $$;
-- Everything a script could change: every function's text and every row of every table.
CREATE FUNCTION pg_temp.state() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('bodies', pg_temp.bodies(), 'rows', pg_temp.snap()) $$;
-- What differs between two states: function signatures and table names.
CREATE FUNCTION pg_temp.diff(a jsonb, b jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(DISTINCT x.k, ', ') FROM (
    SELECT g || ':' || e.key AS k FROM unnest(ARRAY['bodies', 'rows']) g, jsonb_each(a->g) e WHERE e.value IS DISTINCT FROM b->g->e.key
    UNION ALL
    SELECT g || ':' || e.key FROM unnest(ARRAY['bodies', 'rows']) g, jsonb_each(b->g) e WHERE e.value IS DISTINCT FROM a->g->e.key) x $$;
-- mark(label[, sig]): give sig a changed body (its text with a comment line added at the top), then record the state.
-- same(label, pass): after a script load or a call that must have been refused, the state must be exactly the recorded
-- one; then sig's own text is put back.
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
DECLARE s record; st jsonb := pg_temp.state();
BEGIN
  SELECT * INTO STRICT s FROM t_state t WHERE t.label = p_label ORDER BY t.n DESC LIMIT 1;
  IF st IS DISTINCT FROM s.st THEN
    RAISE EXCEPTION 'FAIL % it was not refused, or changed something: %', p_label, pg_temp.diff(s.st, st);
  END IF;
  IF s.sig IS NOT NULL THEN PERFORM pg_temp.set_body(s.sig, s.was); END IF;
  RAISE NOTICE 'PASS % %: OK', p_label, p_pass;
END $$;
-- tri(): the checksum of S33: every row of "UserPermission", "RolePermission" and "TeamRelation".
CREATE FUNCTION pg_temp.tri() RETURNS text LANGUAGE sql AS $$
  SELECT md5(pg_temp.tmd5('UserPermission') || pg_temp.tmd5('RolePermission') || pg_temp.tmd5('TeamRelation')) $$;
-- den(n): the modules denied to user n in c1 ("UserPermission"), ascending; fails on a duplicate row.
CREATE FUNCTION pg_temp.den(n int) RETURNS int[] LANGUAGE plpgsql AS $$
DECLARE a int[]; k int;
BEGIN
  SELECT COALESCE(array_agg(DISTINCT up."nPMid" ORDER BY up."nPMid"), '{}'), count(*) INTO a, k
    FROM public."UserPermission" up WHERE up."nCaseid" = pg_temp.c(1) AND up."nUserid" = pg_temp.u(n);
  IF k <> cardinality(a) THEN RAISE EXCEPTION 'FAIL user % holds a duplicate "UserPermission" row in c1', n; END IF;
  RETURN a;
END $$;
-- rest(n): everything except what belongs to user n in c1: every other table's rows, and the rows of "UserPermission",
-- "UserPermissionOverride" and "UserPermissionOverrideLog" that are not user n's rows of c1.
CREATE FUNCTION pg_temp.rest(n int) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE out jsonb := pg_temp.snap() - 'UserPermission' - 'UserPermissionOverride' - 'UserPermissionOverrideLog'; t text; h text;
BEGIN
  FOREACH t IN ARRAY ARRAY['UserPermission', 'UserPermissionOverride', 'UserPermissionOverrideLog'] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      EXECUTE format('SELECT md5(COALESCE(string_agg(x::text, ''|'' ORDER BY x::text), '''')) FROM public.%I x
                       WHERE NOT (x."nCaseid" = $1 AND x."nUserid" = $2)', t) INTO h USING pg_temp.c(1), pg_temp.u(n);
      out := out || jsonb_build_object(t, h);
    END IF;
  END LOOP;
  RETURN out;
END $$;
-- setp(n, pm, state): et_pm_user_override_set by the super admin u0 for user n in c1; the one row it answers.
CREATE FUNCTION pg_temp.setp(n int, pm int, st text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_pm_user_override_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1),
                     'nUserid', pg_temp.u(n), 'nPMid', pm, 'cState', st)) $$;
-- ans(n, pm, override, allowed): the row a successful et_pm_user_override_set answers.
CREATE FUNCTION pg_temp.ans(n int, pm int, ov text, allowed boolean) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('msg', 1, 'value', 'Updated', 'nUserid', pg_temp.u(n), 'nPMid', pm, 'cOverride', ov, 'bValue', allowed) $$;
-- The next helpers are SQL functions that read this migration's objects, which do not exist yet: not checked at creation.
SET check_function_bodies = off;
-- ov(n): user n's rows of "UserPermissionOverride" in c1 as 'pm:allow|deny:active|inactive', ascending.
CREATE FUNCTION pg_temp.ov(n int) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(o."nPMid" || ':' || CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END || ':'
                            || CASE WHEN o."bActive" THEN 'active' ELSE 'inactive' END ORDER BY o."nPMid"), '{}')
    FROM public."UserPermissionOverride" o WHERE o."nCaseid" = pg_temp.c(1) AND o."nUserid" = pg_temp.u(n) $$;
-- lg(n): user n's rows of "UserPermissionOverrideLog" in c1 as 'pm:action' ('-' for no module), oldest first; fails when
-- a row was not written by u0.
CREATE FUNCTION pg_temp.lg(n int) RETURNS text[] LANGUAGE plpgsql AS $$
DECLARE a text[];
BEGIN
  IF EXISTS (SELECT 1 FROM public."UserPermissionOverrideLog" l
              WHERE l."nCaseid" = pg_temp.c(1) AND l."nUserid" = pg_temp.u(n) AND l."nMasterid" IS DISTINCT FROM pg_temp.u(0)) THEN
    RAISE EXCEPTION 'FAIL a log row of user % was not written for nMasterid u0', n;
  END IF;
  SELECT COALESCE(array_agg(COALESCE(l."nPMid"::text, '-') || ':' || l."cAction" ORDER BY l."dLogDt", l."cAction"), '{}') INTO a
    FROM public."UserPermissionOverrideLog" l WHERE l."nCaseid" = pg_temp.c(1) AND l."nUserid" = pg_temp.u(n);
  RETURN a;
END $$;
-- drift(): et_user_override_drift(c1) as 'uN:pm:problem', ascending.
CREATE FUNCTION pg_temp.drift() RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg('u' || right(d."nUserid"::text, 2)::int || ':' || d."nPMid" || ':' || d."cProblem"
                            ORDER BY d."nUserid", d."nPMid"), '{}')
    FROM public.et_user_override_drift(pg_temp.c(1)) d $$;
SET check_function_bodies = on;
-- legacy(n, pm, allowed): the per-user branch of et_pm_update_modules (2026-12-04b), which knows nothing about individual
-- changes: the test uses it to make a mismatch on purpose.
CREATE FUNCTION pg_temp.legacy(n int, pm int, allowed boolean) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1),
                     'nUserid', pg_temp.u(n), 'nPMid', pm, 'bValue', allowed)) $$;

-- Memberships, and each member's "UserPermission" rows = the denials of their role(s) in the case, each module once.
DO $setup$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b';
  tc1 uuid := '30000000-0000-4000-8000-000000000011'; tw1 uuid := '30000000-0000-4000-8000-000000000013';
  tc2 uuid := '30000000-0000-4000-8000-000000000021';
BEGIN
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt") VALUES
    (pg_temp.c(1), tw1, pg_temp.u(1), wi, 'A', '2026-12-01'),
    (pg_temp.c(1), tw1, pg_temp.u(2), wi, 'A', '2026-12-01'),
    (pg_temp.c(1), tw1, pg_temp.u(3), wi, 'A', '2026-12-01'),
    (pg_temp.c(1), tw1, pg_temp.u(4), wi, 'A', '2026-12-01'),
    (pg_temp.c(1), tw1, pg_temp.u(5), wi, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(6), du, 'A', '2026-12-01'),
    (pg_temp.c(1), tw1, pg_temp.u(7), wi, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(7), du, 'A', '2026-06-01'),
    (pg_temp.c(2), tc2, pg_temp.u(8), du, 'A', '2026-12-01'),
    (pg_temp.c(1), tc1, pg_temp.u(10), ca, 'A', '2026-12-01'),
    (pg_temp.c(1), tw1, pg_temp.u(11), wi, 'I', '2026-12-01');
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
  SELECT DISTINCT d."nPMid", 'R', tr."nCaseid", tr."nUserid", now()
    FROM public."TeamRelation" tr CROSS JOIN LATERAL public.et_role_denials(tr."nCaseid", tr."nRoleid") d;
END $setup$;

-- ---------------------------------------------------------------------------------------------------------------------
-- This migration's own fixture additions, helpers and tests.
-- "TeamMaster" as in etabella_tech_uuid has these two columns too (et_teambuilder 'E' writes them).
ALTER TABLE public."TeamMaster" ADD COLUMN "dUpdateDt" timestamp without time zone, ADD COLUMN "nUpdateId" uuid;
-- More people who are in no case yet (u12 .. u29): the new members of the tests below.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus")
SELECT ('10000000-0000-4000-8000-0000000000' || n)::uuid, 'New', 'Member ' || n, 'new' || n || '@example.test', false, 'A' FROM generate_series(12, 29) n;

CREATE FUNCTION pg_temp.wi() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'b1316999-8cc8-44e1-973c-04febcdc782b'::uuid $$;
CREATE FUNCTION pg_temp.du() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'acbac68b-0921-457d-8a6a-543197cfa312'::uuid $$;
CREATE FUNCTION pg_temp.ca() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid $$;
CREATE FUNCTION pg_temp.tw1() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000013'::uuid $$;
CREATE FUNCTION pg_temp.tc1() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000011'::uuid $$;
CREATE FUNCTION pg_temp.w() RETURNS int[] LANGUAGE sql IMMUTABLE AS $$ SELECT ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15] $$;
-- ok(label, row, value): a one-row answer { msg 1, value }.
CREATE FUNCTION pg_temp.ok(p_label text, r jsonb, p_value text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' OR (p_value IS NOT NULL AND r->>'value' IS DISTINCT FROM p_value) THEN
    RAISE EXCEPTION 'FAIL % answered % (expected msg 1, value %)', p_label, r, p_value;
  END IF;
END $$;
-- no(label, fn, body, value): a refused call: one row { msg -1, value } and NOTHING written anywhere.
CREATE FUNCTION pg_temp.no(p_label text, p_fn text, body jsonb, p_value text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE before jsonb := pg_temp.state(); r jsonb := pg_temp.one(p_fn, body);
BEGIN
  IF r IS DISTINCT FROM jsonb_build_object('msg', -1, 'value', p_value) THEN
    RAISE EXCEPTION 'FAIL % % % -> % (expected msg -1, value %)', p_label, p_fn, body, r, p_value;
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL % refused but changed something: %', p_label, pg_temp.diff(before, pg_temp.state()); END IF;
END $$;
-- Names of the roles and teams the test makes.
CREATE TEMP TABLE t_role (name text PRIMARY KEY, id uuid NOT NULL);
CREATE TEMP TABLE t_team (name text PRIMARY KEY, id uuid NOT NULL);
CREATE FUNCTION pg_temp.r(p_name text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE x uuid; BEGIN SELECT id INTO STRICT x FROM t_role WHERE name = p_name; RETURN x; END $$;
CREATE FUNCTION pg_temp.t(p_name text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE x uuid; BEGIN SELECT id INTO STRICT x FROM t_team WHERE name = p_name; RETURN x; END $$;
-- mkrole(name, case, copy): a custom role of a case through et_case_rolebuilder.  rmrole(name, case): removes it.
CREATE FUNCTION pg_temp.mkrole(p_name text, p_case int, p_copy uuid) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.one('et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(p_case), 'permission', 'N', 'cRole', p_name, 'nCopyRoleid', p_copy));
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'nRoleid' IS NULL THEN RAISE EXCEPTION 'setup: role % not created: %', p_name, r; END IF;
  INSERT INTO t_role VALUES (p_name, (r->>'nRoleid')::uuid);
END $$;
CREATE FUNCTION pg_temp.rmrole(p_name text, p_case int) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.one('et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(p_case), 'permission', 'D', 'nRoleid', pg_temp.r(p_name)));
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' OR public.et_role_valid_for_case(pg_temp.r(p_name), pg_temp.c(p_case)) THEN RAISE EXCEPTION 'setup: role % not removed: %', p_name, r; END IF;
END $$;
-- tb(actor, body): et_teambuilder in c1.  mkteam(name[, extra]): a new team of c1, remembered by name.
CREATE FUNCTION pg_temp.tb(actor int, body jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_teambuilder', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1)) || body) $$;
CREATE FUNCTION pg_temp.mkteam(p_name text, extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.tb(0, jsonb_build_object('permission', 'N', 'cTeamname', p_name, 'cClr', 'blue') || extra);
BEGIN
  IF r - 'nTeamid' IS DISTINCT FROM '{"msg": 1, "value": "Team created successful"}'::jsonb OR r->>'nTeamid' IS NULL THEN
    RAISE EXCEPTION 'FAIL team % not created, or another answer: %', p_name, r;
  END IF;
  INSERT INTO t_team VALUES (p_name, (r->>'nTeamid')::uuid);
  RETURN r;
END $$;
-- edteam(actor, name, extra): et_teambuilder 'E' of a team of c1 (name and colour re-sent as they are, as the screen does).
CREATE FUNCTION pg_temp.edteam(actor int, p_name text, extra jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.tb(actor, jsonb_build_object('permission', 'E', 'nTeamid', pg_temp.t(p_name),
           'cTeamname', (SELECT tm."cTeamname" FROM public."TeamMaster" tm WHERE tm."nTeamid" = pg_temp.t(p_name)),
           'cClr', (SELECT tm."cClr" FROM public."TeamMaster" tm WHERE tm."nTeamid" = pg_temp.t(p_name))) || extra) $$;
-- dflt(role): the json key as the screen sends it (a role id, or null to clear).
CREATE FUNCTION pg_temp.dflt(p_role uuid) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('nDefaultRoleid', p_role) $$;
-- rden(role): the role's denials in c1, ascending.   rl(n): user n's role in c1 (fails unless exactly one).
CREATE FUNCTION pg_temp.rden(p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(d."nPMid" ORDER BY d."nPMid"), '{}') FROM public.et_role_denials(pg_temp.c(1), p_role) d $$;
CREATE FUNCTION pg_temp.rl(n int) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE a uuid[];
BEGIN
  SELECT array_agg(DISTINCT tr."nRoleid") INTO a FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = pg_temp.u(n);
  IF a IS NULL OR cardinality(a) <> 1 THEN RAISE EXCEPTION 'FAIL user % holds % roles in c1', n, COALESCE(cardinality(a), 0); END IF;
  RETURN a[1];
END $$;
-- tm(n): the team of user n in c1.
CREATE FUNCTION pg_temp.tm(n int) RETURNS uuid LANGUAGE sql AS $$
  SELECT (array_agg(tr."nTeamid"))[1] FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = pg_temp.u(n) $$;
-- jusers(new, team[, r[, move]]): jUsers for et_admin_case_teamsetup: every member of c1 on their own team (user
-- "move" on "team" instead), plus each new user on "team" (with r when given).
CREATE FUNCTION pg_temp.jusers(p_new int[], p_team uuid, p_r uuid DEFAULT NULL, p_move int DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE((SELECT jsonb_agg(jsonb_build_object('u', m.u, 't', CASE WHEN m.u = pg_temp.u(p_move) THEN p_team ELSE m.t END))
                     FROM (SELECT tr."nUserid" AS u, (array_agg(tr."nTeamid" ORDER BY tr."nTeamid"))[1] AS t
                             FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) GROUP BY tr."nUserid") m), '[]'::jsonb)
         || COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('u', pg_temp.u(n), 't', p_team, 'r', p_r))) FROM unnest(p_new) n), '[]'::jsonb) $$;
CREATE FUNCTION pg_temp.teamsetup(p_users jsonb) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.one('et_admin_case_teamsetup', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'jUsers', p_users));
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'FAIL et_admin_case_teamsetup answered %', r; END IF;
END $$;
-- utm(n, team, role): et_user_team_management for user n in c1 by the super admin u0 (role NULL = not sent).
CREATE FUNCTION pg_temp.utm(n int, p_team uuid, p_role uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('et_user_team_management', pg_temp.one('et_user_team_management', jsonb_strip_nulls(jsonb_build_object('nMasterid', pg_temp.u(0),
            'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n), 'nTeamid', p_team, 'nRoleid', p_role))), 'Success');
END $$;
-- lists(): what et_teams and et_combo_teams answer for c1: { fn: [rows sorted] }.
CREATE FUNCTION pg_temp.lists() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_object_agg(f, (SELECT COALESCE(jsonb_agg(x ORDER BY x->>'nTeamid'), '[]'::jsonb)
                                FROM jsonb_array_elements(pg_temp.call(f, jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)))) x))
    FROM unnest(ARRAY['et_teams', 'et_combo_teams']) f $$;
-- shown(team): the nDefaultRoleid et_teams and et_combo_teams show for a team of c1 (fails when the two differ or the
-- team is not listed once in each).
CREATE FUNCTION pg_temp.shown(p_team uuid) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE l jsonb := pg_temp.lists(); a jsonb; b jsonb;
BEGIN
  SELECT jsonb_agg(x) INTO a FROM jsonb_array_elements(l->'et_teams') x WHERE x->>'nTeamid' = p_team::text;
  SELECT jsonb_agg(x) INTO b FROM jsonb_array_elements(l->'et_combo_teams') x WHERE x->>'nTeamid' = p_team::text;
  IF a IS NULL OR b IS NULL OR jsonb_array_length(a) <> 1 OR jsonb_array_length(b) <> 1 OR NOT (a->0 ? 'nDefaultRoleid') OR NOT (b->0 ? 'nDefaultRoleid')
     OR a->0->'nDefaultRoleid' IS DISTINCT FROM b->0->'nDefaultRoleid' THEN
    RAISE EXCEPTION 'FAIL et_teams / et_combo_teams for team %: % / %', p_team, a, b;
  END IF;
  RETURN (a->0->>'nDefaultRoleid')::uuid;
END $$;
-- tmh(): the rows of "TeamMaster" without the new column, as a hash.
CREATE FUNCTION pg_temp.tmh() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg((to_jsonb(x) - 'nDefaultRoleid')::text, '|' ORDER BY x."nTeamid"), '')) FROM public."TeamMaster" x $$;
SET check_function_bodies = off;
-- stored(team): the column itself.
CREATE FUNCTION pg_temp.stored(p_team uuid) RETURNS uuid LANGUAGE sql AS $$
  SELECT tm."nDefaultRoleid" FROM public."TeamMaster" tm WHERE tm."nTeamid" = p_team $$;
SET check_function_bodies = on;
-- newm(label, n, role): user n is a member of c1 with exactly this role and exactly this role's denials there.
CREATE FUNCTION pg_temp.newm(p_label text, n int, p_role uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF pg_temp.rl(n) IS DISTINCT FROM p_role OR pg_temp.den(n) IS DISTINCT FROM pg_temp.rden(p_role) THEN
    RAISE EXCEPTION 'FAIL % user % holds role % and denials % (expected role % and %)', p_label, n, pg_temp.rl(n), pg_temp.den(n), p_role, pg_temp.rden(p_role);
  END IF;
END $$;

-- The hashes this migration's scripts expect (the same literals as in the up and down scripts).
CREATE TEMP TABLE t_fn (sig text PRIMARY KEY, prev text, own text NOT NULL);
INSERT INTO t_fn VALUES
  ('public.et_teambuilder(json, refcursor)', '67bec52536e781e4ae74db7f5761de34', '447eadf4b303347c716f84a19fa73865'),
  ('public.et_teams(json, refcursor)', '1f770e12ff96de58911cf9b9abd6f516', 'ea48543aece9653edf73566f3d08b69c'),
  ('public.et_combo_teams(json, refcursor)', 'f9fddfc641061c898735c9664c4d771d', '15f36b3f855c97bd050b0d597245ab70'),
  ('public.et_admin_case_teamsetup(json, refcursor)', 'b6e864b186882f3a808d41a9a4d92b0c', '961562bed59bb493fa69b00169376c4c'),
  ('public.et_user_team_management(json, refcursor)', '1e5a78653fbe31eae6f6c3b96b80c077', '9d1e170da5aace729965b2abd09ffc01'),
  ('public.et_team_default_role(uuid, uuid)', NULL, '86137b2523a90e8cfff7c7f85eb71074');

-- The sp-audit bodies of the two team lists (no migration replaced them before), then Migration A.
\ir ../../sp-audit/sp/public/et_teams.sql
\ir ../../sp-audit/sp/public/et_combo_teams.sql
\ir 2026-12-08_user_permission_override.up.sql

-- GB the up script before Migration B (2026-12-08b_override_survives_role_writes): refused, nothing changed.
CALL pg_temp.mark('GB');
\echo 'GB: loading the up script before Migration B. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'GB: end of the expected ERROR lines.'
CALL pg_temp.same('GB', 'up before Migration B: refused, nothing changed');

\ir 2026-12-08b_override_survives_role_writes.up.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'setup: a function this migration replaces does not hold its previous body: %', bad; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'TeamMaster' AND column_name = 'nDefaultRoleid') THEN RAISE EXCEPTION 'setup: the column exists before the up script ran'; END IF;
END $$;

-- Custom roles (through et_case_rolebuilder) and teams (through et_teambuilder, still the 2026-12-06f body):
--   Paralegal  c1, copied from Default User, then ED (10) denied as well: its denials differ from every default role;
--   Temp, Temp2, Gone, Idle   c1: removed or made inactive later;   Boss  c1, copied from Case Admin (based on it);
--   Clerk      c2 (a role of ANOTHER case).
--   Teams of c1: Juniors, Temps, Plain (no flag: not a witness team). The fixture's Witnesses team has cFlag 'W'.
DO $$
BEGIN
  PERFORM pg_temp.mkrole('Paralegal', 1, pg_temp.du());
  PERFORM pg_temp.mkrole('Temp', 1, pg_temp.wi());
  PERFORM pg_temp.mkrole('Temp2', 1, pg_temp.wi());
  PERFORM pg_temp.mkrole('Gone', 1, pg_temp.du());
  PERFORM pg_temp.mkrole('Idle', 1, pg_temp.du());
  PERFORM pg_temp.mkrole('Boss', 1, pg_temp.ca());
  PERFORM pg_temp.mkrole('Clerk', 2, pg_temp.du());
  PERFORM pg_temp.rmrole('Gone', 1);
  PERFORM pg_temp.ok('setup toggle', pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1),
                     'nRoleid', pg_temp.r('Paralegal'), 'nPMid', 10, 'bValue', false)), 'Updated');
  IF pg_temp.rden(pg_temp.r('Paralegal')) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN RAISE EXCEPTION 'setup: Paralegal denies %', pg_temp.rden(pg_temp.r('Paralegal')); END IF;
  IF public.et_role_base(pg_temp.r('Boss')) IS DISTINCT FROM pg_temp.ca() THEN RAISE EXCEPTION 'setup: Boss is not based on Case Admin'; END IF;
  PERFORM pg_temp.mkteam('Juniors'); PERFORM pg_temp.mkteam('Temps'); PERFORM pg_temp.mkteam('Plain');
  INSERT INTO t_team VALUES ('Witnesses', pg_temp.tw1()), ('Claimant', pg_temp.tc1());
END $$;

-- The state before this migration's up script ever ran, and what the two team lists answered then (S30).
CREATE TEMP TABLE t_pre AS SELECT pg_temp.state() AS st, pg_temp.tmh() AS tmh, pg_temp.lists() AS lists;

-- G0 the up script on a database the guard does not expect: refused, nothing changed.
CALL pg_temp.mark('G0');
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('G0', 'up on a database the guard does not expect: refused, nothing changed');

-- G1 one of the five replaced functions holds a foreign body (a hand edit, a later migration): refused, the body kept.
CALL pg_temp.mark('G1a', 'public.et_teambuilder(json, refcursor)');
\echo 'G1a: loading the up script over a foreign et_teambuilder. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('G1a', 'up over a foreign et_teambuilder: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1b', 'public.et_teams(json, refcursor)');
\echo 'G1b: loading the up script over a foreign et_teams. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('G1b', 'up over a foreign et_teams: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1c', 'public.et_combo_teams(json, refcursor)');
\echo 'G1c: loading the up script over a foreign et_combo_teams. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('G1c', 'up over a foreign et_combo_teams: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1d', 'public.et_admin_case_teamsetup(json, refcursor)');
\echo 'G1d: loading the up script over a foreign et_admin_case_teamsetup. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G1d: end of the expected ERROR lines.'
CALL pg_temp.same('G1d', 'up over a foreign et_admin_case_teamsetup: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1e', 'public.et_user_team_management(json, refcursor)');
\echo 'G1e: loading the up script over a foreign et_user_team_management. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G1e: end of the expected ERROR lines.'
CALL pg_temp.same('G1e', 'up over a foreign et_user_team_management: refused, the foreign body kept, nothing changed');

-- G1f a function named et_team_default_role already exists with another body: refused, kept. Dropped afterwards (a
--     function this test created; no data).
CREATE FUNCTION public.et_team_default_role(p_team uuid, p_case uuid) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT NULL::uuid $$;
CALL pg_temp.mark('G1f');
\echo 'G1f: loading the up script over a foreign et_team_default_role. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G1f: end of the expected ERROR lines.'
CALL pg_temp.same('G1f', 'up over a foreign et_team_default_role: refused, the foreign body kept, nothing changed');
DROP FUNCTION public.et_team_default_role(uuid, uuid);

-- G2 a column of that name already exists while et_team_default_role does not (someone else's column, a half-done
--    run; here of another type too): refused, the column kept as it is. Dropped afterwards (an empty column this test
--    created).
ALTER TABLE public."TeamMaster" ADD COLUMN "nDefaultRoleid" text;
CALL pg_temp.mark('G2');
\echo 'G2: loading the up script while "TeamMaster"."nDefaultRoleid" already exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'up while the column exists and the function does not: refused, nothing changed');
ALTER TABLE public."TeamMaster" DROP COLUMN "nDefaultRoleid";
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL G the guard tests left something behind: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;

-- U01 the up script: the column (uuid, nullable, no default, NULL for every team: no backfill); five replaced functions
--     and one new, each with its hash; no other function changed; no existing row changed. A second run changes nothing.
\ir 2026-12-08c_team_default_role.up.sql
DO $$
DECLARE pre jsonb := (SELECT st FROM t_pre); now_st jsonb := pg_temp.state(); bad text; col record;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 function hashes: %', bad; END IF;
  SELECT string_agg(e.key, ', ') INTO bad
    FROM jsonb_each(now_st->'bodies') e
   WHERE e.value IS DISTINCT FROM pre->'bodies'->e.key
     AND NOT EXISTS (SELECT 1 FROM t_fn f WHERE to_regprocedure(f.sig) = to_regprocedure(e.key));
  IF bad IS NOT NULL OR (SELECT count(*) FROM jsonb_object_keys(now_st->'bodies')) <> (SELECT count(*) FROM jsonb_object_keys(pre->'bodies')) + 1 THEN
    RAISE EXCEPTION 'FAIL U01 another function was changed, created or dropped: %', bad;
  END IF;
  IF (SELECT p.provolatile::text || ' ' || pg_get_function_result(p.oid) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_team_default_role(uuid, uuid)')) IS DISTINCT FROM 's uuid' THEN
    RAISE EXCEPTION 'FAIL U01 et_team_default_role is not STABLE RETURNS uuid';
  END IF;
  SELECT c.data_type, c.is_nullable, c.column_default INTO col FROM information_schema.columns c
   WHERE c.table_schema = 'public' AND c.table_name = 'TeamMaster' AND c.column_name = 'nDefaultRoleid';
  IF col.data_type IS DISTINCT FROM 'uuid' OR col.is_nullable IS DISTINCT FROM 'YES' OR col.column_default IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 the column: %', to_jsonb(col); END IF;
  IF EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."nDefaultRoleid" IS NOT NULL) THEN RAISE EXCEPTION 'FAIL U01 a team was given a default role by the up script'; END IF;
  IF (now_st->'rows') - 'TeamMaster' IS DISTINCT FROM (pre->'rows') - 'TeamMaster' OR pg_temp.tmh() IS DISTINCT FROM (SELECT tmh FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL U01 the up script changed an existing row: %', pg_temp.diff(pre, now_st);
  END IF;
  RAISE NOTICE 'PASS U01 up: the column (uuid, NULL everywhere), five replaced functions and one new with their hashes, no existing row and no other function changed: OK';
END $$;
CREATE TEMP TABLE t_up AS SELECT pg_temp.state() AS st;
\ir 2026-12-08c_team_default_role.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL U01 the second run changed something: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS U01 up a second time: nothing changed: OK';
END $$;

-- CY the down script straight after the up script (no team has a default role; the session setting is still needed):
--    everything is exactly as before the up script ever ran; then the up script again: as after the first up.
SELECT set_config('etabella.drop_team_default_role', 'yes', false) AS drop_setting;
\ir 2026-12-08c_team_default_role.down.sql
SELECT set_config('etabella.drop_team_default_role', '', false) AS drop_setting;
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL CY after the down script the database is not as before the up script: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;
\ir 2026-12-08c_team_default_role.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL CY up after down differs from the first up: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS CY up / down / up: every row and every function equal before up and after down, and after both ups: OK';
END $$;

-- S30 et_teams / et_combo_teams: the same teams, every old column identical to before, plus nDefaultRoleid (NULL: no
--     team has one yet). Read only.
DO $$
DECLARE before jsonb := pg_temp.state(); was jsonb := (SELECT lists FROM t_pre); l jsonb := pg_temp.lists(); f text; stripped jsonb;
BEGIN
  FOREACH f IN ARRAY ARRAY['et_teams', 'et_combo_teams'] LOOP
    IF jsonb_array_length(was->f) <> 5 OR (SELECT bool_or(x ? 'nDefaultRoleid') FROM jsonb_array_elements(was->f) x) THEN RAISE EXCEPTION 'setup S30 % before: %', f, was->f; END IF;
    SELECT jsonb_agg(x - 'nDefaultRoleid' ORDER BY x->>'nTeamid') INTO stripped FROM jsonb_array_elements(l->f) x;
    IF stripped IS DISTINCT FROM was->f THEN RAISE EXCEPTION 'FAIL S30 % old columns changed: % (before %)', f, l->f, was->f; END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(l->f) x WHERE NOT (x ? 'nDefaultRoleid') OR x->'nDefaultRoleid' <> 'null'::jsonb
                  OR (SELECT count(*) FROM jsonb_object_keys(x)) <> 5) THEN
      RAISE EXCEPTION 'FAIL S30 % new column: %', f, l->f;
    END IF;
  END LOOP;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S30 a list changed something'; END IF;
  RAISE NOTICE 'PASS S30 et_teams / et_combo_teams: old columns identical to before, plus nDefaultRoleid: OK';
END $$;

-- S22 et_teambuilder, key-present semantics. 'N' with a case role: stored (T06), answer as before. 'E' WITHOUT the key
--     (an older caller): the default role is left as it is. 'E' with null: cleared. 'E' with a default role, with a case
--     role: stored. 'N' without the key, and with null: NULL. Only "TeamMaster" is written.
DO $$
DECLARE par uuid := pg_temp.r('Paralegal'); r jsonb; st jsonb;
BEGIN
  r := pg_temp.mkteam('Seniors', pg_temp.dflt(par));
  IF (SELECT count(*) FROM jsonb_object_keys(r)) <> 3 THEN RAISE EXCEPTION 'FAIL S22 N answer %', r; END IF;
  IF pg_temp.stored(pg_temp.t('Seniors')) IS DISTINCT FROM par OR pg_temp.shown(pg_temp.t('Seniors')) IS DISTINCT FROM par THEN RAISE EXCEPTION 'FAIL S22 N with a case role: stored %', pg_temp.stored(pg_temp.t('Seniors')); END IF;
  st := pg_temp.snap() - 'TeamMaster';
  r := pg_temp.tb(0, jsonb_build_object('permission', 'E', 'nTeamid', pg_temp.t('Seniors'), 'cTeamname', 'Seniors 2', 'cClr', 'red'));
  IF r IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Team updated successful', 'nTeamid', pg_temp.t('Seniors')) THEN RAISE EXCEPTION 'FAIL S22 E answer %', r; END IF;
  IF pg_temp.stored(pg_temp.t('Seniors')) IS DISTINCT FROM par
     OR (SELECT tm."cTeamname" || '/' || tm."cClr" FROM public."TeamMaster" tm WHERE tm."nTeamid" = pg_temp.t('Seniors')) IS DISTINCT FROM 'Seniors 2/red' THEN
    RAISE EXCEPTION 'FAIL S22 E without the key: the default role was not left as it is (%), or the name was not changed', pg_temp.stored(pg_temp.t('Seniors'));
  END IF;
  PERFORM pg_temp.ok('S22 E null', pg_temp.edteam(0, 'Seniors', pg_temp.dflt(NULL)), 'Team updated successful');
  IF pg_temp.stored(pg_temp.t('Seniors')) IS NOT NULL OR pg_temp.shown(pg_temp.t('Seniors')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL S22 E with null did not clear'; END IF;
  PERFORM pg_temp.ok('S22 E default role', pg_temp.edteam(0, 'Seniors', pg_temp.dflt(pg_temp.wi())), 'Team updated successful');
  IF pg_temp.stored(pg_temp.t('Seniors')) IS DISTINCT FROM pg_temp.wi() OR pg_temp.shown(pg_temp.t('Seniors')) IS DISTINCT FROM pg_temp.wi() THEN RAISE EXCEPTION 'FAIL S22 E with a default role'; END IF;
  PERFORM pg_temp.ok('S22 E case role', pg_temp.edteam(6, 'Seniors', pg_temp.dflt(par)), 'Team updated successful');
  IF pg_temp.stored(pg_temp.t('Seniors')) IS DISTINCT FROM par THEN RAISE EXCEPTION 'FAIL S22 E with a case role by a caller who is not a super admin'; END IF;
  PERFORM pg_temp.mkteam('NoKey');
  PERFORM pg_temp.mkteam('NullKey', pg_temp.dflt(NULL));
  IF pg_temp.stored(pg_temp.t('NoKey')) IS NOT NULL OR pg_temp.stored(pg_temp.t('NullKey')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL S22 N without the key / with null'; END IF;
  IF pg_temp.snap() - 'TeamMaster' IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL S22 et_teambuilder wrote to another table'; END IF;
  RAISE NOTICE 'PASS S22 (T06) et_teambuilder: key absent = unchanged, null = cleared, a role = stored; answers as before: OK';
END $$;

-- S27 et_teambuilder refusals: one row { msg -1, value 'Invalid role' }, NOTHING written. The Case Admin role, and a
--     custom role based on it, by a caller who is not a super admin ('N' and 'E'); a role of another case; an unknown
--     role; a removed role; a value that is not a uuid (the empty string does NOT clear). By a super admin the Case
--     Admin role is accepted (the code-review rule: refused only for a caller who is not a super admin).
DO $$
DECLARE ed jsonb := jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', pg_temp.c(1), 'permission', 'E', 'nTeamid', pg_temp.t('Seniors'), 'cTeamname', 'Seniors 2', 'cClr', 'red');
        nw jsonb := jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', pg_temp.c(1), 'permission', 'N', 'cTeamname', 'Never made', 'cClr', 'red');
        su jsonb := jsonb_build_object('nMasterid', pg_temp.u(0));
BEGIN
  PERFORM pg_temp.no('S27 E Case Admin, not a super admin', 'et_teambuilder', ed || pg_temp.dflt(pg_temp.ca()), 'Invalid role');
  PERFORM pg_temp.no('S27 N Case Admin, not a super admin', 'et_teambuilder', nw || pg_temp.dflt(pg_temp.ca()), 'Invalid role');
  PERFORM pg_temp.no('S27 E based on Case Admin, not a super admin', 'et_teambuilder', ed || pg_temp.dflt(pg_temp.r('Boss')), 'Invalid role');
  PERFORM pg_temp.no('S27 N based on Case Admin, not a super admin', 'et_teambuilder', nw || pg_temp.dflt(pg_temp.r('Boss')), 'Invalid role');
  PERFORM pg_temp.no('S27 Case Admin, no caller', 'et_teambuilder', (ed - 'nMasterid') || pg_temp.dflt(pg_temp.ca()), 'Invalid role');
  PERFORM pg_temp.no('S27 E role of another case', 'et_teambuilder', ed || su || pg_temp.dflt(pg_temp.r('Clerk')), 'Invalid role');
  PERFORM pg_temp.no('S27 N role of another case', 'et_teambuilder', nw || su || pg_temp.dflt(pg_temp.r('Clerk')), 'Invalid role');
  PERFORM pg_temp.no('S27 E unknown role', 'et_teambuilder', ed || su || '{"nDefaultRoleid": "99999999-0000-4000-8000-000000000099"}', 'Invalid role');
  PERFORM pg_temp.no('S27 E removed role', 'et_teambuilder', ed || su || pg_temp.dflt(pg_temp.r('Gone')), 'Invalid role');
  PERFORM pg_temp.no('S27 E empty string', 'et_teambuilder', ed || su || '{"nDefaultRoleid": ""}', 'Invalid role');
  PERFORM pg_temp.no('S27 E not a uuid', 'et_teambuilder', ed || su || '{"nDefaultRoleid": "abc"}', 'Invalid role');
  PERFORM pg_temp.no('S27 E zero', 'et_teambuilder', ed || su || '{"nDefaultRoleid": "0"}', 'Invalid role');
  PERFORM pg_temp.no('S27 N a number', 'et_teambuilder', nw || su || '{"nDefaultRoleid": 5}', 'Invalid role');
  IF pg_temp.stored(pg_temp.t('Seniors')) IS DISTINCT FROM pg_temp.r('Paralegal') OR EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."cTeamname" = 'Never made') THEN
    RAISE EXCEPTION 'FAIL S27 a refused call wrote something';
  END IF;
  -- A team of another case is still "Team not found" for 'E' (2026-12-06f), whatever the key says.
  PERFORM pg_temp.no('S27 team of another case', 'et_teambuilder', ed || su || jsonb_build_object('nCaseid', pg_temp.c(2)) || pg_temp.dflt(pg_temp.du()), 'Team not found');
  -- A super admin may store the Case Admin role, and a role based on it.
  PERFORM pg_temp.ok('S27 super admin', pg_temp.edteam(0, 'NoKey', pg_temp.dflt(pg_temp.ca())), 'Team updated successful');
  IF pg_temp.stored(pg_temp.t('NoKey')) IS DISTINCT FROM pg_temp.ca() OR pg_temp.shown(pg_temp.t('NoKey')) IS DISTINCT FROM pg_temp.ca() THEN RAISE EXCEPTION 'FAIL S27 Case Admin by a super admin'; END IF;
  PERFORM pg_temp.ok('S27 super admin', pg_temp.edteam(0, 'NoKey', pg_temp.dflt(pg_temp.r('Boss'))), 'Team updated successful');
  -- A caller who is not a super admin can still edit that team without the key (the stored role is left as it is) and
  -- can clear it.
  PERFORM pg_temp.ok('S27 edit without the key', pg_temp.edteam(6, 'NoKey', '{}'), 'Team updated successful');
  IF pg_temp.stored(pg_temp.t('NoKey')) IS DISTINCT FROM pg_temp.r('Boss') THEN RAISE EXCEPTION 'FAIL S27 an edit without the key changed the default role'; END IF;
  PERFORM pg_temp.ok('S27 clear', pg_temp.edteam(6, 'NoKey', pg_temp.dflt(NULL)), 'Team updated successful');
  IF pg_temp.stored(pg_temp.t('NoKey')) IS NOT NULL THEN RAISE EXCEPTION 'FAIL S27 clear'; END IF;
  RAISE NOTICE 'PASS S27 et_teambuilder refuses (Invalid role, nothing written): Case Admin or a role based on it unless super admin, a role of another case, unknown, removed, not a uuid: OK';
END $$;

-- S23 (T07) a new member with no r on a team whose default role is the case role Paralegal: their "TeamRelation" role
--     is Paralegal and their "UserPermission" rows are et_role_denials(case, Paralegal).
--     (T08) five new members in ONE jUsers: all five the same.
DO $$
DECLARE par uuid := pg_temp.r('Paralegal'); n int;
BEGIN
  PERFORM pg_temp.ok('S23 setup', pg_temp.edteam(0, 'Juniors', pg_temp.dflt(par)), 'Team updated successful');
  IF public.et_team_default_role(pg_temp.t('Juniors'), pg_temp.c(1)) IS DISTINCT FROM par THEN RAISE EXCEPTION 'FAIL S23 et_team_default_role'; END IF;
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[8], pg_temp.t('Juniors')));
  PERFORM pg_temp.newm('S23 (T07)', 8, par);
  IF pg_temp.tm(8) IS DISTINCT FROM pg_temp.t('Juniors') THEN RAISE EXCEPTION 'FAIL S23 the new member is not on the team'; END IF;
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[12, 13, 14, 15, 16], pg_temp.t('Juniors')));
  FOR n IN 12..16 LOOP
    PERFORM pg_temp.newm('S23 (T08)', n, par);
    IF pg_temp.den(n) IS DISTINCT FROM pg_temp.den(12) OR pg_temp.den(n) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN RAISE EXCEPTION 'FAIL S23 (T08) user % holds %', n, pg_temp.den(n); END IF;
  END LOOP;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S23 drift %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS S23 (T07, T08) a new member with no role gets the team''s default role and its permissions; five in one call all the same: OK';
END $$;

-- S25 r sent and valid: r wins over the team's default role. r sent but NOT valid in the case: the team's default role.
DO $$
BEGIN
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[17], pg_temp.t('Juniors'), pg_temp.wi()));
  PERFORM pg_temp.newm('S25 r wins', 17, pg_temp.wi());
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[18], pg_temp.t('Juniors'), pg_temp.r('Clerk')));
  PERFORM pg_temp.newm('S25 r of another case', 18, pg_temp.r('Paralegal'));
  RAISE NOTICE 'PASS S25 a role that is sent wins over the team''s default role; a role that is not valid falls to the team''s default role: OK';
END $$;

-- S24 a team whose default role is no longer valid for the case: adding a member still works and falls back to today's
--     rule, and et_teams / et_combo_teams show NULL (the stored value is kept as it is: nothing is cleared).
--       Temps (no flag): default role removed afterwards (et_case_rolebuilder 'D')    -> Default User;
--       Witnesses (flag W): default role removed afterwards                           -> Witness;
--       Plain: the column points at a role of ANOTHER case (put in by hand: et_teambuilder refuses it) -> Default User;
--       NullKey: default role made inactive afterwards (cRStatus 'I', by hand)        -> Default User;
--     both through et_admin_case_teamsetup and et_user_team_management. A team asked about for another case: NULL.
DO $$
BEGIN
  PERFORM pg_temp.ok('S24 setup', pg_temp.edteam(0, 'Temps', pg_temp.dflt(pg_temp.r('Temp'))), 'Team updated successful');
  PERFORM pg_temp.ok('S24 setup', pg_temp.edteam(0, 'Witnesses', pg_temp.dflt(pg_temp.r('Temp2'))), 'Team updated successful');
  PERFORM pg_temp.ok('S24 setup', pg_temp.edteam(0, 'NullKey', pg_temp.dflt(pg_temp.r('Idle'))), 'Team updated successful');
  IF pg_temp.shown(pg_temp.t('Temps')) IS DISTINCT FROM pg_temp.r('Temp') OR pg_temp.shown(pg_temp.tw1()) IS DISTINCT FROM pg_temp.r('Temp2')
     OR pg_temp.shown(pg_temp.t('NullKey')) IS DISTINCT FROM pg_temp.r('Idle') THEN RAISE EXCEPTION 'FAIL S24 setup: the lists do not show the default roles'; END IF;
  PERFORM pg_temp.rmrole('Temp', 1);
  PERFORM pg_temp.rmrole('Temp2', 1);
  UPDATE public."RoleMaster" SET "cRStatus" = 'I' WHERE "nRoleid" = pg_temp.r('Idle');
  UPDATE public."TeamMaster" SET "nDefaultRoleid" = pg_temp.r('Clerk') WHERE "nTeamid" = pg_temp.t('Plain');
  IF pg_temp.shown(pg_temp.t('Temps')) IS NOT NULL OR pg_temp.shown(pg_temp.tw1()) IS NOT NULL OR pg_temp.shown(pg_temp.t('Plain')) IS NOT NULL OR pg_temp.shown(pg_temp.t('NullKey')) IS NOT NULL
     OR public.et_team_default_role(pg_temp.t('Temps'), pg_temp.c(1)) IS NOT NULL OR public.et_team_default_role(pg_temp.t('Plain'), pg_temp.c(1)) IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL S24 a default role that is not valid any more is still shown';
  END IF;
  IF pg_temp.stored(pg_temp.t('Temps')) IS DISTINCT FROM pg_temp.r('Temp') THEN RAISE EXCEPTION 'FAIL S24 the stored value was changed'; END IF;
  IF public.et_team_default_role(pg_temp.t('Juniors'), pg_temp.c(2)) IS NOT NULL OR public.et_team_default_role(NULL, pg_temp.c(1)) IS NOT NULL
     OR public.et_team_default_role(pg_temp.t('Juniors'), NULL) IS NOT NULL THEN RAISE EXCEPTION 'FAIL S24 et_team_default_role for another case / NULL'; END IF;
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[19], pg_temp.t('Temps')));     PERFORM pg_temp.newm('S24 removed role, teamsetup', 19, pg_temp.du());
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[20], pg_temp.tw1()));          PERFORM pg_temp.newm('S24 removed role, witness team, teamsetup', 20, pg_temp.wi());
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[21], pg_temp.t('Plain')));     PERFORM pg_temp.newm('S24 role of another case, teamsetup', 21, pg_temp.du());
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[22], pg_temp.t('NullKey')));   PERFORM pg_temp.newm('S24 inactive role, teamsetup', 22, pg_temp.du());
  PERFORM pg_temp.utm(26, pg_temp.t('Temps'), NULL);    PERFORM pg_temp.newm('S24 removed role, et_user_team_management', 26, pg_temp.du());
  PERFORM pg_temp.utm(27, pg_temp.t('Plain'), NULL);    PERFORM pg_temp.newm('S24 role of another case, et_user_team_management', 27, pg_temp.du());
  PERFORM pg_temp.utm(28, pg_temp.t('NullKey'), NULL);  PERFORM pg_temp.newm('S24 inactive role, et_user_team_management', 28, pg_temp.du());
  RAISE NOTICE 'PASS S24 a default role that was removed, made inactive or belongs to another case: lists show NULL, a new member gets Witness (witness team) / Default User: OK';
END $$;

-- S26 (T10) the team's default role is changed (and cleared): no existing member's role or permission changes (only
--     "TeamMaster" is written). A member of the case moved onto the team from another team keeps their role and
--     permissions (both functions).
DO $$
DECLARE st jsonb := pg_temp.snap() - 'TeamMaster'; w int[] := pg_temp.w();
BEGIN
  PERFORM pg_temp.ok('S26', pg_temp.edteam(0, 'Juniors', pg_temp.dflt(pg_temp.du())), 'Team updated successful');
  PERFORM pg_temp.ok('S26', pg_temp.edteam(0, 'Juniors', pg_temp.dflt(NULL)), 'Team updated successful');
  PERFORM pg_temp.ok('S26', pg_temp.edteam(0, 'Juniors', pg_temp.dflt(pg_temp.r('Paralegal'))), 'Team updated successful');
  IF pg_temp.snap() - 'TeamMaster' IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL S26 changing the default role changed a member: %', pg_temp.diff(jsonb_build_object('rows', st), jsonb_build_object('rows', pg_temp.snap() - 'TeamMaster')); END IF;
  PERFORM pg_temp.newm('S26 existing member', 12, pg_temp.r('Paralegal'));
  PERFORM pg_temp.newm('S26 existing member', 17, pg_temp.wi());
  PERFORM pg_temp.teamsetup(pg_temp.jusers('{}', pg_temp.t('Juniors'), NULL, 1));
  IF pg_temp.tm(1) IS DISTINCT FROM pg_temp.t('Juniors') OR pg_temp.rl(1) IS DISTINCT FROM pg_temp.wi() OR pg_temp.den(1) IS DISTINCT FROM w THEN
    RAISE EXCEPTION 'FAIL S26 W1 moved by et_admin_case_teamsetup: team %, role %, holds %', pg_temp.tm(1), pg_temp.rl(1), pg_temp.den(1);
  END IF;
  PERFORM pg_temp.utm(2, pg_temp.t('Juniors'), NULL);
  IF pg_temp.tm(2) IS DISTINCT FROM pg_temp.t('Juniors') OR pg_temp.rl(2) IS DISTINCT FROM pg_temp.wi() OR pg_temp.den(2) IS DISTINCT FROM w THEN
    RAISE EXCEPTION 'FAIL S26 W2 moved by et_user_team_management: team %, role %, holds %', pg_temp.tm(2), pg_temp.rl(2), pg_temp.den(2);
  END IF;
  RAISE NOTICE 'PASS S26 (T10) changing the team''s default role changes no existing member; a member moved onto the team keeps role and permissions: OK';
END $$;

-- S28 et_user_team_management, a person NEW to the case: no role sent -> the team's default role; a role sent -> that
--     role; a team with no default role -> Default User (as before).
DO $$
BEGIN
  PERFORM pg_temp.utm(23, pg_temp.t('Juniors'), NULL);       PERFORM pg_temp.newm('S28 no role sent', 23, pg_temp.r('Paralegal'));
  PERFORM pg_temp.utm(24, pg_temp.t('Juniors'), pg_temp.wi()); PERFORM pg_temp.newm('S28 role sent', 24, pg_temp.wi());
  PERFORM pg_temp.utm(25, pg_temp.tc1(), NULL);               PERFORM pg_temp.newm('S28 no default role', 25, pg_temp.du());
  IF pg_temp.tm(23) IS DISTINCT FROM pg_temp.t('Juniors') THEN RAISE EXCEPTION 'FAIL S28 team'; END IF;
  RAISE NOTICE 'PASS S28 et_user_team_management: a new member with no role gets the team''s default role; a role sent wins; no default role = Default User: OK';
END $$;

-- S29 (T09) an individual change for ONE member of the team (allow ED (10) for u12, which Paralegal denies): the other
--     members of the team are unchanged; a role toggle on Paralegal afterwards keeps it; drift empty.
DO $$
DECLARE par uuid := pg_temp.r('Paralegal'); before jsonb := pg_temp.rest(12); n int;
BEGIN
  IF pg_temp.setp(12, 10, 'allow') IS DISTINCT FROM pg_temp.ans(12, 10, 'allow', true) THEN RAISE EXCEPTION 'FAIL S29 setter'; END IF;
  IF pg_temp.den(12) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.rest(12) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S29 u12 holds %, or another row changed', pg_temp.den(12); END IF;
  FOREACH n IN ARRAY ARRAY[8, 13, 14, 15, 16, 18, 23] LOOP PERFORM pg_temp.newm('S29 other member', n, par); END LOOP;
  PERFORM pg_temp.ok('S29 toggle', pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', par, 'nPMid', 10, 'bValue', true)), 'Updated');
  PERFORM pg_temp.ok('S29 toggle', pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', par, 'nPMid', 10, 'bValue', false)), 'Updated');
  IF pg_temp.den(12) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.den(13) IS DISTINCT FROM ARRAY[5, 8, 10, 15] OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S29 after a role toggle: u12 %, u13 %, drift %', pg_temp.den(12), pg_temp.den(13), pg_temp.drift();
  END IF;
  RAISE NOTICE 'PASS S29 (T09) an individual change on one member of the team: the other members unchanged, drift empty: OK';
END $$;

-- U the up script once more, now that teams have default roles: nothing changed.
CALL pg_temp.mark('U');
\ir 2026-12-08c_team_default_role.up.sql
CALL pg_temp.same('U', 'up again while teams have default roles: nothing changed');

-- G3 the rollback over a body that is not the up script's (a later migration, a hand edit): refused, nothing changed.
SELECT set_config('etabella.drop_team_default_role', 'yes', false) AS drop_setting;
CALL pg_temp.mark('G3', 'public.et_teams(json, refcursor)');
\echo 'G3: loading the down script over a changed et_teams. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.down.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('G3', 'down over a changed body: refused, nothing changed');

-- RO the rollback while another function still reads the column: refused, nothing changed. The stand-in is dropped
--    afterwards (a function this test created; no data).
CREATE FUNCTION public.zz_test_later_reader() RETURNS bigint LANGUAGE sql AS $$
  SELECT count(*) FROM public."TeamMaster" tm WHERE tm."nDefaultRoleid" IS NOT NULL $$;
CALL pg_temp.mark('RO');
\echo 'RO: loading the down script while another function reads "nDefaultRoleid". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.down.sql
\set ON_ERROR_STOP on
\echo 'RO: end of the expected ERROR lines.'
CALL pg_temp.same('RO', 'down while another function reads the column: refused, nothing changed');
DROP FUNCTION public.zz_test_later_reader();
SELECT set_config('etabella.drop_team_default_role', '', false) AS drop_setting;

-- D1 the rollback without the session setting etabella.drop_team_default_role = yes: refused, nothing changed (teams
--    hold default roles).
CALL pg_temp.mark('D1');
\echo 'D1: loading the down script without etabella.drop_team_default_role. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('D1', 'down without the session setting: refused, nothing changed');
SELECT set_config('etabella.drop_team_default_role', 'no', false) AS drop_setting;
\echo 'D1: loading the down script with etabella.drop_team_default_role = no. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08c_team_default_role.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('D1', 'down with the session setting set to no: refused, nothing changed');

-- D1 with the setting: et_team_default_role gone, the five replaced functions back on their previous bodies (every
--    function as before the up script ever ran), the column dropped; no row deleted and no other column changed: every
--    member keeps the role they were given.
CREATE TEMP TABLE t_before_down AS SELECT pg_temp.state() AS st, pg_temp.tmh() AS tmh;
SELECT set_config('etabella.drop_team_default_role', 'yes', false) AS drop_setting;
\ir 2026-12-08c_team_default_role.down.sql
SELECT set_config('etabella.drop_team_default_role', '', false) AS drop_setting;
DO $$
DECLARE b jsonb := (SELECT st FROM t_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  IF to_regprocedure('public.et_team_default_role(uuid, uuid)') IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 et_team_default_role is still there'; END IF;
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE f.prev IS NOT NULL AND pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 previous bodies not back: %', bad; END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t_pre t) THEN
    RAISE EXCEPTION 'FAIL D1 the functions are not as before the up script: %', pg_temp.diff((SELECT t.st FROM t_pre t), st);
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'TeamMaster' AND c.column_name = 'nDefaultRoleid') THEN RAISE EXCEPTION 'FAIL D1 the column is still there'; END IF;
  IF (st->'rows') - 'TeamMaster' IS DISTINCT FROM (b->'rows') - 'TeamMaster' OR pg_temp.tmh() IS DISTINCT FROM (SELECT tmh FROM t_before_down) THEN
    RAISE EXCEPTION 'FAIL D1 the down script changed a row or another column: %', pg_temp.diff(b, st);
  END IF;
  PERFORM pg_temp.newm('D1 member keeps the role', 12 + 1, pg_temp.r('Paralegal'));
  RAISE NOTICE 'PASS D1 down with the session setting: function gone, previous bodies back, column dropped, no row and no other column changed: OK';
END $$;

-- D2 the up script again: the same hashes, the column back and NULL for every team, no existing row changed.
CREATE TEMP TABLE t_before_d2 AS SELECT pg_temp.state() AS st, pg_temp.tmh() AS tmh;
\ir 2026-12-08c_team_default_role.up.sql
DO $$
DECLARE bad text; b jsonb := (SELECT st FROM t_before_d2);
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from the first up'; END IF;
  IF EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."nDefaultRoleid" IS NOT NULL) THEN RAISE EXCEPTION 'FAIL D2 a team has a default role'; END IF;
  IF (pg_temp.state()->'rows') - 'TeamMaster' IS DISTINCT FROM (b->'rows') - 'TeamMaster' OR pg_temp.tmh() IS DISTINCT FROM (SELECT tmh FROM t_before_d2) THEN RAISE EXCEPTION 'FAIL D2 the up script changed a row'; END IF;
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hashes, the column back and NULL everywhere, no existing row changed: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-08c_team_default_role (GB G0 G1a-G1f G2 U01 CY S30 S22 S27 S23 S25 S24 S26 S28 S29 U G3 RO D1 D2): OK'
