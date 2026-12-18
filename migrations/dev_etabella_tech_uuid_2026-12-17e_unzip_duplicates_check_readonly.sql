-- READ-ONLY check of 2026-12-17e. One READ ONLY transaction, rolled back. Before applying: md5_8 = 11301335, ours = f.
-- After applying: ours = t (md5 of the new body is printed). The cursor's new column "cDuplicate" is listed in prosrc.
BEGIN READ ONLY;
SELECT current_database() AS "database", now() AS "checked_at";
SELECT p.proname, p.prosrc LIKE '%upload17e%' AS "ours", left(md5(p.prosrc), 8) AS "md5_8",
       p.prosrc LIKE '%"cDuplicate"%' AS "has_cDuplicate"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip_extractation';
-- Leftover unlinked rows from the old bug 1 (pending, section root, older than a day). Read only: nothing is removed.
SELECT count(*) AS "pending_section_root_rows_older_than_1_day"
  FROM public."BundleDetail"
 WHERE "cStatus" = 'P' AND "nBundleid" IS NULL AND "dCreateDt" < now() - interval '1 day';
ROLLBACK;
