-- 2026-12-08b_override_survives_role_writes.test.sql
--
-- Scratch-database test of 2026-12-08b_override_survives_role_writes.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * The fixture is the one of 2026-12-08_user_permission_override.test.sql (same tables, roles, modules, cases, teams,
--     users, helpers; migrations A to E, 2026-12-06e, 2026-12-06f and the sp-audit body of et_pm_user_modules loaded in
--     release order), then Migration A of this plan (2026-12-08_user_permission_override.up.sql). W3 holds allow RT
--     (15) and deny FDW (6) at the start of each block; EVERY test ends with et_user_override_drift(c1) empty.
--       GA   the up script before Migration A: refused;
--       G0   the up script on a database the guard does not expect: refused;
--       G1a..G1f  the up script over a foreign body of each of the six functions: refused, the body kept;
--       U01  the up script: six hashes, no other function and no row changed; a second run changes nothing;
--       S20c (T30) every pre-existing row equal before up, after up, after a second run, after down, after up again;
--       S12  (T04) role toggle of the same switch;  S13 role toggle of another switch;
--       S14  (T26) two sessions (dblink): a role toggle and a change for a person at the same moment;
--       S16  the global apply against its own preview;  S21 an older per-person difference with no change record;
--       S15  role "Reset to default" without duplicate rows;  S15c (T25) three times in a row;
--       S15b (T05) person "Reset to role";
--       S17  et_global_userrole_set;  S18 et_user_team_management;  S19, S19b et_admin_case_teamsetup, re-adding;
--       S20  the per-user branch of et_pm_update_modules;
--       S20b (T29) a failure inside et_user_overrides_apply during a role toggle, a role reset and a global apply;
--       SL   no function updates or removes a log row, or removes an override row;
--       U    the up script again at the end: nothing changed;
--       G3   the rollback over a changed body: refused;
--       D1   the rollback: the six previous bodies back, no row changed;  D1r the old behaviour is back with them;
--       D2   the up script again: the same hashes.
--   * S14 needs the dblink extension (CREATE EXTENSION IF NOT EXISTS dblink in the scratch database): two more sessions
--     on this same scratch database, 127.0.0.1:25433.
--   * Expected ERROR lines are announced with \echo before each refused load or failing call.
--   * Every PASS line ends with OK. Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-08b_override_survives_role_writes.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'override survives role writes test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'override survives role writes test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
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

-- S14 needs it; created here so that the function snapshots below are taken with it.
CREATE EXTENSION IF NOT EXISTS dblink;

-- ---------------------------------------------------------------------------------------------------------------------
-- This migration's own helpers and tests.
CREATE FUNCTION pg_temp.wi() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'b1316999-8cc8-44e1-973c-04febcdc782b'::uuid $$;
CREATE FUNCTION pg_temp.du() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'acbac68b-0921-457d-8a6a-543197cfa312'::uuid $$;
CREATE FUNCTION pg_temp.ca() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid $$;
CREATE FUNCTION pg_temp.tw1() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000013'::uuid $$;
CREATE FUNCTION pg_temp.tc1() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000011'::uuid $$;
CREATE FUNCTION pg_temp.srt(a int[]) RETURNS int[] LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(ARRAY(SELECT DISTINCT x FROM unnest(a) x ORDER BY 1), '{}') $$;
-- w(): the Witness template: every module but FDW (6) and VC (16).
CREATE FUNCTION pg_temp.w() RETURNS int[] LANGUAGE sql IMMUTABLE AS $$ SELECT ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15] $$;
-- ok(label, row, value): a one-row answer { msg 1, value }.
CREATE FUNCTION pg_temp.ok(p_label text, r jsonb, p_value text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM p_value THEN
    RAISE EXCEPTION 'FAIL % answered % (expected msg 1, value %)', p_label, r, p_value;
  END IF;
END $$;
-- no(label, fn, body, value): a refused call: one row { msg -1, value } and NOTHING written anywhere.
CREATE FUNCTION pg_temp.no(p_label text, p_fn text, body jsonb, p_value text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE before jsonb := pg_temp.state(); r jsonb := pg_temp.one(p_fn, body);
BEGIN
  IF r->>'msg' IS DISTINCT FROM '-1' OR r->>'value' IS DISTINCT FROM p_value THEN
    RAISE EXCEPTION 'FAIL % % % -> % (expected msg -1, value %)', p_label, p_fn, body, r, p_value;
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL % refused but changed something: %', p_label, pg_temp.diff(before, pg_temp.state()); END IF;
END $$;
-- tog(role, pm, allowed): the role branch of et_pm_update_modules in c1, by the super admin u0.
CREATE FUNCTION pg_temp.tog(p_role uuid, pm int, allowed boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('role toggle', pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1),
                     'nRoleid', p_role, 'nPMid', pm, 'bValue', allowed)), 'Updated');
END $$;
-- rreset(role): role "Reset to default" in c1.   preset(n): person "Reset to role" for user n in c1.
CREATE FUNCTION pg_temp.rreset(p_role uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('role reset', pg_temp.one('et_pm_reset_permission', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', p_role)), 'Updated');
END $$;
CREATE FUNCTION pg_temp.preset(n int) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('person reset', pg_temp.one('et_pm_reset_permission', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n))), 'Updated');
END $$;
-- gapply(role): the global "apply to all cases" given its own preview: { preview, apply }.
CREATE FUNCTION pg_temp.gapply(p_role uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE pv jsonb := pg_temp.one('et_global_role_apply_preview', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', p_role));
BEGIN
  IF pv->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'FAIL preview answered %', pv; END IF;
  RETURN jsonb_build_object('preview', pv, 'apply', pg_temp.one('et_global_role_apply', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', p_role,
           'nVersion', pv->'nVersion', 'nCases', pv->'nCases', 'nPeople', pv->'nPeople', 'nPeopleDisabled', pv->'nPeopleDisabled')));
END $$;
-- utm(actor, n, team, role): et_user_team_management for user n in c1 (team NULL = removed from the case; role NULL = not sent).
CREATE FUNCTION pg_temp.utm(actor int, n int, p_team uuid, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_user_team_management', jsonb_strip_nulls(jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1),
                     'nUserid', pg_temp.u(n), 'nTeamid', p_team, 'nRoleid', p_role))) $$;
-- members(without, plus): jUsers for et_admin_case_teamsetup: every member of c1 (one entry each, their team) except
-- user "without", plus user "plus" on the Witnesses team.
CREATE FUNCTION pg_temp.members(p_without int, p_plus int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE((SELECT jsonb_agg(jsonb_build_object('u', m.u, 't', m.t))
                     FROM (SELECT tr."nUserid" AS u, (array_agg(tr."nTeamid" ORDER BY tr."nTeamid"))[1] AS t
                             FROM public."TeamRelation" tr
                            WHERE tr."nCaseid" = pg_temp.c(1) AND (p_without IS NULL OR tr."nUserid" <> pg_temp.u(p_without))
                            GROUP BY tr."nUserid") m), '[]'::jsonb)
         || CASE WHEN p_plus IS NULL THEN '[]'::jsonb ELSE jsonb_build_array(jsonb_build_object('u', pg_temp.u(p_plus), 't', pg_temp.tw1())) END $$;
CREATE FUNCTION pg_temp.teamsetup(p_users jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_admin_case_teamsetup', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'jUsers', p_users)) $$;
-- urole(n, role): et_global_userrole_set for user n in c1 by the super admin u0.
CREATE FUNCTION pg_temp.urole(n int, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_global_userrole_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n), 'nRoleid', p_role)) $$;
-- trc(n): user n's number of "TeamRelation" rows in c1.   upc(): the number of "UserPermission" rows.
CREATE FUNCTION pg_temp.trc(n int) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = pg_temp.u(n) $$;
SET check_function_bodies = off;
-- lgc(n, action): how many log rows user n has in c1 with that action.
CREATE FUNCTION pg_temp.lgc(n int, p_action text) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."UserPermissionOverrideLog" l
   WHERE l."nCaseid" = pg_temp.c(1) AND l."nUserid" = pg_temp.u(n) AND l."cAction" = p_action $$;
SET check_function_bodies = on;
-- base(): W3 holds allow RT (15) and deny FDW (6), both active (the state every block starts from).
CREATE FUNCTION pg_temp.base() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF pg_temp.setp(3, 15, 'allow')->>'msg' <> '1' OR pg_temp.setp(3, 6, 'deny')->>'msg' <> '1' THEN RAISE EXCEPTION 'setup: base()'; END IF;
END $$;
-- chk(label, r[, hand]): W1..W5 hold the role's denials r, except: W3 holds allow RT and deny FDW (no 15, and 6);
-- with hand, W5 holds its two hand-made differences (no PR (11), and VC (16)). W3's two changes are active and
-- et_user_override_drift(c1) is empty. den() fails on a duplicate row.
CREATE FUNCTION pg_temp.chk(p_label text, r int[], hand boolean DEFAULT false) RETURNS void LANGUAGE plpgsql AS $$
DECLARE n int; e int[];
BEGIN
  FOR n IN 1..5 LOOP
    e := CASE WHEN n = 3 THEN pg_temp.srt(array_remove(r, 15) || 6)
              WHEN n = 5 AND hand THEN pg_temp.srt(array_remove(r, 11) || 16)
              ELSE pg_temp.srt(r) END;
    IF pg_temp.den(n) IS DISTINCT FROM e THEN RAISE EXCEPTION 'FAIL % W% holds % (expected %)', p_label, n, pg_temp.den(n), e; END IF;
  END LOOP;
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:active', '15:allow:active'] THEN RAISE EXCEPTION 'FAIL % W3''s changes: %', p_label, pg_temp.ov(3); END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL % drift: %', p_label, pg_temp.drift(); END IF;
END $$;

-- The hashes this migration's scripts expect (the same literals as in the up and down scripts).
CREATE TEMP TABLE t_fn (sig text PRIMARY KEY, prev text NOT NULL, own text NOT NULL);
INSERT INTO t_fn VALUES
  ('public.et_pm_update_modules(json, refcursor)', 'ed9935ac3879be9443d47089d26f9420', '4a8be982853c0078b29959da3be8cdc1'),
  ('public.et_pm_reset_permission(json, refcursor)', 'd915bc8b37ba4f210601fabdcd4f36d4', '07ee724dcf4bee710cbc6356f0a8e1bd'),
  ('public.et_global_role_apply(json, refcursor)', 'ab39f0afe00acd65587c9421f06936a1', '4fe1427ed24ec6a88646fa3e8d6c6afa'),
  ('public.et_global_userrole_set(json, refcursor)', '020eb9e091dba956fb4d19204ea67e5e', '632efb211492c92e0137082d7db3f037'),
  ('public.et_user_team_management(json, refcursor)', '45ed24f79a28c82b703889591b8f5f60', '1e5a78653fbe31eae6f6c3b96b80c077'),
  ('public.et_admin_case_teamsetup(json, refcursor)', '22b65cda2c742c1b5eab416a546fc060', 'b6e864b186882f3a808d41a9a4d92b0c');
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'setup: a function this migration replaces does not hold its previous body: %', bad; END IF;
END $$;

-- GA the up script before Migration A (2026-12-08_user_permission_override): refused, nothing changed.
CALL pg_temp.mark('GA');
\echo 'GA: loading the up script before Migration A. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'GA: end of the expected ERROR lines.'
CALL pg_temp.same('GA', 'up before Migration A: refused, nothing changed');

-- Migration A, then the start state: W3 holds allow RT and deny FDW; W5 holds two hand-made differences with NO change
-- record (S21: an older per-person difference): no PR (11) denial although Witness denies it, and a VC (16) denial
-- although Witness allows it (rows of this scratch fixture, written by hand).
\ir 2026-12-08_user_permission_override.up.sql
DO $$ BEGIN PERFORM pg_temp.setp(3, 15, 'allow'); END $$;
DO $$ BEGIN PERFORM pg_temp.setp(3, 6, 'deny'); END $$;
DELETE FROM public."UserPermission" up WHERE up."nCaseid" = pg_temp.c(1) AND up."nUserid" = pg_temp.u(5) AND up."nPMid" = 11;
INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt") VALUES (pg_temp.c(1), 16, pg_temp.u(5), now());
DO $$ BEGIN PERFORM pg_temp.chk('setup', pg_temp.w(), true); END $$;

-- The state before this migration's up script ever ran.
CREATE TEMP TABLE t_pre AS SELECT pg_temp.state() AS st;

-- G0 the up script on a database the guard does not expect: refused, nothing changed.
CALL pg_temp.mark('G0');
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('G0', 'up on a database the guard does not expect: refused, nothing changed');

-- G1 one of the six functions holds a foreign body (a hand edit, a later migration): refused, the body kept.
CALL pg_temp.mark('G1a', 'public.et_pm_update_modules(json, refcursor)');
\echo 'G1a: loading the up script over a foreign et_pm_update_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('G1a', 'up over a foreign et_pm_update_modules: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1b', 'public.et_pm_reset_permission(json, refcursor)');
\echo 'G1b: loading the up script over a foreign et_pm_reset_permission. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('G1b', 'up over a foreign et_pm_reset_permission: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1c', 'public.et_global_role_apply(json, refcursor)');
\echo 'G1c: loading the up script over a foreign et_global_role_apply. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('G1c', 'up over a foreign et_global_role_apply: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1d', 'public.et_global_userrole_set(json, refcursor)');
\echo 'G1d: loading the up script over a foreign et_global_userrole_set. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G1d: end of the expected ERROR lines.'
CALL pg_temp.same('G1d', 'up over a foreign et_global_userrole_set: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1e', 'public.et_user_team_management(json, refcursor)');
\echo 'G1e: loading the up script over a foreign et_user_team_management. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G1e: end of the expected ERROR lines.'
CALL pg_temp.same('G1e', 'up over a foreign et_user_team_management: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1f', 'public.et_admin_case_teamsetup(json, refcursor)');
\echo 'G1f: loading the up script over a foreign et_admin_case_teamsetup. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.up.sql
\set ON_ERROR_STOP on
\echo 'G1f: end of the expected ERROR lines.'
CALL pg_temp.same('G1f', 'up over a foreign et_admin_case_teamsetup: refused, the foreign body kept, nothing changed');
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL G the guard tests left something behind: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;

-- U01 the up script: the six functions hold this script's bodies; no other function and NO row changed; a second run
--     changes nothing.
\ir 2026-12-08b_override_survives_role_writes.up.sql
DO $$
DECLARE pre jsonb := (SELECT st FROM t_pre); now_st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 function hashes: %', bad; END IF;
  SELECT string_agg(e.key, ', ') INTO bad
    FROM jsonb_each(now_st->'bodies') e
   WHERE e.value IS DISTINCT FROM pre->'bodies'->e.key
     AND NOT EXISTS (SELECT 1 FROM t_fn f WHERE to_regprocedure(f.sig) = to_regprocedure(e.key));
  IF bad IS NOT NULL OR (SELECT count(*) FROM jsonb_object_keys(now_st->'bodies')) <> (SELECT count(*) FROM jsonb_object_keys(pre->'bodies')) THEN
    RAISE EXCEPTION 'FAIL U01 another function was changed, created or dropped: %', bad;
  END IF;
  IF now_st->'rows' IS DISTINCT FROM pre->'rows' THEN RAISE EXCEPTION 'FAIL U01 the up script changed a row: %', pg_temp.diff(pre, now_st); END IF;
  RAISE NOTICE 'PASS U01 up: six functions replaced with their hashes, no other function and no row changed: OK';
END $$;
CREATE TEMP TABLE t_up AS SELECT pg_temp.state() AS st;
\ir 2026-12-08b_override_survives_role_writes.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL U01 the second run changed something: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS U01 up a second time: nothing changed: OK';
END $$;

-- S20c (T30) every pre-existing row ("UserPermission" and every other table) is the same before the up script, after
--      it, after a second run, after the down script and after the up script again.
\ir 2026-12-08b_override_survives_role_writes.down.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL S20c after the down script the database is not as before the up script: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;
\ir 2026-12-08b_override_survives_role_writes.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL S20c up after down differs from the first up: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS S20c (T30) every row of every table equal before up, after up, after the second run, after down and after up again: OK';
END $$;

-- S12 (T04) a role toggle of the SAME switch. Witness RT allowed, then denied again: W3 (allow RT) stays allowed, W1 is
--     denied again. Witness FDW denied, then allowed again: W3 (deny FDW) stays denied. No log row is written by it.
DO $$
DECLARE w int[] := pg_temp.w(); l text[] := pg_temp.lg(3);
BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 15, true);   PERFORM pg_temp.chk('S12 RT allowed', array_remove(w, 15), true);
  PERFORM pg_temp.tog(pg_temp.wi(), 15, false);  PERFORM pg_temp.chk('S12 RT denied again', w, true);
  IF NOT (15 = ANY (pg_temp.den(1))) OR 15 = ANY (pg_temp.den(3)) THEN RAISE EXCEPTION 'FAIL S12 RT: W1 % W3 %', pg_temp.den(1), pg_temp.den(3); END IF;
  PERFORM pg_temp.tog(pg_temp.wi(), 6, false);   PERFORM pg_temp.chk('S12 FDW denied', w || 6, true);
  PERFORM pg_temp.tog(pg_temp.wi(), 6, true);    PERFORM pg_temp.chk('S12 FDW allowed again', w, true);
  IF 6 = ANY (pg_temp.den(1)) OR NOT (6 = ANY (pg_temp.den(3))) THEN RAISE EXCEPTION 'FAIL S12 FDW: W1 % W3 %', pg_temp.den(1), pg_temp.den(3); END IF;
  IF pg_temp.lg(3) IS DISTINCT FROM l THEN RAISE EXCEPTION 'FAIL S12 a role toggle wrote a log row: %', pg_temp.lg(3); END IF;
  RAISE NOTICE 'PASS S12 (T04) role toggle of the same switch: W3 keeps allow RT and deny FDW, W1 follows the role, drift empty: OK';
END $$;

-- S13 a role toggle of ANOTHER switch (ED, 10): all five follow; W3's two changes are untouched.
DO $$
DECLARE w int[] := pg_temp.w(); n int;
BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 10, true);   PERFORM pg_temp.chk('S13 ED allowed', array_remove(w, 10), true);
  FOR n IN 1..5 LOOP IF 10 = ANY (pg_temp.den(n)) THEN RAISE EXCEPTION 'FAIL S13 W% still denied ED', n; END IF; END LOOP;
  PERFORM pg_temp.tog(pg_temp.wi(), 10, false);  PERFORM pg_temp.chk('S13 ED denied again', w, true);
  FOR n IN 1..5 LOOP IF NOT (10 = ANY (pg_temp.den(n))) THEN RAISE EXCEPTION 'FAIL S13 W% not denied ED', n; END IF; END LOOP;
  RAISE NOTICE 'PASS S13 role toggle of another switch: all five follow, W3''s two changes untouched, drift empty: OK';
END $$;

-- S14 (T26) two sessions (a second and a third connection to this scratch database, through dblink).
--     (1) Session a toggles Witness RT to allowed and stays open; session b sets W3 RT to deny: b WAITS (an advisory
--         lock not granted) until a commits; then W1 is allowed, W3 denied, drift empty.
--     (2) Session b sets W3 RT to allow and stays open; session a toggles Witness RT to denied: a WAITS until b
--         commits; then W1 is denied, W3 allowed, drift empty.
--     lock_timeout 20s only so that a fault fails the test instead of hanging it.
DO $$
DECLARE
  cs text := format('host=127.0.0.1 port=25433 dbname=%s user=postgres', current_database());
  w int[] := pg_temp.w();
  q_tog text := 'SELECT count(*)::text FROM public.et_pm_update_modules(%L::json, ''s14t'')';
  q_set text := 'SELECT count(*)::text FROM public.et_pm_user_override_set(%L::json, ''s14s'')';
  b_tog jsonb := jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.wi(), 'nPMid', 15);
  b_set jsonb := jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(3), 'nPMid', 15);
BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN RAISE EXCEPTION 'S14: not a scratch database'; END IF;
  PERFORM set_config('lock_timeout', '20s', true);
  PERFORM dblink_connect('s14a', cs);
  PERFORM dblink_connect('s14b', cs);
  -- (1)
  PERFORM dblink_exec('s14a', 'BEGIN');
  PERFORM * FROM dblink('s14a', format(q_tog, (b_tog || '{"bValue": true}')::text)) AS t(x text);
  IF dblink_send_query('s14b', format(q_set, (b_set || '{"cState": "deny"}')::text)) <> 1 THEN RAISE EXCEPTION 'FAIL S14 send'; END IF;
  PERFORM pg_sleep(1);
  IF dblink_is_busy('s14b') <> 1 OR NOT EXISTS (SELECT 1 FROM pg_locks k WHERE k.locktype = 'advisory' AND NOT k.granted) THEN
    RAISE EXCEPTION 'FAIL S14 (1) the change for the person did not wait for the role toggle';
  END IF;
  PERFORM dblink_exec('s14a', 'COMMIT');
  PERFORM * FROM dblink_get_result('s14b') AS t(x text);
  PERFORM * FROM dblink_get_result('s14b') AS t(x text);
  IF pg_temp.den(1) IS DISTINCT FROM array_remove(w, 15) OR pg_temp.den(3) IS DISTINCT FROM pg_temp.srt(w || 6)
     OR pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:active', '15:deny:active'] OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S14 (1) W1 % W3 % changes % drift %', pg_temp.den(1), pg_temp.den(3), pg_temp.ov(3), pg_temp.drift();
  END IF;
  -- (2)
  PERFORM dblink_exec('s14b', 'BEGIN');
  PERFORM * FROM dblink('s14b', format(q_set, (b_set || '{"cState": "allow"}')::text)) AS t(x text);
  IF dblink_send_query('s14a', format(q_tog, (b_tog || '{"bValue": false}')::text)) <> 1 THEN RAISE EXCEPTION 'FAIL S14 send'; END IF;
  PERFORM pg_sleep(1);
  IF dblink_is_busy('s14a') <> 1 OR NOT EXISTS (SELECT 1 FROM pg_locks k WHERE k.locktype = 'advisory' AND NOT k.granted) THEN
    RAISE EXCEPTION 'FAIL S14 (2) the role toggle did not wait for the change for the person';
  END IF;
  PERFORM dblink_exec('s14b', 'COMMIT');
  PERFORM * FROM dblink_get_result('s14a') AS t(x text);
  PERFORM * FROM dblink_get_result('s14a') AS t(x text);
  PERFORM dblink_disconnect('s14a');
  PERFORM dblink_disconnect('s14b');
  PERFORM pg_temp.chk('S14 (2)', w, true);
  RAISE NOTICE 'PASS S14 (T26) a role toggle and a change for a person at the same moment: the second waits, the individual change stands, drift empty: OK';
END $$;

-- S16 the global "Apply to all cases". c1's Witness differs from its template in RT (allowed here) and FDW (denied
--     here). The apply, given its own preview, answers msg 1; the holders follow the template; W3 keeps both changes;
--     W5's hand-made differences (other switches) are untouched (S21); "GlobalRoleLog" gains ONE row with the
--     role-level figures (the preview's counts; the RT denial the role-level write added for W3 is listed although
--     W3's Allow removed it again); a new preview finds nothing left to apply.
DO $$
DECLARE w int[] := pg_temp.w(); r jsonb; pv jsonb; n_log bigint := (SELECT count(*) FROM public."GlobalRoleLog"); lg jsonb; l text[] := pg_temp.lg(3);
BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 15, true);
  PERFORM pg_temp.tog(pg_temp.wi(), 6, false);
  PERFORM pg_temp.chk('S16 before', array_remove(w, 15) || 6, true);
  r := pg_temp.gapply(pg_temp.wi());
  pv := r->'preview';
  IF (pv->>'nCases')::int <> 1 OR (pv->>'nPeople')::int < 4 THEN RAISE EXCEPTION 'FAIL S16 preview %', pv; END IF;
  PERFORM pg_temp.ok('S16 apply', r->'apply', 'Applied');
  IF r->'apply'->'nCases' IS DISTINCT FROM pv->'nCases' OR r->'apply'->'nPeople' IS DISTINCT FROM pv->'nPeople' THEN RAISE EXCEPTION 'FAIL S16 apply answered % for preview %', r->'apply', pv; END IF;
  PERFORM pg_temp.chk('S16 after', w, true);
  IF (SELECT count(*) FROM public."GlobalRoleLog") <> n_log + 1 THEN RAISE EXCEPTION 'FAIL S16 GlobalRoleLog rows'; END IF;
  SELECT g."jDetail" INTO lg FROM public."GlobalRoleLog" g WHERE g."nRoleid" = pg_temp.wi() AND g."cAction" = 'A' ORDER BY g."nLogid" DESC LIMIT 1;
  IF lg->'nCases' IS DISTINCT FROM pv->'nCases' OR lg->'nPeople' IS DISTINCT FROM pv->'nPeople' OR jsonb_array_length(lg->'jCases') <> 1
     OR NOT (lg->'jCases'->0->'jAdded' @> jsonb_build_array(jsonb_build_object('nUserid', pg_temp.u(3), 'nPMid', 15)))
     OR NOT (lg->'jCases'->0->'jAdded' @> jsonb_build_array(jsonb_build_object('nUserid', pg_temp.u(1), 'nPMid', 15)))
     OR NOT (lg->'jCases'->0->'jRemoved' @> jsonb_build_array(jsonb_build_object('nUserid', pg_temp.u(1), 'nPMid', 6))) THEN
    RAISE EXCEPTION 'FAIL S16 GlobalRoleLog detail %', lg;
  END IF;
  pv := pg_temp.one('et_global_role_apply_preview', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', pg_temp.wi()));
  IF (pv->>'nCases')::int <> 0 THEN RAISE EXCEPTION 'FAIL S16 a new preview still finds something to apply: %', pv; END IF;
  IF pg_temp.lg(3) IS DISTINCT FROM l THEN RAISE EXCEPTION 'FAIL S16 the apply wrote an override log row'; END IF;
  RAISE NOTICE 'PASS S16 global apply against its preview: msg 1, holders follow the template, W3 keeps both changes, GlobalRoleLog role-level, drift empty: OK';
  RAISE NOTICE 'PASS S21 an older per-person difference with no change record (W5: PR, VC) is untouched by S12, S13, S14 and S16: OK';
END $$;

-- S15 role "Reset to default" (D6). The Witness of c1 is first moved off its template (RT and ED allowed). After the
--     reset every holder is back on the template with NO duplicate row (den() fails on one; the two-role user u7 and
--     the inactive member u11 too); W3 keeps both changes; the role's own rows are the template, each once. The reset
--     covers every switch, so W5's hand-made differences are gone (today's behaviour, S21).
-- S15c (T25) the reset three more times: after each, the same sets and the same number of rows.
DO $$
DECLARE w int[] := pg_temp.w(); k int; n_up bigint; n_rp bigint;
BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 15, true);
  PERFORM pg_temp.tog(pg_temp.wi(), 10, true);
  PERFORM pg_temp.rreset(pg_temp.wi());
  PERFORM pg_temp.chk('S15', w, false);
  IF pg_temp.den(7) IS DISTINCT FROM w OR pg_temp.den(11) IS DISTINCT FROM w THEN RAISE EXCEPTION 'FAIL S15 u7 % u11 %', pg_temp.den(7), pg_temp.den(11); END IF;
  IF (SELECT array_agg(rp."nPMid" ORDER BY rp."nPMid") FROM public."RolePermission" rp WHERE rp."nCaseid" = pg_temp.c(1) AND rp."nRoleid" = pg_temp.wi()) IS DISTINCT FROM w THEN
    RAISE EXCEPTION 'FAIL S15 the role''s rows are not the template, each once';
  END IF;
  RAISE NOTICE 'PASS S15 role reset: holders on the template with no duplicate row, W3 keeps both changes, drift empty: OK';
  n_up := (SELECT count(*) FROM public."UserPermission"); n_rp := (SELECT count(*) FROM public."RolePermission");
  FOR k IN 1..3 LOOP
    PERFORM pg_temp.rreset(pg_temp.wi());
    PERFORM pg_temp.chk('S15c run ' || k, w, false);
    IF pg_temp.den(7) IS DISTINCT FROM w OR pg_temp.den(11) IS DISTINCT FROM w OR pg_temp.den(6) IS DISTINCT FROM ARRAY[5, 8, 15]
       OR (SELECT count(*) FROM public."UserPermission") <> n_up OR (SELECT count(*) FROM public."RolePermission") <> n_rp THEN
      RAISE EXCEPTION 'FAIL S15c run %: rows were added or a set changed', k;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS S15c (T25) role reset three times in a row: one row per person and permission, sets unchanged: OK';
END $$;

-- S15b (T05) person "Reset to role" for W3: both changes inactive, ONE log row 'reset-all', W3's rows equal W1's;
--      nobody else's row changed. For a person with no change (W1): nothing logged, nothing changed. For the two-role
--      user u7: each denial once.
DO $$
DECLARE w int[] := pg_temp.w(); before jsonb := pg_temp.rest(3); st jsonb;
BEGIN
  PERFORM pg_temp.preset(3);
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] THEN RAISE EXCEPTION 'FAIL S15b changes %', pg_temp.ov(3); END IF;
  IF pg_temp.lgc(3, 'reset-all') <> 1 THEN RAISE EXCEPTION 'FAIL S15b log %', pg_temp.lg(3); END IF;
  IF pg_temp.den(3) IS DISTINCT FROM pg_temp.den(1) OR pg_temp.den(3) IS DISTINCT FROM w THEN RAISE EXCEPTION 'FAIL S15b W3 holds %', pg_temp.den(3); END IF;
  IF pg_temp.rest(3) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S15b a row that is not W3''s changed'; END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S15b drift %', pg_temp.drift(); END IF;
  st := pg_temp.state() #- '{rows,UserPermission}';
  PERFORM pg_temp.preset(1);
  PERFORM pg_temp.preset(7);
  IF pg_temp.state() #- '{rows,UserPermission}' IS DISTINCT FROM st OR pg_temp.den(1) IS DISTINCT FROM w OR pg_temp.den(7) IS DISTINCT FROM w THEN
    RAISE EXCEPTION 'FAIL S15b reset of a person with no change: W1 % u7 %', pg_temp.den(1), pg_temp.den(7);
  END IF;
  RAISE NOTICE 'PASS S15b (T05) person reset: both changes inactive, one log row reset-all, W3 equals W1, others unchanged, drift empty: OK';
END $$;
DO $$ BEGIN PERFORM pg_temp.base(); PERFORM pg_temp.chk('after S15b', pg_temp.w()); END $$;

-- S17 et_global_userrole_set. Refused calls (same role, a role that is not valid) clear nothing. W3 -> Default User:
--     both changes inactive, ONE log row 'cleared-role-change', W3's rows = the Default User denials.
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM pg_temp.no('S17 same role', 'et_global_userrole_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(3), 'nRoleid', pg_temp.wi()), 'Same role');
  PERFORM pg_temp.no('S17 invalid role', 'et_global_userrole_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(3), 'nRoleid', '99999999-0000-4000-8000-000000000099'), 'Invalid role');
  PERFORM pg_temp.no('S17 not a super admin', 'et_global_userrole_set', jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(3), 'nRoleid', pg_temp.du()), 'Not allowed');
  PERFORM pg_temp.ok('S17', pg_temp.urole(3, pg_temp.du()), 'Updated');
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] OR pg_temp.lgc(3, 'cleared-role-change') <> 1 THEN
    RAISE EXCEPTION 'FAIL S17 changes % log %', pg_temp.ov(3), pg_temp.lg(3);
  END IF;
  IF pg_temp.den(3) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S17 W3 holds % drift %', pg_temp.den(3), pg_temp.drift(); END IF;
  -- Back to Witness: nothing is active any more, so nothing is logged.
  PERFORM pg_temp.ok('S17 back', pg_temp.urole(3, pg_temp.wi()), 'Updated');
  IF pg_temp.lgc(3, 'cleared-role-change') <> 1 OR pg_temp.den(3) IS DISTINCT FROM pg_temp.w() THEN RAISE EXCEPTION 'FAIL S17 back: log % holds %', pg_temp.lg(3), pg_temp.den(3); END IF;
  RAISE NOTICE 'PASS S17 et_global_userrole_set: changes cleared and logged cleared-role-change, permissions = the new role''s; a refused call clears nothing: OK';
END $$;
DO $$ BEGIN PERFORM pg_temp.base(); PERFORM pg_temp.chk('after S17', pg_temp.w()); END $$;

-- S18 et_user_team_management. A team move that keeps the role (no role sent, or the same role sent) keeps the
--     changes. A refused call (a role that is not valid; a Case Admin removed by a case admin) clears nothing. A role
--     change: cleared, 'cleared-role-change'. Removed from the case (no team): cleared, 'cleared-removed', and the
--     person added again starts with the role's permissions only.
DO $$
DECLARE w int[] := pg_temp.w();
BEGIN
  PERFORM pg_temp.ok('S18 move', pg_temp.utm(0, 3, pg_temp.tc1(), NULL), 'Success');
  PERFORM pg_temp.chk('S18 move, no role sent', w);
  PERFORM pg_temp.ok('S18 move back', pg_temp.utm(0, 3, pg_temp.tw1(), pg_temp.wi()), 'Success');
  PERFORM pg_temp.chk('S18 move, same role sent', w);
  IF cardinality(pg_temp.lg(3)) <> (SELECT count(*) FROM public."UserPermissionOverrideLog" l WHERE l."nUserid" = pg_temp.u(3))
     OR pg_temp.lgc(3, 'cleared-role-change') <> 1 OR pg_temp.lgc(3, 'cleared-removed') <> 0 THEN RAISE EXCEPTION 'FAIL S18 a team move logged a clear: %', pg_temp.lg(3); END IF;
  PERFORM pg_temp.no('S18 invalid role', 'et_user_team_management', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(3),
                     'nTeamid', pg_temp.tw1(), 'nRoleid', '99999999-0000-4000-8000-000000000099'), 'Invalid role');
  -- A Case Admin (W4, made one by the super admin, with an individual change) cannot be removed or demoted by a case
  -- admin who is not a super admin (u6): refused, nothing cleared.
  PERFORM pg_temp.ok('S18 W4 case admin', pg_temp.utm(0, 4, pg_temp.tw1(), pg_temp.ca()), 'Success');
  IF pg_temp.setp(4, 5, 'allow')->>'msg' <> '1' THEN RAISE EXCEPTION 'setup S18'; END IF;
  PERFORM pg_temp.no('S18 case admin removed', 'et_user_team_management', jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(4)),
                     'A case admin cannot change or remove another case admin');
  PERFORM pg_temp.no('S18 case admin demoted', 'et_user_team_management', jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(4),
                     'nTeamid', pg_temp.tw1(), 'nRoleid', pg_temp.wi()), 'A case admin cannot change or remove another case admin');
  IF pg_temp.ov(4) IS DISTINCT FROM ARRAY['5:allow:active'] THEN RAISE EXCEPTION 'FAIL S18 W4 changes %', pg_temp.ov(4); END IF;
  PERFORM pg_temp.ok('S18 W4 back', pg_temp.utm(0, 4, pg_temp.tw1(), pg_temp.wi()), 'Success');
  IF pg_temp.ov(4) IS DISTINCT FROM ARRAY['5:allow:inactive'] OR pg_temp.lgc(4, 'cleared-role-change') <> 1 OR pg_temp.den(4) IS DISTINCT FROM w THEN
    RAISE EXCEPTION 'FAIL S18 W4 back to Witness: changes % holds %', pg_temp.ov(4), pg_temp.den(4);
  END IF;
  -- Role change of W3.
  PERFORM pg_temp.ok('S18 role change', pg_temp.utm(0, 3, pg_temp.tw1(), pg_temp.du()), 'Success');
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] OR pg_temp.lgc(3, 'cleared-role-change') <> 2
     OR pg_temp.den(3) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S18 role change: changes % log % holds %', pg_temp.ov(3), pg_temp.lg(3), pg_temp.den(3);
  END IF;
  PERFORM pg_temp.ok('S18 role back', pg_temp.utm(0, 3, pg_temp.tw1(), pg_temp.wi()), 'Success');
  PERFORM pg_temp.base();
  PERFORM pg_temp.chk('S18 before the removal', w);
  -- Removed from the case.
  PERFORM pg_temp.ok('S18 removal', pg_temp.utm(0, 3, NULL, NULL), 'Success');
  IF pg_temp.trc(3) <> 0 OR pg_temp.den(3) <> '{}' OR pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive']
     OR pg_temp.lgc(3, 'cleared-removed') <> 1 OR pg_temp.lgc(3, 'cleared-role-change') <> 2 OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S18 removal: rows % holds % changes % log %', pg_temp.trc(3), pg_temp.den(3), pg_temp.ov(3), pg_temp.lg(3);
  END IF;
  -- Added again: the role's permissions only; nothing comes back, nothing more is logged.
  PERFORM pg_temp.ok('S18 added again', pg_temp.utm(0, 3, pg_temp.tw1(), pg_temp.wi()), 'Success');
  IF pg_temp.trc(3) <> 1 OR pg_temp.den(3) IS DISTINCT FROM w OR pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive']
     OR pg_temp.lgc(3, 'cleared-removed') <> 1 OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S18 added again: holds % changes % log %', pg_temp.den(3), pg_temp.ov(3), pg_temp.lg(3);
  END IF;
  RAISE NOTICE 'PASS S18 et_user_team_management: a team move keeps the changes; role change and removal clear and log them; a refused call clears nothing: OK';
END $$;
DO $$ BEGIN PERFORM pg_temp.base(); PERFORM pg_temp.chk('after S18', pg_temp.w()); END $$;

-- S19 et_admin_case_teamsetup. W4 holds allow RT. Leaving W3 out of jUsers: W3's changes cleared ('cleared-removed'),
--     W3's rows gone, W4's change and everyone else's permissions untouched. Adding W3 again: a new member with the
--     role's permissions only.
-- S19b a change left ACTIVE for a person who is not in the case (put in by hand: a removal that did not go through
--     these functions) does not come back when the person is added, by either function: it is made inactive and logged.
DO $$
DECLARE w int[] := pg_temp.w(); r jsonb; n int;
BEGIN
  IF pg_temp.setp(4, 15, 'allow')->>'msg' <> '1' THEN RAISE EXCEPTION 'setup S19'; END IF;
  r := pg_temp.teamsetup(pg_temp.members(3, NULL));
  IF r->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'FAIL S19 removal answered %', r; END IF;
  IF pg_temp.trc(3) <> 0 OR pg_temp.den(3) <> '{}' OR pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive']
     OR pg_temp.lgc(3, 'cleared-removed') <> 2 THEN
    RAISE EXCEPTION 'FAIL S19 removal: rows % holds % changes % log %', pg_temp.trc(3), pg_temp.den(3), pg_temp.ov(3), pg_temp.lg(3);
  END IF;
  IF pg_temp.ov(4) IS DISTINCT FROM ARRAY['5:allow:inactive', '15:allow:active'] OR pg_temp.den(4) IS DISTINCT FROM array_remove(w, 15)
     OR pg_temp.den(1) IS DISTINCT FROM w OR pg_temp.den(2) IS DISTINCT FROM w OR pg_temp.den(5) IS DISTINCT FROM w OR pg_temp.den(6) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR pg_temp.trc(1) <> 1 OR pg_temp.trc(11) <> 1 OR pg_temp.trc(7) <> 2 OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S19 removal touched someone else: W4 % / %, drift %', pg_temp.ov(4), pg_temp.den(4), pg_temp.drift();
  END IF;
  r := pg_temp.teamsetup(pg_temp.members(NULL, 3));
  IF r->>'msg' IS DISTINCT FROM '1' OR pg_temp.trc(3) <> 1 OR pg_temp.den(3) IS DISTINCT FROM w
     OR pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] OR pg_temp.lgc(3, 'cleared-removed') <> 2 OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S19 added again: % holds % changes % log %', r, pg_temp.den(3), pg_temp.ov(3), pg_temp.lg(3);
  END IF;
  IF (SELECT tr."nRoleid" FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = pg_temp.u(3)) IS DISTINCT FROM pg_temp.wi() THEN RAISE EXCEPTION 'FAIL S19 W3 is not a Witness again'; END IF;
  RAISE NOTICE 'PASS S19 et_admin_case_teamsetup: a removed member''s changes are cleared and logged cleared-removed; added again = the role''s permissions only: OK';
  -- S19b
  INSERT INTO public."UserPermissionOverride" ("nCaseid", "nUserid", "nPMid", "bAllow", "nCreateId") VALUES (pg_temp.c(1), pg_temp.u(9), 6, false, pg_temp.u(0));
  r := pg_temp.teamsetup(pg_temp.members(NULL, 9));
  IF r->>'msg' IS DISTINCT FROM '1' OR pg_temp.trc(9) <> 1 OR pg_temp.den(9) IS DISTINCT FROM w OR pg_temp.ov(9) IS DISTINCT FROM ARRAY['6:deny:inactive']
     OR pg_temp.lgc(9, 'cleared-removed') <> 1 OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S19b teamsetup: % holds % changes % log %', r, pg_temp.den(9), pg_temp.ov(9), pg_temp.lg(9);
  END IF;
  PERFORM pg_temp.ok('S19b removal', pg_temp.utm(0, 9, NULL, NULL), 'Success');
  IF pg_temp.lgc(9, 'cleared-removed') <> 1 THEN RAISE EXCEPTION 'FAIL S19b a removal with nothing active logged a row'; END IF;
  UPDATE public."UserPermissionOverride" o SET "bActive" = true WHERE o."nCaseid" = pg_temp.c(1) AND o."nUserid" = pg_temp.u(9);
  PERFORM pg_temp.ok('S19b added', pg_temp.utm(0, 9, pg_temp.tw1(), pg_temp.wi()), 'Success');
  IF pg_temp.trc(9) <> 1 OR pg_temp.den(9) IS DISTINCT FROM w OR pg_temp.ov(9) IS DISTINCT FROM ARRAY['6:deny:inactive']
     OR pg_temp.lgc(9, 'cleared-removed') <> 2 OR pg_temp.drift() <> '{}' THEN
    RAISE EXCEPTION 'FAIL S19b et_user_team_management: holds % changes % log %', pg_temp.den(9), pg_temp.ov(9), pg_temp.lg(9);
  END IF;
  PERFORM pg_temp.ok('S19b removal', pg_temp.utm(0, 9, NULL, NULL), 'Success');
  IF pg_temp.setp(4, 15, 'role')->>'msg' <> '1' THEN RAISE EXCEPTION 'setup S19'; END IF;
  RAISE NOTICE 'PASS S19b a change left active for a person not in the case does not come back when they are added (both functions): OK';
END $$;
DO $$ BEGIN PERFORM pg_temp.base(); PERFORM pg_temp.chk('after S19', pg_temp.w()); END $$;

-- S20 the per-user branch of et_pm_update_modules (nUserid + bValue, the old "flip one switch for one person"): it
--     writes an individual change, never a bare row. bValue against the role's value: allow, back to the role, deny,
--     back to the role. No user and no role, no bValue, no case, an unknown module, no nMasterid, a user of another
--     case, a super admin: refused, nothing written.
DO $$ BEGIN PERFORM pg_temp.ok('S20', pg_temp.legacy(1, 15, true), 'Updated'); END $$;
DO $$ BEGIN
  IF pg_temp.ov(1) IS DISTINCT FROM ARRAY['15:allow:active'] OR pg_temp.den(1) IS DISTINCT FROM array_remove(pg_temp.w(), 15) OR pg_temp.lg(1) IS DISTINCT FROM ARRAY['15:allow'] THEN
    RAISE EXCEPTION 'FAIL S20 allow: changes % holds % log %', pg_temp.ov(1), pg_temp.den(1), pg_temp.lg(1);
  END IF;
  PERFORM pg_temp.ok('S20', pg_temp.legacy(1, 15, false), 'Updated');
END $$;
DO $$ BEGIN
  IF pg_temp.ov(1) IS DISTINCT FROM ARRAY['15:allow:inactive'] OR pg_temp.den(1) IS DISTINCT FROM pg_temp.w() OR pg_temp.lg(1) IS DISTINCT FROM ARRAY['15:allow', '15:role'] THEN
    RAISE EXCEPTION 'FAIL S20 back to the role: changes % holds % log %', pg_temp.ov(1), pg_temp.den(1), pg_temp.lg(1);
  END IF;
  PERFORM pg_temp.ok('S20', pg_temp.legacy(1, 6, false), 'Updated');
END $$;
DO $$ BEGIN
  IF pg_temp.ov(1) IS DISTINCT FROM ARRAY['6:deny:active', '15:allow:inactive'] OR pg_temp.den(1) IS DISTINCT FROM pg_temp.srt(pg_temp.w() || 6)
     OR pg_temp.lg(1) IS DISTINCT FROM ARRAY['15:allow', '15:role', '6:deny'] THEN
    RAISE EXCEPTION 'FAIL S20 deny: changes % holds % log %', pg_temp.ov(1), pg_temp.den(1), pg_temp.lg(1);
  END IF;
  PERFORM pg_temp.ok('S20', pg_temp.legacy(1, 6, true), 'Updated');
END $$;
DO $$
DECLARE ok jsonb := jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(2), 'nPMid', 15, 'bValue', true);
BEGIN
  IF pg_temp.ov(1) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] OR pg_temp.den(1) IS DISTINCT FROM pg_temp.w()
     OR pg_temp.lg(1) IS DISTINCT FROM ARRAY['15:allow', '15:role', '6:deny', '6:role'] THEN
    RAISE EXCEPTION 'FAIL S20 back to the role (2): changes % holds % log %', pg_temp.ov(1), pg_temp.den(1), pg_temp.lg(1);
  END IF;
  PERFORM pg_temp.no('S20 no user, no role', 'et_pm_update_modules', ok - 'nUserid', 'Invalid request');
  PERFORM pg_temp.no('S20 null user, null role', 'et_pm_update_modules', ok || '{"nUserid": null, "nRoleid": null}', 'Invalid request');
  PERFORM pg_temp.no('S20 no bValue', 'et_pm_update_modules', ok - 'bValue', 'Invalid request');
  PERFORM pg_temp.no('S20 no case', 'et_pm_update_modules', ok - 'nCaseid', 'Invalid request');
  PERFORM pg_temp.no('S20 module 17', 'et_pm_update_modules', ok || '{"nPMid": 17}', 'Invalid request');
  PERFORM pg_temp.no('S20 no module', 'et_pm_update_modules', ok - 'nPMid', 'Invalid request');
  PERFORM pg_temp.no('S20 no master', 'et_pm_update_modules', ok - 'nMasterid', 'Invalid request');
  PERFORM pg_temp.no('S20 other case user', 'et_pm_update_modules', ok || jsonb_build_object('nUserid', pg_temp.u(8)), 'User not in case');
  PERFORM pg_temp.no('S20 super admin', 'et_pm_update_modules', ok || jsonb_build_object('nUserid', pg_temp.u(10)), 'Not allowed');
  PERFORM pg_temp.chk('S20', pg_temp.w());
  RAISE NOTICE 'PASS S20 per-user branch of et_pm_update_modules: an individual change (allow / deny / role), never a bare row; refusals write nothing: OK';
END $$;

-- S20b (T29) a failure INSIDE et_user_overrides_apply. A trigger made by this test raises on any INSERT or DELETE on
--      "UserPermission" that runs inside et_user_overrides_apply (seen in the call stack), and nowhere else. The
--      Witness of c1 has RT allowed (the template denies it), so a role toggle of RT to denied, a role reset and the
--      global apply each first give W3 the RT denial and then call et_user_overrides_apply, which must remove it again
--      for W3's Allow: that write fails. Each call fails as a WHOLE: "RolePermission", "UserPermission",
--      "GlobalRoleLog", the override tables and every other table are exactly as before.
DO $$ BEGIN PERFORM pg_temp.tog(pg_temp.wi(), 15, true); PERFORM pg_temp.chk('S20b setup', array_remove(pg_temp.w(), 15)); END $$;
CREATE FUNCTION public.zz_test_s20b_fail() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE ctx text;
BEGIN
  GET DIAGNOSTICS ctx = PG_CONTEXT;
  IF ctx LIKE '%et_user_overrides_apply%' THEN
    RAISE EXCEPTION 'S20b test trigger: the write to "UserPermission" inside et_user_overrides_apply fails';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER zz_test_s20b_fail BEFORE INSERT OR DELETE ON public."UserPermission"
  FOR EACH ROW EXECUTE FUNCTION public.zz_test_s20b_fail();
CALL pg_temp.mark('S20b toggle');
\echo 'S20b: a role toggle while the write inside et_user_overrides_apply fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.tog(pg_temp.wi(), 15, false);
\set ON_ERROR_STOP on
\echo 'S20b: end of the expected ERROR lines.'
CALL pg_temp.same('S20b toggle', '(T29) role toggle fails inside et_user_overrides_apply: every table as before');
CALL pg_temp.mark('S20b reset');
\echo 'S20b: a role reset while the write inside et_user_overrides_apply fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.rreset(pg_temp.wi());
\set ON_ERROR_STOP on
\echo 'S20b: end of the expected ERROR lines.'
CALL pg_temp.same('S20b reset', '(T29) role reset fails inside et_user_overrides_apply: every table as before');
CALL pg_temp.mark('S20b apply');
\echo 'S20b: a global apply while the write inside et_user_overrides_apply fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.gapply(pg_temp.wi());
\set ON_ERROR_STOP on
\echo 'S20b: end of the expected ERROR lines.'
CALL pg_temp.same('S20b apply', '(T29) global apply fails inside et_user_overrides_apply: every table as before');
-- With the trigger still there, a write that needs no row write inside et_user_overrides_apply goes through (so the
-- three calls failed because of the trigger inside it, not for another reason); without it the same toggle works.
DO $$ BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 10, true); PERFORM pg_temp.tog(pg_temp.wi(), 10, false);
  PERFORM pg_temp.chk('S20b other switch', array_remove(pg_temp.w(), 15));
END $$;
DROP TRIGGER zz_test_s20b_fail ON public."UserPermission";
DROP FUNCTION public.zz_test_s20b_fail();
DO $$ BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 15, false);
  PERFORM pg_temp.chk('S20b without the trigger', pg_temp.w());
  RAISE NOTICE 'PASS S20b the same role toggle without the trigger is carried out, W3 keeps both changes: OK';
END $$;

-- No function of the database removes an override row or updates / removes a log row (as S31 of Migration A).
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(p.oid::regprocedure::text, ', ') INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND (p.prosrc ~* '(update|delete\s+from)\s+(only\s+)?(public\.)?"UserPermissionOverrideLog"'
          OR p.prosrc ~* 'delete\s+from\s+(only\s+)?(public\.)?"UserPermissionOverride"'
          OR p.prosrc ~* 'truncate[^;]*"UserPermissionOverride');
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL SL a function updates or deletes log rows, or deletes override rows: %', bad; END IF;
  RAISE NOTICE 'PASS SL no function updates or removes a log row or removes an override row: OK';
END $$;

-- U the up script once more, now that the tables hold rows: nothing changed.
CALL pg_temp.mark('U');
\ir 2026-12-08b_override_survives_role_writes.up.sql
CALL pg_temp.same('U', 'up again over tables that hold rows: nothing changed');

-- G3 the rollback over a body that is not the up script's (a later migration, a hand edit): refused, nothing changed.
CALL pg_temp.mark('G3', 'public.et_user_team_management(json, refcursor)');
\echo 'G3: loading the down script over a changed et_user_team_management. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08b_override_survives_role_writes.down.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('G3', 'down over a changed body: refused, nothing changed');

-- D1 the rollback: the six functions hold their previous bodies again, every function is as before the up script, and
--    NO row of any table changed.
CREATE TEMP TABLE t_before_down AS SELECT pg_temp.state() AS st;
\ir 2026-12-08b_override_survives_role_writes.down.sql
DO $$
DECLARE b jsonb := (SELECT st FROM t_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 previous bodies not back: %', bad; END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t_pre t) THEN
    RAISE EXCEPTION 'FAIL D1 the functions are not as before the up script: %', pg_temp.diff((SELECT t.st FROM t_pre t), st);
  END IF;
  IF st->'rows' IS DISTINCT FROM b->'rows' THEN RAISE EXCEPTION 'FAIL D1 the down script changed a row: %', pg_temp.diff(b, st); END IF;
  RAISE NOTICE 'PASS D1 down: the six previous bodies are back, every function as before the up script, no row changed: OK';
END $$;
-- D1r with the previous bodies back, the old behaviour is back too (what this migration is for): a role toggle of RT
--     wipes W3's Allow out of "UserPermission" and et_user_override_drift reports it. et_user_overrides_apply
--     (Migration A) puts it right again.
DO $$
BEGIN
  PERFORM pg_temp.tog(pg_temp.wi(), 15, true);
  PERFORM pg_temp.tog(pg_temp.wi(), 15, false);
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u3:15:allow-but-denied'] THEN RAISE EXCEPTION 'FAIL D1r drift with the previous bodies: %', pg_temp.drift(); END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), NULL);
  PERFORM pg_temp.chk('D1r', pg_temp.w());
  RAISE NOTICE 'PASS D1r with the previous bodies a role toggle wipes W3''s change again and the drift check reports it: OK';
END $$;

-- D2 the up script again: the same hashes, every function as after the first up; a role toggle keeps W3's changes.
CREATE TEMP TABLE t_before_d2 AS SELECT pg_temp.state() AS st;
\ir 2026-12-08b_override_survives_role_writes.up.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from the first up'; END IF;
  IF pg_temp.state()->'rows' IS DISTINCT FROM (SELECT st->'rows' FROM t_before_d2) THEN RAISE EXCEPTION 'FAIL D2 the up script changed a row'; END IF;
  PERFORM pg_temp.tog(pg_temp.wi(), 15, true);
  PERFORM pg_temp.tog(pg_temp.wi(), 15, false);
  PERFORM pg_temp.chk('D2', pg_temp.w());
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hashes, no row changed, a role toggle keeps W3''s changes: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-08b_override_survives_role_writes (GA G0 G1a-G1f U01 S20c S12 S13 S14 S16 S21 S15 S15c S15b S17 S18 S19 S19b S20 S20b SL U G3 D1 D1r D2): OK'
