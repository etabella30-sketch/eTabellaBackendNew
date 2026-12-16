-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_index.sql: drops the index
-- idx_bundledetail_nbundleid (CONCURRENTLY, writes go on). Roll the guard back first
-- (dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_rollback.sql): without the index it is slow, not wrong.
-- No data is read or changed.
\set ON_ERROR_STOP on
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
END $g$;
DROP INDEX CONCURRENTLY IF EXISTS public.idx_bundledetail_nbundleid;
