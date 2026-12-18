-- =====================================================================================================================
-- READ-ONLY check of dev_etabella_tech_uuid_2026-12-18b_unzip_reused_row.sql. Changes nothing: one READ ONLY transaction,
-- rolled back. Before applying: state 'old', ours f. After applying: state 'new (18b)', ours t.
--   old body  md5 (prosrc, CR removed) d5eb9358f6e90cfb61cfa56cde0b3790
--   18b body  md5 (prosrc, CR removed) fba41e8673d79f33a8aff35fb17fa688
-- =====================================================================================================================
BEGIN READ ONLY;

SELECT current_database() AS "database", now() AS "checked_at";

-- Expect exactly 1 row.
SELECT p.proname, pg_get_function_identity_arguments(p.oid) AS "arguments",
       md5(replace(p.prosrc, chr(13), '')) AS "md5_body",
       CASE md5(replace(p.prosrc, chr(13), ''))
         WHEN 'd5eb9358f6e90cfb61cfa56cde0b3790' THEN 'old (before 18b)'
         WHEN 'fba41e8673d79f33a8aff35fb17fa688' THEN 'new (18b)'
         ELSE 'UNKNOWN: stop and compare' END AS "state",
       p.prosrc LIKE '%upload18b%' AS "ours",
       pg_get_userbyid(p.proowner) AS "owner"
  FROM pg_proc p
 WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip';

-- Facts, read only (nothing is changed or removed). JobMaster paths that have more than one row in a case: the procedure
-- reuses the first it finds ("limit 1"); 18b does not change that.
SELECT count(*) AS "paths_with_more_than_one_job_row"
  FROM (SELECT 1 FROM public."JobMaster" GROUP BY "nCaseid", "cPath" HAVING count(*) > 1) d;

-- Upload batches whose completed count is above their file count (one cause: the repeated +1 that 18b stops).
SELECT count(*) AS "batches_completed_above_total"
  FROM public."UploadMaster" WHERE "nCompleted" > "nTotal";

ROLLBACK;
