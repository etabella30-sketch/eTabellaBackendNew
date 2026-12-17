-- =====================================================================================================================
-- NOT APPLIED on etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: delete files, folders and sections, 2026-12-16. Plan: FE
-- docs/superpowers/plans/2026-12-16-admin-delete.md. Owner "Yes, as recommended": D-1 (a) the rows are archived and
-- the stored files kept; D-2 the key starts off (migration 2026-12-16i); D-3 a section goes with everything in it, the
-- Master Bundle section never; D-4 Marks, links, shares, tasks and logs on deleted files are left in place.
--
-- Called by coreapi POST docdelete/preview and docdelete/apply (DocDeleteService) after DocDeleteKeyMiddleware (super
-- admin, or an active Case Admin of the case with "docs.delete_files_and_folders"). The 2.0 delete
-- (et_delete_bundles, route switched off 2026-12-08) is not changed and not used.
--
-- Creates (nothing existing is changed; nothing is written while this script runs):
--   * table public."DeletedItem": one row per removed section, folder or file, holding the whole row as it was (jRow),
--     the case, who and when, and the delete it belongs to (nDeleteid). Stored files are not touched.
--   * public.et_docdel(json, refcursor). Parameter {nMasterid, nCaseid, cMode 'preview' | 'apply', jSections,
--     jFolders, jFiles (arrays of ids, or JSON text of one), and for apply nSections, nFolders, nFiles = the counts the
--     person confirmed}. Both modes make every check; preview changes nothing.
--       - caller: super admin, or active Case Admin of the case (the key is checked by coreapi);
--       - 1..500 picked items, none twice; every picked section, folder and file is in the case;
--       - sections: never the Master Bundle (MB); only Generic (M) and Core Bundle (CO);
--       - what goes: picked files; picked folders with every folder below them IN THE SAME SECTION and their files;
--         picked sections with all their folders and files. A folder of another section hanging under a deleted
--         folder (old cross-section link) stays;
--       - refused while a file in scope is still uploading or converting (cStatus P), in an OCR run (queued, running,
--         or waiting to be paginated again), being paginated (an old-style flag with its task open), or while
--         Pagination or Auto-hyperlink runs in the case (Admin > Processes);
--       - apply: when the counts differ from the confirmed ones, nothing happens (msg 2, the new counts); otherwise
--         the rows go to "DeletedItem", then files, folders and sections are removed (files first, so the live
--         file-count triggers keep every folder count right).
--   * public.et_docdel_restore(json, refcursor) {nMasterid, nDeleteid}: puts one delete back exactly (super admin; no
--     screen calls it yet). Refuses when it was restored already, when an item exists again, or when a section an
--     item needs is gone. Folders go back parents first; their file counts end as they were.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16h_doc_delete_rollback.sql (drops the functions; drops "DeletedItem" only
-- when it is empty, so no archive is lost).
-- Test: dev_etabella_tech_uuid_2026-12-16h_doc_delete_test.sql via migrations/docdel-sqltest.sh (isolated stack, one
-- rolled-back transaction).
-- =====================================================================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS public."DeletedItem" (
  "nDIid"          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nDeleteid"      uuid NOT NULL,
  "nCaseid"        uuid NOT NULL,
  "cKind"          varchar(10) NOT NULL CHECK ("cKind" IN ('section','folder','file')),
  "nItemid"        uuid NOT NULL,
  "jRow"           jsonb NOT NULL,
  "nUserid"        uuid NOT NULL,
  "dDeleteDt"      timestamptz NOT NULL DEFAULT now(),
  "dRestoreDt"     timestamptz,
  "nRestoreUserid" uuid
);
CREATE INDEX IF NOT EXISTS "DeletedItem_case" ON public."DeletedItem" ("nCaseid", "dDeleteDt" DESC);
CREATE INDEX IF NOT EXISTS "DeletedItem_delete" ON public."DeletedItem" ("nDeleteid");
CREATE INDEX IF NOT EXISTS "DeletedItem_item" ON public."DeletedItem" ("nItemid");

CREATE OR REPLACE FUNCTION public.et_docdel(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
DECLARE
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  maxItems constant int := 500;
  cMode text; nMasterid uuid; nCaseid uuid;
  jSections jsonb; jFolders jsonb; jFiles jsonb;
  sectionIds uuid[] := '{}'; folderIds uuid[] := '{}'; fileIds uuid[] := '{}';
  treeFolders uuid[] := '{}'; scopeFiles uuid[] := '{}';
  nExpSections int; nExpFolders int; nExpFiles int;
  nItems int; nBad int; n int; cRefusal text;
  nMarks int; nLinks int; jNames jsonb; nDeleteid uuid;
BEGIN
  BEGIN
    cMode     := COALESCE(NULLIF(parameter ->> 'cMode', ''), 'preview');
    nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    jSections := CASE WHEN json_typeof(parameter -> 'jSections') = 'string' THEN (parameter ->> 'jSections')::jsonb
                      ELSE COALESCE(NULLIF((parameter -> 'jSections')::jsonb, 'null'::jsonb), '[]') END;
    jFolders  := CASE WHEN json_typeof(parameter -> 'jFolders') = 'string' THEN (parameter ->> 'jFolders')::jsonb
                      ELSE COALESCE(NULLIF((parameter -> 'jFolders')::jsonb, 'null'::jsonb), '[]') END;
    jFiles    := CASE WHEN json_typeof(parameter -> 'jFiles') = 'string' THEN (parameter ->> 'jFiles')::jsonb
                      ELSE COALESCE(NULLIF((parameter -> 'jFiles')::jsonb, 'null'::jsonb), '[]') END;
    IF jsonb_typeof(jSections) <> 'array' OR jsonb_typeof(jFolders) <> 'array' OR jsonb_typeof(jFiles) <> 'array' THEN
      RAISE EXCEPTION 'shape';
    END IF;
    SELECT COALESCE(array_agg(v::uuid), '{}') INTO sectionIds FROM jsonb_array_elements_text(jSections) v;
    SELECT COALESCE(array_agg(v::uuid), '{}') INTO folderIds FROM jsonb_array_elements_text(jFolders) v;
    SELECT COALESCE(array_agg(v::uuid), '{}') INTO fileIds FROM jsonb_array_elements_text(jFiles) v;
    IF cMode NOT IN ('preview', 'apply') THEN RAISE EXCEPTION 'mode'; END IF;
    IF cMode = 'apply' THEN
      nExpSections := (parameter ->> 'nSections')::int;
      nExpFolders  := (parameter ->> 'nFolders')::int;
      nExpFiles    := (parameter ->> 'nFiles')::int;
      IF nExpSections IS NULL OR nExpFolders IS NULL OR nExpFiles IS NULL THEN RAISE EXCEPTION 'counts'; END IF;
    END IF;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;

  IF cRefusal IS NULL AND (nMasterid IS NULL OR nCaseid IS NULL) THEN
    cRefusal := 'The case or the user is missing.';
  END IF;

  IF cRefusal IS NULL AND NOT (
       EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true)
    OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = nMasterid
                 AND tr."nRoleid" = caseAdminRole AND tr."cStatus" = 'A')) THEN
    cRefusal := 'Case Admin rights required.';
  END IF;

  IF cRefusal IS NULL THEN
    nItems := cardinality(sectionIds) + cardinality(folderIds) + cardinality(fileIds);
    IF nItems < 1 OR nItems > maxItems THEN
      cRefusal := format('Pick between 1 and %s files, folders or sections at a time.', maxItems);
    ELSIF (SELECT count(DISTINCT i) FROM unnest(sectionIds) i) <> cardinality(sectionIds)
       OR (SELECT count(DISTINCT i) FROM unnest(folderIds) i) <> cardinality(folderIds)
       OR (SELECT count(DISTINCT i) FROM unnest(fileIds) i) <> cardinality(fileIds) THEN
      cRefusal := 'The same item is listed more than once.';
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    IF cMode = 'apply' THEN
      PERFORM 1 FROM "SectionMaster" s WHERE s."nSectionid" = ANY (sectionIds) FOR UPDATE;
      PERFORM 1 FROM "BundleMaster" b WHERE b."nBundleid" = ANY (folderIds) FOR UPDATE;
      PERFORM 1 FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (fileIds) FOR UPDATE;
    END IF;
    SELECT count(*) INTO nBad FROM unnest(sectionIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = u.i AND s."nCaseid" = nCaseid);
    nBad := nBad + (SELECT count(*) FROM unnest(folderIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
                        WHERE b."nBundleid" = u.i AND s."nCaseid" = nCaseid));
    nBad := nBad + (SELECT count(*) FROM unnest(fileIds) u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
                        WHERE d."nBundledetailid" = u.i AND s."nCaseid" = nCaseid));
    IF nBad > 0 THEN
      cRefusal := format('%s of the picked items are not in this case. Nothing was deleted.', nBad);
    END IF;
  END IF;

  IF cRefusal IS NULL AND EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = ANY (sectionIds) AND s."cFoldertype" = 'MB') THEN
    cRefusal := 'The Master Bundle section cannot be deleted.';
  END IF;
  IF cRefusal IS NULL AND EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = ANY (sectionIds)
                                     AND COALESCE(s."cFoldertype", '') NOT IN ('M', 'CO')) THEN
    cRefusal := 'This kind of section cannot be deleted here.';
  END IF;

  IF cRefusal IS NULL THEN
    -- picked folders and every folder of picked sections, then the folders below them in the same section
    WITH RECURSIVE t(id, sec) AS (
      SELECT b."nBundleid", b."nSectionid" FROM "BundleMaster" b
       WHERE b."nBundleid" = ANY (folderIds) OR b."nSectionid" = ANY (sectionIds)
      UNION
      SELECT b."nBundleid", b."nSectionid" FROM "BundleMaster" b JOIN t ON b."nParentBundleid" = t.id AND b."nSectionid" = t.sec
    ) SELECT COALESCE(array_agg(DISTINCT id), '{}') INTO treeFolders FROM t;

    SELECT COALESCE(array_agg(DISTINCT d."nBundledetailid"), '{}') INTO scopeFiles FROM "BundleDetail" d
     WHERE d."nBundledetailid" = ANY (fileIds)
        OR d."nSectionid" = ANY (sectionIds)
        OR (d."nBundleid" = ANY (treeFolders)
            AND d."nSectionid" = (SELECT b."nSectionid" FROM "BundleMaster" b WHERE b."nBundleid" = d."nBundleid"));

    IF cMode = 'apply' THEN
      PERFORM 1 FROM "BundleMaster" b WHERE b."nBundleid" = ANY (treeFolders) FOR UPDATE;
      PERFORM 1 FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (scopeFiles) FOR UPDATE;
    END IF;

    SELECT count(*) INTO n FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (scopeFiles) AND d."cStatus" = 'P';
    IF n > 0 THEN
      cRefusal := format('%s file(s) are still being uploaded or converted. Try again when they are ready.', n);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    SELECT count(DISTINCT j."nBundledetailid") INTO n FROM "OcrJob" j
     WHERE j."nBundledetailid" = ANY (scopeFiles)
       AND (j."cStatus" IN ('queued', 'running') OR j."cRepaginate" IN ('pending', 'queued'));
    IF n > 0 THEN
      cRefusal := format('%s file(s) are in an OCR run. Cancel the run in Processes or wait for it to finish.', n);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- old-style pagination: the flag counts only while its task is open (3,017 flags of finished or broken runs stay set)
    SELECT count(DISTINCT a."nBundledetailid") INTO n FROM "BDAttributes" a
     WHERE a."nBundledetailid" = ANY (scopeFiles) AND a."cIsPaginate" = true
       AND EXISTS (SELECT 1 FROM "Paginationtask" p WHERE (p."nPtaskid" = a."nPtaskid" OR p."nQPtaskid" = a."nPtaskid") AND p."cStatus" = 'P');
    IF n > 0 THEN
      cRefusal := format('%s file(s) are being paginated. Try again when pagination has finished.', n);
    END IF;
  END IF;

  IF cRefusal IS NULL AND EXISTS (SELECT 1 FROM "ProcessRun" p WHERE p."nCaseid" = nCaseid AND p."cKind" = 'pagination'
                                     AND p."cStatus" IN ('waiting', 'running')) THEN
    cRefusal := 'Pagination is running in this case. Try again when it has finished.';
  END IF;
  IF cRefusal IS NULL AND EXISTS (SELECT 1 FROM "ProcessRun" p WHERE p."nCaseid" = nCaseid AND p."cKind" = 'hyperlink'
                                     AND p."cStatus" IN ('waiting', 'running')) THEN
    cRefusal := 'Auto-hyperlink is running in this case. Try again when it has finished.';
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  SELECT count(*) INTO nMarks FROM "FactMaster" f WHERE f."nBundledetailid" = ANY (scopeFiles);
  SELECT count(*) INTO nLinks FROM "HyperLink" h WHERE h."nBundledetailid" = ANY (scopeFiles);
  SELECT COALESCE(jsonb_agg(x.name ORDER BY x.k, x.name), '[]') INTO jNames FROM (
    SELECT 1 AS k, s."cFolder" AS name FROM "SectionMaster" s WHERE s."nSectionid" = ANY (sectionIds)
    UNION ALL SELECT 2, b."cBundlename" FROM "BundleMaster" b WHERE b."nBundleid" = ANY (folderIds)
    UNION ALL SELECT 3, d."cFilename" FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (fileIds)
    ORDER BY 1, 2 LIMIT 3) x;

  IF cMode = 'preview' THEN
    OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, cardinality(sectionIds) AS "nSections", cardinality(treeFolders) AS "nFolders",
                        cardinality(scopeFiles) AS "nFiles", nMarks AS "nMarks", nLinks AS "nLinks", jNames AS "jNames";
    RETURN ref;
  END IF;

  IF nExpSections <> cardinality(sectionIds) OR nExpFolders <> cardinality(treeFolders) OR nExpFiles <> cardinality(scopeFiles) THEN
    OPEN ref FOR SELECT 2 AS msg, 'What would be deleted has changed since you looked. Check the new counts and confirm again.' AS value,
                        cardinality(sectionIds) AS "nSections", cardinality(treeFolders) AS "nFolders",
                        cardinality(scopeFiles) AS "nFiles", nMarks AS "nMarks", nLinks AS "nLinks", jNames AS "jNames";
    RETURN ref;
  END IF;

  nDeleteid := gen_random_uuid();
  INSERT INTO "DeletedItem" ("nDeleteid", "nCaseid", "cKind", "nItemid", "jRow", "nUserid")
  SELECT nDeleteid, nCaseid, 'section', s."nSectionid", to_jsonb(s), nMasterid FROM "SectionMaster" s WHERE s."nSectionid" = ANY (sectionIds)
  UNION ALL
  SELECT nDeleteid, nCaseid, 'folder', b."nBundleid", to_jsonb(b), nMasterid FROM "BundleMaster" b WHERE b."nBundleid" = ANY (treeFolders)
  UNION ALL
  SELECT nDeleteid, nCaseid, 'file', d."nBundledetailid", to_jsonb(d), nMasterid FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (scopeFiles);

  DELETE FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (scopeFiles);
  DELETE FROM "BundleMaster" b WHERE b."nBundleid" = ANY (treeFolders);
  DELETE FROM "SectionMaster" s WHERE s."nSectionid" = ANY (sectionIds);

  OPEN ref FOR SELECT 1 AS msg, 'Deleted' AS value, nDeleteid AS "nDeleteid", cardinality(sectionIds) AS "nSections",
                      cardinality(treeFolders) AS "nFolders", cardinality(scopeFiles) AS "nFiles";
  RETURN ref;
END;
$function$;

CREATE OR REPLACE FUNCTION public.et_docdel_restore(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 SET jit = off
AS $function$
DECLARE
  nMasterid uuid; nDeleteid uuid; cRefusal text; r record; cols text; rows jsonb;
  nSections int; nFolders int; nFiles int;
BEGIN
  BEGIN
    nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nDeleteid := NULLIF(parameter ->> 'nDeleteid', '')::uuid;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;

  IF cRefusal IS NULL AND (nMasterid IS NULL OR NOT EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true)) THEN
    cRefusal := 'Super admin rights required.';
  END IF;
  IF cRefusal IS NULL AND (nDeleteid IS NULL OR NOT EXISTS (SELECT 1 FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid)) THEN
    cRefusal := 'Nothing to restore.';
  END IF;
  IF cRefusal IS NULL THEN
    PERFORM 1 FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid FOR UPDATE;
    IF EXISTS (SELECT 1 FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid AND x."dRestoreDt" IS NOT NULL) THEN
      cRefusal := 'This delete has been restored already.';
    END IF;
  END IF;
  IF cRefusal IS NULL AND (
       EXISTS (SELECT 1 FROM "DeletedItem" x JOIN "SectionMaster" s ON s."nSectionid" = x."nItemid" WHERE x."nDeleteid" = nDeleteid AND x."cKind" = 'section')
    OR EXISTS (SELECT 1 FROM "DeletedItem" x JOIN "BundleMaster" b ON b."nBundleid" = x."nItemid" WHERE x."nDeleteid" = nDeleteid AND x."cKind" = 'folder')
    OR EXISTS (SELECT 1 FROM "DeletedItem" x JOIN "BundleDetail" d ON d."nBundledetailid" = x."nItemid" WHERE x."nDeleteid" = nDeleteid AND x."cKind" = 'file')) THEN
    cRefusal := 'Some of the items exist again. Nothing was restored.';
  END IF;
  IF cRefusal IS NULL AND EXISTS (
       SELECT 1 FROM "DeletedItem" x
        WHERE x."nDeleteid" = nDeleteid AND x."cKind" IN ('folder', 'file')
          AND NOT EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = (x."jRow" ->> 'nSectionid')::uuid)
          AND NOT EXISTS (SELECT 1 FROM "DeletedItem" y WHERE y."nDeleteid" = nDeleteid AND y."cKind" = 'section'
                            AND y."nItemid" = (x."jRow" ->> 'nSectionid')::uuid)) THEN
    cRefusal := 'The section of some of the items no longer exists. Nothing was restored.';
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  -- Sections, then folders one by one, parents first (the live insert trigger sets each folder's depth from its
  -- parent), then files. Generated columns (sorted_*, tsv_*, dates) are left out: the database computes them again.
  -- Folders come back with the file counts they had; the restored files' insert trigger adds those files again, so
  -- their share is taken off first (a count can also hold files of folders that were not deleted, e.g. an old
  -- cross-section link, so the counts are not simply reset to 0).
  FOR r IN SELECT * FROM (VALUES (1, 'SectionMaster', 'section'), (2, 'BundleMaster', 'folder'), (3, 'BundleDetail', 'file')) v(o, t, k) ORDER BY o LOOP
    SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY a.attnum) INTO cols
      FROM pg_attribute a WHERE a.attrelid = quote_ident(r.t)::regclass AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = '';
    IF r.k = 'folder' THEN
      FOR rows IN SELECT jsonb_build_array(x."jRow") FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid AND x."cKind" = 'folder'
                   ORDER BY COALESCE((x."jRow" ->> 'nHierarchyDepth')::int, 0), x."nItemid" LOOP
        EXECUTE format('INSERT INTO %I (%s) SELECT %s FROM jsonb_populate_recordset(NULL::%I, $1)', r.t, cols, cols, r.t) USING rows;
      END LOOP;
      WITH RECURSIVE f AS (
        SELECT (x."jRow" ->> 'nBundleid')::uuid AS b FROM "DeletedItem" x
         WHERE x."nDeleteid" = nDeleteid AND x."cKind" = 'file' AND x."jRow" ->> 'cStatus' = 'C' AND x."jRow" ->> 'nBundleid' IS NOT NULL
      ), up AS (
        SELECT bm."nBundleid", bm."nParentBundleid", ARRAY[bm."nBundleid"] AS path, true AS direct
          FROM f JOIN "BundleMaster" bm ON bm."nBundleid" = f.b
        UNION ALL
        SELECT b."nBundleid", b."nParentBundleid", up.path || b."nBundleid", false
          FROM "BundleMaster" b JOIN up ON b."nBundleid" = up."nParentBundleid" WHERE NOT b."nBundleid" = ANY (up.path)
      ), agg AS (
        SELECT up."nBundleid", count(*) AS nd, count(*) FILTER (WHERE up.direct) AS nc FROM up GROUP BY 1
      )
      UPDATE "BundleMaster" bm SET "nFileCount" = bm."nFileCount" - agg.nc, "nFileCountDescendant" = bm."nFileCountDescendant" - agg.nd
        FROM agg WHERE bm."nBundleid" = agg."nBundleid"
         AND bm."nBundleid" IN (SELECT x."nItemid" FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid AND x."cKind" = 'folder');
    ELSE
      SELECT jsonb_agg(x."jRow") INTO rows FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid AND x."cKind" = r.k;
      IF rows IS NOT NULL THEN
        EXECUTE format('INSERT INTO %I (%s) SELECT %s FROM jsonb_populate_recordset(NULL::%I, $1)', r.t, cols, cols, r.t) USING rows;
      END IF;
    END IF;
  END LOOP;

  UPDATE "DeletedItem" x SET "dRestoreDt" = now(), "nRestoreUserid" = nMasterid WHERE x."nDeleteid" = nDeleteid;
  SELECT count(*) FILTER (WHERE x."cKind" = 'section'), count(*) FILTER (WHERE x."cKind" = 'folder'), count(*) FILTER (WHERE x."cKind" = 'file')
    INTO nSections, nFolders, nFiles FROM "DeletedItem" x WHERE x."nDeleteid" = nDeleteid;

  OPEN ref FOR SELECT 1 AS msg, 'Restored' AS value, nSections AS "nSections", nFolders AS "nFolders", nFiles AS "nFiles";
  RETURN ref;
END;
$function$;

COMMIT;
