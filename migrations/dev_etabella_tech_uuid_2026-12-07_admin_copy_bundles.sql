-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: copy files and folders into another folder of the same case, 2026-12-07.
-- Called by coreapi POST bundles-creations/copyfiles (BundleCreationService.copyFiles), which then queues the copy of
-- each stored file on the existing "copy-files" queue (the same worker the legacy copy uses). Replaces nothing: the
-- legacy et_copy_bundles (no access check) stays for the V2 screens.
--
-- Parameter: {nMasterid, nCaseid, jFolders: [folder ids], jFiles: [document ids], nToSectionid, nToBundleid (null =
-- top of the section)}. Arrays may come as JSON text (coreapi) or as JSON arrays.
--
-- What the function does, all in the caller's one transaction (any refusal changes nothing):
--   * Same access and place checks as et_admin_move_bundles: super admin or active Case Admin of the case; the
--     destination and every picked item in this case; 1..500 picked items, none twice; not into itself.
--   * Picked folders are copied with every sub-folder and every live document ("cStatus" = 'C') inside them; at most
--     2000 documents and 500 folders per copy.
--   * Nothing may end up next to a folder / live document of the same name (trimmed, any letter case): refused, and
--     the names are listed. Copying into the same folder is therefore refused too (no "name (copy)").
--   * A copied document gets a new id and a new storage path next to the original (dc_x.pdf -> dc_x_<new id>.pdf);
--     the stored file itself is copied afterwards by the queue. Name, date, description, author, pages, size, type and
--     the page settings ("BDAttributes") are copied; the tab reference and exhibit number are NOT (they identify one
--     document). Each copy is listed in "CopyFileLog" like the legacy copy.
--   * Access is never widened: a copy keeps every user denial of its original ("BDPermission"), of the original's
--     folder and of the destination folder ("BMPermission"); copied folders keep those of their originals.
--
-- Changes: CREATE of one NEW function, public.et_admin_copy_bundles(json, refcursor). No table, column, index,
-- trigger or grant is touched, and nothing is written when it is created. It only writes when called.
-- ROLLBACK: DROP FUNCTION public.et_admin_copy_bundles(json, refcursor);  (new function; nothing else to undo.
--           Copies made stay; they are removed with the normal Delete.)
-- Test: dev_etabella_tech_uuid_2026-12-07_admin_move_copy_bundles_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_copy_bundles(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  maxItems constant int := 500;
  maxFiles constant int := 2000;
  maxFolders constant int := 500;
  nMasterid uuid; nCaseid uuid; nToSectionid uuid; nToBundleid uuid;
  jFolders jsonb; jFiles jsonb;
  folderIds uuid[] := '{}'; fileIds uuid[] := '{}';
  topFolders uuid[]; topFiles uuid[];
  fOld uuid[] := '{}'; fNew uuid[] := '{}';
  dOld uuid[] := '{}'; dNew uuid[] := '{}'; dBundle uuid[] := '{}';
  nItems int; nBad int; cClash text; cRefusal text; nBatch int; jCopyFiles jsonb;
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
    SELECT count(*) INTO nBad FROM unnest(folderIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
                        WHERE b."nBundleid" = u.i AND s."nCaseid" = nCaseid);
    nBad := nBad + (SELECT count(*) FROM unnest(fileIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
                        WHERE d."nBundledetailid" = u.i AND d."cStatus" = 'C' AND s."nCaseid" = nCaseid));
    IF nBad > 0 THEN
      cRefusal := format('%s file(s) or folder(s) are not in this case. Nothing was copied.', nBad);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- every folder of the picked trees, with the new id each copy will get (parents before children)
    WITH RECURSIVE t(id, depth) AS (
      SELECT unnest(folderIds), 0
      UNION
      SELECT b."nBundleid", t.depth + 1 FROM "BundleMaster" b JOIN t ON b."nParentBundleid" = t.id WHERE t.depth < 100
    ), one AS (SELECT id, min(depth) depth FROM t GROUP BY id)
    SELECT COALESCE(array_agg(id ORDER BY depth, id), '{}'), COALESCE(array_agg(gen_random_uuid() ORDER BY depth, id), '{}')
      INTO fOld, fNew FROM one;

    IF nToBundleid = ANY (fOld) THEN
      cRefusal := 'A folder cannot be copied into itself or into one of its own folders.';
    ELSIF cardinality(fOld) > maxFolders THEN
      cRefusal := format('That is more than %s folders. Copy fewer at a time.', maxFolders);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    SELECT COALESCE(array_agg(i), '{}') INTO topFolders FROM unnest(folderIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b WHERE b."nBundleid" = i AND b."nParentBundleid" = ANY (fOld));
    SELECT COALESCE(array_agg(i), '{}') INTO topFiles FROM unnest(fileIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d WHERE d."nBundledetailid" = i AND d."nBundleid" = ANY (fOld));

    -- the documents to copy: picked ones (into the destination) and the live ones inside the copied folders
    SELECT COALESCE(array_agg(x.id ORDER BY x.id), '{}'), COALESCE(array_agg(gen_random_uuid() ORDER BY x.id), '{}'),
           COALESCE(array_agg(x.dest ORDER BY x.id), '{}')
      INTO dOld, dNew, dBundle
      FROM (
        SELECT d."nBundledetailid" id, nToBundleid dest FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (topFiles)
        UNION
        SELECT d."nBundledetailid", m.n FROM "BundleDetail" d JOIN unnest(fOld, fNew) m(o, n) ON m.o = d."nBundleid"
         WHERE d."cStatus" = 'C'
      ) x;

    IF cardinality(dOld) > maxFiles THEN
      cRefusal := format('That is %s files, more than %s. Copy fewer at a time.', cardinality(dOld), maxFiles);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    WITH incoming AS (
      SELECT 'F' k, lower(btrim(b."cBundlename")) n, b."cBundlename" shown FROM "BundleMaster" b WHERE b."nBundleid" = ANY (topFolders)
      UNION ALL
      SELECT 'D', lower(btrim(d."cFilename")), d."cFilename" FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (topFiles)
    ), present AS (
      SELECT 'F' k, lower(btrim(b."cBundlename")) n FROM "BundleMaster" b
       WHERE b."nSectionid" = nToSectionid AND b."nParentBundleid" IS NOT DISTINCT FROM nToBundleid
      UNION ALL
      SELECT 'D', lower(btrim(d."cFilename")) FROM "BundleDetail" d
       WHERE d."nSectionid" = nToSectionid AND d."nBundleid" IS NOT DISTINCT FROM nToBundleid AND d."cStatus" = 'C'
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

  -- folders
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid", "cBundletag", "dCreateDt", "nCreateId")
  SELECT m.n, nToSectionid, b."cBundlename",
         CASE WHEN b."nBundleid" = ANY (topFolders) THEN nToBundleid
              ELSE (SELECT p.n FROM unnest(fOld, fNew) p(o, n) WHERE p.o = b."nParentBundleid") END,
         b."cBundletag", now(), nMasterid
    FROM unnest(fOld, fNew) WITH ORDINALITY m(o, n, ord) JOIN "BundleMaster" b ON b."nBundleid" = m.o
   ORDER BY m.ord;

  INSERT INTO "BMPermission" ("nUserid", "nBundleid", "nTRid")
  SELECT DISTINCT ON (p."nUserid", m.n) p."nUserid", m.n, p."nTRid"
    FROM unnest(fOld, fNew) m(o, n)
    JOIN "BundleMaster" b ON b."nBundleid" = m.o
    JOIN "BMPermission" p ON p."nBundleid" = m.o OR p."nBundleid" = nToBundleid
                          OR (b."nBundleid" = ANY (topFolders) AND p."nBundleid" = b."nParentBundleid");

  -- documents
  INSERT INTO "BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "dCreateDt", "nCreateId",
                              "cStatus", "cIsindex", "cPage", "cFilesize", "cFiletype", "dIntrestDt", "cDesc", "cAuthor")
  SELECT m.n, m.b, nToSectionid, d."cFilename",
         regexp_replace(d."cPath", '(\.[^./]*)?$', '_' || m.n::text || '\1'),
         now(), nMasterid, 'C', d."cIsindex", d."cPage", d."cFilesize", d."cFiletype", d."dIntrestDt", d."cDesc", d."cAuthor"
    FROM unnest(dOld, dNew, dBundle) m(o, n, b) JOIN "BundleDetail" d ON d."nBundledetailid" = m.o;

  INSERT INTO "BDAttributes" ("nBundledetailid", "cPageposition", "nStartfrom", "jPagination", "cDescription",
                              "cIsPaginate", pagerotation, "nRotate", "bIsconvert", "nEStatus")
  SELECT DISTINCT ON (m.n) m.n, a."cPageposition", a."nStartfrom", a."jPagination", a."cDescription",
         a."cIsPaginate", a.pagerotation, a."nRotate", a."bIsconvert", a."nEStatus"
    FROM unnest(dOld, dNew) m(o, n) JOIN "BDAttributes" a ON a."nBundledetailid" = m.o
   ORDER BY m.n, a."nBDAid";

  INSERT INTO "BDPermission" ("nUserid", "nBundledetailid", "nTRid")
  SELECT DISTINCT ON (x.u, x.n) x.u, x.n, x.tr FROM (
    SELECT p."nUserid" u, m.n, p."nTRid" tr FROM unnest(dOld, dNew) m(o, n) JOIN "BDPermission" p ON p."nBundledetailid" = m.o
    UNION ALL
    SELECT p."nUserid", m.n, p."nTRid" FROM unnest(dOld, dNew) m(o, n)
      JOIN "BundleDetail" d ON d."nBundledetailid" = m.o
      JOIN "BMPermission" p ON p."nBundleid" = d."nBundleid" OR p."nBundleid" = nToBundleid
  ) x;

  SELECT COALESCE(max("nBatchid"), 0) + 1 INTO nBatch FROM "CopyFileLog";
  INSERT INTO "CopyFileLog" ("nBundleid", "nBDid", "nBDnewid", "cPath", "cNewPath", "dCreateDt", "nBatchid")
  SELECT m.b, m.o, m.n, d."cPath", nd."cPath", now(), nBatch
    FROM unnest(dOld, dNew, dBundle) m(o, n, b)
    JOIN "BundleDetail" d ON d."nBundledetailid" = m.o
    JOIN "BundleDetail" nd ON nd."nBundledetailid" = m.n;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', c."nBDnewid", 'cPath', c."cPath", 'cToPath', c."cNewPath",
                                               'version', (SELECT a."cFVer" FROM "BDAttributes" a WHERE a."nBundledetailid" = c."nBDid" LIMIT 1))), '[]')
    INTO jCopyFiles FROM "CopyFileLog" c WHERE c."nBatchid" = nBatch;

  OPEN ref FOR
  SELECT 1 AS msg, 'Copied' AS value, cardinality(fNew) AS "nFolders", cardinality(dNew) AS "nFiles",
         fNew AS "newBids", dNew AS "newBDids", jCopyFiles AS "jCopyFiles";
  RETURN ref;
END;
$function$;

COMMIT;
