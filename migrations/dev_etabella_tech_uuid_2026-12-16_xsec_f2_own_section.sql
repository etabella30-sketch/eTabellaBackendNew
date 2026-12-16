-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 14:04:54 IST on the owner's "Yes, apply F2" typed in
-- the xsec session. Dry run first (rolled back), then commit; both runs printed current_database() = etabella_tech_uuid.
-- Before: md5(pg_get_functiondef) move 8cac5fc4 / copy 92a57f00. After (read-only check): move 639af9ae / copy
-- 940f5125, the same as the tested scratch copy; owner vultradmin, grants and settings unchanged.
--
-- F2, 2026-12-16: Admin > Case > Documents Move and Copy carry only the folders and documents of the picked folder's
-- own section. Replaces public.et_admin_move_bundles(json, refcursor) and public.et_admin_copy_bundles(json, refcursor)
-- (both from 2026-12-07; production fingerprints md5(pg_get_functiondef) 8cac5fc4 and 92a57f00).
--
-- Why: production has folders that sit inside a folder of another section (449 links on 2026-12-16; the owner keeps
-- the test-case ones, D4/D6) and 2 Case Files documents inside a shared Master Bundle folder. Move and Copy walked the
-- whole tree by parent link, so moving a shared folder pulled a user's private folder into the destination section,
-- and copying it copied private folders and documents into a shared section.
--
-- What changes (nothing else does; names, checks, refusals, hides, Undo list, counts and messages are as before):
--   * The folders that move / are copied are the picked folders and, below each, the sub-folders IN ITS OWN SECTION
--     (the walk stops at a folder of another section, and everything below it stays).
--   * The documents that move / are copied with a folder are the ones in that folder's own section. A document of
--     another section in a moved folder stays where it is, with its section; one in a copied folder is not copied.
--   * Hides (BMPermission) carried by Admin Move follow the same own-section walk.
--   * A picked item that its picked parent folder no longer carries (because it is in another section) is treated as
--     its own picked item: it goes to the destination itself (top of the destination section / into the destination
--     folder), and is named-checked like any other picked item.
--   * Unchanged on purpose: "A folder cannot be moved/copied into itself or into one of its own folders." still looks
--     at the whole tree, every section (moving a folder under its own stray sub-folder would make a loop).
-- For clean data (no folder or document of another section inside the picked trees) the result is identical.
--
-- Not changed: XS-B1 (Admin Move of a folder WITH sub-folders INTO a folder fails with SQLSTATE 27000 because one
-- UPDATE races the folder-move trigger's depth update) is a separate fix that waits on the owner.
--
-- Changes: CREATE OR REPLACE of the 2 functions above. No table, column, index, trigger or grant is touched, and nothing
-- is written when it runs. Re-running it is harmless.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_xsec_f2_own_section_rollback.sql (puts back the 2026-12-07 bodies and
-- checks the fingerprints).
-- Test: dev_etabella_tech_uuid_2026-12-16_xsec_f2_own_section_test.sql (XF2-M1..M5, XF2-C1..C4; scratch copy only), and
-- dev_etabella_tech_uuid_2026-12-07_admin_move_copy_bundles_test.sql (throwaway database) for the 2026-12-07 behaviour.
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
DO $g$ DECLARE m text; c text; BEGIN
  SELECT md5(pg_get_functiondef(p.oid)) || CASE WHEN p.prosrc LIKE '%2026-12-16 (F2)%' THEN ':F2' ELSE '' END INTO m
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'et_admin_move_bundles' AND pg_get_function_identity_arguments(p.oid) = 'parameter json, ref refcursor';
  SELECT md5(pg_get_functiondef(p.oid)) || CASE WHEN p.prosrc LIKE '%2026-12-16 (F2)%' THEN ':F2' ELSE '' END INTO c
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'et_admin_copy_bundles' AND pg_get_function_identity_arguments(p.oid) = 'parameter json, ref refcursor';
  IF m IS NULL OR c IS NULL THEN
    RAISE EXCEPTION 'et_admin_move_bundles / et_admin_copy_bundles (2026-12-07) not found. Nothing was changed.';
  END IF;
  IF NOT (m = '8cac5fc4e54d873ec161b33d3df8f64e' OR m LIKE '%:F2') OR NOT (c = '92a57f00f0c9636dd5079468b31d96e8' OR c LIKE '%:F2') THEN
    RAISE EXCEPTION 'et_admin_move_bundles / et_admin_copy_bundles are not the 2026-12-07 versions (move %, copy %). Nothing was changed; compare first.', m, c;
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
  ownTree uuid[] := '{}'; movedIds uuid[] := '{}'; movedSecs uuid[] := '{}';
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

  WITH upd AS (
    UPDATE "BundleMaster" b SET "nSectionid" = nToSectionid,
           "nParentBundleid" = CASE WHEN b."nBundleid" = ANY (topFolders) THEN nToBundleid ELSE b."nParentBundleid" END,
           "dUpdateDt" = now(), "nUpdateId" = nMasterid
     WHERE b."nBundleid" = ANY (movedIds)
    RETURNING b."nBundleid"
  )
  SELECT count(*) INTO nFolders FROM upd;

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
  fOld uuid[] := '{}'; fNew uuid[] := '{}'; fAll uuid[] := '{}';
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
    -- 2026-12-16 (F2): only the picked folders and the sub-folders of their own section are copied. A stray folder of
    -- another section inside a picked tree is not, nor the documents in it.
    WITH RECURSIVE t(id, sec, depth) AS (
      SELECT b."nBundleid", b."nSectionid", 0 FROM "BundleMaster" b WHERE b."nBundleid" = ANY (folderIds)
      UNION
      SELECT b."nBundleid", b."nSectionid", t.depth + 1 FROM "BundleMaster" b JOIN t ON b."nParentBundleid" = t.id AND b."nSectionid" = t.sec
       WHERE t.depth < 100
    ), one AS (SELECT id, min(depth) depth FROM t GROUP BY id)
    SELECT COALESCE(array_agg(id ORDER BY depth, id), '{}'), COALESCE(array_agg(gen_random_uuid() ORDER BY depth, id), '{}')
      INTO fOld, fNew FROM one;
    -- the whole tree, any section, for the "into itself" refusal (as before)
    WITH RECURSIVE a(id, depth) AS (
      SELECT unnest(folderIds), 0
      UNION
      SELECT b."nBundleid", a.depth + 1 FROM "BundleMaster" b JOIN a ON b."nParentBundleid" = a.id WHERE a.depth < 100
    ) SELECT COALESCE(array_agg(DISTINCT id), '{}') INTO fAll FROM a;
    IF nToBundleid = ANY (fAll) THEN
      cRefusal := 'A folder cannot be copied into itself or into one of its own folders.';
    ELSIF cardinality(fOld) > maxFolders THEN
      cRefusal := format('That is more than %s folders. Copy fewer at a time.', maxFolders);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    SELECT COALESCE(array_agg(i), '{}') INTO topFolders FROM unnest(folderIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" b JOIN "BundleMaster" p ON p."nBundleid" = b."nParentBundleid"
                        WHERE b."nBundleid" = i AND p."nBundleid" = ANY (fOld) AND p."nSectionid" = b."nSectionid");
    SELECT COALESCE(array_agg(i), '{}') INTO topFiles FROM unnest(fileIds) i
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d JOIN "BundleMaster" b ON b."nBundleid" = d."nBundleid"
                        WHERE d."nBundledetailid" = i AND b."nBundleid" = ANY (fOld) AND d."nSectionid" = b."nSectionid");

    -- the documents to copy: picked ones (into the destination) and the live ones inside the copied folders
    SELECT COALESCE(array_agg(x.id ORDER BY x.id), '{}'), COALESCE(array_agg(gen_random_uuid() ORDER BY x.id), '{}'),
           COALESCE(array_agg(x.dest ORDER BY x.id), '{}')
      INTO dOld, dNew, dBundle
      FROM (
        SELECT d."nBundledetailid" id, nToBundleid dest FROM "BundleDetail" d WHERE d."nBundledetailid" = ANY (topFiles)
        UNION
        SELECT d."nBundledetailid", m.n FROM "BundleDetail" d JOIN unnest(fOld, fNew) m(o, n) ON m.o = d."nBundleid"
          JOIN "BundleMaster" f ON f."nBundleid" = d."nBundleid" AND f."nSectionid" = d."nSectionid"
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

DO $v$ BEGIN
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname IN ('et_admin_move_bundles', 'et_admin_copy_bundles')
         AND p.prosrc LIKE '%2026-12-16 (F2)%') <> 2 THEN
    RAISE EXCEPTION 'F2 functions not in place.';
  END IF;
  RAISE NOTICE 'F2 in place: Admin Move / Admin Copy carry only the picked folder''s own section.';
END $v$;
COMMIT;
