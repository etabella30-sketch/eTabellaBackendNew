-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-15 17:43:54 IST, owner's yes ("Yes, apply C"), one
-- transaction, exit 0 (file md5 before this line: 8be4a90d). Before: et_autolink_save 51fa13f3 (backup = the rollback,
-- byte for byte). After: et_autolink_save 186e3e91, et_autolink_scope c7ec1191 and the 8 et_hyperlink_* unchanged;
-- Annotations 165,791 / auto links 154,481 and HyperLink 76,337 rows unchanged; no hyperlink run open.
--
-- Auto hyperlink v2.1, migration C (owner 2026-12-15): link by tab references, exhibit numbers, or both.
--
-- CHANGED procedure (one; called only by the hyperlink app):
--   et_autolink_save  takes an optional "cKinds": 'T' (tab references), 'E' (exhibit numbers) or 'TE' (both).
--                     A run now replaces only the KIND of auto links it makes: a tab run keeps the file's exhibit
--                     links, an exhibit run keeps its tab links, 'TE' replaces both. Links of a kind the run did not
--                     choose are dropped (counted in nDropped). Without "cKinds" it works exactly as today ('TE'), so
--                     the hyperlink app already running keeps working unchanged. Any other value refuses the call.
--                     The result also says which kinds were replaced (cKinds 'T', 'E' or 'TE').
--   Marks, Doc Links people made and other files' links are never touched (unchanged). et_autolink_scope unchanged.
-- Nothing in this script itself deletes or changes a row.
--
-- Refuses to run on any database but etabella_tech_uuid (and the test databases), and unless et_autolink_save is
-- still migration B's version (md5(prosrc) 51fa13f3) or already this one (re-run). ROLLBACK:
-- dev_etabella_tech_uuid_2026-12-15_autolink_kinds_rollback.sql (puts back migration B's version; no row is touched).
-- Test (throwaway database only): dev_etabella_tech_uuid_2026-12-15_autolink_kinds_test.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

DO $check$
DECLARE v text;
BEGIN
  SELECT string_agg(left(md5(p.prosrc), 8), ',') INTO v FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'et_autolink_save';
  IF v IS NULL OR v NOT IN ('51fa13f3', '186e3e91') THEN
    RAISE EXCEPTION 'et_autolink_save is not migration B''s version (found %); nothing was changed.', COALESCE(v, 'none');
  END IF;
END
$check$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_autolink_save: {nCaseid, nBundledetailid, nMasterid?, cKinds? 'T'|'E'|'TE', jLinks [{page, x0, y0, x1, y1, target,
--                    kind T|E, toPage?, toPage2?, toLine?, toLine2?}]}  -> msg 1, nAdded, nRemoved, nDropped, cKinds
--                    or msg -1.
-- A link is stored only when its page >= 1, its box is not reversed, its kind is one the run chose and its target is a
-- file of the same case; others are dropped and counted. A value that cannot be read refuses the whole call and
-- changes nothing.
-- ---------------------------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.et_autolink_save(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vCase uuid; vFile uuid; vUser uuid; vLinks json; vCount int; vRows jsonb; vK text; vKinds text[];
  vT uuid; vE uuid; vNeedT boolean; vNeedE boolean; vRemoved int := 0; vAdded int := 0;
BEGIN
  BEGIN
    vCase  := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vFile  := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
    vUser  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    -- v2.1: which kinds this run links (and so replaces). Absent = both, as before.
    vK     := upper(COALESCE(NULLIF(btrim(parameter ->> 'cKinds'), ''), 'TE'));
    -- The hyperlink app's database layer (QueryBuilder) sends every j... field as JSON TEXT; a list given as JSON is
    -- read as it is. Text that is not JSON fails here and the call is refused.
    vLinks := CASE WHEN json_typeof(parameter -> 'jLinks') = 'string' THEN (parameter ->> 'jLinks')::json
                   ELSE parameter -> 'jLinks' END;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vKinds := CASE vK WHEN 'T' THEN ARRAY['T'] WHEN 'E' THEN ARRAY['E'] WHEN 'TE' THEN ARRAY['T','E']
                    WHEN 'ET' THEN ARRAY['T','E'] END;
  IF vCase IS NULL OR vFile IS NULL OR vKinds IS NULL OR vLinks IS NULL OR json_typeof(vLinks) <> 'array' THEN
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
  -- Keep only what can be stored: a page, a box that is not reversed, a kind the run chose, a target file of the case.
  SELECT COALESCE(jsonb_agg(to_jsonb(r)), '[]'::jsonb) INTO vRows
    FROM jsonb_to_recordset(vRows) AS r(pg int, x0 numeric, y0 numeric, x1 numeric, y1 numeric, tgt uuid, kind text,
                                        top int, top2 int, tol int, tol2 int)
   WHERE r.pg >= 1 AND r.x1 >= r.x0 AND r.y1 >= r.y0 AND r.kind = ANY (vKinds)
     AND EXISTS (SELECT 1 FROM "BundleDetail" t JOIN "SectionMaster" ts ON ts."nSectionid" = t."nSectionid"
                  WHERE t."nBundledetailid" = r.tgt AND ts."nCaseid" = vCase);

  -- Only the HyperLink rows of the kinds this run links are read, created or marked updated.
  IF 'T' = ANY (vKinds) THEN
    vNeedT := EXISTS (SELECT 1 FROM jsonb_array_elements(vRows) e WHERE e ->> 'kind' = 'T');
    SELECT h."nHLid" INTO vT FROM "HyperLink" h WHERE h."nBundledetailid" = vFile AND h."cType" = 'T' ORDER BY h."dCreateDt", h."nHLid" LIMIT 1 FOR UPDATE;
    IF vT IS NULL AND vNeedT THEN
      INSERT INTO "HyperLink" ("nBundledetailid", "nUserid", "cStatus", "cType") VALUES (vFile, vUser, 'C', 'T') RETURNING "nHLid" INTO vT;
    END IF;
  END IF;
  IF 'E' = ANY (vKinds) THEN
    vNeedE := EXISTS (SELECT 1 FROM jsonb_array_elements(vRows) e WHERE e ->> 'kind' = 'E');
    SELECT h."nHLid" INTO vE FROM "HyperLink" h WHERE h."nBundledetailid" = vFile AND h."cType" = 'E' ORDER BY h."dCreateDt", h."nHLid" LIMIT 1 FOR UPDATE;
    IF vE IS NULL AND vNeedE THEN
      INSERT INTO "HyperLink" ("nBundledetailid", "nUserid", "cStatus", "cType") VALUES (vFile, vUser, 'C', 'E') RETURNING "nHLid" INTO vE;
    END IF;
  END IF;
  UPDATE "HyperLink" SET "cStatus" = 'C', "dUpdateDt" = now(), "nUpdateid" = vUser WHERE "nHLid" IN (vT, vE);

  -- Replace: the file's earlier AUTO links of the run's kinds only (rows under its HyperLink rows of those kinds).
  DELETE FROM "Annotations" a USING "HyperLink" h
   WHERE a."nHLid" = h."nHLid" AND h."nBundledetailid" = vFile AND h."cType" = ANY (vKinds);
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

  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vAdded AS "nAdded", vRemoved AS "nRemoved", vCount - vAdded AS "nDropped",
                      array_to_string(vKinds, '') AS "cKinds";
  RETURN ref;
END;
$function$;

COMMIT;
