-- 2026-12-10e_role_page_display_rules.test.sql
--
-- Scratch-database test of 2026-12-10e_role_page_display_rules.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10d_auto_hyperlink_permission.test.sql first: the fixture is built, every
--     migration up to 2026-12-10d is loaded in release order and their checks run (so those tests pass again here); the
--     database is left with 2026-12-10d loaded, the state of production before this script. Helpers used from those
--     files: pg_temp.u, call, state, diff, mark, same, h, gdet10d, cdet10d, cov10d.
--   * Then this file tests:
--       PRE  the catalogue is 2026-12-10d's 186 rows (548bdc59...), no display column, et_pm_catalogue 2026-12-09c's body;
--            the header's read-only check says 'ready';
--       G0   the up script with etabella.expected_database naming another database: refused, nothing changed;
--       G1   the up script over a hand-edited catalogue row (the label of Paginate): refused, nothing changed;
--       G2   the up script while a display column already exists (bShowGlobal, empty): refused, nothing changed;
--       G3   the up script while et_pm_catalogue has another body: refused, nothing changed;
--       U00  the up script: 186 rows, hash d3c93238...; the seven old columns byte for byte (548bdc59...); the six columns
--            NOT NULL (cCaseLabel nullable), nShowOrder 1..186 unique (index); 152 offered globally, 131 in a case, one
--            case label; the moved groups, Live feed, Transcripts and Venue boxes as the owner set them; only
--            "PermissionCatalogue" rows and et_pm_catalogue's body differ from before; the check query says 'applied';
--       U01  a second run changes nothing;
--       B01  et_pm_catalogue: 186 rows in nOrder, 13 columns each; a non-admin still refused;
--       B02  every global role detail, B03 every (case, role) detail, B04 every coverage answer: as before U00;
--       N01  a new catalogue row without the display values is refused (NOT NULL): a later permission must say where it shows;
--       X01  2026-12-10d's up script run again: refused with its own Drift, nothing changed;
--       D1   the rollback: refused in another database; then the whole state is exactly the state before U00 (no display
--            column, no index, 2026-12-09c's et_pm_catalogue); a second down changes nothing;
--       D2   the up script again after the rollback: the same state as after U00;
--       D3   the rollback after a display value was changed by hand: refused, nothing changed (no later change lost).
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10e_role_page_display_rules.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10d_auto_hyperlink_permission.test.sql
\echo '---- 2026-12-10e_role_page_display_rules: the fixture is ready (2026-12-10d test passed) ----'

DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella_scratch_roles_%' THEN RAISE EXCEPTION 'ABORT: % is not an etabella_scratch_roles_* database', current_database(); END IF;
END $$;

-- Helpers.
-- cat10e(): the catalogue as the scripts check it: {n, h}.   old10e(): the hash of the seven columns of 2026-12-09c.
CREATE FUNCTION pg_temp.cat10e() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('n', count(*), 'h', md5(string_agg(c::text, '|' ORDER BY c."nOrder"))) FROM public."PermissionCatalogue" c $$;
CREATE FUNCTION pg_temp.old10e() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg(ROW(c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid")::text, '|' ORDER BY c."nOrder"))
    FROM public."PermissionCatalogue" c $$;
-- cols10e(): the display columns that exist, with their NOT NULL flag, e.g. {"cShowHeading": true, "cCaseLabel": false}.
CREATE FUNCTION pg_temp.cols10e() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_object_agg(column_name, is_nullable = 'NO'), '{}') FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue'
     AND column_name IN ('cShowHeading', 'cShowGroup', 'nShowOrder', 'bShowGlobal', 'bShowCase', 'cCaseLabel') $$;
-- chk10e(): the header's read-only check query, verbatim.
CREATE FUNCTION pg_temp.chk10e() RETURNS text LANGUAGE sql AS $$
  SELECT CASE WHEN n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871' THEN 'ready'
              WHEN n = 186 AND h = 'd3c932383d749688a889584361494dd6' THEN 'applied' ELSE 'drift' END
    FROM (SELECT count(*)::int AS n, md5(string_agg(c::text, '|' ORDER BY c."nOrder")) AS h
            FROM public."PermissionCatalogue" c) s $$;
-- show10e(key): the display values of one key as text, 'heading|group|global|case|label'.
CREATE FUNCTION pg_temp.show10e(p_key text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r jsonb;
BEGIN
  SELECT to_jsonb(c) INTO r FROM public."PermissionCatalogue" c WHERE c."cKey" = p_key;
  RETURN concat_ws('|', r->>'cShowHeading', r->>'cShowGroup', r->>'bShowGlobal', r->>'bShowCase', COALESCE(r->>'cCaseLabel', '-'));
END $$;
-- The answers before this script ever ran.
CREATE TEMP TABLE t10e_pre AS SELECT pg_temp.state() AS st, pg_temp.gdet10d() AS g, pg_temp.cdet10d() AS c, pg_temp.cov10d() AS cov;

-- PRE
DO $$ BEGIN
  IF pg_temp.cat10e() IS DISTINCT FROM '{"n": 186, "h": "548bdc59a601967d9e373c0bc09d0871"}'::jsonb THEN RAISE EXCEPTION 'FAIL PRE catalogue %', pg_temp.cat10e(); END IF;
  IF pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL PRE display columns %', pg_temp.cols10e(); END IF;
  IF pg_temp.h('public.et_pm_catalogue(json, refcursor)') IS DISTINCT FROM '28823957c0e070bfe3c0194aa9b28e94' THEN RAISE EXCEPTION 'FAIL PRE et_pm_catalogue %', pg_temp.h('public.et_pm_catalogue(json, refcursor)'); END IF;
  IF pg_temp.chk10e() IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'FAIL PRE check query %', pg_temp.chk10e(); END IF;
  RAISE NOTICE 'PASS PRE 186 rows 548bdc59..., no display column, et_pm_catalogue 2026-12-09c''s body, check query ready: OK';
END $$;

-- G0 the up script with etabella.expected_database naming another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10e G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10e_role_page_display_rules.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
DO $$ BEGIN IF pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL G0 columns %', pg_temp.cols10e(); END IF; END $$;
CALL pg_temp.same('10e G0', 'wrong database: refused, nothing changed');

-- G1 a hand-edited catalogue row: refused, nothing changed; the label is put back afterwards.
UPDATE public."PermissionCatalogue" SET "cLabel" = 'Paginate (edited)' WHERE "cKey" = 'docs.paginate';
CALL pg_temp.mark('10e G1');
\echo 'G1: loading the up script over a hand-edited catalogue row. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10e_role_page_display_rules.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
DO $$ BEGIN IF pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL G1 columns %', pg_temp.cols10e(); END IF; END $$;
CALL pg_temp.same('10e G1', 'up over a hand-edited catalogue: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "cLabel" = 'Paginate' WHERE "cKey" = 'docs.paginate';

-- G2 a display column already there (empty): refused, nothing changed; the test's column is dropped afterwards.
ALTER TABLE public."PermissionCatalogue" ADD COLUMN "bShowGlobal" boolean;
CALL pg_temp.mark('10e G2');
\echo 'G2: loading the up script while bShowGlobal already exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10e_role_page_display_rules.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
DO $$ BEGIN IF pg_temp.cols10e() <> '{"bShowGlobal": false}'::jsonb THEN RAISE EXCEPTION 'FAIL G2 columns %', pg_temp.cols10e(); END IF; END $$;
CALL pg_temp.same('10e G2', 'up while a display column exists: refused, nothing changed');
ALTER TABLE public."PermissionCatalogue" DROP COLUMN "bShowGlobal";  -- the test's own empty column, scratch database only

-- G3 et_pm_catalogue changed by hand: refused, nothing changed (same() puts its body back).
CALL pg_temp.mark('10e G3', 'public.et_pm_catalogue(json, refcursor)');
\echo 'G3: loading the up script while et_pm_catalogue has another body. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10e_role_page_display_rules.up.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
DO $$ BEGIN IF pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL G3 columns %', pg_temp.cols10e(); END IF; END $$;
CALL pg_temp.same('10e G3', 'up over a hand-changed et_pm_catalogue: refused, nothing changed');

DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_pre) THEN RAISE EXCEPTION 'FAIL G* the guard tests left a change: %', pg_temp.diff((SELECT st FROM t10e_pre), pg_temp.state()); END IF;
  IF pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL G* columns left %', pg_temp.cols10e(); END IF;
  RAISE NOTICE 'PASS G* after the guard tests the state is exactly as before them: OK';
END $$;

-- U00 the up script.
\ir 2026-12-10e_role_page_display_rules.up.sql
CREATE TEMP TABLE t10e_up AS SELECT pg_temp.state() AS st;
DO $$
DECLARE pre jsonb := (SELECT st FROM t10e_pre); st jsonb := (SELECT st FROM t10e_up); bad text; ord int[]; pag text[];
BEGIN
  IF pg_temp.cat10e() IS DISTINCT FROM '{"n": 186, "h": "d3c932383d749688a889584361494dd6"}'::jsonb THEN RAISE EXCEPTION 'FAIL U00 catalogue %', pg_temp.cat10e(); END IF;
  IF pg_temp.old10e() IS DISTINCT FROM '548bdc59a601967d9e373c0bc09d0871' THEN RAISE EXCEPTION 'FAIL U00 the seven old columns changed: %', pg_temp.old10e(); END IF;
  IF pg_temp.cols10e() IS DISTINCT FROM '{"cShowHeading": true, "cShowGroup": true, "nShowOrder": true, "bShowGlobal": true, "bShowCase": true, "cCaseLabel": false}'::jsonb THEN
    RAISE EXCEPTION 'FAIL U00 columns %', pg_temp.cols10e();
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indexrelid = to_regclass('public."PermissionCatalogue_nShowOrder_key"') AND i.indisunique) THEN RAISE EXCEPTION 'FAIL U00 no unique index on nShowOrder'; END IF;
  SELECT array_agg("nShowOrder" ORDER BY "nShowOrder") INTO ord FROM public."PermissionCatalogue";
  IF ord IS DISTINCT FROM (SELECT array_agg(g ORDER BY g) FROM generate_series(1, 186) g) THEN RAISE EXCEPTION 'FAIL U00 nShowOrder is not 1..186'; END IF;
  IF (SELECT count(*) FROM public."PermissionCatalogue" WHERE "bShowGlobal") <> 152 THEN RAISE EXCEPTION 'FAIL U00 global %', (SELECT count(*) FROM public."PermissionCatalogue" WHERE "bShowGlobal"); END IF;
  IF (SELECT count(*) FROM public."PermissionCatalogue" WHERE "bShowCase") <> 131 THEN RAISE EXCEPTION 'FAIL U00 case %', (SELECT count(*) FROM public."PermissionCatalogue" WHERE "bShowCase"); END IF;
  IF (SELECT array_agg("cKey" || '=' || "cCaseLabel") FROM public."PermissionCatalogue" WHERE "cCaseLabel" IS NOT NULL)
     IS DISTINCT FROM ARRAY['access.remove_role=Remove roles created in this case'] THEN RAISE EXCEPTION 'FAIL U00 case labels'; END IF;
  -- The owner's rulings, one per kind.
  SELECT string_agg(k || ' ' || pg_temp.show10e(k), '; ') INTO bad FROM (VALUES
      ('people.view_participants', 'Presentation|Participants|true|true|-'),
      ('people.export_participants', 'Presentation|Participants|true|false|-'),
      ('tr.download_transcript_pdf', 'Documents|Transcript|true|true|-'),
      ('tr.view_transcripts', 'Transcripts|Transcripts|false|false|-'),
      ('rt.view_live_feed', 'Realtime|Live feed|true|false|-'),
      ('rt.acknowledge_warnings', 'Realtime|Venue session|false|true|-'),
      ('case.view_case', 'Case|Case record|true|true|-'),
      ('case.delete_case', 'Case|Lifecycle|true|false|-'),
      ('access.remove_role', 'Roles and access|Case roles|true|true|Remove roles created in this case'),
      ('docs.open_preview', 'Documents|Bundles and files|true|false|-')) AS x(k, want)
   WHERE pg_temp.show10e(k) IS DISTINCT FROM want;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U00 rulings: %', bad; END IF;
  IF EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cShowHeading" = 'Venue boxes' AND ("bShowGlobal" OR "bShowCase")) THEN RAISE EXCEPTION 'FAIL U00 Venue boxes offered'; END IF;
  SELECT array_agg("cKey" ORDER BY "nShowOrder") INTO pag FROM public."PermissionCatalogue" WHERE "cShowHeading" = 'Documents' AND "cShowGroup" = 'Pagination';
  IF pag IS DISTINCT FROM ARRAY['docs.paginate', 'docs.stop_pagination', 'docs.auto_hyperlink'] THEN RAISE EXCEPTION 'FAIL U00 Pagination %', pag; END IF;
  IF pg_temp.diff(pre, st) IS DISTINCT FROM 'bodies:et_pm_catalogue(json,refcursor), rows:PermissionCatalogue' THEN RAISE EXCEPTION 'FAIL U00 changed: %', pg_temp.diff(pre, st); END IF;
  IF pg_temp.h('public.et_pm_catalogue(json, refcursor)') IS DISTINCT FROM 'bf0f7806a4154296b7641152e6c6926e' THEN RAISE EXCEPTION 'FAIL U00 et_pm_catalogue %', pg_temp.h('public.et_pm_catalogue(json, refcursor)'); END IF;
  IF pg_temp.chk10e() IS DISTINCT FROM 'applied' THEN RAISE EXCEPTION 'FAIL U00 check query %', pg_temp.chk10e(); END IF;
  RAISE NOTICE 'PASS U00 186 rows d3c93238..., seven old columns unchanged (548bdc59...), six columns (five NOT NULL), nShowOrder 1..186 unique, 152 global / 131 case / 1 case label, the owner''s rulings, only the catalogue rows and et_pm_catalogue changed, check query applied: OK';
END $$;

-- U01 a second run changes nothing.
\ir 2026-12-10e_role_page_display_rules.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_up) THEN RAISE EXCEPTION 'FAIL U01 the second run changed: %', pg_temp.diff((SELECT st FROM t10e_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- B01 et_pm_catalogue.
DO $$
DECLARE rows jsonb := pg_temp.call('et_pm_catalogue', jsonb_build_object('nMasterid', pg_temp.u(0))); keys text[]; nord int[]; na jsonb; r jsonb;
BEGIN
  IF jsonb_array_length(rows) <> 186 THEN RAISE EXCEPTION 'FAIL B01 % rows', jsonb_array_length(rows); END IF;
  SELECT array_agg(k ORDER BY k) INTO keys FROM jsonb_object_keys(rows->0) k;
  IF keys IS DISTINCT FROM ARRAY['bSensitive', 'bShowCase', 'bShowGlobal', 'cCaseLabel', 'cGroup', 'cHeading', 'cKey', 'cLabel', 'cShowGroup', 'cShowHeading', 'nOrder', 'nPMid', 'nShowOrder'] THEN
    RAISE EXCEPTION 'FAIL B01 columns %', keys;
  END IF;
  SELECT array_agg((e->>'nOrder')::int ORDER BY n) INTO nord FROM jsonb_array_elements(rows) WITH ORDINALITY x(e, n);
  IF nord IS DISTINCT FROM (SELECT array_agg(c."nOrder" ORDER BY c."nOrder") FROM public."PermissionCatalogue" c) THEN RAISE EXCEPTION 'FAIL B01 not in nOrder'; END IF;
  SELECT e INTO r FROM jsonb_array_elements(rows) e WHERE e->>'cKey' = 'access.remove_role';
  IF r->>'cCaseLabel' IS DISTINCT FROM 'Remove roles created in this case' OR r->>'bShowCase' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'FAIL B01 remove_role %', r; END IF;
  na := pg_temp.call('et_pm_catalogue', jsonb_build_object('nMasterid', pg_temp.u(40)));
  IF na IS DISTINCT FROM '[{"msg": -1, "value": "Not allowed"}]'::jsonb THEN RAISE EXCEPTION 'FAIL B01 non-admin %', na; END IF;
  RAISE NOTICE 'PASS B01 et_pm_catalogue: 186 rows in nOrder with the seven old and six new columns; a non-admin still Not allowed: OK';
END $$;

-- B02 every global role, B03 every (case, role) pair, B04 coverage: the same answers as before U00.
DO $$
DECLARE cur jsonb := pg_temp.gdet10d(); pre jsonb := (SELECT g FROM t10e_pre); bad text;
BEGIN
  IF (SELECT count(*) FROM jsonb_object_keys(cur)) < 5 THEN RAISE EXCEPTION 'FAIL B02 only % roles', (SELECT count(*) FROM jsonb_object_keys(cur)); END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_object_keys(cur) k WHERE cur->k IS DISTINCT FROM pre->k;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B02 detail changed for %', bad; END IF;
  RAISE NOTICE 'PASS B02 % global roles: detail (jOn, cVersion, everything) as before U00: OK', (SELECT count(*) FROM jsonb_object_keys(cur));
END $$;
DO $$
DECLARE cur jsonb := pg_temp.cdet10d(); pre jsonb := (SELECT c FROM t10e_pre); bad text;
BEGIN
  IF (SELECT count(*) FROM jsonb_object_keys(cur)) < 10 THEN RAISE EXCEPTION 'FAIL B03 only % pairs', (SELECT count(*) FROM jsonb_object_keys(cur)); END IF;
  SELECT string_agg(k, ', ') INTO bad FROM jsonb_object_keys(cur) k WHERE cur->k IS DISTINCT FROM pre->k;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B03 case detail changed for %', bad; END IF;
  RAISE NOTICE 'PASS B03 % (case, role) pairs: case detail (jOn, cVersion) as before U00: OK', (SELECT count(*) FROM jsonb_object_keys(cur));
END $$;
DO $$ BEGIN
  IF pg_temp.cov10d() IS DISTINCT FROM (SELECT cov FROM t10e_pre) THEN RAISE EXCEPTION 'FAIL B04 coverage changed'; END IF;
  RAISE NOTICE 'PASS B04 global coverage and every case''s coverage as before U00: OK';
END $$;

-- N01 a new permission without display values: refused by NOT NULL, nothing written.
DO $$ BEGIN
  BEGIN
    INSERT INTO public."PermissionCatalogue" ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid")
    VALUES ('zz.new_10e', 'Documents', 'Pagination', 'New', false, 187, NULL);
    RAISE EXCEPTION 'FAIL N01 a row without display values was stored';
  EXCEPTION WHEN not_null_violation THEN NULL;
  END;
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_up) THEN RAISE EXCEPTION 'FAIL N01 changed: %', pg_temp.diff((SELECT st FROM t10e_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS N01 a new catalogue row without the display values is refused (not_null_violation), nothing written: OK';
END $$;

-- X01 2026-12-10d's up script again: refused by its own drift guard, nothing changed.
CALL pg_temp.mark('10e X01');
\echo 'X01: loading 2026-12-10d''s up script after this one. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10d_auto_hyperlink_permission.up.sql
\set ON_ERROR_STOP on
\echo 'X01: end of the expected ERROR lines.'
CALL pg_temp.same('10e X01', '2026-12-10d up after 10e: refused by its drift guard, nothing changed');

-- D1 the rollback.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10e D1 G0');
\echo 'D1 G0: loading the down script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10e_role_page_display_rules.down.sql
\set ON_ERROR_STOP on
\echo 'D1 G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10e D1 G0', 'down in the wrong database: refused, nothing changed');
\ir 2026-12-10e_role_page_display_rules.down.sql
DO $$ BEGIN
  IF pg_temp.cat10e() IS DISTINCT FROM '{"n": 186, "h": "548bdc59a601967d9e373c0bc09d0871"}'::jsonb THEN RAISE EXCEPTION 'FAIL D1 catalogue %', pg_temp.cat10e(); END IF;
  IF pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL D1 columns left %', pg_temp.cols10e(); END IF;
  IF to_regclass('public."PermissionCatalogue_nShowOrder_key"') IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 index left'; END IF;
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_pre) THEN RAISE EXCEPTION 'FAIL D1 not as before U00: %', pg_temp.diff((SELECT st FROM t10e_pre), pg_temp.state()); END IF;
  IF pg_temp.chk10e() IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'FAIL D1 check query %', pg_temp.chk10e(); END IF;
  RAISE NOTICE 'PASS D1 down: no display column, no index, 2026-12-09c''s et_pm_catalogue, the whole state exactly as before U00, check query ready: OK';
END $$;
\ir 2026-12-10e_role_page_display_rules.down.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_pre) OR pg_temp.cols10e() <> '{}'::jsonb THEN RAISE EXCEPTION 'FAIL D1 the second down changed: %', pg_temp.diff((SELECT st FROM t10e_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D1 a second down changes nothing: OK';
END $$;

-- D2 the up script again.
\ir 2026-12-10e_role_page_display_rules.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_up) THEN RAISE EXCEPTION 'FAIL D2 not as after U00: %', pg_temp.diff((SELECT st FROM t10e_up), pg_temp.state()); END IF;
  IF pg_temp.chk10e() IS DISTINCT FROM 'applied' THEN RAISE EXCEPTION 'FAIL D2 check query %', pg_temp.chk10e(); END IF;
  RAISE NOTICE 'PASS D2 up after the rollback: the same state as after U00: OK';
END $$;

-- D3 a display value changed by hand, then the rollback: refused, nothing changed; the value is put back afterwards.
UPDATE public."PermissionCatalogue" SET "bShowCase" = true WHERE "cKey" = 'case.delete_case';
CALL pg_temp.mark('10e D3');
\echo 'D3: loading the down script after a display value was changed. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10e_role_page_display_rules.down.sql
\set ON_ERROR_STOP on
\echo 'D3: end of the expected ERROR lines.'
DO $$ BEGIN IF pg_temp.cols10e() = '{}'::jsonb THEN RAISE EXCEPTION 'FAIL D3 the columns were dropped'; END IF; END $$;
CALL pg_temp.same('10e D3', 'down after a display value changed: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "bShowCase" = false WHERE "cKey" = 'case.delete_case';
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10e_up) THEN RAISE EXCEPTION 'FAIL D3 not as after U00: %', pg_temp.diff((SELECT st FROM t10e_up), pg_temp.state()); END IF;
END $$;

\echo 'ALL TESTS PASSED: 2026-12-10e_role_page_display_rules (PRE G0 G1 G2 G3 U00 U01 B01 B02 B03 B04 N01 X01 D1 D2 D3): OK'
