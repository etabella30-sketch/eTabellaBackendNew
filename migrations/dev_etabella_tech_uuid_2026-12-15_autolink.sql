-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-15 15:35:01 IST, owner's yes ("Yes, apply B"), one
-- transaction, exit 0 (file md5 before this line: 56dcab05). After: et_autolink_scope c7ec1191, et_autolink_save 51fa13f3
-- (md5(prosrc) first 8); index Annotations_nHLid_idx valid (1088 kB); Annotations 156,693 / auto links 145,383 and
-- HyperLink 76,253 rows unchanged; the 8 et_hyperlink_* procedures unchanged.
--
-- Auto hyperlink v2 (plan qa-reports/auto-hyperlink-2026-12-15/PLAN.md, phase B, owner 2026-12-15 "Go ahead with A + B").
-- The hyperlink app reads what to link with et_autolink_scope, matches the PDFs in Python, and stores each file's links
-- with et_autolink_save, in 2.0's format (HyperLink rows per file and kind T/E; one "Annotations" strikeout row per
-- rectangle, rects {x, y (bottom), width, height, redirectpage, redirectpage2, redirectline, redirectline2,
-- bundledetailid}), so the reader shows them as it shows 2.0's auto links.
--
-- NEW index:      "Annotations_nHLid_idx" on "Annotations"("nHLid") WHERE "nHLid" IS NOT NULL (none today: each file's
--                 replace would read the whole table, ~157k rows). Built in the transaction (a few seconds; writes to
--                 "Annotations" wait until it is built).
-- NEW procedures (parameter json, ref refcursor), called only by the hyperlink app:
--   et_autolink_scope  the files to link (a whole section, a folder and its sub-folders, or one file) and the case's
--                      references (Tab and Exhibit No. of every finished file of the case). Writes nothing.
--   et_autolink_save   one file's links. In ONE transaction: the file's earlier AUTO links (Annotations rows under its
--                      HyperLink T/E rows) are deleted and the new ones inserted. Marks, Doc Links and other annotations
--                      (no nHLid) are never touched; nor are other files' links. A file that fails in the app is never
--                      saved, so it keeps its earlier links. This replace is what 2.0 did on every run (cKeeptype 'R').
-- Nothing in this script itself deletes or changes a row.
--
-- Re-runnable (IF NOT EXISTS / CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the
-- test databases). ROLLBACK: dev_etabella_tech_uuid_2026-12-15_autolink_rollback.sql (drops the two procedures and
-- the index; no row is touched). Test (throwaway database only): dev_etabella_tech_uuid_2026-12-15_autolink_test.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

CREATE INDEX IF NOT EXISTS "Annotations_nHLid_idx" ON public."Annotations" ("nHLid") WHERE "nHLid" IS NOT NULL;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_autolink_scope: {nCaseid, nSectionid, nBundleid?, nBundledetailid?}
--   -> msg 1, cScope, jFiles [{id, key, tab, name}], jRefs [{id, tab, exhibit}]   or msg -1 with the reason.
-- Files: finished ('C') PDFs of the section; with a folder, the folder and every folder below it; index files only when
-- picked on their own (as 2.0 et_hyperlink_getfiles). References: every finished file of the CASE with a tab or an
-- exhibit number (as 2.0: a reference can point to any section of the case).
-- ---------------------------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.et_autolink_scope(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vCase uuid; vSection uuid; vFolder uuid; vFile uuid; vScope text; vFiles jsonb; vRefs jsonb;
BEGIN
  BEGIN
    vCase    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vSection := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    vFolder  := NULLIF(parameter ->> 'nBundleid', '')::uuid;
    vFile    := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  IF vCase IS NULL OR vSection IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  SELECT s."cFolder" INTO vScope FROM "SectionMaster" s WHERE s."nSectionid" = vSection AND s."nCaseid" = vCase;
  IF NOT FOUND THEN
    OPEN ref FOR SELECT -1 AS msg, 'The section is not in this case.' AS value;
    RETURN ref;
  END IF;
  vScope := COALESCE(NULLIF(trim(vScope), ''), 'Section') || ' (whole section)';
  IF vFolder IS NOT NULL THEN
    SELECT concat_ws(' ', NULLIF(trim(b."cBundletag"), ''), NULLIF(trim(b."cBundlename"), '')) || ' and its folders' INTO vScope
      FROM "BundleMaster" b WHERE b."nBundleid" = vFolder AND b."nSectionid" = vSection;
    IF NOT FOUND THEN
      OPEN ref FOR SELECT -1 AS msg, 'The folder is not in this section.' AS value;
      RETURN ref;
    END IF;
  END IF;
  IF vFile IS NOT NULL THEN
    SELECT d."cFilename" INTO vScope FROM "BundleDetail" d
     WHERE d."nBundledetailid" = vFile AND d."nSectionid" = vSection AND (vFolder IS NULL OR d."nBundleid" = vFolder);
    IF NOT FOUND THEN
      OPEN ref FOR SELECT -1 AS msg, 'The file is not in this section.' AS value;
      RETURN ref;
    END IF;
  END IF;

  WITH RECURSIVE tree AS (
    SELECT b."nBundleid" FROM "BundleMaster" b WHERE vFolder IS NOT NULL AND b."nBundleid" = vFolder
    UNION
    SELECT c."nBundleid" FROM "BundleMaster" c JOIN tree t ON c."nParentBundleid" = t."nBundleid" WHERE c."nSectionid" = vSection
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', d."nBundledetailid", 'key', d."cPath", 'tab', NULLIF(trim(d."cTab"), ''),
                                               'name', d."cFilename") ORDER BY d."cTab" NULLS LAST, d."cFilename", d."nBundledetailid"), '[]'::jsonb)
    INTO vFiles
    FROM "BundleDetail" d
   WHERE d."nSectionid" = vSection AND d."cStatus" = 'C' AND upper(COALESCE(d."cPath", '')) LIKE '%.PDF'
     AND CASE WHEN vFile IS NOT NULL THEN d."nBundledetailid" = vFile
              ELSE COALESCE(d."cIsindex", false) = false
                   AND (vFolder IS NULL OR d."nBundleid" IN (SELECT t."nBundleid" FROM tree t)) END;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', d."nBundledetailid", 'tab', NULLIF(trim(d."cTab"), ''),
                                               'exhibit', NULLIF(trim(d."cExhibitno"), ''))), '[]'::jsonb)
    INTO vRefs
    FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
   WHERE s."nCaseid" = vCase AND d."cStatus" = 'C'
     AND (NULLIF(trim(d."cTab"), '') IS NOT NULL OR NULLIF(trim(d."cExhibitno"), '') IS NOT NULL);

  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vScope AS "cScope", vFiles AS "jFiles", vRefs AS "jRefs";
  RETURN ref;
END;
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_autolink_save: {nCaseid, nBundledetailid, nMasterid?, jLinks [{page, x0, y0, x1, y1, target, kind T|E,
--                    toPage?, toPage2?, toLine?, toLine2?}]}  -> msg 1, nAdded, nRemoved, nDropped   or msg -1.
-- A link is stored only when its page >= 1, its box is not reversed, its kind is T or E and its target is a file of the
-- same case; others are dropped and counted. A value that cannot be read refuses the whole call and changes nothing.
-- ---------------------------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.et_autolink_save(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vCase uuid; vFile uuid; vUser uuid; vLinks json; vCount int; vRows jsonb;
  vT uuid; vE uuid; vNeedT boolean; vNeedE boolean; vRemoved int := 0; vAdded int := 0;
BEGIN
  BEGIN
    vCase  := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vFile  := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
    vUser  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    -- The hyperlink app's database layer (QueryBuilder) sends every j... field as JSON TEXT; a list given as JSON is
    -- read as it is. Text that is not JSON fails here and the call is refused.
    vLinks := CASE WHEN json_typeof(parameter -> 'jLinks') = 'string' THEN (parameter ->> 'jLinks')::json
                   ELSE parameter -> 'jLinks' END;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  IF vCase IS NULL OR vFile IS NULL OR vLinks IS NULL OR json_typeof(vLinks) <> 'array' THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  vCount := json_array_length(vLinks);
  IF vCount > 50000 THEN
    OPEN ref FOR SELECT -1 AS msg, 'Too many links in one file.' AS value;
    RETURN ref;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
                  WHERE d."nBundledetailid" = vFile AND s."nCaseid" = vCase) THEN
    OPEN ref FOR SELECT -1 AS msg, 'The file is not in this case.' AS value;
    RETURN ref;
  END IF;

  -- Read every link once; a value that cannot be read refuses the whole call (nothing has been changed yet).
  BEGIN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
             'pg', (l ->> 'page')::int, 'x0', (l ->> 'x0')::numeric, 'y0', (l ->> 'y0')::numeric,
             'x1', (l ->> 'x1')::numeric, 'y1', (l ->> 'y1')::numeric, 'tgt', (l ->> 'target')::uuid, 'kind', l ->> 'kind',
             'top', NULLIF(l ->> 'toPage', '')::int, 'top2', NULLIF(l ->> 'toPage2', '')::int,
             'tol', NULLIF(l ->> 'toLine', '')::int, 'tol2', NULLIF(l ->> 'toLine2', '')::int)), '[]'::jsonb)
      INTO vRows
      FROM json_array_elements(vLinks) l;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The links are not valid.' AS value;
    RETURN ref;
  END;
  -- Keep only what can be stored: a page, a box that is not reversed, kind T or E, a target file of the same case.
  SELECT COALESCE(jsonb_agg(to_jsonb(r)), '[]'::jsonb) INTO vRows
    FROM jsonb_to_recordset(vRows) AS r(pg int, x0 numeric, y0 numeric, x1 numeric, y1 numeric, tgt uuid, kind text,
                                        top int, top2 int, tol int, tol2 int)
   WHERE r.pg >= 1 AND r.x1 >= r.x0 AND r.y1 >= r.y0 AND r.kind IN ('T','E')
     AND EXISTS (SELECT 1 FROM "BundleDetail" t JOIN "SectionMaster" ts ON ts."nSectionid" = t."nSectionid"
                  WHERE t."nBundledetailid" = r.tgt AND ts."nCaseid" = vCase);

  vNeedT := EXISTS (SELECT 1 FROM jsonb_array_elements(vRows) e WHERE e ->> 'kind' = 'T');
  vNeedE := EXISTS (SELECT 1 FROM jsonb_array_elements(vRows) e WHERE e ->> 'kind' = 'E');
  SELECT h."nHLid" INTO vT FROM "HyperLink" h WHERE h."nBundledetailid" = vFile AND h."cType" = 'T' ORDER BY h."dCreateDt", h."nHLid" LIMIT 1 FOR UPDATE;
  SELECT h."nHLid" INTO vE FROM "HyperLink" h WHERE h."nBundledetailid" = vFile AND h."cType" = 'E' ORDER BY h."dCreateDt", h."nHLid" LIMIT 1 FOR UPDATE;
  IF vT IS NULL AND vNeedT THEN
    INSERT INTO "HyperLink" ("nBundledetailid", "nUserid", "cStatus", "cType") VALUES (vFile, vUser, 'C', 'T') RETURNING "nHLid" INTO vT;
  END IF;
  IF vE IS NULL AND vNeedE THEN
    INSERT INTO "HyperLink" ("nBundledetailid", "nUserid", "cStatus", "cType") VALUES (vFile, vUser, 'C', 'E') RETURNING "nHLid" INTO vE;
  END IF;
  UPDATE "HyperLink" SET "cStatus" = 'C', "dUpdateDt" = now(), "nUpdateid" = vUser WHERE "nHLid" IN (vT, vE);

  -- Replace: the file's earlier AUTO links only (rows under any of its HyperLink T/E rows).
  DELETE FROM "Annotations" a USING "HyperLink" h
   WHERE a."nHLid" = h."nHLid" AND h."nBundledetailid" = vFile AND h."cType" IN ('T','E');
  GET DIAGNOSTICS vRemoved = ROW_COUNT;

  INSERT INTO "Annotations" ("uuid", "type", "rects", "lines", "page", "dCreateDt", "nHLid", "isHyperlink")
  SELECT gen_random_uuid()::text, 'strikeout',
         jsonb_build_array(jsonb_build_object(
           'x', r.x0, 'y', r.y1, 'width', r.x1 - r.x0, 'height', r.y1 - r.y0,
           'redirectpage', COALESCE(r.top, 1), 'redirectpage2', COALESCE(r.top2, 0),
           'redirectline', r.tol, 'redirectline2', r.tol2, 'bundledetailid', r.tgt)),
         '[]'::jsonb, r.pg, now(), CASE WHEN r.kind = 'E' THEN vE ELSE vT END, true
    FROM jsonb_to_recordset(vRows) AS r(pg int, x0 numeric, y0 numeric, x1 numeric, y1 numeric, tgt uuid, kind text,
                                        top int, top2 int, tol int, tol2 int);
  GET DIAGNOSTICS vAdded = ROW_COUNT;

  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vAdded AS "nAdded", vRemoved AS "nRemoved", vCount - vAdded AS "nDropped";
  RETURN ref;
END;
$function$;

COMMIT;
