-- =====================================================================================================================
-- NOT APPLIED. Run on etabella_tech_uuid only with the owner's approval of this exact script.
--
-- Admin > Case > Documents, "Number tabs below this folder", 2026-12-14: a second numbering style, "By level"
-- (qa-reports/tab-reference-assign-2026-12-14/PHASE4-DECISIONS.md, the client's "Bundle D- Exhibits"): a folder takes
-- the next number in its parent and its contents go one level down (D1, D2, folder D3 > D3.1, D3.2, then D4). The
-- request gets cStyle: 'counter' (the default: one running counter, exactly as before) or 'level'.
--
-- Builds on dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql (applied 2026-12-14).
-- Changes (no table, no row: nothing is written when the script runs):
--   * NEW    et_autotab_plan_level: the by-level numbering (read only).
--   * CHANGED et_autotab_request: reads cStyle; refuses an unknown one. By one counter jOptions, and so every
--            fingerprint, is exactly as before.
--   * CHANGED et_autotab_build: by level, plans with et_autotab_plan_level; the temp plan gets "nTree" and "bTie";
--            the summary counts nTies.
--   * CHANGED et_admin_autotab_preview: also returns cStyle and nTies; by level each row also has nTree and bTie.
--   et_autotab_plan (one counter), et_admin_autotab_apply and et_admin_autotab_undo are not touched: apply and undo
--   save and put back whatever the plan holds, whatever its style.
-- Re-runnable (CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-14_autotab_by_level_rollback.sql (the three earlier bodies back, the new
--           function dropped; no data touched). Roll back the coreapi and the front end with it: the earlier request
--           ignores cStyle, so "By level" would number with one counter.
-- Test (throwaway database only): dev_etabella_tech_uuid_2026-12-14_autotab_by_level_test.sql with
--           ..._autotab_by_level_test_setup.sql; the earlier ..._folder_order_autotab_test_*.sql run unchanged with it.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- "By level" (2026-12-14, the client's Bundle D style): the numbering of every file and folder below one folder (read
-- only). A folder takes the next number in its parent and its contents go one level down; the parent then continues:
-- D1, D2, folder D3 > D3.1, D3.2 (folder D3.2 > D3.2.1), then D4.
--   Order: in each folder its live files and its sub-folders together, as the Documents list shows them by tab
--          ("sorted_tab" / "sorted_bundletag", then "sorted_name", as et_bundledetail sorts); those with no tab or
--          reference come last, A-Z. Two items of one folder with the same reference (bTie) are put in name order.
--   A sub-folder with no file below keeps its place: it takes its number (bEmpty), so later numbers do not shift.
--   bCoverSelf:  in every folder whose first item is a file, that file gets the folder's own number (no .1).
--   bBlankOnly:  a file or folder that has a tab or reference keeps it (and a kept folder numbers its contents from
--                it); the others get the numbers after the highest one already used at their level in their folder.
--   cSep:        what follows the start reference (cStart + cSep + 1); deeper, a dot follows a number.
--   bFolderRefs: the folders' numbers are saved as their references (the start folder gets cStart); off, the folder
--                references stay as they are (the numbering below still uses the folder numbers).
CREATE OR REPLACE FUNCTION public.et_autotab_plan_level(nSectionid uuid, nRootid uuid, cStart text, cSep text,
  bCoverSelf boolean, bBlankOnly boolean, bFolderRefs boolean)
 RETURNS TABLE ("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" int, "nDepth" int, "cName" text, "cOld" text,
                "cNew" text, "bEmpty" boolean, "nTree" int, "bTie" boolean)
 LANGUAGE sql STABLE
AS $function$
  WITH RECURSIVE w AS (   -- the folders below the start (a loop in the folder tree is not followed)
    SELECT m."nBundleid" AS id, 0 AS depth, ARRAY[m."nBundleid"] AS anc
      FROM "BundleMaster" m
     WHERE m."nBundleid" = $2 AND m."nSectionid" = $1
    UNION ALL
    SELECT c."nBundleid", w.depth + 1, w.anc || c."nBundleid"
      FROM w
      JOIN "BundleMaster" c ON c."nParentBundleid" = w.id AND c."nSectionid" = $1
     WHERE w.depth < 100 AND c."nBundleid" <> ALL (w.anc)),
  i0 AS (   -- the items of each folder: its live files and its sub-folders
    SELECT 'file'::text AS kind, d."nBundledetailid" AS id, d."nBundleid" AS par, d."cFilename"::text AS name,
           d."cTab"::text AS ref, NULLIF(btrim(d."cTab"), '') IS NULL AS blank, d.sorted_tab AS tkey, d.sorted_name AS nkey
      FROM "BundleDetail" d
     WHERE d."nSectionid" = $1 AND d."cStatus" = 'C' AND d."nBundleid" IN (SELECT w.id FROM w)
    UNION ALL
    SELECT 'folder', c."nBundleid", c."nParentBundleid", c."cBundlename"::text, c."cBundletag"::text,
           NULLIF(btrim(c."cBundletag"), '') IS NULL, c.sorted_bundletag, c.sorted_name
      FROM "BundleMaster" c
     WHERE c."nSectionid" = $1 AND c."nParentBundleid" IN (SELECT w.id FROM w) AND c."nBundleid" <> $2),
  i1 AS (   -- pos: the place in its folder; renum: gets a number; bTie: shares its reference's place
    SELECT i0.*,
           (row_number() OVER (PARTITION BY i0.par ORDER BY i0.blank, i0.tkey, i0.nkey, i0.kind, i0.id))::int AS pos,
           NOT ($6 AND NOT i0.blank) AS renum,
           (NOT i0.blank AND count(*) OVER (PARTITION BY i0.par, i0.blank, i0.tkey) > 1) AS tie
      FROM i0),
  i2 AS (   -- cover: the first item of its folder, a file, gets the folder's own number
    SELECT i1.*, ($5 AND i1.pos = 1 AND i1.kind = 'file' AND i1.renum) AS cover
      FROM i1),
  it AS MATERIALIZED (   -- k: how many numbered items (the cover not counted) up to this one in its folder
    SELECT i2.*, (sum(CASE WHEN i2.renum AND NOT i2.cover THEN 1 ELSE 0 END)
                    OVER (PARTITION BY i2.par ORDER BY i2.pos ROWS UNBOUNDED PRECEDING))::int AS k
      FROM i2),
  lv(kind, id, par, depth, path, anc, name, ref, num, tie) AS (
    SELECT 'folder'::text, m."nBundleid", NULL::uuid, 0, ARRAY[]::int[], ARRAY[m."nBundleid"], m."cBundlename"::text,
           m."cBundletag"::text, $3, false
      FROM "BundleMaster" m
     WHERE m."nBundleid" = $2 AND m."nSectionid" = $1
    UNION ALL
    SELECT c.kind, c.id, lv.id, lv.depth + 1, lv.path || c.pos,
           CASE WHEN c.kind = 'folder' THEN lv.anc || c.id ELSE lv.anc END, c.name, c.ref,
           CASE WHEN NOT c.renum THEN btrim(c.ref)
                WHEN c.cover THEN lv.num
                ELSE j.pre || (COALESCE(max(
                       CASE WHEN NOT c.renum AND lower(left(btrim(c.ref), length(j.pre))) = lower(j.pre)
                                 AND substr(btrim(c.ref), length(j.pre) + 1) ~ '^[0-9]{1,15}$'
                            THEN substr(btrim(c.ref), length(j.pre) + 1)::numeric END) OVER (PARTITION BY lv.id), 0)
                     + c.k)::text
           END,
           c.tie
      FROM lv
     CROSS JOIN LATERAL (SELECT lv.num || CASE WHEN lv.depth = 0 THEN $4 WHEN lv.num ~ '[0-9]$' THEN '.' ELSE '' END AS pre) j
      JOIN it c ON c.par = lv.id
     WHERE lv.kind = 'folder' AND lv.depth < 100 AND c.id <> ALL (lv.anc)),
  fb AS (   -- the folders with a live file somewhere below
    SELECT DISTINCT a.id FROM lv CROSS JOIN LATERAL unnest(lv.anc) AS a(id) WHERE lv.kind = 'file')
  SELECT lv.kind, lv.id, lv.par, (row_number() OVER (PARTITION BY lv.kind ORDER BY lv.path))::int, lv.depth, lv.name,
         lv.ref,
         CASE WHEN lv.kind = 'file' THEN lv.num
              WHEN NOT $7 THEN NULLIF(btrim(lv.ref), '')
              WHEN lv.depth = 0 AND $6 AND NULLIF(btrim(lv.ref), '') IS NOT NULL THEN btrim(lv.ref)
              ELSE lv.num END,
         lv.kind = 'folder' AND NOT EXISTS (SELECT 1 FROM fb WHERE fb.id = lv.id),
         (row_number() OVER (ORDER BY lv.path))::int,
         lv.tie
    FROM lv
$function$;

-- The request of preview and apply: {nMasterid, nCaseid, nSectionid, nBundleid (the folder), cStart?, cSeparator
-- ('auto' | 'dot' | 'none'), cCover ('self' | 'one'), cFiles ('before' | 'after'), cScope ('all' | 'blank'),
-- bFolderRefs (true), cStyle ('counter' | 'level')}; the defaults are the first values. Refuses a run of no file or
-- of more than 25,000 files. By level, jOptions says so (cStyle) and has no cFiles: a folder's files and
-- sub-folders are taken together there; by one counter jOptions is exactly as before 2026-12-14 (by level).
CREATE OR REPLACE FUNCTION public.et_autotab_request(parameter json,
  OUT nMasterid uuid, OUT nCaseid uuid, OUT nSectionid uuid, OUT nRootid uuid, OUT cStart text, OUT cSep text,
  OUT bCoverSelf boolean, OUT bFilesAfter boolean, OUT bBlankOnly boolean, OUT bFolderRefs boolean,
  OUT jOptions jsonb, OUT cRefusal text)
 LANGUAGE plpgsql STABLE
AS $function$
DECLARE
  maxFiles constant int := 25000;
  cSepOpt text; cCover text; cFiles text; cScope text; jRefs json; cRootTag text; nFiles bigint;
  cStyle text; jStyle json;
BEGIN
  BEGIN
    nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    nRootid    := NULLIF(parameter ->> 'nBundleid', '')::uuid;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
    RETURN;
  END;
  cRefusal := et_admin_section_refusal(nMasterid, nCaseid, nSectionid);
  IF cRefusal IS NOT NULL THEN RETURN; END IF;
  IF nRootid IS NULL THEN
    cRefusal := 'Choose the folder to number.';
    RETURN;
  END IF;
  SELECT m."cBundletag" INTO cRootTag FROM "BundleMaster" m WHERE m."nBundleid" = nRootid AND m."nSectionid" = nSectionid;
  IF NOT FOUND THEN
    cRefusal := 'The folder is not in this section.';
    RETURN;
  END IF;

  cSepOpt := COALESCE(NULLIF(parameter ->> 'cSeparator', ''), 'auto');
  cCover  := COALESCE(NULLIF(parameter ->> 'cCover', ''), 'self');
  cFiles  := COALESCE(NULLIF(parameter ->> 'cFiles', ''), 'before');
  cScope  := COALESCE(NULLIF(parameter ->> 'cScope', ''), 'all');
  jRefs   := parameter -> 'bFolderRefs';
  jStyle  := parameter -> 'cStyle';
  cStyle  := COALESCE(NULLIF(parameter ->> 'cStyle', ''), 'counter');
  IF cSepOpt NOT IN ('auto', 'dot', 'none') OR cCover NOT IN ('self', 'one') OR cFiles NOT IN ('before', 'after')
     OR cScope NOT IN ('all', 'blank') OR cStyle NOT IN ('counter', 'level')
     OR (jStyle IS NOT NULL AND json_typeof(jStyle) NOT IN ('string', 'null'))
     OR (jRefs IS NOT NULL AND json_typeof(jRefs) <> 'null' AND NOT (json_typeof(jRefs) = 'boolean'
         OR (json_typeof(jRefs) = 'string' AND (jRefs #>> '{}') IN ('true', 'false')))) THEN
    cRefusal := 'An option is not valid.';
    RETURN;
  END IF;
  bCoverSelf  := cCover = 'self';
  bFilesAfter := cFiles = 'after';
  bBlankOnly  := cScope = 'blank';
  bFolderRefs := COALESCE((jRefs #>> '{}')::boolean, true);

  cStart := COALESCE(NULLIF(btrim(parameter ->> 'cStart'), ''), NULLIF(btrim(cRootTag), ''));
  IF cStart IS NULL THEN
    cRefusal := 'Give the reference to start from.';
    RETURN;
  END IF;
  IF length(cStart) > 50 THEN
    cRefusal := 'The start reference can have at most 50 characters.';
    RETURN;
  END IF;
  cSep := CASE cSepOpt WHEN 'dot' THEN '.' WHEN 'none' THEN ''
                       ELSE CASE WHEN cStart ~ '[0-9]$' THEN '.' ELSE '' END END;

  -- the live files below the folder (UNION: a loop in the folder tree cannot repeat)
  WITH RECURSIVE t(id) AS (
    SELECT nRootid
    UNION
    SELECT m."nBundleid" FROM "BundleMaster" m JOIN t ON m."nParentBundleid" = t.id WHERE m."nSectionid" = nSectionid)
  SELECT count(*) INTO nFiles
    FROM "BundleDetail" d
   WHERE d."nSectionid" = nSectionid AND d."cStatus" = 'C' AND d."nBundleid" IN (SELECT id FROM t);
  IF nFiles = 0 THEN
    cRefusal := 'There are no files below this folder.';
    RETURN;
  END IF;
  IF nFiles > maxFiles THEN
    cRefusal := format('There are %s files below this folder; number at most %s at a time.', nFiles, maxFiles);
    RETURN;
  END IF;
  jOptions := jsonb_build_object('cStart', cStart, 'cSeparator', cSepOpt, 'cCover', cCover, 'cFiles', cFiles,
                                 'cScope', cScope, 'bFolderRefs', bFolderRefs);
  IF cStyle = 'level' THEN
    jOptions := (jOptions - 'cFiles') || jsonb_build_object('cStyle', cStyle);
  END IF;
END
$function$;

-- Fills the session's temp tables _at_plan (the numbering, bChanged = the value really changes) and _at_clash (new
-- tabs that another live file already has, or will have) and returns the counts and the fingerprint. Clashes are
-- looked for in every section of the case, because a tab opens the first file of the case that has it
-- (et_get_filedata); another case never counts. The temp tables are this transaction's own (ON COMMIT DROP).
-- By level (jOptions cStyle 'level') the plan is et_autotab_plan_level's, with its tree order and ties.
CREATE OR REPLACE FUNCTION public.et_autotab_build(q record)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE
  s jsonb;
BEGIN
  IF to_regclass('pg_temp._at_plan') IS NULL THEN
    CREATE TEMP TABLE _at_plan ("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" int, "nDepth" int, "cName" text,
      "cOld" text, "cNew" text, "bEmpty" boolean, "bChanged" boolean, "nTree" int, "bTie" boolean) ON COMMIT DROP;
    CREATE TEMP TABLE _at_clash ("nId" uuid, "cNew" text, "nOtherid" uuid, "cOtherName" text, "bOutside" boolean) ON COMMIT DROP;
  ELSE
    TRUNCATE _at_plan, _at_clash;
  END IF;

  IF q.jOptions ->> 'cStyle' = 'level' THEN
    INSERT INTO _at_plan ("cKind", "nId", "nParentid", "nWalk", "nDepth", "cName", "cOld", "cNew", "bEmpty", "bChanged",
                          "nTree", "bTie")
    SELECT p."cKind", p."nId", p."nParentid", p."nWalk", p."nDepth", p."cName", p."cOld", p."cNew", p."bEmpty",
           NULLIF(btrim(p."cOld"), '') IS DISTINCT FROM p."cNew", p."nTree", p."bTie"
      FROM et_autotab_plan_level(q.nSectionid, q.nRootid, q.cStart, q.cSep, q.bCoverSelf, q.bBlankOnly, q.bFolderRefs) AS p;
  ELSE
    INSERT INTO _at_plan ("cKind", "nId", "nParentid", "nWalk", "nDepth", "cName", "cOld", "cNew", "bEmpty", "bChanged")
    SELECT p.*, NULLIF(btrim(p."cOld"), '') IS DISTINCT FROM p."cNew"
      FROM et_autotab_plan(q.nSectionid, q.nRootid, q.cStart, q.cSep, q.bCoverSelf, q.bFilesAfter, q.bBlankOnly,
                           q.bFolderRefs) AS p;
  END IF;
  ANALYZE _at_plan;

  INSERT INTO _at_clash
  SELECT p."nId", p."cNew", o.id, o.name, o.outside
    FROM _at_plan p
    JOIN (SELECT d."nBundledetailid" AS id, d."cFilename"::text AS name, lower(btrim(d."cTab")) AS t, true AS outside
            FROM "BundleDetail" d
           WHERE d."nSectionid" IN (SELECT sm."nSectionid" FROM "SectionMaster" sm WHERE sm."nCaseid" = q.nCaseid)
             AND d."cStatus" = 'C' AND NULLIF(btrim(d."cTab"), '') IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM _at_plan x WHERE x."cKind" = 'file' AND x."nId" = d."nBundledetailid")
          UNION ALL
          SELECT x."nId", x."cName", lower(btrim(x."cNew")), false
            FROM _at_plan x
           WHERE x."cKind" = 'file' AND NULLIF(btrim(x."cNew"), '') IS NOT NULL) AS o
      ON o.t = lower(btrim(p."cNew")) AND o.id <> p."nId"
   WHERE p."cKind" = 'file' AND p."bChanged";

  SELECT jsonb_build_object(
           'nFiles', count(*) FILTER (WHERE p."cKind" = 'file'),
           'nFilesChanged', count(*) FILTER (WHERE p."cKind" = 'file' AND p."bChanged"),
           'nFilesRetabbed', count(*) FILTER (WHERE p."cKind" = 'file' AND p."bChanged" AND NULLIF(btrim(p."cOld"), '') IS NOT NULL),
           'nFolders', count(*) FILTER (WHERE p."cKind" = 'folder'),
           'nFoldersChanged', count(*) FILTER (WHERE p."cKind" = 'folder' AND p."bChanged"),
           'nEmptyFolders', count(*) FILTER (WHERE p."cKind" = 'folder' AND p."bEmpty"),
           'bTooLong', COALESCE(bool_or(length(p."cNew") > 50), false),
           'nClashes', (SELECT count(DISTINCT c."nId") FROM _at_clash c),
           'nTies', count(*) FILTER (WHERE p."bTie"),
           'cFingerprint', md5(q.jOptions::text || '#' || COALESCE(string_agg(
               p."cKind" || ':' || p."nId"::text || ':' || COALESCE(p."cOld", chr(1)) || '>' || COALESCE(p."cNew", chr(1)),
               '|' ORDER BY p."cKind", p."nWalk"), '')))
    INTO s
    FROM _at_plan p;
  RETURN s;
END
$function$;

-- coreapi POST bundles-creations/autotab/preview: the numbering, nothing saved.
-- -> msg 1, cStart, cSeparator, cStyle, counts, aEmptyFolders, nClashes, jClashes (first 200), nTies, jFolders, jFiles,
--    cFingerprint; or msg -1, value. By level each folder and file row also has nTree (files and folders together,
--    in the order of the tree) and bTie (it shares its place with another item of the same folder).
CREATE OR REPLACE FUNCTION public.et_admin_autotab_preview(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  q record;
  s jsonb;
  bLevel boolean;
BEGIN
  q := et_autotab_request(parameter);
  IF q.cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, q.cRefusal AS value;
    RETURN ref;
  END IF;
  bLevel := COALESCE(q.jOptions ->> 'cStyle' = 'level', false);
  s := et_autotab_build(q);
  IF (s ->> 'bTooLong')::boolean THEN
    OPEN ref FOR SELECT -1 AS msg, 'A new tab or folder reference would be longer than 50 characters.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
  SELECT 1 AS msg, 'OK' AS value, q.cStart AS "cStart", q.cSep AS "cSeparator",
         CASE WHEN bLevel THEN 'level' ELSE 'counter' END AS "cStyle",
         (s ->> 'nFiles')::int AS "nFiles", (s ->> 'nFilesChanged')::int AS "nFilesChanged",
         (s ->> 'nFilesRetabbed')::int AS "nFilesRetabbed", (s ->> 'nFolders')::int AS "nFolders",
         (s ->> 'nFoldersChanged')::int AS "nFoldersChanged", (s ->> 'nEmptyFolders')::int AS "nEmptyFolders",
         (SELECT COALESCE(jsonb_agg(p."nId" ORDER BY p."nWalk"), '[]') FROM _at_plan p WHERE p."cKind" = 'folder' AND p."bEmpty") AS "aEmptyFolders",
         (s ->> 'nClashes')::int AS "nClashes",
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', c."nId", 'cTab', c."cNew", 'nOtherid', c."nOtherid",
                   'cOtherFilename', c."cOtherName", 'bOutside', c."bOutside")), '[]')
            FROM (SELECT * FROM _at_clash ORDER BY "cNew", "nId", "nOtherid" LIMIT 200) c) AS "jClashes",
         (s ->> 'nTies')::int AS "nTies",
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundleid', p."nId", 'nParentBundleid', p."nParentid", 'nWalk', p."nWalk",
                   'nDepth', p."nDepth", 'cBundlename', p."cName", 'cOld', p."cOld", 'cNew', p."cNew", 'bEmpty', p."bEmpty",
                   'bChanged', p."bChanged") || CASE WHEN bLevel THEN jsonb_build_object('nTree', p."nTree", 'bTie', p."bTie")
                   ELSE '{}'::jsonb END ORDER BY p."nWalk"), '[]')
            FROM _at_plan p WHERE p."cKind" = 'folder') AS "jFolders",
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', p."nId", 'nBundleid', p."nParentid", 'nWalk', p."nWalk",
                   'nDepth', p."nDepth", 'cFilename', p."cName", 'cOld', p."cOld", 'cNew', p."cNew", 'bChanged', p."bChanged")
                   || CASE WHEN bLevel THEN jsonb_build_object('nTree', p."nTree", 'bTie', p."bTie") ELSE '{}'::jsonb END
                   ORDER BY p."nWalk"), '[]')
            FROM _at_plan p WHERE p."cKind" = 'file') AS "jFiles",
         s ->> 'cFingerprint' AS "cFingerprint";
  RETURN ref;
END
$function$;

COMMIT;
