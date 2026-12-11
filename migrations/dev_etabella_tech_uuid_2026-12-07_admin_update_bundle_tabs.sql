-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: save many tab references at once (inline "Edit tabs" and the Excel upload), 2026-12-07.
-- Called by coreapi POST bundles-creations/updatetabs (BundleCreationService.updateFileTabs).
--
-- What the function does, all in the caller's one transaction (any refusal changes nothing):
--   * Caller must be a super admin ("UserMaster"."isAdmin") or hold the Case Admin role, active, in this case.
--     (coreapi checks this too; the function does not trust it.)
--   * The folder (nSectionid) must belong to the case (nCaseid).
--   * The list: 1..500 rows {nBundledetailid, cTab}; no document twice; cTab at most 50 characters after trimming.
--   * Every document must be a live document ("cStatus" = 'C') of that folder, else the whole list is refused.
--   * cTab is trimmed; blank means "no tab" (NULL). Only rows whose value really changes are written.
--   * Every change is logged first: one "Batchlog" row (cStatus 'C', cColumn '["Tab","cTab"]', cFilename = cSource or
--     'Edit tabs') and one "BatchlogDetail" row per document (old_value, new_value), so a save can be traced/undone.
--
-- Changes: CREATE of one NEW function, public.et_admin_update_bundle_tabs(json, refcursor). No table, column, index,
-- trigger or grant is touched, and nothing is written when it is created. It only writes when called.
-- Side effect to know: legacy et_batchfile_columns pre-selects the columns of the caller's last "Batchlog" row of a
-- folder, so after a tab save the legacy batch file dialog would pre-select only "Tab" for that user and folder.
--
-- ROLLBACK: DROP FUNCTION public.et_admin_update_bundle_tabs(json, refcursor);  (new function; nothing else to undo.
--           Tab values it saved stay; their old values are in "BatchlogDetail".)
-- Test: dev_etabella_tech_uuid_2026-12-07_admin_update_bundle_tabs_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_update_bundle_tabs(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  maxItems constant int := 500;
  maxTab constant int := 50;
  nMasterid uuid; nCaseid uuid; nSectionid uuid; cSource text; jTabs jsonb;
  nItems int; nDistinct int; nNoId int; nTooLong int; nOutside int; nChanged int := 0;
  ids uuid[]; tabs text[]; jChanges jsonb; jRows jsonb;
  nBlogid uuid;
  cRefusal text;
BEGIN
  BEGIN
    nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    cSource    := NULLIF(btrim(parameter ->> 'cSource'), '');
    -- coreapi sends arrays as a JSON string inside the parameter; accept a plain array too.
    jTabs := CASE WHEN json_typeof(parameter -> 'jTabs') = 'string' THEN (parameter ->> 'jTabs')::jsonb
                  ELSE (parameter -> 'jTabs')::jsonb END;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;

  IF cRefusal IS NULL AND (nMasterid IS NULL OR nCaseid IS NULL OR nSectionid IS NULL) THEN
    cRefusal := 'The case, the folder or the user is missing.';
  END IF;

  IF cRefusal IS NULL AND NOT (
       EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true)
    OR EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = nMasterid
                 AND tr."nRoleid" = caseAdminRole AND tr."cStatus" = 'A')) THEN
    cRefusal := 'Case Admin rights required.';
  END IF;

  IF cRefusal IS NULL AND NOT EXISTS (SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = nSectionid AND s."nCaseid" = nCaseid) THEN
    cRefusal := 'This folder is not in this case.';
  END IF;

  IF cRefusal IS NULL AND (jTabs IS NULL OR jsonb_typeof(jTabs) <> 'array') THEN
    cRefusal := 'The list of tab references is missing.';
  END IF;

  IF cRefusal IS NULL THEN
    nItems := jsonb_array_length(jTabs);
    IF nItems < 1 OR nItems > maxItems THEN
      cRefusal := format('Send between 1 and %s documents at a time.', maxItems);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    BEGIN
      SELECT array_agg((e ->> 'nBundledetailid')::uuid ORDER BY o), array_agg(NULLIF(btrim(e ->> 'cTab'), '') ORDER BY o)
        INTO ids, tabs
        FROM jsonb_array_elements(jTabs) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'A row of the list is not a document id with a tab reference.';
    END;
  END IF;

  IF cRefusal IS NULL THEN
    SELECT count(DISTINCT i), count(*) FILTER (WHERE i IS NULL), count(*) FILTER (WHERE length(t) > maxTab)
      INTO nDistinct, nNoId, nTooLong FROM unnest(ids, tabs) AS u(i, t);
    IF nNoId > 0 THEN
      cRefusal := 'A row of the list has no document id.';
    ELSIF nDistinct <> nItems THEN
      cRefusal := 'The same document is listed more than once.';
    ELSIF nTooLong > 0 THEN
      cRefusal := format('%s tab reference(s) are longer than %s characters.', nTooLong, maxTab);
    END IF;
  END IF;

  IF cRefusal IS NULL THEN
    -- Lock the documents so the old values logged are the ones overwritten.
    PERFORM 1 FROM "BundleDetail" b WHERE b."nBundledetailid" = ANY (ids) FOR UPDATE;
    SELECT count(*) INTO nOutside FROM unnest(ids) AS u(i)
     WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" b
                        WHERE b."nBundledetailid" = u.i AND b."nSectionid" = nSectionid AND b."cStatus" = 'C');
    IF nOutside > 0 THEN
      cRefusal := format('%s document(s) are not in this folder. Nothing was saved.', nOutside);
    END IF;
  END IF;

  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', b."nBundledetailid", 'bundle', b."nBundleid", 'old', b."cTab", 'new', u.t)), '[]')
    INTO jChanges
    FROM unnest(ids, tabs) AS u(i, t) JOIN "BundleDetail" b ON b."nBundledetailid" = u.i
   WHERE NULLIF(b."cTab", '') IS DISTINCT FROM u.t;
  nChanged := jsonb_array_length(jChanges);

  IF nChanged > 0 THEN
    INSERT INTO "Batchlog" ("nCaseid", "nSectionid", "cFilename", "cBundleids", "cColumn", "nCreateId", "cStatus", "dUpdateDt")
    VALUES (nCaseid, nSectionid, COALESCE(cSource, 'Edit tabs'),
            (SELECT array_agg(DISTINCT (c ->> 'bundle')::uuid) FILTER (WHERE c ->> 'bundle' IS NOT NULL)
               FROM jsonb_array_elements(jChanges) c),
            '["Tab","cTab"]', nMasterid, 'C', now())
    RETURNING "nBlogid" INTO nBlogid;

    INSERT INTO "BatchlogDetail" ("nBlogid", "nBundledetailid", column_name, old_value, new_value, "isChange")
    SELECT nBlogid, (c ->> 'id')::uuid, 'Tab', c ->> 'old', c ->> 'new', true FROM jsonb_array_elements(jChanges) c;

    UPDATE "BundleDetail" b SET "cTab" = c ->> 'new'
      FROM jsonb_array_elements(jChanges) c WHERE b."nBundledetailid" = (c ->> 'id')::uuid;
  END IF;

  SELECT jsonb_agg(jsonb_build_object('nBundledetailid', b."nBundledetailid", 'cTab', b."cTab") ORDER BY u.o)
    INTO jRows
    FROM unnest(ids) WITH ORDINALITY AS u(i, o) JOIN "BundleDetail" b ON b."nBundledetailid" = u.i;

  OPEN ref FOR
  SELECT 1 AS msg, 'Updated' AS value, nChanged AS "nChanged", nBlogid AS "nBlogid", jRows AS rows;
  RETURN ref;
END;
$function$;

COMMIT;
