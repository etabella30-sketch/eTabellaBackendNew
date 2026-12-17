-- 2026-12-11b_case_card_global_offer.test.sql
--
-- Scratch-database test of 2026-12-11b_case_card_global_offer.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-11a_my_admin_scope.test.sql first: the fixture is built, every migration
--     of the roles chain up to 2026-12-11a is loaded in release order and their checks run. Helpers used from those
--     files: pg_temp.mark, same, eq11a.
--   * Then this file tests:
--       PRE  the four rows are offered globally, not in a case; the check says 'ready';
--       G0   the up script in another database: refused, nothing changed;
--       G1   one of the four already changed by hand (half-done state): refused with Drift, nothing changed;
--       U00  the up script: exactly the four "bShowGlobal" values change; every other column and row, and every role
--            grant, stays; 'applied';
--       U01  a second run changes nothing;
--       D1   the rollback: back to the state before U00 ('ready'); run again: refused, nothing changed;
--       D2   the up script again: 'applied'.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Nothing is rolled back at the end: throw the scratch database away.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-11b_case_card_global_offer.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-11a_my_admin_scope.test.sql
\echo '---- 2026-12-11b_case_card_global_offer: the fixture is ready (2026-12-11a test passed) ----'

DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella_scratch_roles_%' THEN RAISE EXCEPTION 'ABORT: % is not an etabella_scratch_roles_* database', current_database(); END IF;
END $$;

-- k11b(): the four keys. chk11b(): the header's read-only check. off11b(): the four bShowGlobal values, in key order.
-- cat11b(): the catalogue with the four bShowGlobal values masked. grants11b(): every stored role grant.
CREATE FUNCTION pg_temp.k11b() RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['case.archive_and_unarchive_case', 'case.create_case', 'case.delete_case', 'case.set_rt_simulation_document_source'] $$;
CREATE FUNCTION pg_temp.chk11b() RETURNS text LANGUAGE sql AS $$
  SELECT CASE WHEN count(*) = 4 AND bool_and(c."bShowGlobal")     THEN 'ready'
              WHEN count(*) = 4 AND bool_and(NOT c."bShowGlobal") THEN 'applied' ELSE 'drift' END
    FROM public."PermissionCatalogue" c
   WHERE c."cKey" IN ('case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
                      'case.set_rt_simulation_document_source')
     AND c."nPMid" IS NULL AND c."bShowCase" = false $$;
CREATE FUNCTION pg_temp.off11b() RETURNS boolean[] LANGUAGE sql AS $$
  SELECT array_agg(c."bShowGlobal" ORDER BY c."cKey") FROM public."PermissionCatalogue" c WHERE c."cKey" = ANY (pg_temp.k11b()) $$;
CREATE FUNCTION pg_temp.cat11b() RETURNS text LANGUAGE sql AS $$
  SELECT count(*)::text || ' ' || md5(string_agg(CASE WHEN c."cKey" = ANY (pg_temp.k11b()) THEN (to_jsonb(c) - 'bShowGlobal')::text
                                                      ELSE to_jsonb(c)::text END, '|' ORDER BY c."nOrder", c."cKey"))
    FROM public."PermissionCatalogue" c $$;
CREATE FUNCTION pg_temp.grants11b() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT count(*)::text || ' ' || COALESCE(md5(string_agg(to_jsonb(g)::text, '|' ORDER BY to_jsonb(g)::text)), '-')
            FROM public."RoleCatalogueGrant" g)
      || ' / '
      || (SELECT count(*)::text || ' ' || COALESCE(md5(string_agg(to_jsonb(g)::text, '|' ORDER BY to_jsonb(g)::text)), '-')
            FROM public."CaseRoleCatalogueGrant" g) $$;

-- mark11b / same11b: pg_temp.mark / same (function bodies and the earlier tests' state) plus this file's own rows: the
-- four values, the rest of the catalogue and every role grant.
CREATE TEMP TABLE t11b (label text PRIMARY KEY, snap text NOT NULL);
CREATE FUNCTION pg_temp.snap11b() RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.off11b()::text || ' ' || pg_temp.cat11b() || ' ' || pg_temp.grants11b() $$;
CREATE PROCEDURE pg_temp.mark11b(p_label text) LANGUAGE plpgsql AS $$
BEGIN
  CALL pg_temp.mark(p_label);
  INSERT INTO t11b VALUES (p_label, pg_temp.snap11b());
END $$;
CREATE PROCEDURE pg_temp.same11b(p_label text, p_pass text) LANGUAGE plpgsql AS $$
BEGIN
  IF pg_temp.snap11b() IS DISTINCT FROM (SELECT t.snap FROM t11b t WHERE t.label = p_label) THEN
    RAISE EXCEPTION 'FAIL % the catalogue or a role grant changed', p_label;
  END IF;
  CALL pg_temp.same(p_label, p_pass);
END $$;

-- PRE
DO $$ BEGIN
  PERFORM pg_temp.eq11a('11b PRE check query', pg_temp.chk11b(), 'ready');
  PERFORM pg_temp.eq11a('11b PRE offered globally', pg_temp.off11b(), ARRAY[true, true, true, true]);
  IF (SELECT count(*) FROM public."PermissionCatalogue" c WHERE c."cKey" = ANY (pg_temp.k11b()) AND c."bShowCase") <> 0 THEN
    RAISE EXCEPTION 'FAIL 11b PRE: one of the four is offered in a case';
  END IF;
  RAISE NOTICE 'PASS 11b PRE the four are offered on the global pages only; the check says ready: OK';
END $$;

-- G0 another database.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark11b('11b G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11b_case_card_global_offer.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same11b('11b G0', 'the up script in another database: refused, nothing changed');

-- G1 half-done by hand: one of the four already off.
UPDATE public."PermissionCatalogue" SET "bShowGlobal" = false WHERE "cKey" = 'case.delete_case';
CALL pg_temp.mark11b('11b G1');
\echo 'G1: loading the up script while one of the four rows was changed by hand. It must be refused with Drift: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11b_case_card_global_offer.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same11b('11b G1', 'a half-done state: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "bShowGlobal" = true WHERE "cKey" = 'case.delete_case';

-- U00 the up script.
CREATE TEMP TABLE before11b AS SELECT pg_temp.cat11b() AS cat, pg_temp.grants11b() AS grants;
\ir 2026-12-11b_case_card_global_offer.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('11b U00 check query', pg_temp.chk11b(), 'applied');
  PERFORM pg_temp.eq11a('11b U00 four off', pg_temp.off11b(), ARRAY[false, false, false, false]);
  PERFORM pg_temp.eq11a('11b U00 the rest of the catalogue', pg_temp.cat11b(), (SELECT cat FROM before11b));
  PERFORM pg_temp.eq11a('11b U00 role grants', pg_temp.grants11b(), (SELECT grants FROM before11b));
  IF NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'case.view_case' AND "bShowGlobal" AND "bShowCase")
     OR NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'case.edit_case_details' AND "bShowGlobal" AND "bShowCase") THEN
    RAISE EXCEPTION 'FAIL 11b U00: View case / Edit case details must stay offered on both pages';
  END IF;
  RAISE NOTICE 'PASS 11b U00 exactly the four bShowGlobal values changed; the rest and every role grant stayed: OK';
END $$;

-- U01 a second run changes nothing.
CALL pg_temp.mark11b('11b U01');
\ir 2026-12-11b_case_card_global_offer.up.sql
CALL pg_temp.same11b('11b U01', 'a second run changes nothing');

-- D1 the rollback, then again (refused).
\ir 2026-12-11b_case_card_global_offer.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('11b D1 check query', pg_temp.chk11b(), 'ready');
  PERFORM pg_temp.eq11a('11b D1 four on', pg_temp.off11b(), ARRAY[true, true, true, true]);
  PERFORM pg_temp.eq11a('11b D1 the rest of the catalogue', pg_temp.cat11b(), (SELECT cat FROM before11b));
  PERFORM pg_temp.eq11a('11b D1 role grants', pg_temp.grants11b(), (SELECT grants FROM before11b));
  RAISE NOTICE 'PASS 11b D1 the rollback gives back exactly the state before U00: OK';
END $$;
CALL pg_temp.mark11b('11b D1b');
\echo 'D1: loading the rollback a second time. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11b_case_card_global_offer.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same11b('11b D1b', 'the rollback run again: refused, nothing changed');

-- D2 the up script again.
\ir 2026-12-11b_case_card_global_offer.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('11b D2 check query', pg_temp.chk11b(), 'applied');
  RAISE NOTICE 'PASS 11b D2 the up script again: applied: OK';
END $$;

\echo '==== 2026-12-11b_case_card_global_offer: ALL PASS ===='
