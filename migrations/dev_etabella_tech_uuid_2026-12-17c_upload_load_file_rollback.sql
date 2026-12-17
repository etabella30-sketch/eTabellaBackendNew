-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17c_upload_load_file.sql. DRAFT 2026-12-17, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops the 7 et_upload_loadfile_* procedures and the helper et_upload17_doc_in_batch. After it the app can no longer
-- store, check, review or apply load files.
-- KEPT on purpose: the tables "UploadLoadFile", "UploadLoadFileRow", "UploadLoadFileApply" with every row, their guard
-- triggers and fn_upload_keep_columns (which the triggers need). They hold the record of what was applied to which
-- document (G4, G6); removing them needs its own approval as a destructive operation. Re-applying the migration keeps
-- the rows. The load files themselves stay in the bucket.
-- Refuses to run while et_upload_mark_ended (2026-12-17d) exists: roll back d first.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_mark_ended') THEN
    RAISE EXCEPTION 'et_upload_mark_ended (2026-12-17d) still exists. Roll it back first.';
  END IF;
END
$guard$;

BEGIN;

DROP FUNCTION IF EXISTS public.et_upload_loadfile_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_rows_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_match(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_decide(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_applied(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_get(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_rows(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload17_doc_in_batch(uuid, uuid);
-- NOT dropped: the three load-file tables and their rows, their six guard triggers, public.fn_upload_keep_columns().

COMMIT;
