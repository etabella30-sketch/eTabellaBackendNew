-- =====================================================================================================================
-- READ-ONLY check of dev_etabella_tech_uuid_2026-12-17a_upload_audit_log.sql. Changes nothing: one READ ONLY
-- transaction, rolled back. Run before applying (expect: nothing found) and after (expect the values below).
--   psql -d <db> -v ON_ERROR_STOP=1 -f dev_etabella_tech_uuid_2026-12-17a_upload_audit_log_check_readonly.sql
-- =====================================================================================================================
BEGIN READ ONLY;

SELECT current_database() AS "database", now() AS "checked_at";

-- After: table_exists t, comment 'upload17a: upload audit log (G4), append-only'.
SELECT to_regclass('public."UploadAudit"') IS NOT NULL AS "table_exists",
       obj_description(to_regclass('public."UploadAudit"'), 'pg_class') AS "table_comment";

-- After: 2 rows, both enabled 'O': trg_uploadaudit_no_change (BEFORE UPDATE OR DELETE, per row),
-- trg_uploadaudit_no_truncate (BEFORE TRUNCATE, per statement), both EXECUTE FUNCTION fn_upload_append_only().
SELECT t.tgname, t.tgenabled, pg_get_triggerdef(t.oid) AS "definition"
  FROM pg_trigger t
 WHERE t.tgrelid = to_regclass('public."UploadAudit"') AND NOT t.tgisinternal
 ORDER BY 1;

-- After: 5 indexes (pkey, case_time, batch, document, time/brin).
SELECT i.indexrelid::regclass AS "index", pg_get_indexdef(i.indexrelid) AS "definition"
  FROM pg_index i
 WHERE i.indrelid = to_regclass('public."UploadAudit"')
 ORDER BY 1;

-- After: 7 rows, every "ours" = t. Before: 0 rows. Record md5_8 in the APPLIED note of the migration.
SELECT p.proname, pg_get_function_identity_arguments(p.oid) AS "args", p.prosrc LIKE '%upload17%' AS "ours",
       left(md5(p.prosrc), 8) AS "md5_8"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace
   AND p.proname IN ('et_upload_audit_add', 'et_upload_audit_list', 'fn_upload_append_only',
                     'et_upload17_jsonb', 'et_upload17_member', 'et_upload17_case_admin', 'et_upload17_doc_case')
 ORDER BY 1;

-- Existing upload objects untouched: these md5_8 must be the same before and after applying.
SELECT p.proname, left(md5(p.prosrc), 8) AS "md5_8"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace
   AND p.proname IN ('et_upload_checkduplicacy', 'et_upload_updatefileinfo', 'et_upload_replacefile',
                     'et_upload_clearcompletes', 'et_upload_deletefiles', 'et_upload_report_detail',
                     'et_upload_report_summary', 'et_upload_unzip')
 ORDER BY 1;

-- Row count (after: 0 right after applying). Last, because it fails before the table exists.
SELECT count(*) AS "upload_audit_rows" FROM public."UploadAudit";

ROLLBACK;
