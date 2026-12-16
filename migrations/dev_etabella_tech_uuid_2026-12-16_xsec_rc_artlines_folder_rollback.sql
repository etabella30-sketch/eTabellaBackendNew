-- ROLLBACK of repair R-C (dev_etabella_tech_uuid_2026-12-16_xsec_rc_artlines_folder.sql): puts the empty shared
-- "New Folder" 1cb33c6d back into the Art Lines Master Bundle section 6bde7801 (still under 0e7d79cb), exactly as found
-- on 2026-12-16. Only when the row is as R-C left it and the folder is still empty; otherwise nothing is changed.
\set ON_ERROR_STOP on
BEGIN;
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' THEN RAISE EXCEPTION 'ABORT wrong database'; END IF;
  IF (SELECT count(*) FROM "BundleMaster" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b'
        AND "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5' AND "nParentBundleid" = '0e7d79cb-8605-4970-81f9-34a1decbc671') <> 1
    THEN RAISE EXCEPTION 'ABORT row is not as R-C left it'; END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nParentBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b')
     OR EXISTS (SELECT 1 FROM "BundleDetail" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b')
     OR EXISTS (SELECT 1 FROM "BDAssignment" WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b')
    THEN RAISE EXCEPTION 'ABORT folder is not empty any more'; END IF;
END $g$;
UPDATE "BundleMaster" SET "nSectionid" = '6bde7801-afb6-475a-b9d5-c7849e71fe5a'
 WHERE "nBundleid" = '1cb33c6d-f1d6-4161-9204-eabbec74bc0b' AND "nSectionid" = 'ccd6d229-1add-4cc1-9fbf-6fc65f940ed5';  -- expect UPDATE 1
COMMIT;
