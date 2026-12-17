-- 2026-12-10g_case_members_bulk_add.down.sql
--
-- Rollback of 2026-12-10g_case_members_bulk_add.up.sql: removes the two functions it added
-- (et_case_members_bulk_add, et_case_members_export). Nothing else.
-- CaseMemberImportLog is kept on purpose: dropping it deletes audit rows and needs the owner's approval.
-- Without the functions the coreapi routes members/bulk-add and members/export fail; Add user and the other screens are
-- not affected. Running the up script again later reuses the kept table and its rows.
--
--   * One transaction; the same database guard as the up script.
--   * Refused when either function exists with a body other than the up script's own (changed by hand since): nothing is
--     removed. A second run (the functions are already gone) changes nothing.
-- Run (with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10g_case_members_bulk_add.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
DECLARE n_any int; n_own int;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  SELECT count(p.oid),
         count(p.oid) FILTER (WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own)
    INTO n_any, n_own
    FROM (VALUES ('public.et_case_members_bulk_add(json, refcursor)', '9e3da31801768ff5718c0e5eea07dd20'),
                 ('public.et_case_members_export(json, refcursor)',   'c522ce40181a41ea126893a58b7e5980')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
  IF n_own <> n_any THEN
    RAISE EXCEPTION 'Drift: % of the existing % functions have another body than the up script''s (changed by hand); nothing was removed', n_any - n_own, n_any;
  END IF;
END $$;

DROP FUNCTION IF EXISTS public.et_case_members_bulk_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_members_export(json, refcursor);

COMMIT;
