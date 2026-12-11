-- 2026-12-10d_auto_hyperlink_permission.test.sql
--
-- Scratch-database test of 2026-12-10d_auto_hyperlink_permission.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10c_role_modules_rule.test.sql first: the fixture is built, every
--     migration up to 2026-12-10c is loaded in release order and their checks run (so that test passes again here); the
--     database is left migrated with 2026-12-10c loaded, the state of production before this script. Helpers used from
--     those files: pg_temp.u, c, wi, call, one, state, diff, mark, same, det9c, sv9c, no9c, det10, sv10, ok10.
--   * Then this file tests:
--       PRE  the catalogue is 2026-12-09c's 185 rows (hash 1d86ca45...), no row for docs.auto_hyperlink, no role value
--            for it; the header's read-only check says 'ready'; a global and a case save with the key are refused
--            'Unknown permission' and change nothing;
--       G0   the up script with etabella.expected_database naming another database: refused, nothing changed;
--       G1   the up script over a hand-edited catalogue row (the label of Paginate): refused, nothing changed;
--       G2   the up script while another key holds nOrder 186: refused (no silent ON CONFLICT), nothing changed;
--       G3   the up script while docs.auto_hyperlink already exists with other values (not sensitive): refused;
--       U00  the up script is loaded: 186 rows, hash 548bdc59...; the new row exactly ('docs.auto_hyperlink',
--            'Documents', 'Pagination', 'Auto hyperlink', true, 186, NULL); the other 185 rows byte for byte as before;
--            every function body and every other table as before (only "PermissionCatalogue" differs); no role value
--            written; the header's check says 'applied';
--       U01  a second run changes nothing;
--       B01  et_pm_catalogue answers 186 rows; Documents > Pagination in catalogue order is Paginate, Stop pagination,
--            Auto hyperlink; the new row with all seven columns; still refused for a non-admin;
--       B02  every global role the detail answers: the same answer (jOn, cVersion, everything) as before U00; Auto
--            hyperlink off for all of them;
--       B03  every valid (case, role) pair: et_case_role_detail answers as before U00 (Auto hyperlink off everywhere,
--            cVersion unchanged);
--       B04  et_global_role_coverage and et_case_role_coverage of every case: answers as before U00;
--       D1   the rollback: refused in another database; then the catalogue is 2026-12-09c's 185 rows again and the
--            whole state is exactly the state before U00; a second down changes nothing;
--       D2   the up script again after the rollback: the same state as after U00;
--       S01  a global role saved with Auto hyperlink on: saved; detail lists it last in jOn; one grant row bOn true;
--            saved again without it: off, detail jOn as before S01;
--       S02  a case role (Witness in c3) saved with Auto hyperlink on: saved; case detail lists it; one case grant row;
--       D3   the rollback while roles hold a value for Auto hyperlink: refused, nothing changed (no role setting lost).
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10d_auto_hyperlink_permission.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10c_role_modules_rule.test.sql
\echo '---- 2026-12-10d_auto_hyperlink_permission: the fixture is ready (2026-12-10c test passed) ----'

DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella_scratch_roles_%' THEN RAISE EXCEPTION 'ABORT: % is not an etabella_scratch_roles_* database', current_database(); END IF;
END $$;

-- Helpers.
-- cat10d(): the catalogue as the scripts check it: {n, h}.
CREATE FUNCTION pg_temp.cat10d() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('n', count(*), 'h', md5(string_agg(c::text, '|' ORDER BY c."nOrder"))) FROM public."PermissionCatalogue" c $$;
-- old10d(): the hash of every catalogue row except docs.auto_hyperlink (2026-12-09c's 185 rows must keep 1d86ca45...).
CREATE FUNCTION pg_temp.old10d() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg(c::text, '|' ORDER BY c."nOrder")) FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.auto_hyperlink' $$;
-- vals10d(): how many role values (global + case grant rows) are stored for docs.auto_hyperlink.
CREATE FUNCTION pg_temp.vals10d() RETURNS int LANGUAGE sql AS $$
  SELECT ((SELECT count(*) FROM public."RoleCatalogueGrant" g WHERE g."cKey" = 'docs.auto_hyperlink')
        + (SELECT count(*) FROM public."CaseRoleCatalogueGrant" g WHERE g."cKey" = 'docs.auto_hyperlink'))::int $$;
-- chk10d(): the header's read-only check query, verbatim.
CREATE FUNCTION pg_temp.chk10d() RETURNS text LANGUAGE sql AS $$
  SELECT CASE WHEN n = 185 AND h = '1d86ca45a08674ae6a984b0a255751c9' THEN 'ready'
              WHEN n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871' THEN 'applied' ELSE 'drift' END
    FROM (SELECT count(*)::int AS n, md5(string_agg(c::text, '|' ORDER BY c."nOrder")) AS h
            FROM public."PermissionCatalogue" c) s $$;
-- globals10d(): every default or active global role.   gdet10d(): et_global_role_detail of each, by role id.
CREATE FUNCTION pg_temp.globals10d() RETURNS SETOF uuid LANGUAGE sql AS $$
  SELECT r."nRoleid" FROM public."RoleMaster" r
   WHERE r."nSrno" IS NOT NULL OR (r."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")) $$;
CREATE FUNCTION pg_temp.gdet10d() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_object_agg(id::text, pg_temp.det9c(id)), '{}') FROM pg_temp.globals10d() id $$;
-- cdet10d(): et_case_role_detail of every valid (case, role) pair, keyed 'case/role'.
CREATE FUNCTION pg_temp.cdet10d() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_object_agg(p.cid::text || '/' || p.rid::text,
           pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', p.cid, 'nRoleid', p.rid))), '{}')
    FROM pg_temp.pairs10c() p $$;
-- cov10d(): et_global_role_coverage, and et_case_role_coverage of every case.
CREATE FUNCTION pg_temp.cov10d() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object(
    'global', pg_temp.call('et_global_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(0))),
    'cases', (SELECT COALESCE(jsonb_object_agg(c."nCaseid"::text,
                pg_temp.call('et_case_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', c."nCaseid"))), '{}')
                FROM public."CaseMaster" c)) $$;
-- The answers before this script ever ran.
CREATE TEMP TABLE t10d_pre AS SELECT pg_temp.state() AS st, pg_temp.gdet10d() AS g, pg_temp.cdet10d() AS c, pg_temp.cov10d() AS cov;

-- PRE
DO $$
DECLARE wit uuid := pg_temp.wi(); gid uuid; d jsonb; r jsonb; before jsonb := pg_temp.state();
BEGIN
  IF pg_temp.cat10d() IS DISTINCT FROM '{"n": 185, "h": "1d86ca45a08674ae6a984b0a255751c9"}'::jsonb THEN RAISE EXCEPTION 'FAIL PRE catalogue %', pg_temp.cat10d(); END IF;
  IF EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = 'docs.auto_hyperlink' OR c."nOrder" = 186) THEN RAISE EXCEPTION 'FAIL PRE key or nOrder 186 present'; END IF;
  IF pg_temp.vals10d() <> 0 THEN RAISE EXCEPTION 'FAIL PRE role values %', pg_temp.vals10d(); END IF;
  IF pg_temp.chk10d() IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'FAIL PRE check query %', pg_temp.chk10d(); END IF;
  -- A global save with the key: refused 'Unknown permission', nothing written (no9c checks the whole state).
  SELECT id INTO STRICT gid FROM pg_temp.globals10d() id JOIN public."GlobalRole" g ON g."nRoleid" = id
   WHERE pg_temp.det9c(id)->>'msg' = '1' ORDER BY id LIMIT 1;
  d := pg_temp.det9c(gid);
  PERFORM pg_temp.no9c('PRE global', jsonb_build_object('nRoleid', gid, 'cVersion', d->>'cVersion', 'jOn', d->'jOn' || '["docs.auto_hyperlink"]'::jsonb), 'Unknown permission');
  -- A case save with the key: refused the same way.
  d := pg_temp.det10(3, wit);
  r := pg_temp.sv10(0, jsonb_build_object('nCaseid', pg_temp.c(3), 'nRoleid', wit, 'cVersion', d->>'cVersion', 'jOn', d->'jOn' || '["docs.auto_hyperlink"]'::jsonb));
  IF r->>'msg' IS DISTINCT FROM '-1' OR r->>'value' IS DISTINCT FROM 'Unknown permission' THEN RAISE EXCEPTION 'FAIL PRE case save %', r; END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL PRE a refused save changed: %', pg_temp.diff(before, pg_temp.state()); END IF;
  RAISE NOTICE 'PASS PRE 185 rows 1d86ca45..., no docs.auto_hyperlink, no role value, check query ready, global and case saves with the key refused Unknown permission and nothing written: OK';
END $$;

-- G0 the up script with etabella.expected_database naming another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10d G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
DO $$ BEGIN IF pg_temp.cat10d()->>'n' <> '185' THEN RAISE EXCEPTION 'FAIL G0 catalogue %', pg_temp.cat10d(); END IF; END $$;
CALL pg_temp.same('10d G0', 'wrong database: refused, nothing changed');

-- G1 a hand-edited catalogue row: refused, nothing changed; the label is put back afterwards.
UPDATE public."PermissionCatalogue" SET "cLabel" = 'Paginate (edited)' WHERE "cKey" = 'docs.paginate';
CALL pg_temp.mark('10d G1');
\echo 'G1: loading the up script over a hand-edited catalogue row. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same('10d G1', 'up over a hand-edited catalogue: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "cLabel" = 'Paginate' WHERE "cKey" = 'docs.paginate';

-- G2 another key holds nOrder 186 (186 rows, foreign hash): refused, not silently skipped by ON CONFLICT.
INSERT INTO public."PermissionCatalogue" VALUES ('zz.stray_10d', 'Documents', 'Pagination', 'Stray', false, 186, NULL);
CALL pg_temp.mark('10d G2');
\echo 'G2: loading the up script while another key holds nOrder 186. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('10d G2', 'up while nOrder 186 is taken: refused, nothing changed');
DELETE FROM public."PermissionCatalogue" WHERE "cKey" = 'zz.stray_10d';  -- the test's own row, scratch database only

-- G3 docs.auto_hyperlink already there with other values (not sensitive): refused.
INSERT INTO public."PermissionCatalogue" VALUES ('docs.auto_hyperlink', 'Documents', 'Pagination', 'Auto hyperlink', false, 186, NULL);
CALL pg_temp.mark('10d G3');
\echo 'G3: loading the up script while docs.auto_hyperlink exists with other values. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('10d G3', 'up over a different docs.auto_hyperlink row: refused, nothing changed');
DELETE FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.auto_hyperlink';  -- the test's own row, scratch database only

DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10d_pre) THEN RAISE EXCEPTION 'FAIL G* the guard tests left a change: %', pg_temp.diff((SELECT st FROM t10d_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS G* after the guard tests the state is exactly as before them: OK';
END $$;

-- U00 the up script.
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
CREATE TEMP TABLE t10d_up AS SELECT pg_temp.state() AS st;
DO $$
DECLARE pre jsonb := (SELECT st FROM t10d_pre); st jsonb := (SELECT st FROM t10d_up); nr jsonb;
BEGIN
  IF pg_temp.cat10d() IS DISTINCT FROM '{"n": 186, "h": "548bdc59a601967d9e373c0bc09d0871"}'::jsonb THEN RAISE EXCEPTION 'FAIL U00 catalogue %', pg_temp.cat10d(); END IF;
  SELECT to_jsonb(c) INTO STRICT nr FROM public."PermissionCatalogue" c WHERE c."cKey" = 'docs.auto_hyperlink';
  IF nr IS DISTINCT FROM '{"cKey": "docs.auto_hyperlink", "cHeading": "Documents", "cGroup": "Pagination", "cLabel": "Auto hyperlink", "bSensitive": true, "nOrder": 186, "nPMid": null}'::jsonb THEN
    RAISE EXCEPTION 'FAIL U00 the new row %', nr;
  END IF;
  IF pg_temp.old10d() IS DISTINCT FROM '1d86ca45a08674ae6a984b0a255751c9' THEN RAISE EXCEPTION 'FAIL U00 the 185 rows changed: %', pg_temp.old10d(); END IF;
  IF st->'bodies' IS DISTINCT FROM pre->'bodies' THEN RAISE EXCEPTION 'FAIL U00 a function changed: %', pg_temp.diff(pre, st); END IF;
  IF pg_temp.diff(pre, st) IS DISTINCT FROM 'rows:PermissionCatalogue' THEN RAISE EXCEPTION 'FAIL U00 changed more than the catalogue: %', pg_temp.diff(pre, st); END IF;
  IF pg_temp.vals10d() <> 0 THEN RAISE EXCEPTION 'FAIL U00 role values written: %', pg_temp.vals10d(); END IF;
  IF pg_temp.chk10d() IS DISTINCT FROM 'applied' THEN RAISE EXCEPTION 'FAIL U00 check query %', pg_temp.chk10d(); END IF;
  RAISE NOTICE 'PASS U00 186 rows 548bdc59..., the new row exactly, the 185 rows unchanged (1d86ca45...), every function and every other table unchanged, no role value written, check query applied: OK';
END $$;

-- U01 a second run changes nothing.
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10d_up) THEN RAISE EXCEPTION 'FAIL U01 the second run changed: %', pg_temp.diff((SELECT st FROM t10d_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- B01 et_pm_catalogue.
DO $$
DECLARE rows jsonb := pg_temp.call('et_pm_catalogue', jsonb_build_object('nMasterid', pg_temp.u(0))); pag text[]; lr jsonb; na jsonb;
BEGIN
  IF jsonb_array_length(rows) <> 186 THEN RAISE EXCEPTION 'FAIL B01 % rows', jsonb_array_length(rows); END IF;
  SELECT array_agg(e->>'cKey' ORDER BY n) INTO pag FROM jsonb_array_elements(rows) WITH ORDINALITY x(e, n)
   WHERE e->>'cHeading' = 'Documents' AND e->>'cGroup' = 'Pagination';
  IF pag IS DISTINCT FROM ARRAY['docs.paginate', 'docs.stop_pagination', 'docs.auto_hyperlink'] THEN RAISE EXCEPTION 'FAIL B01 Pagination %', pag; END IF;
  lr := rows->185;
  IF lr IS DISTINCT FROM '{"cKey": "docs.auto_hyperlink", "cHeading": "Documents", "cGroup": "Pagination", "cLabel": "Auto hyperlink", "bSensitive": true, "nOrder": 186, "nPMid": null}'::jsonb THEN
    RAISE EXCEPTION 'FAIL B01 last row %', lr;
  END IF;
  na := pg_temp.call('et_pm_catalogue', jsonb_build_object('nMasterid', pg_temp.u(40)));
  IF na IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb THEN RAISE EXCEPTION 'FAIL B01 non-admin %', na; END IF;
  RAISE NOTICE 'PASS B01 et_pm_catalogue: 186 rows, Pagination = Paginate, Stop pagination, Auto hyperlink; the new row whole; a non-admin still Not allowed: OK';
END $$;

-- B02 every global role: the same detail answer as before U00, Auto hyperlink off.
DO $$
DECLARE cur jsonb := pg_temp.gdet10d(); pre jsonb := (SELECT g FROM t10d_pre); bad text;
BEGIN
  IF (SELECT count(*) FROM jsonb_object_keys(cur)) < 5 THEN RAISE EXCEPTION 'FAIL B02 only % roles', (SELECT count(*) FROM jsonb_object_keys(cur)); END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_object_keys(cur) k WHERE cur->k IS DISTINCT FROM pre->k;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B02 detail changed for %', bad; END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_object_keys(cur) k WHERE (cur->k->'jOn') ? 'docs.auto_hyperlink';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B02 Auto hyperlink on for %', bad; END IF;
  RAISE NOTICE 'PASS B02 % global roles: detail (jOn, cVersion, everything) as before U00, Auto hyperlink off: OK', (SELECT count(*) FROM jsonb_object_keys(cur));
END $$;

-- B03 every valid (case, role) pair: the same case detail as before U00.
DO $$
DECLARE cur jsonb := pg_temp.cdet10d(); pre jsonb := (SELECT c FROM t10d_pre); bad text;
BEGIN
  IF (SELECT count(*) FROM jsonb_object_keys(cur)) < 10 THEN RAISE EXCEPTION 'FAIL B03 only % pairs', (SELECT count(*) FROM jsonb_object_keys(cur)); END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_object_keys(cur) k WHERE cur->k IS DISTINCT FROM pre->k;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B03 case detail changed for %', bad; END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_object_keys(cur) k WHERE (cur->k->'jOn') ? 'docs.auto_hyperlink';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B03 Auto hyperlink on for %', bad; END IF;
  RAISE NOTICE 'PASS B03 % (case, role) pairs: case detail as before U00, Auto hyperlink off: OK', (SELECT count(*) FROM jsonb_object_keys(cur));
END $$;

-- B04 coverage, global and per case.
DO $$ BEGIN
  IF pg_temp.cov10d() IS DISTINCT FROM (SELECT cov FROM t10d_pre) THEN RAISE EXCEPTION 'FAIL B04 coverage changed'; END IF;
  RAISE NOTICE 'PASS B04 global coverage and every case''s coverage as before U00: OK';
END $$;

-- D1 the rollback.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10d D1 G0');
\echo 'D1 G0: loading the down script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.down.sql
\set ON_ERROR_STOP on
\echo 'D1 G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10d D1 G0', 'down in the wrong database: refused, nothing changed');
\ir 2026-12-10d_auto_hyperlink_permission.down.sql
DO $$ BEGIN
  IF pg_temp.cat10d() IS DISTINCT FROM '{"n": 185, "h": "1d86ca45a08674ae6a984b0a255751c9"}'::jsonb THEN RAISE EXCEPTION 'FAIL D1 catalogue %', pg_temp.cat10d(); END IF;
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10d_pre) THEN RAISE EXCEPTION 'FAIL D1 not as before U00: %', pg_temp.diff((SELECT st FROM t10d_pre), pg_temp.state()); END IF;
  IF pg_temp.chk10d() IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'FAIL D1 check query %', pg_temp.chk10d(); END IF;
  RAISE NOTICE 'PASS D1 down: 185 rows 1d86ca45... again, the whole state exactly as before U00, check query ready: OK';
END $$;
\ir 2026-12-10d_auto_hyperlink_permission.down.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10d_pre) THEN RAISE EXCEPTION 'FAIL D1 the second down changed: %', pg_temp.diff((SELECT st FROM t10d_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D1 a second down changes nothing: OK';
END $$;

-- D2 the up script again.
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10d_up) THEN RAISE EXCEPTION 'FAIL D2 not as after U00: %', pg_temp.diff((SELECT st FROM t10d_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D2 up after the rollback: the same state as after U00: OK';
END $$;

-- S01 a global role saved with Auto hyperlink on, then off.
DO $$
DECLARE gid uuid; d0 jsonb; r jsonb; d1 jsonb; g text;
BEGIN
  SELECT id INTO STRICT gid FROM pg_temp.globals10d() id JOIN public."GlobalRole" x ON x."nRoleid" = id
   WHERE pg_temp.det9c(id)->>'msg' = '1' ORDER BY id LIMIT 1;
  d0 := pg_temp.det9c(gid);
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', gid, 'cVersion', d0->>'cVersion', 'jOn', d0->'jOn' || '["docs.auto_hyperlink"]'::jsonb));
  IF r->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'FAIL S01 save on %', r; END IF;
  d1 := pg_temp.det9c(gid);
  IF d1->'jOn' IS DISTINCT FROM d0->'jOn' || '["docs.auto_hyperlink"]'::jsonb THEN RAISE EXCEPTION 'FAIL S01 jOn after on %', d1->'jOn'; END IF;
  SELECT string_agg(x."cKey" || ':' || x."bOn", ',') INTO g FROM public."RoleCatalogueGrant" x WHERE x."nRoleid" = gid AND x."cKey" = 'docs.auto_hyperlink';
  IF g IS DISTINCT FROM 'docs.auto_hyperlink:true' THEN RAISE EXCEPTION 'FAIL S01 grant %', g; END IF;
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', gid, 'cVersion', d1->>'cVersion', 'jOn', d0->'jOn'));
  IF r->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'FAIL S01 save off %', r; END IF;
  IF pg_temp.det9c(gid)->'jOn' IS DISTINCT FROM d0->'jOn' THEN RAISE EXCEPTION 'FAIL S01 jOn after off %', pg_temp.det9c(gid)->'jOn'; END IF;
  RAISE NOTICE 'PASS S01 global role %: saved with Auto hyperlink on (listed last in jOn, grant row on), saved off again (jOn as before): OK', gid;
END $$;

-- S02 a case role (Witness in c3) saved with Auto hyperlink on.
DO $$
DECLARE wit uuid := pg_temp.wi(); d jsonb; r jsonb; g int;
BEGIN
  d := pg_temp.det10(3, wit);
  r := pg_temp.sv10(0, jsonb_build_object('nCaseid', pg_temp.c(3), 'nRoleid', wit, 'cVersion', d->>'cVersion', 'jOn', d->'jOn' || '["docs.auto_hyperlink"]'::jsonb));
  PERFORM pg_temp.ok10('S02 c3', 3, r);
  IF NOT (pg_temp.det10(3, wit)->'jOn') ? 'docs.auto_hyperlink' THEN RAISE EXCEPTION 'FAIL S02 case jOn %', pg_temp.det10(3, wit)->'jOn'; END IF;
  SELECT count(*) INTO g FROM public."CaseRoleCatalogueGrant" x WHERE x."nCaseid" = pg_temp.c(3) AND x."nRoleid" = wit AND x."cKey" = 'docs.auto_hyperlink' AND x."bOn";
  IF g <> 1 THEN RAISE EXCEPTION 'FAIL S02 % case grant rows', g; END IF;
  RAISE NOTICE 'PASS S02 Witness in c3 saved with Auto hyperlink on: case detail lists it, one case grant row on: OK';
END $$;

-- D3 the rollback while roles hold a value for Auto hyperlink: refused, nothing changed.
CALL pg_temp.mark('10d D3');
\echo 'D3: loading the down script while roles hold a value for Auto hyperlink. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.down.sql
\set ON_ERROR_STOP on
\echo 'D3: end of the expected ERROR lines.'
DO $$ BEGIN
  IF pg_temp.vals10d() < 2 OR pg_temp.cat10d()->>'n' <> '186' THEN RAISE EXCEPTION 'FAIL D3 values % catalogue %', pg_temp.vals10d(), pg_temp.cat10d(); END IF;
END $$;
CALL pg_temp.same('10d D3', 'down while roles hold Auto hyperlink values: refused, nothing changed, no role setting lost');

\echo 'ALL TESTS PASSED: 2026-12-10d_auto_hyperlink_permission (PRE G0 G1 G2 G3 U00 U01 B01 B02 B03 B04 D1 D2 S01 S02 D3): OK'
