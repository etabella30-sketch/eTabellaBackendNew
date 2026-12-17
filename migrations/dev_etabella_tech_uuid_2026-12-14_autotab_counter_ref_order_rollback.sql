-- =====================================================================================================================
-- Rollback of dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order.sql. NOT APPLIED; run only with the owner's
-- yes.
--
-- Puts back the body of et_autotab_plan exactly as dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql created
-- it (sub-folders in et_folder_effective_order: a saved order, else smart A-Z) and drops et_autotab_sibling_order. No
-- table and no row is touched: tabs saved by a run stay (their old values are in "BatchlogDetail" and "AutotabRun",
-- and such a run can still be undone after the rollback).
-- Test: the last part of dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order_test.sql (throwaway database
-- only).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- The numbering of every file and folder below one folder (read only). The walk is depth first: a folder's own live
-- files in plain natural name order, then its sub-folders in their effective order (et_folder_effective_order), or
-- the files after the sub-folders. One counter for the whole walk: cStart + cSep + 1, 2, 3 ... whatever the depth.
--   bCoverSelf:  the start folder's first own file gets cStart itself (and no number).
--   bBlankOnly:  only files without a tab are numbered, after the highest cStart+cSep+n already used below; folder
--                references are only filled where blank.
--   bFolderRefs: the start folder gets cStart; a folder with own files gets its first own file's tab; a folder with
--                only sub-folders gets the range "<first tab>-<last number>" (or the first tab when it holds one file);
--                a folder with no file below keeps its reference (bEmpty).
CREATE OR REPLACE FUNCTION public.et_autotab_plan(nSectionid uuid, nRootid uuid, cStart text, cSep text,
  bCoverSelf boolean, bFilesAfter boolean, bBlankOnly boolean, bFolderRefs boolean)
 RETURNS TABLE ("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" int, "nDepth" int, "cName" text, "cOld" text,
                "cNew" text, "bEmpty" boolean)
 LANGUAGE sql STABLE
AS $function$
  WITH RECURSIVE w AS (
    SELECT m."nBundleid" AS id, NULL::uuid AS par, 0 AS depth, ARRAY[]::int[] AS path, ARRAY[m."nBundleid"] AS anc,
           m."cBundlename"::text AS name, m."cBundletag"::text AS tag
      FROM "BundleMaster" m
     WHERE m."nBundleid" = $2 AND m."nSectionid" = $1
    UNION ALL
    SELECT c."nBundleid", w.id, w.depth + 1, w.path || e."nOrder", w.anc || c."nBundleid",
           c."cBundlename"::text, c."cBundletag"::text
      FROM w
     CROSS JOIN LATERAL et_folder_effective_order($1, w.id) AS e
      JOIN "BundleMaster" c ON c."nBundleid" = e."nBundleid"
     WHERE w.depth < 100 AND c."nBundleid" <> ALL (w.anc)),
  f0 AS (
    SELECT d."nBundledetailid" AS id, d."nBundleid" AS fid, d."cFilename"::text AS name, d."cTab"::text AS tab,
           NULLIF(btrim(d."cTab"), '') AS tabt, w.depth + 1 AS depth, w.anc, w.path AS fpath, (w.depth = 0) AS atroot,
           (row_number() OVER (PARTITION BY d."nBundleid"
              ORDER BY et_smart_sort_key(d."cFilename", '[]'::jsonb) COLLATE "C", d."cFilename" COLLATE "C",
                       d."nBundledetailid"))::int AS rn
      FROM "BundleDetail" d
      JOIN w ON w.id = d."nBundleid"
     WHERE d."nSectionid" = $1 AND d."cStatus" = 'C'),
  f1 AS (
    SELECT f0.*, (row_number() OVER (ORDER BY f0.fpath || CASE WHEN $6 THEN 2147483647 ELSE 0 END || f0.rn))::int AS walk
      FROM f0),
  -- only blanks: the highest number already used (cStart + cSep + digits)
  mx AS (
    SELECT COALESCE(max(substr(f1.tabt, length($3 || $4) + 1)::numeric), 0) AS n
      FROM f1
     WHERE $7 AND lower(left(f1.tabt, length($3 || $4))) = lower($3 || $4)
       AND substr(f1.tabt, length($3 || $4) + 1) ~ '^[0-9]{1,15}$'),
  -- the cover gets cStart (only blanks: if no file below has it yet)
  cv AS (
    SELECT $5 AND NOT ($7 AND EXISTS (SELECT 1 FROM f1 WHERE lower(f1.tabt) = lower($3))) AS ok),
  f2 AS (
    SELECT f1.*, (NOT $7 OR f1.tabt IS NULL) AS renum,
           (f1.atroot AND f1.rn = 1 AND cv.ok AND (NOT $7 OR f1.tabt IS NULL)) AS takes
      FROM f1 CROSS JOIN cv),
  f3 AS (
    SELECT f2.*,
           CASE WHEN f2.takes THEN $3
                WHEN f2.renum THEN $3 || $4
                     || (mx.n + row_number() OVER (PARTITION BY (f2.renum AND NOT f2.takes) ORDER BY f2.walk))::text
                ELSE f2.tabt END AS new   -- a kept tab, trimmed: spaces round it are not a change
      FROM f2 CROSS JOIN mx),
  fb AS (   -- the files below each folder: first and last in the walk
    SELECT a.fid AS folder, min(f3.walk) AS wmin, max(f3.walk) AS wmax
      FROM f3 CROSS JOIN LATERAL unnest(f3.anc) AS a(fid)
     GROUP BY a.fid),
  own AS (
    SELECT f3.fid AS folder, f3.new AS firsttab FROM f3 WHERE f3.rn = 1),
  fr AS (
    SELECT w.*, fb.folder IS NULL AS empty,
           CASE   -- a kept reference is trimmed, as a kept tab: spaces round it are not a change
             WHEN NOT $8 THEN NULLIF(btrim(w.tag), '')
             WHEN $7 AND NULLIF(btrim(w.tag), '') IS NOT NULL THEN btrim(w.tag)
             WHEN w.depth = 0 THEN $3
             WHEN own.folder IS NOT NULL THEN own.firsttab
             WHEN fb.folder IS NULL THEN NULLIF(btrim(w.tag), '')
             WHEN fb.wmin = fb.wmax THEN lo.new
             WHEN lower(left(hi.new, length($3 || $4))) = lower($3 || $4)
                  AND substr(hi.new, length($3 || $4) + 1) ~ '^[0-9]+$'
               THEN lo.new || '-' || substr(hi.new, length($3 || $4) + 1)
             ELSE lo.new
           END AS new
      FROM w
      LEFT JOIN own ON own.folder = w.id
      LEFT JOIN fb ON fb.folder = w.id
      LEFT JOIN f3 lo ON lo.walk = fb.wmin
      LEFT JOIN f3 hi ON hi.walk = fb.wmax)
  SELECT 'folder', fr.id, fr.par, (row_number() OVER (ORDER BY fr.path))::int, fr.depth, fr.name, fr.tag, fr.new, fr.empty
    FROM fr
  UNION ALL
  SELECT 'file', f3.id, f3.fid, f3.walk, f3.depth, f3.name, f3.tab, f3.new, false
    FROM f3
$function$;

DROP FUNCTION IF EXISTS public.et_autotab_sibling_order(uuid, uuid, text, text);

COMMIT;
