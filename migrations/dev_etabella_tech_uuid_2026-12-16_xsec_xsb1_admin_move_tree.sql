-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 14:25:28 IST on the owner's "Yes, apply XS-B1" typed
-- in the xsec session. Dry run first (rolled back), then commit; both runs printed current_database() = etabella_tech_uuid.
-- Before: md5(pg_get_functiondef) move 639af9ae (F2). After (read-only check): move 0d65f1d7, the same as the tested
-- scratch copy and the permission-matrix scratch copy; copy 940f5125 unchanged; owner vultradmin, grants and settings
-- unchanged; section guard and folder-move triggers unchanged.
--
-- XS-B1, 2026-12-16: Admin > Case > Documents "Move" of a folder that has sub-folders failed whenever the folder's
-- parent changed (into another folder, or from inside a folder to the top of a section), with SQLSTATE 27000 "tuple to
-- be updated was already modified by an operation triggered by the current command". Nothing was saved; the user got a
-- failure. Moves of folders without sub-folders, and of top-level folders to the top of another section, worked.
-- Cause: et_admin_move_bundles moved the whole tree with ONE UPDATE (section of every folder + parent of the picked
-- ones). For a picked folder whose parent changes, the BEFORE trigger trg_bundlemaster_parent_move
-- (sym.fn_bundle_parent_move, prosrc c4954bf7) rewrites nHierarchyDepth of its sub-folders and nFileCountDescendant of
-- the folders above, rows the same UPDATE then tried to write.
--
-- Fix: replaces public.et_admin_move_bundles(json, refcursor), today's F2 version (md5(pg_get_functiondef) 639af9ae,
-- applied 2026-12-16 14:04:54). The one UPDATE becomes: (1) the section of every moved folder (the folder-move trigger
-- does not fire: it watches only nParentBundleid), then (2) the parent of each picked folder, one statement per folder,
-- so the trigger's depth and count updates never meet a row the same statement still has to write. Each step is what a
-- single-folder move already does today, so depths and counts end as a full recount says (tested).
-- Nothing else changes: checks, refusals, hides, documents, Undo list, counts returned and messages are as before.
-- The script refuses to run unless the function is the F2 version (or already this one; re-running is harmless).
--
-- Changes: CREATE OR REPLACE of that one function. No table, column, index, trigger or grant is touched, and nothing is
-- written when it runs.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_xsec_xsb1_admin_move_tree_rollback.sql (puts back the F2 body, checks
-- 639af9ae).
-- Test: dev_etabella_tech_uuid_2026-12-16_xsec_xsb1_admin_move_tree_test.sql (XB1-0..XB1-9, scratch copy only), plus the
-- F2, section guard and 2026-12-07 move/copy tests.
-- =====================================================================================================================
\set ON_ERROR_STOP on
SET statement_timeout = '60s';
SET lock_timeout = '10s';
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'For etabella_tech_uuid (or a etabella_scratch_xsec* copy) only; refused on "%". Nothing was changed.', current_database();
  END IF;
END $g$;

BEGIN;
DO $g$ DECLARE m text; BEGIN
  SELECT md5(pg_get_functiondef(p.oid)) || CASE WHEN p.prosrc LIKE '%2026-12-16 (XS-B1)%' THEN ':XSB1' ELSE '' END INTO m
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'et_admin_move_bundles' AND pg_get_function_identity_arguments(p.oid) = 'parameter json, ref refcursor';
  IF m IS NULL THEN
    RAISE EXCEPTION 'et_admin_move_bundles not found. Nothing was changed.';
  END IF;
  IF NOT (m = '639af9aef690cc025b09d0b96e31912b' OR m LIKE '%:XSB1') THEN
    RAISE EXCEPTION 'et_admin_move_bundles is not the F2 version (%). Nothing was changed; compare first.', m;
  END IF;
END $g$;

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
  ownTree uuid[] := '{}'; movedIds uuid[] := '{}'; movedSecs uuid[] := '{}'; topId uuid;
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

    -- 2026-12-16 (F2): what moves is the picked folders and the sub-folders of their own section. A stray folder of
    -- another section inside a picked tree stays where it is, with the documents in it.
    WITH RECURSIVE o(id, sec) AS (
      SELECT b."nBundleid", b."nSectionid" FROM "BundleMaster" b WHERE b."nBundleid" = ANY (folderIds)
      UNION
      SELECT b."nBundleid", b."nSectionid" FROM "BundleMaster" b JOIN o ON b."nParentBundleid" = o.id AND b."nSectionid" = o.sec
    ) SELECT COALESCE(array_agg(id), '{}') INTO ownTree FROM o;
  END IF;

  IF cRefusal IS NULL THEN
    -- picked items already inside another picked folder move with it
    SELECT COALESCE(array_agg(i), '{}') INTO topFolders FROM unnest(folderIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b JOIN "BundleMaster" p ON p."nBundleid" = b."nParentBundleid"
                        WHERE b."nBundleid" = i AND p."nBundleid" = ANY (ownTree) AND p."nSectionid" = b."nSectionid");
    SELECT COALESCE(array_agg(i), '{}') INTO topFiles FROM unnest(fileIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d JOIN "BundleMaster" b ON b."nBundleid" = d."nBundleid"
                        WHERE d."nBundledetailid" = i AND b."nBundleid" = ANY (ownTree) AND d."nSectionid" = b."nSectionid");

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

  WITH RECURSIVE tree(root, id, sec) AS (
    SELECT b."nBundleid", b."nBundleid", b."nSectionid" FROM "BundleMaster" b WHERE b."nBundleid" = ANY (topFolders)
    UNION
    SELECT tree.root, b."nBundleid", b."nSectionid" FROM "BundleMaster" b JOIN tree ON b."nParentBundleid" = tree.id AND b."nSectionid" = tree.sec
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

  -- the moves: the picked folders and the sub-folders of their own section, each with the section it had before
  WITH RECURSIVE moved(id, sec) AS (
    SELECT b."nBundleid", b."nSectionid" FROM "BundleMaster" b WHERE b."nBundleid" = ANY (topFolders)
    UNION
    SELECT b."nBundleid", b."nSectionid" FROM "BundleMaster" b JOIN moved m ON b."nParentBundleid" = m.id AND b."nSectionid" = m.sec
  ) SELECT COALESCE(array_agg(id ORDER BY id), '{}'), COALESCE(array_agg(sec ORDER BY id), '{}') INTO movedIds, movedSecs FROM moved;

  -- 2026-12-16 (XS-B1): first the section of every moved folder, then the parent of each picked folder in a statement
  -- of its own. The folder-move trigger (trg_bundlemaster_parent_move) rewrites the depth of the moved folder's
  -- sub-folders and the counts of the folders above it; one UPDATE that also wrote those rows stopped with SQLSTATE
  -- 27000 ("tuple to be updated was already modified by an operation triggered by the current command").
  UPDATE "BundleMaster" b SET "nSectionid" = nToSectionid, "dUpdateDt" = now(), "nUpdateId" = nMasterid
   WHERE b."nBundleid" = ANY (movedIds);
  GET DIAGNOSTICS nFolders = ROW_COUNT;
  FOREACH topId IN ARRAY topFolders LOOP
    UPDATE "BundleMaster" b SET "nParentBundleid" = nToBundleid
     WHERE b."nBundleid" = topId AND b."nParentBundleid" IS DISTINCT FROM nToBundleid;
  END LOOP;

  -- documents of the moved folders that were in that folder's section; a stray document of another section stays
  UPDATE "BundleDetail" d SET "nSectionid" = nToSectionid, "dUpdateDt" = now(), "nUpdateId" = nMasterid
    FROM unnest(movedIds, movedSecs) m(id, sec)
   WHERE d."nBundleid" = m.id AND d."nSectionid" = m.sec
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

DO $v$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public' AND p.proname = 'et_admin_move_bundles' AND p.prosrc LIKE '%2026-12-16 (XS-B1)%'
                    AND p.prosrc LIKE '%2026-12-16 (F2)%') THEN
    RAISE EXCEPTION 'XS-B1 version not in place.';
  END IF;
  RAISE NOTICE 'XS-B1 in place: Admin Move changes sections first, then the parent of each picked folder.';
END $v$;
COMMIT;
