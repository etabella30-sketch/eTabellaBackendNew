-- =====================================================================================================================
-- READ-ONLY check of dev_etabella_tech_uuid_2026-12-17c_upload_load_file.sql. Changes nothing: one READ ONLY
-- transaction, rolled back. Run before applying (expect: nothing found) and after (expect the values below).
-- =====================================================================================================================
BEGIN READ ONLY;

SELECT current_database() AS "database", now() AS "checked_at";

-- After: 3 rows, comments 'upload17c: ...'.
SELECT t.name, to_regclass(format('public.%I', t.name)) IS NOT NULL AS "exists",
       obj_description(to_regclass(format('public.%I', t.name)), 'pg_class') AS "comment"
  FROM (VALUES ('UploadLoadFile'), ('UploadLoadFileRow'), ('UploadLoadFileApply')) t(name);

-- After: 6 triggers, all enabled 'O': *_keep (BEFORE UPDATE OR DELETE, fn_upload_keep_columns with the column list),
-- *_no_truncate (fn_upload_append_only), trg_uploadloadfileapply_no_change (fn_upload_append_only).
SELECT t.tgrelid::regclass AS "table", t.tgname, t.tgenabled, pg_get_triggerdef(t.oid) AS "definition"
  FROM pg_trigger t
 WHERE t.tgrelid IN (SELECT to_regclass(format('public.%I', n))
                       FROM unnest(ARRAY['UploadLoadFile', 'UploadLoadFileRow', 'UploadLoadFileApply']) n)
   AND NOT t.tgisinternal
 ORDER BY 1, 2;

-- After: the constraints (CHECK lists, primary keys, UploadLoadFile_batch_version, the two foreign keys between the
-- three new tables only, UploadLoadFileApply_one_target).
SELECT c.conrelid::regclass AS "table", c.conname, pg_get_constraintdef(c.oid) AS "definition"
  FROM pg_constraint c
 WHERE c.conrelid IN (SELECT to_regclass(format('public.%I', n))
                        FROM unnest(ARRAY['UploadLoadFile', 'UploadLoadFileRow', 'UploadLoadFileApply']) n)
 ORDER BY 1, 2;

-- After: 9 rows, every "ours" = t.
SELECT p.proname, p.prosrc LIKE '%upload17%' AS "ours", left(md5(p.prosrc), 8) AS "md5_8"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace
   AND p.proname IN ('fn_upload_keep_columns', 'et_upload17_doc_in_batch', 'et_upload_loadfile_add',
                     'et_upload_loadfile_rows_add', 'et_upload_loadfile_match', 'et_upload_loadfile_decide',
                     'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows')
 ORDER BY 1;

-- Nothing points at an existing table: expect 0 foreign keys from the new tables to tables outside the three.
SELECT count(*) AS "foreign_keys_to_existing_tables"
  FROM pg_constraint c
 WHERE c.contype = 'f'
   AND c.conrelid IN (SELECT to_regclass(format('public.%I', n))
                        FROM unnest(ARRAY['UploadLoadFile', 'UploadLoadFileRow', 'UploadLoadFileApply']) n)
   AND c.confrelid NOT IN (SELECT to_regclass(format('public.%I', n))
                             FROM unnest(ARRAY['UploadLoadFile', 'UploadLoadFileRow', 'UploadLoadFileApply']) n);

-- Row counts (after: 0 right after applying). Last, because they fail before the tables exist.
SELECT (SELECT count(*) FROM public."UploadLoadFile") AS "load_files",
       (SELECT count(*) FROM public."UploadLoadFileRow") AS "load_file_rows",
       (SELECT count(*) FROM public."UploadLoadFileApply") AS "load_file_results";

ROLLBACK;
