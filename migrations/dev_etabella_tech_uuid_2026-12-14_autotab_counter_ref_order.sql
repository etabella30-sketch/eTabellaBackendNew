-- =====================================================================================================================
-- NOT APPLIED. Run on etabella_tech_uuid only with the owner's approval of this exact script.
--
-- Admin > Case > Documents, "Number tabs below this folder", one counter, 2026-12-14: the order of sub-folders
-- (owner's choice for finding R1 of qa-reports/tab-reference-assign-2026-12-14/COMPARE-WITH-2.0-2026-12-14.md).
-- 2.0 numbered the client's month folders in its own order (April, August, December ...); renumbering them in 3.0
-- put them in smart A-Z (date) order and changed 77 tabs. Now, below each folder:
--   1. an order saved with "Arrange sub-folders" wins, as before;
--   2. otherwise the sub-folders whose reference already belongs to this numbering come first, in reference order:
--      the start reference, the separator, then a number (DA2.179, DA2.196-199 when numbering from DA2 with "."; D19
--      from D with no separator); case and spaces round the reference do not matter;
--   3. then the others (no reference, or one from elsewhere: OLD, DB2.5, DA20.1), in smart A-Z as before.
-- With no reference of this numbering below a folder the order is exactly as before. The rail, the Documents list and
-- the "Arrange sub-folders" dialog are not touched; by level (et_autotab_plan_level) is not touched.
--
-- Builds on dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql and ..._autotab_by_level.sql (both applied
-- 2026-12-14). Changes (no table, no row: nothing is written when the script runs):
--   * NEW     et_autotab_sibling_order: the sub-folders of one folder in numbering order (read only).
--   * CHANGED et_autotab_plan: walks the sub-folders with et_autotab_sibling_order in place of
--             et_folder_effective_order (one line); nothing else changes.
-- A preview made before the script and applied after it is refused as changed since the preview (its fingerprint
-- differs only where the order changed): preview again.
-- Re-runnable (CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order_rollback.sql (et_autotab_plan back exactly as
--           before, the new function dropped; no data touched). No coreapi change; the front end only changes a sentence.
-- Test (throwaway database only): dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order_test.sql; the earlier
--           ..._folder_order_autotab_test_*.sql and ..._autotab_by_level_test.sql run unchanged with it.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- The sub-folders of one folder in the order "Number tabs below" (one counter) numbers them: an order saved with
-- "Arrange sub-folders" as it is (et_folder_effective_order); without one, first the sub-folders whose reference
-- belongs to this numbering (cStart + cSep + a number, case and spaces ignored), in the order of what follows cStart +
-- cSep (DA2.16 < DA2.16-257 < DA2.179 < DA2.196-199), then the others in smart A-Z. Ties keep smart A-Z.
CREATE OR REPLACE FUNCTION public.et_autotab_sibling_order(nSectionid uuid, nParentBundleid uuid, cStart text,
  cSep text)
 RETURNS TABLE ("nBundleid" uuid, "nOrder" int)
 LANGUAGE sql STABLE
AS $function$
  WITH p AS (
    SELECT COALESCE($3, '') || COALESCE($4, '') AS pre,
           EXISTS (SELECT 1 FROM "FolderOrder" f
                    WHERE f."nSectionid" = $1
                      AND f."nParentBundleid" = COALESCE($2, '00000000-0000-0000-0000-000000000000'::uuid)
                      AND f."bActive") AS saved),
  e AS (
    SELECT e."nBundleid" AS id, e."nOrder" AS o, NULLIF(btrim(m."cBundletag"), '') AS tag
      FROM et_folder_effective_order($1, $2) e
      JOIN "BundleMaster" m ON m."nBundleid" = e."nBundleid"),
  k AS (
    SELECT e.id, e.o,
           CASE WHEN NOT p.saved AND lower(left(e.tag, length(p.pre))) = lower(p.pre)
                     AND substr(e.tag, length(p.pre) + 1) ~ '^[0-9]'
                THEN substr(e.tag, length(p.pre) + 1) END AS rest
      FROM e CROSS JOIN p)
  SELECT k.id,
         (row_number() OVER (ORDER BY k.rest IS NULL,
                                      CASE WHEN k.rest IS NOT NULL THEN et_smart_sort_key(k.rest, '[]'::jsonb) END
                                        COLLATE "C",
                                      k.rest COLLATE "C", k.o))::int
    FROM k
$function$;

-- The numbering of every file and folder below one folder (read only). The walk is depth first: a folder's own live
-- files in plain natural name order, then its sub-folders in numbering order (et_autotab_sibling_order: a saved
-- order, else the references of this numbering first, else smart A-Z), or the files after the sub-folders. One
-- counter for the whole walk: cStart + cSep + 1, 2, 3 ... whatever the depth.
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
     CROSS JOIN LATERAL et_autotab_sibling_order($1, w.id, $3, $4) AS e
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

COMMIT;
