-- =====================================================================================================================
-- APPLIED to etabella_tech_uuid 2026-12-14 21:06 IST with the owner's approval of this exact script
-- (md5 of pg_get_functiondef before 612cc831b9bf0be83ddcac12c60caf48, after c11f08eacfaa6639b3cfb48ba69250c5).
--
-- Admin > Case > Documents: batch file in Excel (owner 2026-12-14, as 2.0's Download / Upload Batch File).
-- Replaces the body of public.et_admin_update_bundle_details(json, refcursor) of 2026-12-07 ("Edit columns"; md5 of
-- pg_get_functiondef on etabella_tech_uuid and on the isolated stack 2026-12-14: 612cc831b9bf0be83ddcac12c60caf48) so a
-- batch file can save Description and Author too, and up to 3,000 rows at once (the most files one batch file holds).
-- Called by coreapi POST bundles-creations/updatedetails (BundleCreationService.updateFileDetails).
--
-- Parameter: {nMasterid, nCaseid, nSectionid, cSource?,
--             jFiles:   [{nBundledetailid, cTab?, cFilename?, cExhibitno?, dIntrestDt?, cDescription?, cAuthor?}],
--             jFolders: [{nBundleid, cBundletag}]}             a key left out = not changed; the Bundle column = folder reference
-- Arrays may come as JSON text (coreapi) or as JSON arrays.
--
-- What changes from 2026-12-07 (everything else is as it was):
--   * cDescription (BundleDetail."cDesc", at most 1000 characters, the column size) and cAuthor (BundleDetail."cAuthor",
--     at most 250) may be sent; blank clears them (NULL), as Tab, Exhibit no. and Date. A Description that changes is
--     also written to "BDAttributes"."cDescription" of that file, as the one-file edit (et_admin_update_bundledetail)
--     does. The "sorted_description" / "sorted_author" columns are generated, so they follow by themselves.
--   * 1..3000 rows in all (was 500).
--   * Both are logged as the other columns: "BatchlogDetail" rows 'Description' / 'Author'; "Batchlog"."cColumn" names
--     them too.
--   * The name clash check and the update are written set-based (same rules), so 3,000 rows stay quick.
--   * Its temporary tables are named _ed2_rows / _ed2_changes (new shapes; the old _ed_* names are not reused).
--
-- Changes: CREATE OR REPLACE of the one existing function. No table, column, index, trigger or grant is touched, and
-- nothing is written when it is replaced. It only writes when called.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-14_batch_file_details_rollback.sql (puts the 2026-12-07 body back; values
--           saved meanwhile stay, their old values are in "BatchlogDetail").
-- Test: dev_etabella_tech_uuid_2026-12-14_batch_file_details_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_update_bundle_details(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  maxItems constant int := 3000;
  zero constant uuid := '00000000-0000-0000-0000-000000000000';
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
  CREATE TEMP TABLE IF NOT EXISTS _ed2_rows (
    o int, kind text, id uuid,
    has_tab boolean, tab text, has_name boolean, name text, has_exh boolean, exh text, has_dt boolean, dt text,
    has_desc boolean, descr text, has_auth boolean, auth text,
    has_bref boolean, bref text
  ) ON COMMIT DROP;
  TRUNCATE _ed2_rows;  -- the session's own temp table of this call, never a real table

  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ed2_rows
      SELECT o, 'file', NULLIF(e ->> 'nBundledetailid', '')::uuid,
             e ? 'cTab', NULLIF(btrim(e ->> 'cTab'), ''),
             e ? 'cFilename', NULLIF(btrim(e ->> 'cFilename'), ''),
             e ? 'cExhibitno', NULLIF(btrim(e ->> 'cExhibitno'), ''),
             e ? 'dIntrestDt', NULLIF(btrim(e ->> 'dIntrestDt'), ''),
             e ? 'cDescription', NULLIF(btrim(e ->> 'cDescription'), ''),
             e ? 'cAuthor', NULLIF(btrim(e ->> 'cAuthor'), ''),
             false, NULL
        FROM jsonb_array_elements(jFiles) WITH ORDINALITY AS x(e, o);
      INSERT INTO _ed2_rows
      SELECT 100000 + o, 'folder', NULLIF(e ->> 'nBundleid', '')::uuid,
             false, NULL, false, NULL, false, NULL, false, NULL, false, NULL, false, NULL,
             e ? 'cBundletag', NULLIF(btrim(e ->> 'cBundletag'), '')
        FROM jsonb_array_elements(jFolders) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A row of the list is not valid.';
    END;
  END IF;

  IF cRefusal IS NULL THEN
    IF EXISTS (SELECT 1 FROM _ed2_rows WHERE id IS NULL) THEN
      cRefusal := 'A row of the list has no id.';
    ELSIF (SELECT count(DISTINCT (kind, id)) FROM _ed2_rows) <> nItems THEN
      cRefusal := 'The same file or folder is listed more than once.';
    ELSIF EXISTS (SELECT 1 FROM _ed2_rows WHERE has_name AND name IS NULL) THEN
      cRefusal := 'A file name cannot be empty.';
    ELSIF EXISTS (SELECT 1 FROM _ed2_rows WHERE has_name AND name ~ '[/\\]') THEN
      cRefusal := 'A file name cannot contain / or \.';
    ELSIF EXISTS (SELECT 1 FROM _ed2_rows WHERE has_bref AND bref IS NULL) THEN
      cRefusal := 'A folder reference cannot be empty.';
    ELSE
      SELECT c INTO cRefusal FROM (
        SELECT 1 AS k, 'Bundle can have at most 50 characters.' AS c FROM _ed2_rows WHERE length(bref) > 50
        UNION ALL SELECT 2, 'Tab can have at most 50 characters.' FROM _ed2_rows WHERE length(tab) > 50
        UNION ALL SELECT 3, 'Name can have at most 500 characters.' FROM _ed2_rows WHERE length(name) > 500
        UNION ALL SELECT 4, 'Exhibit no. can have at most 100 characters.' FROM _ed2_rows WHERE length(exh) > 100
        UNION ALL SELECT 5, 'Date can have at most 250 characters.' FROM _ed2_rows WHERE length(dt) > 250
        UNION ALL SELECT 6, 'Description can have at most 1000 characters.' FROM _ed2_rows WHERE length(descr) > 1000
        UNION ALL SELECT 7, 'Author can have at most 250 characters.' FROM _ed2_rows WHERE length(auth) > 250
      ) t ORDER BY k LIMIT 1;
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- Lock the rows so the old values logged are the ones overwritten.
    PERFORM 1 FROM "BundleDetail" b WHERE b."nBundledetailid" IN (SELECT id FROM _ed2_rows WHERE kind = 'file') FOR UPDATE;
    PERFORM 1 FROM "BundleMaster" m WHERE m."nBundleid" IN (SELECT id FROM _ed2_rows WHERE kind = 'folder') FOR UPDATE;
    SELECT count(*) INTO nCount FROM _ed2_rows r WHERE r.kind = 'file' AND NOT EXISTS (
      SELECT 1 FROM "BundleDetail" b WHERE b."nBundledetailid" = r.id AND b."nSectionid" = nSectionid AND b."cStatus" = 'C');
    IF nCount > 0 THEN
      cRefusal := format('%s file(s) are not in this section. Nothing was saved.', nCount);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    SELECT count(*) INTO nCount FROM _ed2_rows r WHERE r.kind = 'folder' AND NOT EXISTS (
      SELECT 1 FROM "BundleMaster" m WHERE m."nBundleid" = r.id AND m."nSectionid" = nSectionid);
    IF nCount > 0 THEN
      cRefusal := format('%s folder(s) are not in this section. Nothing was saved.', nCount);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- the names every live document of the touched folders would have after the save (fk: the folder, zero = none)
    WITH renamed AS (
      SELECT COALESCE(b."nBundleid", zero) AS fk, r.id, r.name FROM _ed2_rows r JOIN "BundleDetail" b ON b."nBundledetailid" = r.id
       WHERE r.kind = 'file' AND r.has_name AND r.name IS DISTINCT FROM b."cFilename"),
    touched AS (SELECT DISTINCT fk FROM renamed),
    final AS (
      SELECT b."nBundledetailid" AS id, t.fk, COALESCE(n.name, b."cFilename") AS name, n.id IS NOT NULL AS changed
        FROM "BundleDetail" b
        JOIN touched t ON t.fk = COALESCE(b."nBundleid", zero)
        LEFT JOIN renamed n ON n.id = b."nBundledetailid"
       WHERE b."nSectionid" = nSectionid AND b."cStatus" = 'C'),
    clash AS (SELECT fk, lower(btrim(name)) AS lname FROM final GROUP BY 1, 2 HAVING count(*) > 1)
    SELECT string_agg(DISTINCT f.name, ', ') INTO cName
      FROM final f JOIN clash c ON c.fk = f.fk AND c.lname = lower(btrim(f.name))
     WHERE f.changed;
    IF cName IS NOT NULL THEN
      cRefusal := format('Another file in the same folder already has this name: %s. Nothing was saved.', cName);
    END IF;
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  -- the cells that really change
  CREATE TEMP TABLE IF NOT EXISTS _ed2_changes (id uuid, fid uuid, col text, label text, old text, new text) ON COMMIT DROP;
  TRUNCATE _ed2_changes;
  INSERT INTO _ed2_changes
  SELECT b."nBundledetailid", b."nBundleid", v.col, v.label, v.old, v.new
    FROM _ed2_rows r JOIN "BundleDetail" b ON b."nBundledetailid" = r.id
   CROSS JOIN LATERAL (VALUES
     (r.has_tab,  'cTab',       'Tab',         b."cTab",       r.tab),
     (r.has_name, 'cFilename',  'Name',        b."cFilename",  r.name),
     (r.has_exh,  'cExhibitno', 'Exhibit no.', b."cExhibitno", r.exh),
     (r.has_dt,   'dIntrestDt', 'Date',        b."dIntrestDt", r.dt),
     (r.has_desc, 'cDesc',      'Description', b."cDesc",      r.descr),
     (r.has_auth, 'cAuthor',    'Author',      b."cAuthor",    r.auth)) AS v(sent, col, label, old, new)
   WHERE r.kind = 'file' AND v.sent AND NULLIF(v.old, '') IS DISTINCT FROM v.new;
  INSERT INTO _ed2_changes
  SELECT m."nBundleid", m."nBundleid", 'cBundletag', 'Bundle', m."cBundletag", r.bref
    FROM _ed2_rows r JOIN "BundleMaster" m ON m."nBundleid" = r.id
   WHERE r.kind = 'folder' AND r.has_bref AND NULLIF(m."cBundletag", '') IS DISTINCT FROM r.bref;
  SELECT count(*) INTO nChanged FROM _ed2_changes;

  IF nChanged > 0 THEN
    INSERT INTO "Batchlog" ("nCaseid", "nSectionid", "cFilename", "cBundleids", "cColumn", "nCreateId", "cStatus", "dUpdateDt")
    VALUES (nCaseid, nSectionid, COALESCE(cSource, 'Edit columns'),
            (SELECT array_agg(DISTINCT fid) FILTER (WHERE fid IS NOT NULL) FROM _ed2_changes),
            '["Bundle","cBundletag"],["Tab","cTab"],["Name","cFilename"],["Exhibit no.","cExhibitno"],["Date","dIntrestDt"],["Description","cDesc"],["Author","cAuthor"]',
            nMasterid, 'C', now())
    RETURNING "nBlogid" INTO nBlogid;

    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, c.id, c.label, c.old, c.new, true FROM _ed2_changes c WHERE c.col <> 'cBundletag';
    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, b."nBundledetailid", c.label, c.old, c.new, true
      FROM _ed2_changes c JOIN "BundleDetail" b ON b."nBundleid" = c.id AND b."cStatus" = 'C'
     WHERE c.col = 'cBundletag';

    -- one row per changed file, a column per field (has_x = it changes, x = its new value, NULL = cleared)
    UPDATE "BundleDetail" b SET
      "cTab"       = CASE WHEN p.has_tab  THEN p.tab  ELSE b."cTab"       END,
      "cFilename"  = CASE WHEN p.has_name THEN p.name ELSE b."cFilename"  END,
      "cExhibitno" = CASE WHEN p.has_exh  THEN p.exh  ELSE b."cExhibitno" END,
      "dIntrestDt" = CASE WHEN p.has_dt   THEN p.dt   ELSE b."dIntrestDt" END,
      "cDesc"      = CASE WHEN p.has_desc THEN p.descr ELSE b."cDesc"     END,
      "cAuthor"    = CASE WHEN p.has_auth THEN p.auth ELSE b."cAuthor"    END,
      "dUpdateDt" = now(), "nUpdateId" = nMasterid
      FROM (SELECT c.id,
                   bool_or(c.col = 'cTab') AS has_tab,        max(c.new) FILTER (WHERE c.col = 'cTab') AS tab,
                   bool_or(c.col = 'cFilename') AS has_name,  max(c.new) FILTER (WHERE c.col = 'cFilename') AS name,
                   bool_or(c.col = 'cExhibitno') AS has_exh,  max(c.new) FILTER (WHERE c.col = 'cExhibitno') AS exh,
                   bool_or(c.col = 'dIntrestDt') AS has_dt,   max(c.new) FILTER (WHERE c.col = 'dIntrestDt') AS dt,
                   bool_or(c.col = 'cDesc') AS has_desc,      max(c.new) FILTER (WHERE c.col = 'cDesc') AS descr,
                   bool_or(c.col = 'cAuthor') AS has_auth,    max(c.new) FILTER (WHERE c.col = 'cAuthor') AS auth
              FROM _ed2_changes c WHERE c.col <> 'cBundletag' GROUP BY c.id) p
     WHERE b."nBundledetailid" = p.id;

    -- as the one-file edit does (et_admin_update_bundledetail)
    UPDATE "BDAttributes" a SET "cDescription" = c.new
      FROM _ed2_changes c WHERE c.col = 'cDesc' AND a."nBundledetailid" = c.id;

    UPDATE "BundleMaster" m SET "cBundletag" = c.new, "dUpdateDt" = now(), "nUpdateId" = nMasterid
      FROM _ed2_changes c WHERE c.col = 'cBundletag' AND m."nBundleid" = c.id;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundledetailid', b."nBundledetailid", 'cTab', b."cTab", 'cFilename', b."cFilename",
           'cExhibitno', b."cExhibitno", 'dIntrestDt', b."dIntrestDt", 'cDescription', b."cDesc", 'cAuthor', b."cAuthor") ORDER BY r.o), '[]')
    INTO jRowsFiles FROM _ed2_rows r JOIN "BundleDetail" b ON b."nBundledetailid" = r.id WHERE r.kind = 'file';
  SELECT COALESCE(jsonb_agg(jsonb_build_object('nBundleid', m."nBundleid", 'cBundletag', m."cBundletag") ORDER BY r.o), '[]')
    INTO jRowsFolders FROM _ed2_rows r JOIN "BundleMaster" m ON m."nBundleid" = r.id WHERE r.kind = 'folder';

  OPEN ref FOR
  SELECT 1 AS msg, 'Updated' AS value, nChanged AS "nChanged", nBlogid AS "nBlogid", jRowsFiles AS "jFiles", jRowsFolders AS "jFolders";
  RETURN ref;
END;
$function$;

COMMIT;
