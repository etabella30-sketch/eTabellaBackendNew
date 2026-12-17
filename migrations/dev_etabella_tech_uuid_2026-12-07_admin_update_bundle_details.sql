-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: "Edit columns" - save many cells at once (Bundle, Tab, Name, Exhibit no., Date), 2026-12-07.
-- Called by coreapi POST bundles-creations/updatedetails (BundleCreationService.updateFileDetails).
--
-- Parameter: {nMasterid, nCaseid, nSectionid, cSource?,
--             jFiles:   [{nBundledetailid, cTab?, cFilename?, cExhibitno?, dIntrestDt?}],   a key left out = not changed
--             jFolders: [{nBundleid, cBundletag}]}                                           the Bundle column = folder reference
-- Arrays may come as JSON text (coreapi) or as JSON arrays.
--
-- What the function does, all in the caller's one transaction (any refusal changes nothing, all or nothing):
--   * Caller must be a super admin ("UserMaster"."isAdmin") or hold the Case Admin role, active, in this case.
--   * The section (nSectionid) belongs to the case; 1..500 rows in all; no file or folder twice; every row has an id.
--   * Values are trimmed. Name and folder reference cannot be blank; a name cannot contain / or \. Tab, Exhibit no.
--     and Date may be blank (stored as NULL). Lengths: Tab 50, Name 500, Exhibit no. 100, Date 250, Bundle 50 (the
--     column sizes). Date is free text, as the server has always kept it (no format is forced).
--   * Every file is a live document ("cStatus" = 'C') of the section; every folder is a folder of the section.
--   * A new name must not be the name (trimmed, any letter case) of another live document of the same folder, after
--     all the changes of the list (so two files may swap names).
--   * Only cells whose value really changes are written; changed rows get "dUpdateDt" / "nUpdateId".
--   * Every change is logged first, in the legacy batch-file format: one "Batchlog" row (cStatus 'C', cFilename =
--     cSource or 'Edit columns', cColumn = the columns of this screen) and one "BatchlogDetail" row per changed file
--     cell; a folder reference change is logged once per live file of that folder, as the legacy batch file does
--     (a folder with no live file has its change in "Batchlog"."cBundleids" only).
--
-- Changes: CREATE of one NEW function, public.et_admin_update_bundle_details(json, refcursor). No table, column, index,
-- trigger or grant is touched, and nothing is written when it is created. It only writes when called.
-- ROLLBACK: DROP FUNCTION public.et_admin_update_bundle_details(json, refcursor);  (new function; nothing else to undo.
--           Values it saved stay; their old values are in "BatchlogDetail".)
-- Test: dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_details_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_update_bundle_details(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  maxItems constant int := 500;
  nMasterid uuid; nCaseid uuid; nSectionid uuid; cSource text; jFiles jsonb; jFolders jsonb;
  nItems int; nCount int; cName text; cRefusal text;
  nBlogid uuid; nChanged int := 0;
  jRowsFiles jsonb; jRowsFolders jsonb;
BEGIN
  BEGIN
    nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    cSource    := NULLIF(btrim(parameter ->> 'cSource'), '');
    jFiles := COALESCE(CASE WHEN json_typeof(parameter -> 'jFiles') = 'string' THEN (parameter ->> 'jFiles')::jsonb
                            ELSE (parameter -> 'jFiles')::jsonb END, '[]'::jsonb);
    jFolders := COALESCE(CASE WHEN json_typeof(parameter -> 'jFolders') = 'string' THEN (parameter ->> 'jFolders')::jsonb
                              ELSE (parameter -> 'jFolders')::jsonb END, '[]'::jsonb);
    IF jsonb_typeof(jFiles) <> 'array' OR jsonb_typeof(jFolders) <> 'array' THEN
      cRefusal := 'The request is not valid.';
    END IF;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;

  IF cRefusal IS NULL AND (nMasterid IS NULL OR nCaseid IS NULL OR nSectionid IS NULL) THEN
    cRefusal := 'The case, the section or the user is missing.';
  END IF;

  IF cRefusal IS NULL AND NOT (
       EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true)
    OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = nMasterid
                 AND tr."nRoleid" = caseAdminRole AND tr."cStatus" = 'A')) THEN
    cRefusal := 'Case Admin rights required.';
  END IF;

  IF cRefusal IS NULL AND NOT EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = nSectionid AND s."nCaseid" = nCaseid) THEN
    cRefusal := 'This section is not in this case.';
  END IF;

  IF cRefusal IS NULL THEN
    nItems := jsonb_array_length(jFiles) + jsonb_array_length(jFolders);
    IF nItems < 1 OR nItems > maxItems THEN
      cRefusal := format('Send between 1 and %s rows at a time.', maxItems);
    END IF;
  END IF;

  -- The list as rows: kind, id, and each value (has_x = the key was sent; x = trimmed value, blank = NULL).
  CREATE TEMP TABLE IF NOT EXISTS _ed_rows (
    o int, kind text, id uuid,
    has_tab boolean, tab text, has_name boolean, name text, has_exh boolean, exh text, has_dt boolean, dt text,
    has_bref boolean, bref text
  ) ON COMMIT DROP;
  TRUNCATE _ed_rows;  -- the session's own temp table of this call, never a real table

  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ed_rows
      SELECT o, 'file', NULLIF(e ->> 'nBundledetailid', '')::uuid,
             e ? 'cTab', NULLIF(btrim(e ->> 'cTab'), ''),
             e ? 'cFilename', NULLIF(btrim(e ->> 'cFilename'), ''),
             e ? 'cExhibitno', NULLIF(btrim(e ->> 'cExhibitno'), ''),
             e ? 'dIntrestDt', NULLIF(btrim(e ->> 'dIntrestDt'), ''),
             false, NULL
        FROM jsonb_array_elements(jFiles) WITH ORDINALITY AS x(e, o);
      INSERT INTO _ed_rows
      SELECT 100000 + o, 'folder', NULLIF(e ->> 'nBundleid', '')::uuid,
             false, NULL, false, NULL, false, NULL, false, NULL,
             e ? 'cBundletag', NULLIF(btrim(e ->> 'cBundletag'), '')
        FROM jsonb_array_elements(jFolders) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A row of the list is not valid.';
    END;
  END IF;

  IF cRefusal IS NULL THEN
    IF EXISTS (SELECT 1 FROM _ed_rows WHERE id IS NULL) THEN
      cRefusal := 'A row of the list has no id.';
    ELSIF (SELECT count(DISTINCT (kind, id)) FROM _ed_rows) <> nItems THEN
      cRefusal := 'The same file or folder is listed more than once.';
    ELSIF EXISTS (SELECT 1 FROM _ed_rows WHERE has_name AND name IS NULL) THEN
      cRefusal := 'A file name cannot be empty.';
    ELSIF EXISTS (SELECT 1 FROM _ed_rows WHERE has_name AND name ~ '[/\\]') THEN
      cRefusal := 'A file name cannot contain / or \.';
    ELSIF EXISTS (SELECT 1 FROM _ed_rows WHERE has_bref AND bref IS NULL) THEN
      cRefusal := 'A folder reference cannot be empty.';
    ELSE
      SELECT c INTO cRefusal FROM (
        SELECT 1 AS k, 'Bundle can have at most 50 characters.' AS c FROM _ed_rows WHERE length(bref) > 50
        UNION ALL SELECT 2, 'Tab can have at most 50 characters.' FROM _ed_rows WHERE length(tab) > 50
        UNION ALL SELECT 3, 'Name can have at most 500 characters.' FROM _ed_rows WHERE length(name) > 500
        UNION ALL SELECT 4, 'Exhibit no. can have at most 100 characters.' FROM _ed_rows WHERE length(exh) > 100
        UNION ALL SELECT 5, 'Date can have at most 250 characters.' FROM _ed_rows WHERE length(dt) > 250
      ) t ORDER BY k LIMIT 1;
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- Lock the rows so the old values logged are the ones overwritten.
    PERFORM 1 FROM "BundleDetail" b WHERE b."nBundledetailid" IN (SELECT id FROM _ed_rows WHERE kind = 'file') FOR UPDATE;
    PERFORM 1 FROM "BundleMaster" m WHERE m."nBundleid" IN (SELECT id FROM _ed_rows WHERE kind = 'folder') FOR UPDATE;
    SELECT count(*) INTO nCount FROM _ed_rows r WHERE r.kind = 'file' AND NOT EXISTS (
      SELECT 1 FROM "BundleDetail" b WHERE b."nBundledetailid" = r.id AND b."nSectionid" = nSectionid AND b."cStatus" = 'C');
    IF nCount > 0 THEN
      cRefusal := format('%s file(s) are not in this section. Nothing was saved.', nCount);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    SELECT count(*) INTO nCount FROM _ed_rows r WHERE r.kind = 'folder' AND NOT EXISTS (
      SELECT 1 FROM "BundleMaster" m WHERE m."nBundleid" = r.id AND m."nSectionid" = nSectionid);
    IF nCount > 0 THEN
      cRefusal := format('%s folder(s) are not in this section. Nothing was saved.', nCount);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- the names every live document of the touched folders would have after the save
    WITH renamed AS (
      SELECT b."nBundleid" AS fid, r.id, r.name FROM _ed_rows r JOIN "BundleDetail" b ON b."nBundledetailid" = r.id
       WHERE r.kind = 'file' AND r.has_name AND r.name IS DISTINCT FROM b."cFilename"),
    final AS (
      SELECT b."nBundledetailid" AS id, b."nBundleid" AS fid, COALESCE(n.name, b."cFilename") AS name, n.id IS NOT NULL AS changed
        FROM "BundleDetail" b LEFT JOIN renamed n ON n.id = b."nBundledetailid"
       WHERE b."nSectionid" = nSectionid AND b."cStatus" = 'C'
         AND EXISTS (SELECT 1 FROM renamed n2 WHERE n2.fid IS NOT DISTINCT FROM b."nBundleid"))
    SELECT string_agg(DISTINCT f.name, ', ') INTO cName
      FROM final f
     WHERE f.changed AND EXISTS (SELECT 1 FROM final g WHERE g.id <> f.id AND g.fid IS NOT DISTINCT FROM f.fid
                                   AND lower(btrim(g.name)) = lower(btrim(f.name)));
    IF cName IS NOT NULL THEN
      cRefusal := format('Another file in the same folder already has this name: %s. Nothing was saved.', cName);
    END IF;
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  -- the cells that really change
  CREATE TEMP TABLE IF NOT EXISTS _ed_changes (id uuid, fid uuid, col text, label text, old text, new text) ON COMMIT DROP;
  TRUNCATE _ed_changes;
  INSERT INTO _ed_changes
  SELECT b."nBundledetailid", b."nBundleid", v.col, v.label, v.old, v.new
    FROM _ed_rows r JOIN "BundleDetail" b ON b."nBundledetailid" = r.id
   CROSS JOIN LATERAL (VALUES
     (r.has_tab,  'cTab',       'Tab',         b."cTab",       r.tab),
     (r.has_name, 'cFilename',  'Name',        b."cFilename",  r.name),
     (r.has_exh,  'cExhibitno', 'Exhibit no.', b."cExhibitno", r.exh),
     (r.has_dt,   'dIntrestDt', 'Date',        b."dIntrestDt", r.dt)) AS v(sent, col, label, old, new)
   WHERE r.kind = 'file' AND v.sent AND NULLIF(v.old, '') IS DISTINCT FROM v.new;
  INSERT INTO _ed_changes
  SELECT m."nBundleid", m."nBundleid", 'cBundletag', 'Bundle', m."cBundletag", r.bref
    FROM _ed_rows r JOIN "BundleMaster" m ON m."nBundleid" = r.id
   WHERE r.kind = 'folder' AND r.has_bref AND NULLIF(m."cBundletag", '') IS DISTINCT FROM r.bref;
  SELECT count(*) INTO nChanged FROM _ed_changes;

  IF nChanged > 0 THEN
    INSERT INTO "Batchlog" ("nCaseid", "nSectionid", "cFilename", "cBundleids", "cColumn", "nCreateId", "cStatus", "dUpdateDt")
    VALUES (nCaseid, nSectionid, COALESCE(cSource, 'Edit columns'),
            (SELECT array_agg(DISTINCT fid) FILTER (WHERE fid IS NOT NULL) FROM _ed_changes),
            '["Bundle","cBundletag"],["Tab","cTab"],["Name","cFilename"],["Exhibit no.","cExhibitno"],["Date","dIntrestDt"]',
            nMasterid, 'C', now())
    RETURNING "nBlogid" INTO nBlogid;

    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, c.id, c.label, c.old, c.new, true FROM _ed_changes c WHERE c.col <> 'cBundletag';
    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, b."nBundledetailid", c.label, c.old, c.new, true
      FROM _ed_changes c JOIN "BundleDetail" b ON b."nBundleid" = c.id AND b."cStatus" = 'C'
     WHERE c.col = 'cBundletag';

    UPDATE "BundleDetail" b SET
      "cTab"       = CASE WHEN EXISTS (SELECT 1 FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'cTab')
                          THEN (SELECT c.new FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'cTab') ELSE b."cTab" END,
      "cFilename"  = CASE WHEN EXISTS (SELECT 1 FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'cFilename')
                          THEN (SELECT c.new FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'cFilename') ELSE b."cFilename" END,
      "cExhibitno" = CASE WHEN EXISTS (SELECT 1 FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'cExhibitno')
                          THEN (SELECT c.new FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'cExhibitno') ELSE b."cExhibitno" END,
      "dIntrestDt" = CASE WHEN EXISTS (SELECT 1 FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'dIntrestDt')
                          THEN (SELECT c.new FROM _ed_changes c WHERE c.id = b."nBundledetailid" AND c.col = 'dIntrestDt') ELSE b."dIntrestDt" END,
      "dUpdateDt" = now(), "nUpdateId" = nMasterid
     WHERE b."nBundledetailid" IN (SELECT id FROM _ed_changes WHERE col <> 'cBundletag');

    UPDATE "BundleMaster" m SET "cBundletag" = c.new, "dUpdateDt" = now(), "nUpdateId" = nMasterid
      FROM _ed_changes c WHERE c.col = 'cBundletag' AND m."nBundleid" = c.id;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', b."nBundledetailid", 'cTab', b."cTab", 'cFilename', b."cFilename",
           'cExhibitno', b."cExhibitno", 'dIntrestDt', b."dIntrestDt") ORDER BY r.o), '[]')
    INTO jRowsFiles FROM _ed_rows r JOIN "BundleDetail" b ON b."nBundledetailid" = r.id WHERE r.kind = 'file';
  SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundleid', m."nBundleid", 'cBundletag', m."cBundletag") ORDER BY r.o), '[]')
    INTO jRowsFolders FROM _ed_rows r JOIN "BundleMaster" m ON m."nBundleid" = r.id WHERE r.kind = 'folder';

  OPEN ref FOR
  SELECT 1 AS msg, 'Updated' AS value, nChanged AS "nChanged", nBlogid AS "nBlogid", jRowsFiles AS "jFiles", jRowsFolders AS "jFolders";
  RETURN ref;
END;
$function$;

COMMIT;
