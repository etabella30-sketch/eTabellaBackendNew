-- Rollback of dev_etabella_tech_uuid_2026-12-15_autolink_kinds.sql (migration C; needs the owner's yes, like the migration).
-- Puts back migration B's et_autolink_save (md5(prosrc) 51fa13f3), byte for byte. No row of any table is touched:
-- links stored by runs stay as they are. The hyperlink app sending cKinds then gets migration B's behaviour (both kinds
-- replaced on every run), so roll back the hyperlink app first.
DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;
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
