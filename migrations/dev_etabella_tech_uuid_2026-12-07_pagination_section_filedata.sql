-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents, toolbar "Pagination" > "Whole section" (2026-12-07, option B): paginate every PDF of one
-- section with the settings the user chose in the Pagination dialog. Called by the pagination app,
-- POST paginationdata/paginationSection (PaginationdataService.getSectionData).
--
-- NEW function public.et_pagination_section_filedata(json, refcursor). The existing whole-section function
-- et_pagination_nonpaginate_filedata (default style, unnumbered files only) is NOT changed; its callers keep working.
--
-- Parameters (json):
--   nMasterid, nCaseid, nSectionid  required; the section must belong to the case. (The app's Case Admin guard has
--                                   already checked the caller.)
--   jPagination                     stamp style; only fs, ft, fc, bc, cb, position, isHide are kept, on top of the
--                                   default style.
--   bOwnpages                       true (default): every file gets its own pages, 1 to its last page.
--                                   false: one continuous run over the section in tab order, from nStart.
--   nStart                          first number of a continuous run (1 .. 1000000, default 1).
--   bIncludenumbered                true: files that already have pagination are paginated again.
--                                   false (default): only files without pagination.
--                                   A continuous run always includes every file, so its numbers follow on without gaps.
--
-- Files: live ("cStatus" 'C') PDFs of the section, not an index, with a tab reference and a known page count
-- ("1-<n>"), whose folder still exists (same rule as et_admin_pagination_overview).
--
-- Writes exactly what et_pagination_nonpaginate_filedata writes: one "Paginationtask" row, its "PTaskDetail" rows and
-- one "UserLog" row. "BundleDetail"."cRefpage" is only written later, file by file, when the stamper has finished
-- (et_pagination_update_progress), as for every other pagination run.
--
-- Answer: the same row as et_pagination_nonpaginate_filedata (msg 1, jsonData, nPtaskid, jUsers, ...), or
-- msg -1 and value with the reason.
--
-- ROLLBACK: DROP FUNCTION public.et_pagination_section_filedata(json, refcursor);
-- Test: dev_etabella_tech_uuid_2026-12-07_pagination_section_filedata_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_pagination_section_filedata(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  defaultStyle constant jsonb := '{"fs":"16","ft":"arial","fc":"#000","bc":"#fff","cb":"#ffffff00","position":"BR","isHide":false}';
  nMasterid uuid; nCaseid uuid; nSectionid uuid;
  jPagination jsonb; given jsonb;
  bOwnpages boolean; bIncludenumbered boolean; nStart bigint;
  jsonData jsonb; jIds jsonb; jUsers jsonb;
  nPtaskid uuid; nLogid uuid;
BEGIN
  BEGIN
    nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    OPEN ref FOR SELECT -1 AS msg, 'Case, section or user is not valid' AS value;
    RETURN ref;
  END;
  IF nMasterid IS NULL OR nCaseid IS NULL OR nSectionid IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Case, section and user are required' AS value;
    RETURN ref;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM "SectionMaster" WHERE "nSectionid" = nSectionid AND "nCaseid" = nCaseid) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Section not found in this case' AS value;
    RETURN ref;
  END IF;

  bOwnpages := coalesce(NULLIF(parameter ->> 'bOwnpages', '')::boolean, true);
  bIncludenumbered := coalesce(NULLIF(parameter ->> 'bIncludenumbered', '')::boolean, false) OR NOT bOwnpages;
  IF bOwnpages THEN
    nStart := 1;
  ELSE
    nStart := CASE WHEN (parameter ->> 'nStart') ~ '^[0-9]{1,7}$' THEN (parameter ->> 'nStart')::bigint END;
    IF nStart IS NULL OR nStart < 1 OR nStart > 1000000 THEN
      OPEN ref FOR SELECT -1 AS msg, 'The first page number must be a whole number from 1 to 1000000' AS value;
      RETURN ref;
    END IF;
  END IF;

  -- the style: the default, with the known keys the user chose
  given := CASE WHEN json_typeof(parameter -> 'jPagination') = 'object' THEN (parameter -> 'jPagination')::jsonb
                WHEN json_typeof(parameter -> 'jPagination') = 'string' THEN ((parameter ->> 'jPagination')::jsonb)
                ELSE '{}'::jsonb END;
  IF jsonb_typeof(given) <> 'object' THEN given := '{}'::jsonb; END IF;
  SELECT defaultStyle || coalesce(jsonb_object_agg(key, value), '{}'::jsonb) INTO jPagination
    FROM jsonb_each(given)
   WHERE key IN ('fs', 'ft', 'fc', 'bc', 'cb', 'position', 'isHide');

  WITH files AS (
    SELECT bd."nBundledetailid", bd."cTab", bd."cPath", ba."cFVer",
           split_part(bd."cPage", '-', 2)::bigint AS pages,
           row_number() OVER (ORDER BY split_hierarchical_sort_multi(bd."cTab", ARRAY['.', '-']), bd."cTab", bd."cFilename", bd."nBundledetailid") AS rn
      FROM "BundleDetail" bd
      JOIN "BDAttributes" ba ON ba."nBundledetailid" = bd."nBundledetailid"
      LEFT JOIN "BundleMaster" b ON b."nBundleid" = bd."nBundleid"
     WHERE bd."nSectionid" = nSectionid
       AND bd."cStatus" = 'C'
       AND upper(bd."cFiletype") = 'PDF'
       AND coalesce(bd."cIsindex", false) = false
       AND (bd."nBundleid" IS NULL OR b."nBundleid" IS NOT NULL)
       AND coalesce(trim(bd."cTab"), '') <> ''
       AND bd."cPage" ~ '^1-[0-9]{1,6}$'
       AND split_part(bd."cPage", '-', 2)::bigint > 0
       AND (bIncludenumbered OR coalesce(bd."cRefpage", '') = '')
  ), numbered AS (
    SELECT f.*,
           nStart + coalesce(sum(pages) OVER (ORDER BY rn ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS first_no
      FROM files f
  )
  SELECT jsonb_agg(jsonb_build_object(
           'nID', "nBundledetailid", 'cTab', "cTab", 'cPath', "cPath",
           'cRefpage', CASE WHEN bOwnpages THEN '1-' || pages ELSE first_no || '-' || (first_no + pages - 1) END,
           'jPagination', jPagination, 'cPTab', '', 'nPStart', 0, 'cFVer', "cFVer") ORDER BY rn),
         jsonb_agg("nBundledetailid" ORDER BY rn)
    INTO jsonData, jIds
    FROM numbered;

  IF coalesce(jsonb_array_length(jsonData), 0) = 0 THEN
    OPEN ref FOR SELECT -1 AS msg,
      CASE WHEN bIncludenumbered THEN 'No PDF with a tab reference and pages to paginate in this section'
           ELSE 'Every PDF with a tab reference in this section already has pagination' END AS value;
    RETURN ref;
  END IF;

  -- the same files with the same numbers and style already waiting: refused (other numbers are another run)
  IF EXISTS (SELECT 1 FROM "Paginationtask" p
              WHERE p."cStatus" = 'P' AND p."nCaseid" = nCaseid AND p."jIds" = jIds AND p."jsonData" = jPagination
                AND (SELECT string_agg(d."nID"::text || '=' || coalesce(d."cRefpage", ''), ',' ORDER BY d."nID"::text)
                       FROM "PTaskDetail" d WHERE d."nPtaskid" = p."nPtaskid")
                  = (SELECT string_agg((e ->> 'nID') || '=' || (e ->> 'cRefpage'), ',' ORDER BY e ->> 'nID')
                       FROM jsonb_array_elements(jsonData) e)) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Pagination already in queue' AS value;
    RETURN ref;
  END IF;

  INSERT INTO "Paginationtask" ("nUserid", "nCaseid", "nNooffile", "nNoofcomp", "nStartBDid", "cStatus", "dCreateDt", "jIds", "jsonData")
  VALUES (nMasterid, nCaseid, jsonb_array_length(jsonData), 0, ((jsonData -> 0) ->> 'nID')::uuid, 'P', now(), jIds, jPagination)
  RETURNING "nPtaskid" INTO nPtaskid;

  INSERT INTO "PTaskDetail" ("nPtaskid", "nID", "cTab", "cRefpage")
  SELECT nPtaskid, (e ->> 'nID')::uuid, e ->> 'cTab', e ->> 'cRefpage' FROM jsonb_array_elements(jsonData) e;

  -- who hears the progress: the user who started it, super admins, and the case's active Case Admins
  SELECT jsonb_agg(DISTINCT u) INTO jUsers FROM (
    SELECT nMasterid AS u
    UNION SELECT "nUserid" FROM "UserMaster" WHERE "isAdmin" = true
    UNION SELECT "nUserid" FROM "TeamRelation" WHERE "nCaseid" = nCaseid AND "nRoleid" = caseAdminRole AND "cStatus" = 'A'
  ) x WHERE u IS NOT NULL;

  INSERT INTO "UserLog" ("nLCatid", "nUserid", "jOther") VALUES (25, nMasterid, parameter::jsonb) RETURNING "nLogid" INTO nLogid;

  OPEN ref FOR
    SELECT nStart AS "nStartpage", jUsers AS "jUsers", 1 AS msg, jsonData AS "jsonData", true AS "isPagination",
           nPtaskid AS "nPtaskid", nCaseid AS "nCaseid", nLogid AS "nLogid";
  RETURN ref;
END;
$function$;

COMMIT;
