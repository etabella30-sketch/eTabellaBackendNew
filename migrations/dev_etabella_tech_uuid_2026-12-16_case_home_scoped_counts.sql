-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 11:00:45 IST on the owner's "Apply on prod",
-- file as of commit dce62920a (md5 be2a9050). Before: none of the 4 names existed; after: old et_activity_bundledata
-- (980890f6) and et_case_bundle_sizes (0261e74e) unchanged, row counts unchanged (SectionMaster 664, BundleMaster
-- 27147, BundleDetail 304545, BMPermission 1418, BDPermission 1506). Two dry runs in rolled-back transactions first.
-- Unused until the new coreapi is deployed.
--
-- Finding S1 (2026-12-16; owner: Option B, D1-D3 (a); write-up S1-caseactivity-counts-findings-2026-12-16.md in the
-- session notes): Case Home's figures (GET coreapi caseactivity/getBundledata, getBundlesizes, getStoragedata) were
-- counted over the whole case for any member: folders and files hidden from the caller ("BMPermission" /
-- "BDPermission" rows) with the hidden folders' names, other people's private folders, and the S3 total of every
-- upload. These NEW functions count only what the caller can open:
--   * sections: the case's Master Bundle ("cFoldertype" = 'MB') that is not private ("nUserid" IS NULL);
--   * folders: minus every folder hidden from the caller ("BMPermission" row) and every sub-folder of one;
--   * files: minus every file hidden from the caller ("BDPermission" row) and every file inside a hidden folder;
--     live ("cStatus" = 'C') and not index files ("cIsindex" = false), as et_activity_bundledata counts them.
--   The caller's own hide rows apply to everyone, super admin included (as the Evidence list's main query does).
--
-- NEW functions (nothing existing is changed or written; no table, no row):
--   et_case_home_visible_folders(p_case uuid, p_user uuid)   the folders above (helper, STABLE)
--   et_case_home_visible_docs(p_case uuid, p_user uuid)      the files above, with their recorded bytes (helper, STABLE)
--   et_activity_bundledata_scoped(parameter json, ref1, ref2) the shapes of et_activity_bundledata: cursor 1 = count per
--       file type ("nTotal", "cType"), cursor 2 = one row ("nBids" folders, "nBDids" files, and NEW "nBytes" = the sum
--       of the recorded file sizes, for the Total bundle size tile; D1 (a): folders are the shared Master Bundle
--       folders the caller can see, no longer every folder of every section)
--   et_case_bundle_sizes_scoped(parameter json, ref)        the rows of et_case_bundle_sizes over the same scope
-- parameter: {"nCaseid": uuid, "nMasterid": uuid} (nMasterid = the signed-in caller, stamped by the sign-in
-- middleware); either missing: the function raises and nothing is answered (fail closed).
--
-- The two entry points run with "SET jit = off": on production (jit on, jit_above_cost 100000) the planner's estimate
-- for these queries crossed the JIT threshold and compiling cost ~1 s per call against ~10 ms of work (dry run in a
-- rolled-back transaction on etabella_tech_uuid, 2026-12-16). The two helpers carry no SET so they stay inlined.
-- The old et_activity_bundledata and et_case_bundle_sizes are NOT touched (the new coreapi stops calling them).
-- Re-runnable (CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid and the test database.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts_rollback.sql (drops the 4 new functions only;
-- roll coreapi back first). Test (throwaway database only): dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts_test.sql.
-- Deploy order: this script, then coreapi, then the front end.
-- =====================================================================================================================

-- One transaction, guard inside it: a refused guard aborts the transaction, so nothing after it can run even when the
-- client goes on after an error (psql without ON_ERROR_STOP).
\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_s1%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
  IF to_regclass('public."SectionMaster"') IS NULL OR to_regclass('public."BundleMaster"') IS NULL
     OR to_regclass('public."BundleDetail"') IS NULL OR to_regclass('public."BMPermission"') IS NULL
     OR to_regclass('public."BDPermission"') IS NULL THEN
    RAISE EXCEPTION 'Drift: a table these functions read does not exist. Nothing was changed.';
  END IF;
END
$guard$;

-- The shared Master Bundle folders of the case the caller can see. A folder is hidden when the caller has a
-- "BMPermission" row on it or on any folder above it. UNION (not UNION ALL) so a parent loop in the data ends.
CREATE OR REPLACE FUNCTION public.et_case_home_visible_folders(p_case uuid, p_user uuid)
 RETURNS TABLE ("nBundleid" uuid, "nParentBundleid" uuid, "cBundletag" varchar, "cBundlename" varchar, "sorted_bundletag" text[])
 LANGUAGE sql
 STABLE
AS $function$
  WITH RECURSIVE hidden AS (
    SELECT b."nBundleid"
      FROM public."BMPermission" p
      JOIN public."BundleMaster" b ON b."nBundleid" = p."nBundleid"
      JOIN public."SectionMaster" s ON s."nSectionid" = b."nSectionid" AND s."nCaseid" = p_case
     WHERE p."nUserid" = p_user
    UNION
    SELECT c."nBundleid"
      FROM public."BundleMaster" c
      JOIN hidden h ON c."nParentBundleid" = h."nBundleid"
  )
  SELECT b."nBundleid", b."nParentBundleid", b."cBundletag", b."cBundlename", b."sorted_bundletag"
    FROM public."BundleMaster" b
    JOIN public."SectionMaster" s ON s."nSectionid" = b."nSectionid"
   WHERE s."nCaseid" = p_case AND s."cFoldertype" = 'MB' AND s."nUserid" IS NULL
     AND NOT EXISTS (SELECT 1 FROM hidden h WHERE h."nBundleid" = b."nBundleid");
$function$;

-- The live, non-index files of the case's shared Master Bundle the caller can open: not hidden themselves
-- ("BDPermission"), not inside a hidden folder, and (as et_activity_bundledata) not filed in a folder that no longer
-- exists. "bytes" parses "cFilesize" as et_case_bundle_sizes does (anything but a plain number counts 0).
CREATE OR REPLACE FUNCTION public.et_case_home_visible_docs(p_case uuid, p_user uuid)
 RETURNS TABLE ("nBundledetailid" uuid, "nBundleid" uuid, "cFiletype" varchar, "bytes" numeric)
 LANGUAGE sql
 STABLE
AS $function$
  WITH folders AS (
    SELECT f."nBundleid" FROM public.et_case_home_visible_folders(p_case, p_user) f
  )
  SELECT d."nBundledetailid", d."nBundleid", d."cFiletype",
         CASE WHEN d."cFilesize" ~ '^[0-9]+(\.[0-9]+)?$' THEN d."cFilesize"::numeric ELSE 0 END
    FROM public."BundleDetail" d
    JOIN public."SectionMaster" s ON s."nSectionid" = d."nSectionid"
   WHERE s."nCaseid" = p_case AND s."cFoldertype" = 'MB' AND s."nUserid" IS NULL
     AND d."cStatus" = 'C' AND d."cIsindex" = false
     AND (d."nBundleid" IS NULL OR EXISTS (SELECT 1 FROM folders f WHERE f."nBundleid" = d."nBundleid"))
     AND NOT EXISTS (SELECT 1 FROM public."BDPermission" p
                      WHERE p."nBundledetailid" = d."nBundledetailid" AND p."nUserid" = p_user);
$function$;

-- Case Home's Total documents / PDF / other / folders / Total bundle size, scoped to the caller.
CREATE OR REPLACE FUNCTION public.et_activity_bundledata_scoped(parameter json, ref1 refcursor, ref2 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
DECLARE
  p_case uuid := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  p_user uuid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  n_folders int;
  n_docs int;
  n_bytes bigint;
BEGIN
  -- select * from et_activity_bundledata_scoped('{"nCaseid":"<case>","nMasterid":"<user>"}','r1','r2'); fetch all in "r1"; fetch all in "r2";
  IF p_case IS NULL OR p_user IS NULL THEN
    RAISE EXCEPTION 'et_activity_bundledata_scoped: nCaseid and nMasterid are required';
  END IF;

  OPEN ref1 FOR
    SELECT count(DISTINCT d."nBundledetailid") AS "nTotal", coalesce(upper(trim(d."cFiletype")), 'Other') AS "cType"
      FROM public.et_case_home_visible_docs(p_case, p_user) d
     GROUP BY coalesce(upper(trim(d."cFiletype")), 'Other');
  RETURN NEXT ref1;

  SELECT count(DISTINCT d."nBundledetailid"), coalesce(sum(d.bytes), 0)::bigint INTO n_docs, n_bytes
    FROM public.et_case_home_visible_docs(p_case, p_user) d;
  SELECT count(DISTINCT f."nBundleid") INTO n_folders
    FROM public.et_case_home_visible_folders(p_case, p_user) f;

  OPEN ref2 FOR
    SELECT n_folders AS "nBids", n_docs AS "nBDids", n_bytes AS "nBytes";
  RETURN NEXT ref2;
END;
$function$;

-- Case Home's "Bundle size by bundle": one row per top-level shared Master Bundle folder the caller can see (document
-- count and bytes through its visible sub-folders), then one row for the visible documents filed in no folder.
CREATE OR REPLACE FUNCTION public.et_case_bundle_sizes_scoped(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
DECLARE
  p_case uuid := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  p_user uuid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
BEGIN
  -- select * from et_case_bundle_sizes_scoped('{"nCaseid":"<case>","nMasterid":"<user>"}','r'); fetch all in "r";
  IF p_case IS NULL OR p_user IS NULL THEN
    RAISE EXCEPTION 'et_case_bundle_sizes_scoped: nCaseid and nMasterid are required';
  END IF;

  OPEN ref FOR
    WITH RECURSIVE f AS (
      SELECT * FROM public.et_case_home_visible_folders(p_case, p_user)
    ), roots AS (
      SELECT f."nBundleid", f."cBundletag", f."cBundlename", f."sorted_bundletag" FROM f WHERE f."nParentBundleid" IS NULL
    ), tree AS (
      SELECT r."nBundleid" AS root, r."nBundleid" FROM roots r
      UNION
      SELECT t.root, c."nBundleid" FROM f c JOIN tree t ON c."nParentBundleid" = t."nBundleid"
    ), docs AS (
      SELECT * FROM public.et_case_home_visible_docs(p_case, p_user)
    ), agg AS (
      SELECT t.root, count(DISTINCT d."nBundledetailid") AS docs, sum(d.bytes) AS bytes
        FROM tree t JOIN docs d ON d."nBundleid" = t."nBundleid"
       GROUP BY t.root
    ), rows_ AS (
      SELECT 0 AS "nSort", r."sorted_bundletag", r."nBundleid", r."cBundletag", r."cBundlename",
             coalesce(a.docs, 0)::bigint AS "nDocs", coalesce(a.bytes, 0)::bigint AS "nBytes"
        FROM roots r LEFT JOIN agg a ON a.root = r."nBundleid"
      UNION ALL
      SELECT 1, NULL, NULL::uuid, NULL::varchar, NULL::varchar,
             count(DISTINCT d."nBundledetailid")::bigint, coalesce(sum(d.bytes), 0)::bigint
        FROM docs d
       WHERE d."nBundleid" IS NULL
      HAVING count(*) > 0
    )
    SELECT "nBundleid", "cBundletag", "cBundlename", "nDocs", "nBytes"
      FROM rows_
     ORDER BY "nSort", "sorted_bundletag" NULLS LAST, "cBundletag", "cBundlename";

  RETURN ref;
END;
$function$;

COMMIT;
