-- 2026-12-08d_team_permission_override.test.sql
--
-- Scratch-database test of 2026-12-08d_team_permission_override.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * The fixture is the one of 2026-12-08c_team_default_role.test.sql, verbatim (same tables, roles, modules, cases,
--     teams, users, helpers; migrations A to E, 2026-12-06e, 2026-12-06f loaded in release order; its fixture additions),
--     then the sp-audit bodies of et_teams and et_combo_teams, Migration A (2026-12-08_user_permission_override.up.sql),
--     Migration B (2026-12-08b_override_survives_role_writes.up.sql), and Migration C (2026-12-08c_team_default_role.up.sql).
--     Then this test's own fixture: a super admin u30, the roles Paralegal (Default User + ED denied) and Boss (based on
--     Case Admin), the teams Alpha / Beta / Gamma, their members (through et_user_team_management) and two older
--     per-person differences with no change record (decision D8): u14 also denied AM (9), u15 (Case Admin) also denied CT (2).
--       GC   the up script before Migration C: refused;
--       G0   the up script on a database the guard does not expect: refused;
--       G1a..G1g, G1i..G1k  the up script over a foreign body of each of the ten replaced functions: refused, kept;
--       G1h  the up script over a foreign et_perm_recompute: refused;
--       G2   the up script while a table "TeamPermissionOverride" already exists: refused;
--       T01  the up script: two empty tables, fourteen hashes, no other function and no existing row changed;
--       T02  the up script a second time: nothing changed;   CY  up / down / up: equal before up and after down;
--       T03  an Allow on a permission the role denies removes that denial of every member it applies to;
--       T04  a Deny adds one row, never two;   T05  'role' restores the role's value and keeps the row, inactive;
--       T05b 'role' where the team has no active change: nothing written (an older per-person denial stays);
--       T09  (Review Focus 4) super admins and Case Admins: rows unchanged by any team change;
--       T06  (Review Focus 1) role toggle / role reset / global apply after a team Allow: the member keeps it;
--       T07  (Review Focus 2) a person's own Deny wins over the team's Allow; back to role = the team's Allow;
--       T08  (Review Focus 3) a person moved off a team with Allow RT loses it; other permissions untouched;
--       T10  (Review Focus 5) a team of another case: 'Team not in case'; bad requests: 'Invalid request'; nothing written;
--       T11  two teams of one person disagree: Deny wins;
--       T14  a team removed (et_teambuilder 'D'): changes inactive + one log row, members at the role's value;
--       T12  a new member gets the team layer (both member functions; a team default role too);
--       T13  a member removed from the case: no row left;
--       T15  a failure inside the "UserPermission" write (setter and team removal): every table as before;
--       T16  et_teams: nPermChanges;   T17  et_pm_user_modules: cTeam;   T17b et_pm_team_modules;
--       T18  et_user_override_drift: empty after the team changes; reports a missing team effect (and a person's);
--            et_user_overrides_apply repairs it;
--       T20  a role change from the users list (et_global_userrole_set) keeps the team's change for that person;
--       T21  a person's "Reset to role" (et_pm_reset_permission) keeps the team's change and clears the person's own;
--       T22  the old per-user et_pm_update_modules call, deny where the team allows: a person Deny, stays denied;
--       T23  the same, allow where the team denies: a person Allow, allowed;
--       T24  the same with the team's own value (or the role's, with no team change): recorded as 'role';
--       T25  et_user_overrides_apply has no team part for a case without an active team change;
--       T26  a team removed: a member who stays on another team gets that team's layer;
--       U    the up script again at the end: nothing changed;
--       T19  the rollback: refused over a changed body (G3), while another function uses it (RO), without the session
--            setting (D1); with it: the previous bodies back (hash check), four functions and two tables gone, no other
--            row changed; then the up script again (D2): the same hashes.
--     The tests run in the order above (T09 after T05, T14 before T12: the member functions write one team per person,
--     so the two-team person of T11 must be used before them).
--   * Expected ERROR lines are announced with \echo before each refused load or failing call.
--   * Every PASS line ends with OK. Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-08d_team_permission_override.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'team permission override test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'team permission override test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- ---------------------------------------------------------------------------------------------------------------------
-- The fixture of 2026-12-08c_team_default_role.test.sql, verbatim.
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
-- The fixture additions of 2026-12-08c_team_default_role.test.sql, verbatim.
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

-- ---------------------------------------------------------------------------------------------------------------------
-- This migration's own fixture additions, helpers and tests.
-- u30 Sam Super: a super admin who is made an ordinary (Default User) member of a team below.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  ('10000000-0000-4000-8000-000000000030', 'Sam', 'Super', 'sam.super@example.test', true, 'A');
CREATE FUNCTION pg_temp.tc2() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000021'::uuid $$;
-- trc(n): user n's number of "TeamRelation" rows in c1.
CREATE FUNCTION pg_temp.trc(n int) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = pg_temp.u(n) $$;
-- The role-level writers (as in 2026-12-08b_override_survives_role_writes.test.sql). tog(role, pm, allowed): role toggle
-- in c1.  rreset(role): role "Reset to default" in c1.  preset(n): person "Reset to role" for user n in c1.
-- gapply(role): the global "apply to all cases" given its own preview: { preview, apply }.  urole(n, role):
-- et_global_userrole_set for user n in c1 by the super admin u0.
CREATE FUNCTION pg_temp.tog(p_role uuid, pm int, allowed boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('role toggle', pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1),
                     'nRoleid', p_role, 'nPMid', pm, 'bValue', allowed)), 'Updated');
END $$;
CREATE FUNCTION pg_temp.rreset(p_role uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('role reset', pg_temp.one('et_pm_reset_permission', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', p_role)), 'Updated');
END $$;
CREATE FUNCTION pg_temp.preset(n int) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.ok('person reset', pg_temp.one('et_pm_reset_permission', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n))), 'Updated');
END $$;
CREATE FUNCTION pg_temp.gapply(p_role uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE pv jsonb := pg_temp.one('et_global_role_apply_preview', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', p_role));
BEGIN
  IF pv->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'FAIL preview answered %', pv; END IF;
  RETURN jsonb_build_object('preview', pv, 'apply', pg_temp.one('et_global_role_apply', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', p_role,
           'nVersion', pv->'nVersion', 'nCases', pv->'nCases', 'nPeople', pv->'nPeople', 'nPeopleDisabled', pv->'nPeopleDisabled')));
END $$;
CREATE FUNCTION pg_temp.urole(n int, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_global_userrole_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n), 'nRoleid', p_role)) $$;
-- jwithout(n): jUsers for et_admin_case_teamsetup: every member of c1 on their own team, except user n (removed).
CREATE FUNCTION pg_temp.jwithout(p_without int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('u', m.u, 't', m.t)), '[]'::jsonb)
    FROM (SELECT tr."nUserid" AS u, (array_agg(tr."nTeamid" ORDER BY tr."nTeamid"))[1] AS t
            FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" <> pg_temp.u(p_without)
           GROUP BY tr."nUserid") m $$;
-- uph(users): the "UserPermission" rows of these users in c1, every column, as a hash.
CREATE FUNCTION pg_temp.uph(p_users int[]) RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM public."UserPermission" x
   WHERE x."nCaseid" = pg_temp.c(1) AND x."nUserid" IN (SELECT pg_temp.u(n) FROM unnest(p_users) n) $$;
-- others(users): every table's rows except this migration's two tables, with "UserPermission" WITHOUT these users' rows
-- of c1 (what a change for these users must leave as it is).
CREATE FUNCTION pg_temp.others(p_users int[]) RETURNS jsonb LANGUAGE sql AS $$
  SELECT (pg_temp.snap() - 'UserPermission' - 'TeamPermissionOverride' - 'TeamPermissionOverrideLog')
         || jsonb_build_object('UserPermission', (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM public."UserPermission" x
                                                   WHERE NOT (x."nCaseid" = pg_temp.c(1) AND x."nUserid" IN (SELECT pg_temp.u(n) FROM unnest(p_users) n)))) $$;
-- um(n): every row et_pm_user_modules answers for user n in c1.  umrow(n, pm): that module's row.
CREATE FUNCTION pg_temp.um(n int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_pm_user_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(n))) $$;
CREATE FUNCTION pg_temp.umrow(n int, pm int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT x FROM jsonb_array_elements(pg_temp.um(n)) x WHERE (x->>'nPMid')::int = pm $$;
-- teams([fn]): what et_teams (or another team list) answers for c1, sorted by team.  pc(team): its nPermChanges.
CREATE FUNCTION pg_temp.teams(p_fn text DEFAULT 'et_teams') RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(x ORDER BY x->>'nTeamid'), '[]'::jsonb)
    FROM jsonb_array_elements(pg_temp.call(p_fn, jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)))) x $$;
CREATE FUNCTION pg_temp.pc(p_team uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT x->'nPermChanges' FROM jsonb_array_elements(pg_temp.teams()) x WHERE x->>'nTeamid' = p_team::text $$;
-- tm_rows(body): what et_pm_team_modules answers.
CREATE FUNCTION pg_temp.tmods(body jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_pm_team_modules', body) $$;
-- tset(team, pm, state): et_pm_team_override_set in c1 by the super admin u0; the one row it answers.
-- tans(team, pm, override, members): the row a successful call answers.  tok(label, team, pm, state, override, members):
-- the call must answer exactly that.
CREATE FUNCTION pg_temp.tset(p_team uuid, pm int, st text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_pm_team_override_set', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1),
                     'nTeamid', p_team, 'nPMid', pm, 'cState', st)) $$;
CREATE FUNCTION pg_temp.tans(p_team uuid, pm int, ov text, n int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('msg', 1, 'value', 'Updated', 'nTeamid', p_team, 'nPMid', pm, 'cOverride', ov, 'nMembers', n) $$;
CREATE FUNCTION pg_temp.tok(p_label text, p_team uuid, pm int, st text, ov text, n int) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.tset(p_team, pm, st);
BEGIN
  IF r IS DISTINCT FROM pg_temp.tans(p_team, pm, ov, n) THEN
    RAISE EXCEPTION 'FAIL % et_pm_team_override_set % % % answered % (expected %)', p_label, p_team, pm, st, r, pg_temp.tans(p_team, pm, ov, n);
  END IF;
END $$;
-- dd(label): et_user_override_drift(c1) must be empty.
CREATE FUNCTION pg_temp.dd(p_label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF pg_temp.drift() <> '{}' THEN RAISE EXCEPTION 'FAIL % drift %', p_label, pg_temp.drift(); END IF;
END $$;
-- dn(label, n, expected): user n's denials in c1 must be exactly these (den() fails on a duplicate row).
CREATE FUNCTION pg_temp.dn(p_label text, n int, e int[]) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF pg_temp.den(n) IS DISTINCT FROM e THEN RAISE EXCEPTION 'FAIL % user % holds % (expected %)', p_label, n, pg_temp.den(n), e; END IF;
END $$;
-- The next helpers read this migration's objects, which do not exist yet: not checked at creation.
SET check_function_bodies = off;
-- tov(team): the team's rows of "TeamPermissionOverride" in c1 as 'pm:allow|deny:active|inactive', by module.
CREATE FUNCTION pg_temp.tov(p_team uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(o."nPMid" || ':' || CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END || ':'
                            || CASE WHEN o."bActive" THEN 'active' ELSE 'inactive' END ORDER BY o."nPMid"), '{}')
    FROM public."TeamPermissionOverride" o WHERE o."nCaseid" = pg_temp.c(1) AND o."nTeamid" = p_team $$;
-- tlg(team): the team's log rows in c1 as 'pm:action' ('-' for no module), sorted as text in the C collation (rows of
-- one transaction share their time); fails when a row was not written for nMasterid u0.
CREATE FUNCTION pg_temp.tlg(p_team uuid) RETURNS text[] LANGUAGE plpgsql AS $$
DECLARE a text[];
BEGIN
  IF EXISTS (SELECT 1 FROM public."TeamPermissionOverrideLog" l WHERE l."nTeamid" = p_team AND l."nMasterid" IS DISTINCT FROM pg_temp.u(0)) THEN
    RAISE EXCEPTION 'FAIL a log row of team % was not written for nMasterid u0', p_team;
  END IF;
  SELECT COALESCE(array_agg(s.x ORDER BY s.x COLLATE "C"), '{}') INTO a
    FROM (SELECT COALESCE(l."nPMid"::text, '-') || ':' || l."cAction" AS x FROM public."TeamPermissionOverrideLog" l
           WHERE l."nCaseid" = pg_temp.c(1) AND l."nTeamid" = p_team) s;
  RETURN a;
END $$;
-- vd(n): et_team_perm_verdict(c1, user n) as 'pm:allow|deny', by module.
CREATE FUNCTION pg_temp.vd(n int) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(v."nPMid" || ':' || CASE WHEN v."bAllow" THEN 'allow' ELSE 'deny' END ORDER BY v."nPMid"), '{}')
    FROM public.et_team_perm_verdict(pg_temp.c(1), pg_temp.u(n)) v $$;
SET check_function_bodies = on;

-- The hashes this migration's scripts expect (the same literals as in the up and down scripts).
CREATE TEMP TABLE t_fn (sig text PRIMARY KEY, prev text, own text NOT NULL);
INSERT INTO t_fn VALUES
  ('public.et_user_overrides_apply(uuid, uuid[])', '20daf3df210d024be06cf8b555fb437a', '1014cfc790777295115b0d56ec2ee7c7'),
  ('public.et_pm_user_modules(json, refcursor)', 'd7ee6dbedd41ffc70d224d367dc2a419', 'b899551278bba3e7918ceef9b80d05df'),
  ('public.et_user_override_drift(uuid)', '1bacc83581f25a3e3b1cb12d115f7d56', '713e727093b252d4af9553ea44ce2b04'),
  ('public.et_user_team_management(json, refcursor)', '9d1e170da5aace729965b2abd09ffc01', '2603a5df3df3bf87d76a07680c869044'),
  ('public.et_admin_case_teamsetup(json, refcursor)', '961562bed59bb493fa69b00169376c4c', 'dfa8415343e38db907ca4919cc0e7f08'),
  ('public.et_teambuilder(json, refcursor)', '447eadf4b303347c716f84a19fa73865', '49144d1b8763ad3b77555e9ad1e54fd5'),
  ('public.et_teams(json, refcursor)', 'ea48543aece9653edf73566f3d08b69c', '84f75f88c2ad0a86444af9698773bfed'),
  ('public.et_pm_update_modules(json, refcursor)', '4a8be982853c0078b29959da3be8cdc1', 'e77d529a5e40ee21fd4f201d22983ca1'),
  ('public.et_pm_reset_permission(json, refcursor)', '07ee724dcf4bee710cbc6356f0a8e1bd', 'bea9107e9cefb26fc01d914f1b82efe4'),
  ('public.et_global_userrole_set(json, refcursor)', '632efb211492c92e0137082d7db3f037', 'ac6713af943276adc1fffd17b5387034'),
  ('public.et_team_perm_verdict(uuid, uuid)', NULL, '8fafa47304927c0dc0d61277d2808e0a'),
  ('public.et_perm_recompute(uuid, uuid[], integer[])', NULL, '19500f5abdd2e6512a5e0de8f959c38d'),
  ('public.et_pm_team_override_set(json, refcursor)', NULL, '92fa014da49c5585b207715f807ddce8'),
  ('public.et_pm_team_modules(json, refcursor)', NULL, 'c7778fdd79657b846774e79c0c85273e');

-- The sp-audit bodies of the two team lists (no migration replaced them before C), then Migrations A and B.
\ir ../../sp-audit/sp/public/et_teams.sql
\ir ../../sp-audit/sp/public/et_combo_teams.sql
\ir 2026-12-08_user_permission_override.up.sql
\ir 2026-12-08b_override_survives_role_writes.up.sql

-- GC the up script before Migration C (2026-12-08c_team_default_role): refused, nothing changed.
CALL pg_temp.mark('GC');
\echo 'GC: loading the up script before Migration C. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'GC: end of the expected ERROR lines.'
CALL pg_temp.same('GC', 'up before Migration C: refused, nothing changed');

\ir 2026-12-08c_team_default_role.up.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'setup: a function this migration replaces does not hold its previous body, or a new one exists: %', bad; END IF;
  IF to_regclass('public."TeamPermissionOverride"') IS NOT NULL OR to_regclass('public."TeamPermissionOverrideLog"') IS NOT NULL THEN
    RAISE EXCEPTION 'setup: a table of this migration exists before the up script ran';
  END IF;
END $$;

-- This test's fixture, through the functions of A, B and C:
--   roles of c1: Paralegal (copied from Default User, then ED (10) denied: denies 5, 8, 10, 15), Boss (copied from
--   Case Admin: based on it);
--   teams of c1: Alpha, Beta, Gamma (et_teambuilder, no default role);
--   members (et_user_team_management, new to the case): Alpha u12, u13 (Default User), u14 (Paralegal), u15 (Case
--   Admin), u16 (Boss), u30 (super admin, Default User); Beta u17, u18 (Default User); Gamma u19 (Default User);
--   two older per-person differences with no change record (decision D8), put in by hand: u14 also denied AM (9), u15
--   also denied CT (2).
DO $$
DECLARE du uuid := pg_temp.du();
BEGIN
  PERFORM pg_temp.mkrole('Paralegal', 1, du);
  PERFORM pg_temp.mkrole('Boss', 1, pg_temp.ca());
  PERFORM pg_temp.tog(pg_temp.r('Paralegal'), 10, false);
  IF pg_temp.rden(pg_temp.r('Paralegal')) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN RAISE EXCEPTION 'setup: Paralegal denies %', pg_temp.rden(pg_temp.r('Paralegal')); END IF;
  IF public.et_role_base(pg_temp.r('Boss')) IS DISTINCT FROM pg_temp.ca() THEN RAISE EXCEPTION 'setup: Boss is not based on Case Admin'; END IF;
  PERFORM pg_temp.mkteam('Alpha'); PERFORM pg_temp.mkteam('Beta'); PERFORM pg_temp.mkteam('Gamma');
  INSERT INTO t_team VALUES ('Witnesses', pg_temp.tw1()), ('Claimant', pg_temp.tc1());
  PERFORM pg_temp.utm(12, pg_temp.t('Alpha'), NULL);
  PERFORM pg_temp.utm(13, pg_temp.t('Alpha'), NULL);
  PERFORM pg_temp.utm(14, pg_temp.t('Alpha'), pg_temp.r('Paralegal'));
  PERFORM pg_temp.utm(15, pg_temp.t('Alpha'), pg_temp.ca());
  PERFORM pg_temp.utm(16, pg_temp.t('Alpha'), pg_temp.r('Boss'));
  PERFORM pg_temp.utm(30, pg_temp.t('Alpha'), NULL);
  PERFORM pg_temp.utm(17, pg_temp.t('Beta'), NULL);
  PERFORM pg_temp.utm(18, pg_temp.t('Beta'), NULL);
  PERFORM pg_temp.utm(19, pg_temp.t('Gamma'), NULL);
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt") VALUES
    (9, 'R', pg_temp.c(1), pg_temp.u(14), now()), (2, 'R', pg_temp.c(1), pg_temp.u(15), now());
  PERFORM pg_temp.newm('setup', 12, du); PERFORM pg_temp.newm('setup', 13, du); PERFORM pg_temp.newm('setup', 30, du);
  PERFORM pg_temp.newm('setup', 17, du); PERFORM pg_temp.newm('setup', 18, du); PERFORM pg_temp.newm('setup', 19, du);
  PERFORM pg_temp.newm('setup', 16, pg_temp.r('Boss'));
  PERFORM pg_temp.dn('setup', 14, ARRAY[5, 8, 9, 10, 15]); PERFORM pg_temp.dn('setup', 15, ARRAY[2, 5, 15]);
  IF pg_temp.rl(14) IS DISTINCT FROM pg_temp.r('Paralegal') OR pg_temp.rl(15) IS DISTINCT FROM pg_temp.ca() THEN RAISE EXCEPTION 'setup: roles of u14 / u15'; END IF;
END $$;

-- The state before this migration's up script ever ran.
CREATE TEMP TABLE t_pre AS SELECT pg_temp.state() AS st;

-- G0 the up script on a database the guard does not expect: refused, nothing changed.
CALL pg_temp.mark('G0');
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('G0', 'up on a database the guard does not expect: refused, nothing changed');

-- G1 one of the ten replaced functions holds a foreign body (a hand edit, a later migration): refused, the body kept.
CALL pg_temp.mark('G1a', 'public.et_user_overrides_apply(uuid, uuid[])');
\echo 'G1a: loading the up script over a foreign et_user_overrides_apply. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('G1a', 'up over a foreign et_user_overrides_apply: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1b', 'public.et_pm_user_modules(json, refcursor)');
\echo 'G1b: loading the up script over a foreign et_pm_user_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('G1b', 'up over a foreign et_pm_user_modules: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1c', 'public.et_user_override_drift(uuid)');
\echo 'G1c: loading the up script over a foreign et_user_override_drift. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('G1c', 'up over a foreign et_user_override_drift: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1d', 'public.et_user_team_management(json, refcursor)');
\echo 'G1d: loading the up script over a foreign et_user_team_management. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1d: end of the expected ERROR lines.'
CALL pg_temp.same('G1d', 'up over a foreign et_user_team_management: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1e', 'public.et_admin_case_teamsetup(json, refcursor)');
\echo 'G1e: loading the up script over a foreign et_admin_case_teamsetup. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1e: end of the expected ERROR lines.'
CALL pg_temp.same('G1e', 'up over a foreign et_admin_case_teamsetup: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1f', 'public.et_teambuilder(json, refcursor)');
\echo 'G1f: loading the up script over a foreign et_teambuilder. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1f: end of the expected ERROR lines.'
CALL pg_temp.same('G1f', 'up over a foreign et_teambuilder: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1g', 'public.et_teams(json, refcursor)');
\echo 'G1g: loading the up script over a foreign et_teams. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1g: end of the expected ERROR lines.'
CALL pg_temp.same('G1g', 'up over a foreign et_teams: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1i', 'public.et_pm_update_modules(json, refcursor)');
\echo 'G1i: loading the up script over a foreign et_pm_update_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1i: end of the expected ERROR lines.'
CALL pg_temp.same('G1i', 'up over a foreign et_pm_update_modules: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1j', 'public.et_pm_reset_permission(json, refcursor)');
\echo 'G1j: loading the up script over a foreign et_pm_reset_permission. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1j: end of the expected ERROR lines.'
CALL pg_temp.same('G1j', 'up over a foreign et_pm_reset_permission: refused, the foreign body kept, nothing changed');

CALL pg_temp.mark('G1k', 'public.et_global_userrole_set(json, refcursor)');
\echo 'G1k: loading the up script over a foreign et_global_userrole_set. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1k: end of the expected ERROR lines.'
CALL pg_temp.same('G1k', 'up over a foreign et_global_userrole_set: refused, the foreign body kept, nothing changed');

-- G1h a function named et_perm_recompute already exists with another body: refused, kept. Dropped afterwards (a
--     function this test created; no data).
CREATE FUNCTION public.et_perm_recompute(p_case uuid, p_users uuid[], p_pms int[]) RETURNS void LANGUAGE sql AS $$ SELECT $$;
CALL pg_temp.mark('G1h');
\echo 'G1h: loading the up script over a foreign et_perm_recompute. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G1h: end of the expected ERROR lines.'
CALL pg_temp.same('G1h', 'up over a foreign et_perm_recompute: refused, the foreign body kept, nothing changed');
DROP FUNCTION public.et_perm_recompute(uuid, uuid[], int[]);

-- G2 a table "TeamPermissionOverride" already exists while none of this script's functions does (someone else's table,
--    a half-done run): refused, the table kept. Dropped afterwards (an empty table this test created).
CREATE TABLE public."TeamPermissionOverride" (x int);
CALL pg_temp.mark('G2');
\echo 'G2: loading the up script while a table "TeamPermissionOverride" already exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'up while the table exists and the functions do not: refused, nothing changed');
DROP TABLE public."TeamPermissionOverride";
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL G the guard tests left something behind: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;

-- T01 the up script: two new tables (empty; the columns, the unique key, the CHECK of the log); ten replaced functions
--     and four new, each with its hash; no other function changed, created or dropped; no existing row changed.
\ir 2026-12-08d_team_permission_override.up.sql
DO $$
DECLARE pre jsonb := (SELECT st FROM t_pre); now_st jsonb := pg_temp.state(); bad text; cols text; ok boolean;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL T01 function hashes: %', bad; END IF;
  SELECT string_agg(e.key, ', ') INTO bad
    FROM jsonb_each(now_st->'bodies') e
   WHERE e.value IS DISTINCT FROM pre->'bodies'->e.key
     AND NOT EXISTS (SELECT 1 FROM t_fn f WHERE to_regprocedure(f.sig) = to_regprocedure(e.key));
  IF bad IS NOT NULL OR (SELECT count(*) FROM jsonb_object_keys(now_st->'bodies')) <> (SELECT count(*) FROM jsonb_object_keys(pre->'bodies')) + 4 THEN
    RAISE EXCEPTION 'FAIL T01 another function was changed, created or dropped: %', bad;
  END IF;
  IF (SELECT p.provolatile::text || ' ' || pg_get_function_result(p.oid) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_team_perm_verdict(uuid, uuid)'))
     IS DISTINCT FROM 's TABLE("nPMid" integer, "bAllow" boolean)' THEN
    RAISE EXCEPTION 'FAIL T01 et_team_perm_verdict is not STABLE RETURNS TABLE("nPMid" int, "bAllow" boolean)';
  END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'TeamPermissionOverride';
  IF cols IS DISTINCT FROM 'nTPOid uuid NO, nCaseid uuid NO, nTeamid uuid NO, nPMid integer NO, bAllow boolean NO, bActive boolean NO, nCreateId uuid YES, dCreateDt timestamp with time zone YES, nUpdateId uuid YES, dUpdateDt timestamp with time zone YES' THEN
    RAISE EXCEPTION 'FAIL T01 "TeamPermissionOverride" columns: %', cols;
  END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'TeamPermissionOverrideLog';
  IF cols IS DISTINCT FROM 'nLogid uuid NO, nCaseid uuid NO, nTeamid uuid NO, nPMid integer YES, cAction text NO, nMasterid uuid YES, dLogDt timestamp with time zone NO' THEN
    RAISE EXCEPTION 'FAIL T01 "TeamPermissionOverrideLog" columns: %', cols;
  END IF;
  IF EXISTS (SELECT 1 FROM public."TeamPermissionOverride") OR EXISTS (SELECT 1 FROM public."TeamPermissionOverrideLog") THEN
    RAISE EXCEPTION 'FAIL T01 a new table is not empty';
  END IF;
  -- The unique key (case, team, module) and the CHECK of the log, each tried inside a block that is undone: no row stays.
  ok := false;
  BEGIN
    INSERT INTO public."TeamPermissionOverride" ("nCaseid", "nTeamid", "nPMid", "bAllow") VALUES (pg_temp.c(1), pg_temp.tc1(), 15, true), (pg_temp.c(1), pg_temp.tc1(), 15, false);
  EXCEPTION WHEN unique_violation THEN ok := true;
  END;
  IF NOT ok THEN RAISE EXCEPTION 'FAIL T01 two rows for one case, team and module were accepted'; END IF;
  ok := false;
  BEGIN
    INSERT INTO public."TeamPermissionOverrideLog" ("nCaseid", "nTeamid", "nPMid", "cAction") VALUES (pg_temp.c(1), pg_temp.tc1(), 15, 'reset-all');
  EXCEPTION WHEN check_violation THEN ok := true;
  END;
  IF NOT ok THEN RAISE EXCEPTION 'FAIL T01 a log row with another action was accepted'; END IF;
  IF (SELECT t."bActive" FROM (SELECT true AS x) d LEFT JOIN LATERAL (SELECT c.column_default = 'true' AS "bActive" FROM information_schema.columns c
        WHERE c.table_schema = 'public' AND c.table_name = 'TeamPermissionOverride' AND c.column_name = 'bActive') t ON true) IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL T01 "bActive" has no default true';
  END IF;
  IF (now_st->'rows') - 'TeamPermissionOverride' - 'TeamPermissionOverrideLog' IS DISTINCT FROM pre->'rows' THEN
    RAISE EXCEPTION 'FAIL T01 the up script changed an existing row: %', pg_temp.diff(pre, now_st);
  END IF;
  IF pg_temp.state() IS DISTINCT FROM now_st THEN RAISE EXCEPTION 'FAIL T01 the key / CHECK tries left a row behind'; END IF;
  RAISE NOTICE 'PASS T01 up: two empty tables (columns, unique key, CHECK), ten replaced and four new functions with their hashes, no other function and no existing row changed: OK';
END $$;
-- T02 the up script a second time: nothing changed.
CREATE TEMP TABLE t_up AS SELECT pg_temp.state() AS st;
\ir 2026-12-08d_team_permission_override.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL T02 the second run changed something: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS T02 up a second time: nothing changed: OK';
END $$;

-- CY the down script straight after the up script (both tables empty; the session setting is still needed): everything
--    is exactly as before the up script ever ran; then the up script again: as after the first up.
SELECT set_config('etabella.drop_team_permission_overrides', 'yes', false) AS drop_setting;
\ir 2026-12-08d_team_permission_override.down.sql
SELECT set_config('etabella.drop_team_permission_overrides', '', false) AS drop_setting;
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_pre) THEN
    RAISE EXCEPTION 'FAIL CY after the down script the database is not as before the up script: %', pg_temp.diff((SELECT st FROM t_pre), pg_temp.state());
  END IF;
END $$;
\ir 2026-12-08d_team_permission_override.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t_up) THEN
    RAISE EXCEPTION 'FAIL CY up after down differs from the first up: %', pg_temp.diff((SELECT st FROM t_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS CY up / down / up: every row and every function equal before up and after down, and after both ups: OK';
END $$;

-- The exact rows of the people a team change never applies to: u10 (super admin and Case Admin, Claimant), u15 (Case
-- Admin, Alpha, with an older CT denial), u16 (Boss, based on Case Admin, Alpha), u30 (super admin, Default User, Alpha).
CREATE TEMP TABLE t_skip AS SELECT pg_temp.uph(ARRAY[10, 15, 16, 30]) AS h;

-- T03 an Allow for the team Alpha on Realtime (15), which their roles deny: the denial of every member it applies to
--     goes (u12, u13 Default User, u14 Paralegal). Not for u15 (Case Admin), u16 (based on Case Admin) or u30 (super
--     admin): their rows are exactly as before. No other row changes; one active team row, one log row.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); before jsonb := pg_temp.others(ARRAY[12, 13, 14]);
BEGIN
  PERFORM pg_temp.tok('T03', a, 15, 'allow', 'allow', 6);
  PERFORM pg_temp.dn('T03', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T03', 13, ARRAY[5, 8]); PERFORM pg_temp.dn('T03', 14, ARRAY[5, 8, 9, 10]);
  IF pg_temp.uph(ARRAY[10, 15, 16, 30]) IS DISTINCT FROM (SELECT h FROM t_skip) THEN RAISE EXCEPTION 'FAIL T03 a row of a super admin or a Case Admin changed'; END IF;
  IF pg_temp.others(ARRAY[12, 13, 14]) IS DISTINCT FROM before THEN
    RAISE EXCEPTION 'FAIL T03 another row changed: %', pg_temp.diff(jsonb_build_object('rows', before), jsonb_build_object('rows', pg_temp.others(ARRAY[12, 13, 14])));
  END IF;
  IF pg_temp.tov(a) IS DISTINCT FROM ARRAY['15:allow:active'] OR pg_temp.tlg(a) IS DISTINCT FROM ARRAY['15:allow'] THEN
    RAISE EXCEPTION 'FAIL T03 team rows % log %', pg_temp.tov(a), pg_temp.tlg(a);
  END IF;
  IF pg_temp.vd(12) IS DISTINCT FROM ARRAY['15:allow'] OR pg_temp.vd(14) IS DISTINCT FROM ARRAY['15:allow']
     OR pg_temp.vd(10) <> '{}' OR pg_temp.vd(15) <> '{}' OR pg_temp.vd(16) <> '{}' OR pg_temp.vd(30) <> '{}' OR pg_temp.vd(17) <> '{}' THEN
    RAISE EXCEPTION 'FAIL T03 et_team_perm_verdict: u12 % u14 % u10 % u15 % u16 % u30 % u17 %', pg_temp.vd(12), pg_temp.vd(14), pg_temp.vd(10), pg_temp.vd(15), pg_temp.vd(16), pg_temp.vd(30), pg_temp.vd(17);
  END IF;
  PERFORM pg_temp.dd('T03');
  RAISE NOTICE 'PASS T03 an Allow on a permission the role denies removes the denial of every member it applies to; super admin / Case Admin rows untouched; nothing else changed: OK';
END $$;

-- T04 a Deny for Alpha on Contact (2), which the roles allow: one row for each member it applies to; the same call again,
--     and a Deny on Presentation (5), which the roles deny already: no row added (one row, never two). u15's own older
--     CT row stays its only CT row.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); n bigint;
BEGIN
  PERFORM pg_temp.tok('T04', a, 2, 'deny', 'deny', 6);
  PERFORM pg_temp.dn('T04', 12, ARRAY[2, 5, 8]); PERFORM pg_temp.dn('T04', 13, ARRAY[2, 5, 8]); PERFORM pg_temp.dn('T04', 14, ARRAY[2, 5, 8, 9, 10]);
  IF pg_temp.uph(ARRAY[10, 15, 16, 30]) IS DISTINCT FROM (SELECT h FROM t_skip) THEN RAISE EXCEPTION 'FAIL T04 a row of a super admin or a Case Admin changed'; END IF;
  n := (SELECT count(*) FROM public."UserPermission");
  PERFORM pg_temp.tok('T04 again', a, 2, 'deny', 'deny', 6);
  PERFORM pg_temp.tok('T04 PT', a, 5, 'deny', 'deny', 6);
  IF (SELECT count(*) FROM public."UserPermission") <> n THEN RAISE EXCEPTION 'FAIL T04 a row was added again'; END IF;
  PERFORM pg_temp.dn('T04', 12, ARRAY[2, 5, 8]); PERFORM pg_temp.dn('T04', 13, ARRAY[2, 5, 8]); PERFORM pg_temp.dn('T04', 14, ARRAY[2, 5, 8, 9, 10]);
  IF pg_temp.tov(a) IS DISTINCT FROM ARRAY['2:deny:active', '5:deny:active', '15:allow:active'] THEN RAISE EXCEPTION 'FAIL T04 team rows %', pg_temp.tov(a); END IF;
  IF pg_temp.vd(12) IS DISTINCT FROM ARRAY['2:deny', '5:deny', '15:allow'] THEN RAISE EXCEPTION 'FAIL T04 verdict %', pg_temp.vd(12); END IF;
  PERFORM pg_temp.dd('T04');
  RAISE NOTICE 'PASS T04 a Deny adds one row per member, never two (again, and where the role denies already): OK';
END $$;

-- T05 'role' (From role) for Alpha: CT (2) back to the role's value (allowed: the rows go), PT (5) back to the role's
--     value (denied: the rows stay). The rows are kept, inactive, with who and when; u15's older CT row stays.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); r record;
BEGIN
  PERFORM pg_temp.tok('T05 CT', a, 2, 'role', NULL, 6);
  PERFORM pg_temp.dn('T05', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T05', 13, ARRAY[5, 8]); PERFORM pg_temp.dn('T05', 14, ARRAY[5, 8, 9, 10]);
  PERFORM pg_temp.tok('T05 PT', a, 5, 'role', NULL, 6);
  PERFORM pg_temp.dn('T05', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T05', 13, ARRAY[5, 8]); PERFORM pg_temp.dn('T05', 14, ARRAY[5, 8, 9, 10]);
  IF pg_temp.uph(ARRAY[10, 15, 16, 30]) IS DISTINCT FROM (SELECT h FROM t_skip) THEN RAISE EXCEPTION 'FAIL T05 a row of a super admin or a Case Admin changed'; END IF;
  IF pg_temp.tov(a) IS DISTINCT FROM ARRAY['2:deny:inactive', '5:deny:inactive', '15:allow:active'] THEN RAISE EXCEPTION 'FAIL T05 team rows %', pg_temp.tov(a); END IF;
  SELECT * INTO STRICT r FROM public."TeamPermissionOverride" o WHERE o."nTeamid" = a AND o."nPMid" = 2;
  IF r."nCaseid" IS DISTINCT FROM pg_temp.c(1) OR r."nCreateId" IS DISTINCT FROM pg_temp.u(0) OR r."nUpdateId" IS DISTINCT FROM pg_temp.u(0)
     OR r."dCreateDt" IS NULL OR r."dUpdateDt" IS NULL OR r."nTPOid" IS NULL THEN
    RAISE EXCEPTION 'FAIL T05 the row of CT: %', to_jsonb(r);
  END IF;
  IF pg_temp.tlg(a) IS DISTINCT FROM ARRAY['15:allow', '2:deny', '2:deny', '2:role', '5:deny', '5:role'] THEN RAISE EXCEPTION 'FAIL T05 log %', pg_temp.tlg(a); END IF;
  IF pg_temp.vd(12) IS DISTINCT FROM ARRAY['15:allow'] THEN RAISE EXCEPTION 'FAIL T05 verdict %', pg_temp.vd(12); END IF;
  PERFORM pg_temp.dd('T05');
  RAISE NOTICE 'PASS T05 From role restores the role''s value (allowed or denied) and keeps the row, inactive, with who and when: OK';
END $$;

-- T05b 'role' for Alpha on a module Alpha has no active change on is a no-op: nothing at all is written (no team row,
--      no log row, no recompute). TS (3), never changed; AM (9), which u14 holds an older per-person denial of (decision
--      D8; Paralegal allows AM): u14 keeps it. The answer is the usual success row (cOverride null, nMembers 6).
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); st jsonb := pg_temp.state();
BEGIN
  PERFORM pg_temp.tok('T05b TS', a, 3, 'role', NULL, 6);
  PERFORM pg_temp.tok('T05b AM', a, 9, 'role', NULL, 6);
  PERFORM pg_temp.dn('T05b', 14, ARRAY[5, 8, 9, 10]);
  IF pg_temp.state() IS DISTINCT FROM st THEN
    RAISE EXCEPTION 'FAIL T05b a role call with no active team change wrote something: %', pg_temp.diff(st, pg_temp.state());
  END IF;
  PERFORM pg_temp.dd('T05b');
  RAISE NOTICE 'PASS T05b From role where the team has no active change: nothing written, an older per-person denial kept: OK';
END $$;

-- T09 (Review Focus 4) the people a team change never applies to: Allow on CT (2), which u15 holds an older denial of,
--     and on UM (8), which the super admin u30 is denied by his role; then From role on both. The rows of u10, u15, u16
--     and u30 stay exactly as they were since before T03; et_team_perm_verdict has no row for them; the others follow.
DO $$
DECLARE a uuid := pg_temp.t('Alpha');
BEGIN
  PERFORM pg_temp.tok('T09', a, 2, 'allow', 'allow', 6);
  PERFORM pg_temp.tok('T09', a, 8, 'allow', 'allow', 6);
  PERFORM pg_temp.dn('T09', 12, ARRAY[5]); PERFORM pg_temp.dn('T09', 13, ARRAY[5]); PERFORM pg_temp.dn('T09', 14, ARRAY[5, 9, 10]);
  IF pg_temp.uph(ARRAY[10, 15, 16, 30]) IS DISTINCT FROM (SELECT h FROM t_skip) THEN RAISE EXCEPTION 'FAIL T09 a row of a super admin or a Case Admin changed'; END IF;
  IF pg_temp.vd(10) <> '{}' OR pg_temp.vd(15) <> '{}' OR pg_temp.vd(16) <> '{}' OR pg_temp.vd(30) <> '{}' THEN RAISE EXCEPTION 'FAIL T09 a verdict for a super admin or a Case Admin'; END IF;
  PERFORM pg_temp.tok('T09', a, 8, 'role', NULL, 6);
  PERFORM pg_temp.tok('T09', a, 2, 'role', NULL, 6);
  PERFORM pg_temp.dn('T09', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T09', 13, ARRAY[5, 8]); PERFORM pg_temp.dn('T09', 14, ARRAY[5, 8, 9, 10]);
  IF pg_temp.uph(ARRAY[10, 15, 16, 30]) IS DISTINCT FROM (SELECT h FROM t_skip) THEN RAISE EXCEPTION 'FAIL T09 a row of a super admin or a Case Admin changed'; END IF;
  PERFORM pg_temp.dn('T09', 15, ARRAY[2, 5, 15]); PERFORM pg_temp.dn('T09', 16, ARRAY[5, 15]); PERFORM pg_temp.dn('T09', 30, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T09');
  RAISE NOTICE 'PASS T09 (Review Focus 4) super admins and Case Admins (also by a role based on it): rows unchanged by every team change: OK';
END $$;

-- T06 (Review Focus 1) Alpha holds Allow RT; u13 also gets an own Allow UM (8). A role toggle (Default User RT allowed,
--     then denied; Paralegal the same), a role reset (Default User) and the global "apply to all cases" (Default User,
--     after its RT was allowed in c1): the members keep RT; u13 keeps UM; the other holders of the roles follow the
--     roles; the super admin u30 is at the role's value.
DO $$
DECLARE du uuid := pg_temp.du(); par uuid := pg_temp.r('Paralegal'); g jsonb;
BEGIN
  IF pg_temp.setp(13, 8, 'allow') IS DISTINCT FROM pg_temp.ans(13, 8, 'allow', true) THEN RAISE EXCEPTION 'FAIL T06 person allow'; END IF;
  PERFORM pg_temp.dn('T06', 13, ARRAY[5]);
  PERFORM pg_temp.tog(du, 15, true);
  PERFORM pg_temp.dn('T06 toggle on', 17, ARRAY[5, 8]); PERFORM pg_temp.dn('T06 toggle on', 12, ARRAY[5, 8]);
  PERFORM pg_temp.tog(du, 15, false);
  PERFORM pg_temp.dn('T06 toggle', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T06 toggle', 13, ARRAY[5]);
  PERFORM pg_temp.dn('T06 toggle', 17, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T06 toggle', 18, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T06 toggle', 19, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dn('T06 toggle', 6, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T06 toggle', 30, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T06 toggle');
  PERFORM pg_temp.tog(par, 15, true);
  PERFORM pg_temp.tog(par, 15, false);
  PERFORM pg_temp.dn('T06 Paralegal toggle', 14, ARRAY[5, 8, 9, 10]);
  PERFORM pg_temp.dd('T06 Paralegal toggle');
  PERFORM pg_temp.rreset(du);
  PERFORM pg_temp.dn('T06 reset', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T06 reset', 13, ARRAY[5]);
  PERFORM pg_temp.dn('T06 reset', 17, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T06 reset', 30, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T06 reset');
  PERFORM pg_temp.tog(du, 15, true);
  g := pg_temp.gapply(du);
  IF (g->'preview'->>'nCases')::int <> 1 THEN RAISE EXCEPTION 'FAIL T06 global preview %', g->'preview'; END IF;
  PERFORM pg_temp.ok('T06 global apply', g->'apply', 'Applied');
  IF pg_temp.rden(du) IS DISTINCT FROM ARRAY[5, 8, 15] THEN RAISE EXCEPTION 'FAIL T06 Default User in c1 denies %', pg_temp.rden(du); END IF;
  PERFORM pg_temp.dn('T06 global', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T06 global', 13, ARRAY[5]);
  PERFORM pg_temp.dn('T06 global', 17, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T06 global', 19, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T06 global', 30, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dn('T06', 15, ARRAY[2, 5, 15]); PERFORM pg_temp.dn('T06', 16, ARRAY[5, 15]);
  IF pg_temp.ov(13) IS DISTINCT FROM ARRAY['8:allow:active'] THEN RAISE EXCEPTION 'FAIL T06 u13 changes %', pg_temp.ov(13); END IF;
  PERFORM pg_temp.dd('T06 global');
  RAISE NOTICE 'PASS T06 (Review Focus 1) role toggle, role reset and global apply after a team Allow: the members keep it, an own change too: OK';
END $$;

-- T07 (Review Focus 2) u13's own Deny RT wins over Alpha's Allow RT (set again); From role for u13: Alpha's Allow. And the
--     other way: Alpha Deny CT, u12's own Allow CT wins, From role: denied by the team. A person on a team with no change
--     (u19): own Allow / From role as before Migration D. et_pm_user_modules shows both layers.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); r jsonb;
BEGIN
  IF pg_temp.setp(13, 15, 'deny') IS DISTINCT FROM pg_temp.ans(13, 15, 'deny', false) THEN RAISE EXCEPTION 'FAIL T07 own deny'; END IF;
  PERFORM pg_temp.dn('T07', 13, ARRAY[5, 15]);
  PERFORM pg_temp.tok('T07', a, 15, 'allow', 'allow', 6);
  PERFORM pg_temp.dn('T07 team set again', 13, ARRAY[5, 15]); PERFORM pg_temp.dn('T07 team set again', 12, ARRAY[5, 8]);
  IF pg_temp.vd(13) IS DISTINCT FROM ARRAY['15:allow'] THEN RAISE EXCEPTION 'FAIL T07 verdict %', pg_temp.vd(13); END IF;
  r := pg_temp.umrow(13, 15);
  IF r->'bValue' <> 'false'::jsonb OR r->'bRole' <> 'false'::jsonb OR r->>'cOverride' IS DISTINCT FROM 'deny' OR r->>'cTeam' IS DISTINCT FROM 'allow' THEN
    RAISE EXCEPTION 'FAIL T07 et_pm_user_modules u13 RT %', r;
  END IF;
  PERFORM pg_temp.dd('T07 own deny');
  IF pg_temp.setp(13, 15, 'role') IS DISTINCT FROM pg_temp.ans(13, 15, NULL, true) THEN RAISE EXCEPTION 'FAIL T07 own back to role'; END IF;
  PERFORM pg_temp.dn('T07', 13, ARRAY[5]);
  PERFORM pg_temp.tok('T07', a, 2, 'deny', 'deny', 6);
  PERFORM pg_temp.dn('T07', 12, ARRAY[2, 5, 8]); PERFORM pg_temp.dn('T07', 13, ARRAY[2, 5]);
  IF pg_temp.setp(12, 2, 'allow') IS DISTINCT FROM pg_temp.ans(12, 2, 'allow', true) THEN RAISE EXCEPTION 'FAIL T07 own allow'; END IF;
  PERFORM pg_temp.dn('T07', 12, ARRAY[5, 8]);
  PERFORM pg_temp.dd('T07 own allow');
  IF pg_temp.setp(12, 2, 'role') IS DISTINCT FROM pg_temp.ans(12, 2, NULL, false) THEN RAISE EXCEPTION 'FAIL T07 own allow back to role'; END IF;
  PERFORM pg_temp.dn('T07', 12, ARRAY[2, 5, 8]);
  PERFORM pg_temp.tok('T07', a, 2, 'role', NULL, 6);
  PERFORM pg_temp.dn('T07', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T07', 13, ARRAY[5]);
  IF pg_temp.setp(19, 15, 'allow') IS DISTINCT FROM pg_temp.ans(19, 15, 'allow', true) THEN RAISE EXCEPTION 'FAIL T07 u19 allow'; END IF;
  PERFORM pg_temp.dn('T07', 19, ARRAY[5, 8]);
  IF pg_temp.setp(19, 15, 'role') IS DISTINCT FROM pg_temp.ans(19, 15, NULL, false) THEN RAISE EXCEPTION 'FAIL T07 u19 back to role'; END IF;
  PERFORM pg_temp.dn('T07', 19, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dn('T07', 15, ARRAY[2, 5, 15]); PERFORM pg_temp.dn('T07', 16, ARRAY[5, 15]); PERFORM pg_temp.dn('T07', 30, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T07');
  RAISE NOTICE 'PASS T07 (Review Focus 2) a person''s own change wins over the team''s; back to role = the team''s change: OK';
END $$;

-- T08 (Review Focus 3) u14 (Paralegal, older AM denial) moved from Alpha (Allow RT) to Gamma (no change) by
--     et_user_team_management: RT denied again, every other permission as it was, nobody else's row changed. u13 moved
--     the same way keeps his own Allow UM. Both moved back by et_admin_case_teamsetup: RT allowed again.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); gm uuid := pg_temp.t('Gamma'); before jsonb;
BEGIN
  before := pg_temp.others(ARRAY[14]) - 'TeamRelation';
  PERFORM pg_temp.utm(14, gm, NULL);
  IF pg_temp.tm(14) IS DISTINCT FROM gm OR pg_temp.rl(14) IS DISTINCT FROM pg_temp.r('Paralegal') THEN RAISE EXCEPTION 'FAIL T08 u14 not moved'; END IF;
  PERFORM pg_temp.dn('T08 move', 14, ARRAY[5, 8, 9, 10, 15]);
  IF pg_temp.others(ARRAY[14]) - 'TeamRelation' IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL T08 the move changed another row'; END IF;
  PERFORM pg_temp.utm(13, gm, NULL);
  PERFORM pg_temp.dn('T08 move', 13, ARRAY[5, 15]);
  IF pg_temp.ov(13) IS DISTINCT FROM ARRAY['8:allow:active', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T08 u13 changes %', pg_temp.ov(13); END IF;
  PERFORM pg_temp.dd('T08 moved');
  before := pg_temp.others(ARRAY[14]) - 'TeamRelation';
  PERFORM pg_temp.teamsetup(pg_temp.jusers('{}', a, NULL, 14));
  IF pg_temp.tm(14) IS DISTINCT FROM a THEN RAISE EXCEPTION 'FAIL T08 u14 not moved back'; END IF;
  PERFORM pg_temp.dn('T08 back', 14, ARRAY[5, 8, 9, 10]);
  IF pg_temp.others(ARRAY[14]) - 'TeamRelation' IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL T08 the move back changed another row'; END IF;
  PERFORM pg_temp.teamsetup(pg_temp.jusers('{}', a, NULL, 13));
  PERFORM pg_temp.dn('T08 back', 13, ARRAY[5]);
  PERFORM pg_temp.dn('T08', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T08', 19, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T08 back');
  RAISE NOTICE 'PASS T08 (Review Focus 3) moved off a team with Allow RT: RT from the role again, other permissions untouched; moved back: allowed again: OK';
END $$;

-- T10 (Review Focus 5) refused, one row { msg -1, value }, NOTHING written: a Case Admin of c1 (u15) sending a team of c2,
--     or c2 with a team of c1, or an unknown team ('Team not in case'); a request with a missing or malformed field
--     ('Invalid request'). et_pm_team_modules the same way.
DO $$
DECLARE b jsonb := jsonb_build_object('nMasterid', pg_temp.u(15), 'nCaseid', pg_temp.c(1), 'nTeamid', pg_temp.t('Alpha'), 'nPMid', 15, 'cState', 'deny');
BEGIN
  PERFORM pg_temp.no('T10 a team of another case', 'et_pm_team_override_set', b || jsonb_build_object('nTeamid', pg_temp.tc2()), 'Team not in case');
  PERFORM pg_temp.no('T10 another case', 'et_pm_team_override_set', b || jsonb_build_object('nCaseid', pg_temp.c(2)), 'Team not in case');
  PERFORM pg_temp.no('T10 unknown team', 'et_pm_team_override_set', b || '{"nTeamid": "99999999-0000-4000-8000-000000000099"}', 'Team not in case');
  PERFORM pg_temp.no('T10 no nMasterid', 'et_pm_team_override_set', b - 'nMasterid', 'Invalid request');
  PERFORM pg_temp.no('T10 no nCaseid', 'et_pm_team_override_set', b - 'nCaseid', 'Invalid request');
  PERFORM pg_temp.no('T10 no nTeamid', 'et_pm_team_override_set', b - 'nTeamid', 'Invalid request');
  PERFORM pg_temp.no('T10 nCaseid not a uuid', 'et_pm_team_override_set', b || '{"nCaseid": "abc"}', 'Invalid request');
  PERFORM pg_temp.no('T10 nTeamid empty', 'et_pm_team_override_set', b || '{"nTeamid": ""}', 'Invalid request');
  PERFORM pg_temp.no('T10 nMasterid not a uuid', 'et_pm_team_override_set', b || '{"nMasterid": "2"}', 'Invalid request');
  PERFORM pg_temp.no('T10 unknown module', 'et_pm_team_override_set', b || '{"nPMid": 99}', 'Invalid request');
  PERFORM pg_temp.no('T10 module not whole', 'et_pm_team_override_set', b || '{"nPMid": 1.5}', 'Invalid request');
  PERFORM pg_temp.no('T10 module text', 'et_pm_team_override_set', b || '{"nPMid": "x"}', 'Invalid request');
  PERFORM pg_temp.no('T10 module negative', 'et_pm_team_override_set', b || '{"nPMid": -1}', 'Invalid request');
  PERFORM pg_temp.no('T10 module too long', 'et_pm_team_override_set', b || '{"nPMid": "99999999999"}', 'Invalid request');
  PERFORM pg_temp.no('T10 no module', 'et_pm_team_override_set', b - 'nPMid', 'Invalid request');
  PERFORM pg_temp.no('T10 state case', 'et_pm_team_override_set', b || '{"cState": "Allow"}', 'Invalid request');
  PERFORM pg_temp.no('T10 state other', 'et_pm_team_override_set', b || '{"cState": "reset"}', 'Invalid request');
  PERFORM pg_temp.no('T10 state null', 'et_pm_team_override_set', b || '{"cState": null}', 'Invalid request');
  PERFORM pg_temp.no('T10 no state', 'et_pm_team_override_set', b - 'cState', 'Invalid request');
  PERFORM pg_temp.no('T10 modules: a team of another case', 'et_pm_team_modules', jsonb_build_object('nCaseid', pg_temp.c(1), 'nTeamid', pg_temp.tc2()), 'Team not in case');
  PERFORM pg_temp.no('T10 modules: another case', 'et_pm_team_modules', jsonb_build_object('nCaseid', pg_temp.c(2), 'nTeamid', pg_temp.t('Alpha')), 'Team not in case');
  PERFORM pg_temp.no('T10 modules: not a uuid', 'et_pm_team_modules', '{"nCaseid": "abc"}', 'Invalid request');
  PERFORM pg_temp.no('T10 modules: role not a uuid', 'et_pm_team_modules', jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', 'x'), 'Invalid request');
  PERFORM pg_temp.no('T10 modules: no case', 'et_pm_team_modules', jsonb_build_object('nTeamid', pg_temp.t('Alpha')), 'Invalid request');
  RAISE NOTICE 'PASS T10 (Review Focus 5) a team of another case: Team not in case; malformed requests: Invalid request; nothing written: OK';
END $$;

-- T11 two teams of one person disagree: Deny wins. u19 is given a second "TeamRelation" row, on Beta (Default User), as
--     the fixture's u7 has two rows (an older membership shape; the member functions write one team per person).
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt")
SELECT pg_temp.c(1), t.id, pg_temp.u(19), pg_temp.du(), 'A', '2026-06-01' FROM t_team t WHERE t.name = 'Beta';
DO $$
DECLARE b uuid := pg_temp.t('Beta'); g uuid := pg_temp.t('Gamma');
BEGIN
  PERFORM pg_temp.tok('T11', b, 15, 'allow', 'allow', 3);
  PERFORM pg_temp.dn('T11', 17, ARRAY[5, 8]); PERFORM pg_temp.dn('T11', 18, ARRAY[5, 8]); PERFORM pg_temp.dn('T11', 19, ARRAY[5, 8]);
  PERFORM pg_temp.tok('T11', g, 15, 'deny', 'deny', 1);
  PERFORM pg_temp.dn('T11 disagree', 19, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T11 disagree', 17, ARRAY[5, 8]);
  IF pg_temp.vd(19) IS DISTINCT FROM ARRAY['15:deny'] THEN RAISE EXCEPTION 'FAIL T11 verdict %', pg_temp.vd(19); END IF;
  PERFORM pg_temp.dd('T11 disagree');
  PERFORM pg_temp.tok('T11', g, 15, 'allow', 'allow', 1);
  PERFORM pg_temp.dn('T11 agree', 19, ARRAY[5, 8]);
  PERFORM pg_temp.tok('T11', g, 15, 'role', NULL, 1);
  PERFORM pg_temp.dn('T11 one team', 19, ARRAY[5, 8]);
  IF pg_temp.vd(19) IS DISTINCT FROM ARRAY['15:allow'] THEN RAISE EXCEPTION 'FAIL T11 verdict %', pg_temp.vd(19); END IF;
  PERFORM pg_temp.tok('T11', g, 2, 'allow', 'allow', 1);
  PERFORM pg_temp.tok('T11', b, 2, 'deny', 'deny', 3);
  PERFORM pg_temp.dn('T11 disagree', 19, ARRAY[2, 5, 8]); PERFORM pg_temp.dn('T11 disagree', 17, ARRAY[2, 5, 8]);
  IF pg_temp.vd(19) IS DISTINCT FROM ARRAY['2:deny', '15:allow'] THEN RAISE EXCEPTION 'FAIL T11 verdict %', pg_temp.vd(19); END IF;
  PERFORM pg_temp.tok('T11', g, 2, 'role', NULL, 1);
  PERFORM pg_temp.dn('T11', 19, ARRAY[2, 5, 8]);
  PERFORM pg_temp.dd('T11');
  RAISE NOTICE 'PASS T11 two teams of one person disagree: denied (Deny wins); agree or one team: that team''s value: OK';
END $$;

-- T14 a team is removed (et_teambuilder 'D' by the super admin u0): Beta (Allow RT, Deny CT; u17 and u18 only on Beta, u19
--     also on Gamma). A refused removal first writes nothing. Then: Beta's changes are inactive (who, when), ONE log row
--     'cleared-team-removed' with no module; u17 and u18 left the case with the team and their remaining rows hold the
--     role's value for RT and CT; u19 (still on Gamma) is at the role's value; Alpha's changes untouched. u17 added
--     again (et_user_team_management keeps their old rows): RT stays denied.
DO $$
DECLARE b uuid := pg_temp.t('Beta'); r jsonb; a_before text[] := pg_temp.tov(pg_temp.t('Alpha'));
BEGIN
  PERFORM pg_temp.no('T14 refused', 'et_teambuilder', jsonb_build_object('nMasterid', pg_temp.u(13), 'nCaseid', pg_temp.c(1), 'permission', 'D', 'nTeamid', pg_temp.t('Alpha')),
                     'A case admin cannot change or remove another case admin');
  r := pg_temp.tb(0, jsonb_build_object('permission', 'D', 'nTeamid', b));
  IF r IS DISTINCT FROM '{"msg": 1, "value": "Team deleted"}'::jsonb THEN RAISE EXCEPTION 'FAIL T14 answer %', r; END IF;
  IF pg_temp.tov(b) IS DISTINCT FROM ARRAY['2:deny:inactive', '15:allow:inactive'] THEN RAISE EXCEPTION 'FAIL T14 team rows %', pg_temp.tov(b); END IF;
  IF EXISTS (SELECT 1 FROM public."TeamPermissionOverride" o WHERE o."nTeamid" = b AND (o."nUpdateId" IS DISTINCT FROM pg_temp.u(0) OR o."dUpdateDt" IS NULL)) THEN
    RAISE EXCEPTION 'FAIL T14 who / when of the inactive rows';
  END IF;
  IF pg_temp.tlg(b) IS DISTINCT FROM ARRAY['-:cleared-team-removed', '15:allow', '2:deny'] THEN RAISE EXCEPTION 'FAIL T14 log %', pg_temp.tlg(b); END IF;
  IF pg_temp.trc(17) <> 0 OR pg_temp.trc(18) <> 0 THEN RAISE EXCEPTION 'FAIL T14 u17 / u18 still in the case'; END IF;
  PERFORM pg_temp.dn('T14 left', 17, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T14 left', 18, ARRAY[5, 8, 15]);
  IF pg_temp.trc(19) <> 1 OR pg_temp.tm(19) IS DISTINCT FROM pg_temp.t('Gamma') OR pg_temp.vd(19) <> '{}' THEN RAISE EXCEPTION 'FAIL T14 u19 rows'; END IF;
  PERFORM pg_temp.dn('T14 stays', 19, ARRAY[5, 8, 15]);
  IF pg_temp.tov(pg_temp.t('Alpha')) IS DISTINCT FROM a_before THEN RAISE EXCEPTION 'FAIL T14 Alpha''s changes changed'; END IF;
  PERFORM pg_temp.utm(17, pg_temp.t('Gamma'), NULL);
  PERFORM pg_temp.dn('T14 added again', 17, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T14');
  RAISE NOTICE 'PASS T14 a team removed: its changes inactive and one log row, its members at the role''s value (also those who left the case), a refused removal writes nothing: OK';
END $$;

-- T12 a new member gets the team layer: Alpha (Allow RT): u20 through et_admin_case_teamsetup, u21 through
--     et_user_team_management (Default User: RT allowed); u22 as Case Admin (no team layer). Gamma with the team default
--     role Paralegal (Migration C) and an Allow ED (10): u23 (teamsetup) and u24 (et_user_team_management) get Paralegal
--     and ED allowed.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); g uuid := pg_temp.t('Gamma'); par uuid := pg_temp.r('Paralegal'); du uuid := pg_temp.du();
BEGIN
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[20], a));
  PERFORM pg_temp.utm(21, a, NULL);
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[22], a, pg_temp.ca()));
  IF pg_temp.rl(20) IS DISTINCT FROM du OR pg_temp.rl(21) IS DISTINCT FROM du OR pg_temp.rl(22) IS DISTINCT FROM pg_temp.ca() THEN RAISE EXCEPTION 'FAIL T12 roles'; END IF;
  PERFORM pg_temp.dn('T12', 20, ARRAY[5, 8]); PERFORM pg_temp.dn('T12', 21, ARRAY[5, 8]); PERFORM pg_temp.dn('T12', 22, ARRAY[5, 15]);
  PERFORM pg_temp.ok('T12', pg_temp.edteam(0, 'Gamma', pg_temp.dflt(par)), 'Team updated successful');
  PERFORM pg_temp.tok('T12', g, 10, 'allow', 'allow', 2);
  PERFORM pg_temp.teamsetup(pg_temp.jusers(ARRAY[23], g));
  PERFORM pg_temp.utm(24, g, NULL);
  IF pg_temp.rl(23) IS DISTINCT FROM par OR pg_temp.rl(24) IS DISTINCT FROM par THEN RAISE EXCEPTION 'FAIL T12 the team default role'; END IF;
  PERFORM pg_temp.dn('T12', 23, ARRAY[5, 8, 15]); PERFORM pg_temp.dn('T12', 24, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dn('T12', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T12', 19, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T12');
  RAISE NOTICE 'PASS T12 a new member gets the team layer (both member functions, with a team default role too); a Case Admin does not: OK';
END $$;

-- T13 a member removed from the case: u20 by et_user_team_management (no team), u21 by et_admin_case_teamsetup (left out):
--     no "TeamRelation" and no "UserPermission" row of theirs is left in c1; the team's changes stay as they are.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); before text[] := pg_temp.tov(pg_temp.t('Alpha'));
BEGIN
  PERFORM pg_temp.utm(20, NULL, NULL);
  PERFORM pg_temp.teamsetup(pg_temp.jwithout(21));
  IF pg_temp.trc(20) <> 0 OR pg_temp.trc(21) <> 0 OR pg_temp.den(20) <> '{}' OR pg_temp.den(21) <> '{}' THEN
    RAISE EXCEPTION 'FAIL T13 rows left: u20 % % u21 % %', pg_temp.trc(20), pg_temp.den(20), pg_temp.trc(21), pg_temp.den(21);
  END IF;
  IF pg_temp.tov(a) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL T13 the team''s changes changed'; END IF;
  PERFORM pg_temp.dn('T13', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T13', 22, ARRAY[5, 15]);
  PERFORM pg_temp.dd('T13');
  RAISE NOTICE 'PASS T13 a member removed from the case: no row of theirs left: OK';
END $$;

-- T15 a failure during the "UserPermission" write: a trigger made by this test raises on every INSERT and DELETE on
--     "UserPermission". The call fails as a whole: the team change rows, the log and "UserPermission" are exactly as
--     before. T15a Allow UM for Alpha (a DELETE); T15b Deny CT (an INSERT); T15c From role RT (an INSERT); T15d the removal
--     of Gamma (its members' ED back to Paralegal's denial: an INSERT). The trigger is dropped afterwards (test objects).
CREATE FUNCTION public.zz_test_t15_fail() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'T15 test trigger: the write to "UserPermission" fails'; END $$;
CREATE TRIGGER zz_test_t15_fail BEFORE INSERT OR DELETE ON public."UserPermission"
  FOR EACH ROW EXECUTE FUNCTION public.zz_test_t15_fail();
CALL pg_temp.mark('T15a');
\echo 'T15a: et_pm_team_override_set allow UM for Alpha while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.tset((SELECT t.id FROM t_team t WHERE t.name = 'Alpha'), 8, 'allow');
\set ON_ERROR_STOP on
\echo 'T15a: end of the expected ERROR lines.'
CALL pg_temp.same('T15a', 'allow fails inside the UserPermission write: team rows, log and UserPermission as before');
CALL pg_temp.mark('T15b');
\echo 'T15b: et_pm_team_override_set deny CT for Alpha while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.tset((SELECT t.id FROM t_team t WHERE t.name = 'Alpha'), 2, 'deny');
\set ON_ERROR_STOP on
\echo 'T15b: end of the expected ERROR lines.'
CALL pg_temp.same('T15b', 'deny fails inside the UserPermission write: team rows, log and UserPermission as before');
CALL pg_temp.mark('T15c');
\echo 'T15c: et_pm_team_override_set role RT for Alpha while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.tset((SELECT t.id FROM t_team t WHERE t.name = 'Alpha'), 15, 'role');
\set ON_ERROR_STOP on
\echo 'T15c: end of the expected ERROR lines.'
CALL pg_temp.same('T15c', 'role fails inside the UserPermission write: team rows, log and UserPermission as before');
CALL pg_temp.mark('T15d');
\echo 'T15d: et_teambuilder D of Gamma while the write to "UserPermission" fails. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
SELECT pg_temp.tb(0, jsonb_build_object('permission', 'D', 'nTeamid', (SELECT t.id FROM t_team t WHERE t.name = 'Gamma')));
\set ON_ERROR_STOP on
\echo 'T15d: end of the expected ERROR lines.'
CALL pg_temp.same('T15d', 'team removal fails inside the UserPermission write: team, members, team rows, log and UserPermission as before');
DROP TRIGGER zz_test_t15_fail ON public."UserPermission";
DROP FUNCTION public.zz_test_t15_fail();
-- Without the trigger the same call goes through (so T15a failed because of the trigger, not for another reason).
DO $$
DECLARE a uuid := pg_temp.t('Alpha');
BEGIN
  PERFORM pg_temp.tok('T15', a, 8, 'allow', 'allow', 7);
  PERFORM pg_temp.dn('T15', 12, ARRAY[5]);
  PERFORM pg_temp.tok('T15', a, 8, 'role', NULL, 7);
  PERFORM pg_temp.dn('T15', 12, ARRAY[5, 8]);
  PERFORM pg_temp.dd('T15');
  RAISE NOTICE 'PASS T15 the same call without the trigger is carried out: OK';
END $$;

-- T16 et_teams: every team of c1, each row the old columns (as et_combo_teams answers them) plus nPermChanges, the
--     number of the team's active changes (a whole number); a removed team is not listed. Read only.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); l jsonb; st jsonb;
BEGIN
  st := pg_temp.state();
  l := pg_temp.teams();
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL T16 et_teams wrote something'; END IF;
  IF (SELECT jsonb_agg(x - 'nPermChanges' ORDER BY x->>'nTeamid') FROM jsonb_array_elements(l) x) IS DISTINCT FROM pg_temp.teams('et_combo_teams') THEN
    RAISE EXCEPTION 'FAIL T16 old columns: % / %', l, pg_temp.teams('et_combo_teams');
  END IF;
  IF jsonb_array_length(l) <> 4 OR EXISTS (SELECT 1 FROM jsonb_array_elements(l) x WHERE jsonb_typeof(x->'nPermChanges') IS DISTINCT FROM 'number'
                                              OR (SELECT count(*) FROM jsonb_object_keys(x)) <> 6) THEN
    RAISE EXCEPTION 'FAIL T16 rows %', l;
  END IF;
  IF pg_temp.pc(a) IS DISTINCT FROM '1'::jsonb OR pg_temp.pc(pg_temp.t('Gamma')) IS DISTINCT FROM '1'::jsonb
     OR pg_temp.pc(pg_temp.tw1()) IS DISTINCT FROM '0'::jsonb OR pg_temp.pc(pg_temp.tc1()) IS DISTINCT FROM '0'::jsonb THEN
    RAISE EXCEPTION 'FAIL T16 counts %', l;
  END IF;
  PERFORM pg_temp.tok('T16', a, 3, 'deny', 'deny', 7);
  IF pg_temp.pc(a) IS DISTINCT FROM '2'::jsonb THEN RAISE EXCEPTION 'FAIL T16 count after a Deny: %', pg_temp.pc(a); END IF;
  PERFORM pg_temp.tok('T16', a, 3, 'role', NULL, 7);
  IF pg_temp.pc(a) IS DISTINCT FROM '1'::jsonb THEN RAISE EXCEPTION 'FAIL T16 count after From role: %', pg_temp.pc(a); END IF;
  PERFORM pg_temp.dd('T16');
  RAISE NOTICE 'PASS T16 et_teams: old columns as before, plus nPermChanges = the team''s active changes: OK';
END $$;

-- T17 et_pm_user_modules: 16 rows, the columns of Migration A plus cTeam ('allow' | 'deny' | null): the team's verdict for
--     the person. u12: RT from Alpha. u13: own Allow UM (cTeam null there), RT from Alpha. u15 (Case Admin), u22 (Case
--     Admin), u30 (super admin) on Alpha: null everywhere. u23 (Paralegal on Gamma, Allow ED). A person not in the case:
--     one row as before. Read only.
DO $$
DECLARE r jsonb; st jsonb := pg_temp.state(); n int;
BEGIN
  r := pg_temp.um(12);
  IF jsonb_array_length(r) <> 16 OR EXISTS (SELECT 1 FROM jsonb_array_elements(r) x
                                             WHERE (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(x) k)
                                                   IS DISTINCT FROM ARRAY['bRole', 'bValue', 'cModule', 'cOverride', 'cTeam', 'cType', 'nPMid']) THEN
    RAISE EXCEPTION 'FAIL T17 rows of u12 %', r;
  END IF;
  IF (SELECT array_agg((x->>'nPMid')::int ORDER BY (x->>'nPMid')::int) FROM jsonb_array_elements(r) x WHERE x->'cTeam' <> 'null'::jsonb) IS DISTINCT FROM ARRAY[15] THEN
    RAISE EXCEPTION 'FAIL T17 u12 cTeam %', r;
  END IF;
  r := pg_temp.umrow(12, 15);
  IF r IS DISTINCT FROM '{"nPMid": 15, "cModule": "Realtime", "cType": "RT", "bValue": true, "bRole": false, "cOverride": null, "cTeam": "allow"}'::jsonb THEN
    RAISE EXCEPTION 'FAIL T17 u12 RT %', r;
  END IF;
  r := pg_temp.umrow(13, 8);
  IF r->'bValue' <> 'true'::jsonb OR r->'bRole' <> 'false'::jsonb OR r->>'cOverride' IS DISTINCT FROM 'allow' OR r->'cTeam' <> 'null'::jsonb THEN RAISE EXCEPTION 'FAIL T17 u13 UM %', r; END IF;
  IF pg_temp.umrow(13, 15)->>'cTeam' IS DISTINCT FROM 'allow' THEN RAISE EXCEPTION 'FAIL T17 u13 RT'; END IF;
  FOREACH n IN ARRAY ARRAY[15, 22, 30] LOOP
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.um(n)) x WHERE x->'cTeam' <> 'null'::jsonb) THEN RAISE EXCEPTION 'FAIL T17 user % has a cTeam', n; END IF;
  END LOOP;
  IF pg_temp.umrow(30, 15)->'bValue' <> 'false'::jsonb THEN RAISE EXCEPTION 'FAIL T17 u30 RT'; END IF;
  r := pg_temp.umrow(23, 10);
  IF r->'bValue' <> 'true'::jsonb OR r->'bRole' <> 'false'::jsonb OR r->'cOverride' <> 'null'::jsonb OR r->>'cTeam' IS DISTINCT FROM 'allow' THEN RAISE EXCEPTION 'FAIL T17 u23 ED %', r; END IF;
  IF pg_temp.um(9) IS DISTINCT FROM '[{"msg": -1, "value": "User not in case"}]'::jsonb THEN RAISE EXCEPTION 'FAIL T17 not in case %', pg_temp.um(9); END IF;
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL T17 et_pm_user_modules wrote something'; END IF;
  RAISE NOTICE 'PASS T17 et_pm_user_modules: as before plus cTeam, the team''s verdict; null for super admins and Case Admins: OK';
END $$;

-- T17b et_pm_team_modules: 16 rows { nPMid, cModule, cType, bRole, cOverride } by "nSerial". Alpha with Default User:
--     RT bRole false and cOverride allow; Alpha without a role: bRole null; no team (a new team) with Paralegal: no
--     cOverride, ED bRole false; a role that is not valid in the case: bRole null. Read only.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); r jsonb; st jsonb := pg_temp.state();
BEGIN
  r := pg_temp.tmods(jsonb_build_object('nCaseid', pg_temp.c(1), 'nTeamid', a, 'nRoleid', pg_temp.du()));
  IF jsonb_array_length(r) <> 16 OR EXISTS (SELECT 1 FROM jsonb_array_elements(r) x
                                             WHERE (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(x) k)
                                                   IS DISTINCT FROM ARRAY['bRole', 'cModule', 'cOverride', 'cType', 'nPMid']) THEN
    RAISE EXCEPTION 'FAIL T17b rows %', r;
  END IF;
  IF (SELECT array_agg((x->>'nPMid')::int) FROM jsonb_array_elements(r) x) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16] THEN RAISE EXCEPTION 'FAIL T17b order %', r; END IF;
  IF r->14 IS DISTINCT FROM '{"nPMid": 15, "cModule": "Realtime", "cType": "RT", "bRole": false, "cOverride": "allow"}'::jsonb
     OR r->0 IS DISTINCT FROM '{"nPMid": 1, "cModule": "Workspace", "cType": "WS", "bRole": true, "cOverride": null}'::jsonb
     OR (SELECT array_agg((x->>'nPMid')::int ORDER BY (x->>'nPMid')::int) FROM jsonb_array_elements(r) x WHERE x->'bRole' = 'false'::jsonb) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T17b Alpha with Default User %', r;
  END IF;
  r := pg_temp.tmods(jsonb_build_object('nCaseid', pg_temp.c(1), 'nTeamid', a));
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(r) x WHERE x->'bRole' <> 'null'::jsonb) OR r->14->>'cOverride' IS DISTINCT FROM 'allow' THEN RAISE EXCEPTION 'FAIL T17b without a role %', r; END IF;
  r := pg_temp.tmods(jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.r('Paralegal')));
  IF jsonb_array_length(r) <> 16 OR EXISTS (SELECT 1 FROM jsonb_array_elements(r) x WHERE x->'cOverride' <> 'null'::jsonb)
     OR (SELECT array_agg((x->>'nPMid')::int ORDER BY (x->>'nPMid')::int) FROM jsonb_array_elements(r) x WHERE x->'bRole' = 'false'::jsonb) IS DISTINCT FROM ARRAY[5, 8, 10, 15] THEN
    RAISE EXCEPTION 'FAIL T17b a new team with Paralegal %', r;
  END IF;
  r := pg_temp.tmods(jsonb_build_object('nCaseid', pg_temp.c(1), 'nTeamid', a, 'nRoleid', '99999999-0000-4000-8000-000000000099'));
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(r) x WHERE x->'bRole' <> 'null'::jsonb) THEN RAISE EXCEPTION 'FAIL T17b an unknown role %', r; END IF;
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL T17b et_pm_team_modules wrote something'; END IF;
  RAISE NOTICE 'PASS T17b et_pm_team_modules: the modules with the role''s value and the team''s change: OK';
END $$;

-- T18 et_user_override_drift: empty after every team change above (checked in each test). A team effect that is missing
--     is reported ('team-allow-but-denied' / 'team-deny-but-allowed'), a person's still is ('allow-but-denied'); the
--     mismatches are made on purpose by a row put in by hand (a "UserPermission" row, or a team change written straight
--     into "TeamPermissionOverride"); et_user_overrides_apply repairs them (for the people named, or for everyone).
DO $$
DECLARE a uuid := pg_temp.t('Alpha');
BEGIN
  PERFORM pg_temp.dd('T18 start');
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt") VALUES (15, 'R', pg_temp.c(1), pg_temp.u(12), now());
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u12:15:team-allow-but-denied'] THEN RAISE EXCEPTION 'FAIL T18 team allow drift %', pg_temp.drift(); END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), ARRAY[pg_temp.u(12)]);
  PERFORM pg_temp.dd('T18 repaired'); PERFORM pg_temp.dn('T18', 12, ARRAY[5, 8]);
  IF pg_temp.setp(19, 15, 'allow') IS DISTINCT FROM pg_temp.ans(19, 15, 'allow', true) THEN RAISE EXCEPTION 'FAIL T18 person allow'; END IF;
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt") VALUES (15, 'R', pg_temp.c(1), pg_temp.u(19), now());
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u19:15:allow-but-denied'] THEN RAISE EXCEPTION 'FAIL T18 person drift %', pg_temp.drift(); END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), ARRAY[pg_temp.u(19)]);
  PERFORM pg_temp.dd('T18 repaired');
  IF pg_temp.setp(19, 15, 'role') IS DISTINCT FROM pg_temp.ans(19, 15, NULL, false) THEN RAISE EXCEPTION 'FAIL T18 person back to role'; END IF;
  -- A Deny on SN (4) for Alpha written straight into the table (no recompute): the members it applies to (u12, u13,
  -- u14; not the Case Admins u15, u16, u22 nor the super admin u30) are reported; apply for everyone repairs it.
  INSERT INTO public."TeamPermissionOverride" ("nCaseid", "nTeamid", "nPMid", "bAllow", "nCreateId") VALUES (pg_temp.c(1), a, 4, false, pg_temp.u(0));
  IF pg_temp.drift() IS DISTINCT FROM ARRAY['u12:4:team-deny-but-allowed', 'u13:4:team-deny-but-allowed', 'u14:4:team-deny-but-allowed'] THEN
    RAISE EXCEPTION 'FAIL T18 team deny drift %', pg_temp.drift();
  END IF;
  PERFORM public.et_user_overrides_apply(pg_temp.c(1), NULL);
  PERFORM pg_temp.dd('T18 repaired');
  PERFORM pg_temp.dn('T18', 12, ARRAY[4, 5, 8]); PERFORM pg_temp.dn('T18', 13, ARRAY[4, 5]); PERFORM pg_temp.dn('T18', 14, ARRAY[4, 5, 8, 9, 10]);
  PERFORM pg_temp.dn('T18', 15, ARRAY[2, 5, 15]); PERFORM pg_temp.dn('T18', 16, ARRAY[5, 15]); PERFORM pg_temp.dn('T18', 22, ARRAY[5, 15]);
  PERFORM pg_temp.dn('T18', 30, ARRAY[5, 8, 15]);
  PERFORM pg_temp.tok('T18', a, 4, 'role', NULL, 7);
  PERFORM pg_temp.dn('T18', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T18', 13, ARRAY[5]); PERFORM pg_temp.dn('T18', 14, ARRAY[5, 8, 9, 10]);
  PERFORM pg_temp.dd('T18 end');
  RAISE NOTICE 'PASS T18 et_user_override_drift: empty after the team changes; reports a missing team or person effect; apply repairs it: OK';
END $$;

-- T20 a person's role change from the users list (et_global_userrole_set) keeps the team's change for that person: u12
--     (Alpha: Allow RT) to Paralegal (denies PT, UM, ED, RT): RT stays allowed; to Boss (based on Case Admin: no team
--     verdict) the role's rows only; back to Default User: RT allowed again. No other row changed (the person has no
--     active change of their own, so none is cleared).
DO $$
DECLARE before jsonb := pg_temp.others(ARRAY[12]) - 'TeamRelation';
BEGIN
  PERFORM pg_temp.dd('T20 start'); PERFORM pg_temp.dn('T20 start', 12, ARRAY[5, 8]);
  PERFORM pg_temp.ok('T20 to Paralegal', pg_temp.urole(12, pg_temp.r('Paralegal')), 'Updated');
  IF pg_temp.rl(12) IS DISTINCT FROM pg_temp.r('Paralegal') THEN RAISE EXCEPTION 'FAIL T20 u12 is not Paralegal'; END IF;
  PERFORM pg_temp.dn('T20 Paralegal', 12, ARRAY[5, 8, 10]);
  PERFORM pg_temp.dd('T20 Paralegal');
  PERFORM pg_temp.ok('T20 to Boss', pg_temp.urole(12, pg_temp.r('Boss')), 'Updated');
  IF pg_temp.vd(12) <> '{}' THEN RAISE EXCEPTION 'FAIL T20 a holder of a Case Admin based role has a team verdict %', pg_temp.vd(12); END IF;
  PERFORM pg_temp.dn('T20 Boss', 12, ARRAY[5, 15]);
  PERFORM pg_temp.dd('T20 Boss');
  PERFORM pg_temp.ok('T20 back to Default User', pg_temp.urole(12, pg_temp.du()), 'Updated');
  IF pg_temp.rl(12) IS DISTINCT FROM pg_temp.du() THEN RAISE EXCEPTION 'FAIL T20 u12 is not Default User'; END IF;
  PERFORM pg_temp.dn('T20 Default User', 12, ARRAY[5, 8]);
  IF pg_temp.others(ARRAY[12]) - 'TeamRelation' IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL T20 the role changes changed another row'; END IF;
  PERFORM pg_temp.dd('T20 end');
  RAISE NOTICE 'PASS T20 a role change from the users list keeps the team''s change (none for a Case Admin based role): OK';
END $$;

-- T21 "Reset to role" for one person (et_pm_reset_permission with nUserid) keeps the team's change and clears the
--     person's own: u13 (own Allow UM (8); own Deny RT (15) set here; Alpha: Allow RT): both own changes inactive and one
--     more 'reset-all' log row; UM back to the role's value (denied), RT back to the team's Allow. Nothing else changed.
DO $$
DECLARE before jsonb; n_reset int;
BEGIN
  IF pg_temp.setp(13, 15, 'deny') IS DISTINCT FROM pg_temp.ans(13, 15, 'deny', false) THEN RAISE EXCEPTION 'FAIL T21 own deny'; END IF;
  PERFORM pg_temp.dn('T21 own deny', 13, ARRAY[5, 15]);
  IF pg_temp.ov(13) IS DISTINCT FROM ARRAY['8:allow:active', '15:deny:active'] THEN RAISE EXCEPTION 'FAIL T21 own changes before %', pg_temp.ov(13); END IF;
  PERFORM pg_temp.dd('T21 own deny');
  n_reset := (SELECT count(*) FROM unnest(pg_temp.lg(13)) x WHERE x = '-:reset-all');
  before := pg_temp.rest(13);
  PERFORM pg_temp.preset(13);
  IF pg_temp.ov(13) IS DISTINCT FROM ARRAY['8:allow:inactive', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T21 own changes after %', pg_temp.ov(13); END IF;
  IF (SELECT count(*) FROM unnest(pg_temp.lg(13)) x WHERE x = '-:reset-all') <> n_reset + 1 THEN RAISE EXCEPTION 'FAIL T21 log %', pg_temp.lg(13); END IF;
  PERFORM pg_temp.dn('T21 reset', 13, ARRAY[5, 8]);
  IF pg_temp.rest(13) IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL T21 the reset changed another row'; END IF;
  PERFORM pg_temp.dd('T21');
  RAISE NOTICE 'PASS T21 a person''s "Reset to role" clears their own changes and keeps the team''s change: OK';
END $$;

-- T22 the old per-user call of et_pm_update_modules with bValue false on RT for u12 (Alpha allows RT, Default User denies
--     it): recorded as u12's own Deny (not 'role', which would leave the team's Allow); RT denied.
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM pg_temp.ok('T22', pg_temp.legacy(12, 15, false), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:inactive', '15:deny:active'] THEN RAISE EXCEPTION 'FAIL T22 own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.dn('T22', 12, ARRAY[5, 8, 15]);
  r := pg_temp.umrow(12, 15);
  IF r->'bValue' <> 'false'::jsonb OR r->>'cOverride' IS DISTINCT FROM 'deny' OR r->>'cTeam' IS DISTINCT FROM 'allow' THEN RAISE EXCEPTION 'FAIL T22 et_pm_user_modules u12 RT %', r; END IF;
  PERFORM pg_temp.dd('T22');
  RAISE NOTICE 'PASS T22 old per-user call, deny where the team allows: a person Deny, stays denied: OK';
END $$;

-- T23 the reverse: Alpha denies CT (2), which the role allows; the old per-user call with bValue true on CT for u12:
--     recorded as u12's own Allow; CT allowed.
DO $$
DECLARE a uuid := pg_temp.t('Alpha'); r jsonb;
BEGIN
  PERFORM pg_temp.tok('T23', a, 2, 'deny', 'deny', 7);
  PERFORM pg_temp.dn('T23 team deny', 12, ARRAY[2, 5, 8, 15]); PERFORM pg_temp.dn('T23 team deny', 13, ARRAY[2, 5, 8]);
  PERFORM pg_temp.dn('T23 team deny', 14, ARRAY[2, 5, 8, 9, 10]);
  PERFORM pg_temp.ok('T23', pg_temp.legacy(12, 2, true), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:active', '15:deny:active'] THEN RAISE EXCEPTION 'FAIL T23 own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.dn('T23', 12, ARRAY[5, 8, 15]);
  r := pg_temp.umrow(12, 2);
  IF r->'bValue' <> 'true'::jsonb OR r->>'cOverride' IS DISTINCT FROM 'allow' OR r->>'cTeam' IS DISTINCT FROM 'deny' THEN RAISE EXCEPTION 'FAIL T23 et_pm_user_modules u12 CT %', r; END IF;
  PERFORM pg_temp.dd('T23');
  RAISE NOTICE 'PASS T23 old per-user call, allow where the team denies: a person Allow, allowed: OK';
END $$;

-- T24 the old per-user call with the value the person has without an own change records 'role': u12 RT true (Alpha
--     allows, the role denies) and CT false (Alpha denies, the role allows): both own changes inactive, RT allowed and CT
--     denied by the team. Where no team change decides, the role's value does, as before: TS (3) true writes no row;
--     AM (9) false records a Deny, true puts it back to 'role'. Then Alpha's CT back to the role.
DO $$
DECLARE a uuid := pg_temp.t('Alpha');
BEGIN
  PERFORM pg_temp.ok('T24 RT', pg_temp.legacy(12, 15, true), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:active', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T24 RT own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.dn('T24 RT', 12, ARRAY[5, 8]);
  PERFORM pg_temp.ok('T24 CT', pg_temp.legacy(12, 2, false), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:inactive', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T24 CT own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.dn('T24 CT', 12, ARRAY[2, 5, 8]);
  PERFORM pg_temp.ok('T24 TS', pg_temp.legacy(12, 3, true), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:inactive', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T24 TS own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.ok('T24 AM deny', pg_temp.legacy(12, 9, false), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:inactive', '9:deny:active', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T24 AM own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.dn('T24 AM deny', 12, ARRAY[2, 5, 8, 9]);
  PERFORM pg_temp.ok('T24 AM back', pg_temp.legacy(12, 9, true), 'Updated');
  IF pg_temp.ov(12) IS DISTINCT FROM ARRAY['2:allow:inactive', '9:deny:inactive', '15:deny:inactive'] THEN RAISE EXCEPTION 'FAIL T24 AM back own changes %', pg_temp.ov(12); END IF;
  PERFORM pg_temp.dn('T24 AM back', 12, ARRAY[2, 5, 8]);
  PERFORM pg_temp.dd('T24 old calls');
  PERFORM pg_temp.tok('T24', a, 2, 'role', NULL, 7);
  PERFORM pg_temp.dn('T24', 12, ARRAY[5, 8]); PERFORM pg_temp.dn('T24', 13, ARRAY[5, 8]); PERFORM pg_temp.dn('T24', 14, ARRAY[5, 8, 9, 10]);
  PERFORM pg_temp.dd('T24 end');
  RAISE NOTICE 'PASS T24 old per-user call with the team''s own value (or the role''s, with no team change): recorded as role: OK';
END $$;

-- T25 et_user_overrides_apply skips the team part when the case has no active team change (one EXISTS), so a case
--     without team changes costs what it cost before this migration. et_team_perm_verdict is made to raise, each time
--     inside a block that is undone: apply for c2 (no team change; member u8) runs through without reaching it; apply
--     for c1 (Alpha's Allow RT is active) reaches it. Nothing stays changed.
DO $$
DECLARE st jsonb := pg_temp.state(); msg text;
BEGIN
  BEGIN
    CREATE OR REPLACE FUNCTION public.et_team_perm_verdict(p_case uuid, p_user uuid) RETURNS TABLE("nPMid" int, "bAllow" boolean)
      LANGUAGE plpgsql STABLE AS $f$ BEGIN RAISE EXCEPTION 'T25 verdict reached'; END $f$;
    PERFORM public.et_user_overrides_apply(pg_temp.c(2), NULL);
    RAISE EXCEPTION 'T25 c2 done';
  EXCEPTION WHEN raise_exception THEN msg := SQLERRM;
  END;
  IF msg IS DISTINCT FROM 'T25 c2 done' THEN RAISE EXCEPTION 'FAIL T25 apply for a case without team changes: %', msg; END IF;
  msg := NULL;
  BEGIN
    CREATE OR REPLACE FUNCTION public.et_team_perm_verdict(p_case uuid, p_user uuid) RETURNS TABLE("nPMid" int, "bAllow" boolean)
      LANGUAGE plpgsql STABLE AS $f$ BEGIN RAISE EXCEPTION 'T25 verdict reached'; END $f$;
    PERFORM public.et_user_overrides_apply(pg_temp.c(1), ARRAY[pg_temp.u(12)]);
    RAISE EXCEPTION 'T25 c1 done';
  EXCEPTION WHEN raise_exception THEN msg := SQLERRM;
  END;
  IF msg IS DISTINCT FROM 'T25 verdict reached' THEN RAISE EXCEPTION 'FAIL T25 apply for a case with a team change: %', msg; END IF;
  IF pg_temp.state() IS DISTINCT FROM st THEN RAISE EXCEPTION 'FAIL T25 something stayed changed: %', pg_temp.diff(st, pg_temp.state()); END IF;
  RAISE NOTICE 'PASS T25 et_user_overrides_apply: no team part for a case without an active team change: OK';
END $$;

-- T26 a team removed while one of its members stays in the case on another team (two "TeamRelation" rows, the older
--     shape; the reviewer's probe 2): u27 joins Echo (Default User) and also holds Case Admin through a second row on
--     Delta; Echo allows RT, u27 is skipped while a Case Admin (RT stays denied). Delta (no change of its own) is removed
--     by the super admin: u27 stays on Echo as Default User and gets Echo's Allow RT. Then Echo's RT back to the role.
DO $$
DECLARE dl uuid; ec uuid; r jsonb;
BEGIN
  PERFORM pg_temp.mkteam('Delta'); PERFORM pg_temp.mkteam('Echo');
  dl := pg_temp.t('Delta'); ec := pg_temp.t('Echo');
  PERFORM pg_temp.utm(27, ec, NULL);
  PERFORM pg_temp.dn('T26 joined', 27, ARRAY[5, 8, 15]);
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt")
  VALUES (pg_temp.c(1), dl, pg_temp.u(27), pg_temp.ca(), 'A', '2026-06-01');
  PERFORM pg_temp.tok('T26', ec, 15, 'allow', 'allow', 1);
  IF pg_temp.vd(27) <> '{}' THEN RAISE EXCEPTION 'FAIL T26 a verdict for u27 while a Case Admin: %', pg_temp.vd(27); END IF;
  PERFORM pg_temp.dn('T26 Case Admin', 27, ARRAY[5, 8, 15]);
  r := pg_temp.tb(0, jsonb_build_object('permission', 'D', 'nTeamid', dl));
  IF r IS DISTINCT FROM '{"msg": 1, "value": "Team deleted"}'::jsonb THEN RAISE EXCEPTION 'FAIL T26 answer %', r; END IF;
  IF pg_temp.trc(27) <> 1 OR pg_temp.tm(27) IS DISTINCT FROM ec OR pg_temp.rl(27) IS DISTINCT FROM pg_temp.du() THEN RAISE EXCEPTION 'FAIL T26 u27 rows'; END IF;
  IF pg_temp.vd(27) IS DISTINCT FROM ARRAY['15:allow'] THEN RAISE EXCEPTION 'FAIL T26 verdict %', pg_temp.vd(27); END IF;
  PERFORM pg_temp.dn('T26 stays', 27, ARRAY[5, 8]);
  PERFORM pg_temp.dd('T26 removed');
  PERFORM pg_temp.tok('T26', ec, 15, 'role', NULL, 1);
  PERFORM pg_temp.dn('T26 end', 27, ARRAY[5, 8, 15]);
  PERFORM pg_temp.dd('T26 end');
  RAISE NOTICE 'PASS T26 a team removed: a member who stays on another team gets that team''s layer (also one who was a Case Admin only through the removed team): OK';
END $$;

-- U the up script once more, now that teams have changes: nothing changed.
CALL pg_temp.mark('U');
\ir 2026-12-08d_team_permission_override.up.sql
CALL pg_temp.same('U', 'up again while teams have changes: nothing changed');

-- T19 the rollback.
-- G3 over a body that is not the up script's (a later migration, a hand edit): refused, nothing changed.
SELECT set_config('etabella.drop_team_permission_overrides', 'yes', false) AS drop_setting;
CALL pg_temp.mark('T19 G3', 'public.et_teams(json, refcursor)');
\echo 'T19 G3: loading the down script over a changed et_teams. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'T19 G3: end of the expected ERROR lines.'
CALL pg_temp.same('T19 G3', 'down over a changed body: refused, nothing changed');
-- RO while another function still uses what the rollback drops: refused, nothing changed. The stand-in is dropped
--    afterwards (a function this test created; no data).
CREATE FUNCTION public.zz_test_later_reader() RETURNS bigint LANGUAGE sql AS $$
  SELECT count(*) FROM public."TeamPermissionOverride" o WHERE o."bActive" $$;
CALL pg_temp.mark('T19 RO');
\echo 'T19 RO: loading the down script while another function reads "TeamPermissionOverride". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'T19 RO: end of the expected ERROR lines.'
CALL pg_temp.same('T19 RO', 'down while another function reads the table: refused, nothing changed');
DROP FUNCTION public.zz_test_later_reader();
SELECT set_config('etabella.drop_team_permission_overrides', '', false) AS drop_setting;
-- D1 without the session setting etabella.drop_team_permission_overrides = yes: refused, nothing changed (the tables hold
--    rows); with 'no': refused.
CALL pg_temp.mark('T19 D1');
\echo 'T19 D1: loading the down script without etabella.drop_team_permission_overrides. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'T19 D1: end of the expected ERROR lines.'
CALL pg_temp.same('T19 D1', 'down without the session setting: refused, nothing changed');
SELECT set_config('etabella.drop_team_permission_overrides', 'no', false) AS drop_setting;
CALL pg_temp.mark('T19 D1 no');
\echo 'T19 D1: loading the down script with etabella.drop_team_permission_overrides = no. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-08d_team_permission_override.down.sql
\set ON_ERROR_STOP on
\echo 'T19 D1: end of the expected ERROR lines.'
CALL pg_temp.same('T19 D1 no', 'down with the session setting set to no: refused, nothing changed');

-- D1 with the setting: the ten replaced functions back on their previous bodies (every function as before the up
--    script ever ran: hash check), the four new functions and the two tables gone; no other row changed ("UserPermission"
--    is left as it is).
CREATE TEMP TABLE t_before_down AS SELECT pg_temp.state() AS st;
SELECT set_config('etabella.drop_team_permission_overrides', 'yes', false) AS drop_setting;
\ir 2026-12-08d_team_permission_override.down.sql
SELECT set_config('etabella.drop_team_permission_overrides', '', false) AS drop_setting;
DO $$
DECLARE b jsonb := (SELECT st FROM t_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT string_agg(f.sig, ', ') INTO bad FROM t_fn f WHERE f.prev IS NULL AND to_regprocedure(f.sig) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL T19 still there: %', bad; END IF;
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE f.prev IS NOT NULL AND pg_temp.h(f.sig) IS DISTINCT FROM f.prev;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL T19 previous bodies not back: %', bad; END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t_pre t) THEN
    RAISE EXCEPTION 'FAIL T19 the functions are not as before the up script: %', pg_temp.diff((SELECT t.st FROM t_pre t), st);
  END IF;
  IF to_regclass('public."TeamPermissionOverride"') IS NOT NULL OR to_regclass('public."TeamPermissionOverrideLog"') IS NOT NULL THEN RAISE EXCEPTION 'FAIL T19 a table is still there'; END IF;
  IF st->'rows' IS DISTINCT FROM (b->'rows') - 'TeamPermissionOverride' - 'TeamPermissionOverrideLog' THEN
    RAISE EXCEPTION 'FAIL T19 the down script changed a row: %', pg_temp.diff(b, st);
  END IF;
  RAISE NOTICE 'PASS T19 down with the session setting: previous bodies back (hash check), four functions and two tables gone, no other row changed: OK';
END $$;

-- D2 the up script again: the same hashes, the two tables back and empty, no existing row changed.
CREATE TEMP TABLE t_before_d2 AS SELECT pg_temp.state() AS st;
\ir 2026-12-08d_team_permission_override.up.sql
DO $$
DECLARE bad text; b jsonb := (SELECT st FROM t_before_d2);
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL T19 D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t_up) THEN RAISE EXCEPTION 'FAIL T19 D2 the functions differ from the first up'; END IF;
  IF EXISTS (SELECT 1 FROM public."TeamPermissionOverride") OR EXISTS (SELECT 1 FROM public."TeamPermissionOverrideLog") THEN RAISE EXCEPTION 'FAIL T19 D2 a table is not empty'; END IF;
  IF (pg_temp.state()->'rows') - 'TeamPermissionOverride' - 'TeamPermissionOverrideLog' IS DISTINCT FROM b->'rows' THEN RAISE EXCEPTION 'FAIL T19 D2 the up script changed a row'; END IF;
  RAISE NOTICE 'PASS T19 D2 up again after the rollback: the same hashes, the tables back and empty, no existing row changed: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-08d_team_permission_override (GC G0 G1a-G1k G2 T01 T02 CY T03 T04 T05 T05b T09 T06 T07 T08 T10 T11 T14 T12 T13 T15 T16 T17 T17b T18 T20 T21 T22 T23 T24 T25 T26 U T19): OK'
