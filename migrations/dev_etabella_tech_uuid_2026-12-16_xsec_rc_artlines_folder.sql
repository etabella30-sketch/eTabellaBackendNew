-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 13:13:59 IST on the owner's "Approve R-C" (and again
-- "Approve D2 and D3, leave D4"). Backup first (full rows, read-only). Dry runs: iso copy (rolled back), prod (rolled
-- back). Commit: UPDATE 1; cross-section parent links 450 -> 449. Verified read-only after: Art Lines gone from every
-- check; every other row of the check pack unchanged; no other table references the folder.
-- Write-up: side-session notes xsec-folder-links-findings-2026-12-16.md, repair R-C, finding X1.
-- =====================================================================================================================
-- Repair R-C: case "Art Lines Contracting Co LLC -v- Alfanar Co Dubai Branch". The empty SHARED folder "New Folder"
-- 1cb33c6d sat under user e869d288's PRIVATE "New Folder" 0e7d79cb, so folder search handed that private folder (name +
-- section id) to the other 29 members. The folder moves into the private section where its parent is.
-- Rollback: dev_etabella_tech_uuid_2026-12-16_xsec_rc_artlines_folder_rollback.sql
-- Repair R-C (Art Lines Contracting Co LLC -v- Alfanar Co Dubai Branch), APPROVED by the owner 2026-12-16 ("Approve R-C").
-- One row: the empty shared "New Folder" 1cb33c6d sits under e869d288's private "New Folder" 0e7d79cb. Move it into
-- that private section (ccd6d229), where its parent is. Nothing else changes; no row is deleted.
-- Triggers fired: update_public_bundlemaster_modtime (stamps the row) and the SymmetricDS capture trigger (engine dead).
-- trg_bundlemaster_parent_move does NOT fire (it is UPDATE OF "nParentBundleid"); counts stay (0 files).
-- ZnSectionid (legacy mirror, read only by the dead SymmetricDS triggers) is left as is, as in the approved statement.
-- Run with psql -v commit=0 (dry run, rolled back) or -v commit=1 (commit).
-- ROLLBACK (if ever needed):
--   UPDATE "BundleMaster" SET "nSectionid" = '6bde7801-afb6-475a-b9d5-c7849e71fe5a'
--    WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b' AND "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5';
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL statement_timeout = '30s';
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' THEN RAISE EXCEPTION 'ABORT wrong database'; END IF;
  IF (SELECT count(*) FROM "BundleMaster" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b'
        AND "nSectionid" = '6bde7801-afb6-475a-b9d5-c7849e71fe5a' AND "nParentBundleid" = '0e7d79cb-8605-4970-81f9-34a1decbc671') <> 1
    THEN RAISE EXCEPTION 'ABORT row is not as recorded'; END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nParentBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b')
     OR EXISTS (SELECT 1 FROM "BundleDetail" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b')
     OR EXISTS (SELECT 1 FROM "BDAssignment" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b')
    THEN RAISE EXCEPTION 'ABORT folder is not empty any more'; END IF;
  -- extra abort-only guards: the parent is in the target section, and both sections are what was recorded
  IF NOT EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nBundleid" = '0e7d79cb-8605-4970-81f9-34a1decbc671'
                   AND "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5')
    THEN RAISE EXCEPTION 'ABORT parent is not in the private section any more'; END IF;
  IF NOT EXISTS (SELECT 1 FROM "SectionMaster" WHERE "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5'
                   AND "cFoldertype" = 'CB' AND "nUserid" = 'e869d288-6382-40ad-9479-c85d056b45ce'
                   AND "nCaseid" = 'f6d8408d-46b6-4a62-b19c-a05ed22b677f')
     OR NOT EXISTS (SELECT 1 FROM "SectionMaster" WHERE "nSectionid" = '6bde7801-afb6-475a-b9d5-c7849e71fe5a'
                   AND "cFoldertype" = 'MB' AND "nUserid" IS NULL AND "nCaseid" = 'f6d8408d-46b6-4a62-b19c-a05ed22b677f')
    THEN RAISE EXCEPTION 'ABORT sections are not as recorded'; END IF;
  RAISE NOTICE 'guards pass';
END $g$;

UPDATE "BundleMaster" SET "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5'
 WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b' AND "nSectionid" = '6bde7801-afb6-475a-b9d5-c7849e71fe5a';  -- expect UPDATE 1

DO $c$ DECLARE n int; BEGIN
  IF NOT EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b'
                   AND "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5'
                   AND "nParentBundleid" = '0e7d79cb-8605-4970-81f9-34a1decbc671')
    THEN RAISE EXCEPTION 'ABORT row did not change as expected'; END IF;
  SELECT count(*) INTO n FROM "BundleMaster" c JOIN "BundleMaster" p ON p."nBundleid" = c."nParentBundleid"
   WHERE c."nSectionid" <> p."nSectionid";
  IF n <> 449 THEN RAISE EXCEPTION 'ABORT cross-section links = % (expected 449)', n; END IF;
  RAISE NOTICE 'after-check pass: cross-section links = %', n;
END $c$;

SELECT "nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "nHierarchyDepth", "nFileCount", "nFileCountDescendant",
       "last_modified_at"
  FROM "BundleMaster" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b';

\if :commit
COMMIT;
\echo '== COMMITTED'
\else
ROLLBACK;
\echo '== DRY RUN, rolled back'
\endif
