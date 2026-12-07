-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: page-numbering overview of one section (pagination Phase 1, 2026-12-07).
-- Called by coreapi GET bundles/paginationoverview (BundleCreationService.paginationOverview).
--
-- READ ONLY: the function only counts. It writes nothing (unlike et_activity_paginate_scan, which logs every call).
--   * Caller must be a super admin ("UserMaster"."isAdmin") or hold the Case Admin role, active, in this case
--     (the people who may number pages). Anyone else gets msg -1 and no figures.
--   * The section (nSectionid) must belong to the case (nCaseid).
--   * Counted: live documents ("cStatus" = 'C') of the section that are PDFs and not an index, whose folder still
--     exists (same rule as et_activity_paginate_scan / et_pagination_nonpaginate_filedata).
--
-- Answer (one row): msg 1, nPdf, nNumbered (cRefpage set), nUnnumbered, nNoTab (no tab reference: the stamper skips
-- them), nReady (no numbers yet but a tab: what "Whole section" would number), nNoPages (page count unknown).
--
-- Changes: CREATE of one NEW function, public.et_admin_pagination_overview(json, refcursor). No table, column, index,
-- trigger or grant is touched.
-- ROLLBACK: DROP FUNCTION public.et_admin_pagination_overview(json, refcursor);
-- Test: dev_etabella_tech_uuid_2026-12-07_admin_pagination_overview_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_pagination_overview(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  nMasterid uuid; nCaseid uuid; nSectionid uuid;
BEGIN
  nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;

  IF nMasterid IS NULL OR nCaseid IS NULL OR nSectionid IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Case and section are required' AS value;
    RETURN ref;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM "UserMaster" WHERE "nUserid" = nMasterid AND "isAdmin" = true)
     AND NOT EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nUserid" = nMasterid AND tr."nCaseid" = nCaseid
                     AND tr."nRoleid" = caseAdminRole AND tr."cStatus" = 'A') THEN
    OPEN ref FOR SELECT -1 AS msg, 'Only a Case Admin can see the page numbering of this case' AS value;
    RETURN ref;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM "SectionMaster" WHERE "nSectionid" = nSectionid AND "nCaseid" = nCaseid) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Section not found in this case' AS value;
    RETURN ref;
  END IF;

  OPEN ref FOR
    WITH pdf AS (
      SELECT coalesce(bd."cRefpage", '') <> '' AS numbered,
             coalesce(trim(bd."cTab"), '') <> '' AS has_tab,
             coalesce(bd."cPage", '') <> '' AS has_pages
        FROM "BundleDetail" bd
        LEFT JOIN "BundleMaster" b ON b."nBundleid" = bd."nBundleid"
       WHERE bd."nSectionid" = nSectionid
         AND bd."cStatus" = 'C'
         AND upper(bd."cFiletype") = 'PDF'
         AND coalesce(bd."cIsindex", false) = false
         AND (bd."nBundleid" IS NULL OR b."nBundleid" IS NOT NULL)
    )
    SELECT 1 AS msg,
           count(*)::int                                           AS "nPdf",
           count(*) FILTER (WHERE numbered)::int                   AS "nNumbered",
           count(*) FILTER (WHERE NOT numbered)::int               AS "nUnnumbered",
           count(*) FILTER (WHERE NOT has_tab)::int                AS "nNoTab",
           count(*) FILTER (WHERE NOT numbered AND has_tab)::int   AS "nReady",
           count(*) FILTER (WHERE NOT has_pages)::int              AS "nNoPages"
      FROM pdf;
  RETURN ref;
END;
$function$;

COMMIT;
