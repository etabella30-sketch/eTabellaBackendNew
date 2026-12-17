-- 2026-12-09c_role_catalogue.test.sql
--
-- Scratch-database test of 2026-12-09c_role_catalogue.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). The guard is the one of 2026-12-08d_team_permission_override.test.sql, which
--     2026-12-09b_teamsetup_changed_rows.test.sql loads first; this file loads 2026-12-09b's test first, so the fixture
--     is built, every migration up to 2026-12-09b is loaded in release order, their checks run and the database is left
--     migrated. Helpers used from that fixture: pg_temp.u, c, du, ca, one, call, state, diff, h, tmd5, mark, same.
--   * Then this file tests:
--       G0   the up script with etabella.expected_database naming another database: refused, state unchanged;
--       G1a  the up script over a foreign body of et_global_rolebuilder: refused, the body kept;
--       G1b  the same for et_global_role_template;
--       G1c  a function named et_pm_catalogue already exists with another body: refused, kept;
--       G2   a table "PermissionCatalogue" already exists while none of the four functions does: refused, kept;
--       U01  the up script: 3 new tables, 4 new functions (each with its hash), every pre-existing table's rows and every
--            pre-existing function hash identical to before; a second run changes nothing;
--       C01  "PermissionCatalogue": 185 rows, 12 headings, 59 sensitive, nPMid on 16 rows = 1..16, no label says
--            "annotat", nOrder 1..185 without gaps, the named keys;
--       C02  et_pm_catalogue: a super admin gets 185 rows in nOrder; a non-admin and a missing nMasterid: Not allowed;
--       D01  et_global_role_detail of Default User before any save; its refusals in order;
--       S01  save create Blank;   S02  save create from Case Admin;   S03  save edit (add, drop, rename);
--       S03b save edit with jOn as a JSON string, one legacy module allowed (the template changes); unchanged grant rows
--            are not written again;
--       S04  save edit with the OLD cVersion: Changed since you opened it, the current cVersion, nothing written;
--       S05  save edit of a default role with another cRole: Saved, the name unchanged; a 200-character purpose;
--       S06  refusals in order, nothing written each time;
--       B01  while another session holds the global key: Roles are being updated, try again (after Unknown permission,
--            before Role not found), nothing written;
--       S07  the rows of every role that existed before S01 and every case's RolePermission / UserPermission rows are
--            identical before and after S01-S06 and B01;
--       V01  et_global_role_coverage;
--       R01  remove S02's role with et_global_rolebuilder 'D': its RoleDetail and grant rows stay, detail answers Role not
--            found, coverage no longer lists it;
--       D1   the rollback: refused over a changed body (G3), while another function reads a table it drops (RO), without
--            the session setting and with 'no'; with it: 4 functions and 3 tables gone, every function hash as before U01,
--            no other row changed;
--       D2   the up script again: the same function hashes as after U01, 185 rows.
--       P17  (final review I1) a 17th "PermissionModule" row the catalogue does not list, added after D2: an edit keeps the
--            role's denial of it (also a purpose-only edit), a create keeps the copied role's denial, a create from Blank
--            denies it; a role that allows it keeps it allowed;
--       G4   the up script again while that module 17 has no catalogue row: refused with "Drift" naming 17, nothing
--            changed.
--   * B01 needs the dblink extension (installed in this test's own schema t9c, so the public-schema state helpers do not
--     see it): a second session to this scratch database holds the global key.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-09c_role_catalogue.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-09b_teamsetup_changed_rows.test.sql
\echo '---- 2026-12-09c_role_catalogue: the fixture is ready (2026-12-09b test passed) ----'

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The functions and tables of this migration, and the hashes its scripts expect (the same literals as in the up and
-- down scripts).
CREATE TEMP TABLE t9c_fn (sig text PRIMARY KEY, own text NOT NULL);
INSERT INTO t9c_fn VALUES
  ('public.et_pm_catalogue(json, refcursor)',          '28823957c0e070bfe3c0194aa9b28e94'),
  ('public.et_global_role_detail(json, refcursor)',    '5e6b1d995a244c97fde0b658ace81d28'),
  ('public.et_global_role_coverage(json, refcursor)',  'e0488ef9ba68479e8478e2b140406c51'),
  ('public.et_global_role_save(json, refcursor)',      'd1775de6e43680139dc4b96bfdc07efe');
CREATE TEMP TABLE t9c_tab (t text PRIMARY KEY);
INSERT INTO t9c_tab VALUES ('PermissionCatalogue'), ('RoleCatalogueGrant'), ('RoleDetail');

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it (pg_temp.one / call).
-- pr9c(): Presenter, a default role.
CREATE FUNCTION pg_temp.pr9c() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'dd234aaf-82bb-475c-a5e4-777f6a347039'::uuid $$;
-- sv9c(body): et_global_role_save by the super admin u0 (body may override nMasterid): the one row it answers.
CREATE FUNCTION pg_temp.sv9c(body jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_global_role_save', jsonb_build_object('nMasterid', pg_temp.u(0)) || body) $$;
-- det9c(role[, actor]): et_global_role_detail: the one row it answers.
CREATE FUNCTION pg_temp.det9c(p_role uuid, actor int DEFAULT 0) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_global_role_detail', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nRoleid', p_role)) $$;
-- on9c(role): the keys detail answers in jOn, in the order it answers them.
CREATE FUNCTION pg_temp.on9c(p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x.e ORDER BY x.n), '{}') FROM jsonb_array_elements_text(pg_temp.det9c(p_role)->'jOn') WITH ORDINALITY x(e, n) $$;
-- al9c(role): the legacy modules its template allows (1..16 without et_role_template), ascending.
CREATE FUNCTION pg_temp.al9c(p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(m ORDER BY m), '{}') FROM generate_series(1, 16) m WHERE NOT (m = ANY (public.et_role_template(p_role))) $$;
-- lg9c(role): the role's "GlobalRoleLog" actions, oldest first ('' when none).
CREATE FUNCTION pg_temp.lg9c(p_role uuid) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(l."cAction", '' ORDER BY l."nLogid"), '') FROM public."GlobalRoleLog" l WHERE l."nRoleid" = p_role $$;
-- gb9c(role): the role's "GlobalRole" base.   nm9c(role): its "RoleMaster" name.
CREATE FUNCTION pg_temp.gb9c(p_role uuid) RETURNS uuid LANGUAGE sql AS $$ SELECT g."nBaseRoleid" FROM public."GlobalRole" g WHERE g."nRoleid" = p_role $$;
CREATE FUNCTION pg_temp.nm9c(p_role uuid) RETURNS text LANGUAGE sql AS $$ SELECT r."cRole"::text FROM public."RoleMaster" r WHERE r."nRoleid" = p_role $$;
-- The next helpers read this migration's tables, which do not exist yet: not checked at creation.
SET check_function_bodies = off;
-- keys9c(pms): the catalogue keys of these legacy modules, in catalogue order.   ord9c(keys): these keys in catalogue order.
CREATE FUNCTION pg_temp.keys9c(pms int[]) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}') FROM public."PermissionCatalogue" c WHERE c."nPMid" = ANY (pms) $$;
CREATE FUNCTION pg_temp.ord9c(k text[]) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}') FROM public."PermissionCatalogue" c WHERE c."cKey" = ANY (k) $$;
-- gr9c(role): the role's "RoleCatalogueGrant" rows as 'key:on|off', by key.   grj9c(role): the same rows whole.
CREATE FUNCTION pg_temp.gr9c(p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(g."cKey" || ':' || CASE WHEN g."bOn" THEN 'on' ELSE 'off' END ORDER BY g."cKey"), '{}')
    FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = p_role $$;
CREATE FUNCTION pg_temp.grj9c(p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(to_jsonb(g) ORDER BY g."cKey"), '[]') FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = p_role $$;
-- rd9c(role): the role's "RoleDetail" row (NULL when none).
CREATE FUNCTION pg_temp.rd9c(p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT to_jsonb(d) FROM public."RoleDetail" d WHERE d."nRoleid" = p_role $$;
-- ver9c(role): the version as the brief defines it, computed here independently of the functions.
CREATE FUNCTION pg_temp.ver9c(p_role uuid) RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT COALESCE(max(l."nLogid"), 0) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = p_role)::text || '.'
      || COALESCE((SELECT d."nRev" FROM public."RoleDetail" d WHERE d."nRoleid" = p_role), 0)::text $$;
SET check_function_bodies = on;
-- no9c(label, body, value): a refused save: one row { msg -1, value, nRoleid, cVersion } and NOTHING written anywhere.
CREATE FUNCTION pg_temp.no9c(p_label text, body jsonb, p_value text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE before jsonb := pg_temp.state(); r jsonb;
BEGIN
  r := pg_temp.sv9c(body);
  IF r->>'msg' IS DISTINCT FROM '-1' OR r->>'value' IS DISTINCT FROM p_value
     OR (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(r) k) IS DISTINCT FROM ARRAY['cVersion', 'msg', 'nRoleid', 'value'] THEN
    RAISE EXCEPTION 'FAIL % % -> % (expected msg -1, value %)', p_label, body, r, p_value;
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL % refused but changed something: %', p_label, pg_temp.diff(before, pg_temp.state()); END IF;
  RETURN r;
END $$;
-- The roles of the test, by name.
CREATE TEMP TABLE t9c_role (name text PRIMARY KEY, id uuid NOT NULL, ver text);
CREATE FUNCTION pg_temp.r9c(p_name text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE x uuid; BEGIN SELECT id INTO STRICT x FROM t9c_role WHERE name = p_name; RETURN x; END $$;

-- The state before this migration's up script ever ran.
CREATE TEMP TABLE t9c_pre AS SELECT pg_temp.state() AS st;

-- G0 the up script with etabella.expected_database naming another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('9c G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('9c G0', 'wrong database: refused, nothing changed');

-- G1a / G1b one of the two functions the save calls holds a foreign body (a hand edit, a later migration): refused,
-- the body kept (pg_temp.same puts the fixture's text back afterwards).
CALL pg_temp.mark('9c G1a', 'public.et_global_rolebuilder(json, refcursor)');
\echo 'G1a: loading the up script over a hand-edited et_global_rolebuilder. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('9c G1a', 'up over a foreign et_global_rolebuilder: refused, the body kept, nothing created');
CALL pg_temp.mark('9c G1b', 'public.et_global_role_template(json, refcursor)');
\echo 'G1b: loading the up script over a hand-edited et_global_role_template. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('9c G1b', 'up over a foreign et_global_role_template: refused, the body kept, nothing created');

-- G1c a function named et_pm_catalogue already exists with another body: refused, kept. Dropped afterwards (a function
--     this test created; no data).
CREATE FUNCTION public.et_pm_catalogue(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $$ BEGIN RETURN ref; END $$;
CALL pg_temp.mark('9c G1c');
\echo 'G1c: loading the up script over a foreign et_pm_catalogue. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('9c G1c', 'up over a foreign et_pm_catalogue: refused, the foreign body kept, nothing created');
DROP FUNCTION public.et_pm_catalogue(json, refcursor);

-- G2 a table "PermissionCatalogue" already exists while none of the four functions does (someone else's table, a
--    half-done run): refused, the table kept. Dropped afterwards (an empty table this test created).
CREATE TABLE public."PermissionCatalogue" (x int);
CALL pg_temp.mark('9c G2');
\echo 'G2: loading the up script while a table "PermissionCatalogue" already exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('9c G2', 'up while the table exists and the functions do not: refused, nothing changed');
DROP TABLE public."PermissionCatalogue";
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9c_pre) THEN
    RAISE EXCEPTION 'FAIL G the guard tests left something behind: %', pg_temp.diff((SELECT st FROM t9c_pre), pg_temp.state());
  END IF;
END $$;

-- U01 the up script: 3 new tables, 4 new functions with their hashes; every pre-existing function hash and every
--     pre-existing table's rows identical to before; a second run changes nothing.
\ir 2026-12-09c_role_catalogue.up.sql
DO $$
DECLARE pre jsonb := (SELECT st FROM t9c_pre); now_st jsonb := pg_temp.state(); bad text; cols text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t9c_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 function hashes: %', bad; END IF;
  SELECT string_agg(e.key, ', ') INTO bad
    FROM jsonb_each(pre->'bodies') e WHERE e.value IS DISTINCT FROM now_st->'bodies'->e.key;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 a pre-existing function changed or went: %', bad; END IF;
  SELECT string_agg(e.key, ', ') INTO bad
    FROM jsonb_each(now_st->'bodies') e
   WHERE NOT (pre->'bodies' ? e.key) AND NOT EXISTS (SELECT 1 FROM t9c_fn f WHERE to_regprocedure(f.sig) = to_regprocedure(e.key));
  IF bad IS NOT NULL OR (SELECT count(*) FROM jsonb_object_keys(now_st->'bodies')) <> (SELECT count(*) FROM jsonb_object_keys(pre->'bodies')) + 4 THEN
    RAISE EXCEPTION 'FAIL U01 another function was created: %', bad;
  END IF;
  IF (now_st->'rows') - 'PermissionCatalogue' - 'RoleCatalogueGrant' - 'RoleDetail' IS DISTINCT FROM pre->'rows' THEN
    RAISE EXCEPTION 'FAIL U01 the up script changed an existing row or table: %', pg_temp.diff(pre, now_st);
  END IF;
  IF (SELECT count(*) FROM t9c_tab t WHERE now_st->'rows' ? t.t AND NOT (pre->'rows' ? t.t)) <> 3 THEN
    RAISE EXCEPTION 'FAIL U01 the three new tables are not there';
  END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'PermissionCatalogue';
  IF cols IS DISTINCT FROM 'cKey text NO, cHeading text NO, cGroup text NO, cLabel text NO, bSensitive boolean NO, nOrder integer NO, nPMid integer YES' THEN
    RAISE EXCEPTION 'FAIL U01 "PermissionCatalogue" columns: %', cols;
  END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'RoleCatalogueGrant';
  IF cols IS DISTINCT FROM 'nRoleid uuid NO, cKey text NO, bOn boolean NO, dUpdateDt timestamp without time zone NO' THEN
    RAISE EXCEPTION 'FAIL U01 "RoleCatalogueGrant" columns: %', cols;
  END IF;
  SELECT string_agg(c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'RoleDetail';
  IF cols IS DISTINCT FROM 'nRoleid uuid NO, cPurpose text YES, cAppliesTo text YES, nBasedOnRoleid uuid YES, nRev integer NO, nUpdateid uuid YES, dUpdateDt timestamp without time zone NO' THEN
    RAISE EXCEPTION 'FAIL U01 "RoleDetail" columns: %', cols;
  END IF;
  -- The keys: primary keys, the unique nOrder and nPMid of the catalogue, the CHECK of cAppliesTo.
  SELECT string_agg(x.d, ' | ' ORDER BY x.d) INTO cols
    FROM (SELECT cl.relname || ': ' || pg_get_constraintdef(k.oid) AS d FROM pg_constraint k JOIN pg_class cl ON cl.oid = k.conrelid
           WHERE cl.relnamespace = 'public'::regnamespace AND cl.relname IN ('PermissionCatalogue', 'RoleCatalogueGrant', 'RoleDetail')) x;
  IF cols IS DISTINCT FROM 'PermissionCatalogue: PRIMARY KEY ("cKey") | PermissionCatalogue: UNIQUE ("nOrder") | PermissionCatalogue: UNIQUE ("nPMid") | '
                        || 'RoleCatalogueGrant: PRIMARY KEY ("nRoleid", "cKey") | '
                        || 'RoleDetail: CHECK (("cAppliesTo" = ANY (ARRAY[''sessions''::text, ''case''::text, ''party''::text, ''teams''::text]))) | RoleDetail: PRIMARY KEY ("nRoleid")' THEN
    RAISE EXCEPTION 'FAIL U01 constraints: %', cols;
  END IF;
  IF (SELECT count(*) FROM public."PermissionCatalogue") <> 185 OR EXISTS (SELECT 1 FROM public."RoleCatalogueGrant") OR EXISTS (SELECT 1 FROM public."RoleDetail") THEN
    RAISE EXCEPTION 'FAIL U01 the catalogue does not hold 185 rows, or a new table is not empty';
  END IF;
END $$;
CREATE TEMP TABLE t9c_up AS SELECT pg_temp.state() AS st;
\ir 2026-12-09c_role_catalogue.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9c_up) THEN
    RAISE EXCEPTION 'FAIL U01 the second run changed something: %', pg_temp.diff((SELECT st FROM t9c_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS U01 up: 3 new tables (columns, keys, CHECK; 185 catalogue rows, the others empty), 4 new functions with their hashes, no pre-existing function or row changed; a second run changes nothing: OK';
END $$;

-- C01 the catalogue.
DO $$
DECLARE n int; bad text;
BEGIN
  IF (SELECT count(*) FROM public."PermissionCatalogue") <> 185 THEN RAISE EXCEPTION 'FAIL C01 % rows', (SELECT count(*) FROM public."PermissionCatalogue"); END IF;
  IF (SELECT count(DISTINCT c."cHeading") FROM public."PermissionCatalogue" c) <> 12 THEN RAISE EXCEPTION 'FAIL C01 headings'; END IF;
  SELECT count(*) FILTER (WHERE c."bSensitive") INTO n FROM public."PermissionCatalogue" c;
  IF n <> 59 THEN RAISE EXCEPTION 'FAIL C01 % sensitive rows', n; END IF;
  IF (SELECT count(c."nPMid") FROM public."PermissionCatalogue" c) <> 16
     OR (SELECT array_agg(c."nPMid" ORDER BY c."nPMid") FROM public."PermissionCatalogue" c WHERE c."nPMid" IS NOT NULL) IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 16) g)
     OR (SELECT array_agg(c."nPMid" ORDER BY c."nPMid") FROM public."PermissionCatalogue" c WHERE c."nPMid" IS NOT NULL)
        IS DISTINCT FROM (SELECT array_agg(pm."nPMid" ORDER BY pm."nPMid") FROM public."PermissionModule" pm) THEN
    RAISE EXCEPTION 'FAIL C01 nPMid is not 1..16 (the modules of PermissionModule) on 16 rows';
  END IF;
  IF EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cLabel" ILIKE '%annotat%') THEN RAISE EXCEPTION 'FAIL C01 a label says annotat...'; END IF;
  IF (SELECT array_agg(c."nOrder" ORDER BY c."nOrder") FROM public."PermissionCatalogue" c) IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 185) g) THEN
    RAISE EXCEPTION 'FAIL C01 nOrder is not 1..185 without gaps';
  END IF;
  SELECT string_agg(k, ', ') INTO bad FROM unnest(ARRAY['case.view_case', 'tr.publish_transcript', 'rt.stop_session', 'exp.marked_pdf']) k
   WHERE NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = k);
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL C01 keys missing: %', bad; END IF;
  IF (SELECT c."cLabel" || '|' || c."cHeading" || '|' || c."cGroup" FROM public."PermissionCatalogue" c WHERE c."cKey" = 'exp.marked_pdf')
     IS DISTINCT FROM 'Export PDF with marks|Exports and outputs|Data exports' THEN
    RAISE EXCEPTION 'FAIL C01 exp.marked_pdf';
  END IF;
  IF (SELECT c."nPMid" FROM public."PermissionCatalogue" c WHERE c."cKey" = 'case.view_case') IS DISTINCT FROM 16
     OR (SELECT c."nPMid" FROM public."PermissionCatalogue" c WHERE c."cKey" = 'rt.view_live_feed') IS DISTINCT FROM 15
     OR (SELECT c."nPMid" FROM public."PermissionCatalogue" c WHERE c."cKey" = 'tr.publish_transcript') IS NOT NULL
     OR (SELECT c."bSensitive" FROM public."PermissionCatalogue" c WHERE c."cKey" = 'rt.stop_session') IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL C01 the values of the named rows';
  END IF;
  IF EXISTS (SELECT 1 FROM public."PermissionCatalogue" c
              WHERE length(c."cKey") > 48 OR c."cKey" !~ '^(case|people|access|docs|reader|work|rt|tr|pres|exp|act|box)\.[a-z0-9]+(_[a-z0-9]+)*$') THEN
    RAISE EXCEPTION 'FAIL C01 a key is not <prefix>.<snake label> of at most 48 characters';
  END IF;
  -- One prefix per heading, in catalogue order.
  IF (SELECT array_agg(x.p ORDER BY x.o) FROM (SELECT split_part(c."cKey", '.', 1) AS p, min(c."nOrder") AS o FROM public."PermissionCatalogue" c GROUP BY c."cHeading", 1) x)
     IS DISTINCT FROM ARRAY['case', 'people', 'access', 'docs', 'reader', 'work', 'rt', 'tr', 'pres', 'exp', 'act', 'box'] THEN
    RAISE EXCEPTION 'FAIL C01 the heading prefixes';
  END IF;
  RAISE NOTICE 'PASS C01 catalogue: 185 rows, 12 headings, 59 sensitive, nPMid 1..16 on 16 rows, no annotat label, nOrder 1..185, the named keys: OK';
END $$;

-- C02 et_pm_catalogue.
DO $$
DECLARE rows jsonb;
BEGIN
  rows := pg_temp.call('et_pm_catalogue', jsonb_build_object('nMasterid', pg_temp.u(0)));
  IF jsonb_array_length(rows) <> 185 THEN RAISE EXCEPTION 'FAIL C02 % rows', jsonb_array_length(rows); END IF;
  IF (SELECT array_agg((e->>'nOrder')::int ORDER BY n) FROM jsonb_array_elements(rows) WITH ORDINALITY x(e, n))
     IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 185) g) THEN
    RAISE EXCEPTION 'FAIL C02 not in nOrder';
  END IF;
  IF (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(rows->0) k) IS DISTINCT FROM ARRAY['bSensitive', 'cGroup', 'cHeading', 'cKey', 'cLabel', 'nOrder', 'nPMid'] THEN
    RAISE EXCEPTION 'FAIL C02 row keys: %', rows->0;
  END IF;
  IF rows->0 IS DISTINCT FROM '{"cKey": "case.view_case", "cHeading": "Case", "cGroup": "Case record", "cLabel": "View case", "bSensitive": false, "nOrder": 1, "nPMid": 16}'::jsonb
     OR rows->184->>'cKey' IS DISTINCT FROM 'box.clear_connectivity_log' THEN
    RAISE EXCEPTION 'FAIL C02 first / last row: % / %', rows->0, rows->184;
  END IF;
  IF pg_temp.call('et_pm_catalogue', jsonb_build_object('nMasterid', pg_temp.u(6))) IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb
     OR pg_temp.call('et_pm_catalogue', '{}'::jsonb) IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb
     OR pg_temp.call('et_pm_catalogue', '{"nMasterid": "not-a-uuid"}'::jsonb) IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb THEN
    RAISE EXCEPTION 'FAIL C02 a non-admin / a missing or malformed nMasterid was not refused';
  END IF;
  RAISE NOTICE 'PASS C02 et_pm_catalogue: super admin 185 rows in nOrder; non-admin, missing and malformed nMasterid: Not allowed: OK';
END $$;

-- D01 et_global_role_detail of Default User before any save; then its refusals, in order.
DO $$
DECLARE d jsonb; before jsonb := pg_temp.state(); none jsonb;
BEGIN
  d := pg_temp.det9c(pg_temp.du());
  IF d->>'msg' IS DISTINCT FROM '1' OR d->>'value' IS DISTINCT FROM 'Detail' THEN RAISE EXCEPTION 'FAIL D01 answer %', d; END IF;
  IF (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(d) k)
     IS DISTINCT FROM ARRAY['bDefault', 'cAppliesTo', 'cPurpose', 'cRole', 'cVersion', 'jOn', 'msg', 'nBaseRoleid', 'nBasedOnRoleid', 'nRoleid', 'value'] THEN
    RAISE EXCEPTION 'FAIL D01 row keys: %', d;
  END IF;
  IF pg_temp.on9c(pg_temp.du()) IS DISTINCT FROM pg_temp.keys9c(pg_temp.al9c(pg_temp.du()))
     OR cardinality(pg_temp.on9c(pg_temp.du())) <> 16 - cardinality(public.et_role_template(pg_temp.du()))
     OR cardinality(pg_temp.on9c(pg_temp.du())) = 0 THEN
    RAISE EXCEPTION 'FAIL D01 jOn % is not the keys of the modules the template allows (%)', d->'jOn', pg_temp.al9c(pg_temp.du());
  END IF;
  IF d->'cPurpose' <> 'null' OR d->'cAppliesTo' <> 'null' OR d->'nBasedOnRoleid' <> 'null' OR d->>'cVersion' NOT LIKE '%.0'
     OR d->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(pg_temp.du()) THEN
    RAISE EXCEPTION 'FAIL D01 purpose / applies to / based on / version: %', d;
  END IF;
  IF d->>'nRoleid' IS DISTINCT FROM pg_temp.du()::text OR d->>'cRole' IS DISTINCT FROM 'Default User' OR d->>'bDefault' IS DISTINCT FROM 'true'
     OR d->>'nBaseRoleid' IS DISTINCT FROM pg_temp.du()::text THEN
    RAISE EXCEPTION 'FAIL D01 role fields: %', d;
  END IF;
  -- Refusals: Not allowed (non-admin, missing nMasterid) before Invalid request (missing or malformed nRoleid) before Role
  -- not found (unknown id, a case role); each a row of the same keys, all but msg / value / nRoleid null.
  none := '{"cRole": null, "bDefault": null, "nBaseRoleid": null, "cPurpose": null, "cAppliesTo": null, "nBasedOnRoleid": null, "jOn": null, "cVersion": null}';
  IF pg_temp.det9c(pg_temp.du(), 6) IS DISTINCT FROM none || jsonb_build_object('msg', -1, 'value', 'Not allowed', 'nRoleid', pg_temp.du())
     OR pg_temp.one('et_global_role_detail', jsonb_build_object('nRoleid', 'bad')) IS DISTINCT FROM none || '{"msg": -1, "value": "Not allowed", "nRoleid": null}'
     OR pg_temp.one('et_global_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0))) IS DISTINCT FROM none || '{"msg": -1, "value": "Invalid request", "nRoleid": null}'
     OR pg_temp.one('et_global_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', 'bad')) IS DISTINCT FROM none || '{"msg": -1, "value": "Invalid request", "nRoleid": null}'
     OR pg_temp.det9c(pg_temp.u(9)) IS DISTINCT FROM none || jsonb_build_object('msg', -1, 'value', 'Role not found', 'nRoleid', pg_temp.u(9))
     OR pg_temp.det9c(pg_temp.r('Paralegal')) IS DISTINCT FROM none || jsonb_build_object('msg', -1, 'value', 'Role not found', 'nRoleid', pg_temp.r('Paralegal')) THEN
    RAISE EXCEPTION 'FAIL D01 refusals';
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL D01 the detail wrote something: %', pg_temp.diff(before, pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D01 detail of Default User: jOn = the keys of its allowed modules, no purpose / applies to / based on, cVersion ends .0; refusals in order, nothing written: OK';
END $$;

-- S07 (taken here, checked after B01): the rows of every role that exists now, and every case's RolePermission /
-- UserPermission rows.
CREATE TEMP TABLE t9c_roles0 AS SELECT r."nRoleid" AS id FROM public."RoleMaster" r;
CREATE FUNCTION pg_temp.kept9c() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'RolePermission', (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM public."RolePermission" x WHERE x."nRoleid" IN (SELECT id FROM t9c_roles0)),
    'PermissionDefault', (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM public."PermissionDefault" x WHERE x."nRoleid" IN (SELECT id FROM t9c_roles0)),
    'RoleMaster', (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) FROM public."RoleMaster" x WHERE x."nRoleid" IN (SELECT id FROM t9c_roles0)),
    'UserPermission', pg_temp.tmd5('UserPermission'),
    'TeamRelation', pg_temp.tmd5('TeamRelation'),
    'nRolePermissionRows', (SELECT count(*) FROM public."RolePermission" x WHERE x."nRoleid" IN (SELECT id FROM t9c_roles0))) $$;
CREATE TEMP TABLE t9c_s07 AS SELECT pg_temp.kept9c() AS k;

-- S01 save create Blank (nBasedOnRoleid null, jOn []).
DO $$
DECLARE r jsonb; id uuid; before jsonb := pg_temp.state();
BEGIN
  r := pg_temp.sv9c('{"nRoleid": null, "cRole": "Blank 9c", "nBasedOnRoleid": null, "jOn": [], "cPurpose": null, "cAppliesTo": "case"}');
  id := (r->>'nRoleid')::uuid;
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Saved' OR id IS NULL
     OR (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(r) k) IS DISTINCT FROM ARRAY['cVersion', 'msg', 'nRoleid', 'value'] THEN
    RAISE EXCEPTION 'FAIL S01 answer %', r;
  END IF;
  INSERT INTO t9c_role VALUES ('Blank 9c', id, r->>'cVersion');
  IF pg_temp.nm9c(id) IS DISTINCT FROM 'Blank 9c' OR pg_temp.gb9c(id) IS DISTINCT FROM pg_temp.du() THEN RAISE EXCEPTION 'FAIL S01 RoleMaster / GlobalRole: % / %', pg_temp.nm9c(id), pg_temp.gb9c(id); END IF;
  IF public.et_role_template(id) IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 16) g) THEN RAISE EXCEPTION 'FAIL S01 template %', public.et_role_template(id); END IF;
  IF pg_temp.rd9c(id) - 'dUpdateDt' IS DISTINCT FROM jsonb_build_object('nRoleid', id, 'cPurpose', NULL, 'cAppliesTo', 'case', 'nBasedOnRoleid', NULL, 'nRev', 1, 'nUpdateid', pg_temp.u(0)) THEN
    RAISE EXCEPTION 'FAIL S01 RoleDetail %', pg_temp.rd9c(id);
  END IF;
  IF EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = id) THEN RAISE EXCEPTION 'FAIL S01 a grant row was written: %', pg_temp.gr9c(id); END IF;
  -- The builder's own create: one 'N' log row, the base and template rows as today.
  IF pg_temp.lg9c(id) IS DISTINCT FROM 'N' THEN RAISE EXCEPTION 'FAIL S01 log %', pg_temp.lg9c(id); END IF;
  IF pg_temp.on9c(id) IS DISTINCT FROM '{}'::text[] OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(id) OR r->>'cVersion' IS DISTINCT FROM pg_temp.det9c(id)->>'cVersion'
     OR r->>'cVersion' NOT LIKE '%.1' THEN
    RAISE EXCEPTION 'FAIL S01 detail % / version %', pg_temp.det9c(id), r->>'cVersion';
  END IF;
  RAISE NOTICE 'PASS S01 save create Blank: Saved; base Default User, template 1..16, RoleDetail nRev 1 based on NULL, no grant row, one N log row: OK';
END $$;

-- S02 save create from Case Admin with two keys (one legacy module, one new permission).
DO $$
DECLARE r jsonb; id uuid;
BEGIN
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', NULL, 'cRole', 'Junior 9c', 'nBasedOnRoleid', pg_temp.ca(),
                    'jOn', jsonb_build_array('tr.publish_transcript', 'case.view_case'), 'cPurpose', 'x', 'cAppliesTo', 'sessions'));
  id := (r->>'nRoleid')::uuid;
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Saved' OR id IS NULL THEN RAISE EXCEPTION 'FAIL S02 answer %', r; END IF;
  -- 'Junior 9c' follows the role's current version; 'Junior 9c at S02' keeps this one (the OLD version of S04).
  INSERT INTO t9c_role VALUES ('Junior 9c', id, r->>'cVersion'), ('Junior 9c at S02', id, r->>'cVersion');
  IF pg_temp.gb9c(id) IS DISTINCT FROM pg_temp.ca() THEN RAISE EXCEPTION 'FAIL S02 base %', pg_temp.gb9c(id); END IF;
  IF public.et_role_template(id) IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 15) g) THEN RAISE EXCEPTION 'FAIL S02 template %', public.et_role_template(id); END IF;
  IF pg_temp.on9c(id) IS DISTINCT FROM ARRAY['case.view_case', 'tr.publish_transcript'] THEN RAISE EXCEPTION 'FAIL S02 detail jOn %', pg_temp.on9c(id); END IF;
  IF pg_temp.rd9c(id) - 'dUpdateDt' IS DISTINCT FROM jsonb_build_object('nRoleid', id, 'cPurpose', 'x', 'cAppliesTo', 'sessions', 'nBasedOnRoleid', pg_temp.ca(), 'nRev', 1, 'nUpdateid', pg_temp.u(0)) THEN
    RAISE EXCEPTION 'FAIL S02 RoleDetail %', pg_temp.rd9c(id);
  END IF;
  IF pg_temp.gr9c(id) IS DISTINCT FROM ARRAY['tr.publish_transcript:on'] THEN RAISE EXCEPTION 'FAIL S02 grants %', pg_temp.gr9c(id); END IF;
  IF pg_temp.det9c(id) - 'jOn' - 'cVersion' IS DISTINCT FROM jsonb_build_object('msg', 1, 'value', 'Detail', 'nRoleid', id, 'cRole', 'Junior 9c', 'bDefault', false,
       'nBaseRoleid', pg_temp.ca(), 'cPurpose', 'x', 'cAppliesTo', 'sessions', 'nBasedOnRoleid', pg_temp.ca()) THEN
    RAISE EXCEPTION 'FAIL S02 detail %', pg_temp.det9c(id);
  END IF;
  IF pg_temp.lg9c(id) IS DISTINCT FROM 'N' OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(id) THEN RAISE EXCEPTION 'FAIL S02 log % / version %', pg_temp.lg9c(id), r->>'cVersion'; END IF;
  RAISE NOTICE 'PASS S02 save create from Case Admin: base Case Admin, template denies the other 15, detail jOn the two keys in nOrder, based on Case Admin: OK';
END $$;

-- S03 save edit of S02's role with its cVersion: add rt.stop_session, drop tr.publish_transcript, rename.
DO $$
DECLARE r jsonb; id uuid := pg_temp.r9c('Junior 9c'); v0 text := (SELECT ver FROM t9c_role WHERE name = 'Junior 9c');
BEGIN
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', id, 'cRole', '  Junior 9c Renamed ', 'cVersion', v0,
                    'jOn', jsonb_build_array('rt.stop_session', 'case.view_case'), 'cPurpose', 'x', 'cAppliesTo', 'sessions'));
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Saved' OR r->>'nRoleid' IS DISTINCT FROM id::text THEN RAISE EXCEPTION 'FAIL S03 answer %', r; END IF;
  IF r->>'cVersion' = v0 OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(id) OR r->>'cVersion' IS DISTINCT FROM pg_temp.det9c(id)->>'cVersion' THEN
    RAISE EXCEPTION 'FAIL S03 version % (before %)', r->>'cVersion', v0;
  END IF;
  UPDATE t9c_role SET ver = r->>'cVersion' WHERE name = 'Junior 9c';
  IF pg_temp.nm9c(id) IS DISTINCT FROM 'Junior 9c Renamed' OR pg_temp.det9c(id)->>'cRole' IS DISTINCT FROM 'Junior 9c Renamed' THEN RAISE EXCEPTION 'FAIL S03 name %', pg_temp.nm9c(id); END IF;
  IF pg_temp.on9c(id) IS DISTINCT FROM ARRAY['case.view_case', 'rt.stop_session'] THEN RAISE EXCEPTION 'FAIL S03 detail jOn %', pg_temp.on9c(id); END IF;
  IF pg_temp.gr9c(id) IS DISTINCT FROM ARRAY['rt.stop_session:on', 'tr.publish_transcript:off'] THEN RAISE EXCEPTION 'FAIL S03 grants %', pg_temp.gr9c(id); END IF;
  IF public.et_role_template(id) IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 15) g) THEN RAISE EXCEPTION 'FAIL S03 template %', public.et_role_template(id); END IF;
  -- The rename is the builder's own ('E' log row); the template is unchanged, so et_global_role_template wrote nothing.
  IF pg_temp.lg9c(id) IS DISTINCT FROM 'NE' THEN RAISE EXCEPTION 'FAIL S03 log %', pg_temp.lg9c(id); END IF;
  IF (pg_temp.rd9c(id)->>'nRev')::int <> 2 OR pg_temp.rd9c(id)->>'nBasedOnRoleid' IS DISTINCT FROM pg_temp.ca()::text THEN RAISE EXCEPTION 'FAIL S03 RoleDetail %', pg_temp.rd9c(id); END IF;
  RAISE NOTICE 'PASS S03 save edit: detail shows the added key and not the dropped one, its grant row kept with bOn false, renamed, cVersion changed: OK';
END $$;

-- S03b save edit with the new cVersion, jOn sent as a JSON string, no cRole: Upload (7) allowed as well (the template
--      changes: one 'T' log row); the grant rows whose value does not change are not written again (whole rows equal).
DO $$
DECLARE r jsonb; id uuid := pg_temp.r9c('Junior 9c'); v0 text := (SELECT ver FROM t9c_role WHERE name = 'Junior 9c'); g0 jsonb := pg_temp.grj9c(id);
BEGIN
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', id, 'cVersion', v0, 'jOn', '["case.view_case", "rt.stop_session", "docs.upload_files", "case.view_case"]',
                    'cAppliesTo', 'teams'));
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Saved' OR r->>'cVersion' = v0 OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(id) THEN
    RAISE EXCEPTION 'FAIL S03b answer %', r;
  END IF;
  UPDATE t9c_role SET ver = r->>'cVersion' WHERE name = 'Junior 9c';
  IF public.et_role_template(id) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15] THEN RAISE EXCEPTION 'FAIL S03b template %', public.et_role_template(id); END IF;
  IF pg_temp.on9c(id) IS DISTINCT FROM ARRAY['case.view_case', 'docs.upload_files', 'rt.stop_session'] THEN RAISE EXCEPTION 'FAIL S03b detail jOn %', pg_temp.on9c(id); END IF;
  IF pg_temp.grj9c(id) IS DISTINCT FROM g0 THEN RAISE EXCEPTION 'FAIL S03b a grant row was written again: % then %', g0, pg_temp.grj9c(id); END IF;
  IF pg_temp.lg9c(id) IS DISTINCT FROM 'NET' OR pg_temp.nm9c(id) IS DISTINCT FROM 'Junior 9c Renamed' THEN RAISE EXCEPTION 'FAIL S03b log % / name %', pg_temp.lg9c(id), pg_temp.nm9c(id); END IF;
  IF pg_temp.rd9c(id) - 'dUpdateDt' IS DISTINCT FROM jsonb_build_object('nRoleid', id, 'cPurpose', NULL, 'cAppliesTo', 'teams', 'nBasedOnRoleid', pg_temp.ca(), 'nRev', 3, 'nUpdateid', pg_temp.u(0)) THEN
    RAISE EXCEPTION 'FAIL S03b RoleDetail %', pg_temp.rd9c(id);
  END IF;
  RAISE NOTICE 'PASS S03b save edit with jOn as a string: a legacy module allowed through the template (T log row), unchanged grant rows not written, RoleDetail nRev 3: OK';
END $$;

-- S04 save edit with the OLD cVersion (S02's), also with a rename and another template: Changed since you opened it,
--     the row carries the current cVersion, nothing written.
DO $$
DECLARE r jsonb; id uuid := pg_temp.r9c('Junior 9c'); old text := (SELECT t.ver FROM t9c_role t WHERE t.name = 'Junior 9c at S02');
BEGIN
  IF old IS NULL OR old = (SELECT ver FROM t9c_role WHERE name = 'Junior 9c') THEN RAISE EXCEPTION 'setup S04: no old version'; END IF;
  r := pg_temp.no9c('S04', jsonb_build_object('nRoleid', id, 'cRole', 'Other name 9c', 'cVersion', old,
                    'jOn', '["case.view_case", "docs.print"]'::jsonb, 'cAppliesTo', 'case'), 'Changed since you opened it');
  IF r->>'cVersion' IS DISTINCT FROM (SELECT ver FROM t9c_role WHERE name = 'Junior 9c') OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(id)
     OR r->>'nRoleid' IS DISTINCT FROM id::text THEN
    RAISE EXCEPTION 'FAIL S04 the row does not carry the current cVersion: %', r;
  END IF;
  r := pg_temp.no9c('S04 a made-up version', jsonb_build_object('nRoleid', id, 'cVersion', old || '0', 'jOn', '["case.view_case"]'::jsonb), 'Changed since you opened it');
  RAISE NOTICE 'PASS S04 save edit with an old cVersion: Changed since you opened it, the current cVersion in the row, nothing written: OK';
END $$;

-- S05 save edit of a default role (Presenter) with another cRole and its own permissions: Saved, its name unchanged,
--     its template unchanged (no log row), a RoleDetail row with a 200-character purpose; nothing else written.
DO $$
DECLARE r jsonb; d jsonb := pg_temp.det9c(pg_temp.pr9c()); before jsonb := pg_temp.state(); after jsonb; tpl int[] := public.et_role_template(pg_temp.pr9c());
        lg text := pg_temp.lg9c(pg_temp.pr9c());
BEGIN
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', pg_temp.pr9c(), 'cRole', 'Presenter 9c', 'cVersion', d->>'cVersion', 'jOn', d->'jOn',
                    'cPurpose', repeat('p', 200), 'cAppliesTo', 'case'));
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Saved' OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver9c(pg_temp.pr9c()) THEN RAISE EXCEPTION 'FAIL S05 answer %', r; END IF;
  IF pg_temp.nm9c(pg_temp.pr9c()) IS DISTINCT FROM 'Presenter' THEN RAISE EXCEPTION 'FAIL S05 the default role was renamed: %', pg_temp.nm9c(pg_temp.pr9c()); END IF;
  IF public.et_role_template(pg_temp.pr9c()) IS DISTINCT FROM tpl OR pg_temp.lg9c(pg_temp.pr9c()) IS DISTINCT FROM lg THEN RAISE EXCEPTION 'FAIL S05 template or log changed'; END IF;
  IF pg_temp.rd9c(pg_temp.pr9c()) - 'dUpdateDt' IS DISTINCT FROM jsonb_build_object('nRoleid', pg_temp.pr9c(), 'cPurpose', repeat('p', 200), 'cAppliesTo', 'case',
       'nBasedOnRoleid', NULL, 'nRev', 1, 'nUpdateid', pg_temp.u(0)) THEN
    RAISE EXCEPTION 'FAIL S05 RoleDetail %', pg_temp.rd9c(pg_temp.pr9c());
  END IF;
  after := pg_temp.state();
  IF pg_temp.diff(before, after) IS DISTINCT FROM 'rows:RoleDetail' THEN RAISE EXCEPTION 'FAIL S05 changed: %', pg_temp.diff(before, after); END IF;
  IF pg_temp.det9c(pg_temp.pr9c())->'jOn' IS DISTINCT FROM d->'jOn' OR r->>'cVersion' NOT LIKE '%.1' THEN RAISE EXCEPTION 'FAIL S05 detail after %', pg_temp.det9c(pg_temp.pr9c()); END IF;
  RAISE NOTICE 'PASS S05 save edit of a default role with another cRole: Saved, name and template unchanged, only RoleDetail written (200-character purpose): OK';
END $$;

-- S06 refusals, one row { msg -1, value, nRoleid, cVersion } each, NOTHING written (pg_temp.state() compared).
--     A removed global role for the last case: made and removed through et_global_rolebuilder first.
DO $$
DECLARE r jsonb;
BEGIN
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'N', 'cRole', 'Gone 9c', 'nCopyRoleid', pg_temp.du()));
  IF r->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'setup S06: %', r; END IF;
  INSERT INTO t9c_role VALUES ('Gone 9c', (r->>'nRoleid')::uuid, NULL);
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'D', 'nRoleid', pg_temp.r9c('Gone 9c')));
  IF r->>'value' IS DISTINCT FROM 'Removed' THEN RAISE EXCEPTION 'setup S06: %', r; END IF;
END $$;
DO $$
DECLARE r jsonb;
        ok jsonb := jsonb_build_object('nRoleid', NULL, 'cRole', 'New 9c', 'jOn', '[]'::jsonb, 'cAppliesTo', 'case');
        ed jsonb := jsonb_build_object('nRoleid', pg_temp.r9c('Junior 9c'), 'cVersion', (SELECT ver FROM t9c_role WHERE name = 'Junior 9c'),
                                       'jOn', '["case.view_case"]'::jsonb, 'cAppliesTo', 'case');
BEGIN
  -- Not allowed: a non-admin, a missing or malformed nMasterid; before any other check.
  PERFORM pg_temp.no9c('S06 non-admin', ok || jsonb_build_object('nMasterid', pg_temp.u(6)), 'Not allowed');
  PERFORM pg_temp.no9c('S06 non-admin edit', ed || jsonb_build_object('nMasterid', pg_temp.u(6)), 'Not allowed');
  PERFORM pg_temp.no9c('S06 no nMasterid', ok || '{"nMasterid": null}', 'Not allowed');
  PERFORM pg_temp.no9c('S06 malformed nMasterid', ok || '{"nMasterid": "x"}', 'Not allowed');
  PERFORM pg_temp.no9c('S06 non-admin and a bad jOn', ok || jsonb_build_object('nMasterid', pg_temp.u(6), 'jOn', 'abc'), 'Not allowed');
  -- Invalid request.
  PERFORM pg_temp.no9c('S06 jOn abc', ok || '{"jOn": "abc"}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 jOn missing', ok - 'jOn', 'Invalid request');
  PERFORM pg_temp.no9c('S06 jOn null', ok || '{"jOn": null}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 jOn an object', ok || '{"jOn": {"case.view_case": true}}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 jOn a number in the array', ok || '{"jOn": ["case.view_case", 16]}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 jOn a string holding an object', ok || '{"jOn": "{\"a\": 1}"}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 cAppliesTo x', ok || '{"cAppliesTo": "x"}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 cAppliesTo x on edit', ed || '{"cAppliesTo": "x"}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 create without cAppliesTo', ok - 'cAppliesTo', 'Invalid request');
  PERFORM pg_temp.no9c('S06 create with cAppliesTo null', ok || '{"cAppliesTo": null}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 cPurpose 201', ok || jsonb_build_object('cPurpose', repeat('q', 201)), 'Invalid request');
  PERFORM pg_temp.no9c('S06 cPurpose 201 on edit', ed || jsonb_build_object('cPurpose', repeat('q', 201)), 'Invalid request');
  PERFORM pg_temp.no9c('S06 malformed nRoleid', ed || '{"nRoleid": "abc"}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 malformed nBasedOnRoleid', ok || '{"nBasedOnRoleid": "abc"}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 edit without cVersion', ed - 'cVersion', 'Invalid request');
  PERFORM pg_temp.no9c('S06 edit with cVersion empty', ed || '{"cVersion": ""}', 'Invalid request');
  PERFORM pg_temp.no9c('S06 cAppliesTo x and an unknown key', ok || '{"cAppliesTo": "x", "jOn": ["nope.key"]}', 'Invalid request');
  -- Unknown permission (before the lock, the role and the version).
  PERFORM pg_temp.no9c('S06 unknown key', ok || '{"jOn": ["nope.key"]}', 'Unknown permission');
  PERFORM pg_temp.no9c('S06 unknown key among known ones', ed || '{"jOn": ["case.view_case", "Case.View_Case"]}', 'Unknown permission');
  PERFORM pg_temp.no9c('S06 unknown key on a removed role', ed || jsonb_build_object('nRoleid', pg_temp.r9c('Gone 9c'), 'jOn', '["nope.key"]'::jsonb), 'Unknown permission');
  -- The builder's refusals on create, nothing left behind.
  PERFORM pg_temp.no9c('S06 existing name', ok || '{"cRole": " junior 9C RENAMED "}', 'Name already used');
  PERFORM pg_temp.no9c('S06 a default role''s name', ok || '{"cRole": "Case Admin"}', 'Name already used');
  PERFORM pg_temp.no9c('S06 no name', ok || '{"cRole": "  "}', 'Name required');
  PERFORM pg_temp.no9c('S06 name of 51', ok || jsonb_build_object('cRole', repeat('n', 51)), 'Name too long');
  PERFORM pg_temp.no9c('S06 copy of a removed role', ok || jsonb_build_object('nBasedOnRoleid', pg_temp.r9c('Gone 9c')), 'Copy source not found');
  PERFORM pg_temp.no9c('S06 copy of a case role', ok || jsonb_build_object('nBasedOnRoleid', pg_temp.r('Paralegal')), 'Copy source not found');
  -- The builder's refusal on a rename: nothing written (no RoleDetail bump, no template change).
  PERFORM pg_temp.no9c('S06 rename to a used name', ed || '{"cRole": "Blank 9c", "jOn": ["docs.upload_files"]}', 'Name already used');
  -- Role not found (before the version check).
  PERFORM pg_temp.no9c('S06 edit of a removed role', ed || jsonb_build_object('nRoleid', pg_temp.r9c('Gone 9c'), 'cVersion', pg_temp.ver9c(pg_temp.r9c('Gone 9c'))), 'Role not found');
  PERFORM pg_temp.no9c('S06 edit of a removed role, old version', ed || jsonb_build_object('nRoleid', pg_temp.r9c('Gone 9c'), 'cVersion', '0.0'), 'Role not found');
  PERFORM pg_temp.no9c('S06 edit of a case role', ed || jsonb_build_object('nRoleid', pg_temp.r('Paralegal')), 'Role not found');
  PERFORM pg_temp.no9c('S06 edit of an unknown id', ed || jsonb_build_object('nRoleid', pg_temp.u(9)), 'Role not found');
  r := pg_temp.no9c('S06 edit of a removed role (row)', ed || jsonb_build_object('nRoleid', pg_temp.r9c('Gone 9c')), 'Role not found');
  IF r->>'nRoleid' IS DISTINCT FROM pg_temp.r9c('Gone 9c')::text OR r->'cVersion' <> 'null' THEN RAISE EXCEPTION 'FAIL S06 refusal row %', r; END IF;
  r := pg_temp.no9c('S06 create refusal (row)', ok || '{"cRole": "Case Admin"}', 'Name already used');
  IF r->'nRoleid' <> 'null' OR r->'cVersion' <> 'null' THEN RAISE EXCEPTION 'FAIL S06 refusal row %', r; END IF;
  IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" rm WHERE rm."cRole" = 'New 9c') AND NOT EXISTS (SELECT 1 FROM public."RoleDetail" d WHERE d."nRoleid" NOT IN (SELECT t.id FROM t9c_role t) AND d."nRoleid" <> pg_temp.pr9c()) THEN
    RAISE NOTICE 'PASS S06 refusals in order (Not allowed, Invalid request, Unknown permission, the builder''s, Role not found), nothing written each time, nothing left behind: OK';
  ELSE
    RAISE EXCEPTION 'FAIL S06 something was left behind';
  END IF;
END $$;

-- B01 while another session holds the global key: Roles are being updated, try again (a create and an edit), after
--     Unknown permission and before Role not found; nothing written. dblink lives in this test's own schema t9c.
CREATE SCHEMA t9c;
CREATE EXTENSION IF NOT EXISTS dblink SCHEMA t9c;
DO $$
DECLARE busy text := 'Roles are being updated, try again'; t0 timestamptz; secs numeric;
        ok jsonb := jsonb_build_object('nRoleid', NULL, 'cRole', 'Busy 9c', 'jOn', '[]'::jsonb, 'cAppliesTo', 'case');
        ed jsonb := jsonb_build_object('nRoleid', pg_temp.r9c('Junior 9c'), 'cVersion', (SELECT ver FROM t9c_role WHERE name = 'Junior 9c'),
                                       'jOn', '["case.view_case"]'::jsonb, 'cAppliesTo', 'case');
BEGIN
  PERFORM t9c.dblink_connect('t9c', format('host=127.0.0.1 port=25433 dbname=%s user=postgres', current_database()));
  PERFORM t9c.dblink_exec('t9c', 'BEGIN');
  PERFORM * FROM t9c.dblink('t9c', 'SELECT 1 FROM (SELECT pg_advisory_xact_lock(hashtextextended(''et_global_roles'', 0))) s') AS t(x int);
  t0 := clock_timestamp();
  PERFORM pg_temp.no9c('B01 create', ok, busy);
  secs := extract(epoch FROM clock_timestamp() - t0);
  IF secs < 1.5 OR secs > 6 THEN RAISE EXCEPTION 'FAIL B01 gave up after % s (expected about 2 s)', secs; END IF;
  PERFORM pg_temp.no9c('B01 edit', ed, busy);
  PERFORM pg_temp.no9c('B01 unknown key while busy', ok || '{"jOn": ["nope.key"]}', 'Unknown permission');
  PERFORM pg_temp.no9c('B01 removed role while busy', ed || jsonb_build_object('nRoleid', pg_temp.r9c('Gone 9c')), busy);
  PERFORM t9c.dblink_exec('t9c', 'ROLLBACK');
  PERFORM t9c.dblink_disconnect('t9c');
  RAISE NOTICE 'PASS B01 global key held elsewhere: Roles are being updated, try again after about % s (after Unknown permission, before Role not found), nothing written: OK', round(secs, 1);
END $$;

-- S07 the rows of every role that existed before S01 (RoleMaster, its template, its RolePermission rows in every case)
--     and every UserPermission and TeamRelation row: identical before and after S01-S06 and B01.
DO $$ BEGIN
  IF pg_temp.kept9c() IS DISTINCT FROM (SELECT k FROM t9c_s07) THEN
    RAISE EXCEPTION 'FAIL S07 rows of untouched roles moved: % then %', (SELECT k FROM t9c_s07), pg_temp.kept9c();
  END IF;
  IF ((SELECT k FROM t9c_s07)->>'nRolePermissionRows')::int = 0 THEN RAISE EXCEPTION 'FAIL S07 setup: no RolePermission row to compare'; END IF;
  RAISE NOTICE 'PASS S07 the rows of the roles that existed before S01 and every case''s RolePermission / UserPermission rows did not move: OK';
END $$;

-- V01 et_global_role_coverage.
DO $$
DECLARE rows jsonb; id uuid := pg_temp.r9c('Junior 9c'); bad text;
BEGIN
  rows := pg_temp.call('et_global_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(0)));
  IF (SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(rows->0) k) IS DISTINCT FROM ARRAY['cHeading', 'nOn', 'nRoleid'] THEN RAISE EXCEPTION 'FAIL V01 row keys %', rows->0; END IF;
  IF (SELECT sum((e->>'nOn')::int) FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = pg_temp.du()::text) <> cardinality(pg_temp.al9c(pg_temp.du())) THEN
    RAISE EXCEPTION 'FAIL V01 Default User sums to %, its template allows %', (SELECT sum((e->>'nOn')::int) FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = pg_temp.du()::text), pg_temp.al9c(pg_temp.du());
  END IF;
  IF (SELECT array_agg(e->>'cHeading' || ':' || (e->>'nOn') ORDER BY e->>'cHeading') FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = id::text)
     IS DISTINCT FROM (SELECT array_agg(x.h || ':' || x.n ORDER BY x.h) FROM (SELECT c."cHeading" AS h, count(*) AS n FROM public."PermissionCatalogue" c
                        WHERE c."cKey" = ANY (pg_temp.on9c(id)) GROUP BY c."cHeading") x) THEN
    RAISE EXCEPTION 'FAIL V01 S03''s role: %', (SELECT jsonb_agg(e) FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = id::text);
  END IF;
  IF (SELECT count(*) FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = id::text) <> 3 THEN RAISE EXCEPTION 'FAIL V01 S03''s role: not 3 headings'; END IF;
  -- Every listed role: a default or an active global role, nOn > 0, one row per heading, and the sum = its detail's jOn.
  SELECT string_agg(DISTINCT e->>'nRoleid', ', ') INTO bad FROM jsonb_array_elements(rows) e
   WHERE (e->>'nOn')::int < 1
      OR NOT EXISTS (SELECT 1 FROM public."RoleMaster" r WHERE r."nRoleid" = (e->>'nRoleid')::uuid
                       AND (r."nSrno" IS NOT NULL OR (r."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))))
      OR (SELECT sum((f->>'nOn')::int) FROM jsonb_array_elements(rows) f WHERE f->>'nRoleid' = e->>'nRoleid') <> cardinality(pg_temp.on9c((e->>'nRoleid')::uuid));
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL V01 rows of %', bad; END IF;
  IF (SELECT count(*) FROM (SELECT DISTINCT e->>'nRoleid', e->>'cHeading' FROM jsonb_array_elements(rows) e) x) <> jsonb_array_length(rows) THEN RAISE EXCEPTION 'FAIL V01 a role and heading twice'; END IF;
  IF (SELECT count(DISTINCT e->>'nRoleid') FROM jsonb_array_elements(rows) e WHERE (e->>'nRoleid')::uuid IN (SELECT r."nRoleid" FROM public."RoleMaster" r WHERE r."nSrno" IS NOT NULL)) <> 5
     OR NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' = pg_temp.r9c('Junior 9c')::text)
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE e->>'nRoleid' IN (pg_temp.r9c('Blank 9c')::text, pg_temp.r9c('Gone 9c')::text)) THEN
    RAISE EXCEPTION 'FAIL V01 the five defaults and S03''s role are not all listed, or Blank (nothing on) / a removed role is';
  END IF;
  IF pg_temp.call('et_global_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(6))) IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb
     OR pg_temp.call('et_global_role_coverage', '{}'::jsonb) IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb THEN
    RAISE EXCEPTION 'FAIL V01 a non-admin was not refused';
  END IF;
  RAISE NOTICE 'PASS V01 coverage: Default User sums to its allowed modules, S03''s role has exactly the headings of its ON keys, every role agrees with its detail; non-admin: Not allowed: OK';
END $$;

-- R01 remove S02's role with et_global_rolebuilder 'D': its RoleDetail and grant rows stay; detail: Role not found;
--     coverage no longer lists it.
DO $$
DECLARE r jsonb; id uuid := pg_temp.r9c('Junior 9c'); rd jsonb := pg_temp.rd9c(pg_temp.r9c('Junior 9c')); g jsonb := pg_temp.grj9c(pg_temp.r9c('Junior 9c'));
BEGIN
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'D', 'nRoleid', id));
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Removed' THEN RAISE EXCEPTION 'FAIL R01 answer %', r; END IF;
  IF pg_temp.rd9c(id) IS DISTINCT FROM rd OR rd IS NULL OR pg_temp.grj9c(id) IS DISTINCT FROM g OR jsonb_array_length(g) <> 2 THEN RAISE EXCEPTION 'FAIL R01 RoleDetail or grant rows changed'; END IF;
  IF pg_temp.det9c(id)->>'value' IS DISTINCT FROM 'Role not found' THEN RAISE EXCEPTION 'FAIL R01 detail %', pg_temp.det9c(id); END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.call('et_global_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(0)))) e WHERE e->>'nRoleid' = id::text) THEN
    RAISE EXCEPTION 'FAIL R01 coverage still lists it';
  END IF;
  RAISE NOTICE 'PASS R01 removed: Removed; RoleDetail and grant rows still there; detail Role not found; coverage no longer lists it: OK';
END $$;

-- D1 the rollback.
-- G3 over a body that is not the up script's (a later migration, a hand edit): refused, nothing changed.
SELECT set_config('etabella.drop_role_catalogue', 'yes', false) AS drop_setting;
CALL pg_temp.mark('9c D1 G3', 'public.et_global_role_save(json, refcursor)');
\echo 'D1 G3: loading the down script over a changed et_global_role_save. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1 G3: end of the expected ERROR lines.'
CALL pg_temp.same('9c D1 G3', 'down over a changed body: refused, nothing changed');
-- RO while another function still reads a table the rollback drops: refused, nothing changed. The stand-in is dropped
--    afterwards (a function this test created; no data).
CREATE FUNCTION public.zz_test_rc_reader() RETURNS bigint LANGUAGE sql AS $$ SELECT count(*) FROM public."RoleDetail" $$;
CALL pg_temp.mark('9c D1 RO');
\echo 'D1 RO: loading the down script while another function reads "RoleDetail". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1 RO: end of the expected ERROR lines.'
CALL pg_temp.same('9c D1 RO', 'down while another function reads a table it drops: refused, nothing changed');
DROP FUNCTION public.zz_test_rc_reader();
-- Without the session setting etabella.drop_role_catalogue = yes, and with 'no': refused, nothing changed.
SELECT set_config('etabella.drop_role_catalogue', '', false) AS drop_setting;
CALL pg_temp.mark('9c D1 none');
\echo 'D1: loading the down script without etabella.drop_role_catalogue. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('9c D1 none', 'down without the session setting: refused, nothing changed');
SELECT set_config('etabella.drop_role_catalogue', 'no', false) AS drop_setting;
CALL pg_temp.mark('9c D1 no');
\echo 'D1: loading the down script with etabella.drop_role_catalogue = no. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('9c D1 no', 'down with the session setting set to no: refused, nothing changed');
-- With the setting: the four functions and the three tables gone, every function as before U01, no other row changed.
CREATE TEMP TABLE t9c_before_down AS SELECT pg_temp.state() AS st;
SELECT set_config('etabella.drop_role_catalogue', 'yes', false) AS drop_setting;
\ir 2026-12-09c_role_catalogue.down.sql
SELECT set_config('etabella.drop_role_catalogue', '', false) AS drop_setting;
DO $$
DECLARE b jsonb := (SELECT st FROM t9c_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT string_agg(f.sig, ', ') INTO bad FROM t9c_fn f WHERE to_regprocedure(f.sig) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 still there: %', bad; END IF;
  SELECT string_agg(t.t, ', ') INTO bad FROM t9c_tab t WHERE to_regclass(format('public.%I', t.t)) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 a table is still there: %', bad; END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t9c_pre t) THEN
    RAISE EXCEPTION 'FAIL D1 the functions are not as before U01: %', pg_temp.diff((SELECT t.st FROM t9c_pre t), st);
  END IF;
  IF st->'rows' IS DISTINCT FROM (b->'rows') - 'PermissionCatalogue' - 'RoleCatalogueGrant' - 'RoleDetail' THEN
    RAISE EXCEPTION 'FAIL D1 the down script changed a row: %', pg_temp.diff(b, st);
  END IF;
  RAISE NOTICE 'PASS D1 down with the session setting: 4 functions and 3 tables gone, every function hash as before U01, no other row changed: OK';
END $$;

-- D2 the up script again: the same function hashes as after U01, 185 catalogue rows, the other two tables empty, no
--    existing row changed.
CREATE TEMP TABLE t9c_before_d2 AS SELECT pg_temp.state() AS st;
\ir 2026-12-09c_role_catalogue.up.sql
DO $$
DECLARE b jsonb := (SELECT st FROM t9c_before_d2); bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t9c_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t9c_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from after U01'; END IF;
  IF (SELECT count(*) FROM public."PermissionCatalogue") <> 185 OR EXISTS (SELECT 1 FROM public."RoleCatalogueGrant") OR EXISTS (SELECT 1 FROM public."RoleDetail") THEN
    RAISE EXCEPTION 'FAIL D2 the tables are not 185 / empty / empty';
  END IF;
  IF pg_temp.tmd5('PermissionCatalogue') IS DISTINCT FROM (SELECT st->'rows'->>'PermissionCatalogue' FROM t9c_up) THEN RAISE EXCEPTION 'FAIL D2 the catalogue differs from after U01'; END IF;
  IF (pg_temp.state()->'rows') - 'PermissionCatalogue' - 'RoleCatalogueGrant' - 'RoleDetail' IS DISTINCT FROM b->'rows' THEN RAISE EXCEPTION 'FAIL D2 the up script changed a row'; END IF;
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hashes as after U01, 185 catalogue rows, the other tables empty, no existing row changed: OK';
END $$;

-- P17 (final review I1) a legacy module the catalogue does not list (a 17th "PermissionModule" row, added after this
--     migration was loaded: D2 above passed its guard with modules 1..16) keeps its denial through every save: an edit
--     keeps what the role denies, a create keeps what the copied role denies, a create from Blank denies it. A role that
--     allows it keeps it allowed. Every failed check is listed in one FAIL line.
INSERT INTO public."PermissionModule" ("nPMid", "cType", "cModule", "nSerial") VALUES (17, 'NM', 'New module (test 9c P17)', 17);
DO $$
DECLARE r jsonb; d jsonb; deny17 uuid; allow17 uuid; id uuid; tpl int[]; fails text[] := '{}';
BEGIN
  -- Setup through the 2026-12-04d builder: 'Deny17 9c' copies Default User and denies 5, 8, 15 and 17; 'Allow17 9c'
  -- denies 5, 8 and 15 (its row of module 17 allows it).
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'N', 'cRole', 'Deny17 9c',
         'nCopyRoleid', pg_temp.du(), 'jDenied', '[5, 8, 15, 17]'::jsonb));
  deny17 := (r->>'nRoleid')::uuid;
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'N', 'cRole', 'Allow17 9c',
         'nCopyRoleid', pg_temp.du(), 'jDenied', '[5, 8, 15]'::jsonb));
  allow17 := (r->>'nRoleid')::uuid;
  IF deny17 IS NULL OR allow17 IS NULL OR public.et_role_template(deny17) IS DISTINCT FROM ARRAY[5, 8, 15, 17]
     OR public.et_role_template(allow17) IS DISTINCT FROM ARRAY[5, 8, 15]
     OR NOT EXISTS (SELECT 1 FROM public."PermissionDefault" pd WHERE pd."nRoleid" = allow17 AND pd."nPMid" = 17 AND pd."bStatus") THEN
    RAISE EXCEPTION 'setup P17: % / %', public.et_role_template(deny17), public.et_role_template(allow17);
  END IF;
  INSERT INTO t9c_role VALUES ('Deny17 9c', deny17, NULL), ('Allow17 9c', allow17, NULL);

  -- P17a an edit that changes only the purpose: Saved, the template still denies 17, no 'T' log row.
  d := pg_temp.det9c(deny17);
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', deny17, 'cVersion', d->>'cVersion', 'jOn', d->'jOn', 'cAppliesTo', 'case', 'cPurpose', 'Purpose only'));
  IF r->>'value' IS DISTINCT FROM 'Saved' THEN fails := fails || format('P17a answer %s', r); END IF;
  IF public.et_role_template(deny17) IS DISTINCT FROM ARRAY[5, 8, 15, 17] OR pg_temp.lg9c(deny17) IS DISTINCT FROM 'N' THEN
    fails := fails || format('P17a purpose-only edit: template %s (expected {5,8,15,17}), log %s (expected N)', public.et_role_template(deny17), pg_temp.lg9c(deny17));
  END IF;

  -- P17b an edit that allows Presentation (5): the template denies 8, 15 and still 17.
  d := pg_temp.det9c(deny17);
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', deny17, 'cVersion', d->>'cVersion',
         'jOn', d->'jOn' || '["pres.open_master_index_as_presenter"]'::jsonb, 'cAppliesTo', 'case'));
  IF r->>'value' IS DISTINCT FROM 'Saved' THEN fails := fails || format('P17b answer %s', r); END IF;
  IF public.et_role_template(deny17) IS DISTINCT FROM ARRAY[8, 15, 17] THEN
    fails := fails || format('P17b edit allowing 5: template %s (expected {8,15,17})', public.et_role_template(deny17));
  END IF;

  -- P17c a create from 'Deny17 9c' with its ticks: the new role denies what the copied role denies, 17 included.
  tpl := public.et_role_template(deny17);
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', NULL, 'cRole', 'Copy17 9c', 'nBasedOnRoleid', deny17, 'jOn', pg_temp.det9c(deny17)->'jOn', 'cAppliesTo', 'case'));
  id := (r->>'nRoleid')::uuid;
  IF r->>'value' IS DISTINCT FROM 'Saved' OR id IS NULL THEN
    fails := fails || format('P17c answer %s', r);
  ELSE
    INSERT INTO t9c_role VALUES ('Copy17 9c', id, r->>'cVersion');
    IF NOT (17 = ANY (public.et_role_template(id))) OR public.et_role_template(id) IS DISTINCT FROM tpl THEN
      fails := fails || format('P17c create from Deny17: template %s (expected the copied role''s %s, with 17)', public.et_role_template(id), tpl);
    END IF;
  END IF;

  -- P17d a create from Blank: every module denied, 17 included.
  r := pg_temp.sv9c('{"nRoleid": null, "cRole": "Blank17 9c", "nBasedOnRoleid": null, "jOn": [], "cAppliesTo": "case"}');
  id := (r->>'nRoleid')::uuid;
  IF r->>'value' IS DISTINCT FROM 'Saved' OR id IS NULL THEN
    fails := fails || format('P17d answer %s', r);
  ELSE
    INSERT INTO t9c_role VALUES ('Blank17 9c', id, r->>'cVersion');
    IF public.et_role_template(id) IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 17) g) THEN
      fails := fails || format('P17d create from Blank: template %s (expected 1..17)', public.et_role_template(id));
    END IF;
  END IF;

  -- P17e a role that allows 17 keeps it allowed: an edit and a create from it do not add 17 to the denials.
  d := pg_temp.det9c(allow17);
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', allow17, 'cVersion', d->>'cVersion', 'jOn', d->'jOn', 'cAppliesTo', 'party'));
  IF r->>'value' IS DISTINCT FROM 'Saved' OR public.et_role_template(allow17) IS DISTINCT FROM ARRAY[5, 8, 15] OR pg_temp.lg9c(allow17) IS DISTINCT FROM 'N' THEN
    fails := fails || format('P17e edit of Allow17: %s, template %s (expected {5,8,15}), log %s', r, public.et_role_template(allow17), pg_temp.lg9c(allow17));
  END IF;
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', NULL, 'cRole', 'CopyAllow17 9c', 'nBasedOnRoleid', allow17, 'jOn', d->'jOn', 'cAppliesTo', 'case'));
  id := (r->>'nRoleid')::uuid;
  IF r->>'value' IS DISTINCT FROM 'Saved' OR id IS NULL OR public.et_role_template(id) IS DISTINCT FROM ARRAY[5, 8, 15] THEN
    fails := fails || format('P17e create from Allow17: %s, template %s (expected {5,8,15})', r, CASE WHEN id IS NOT NULL THEN public.et_role_template(id) END);
  END IF;

  IF cardinality(fails) > 0 THEN
    RAISE EXCEPTION 'FAIL P17 a module the catalogue does not list lost its denial: %', array_to_string(fails, ' | ');
  END IF;
  RAISE NOTICE 'PASS P17 a 17th module the catalogue does not list: a purpose-only edit and an edit allowing 5 keep it denied (no T row for the first), a create from the role denying it and a create from Blank deny it, a role allowing it keeps it allowed: OK';
END $$;

-- G4 the up script again while "PermissionModule" has a module the catalogue does not list (P17's 17): refused with
--    "Drift" naming 17, nothing changed (a second run changes nothing either way, so the refusal itself is checked through
--    psql's LAST_ERROR_MESSAGE: the guard is the last statement before COMMIT).
CALL pg_temp.mark('9c G4');
\echo 'G4: loading the up script while PermissionModule has a module 17 the catalogue does not list. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G4: end of the expected ERROR lines.'
SELECT set_config('t9c.g4_error', :'LAST_ERROR_MESSAGE', false) AS g4_last_error;
DO $$ BEGIN
  IF current_setting('t9c.g4_error') NOT LIKE 'Drift: "PermissionModule" has no "PermissionCatalogue" row for 17 %' THEN
    RAISE EXCEPTION 'FAIL G4 the up script was not refused for module 17 (last error: %)', current_setting('t9c.g4_error');
  END IF;
END $$;
CALL pg_temp.same('9c G4', 'up while PermissionModule has a module the catalogue does not list: refused with Drift naming 17, nothing changed');

\echo 'ALL TESTS PASSED: 2026-12-09c_role_catalogue (G0 G1a G1b G1c G2 U01 C01 C02 D01 S01 S02 S03 S03b S04 S05 S06 B01 S07 V01 R01 D1 D2 P17 G4): OK'
