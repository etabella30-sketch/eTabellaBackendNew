-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17a_upload_audit_log.sql. DRAFT 2026-12-17, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops the procedures et_upload_audit_add and et_upload_audit_list and the helpers et_upload17_* (read-only
-- functions; dropping them loses no data). After it the app can no longer write or read the upload log.
-- KEPT on purpose: the table "UploadAudit" with every row, its two guard triggers and fn_upload_append_only (which the
-- triggers need). An audit log is never deleted (G4); removing the table needs its own approval as a destructive
-- operation. Re-applying the migration later finds the table and keeps its rows.
-- Refuses to run while the procedures of 2026-12-17b/c/d exist: roll those back first (d, then c, then b).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('et_upload_stored_add', 'et_upload_stored_list', 'et_upload_loadfile_add',
                                 'et_upload_loadfile_rows_add', 'et_upload_loadfile_match', 'et_upload_loadfile_decide',
                                 'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows',
                                 'et_upload_mark_ended')) THEN
    RAISE EXCEPTION 'The procedures of 2026-12-17b/c/d still exist. Roll those back first (d, then c, then b).';
  END IF;
END
$guard$;

BEGIN;

DROP FUNCTION IF EXISTS public.et_upload_audit_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_audit_list(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload17_doc_case(uuid);
DROP FUNCTION IF EXISTS public.et_upload17_case_admin(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_upload17_member(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_upload17_jsonb(json);
-- NOT dropped: public."UploadAudit" (table and rows), trg_uploadaudit_no_change, trg_uploadaudit_no_truncate,
-- public.fn_upload_append_only().

COMMIT;
