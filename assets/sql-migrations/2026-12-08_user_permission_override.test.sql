-- 2026-12-08_user_permission_override.test.sql
--
-- Scratch-database test of 2026-12-08_user_permission_override.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small fixture tables of 2026-12-04e_user_roles_list.test.sql, the five default roles, the 16 modules
--     and their default denials, two cases and their teams, and users. It loads migrations A to E
--     (2026-12-04_case_roles .. 2026-12-04e_user_roles_list), 2026-12-06e and 2026-12-06f over their sp-audit bodies
--     (release order), and the sp-audit body of et_pm_user_modules, then:
--       G0   the up script on a database the guard does not expect: refused;
--       G1a, G1b  the up script over a foreign body of et_pm_user_modules / et_admin_case_assignedusers: refused, body kept;
--       G1c  the up script over a foreign et_user_overrides_apply: refused, body kept;
--       G2   the up script while "UserPermissionOverride" exists and none of its functions does: refused;
--       S01  the up script: two tables, five new and two replaced functions (the plan's "six functions" counts the new
--            ones and et_pm_user_modules), each with its own hash; no existing row changed; a second run changes nothing;
--       S33  (T30) the checksum of every "UserPermission", "RolePermission" and "TeamRelation" row is the same before the
--            up script, after it, after a second run and after the down script (a full up / down / up cycle);
--       S02  (T01) the five Witnesses hold identical "UserPermission" sets;
--       S03  (T02) allow RT for W3; S04 (T03) deny FDW for W3;
--       S09  et_pm_user_modules; S11 et_admin_case_assignedusers; S10 et_user_override_drift;
--       S05  (T05) role for RT on W3; S06 the two-role user; S07 refusals; S08 the same state twice;
--       S31  (T27) audit history; S32 (T29) a failure inside the "UserPermission" write;
--       SC   et_user_overrides_clear; SA et_user_overrides_apply (all users, a person not in the case, twice);
--       U    the up script again at the end: nothing changed;
--       G3, RO  the rollback over a changed body, and while another function calls one of them: refused;
--       D1   the rollback without the session setting: refused; with it: functions gone, previous bodies back, tables
--            dropped, no other row changed;  D2 the up script again: the same hashes.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-08_user_permission_override.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'user permission override test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'user permission override test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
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

-- The hashes this migration's scripts expect (the same literals as in the up and down scripts).
CREATE TEMP TABLE t_fn (sig text PRIMARY KEY, own text NOT NULL, prev text, is_new boolean NOT NULL);
INSERT INTO t_fn VALUES
  ('public.et_user_role_denied(uuid, uuid)',              'aae2a7d55a03da3f290fdde5c04c3753', NULL, true),
  ('public.et_user_overrides_apply(uuid, uuid[])',        '20daf3df210d024be06cf8b555fb437a', NULL, true),
  ('public.et_user_overrides_clear(uuid, uuid[], text, uuid)', 'a1dd34381a3bf4afb829082742b175cd', NULL, true),
  ('public.et_user_override_drift(uuid)',                 '1bacc83581f25a3e3b1cb12d115f7d56', NULL, true),
  ('public.et_pm_user_override_set(json, refcursor)',     '4d3f8da43492c5f666b70a243a1c7da6', NULL, true),
  ('public.et_pm_user_modules(json, refcursor)',          'd7ee6dbedd41ffc70d224d367dc2a419', '084a31bebe2aa52c5e57a462346494e9', false),
  ('public.et_admin_case_assignedusers(json, refcursor)', '0fbea51358ffbd0d265647a062581397', '5415b5930b7a3ade04496738937ec893', false);
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad
    FROM t_fn f WHERE NOT f.is_new AND pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'setup: a function this migration replaces does not hold its previous body: %', bad; END IF;
  SELECT string_agg(f.sig, '; ') INTO bad FROM t_fn f WHERE f.is_new AND to_regprocedure(f.sig) IS NOT NULL;
  IF bad IS NOT NULL OR to_regclass('public."UserPermissionOverride"') IS NOT NULL OR to_regclass('public."UserPermissionOverrideLog"') IS NOT NULL THEN
    RAISE EXCEPTION 'setup: an object of this migration exists before it ran: %', bad;
  END IF;
END $$;

-- The state before the up script ever ran: S01 and S33 compare with it.
CREATE TEMP TABLE t_pre AS SELECT pg_temp.state() AS st, pg_temp.tri() AS tri;

-- G0 the up script on a database the guard does not expect: refused, nothing created or changed.
CALL pg_temp.mark('G0');
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('G0', 'up on a database the guard does not expect: refused, nothing created or changed');

-- G1a, G1b a function this script replaces holds a foreign body (a hand edit, a later migration): refused, body kept.
CALL pg_temp.mark('G1a', 'public.et_pm_user_modules(json, refcursor)');
\echo 'G1a: loading the up script over a foreign et_pm_user_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('G1a', 'up over a foreign et_pm_user_modules: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1b', 'public.et_admin_case_assignedusers(json, refcursor)');
\echo 'G1b: loading the up script over a foreign et_admin_case_assignedusers. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('G1b', 'up over a foreign et_admin_case_assignedusers: refused, the foreign body kept, nothing changed');

-- G1c a function this script creates already exists with another body: refused, the foreign body kept. The stand-in is
--     dropped afterwards (a function this test created; no data).
CREATE FUNCTION public.et_user_overrides_apply(p_case uuid, p_users uuid[]) RETURNS void LANGUAGE plpgsql AS $$
BEGIN RAISE NOTICE 'someone else''s function'; END $$;
CALL pg_temp.mark('G1c');
\echo 'G1c: loading the up script over a foreign et_user_overrides_apply. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('G1c', 'up over a foreign et_user_overrides_apply: refused, the foreign body kept, nothing changed');
DROP FUNCTION public.et_user_overrides_apply(uuid, uuid[]);

-- G2 a table of that name exists while none of this script's functions does (someone else's table, a half-done run):
--    refused, the table kept as it is. The stand-in is dropped afterwards (an empty table this test created).
CREATE TABLE public."UserPermissionOverride" ("somebody" text);
CALL pg_temp.mark('G2');
\echo 'G2: loading the up script while "UserPermissionOverride" already exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'up while the table exists and no function does: refused, nothing changed');
DROP TABLE public."UserPermissionOverride";
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL G the guard tests left something behind: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;

-- S01 the up script: two empty tables with their columns and indexes; five new functions and two replaced ones, each
--     with the hash the scripts expect; no other function changed; no existing row changed.
\ir 2026-12-08_user_permission_override.up.sql
DO $$
DECLARE pre jsonb := (SELECT st FROM t_pre); now_st jsonb := pg_temp.state(); bad text; cols text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL S01 function hashes: %', bad; END IF;
  -- Bodies: only this script's seven differ from before.
  SELECT string_agg(e.key, ', ') INTO bad
    FROM jsonb_each(now_st->'bodies') e
   WHERE e.value IS DISTINCT FROM pre->'bodies'->e.key
     AND NOT EXISTS (SELECT 1 FROM t_fn f WHERE to_regprocedure(f.sig) = to_regprocedure(e.key));
  IF bad IS NOT NULL OR (SELECT count(*) FROM jsonb_object_keys(now_st->'bodies')) <> (SELECT count(*) FROM jsonb_object_keys(pre->'bodies')) + 5 THEN
    RAISE EXCEPTION 'FAIL S01 another function was changed, created or dropped: %', bad;
  END IF;
  -- Volatility and result types (later tasks depend on them).
  SELECT string_agg(x.sig, ', ') INTO bad
    FROM (VALUES ('public.et_user_role_denied(uuid, uuid)', 's', 'TABLE("nPMid" integer)'),
                 ('public.et_user_overrides_apply(uuid, uuid[])', 'v', 'void'),
                 ('public.et_user_overrides_clear(uuid, uuid[], text, uuid)', 'v', 'integer'),
                 ('public.et_user_override_drift(uuid)', 's', 'TABLE("nUserid" uuid, "nPMid" integer, "cProblem" text)'),
                 ('public.et_pm_user_override_set(json, refcursor)', 'v', 'refcursor'),
                 ('public.et_pm_user_modules(json, refcursor)', 'v', 'SETOF refcursor'),
                 ('public.et_admin_case_assignedusers(json, refcursor)', 'v', 'refcursor')) x(sig, vol, res)
    JOIN pg_proc p ON p.oid = to_regprocedure(x.sig)
   WHERE p.provolatile::text <> x.vol OR pg_get_function_result(p.oid) <> x.res;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL S01 volatility or result type: %', bad; END IF;
  -- Rows: every table that existed holds exactly the rows it held; the two new tables exist and are empty.
  IF (now_st->'rows') - 'UserPermissionOverride' - 'UserPermissionOverrideLog' IS DISTINCT FROM pre->'rows' THEN
    RAISE EXCEPTION 'FAIL S01 the up script changed an existing row: %', pg_temp.diff(pre, now_st);
  END IF;
  IF (SELECT count(*) FROM public."UserPermissionOverride") <> 0 OR (SELECT count(*) FROM public."UserPermissionOverrideLog") <> 0 THEN
    RAISE EXCEPTION 'FAIL S01 a new table is not empty';
  END IF;
  SELECT string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod) || CASE WHEN a.attnotnull THEN ' NOT NULL' ELSE '' END, ', ' ORDER BY a.attnum)
    INTO cols FROM pg_attribute a WHERE a.attrelid = 'public."UserPermissionOverride"'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  IF cols IS DISTINCT FROM 'nUPOid uuid NOT NULL, nCaseid uuid NOT NULL, nUserid uuid NOT NULL, nPMid integer NOT NULL, bAllow boolean NOT NULL, bActive boolean NOT NULL, nCreateId uuid, dCreateDt timestamp with time zone, nUpdateId uuid, dUpdateDt timestamp with time zone' THEN
    RAISE EXCEPTION 'FAIL S01 "UserPermissionOverride" columns: %', cols;
  END IF;
  SELECT string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod) || CASE WHEN a.attnotnull THEN ' NOT NULL' ELSE '' END, ', ' ORDER BY a.attnum)
    INTO cols FROM pg_attribute a WHERE a.attrelid = 'public."UserPermissionOverrideLog"'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  IF cols IS DISTINCT FROM 'nLogid uuid NOT NULL, nCaseid uuid NOT NULL, nUserid uuid NOT NULL, nPMid integer, cAction text NOT NULL, nMasterid uuid, dLogDt timestamp with time zone NOT NULL' THEN
    RAISE EXCEPTION 'FAIL S01 "UserPermissionOverrideLog" columns: %', cols;
  END IF;
  -- One row per case + person + permission (unique), and the partial index on the active rows.
  IF NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = 'public."UserPermissionOverride"'::regclass AND i.indisunique AND NOT i.indisprimary
                    AND pg_get_indexdef(i.indexrelid) LIKE '%("nCaseid", "nUserid", "nPMid")')
     OR NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = 'public."UserPermissionOverride"'::regclass AND NOT i.indisunique
                    AND pg_get_indexdef(i.indexrelid) LIKE '%("nCaseid", "nUserid") WHERE "bActive"') THEN
    RAISE EXCEPTION 'FAIL S01 "UserPermissionOverride" indexes: %', (SELECT string_agg(pg_get_indexdef(i.indexrelid), '; ') FROM pg_index i WHERE i.indrelid = 'public."UserPermissionOverride"'::regclass);
  END IF;
  IF pg_temp.tri() IS DISTINCT FROM (SELECT tri FROM t_pre) THEN RAISE EXCEPTION 'FAIL S33 checksum changed by the up script'; END IF;
  RAISE NOTICE 'PASS S01 up: two empty tables, five new and two replaced functions with their hashes, no existing row and no other function changed: OK';
END $$;
CREATE TEMP TABLE t_up AS SELECT pg_temp.state() AS st;
\ir 2026-12-08_user_permission_override.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL S01 the second run changed something: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  IF pg_temp.tri() IS DISTINCT FROM (SELECT tri FROM t_pre) THEN RAISE EXCEPTION 'FAIL S33 checksum changed by the second run'; END IF;
  RAISE NOTICE 'PASS S01 up a second time: nothing changed: OK';
END $$;

-- S33 (T30) the down script straight after the up script (the tables are empty; the session setting is still needed):
--     everything is exactly as before the up script ever ran; then the up script again.
SELECT set_config('etabella.drop_user_permission_overrides', 'yes', false) AS drop_setting;
\ir 2026-12-08_user_permission_override.down.sql
SELECT set_config('etabella.drop_user_permission_overrides', '', false) AS drop_setting;
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL S33 after the down script the database is not as before the up script: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
  IF pg_temp.tri() IS DISTINCT FROM (SELECT tri FROM t_pre) THEN RAISE EXCEPTION 'FAIL S33 checksum changed by the down script'; END IF;
END $$;
\ir 2026-12-08_user_permission_override.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL S33 up after down differs from the first up: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  IF pg_temp.tri() IS DISTINCT FROM (SELECT tri FROM t_pre) THEN RAISE EXCEPTION 'FAIL S33 checksum changed by the up script after the down script'; END IF;
  RAISE NOTICE 'PASS S33 (T30) UserPermission / RolePermission / TeamRelation checksum equal before up, after up, after the second run, after down and after up again: OK';
END $$;

-- S02 (T01) the five Witnesses hold identical "UserPermission" sets: the Witness denials.
DO $$
DECLARE w int[] := ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15]; n int;
BEGIN
  FOR n IN 1..5 LOOP
    IF pg_temp.den(n) IS DISTINCT FROM w THEN RAISE EXCEPTION 'FAIL S02 W% holds % (expected %)', n, pg_temp.den(n), w; END IF;
  END LOOP;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S02 drift: %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS S02 (T01) the five Witnesses hold identical permission sets: OK';
END $$;
CREATE TEMP TABLE t_w AS SELECT pg_temp.den(1) AS w;

-- S03 (T02) allow RT (15) for W3: only W3 loses the RT denial; the answer; one override row; one log row.
DO $$
DECLARE before jsonb := pg_temp.rest(3); w int[] := (SELECT w FROM t_w); r jsonb; o record;
BEGIN
  r := pg_temp.setp(3, 15, 'allow');
  IF r IS DISTINCT FROM pg_temp.ans(3, 15, 'allow', true) THEN RAISE EXCEPTION 'FAIL S03 answer %', r; END IF;
  IF pg_temp.den(3) IS DISTINCT FROM array_remove(w, 15) THEN RAISE EXCEPTION 'FAIL S03 W3 holds %', pg_temp.den(3); END IF;
  IF pg_temp.rest(3) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S03 a row that is not W3''s changed'; END IF;
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['15:allow:active'] THEN RAISE EXCEPTION 'FAIL S03 override rows %', pg_temp.ov(3); END IF;
  SELECT * INTO STRICT o FROM public."UserPermissionOverride" x WHERE x."nCaseid" = pg_temp.c(1) AND x."nUserid" = pg_temp.u(3) AND x."nPMid" = 15;
  IF o."nCreateId" IS DISTINCT FROM pg_temp.u(0) OR o."nUpdateId" IS DISTINCT FROM pg_temp.u(0) OR o."dCreateDt" IS NULL OR o."dUpdateDt" IS NULL THEN
    RAISE EXCEPTION 'FAIL S03 who / when of the override row: %', to_jsonb(o);
  END IF;
  IF pg_temp.lg(3) IS DISTINCT FROM ARRAY['15:allow'] THEN RAISE EXCEPTION 'FAIL S03 log %', pg_temp.lg(3); END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S03 drift: %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS S03 (T02) allow RT for W3: only W3 loses the denial, answer allow / true, one log row: OK';
END $$;

-- S04 (T03) deny FDW (6) for W3 (the Witness role allows it): only W3 gains the row.
DO $$
DECLARE before jsonb := pg_temp.rest(3); w int[] := (SELECT w FROM t_w); r jsonb; n int;
BEGIN
  r := pg_temp.setp(3, 6, 'deny');
  IF r IS DISTINCT FROM pg_temp.ans(3, 6, 'deny', false) THEN RAISE EXCEPTION 'FAIL S04 answer %', r; END IF;
  IF pg_temp.den(3) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14] THEN RAISE EXCEPTION 'FAIL S04 W3 holds %', pg_temp.den(3); END IF;
  IF pg_temp.rest(3) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S04 a row that is not W3''s changed'; END IF;
  FOREACH n IN ARRAY ARRAY[1, 2, 4, 5] LOOP
    IF pg_temp.den(n) IS DISTINCT FROM w THEN RAISE EXCEPTION 'FAIL S04 W% changed: %', n, pg_temp.den(n); END IF;
  END LOOP;
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:active', '15:allow:active'] THEN RAISE EXCEPTION 'FAIL S04 override rows %', pg_temp.ov(3); END IF;
  IF pg_temp.lg(3) IS DISTINCT FROM ARRAY['15:allow', '6:deny'] THEN RAISE EXCEPTION 'FAIL S04 log %', pg_temp.lg(3); END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S04 drift: %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS S04 (T03) deny FDW for W3: only W3 gains the denial, answer deny / false, one more log row: OK';
END $$;

-- S09 et_pm_user_modules: 16 rows { nPMid, cModule, cType, bValue, bRole, cOverride }; W3 (allow RT, deny FDW) and W1
--     (nothing); a user with no row in the case, a missing user and a missing case: one row "User not in case". Read only.
DO $$
DECLARE before jsonb := pg_temp.state(); rows jsonb; e jsonb; pm int; w int[] := (SELECT w FROM t_w); n int; exp jsonb; body jsonb;
BEGIN
  FOREACH n IN ARRAY ARRAY[3, 1] LOOP
    rows := pg_temp.call('et_pm_user_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n)));
    IF jsonb_array_length(rows) <> 16 OR (SELECT count(DISTINCT x->>'nPMid') FROM jsonb_array_elements(rows) x) <> 16 THEN
      RAISE EXCEPTION 'FAIL S09 W%: % rows: %', n, jsonb_array_length(rows), rows;
    END IF;
    FOR e IN SELECT * FROM jsonb_array_elements(rows) LOOP
      pm := (e->>'nPMid')::int;
      SELECT jsonb_build_object('nPMid', m."nPMid", 'cModule', m."cModule", 'cType', m."cType",
               'bValue', CASE WHEN n = 3 AND pm = 15 THEN true WHEN n = 3 AND pm = 6 THEN false ELSE NOT (pm = ANY (w)) END,
               'bRole', NOT (pm = ANY (w)),
               'cOverride', CASE WHEN n = 3 AND pm = 15 THEN 'allow' WHEN n = 3 AND pm = 6 THEN 'deny' END)
        INTO exp FROM public."PermissionModule" m WHERE m."nPMid" = pm;
      IF e IS DISTINCT FROM exp THEN RAISE EXCEPTION 'FAIL S09 W% module %: % (expected %)', n, pm, e, exp; END IF;
    END LOOP;
  END LOOP;
  FOREACH body IN ARRAY ARRAY[
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(9)),
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(8)),
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(2), 'nUserid', pg_temp.u(3)),
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', '10000000-0000-4000-8000-000000000099'),
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)),
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nUserid', pg_temp.u(3)),
      jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', '', 'nUserid', '')] LOOP
    rows := pg_temp.call('et_pm_user_modules', body);
    IF rows IS DISTINCT FROM jsonb_build_array(jsonb_build_object('msg', -1, 'value', 'User not in case')) THEN
      RAISE EXCEPTION 'FAIL S09 % -> % (expected one row, User not in case)', body, rows;
    END IF;
  END LOOP;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S09 et_pm_user_modules changed something'; END IF;
  RAISE NOTICE 'PASS S09 et_pm_user_modules: 16 rows with bValue / bRole / cOverride for W3 and W1; User not in case: OK';
END $$;

-- S11 et_admin_case_assignedusers: one row per "TeamRelation" row of the case, keys t, u, r, b as before plus o = the
--     number of active individual changes: 2 for W3, 0 for everyone else. Read only.
DO $$
DECLARE before jsonb := pg_temp.state(); rows jsonb; got jsonb; exp jsonb;
BEGIN
  rows := pg_temp.call('et_admin_case_assignedusers', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)));
  SELECT jsonb_agg(x ORDER BY x::text) INTO got FROM jsonb_array_elements(rows) x;
  SELECT jsonb_agg(x ORDER BY x::text) INTO exp
    FROM (SELECT jsonb_build_object('t', tr."nTeamid", 'u', tr."nUserid", 'r', tr."nRoleid",
                                    'b', NULLIF(public.et_role_base(tr."nRoleid"), tr."nRoleid"),
                                    'o', CASE WHEN tr."nUserid" = pg_temp.u(3) THEN 2 ELSE 0 END) AS x
            FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1)) s;
  IF jsonb_array_length(rows) <> 10 OR got IS DISTINCT FROM exp THEN RAISE EXCEPTION 'FAIL S11 rows % (expected %)', got, exp; END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S11 et_admin_case_assignedusers changed something'; END IF;
  RAISE NOTICE 'PASS S11 et_admin_case_assignedusers: t, u, r, b as before; o is 2 for W3 and 0 for the others: OK';
END $$;

-- S10 et_user_override_drift: no row so far (checked after each test above). A mismatch made on purpose through the
--     per-user branch of et_pm_update_modules (which does not know individual changes) is reported;
--     et_user_overrides_apply for that person puts it right, and touches nobody else.
DO $$
DECLARE before jsonb := pg_temp.state(); r jsonb;
BEGIN
  r := pg_temp.legacy(3, 15, false);   -- denies RT again although W3 holds "allow"
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u3:15:allow-but-denied'] THEN RAISE EXCEPTION 'FAIL S10 drift after the first mismatch: %', pg_temp.drift(); END IF;
  r := pg_temp.legacy(3, 6, true);     -- allows FDW again although W3 holds "deny"
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u3:6:deny-but-allowed', 'u3:15:allow-but-denied'] THEN RAISE EXCEPTION 'FAIL S10 drift after the second mismatch: %', pg_temp.drift(); END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), ARRAY[pg_temp.u(1), pg_temp.u(9)]);   -- other people: no effect on W3
  IF cardinality(pg_temp.drift()) <> 2 THEN RAISE EXCEPTION 'FAIL S10 apply for other people changed W3: %', pg_temp.drift(); END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), ARRAY[pg_temp.u(3)]);
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S10 drift after apply: %', pg_temp.drift(); END IF;
  IF pg_temp.den(3) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14] THEN RAISE EXCEPTION 'FAIL S10 W3 holds %', pg_temp.den(3); END IF;
  IF pg_temp.rest(3) IS DISTINCT FROM (before->'rows') - 'UserPermission' - 'UserPermissionOverride' - 'UserPermissionOverrideLog'
       || jsonb_build_object('UserPermission', pg_temp.rest(3)->'UserPermission', 'UserPermissionOverride', pg_temp.rest(3)->'UserPermissionOverride',
                             'UserPermissionOverrideLog', pg_temp.rest(3)->'UserPermissionOverrideLog') THEN
    RAISE EXCEPTION 'FAIL S10 another table changed';
  END IF;
  IF pg_temp.tmd5('UserPermissionOverride') IS DISTINCT FROM before->'rows'->>'UserPermissionOverride'
     OR pg_temp.tmd5('UserPermissionOverrideLog') IS DISTINCT FROM before->'rows'->>'UserPermissionOverrideLog' THEN
    RAISE EXCEPTION 'FAIL S10 et_user_overrides_apply wrote to an override table';
  END IF;
  RAISE NOTICE 'PASS S10 et_user_override_drift: empty after each test; reports both kinds of mismatch; apply puts them right: OK';
END $$;

-- S05 (T05) role for RT on W3: the override row is kept but inactive, RT is denied again (the Witness value).
DO $$
DECLARE before jsonb := pg_temp.rest(3); r jsonb;
BEGIN
  r := pg_temp.setp(3, 15, 'role');
  IF r IS DISTINCT FROM pg_temp.ans(3, 15, NULL, false) THEN RAISE EXCEPTION 'FAIL S05 answer %', r; END IF;
  IF pg_temp.den(3) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15] THEN RAISE EXCEPTION 'FAIL S05 W3 holds %', pg_temp.den(3); END IF;
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:active', '15:allow:inactive'] THEN RAISE EXCEPTION 'FAIL S05 override rows %', pg_temp.ov(3); END IF;
  IF pg_temp.rest(3) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL S05 a row that is not W3''s changed'; END IF;
  IF pg_temp.lg(3) IS DISTINCT FROM ARRAY['15:allow', '6:deny', '15:role'] THEN RAISE EXCEPTION 'FAIL S05 log %', pg_temp.lg(3); END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S05 drift: %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS S05 (T05) role for RT on W3: row kept inactive, RT denied again, answer null / false: OK';
END $$;

-- S06 the two-role user (Witness + Default User): bRole is false for a permission denied by EITHER role;
--     et_user_role_denied gives each module once. "role" for such a permission keeps it denied.
DO $$
DECLARE w int[] := (SELECT w FROM t_w); rows jsonb; e jsonb; pm int; d int[]; r jsonb;
BEGIN
  SELECT array_agg(x."nPMid" ORDER BY x."nPMid") INTO d FROM public.et_user_role_denied(pg_temp.c(1), pg_temp.u(7)) x;
  IF d IS DISTINCT FROM w THEN RAISE EXCEPTION 'FAIL S06 et_user_role_denied: % (expected %, each once)', d, w; END IF;
  SELECT array_agg(x."nPMid" ORDER BY x."nPMid") INTO d FROM public.et_user_role_denied(pg_temp.c(1), pg_temp.u(6)) x;
  IF d IS DISTINCT FROM ARRAY[5, 8, 15] THEN RAISE EXCEPTION 'FAIL S06 et_user_role_denied of the Default User: %', d; END IF;
  IF EXISTS (SELECT 1 FROM public.et_user_role_denied(pg_temp.c(1), pg_temp.u(9))) OR EXISTS (SELECT 1 FROM public.et_user_role_denied(NULL, pg_temp.u(7))) THEN
    RAISE EXCEPTION 'FAIL S06 et_user_role_denied of a person not in the case is not empty';
  END IF;
  rows := pg_temp.call('et_pm_user_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(7)));
  FOR e IN SELECT * FROM jsonb_array_elements(rows) LOOP
    pm := (e->>'nPMid')::int;
    IF (e->>'bRole')::boolean IS DISTINCT FROM NOT (pm = ANY (w)) OR e->'cOverride' <> 'null'::jsonb THEN
      RAISE EXCEPTION 'FAIL S06 module %: %', pm, e;
    END IF;
  END LOOP;
  -- WS (1) is denied by Witness only: allow it, then back to the role: denied again.
  r := pg_temp.setp(7, 1, 'allow');
  IF r IS DISTINCT FROM pg_temp.ans(7, 1, 'allow', true) THEN RAISE EXCEPTION 'FAIL S06 allow answer %', r; END IF;
  r := pg_temp.setp(7, 1, 'role');
  IF r IS DISTINCT FROM pg_temp.ans(7, 1, NULL, false) OR pg_temp.den(7) IS DISTINCT FROM w THEN RAISE EXCEPTION 'FAIL S06 role answer % / holds %', r, pg_temp.den(7); END IF;
  RAISE NOTICE 'PASS S06 two-role user: bRole false for a permission denied by either role; role puts the denial back: OK';
END $$;

-- S07 refusals: one row { msg -1, value }, nothing written anywhere.
CREATE FUNCTION pg_temp.refused(p_label text, body jsonb, p_value text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE before jsonb := pg_temp.state(); r jsonb := pg_temp.one('et_pm_user_override_set', body);
BEGIN
  IF r IS DISTINCT FROM jsonb_build_object('msg', -1, 'value', p_value) THEN
    RAISE EXCEPTION 'FAIL % et_pm_user_override_set % -> % (expected msg -1, value %)', p_label, body, r, p_value;
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL % refused but changed something: %', p_label, pg_temp.diff(before, pg_temp.state()); END IF;
END $$;
DO $$
DECLARE ok jsonb := jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(4), 'nPMid', 15, 'cState', 'allow');
BEGIN
  PERFORM pg_temp.refused('S07 no user',        ok - 'nUserid', 'Invalid request');
  PERFORM pg_temp.refused('S07 null user',      ok || '{"nUserid": null}', 'Invalid request');
  PERFORM pg_temp.refused('S07 empty user',     ok || '{"nUserid": ""}', 'Invalid request');
  PERFORM pg_temp.refused('S07 bad user',       ok || '{"nUserid": "not-a-uuid"}', 'Invalid request');
  PERFORM pg_temp.refused('S07 no case',        ok - 'nCaseid', 'Invalid request');
  PERFORM pg_temp.refused('S07 null case',      ok || '{"nCaseid": null}', 'Invalid request');
  PERFORM pg_temp.refused('S07 bad case',       ok || '{"nCaseid": "22"}', 'Invalid request');
  PERFORM pg_temp.refused('S07 no master',      ok - 'nMasterid', 'Invalid request');
  PERFORM pg_temp.refused('S07 bad master',     ok || '{"nMasterid": "x"}', 'Invalid request');
  PERFORM pg_temp.refused('S07 module 0',       ok || '{"nPMid": 0}', 'Invalid request');
  PERFORM pg_temp.refused('S07 module 17',      ok || '{"nPMid": 17}', 'Invalid request');
  PERFORM pg_temp.refused('S07 module -1',      ok || '{"nPMid": -1}', 'Invalid request');
  PERFORM pg_temp.refused('S07 module text',    ok || '{"nPMid": "RT"}', 'Invalid request');
  PERFORM pg_temp.refused('S07 module 1.5',     ok || '{"nPMid": 1.5}', 'Invalid request');
  PERFORM pg_temp.refused('S07 module huge',    ok || '{"nPMid": 99999999999999999999}', 'Invalid request');
  PERFORM pg_temp.refused('S07 no module',      ok - 'nPMid', 'Invalid request');
  PERFORM pg_temp.refused('S07 state x',        ok || '{"cState": "x"}', 'Invalid request');
  PERFORM pg_temp.refused('S07 state ALLOW',    ok || '{"cState": "ALLOW"}', 'Invalid request');
  PERFORM pg_temp.refused('S07 no state',       ok - 'cState', 'Invalid request');
  PERFORM pg_temp.refused('S07 empty request',  '{}', 'Invalid request');
  PERFORM pg_temp.refused('S07 other case user', ok || jsonb_build_object('nUserid', pg_temp.u(8)), 'User not in case');
  PERFORM pg_temp.refused('S07 user in no case', ok || jsonb_build_object('nUserid', pg_temp.u(9)), 'User not in case');
  PERFORM pg_temp.refused('S07 unknown user',   ok || '{"nUserid": "10000000-0000-4000-8000-000000000099"}', 'User not in case');
  PERFORM pg_temp.refused('S07 unknown case',   ok || '{"nCaseid": "20000000-0000-4000-8000-000000000099"}', 'User not in case');
  PERFORM pg_temp.refused('S07 wrong case',     ok || jsonb_build_object('nCaseid', pg_temp.c(2)), 'User not in case');
  PERFORM pg_temp.refused('S07 super admin',    ok || jsonb_build_object('nUserid', pg_temp.u(10)), 'Not allowed');
  PERFORM pg_temp.refused('S07 super admin deny', ok || jsonb_build_object('nUserid', pg_temp.u(10), 'cState', 'deny', 'nPMid', 1), 'Not allowed');
  PERFORM pg_temp.refused('S07 super admin role', ok || jsonb_build_object('nUserid', pg_temp.u(10), 'cState', 'role'), 'Not allowed');
  PERFORM pg_temp.refused('S07 super admin not in case', ok || jsonb_build_object('nUserid', pg_temp.u(0)), 'User not in case');
  RAISE NOTICE 'PASS S07 refusals (missing or malformed id, module 0 / 17 / not a number, unknown state, user of another case, super admin): nothing written: OK';
END $$;

-- S08 the same state sent twice (allow CP (14) for W2): one row; the second call changes only "dUpdateDt" and adds a
--     log row. Two statements, so the two calls have different times.
DO $$
DECLARE r jsonb := pg_temp.setp(2, 14, 'allow');
BEGIN
  IF r IS DISTINCT FROM pg_temp.ans(2, 14, 'allow', true) THEN RAISE EXCEPTION 'FAIL S08 first answer %', r; END IF;
END $$;
CREATE TEMP TABLE t_s08 AS
  SELECT to_jsonb(o) AS o, pg_temp.rest(2) AS rest, pg_temp.den(2) AS den
    FROM public."UserPermissionOverride" o WHERE o."nCaseid" = pg_temp.c(1) AND o."nUserid" = pg_temp.u(2);
DO $$
DECLARE s record; r jsonb := pg_temp.setp(2, 14, 'allow'); o jsonb;
BEGIN
  SELECT * INTO STRICT s FROM t_s08;
  IF r IS DISTINCT FROM pg_temp.ans(2, 14, 'allow', true) THEN RAISE EXCEPTION 'FAIL S08 second answer %', r; END IF;
  SELECT to_jsonb(x) INTO STRICT o FROM public."UserPermissionOverride" x WHERE x."nCaseid" = pg_temp.c(1) AND x."nUserid" = pg_temp.u(2);
  IF o - 'dUpdateDt' IS DISTINCT FROM s.o - 'dUpdateDt' OR NOT (o->>'dUpdateDt')::timestamptz > (s.o->>'dUpdateDt')::timestamptz THEN
    RAISE EXCEPTION 'FAIL S08 the second call changed more than dUpdateDt: % -> %', s.o, o;
  END IF;
  IF pg_temp.den(2) IS DISTINCT FROM s.den OR pg_temp.rest(2) IS DISTINCT FROM s.rest THEN RAISE EXCEPTION 'FAIL S08 the second call changed a permission or another row'; END IF;
  IF pg_temp.lg(2) IS DISTINCT FROM ARRAY['14:allow', '14:allow'] THEN RAISE EXCEPTION 'FAIL S08 log %', pg_temp.lg(2); END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL S08 drift: %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS S08 the same state twice: one row, only dUpdateDt changes, each call logged: OK';
END $$;

-- S31 (T27) audit history. After S03 (allow RT), S04 (deny FDW), S05 (role RT) and a reset of FDW, the log holds one row
--     per action for W3, in order, each with the case, person, permission, action and nMasterid; W3 is back on the
--     Witness set. No function of the database updates or removes a log row, and none removes an override row.
DO $$
DECLARE r jsonb := pg_temp.setp(3, 6, 'role'); bad text;
BEGIN
  IF r IS DISTINCT FROM pg_temp.ans(3, 6, NULL, true) THEN RAISE EXCEPTION 'FAIL S31 reset answer %', r; END IF;
  IF pg_temp.den(3) IS DISTINCT FROM (SELECT w FROM t_w) THEN RAISE EXCEPTION 'FAIL S31 W3 is not back on the Witness set: %', pg_temp.den(3); END IF;
  IF pg_temp.ov(3) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] THEN RAISE EXCEPTION 'FAIL S31 override rows %', pg_temp.ov(3); END IF;
  IF pg_temp.lg(3) IS DISTINCT FROM ARRAY['15:allow', '6:deny', '15:role', '6:role'] THEN RAISE EXCEPTION 'FAIL S31 log of W3: %', pg_temp.lg(3); END IF;
  IF (SELECT count(DISTINCT l."dLogDt") FROM public."UserPermissionOverrideLog" l WHERE l."nUserid" = pg_temp.u(3)) <> 4 THEN
    RAISE EXCEPTION 'FAIL S31 the four log rows of W3 do not have four different times';
  END IF;
  SELECT string_agg(p.oid::regprocedure::text, ', ') INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND (p.prosrc ~* '(update|delete\s+from)\s+(only\s+)?(public\.)?"UserPermissionOverrideLog"'
          OR p.prosrc ~* 'delete\s+from\s+(only\s+)?(public\.)?"UserPermissionOverride"'
          OR p.prosrc ~* 'truncate[^;]*"UserPermissionOverride');
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL S31 a function updates or deletes log rows, or deletes override rows: %', bad; END IF;
  RAISE NOTICE 'PASS S31 (T27) audit history: one log row per action, in order, with case, person, permission, action and nMasterid: OK';
END $$;
-- Every log row seen so far must still be there, unchanged, at the end of the test (checked before D1).
CREATE TEMP TABLE t_log_seen AS SELECT l.* FROM public."UserPermissionOverrideLog" l;

-- S32 (T29) a failure during the "UserPermission" write of et_pm_user_override_set: a trigger made by this test raises
--     on every INSERT and DELETE on "UserPermission". The call fails as a whole: the override row, the log and
--     "UserPermission" are exactly as before. S32a: allow (the write is a DELETE); S32b: deny (an INSERT);
--     S32c: role (W2 holds allow CP: the role's denial is an INSERT). The trigger is dropped afterwards (test objects).
CREATE FUNCTION public.zz_test_s32_fail() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'S32 test trigger: the write to "UserPermission" fails'; END $$;
CREATE TRIGGER zz_test_s32_fail BEFORE INSERT OR DELETE ON public."UserPermission"
  FOR EACH ROW EXECUTE FUNCTION public.zz_test_s32_fail();
CALL pg_temp.mark('S32a');
\echo 'S32a: et_pm_user_override_set allow RT for W4 while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.setp(4, 15, 'allow');
\set ON_ERROR_STOP on
\echo 'S32a: end of the expected ERROR lines.'
CALL pg_temp.same('S32a', '(T29) allow fails inside the UserPermission write: override row, log and UserPermission as before');
CALL pg_temp.mark('S32b');
\echo 'S32b: et_pm_user_override_set deny FDW for W4 while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.setp(4, 6, 'deny');
\set ON_ERROR_STOP on
\echo 'S32b: end of the expected ERROR lines.'
CALL pg_temp.same('S32b', '(T29) deny fails inside the UserPermission write: override row, log and UserPermission as before');
CALL pg_temp.mark('S32c');
\echo 'S32c: et_pm_user_override_set role CP for W2 while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.setp(2, 14, 'role');
\set ON_ERROR_STOP on
\echo 'S32c: end of the expected ERROR lines.'
CALL pg_temp.same('S32c', '(T29) role fails inside the UserPermission write: override row, log and UserPermission as before');
DROP TRIGGER zz_test_s32_fail ON public."UserPermission";
DROP FUNCTION public.zz_test_s32_fail();
-- Without the trigger the same call goes through (so S32a failed because of the trigger, not for another reason).
DO $$
DECLARE r jsonb := pg_temp.setp(4, 15, 'allow');
BEGIN
  IF r IS DISTINCT FROM pg_temp.ans(4, 15, 'allow', true) OR pg_temp.ov(4) IS DISTINCT FROM ARRAY['15:allow:active'] THEN
    RAISE EXCEPTION 'FAIL S32 the call without the trigger: % / %', r, pg_temp.ov(4);
  END IF;
  RAISE NOTICE 'PASS S32 the same call without the trigger is carried out: OK';
END $$;

-- SC et_user_overrides_clear. W5 gets allow RT and deny FDW; W4 holds allow RT (S32). Clearing W5 and a person with no
--    changes (u9): 2 rows changed, W5's rows inactive with who and when, ONE log row for W5 with no module and the
--    action given, nothing for u9, W4 untouched, "UserPermission" not touched. NULL or empty users, NULL case: nothing.
--    An action that is not one of the three "all" actions: an error, nothing written.
--    (One statement per call, so the log rows have different times.)
DO $$ BEGIN PERFORM pg_temp.setp(5, 15, 'allow'); END $$;
DO $$ BEGIN PERFORM pg_temp.setp(5, 6, 'deny'); END $$;
DO $$
DECLARE before_up text; before4 jsonb; n int; st jsonb; failed boolean := false;
BEGIN
  IF pg_temp.ov(5) IS DISTINCT FROM ARRAY['6:deny:active', '15:allow:active'] THEN RAISE EXCEPTION 'FAIL SC setup: %', pg_temp.ov(5); END IF;
  before_up := pg_temp.tmd5('UserPermission'); before4 := pg_temp.rest(5);
  st := pg_temp.state();
  IF public.et_user_overrides_clear(pg_temp.c(1), NULL, 'cleared-removed', pg_temp.u(0)) <> 0
     OR public.et_user_overrides_clear(pg_temp.c(1), '{}', 'cleared-removed', pg_temp.u(0)) <> 0
     OR public.et_user_overrides_clear(NULL, ARRAY[pg_temp.u(5)], 'cleared-removed', pg_temp.u(0)) <> 0
     OR public.et_user_overrides_clear(pg_temp.c(2), ARRAY[pg_temp.u(5)], 'cleared-removed', pg_temp.u(0)) <> 0
     OR public.et_user_overrides_clear(pg_temp.c(1), ARRAY[pg_temp.u(9)], 'cleared-removed', pg_temp.u(0)) <> 0 THEN
    RAISE EXCEPTION 'FAIL SC a clear of nobody did not return 0';
  END IF;
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL SC a clear of nobody wrote something: %', pg_temp.diff(st, pg_temp.state()); END IF;
  BEGIN
    n := public.et_user_overrides_clear(pg_temp.c(1), ARRAY[pg_temp.u(5)], 'allow', pg_temp.u(0));
  EXCEPTION WHEN OTHERS THEN failed := true;
  END;
  IF NOT failed OR pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL SC an unknown action was accepted, or wrote something'; END IF;
  n := public.et_user_overrides_clear(pg_temp.c(1), ARRAY[pg_temp.u(5), pg_temp.u(9)], 'cleared-role-change', pg_temp.u(0));
  IF n <> 2 THEN RAISE EXCEPTION 'FAIL SC returned % (expected 2)', n; END IF;
  IF pg_temp.ov(5) IS DISTINCT FROM ARRAY['6:deny:inactive', '15:allow:inactive'] THEN RAISE EXCEPTION 'FAIL SC override rows of W5: %', pg_temp.ov(5); END IF;
  IF EXISTS (SELECT 1 FROM public."UserPermissionOverride" o WHERE o."nUserid" = pg_temp.u(5) AND (o."nUpdateId" IS DISTINCT FROM pg_temp.u(0) OR o."dUpdateDt" IS NULL)) THEN
    RAISE EXCEPTION 'FAIL SC who / when of the cleared rows';
  END IF;
  IF pg_temp.lg(5) IS DISTINCT FROM ARRAY['15:allow', '6:deny', '-:cleared-role-change'] THEN RAISE EXCEPTION 'FAIL SC log of W5: %', pg_temp.lg(5); END IF;
  IF EXISTS (SELECT 1 FROM public."UserPermissionOverrideLog" l WHERE l."nUserid" = pg_temp.u(9)) THEN RAISE EXCEPTION 'FAIL SC a log row for a person with no changes'; END IF;
  IF pg_temp.tmd5('UserPermission') IS DISTINCT FROM before_up THEN RAISE EXCEPTION 'FAIL SC et_user_overrides_clear touched "UserPermission"'; END IF;
  IF pg_temp.rest(5) IS DISTINCT FROM before4 OR pg_temp.ov(4) IS DISTINCT FROM ARRAY['15:allow:active'] THEN RAISE EXCEPTION 'FAIL SC another person''s rows changed'; END IF;
  IF public.et_user_overrides_clear(pg_temp.c(1), ARRAY[pg_temp.u(5)], 'reset-all', pg_temp.u(0)) <> 0 OR cardinality(pg_temp.lg(5)) <> 3 THEN
    RAISE EXCEPTION 'FAIL SC a second clear changed or logged something';
  END IF;
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL SC drift (inactive rows must not count): %', pg_temp.drift(); END IF;
  RAISE NOTICE 'PASS SC et_user_overrides_clear: rows inactive, one log row per person, UserPermission untouched, others untouched: OK';
END $$;

-- SA et_user_overrides_apply. Active now: W2 allow CP (14), W4 allow RT (15). Both are broken on purpose (the per-user
--    branch of et_pm_update_modules); an active "deny" of a person with NO row in the case is put in by hand (it cannot
--    be made through et_pm_user_override_set). apply(case, NULL) = everyone: both put right, nothing written for the
--    person who is not in the case, W5's inactive rows not applied; a second apply changes nothing; a NULL case: nothing.
DO $$
DECLARE r jsonb; st jsonb; before_ov text; d5 int[] := pg_temp.den(5);
BEGIN
  r := pg_temp.legacy(2, 14, false); r := pg_temp.legacy(4, 15, false);
  INSERT INTO public."UserPermissionOverride" ("nCaseid", "nUserid", "nPMid", "bAllow", "nCreateId")
    VALUES (pg_temp.c(1), pg_temp.u(9), 6, false, pg_temp.u(0));
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u2:14:allow-but-denied', 'u4:15:allow-but-denied'] THEN RAISE EXCEPTION 'FAIL SA drift before apply: %', pg_temp.drift(); END IF;
  before_ov := pg_temp.tmd5('UserPermissionOverride') || pg_temp.tmd5('UserPermissionOverrideLog');
  st := pg_temp.state();
  PERFORM public.et_user_overrides_apply(NULL, NULL);
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL SA apply with a NULL case wrote something'; END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(2), NULL);
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL SA apply for another case wrote something'; END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), NULL);
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL SA drift after apply: %', pg_temp.drift(); END IF;
  IF pg_temp.den(2) IS DISTINCT FROM array_remove((SELECT w FROM t_w), 14) OR pg_temp.den(4) IS DISTINCT FROM array_remove((SELECT w FROM t_w), 15) THEN
    RAISE EXCEPTION 'FAIL SA W2 holds %, W4 holds %', pg_temp.den(2), pg_temp.den(4);
  END IF;
  IF EXISTS (SELECT 1 FROM public."UserPermission" up WHERE up."nUserid" = pg_temp.u(9)) THEN RAISE EXCEPTION 'FAIL SA a row was written for a person who is not in the case'; END IF;
  IF pg_temp.den(5) IS DISTINCT FROM d5 THEN RAISE EXCEPTION 'FAIL SA inactive rows were applied: W5 holds %', pg_temp.den(5); END IF;
  IF pg_temp.tmd5('UserPermissionOverride') || pg_temp.tmd5('UserPermissionOverrideLog') IS DISTINCT FROM before_ov THEN RAISE EXCEPTION 'FAIL SA apply wrote to an override table'; END IF;
  st := pg_temp.state();
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), NULL);
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL SA a second apply changed something'; END IF;
  -- The hand-made row of the person who is not in the case is made inactive the way a removal will do it.
  IF public.et_user_overrides_clear(pg_temp.c(1), ARRAY[pg_temp.u(9)], 'cleared-removed', pg_temp.u(0)) <> 1 THEN RAISE EXCEPTION 'FAIL SA clear of the hand-made row'; END IF;
  -- A member with only an INACTIVE row in the case (u11) can hold a change, and it is applied.
  r := pg_temp.setp(11, 15, 'allow');
  IF r IS DISTINCT FROM pg_temp.ans(11, 15, 'allow', true) OR pg_temp.den(11) IS DISTINCT FROM array_remove((SELECT w FROM t_w), 15) THEN
    RAISE EXCEPTION 'FAIL SA inactive member: % / %', r, pg_temp.den(11);
  END IF;
  RAISE NOTICE 'PASS SA et_user_overrides_apply: everyone when users is NULL, only active rows, only people with a row in the case, repeatable: OK';
END $$;

-- The log is append only: every row seen after S31 is still there, unchanged; no override row was ever removed.
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_log_seen s WHERE NOT EXISTS (SELECT 1 FROM public."UserPermissionOverrideLog" l WHERE l = s::text::public."UserPermissionOverrideLog")) THEN
    RAISE EXCEPTION 'FAIL S31 a log row was updated or removed';
  END IF;
  IF (SELECT count(*) FROM public."UserPermissionOverride") <> 9 THEN
    RAISE EXCEPTION 'FAIL S31 override rows: % (expected 9: every change ever made is still a row)', (SELECT count(*) FROM public."UserPermissionOverride");
  END IF;
  RAISE NOTICE 'PASS S31 (T27) no log row was updated or removed; every override row is still there: OK';
END $$;

-- U the up script once more, now that the tables hold rows: nothing changed.
CALL pg_temp.mark('U');
\ir 2026-12-08_user_permission_override.up.sql
CALL pg_temp.same('U', 'up again over tables that hold rows: nothing changed');

-- G3 the rollback over a body that is not the up script's (a later migration, a hand edit): refused, nothing changed.
SELECT set_config('etabella.drop_user_permission_overrides', 'yes', false) AS drop_setting;
CALL pg_temp.mark('G3', 'public.et_user_overrides_apply(uuid, uuid[])');
\echo 'G3: loading the down script over a changed et_user_overrides_apply. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('G3', 'down over a changed body: refused, nothing changed');

-- RO the rollback while another function still calls one of this migration's functions: refused, nothing changed. The
--    stand-in is dropped afterwards (a function this test created; no data).
CREATE FUNCTION public.zz_test_later_caller() RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM public.ET_USER_OVERRIDES_APPLY(NULL, NULL); END $$;
CALL pg_temp.mark('RO');
\echo 'RO: loading the down script while another function calls et_user_overrides_apply. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'RO: end of the expected ERROR lines.'
CALL pg_temp.same('RO', 'down while another function calls one of them: refused, nothing changed');
DROP FUNCTION public.zz_test_later_caller();
SELECT set_config('etabella.drop_user_permission_overrides', '', false) AS drop_setting;

-- D1 the rollback without the session setting etabella.drop_user_permission_overrides = yes: refused, nothing changed.
CALL pg_temp.mark('D1');
\echo 'D1: loading the down script without etabella.drop_user_permission_overrides. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('D1', 'down without the session setting: refused, nothing changed');
SELECT set_config('etabella.drop_user_permission_overrides', 'no', false) AS drop_setting;
\echo 'D1: loading the down script with etabella.drop_user_permission_overrides = no. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08_user_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('D1', 'down with the session setting set to no: refused, nothing changed');

-- D1 with the setting: the five new functions gone, the two replaced ones back on their previous bodies, both tables
--    dropped; every function is as before the up script ever ran; no row of any other table changed.
CREATE TEMP TABLE t_before_down AS SELECT pg_temp.state() AS st, pg_temp.tri() AS tri;
SELECT set_config('etabella.drop_user_permission_overrides', 'yes', false) AS drop_setting;
\ir 2026-12-08_user_permission_override.down.sql
SELECT set_config('etabella.drop_user_permission_overrides', '', false) AS drop_setting;
DO $$
DECLARE b jsonb := (SELECT st FROM t_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT string_agg(f.sig, ', ') INTO bad FROM t_fn f WHERE f.is_new AND to_regprocedure(f.sig) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 still there: %', bad; END IF;
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE NOT f.is_new AND pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 previous bodies not back: %', bad; END IF;
  IF to_regclass('public."UserPermissionOverride"') IS NOT NULL OR to_regclass('public."UserPermissionOverrideLog"') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL D1 a table is still there';
  END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t_pre t) THEN
    RAISE EXCEPTION 'FAIL D1 the functions are not as before the up script: %', pg_temp.diff((SELECT t.st FROM t_pre t), st);
  END IF;
  IF st->'rows' IS DISTINCT FROM (b->'rows') - 'UserPermissionOverride' - 'UserPermissionOverrideLog' THEN
    RAISE EXCEPTION 'FAIL D1 the down script changed a row of another table: %', pg_temp.diff(b, st);
  END IF;
  IF pg_temp.tri() IS DISTINCT FROM (SELECT tri FROM t_before_down) THEN RAISE EXCEPTION 'FAIL D1 / S33 checksum changed by the down script'; END IF;
  RAISE NOTICE 'PASS D1 down with the session setting: functions gone, previous bodies back, tables dropped, no other row changed: OK';
END $$;

-- D2 the up script again: the same hashes, two empty tables, no existing row changed.
\ir 2026-12-08_user_permission_override.up.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from the first up'; END IF;
  IF (SELECT count(*) FROM public."UserPermissionOverride") <> 0 OR (SELECT count(*) FROM public."UserPermissionOverrideLog") <> 0 THEN
    RAISE EXCEPTION 'FAIL D2 a new table is not empty';
  END IF;
  IF pg_temp.tri() IS DISTINCT FROM (SELECT tri FROM t_before_down) THEN RAISE EXCEPTION 'FAIL D2 / S33 checksum changed by the up script'; END IF;
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hashes, empty tables, no existing row changed: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-08_user_permission_override (G0 G1a G1b G1c G2 S01 S33 S02 S03 S04 S09 S11 S10 S05 S06 S07 S08 S31 S32 SC SA U G3 RO D1 D2): OK'
