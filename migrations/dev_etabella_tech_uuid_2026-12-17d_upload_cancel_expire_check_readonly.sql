-- =====================================================================================================================
-- READ-ONLY check of dev_etabella_tech_uuid_2026-12-17d_upload_cancel_expire.sql. Changes nothing: one READ ONLY
-- transaction, rolled back. Run BEFORE applying (the letters X and E must be unused: expect 0 / 0) and after.
-- =====================================================================================================================
BEGIN READ ONLY;

SELECT current_database() AS "database", now() AS "checked_at";

-- Before AND after applying: every status letter in use. Before: X and E must not appear.
-- (isolated copy 2026-12-17: C 52,273, F 5,552, V 175; F with isUploaded = true 25)
SELECT "cStatus", "isUploaded", count(*) AS "rows"
  FROM public."UploadDetail"
 GROUP BY 1, 2
 ORDER BY 3 DESC;

-- No existing procedure writes X or E into "UploadDetail" (expect 0 rows besides et_upload_mark_ended after applying).
SELECT p.proname
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace
   AND p.prosrc ~ '"UploadDetail"[^;]*"cStatus"\s*=\s*''[XE]'''
 ORDER BY 1;

-- After: 1 row, "ours" = t.
SELECT p.proname, p.prosrc LIKE '%upload17%' AS "ours", left(md5(p.prosrc), 8) AS "md5_8"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_mark_ended';

-- "UploadDetail" itself unchanged by the migration: same columns, still no CHECK on "cStatus" (expect 0).
SELECT count(*) AS "check_constraints_on_uploaddetail"
  FROM pg_constraint c
 WHERE c.conrelid = 'public."UploadDetail"'::regclass AND c.contype = 'c';

ROLLBACK;
