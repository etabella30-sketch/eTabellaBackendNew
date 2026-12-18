-- =====================================================================================================================
-- READ-ONLY check of dev_etabella_tech_uuid_2026-12-18a_upload_loadfile_original.sql. Changes nothing: one READ ONLY
-- transaction, rolled back. Run before applying (expect: nothing found) and after (expect the values below).
-- =====================================================================================================================
BEGIN READ ONLY;

SELECT current_database() AS "database", now() AS "checked_at";

-- Before: exists f. After: 1 row, comment 'upload18a: original load file of an upload batch (D1), kept'.
SELECT to_regclass('public."UploadLoadFileOriginal"') IS NOT NULL AS "exists",
       obj_description(to_regclass('public."UploadLoadFileOriginal"'), 'pg_class') AS "comment";

-- After: 3 triggers, all enabled 'O': trg_uploadloadfileoriginal_keep (BEFORE UPDATE OR DELETE, fn_upload_keep_columns
-- with 11 columns), trg_uploadloadfileoriginal_once (BEFORE UPDATE, fn_upload_original_stored_once),
-- trg_uploadloadfileoriginal_no_truncate (BEFORE TRUNCATE, fn_upload_append_only).
SELECT t.tgname, t.tgenabled, pg_get_triggerdef(t.oid) AS "definition"
  FROM pg_trigger t
 WHERE t.tgrelid = to_regclass('public."UploadLoadFileOriginal"') AND NOT t.tgisinternal
 ORDER BY 1;

-- After: primary key, UploadLoadFileOriginal_key (UNIQUE cKey), UploadLoadFileOriginal_batch_content (UNIQUE nUPid,
-- cSha256), _key_form, _name, _stored, the column CHECKs, and ONE foreign key: nLoadfileid -> "UploadLoadFile".
SELECT c.conname, c.contype, pg_get_constraintdef(c.oid) AS "definition"
  FROM pg_constraint c
 WHERE c.conrelid = to_regclass('public."UploadLoadFileOriginal"')
 ORDER BY 1;

-- After: 5 rows, every "ours" = t.
SELECT p.proname, p.prosrc LIKE '%upload18a%' AS "ours", left(md5(p.prosrc), 8) AS "md5_8"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace
   AND p.proname IN ('fn_upload_original_stored_once', 'et_upload_loadfile_original_add',
                     'et_upload_loadfile_original_stored', 'et_upload_loadfile_original_list',
                     'et_upload_loadfile_original_open')
 ORDER BY 1;

-- The only table pointed at: expect 1 foreign key, to UploadLoadFile, and no foreign key from elsewhere to the new table.
SELECT (SELECT count(*) FROM pg_constraint c WHERE c.contype = 'f' AND c.conrelid = to_regclass('public."UploadLoadFileOriginal"')
           AND c.confrelid = to_regclass('public."UploadLoadFile"')) AS "fk_to_uploadloadfile_1",
       (SELECT count(*) FROM pg_constraint c WHERE c.contype = 'f' AND c.conrelid = to_regclass('public."UploadLoadFileOriginal"')
           AND c.confrelid <> to_regclass('public."UploadLoadFile"')) AS "fk_elsewhere_0",
       (SELECT count(*) FROM pg_constraint c WHERE c.contype = 'f' AND c.confrelid = to_regclass('public."UploadLoadFileOriginal"'))
         AS "fk_into_new_table_0";

-- Row counts (after: 0 right after applying). Last, because it fails before the table exists. Never the keys.
SELECT count(*) AS "originals", count(*) FILTER (WHERE "cStatus" = 'stored') AS "stored",
       count(*) FILTER (WHERE "cStatus" = 'pending') AS "pending"
  FROM public."UploadLoadFileOriginal";

ROLLBACK;
