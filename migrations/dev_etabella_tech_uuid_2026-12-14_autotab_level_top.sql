-- =====================================================================================================================
-- NOT APPLIED. Run on etabella_tech_uuid only with the owner's approval of this exact script.
--
-- Admin > Case > Documents, "Number tabs below this folder", By level, 2026-12-14: a second choice, "top level only"
-- (owner: "D12 is the folder level, and a file five levels down inside it gets D12.1"). The start folder's own files
-- and folders are numbered by level (D1, folder D2, D3 ...); inside each of its folders everything, however deep, is
-- one sequence from that folder's number (D2.1, D2.2 ...), in the order the list shows them. A folder inside gets the
-- tab of its first file below (only sub-folders: the range D2.7-8). The request gets cLevels: 'all' (the default:
-- every level, exactly as before) or 'top' (by level only).
--
-- Builds on dev_etabella_tech_uuid_2026-12-14_autotab_by_level.sql (applied 2026-12-14).
-- Changes (no table, no row: nothing is written when the script runs):
--   * NEW     et_autotab_plan_level_top: the top-level-only numbering (read only), from et_autotab_plan_level.
--   * CHANGED et_autotab_request: reads cLevels; refuses an unknown one, and 'top' with one counter. jOptions, and so
--             every fingerprint, is exactly as before unless cLevels is 'top'.
--   * CHANGED et_autotab_build: top level only plans with et_autotab_plan_level_top.
--   * CHANGED et_admin_autotab_preview: also returns cLevels.
--   et_autotab_plan_level, et_autotab_plan, et_admin_autotab_apply and et_admin_autotab_undo are not touched: apply and
--   undo save and put back whatever the plan holds.
-- Re-runnable (CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-14_autotab_level_top_rollback.sql (the three by-level bodies back, the new
--           function dropped; no data touched). Roll back the coreapi and the front end with it: the earlier coreapi
--           refuses cLevels, the earlier request would ignore it.
-- Test (throwaway database only): dev_etabella_tech_uuid_2026-12-14_autotab_level_top_test.sql; the earlier
--           ..._folder_order_autotab_test_*.sql, ..._autotab_by_level_test.sql and ..._counter_ref_order_test.sql run
--           unchanged with it.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- "By level", top level only (2026-12-14, owner: "D12 for the folder, then D12.1, D12.2 ... however deep"): the start
-- folder's own files and sub-folders are numbered by level (et_autotab_plan_level: D1, folder D2, D3 ...); below each
-- of its sub-folders (the top folders) every file, however deep, gets the next number of one sequence from that
-- folder's number (D2.1, D2.2 ...), in the order the list shows them (et_autotab_plan_level's tree order).
--   A folder inside (below a top folder) gets the tab of its first file below; one with only sub-folders the range
--   "<first tab>-<last number>" (D2.7-8), or the tab when it holds one file; one with no file below keeps its
--   reference (bEmpty). The top folders and the start folder are as by level.
--   bCoverSelf:  the start folder's and each top folder's first item, when a file, gets that folder's own number (no
--                .1); no folder inside does (as one counter).
--   bBlankOnly:  a file or folder that has a tab or reference keeps it; inside a top folder the others get the numbers
--                after the highest one of its sequence already used (its number, then digits).
--   bFolderRefs: off, every folder keeps its reference (the numbering still uses the folders' numbers).
CREATE OR REPLACE FUNCTION public.et_autotab_plan_level_top(nSectionid uuid, nRootid uuid, cStart text, cSep text,
  bCoverSelf boolean, bBlankOnly boolean, bFolderRefs boolean)
 RETURNS TABLE ("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" int, "nDepth" int, "cName" text, "cOld" text,
                "cNew" text, "bEmpty" boolean, "nTree" int, "bTie" boolean)
 LANGUAGE sql STABLE
AS $function$
  WITH RECURSIVE
  p AS MATERIALIZED (   -- by level, with every folder's number (whatever bFolderRefs)
    SELECT * FROM et_autotab_plan_level($1, $2, $3, $4, $5, $6, true)),
  tp AS (   -- the top folders and their numbers; inside, a dot follows a number
    SELECT p."nId" AS id, p."nTree" AS tree, p."cNew" AS num,
           p."cNew" || CASE WHEN p."cNew" ~ '[0-9]$' THEN '.' ELSE '' END AS pre
      FROM p
     WHERE p."cKind" = 'folder' AND p."nDepth" = 1),
  x AS (   -- every item; below a top folder (depth 2 and more): that folder's place in the tree (the last one before it)
    SELECT p.*,
           CASE WHEN p."nDepth" >= 2
                THEN max(CASE WHEN p."cKind" = 'folder' AND p."nDepth" = 1 THEN p."nTree" END)
                       OVER (ORDER BY p."nTree" ROWS UNBOUNDED PRECEDING) END AS ttree
      FROM p),
  f AS (   -- the files below a top folder: renum (gets a number), cover (the top folder's first item gets its number)
    SELECT x."nId" AS id, x."nTree" AS tree, tp.id AS tid, tp.num, tp.pre, NULLIF(btrim(x."cOld"), '') AS old,
           NOT ($6 AND NULLIF(btrim(x."cOld"), '') IS NOT NULL) AS renum,
           ($5 AND NOT ($6 AND NULLIF(btrim(x."cOld"), '') IS NOT NULL)
               AND x."nParentid" = tp.id AND x."nTree" = tp.tree + 1) AS cover
      FROM x JOIN tp ON tp.tree = x.ttree
     WHERE x."cKind" = 'file'),
  fn AS (   -- the new tab of each file below a top folder: one sequence per top folder, in tree order; only blanks,
            -- after the highest number of that sequence already used
    SELECT f.id, f.tree,
           CASE WHEN NOT f.renum THEN f.old
                WHEN f.cover THEN f.num
                ELSE f.pre || (COALESCE(max(CASE WHEN NOT f.renum AND lower(left(f.old, length(f.pre))) = lower(f.pre)
                                                   AND substr(f.old, length(f.pre) + 1) ~ '^[0-9]{1,15}$'
                                              THEN substr(f.old, length(f.pre) + 1)::numeric END)
                                        OVER (PARTITION BY f.tid), 0)
                               + sum(CASE WHEN f.renum AND NOT f.cover THEN 1 ELSE 0 END)
                                   OVER (PARTITION BY f.tid ORDER BY f.tree ROWS UNBOUNDED PRECEDING))::text
           END AS new
      FROM f),
  an(folder, fid) AS (   -- each file below a top folder and every folder above it, up to the top folder
    SELECT x."nParentid", x."nId" FROM x WHERE x."cKind" = 'file' AND x."nDepth" >= 2
    UNION ALL
    SELECT pf."nParentid", an.fid
      FROM an JOIN p pf ON pf."cKind" = 'folder' AND pf."nId" = an.folder
     WHERE pf."nDepth" >= 2),
  fb AS MATERIALIZED (   -- the files below each folder: how many, the new tab of the first and of the last in the tree
                        -- (computed once: inlined, the planner ran it again for every folder)
    SELECT an.folder, count(*) AS n, (array_agg(fn.new ORDER BY fn.tree))[1] AS lo,
           (array_agg(fn.new ORDER BY fn.tree DESC))[1] AS hi
      FROM an JOIN fn ON fn.id = an.fid
     GROUP BY an.folder),
  own AS MATERIALIZED (   -- the folders with a live file of their own
    SELECT DISTINCT x."nParentid" AS folder FROM x WHERE x."cKind" = 'file'),
  fr AS (   -- the reference of each folder inside (a kept reference is trimmed: spaces round it are not a change)
    SELECT x."nId" AS id,
           CASE WHEN NOT $7 THEN NULLIF(btrim(x."cOld"), '')
                WHEN $6 AND NULLIF(btrim(x."cOld"), '') IS NOT NULL THEN btrim(x."cOld")
                WHEN fb.folder IS NULL THEN NULLIF(btrim(x."cOld"), '')
                WHEN own.folder IS NOT NULL OR fb.n = 1 THEN fb.lo
                WHEN lower(left(fb.hi, length(tp.pre))) = lower(tp.pre) AND substr(fb.hi, length(tp.pre) + 1) ~ '^[0-9]+$'
                  THEN fb.lo || '-' || substr(fb.hi, length(tp.pre) + 1)
                ELSE fb.lo
           END AS new
      FROM x
      JOIN tp ON tp.tree = x.ttree
      LEFT JOIN fb ON fb.folder = x."nId"
      LEFT JOIN own ON own.folder = x."nId"
     WHERE x."cKind" = 'folder' AND x."nDepth" >= 2)
  SELECT x."cKind", x."nId", x."nParentid", x."nWalk", x."nDepth", x."cName", x."cOld",
         CASE WHEN x."cKind" = 'file' THEN COALESCE(fn.new, x."cNew")
              WHEN x."nDepth" >= 2 THEN fr.new
              WHEN NOT $7 THEN NULLIF(btrim(x."cOld"), '')
              ELSE x."cNew" END,
         x."bEmpty", x."nTree", x."bTie"
    FROM x
    LEFT JOIN fn ON x."cKind" = 'file' AND fn.id = x."nId"
    LEFT JOIN fr ON x."cKind" = 'folder' AND fr.id = x."nId"
$function$;

-- The request of preview and apply: {nMasterid, nCaseid, nSectionid, nBundleid (the folder), cStart?, cSeparator
-- ('auto' | 'dot' | 'none'), cCover ('self' | 'one'), cFiles ('before' | 'after'), cScope ('all' | 'blank'),
-- bFolderRefs (true), cStyle ('counter' | 'level'), cLevels ('all' | 'top', by level only)}; the defaults are the
-- first values. Refuses a run of no file or
-- of more than 25,000 files. By level, jOptions says so (cStyle) and has no cFiles: a folder's files and
-- sub-folders are taken together there; by one counter jOptions is exactly as before 2026-12-14 (by level). Top
-- level only (cLevels 'top', 2026-12-14) adds cLevels to jOptions; every level leaves it as before.
CREATE OR REPLACE FUNCTION public.et_autotab_request(parameter json,
  OUT nMasterid uuid, OUT nCaseid uuid, OUT nSectionid uuid, OUT nRootid uuid, OUT cStart text, OUT cSep text,
  OUT bCoverSelf boolean, OUT bFilesAfter boolean, OUT bBlankOnly boolean, OUT bFolderRefs boolean,
  OUT jOptions jsonb, OUT cRefusal text)
 LANGUAGE plpgsql STABLE
AS $function$
DECLARE
  maxFiles constant int := 25000;
  cSepOpt text; cCover text; cFiles text; cScope text; jRefs json; cRootTag text; nFiles bigint;
  cStyle text; jStyle json; cLevels text; jLevels json;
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
  jLevels := parameter -> 'cLevels';
  cLevels := COALESCE(NULLIF(parameter ->> 'cLevels', ''), 'all');
  IF cSepOpt NOT IN ('auto', 'dot', 'none') OR cCover NOT IN ('self', 'one') OR cFiles NOT IN ('before', 'after')
     OR cScope NOT IN ('all', 'blank') OR cStyle NOT IN ('counter', 'level')
     OR (jStyle IS NOT NULL AND json_typeof(jStyle) NOT IN ('string', 'null'))
     OR cLevels NOT IN ('all', 'top') OR (cLevels = 'top' AND cStyle <> 'level')
     OR (jLevels IS NOT NULL AND json_typeof(jLevels) NOT IN ('string', 'null'))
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
    IF cLevels = 'top' THEN   -- every level leaves jOptions, and so the fingerprint, as before
      jOptions := jOptions || jsonb_build_object('cLevels', cLevels);
    END IF;
  END IF;
END
$function$;

-- Fills the session's temp tables _at_plan (the numbering, bChanged = the value really changes) and _at_clash (new
-- tabs that another live file already has, or will have) and returns the counts and the fingerprint. Clashes are
-- looked for in every section of the case, because a tab opens the first file of the case that has it
-- (et_get_filedata); another case never counts. The temp tables are this transaction's own (ON COMMIT DROP).
-- By level (jOptions cStyle 'level') the plan is et_autotab_plan_level's, with its tree order and ties; top level
-- only (jOptions cLevels 'top') et_autotab_plan_level_top's.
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

  IF q.jOptions ->> 'cStyle' = 'level' AND q.jOptions ->> 'cLevels' = 'top' THEN
    INSERT INTO _at_plan ("cKind", "nId", "nParentid", "nWalk", "nDepth", "cName", "cOld", "cNew", "bEmpty", "bChanged",
                          "nTree", "bTie")
    SELECT p."cKind", p."nId", p."nParentid", p."nWalk", p."nDepth", p."cName", p."cOld", p."cNew", p."bEmpty",
           NULLIF(btrim(p."cOld"), '') IS DISTINCT FROM p."cNew", p."nTree", p."bTie"
      FROM et_autotab_plan_level_top(q.nSectionid, q.nRootid, q.cStart, q.cSep, q.bCoverSelf, q.bBlankOnly, q.bFolderRefs) AS p;
  ELSIF q.jOptions ->> 'cStyle' = 'level' THEN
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
-- -> msg 1, cStart, cSeparator, cStyle, cLevels ('all' | 'top'), counts, aEmptyFolders, nClashes, jClashes (first 200), nTies, jFolders, jFiles,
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
         COALESCE(q.jOptions ->> 'cLevels', 'all') AS "cLevels",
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
