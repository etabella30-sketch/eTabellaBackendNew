-- 2026-12-04d_global_roles.test.sql
--
-- Scratch-database test of 2026-12-04d_global_roles.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database, and a database that already has a "UserMaster" table.
--   * It creates the small tables the functions read and write (column names and types as in the production schema
--     dump; only the columns the functions touch, plus the keys), the five default roles, the 16 modules and their
--     default denials, three cases (c1 seeded, its Default User also denied ED; c2 never seeded; c3 seeded) with teams
--     and members. It loads migrations A (2026-12-04_case_roles), B (2026-12-04b_role_team_independent) and C
--     (2026-12-04c_permission_enforce) over their sp-audit bodies, as the release order requires, and makes a custom
--     role with A's et_case_rolebuilder.
--   * Then: G1a-G1i load the up script over a changed body of each of the nine functions it replaces, G2 with one of
--     them missing, G2n with one of its new functions already there with another body, G2t with one of its tables
--     already there while none of its functions is (all must be refused and change nothing; ERROR lines expected). P0
--     records what the case side answers before the up script (et_rolelist, et_pm_rolepermission, each member's
--     et_pm_get_user_permission, every effective setting). Then the up script (T01: it changes no row, and P0 answers
--     the same, bGlobal aside), the behaviour checks T02-T23, a second load (U1), the rollbacks of A and B while this
--     migration is applied (AB: refused), this rollback over a changed body (G3a-G3j), with a function missing (G4,
--     G4n), while another function still uses this migration (RO), without the confirmation (D1), then for real (D2),
--     B's rollback and up again (D2b), and the up script once more (D3).
--   * T23 needs the dblink extension (CREATE EXTENSION IF NOT EXISTS dblink in the scratch database): a second session
--     on the SAME scratch database (127.0.0.1:25433, user postgres) holds the global key while this one calls the
--     functions that must give up quickly.
--   * Nothing is rolled back: leave the scratch database behind or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-04d_global_roles.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'global roles test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'global roles test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

-- Columns as in etabella_tech_uuid (schema dump 2026-10-02 plus later migrations), cut down to what the functions
-- touch plus the keys (the same fixture tables as 2026-12-04b_role_team_independent.test.sql).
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

-- One PermissionDefault row per role and module; bStatus = false is a default denial (the template).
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

-- u0 is a super admin (the actor of the admin calls); u1-u20 are ordinary users, except: u9 and u13 have a disabled
-- account (cStatus 'D'), u17's cStatus is NULL (disabled too: only 'A' is enabled), u15 is a second super admin.
-- Id of uN: 10000000-0000-4000-8000-0000000000NN.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "isAdmin", "cStatus")
SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'u' || n, 'test user', n IN (0, 15),
       CASE WHEN n IN (9, 13) THEN 'D' WHEN n = 17 THEN NULL ELSE 'A' END
  FROM generate_series(0, 20) n;

-- c1 was seeded at creation and an admin has since also denied ED (10) to Default User in c1. c2 was never seeded
-- (its default roles read PermissionDefault). c3 was seeded at creation and not changed.
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES
  ('20000000-0000-4000-8000-000000000001', 'c1 seeded, Default User also denied ED', 'C1'),
  ('20000000-0000-4000-8000-000000000002', 'c2 not seeded', 'C2'),
  ('20000000-0000-4000-8000-000000000003', 'c3 seeded', 'C3');
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag") VALUES
  ('30000000-0000-4000-8000-000000000011', '20000000-0000-4000-8000-000000000001', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000013', '20000000-0000-4000-8000-000000000001', 'Witnesses', 'W'),
  ('30000000-0000-4000-8000-000000000021', '20000000-0000-4000-8000-000000000002', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000023', '20000000-0000-4000-8000-000000000002', 'Witnesses', 'W'),
  ('30000000-0000-4000-8000-000000000031', '20000000-0000-4000-8000-000000000003', 'Claimant', 'C'),
  ('30000000-0000-4000-8000-000000000033', '20000000-0000-4000-8000-000000000003', 'Witnesses', 'W');
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
SELECT pd."nPMid", 'R', c.id, pd."nRoleid", now()
  FROM public."PermissionDefault" pd
  CROSS JOIN (VALUES ('20000000-0000-4000-8000-000000000001'::uuid), ('20000000-0000-4000-8000-000000000003'::uuid)) c(id)
 WHERE pd."bStatus" = false;
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
  VALUES (10, 'R', '20000000-0000-4000-8000-000000000001', 'acbac68b-0921-457d-8a6a-543197cfa312', now());
-- The team and folder templates et_admin_insertupdate_case copies into a new case (T09).
INSERT INTO public."Codemaster" ("nCategoryid", "cCodename", "jOther", "nSerialno") VALUES
  (11, 'Claimant', '{"flag": "C", "cClr": "1F77B4"}', 1), (11, 'Witnesses', '{"flag": "W", "cClr": "2CA02C"}', 2),
  (13, 'Master Bundle', '{"cFlag": "MB", "icon": "mb.svg"}', 1), (13, 'Transcripts', '{"cFlag": "TS", "icon": "ts.svg"}', 2);

SELECT set_config('etabella.expected_database',
  CASE WHEN left(current_database(), 23) = 'etabella_scratch_roles_' THEN current_database() ELSE 'not-a-scratch-database' END, false) AS expected_database;
-- Release order: A over the sp-audit bodies of the three functions it replaces, B over the sp-audit bodies of its seven,
-- C over the sp-audit body of et_pm_get_user_permission (each script's drift guard needs them).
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
CREATE FUNCTION pg_temp.rolepermission(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r1 jsonb;
BEGIN
  PERFORM * FROM public.et_pm_rolepermission(body::json, 'rt_rp1', 'rt_rp2');
  r1 := pg_temp.fetch_all('rt_rp1');
  PERFORM pg_temp.fetch_all('rt_rp2');
  RETURN r1;
END $$;
CREATE FUNCTION pg_temp.ids(rows jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(e->>'nRoleid' ORDER BY o), '{}') FROM jsonb_array_elements(rows) WITH ORDINALITY x(e, o) $$;
CREATE FUNCTION pg_temp.row_of(rows jsonb, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT e FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = p_role::text LIMIT 1 $$;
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
-- The template of a role, straight from PermissionDefault (bStatus false), each module once.
CREATE FUNCTION pg_temp.tpl(p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(DISTINCT x."nPMid" ORDER BY x."nPMid"), '{}') FROM public."PermissionDefault" x
   WHERE x."nRoleid" = p_role AND x."bStatus" = false $$;
-- The effective denials of every role in every case (et_role_denials), as one object "case:role" -> [modules].
CREATE FUNCTION pg_temp.eff_all() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_object_agg(c."nCaseid"::text || ':' || r."nRoleid"::text, to_jsonb(pg_temp.denials(c."nCaseid", r."nRoleid")))
    FROM public."CaseMaster" c CROSS JOIN public."RoleMaster" r $$;
-- One table's rows as a hash (order independent).
CREATE FUNCTION pg_temp.tmd5(p_table text, p_where text DEFAULT 'true') RETURNS text LANGUAGE plpgsql AS $$
DECLARE h text;
BEGIN
  IF to_regclass(format('public.%I', p_table)) IS NULL THEN RETURN 'none'; END IF;
  EXECUTE format('SELECT md5(COALESCE(string_agg(x::text, ''|'' ORDER BY x::text), '''')) FROM public.%I x WHERE %s', p_table, p_where) INTO h;
  RETURN h;
END $$;
-- Every row the functions may write, as one hash; p_with_d false leaves out the three tables of this migration.
CREATE FUNCTION pg_temp.snap(p_with_d boolean DEFAULT true) RETURNS text LANGUAGE plpgsql AS $$
DECLARE s text := ''; t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['RoleMaster', 'CaseRole', 'RolePermission', 'UserPermission', 'TeamRelation', 'PermissionDefault',
                           'CaseMaster', 'TeamMaster', 'UserSetting', 'PermissionEnforce'] LOOP
    s := s || t || ':' || pg_temp.tmd5(t) || '#';
  END LOOP;
  IF p_with_d THEN
    FOREACH t IN ARRAY ARRAY['GlobalRole', 'CaseRoleSeed', 'GlobalRoleLog'] LOOP
      s := s || t || ':' || pg_temp.tmd5(t) || '#';
    END LOOP;
  END IF;
  RETURN md5(s);
END $$;
CREATE FUNCTION pg_temp.nrows(p_table text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  EXECUTE format('SELECT count(*) FROM public.%I', p_table) INTO n;
  RETURN n;
END $$;
-- Does this backend hold the advisory lock with this bigint key in this mode (ExclusiveLock / ShareLock)? In pg_locks a
-- bigint advisory key is (classid << 32) | objid with objsubid 1 (as 2026-12-04_case_roles.test.sql R30f checks).
CREATE FUNCTION pg_temp.holds(p_key bigint, p_mode text) RETURNS boolean LANGUAGE sql AS $$
  SELECT EXISTS (SELECT 1 FROM pg_locks l WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.granted
                    AND l.objsubid = 1 AND ((l.classid::bigint << 32) | l.objid::bigint) = p_key AND l.mode = p_mode) $$;
-- ok(label, fn, body, value): exactly one row with msg 1 and this value; that row.
CREATE FUNCTION pg_temp.ok(p_label text, p_fn text, body jsonb, p_value text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.one(p_fn, body);
BEGIN
  IF (r->>'msg')::int IS DISTINCT FROM 1 OR r->>'value' IS DISTINCT FROM p_value THEN
    RAISE EXCEPTION 'FAIL % % % -> % (expected msg 1, value %)', p_label, p_fn, body, r, p_value;
  END IF;
  RETURN r;
END $$;
-- refused(label, fn, body, value): exactly one row with msg -1 and this value, and no row written anywhere.
CREATE FUNCTION pg_temp.refused(p_label text, p_fn text, body jsonb, p_value text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE before text := pg_temp.snap(); r jsonb := pg_temp.one(p_fn, body);
BEGIN
  IF (r->>'msg')::int IS DISTINCT FROM -1 OR r->>'value' IS DISTINCT FROM p_value THEN
    RAISE EXCEPTION 'FAIL % % % -> % (expected msg -1, value %)', p_label, p_fn, body, r, p_value;
  END IF;
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL % % % refused but wrote a row', p_label, p_fn, body; END IF;
  RETURN r;
END $$;
CREATE TEMP TABLE t_role (k text PRIMARY KEY, id uuid NOT NULL);
CREATE FUNCTION pg_temp.r(p_k text) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM t_role WHERE k = p_k $$;
-- The preview fields et_global_role_apply must be given back (what the screen showed): a preview row minus msg / value.
-- tok0: a well-formed set for the calls whose expected answer comes before the comparison (Not allowed, Role not found).
CREATE FUNCTION pg_temp.tok(p_preview jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT p_preview - 'msg' - 'value' $$;
CREATE FUNCTION pg_temp.tok0() RETURNS jsonb LANGUAGE sql AS $$
  SELECT '{"nVersion": 0, "nCases": 0, "nPeople": 0, "nPeopleDisabled": 0}'::jsonb $$;
-- The latest GlobalRoleLog id of a role (0 when none): the nVersion a preview must show.
CREATE FUNCTION pg_temp.ver(p_role uuid) RETURNS bigint LANGUAGE plpgsql AS $$
BEGIN RETURN (SELECT COALESCE(max(l."nLogid"), 0) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = p_role); END $$;
-- P0 / T01: what the case side answers, every row without its bGlobal key (only this migration adds it).
CREATE FUNCTION pg_temp.strip(rows jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(e - 'bGlobal' ORDER BY o), '[]'::jsonb) FROM jsonb_array_elements(rows) WITH ORDINALITY x(e, o) $$;
CREATE FUNCTION pg_temp.parity() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  out jsonb := '{}'::jsonb; b jsonb; x record;
BEGIN
  FOR b IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', pg_temp.u(0))), (jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1)),
                                 (jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c2)), (jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c3)),
                                 (jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', c1)), (jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', c1))) t(v) LOOP
    out := out || jsonb_build_object('et_rolelist ' || b::text, pg_temp.strip(pg_temp.call('et_rolelist', b)));
  END LOOP;
  FOR b IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1)), (jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c2)),
                                 (jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c3)), (jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', c1))) t(v) LOOP
    out := out || jsonb_build_object('et_pm_rolepermission ' || b::text, pg_temp.strip(pg_temp.rolepermission(b)));
  END LOOP;
  FOR x IN SELECT DISTINCT tr."nUserid" AS u, tr."nCaseid" AS c FROM public."TeamRelation" tr ORDER BY 1, 2 LOOP
    out := out || jsonb_build_object('et_pm_get_user_permission ' || x.u || ' ' || x.c,
                                     pg_temp.call('et_pm_get_user_permission', jsonb_build_object('nMasterid', x.u, 'nCaseid', x.c)));
  END LOOP;
  RETURN out || jsonb_build_object('effective', pg_temp.eff_all());
END $$;

-- Setup: a custom role of c1 through migration A (jc "Junior Counsel", a copy of Case Admin: 5, 15), a removed one (rm1
-- "Old Role"), and the members. c1: u1 Case Admin, u2 Witness, u3 Junior Counsel, u4 and u5 Default User. c2: u5 Default
-- User, u6 Witness. c3: u7 and u9 (disabled account) Default User. Each member's UserPermission: their role's denials in
-- the case plus VC (16) as a per-user change an admin made (no role denies 16).
DO $setup$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  tc1 uuid := '30000000-0000-4000-8000-000000000011'; tw1 uuid := '30000000-0000-4000-8000-000000000013';
  tc2 uuid := '30000000-0000-4000-8000-000000000021'; tw2 uuid := '30000000-0000-4000-8000-000000000023';
  tc3 uuid := '30000000-0000-4000-8000-000000000031';
  jc uuid; rm1 uuid; r jsonb;
BEGIN
  r := pg_temp.ok('setup jc', 'et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1, 'permission', 'N', 'cRole', 'Junior Counsel', 'nCopyRoleid', ca), 'Created');
  jc := (r->>'nRoleid')::uuid;
  r := pg_temp.ok('setup rm1', 'et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1, 'permission', 'N', 'cRole', 'Old Role', 'nCopyRoleid', du), 'Created');
  rm1 := (r->>'nRoleid')::uuid;
  PERFORM pg_temp.ok('setup rm1 remove', 'et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c1, 'permission', 'D', 'nRoleid', rm1), 'Removed');
  INSERT INTO t_role VALUES ('jc', jc), ('rm1', rm1);
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid") VALUES
    (c1, tc1, pg_temp.u(1), ca), (c1, tw1, pg_temp.u(2), wi), (c1, tc1, pg_temp.u(3), jc), (c1, tc1, pg_temp.u(4), du),
    (c1, tc1, pg_temp.u(5), du), (c2, tc2, pg_temp.u(5), du), (c2, tw2, pg_temp.u(6), wi),
    (c3, tc3, pg_temp.u(7), du), (c3, tc3, pg_temp.u(9), du);
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
  SELECT d."nPMid", 'R', tr."nCaseid", tr."nUserid", now()
    FROM public."TeamRelation" tr CROSS JOIN LATERAL public.et_role_denials(tr."nCaseid", tr."nRoleid") d
  UNION ALL
  SELECT 16, 'U', tr."nCaseid", tr."nUserid", now() FROM public."TeamRelation" tr;
  IF pg_temp.denials(c1, du) IS DISTINCT FROM ARRAY[5, 8, 10, 15] OR pg_temp.denials(c2, du) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR pg_temp.denials(c1, jc) IS DISTINCT FROM ARRAY[5, 15] OR pg_temp.up_all(c1, pg_temp.u(4)) IS DISTINCT FROM ARRAY[5, 8, 10, 15, 16] THEN
    RAISE EXCEPTION 'setup: fixture not as expected';
  END IF;
END $setup$;

-- Guard helpers. The functions whose text the up and down scripts watch: R = the nine this migration replaces (A's eight,
-- B's et_admin_insertupdate_case), N = the twelve it creates, O = the other functions of A/B/C, which it must never touch.
CREATE TEMP TABLE t_sigs (k text NOT NULL, n int NOT NULL, sig text NOT NULL);
INSERT INTO t_sigs VALUES
  ('R', 1, 'public.et_rolelist(json, refcursor)'), ('R', 2, 'public.et_pm_rolepermission(json, refcursor, refcursor)'),
  ('R', 3, 'public.et_pm_reset_permission(json, refcursor)'), ('R', 4, 'public.et_role_valid_for_case(uuid, uuid)'),
  ('R', 5, 'public.et_role_base(uuid)'), ('R', 6, 'public.et_role_denials(uuid, uuid)'),
  ('R', 7, 'public.et_case_seed_default_roles(uuid)'), ('R', 8, 'public.et_case_rolebuilder(json, refcursor)'),
  ('R', 9, 'public.et_admin_insertupdate_case(json, refcursor)'),
  ('N', 1, 'public.et_case_seeded(uuid)'), ('N', 2, 'public.et_role_template(uuid)'),
  ('N', 3, 'public.et_global_denied_arg(jsonb)'), ('N', 4, 'public.et_global_roles_lock(boolean)'),
  ('N', 5, 'public.et_seeded_cases()'), ('N', 6, 'public.et_global_role_changes(uuid[])'),
  ('N', 7, 'public.et_global_role_plan(uuid)'), ('N', 8, 'public.et_global_rolelist(json, refcursor)'),
  ('N', 9, 'public.et_global_rolebuilder(json, refcursor)'), ('N', 10, 'public.et_global_role_template(json, refcursor)'),
  ('N', 11, 'public.et_global_role_apply_preview(json, refcursor)'), ('N', 12, 'public.et_global_role_apply(json, refcursor)'),
  ('O', 1, 'public.et_admin_case_teamsetup(json, refcursor)'), ('O', 2, 'public.et_user_team_management(json, refcursor)'),
  ('O', 3, 'public.et_pm_get_case_permission(json, refcursor)'), ('O', 4, 'public.et_admin_case_assignedusers(json, refcursor)'),
  ('O', 5, 'public.et_pm_role_modules(json, refcursor)'), ('O', 6, 'public.et_pm_update_modules(json, refcursor)'),
  ('O', 7, 'public.et_pm_enforcement_list(json, refcursor)'), ('O', 8, 'public.et_pm_enforcement_set(json, refcursor)'),
  ('O', 9, 'public.et_pm_get_user_permission(json, refcursor)');
-- The live text of a function (NULL when it does not exist), its hash as the scripts compute it, and a way to give it
-- any text (same name, parameters, result and language: what a hand edit or a later migration would leave).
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
-- Everything the scripts could change: the exact text of every function above (null = missing), whether this
-- migration's three tables exist, and every row (snap).
CREATE FUNCTION pg_temp.state() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('bodies', (SELECT jsonb_object_agg(s.sig, pg_temp.src(s.sig)) FROM t_sigs s),
                            'tables', jsonb_build_array(to_regclass('public."GlobalRole"') IS NOT NULL, to_regclass('public."CaseRoleSeed"') IS NOT NULL,
                                                        to_regclass('public."GlobalRoleLog"') IS NOT NULL),
                            'rows', pg_temp.snap()) $$;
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
      UNION ALL SELECT 'tables' WHERE s.st->'tables' IS DISTINCT FROM st->'tables'
      UNION ALL SELECT 'rows' WHERE s.st->'rows' IS DISTINCT FROM st->'rows') x;
    RAISE EXCEPTION 'FAIL % the script was not refused, or changed something: %', p_label, bad;
  END IF;
  IF s.sig IS NOT NULL THEN PERFORM pg_temp.set_body(s.sig, s.was); END IF;
  RAISE NOTICE 'PASS % %', p_label, p_pass;
END $$;

-- The bodies A, B and C left (text and hash), for the rollback checks (D2) and the "never touched" checks.
CREATE TEMP TABLE t_ab_bodies AS SELECT s.k, s.sig, pg_temp.src(s.sig) AS src, pg_temp.h(s.sig) AS h FROM t_sigs s WHERE s.k IN ('R', 'O');
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_ab_bodies WHERE src IS NULL) OR EXISTS (SELECT 1 FROM t_sigs s WHERE s.k = 'N' AND pg_temp.src(s.sig) IS NOT NULL) THEN
    RAISE EXCEPTION 'setup: A, B or C is not fully applied, or a function of this migration already exists';
  END IF;
  -- The hashes this migration's drift guard expects as "previous" (A's and B's own bodies).
  IF (SELECT string_agg(h, ',' ORDER BY k, sig) FROM t_ab_bodies WHERE k = 'R') IS DISTINCT FROM
     (SELECT string_agg(v.h, ',' ORDER BY 'R', v.sig) FROM (VALUES
        ('public.et_rolelist(json, refcursor)', '66849f46880d2c3c65f795786dcdc3b6'),
        ('public.et_pm_rolepermission(json, refcursor, refcursor)', 'd8d26cb886c01ada6e2e20e6953dac20'),
        ('public.et_pm_reset_permission(json, refcursor)', '1def440d74df0aa277761bcff9c7fe1b'),
        ('public.et_role_valid_for_case(uuid, uuid)', '66498c0eb7652dc1bc8b5481a1ad5dd5'),
        ('public.et_role_base(uuid)', '7826cf517fffd9b2d97e8ed39c80c361'),
        ('public.et_role_denials(uuid, uuid)', 'df11e5124ef238aea26e4598057a35e1'),
        ('public.et_case_seed_default_roles(uuid)', 'e0a21e481692526f348ce3406f1d7293'),
        ('public.et_case_rolebuilder(json, refcursor)', 'ba46edfc2714a7d8013a75fb9b9ff02b'),
        ('public.et_admin_insertupdate_case(json, refcursor)', 'dfe3dbb34a59fef49b69fbbc46bade3f')) v(sig, h)) THEN
    RAISE EXCEPTION 'setup: the live A / B bodies are not the hashes the up script expects as previous: %',
      (SELECT string_agg(sig || '=' || h, ', ') FROM t_ab_bodies WHERE k = 'R');
  END IF;
END $$;

-- G1 one of the nine functions the up script replaces is neither A's / B's body nor this script's own (here: its text
--    with a comment line added, as a hand edit or a later migration would leave it). The up script must refuse before
--    it creates or replaces anything: every body as it was (the changed one too), no table created, no row changed.
--    Once for each of the nine; each changed body is put back afterwards.
\echo 'G1: loading the up script nine times, each time over one changed function. Each load must be refused: the ERROR lines below are expected.'
CALL pg_temp.mark('G1a', 'public.et_rolelist(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1a', 'up over a changed et_rolelist: refused, every body kept (the changed one too), no table, no row changed');
CALL pg_temp.mark('G1b', 'public.et_pm_rolepermission(json, refcursor, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1b', 'up over a changed et_pm_rolepermission: refused, nothing changed');
CALL pg_temp.mark('G1c', 'public.et_pm_reset_permission(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1c', 'up over a changed et_pm_reset_permission: refused, nothing changed');
CALL pg_temp.mark('G1d', 'public.et_role_valid_for_case(uuid, uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1d', 'up over a changed et_role_valid_for_case: refused, nothing changed');
CALL pg_temp.mark('G1e', 'public.et_role_base(uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1e', 'up over a changed et_role_base: refused, nothing changed');
CALL pg_temp.mark('G1f', 'public.et_role_denials(uuid, uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1f', 'up over a changed et_role_denials: refused, nothing changed');
CALL pg_temp.mark('G1g', 'public.et_case_seed_default_roles(uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1g', 'up over a changed et_case_seed_default_roles: refused, nothing changed');
CALL pg_temp.mark('G1h', 'public.et_case_rolebuilder(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1h', 'up over a changed et_case_rolebuilder: refused, nothing changed');
CALL pg_temp.mark('G1i', 'public.et_admin_insertupdate_case(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G1i', 'up over a changed et_admin_insertupdate_case: refused, nothing changed');
\echo 'G1: end of the expected ERROR lines.'

-- G2 a function the up script replaces does not exist (here: et_admin_insertupdate_case renamed aside for the check,
--    then renamed back; nothing is dropped). The up script must refuse and change nothing, also not create it.
ALTER FUNCTION public.et_admin_insertupdate_case(json, refcursor) RENAME TO et_admin_insertupdate_case_g2;
CALL pg_temp.mark('G2');
\echo 'G2: loading the up script with no et_admin_insertupdate_case(json, refcursor). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'up with et_admin_insertupdate_case missing: refused, not created, nothing changed');
ALTER FUNCTION public.et_admin_insertupdate_case_g2(json, refcursor) RENAME TO et_admin_insertupdate_case;

-- G2n a function this migration creates already exists with another body (a hand-made or another migration's
--    et_global_rolelist). The up script must refuse instead of replacing it, and change nothing. The stand-in is dropped
--    afterwards (a function this test created; no data).
CREATE FUNCTION public.et_global_rolelist(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $$
BEGIN OPEN ref FOR SELECT 'someone else''s function' AS value; RETURN ref; END $$;
CALL pg_temp.mark('G2n');
\echo 'G2n: loading the up script over a foreign et_global_rolelist. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
\echo 'G2n: end of the expected ERROR lines.'
CALL pg_temp.same('G2n', 'up over a foreign et_global_rolelist: refused, the foreign body kept, nothing created or changed');
DROP FUNCTION public.et_global_rolelist(json, refcursor);

-- G2t first run (no function of this migration exists) while one of its tables already exists (here an empty
--    "CaseRoleSeed" of the same shape, as a half-done manual run or someone else's table would leave it). The up script
--    must refuse instead of adopting the table, and change nothing. The stand-in (created here, empty) is dropped after.
CREATE TABLE public."CaseRoleSeed" ("nCaseid" uuid PRIMARY KEY, "dSeedDt" timestamp NOT NULL DEFAULT now());
CALL pg_temp.mark('G2t');
\echo 'G2t: loading the up script while "CaseRoleSeed" exists and none of its functions does. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.up.sql
\set ON_ERROR_STOP on
\echo 'G2t: end of the expected ERROR lines.'
CALL pg_temp.same('G2t', 'up on a first run with "CaseRoleSeed" already there: refused, no function created, nothing changed');
DROP TABLE public."CaseRoleSeed";

-- P0 what the case side answers before the up script (compared in T01).
CREATE TEMP TABLE t_parity AS SELECT pg_temp.parity() AS p;

-- T01 the up script itself changes no row (only new, empty tables and functions), and the case side answers exactly as
--     before (every et_rolelist / et_pm_rolepermission row, each member's et_pm_get_user_permission, every effective
--     setting), apart from the new bGlobal key.
CREATE TEMP TABLE t_pre AS SELECT pg_temp.snap(false) AS s;
\ir 2026-12-04d_global_roles.up.sql
DO $$
DECLARE bad text; now_p jsonb := pg_temp.parity();
BEGIN
  IF pg_temp.snap(false) <> (SELECT s FROM t_pre) THEN RAISE EXCEPTION 'FAIL T01 the up script changed a row'; END IF;
  IF jsonb_typeof(now_p->'effective') <> 'object' OR (SELECT count(*) FROM jsonb_object_keys(now_p)) < 20 THEN
    RAISE EXCEPTION 'FAIL T01 parity capture too small: %', now_p;
  END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_each((SELECT p FROM t_parity)) x(k, v) WHERE v IS DISTINCT FROM now_p->k;
  IF bad IS NOT NULL OR now_p IS DISTINCT FROM (SELECT p FROM t_parity) THEN RAISE EXCEPTION 'FAIL T01 the case side answers differently: %', bad; END IF;
  IF to_regclass('public."GlobalRole"') IS NULL OR to_regclass('public."CaseRoleSeed"') IS NULL OR to_regclass('public."GlobalRoleLog"') IS NULL THEN
    RAISE EXCEPTION 'FAIL T01 a table is missing';
  END IF;
  IF pg_temp.nrows('GlobalRole') + pg_temp.nrows('CaseRoleSeed') + pg_temp.nrows('GlobalRoleLog') <> 0 THEN RAISE EXCEPTION 'FAIL T01 a new table is not empty'; END IF;
  SELECT string_agg(s.sig, ', ') INTO bad FROM t_sigs s WHERE pg_temp.src(s.sig) IS NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL T01 missing: %', bad; END IF;
  SELECT string_agg(b.sig, ', ') INTO bad FROM t_ab_bodies b WHERE b.k = 'O' AND b.src IS DISTINCT FROM pg_temp.src(b.sig);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL T01 changed a function it must not touch: %', bad; END IF;
  RAISE NOTICE 'PASS T01 up: no row changed; GlobalRole, CaseRoleSeed, GlobalRoleLog created empty; 9 replaced + 12 new functions; the other A/B/C functions untouched; the case side answers as before (% answers compared, bGlobal aside)',
    (SELECT count(*) FROM jsonb_object_keys(now_p));
END $$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b'; ew uuid := 'e286a210-e979-4491-a537-c8021976f657';
  pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  witness_set int[] := ARRAY[1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15];
  rows jsonb; x jsonb; e jsonb;
BEGIN
  -- T02 the global list for a super admin: the five defaults in nSrno order, each with its template, the number of cases
  --     whose setting differs from the template (Default User: c1, which also denies ED; c2 is never seeded and reads
  --     the template), and the distinct enabled / disabled people holding it (active membership, existing case, not a
  --     super admin). Anyone else, or a missing or malformed nMasterid: one row { msg -1, value 'Not allowed' }.
  rows := pg_temp.call('et_global_rolelist', jsonb_build_object('nMasterid', pg_temp.u(0)));
  IF pg_temp.ids(rows) IS DISTINCT FROM ARRAY[ca, du, wi, ew, pr]::text[] THEN RAISE EXCEPTION 'FAIL T02 rows %', rows; END IF;
  FOR e IN SELECT v FROM jsonb_array_elements(rows) v LOOP
    IF (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(e) k) IS DISTINCT FROM
       ARRAY['bCustom', 'bDefault', 'cRole', 'jDenied', 'nBaseRoleid', 'nCasesDiffer', 'nHolders', 'nHoldersDisabled', 'nRoleid', 'nSrno'] THEN
      RAISE EXCEPTION 'FAIL T02 keys %', e;
    END IF;
    IF (e->>'bDefault')::boolean IS DISTINCT FROM true OR (e->>'bCustom')::boolean IS DISTINCT FROM false OR e->'nBaseRoleid' <> 'null'::jsonb THEN
      RAISE EXCEPTION 'FAIL T02 flags %', e;
    END IF;
  END LOOP;
  IF rows->0->'jDenied' <> '[5, 15]' OR rows->1->'jDenied' <> '[5, 8, 15]' OR rows->2->'jDenied' <> to_jsonb(witness_set)
     OR rows->3->'jDenied' <> to_jsonb(witness_set) OR rows->4->'jDenied' <> '[8, 15]' THEN
    RAISE EXCEPTION 'FAIL T02 templates %', rows;
  END IF;
  IF (SELECT array_agg((v->>'nCasesDiffer')::int ORDER BY o) FROM jsonb_array_elements(rows) WITH ORDINALITY t(v, o)) IS DISTINCT FROM ARRAY[0, 1, 0, 0, 0]
     OR (SELECT array_agg((v->>'nHolders')::int ORDER BY o) FROM jsonb_array_elements(rows) WITH ORDINALITY t(v, o)) IS DISTINCT FROM ARRAY[1, 3, 2, 0, 0]
     OR (SELECT array_agg((v->>'nHoldersDisabled')::int ORDER BY o) FROM jsonb_array_elements(rows) WITH ORDINALITY t(v, o)) IS DISTINCT FROM ARRAY[0, 1, 0, 0, 0]
     OR (SELECT array_agg((v->>'nSrno')::int ORDER BY o) FROM jsonb_array_elements(rows) WITH ORDINALITY t(v, o)) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5]
     OR jsonb_typeof(rows->0->'nCasesDiffer') <> 'number' OR jsonb_typeof(rows->0->'jDenied') <> 'array' THEN
    RAISE EXCEPTION 'FAIL T02 counts %', rows;
  END IF;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', pg_temp.u(1))), ('{}'::jsonb), (jsonb_build_object('nMasterid', 'x')),
                                 (jsonb_build_object('nMasterid', pg_temp.u(9)))) t(v) LOOP
    IF pg_temp.call('et_global_rolelist', x) IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb THEN
      RAISE EXCEPTION 'FAIL T02 % -> %', x, pg_temp.call('et_global_rolelist', x);
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS T02 global list: 5 defaults in nSrno order with template, nCasesDiffer (Default User 1), nHolders 1/3/2/0/0, nHoldersDisabled 0/1/0/0/0; non-admin / missing / malformed actor: Not allowed';
END $test$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b'; pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  u0 uuid := pg_temp.u(0);
  r jsonb; g1 uuid; g2 uuid; g3 uuid; g4 uuid; up_before text; rp_before text;
BEGIN
  -- T03 create a global custom role "Paralegal" as a copy of Default User: msg 1, Created; a RoleMaster row (nSrno NULL),
  --     a GlobalRole row (base Default User, nCreateid = the actor), its template = one PermissionDefault row per module
  --     with Default User's denials 5, 8, 15; its rows in every SEEDED case (c1, c3) = the template; none in the
  --     never-seeded c2, which reads the template; valid in every case; no CaseRole row; no UserPermission row touched;
  --     the seeded cases c1 and c3 (seeded by A's rule, not marked yet) are now marked in CaseRoleSeed, c2 is not; the
  --     action logged with the actor.
  up_before := pg_temp.tmd5('UserPermission');
  rp_before := pg_temp.tmd5('RolePermission');
  r := pg_temp.ok('T03', 'et_global_rolebuilder', jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cRole', '  Paralegal ', 'nCopyRoleid', du), 'Created');
  IF (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(r) k) IS DISTINCT FROM ARRAY['msg', 'nRoleid', 'nUsers', 'value']
     OR (r->>'nUsers')::int IS DISTINCT FROM 0 OR r->>'nRoleid' IS NULL THEN RAISE EXCEPTION 'FAIL T03 reply %', r; END IF;
  g1 := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('g1', g1);
  IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" m WHERE m."nRoleid" = g1 AND m."cRole" = 'Paralegal' AND m."cRStatus" = 'A' AND m."nSrno" IS NULL AND m."ZnRoleid" IS NULL)
     OR NOT EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = g1 AND g."nBaseRoleid" = du AND g."nCreateid" = u0 AND g."dCreateDt" IS NOT NULL)
     OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = g1) THEN
    RAISE EXCEPTION 'FAIL T03 RoleMaster / GlobalRole / CaseRole rows';
  END IF;
  IF (SELECT count(*) FROM public."PermissionDefault" WHERE "nRoleid" = g1) <> 16 OR pg_temp.tpl(g1) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T03 template: % rows, denied %', (SELECT count(*) FROM public."PermissionDefault" WHERE "nRoleid" = g1), pg_temp.tpl(g1);
  END IF;
  IF pg_temp.rp(c1, g1) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.rp(c3, g1) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.rp(c2, g1) <> '{}'
     OR (SELECT count(*) FROM public."RolePermission" WHERE "nRoleid" = g1) <> 6
     OR pg_temp.tmd5('RolePermission', format('"nRoleid" <> %L', g1)) <> rp_before THEN
    RAISE EXCEPTION 'FAIL T03 RolePermission c1 % c3 % c2 %', pg_temp.rp(c1, g1), pg_temp.rp(c3, g1), pg_temp.rp(c2, g1);
  END IF;
  IF pg_temp.denials(c2, g1) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.denials(c1, g1) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR NOT public.et_role_valid_for_case(g1, c1) OR NOT public.et_role_valid_for_case(g1, c2) OR NOT public.et_role_valid_for_case(g1, c3)
     OR NOT public.et_role_valid_for_case(g1, '20000000-0000-4000-8000-000000000999') OR public.et_role_base(g1) IS DISTINCT FROM du
     OR public.et_case_seeded(c2) OR NOT public.et_case_seeded(c1) THEN
    RAISE EXCEPTION 'FAIL T03 denials c2 % c1 %, valid, base %', pg_temp.denials(c2, g1), pg_temp.denials(c1, g1), public.et_role_base(g1);
  END IF;
  IF pg_temp.tmd5('UserPermission') <> up_before THEN RAISE EXCEPTION 'FAIL T03 UserPermission written'; END IF;
  IF (SELECT array_agg(k."nCaseid" ORDER BY k."nCaseid") FROM public."CaseRoleSeed" k) IS DISTINCT FROM ARRAY[c1, c3] THEN
    RAISE EXCEPTION 'FAIL T03 CaseRoleSeed %', (SELECT array_agg(k."nCaseid") FROM public."CaseRoleSeed" k);
  END IF;
  IF (SELECT count(*) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = g1 AND l."cAction" = 'N' AND l."nMasterid" = u0 AND l."dCreateDt" IS NOT NULL
         AND l."jDetail"->>'cRole' = 'Paralegal' AND l."jDetail"->'jDenied' = '[5, 8, 15]') <> 1 OR pg_temp.nrows('GlobalRoleLog') <> 1 THEN
    RAISE EXCEPTION 'FAIL T03 log %', (SELECT jsonb_agg(to_jsonb(l)) FROM public."GlobalRoleLog" l);
  END IF;
  RAISE NOTICE 'PASS T03 created "Paralegal" from Default User: GlobalRole (base Default User), template 5,8,15 (16 rows), rows in seeded c1/c3 only (now marked), c2 reads the template, valid everywhere, logged';

  -- T03b a template given with the create (jDenied, a JSON array; duplicates count once): "Trainee" from Witness with
  --      only 1, 2 denied; base Witness.
  r := pg_temp.ok('T03b', 'et_global_rolebuilder', jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cRole', 'Trainee', 'nCopyRoleid', wi, 'jDenied', '[2, 1, 2]'::jsonb), 'Created');
  g2 := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('g2', g2);
  IF pg_temp.tpl(g2) IS DISTINCT FROM ARRAY[1, 2] OR public.et_role_base(g2) IS DISTINCT FROM wi OR pg_temp.rp(c1, g2) IS DISTINCT FROM ARRAY[1, 2]
     OR pg_temp.rp(c3, g2) IS DISTINCT FROM ARRAY[1, 2] OR pg_temp.rp(c2, g2) <> '{}' OR (SELECT count(*) FROM public."PermissionDefault" WHERE "nRoleid" = g2) <> 16 THEN
    RAISE EXCEPTION 'FAIL T03b template %, base %, c1 %', pg_temp.tpl(g2), public.et_role_base(g2), pg_temp.rp(c1, g2);
  END IF;
  RAISE NOTICE 'PASS T03b created "Trainee" from Witness with jDenied [2,1,2]: template 1,2, base Witness, rows in c1/c3';

  -- T03c a copy of a global custom role: its base is that role's base (always one of the five defaults).
  r := pg_temp.ok('T03c', 'et_global_rolebuilder', jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cRole', 'Senior Paralegal', 'nCopyRoleid', g1), 'Created');
  g3 := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('g3', g3);
  IF pg_temp.tpl(g3) IS DISTINCT FROM ARRAY[5, 8, 15] OR public.et_role_base(g3) IS DISTINCT FROM du THEN
    RAISE EXCEPTION 'FAIL T03c template %, base %', pg_temp.tpl(g3), public.et_role_base(g3);
  END IF;
  RAISE NOTICE 'PASS T03c "Senior Paralegal" copied from Paralegal: template 5,8,15, base Default User (the copy''s base)';

  -- T03d jDenied given as a string holding a JSON array (what a client may send) is read the same way.
  r := pg_temp.ok('T03d', 'et_global_rolebuilder', jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cRole', 'Archivist', 'nCopyRoleid', pr, 'jDenied', '[3]'), 'Created');
  g4 := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('g4', g4);
  IF pg_temp.tpl(g4) IS DISTINCT FROM ARRAY[3] OR public.et_role_base(g4) IS DISTINCT FROM pr OR pg_temp.nrows('GlobalRoleLog') <> 4 THEN
    RAISE EXCEPTION 'FAIL T03d template %, base %', pg_temp.tpl(g4), public.et_role_base(g4);
  END IF;
  RAISE NOTICE 'PASS T03d "Archivist" from Presenter with jDenied "[3]" (a string): template 3, base Presenter; 4 creates logged';
END $test$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  u0 uuid := pg_temp.u(0); a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0));
  n jsonb; jc uuid := pg_temp.r('jc'); rm1 uuid := pg_temp.r('rm1'); g1 uuid := pg_temp.r('g1');
  nobody uuid := '90000000-0000-4000-8000-000000000099';
BEGIN
  -- T04 refusals of et_global_rolebuilder, each with its exact value and nothing written. Checked in this order: not a
  --     super admin; a malformed request (permission, a uuid, jDenied); a module that does not exist; then the role, the
  --     name (trimmed; required; 50 characters at most; not the name of a default role, an active global role or an
  --     active case role of ANY case, letter case ignored), the copy source (a default or an active global role).
  n := a || jsonb_build_object('permission', 'N', 'cRole', 'Clerk', 'nCopyRoleid', du);
  PERFORM pg_temp.refused('T04 not admin', 'et_global_rolebuilder', n || jsonb_build_object('nMasterid', pg_temp.u(1)), 'Not allowed');
  PERFORM pg_temp.refused('T04 no actor', 'et_global_rolebuilder', n - 'nMasterid', 'Not allowed');
  PERFORM pg_temp.refused('T04 bad actor', 'et_global_rolebuilder', n || '{"nMasterid": "x"}', 'Not allowed');
  PERFORM pg_temp.refused('T04 ordinary disabled user', 'et_global_rolebuilder', n || jsonb_build_object('nMasterid', pg_temp.u(9)), 'Not allowed');
  PERFORM pg_temp.refused('T04 bad permission', 'et_global_rolebuilder', n || '{"permission": "X"}', 'Invalid request');
  PERFORM pg_temp.refused('T04 no permission', 'et_global_rolebuilder', n - 'permission', 'Invalid request');
  PERFORM pg_temp.refused('T04 bad nRoleid', 'et_global_rolebuilder', a || '{"permission": "E", "nRoleid": "abc", "cRole": "Y"}', 'Invalid request');
  PERFORM pg_temp.refused('T04 bad copy', 'et_global_rolebuilder', n || '{"nCopyRoleid": "abc"}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied unknown', 'et_global_rolebuilder', n || '{"jDenied": [99]}', 'Unknown permission');
  PERFORM pg_temp.refused('T04 jDenied 0', 'et_global_rolebuilder', n || '{"jDenied": [1, 0]}', 'Unknown permission');
  PERFORM pg_temp.refused('T04 jDenied text item', 'et_global_rolebuilder', n || '{"jDenied": ["a"]}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied "1" item', 'et_global_rolebuilder', n || '{"jDenied": ["1"]}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied object', 'et_global_rolebuilder', n || '{"jDenied": {"a": 1}}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied text', 'et_global_rolebuilder', n || '{"jDenied": "abc"}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied broken', 'et_global_rolebuilder', n || '{"jDenied": "[1,"}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied fraction', 'et_global_rolebuilder', n || '{"jDenied": [1.5]}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied huge', 'et_global_rolebuilder', n || '{"jDenied": [99999999999]}', 'Invalid request');
  PERFORM pg_temp.refused('T04 jDenied nested', 'et_global_rolebuilder', n || '{"jDenied": [[1]]}', 'Invalid request');
  PERFORM pg_temp.refused('T04 blank', 'et_global_rolebuilder', n || '{"cRole": "   "}', 'Name required');
  PERFORM pg_temp.refused('T04 no name', 'et_global_rolebuilder', n - 'cRole', 'Name required');
  PERFORM pg_temp.refused('T04 too long', 'et_global_rolebuilder', n || jsonb_build_object('cRole', repeat('x', 51)), 'Name too long');
  PERFORM pg_temp.refused('T04 default name', 'et_global_rolebuilder', n || '{"cRole": "case admin"}', 'Name already used');
  PERFORM pg_temp.refused('T04 global name', 'et_global_rolebuilder', n || '{"cRole": " PARALEGAL "}', 'Name already used');
  PERFORM pg_temp.refused('T04 case role name', 'et_global_rolebuilder', n || '{"cRole": "junior counsel"}', 'Name already used');
  PERFORM pg_temp.refused('T04 copy case role', 'et_global_rolebuilder', n || jsonb_build_object('nCopyRoleid', jc), 'Copy source not found');
  PERFORM pg_temp.refused('T04 copy removed', 'et_global_rolebuilder', n || jsonb_build_object('nCopyRoleid', rm1), 'Copy source not found');
  PERFORM pg_temp.refused('T04 copy unknown', 'et_global_rolebuilder', n || jsonb_build_object('nCopyRoleid', nobody), 'Copy source not found');
  PERFORM pg_temp.refused('T04 no copy', 'et_global_rolebuilder', n - 'nCopyRoleid', 'Copy source not found');
  PERFORM pg_temp.refused('T04 rename default', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', ca, 'cRole', 'Y'), 'Default role cannot be changed');
  PERFORM pg_temp.refused('T04 remove default', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', du), 'Default role cannot be changed');
  PERFORM pg_temp.refused('T04 rename case role', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', jc, 'cRole', 'Y'), 'Role not found');
  PERFORM pg_temp.refused('T04 remove case role', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', jc), 'Role not found');
  PERFORM pg_temp.refused('T04 rename unknown', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', nobody, 'cRole', 'Y'), 'Role not found');
  PERFORM pg_temp.refused('T04 rename no role', 'et_global_rolebuilder', a || '{"permission": "E", "cRole": "Y"}', 'Role not found');
  PERFORM pg_temp.refused('T04 rename to a used name', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g1, 'cRole', 'trainee'), 'Name already used');
  IF pg_temp.nrows('GlobalRole') <> 4 OR pg_temp.nrows('GlobalRoleLog') <> 4 THEN RAISE EXCEPTION 'FAIL T04 a refusal wrote GlobalRole / GlobalRoleLog'; END IF;
  RAISE NOTICE 'PASS T04 35 refusals of et_global_rolebuilder with the exact value (Not allowed, Invalid request, Unknown permission, Name required / too long / already used, Copy source not found, Default role cannot be changed, Role not found); nothing written';
END $test$;

DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  u0 uuid := pg_temp.u(0); a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0));
  jc uuid := pg_temp.r('jc'); g1 uuid := pg_temp.r('g1'); g2 uuid := pg_temp.r('g2'); r jsonb; cr3 uuid;
BEGIN
  -- T05 a global role id is not a case role, and the reverse.
  --     Case side (et_case_rolebuilder): a case role may not take the name of an active global role (any case); a global
  --     role cannot be renamed or removed inside a case ('Default role cannot be changed', as a default role); a case
  --     role may be COPIED from a global role (base = the global role's base, rows = its denials in the case).
  --     Global side: every global function refuses a case role id ('Role not found').
  PERFORM pg_temp.refused('T05 case N global name', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c2, 'permission', 'N', 'cRole', 'paralegal', 'nCopyRoleid', du), 'Name already used');
  PERFORM pg_temp.refused('T05 case E to global name', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c1, 'permission', 'E', 'nRoleid', jc, 'cRole', 'Trainee '), 'Name already used');
  PERFORM pg_temp.refused('T05 case E global', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c1, 'permission', 'E', 'nRoleid', g1, 'cRole', 'Z'), 'Default role cannot be changed');
  PERFORM pg_temp.refused('T05 case D global', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c2, 'permission', 'D', 'nRoleid', g1), 'Default role cannot be changed');
  r := pg_temp.ok('T05 case N copy of global', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c3, 'permission', 'N', 'cRole', 'C3 Clerk', 'nCopyRoleid', g1), 'Created');
  cr3 := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('cr3', cr3);
  IF NOT EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = cr3 AND cr."nCaseid" = c3 AND cr."nBaseRoleid" = du)
     OR pg_temp.rp(c3, cr3) IS DISTINCT FROM ARRAY[5, 8, 15] OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = cr3)
     OR public.et_role_valid_for_case(cr3, c1) OR NOT public.et_role_valid_for_case(cr3, c3) THEN
    RAISE EXCEPTION 'FAIL T05 case role copied from a global role: CaseRole, rows %', pg_temp.rp(c3, cr3);
  END IF;
  PERFORM pg_temp.refused('T05 global E case role', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', cr3, 'cRole', 'Y'), 'Role not found');
  PERFORM pg_temp.refused('T05 global D case role', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', cr3), 'Role not found');
  PERFORM pg_temp.refused('T05 global copy case role', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'N', 'cRole', 'Y', 'nCopyRoleid', cr3), 'Copy source not found');
  PERFORM pg_temp.refused('T05 template case role', 'et_global_role_template', a || jsonb_build_object('nRoleid', cr3, 'jDenied', '[1]'::jsonb), 'Role not found');
  PERFORM pg_temp.refused('T05 preview case role', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', cr3), 'Role not found');
  PERFORM pg_temp.refused('T05 apply case role', 'et_global_role_apply', a || jsonb_build_object('nRoleid', cr3) || pg_temp.tok0(), 'Role not found');
  IF EXISTS (SELECT 1 FROM public."GlobalRole" g JOIN public."CaseRole" cr ON cr."nRoleid" = g."nRoleid") THEN RAISE EXCEPTION 'FAIL T05 a role is both global and case-only'; END IF;
  RAISE NOTICE 'PASS T05 crossing refused both ways (case side: name clash, Default role cannot be changed; global side: Role not found / Copy source not found); a case role copied from a global role gets its base and its case denials';
END $test$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b'; ew uuid := 'e286a210-e979-4491-a537-c8021976f657';
  pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c3 uuid := '20000000-0000-4000-8000-000000000003';
  u0 uuid := pg_temp.u(0);
  jc uuid := pg_temp.r('jc'); g1 uuid := pg_temp.r('g1'); g2 uuid := pg_temp.r('g2'); g3 uuid := pg_temp.r('g3');
  g4 uuid := pg_temp.r('g4'); cr3 uuid := pg_temp.r('cr3');
  rows jsonb; x jsonb; e jsonb; want text[]; defaults text[];
BEGIN
  -- T06 the case lists. et_rolelist with nCaseid (super admin or member): the defaults, then the active global roles by
  --     name, then the case's active case roles by name. A global role: bCustom false (a Case Admin cannot rename or
  --     remove it), bGlobal true, nBaseRoleid = its base. Without nCaseid, or for a non-member: the five defaults only.
  --     et_pm_rolepermission lists the same roles with the same flags.
  defaults := ARRAY[ca, du, wi, ew, pr]::text[];
  want := defaults || ARRAY[g4, g1, g3, g2, jc]::text[];
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u0, 'nCaseid', c1)), (jsonb_build_object('nMasterid', pg_temp.u(1), 'nCaseid', c1))) t(v) LOOP
    rows := pg_temp.call('et_rolelist', x);
    IF pg_temp.ids(rows) IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL T06 et_rolelist % -> %', x, rows; END IF;
  END LOOP;
  FOR e IN SELECT v FROM jsonb_array_elements(rows) v LOOP
    IF NOT (e ?& ARRAY['nRoleid', 'cRole', 'cRStatus', 'bCustom', 'bGlobal', 'nBaseRoleid']) THEN RAISE EXCEPTION 'FAIL T06 keys %', e; END IF;
  END LOOP;
  IF pg_temp.row_of(rows, g1) IS DISTINCT FROM jsonb_build_object('nRoleid', g1, 'cRole', 'Paralegal', 'cRStatus', 'A', 'bCustom', false, 'bGlobal', true, 'nBaseRoleid', du)
     OR pg_temp.row_of(rows, g2)->>'nBaseRoleid' IS DISTINCT FROM wi::text OR pg_temp.row_of(rows, g4)->>'nBaseRoleid' IS DISTINCT FROM pr::text
     OR pg_temp.row_of(rows, jc) IS DISTINCT FROM jsonb_build_object('nRoleid', jc, 'cRole', 'Junior Counsel', 'cRStatus', 'A', 'bCustom', true, 'bGlobal', false, 'nBaseRoleid', ca)
     OR pg_temp.row_of(rows, du) IS DISTINCT FROM jsonb_build_object('nRoleid', du, 'cRole', 'Default User', 'cRStatus', 'A', 'bCustom', false, 'bGlobal', false, 'nBaseRoleid', NULL) THEN
    RAISE EXCEPTION 'FAIL T06 et_rolelist flags %', rows;
  END IF;
  rows := pg_temp.call('et_rolelist', jsonb_build_object('nMasterid', u0, 'nCaseid', c3));
  IF pg_temp.ids(rows) IS DISTINCT FROM defaults || ARRAY[g4, g1, g3, g2, cr3]::text[] THEN RAISE EXCEPTION 'FAIL T06 et_rolelist c3 %', rows; END IF;
  FOR x IN SELECT v FROM (VALUES (jsonb_build_object('nMasterid', u0)), (jsonb_build_object('nMasterid', pg_temp.u(6), 'nCaseid', c1)),
                                 (jsonb_build_object('nMasterid', u0, 'nCaseid', 'undefined')), ('{}'::jsonb)) t(v) LOOP
    rows := pg_temp.call('et_rolelist', x);
    IF pg_temp.ids(rows) IS DISTINCT FROM defaults THEN RAISE EXCEPTION 'FAIL T06 et_rolelist % -> %', x, rows; END IF;
  END LOOP;
  rows := pg_temp.rolepermission(jsonb_build_object('nMasterid', u0, 'nCaseid', c1));
  IF pg_temp.ids(rows) IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL T06 et_pm_rolepermission %', rows; END IF;
  e := pg_temp.row_of(rows, g1);
  IF (e->>'bCustom')::boolean IS DISTINCT FROM false OR (e->>'bGlobal')::boolean IS DISTINCT FROM true OR e->>'nBaseRoleid' IS DISTINCT FROM du::text
     OR (e->>'nUsers')::int IS DISTINCT FROM 0 OR e->>'cStatus' IS DISTINCT FROM 'I'
     OR (pg_temp.row_of(rows, jc)->>'bCustom')::boolean IS DISTINCT FROM true OR (pg_temp.row_of(rows, jc)->>'bGlobal')::boolean IS DISTINCT FROM false
     OR (pg_temp.row_of(rows, du)->>'bGlobal')::boolean IS DISTINCT FROM false OR (pg_temp.row_of(rows, du)->>'nUsers')::int IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'FAIL T06 et_pm_rolepermission flags %', rows;
  END IF;

  -- T06b the global list with global custom roles: the defaults, then the active global roles by name, each with
  --      bDefault false, bCustom true, its base, its template.
  rows := pg_temp.call('et_global_rolelist', jsonb_build_object('nMasterid', u0));
  IF pg_temp.ids(rows) IS DISTINCT FROM defaults || ARRAY[g4, g1, g3, g2]::text[] THEN RAISE EXCEPTION 'FAIL T06b ids %', rows; END IF;
  e := pg_temp.row_of(rows, g1);
  IF e IS DISTINCT FROM jsonb_build_object('nRoleid', g1, 'cRole', 'Paralegal', 'bDefault', false, 'bCustom', true, 'nBaseRoleid', du, 'nSrno', NULL,
                                          'jDenied', '[5, 8, 15]'::jsonb, 'nCasesDiffer', 0, 'nHolders', 0, 'nHoldersDisabled', 0)
     OR pg_temp.row_of(rows, g2)->'jDenied' <> '[1, 2]' OR pg_temp.row_of(rows, g4)->'jDenied' <> '[3]' THEN
    RAISE EXCEPTION 'FAIL T06b rows %', rows;
  END IF;
  RAISE NOTICE 'PASS T06 et_rolelist / et_pm_rolepermission with a case: defaults, global roles by name (bCustom false, bGlobal true, base), case roles; without a case or for a non-member: the 5 defaults; T06b global list adds the 4 global roles';
END $test$;

DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  tc1 uuid := '30000000-0000-4000-8000-000000000011'; tc2 uuid := '30000000-0000-4000-8000-000000000021';
  tc3 uuid := '30000000-0000-4000-8000-000000000031';
  u0 uuid := pg_temp.u(0);
  g1 uuid := pg_temp.r('g1'); g2 uuid := pg_temp.r('g2'); cr3 uuid := pg_temp.r('cr3');
  success jsonb := '[{"msg": 1, "value": "Success"}]'; r jsonb; jusers jsonb;
BEGIN
  -- T07 a global role is assignable in every case through B's paths: et_user_team_management (u10 into never-seeded c2:
  --     the template; u12 into c3: c3's rows) and et_admin_case_teamsetup (u11 into c1 with r = the global role); B's
  --     et_pm_get_case_permission and et_admin_case_assignedusers report its base; C's et_pm_get_user_permission returns
  --     the holder's denials. A case role of another case is still refused ('Invalid role').
  r := pg_temp.call('et_user_team_management', jsonb_build_object('nMasterid', u0, 'nCaseid', c2, 'nUserid', pg_temp.u(10), 'nTeamid', tc2, 'nRoleid', g1));
  IF r IS DISTINCT FROM success OR NOT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid" = c2 AND t."nUserid" = pg_temp.u(10) AND t."nRoleid" = g1)
     OR pg_temp.up_all(c2, pg_temp.u(10)) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T07 utm u10 in c2: %, UserPermission %', r, pg_temp.up_all(c2, pg_temp.u(10));
  END IF;
  r := pg_temp.call('et_user_team_management', jsonb_build_object('nMasterid', u0, 'nCaseid', c3, 'nUserid', pg_temp.u(12), 'nTeamid', tc3, 'nRoleid', g2));
  IF r IS DISTINCT FROM success OR pg_temp.up_all(c3, pg_temp.u(12)) IS DISTINCT FROM ARRAY[1, 2] THEN
    RAISE EXCEPTION 'FAIL T07 utm u12 in c3: %, UserPermission %', r, pg_temp.up_all(c3, pg_temp.u(12));
  END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('u', m.u, 't', m.t) ORDER BY m.u), '[]'::jsonb) INTO jusers
    FROM (SELECT DISTINCT ON (tr."nUserid") tr."nUserid" AS u, tr."nTeamid" AS t FROM public."TeamRelation" tr WHERE tr."nCaseid" = c1 ORDER BY tr."nUserid", tr."nTRid") m;
  jusers := jusers || jsonb_build_array(jsonb_build_object('u', pg_temp.u(11), 't', tc1, 'r', g1));
  PERFORM pg_temp.call('et_admin_case_teamsetup', jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'jUsers', jusers));
  IF NOT EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid" = c1 AND t."nUserid" = pg_temp.u(11) AND t."nRoleid" = g1)
     OR pg_temp.up_all(c1, pg_temp.u(11)) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T07 teamsetup u11 in c1: UserPermission %', pg_temp.up_all(c1, pg_temp.u(11));
  END IF;
  r := pg_temp.call('et_pm_get_case_permission', jsonb_build_object('nMasterid', pg_temp.u(11), 'nCaseid', c1));
  IF r IS DISTINCT FROM jsonb_build_array(jsonb_build_object('msg', 1, 'nRoleid', g1, 'nBaseRoleid', du)) THEN RAISE EXCEPTION 'FAIL T07 casepermission %', r; END IF;
  r := pg_temp.call('et_admin_case_assignedusers', jsonb_build_object('nMasterid', u0, 'nCaseid', c1));
  IF NOT r @> jsonb_build_array(jsonb_build_object('t', tc1, 'u', pg_temp.u(11), 'r', g1, 'b', du)) THEN RAISE EXCEPTION 'FAIL T07 assignedusers %', r; END IF;
  r := pg_temp.one('et_pm_get_user_permission', jsonb_build_object('nMasterid', pg_temp.u(10), 'nCaseid', c2));
  IF (SELECT array_agg(v ORDER BY v) FROM jsonb_array_elements_text(r->'jPermission') v) IS DISTINCT FROM ARRAY['PT', 'RT', 'UM'] THEN
    RAISE EXCEPTION 'FAIL T07 et_pm_get_user_permission %', r;
  END IF;
  PERFORM pg_temp.refused('T07 case role of another case', 'et_user_team_management', jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', pg_temp.u(18), 'nTeamid', tc1, 'nRoleid', cr3), 'Invalid role');
  RAISE NOTICE 'PASS T07 global role assigned through utm (c2 never seeded: template 5,8,15; c3: 1,2) and teamsetup (c1); casepermission / assignedusers give base Default User; C returns PT, RT, UM; a case role of c3 refused in c1';
END $test$;

DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003';
  u0 uuid := pg_temp.u(0); a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0));
  jc uuid := pg_temp.r('jc'); g1 uuid := pg_temp.r('g1'); g2 uuid := pg_temp.r('g2'); cr3 uuid := pg_temp.r('cr3');
  eff jsonb; up_h text; tr_h text; pd_other text; rp_before text; r jsonb; before text; nlog bigint;
BEGIN
  -- T08 a template change does not change any existing case. Paralegal's template becomes 1, 2, 3 and Default User's
  --     becomes 5: every role's effective denials in every case (et_role_denials) stay exactly as they were, no
  --     UserPermission or TeamRelation row changes. The never-seeded c2 (which read the templates) is first frozen:
  --     seeded with the CURRENT templates and marked in CaseRoleSeed, so the new template cannot reach it. Only the
  --     role's own PermissionDefault rows change. Reply: { msg 1, value Updated, nRoleid, jDenied, nCasesDiffer }.
  eff := pg_temp.eff_all();
  up_h := pg_temp.tmd5('UserPermission'); tr_h := pg_temp.tmd5('TeamRelation');
  pd_other := pg_temp.tmd5('PermissionDefault', format('"nRoleid" NOT IN (%L, %L)', g1, du));
  IF public.et_case_seeded(c2) THEN RAISE EXCEPTION 'FAIL T08 setup: c2 is already seeded'; END IF;
  r := pg_temp.ok('T08 Paralegal', 'et_global_role_template', a || jsonb_build_object('nRoleid', g1, 'jDenied', '[3, 1, 2]'::jsonb), 'Updated');
  IF r IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Updated', 'nRoleid', g1, 'jDenied', '[1, 2, 3]'::jsonb, 'nCasesDiffer', 3) THEN
    RAISE EXCEPTION 'FAIL T08 reply %', r;
  END IF;
  IF pg_temp.tpl(g1) IS DISTINCT FROM ARRAY[1, 2, 3] OR (SELECT count(*) FROM public."PermissionDefault" WHERE "nRoleid" = g1) <> 16 THEN
    RAISE EXCEPTION 'FAIL T08 Paralegal template %', pg_temp.tpl(g1);
  END IF;
  IF NOT public.et_case_seeded(c2) OR (SELECT array_agg("nCaseid" ORDER BY "nCaseid") FROM public."CaseRoleSeed") IS DISTINCT FROM ARRAY[c1, c2, c3]
     OR pg_temp.rp(c2, du) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.rp(c2, g1) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.rp(c2, g2) IS DISTINCT FROM ARRAY[1, 2]
     OR pg_temp.rp(c2, jc) <> '{}' THEN
    RAISE EXCEPTION 'FAIL T08 c2 not frozen with the old templates: du %, g1 %, g2 %', pg_temp.rp(c2, du), pg_temp.rp(c2, g1), pg_temp.rp(c2, g2);
  END IF;
  r := pg_temp.ok('T08 Default User', 'et_global_role_template', a || jsonb_build_object('nRoleid', du, 'jDenied', '[5]'::jsonb), 'Updated');
  IF r->'jDenied' <> '[5]' OR (r->>'nCasesDiffer')::int IS DISTINCT FROM 3 OR pg_temp.tpl(du) IS DISTINCT FROM ARRAY[5]
     OR (SELECT count(*) FROM public."PermissionDefault" WHERE "nRoleid" = du) <> 16 THEN
    RAISE EXCEPTION 'FAIL T08 Default User reply %, template %', r, pg_temp.tpl(du);
  END IF;
  IF pg_temp.eff_all() IS DISTINCT FROM eff THEN
    RAISE EXCEPTION 'FAIL T08 an effective setting changed: %', (SELECT jsonb_object_agg(k, v) FROM jsonb_each(pg_temp.eff_all()) n(k, v) WHERE v IS DISTINCT FROM eff->k);
  END IF;
  IF pg_temp.tmd5('UserPermission') <> up_h OR pg_temp.tmd5('TeamRelation') <> tr_h
     OR pg_temp.tmd5('PermissionDefault', format('"nRoleid" NOT IN (%L, %L)', g1, du)) <> pd_other THEN
    RAISE EXCEPTION 'FAIL T08 UserPermission, TeamRelation or another role''s template changed';
  END IF;
  IF (SELECT count(*) FROM public."GlobalRoleLog" l WHERE l."cAction" = 'T' AND l."nMasterid" = u0) <> 2
     OR NOT EXISTS (SELECT 1 FROM public."GlobalRoleLog" l WHERE l."cAction" = 'T' AND l."nRoleid" = g1 AND l."jDetail"->'jDenied' = '[1, 2, 3]' AND l."jDetail"->'jDeniedBefore' = '[5, 8, 15]') THEN
    RAISE EXCEPTION 'FAIL T08 log %', (SELECT jsonb_agg(to_jsonb(l)) FROM public."GlobalRoleLog" l WHERE l."cAction" = 'T');
  END IF;
  -- The same template again: nothing written at all (no freeze, no row, no log).
  before := pg_temp.snap();
  r := pg_temp.ok('T08 unchanged', 'et_global_role_template', a || jsonb_build_object('nRoleid', g2, 'jDenied', '[1, 2]'::jsonb), 'Updated');
  IF pg_temp.snap() <> before OR (r->>'nCasesDiffer')::int IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FAIL T08 an unchanged template wrote something: %', r; END IF;
  -- Whole numbers written with a decimal point (JSON 2.0, 1.00, 1e0) are the modules 2 and 1: the same template again.
  r := pg_temp.ok('T08 unchanged 2.0', 'et_global_role_template', a || jsonb_build_object('nRoleid', g2, 'jDenied', '[2.0, 1.00, 1e0]'::jsonb), 'Updated');
  IF pg_temp.snap() <> before OR r->'jDenied' IS DISTINCT FROM '[1, 2]'::jsonb THEN RAISE EXCEPTION 'FAIL T08 [2.0, 1.00, 1e0] is not the template 1,2: %', r; END IF;
  -- Refusals, nothing written.
  PERFORM pg_temp.refused('T08 not admin', 'et_global_role_template', jsonb_build_object('nMasterid', pg_temp.u(1), 'nRoleid', g1, 'jDenied', '[1]'::jsonb), 'Not allowed');
  PERFORM pg_temp.refused('T08 bad role', 'et_global_role_template', a || '{"nRoleid": "abc", "jDenied": [1]}', 'Invalid request');
  PERFORM pg_temp.refused('T08 no role', 'et_global_role_template', a || '{"jDenied": [1]}', 'Invalid request');
  PERFORM pg_temp.refused('T08 no jDenied', 'et_global_role_template', a || jsonb_build_object('nRoleid', g1), 'Invalid request');
  PERFORM pg_temp.refused('T08 null jDenied', 'et_global_role_template', a || jsonb_build_object('nRoleid', g1, 'jDenied', NULL), 'Invalid request');
  PERFORM pg_temp.refused('T08 unknown module', 'et_global_role_template', a || jsonb_build_object('nRoleid', g1, 'jDenied', '[0]'::jsonb), 'Unknown permission');
  PERFORM pg_temp.refused('T08 case role', 'et_global_role_template', a || jsonb_build_object('nRoleid', jc, 'jDenied', '[1]'::jsonb), 'Role not found');
  PERFORM pg_temp.refused('T08 unknown role', 'et_global_role_template', a || jsonb_build_object('nRoleid', '90000000-0000-4000-8000-000000000099', 'jDenied', '[1]'::jsonb), 'Role not found');
  RAISE NOTICE 'PASS T08 template of Paralegal -> 1,2,3 and Default User -> 5: no effective setting of any role in any case changed, no UserPermission / TeamRelation row; never-seeded c2 frozen first (CaseRoleSeed); logged with the old and new set; same template: nothing written; 8 refusals';
END $test$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  wi uuid := 'b1316999-8cc8-44e1-973c-04febcdc782b'; pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  u0 uuid := pg_temp.u(0);
  jc uuid := pg_temp.r('jc'); g1 uuid := pg_temp.r('g1'); g2 uuid := pg_temp.r('g2'); g3 uuid := pg_temp.r('g3');
  g4 uuid := pg_temp.r('g4'); cr3 uuid := pg_temp.r('cr3');
  r jsonb; c4 uuid;
BEGIN
  -- T09 a new case (B's et_admin_insertupdate_case) is seeded with the CURRENT templates of the five defaults and of
  --     every active global role (Default User now 5, Paralegal 1,2,3), never with a case role's rows, and is marked.
  r := pg_temp.ok('T09', 'et_admin_insertupdate_case', jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cCasename', 'c4 new', 'cCaseno', 'C4'), 'Case Created');
  c4 := (r->>'nCaseid')::uuid;
  INSERT INTO t_role VALUES ('c4', c4);
  IF pg_temp.rp(c4, ca) IS DISTINCT FROM ARRAY[5, 15] OR pg_temp.rp(c4, du) IS DISTINCT FROM ARRAY[5] OR pg_temp.rp(c4, pr) IS DISTINCT FROM ARRAY[8, 15]
     OR pg_temp.rp(c4, g1) IS DISTINCT FROM ARRAY[1, 2, 3] OR pg_temp.rp(c4, g2) IS DISTINCT FROM ARRAY[1, 2] OR pg_temp.rp(c4, g3) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR pg_temp.rp(c4, g4) IS DISTINCT FROM ARRAY[3] OR pg_temp.rp(c4, jc) <> '{}' OR pg_temp.rp(c4, cr3) <> '{}'
     OR (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c4) <> 2 + 1 + 14 + 14 + 2 + 3 + 2 + 3 + 1
     OR NOT EXISTS (SELECT 1 FROM public."CaseRoleSeed" WHERE "nCaseid" = c4) OR pg_temp.denials(c4, g1) IS DISTINCT FROM ARRAY[1, 2, 3] THEN
    RAISE EXCEPTION 'FAIL T09 new case rows: du %, g1 %, g2 %, total %', pg_temp.rp(c4, du), pg_temp.rp(c4, g1), pg_temp.rp(c4, g2),
      (SELECT count(*) FROM public."RolePermission" WHERE "nCaseid" = c4);
  END IF;
  RAISE NOTICE 'PASS T09 new case c4 seeded with the current templates (Default User 5, Paralegal 1,2,3, Trainee 1,2, Senior Paralegal 5,8,15, Archivist 3; 42 rows), no case role, marked seeded';
END $test$;

DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003'; c4 uuid := pg_temp.r('c4');
  u0 uuid := pg_temp.u(0); u1 uuid := pg_temp.u(1);
  g1 uuid := pg_temp.r('g1'); r jsonb; others text; rows jsonb;
BEGIN
  -- T10 a Case Admin changes a global role for ONE case (B's et_pm_update_modules): Paralegal in c1 denies Upload (7),
  --     then allows UM (8). Only c1 changes (its holder u11 follows); c2, c3, c4 and the template stay. B's
  --     et_pm_role_modules shows c1's setting. A role reset (et_pm_reset_permission) of Paralegal in c3 restores c3 to
  --     Paralegal's OWN template (1,2,3), not to its base Default User's (5).
  others := pg_temp.tmd5('RolePermission', format('NOT ("nRoleid" = %L AND "nCaseid" = %L)', g1, c1));
  r := pg_temp.call('et_pm_update_modules', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nRoleid', g1, 'nPMid', 7, 'bValue', false));
  IF r IS DISTINCT FROM '[{"msg": 1, "value": "Updated"}]'::jsonb OR pg_temp.rp(c1, g1) IS DISTINCT FROM ARRAY[5, 7, 8, 15]
     OR pg_temp.up_all(c1, pg_temp.u(11)) IS DISTINCT FROM ARRAY[5, 7, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T10 deny 7: %, c1 %, u11 %', r, pg_temp.rp(c1, g1), pg_temp.up_all(c1, pg_temp.u(11));
  END IF;
  r := pg_temp.call('et_pm_update_modules', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nRoleid', g1, 'nPMid', 8, 'bValue', true));
  IF pg_temp.rp(c1, g1) IS DISTINCT FROM ARRAY[5, 7, 15] OR pg_temp.up_all(c1, pg_temp.u(11)) IS DISTINCT FROM ARRAY[5, 7, 15]
     OR pg_temp.tmd5('RolePermission', format('NOT ("nRoleid" = %L AND "nCaseid" = %L)', g1, c1)) <> others OR pg_temp.tpl(g1) IS DISTINCT FROM ARRAY[1, 2, 3] THEN
    RAISE EXCEPTION 'FAIL T10 allow 8: c1 %, u11 %, other rows or template changed', pg_temp.rp(c1, g1), pg_temp.up_all(c1, pg_temp.u(11));
  END IF;
  rows := pg_temp.call('et_pm_role_modules', jsonb_build_object('nMasterid', u1, 'nCaseid', c1, 'nRoleid', g1));
  IF (SELECT array_agg((e->>'nPMid')::int ORDER BY (e->>'nPMid')::int) FROM jsonb_array_elements(rows) e WHERE (e->>'bValue')::boolean = false) IS DISTINCT FROM ARRAY[5, 7, 15]
     OR jsonb_array_length(rows) <> 16 THEN
    RAISE EXCEPTION 'FAIL T10 et_pm_role_modules %', rows;
  END IF;
  others := pg_temp.tmd5('RolePermission', format('NOT ("nRoleid" = %L AND "nCaseid" = %L)', g1, c3));
  r := pg_temp.call('et_pm_reset_permission', jsonb_build_object('nMasterid', u0, 'nCaseid', c3, 'nRoleid', g1));
  IF r IS DISTINCT FROM '[{"msg": 1, "value": "Updated"}]'::jsonb OR pg_temp.rp(c3, g1) IS DISTINCT FROM ARRAY[1, 2, 3]
     OR pg_temp.tmd5('RolePermission', format('NOT ("nRoleid" = %L AND "nCaseid" = %L)', g1, c3)) <> others THEN
    RAISE EXCEPTION 'FAIL T10 reset in c3: %, rows %', r, pg_temp.rp(c3, g1);
  END IF;
  RAISE NOTICE 'PASS T10 Case Admin edit of Paralegal in c1 (deny 7, allow 8): c1 and its holder only; role_modules shows 5,7,15; reset in c3 = Paralegal''s own template 1,2,3';
END $test$;

-- T11 setup: more holders of Paralegal in c1 (fixture rows, scratch only), each with a known UserPermission:
--   u10 (enabled; also holds it in c2), u13 (disabled account), u14 (inactive membership, cStatus 'I'), u15 (super admin),
--   u16 (enabled, but already denied exactly the template 1,2,3 and allowed 5,7,15: unchanged by an apply), u17
--   (cStatus NULL = disabled). u11 also has the per-user denial VC (16).
DO $setup$
DECLARE
  c1 uuid := '20000000-0000-4000-8000-000000000001'; tc1 uuid := '30000000-0000-4000-8000-000000000011';
  g1 uuid := pg_temp.r('g1');
BEGIN
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES
    (c1, tc1, pg_temp.u(10), g1, 'A'), (c1, tc1, pg_temp.u(13), g1, 'A'), (c1, tc1, pg_temp.u(14), g1, 'I'),
    (c1, tc1, pg_temp.u(15), g1, 'A'), (c1, tc1, pg_temp.u(16), g1, 'A'), (c1, tc1, pg_temp.u(17), g1, 'A');
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
  SELECT m, 'R', c1, pg_temp.u(n), now() FROM unnest(ARRAY[10, 13, 14, 15, 17]) n CROSS JOIN unnest(ARRAY[5, 7, 15]) m
  UNION ALL SELECT m, 'U', c1, pg_temp.u(16), now() FROM unnest(ARRAY[1, 2, 3, 16]) m
  UNION ALL SELECT 16, 'U', c1, pg_temp.u(11), now();
END $setup$;

DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  c3 uuid := '20000000-0000-4000-8000-000000000003'; c4 uuid := pg_temp.r('c4');
  u0 uuid := pg_temp.u(0); a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0));
  jc uuid := pg_temp.r('jc'); g1 uuid := pg_temp.r('g1'); cr3 uuid := pg_temp.r('cr3');
  holders uuid[] := ARRAY[pg_temp.u(10), pg_temp.u(11), pg_temp.u(13), pg_temp.u(14), pg_temp.u(15), pg_temp.u(16), pg_temp.u(17)];
  pv jsonb; ap jsonb; before text; rp_other text; rp_c3 text; rp_c4 text; up_other text; u16 text; tr_h text; pd_h text; cr_h text; rm_h text; n int;
BEGIN
  -- T11 "apply to all cases" for Paralegal (template 1,2,3). Differs in c1 (5,7,15) and c2 (5,8,15); c3 and c4 already
  --     match. The preview counts the cases that change (2) and the distinct people whose denials change: enabled u10
  --     (c1 and c2: once) and u11 -> nPeople 2; disabled u13 and u17 -> nPeopleDisabled 2. Not counted: u14 (inactive
  --     membership), u15 (super admin), u16 (already denied exactly 1,2,3: nothing changes for u16). The preview writes
  --     nothing. The apply returns the same counts, sets Paralegal's rows in c1 and c2 to 1,2,3, and for every holder
  --     of the role in those cases (as B's et_pm_update_modules does for a role change) removes the newly allowed modules
  --     and adds the newly denied ones; per-user denials on other modules stay (u11's VC). It touches nothing else:
  --     other roles' rows, case roles, c3 / c4, other users, templates, memberships. The preview also gives nSkipped (0:
  --     nobody here holds another role in the same case), nVersion (the role's latest GlobalRoleLog id) and jDenied (the
  --     template); the apply is given those preview fields back and answers with the new nVersion (its own log row).
  before := pg_temp.snap();
  pv := pg_temp.ok('T11 preview', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g1), 'Preview');
  IF pv IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Preview', 'nRoleid', g1, 'nCases', 2, 'nPeople', 2, 'nPeopleDisabled', 2,
                                            'nSkipped', 0, 'nVersion', pg_temp.ver(g1), 'jDenied', '[1, 2, 3]'::jsonb)
     OR pg_temp.ver(g1) = 0 THEN
    RAISE EXCEPTION 'FAIL T11 preview %', pv;
  END IF;
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL T11 the preview wrote a row'; END IF;
  rp_other := pg_temp.tmd5('RolePermission', format('"nRoleid" <> %L', g1));
  rp_c3 := pg_temp.tmd5('RolePermission', format('"nRoleid" = %L AND "nCaseid" = %L', g1, c3));
  rp_c4 := pg_temp.tmd5('RolePermission', format('"nRoleid" = %L AND "nCaseid" = %L', g1, c4));
  up_other := pg_temp.tmd5('UserPermission', format('NOT (("nCaseid" = %L AND "nUserid" = ANY (%L::uuid[])) OR ("nCaseid" = %L AND "nUserid" = %L))', c1, holders, c2, pg_temp.u(10)));
  u16 := pg_temp.up_rows(c1, pg_temp.u(16));
  tr_h := pg_temp.tmd5('TeamRelation'); pd_h := pg_temp.tmd5('PermissionDefault'); cr_h := pg_temp.tmd5('CaseRole'); rm_h := pg_temp.tmd5('RoleMaster');
  ap := pg_temp.ok('T11 apply', 'et_global_role_apply', a || pg_temp.tok(pv), 'Applied');
  IF ap IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Applied', 'nRoleid', g1, 'nCases', 2, 'nPeople', 2, 'nPeopleDisabled', 2,
                                            'nSkipped', 0, 'nVersion', pg_temp.ver(g1), 'jDenied', '[1, 2, 3]'::jsonb)
     OR (ap->>'nVersion')::bigint <= (pv->>'nVersion')::bigint THEN
    RAISE EXCEPTION 'FAIL T11 apply reply % (preview was %)', ap, pv;
  END IF;
  IF pg_temp.rp(c1, g1) IS DISTINCT FROM ARRAY[1, 2, 3] OR pg_temp.rp(c2, g1) IS DISTINCT FROM ARRAY[1, 2, 3]
     OR pg_temp.tmd5('RolePermission', format('"nRoleid" = %L AND "nCaseid" = %L', g1, c3)) <> rp_c3
     OR pg_temp.tmd5('RolePermission', format('"nRoleid" = %L AND "nCaseid" = %L', g1, c4)) <> rp_c4
     OR pg_temp.tmd5('RolePermission', format('"nRoleid" <> %L', g1)) <> rp_other THEN
    RAISE EXCEPTION 'FAIL T11 RolePermission c1 %, c2 %, or rows of c3 / c4 / other roles changed', pg_temp.rp(c1, g1), pg_temp.rp(c2, g1);
  END IF;
  IF pg_temp.up_all(c1, pg_temp.u(10)) IS DISTINCT FROM ARRAY[1, 2, 3] OR pg_temp.up_all(c2, pg_temp.u(10)) IS DISTINCT FROM ARRAY[1, 2, 3]
     OR pg_temp.up_all(c1, pg_temp.u(11)) IS DISTINCT FROM ARRAY[1, 2, 3, 16] OR pg_temp.up_all(c1, pg_temp.u(13)) IS DISTINCT FROM ARRAY[1, 2, 3]
     OR pg_temp.up_all(c1, pg_temp.u(14)) IS DISTINCT FROM ARRAY[1, 2, 3] OR pg_temp.up_all(c1, pg_temp.u(15)) IS DISTINCT FROM ARRAY[1, 2, 3]
     OR pg_temp.up_all(c1, pg_temp.u(17)) IS DISTINCT FROM ARRAY[1, 2, 3] OR pg_temp.up_rows(c1, pg_temp.u(16)) <> u16 THEN
    RAISE EXCEPTION 'FAIL T11 holders: u10 c1 % c2 %, u11 %, u13 %, u14 %, u15 %, u17 %', pg_temp.up_all(c1, pg_temp.u(10)), pg_temp.up_all(c2, pg_temp.u(10)),
      pg_temp.up_all(c1, pg_temp.u(11)), pg_temp.up_all(c1, pg_temp.u(13)), pg_temp.up_all(c1, pg_temp.u(14)), pg_temp.up_all(c1, pg_temp.u(15)), pg_temp.up_all(c1, pg_temp.u(17));
  END IF;
  IF pg_temp.tmd5('UserPermission', format('NOT (("nCaseid" = %L AND "nUserid" = ANY (%L::uuid[])) OR ("nCaseid" = %L AND "nUserid" = %L))', c1, holders, c2, pg_temp.u(10))) <> up_other
     OR pg_temp.tmd5('TeamRelation') <> tr_h OR pg_temp.tmd5('PermissionDefault') <> pd_h OR pg_temp.tmd5('CaseRole') <> cr_h OR pg_temp.tmd5('RoleMaster') <> rm_h THEN
    RAISE EXCEPTION 'FAIL T11 the apply touched another user, a membership, a template, a case role or a role';
  END IF;
  IF pg_temp.one('et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g1)) IS DISTINCT FROM
       jsonb_build_object('msg', 1, 'value', 'Preview', 'nRoleid', g1, 'nCases', 0, 'nPeople', 0, 'nPeopleDisabled', 0,
                          'nSkipped', 0, 'nVersion', (ap->>'nVersion')::bigint, 'jDenied', '[1, 2, 3]'::jsonb)
     OR (pg_temp.row_of(pg_temp.call('et_global_rolelist', a), g1)->>'nCasesDiffer')::int IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'FAIL T11 after the apply the role still differs somewhere';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public."GlobalRoleLog" l WHERE l."cAction" = 'A' AND l."nRoleid" = g1 AND l."nMasterid" = u0
                    AND l."nLogid" = (ap->>'nVersion')::bigint
                    AND l."jDetail" @> jsonb_build_object('nCases', 2, 'nPeople', 2, 'nPeopleDisabled', 2, 'nSkipped', 0, 'jDenied', '[1, 2, 3]'::jsonb,
                                                          'nVersionBefore', (pv->>'nVersion')::bigint)
                    AND jsonb_array_length(l."jDetail"->'jCases') = 2) THEN
    RAISE EXCEPTION 'FAIL T11 log %', (SELECT jsonb_agg(l."jDetail") FROM public."GlobalRoleLog" l WHERE l."cAction" = 'A');
  END IF;
  -- Its jAdded entries are the inserted UserPermission rows themselves (every column), each still there as logged.
  IF (SELECT count(*) FROM public."GlobalRoleLog" l, jsonb_array_elements(l."jDetail"->'jCases') c, jsonb_array_elements(c->'jAdded') x
       WHERE l."nLogid" = (ap->>'nVersion')::bigint) < 10
     OR EXISTS (SELECT 1 FROM public."GlobalRoleLog" l, jsonb_array_elements(l."jDetail"->'jCases') c, jsonb_array_elements(c->'jAdded') x
                 WHERE l."nLogid" = (ap->>'nVersion')::bigint
                   AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up WHERE to_jsonb(up) = x)) THEN
    RAISE EXCEPTION 'FAIL T11 log jAdded %', (SELECT l."jDetail"->'jCases' FROM public."GlobalRoleLog" l WHERE l."nLogid" = (ap->>'nVersion')::bigint);
  END IF;
  -- The same preview fields again after the apply: refused ('Changed since preview'), nothing written.
  PERFORM pg_temp.refused('T11 stale apply', 'et_global_role_apply', a || pg_temp.tok(pv), 'Changed since preview');
  RAISE NOTICE 'PASS T11 Paralegal apply: preview = apply = 2 cases / 2 people / 2 disabled; c1, c2 now 1,2,3; holders follow (u11 keeps VC, u16 untouched); c3 / c4, other roles, case roles, other users, templates untouched; preview afterwards 0/0/0';

  -- T11b the same for a DEFAULT role: Default User (template 5) differs in c1 (5,8,10,15), c2 (5,8,15), c3 (5,8,15).
  --      Enabled holders whose denials change: u4 (c1), u5 (c1 and c2: once), u7 (c3) -> 3; disabled u9 (c3) -> 1. The
  --      case role Junior Counsel (a copy of Case Admin) and Paralegal stay.
  rp_other := pg_temp.tmd5('RolePermission', format('"nRoleid" <> %L', du));
  pv := pg_temp.ok('T11b preview', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', du), 'Preview');
  ap := pg_temp.ok('T11b apply', 'et_global_role_apply', a || pg_temp.tok(pv), 'Applied');
  IF pv IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Preview', 'nRoleid', du, 'nCases', 3, 'nPeople', 3, 'nPeopleDisabled', 1,
                                            'nSkipped', 0, 'nVersion', (pv->>'nVersion')::bigint, 'jDenied', '[5]'::jsonb)
     OR ap - 'value' - 'nVersion' IS DISTINCT FROM pv - 'value' - 'nVersion' OR (ap->>'nVersion')::bigint IS DISTINCT FROM pg_temp.ver(du)
     OR (pv->>'nVersion')::bigint = 0 OR (ap->>'nVersion')::bigint <= (pv->>'nVersion')::bigint THEN
    RAISE EXCEPTION 'FAIL T11b preview % apply %', pv, ap;
  END IF;
  IF pg_temp.rp(c1, du) IS DISTINCT FROM ARRAY[5] OR pg_temp.rp(c2, du) IS DISTINCT FROM ARRAY[5] OR pg_temp.rp(c3, du) IS DISTINCT FROM ARRAY[5]
     OR pg_temp.rp(c4, du) IS DISTINCT FROM ARRAY[5] OR pg_temp.tmd5('RolePermission', format('"nRoleid" <> %L', du)) <> rp_other
     OR pg_temp.up_all(c1, pg_temp.u(4)) IS DISTINCT FROM ARRAY[5, 16] OR pg_temp.up_all(c2, pg_temp.u(5)) IS DISTINCT FROM ARRAY[5, 16]
     OR pg_temp.up_all(c3, pg_temp.u(9)) IS DISTINCT FROM ARRAY[5, 16] OR pg_temp.rp(c1, jc) IS DISTINCT FROM ARRAY[5, 15] THEN
    RAISE EXCEPTION 'FAIL T11b rows c1 % c2 % c3 %, u4 %', pg_temp.rp(c1, du), pg_temp.rp(c2, du), pg_temp.rp(c3, du), pg_temp.up_all(c1, pg_temp.u(4));
  END IF;
  RAISE NOTICE 'PASS T11b Default User apply: preview = apply = 3 cases / 3 people (u5 once) / 1 disabled; every case 5; holders follow; other roles and the case role untouched';

  -- T11c refusals of the preview and the apply, nothing written.
  PERFORM pg_temp.refused('T11c preview not admin', 'et_global_role_apply_preview', jsonb_build_object('nMasterid', pg_temp.u(1), 'nRoleid', g1), 'Not allowed');
  PERFORM pg_temp.refused('T11c apply not admin', 'et_global_role_apply', jsonb_build_object('nMasterid', pg_temp.u(1), 'nRoleid', g1), 'Not allowed');
  PERFORM pg_temp.refused('T11c apply no actor', 'et_global_role_apply', jsonb_build_object('nRoleid', g1), 'Not allowed');
  PERFORM pg_temp.refused('T11c apply bad role', 'et_global_role_apply', a || '{"nRoleid": "x"}', 'Invalid request');
  PERFORM pg_temp.refused('T11c apply no role', 'et_global_role_apply', a, 'Invalid request');
  PERFORM pg_temp.refused('T11c preview no role', 'et_global_role_apply_preview', a, 'Invalid request');
  PERFORM pg_temp.refused('T11c apply case role', 'et_global_role_apply', a || jsonb_build_object('nRoleid', jc) || pg_temp.tok0(), 'Role not found');
  PERFORM pg_temp.refused('T11c apply unknown', 'et_global_role_apply', a || '{"nRoleid": "90000000-0000-4000-8000-000000000099"}' || pg_temp.tok0(), 'Role not found');
  RAISE NOTICE 'PASS T11c 8 refusals of preview / apply (Not allowed, Invalid request, Role not found); nothing written';
END $test$;

DO $test$
DECLARE
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c2 uuid := '20000000-0000-4000-8000-000000000002';
  r jsonb;
BEGIN
  -- T12 C's et_pm_get_user_permission after the apply: u11 in c1 gets WS, CT, TS (1,2,3) and VC (16, per user); u10 in
  --     c2 gets WS, CT, TS.
  r := pg_temp.one('et_pm_get_user_permission', jsonb_build_object('nMasterid', pg_temp.u(11), 'nCaseid', c1));
  IF (SELECT array_agg(v ORDER BY v) FROM jsonb_array_elements_text(r->'jPermission') v) IS DISTINCT FROM ARRAY['CT', 'TS', 'VC', 'WS'] OR NOT r ? 'jEnforced' THEN
    RAISE EXCEPTION 'FAIL T12 u11 %', r;
  END IF;
  r := pg_temp.one('et_pm_get_user_permission', jsonb_build_object('nMasterid', pg_temp.u(10), 'nCaseid', c2));
  IF (SELECT array_agg(v ORDER BY v) FROM jsonb_array_elements_text(r->'jPermission') v) IS DISTINCT FROM ARRAY['CT', 'TS', 'WS'] THEN
    RAISE EXCEPTION 'FAIL T12 u10 %', r;
  END IF;
  RAISE NOTICE 'PASS T12 et_pm_get_user_permission for holders of a global role: u11 c1 CT/TS/VC/WS, u10 c2 CT/TS/WS';
END $test$;

DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312'; pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c3 uuid := '20000000-0000-4000-8000-000000000003';
  c4 uuid := pg_temp.r('c4'); tc1 uuid := '30000000-0000-4000-8000-000000000011';
  u0 uuid := pg_temp.u(0); a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0));
  g1 uuid := pg_temp.r('g1'); g3 uuid := pg_temp.r('g3'); g4 uuid := pg_temp.r('g4'); cr3 uuid := pg_temp.r('cr3');
  r jsonb; c5 uuid; g4_rp bigint; g5 uuid;
BEGIN
  -- T13 rename: a global role (name trimmed; nUsers = distinct people holding it in any case); a name used by another
  --     global role or by an active case role of any case is refused; a case role cannot take a global role's name.
  r := pg_temp.ok('T13', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g3, 'cRole', '  Lead Paralegal '), 'Renamed');
  IF r IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Renamed', 'nRoleid', g3, 'nUsers', 0)
     OR (SELECT "cRole" FROM public."RoleMaster" WHERE "nRoleid" = g3) IS DISTINCT FROM 'Lead Paralegal' THEN
    RAISE EXCEPTION 'FAIL T13 rename %', r;
  END IF;
  r := pg_temp.ok('T13 held', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g1, 'cRole', 'Paralegal'), 'Renamed');
  IF (r->>'nUsers')::int IS DISTINCT FROM 7 THEN RAISE EXCEPTION 'FAIL T13 nUsers of Paralegal %', r; END IF;
  PERFORM pg_temp.refused('T13 global name', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g1, 'cRole', 'lead paralegal'), 'Name already used');
  PERFORM pg_temp.refused('T13 case role name', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g1, 'cRole', 'C3 CLERK'), 'Name already used');
  PERFORM pg_temp.refused('T13 case side', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c3, 'permission', 'E', 'nRoleid', cr3, 'cRole', 'Lead Paralegal'), 'Name already used');
  RAISE NOTICE 'PASS T13 rename "Senior Paralegal" -> "Lead Paralegal" (trimmed); Paralegal held by 7 people; clashes with a global or a case role name refused both ways';

  -- T14 remove: refused while ANY TeamRelation row of any case holds the role (an inactive membership too); a removed
  --     role is cRStatus 'D' (RoleMaster, GlobalRole, its template and its case rows are kept), is no longer valid,
  --     listed, assignable, seeded into a new case, copyable or changeable; its name is free again. Defaults: refused.
  r := pg_temp.refused('T14 held', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', g1), 'Role has users');
  IF (r->>'nUsers')::int IS DISTINCT FROM 7 THEN RAISE EXCEPTION 'FAIL T14 nUsers %', r; END IF;
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES (c4, NULL, pg_temp.u(18), g3, 'I');
  r := pg_temp.refused('T14 held by an inactive membership', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', g3), 'Role has users');
  IF (r->>'nUsers')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'FAIL T14 nUsers inactive %', r; END IF;
  PERFORM pg_temp.refused('T14 default', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', du), 'Default role cannot be changed');
  g4_rp := (SELECT count(*) FROM public."RolePermission" WHERE "nRoleid" = g4);
  r := pg_temp.ok('T14', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', g4), 'Removed');
  IF r IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Removed', 'nRoleid', g4, 'nUsers', 0)
     OR NOT EXISTS (SELECT 1 FROM public."RoleMaster" WHERE "nRoleid" = g4 AND "cRStatus" = 'D' AND "cRole" = 'Archivist')
     OR NOT EXISTS (SELECT 1 FROM public."GlobalRole" WHERE "nRoleid" = g4) OR pg_temp.tpl(g4) IS DISTINCT FROM ARRAY[3]
     OR (SELECT count(*) FROM public."PermissionDefault" WHERE "nRoleid" = g4) <> 16
     OR (SELECT count(*) FROM public."RolePermission" WHERE "nRoleid" = g4) <> g4_rp
     OR public.et_role_valid_for_case(g4, c1) OR pg_temp.row_of(pg_temp.call('et_rolelist', a || jsonb_build_object('nCaseid', c1)), g4) IS NOT NULL
     OR pg_temp.row_of(pg_temp.call('et_global_rolelist', a), g4) IS NOT NULL
     OR NOT EXISTS (SELECT 1 FROM public."GlobalRoleLog" WHERE "nRoleid" = g4 AND "cAction" = 'D' AND "nMasterid" = u0) THEN
    RAISE EXCEPTION 'FAIL T14 remove %', r;
  END IF;
  PERFORM pg_temp.refused('T14 assign removed', 'et_user_team_management', jsonb_build_object('nMasterid', u0, 'nCaseid', c1, 'nUserid', pg_temp.u(18), 'nTeamid', tc1, 'nRoleid', g4), 'Invalid role');
  PERFORM pg_temp.refused('T14 remove again', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', g4), 'Role not found');
  PERFORM pg_temp.refused('T14 rename removed', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g4, 'cRole', 'X'), 'Role not found');
  PERFORM pg_temp.refused('T14 copy removed', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'N', 'cRole', 'X', 'nCopyRoleid', g4), 'Copy source not found');
  PERFORM pg_temp.refused('T14 case copy removed', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c1, 'permission', 'N', 'cRole', 'X', 'nCopyRoleid', g4), 'Copy source not found');
  PERFORM pg_temp.refused('T14 template removed', 'et_global_role_template', a || jsonb_build_object('nRoleid', g4, 'jDenied', '[1]'::jsonb), 'Role not found');
  PERFORM pg_temp.refused('T14 preview removed', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g4), 'Role not found');
  PERFORM pg_temp.refused('T14 apply removed', 'et_global_role_apply', a || jsonb_build_object('nRoleid', g4) || pg_temp.tok0(), 'Role not found');
  r := pg_temp.ok('T14 new case', 'et_admin_insertupdate_case', jsonb_build_object('nMasterid', u0, 'permission', 'N', 'cCasename', 'c5 new', 'cCaseno', 'C5'), 'Case Created');
  c5 := (r->>'nCaseid')::uuid;
  IF pg_temp.rp(c5, g4) <> '{}' OR pg_temp.rp(c5, g1) IS DISTINCT FROM ARRAY[1, 2, 3] THEN RAISE EXCEPTION 'FAIL T14 c5 seeded the removed role: %', pg_temp.rp(c5, g4); END IF;
  r := pg_temp.ok('T14 name free', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'N', 'cRole', 'archivist', 'nCopyRoleid', pr), 'Created');
  g5 := (r->>'nRoleid')::uuid;
  INSERT INTO t_role VALUES ('g5', g5);
  RAISE NOTICE 'PASS T14 remove refused while held (7 people; an inactive membership counts); Archivist removed: cRStatus D, rows kept, not valid / listed / assignable / copyable / changeable / seeded into new c5; its name free again; defaults refused';
END $test$;

DO $test$
DECLARE
  c1 uuid := '20000000-0000-4000-8000-000000000001';
  gkey bigint := hashtextextended('et_global_roles', 0);
  ckey bigint := hashtextextended('et_case_rolebuilder:' || '20000000-0000-4000-8000-000000000001', 0);
BEGIN
  -- T15 (locks, part 1) a case seed holds the global key SHARED and the case key exclusively.
  IF pg_temp.holds(gkey, 'ShareLock') OR pg_temp.holds(ckey, 'ExclusiveLock') THEN RAISE EXCEPTION 'FAIL T15 setup: a lock is already held'; END IF;
  PERFORM public.et_case_seed_default_roles(c1);
  IF NOT pg_temp.holds(gkey, 'ShareLock') OR NOT pg_temp.holds(ckey, 'ExclusiveLock') OR pg_temp.holds(gkey, 'ExclusiveLock') THEN
    RAISE EXCEPTION 'FAIL T15 et_case_seed_default_roles locks';
  END IF;
  RAISE NOTICE 'PASS T15a et_case_seed_default_roles holds the global key % shared and the case key % exclusive', gkey, ckey;
END $test$;
DO $test$
DECLARE
  c2 uuid := '20000000-0000-4000-8000-000000000002';
  gkey bigint := hashtextextended('et_global_roles', 0);
  ckey bigint := hashtextextended('et_case_rolebuilder:' || '20000000-0000-4000-8000-000000000002', 0);
BEGIN
  -- T15b et_case_rolebuilder (a case role change) also holds the global key shared, then the case key.
  PERFORM pg_temp.ok('T15b', 'et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c2, 'permission', 'N', 'cRole', 'C2 Clerk', 'nCopyRoleid', 'acbac68b-0921-457d-8a6a-543197cfa312'), 'Created');
  IF NOT pg_temp.holds(gkey, 'ShareLock') OR NOT pg_temp.holds(ckey, 'ExclusiveLock') THEN RAISE EXCEPTION 'FAIL T15b et_case_rolebuilder locks'; END IF;
  RAISE NOTICE 'PASS T15b et_case_rolebuilder holds the global key shared and the case key exclusive';
END $test$;
-- T15c every global change holds the global key exclusively (so no case seed or case role change runs during it). One
--      call per transaction (each DO block is one), so each function is shown to take the key itself; the preview
--      before the apply takes no lock (checked first).
DO $test$
DECLARE gkey bigint := hashtextextended('et_global_roles', 0); a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0)); pv jsonb;
BEGIN
  pv := pg_temp.ok('T15c preview', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', pg_temp.r('g2')), 'Preview');
  IF pg_temp.holds(gkey, 'ExclusiveLock') OR pg_temp.holds(gkey, 'ShareLock') THEN RAISE EXCEPTION 'FAIL T15c the preview takes the global key'; END IF;
  PERFORM pg_temp.ok('T15c apply', 'et_global_role_apply', a || pg_temp.tok(pv), 'Applied');
  IF NOT pg_temp.holds(gkey, 'ExclusiveLock') THEN RAISE EXCEPTION 'FAIL T15c et_global_role_apply does not take the global key exclusively'; END IF;
  RAISE NOTICE 'PASS T15c et_global_role_apply holds the global key exclusive (its preview takes none)';
END $test$;
DO $test$
DECLARE gkey bigint := hashtextextended('et_global_roles', 0);
BEGIN
  PERFORM pg_temp.ok('T15c template', 'et_global_role_template', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', pg_temp.r('g2'), 'jDenied', '[1, 2]'::jsonb), 'Updated');
  IF NOT pg_temp.holds(gkey, 'ExclusiveLock') THEN RAISE EXCEPTION 'FAIL T15c et_global_role_template does not take the global key exclusively'; END IF;
  RAISE NOTICE 'PASS T15c et_global_role_template holds the global key exclusive';
END $test$;
DO $test$
DECLARE gkey bigint := hashtextextended('et_global_roles', 0);
BEGIN
  PERFORM pg_temp.ok('T15c rolebuilder', 'et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'E', 'nRoleid', pg_temp.r('g2'), 'cRole', 'Trainee'), 'Renamed');
  IF NOT pg_temp.holds(gkey, 'ExclusiveLock') THEN RAISE EXCEPTION 'FAIL T15c et_global_rolebuilder does not take the global key exclusively'; END IF;
  RAISE NOTICE 'PASS T15c et_global_rolebuilder holds the global key exclusive';
END $test$;

DO $test$
DECLARE c2 uuid := '20000000-0000-4000-8000-000000000002'; r jsonb;
BEGIN
  -- T16 a user reset (A's et_pm_reset_permission user branch) of a holder of a global role gives the role's denials in
  --     the case (et_role_denials).
  UPDATE public."UserPermission" SET "nPMid" = 9 WHERE "nCaseid" = c2 AND "nUserid" = pg_temp.u(10) AND "nPMid" = 1;
  r := pg_temp.call('et_pm_reset_permission', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c2, 'nUserid', pg_temp.u(10)));
  IF r IS DISTINCT FROM '[{"msg": 1, "value": "Updated"}]'::jsonb OR pg_temp.up_all(c2, pg_temp.u(10)) IS DISTINCT FROM ARRAY[1, 2, 3] THEN
    RAISE EXCEPTION 'FAIL T16 %, %', r, pg_temp.up_all(c2, pg_temp.u(10));
  END IF;
  RAISE NOTICE 'PASS T16 user reset of a Paralegal holder in c2: 1,2,3';
END $test$;

DO $test$
DECLARE c4 uuid := pg_temp.r('c4'); x record; r jsonb; n int := 0; bad text;
BEGIN
  -- T17 the CaseRoleSeed mark keeps a case seeded once a Case Admin has allowed everything for every default role there
  --     (B's et_pm_update_modules, one module at a time): the case has no RolePermission row of a default role left, so
  --     A's rule alone would call it never-seeded and read the templates again. With the mark it stays seeded: every
  --     default role denies nothing in c4, and a later seed call inserts nothing.
  FOR x IN SELECT DISTINCT rp."nRoleid", rp."nPMid" FROM public."RolePermission" rp JOIN public."RoleMaster" m ON m."nRoleid" = rp."nRoleid"
            WHERE rp."nCaseid" = c4 AND m."nSrno" IS NOT NULL ORDER BY 1, 2 LOOP
    r := pg_temp.call('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c4, 'nRoleid', x."nRoleid", 'nPMid', x."nPMid", 'bValue', true));
    IF r IS DISTINCT FROM '[{"msg": 1, "value": "Updated"}]'::jsonb THEN RAISE EXCEPTION 'FAIL T17 allow %: %', x, r; END IF;
    n := n + 1;
  END LOOP;
  PERFORM public.et_case_seed_default_roles(c4);
  SELECT string_agg(m."cRole" || ' ' || pg_temp.denials(c4, m."nRoleid")::text || ' rows ' || pg_temp.rp(c4, m."nRoleid")::text, '; ')
    INTO bad FROM public."RoleMaster" m
   WHERE m."nSrno" IS NOT NULL AND (pg_temp.denials(c4, m."nRoleid") <> '{}' OR pg_temp.rp(c4, m."nRoleid") <> '{}');
  IF n < 5 OR bad IS NOT NULL OR NOT public.et_case_seeded(c4) THEN
    RAISE EXCEPTION 'FAIL T17 % toggles; still denied in c4: %; seeded %', n, bad, public.et_case_seeded(c4);
  END IF;
  RAISE NOTICE 'PASS T17 c4 with every default role allowed everything (% toggles) stays seeded (the mark): no denial, no re-seed', n;
END $test$;

-- T18 "apply to all cases", a template change and a global create never leave a case they write to "unseeded": each
--     marks the case in CaseRoleSeed first, so no other role's setting there falls back to the templates. Three fixture
--     cases (scratch rows), as cases seeded before this migration would be: seeded by A's rule only, not marked, with
--     every active global role's rows = its template:
--       c7: every default role's template rows. A template change (Presenter -> no denial) must mark it.
--       c6: only Presenter's rows 8, 15 (a Case Admin had allowed everything for the other default roles). "Apply to
--           all cases" for Presenter removes c6's last default-role rows: with the mark c6 stays seeded and every other
--           role's setting there stays exactly as it was (compared by hash).
--       c8: only Case Admin's rows 5, 15. Presenter does not differ there, so the apply leaves it alone (not marked);
--           a global create must mark it.
DO $test$
DECLARE
  ca uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac'; pr uuid := 'dd234aaf-82bb-475c-a5e4-777f6a347039';
  c6 uuid := '20000000-0000-4000-8000-000000000006'; c7 uuid := '20000000-0000-4000-8000-000000000007';
  c8 uuid := '20000000-0000-4000-8000-000000000008';
  a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0)); pv jsonb; ap jsonb; r jsonb; others text; g6 uuid;
BEGIN
  INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (c7, 'c7 seeded by A''s rule, not marked', 'C7');
  INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
  SELECT pd."nPMid", 'R', c7, pd."nRoleid", now()
    FROM public."PermissionDefault" pd JOIN public."RoleMaster" m ON m."nRoleid" = pd."nRoleid"
   WHERE pd."bStatus" = false
     AND (m."nSrno" IS NOT NULL OR (m."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = m."nRoleid")));
  IF NOT public.et_case_seeded(c7) OR EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c7) THEN RAISE EXCEPTION 'FAIL T18 setup c7'; END IF;
  r := pg_temp.ok('T18 template', 'et_global_role_template', a || jsonb_build_object('nRoleid', pr, 'jDenied', '[]'::jsonb), 'Updated');
  IF NOT EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c7)
     OR EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE NOT EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c."nCaseid")) THEN
    RAISE EXCEPTION 'FAIL T18 the template change did not mark every case (c7 marked: %)', EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c7);
  END IF;

  INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (c6, 'c6 seeded by Presenter rows only', 'C6'), (c8, 'c8 seeded by Case Admin rows only', 'C8');
  INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
  SELECT x.m, 'R', x.c, x.r, now() FROM (VALUES (8, c6, pr), (15, c6, pr), (5, c8, ca), (15, c8, ca)) x(m, c, r)
  UNION ALL
  SELECT pd."nPMid", 'R', c.id, pd."nRoleid", now()
    FROM public."PermissionDefault" pd JOIN public."GlobalRole" g ON g."nRoleid" = pd."nRoleid" JOIN public."RoleMaster" m ON m."nRoleid" = g."nRoleid"
   CROSS JOIN (VALUES (c6), (c8)) c(id)
   WHERE pd."bStatus" = false AND m."cRStatus" = 'A';
  IF NOT public.et_case_seeded(c6) OR NOT public.et_case_seeded(c8) OR EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" IN (c6, c8))
     OR pg_temp.denials(c6, ca) <> '{}' THEN
    RAISE EXCEPTION 'FAIL T18 setup c6 / c8';
  END IF;
  SELECT md5(string_agg(m."nRoleid"::text || ':' || pg_temp.denials(c6, m."nRoleid")::text, ';' ORDER BY m."nRoleid")) INTO others
    FROM public."RoleMaster" m WHERE m."nRoleid" <> pr;
  pv := pg_temp.ok('T18 preview', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', pr), 'Preview');
  IF (pv->>'nCases')::int <> 6 OR (pv->>'nPeople')::int <> 0 OR (pv->>'nPeopleDisabled')::int <> 0 OR (pv->>'nSkipped')::int <> 0 OR pv->'jDenied' <> '[]' THEN
    RAISE EXCEPTION 'FAIL T18 preview % (expected 6 cases: c1, c2, c3, c5, c6, c7)', pv;
  END IF;
  ap := pg_temp.ok('T18 apply', 'et_global_role_apply', a || pg_temp.tok(pv), 'Applied');
  IF NOT EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c6) OR NOT public.et_case_seeded(c6) OR pg_temp.rp(c6, pr) <> '{}'
     OR EXISTS (SELECT 1 FROM public."RolePermission" rp JOIN public."RoleMaster" m ON m."nRoleid" = rp."nRoleid" WHERE rp."nCaseid" = c6 AND m."nSrno" IS NOT NULL) THEN
    RAISE EXCEPTION 'FAIL T18 c6 after the apply: marked %, seeded %, Presenter rows %', EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c6),
      public.et_case_seeded(c6), pg_temp.rp(c6, pr);
  END IF;
  IF (SELECT md5(string_agg(m."nRoleid"::text || ':' || pg_temp.denials(c6, m."nRoleid")::text, ';' ORDER BY m."nRoleid")) FROM public."RoleMaster" m WHERE m."nRoleid" <> pr) <> others THEN
    RAISE EXCEPTION 'FAIL T18 another role''s setting in c6 changed (Case Admin now %)', pg_temp.denials(c6, ca);
  END IF;
  IF EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c8) OR pg_temp.rp(c8, ca) IS DISTINCT FROM ARRAY[5, 15] THEN
    RAISE EXCEPTION 'FAIL T18 the apply marked or changed c8, which it does not change';
  END IF;
  r := pg_temp.ok('T18 create', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'N', 'cRole', 'Reviewer', 'nCopyRoleid', ca, 'jDenied', '[7]'::jsonb), 'Created');
  g6 := (r->>'nRoleid')::uuid;
  IF NOT EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = c8) OR pg_temp.rp(c8, g6) IS DISTINCT FROM ARRAY[7] THEN
    RAISE EXCEPTION 'FAIL T18 the create did not mark c8 (rows %)', pg_temp.rp(c8, g6);
  END IF;
  INSERT INTO t_role VALUES ('c6', c6), ('c7', c7), ('c8', c8), ('g6', g6);
  RAISE NOTICE 'PASS T18 every write marks first: the template change marked c7, the apply for Presenter marked c6 (its last default-role rows gone, every other role''s setting there unchanged), the create marked c8; the apply left c8 alone';
END $test$;

-- T20 the apply is checked against its preview under the global key. Given back the preview's nVersion and counts it
--     refuses with msg -1 'Changed since preview' (with the fresh nVersion, jDenied and counts; nothing written) when
--     the role's template changed in between (the version moves), the role was renamed in between (only the version
--     moves) or a case was edited in between (the counts move),
--     and applies when they still match (nVersion also as a string: node-postgres returns a bigint as one). Missing or
--     malformed fields: 'Invalid request'. Trainee (template 1, 2) matches its template in all 8 cases at the start.
DO $test$
DECLARE
  c1 uuid := '20000000-0000-4000-8000-000000000001'; c3 uuid := '20000000-0000-4000-8000-000000000003';
  a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0)); g2 uuid := pg_temp.r('g2'); pv jsonb; r jsonb; ap jsonb;
BEGIN
  pv := pg_temp.ok('T20 preview 1', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g2), 'Preview');
  IF (pv->>'nCases')::int <> 0 OR (SELECT count(*) FROM public."CaseMaster") <> 8 THEN RAISE EXCEPTION 'FAIL T20 setup %', pv; END IF;
  PERFORM pg_temp.ok('T20 template', 'et_global_role_template', a || jsonb_build_object('nRoleid', g2, 'jDenied', '[1, 2, 3]'::jsonb), 'Updated');
  r := pg_temp.refused('T20 template changed', 'et_global_role_apply', a || pg_temp.tok(pv), 'Changed since preview');
  IF r IS DISTINCT FROM jsonb_build_object('msg', -1, 'value', 'Changed since preview', 'nRoleid', g2, 'nCases', 8, 'nPeople', 1, 'nPeopleDisabled', 0,
                                          'nSkipped', 0, 'nVersion', pg_temp.ver(g2), 'jDenied', '[1, 2, 3]'::jsonb)
     OR pg_temp.ver(g2) <= (pv->>'nVersion')::bigint THEN
    RAISE EXCEPTION 'FAIL T20 template changed: % (preview was %)', r, pv;
  END IF;
  pv := pg_temp.ok('T20 preview 2', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g2), 'Preview');
  r := pg_temp.call('et_pm_update_modules', a || jsonb_build_object('nCaseid', c1, 'nRoleid', g2, 'nPMid', 3, 'bValue', false));
  IF r IS DISTINCT FROM '[{"msg": 1, "value": "Updated"}]'::jsonb OR pg_temp.rp(c1, g2) IS DISTINCT FROM ARRAY[1, 2, 3] THEN RAISE EXCEPTION 'FAIL T20 case edit %', r; END IF;
  r := pg_temp.refused('T20 case edited', 'et_global_role_apply', a || pg_temp.tok(pv), 'Changed since preview');
  IF (r->>'nCases')::int IS DISTINCT FROM 7 OR (pv->>'nCases')::int IS DISTINCT FROM 8 OR r->'nVersion' IS DISTINCT FROM pv->'nVersion' THEN
    RAISE EXCEPTION 'FAIL T20 case edited: % (preview was %)', r, pv;
  END IF;
  PERFORM pg_temp.refused('T20 one count off', 'et_global_role_apply', a || pg_temp.tok(r) || '{"nPeople": 5}', 'Changed since preview');
  PERFORM pg_temp.refused('T20 no version', 'et_global_role_apply', a || pg_temp.tok(r) - 'nVersion', 'Invalid request');
  PERFORM pg_temp.refused('T20 text version', 'et_global_role_apply', a || pg_temp.tok(r) || '{"nVersion": "abc"}', 'Invalid request');
  PERFORM pg_temp.refused('T20 fraction version', 'et_global_role_apply', a || pg_temp.tok(r) || '{"nVersion": 1.5}', 'Invalid request');
  PERFORM pg_temp.refused('T20 no nCases', 'et_global_role_apply', a || pg_temp.tok(r) - 'nCases', 'Invalid request');
  PERFORM pg_temp.refused('T20 null nPeople', 'et_global_role_apply', a || pg_temp.tok(r) || '{"nPeople": null}', 'Invalid request');
  PERFORM pg_temp.refused('T20 text nPeopleDisabled', 'et_global_role_apply', a || pg_temp.tok(r) || '{"nPeopleDisabled": "x"}', 'Invalid request');
  PERFORM pg_temp.refused('T20 huge nCases', 'et_global_role_apply', a || pg_temp.tok(r) || '{"nCases": 99999999999}', 'Invalid request');
  PERFORM pg_temp.refused('T20 no preview fields', 'et_global_role_apply', a || jsonb_build_object('nRoleid', g2), 'Invalid request');
  pv := pg_temp.ok('T20 preview 3', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g2), 'Preview');
  -- A change that moves the version only (a rename: every count stays) is refused too.
  PERFORM pg_temp.ok('T20 rename', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g2, 'cRole', 'Trainee T20'), 'Renamed');
  r := pg_temp.refused('T20 renamed in between', 'et_global_role_apply', a || pg_temp.tok(pv), 'Changed since preview');
  IF r - 'msg' - 'value' - 'nVersion' IS DISTINCT FROM pv - 'msg' - 'value' - 'nVersion' OR (r->>'nVersion')::bigint <= (pv->>'nVersion')::bigint THEN
    RAISE EXCEPTION 'FAIL T20 renamed in between: % (preview was %)', r, pv;
  END IF;
  PERFORM pg_temp.ok('T20 rename back', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g2, 'cRole', 'Trainee'), 'Renamed');
  pv := pg_temp.ok('T20 preview 4', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g2), 'Preview');
  ap := pg_temp.ok('T20 apply', 'et_global_role_apply', a || pg_temp.tok(pv) || jsonb_build_object('nVersion', pv->>'nVersion'), 'Applied');
  IF ap - 'value' - 'nVersion' IS DISTINCT FROM pv - 'value' - 'nVersion' OR (ap->>'nCases')::int <> 7 OR (ap->>'nPeople')::int <> 1
     OR pg_temp.rp(c3, g2) IS DISTINCT FROM ARRAY[1, 2, 3] OR pg_temp.up_all(c3, pg_temp.u(12)) IS DISTINCT FROM ARRAY[1, 2, 3] THEN
    RAISE EXCEPTION 'FAIL T20 matching apply % (preview %), c3 %, u12 %', ap, pv, pg_temp.rp(c3, g2), pg_temp.up_all(c3, pg_temp.u(12));
  END IF;
  RAISE NOTICE 'PASS T20 apply checked against its preview: template changed in between -> Changed since preview (fresh version, 8 cases); case edited in between -> refused (8 -> 7 cases); a count off -> refused; renamed in between (version only) -> refused; 8 malformed / missing fields -> Invalid request; matching (nVersion as a string) -> Applied, 7 cases, 1 person';
END $test$;

-- T21 the apply changes a holder's UserPermission only when every active membership of that person in the case holds
--     this role. Someone who also holds another role there actively (u19: Lead Paralegal and Default User in c4) keeps
--     their UserPermission (the other role shapes it too) and is counted in nSkipped; an INACTIVE membership of another
--     role does not skip (u20 also has one, for Default User, and is changed). A Case Admin denies Upload (7) to
--     Lead Paralegal in c4 (B's et_pm_update_modules adds 7 to every holder: u18 (inactive membership), u19, u20); the
--     apply (template 5, 8, 15) allows it again: u20 and u18 lose 7, u19 keeps it. Preview: 1 case, nPeople 1 (u20; u18's
--     membership is inactive), nSkipped 1 (u19).
-- T19 the apply's log row is an undo trail: per case aDeny, aAllow, aUsers (whose UserPermission it changed), aSkipped
--     and the UserPermission rows it removed (jRemoved: each deleted row whole, every column) and added (jAdded: each
--     inserted row whole). Undoing c4 from the log alone (in a subtransaction that is rolled back afterwards) gives back
--     c4's RolePermission modules per role and every UserPermission row of c4 exactly (ids, dates and cType too) as
--     they were before the apply.
DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  c4 uuid := pg_temp.r('c4'); g3 uuid := pg_temp.r('g3'); u18 uuid := pg_temp.u(18); u19 uuid := pg_temp.u(19); u20 uuid := pg_temp.u(20);
  a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0)); pv jsonb; ap jsonb; r jsonb; lg jsonb; e jsonb;
  u19_rows text; rp_pre text[]; up_pre text; rp_undo text[]; up_undo text; rm_pre jsonb;
BEGIN
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES
    (c4, NULL, u19, g3, 'A'), (c4, NULL, u19, du, 'A'), (c4, NULL, u20, g3, 'A'), (c4, NULL, u20, du, 'I');
  INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
  SELECT m, 'R', c4, x.u, now() FROM (VALUES (u18), (u19), (u20)) x(u) CROSS JOIN unnest(ARRAY[5, 8, 15]) m
  UNION ALL SELECT 16, 'U', c4, u19, now();
  r := pg_temp.call('et_pm_update_modules', a || jsonb_build_object('nCaseid', c4, 'nRoleid', g3, 'nPMid', 7, 'bValue', false));
  IF r IS DISTINCT FROM '[{"msg": 1, "value": "Updated"}]'::jsonb OR pg_temp.rp(c4, g3) IS DISTINCT FROM ARRAY[5, 7, 8, 15]
     OR pg_temp.up_all(c4, u18) IS DISTINCT FROM ARRAY[5, 7, 8, 15] OR pg_temp.up_all(c4, u19) IS DISTINCT FROM ARRAY[5, 7, 8, 15, 16]
     OR pg_temp.up_all(c4, u20) IS DISTINCT FROM ARRAY[5, 7, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T21 setup: %, rows %, u18 %, u19 %', r, pg_temp.rp(c4, g3), pg_temp.up_all(c4, u18), pg_temp.up_all(c4, u19);
  END IF;
  u19_rows := pg_temp.up_rows(c4, u19);
  SELECT array_agg(x ORDER BY x) INTO rp_pre FROM (SELECT rp."nRoleid"::text || ':' || rp."nPMid" AS x FROM public."RolePermission" rp WHERE rp."nCaseid" = c4) s;
  up_pre := pg_temp.tmd5('UserPermission', format('"nCaseid" = %L', c4));
  SELECT jsonb_agg(to_jsonb(up) ORDER BY up."nUserid", up."nPMid") INTO rm_pre
    FROM public."UserPermission" up WHERE up."nCaseid" = c4 AND up."nPMid" = 7 AND up."nUserid" IN (u18, u20);
  pv := pg_temp.ok('T21 preview', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g3), 'Preview');
  IF (pv->>'nCases')::int IS DISTINCT FROM 1 OR (pv->>'nPeople')::int IS DISTINCT FROM 1 OR (pv->>'nPeopleDisabled')::int IS DISTINCT FROM 0
     OR (pv->>'nSkipped')::int IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'FAIL T21 preview %', pv;
  END IF;
  ap := pg_temp.ok('T21 apply', 'et_global_role_apply', a || pg_temp.tok(pv), 'Applied');
  IF ap - 'value' - 'nVersion' IS DISTINCT FROM pv - 'value' - 'nVersion' THEN RAISE EXCEPTION 'FAIL T21 apply % (preview %)', ap, pv; END IF;
  IF pg_temp.rp(c4, g3) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.up_rows(c4, u19) <> u19_rows
     OR pg_temp.up_all(c4, u20) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.up_all(c4, u18) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T21 after the apply: Lead Paralegal %, u18 %, u19 % (rows kept: %), u20 %', pg_temp.rp(c4, g3), pg_temp.up_all(c4, u18),
      pg_temp.up_all(c4, u19), pg_temp.up_rows(c4, u19) = u19_rows, pg_temp.up_all(c4, u20);
  END IF;
  RAISE NOTICE 'PASS T21 apply for Lead Paralegal in c4: u20 (an inactive Default User membership does not skip) and u18 lose Upload, u19 (also Default User there, active) untouched and counted in nSkipped; preview = apply = 1 case / 1 person / 1 skipped';

  SELECT l."jDetail" INTO lg FROM public."GlobalRoleLog" l WHERE l."nLogid" = (ap->>'nVersion')::bigint AND l."cAction" = 'A' AND l."nRoleid" = g3;
  IF lg IS NULL OR jsonb_array_length(lg->'jCases') IS DISTINCT FROM 1 OR (lg->>'nSkipped')::int IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'FAIL T19 log %', lg; END IF;
  e := lg->'jCases'->0;
  IF e IS DISTINCT FROM jsonb_build_object('nCaseid', c4, 'aDeny', '[]'::jsonb, 'aAllow', '[7]'::jsonb,
                                          'aUsers', to_jsonb(ARRAY(SELECT x FROM unnest(ARRAY[u18, u20]) x ORDER BY x)), 'aSkipped', jsonb_build_array(u19),
                                          'jRemoved', rm_pre, 'jAdded', '[]'::jsonb)
     OR jsonb_array_length(rm_pre) IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'FAIL T19 log entry % (removed rows before the apply: %)', e, rm_pre;
  END IF;
  BEGIN
    DELETE FROM public."RolePermission" rp
     WHERE rp."nCaseid" = c4 AND rp."nRoleid" = g3 AND rp."nPMid" IN (SELECT (v #>> '{}')::int FROM jsonb_array_elements(e->'aDeny') v);
    INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
      SELECT (v #>> '{}')::int, 'R', c4, g3, now() FROM jsonb_array_elements(e->'aAllow') v;
    DELETE FROM public."UserPermission" up WHERE up."nUPid" IN (SELECT (x->>'nUPid')::uuid FROM jsonb_array_elements(e->'jAdded') x);
    INSERT INTO public."UserPermission" SELECT * FROM jsonb_populate_recordset(NULL::public."UserPermission", e->'jRemoved');
    SELECT array_agg(x ORDER BY x) INTO rp_undo FROM (SELECT rp."nRoleid"::text || ':' || rp."nPMid" AS x FROM public."RolePermission" rp WHERE rp."nCaseid" = c4) s;
    up_undo := pg_temp.tmd5('UserPermission', format('"nCaseid" = %L', c4));
    RAISE EXCEPTION USING ERRCODE = 'T1901', MESSAGE = 'T19 undo rolled back';
  EXCEPTION WHEN SQLSTATE 'T1901' THEN NULL;
  END;
  IF rp_undo IS DISTINCT FROM rp_pre OR up_undo IS DISTINCT FROM up_pre THEN
    RAISE EXCEPTION 'FAIL T19 undo from the log: RolePermission % (before %), UserPermission % (before %)', rp_undo, rp_pre, up_undo, up_pre;
  END IF;
  IF pg_temp.rp(c4, g3) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.up_all(c4, u20) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    RAISE EXCEPTION 'FAIL T19 the undo check was not rolled back';
  END IF;
  RAISE NOTICE 'PASS T19 the apply log for c4 (aAllow [7], aUsers u18/u20, aSkipped u19, jRemoved = the 2 deleted UserPermission rows, every column; jAdded none) undoes c4: % RolePermission modules back, every UserPermission row of c4 back exactly (ids, dates, cType)',
    cardinality(rp_pre);
END $test$;

-- T22 rows of cases that no longer exist (no CaseMaster row; scratch rows here) do not count: a membership of a deleted
--     case does not hold a global role (rename counts nobody, remove is allowed), and a case role of a deleted case does
--     not take its name.
DO $test$
DECLARE
  du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  gone uuid := '20000000-0000-4000-8000-000000000099'; ghost uuid := '40000000-0000-4000-8000-000000000001';
  a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0)); g5 uuid := pg_temp.r('g5'); r jsonb;
BEGIN
  INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES (gone, NULL, pg_temp.u(18), g5, 'A');
  INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES (ghost, 'Ghost Role', 'A', NULL);
  INSERT INTO public."CaseRole" ("nRoleid", "nCaseid", "nBaseRoleid", "nCreateid") VALUES (ghost, gone, du, pg_temp.u(0));
  r := pg_temp.ok('T22 rename', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'E', 'nRoleid', g5, 'cRole', 'Archivist'), 'Renamed');
  IF (r->>'nUsers')::int IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FAIL T22 rename counted the membership of a deleted case: %', r; END IF;
  r := pg_temp.ok('T22 remove', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'D', 'nRoleid', g5), 'Removed');
  IF (r->>'nUsers')::int IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FAIL T22 remove %', r; END IF;
  PERFORM pg_temp.ok('T22 ghost name', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'N', 'cRole', 'ghost role', 'nCopyRoleid', du), 'Created');
  RAISE NOTICE 'PASS T22 a membership of a deleted case: rename counts 0, remove allowed; the name of a case role of a deleted case is free for a global role';
END $test$;

-- T23 bounded waits on the global key. While another session holds it (a long global change: here a second session on
--     this scratch database, through dblink), every function that needs it gives up after about two seconds instead of
--     waiting: et_case_rolebuilder, a new case (et_admin_insertupdate_case) and A's role reset answer { msg -1, value
--     'Roles are being updated, try again' } and write nothing; B's et_pm_update_modules, which cannot answer for
--     itself, fails with that message and SQLSTATE 55P03 (lock_not_available) and writes nothing; the global apply,
--     template and create answer the same refusal. The preview takes no lock and still answers. Once the other session
--     ends, a case role change works at once. lock_timeout 10s only so that a blocking wait (a fault) fails the test
--     instead of hanging it.
CREATE EXTENSION IF NOT EXISTS dblink;
DO $test$
DECLARE
  c2 uuid := '20000000-0000-4000-8000-000000000002'; du uuid := 'acbac68b-0921-457d-8a6a-543197cfa312';
  a jsonb := jsonb_build_object('nMasterid', pg_temp.u(0)); g2 uuid := pg_temp.r('g2');
  busy text := 'Roles are being updated, try again'; t0 timestamptz; secs numeric; pv jsonb; before text;
BEGIN
  PERFORM set_config('lock_timeout', '10s', true);
  PERFORM dblink_connect('t23', format('host=127.0.0.1 port=25433 dbname=%s user=postgres', current_database()));
  PERFORM dblink_exec('t23', 'BEGIN');
  PERFORM * FROM dblink('t23', 'SELECT 1 FROM (SELECT pg_advisory_xact_lock(hashtextextended(''et_global_roles'', 0))) s') AS t(x int);
  t0 := clock_timestamp();
  PERFORM pg_temp.refused('T23 case role', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c2, 'permission', 'N', 'cRole', 'T23 Clerk', 'nCopyRoleid', du), busy);
  secs := extract(epoch FROM clock_timestamp() - t0);
  IF secs < 1.5 OR secs > 6 THEN RAISE EXCEPTION 'FAIL T23 gave up after % s (expected about 2)', secs; END IF;
  PERFORM pg_temp.refused('T23 new case', 'et_admin_insertupdate_case', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'N', 'cCasename', 'c9 busy', 'cCaseno', 'C9'), busy);
  PERFORM pg_temp.refused('T23 role reset', 'et_pm_reset_permission', a || jsonb_build_object('nCaseid', c2, 'nRoleid', du), busy);
  before := pg_temp.snap();
  BEGIN
    PERFORM pg_temp.call('et_pm_update_modules', a || jsonb_build_object('nCaseid', c2, 'nRoleid', du, 'nPMid', 7, 'bValue', false));
    RAISE EXCEPTION 'FAIL T23 et_pm_update_modules did not give up';
  EXCEPTION WHEN lock_not_available THEN
    IF SQLERRM IS DISTINCT FROM busy THEN RAISE EXCEPTION 'FAIL T23 et_pm_update_modules failed with %', SQLERRM; END IF;
  END;
  IF pg_temp.snap() <> before THEN RAISE EXCEPTION 'FAIL T23 et_pm_update_modules wrote a row'; END IF;
  pv := pg_temp.ok('T23 preview', 'et_global_role_apply_preview', a || jsonb_build_object('nRoleid', g2), 'Preview');
  PERFORM pg_temp.refused('T23 apply', 'et_global_role_apply', a || pg_temp.tok(pv), busy);
  PERFORM pg_temp.refused('T23 template', 'et_global_role_template', a || jsonb_build_object('nRoleid', g2, 'jDenied', '[1]'::jsonb), busy);
  PERFORM pg_temp.refused('T23 create', 'et_global_rolebuilder', a || jsonb_build_object('permission', 'N', 'cRole', 'T23 Role', 'nCopyRoleid', du), busy);
  PERFORM dblink_exec('t23', 'ROLLBACK');
  PERFORM dblink_disconnect('t23');
  t0 := clock_timestamp();
  PERFORM pg_temp.ok('T23 free again', 'et_case_rolebuilder', a || jsonb_build_object('nCaseid', c2, 'permission', 'N', 'cRole', 'T23 Clerk', 'nCopyRoleid', du), 'Created');
  secs := extract(epoch FROM clock_timestamp() - t0);
  IF secs > 1 THEN RAISE EXCEPTION 'FAIL T23 the case role change waited % s after the other session ended', secs; END IF;
  RAISE NOTICE 'PASS T23 while another session holds the global key: case role change, new case, role reset, apply, template, create give up after about 2 s with "%" and write nothing; et_pm_update_modules fails with 55P03; the preview still answers; free again at once afterwards', busy;
END $test$;

-- U1 the up script loaded a second time changes no row and no body.
CREATE TEMP TABLE t_mid AS SELECT pg_temp.snap() AS s, pg_temp.snap(false) AS core;
CREATE TEMP TABLE t_d_bodies AS SELECT s.k, s.sig, pg_temp.src(s.sig) AS src, pg_temp.h(s.sig) AS h FROM t_sigs s;
\ir 2026-12-04d_global_roles.up.sql
DO $$ BEGIN
  IF pg_temp.snap() <> (SELECT s FROM t_mid) THEN RAISE EXCEPTION 'FAIL U1 a second load changed a row'; END IF;
  IF EXISTS (SELECT 1 FROM t_d_bodies b WHERE b.src IS DISTINCT FROM pg_temp.src(b.sig)) THEN RAISE EXCEPTION 'FAIL U1 a second load changed a body'; END IF;
  RAISE NOTICE 'PASS U1 the up script loaded twice: no row and no body changed';
END $$;

-- AB the rollbacks of A and B while this migration is applied: both must refuse (their drift guards see this script's
--    bodies of et_rolelist / et_pm_rolepermission / et_pm_reset_permission and et_admin_insertupdate_case) and change
--    nothing. This script's own rollback must run first (release order).
CALL pg_temp.mark('ABa');
\echo 'AB: loading the rollbacks of A and B while this migration is applied. Each must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04_case_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('ABa', 'A''s rollback while D is applied: refused, nothing changed');
CALL pg_temp.mark('ABb');
\set ON_ERROR_STOP off
\ir 2026-12-04b_role_team_independent.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('ABb', 'B''s rollback while D is applied: refused, nothing changed');
\echo 'AB: end of the expected ERROR lines.'

-- G3 this rollback over a body this script did not write (one of the nine replaced functions, or one of the new ones,
--    changed after the migration). It must refuse and change nothing, also with the confirmation set: every body kept
--    (the changed one too), the tables and every row kept.
SELECT set_config('etabella.drop_global_roles', 'yes', false) AS drop_global_roles;
\echo 'G3: loading the rollback over one changed function at a time. Each load must be refused: the ERROR lines below are expected.'
CALL pg_temp.mark('G3a', 'public.et_rolelist(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3a', 'rollback over a changed et_rolelist: refused, every body, table and row kept');
CALL pg_temp.mark('G3b', 'public.et_pm_rolepermission(json, refcursor, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3b', 'rollback over a changed et_pm_rolepermission: refused, nothing changed');
CALL pg_temp.mark('G3c', 'public.et_pm_reset_permission(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3c', 'rollback over a changed et_pm_reset_permission: refused, nothing changed');
CALL pg_temp.mark('G3d', 'public.et_role_valid_for_case(uuid, uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3d', 'rollback over a changed et_role_valid_for_case: refused, nothing changed');
CALL pg_temp.mark('G3e', 'public.et_role_base(uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3e', 'rollback over a changed et_role_base: refused, nothing changed');
CALL pg_temp.mark('G3f', 'public.et_role_denials(uuid, uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3f', 'rollback over a changed et_role_denials: refused, nothing changed');
CALL pg_temp.mark('G3g', 'public.et_case_seed_default_roles(uuid)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3g', 'rollback over a changed et_case_seed_default_roles: refused, nothing changed');
CALL pg_temp.mark('G3h', 'public.et_case_rolebuilder(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3h', 'rollback over a changed et_case_rolebuilder: refused, nothing changed');
CALL pg_temp.mark('G3i', 'public.et_admin_insertupdate_case(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3i', 'rollback over a changed et_admin_insertupdate_case: refused, nothing changed');
CALL pg_temp.mark('G3j', 'public.et_global_role_apply(json, refcursor)');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G3j', 'rollback over a changed et_global_role_apply (a new function): refused, nothing changed');
\echo 'G3: end of the expected ERROR lines.'

-- G4 this rollback with one of its functions missing (renamed aside for the check, then renamed back): refused.
ALTER FUNCTION public.et_case_rolebuilder(json, refcursor) RENAME TO et_case_rolebuilder_g4;
CALL pg_temp.mark('G4');
\echo 'G4: loading the rollback with no et_case_rolebuilder(json, refcursor). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G4', 'rollback with et_case_rolebuilder missing: refused, nothing changed');
ALTER FUNCTION public.et_case_rolebuilder_g4(json, refcursor) RENAME TO et_case_rolebuilder;
ALTER FUNCTION public.et_global_role_plan(uuid) RENAME TO et_global_role_plan_g4;
CALL pg_temp.mark('G4n');
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
CALL pg_temp.same('G4n', 'rollback with et_global_role_plan (a new function) missing: refused, nothing changed');
ALTER FUNCTION public.et_global_role_plan_g4(uuid) RENAME TO et_global_role_plan;
\echo 'G4: end of the expected ERROR lines.'

-- RO release order: while a function outside this migration still uses what the rollback drops (here a stand-in that
--    reads "GlobalRole", in upper / lower case mix to show the check ignores letter case of unquoted names), the rollback
--    must refuse and change nothing. The stand-in is dropped afterwards (a function this test created; no data).
CREATE FUNCTION public.t14a_probe() RETURNS bigint LANGUAGE plpgsql AS $$
BEGIN RETURN (SELECT count(*) FROM public."GlobalRole") + (SELECT count(*) FROM PUBLIC.ET_GLOBAL_ROLE_CHANGES(NULL)); END $$;
CALL pg_temp.mark('RO');
\echo 'RO: loading the rollback while public.t14a_probe() reads "GlobalRole". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
\echo 'RO: end of the expected ERROR lines.'
CALL pg_temp.same('RO', 'rollback while another function uses GlobalRole / et_global_role_changes: refused, nothing changed');
DROP FUNCTION public.t14a_probe();

-- D1 the rollback refuses to drop the three tables while they hold rows, unless etabella.drop_global_roles = 'yes'.
SELECT set_config('etabella.drop_global_roles', '', false) AS drop_global_roles;
CALL pg_temp.mark('D1');
\echo 'D1: loading the rollback without the confirmation while GlobalRole holds rows. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-04d_global_roles.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('D1', 'rollback without etabella.drop_global_roles = yes while GlobalRole holds rows: refused, nothing changed');

-- D2 the rollback with the confirmation: A's eight and B's one body are back character for character (and hash to A's /
--    B's own), the twelve new functions and the three tables are gone, no other row changed, the other A/B/C functions
--    untouched.
SELECT set_config('etabella.drop_global_roles', 'yes', false) AS drop_global_roles;
\ir 2026-12-04d_global_roles.down.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(b.sig, ', ') INTO bad FROM t_ab_bodies b WHERE b.src IS DISTINCT FROM pg_temp.src(b.sig) OR b.h IS DISTINCT FROM pg_temp.h(b.sig);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 not the A / B / C body: %', bad; END IF;
  SELECT string_agg(s.sig, ', ') INTO bad FROM t_sigs s WHERE s.k = 'N' AND pg_temp.src(s.sig) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 still there: %', bad; END IF;
  IF to_regclass('public."GlobalRole"') IS NOT NULL OR to_regclass('public."CaseRoleSeed"') IS NOT NULL OR to_regclass('public."GlobalRoleLog"') IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL D2 a table is still there';
  END IF;
  IF pg_temp.snap(false) <> (SELECT core FROM t_mid) THEN RAISE EXCEPTION 'FAIL D2 the rollback changed a row'; END IF;
  RAISE NOTICE 'PASS D2 rollback: the 9 functions are A''s / B''s bodies again (exact text and hash), the 12 new functions and 3 tables gone, no other row changed';
END $$;

-- D2b B's rollback is accepted again once this migration is rolled back (release order), and B's up script after it.
\ir 2026-12-04b_role_team_independent.down.sql
DO $$ BEGIN
  IF pg_temp.h('public.et_admin_insertupdate_case(json, refcursor)') <> '4d953de2a8f1c984a44dacf3c7a7046a' THEN
    RAISE EXCEPTION 'FAIL D2b B''s rollback did not restore et_admin_insertupdate_case';
  END IF;
END $$;
\ir 2026-12-04b_role_team_independent.up.sql
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(b.sig, ', ') INTO bad FROM t_ab_bodies b WHERE b.h IS DISTINCT FROM pg_temp.h(b.sig);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2b after B down / up: %', bad; END IF;
  IF pg_temp.snap(false) <> (SELECT core FROM t_mid) THEN RAISE EXCEPTION 'FAIL D2b a row changed'; END IF;
  RAISE NOTICE 'PASS D2b after this rollback, B''s rollback is accepted and B''s up restores B''s bodies; no row changed';
END $$;

-- D3 the up script loaded again after the rollback gives the same bodies as the first load, empty tables, no row changed.
SELECT set_config('etabella.drop_global_roles', '', false) AS drop_global_roles;
\ir 2026-12-04d_global_roles.up.sql
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM t_d_bodies b WHERE b.src IS DISTINCT FROM pg_temp.src(b.sig)) THEN
    RAISE EXCEPTION 'FAIL D3 the bodies after up / down / up differ from the first load';
  END IF;
  IF pg_temp.snap(false) <> (SELECT core FROM t_mid) THEN RAISE EXCEPTION 'FAIL D3 a row changed'; END IF;
  IF pg_temp.nrows('GlobalRole') + pg_temp.nrows('CaseRoleSeed') + pg_temp.nrows('GlobalRoleLog') <> 0 THEN RAISE EXCEPTION 'FAIL D3 a table is not empty'; END IF;
  RAISE NOTICE 'PASS D3 up after the rollback: the same bodies as the first load, empty tables, no row changed';
END $$;
\echo ALL GLOBAL ROLE CHECKS PASSED
