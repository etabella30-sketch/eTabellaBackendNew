-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17b_upload_stored_file_sha256.sql. DRAFT 2026-12-17, NOT APPLIED
-- anywhere. Needs the owner's yes like the migration itself.
--
-- Drops et_upload_stored_add and et_upload_stored_list. After it the upload app can no longer record checksums.
-- KEPT on purpose: the table "UploadStoredFile" with every row and its two guard triggers (integrity records of stored
-- files; removing them needs its own approval as a destructive operation). Re-applying the migration keeps the rows.
-- Refuses to run while the procedures of 2026-12-17c (load file) exist: they read this table. Roll back c first.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('et_upload_loadfile_applied', 'et_upload_mark_ended')) THEN
    RAISE EXCEPTION 'The procedures of 2026-12-17c/d still exist. Roll those back first (d, then c).';
  END IF;
END
$guard$;

BEGIN;

DROP FUNCTION IF EXISTS public.et_upload_stored_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_stored_list(json, refcursor);
-- NOT dropped: public."UploadStoredFile" (table and rows), trg_uploadstoredfile_no_change, trg_uploadstoredfile_no_truncate.

COMMIT;
