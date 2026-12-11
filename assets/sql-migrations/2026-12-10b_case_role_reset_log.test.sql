-- 2026-12-10b_case_role_reset_log.test.sql
--
-- Scratch-database test of 2026-12-10b_case_role_reset_log.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10_case_role_catalogue.test.sql first: the fixture is built, every
--     migration up to 2026-12-10 is loaded in release order, their checks run (so the 2026-12-10 test passes again here)
--     and the database is left migrated with 2026-12-10 loaded again (its D2) and its two tables empty. Helpers used from
--     those files: pg_temp.u, c, du, ca, wi, one, call, state, diff, h, mark, same, set_body, src, den, sv9c, det9c, on9c,
--     det10, sv10, cov10, den10, on10, ver10, rows10, moved10, keys10, rev10, no10, ok10, r10 (table t10_role).
--   * Then this file tests:
--       PRE  the bodies the up script depends on hold the hashes its header names; nothing of it exists yet;
--       G0   the up script with etabella.expected_database naming another database: refused, nothing changed;
--       G1a..G1d the up script over a hand-edited et_pm_reset_permission, et_case_role_detail (a 2026-12-10 body it keeps),
--            et_case_role_save (a 2026-12-10 body it replaces) and et_user_overrides_apply: refused, the body kept;
--       G2   a function named et_case_role_reset already exists with another body: refused, kept;
--       G3a  a table "CaseRoleLog" already exists on a first run: refused, kept;
--       G3b  a column "bFollow" already exists on "CaseRoleCatalogueGrant" on a first run: refused, kept;
--       U01  the up script: the column, the table, 2 replaced and 1 new function with their hashes, the other four
--            2026-12-10 bodies and every other function and row as before; a second run changes nothing;
--       L01  the log of caserole/save: a create, a save that changes permissions, a save that changes nothing (no row),
--            a rename only and a purpose only (rows with empty lists), the ignored name / purpose of a default role (no
--            row), a refused save (no row);
--       M01  Reset of a default role (Witness in c1): the 16 exactly as today's Reset (et_pm_reset_permission alone from
--            the same state), every case row of the role in the case kept and marked, jOn = the global on-list, the
--            other case untouched, one log row (the difference of jOn), revision + 1, the locks of et_case_role_save
--            held; then the role follows later global changes; a save clears the mark of the rows it sets only; a page
--            opened before the reset: Changed since you opened it;
--       M02  Reset of a global role in one case (Allow17 9c): as M01;
--       M03  Reset of custom roles of the case (Paralegal on Default User, Boss on Case Admin): the 16 as today's Reset,
--            169 explicit rows = the base's global values (none marked), jOn = the base's global on-list; a later
--            global change of the base does not move them;
--       M04  Reset of a role with no case row whose 16 are its template already: Reset, no row added, revision + 1,
--            one log row with empty lists;
--       M05  Reset in a never-seeded case: the case is seeded exactly as today's Reset seeds it, the other roles'
--            cVersion does not move;
--       M06  refusals in order (Not allowed, Invalid request, Role not found), nothing written each time;
--       M07  while another session holds the global key: Roles are being updated, try again (after Invalid request,
--            before Role not found), nothing written; detail and coverage still answer;
--       M08  a refusal of the inner call (a stand-in et_pm_reset_permission that writes and then refuses): its
--            refusal, nothing written;
--       V01  detail, coverage and version read a marked row as no row (the rule computed here independently);
--       AO   "CaseRoleLog" is append only: no function updates or deletes it;
--       D1   the rollback: 2026-12-10's rollback refused while this migration is loaded; refused over a changed body,
--            while another function reads "CaseRoleLog", without the session setting and with 'no'; with it: the
--            2026-12-10 bodies back, the function, the table and the column gone, no other row changed;
--       D2   2026-12-10 rolled back too: the up script refused (it needs 2026-12-10 first); 2026-12-10 up again, then the
--            up script again: the same hashes as after U01, the log empty.
--   * M07 uses the dblink extension 2026-12-09c's test installed in its schema t9c.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10b_case_role_reset_log.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10_case_role_catalogue.test.sql
\echo '---- 2026-12-10b_case_role_reset_log: the fixture is ready (2026-12-10 test passed) ----'

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The functions of this migration: the 2026-12-10 body it replaces (NULL = new) and its own (the same literals as in the
-- up and down scripts); the bodies it depends on and keeps.
CREATE TEMP TABLE t10b_fn (sig text PRIMARY KEY, old text, own text NOT NULL);
INSERT INTO t10b_fn VALUES
  ('public.et_case_role_on(uuid, uuid)',              'b71584057d2f82b1480a9674e97d7f79', 'fb394d48cafc5912b4c0e3b5efd52f6f'),
  ('public.et_case_role_save(json, refcursor)',       '092c6a34fbdb46aadddf077b52eb139c', 'ed4c6cdb52b7ca7395227d415629ec0e'),
  ('public.et_case_role_reset(json, refcursor)',      NULL,                               '41b3407f9128b965dd83fad3ad4db024');
CREATE TEMP TABLE t10b_dep (sig text PRIMARY KEY, h text NOT NULL);
INSERT INTO t10b_dep VALUES
  ('public.et_pm_reset_permission(json, refcursor)',  'bea9107e9cefb26fc01d914f1b82efe4'),
  ('public.et_user_overrides_apply(uuid, uuid[])',    '1014cfc790777295115b0d56ec2ee7c7'),
  ('public.et_role_valid_for_case(uuid, uuid)',       '4884c915bfd50f6de4b11036058e0416'),
  ('public.et_role_base(uuid)',                       'b67b22c48ddead4c5b698c42e95048bf'),
  ('public.et_role_denials(uuid, uuid)',              '05e7521bb7c8346e63084500f0922072'),
  ('public.et_case_seeded(uuid)',                     'b6b54c776bae7807244a5e00377a4ff5'),
  ('public.et_case_seed_default_roles(uuid)',         '1966d79c9177a33df850a150c9c643e2'),
  ('public.et_global_roles_lock(boolean)',            '861a75274116d9cf0f55d29b92abb11b'),
  ('public.et_case_rolebuilder(json, refcursor)',     '4b229368460624227e1643c5971fbdf8'),
  ('public.et_pm_update_modules(json, refcursor)',    'e77d529a5e40ee21fd4f201d22983ca1'),
  ('public.et_case_role_allowed(uuid, uuid)',         '751f46f7296a84d8d8f1bd5bcddd9c30'),
  ('public.et_case_role_version(uuid, uuid)',         'a3b1450e15b8d49258f06d3d250843bd'),
  ('public.et_case_role_detail(json, refcursor)',     '5321440fbad05805b34373c42a8dfb4b'),
  ('public.et_case_role_coverage(json, refcursor)',   '175920eb0d7a43d8e5d5da63365729d4');

-- Fixture additions. c5: a case that was never seeded (no "RolePermission" row, no "CaseRoleSeed" mark).
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (pg_temp.c(5), 'Iota v Kappa', 'C5');

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it (pg_temp.one / call).
-- rs10b(actor, case, role): et_case_role_reset, the one row.   rsb(actor, body): the same with any body.
CREATE FUNCTION pg_temp.rsb(actor int, body jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_case_role_reset', jsonb_build_object('nMasterid', pg_temp.u(actor)) || body) $$;
CREATE FUNCTION pg_temp.rs10b(actor int, p_case int, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.rsb(actor, jsonb_build_object('nCaseid', pg_temp.c(p_case), 'nRoleid', p_role)) $$;
-- minus10b(a, b): the elements of a that are not in b, in a's order.
CREATE FUNCTION pg_temp.minus10b(a text[], b text[]) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x.e ORDER BY x.n), '{}') FROM unnest(a) WITH ORDINALITY x(e, n) WHERE NOT (x.e = ANY (b)) $$;
-- leg10b(): every row of the legacy permission tables as values (row ids and times left out: a reset inserts rows with
-- new ids): "RolePermission", "UserPermission", "CaseRoleSeed".
CREATE FUNCTION pg_temp.leg10b() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'rp', (SELECT COALESCE(jsonb_agg(jsonb_build_array(x."nCaseid", x."nRoleid", x."nPMid", x."cType") ORDER BY x."nCaseid", x."nRoleid", x."nPMid", x."cType"), '[]') FROM public."RolePermission" x),
    'up', (SELECT COALESCE(jsonb_agg(jsonb_build_array(x."nCaseid", x."nUserid", x."nPMid", x."cType") ORDER BY x."nCaseid", x."nUserid", x."nPMid", x."cType"), '[]') FROM public."UserPermission" x),
    'seed', (SELECT COALESCE(jsonb_agg(x."nCaseid" ORDER BY x."nCaseid"), '[]') FROM public."CaseRoleSeed" x)) $$;
-- direct10b(case, role): what today's Reset button does from the current state (et_pm_reset_permission with the keys
-- coreapi's permission/resetpermission sends): its answer, leg10b() after it and the tables it moved. Everything it did is
-- then rolled back (a subtransaction) and the state is checked to be as before.
CREATE FUNCTION pg_temp.direct10b(p_case int, p_role uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE b jsonb := pg_temp.state(); res jsonb;
BEGIN
  BEGIN
    res := jsonb_build_object('answer', pg_temp.one('et_pm_reset_permission',
             jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(p_case), 'nRoleid', p_role)));
    res := res || jsonb_build_object('leg', pg_temp.leg10b(), 'moved', to_jsonb(pg_temp.moved10(b, pg_temp.state())));
    RAISE EXCEPTION USING ERRCODE = 'ETT10', MESSAGE = 'roll back';
  EXCEPTION WHEN SQLSTATE 'ETT10' THEN NULL;
  END;
  IF pg_temp.state() IS DISTINCT FROM b THEN RAISE EXCEPTION 'setup direct10b: the roll back left %', pg_temp.diff(b, pg_temp.state()); END IF;
  RETURN res;
END $$;
-- held10b(case): the advisory keys this transaction holds of et_case_role_save's three: the global key shared, the
-- case's key of et_case_rolebuilder and of et_user_perm, each exclusive (true = all three held in those modes).
CREATE FUNCTION pg_temp.held10b(p_case int) RETURNS boolean LANGUAGE sql AS $$
  SELECT count(*) = 3 FROM (VALUES (hashtextextended('et_global_roles', 0), 'ShareLock'),
                                   (hashtextextended('et_case_rolebuilder:' || pg_temp.c(p_case)::text, 0), 'ExclusiveLock'),
                                   (hashtextextended('et_user_perm:' || pg_temp.c(p_case)::text, 0), 'ExclusiveLock')) k(key, mode)
   WHERE EXISTS (SELECT 1 FROM pg_locks l
                  WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.objsubid = 1 AND l.granted AND l.mode = k.mode
                    AND ((l.classid::bigint << 32) | l.objid::bigint) = k.key) $$;
-- The next helpers read this migration's column and table, which do not exist yet: not checked at creation.
SET check_function_bodies = off;
-- exp10b(case, role): jOn as the addendum defines it, computed here independently of the functions: the legacy modules
-- et_role_denials does not list, and the new permissions whose case row is on and not marked "follow global", or (no
-- case row, or a marked one) whose global row is on.
CREATE FUNCTION pg_temp.exp10b(p_case int, p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}') FROM public."PermissionCatalogue" c
   WHERE (c."nPMid" IS NOT NULL AND NOT (c."nPMid" = ANY (pg_temp.den10(p_case, p_role))))
      OR (c."nPMid" IS NULL AND COALESCE(
            (SELECT k."bOn" FROM public."CaseRoleCatalogueGrant" k
              WHERE k."nCaseid" = pg_temp.c(p_case) AND k."nRoleid" = p_role AND k."cKey" = c."cKey" AND NOT k."bFollow"),
            (SELECT g."bOn" FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = p_role AND g."cKey" = c."cKey"), false)) $$;
-- cg10b(case, role): the role's "CaseRoleCatalogueGrant" rows in the case as 'key:on|off', plus ':follow' when marked.
CREATE FUNCTION pg_temp.cg10b(p_case int, p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(k."cKey" || ':' || CASE WHEN k."bOn" THEN 'on' ELSE 'off' END || CASE WHEN k."bFollow" THEN ':follow' ELSE '' END
                            ORDER BY k."cKey"), '{}')
    FROM public."CaseRoleCatalogueGrant" k WHERE k."nCaseid" = pg_temp.c(p_case) AND k."nRoleid" = p_role $$;
-- nlog10b(): the number of "CaseRoleLog" rows.   last10b(case, role): the role's newest log row in the case, without
-- nLogid and dUpdateDt.   lrow10b(...): such a row as expected.
CREATE FUNCTION pg_temp.nlog10b() RETURNS bigint LANGUAGE sql AS $$ SELECT count(*) FROM public."CaseRoleLog" $$;
CREATE FUNCTION pg_temp.last10b(p_case int, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT to_jsonb(l) - 'nLogid' - 'dUpdateDt' FROM public."CaseRoleLog" l
   WHERE l."nCaseid" = pg_temp.c(p_case) AND l."nRoleid" = p_role ORDER BY l."nLogid" DESC LIMIT 1 $$;
SET check_function_bodies = on;
CREATE FUNCTION pg_temp.lrow10b(p_case int, p_role uuid, p_name text, p_action text, p_added text[], p_removed text[], actor int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nCaseid', pg_temp.c(p_case), 'nRoleid', p_role, 'cRole', p_name, 'cAction', p_action,
                            'jAdded', to_jsonb(p_added), 'jRemoved', to_jsonb(p_removed), 'nUpdateid', pg_temp.u(actor)) $$;
-- nob(label, actor, body, value): a refused reset: one row { msg -1, value, nRoleid, cVersion NULL } and NOTHING written.
CREATE FUNCTION pg_temp.nob(p_label text, actor int, body jsonb, p_value text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE before jsonb := pg_temp.state(); r jsonb;
BEGIN
  r := pg_temp.rsb(actor, body);
  IF r->>'msg' IS DISTINCT FROM '-1' OR r->>'value' IS DISTINCT FROM p_value OR pg_temp.keys10(r) IS DISTINCT FROM ARRAY['cVersion', 'msg', 'nRoleid', 'value']
     OR r->'cVersion' <> 'null' THEN
    RAISE EXCEPTION 'FAIL % % -> % (expected msg -1, value %, cVersion null)', p_label, body, r, p_value;
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL % refused but changed something: %', p_label, pg_temp.diff(before, pg_temp.state()); END IF;
  RETURN r;
END $$;
-- okb(label, case, role, row): a 'Reset' row: { msg 1, value Reset, nRoleid = the role, cVersion = what detail answers now }.
CREATE FUNCTION pg_temp.okb(p_label text, p_case int, p_role uuid, r jsonb) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Reset' OR r->>'nRoleid' IS DISTINCT FROM p_role::text
     OR pg_temp.keys10(r) IS DISTINCT FROM ARRAY['cVersion', 'msg', 'nRoleid', 'value']
     OR r->>'cVersion' !~ '^[0-9]+\.[0-9a-f]{32}$' OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver10(p_case, p_role) THEN
    RAISE EXCEPTION 'FAIL % answered % (expected Reset with the cVersion detail answers: %)', p_label, r, pg_temp.ver10(p_case, p_role);
  END IF;
END $$;
-- gsave10b(role, add, drop): a global save (et_global_role_save by u0) of a default or global role with these new
-- permissions turned on / off; the rest as it is.
CREATE FUNCTION pg_temp.gsave10b(p_role uuid, p_add text[], p_drop text[]) RETURNS void LANGUAGE plpgsql AS $$
DECLARE g jsonb := pg_temp.det9c(p_role); r jsonb;
BEGIN
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', p_role, 'cVersion', g->>'cVersion', 'cAppliesTo', g->>'cAppliesTo',
         'jOn', to_jsonb(pg_temp.minus10b(ARRAY(SELECT DISTINCT k FROM unnest(pg_temp.on9c(p_role) || p_add) k), p_drop))));
  IF r->>'value' IS DISTINCT FROM 'Saved' THEN RAISE EXCEPTION 'setup gsave10b % +% -%: %', p_role, p_add, p_drop, r; END IF;
END $$;
-- csave10b(actor, case, role, add, drop): a case save (et_case_role_save) of a role with these keys turned on / off;
-- the rest as detail answers it. The 'Saved' row.
CREATE FUNCTION pg_temp.csave10b(actor int, p_case int, p_role uuid, p_add text[], p_drop text[], extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE d jsonb := pg_temp.det10(p_case, p_role); r jsonb;
BEGIN
  r := pg_temp.sv10(actor, jsonb_build_object('nCaseid', pg_temp.c(p_case), 'nRoleid', p_role, 'cVersion', d->>'cVersion',
         'jOn', to_jsonb(pg_temp.minus10b(ARRAY(SELECT DISTINCT k FROM unnest(pg_temp.on10(p_case, p_role) || p_add) k), p_drop))) || extra);
  PERFORM pg_temp.ok10('csave10b', p_case, r);
  RETURN r;
END $$;

-- PRE the bodies the up script depends on hold the hashes its header names; nothing of this migration exists yet.
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(d.sig || ' ' || COALESCE(pg_temp.h(d.sig), 'missing'), '; ') INTO bad FROM t10b_dep d WHERE pg_temp.h(d.sig) IS DISTINCT FROM d.h;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL PRE dependency hashes differ from the header: %', bad; END IF;
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10b_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.old;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL PRE the replaced functions are not 2026-12-10''s, or the new one exists: %', bad; END IF;
  IF to_regclass('public."CaseRoleLog"') IS NOT NULL
     OR EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow') THEN
    RAISE EXCEPTION 'FAIL PRE the table or the column of this migration exists already';
  END IF;
  IF EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant") OR EXISTS (SELECT 1 FROM public."CaseRoleRevision") OR public.et_case_seeded(pg_temp.c(5)) THEN
    RAISE EXCEPTION 'FAIL PRE fixture: the 2026-12-10 tables are not empty or c5 is seeded';
  END IF;
  RAISE NOTICE 'PASS PRE the 14 bodies the up script keeps and the 2 it replaces hold the hashes of its header; nothing of it exists yet: OK';
END $$;

-- The state before this migration's up script ever ran.
CREATE TEMP TABLE t10b_pre AS SELECT pg_temp.state() AS st;

-- G0 the up script with etabella.expected_database naming another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10b G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10b G0', 'wrong database: refused, nothing changed');

-- G1a..G1d a body the up script depends on or replaces was changed (a hand edit, a later migration): refused, kept.
CALL pg_temp.mark('10b G1a', 'public.et_pm_reset_permission(json, refcursor)');
\echo 'G1a: loading the up script over a hand-edited et_pm_reset_permission. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('10b G1a', 'up over a foreign et_pm_reset_permission: refused, the body kept, nothing created');
CALL pg_temp.mark('10b G1b', 'public.et_case_role_detail(json, refcursor)');
\echo 'G1b: loading the up script over a hand-edited et_case_role_detail. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('10b G1b', 'up over a foreign et_case_role_detail (a 2026-12-10 body it keeps): refused, the body kept, nothing created');
CALL pg_temp.mark('10b G1c', 'public.et_case_role_save(json, refcursor)');
\echo 'G1c: loading the up script over a hand-edited et_case_role_save. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('10b G1c', 'up over a foreign et_case_role_save (a 2026-12-10 body it replaces): refused, the body kept, nothing created');
CALL pg_temp.mark('10b G1d', 'public.et_user_overrides_apply(uuid, uuid[])');
\echo 'G1d: loading the up script over a hand-edited et_user_overrides_apply. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G1d: end of the expected ERROR lines.'
CALL pg_temp.same('10b G1d', 'up over a foreign et_user_overrides_apply (called by et_pm_reset_permission): refused, the body kept, nothing created');

-- G2 a function named et_case_role_reset already exists with another body: refused, kept. Dropped afterwards (a
--    function this test created; no data).
CREATE FUNCTION public.et_case_role_reset(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $$ BEGIN RETURN ref; END $$;
CALL pg_temp.mark('10b G2');
\echo 'G2: loading the up script over a foreign et_case_role_reset. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('10b G2', 'up over a foreign et_case_role_reset: refused, the foreign body kept, nothing created');
DROP FUNCTION public.et_case_role_reset(json, refcursor);

-- G3a a table "CaseRoleLog" already exists on a first run: refused, kept. Dropped afterwards (an empty table this test
--     created).
CREATE TABLE public."CaseRoleLog" (x int);
CALL pg_temp.mark('10b G3a');
\echo 'G3a: loading the up script while a table "CaseRoleLog" exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G3a: end of the expected ERROR lines.'
CALL pg_temp.same('10b G3a', 'up while a table of that name exists: refused, the table kept, nothing created');
DROP TABLE public."CaseRoleLog";

-- G3b a column "bFollow" already exists on "CaseRoleCatalogueGrant" (empty here) on a first run: refused, kept. Dropped
--     afterwards (a column this test added to an empty table).
ALTER TABLE public."CaseRoleCatalogueGrant" ADD COLUMN "bFollow" text;
CALL pg_temp.mark('10b G3b');
\echo 'G3b: loading the up script while "CaseRoleCatalogueGrant" has a column "bFollow". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'G3b: end of the expected ERROR lines.'
CALL pg_temp.same('10b G3b', 'up while the column exists: refused, the column kept, nothing created');
ALTER TABLE public."CaseRoleCatalogueGrant" DROP COLUMN "bFollow";
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10b_pre) THEN RAISE EXCEPTION 'FAIL G the guard tests left: %', pg_temp.diff((SELECT st FROM t10b_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS G every refused load left the database as before PRE: OK';
END $$;

-- U01 the up script: the column, the table, 3 functions with their hashes, everything else as before; a second run
--     changes nothing.
\ir 2026-12-10b_case_role_reset_log.up.sql
CREATE TEMP TABLE t10b_up AS SELECT pg_temp.state() AS st;
DO $$
DECLARE pre jsonb := (SELECT st FROM t10b_pre); up jsonb := (SELECT st FROM t10b_up); bad text; cols text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10b_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 function hashes: %', bad; END IF;
  SELECT string_agg(d.sig, '; ') INTO bad FROM t10b_dep d WHERE pg_temp.h(d.sig) IS DISTINCT FROM d.h;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 a body it keeps changed: %', bad; END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable || ' ' || COALESCE(c.column_default, '-'), ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant';
  IF cols IS DISTINCT FROM 'nCaseid uuid NO -, nRoleid uuid NO -, cKey text NO -, bOn boolean NO -, dUpdateDt timestamp without time zone NO -, bFollow boolean NO false' THEN
    RAISE EXCEPTION 'FAIL U01 "CaseRoleCatalogueGrant" columns: %', cols;
  END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleLog';
  IF cols IS DISTINCT FROM 'nLogid bigint NO, nCaseid uuid NO, nRoleid uuid NO, cRole text YES, cAction text NO, jAdded jsonb NO, jRemoved jsonb NO, nUpdateid uuid YES, dUpdateDt timestamp without time zone NO' THEN
    RAISE EXCEPTION 'FAIL U01 "CaseRoleLog" columns: %', cols;
  END IF;
  IF (SELECT string_agg(a.attname, ',' ORDER BY k.n) FROM pg_index i CROSS JOIN LATERAL unnest(i.indkey::int2[]) WITH ORDINALITY k(attnum, n)
        JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum
       WHERE i.indrelid = 'public."CaseRoleLog"'::regclass AND i.indisprimary) IS DISTINCT FROM 'nLogid'
     OR (SELECT a.attidentity FROM pg_attribute a WHERE a.attrelid = 'public."CaseRoleLog"'::regclass AND a.attname = 'nLogid') IS DISTINCT FROM 'a' THEN
    RAISE EXCEPTION 'FAIL U01 "CaseRoleLog" key';
  END IF;
  IF (up->'bodies') - ARRAY(SELECT to_regprocedure(f.sig)::text FROM t10b_fn f) IS DISTINCT FROM (pre->'bodies') - ARRAY(SELECT to_regprocedure(f.sig)::text FROM t10b_fn f WHERE f.old IS NOT NULL) THEN
    RAISE EXCEPTION 'FAIL U01 another function changed: %', pg_temp.diff(pre, up);
  END IF;
  IF (up->'rows') - 'CaseRoleLog' IS DISTINCT FROM pre->'rows' OR NOT (up->'rows' ? 'CaseRoleLog') OR EXISTS (SELECT 1 FROM public."CaseRoleLog") THEN
    RAISE EXCEPTION 'FAIL U01 a row changed or the log is not empty: %', pg_temp.diff(pre, up);
  END IF;
  SELECT string_agg(f.sig, ', ') INTO bad FROM t10b_fn f JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) WHERE p.prosrc ~* '\m(delete|truncate|drop)\M';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 a function of this migration holds DELETE, TRUNCATE or DROP: %', bad; END IF;
  -- The CHECKs of the log.
  BEGIN
    INSERT INTO public."CaseRoleLog" ("nCaseid", "nRoleid", "cAction", "jAdded", "jRemoved", "dUpdateDt") VALUES (pg_temp.c(1), pg_temp.wi(), 'edit', '[]', '[]', now());
    RAISE EXCEPTION 'FAIL U01 the log took cAction edit';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO public."CaseRoleLog" ("nCaseid", "nRoleid", "cAction", "jAdded", "jRemoved", "dUpdateDt") VALUES (pg_temp.c(1), pg_temp.wi(), 'save', '{}', '[]', now());
    RAISE EXCEPTION 'FAIL U01 the log took an object as jAdded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  RAISE NOTICE 'PASS U01 up: the column "bFollow" (boolean, not null, default false), "CaseRoleLog" (columns, identity key, checks, empty), et_case_role_on / et_case_role_save replaced and et_case_role_reset new with their hashes, the four other 2026-12-10 bodies and every other function and row as before: OK';
END $$;
\ir 2026-12-10b_case_role_reset_log.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10b_up) THEN RAISE EXCEPTION 'FAIL U01 the second run changed: %', pg_temp.diff((SELECT st FROM t10b_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- L01 the log of caserole/save.
DO $$
DECLARE r jsonb; id uuid; n bigint; d jsonb; b text[]; a text[]; v text; wit uuid := pg_temp.wi(); fails text[] := '{}';
BEGIN
  -- a) A create from Blank by u40: one 'create' row, jAdded = everything on, jRemoved empty.
  n := pg_temp.nlog10b();
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'cRole', ' Log Me 10b ', 'nBasedOnRoleid', NULL,
         'jOn', '["case.view_case", "exp.marked_pdf"]'::jsonb, 'cPurpose', 'Logs', 'cAppliesTo', 'case'));
  id := pg_temp.ok10('L01a', 1, r);
  INSERT INTO t10_role VALUES ('Log Me 10b', id);
  IF pg_temp.nlog10b() <> n + 1 OR pg_temp.last10b(1, id) IS DISTINCT FROM
     pg_temp.lrow10b(1, id, 'Log Me 10b', 'create', pg_temp.on10(1, id), '{}', 40) THEN
    fails := fails || format('a) %s', pg_temp.last10b(1, id));
  END IF;
  IF pg_temp.on10(1, id) IS DISTINCT FROM ARRAY['case.view_case', 'exp.marked_pdf'] THEN fails := fails || format('a) jOn %s', pg_temp.on10(1, id)); END IF;
  -- b) A save that turns two keys on (a legacy one and a new one) and one off: one 'save' row with exactly those.
  n := pg_temp.nlog10b();
  r := pg_temp.csave10b(40, 1, id, ARRAY['work.open_workspace', 'act.view_case_activity'], ARRAY['exp.marked_pdf'], '{"cPurpose": "Logs", "cRole": "Log Me 10b"}');
  IF pg_temp.nlog10b() <> n + 1 OR pg_temp.last10b(1, id) IS DISTINCT FROM
     pg_temp.lrow10b(1, id, 'Log Me 10b', 'save', pg_temp.ord9c(ARRAY['work.open_workspace', 'act.view_case_activity']), ARRAY['exp.marked_pdf'], 40) THEN
    fails := fails || format('b) %s', pg_temp.last10b(1, id));
  END IF;
  -- c) A save that changes nothing (same keys, same name, same purpose, cAppliesTo left out = kept): no row; the
  --    revision still moves (2026-12-10).
  n := pg_temp.nlog10b();
  v := pg_temp.ver10(1, id);
  r := pg_temp.csave10b(40, 1, id, '{}', '{}', '{"cPurpose": "Logs", "cRole": "Log Me 10b"}');
  IF pg_temp.nlog10b() <> n OR r->>'cVersion' = v THEN fails := fails || format('c) rows %s, version %s -> %s', pg_temp.nlog10b() - n, v, r->>'cVersion'); END IF;
  -- d) A rename only: one row with empty lists and the new name.
  r := pg_temp.csave10b(40, 1, id, '{}', '{}', '{"cPurpose": "Logs", "cRole": "Log Me 10b two"}');
  IF pg_temp.nlog10b() <> n + 1 OR pg_temp.last10b(1, id) IS DISTINCT FROM pg_temp.lrow10b(1, id, 'Log Me 10b two', 'save', '{}', '{}', 40) THEN
    fails := fails || format('d) %s', pg_temp.last10b(1, id));
  END IF;
  -- e) A purpose only (here by the super admin u0): one row with empty lists.
  r := pg_temp.csave10b(0, 1, id, '{}', '{}', '{"cPurpose": "Logs too"}');
  IF pg_temp.nlog10b() <> n + 2 OR pg_temp.last10b(1, id) IS DISTINCT FROM pg_temp.lrow10b(1, id, 'Log Me 10b two', 'save', '{}', '{}', 0) THEN
    fails := fails || format('e) %s', pg_temp.last10b(1, id));
  END IF;
  -- f) cAppliesTo changed only: one row with empty lists.
  r := pg_temp.csave10b(40, 1, id, '{}', '{}', '{"cPurpose": "Logs too", "cAppliesTo": "teams"}');
  IF pg_temp.nlog10b() <> n + 3 OR pg_temp.last10b(1, id)->>'cAction' IS DISTINCT FROM 'save' OR pg_temp.last10b(1, id)->'jAdded' <> '[]' THEN
    fails := fails || format('f) %s', pg_temp.last10b(1, id));
  END IF;
  -- g) A default role (Witness in c2) with another name, purpose and applies to (ignored) and the same keys: no row.
  n := pg_temp.nlog10b();
  r := pg_temp.csave10b(42, 2, wit, '{}', '{}', '{"cRole": "Not Witness", "cPurpose": "Ignored", "cAppliesTo": "party"}');
  IF pg_temp.nlog10b() <> n THEN fails := fails || 'g) a row for an ignored name / purpose'::text; END IF;
  -- h) A refused save writes no row (no10 checks that nothing at all was written).
  d := pg_temp.det10(1, id);
  PERFORM pg_temp.no10('L01h', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion', 'cRole', 'Witness', 'jOn', '[]'::jsonb), 'Name already used');
  PERFORM pg_temp.no10('L01h stale', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', v, 'jOn', '[]'::jsonb), 'Changed since you opened it');
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL L01 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS L01 caserole/save log: a create (everything on added), a save (exactly the keys that went on and off, legacy and new), no row for a save that changes nothing or only ignored fields, a row with empty lists for a rename, a purpose or an applies-to change, no row for a refused save: OK';
END $$;

-- M01 Reset of a default role in one case (Witness in c1, which 2026-12-10's S03 and S05 changed).
--     Set up: globally Witness gets act.view_case_activity on; in c1 the case rows exp.marked_pdf on (global off),
--     act.view_case_activity off (global on), docs.open_preview on (global off, then on: the row equals the global value);
--     a legacy module allowed (Workspace); in c2 the row exp.marked_pdf on.
DO $$
DECLARE wit uuid := pg_temp.wi();
BEGIN
  PERFORM pg_temp.gsave10b(wit, ARRAY['act.view_case_activity'], '{}');
  PERFORM pg_temp.csave10b(40, 1, wit, ARRAY['exp.marked_pdf', 'docs.open_preview', 'work.open_workspace'], ARRAY['act.view_case_activity']);
  PERFORM pg_temp.csave10b(42, 2, wit, ARRAY['exp.marked_pdf'], '{}');
  PERFORM pg_temp.gsave10b(wit, ARRAY['docs.open_preview'], '{}');
  IF pg_temp.cg10b(1, wit) IS DISTINCT FROM ARRAY['act.view_case_activity:off', 'docs.open_preview:on', 'exp.marked_pdf:on']
     OR pg_temp.cg10b(2, wit) IS DISTINCT FROM ARRAY['exp.marked_pdf:on'] OR 1 = ANY (pg_temp.den10(1, wit)) THEN
    RAISE EXCEPTION 'setup M01: c1 %, c2 %, denials %', pg_temp.cg10b(1, wit), pg_temp.cg10b(2, wit), pg_temp.den10(1, wit);
  END IF;
END $$;
CREATE TEMP TABLE t10b_m01 AS
SELECT pg_temp.det10(1, pg_temp.wi()) AS d, pg_temp.on10(1, pg_temp.wi()) AS before, pg_temp.direct10b(1, pg_temp.wi()) AS direct,
       pg_temp.state() AS st, pg_temp.rev10(1, pg_temp.wi()) AS rev, pg_temp.nlog10b() AS n,
       pg_temp.rows10('CaseRoleCatalogueGrant', format('NOT ("nCaseid" = %L AND "nRoleid" = %L)', pg_temp.c(1), pg_temp.wi())) AS other_rows,
       pg_temp.det10(2, pg_temp.wi()) AS d2;
DO $$
DECLARE s record; wit uuid := pg_temp.wi(); r jsonb; after text[]; moved text[]; fails text[] := '{}';
BEGIN
  SELECT * INTO s FROM t10b_m01;
  r := pg_temp.rs10b(40, 1, wit);
  PERFORM pg_temp.okb('M01', 1, wit, r);
  -- The locks of et_case_role_save are held (in its modes) until the end of the transaction.
  IF NOT pg_temp.held10b(1) THEN fails := fails || 'the three keys are not held'::text; END IF;
  -- The 16: exactly what et_pm_reset_permission alone does from the same state ("Updated"), the same tables moved.
  IF s.direct->'answer' IS DISTINCT FROM '{"msg": 1, "value": "Updated"}'::jsonb THEN fails := fails || format('direct answer %s', s.direct->'answer'); END IF;
  IF pg_temp.leg10b() IS DISTINCT FROM s.direct->'leg' THEN fails := fails || 'legacy rows differ from today''s Reset'::text; END IF;
  moved := pg_temp.moved10(s.st, pg_temp.state());
  IF to_jsonb(pg_temp.minus10b(moved, ARRAY['CaseRoleCatalogueGrant', 'CaseRoleRevision', 'CaseRoleLog'])) IS DISTINCT FROM s.direct->'moved'
     OR NOT (ARRAY['CaseRoleCatalogueGrant', 'CaseRoleRevision', 'CaseRoleLog'] <@ moved) THEN
    fails := fails || format('moved %s, today''s Reset moved %s', moved, s.direct->'moved');
  END IF;
  -- The case rows stay, each marked, bOn as it was; jOn = the global on-list (= jRoleOn); detail, coverage agree.
  IF pg_temp.cg10b(1, wit) IS DISTINCT FROM ARRAY['act.view_case_activity:off:follow', 'docs.open_preview:on:follow', 'exp.marked_pdf:on:follow'] THEN
    fails := fails || format('rows %s', pg_temp.cg10b(1, wit));
  END IF;
  after := pg_temp.on10(1, wit);
  IF after IS DISTINCT FROM pg_temp.on9c(wit) OR after IS DISTINCT FROM pg_temp.exp10b(1, wit)
     OR to_jsonb(after) IS DISTINCT FROM pg_temp.det10(1, wit)->'jRoleOn' OR 'exp.marked_pdf' = ANY (after) OR NOT ('act.view_case_activity' = ANY (after)) THEN
    fails := fails || format('jOn %s, global %s', after, pg_temp.on9c(wit));
  END IF;
  -- Nothing of another role or another case: c2 as it was.
  IF pg_temp.rows10('CaseRoleCatalogueGrant', format('NOT ("nCaseid" = %L AND "nRoleid" = %L)', pg_temp.c(1), wit)) IS DISTINCT FROM s.other_rows
     OR pg_temp.det10(2, wit) IS DISTINCT FROM s.d2 THEN
    fails := fails || 'another case or role moved'::text;
  END IF;
  -- Revision + 1, a new cVersion, one log row: the difference of jOn before and after.
  IF (pg_temp.rev10(1, wit)->>'nRev')::int IS DISTINCT FROM (s.rev->>'nRev')::int + 1 OR pg_temp.rev10(1, wit)->>'nUpdateid' IS DISTINCT FROM pg_temp.u(40)::text
     OR r->>'cVersion' = s.d->>'cVersion' THEN
    fails := fails || format('revision %s -> %s', s.rev, pg_temp.rev10(1, wit));
  END IF;
  IF pg_temp.nlog10b() <> s.n + 1 OR pg_temp.last10b(1, wit) IS DISTINCT FROM
     pg_temp.lrow10b(1, wit, 'Witness', 'reset', pg_temp.minus10b(after, s.before), pg_temp.minus10b(s.before, after), 40)
     OR cardinality(pg_temp.minus10b(after, s.before)) = 0 OR cardinality(pg_temp.minus10b(s.before, after)) = 0 THEN
    fails := fails || format('log %s (before %s, after %s)', pg_temp.last10b(1, wit), s.before, after);
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL M01 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS M01 reset of a default role: the 16 exactly as today''s Reset (same rows, same tables), its 3 case rows kept and marked, jOn = its global on-list = jRoleOn, c2 and other roles untouched, revision + 1, one reset log row (jOn after minus before, before minus after), the three keys of et_case_role_save held: OK';
END $$;
-- M01 b: after the reset the role follows the global role: a global change shows in c1 (marked rows read as no row);
--        a page opened before the reset is refused; a save clears the mark of the rows it sets, and only those.
DO $$
DECLARE wit uuid := pg_temp.wi(); old jsonb := (SELECT d FROM t10b_m01); fails text[] := '{}';
BEGIN
  PERFORM pg_temp.gsave10b(wit, ARRAY['exp.marked_pdf'], ARRAY['docs.open_preview']);
  IF NOT ('exp.marked_pdf' = ANY (pg_temp.on10(1, wit))) OR 'docs.open_preview' = ANY (pg_temp.on10(1, wit))
     OR pg_temp.on10(1, wit) IS DISTINCT FROM pg_temp.on9c(wit) OR pg_temp.on10(1, wit) IS DISTINCT FROM pg_temp.exp10b(1, wit) THEN
    fails := fails || format('does not follow: c1 %s, global %s', pg_temp.on10(1, wit), pg_temp.on9c(wit));
  END IF;
  -- A page opened before the reset.
  PERFORM pg_temp.no10('M01b stale', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', wit, 'cVersion', old->>'cVersion', 'jOn', old->'jOn'), 'Changed since you opened it');
  -- A save that sets exp.marked_pdf off (the global value is on) and keeps act.view_case_activity at the global value.
  PERFORM pg_temp.csave10b(40, 1, wit, '{}', ARRAY['exp.marked_pdf']);
  IF pg_temp.cg10b(1, wit) IS DISTINCT FROM ARRAY['act.view_case_activity:off:follow', 'docs.open_preview:on:follow', 'exp.marked_pdf:off'] THEN
    fails := fails || format('after a save %s', pg_temp.cg10b(1, wit));
  END IF;
  -- A save that sets a marked key away from the global value: that row's mark goes, with the value.
  PERFORM pg_temp.csave10b(40, 1, wit, ARRAY['docs.open_preview'], '{}');
  IF pg_temp.cg10b(1, wit) IS DISTINCT FROM ARRAY['act.view_case_activity:off:follow', 'docs.open_preview:on', 'exp.marked_pdf:off']
     OR pg_temp.on10(1, wit) IS DISTINCT FROM pg_temp.exp10b(1, wit) THEN
    fails := fails || format('after a second save %s', pg_temp.cg10b(1, wit));
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL M01b %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS M01b after a reset the role follows later global changes in that case; a page opened before the reset: Changed since you opened it; a save clears the mark of the rows whose value it sets, and only those: OK';
END $$;

-- M02 Reset of a global role in one case (Allow17 9c in c1): as M01.
DO $$
DECLARE id uuid := pg_temp.r10('Allow17 9c');
BEGIN
  PERFORM pg_temp.csave10b(40, 1, id, ARRAY['reader.compare_documents', 'docs.download_files'], '{}');
  IF pg_temp.cg10b(1, id) IS DISTINCT FROM ARRAY['reader.compare_documents:on'] THEN RAISE EXCEPTION 'setup M02: %', pg_temp.cg10b(1, id); END IF;
END $$;
CREATE TEMP TABLE t10b_m02 AS
SELECT pg_temp.on10(1, pg_temp.r10('Allow17 9c')) AS before, pg_temp.direct10b(1, pg_temp.r10('Allow17 9c')) AS direct, pg_temp.nlog10b() AS n;
DO $$
DECLARE s record; id uuid := pg_temp.r10('Allow17 9c'); r jsonb; after text[]; fails text[] := '{}';
BEGIN
  SELECT * INTO s FROM t10b_m02;
  r := pg_temp.rs10b(0, 1, id);
  PERFORM pg_temp.okb('M02', 1, id, r);
  IF pg_temp.leg10b() IS DISTINCT FROM s.direct->'leg' OR s.direct->'answer'->>'value' IS DISTINCT FROM 'Updated' THEN fails := fails || 'legacy rows differ from today''s Reset'::text; END IF;
  after := pg_temp.on10(1, id);
  IF pg_temp.cg10b(1, id) IS DISTINCT FROM ARRAY['reader.compare_documents:on:follow'] OR after IS DISTINCT FROM pg_temp.on9c(id)
     OR to_jsonb(after) IS DISTINCT FROM pg_temp.det10(1, id)->'jRoleOn' OR after IS DISTINCT FROM pg_temp.exp10b(1, id) THEN
    fails := fails || format('rows %s, jOn %s, global %s', pg_temp.cg10b(1, id), after, pg_temp.on9c(id));
  END IF;
  IF pg_temp.nlog10b() <> s.n + 1 OR pg_temp.last10b(1, id) IS DISTINCT FROM
     pg_temp.lrow10b(1, id, 'Allow17 9c', 'reset', pg_temp.minus10b(after, s.before), pg_temp.minus10b(s.before, after), 0) THEN
    fails := fails || format('log %s', pg_temp.last10b(1, id));
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL M02 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS M02 reset of a global role in one case: the 16 as today''s Reset, its case row kept and marked, jOn = its global on-list, one log row: OK';
END $$;

-- M03 Reset of custom roles of the case: Paralegal (based on Default User) and Boss (based on Case Admin) in c1. Set up:
--     Default User gets tr.download_transcript_pdf and reader.compare_documents on globally; Paralegal gets
--     act.use_notification_inbox on and Upload (7) changed in c1.
DO $$
DECLARE par uuid := pg_temp.r10('Paralegal'); up boolean;
BEGIN
  PERFORM pg_temp.gsave10b(pg_temp.du(), ARRAY['tr.download_transcript_pdf', 'reader.compare_documents'], '{}');
  PERFORM pg_temp.gsave10b(pg_temp.ca(), ARRAY['access.edit_global_role_template'], '{}');
  -- Upload (7) turned to the other value than it has now.
  up := 'docs.upload_files' = ANY (pg_temp.on10(1, par));
  PERFORM pg_temp.csave10b(40, 1, par,
            CASE WHEN up THEN ARRAY['act.use_notification_inbox'] ELSE ARRAY['act.use_notification_inbox', 'docs.upload_files'] END,
            CASE WHEN up THEN ARRAY['docs.upload_files'] ELSE '{}'::text[] END);
  PERFORM pg_temp.csave10b(40, 1, pg_temp.r10('Boss'), ARRAY['box.connect_and_test_transmitter'], '{}');
  IF public.et_role_base(par) IS DISTINCT FROM pg_temp.du() OR public.et_role_base(pg_temp.r10('Boss')) IS DISTINCT FROM pg_temp.ca() THEN
    RAISE EXCEPTION 'setup M03: bases';
  END IF;
END $$;
CREATE TEMP TABLE t10b_m03 AS
SELECT pg_temp.on10(1, pg_temp.r10('Paralegal')) AS before, pg_temp.direct10b(1, pg_temp.r10('Paralegal')) AS direct,
       pg_temp.on10(1, pg_temp.r10('Boss')) AS before_boss, pg_temp.nlog10b() AS n;
DO $$
DECLARE s record; par uuid := pg_temp.r10('Paralegal'); boss uuid := pg_temp.r10('Boss'); r jsonb; after text[]; dir jsonb; fails text[] := '{}'; bad text;
BEGIN
  SELECT * INTO s FROM t10b_m03;
  r := pg_temp.rs10b(40, 1, par);
  PERFORM pg_temp.okb('M03 Paralegal', 1, par, r);
  IF pg_temp.leg10b() IS DISTINCT FROM s.direct->'leg' OR s.direct->'answer'->>'value' IS DISTINCT FROM 'Updated' THEN fails := fails || 'Paralegal legacy rows differ from today''s Reset'::text; END IF;
  -- 169 explicit rows, none marked, each = the base's global value (no global row = off).
  SELECT string_agg(c."cKey", ', ') INTO bad FROM public."PermissionCatalogue" c
   WHERE c."nPMid" IS NULL AND (SELECT k."bOn" FROM public."CaseRoleCatalogueGrant" k
                                  WHERE k."nCaseid" = pg_temp.c(1) AND k."nRoleid" = par AND k."cKey" = c."cKey" AND NOT k."bFollow")
                               IS DISTINCT FROM COALESCE((SELECT g."bOn" FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = pg_temp.du() AND g."cKey" = c."cKey"), false);
  IF bad IS NOT NULL OR (SELECT count(*) FROM public."CaseRoleCatalogueGrant" k WHERE k."nCaseid" = pg_temp.c(1) AND k."nRoleid" = par) <> 169 THEN
    fails := fails || format('Paralegal rows: %s', bad);
  END IF;
  after := pg_temp.on10(1, par);
  IF after IS DISTINCT FROM pg_temp.on9c(pg_temp.du()) OR after IS DISTINCT FROM pg_temp.exp10b(1, par) OR pg_temp.det10(1, par)->'jRoleOn' <> 'null'
     OR NOT ('tr.download_transcript_pdf' = ANY (after)) OR 'act.use_notification_inbox' = ANY (after) THEN
    fails := fails || format('Paralegal jOn %s, Default User global %s', after, pg_temp.on9c(pg_temp.du()));
  END IF;
  IF pg_temp.nlog10b() <> s.n + 1 OR pg_temp.last10b(1, par) IS DISTINCT FROM
     pg_temp.lrow10b(1, par, pg_temp.nm9c(par), 'reset', pg_temp.minus10b(after, s.before), pg_temp.minus10b(s.before, after), 40) THEN
    fails := fails || format('Paralegal log %s', pg_temp.last10b(1, par));
  END IF;
  -- A later global change of Default User does not move Paralegal in c1 (explicit rows).
  PERFORM pg_temp.gsave10b(pg_temp.du(), '{}', ARRAY['tr.download_transcript_pdf']);
  IF pg_temp.on10(1, par) IS DISTINCT FROM after THEN fails := fails || 'Paralegal followed a later global change of its base'::text; END IF;
  -- Boss (based on Case Admin): the same against Case Admin.
  dir := pg_temp.direct10b(1, boss);
  r := pg_temp.rs10b(40, 1, boss);
  PERFORM pg_temp.okb('M03 Boss', 1, boss, r);
  after := pg_temp.on10(1, boss);
  IF pg_temp.leg10b() IS DISTINCT FROM dir->'leg' OR after IS DISTINCT FROM pg_temp.on9c(pg_temp.ca())
     OR NOT ('access.edit_global_role_template' = ANY (after)) OR 'box.connect_and_test_transmitter' = ANY (after)
     OR (SELECT count(*) FROM public."CaseRoleCatalogueGrant" k WHERE k."nCaseid" = pg_temp.c(1) AND k."nRoleid" = boss AND NOT k."bFollow") <> 169
     OR pg_temp.last10b(1, boss) IS DISTINCT FROM pg_temp.lrow10b(1, boss, 'Boss', 'reset', pg_temp.minus10b(after, s.before_boss), pg_temp.minus10b(s.before_boss, after), 40) THEN
    fails := fails || format('Boss jOn %s, Case Admin global %s, log %s', after, pg_temp.on9c(pg_temp.ca()), pg_temp.last10b(1, boss));
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL M03 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS M03 reset of custom roles of the case (based on Default User, on Case Admin): the 16 as today''s Reset, 169 explicit rows = the base''s global values (none marked), jOn = the base''s global on-list, one log row each; a later global change of the base does not move them: OK';
END $$;

-- M04 Reset of a role with no case row whose 16 are its template already (Expert Witness in c2): Reset, no case row
--     written, revision + 1, one log row with empty lists, the 16 as today's Reset (nothing).
CREATE TEMP TABLE t10b_m04 AS
SELECT pg_temp.direct10b(2, 'e286a210-e979-4491-a537-c8021976f657'::uuid) AS direct, pg_temp.ver10(2, 'e286a210-e979-4491-a537-c8021976f657'::uuid) AS v,
       pg_temp.state() AS st, pg_temp.nlog10b() AS n;
DO $$
DECLARE s record; ew uuid := 'e286a210-e979-4491-a537-c8021976f657'; r jsonb; moved text[];
BEGIN
  SELECT * INTO s FROM t10b_m04;
  IF pg_temp.cg10b(2, ew) <> '{}' OR pg_temp.rev10(2, ew) IS NOT NULL OR pg_temp.den10(2, ew) IS DISTINCT FROM public.et_role_template(ew) THEN RAISE EXCEPTION 'setup M04'; END IF;
  r := pg_temp.rs10b(42, 2, ew);
  PERFORM pg_temp.okb('M04', 2, ew, r);
  moved := pg_temp.moved10(s.st, pg_temp.state());
  IF pg_temp.leg10b() IS DISTINCT FROM s.direct->'leg' OR pg_temp.cg10b(2, ew) <> '{}' OR (pg_temp.rev10(2, ew)->>'nRev')::int IS DISTINCT FROM 1
     OR r->>'cVersion' = s.v OR r->>'cVersion' !~ '^1\.' OR pg_temp.nlog10b() <> s.n + 1
     OR pg_temp.last10b(2, ew) IS DISTINCT FROM pg_temp.lrow10b(2, ew, 'Expert Witness', 'reset', '{}', '{}', 42)
     OR to_jsonb(pg_temp.minus10b(moved, ARRAY['CaseRoleRevision', 'CaseRoleLog'])) IS DISTINCT FROM s.direct->'moved' THEN
    RAISE EXCEPTION 'FAIL M04 rows %, revision %, log %, moved % (today''s Reset moved %)', pg_temp.cg10b(2, ew), pg_temp.rev10(2, ew), pg_temp.last10b(2, ew), moved, s.direct->'moved';
  END IF;
  RAISE NOTICE 'PASS M04 reset of a role with no case row whose 16 are its template: Reset, no row added, revision 1 (cVersion moved), one log row with empty lists, the legacy rows as today''s Reset leaves them: OK';
END $$;

-- M05 Reset in a never-seeded case (Witness in c5): the case is seeded exactly as today's Reset seeds it, the other
--     roles' cVersion in c5 does not move, one log row with empty lists (the template read before is the template now).
CREATE TEMP TABLE t10b_m05 AS
SELECT pg_temp.direct10b(5, pg_temp.wi()) AS direct, pg_temp.ver10(5, pg_temp.du()) AS vdu, pg_temp.ver10(5, pg_temp.r10('Deny17 9c')) AS vg,
       pg_temp.on10(5, pg_temp.wi()) AS before;
DO $$
DECLARE s record; wit uuid := pg_temp.wi(); r jsonb;
BEGIN
  SELECT * INTO s FROM t10b_m05;
  IF public.et_case_seeded(pg_temp.c(5)) THEN RAISE EXCEPTION 'setup M05: c5 seeded'; END IF;
  r := pg_temp.rs10b(0, 5, wit);
  PERFORM pg_temp.okb('M05', 5, wit, r);
  IF NOT public.et_case_seeded(pg_temp.c(5)) OR pg_temp.leg10b() IS DISTINCT FROM s.direct->'leg'
     OR pg_temp.ver10(5, pg_temp.du()) IS DISTINCT FROM s.vdu OR pg_temp.ver10(5, pg_temp.r10('Deny17 9c')) IS DISTINCT FROM s.vg
     OR pg_temp.on10(5, wit) IS DISTINCT FROM s.before
     OR pg_temp.last10b(5, wit) IS DISTINCT FROM pg_temp.lrow10b(5, wit, 'Witness', 'reset', '{}', '{}', 0) THEN
    RAISE EXCEPTION 'FAIL M05 seeded %, log %', public.et_case_seeded(pg_temp.c(5)), pg_temp.last10b(5, wit);
  END IF;
  RAISE NOTICE 'PASS M05 a never-seeded case: seeded exactly as today''s Reset seeds it, the other roles'' cVersion unchanged, one log row with empty lists: OK';
END $$;

-- M06 refusals in order, nothing written each time.
DO $$
DECLARE wit uuid := pg_temp.wi(); par uuid := pg_temp.r10('Paralegal'); r jsonb; n int;
        ok jsonb := jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.wi());
BEGIN
  -- Not allowed first, whatever else is wrong: a member, an inactive Case Admin, a Case Admin of another case, a person
  -- in no case; a missing or malformed nMasterid.
  FOREACH n IN ARRAY ARRAY[43, 41, 42, 9] LOOP
    PERFORM pg_temp.nob(format('M06 u%s', n), n, ok, 'Not allowed');
  END LOOP;
  PERFORM pg_temp.nob('M06 not allowed + malformed role', 43, ok || '{"nRoleid": "x"}', 'Not allowed');
  PERFORM pg_temp.nob('M06 not allowed + no case', 43, ok - 'nCaseid', 'Not allowed');
  PERFORM pg_temp.nob('M06 without nMasterid', 0, jsonb_build_object('nMasterid', NULL) || ok, 'Not allowed');
  PERFORM pg_temp.nob('M06 malformed nMasterid', 0, jsonb_build_object('nMasterid', 'x') || ok, 'Not allowed');
  -- Invalid request.
  PERFORM pg_temp.nob('M06 no case', 0, ok - 'nCaseid', 'Invalid request');
  PERFORM pg_temp.nob('M06 malformed case', 0, ok || '{"nCaseid": "x"}', 'Invalid request');
  PERFORM pg_temp.nob('M06 unknown case', 0, ok || jsonb_build_object('nCaseid', pg_temp.c(9)), 'Invalid request');
  r := pg_temp.nob('M06 no role', 40, ok - 'nRoleid', 'Invalid request');
  IF r->'nRoleid' <> 'null' THEN RAISE EXCEPTION 'FAIL M06 refusal row %', r; END IF;
  PERFORM pg_temp.nob('M06 malformed role', 40, ok || '{"nRoleid": "x"}', 'Invalid request');
  PERFORM pg_temp.nob('M06 empty role', 40, ok || '{"nRoleid": ""}', 'Invalid request');
  -- Role not found: a case role of c1 in c2, a removed global role, a removed case role, an unknown id.
  r := pg_temp.nob('M06 a case role of c1 in c2', 0, jsonb_build_object('nCaseid', pg_temp.c(2), 'nRoleid', par), 'Role not found');
  IF r->>'nRoleid' IS DISTINCT FROM par::text THEN RAISE EXCEPTION 'FAIL M06 refusal row %', r; END IF;
  PERFORM pg_temp.nob('M06 removed global role', 40, ok || jsonb_build_object('nRoleid', pg_temp.r10('Gone 9c')), 'Role not found');
  PERFORM pg_temp.nob('M06 removed case role', 40, ok || jsonb_build_object('nRoleid', pg_temp.r10('Clerk 10')), 'Role not found');
  PERFORM pg_temp.nob('M06 unknown role', 40, ok || jsonb_build_object('nRoleid', gen_random_uuid()), 'Role not found');
  RAISE NOTICE 'PASS M06 refusals in order (Not allowed, Invalid request, Role not found), each a { msg, value, nRoleid, cVersion null } row, nothing written each time: OK';
END $$;

-- M07 while another session holds the global key: Roles are being updated, try again (after Not allowed and Invalid
--     request, before Role not found), nothing written. The reads take no lock and still answer.
DO $$
DECLARE busy text := 'Roles are being updated, try again'; t0 timestamptz; secs numeric; wit uuid := pg_temp.wi();
        ok jsonb := jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.wi());
BEGIN
  PERFORM t9c.dblink_connect('t10b', format('host=127.0.0.1 port=25433 dbname=%s user=postgres', current_database()));
  PERFORM t9c.dblink_exec('t10b', 'BEGIN');
  PERFORM * FROM t9c.dblink('t10b', 'SELECT 1 FROM (SELECT pg_advisory_xact_lock(hashtextextended(''et_global_roles'', 0))) s') AS t(x int);
  t0 := clock_timestamp();
  PERFORM pg_temp.nob('M07 reset', 40, ok, busy);
  secs := extract(epoch FROM clock_timestamp() - t0);
  IF secs < 1.5 OR secs > 6 THEN RAISE EXCEPTION 'FAIL M07 gave up after % s (expected about 2 s)', secs; END IF;
  PERFORM pg_temp.nob('M07 removed role while busy', 40, ok || jsonb_build_object('nRoleid', pg_temp.r10('Gone 9c')), busy);
  PERFORM pg_temp.nob('M07 no role while busy', 40, ok - 'nRoleid', 'Invalid request');
  PERFORM pg_temp.nob('M07 member while busy', 43, ok, 'Not allowed');
  IF pg_temp.det10(1, wit, 40)->>'value' IS DISTINCT FROM 'Detail' OR pg_temp.cov10(1, 40)->0 ? 'msg' THEN RAISE EXCEPTION 'FAIL M07 a read waited or refused'; END IF;
  PERFORM t9c.dblink_exec('t10b', 'ROLLBACK');
  PERFORM t9c.dblink_disconnect('t10b');
  RAISE NOTICE 'PASS M07 global key held elsewhere: Roles are being updated, try again after about % s (after Not allowed and Invalid request, before Role not found), nothing written; detail and coverage still answer: OK', round(secs, 1);
END $$;

-- M08 a refusal of the inner call: a stand-in et_pm_reset_permission that writes a "RolePermission" row and then answers
--     { -1, 'Stand-in refused' }: the reset answers that refusal and nothing is written (the stand-in's row included).
--     The real body is put back afterwards.
CREATE TEMP TABLE t10b_m08 AS SELECT pg_temp.src('public.et_pm_reset_permission(json, refcursor)') AS was;
SELECT pg_temp.set_body('public.et_pm_reset_permission(json, refcursor)', $stub$
BEGIN
  INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "dModifydt")
  VALUES ((parameter->>'nCaseid')::uuid, 3, (parameter->>'nRoleid')::uuid, now());
  OPEN ref1 FOR SELECT -1 AS msg, 'Stand-in refused'::text AS value;
  RETURN NEXT ref1;
END $stub$);
DO $$
DECLARE r jsonb;
BEGIN
  r := pg_temp.nob('M08', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.r10('Boss')), 'Stand-in refused');
  IF r->>'nRoleid' IS DISTINCT FROM pg_temp.r10('Boss')::text THEN RAISE EXCEPTION 'FAIL M08 row %', r; END IF;
  RAISE NOTICE 'PASS M08 the inner call refused after writing: its refusal answered, nothing written (one block): OK';
END $$;
SELECT pg_temp.set_body('public.et_pm_reset_permission(json, refcursor)', (SELECT was FROM t10b_m08));
DO $$ BEGIN
  IF pg_temp.h('public.et_pm_reset_permission(json, refcursor)') IS DISTINCT FROM 'bea9107e9cefb26fc01d914f1b82efe4' THEN RAISE EXCEPTION 'FAIL M08 the real body is not back'; END IF;
END $$;

-- V01 detail, coverage and version read a marked row as no row: for every role valid in c1, jOn = the rule computed here,
--     coverage counts per heading = that rule, and a role with marked rows (Witness, Allow17 9c) among them.
CREATE TEMP TABLE t10b_v01 AS
SELECT r."nRoleid" AS id, r."cRole"::text AS name, pg_temp.exp10b(1, r."nRoleid") AS keys
  FROM public."RoleMaster" r WHERE public.et_role_valid_for_case(r."nRoleid", pg_temp.c(1));
DO $$
DECLARE rows jsonb := pg_temp.cov10(1, 40); bad text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant" k WHERE k."nCaseid" = pg_temp.c(1) AND k."bFollow")
     OR NOT EXISTS (SELECT 1 FROM t10b_v01 v WHERE v.id = pg_temp.wi()) THEN
    RAISE EXCEPTION 'setup V01: no marked row, or Witness missing';
  END IF;
  SELECT string_agg(v.name, ', ') INTO bad FROM t10b_v01 v
   WHERE pg_temp.on10(1, v.id) IS DISTINCT FROM v.keys OR public.et_case_role_on(pg_temp.c(1), v.id) IS DISTINCT FROM v.keys;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL V01 detail differs from the rule for %', bad; END IF;
  SELECT string_agg(DISTINCT e->>'nRoleid', ', ') INTO bad FROM jsonb_array_elements(rows) e
   WHERE (e->>'nOn')::int IS DISTINCT FROM (SELECT count(*)::int FROM public."PermissionCatalogue" c, t10b_v01 v
                                             WHERE v.id = (e->>'nRoleid')::uuid AND c."cHeading" = e->>'cHeading' AND c."cKey" = ANY (v.keys));
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL V01 coverage differs from the rule for %', bad; END IF;
  IF (SELECT count(*) FROM (SELECT DISTINCT e->>'nRoleid', e->>'cHeading' FROM jsonb_array_elements(rows) e) x)
     <> (SELECT count(DISTINCT (v.id, c."cHeading")) FROM t10b_v01 v JOIN public."PermissionCatalogue" c ON c."cKey" = ANY (v.keys)) THEN
    RAISE EXCEPTION 'FAIL V01 coverage lists other roles or headings';
  END IF;
  RAISE NOTICE 'PASS V01 detail, et_case_role_on and coverage follow the marked-row rule computed independently, for every role valid in c1: OK';
END $$;

-- AO "CaseRoleLog" is append only: no function updates, deletes or truncates it; only the save and the reset insert.
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(p.oid::regprocedure::text, ', ') INTO bad FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prosrc ~* '(update|delete\s+from|truncate)\s+(table\s+)?(public\.)?"?CaseRoleLog';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL AO % change "CaseRoleLog"', bad; END IF;
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text) INTO bad FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.prosrc ~* 'CaseRoleLog';
  IF bad IS DISTINCT FROM 'et_case_role_reset(json,refcursor), et_case_role_save(json,refcursor)' THEN RAISE EXCEPTION 'FAIL AO "CaseRoleLog" is used by %', bad; END IF;
  RAISE NOTICE 'PASS AO "CaseRoleLog" is append only: only et_case_role_save and et_case_role_reset use it, and none updates, deletes or truncates it: OK';
END $$;

-- D1 the rollback.
-- 2026-12-10's rollback is refused while this migration is loaded (its drift guard and release order), nothing changed.
SELECT set_config('etabella.drop_case_role_catalogue', 'yes', false) AS drop_setting;
CALL pg_temp.mark('10b D1 10');
\echo 'D1 10: loading 2026-12-10''s down script while this migration is loaded. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1 10: end of the expected ERROR lines.'
SELECT set_config('etabella.drop_case_role_catalogue', '', false) AS drop_setting;
CALL pg_temp.same('10b D1 10', '2026-12-10''s down while this migration is loaded: refused, nothing changed');
-- G over a body that is not the up script's: refused, nothing changed.
SELECT set_config('etabella.drop_case_role_reset_log', 'yes', false) AS drop_setting;
CALL pg_temp.mark('10b D1 G', 'public.et_case_role_reset(json, refcursor)');
\echo 'D1 G: loading the down script over a changed et_case_role_reset. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.down.sql
\set ON_ERROR_STOP on
\echo 'D1 G: end of the expected ERROR lines.'
CALL pg_temp.same('10b D1 G', 'down over a changed body: refused, nothing changed');
-- RO while another function reads the log: refused. The stand-in is dropped afterwards (a function this test created).
CREATE FUNCTION public.zz_test_crl_reader() RETURNS bigint LANGUAGE sql AS $$ SELECT count(*) FROM public."CaseRoleLog" $$;
CALL pg_temp.mark('10b D1 RO');
\echo 'D1 RO: loading the down script while another function reads "CaseRoleLog". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.down.sql
\set ON_ERROR_STOP on
\echo 'D1 RO: end of the expected ERROR lines.'
CALL pg_temp.same('10b D1 RO', 'down while another function reads "CaseRoleLog": refused, nothing changed');
DROP FUNCTION public.zz_test_crl_reader();
-- Without the session setting, and with 'no': refused.
SELECT set_config('etabella.drop_case_role_reset_log', '', false) AS drop_setting;
CALL pg_temp.mark('10b D1 none');
\echo 'D1: loading the down script without etabella.drop_case_role_reset_log. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('10b D1 none', 'down without the session setting: refused, nothing changed');
SELECT set_config('etabella.drop_case_role_reset_log', 'no', false) AS drop_setting;
CALL pg_temp.mark('10b D1 no');
\echo 'D1: loading the down script with etabella.drop_case_role_reset_log = no. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('10b D1 no', 'down with the session setting set to no: refused, nothing changed');
-- With the setting: the 2026-12-10 bodies back, the function, the table and the column gone, no other row changed (the
-- rows of "CaseRoleCatalogueGrant" as they were, without the column).
CREATE TEMP TABLE t10b_before_down AS
SELECT pg_temp.state() AS st,
       (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM (SELECT k."nCaseid", k."nRoleid", k."cKey", k."bOn", k."dUpdateDt" FROM public."CaseRoleCatalogueGrant" k) x) AS crg;
SELECT set_config('etabella.drop_case_role_reset_log', 'yes', false) AS drop_setting;
\ir 2026-12-10b_case_role_reset_log.down.sql
SELECT set_config('etabella.drop_case_role_reset_log', '', false) AS drop_setting;
DO $$
DECLARE b jsonb := (SELECT st FROM t10b_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  IF to_regprocedure('public.et_case_role_reset(json, refcursor)') IS NOT NULL OR to_regclass('public."CaseRoleLog"') IS NOT NULL
     OR EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow') THEN
    RAISE EXCEPTION 'FAIL D1 the function, the table or the column is still there';
  END IF;
  SELECT string_agg(f.sig, '; ') INTO bad FROM t10b_fn f WHERE f.old IS NOT NULL AND pg_temp.h(f.sig) IS DISTINCT FROM f.old;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 not the 2026-12-10 body: %', bad; END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t10b_pre t) THEN
    RAISE EXCEPTION 'FAIL D1 the functions are not as before U01: %', pg_temp.diff((SELECT t.st FROM t10b_pre t), st);
  END IF;
  IF (st->'rows') - 'CaseRoleCatalogueGrant' IS DISTINCT FROM (b->'rows') - 'CaseRoleLog' - 'CaseRoleCatalogueGrant'
     OR (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM (SELECT k."nCaseid", k."nRoleid", k."cKey", k."bOn", k."dUpdateDt" FROM public."CaseRoleCatalogueGrant" k) x)
        IS DISTINCT FROM (SELECT crg FROM t10b_before_down) THEN
    RAISE EXCEPTION 'FAIL D1 the down script changed a row: %', pg_temp.diff(b, st);
  END IF;
  -- The 2026-12-10 functions answer again (a marked row now reads as a row: see the down script's warning).
  IF pg_temp.det10(1, pg_temp.wi())->>'value' IS DISTINCT FROM 'Detail' THEN RAISE EXCEPTION 'FAIL D1 detail after the rollback'; END IF;
  RAISE NOTICE 'PASS D1 down with the session setting: et_case_role_on / et_case_role_save are 2026-12-10''s again, et_case_role_reset, "CaseRoleLog" and "bFollow" gone, every function hash as before U01, no other row changed: OK';
END $$;

-- D2 2026-12-10 rolled back too: the up script is refused (it needs 2026-12-10 first) and changes nothing; 2026-12-10 up
--    again; then the up script again: the same hashes as after U01, the log empty, no other row changed.
SELECT set_config('etabella.drop_case_role_catalogue', 'yes', false) AS drop_setting;
\ir 2026-12-10_case_role_catalogue.down.sql
SELECT set_config('etabella.drop_case_role_catalogue', '', false) AS drop_setting;
CALL pg_temp.mark('10b D2 needs 10');
\echo 'D2: loading the up script without 2026-12-10. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10b_case_role_reset_log.up.sql
\set ON_ERROR_STOP on
\echo 'D2: end of the expected ERROR lines.'
CALL pg_temp.same('10b D2 needs 10', 'up without 2026-12-10: refused, nothing changed');
\ir 2026-12-10_case_role_catalogue.up.sql
CREATE TEMP TABLE t10b_before_d2 AS SELECT pg_temp.state() AS st;
\ir 2026-12-10b_case_role_reset_log.up.sql
DO $$
DECLARE b jsonb := (SELECT st FROM t10b_before_d2); bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10b_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t10b_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from after U01'; END IF;
  IF EXISTS (SELECT 1 FROM public."CaseRoleLog") OR (pg_temp.state()->'rows') - 'CaseRoleLog' IS DISTINCT FROM b->'rows' THEN RAISE EXCEPTION 'FAIL D2 the up script changed a row'; END IF;
  RAISE NOTICE 'PASS D2 without 2026-12-10 the up script is refused; after 2026-12-10 again: the same hashes as after U01, the log empty, no other row changed: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-10b_case_role_reset_log (PRE G0 G1a G1b G1c G1d G2 G3a G3b U01 L01 M01 M01b M02 M03 M04 M05 M06 M07 M08 V01 AO D1 D2): OK'
