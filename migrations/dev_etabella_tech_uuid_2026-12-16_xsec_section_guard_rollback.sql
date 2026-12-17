-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_xsec_section_guard.sql: removes the folder and document section guard
-- (its two constraint triggers and two trigger functions) and nothing else. No data is read or changed; folders and
-- documents written while the guard was in place stay as they are.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '10s';
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
END $g$;
DROP TRIGGER IF EXISTS trg_bundlemaster_section_guard ON public."BundleMaster";
DROP TRIGGER IF EXISTS trg_bundledetail_section_guard ON public."BundleDetail";
DROP FUNCTION IF EXISTS public.fn_bundlemaster_section_guard();
DROP FUNCTION IF EXISTS public.fn_bundledetail_section_guard();
COMMIT;
