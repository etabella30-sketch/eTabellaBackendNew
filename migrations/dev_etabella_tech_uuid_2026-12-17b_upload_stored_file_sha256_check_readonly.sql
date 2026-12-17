-- =====================================================================================================================
-- READ-ONLY check of dev_etabella_tech_uuid_2026-12-17b_upload_stored_file_sha256.sql. Changes nothing: one READ ONLY
-- transaction, rolled back. Run before applying (expect: nothing found) and after (expect the values below).
-- =====================================================================================================================
BEGIN READ ONLY;

SELECT current_database() AS "database", now() AS "checked_at";

-- After: t, 'upload17b: SHA-256 of every file the upload stores (G1), append-only'.
SELECT to_regclass('public."UploadStoredFile"') IS NOT NULL AS "table_exists",
       obj_description(to_regclass('public."UploadStoredFile"'), 'pg_class') AS "table_comment";

-- After: CHECK constraints on cRole, nBytes, cSha256 and "UploadStoredFile_zip_is_not_a_document"; the primary key.
SELECT c.conname, pg_get_constraintdef(c.oid) AS "definition"
  FROM pg_constraint c
 WHERE c.conrelid = to_regclass('public."UploadStoredFile"')
 ORDER BY 1;

-- After: 5 indexes; "UploadStoredFile_object" UNIQUE on ("cPath", COALESCE("cVersion", '')).
SELECT i.indexrelid::regclass AS "index", i.indisunique AS "unique", pg_get_indexdef(i.indexrelid) AS "definition"
  FROM pg_index i
 WHERE i.indrelid = to_regclass('public."UploadStoredFile"')
 ORDER BY 1;

-- After: 2 triggers, enabled 'O', both EXECUTE FUNCTION fn_upload_append_only().
SELECT t.tgname, t.tgenabled, pg_get_triggerdef(t.oid) AS "definition"
  FROM pg_trigger t
 WHERE t.tgrelid = to_regclass('public."UploadStoredFile"') AND NOT t.tgisinternal
 ORDER BY 1;

-- After: 2 rows, "ours" = t.
SELECT p.proname, p.prosrc LIKE '%upload17%' AS "ours", left(md5(p.prosrc), 8) AS "md5_8"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('et_upload_stored_add', 'et_upload_stored_list')
 ORDER BY 1;

-- Row count (after: 0 right after applying). Last, because it fails before the table exists.
SELECT count(*) AS "stored_file_rows" FROM public."UploadStoredFile";

ROLLBACK;
