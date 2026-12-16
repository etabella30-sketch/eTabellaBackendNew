-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts.sql: drops the 4 functions it added.
-- No table and no row is touched (the script made none). The old et_activity_bundledata and et_case_bundle_sizes were
-- never changed, so nothing is restored. Roll coreapi back FIRST (the new coreapi calls these functions).
\set ON_ERROR_STOP on
BEGIN;
DO $guard$
BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_s1%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
END
$guard$;
DROP FUNCTION IF EXISTS public.et_case_bundle_sizes_scoped(json, refcursor);
DROP FUNCTION IF EXISTS public.et_activity_bundledata_scoped(json, refcursor, refcursor);
DROP FUNCTION IF EXISTS public.et_case_home_visible_docs(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_case_home_visible_folders(uuid, uuid);
COMMIT;
