-- =====================================================================================================================
-- APPLIED to etabella_tech_uuid 2026-12-14 22:22:33 IST with the owner's approval of this exact script; md5 after
-- = the values below (plan 714ca934, request dab3053a, start_for 52c84207, admin_autotab_start 12f650dd), owner
-- vultradmin, one overload each. Backup of the bodies before: FE qa-reports/tab-reference-assign-2026-12-14/
-- prod-functions-before-start-ref-2026-12-14.sql (identical to the rollback's).
-- (Applied on the isolated test stack only, database etabella, 2026-12-14 22:17 IST, for the e2e.)
--
-- Admin > Case > Documents, "Number tabs below this folder", finding R2 of
-- qa-reports/tab-reference-assign-2026-12-14/COMPARE-WITH-2.0-2026-12-14.md (owner's choices 2026-12-14 evening):
--   (1) one counter with "Set the folder references too": the folder numbered from follows the rule of every folder
--       below it, as in 2.0 (client QD-SBG: "DA2 - Part 1" = DA2.1-261, "DB2 - Appendices" = DB2.1): its first file's
--       tab when it has files of its own (with "first file gets the start", the default, the start itself, so nothing
--       changes there), the range of its tabs when it holds only sub-folders, the tab when one file is below, its
--       reference kept when no file is below. Before: always the start itself ("DA2").
--   (2) the start a numbering takes when none is typed is the folder's last start, kept by the server
--       (et_autotab_start_for), so a folder whose reference became "DA2.1-261" is numbered from DA2 again.
-- By level and top level only are not changed (there the folder keeps its own number, D19, as in 2.0).
--
-- Production bodies before (md5 of pg_get_functiondef on etabella_tech_uuid and on the isolated stack, 2026-12-14):
--   et_autotab_plan dc53d5bb5b2e1f764082318fc4af5386, et_autotab_request a7d63ea4a0772054805a4a83200b129c.
-- After (md5 measured on the isolated stack right after this script; check production against them):
--   et_autotab_plan 714ca934684f40a178da636a7eae8a94, et_autotab_request dab3053a0dc3b7999cef40bdfc8f96e1,
--   et_autotab_start_for 52c8420738d2e7bcf375483e7dc60ee1, et_admin_autotab_start 12f650dd2fd02088b562031987f387d9.
-- Changes (no table, no row: nothing is written when the script runs):
--   * CHANGED et_autotab_plan: one line out ("WHEN w.depth = 0 THEN $3" of the folder references).
--   * CHANGED et_autotab_request: the start when none is sent = et_autotab_start_for (was the folder's reference).
--   * NEW     et_autotab_start_for (read only) and et_admin_autotab_start (coreapi POST bundles-creations/autotab/start).
--   et_autotab_build, et_admin_autotab_preview / apply / undo, the by-level plans and the sibling order are not
--   touched. A preview's fingerprint changes only where the plan changes (the start folder's reference).
-- Re-runnable (CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-14_autotab_start_ref_rollback.sql (the two bodies back, the two new
--           functions dropped; no data touched). Roll back the coreapi route and the front end with it: the dialog
--           then falls back to the folder's reference, as before.
-- Test (throwaway database only): dev_etabella_tech_uuid_2026-12-14_autotab_start_ref_test.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- (1) one counter: the folder numbered from follows the folder rule (one line out of "fr": depth 0 took $3).
CREATE OR REPLACE FUNCTION public.et_autotab_plan(nsectionid uuid, nrootid uuid, cstart text, csep text, bcoverself boolean, bfilesafter boolean, bblankonly boolean, bfolderrefs boolean)
 RETURNS TABLE("cKind" text, "nId" uuid, "nParentid" uuid, "nWalk" integer, "nDepth" integer, "cName" text, "cOld" text, "cNew" text, "bEmpty" boolean)
 LANGUAGE sql
 STABLE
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

-- The start a numbering of one folder takes when none is typed (R2, owner 2026-12-14: "the last start, kept by the
-- server"); NULL when none is known:
--   1. the start of the folder's last numbering run that was not undone, while the folder's reference is empty or still
--      begins with it (case ignored): a reference changed by hand later wins;
--   2. else a range made by one counter, "DA2.1-261" (2.0's folders too): DA2. Only "<start>.1-<number>": a reference
--      such as "C-12" (an exhibit) is never read as a range;
--   3. else "DA4.1" when a live file below the folder has exactly that tab (the folder took its first file's tab): DA4;
--   4. else the reference itself (as before 2026-12-14 R2).
CREATE OR REPLACE FUNCTION public.et_autotab_start_for(nsectionid uuid, nbundleid uuid)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  WITH f AS (
    SELECT NULLIF(btrim(m."cBundletag"), '') AS ref
      FROM "BundleMaster" m
     WHERE m."nBundleid" = $2 AND m."nSectionid" = $1),
  r AS (
    SELECT NULLIF(btrim(a."jOptions" ->> 'cStart'), '') AS st
      FROM "AutotabRun" a
     WHERE a."nSectionid" = $1 AND a."nBundleid" = $2 AND a."dUndoDt" IS NULL
     ORDER BY a."dCreateDt" DESC, a."nRunid" DESC
     LIMIT 1),
  g AS (
    SELECT f.ref, r.st, substring(f.ref FROM '^(.*\S)\.1\s*-\s*[0-9]+$') AS ranged,
           substring(f.ref FROM '^(.*\S)\.1$') AS dotone
      FROM f LEFT JOIN r ON true)
  SELECT CASE
           WHEN g.st IS NOT NULL AND (g.ref IS NULL OR lower(left(g.ref, length(g.st))) = lower(g.st)) THEN g.st
           WHEN g.ranged IS NOT NULL THEN g.ranged
           WHEN g.dotone IS NOT NULL AND EXISTS (
                  WITH RECURSIVE t(id) AS (
                    SELECT $2
                    UNION
                    SELECT m."nBundleid" FROM "BundleMaster" m JOIN t ON m."nParentBundleid" = t.id
                     WHERE m."nSectionid" = $1)
                  SELECT 1 FROM "BundleDetail" d
                   WHERE d."nSectionid" = $1 AND d."cStatus" = 'C' AND d."nBundleid" IN (SELECT id FROM t)
                     AND lower(btrim(d."cTab")) = lower(g.ref))
             THEN g.dotone
           ELSE g.ref
         END
    FROM g
$function$;

-- (2) the start when none is sent: et_autotab_start_for (was the folder's reference).
CREATE OR REPLACE FUNCTION public.et_autotab_request(parameter json, OUT nmasterid uuid, OUT ncaseid uuid, OUT nsectionid uuid, OUT nrootid uuid, OUT cstart text, OUT csep text, OUT bcoverself boolean, OUT bfilesafter boolean, OUT bblankonly boolean, OUT bfolderrefs boolean, OUT joptions jsonb, OUT crefusal text)
 RETURNS record
 LANGUAGE plpgsql
 STABLE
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

  cStart := COALESCE(NULLIF(btrim(parameter ->> 'cStart'), ''), et_autotab_start_for(nSectionid, nRootid));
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

-- coreapi POST bundles-creations/autotab/start: the start "Number tabs below…" fills in for one folder (read only).
-- {nMasterid, nCaseid, nSectionid, nBundleid} -> msg 1, cStart (NULL: none known); or msg -1, value. Only a super
-- admin or an admin of the case (et_admin_section_refusal), and only a folder of that section.
CREATE OR REPLACE FUNCTION public.et_admin_autotab_start(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vMaster uuid; vCase uuid; vSection uuid; vFolder uuid; vRefusal text;
BEGIN
  BEGIN
    vMaster  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vCase    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vSection := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    vFolder  := NULLIF(parameter ->> 'nBundleid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vRefusal := et_admin_section_refusal(vMaster, vCase, vSection);
  IF vRefusal IS NULL AND (vFolder IS NULL OR NOT EXISTS (
       SELECT 1 FROM "BundleMaster" m WHERE m."nBundleid" = vFolder AND m."nSectionid" = vSection)) THEN
    vRefusal := 'The folder is not in this section.';
  END IF;
  IF vRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, vRefusal AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, et_autotab_start_for(vSection, vFolder) AS "cStart";
  RETURN ref;
END
$function$;

COMMIT;
