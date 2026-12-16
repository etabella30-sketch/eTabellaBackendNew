-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 14:02:35 IST on the owner's "Yes, build index" typed in
-- the xsec session. Built in 2.0 s; valid and ready, 2,696 kB; read-only checks before (no such index, no invalid index,
-- no transaction open > 1 min) and after (15 indexes on BundleDetail, none invalid).
-- Step 1 of 2 for the section guard (dev_etabella_tech_uuid_2026-12-16_xsec_section_guard.sql refuses to
-- run without it). Adds an index on the folder of a document, public."BundleDetail"("nBundleid"), which production does
-- not have: the guard looks up "documents still in this folder's old section" whenever a folder changes section, and
-- without the index each lookup reads every document of that section.
-- Measured on the scratch copy (2026-12-16, rolled back): Admin Move of a 301-folder tree with 3,010 documents out of a
-- section of 77,000 documents: the guard took 2,687 ms at COMMIT without this index, 73 ms with it.
-- Built CONCURRENTLY: writes to "BundleDetail" go on while it builds (about 300,000 rows on production). It cannot run
-- inside a transaction, so this file has none. No data is changed.
-- If the build is interrupted, PostgreSQL leaves an INVALID index: the check below stops; run the rollback, then this.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_index_rollback.sql
-- =====================================================================================================================
\set ON_ERROR_STOP on
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
END $g$;
SET lock_timeout = '10s';
CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_bundledetail_nbundleid ON public."BundleDetail" ("nBundleid");
RESET lock_timeout;
DO $c$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indexrelid = 'public.idx_bundledetail_nbundleid'::regclass AND i.indisvalid AND i.indisready) THEN
    RAISE EXCEPTION 'Index idx_bundledetail_nbundleid is not valid (interrupted build). Run the rollback file, then this file again.';
  END IF;
  RAISE NOTICE 'Index idx_bundledetail_nbundleid on "BundleDetail"("nBundleid") is valid.';
END $c$;
