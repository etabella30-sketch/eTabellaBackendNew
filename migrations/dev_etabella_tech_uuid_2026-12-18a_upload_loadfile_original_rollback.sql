-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-18a_upload_loadfile_original.sql. DRAFT 2026-12-18, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops the 4 et_upload_loadfile_original_* procedures. After it the upload app can no longer keep, list or serve
-- original load files (its routes answer 503 / refuse; the page goes on without them).
-- KEPT on purpose: the table "UploadLoadFileOriginal" with every row, its three guard triggers and
-- fn_upload_original_stored_once (which a trigger needs). They are the audit record of which original file was given to
-- which upload (owner D1: kept, never deleted); removing them needs its own approval as a destructive operation.
-- Re-applying the migration keeps the rows. The original files themselves stay in the bucket: nothing here touches it.
-- Roll this back BEFORE 2026-12-17c and 2026-12-17a: these procedures call their helpers.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

DROP FUNCTION IF EXISTS public.et_upload_loadfile_original_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_original_stored(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_original_list(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_original_open(json, refcursor);
-- NOT dropped: public."UploadLoadFileOriginal" (table and rows), trg_uploadloadfileoriginal_keep,
-- trg_uploadloadfileoriginal_once, trg_uploadloadfileoriginal_no_truncate, public.fn_upload_original_stored_once().

COMMIT;
