-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-14_autotab_start_ref.sql: et_autotab_plan and et_autotab_request back to
-- their production bodies of 2026-12-14 before it (md5 of pg_get_functiondef dc53d5bb5b2e1f764082318fc4af5386 and
-- a7d63ea4a0772054805a4a83200b129c), et_admin_autotab_start and et_autotab_start_for dropped. No table, no row.
-- References saved by numbering runs meanwhile stay as saved (each run can still be undone).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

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

DROP FUNCTION IF EXISTS public.et_admin_autotab_start(json, refcursor);
DROP FUNCTION IF EXISTS public.et_autotab_start_for(uuid, uuid);

COMMIT;
