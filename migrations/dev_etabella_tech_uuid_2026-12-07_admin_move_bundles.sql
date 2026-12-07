-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: move files and folders to another folder of the same case, 2026-12-07.
-- Called by coreapi POST bundles-creations/movefiles (BundleCreationService.moveFiles). Replaces nothing: the legacy
-- et_cut_bundles (no access check, sub-folders keep the old section) stays for the V2 screens.
--
-- Parameter: {nMasterid, nCaseid, jFolders: [folder ids], jFiles: [document ids], nToSectionid, nToBundleid (null =
-- top of the section)}. Arrays may come as JSON text (coreapi) or as JSON arrays.
--
-- What the function does, all in the caller's one transaction (any refusal changes nothing):
--   * Caller must be a super admin ("UserMaster"."isAdmin") or hold the Case Admin role, active, in this case.
--   * The destination section belongs to the case; the destination folder (if any) belongs to that section.
--   * 1..500 picked items, none twice; every picked folder and every picked live document ("cStatus" = 'C') is in
--     this case.
--   * A folder cannot go into itself or into one of its own sub-folders.
--   * Nothing may end up next to a folder / live document of the same name (trimmed, any letter case): refused, and
--     the names are listed. Items already in the destination are left as they are.
--   * Picked folders move with everything inside them: every sub-folder and every document of the moved trees gets
--     the destination section (the legacy function left them in the old section).
--   * Access is never widened: users denied the folder an item leaves ("BMPermission") or the destination folder stay
--     denied, as rows in "BDPermission" (moved documents) / "BMPermission" (moved folders and their sub-folders).
--   * Returns each moved item with the place it came from, so the page can offer Undo (a move back, never a delete).
--
-- Changes: CREATE of one NEW function, public.et_admin_move_bundles(json, refcursor). No table, column, index,
-- trigger or grant is touched, and nothing is written when it is created. It only writes when called.
-- ROLLBACK: DROP FUNCTION public.et_admin_move_bundles(json, refcursor);  (new function; nothing else to undo.)
-- Test: dev_etabella_tech_uuid_2026-12-07_admin_move_copy_bundles_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_move_bundles(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  maxItems constant int := 500;
  nMasterid uuid; nCaseid uuid; nToSectionid uuid; nToBundleid uuid;
  jFolders jsonb; jFiles jsonb;
  folderIds uuid[] := '{}'; fileIds uuid[] := '{}';
  topFolders uuid[]; topFiles uuid[]; treeFolders uuid[];
  nItems int; nBad int; cClash text; cRefusal text;
  jMoved jsonb; nFolders int := 0; nFiles int := 0; nUnchanged int := 0;
BEGIN
  BEGIN
    nMasterid    := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid      := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nToSectionid := NULLIF(parameter ->> 'nToSectionid', '')::uuid;
    nToBundleid  := NULLIF(parameter ->> 'nToBundleid', '')::uuid;
    jFolders := CASE WHEN json_typeof(parameter -> 'jFolders') = 'string' THEN (parameter ->> 'jFolders')::jsonb
                     ELSE COALESCE((parameter -> 'jFolders')::jsonb, '[]') END;
    jFiles   := CASE WHEN json_typeof(parameter -> 'jFiles') = 'string' THEN (parameter ->> 'jFiles')::jsonb
                     ELSE COALESCE((parameter -> 'jFiles')::jsonb, '[]') END;
    IF jsonb_typeof(jFolders) <> 'array' OR jsonb_typeof(jFiles) <> 'array' THEN RAISE EXCEPTION 'shape'; END IF;
    SELECT COALESCE(array_agg(v::uuid), '{}') INTO folderIds FROM jsonb_array_elements_text(jFolders) v;
    SELECT COALESCE(array_agg(v::uuid), '{}') INTO fileIds FROM jsonb_array_elements_text(jFiles) v;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;

  IF cRefusal IS NULL AND (nMasterid IS NULL OR nCaseid IS NULL OR nToSectionid IS NULL) THEN
    cRefusal := 'The case, the destination or the user is missing.';
  END IF;

  IF cRefusal IS NULL AND NOT (
       EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true)
    OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = nMasterid
                 AND tr."nRoleid" = caseAdminRole AND tr."cStatus" = 'A')) THEN
    cRefusal := 'Case Admin rights required.';
  END IF;

  IF cRefusal IS NULL AND NOT EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = nToSectionid AND s."nCaseid" = nCaseid) THEN
    cRefusal := 'The destination is not in this case.';
  END IF;

  IF cRefusal IS NULL AND nToBundleid IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM "BundleMaster" b WHERE b."nBundleid" = nToBundleid AND b."nSectionid" = nToSectionid) THEN
    cRefusal := 'The destination folder is not in this case.';
  END IF;

  IF cRefusal IS NULL THEN
    nItems := cardinality(folderIds) + cardinality(fileIds);
    IF nItems < 1 OR nItems > maxItems THEN
      cRefusal := format('Pick between 1 and %s files or folders at a time.', maxItems);
    ELSIF (SELECT count(DISTINCT i) FROM unnest(folderIds) i) <> cardinality(folderIds)
       OR (SELECT count(DISTINCT i) FROM unnest(fileIds) i) <> cardinality(fileIds) THEN
      cRefusal := 'The same file or folder is listed more than once.';
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    PERFORM 1 FROM "BundleMaster" b WHERE b."nBundleid" = ANY (folderIds) FOR UPDATE;
    PERFORM 1 FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (fileIds) FOR UPDATE;
    SELECT count(*) INTO nBad FROM unnest(folderIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
                        WHERE b."nBundleid" = u.i AND s."nCaseid" = nCaseid);
    nBad := nBad + (SELECT count(*) FROM unnest(fileIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
                        WHERE d."nBundledetailid" = u.i AND d."cStatus" = 'C' AND s."nCaseid" = nCaseid));
    IF nBad > 0 THEN
      cRefusal := format('%s file(s) or folder(s) are not in this case. Nothing was moved.', nBad);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- every folder of the picked trees (the picked ones included)
    WITH RECURSIVE t(id) AS (
      SELECT unnest(folderIds)
      UNION
      SELECT b."nBundleid" FROM "BundleMaster" b JOIN t ON b."nParentBundleid" = t.id
    ) SELECT COALESCE(array_agg(id), '{}') INTO treeFolders FROM t;

    IF nToBundleid = ANY (treeFolders) THEN
      cRefusal := 'A folder cannot be moved into itself or into one of its own folders.';
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- picked items already inside another picked folder move with it
    SELECT COALESCE(array_agg(i), '{}') INTO topFolders FROM unnest(folderIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b WHERE b."nBundleid" = i AND b."nParentBundleid" = ANY (treeFolders));
    SELECT COALESCE(array_agg(i), '{}') INTO topFiles FROM unnest(fileIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d WHERE d."nBundledetailid" = i AND d."nBundleid" = ANY (treeFolders));

    -- already there: left as they are
    SELECT count(*) INTO nUnchanged FROM "BundleMaster" b
     WHERE b."nBundleid" = ANY (topFolders) AND b."nSectionid" = nToSectionid AND b."nParentBundleid" IS NOT DISTINCT FROM nToBundleid;
    nUnchanged := nUnchanged + (SELECT count(*) FROM "BundleDetail" d
     WHERE d."nBundledetailid" = ANY (topFiles) AND d."nSectionid" = nToSectionid AND d."nBundleid" IS NOT DISTINCT FROM nToBundleid);
    SELECT COALESCE(array_agg(b."nBundleid"), '{}') INTO topFolders FROM "BundleMaster" b
     WHERE b."nBundleid" = ANY (topFolders) AND NOT (b."nSectionid" = nToSectionid AND b."nParentBundleid" IS NOT DISTINCT FROM nToBundleid);
    SELECT COALESCE(array_agg(d."nBundledetailid"), '{}') INTO topFiles FROM "BundleDetail" d
     WHERE d."nBundledetailid" = ANY (topFiles) AND NOT (d."nSectionid" = nToSectionid AND d."nBundleid" IS NOT DISTINCT FROM nToBundleid);

    IF cardinality(topFolders) + cardinality(topFiles) = 0 THEN
      cRefusal := 'They are already in that folder.';
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- same names: against what is already in the destination, and among the moved items themselves
    WITH incoming AS (
      SELECT 'F' k, lower(btrim(b."cBundlename")) n, b."cBundlename" shown FROM "BundleMaster" b WHERE b."nBundleid" = ANY (topFolders)
      UNION ALL
      SELECT 'D', lower(btrim(d."cFilename")), d."cFilename" FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (topFiles)
    ), present AS (
      SELECT 'F' k, lower(btrim(b."cBundlename")) n FROM "BundleMaster" b
       WHERE b."nSectionid" = nToSectionid AND b."nParentBundleid" IS NOT DISTINCT FROM nToBundleid AND NOT b."nBundleid" = ANY (topFolders)
      UNION ALL
      SELECT 'D', lower(btrim(d."cFilename")) FROM "BundleDetail" d
       WHERE d."nSectionid" = nToSectionid AND d."nBundleid" IS NOT DISTINCT FROM nToBundleid AND d."cStatus" = 'C'
         AND NOT d."nBundledetailid" = ANY (topFiles)
    ), clash AS (
      SELECT DISTINCT i.shown FROM incoming i
       WHERE EXISTS (SELECT 1 FROM present p WHERE p.k = i.k AND p.n = i.n)
          OR (SELECT count(*) FROM incoming j WHERE j.k = i.k AND j.n = i.n) > 1
    )
    SELECT string_agg(shown, ', ' ORDER BY shown) INTO cClash FROM (SELECT shown FROM clash ORDER BY shown LIMIT 10) c;
    IF cClash IS NOT NULL THEN
      cRefusal := 'The destination already has something of the same name: ' || cClash || '. Rename it first.';
    END IF;
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  -- where each moved item came from (for Undo)
  SELECT COALESCE(jsonb_agg(x), '[]') INTO jMoved FROM (
    SELECT 'folder' AS "cKind", b."nBundleid" AS id, b."nSectionid" AS "nFromSectionid", b."nParentBundleid" AS "nFromBundleid"
      FROM "BundleMaster" b WHERE b."nBundleid" = ANY (topFolders)
    UNION ALL
    SELECT 'file', d."nBundledetailid", d."nSectionid", d."nBundleid"
      FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (topFiles)
  ) x;

  -- never widen access: denials of the folder left behind and of the destination folder follow the items
  INSERT INTO "BDPermission" ("nUserid", "nBundledetailid", "nTRid")
  SELECT DISTINCT ON (p."nUserid", d."nBundledetailid") p."nUserid", d."nBundledetailid", p."nTRid"
    FROM "BundleDetail" d
    JOIN "BMPermission" p ON p."nBundleid" = d."nBundleid" OR p."nBundleid" = nToBundleid
   WHERE d."nBundledetailid" = ANY (topFiles)
     AND NOT EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = p."nUserid" AND x."nBundledetailid" = d."nBundledetailid");

  WITH RECURSIVE tree(root, id) AS (
    SELECT t, t FROM unnest(topFolders) t
    UNION
    SELECT tree.root, b."nBundleid" FROM "BundleMaster" b JOIN tree ON b."nParentBundleid" = tree.id
  ), deny AS (
    -- before the move: "top"."nParentBundleid" is still the folder the tree leaves
    SELECT DISTINCT ON (p."nUserid", tree.id) p."nUserid", tree.id, p."nTRid"
      FROM tree
      JOIN "BundleMaster" top ON top."nBundleid" = tree.root
      JOIN "BMPermission" p ON p."nBundleid" = top."nParentBundleid" OR p."nBundleid" = nToBundleid
  )
  INSERT INTO "BMPermission" ("nUserid", "nBundleid", "nTRid")
  SELECT d."nUserid", d.id, d."nTRid" FROM deny d
   WHERE NOT EXISTS (SELECT 1 FROM "BMPermission" x WHERE x."nUserid" = d."nUserid" AND x."nBundleid" = d.id);

  -- the moves
  WITH RECURSIVE moved(id) AS (
    SELECT unnest(topFolders)
    UNION
    SELECT b."nBundleid" FROM "BundleMaster" b JOIN moved m ON b."nParentBundleid" = m.id
  ), upd AS (
    UPDATE "BundleMaster" b SET "nSectionid" = nToSectionid,
           "nParentBundleid" = CASE WHEN b."nBundleid" = ANY (topFolders) THEN nToBundleid ELSE b."nParentBundleid" END,
           "dUpdateDt" = now(), "nUpdateId" = nMasterid
      FROM moved m WHERE b."nBundleid" = m.id
    RETURNING b."nBundleid"
  )
  SELECT count(*) INTO nFolders FROM upd;

  UPDATE "BundleDetail" d SET "nSectionid" = nToSectionid, "dUpdateDt" = now(), "nUpdateId" = nMasterid
   WHERE d."nBundleid" IN (WITH RECURSIVE moved(id) AS (
            SELECT unnest(topFolders)
            UNION
            SELECT b."nBundleid" FROM "BundleMaster" b JOIN moved m ON b."nParentBundleid" = m.id
          ) SELECT id FROM moved)
     AND d."nSectionid" IS DISTINCT FROM nToSectionid;

  UPDATE "BundleDetail" d SET "nBundleid" = nToBundleid, "nSectionid" = nToSectionid, "dUpdateDt" = now(), "nUpdateId" = nMasterid
   WHERE d."nBundledetailid" = ANY (topFiles);
  nFiles := cardinality(topFiles);

  OPEN ref FOR
  SELECT 1 AS msg, 'Moved' AS value, cardinality(topFolders) AS "nFolders", nFiles AS "nFiles",
         nUnchanged AS "nUnchanged", jMoved AS "jMoved";
  RETURN ref;
END;
$function$;

COMMIT;
