-- =====================================================================================================================
-- FOLDER INTEGRITY CHECK (2026-12-16). READ ONLY: one READ ONLY transaction, rolled back; SELECTs only; it stops at once
-- unless its transaction is read only. Run it through run-folder-integrity-check.sh (isolated stack) or
-- run-folder-integrity-check-prod.ps1 (production, only with the owner's yes); both refuse any other SQL.
--
-- Each check prints "RESULT|<check>|<count>" and then up to 50 sample rows (indented):
--   1 parent_loops                      folders whose parent chain comes back to them (count = loops)
--   2 orphan_folders                    folders whose parent id names no folder
--   3 folder_parent_in_other_section    folders whose parent lies in another section (cross-section links)
--   4 document_folder_in_other_section  documents whose folder lies in another section
--   5 document_folder_missing           documents whose folder id names no folder
--   6 unhidden_below_hidden             (member, folder) pairs: the folder lies below a folder hidden from the member
--                                       (BMPermission) but has no hide row of its own
--   7 stored_counts_differ              folders whose stored nHierarchyDepth / nFileCount / nFileCountDescendant differ
--                                       from a recount ("cStatus" = 'C' documents); folders in a loop or below a missing
--                                       parent are not recounted (checks 1 and 2 list them). SKIPPED when the columns
--                                       do not exist.
-- Every walk is loop-safe (path or UNION guards), so a parent loop cannot make it run forever.
-- =====================================================================================================================
\set ON_ERROR_STOP on
\pset pager off
\pset tuples_only on
\pset format unaligned
BEGIN TRANSACTION READ ONLY;
DO $ro$
BEGIN
  IF current_setting('transaction_read_only') <> 'on' THEN
    RAISE EXCEPTION 'ABORT: the folder integrity check runs only inside a READ ONLY transaction';
  END IF;
END
$ro$;
SET LOCAL statement_timeout = '15min';
SET LOCAL jit = off;
SELECT 'CHECK|folder integrity|' || current_database() || '|' || now()::text;

-- 1 ------------------------------------------------------------------------------------------------------------------
WITH RECURSIVE up AS (
  SELECT b."nBundleid" AS start, b."nParentBundleid" AS cur, ARRAY[b."nBundleid"] AS path
    FROM public."BundleMaster" b WHERE b."nParentBundleid" IS NOT NULL
  UNION ALL
  SELECT u.start, p."nParentBundleid", u.path || p."nBundleid"
    FROM up u JOIN public."BundleMaster" p ON p."nBundleid" = u.cur
   WHERE p."nParentBundleid" IS NOT NULL AND NOT p."nBundleid" = ANY (u.path)
), loops AS (
  SELECT DISTINCT ON (k) k, path
    FROM (SELECT (SELECT min(x::text) FROM unnest(u.path) x) AS k, u.path FROM up u WHERE u.cur = u.start) z
   ORDER BY k
), d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", l.k) AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'), 'section ' || coalesce(s."cFoldertype", '?'),
                   cardinality(l.path) || ' folders',
                   (SELECT string_agg(b."cBundlename" || ' (' || b."nBundleid" || ')', ' -> ' ORDER BY t.o)
                      FROM unnest(l.path) WITH ORDINALITY t(id, o) JOIN public."BundleMaster" b ON b."nBundleid" = t.id)) AS line
    FROM loops l
    JOIN public."BundleMaster" f ON f."nBundleid" = l.k::uuid
    LEFT JOIN public."SectionMaster" s ON s."nSectionid" = f."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = s."nCaseid"
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|parent_loops|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;

-- 2 ------------------------------------------------------------------------------------------------------------------
WITH d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", b."cBundlename") AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'), 'section ' || coalesce(s."cFoldertype", '?'),
                   b."cBundlename" || ' (' || b."nBundleid" || ')', 'missing parent ' || b."nParentBundleid") AS line
    FROM public."BundleMaster" b
    LEFT JOIN public."SectionMaster" s ON s."nSectionid" = b."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = s."nCaseid"
   WHERE b."nParentBundleid" IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public."BundleMaster" p WHERE p."nBundleid" = b."nParentBundleid")
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|orphan_folders|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;

-- 3 ------------------------------------------------------------------------------------------------------------------
WITH d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", ch."cBundlename") AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'),
                   ch."cBundlename" || ' (' || ch."nBundleid" || ') in ' || coalesce(cs."cFoldertype", '?')
                     || CASE WHEN cs."nUserid" IS NULL THEN ' shared' ELSE ' owner ' || cs."nUserid" END,
                   'under ' || p."cBundlename" || ' (' || p."nBundleid" || ') in ' || coalesce(ps."cFoldertype", '?')
                     || CASE WHEN ps."nUserid" IS NULL THEN ' shared' ELSE ' owner ' || ps."nUserid" END,
                   CASE WHEN cs."nCaseid" IS DISTINCT FROM ps."nCaseid" THEN 'OTHER CASE' END) AS line
    FROM public."BundleMaster" ch
    JOIN public."BundleMaster" p ON p."nBundleid" = ch."nParentBundleid"
    LEFT JOIN public."SectionMaster" cs ON cs."nSectionid" = ch."nSectionid"
    LEFT JOIN public."SectionMaster" ps ON ps."nSectionid" = p."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = cs."nCaseid"
   WHERE p."nSectionid" IS DISTINCT FROM ch."nSectionid"
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|folder_parent_in_other_section|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;

-- 4 ------------------------------------------------------------------------------------------------------------------
WITH d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", bd."cTab") AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'),
                   'document ' || coalesce(bd."cTab", '?') || ' (' || bd."nBundledetailid" || ') status ' || coalesce(bd."cStatus", '?')
                     || ' in ' || coalesce(ds."cFoldertype", '?'),
                   'folder ' || b."cBundlename" || ' (' || b."nBundleid" || ') in ' || coalesce(fs."cFoldertype", '?')) AS line
    FROM public."BundleDetail" bd
    JOIN public."BundleMaster" b ON b."nBundleid" = bd."nBundleid"
    LEFT JOIN public."SectionMaster" ds ON ds."nSectionid" = bd."nSectionid"
    LEFT JOIN public."SectionMaster" fs ON fs."nSectionid" = b."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = coalesce(ds."nCaseid", fs."nCaseid")
   WHERE b."nSectionid" IS DISTINCT FROM bd."nSectionid"
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|document_folder_in_other_section|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;

-- 5 ------------------------------------------------------------------------------------------------------------------
WITH d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", bd."cTab") AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'),
                   'document ' || coalesce(bd."cTab", '?') || ' (' || bd."nBundledetailid" || ') status ' || coalesce(bd."cStatus", '?'),
                   'missing folder ' || bd."nBundleid") AS line
    FROM public."BundleDetail" bd
    LEFT JOIN public."SectionMaster" ds ON ds."nSectionid" = bd."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = ds."nCaseid"
   WHERE bd."nBundleid" IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public."BundleMaster" b WHERE b."nBundleid" = bd."nBundleid")
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|document_folder_missing|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;

-- 6 ------------------------------------------------------------------------------------------------------------------
WITH RECURSIVE below(uid, id) AS (
  SELECT h."nUserid", c."nBundleid"
    FROM public."BMPermission" h JOIN public."BundleMaster" c ON c."nParentBundleid" = h."nBundleid"
  UNION
  SELECT b.uid, c."nBundleid" FROM below b JOIN public."BundleMaster" c ON c."nParentBundleid" = b.id
), d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", b.uid, f."cBundlename") AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'), 'member ' || b.uid,
                   'folder ' || f."cBundlename" || ' (' || f."nBundleid" || ') has no hide row') AS line
    FROM below b
    JOIN public."BundleMaster" f ON f."nBundleid" = b.id
    LEFT JOIN public."SectionMaster" s ON s."nSectionid" = f."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = s."nCaseid"
   WHERE NOT EXISTS (SELECT 1 FROM public."BMPermission" p WHERE p."nUserid" = b.uid AND p."nBundleid" = b.id)
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|unhidden_below_hidden|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;

-- 7 ------------------------------------------------------------------------------------------------------------------
SELECT count(*) = 3 AS has_counts FROM information_schema.columns
 WHERE table_schema = 'public' AND table_name = 'BundleMaster'
   AND column_name IN ('nHierarchyDepth', 'nFileCount', 'nFileCountDescendant') \gset
\if :has_counts
WITH RECURSIVE files AS (
  SELECT b."nBundleid" AS id, count(bd."nBundledetailid") FILTER (WHERE bd."cStatus" = 'C')::int AS n
    FROM public."BundleMaster" b LEFT JOIN public."BundleDetail" bd ON bd."nBundleid" = b."nBundleid"
   GROUP BY b."nBundleid"
), sub(top, id) AS (
  SELECT "nBundleid", "nBundleid" FROM public."BundleMaster"
  UNION
  SELECT s.top, c."nBundleid" FROM public."BundleMaster" c JOIN sub s ON c."nParentBundleid" = s.id
), below AS (
  SELECT s.top AS id, sum(f.n)::int AS n FROM sub s JOIN files f ON f.id = s.id GROUP BY s.top
), depth AS (
  SELECT "nBundleid" AS id, 0 AS n, ARRAY["nBundleid"] AS path FROM public."BundleMaster" WHERE "nParentBundleid" IS NULL
  UNION ALL
  SELECT c."nBundleid", depth.n + 1, depth.path || c."nBundleid"
    FROM public."BundleMaster" c JOIN depth ON c."nParentBundleid" = depth.id
   WHERE NOT c."nBundleid" = ANY (depth.path)
), d AS (
  SELECT row_number() OVER (ORDER BY c."cCasename", b."cBundlename") AS rn,
         concat_ws(' | ', 'case ' || coalesce(c."cCasename", '?'), b."cBundlename" || ' (' || b."nBundleid" || ')',
                   CASE WHEN b."nHierarchyDepth" IS DISTINCT FROM dp.n THEN 'depth stored ' || coalesce(b."nHierarchyDepth"::text, 'null') || ', is ' || dp.n END,
                   CASE WHEN b."nFileCount" IS DISTINCT FROM f.n THEN 'files stored ' || coalesce(b."nFileCount"::text, 'null') || ', are ' || f.n END,
                   CASE WHEN b."nFileCountDescendant" IS DISTINCT FROM bl.n THEN 'files below stored ' || coalesce(b."nFileCountDescendant"::text, 'null') || ', are ' || bl.n END) AS line
    FROM public."BundleMaster" b
    JOIN depth dp ON dp.id = b."nBundleid"
    JOIN files f ON f.id = b."nBundleid"
    JOIN below bl ON bl.id = b."nBundleid"
    LEFT JOIN public."SectionMaster" s ON s."nSectionid" = b."nSectionid"
    LEFT JOIN public."CaseMaster" c ON c."nCaseid" = s."nCaseid"
   WHERE b."nHierarchyDepth" IS DISTINCT FROM dp.n OR b."nFileCount" IS DISTINCT FROM f.n OR b."nFileCountDescendant" IS DISTINCT FROM bl.n
)
SELECT line FROM (SELECT 0 AS rn, 'RESULT|stored_counts_differ|' || count(*) AS line FROM d
                  UNION ALL SELECT rn, '    ' || line FROM d WHERE rn <= 50) x ORDER BY rn;
\else
SELECT 'RESULT|stored_counts_differ|SKIPPED (BundleMaster has no nHierarchyDepth / nFileCount / nFileCountDescendant)';
\endif

ROLLBACK;
