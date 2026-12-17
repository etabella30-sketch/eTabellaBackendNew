-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin > Case > Documents: the files behind the figures of the pagination strip (owner 2026-12-07: "once we click,
-- just show the files which are not paginated ... the left-hand side shows the path where it's located").
-- Called by coreapi GET bundles-creations/paginationfiles (BundleCreationService.paginationFiles).
--
-- READ ONLY: the function only reads. Same rules as et_admin_pagination_overview:
--   * Caller must be a super admin ("UserMaster"."isAdmin") or hold the Case Admin role, active, in this case.
--   * The section (nSectionid) must belong to the case (nCaseid).
--   * Listed: live documents ("cStatus" = 'C') of the section that are PDFs and not an index, whose folder still
--     exists; so the lists add up to the figures of et_admin_pagination_overview.
--
-- cState: 'unnumbered' = no pagination yet (nUnnumbered, includes those without a tab);
--         'notab'      = no tab reference (nNoTab: cannot be paginated).
-- nLimit: at most this many rows (1..1000, default 500), in natural tab order ("sorted_tab": A2 before A10), then name.
--
-- Answer: one row per file: msg 1, nTotal (all matches, not only the rows sent), nBundledetailid, nBundleid,
-- cFilename, cTab, cPage, jPath (json array [{id, name}] of the folders from the section's top folder down to the
-- file's folder; [] for a file at the top of the section). No match: no rows.
--
-- Changes: CREATE of one NEW function, public.et_admin_pagination_files(json, refcursor). No table, column, index,
-- trigger or grant is touched.
-- ROLLBACK: DROP FUNCTION public.et_admin_pagination_files(json, refcursor);
-- Test: dev_etabella_tech_uuid_2026-12-07_admin_pagination_files_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admin_pagination_files(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  nMasterid uuid; nCaseid uuid; nSectionid uuid; cState text; nLimit int;
BEGIN
  nMasterid  := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  nCaseid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
  cState     := coalesce(parameter ->> 'cState', '');
  nLimit     := least(greatest(coalesce(NULLIF(parameter ->> 'nLimit', '')::int, 500), 1), 1000);

  IF nMasterid IS NULL OR nCaseid IS NULL OR nSectionid IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Case and section are required' AS value;
    RETURN ref;
  END IF;

  IF cState NOT IN ('unnumbered', 'notab') THEN
    OPEN ref FOR SELECT -1 AS msg, 'Unknown list' AS value;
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
    WITH RECURSIVE pdf AS (
      SELECT bd."nBundledetailid", bd."nBundleid", bd."cFilename", bd."cTab", bd."cPage", bd.sorted_tab
        FROM "BundleDetail" bd
        LEFT JOIN "BundleMaster" b ON b."nBundleid" = bd."nBundleid"
       WHERE bd."nSectionid" = nSectionid
         AND bd."cStatus" = 'C'
         AND upper(bd."cFiletype") = 'PDF'
         AND coalesce(bd."cIsindex", false) = false
         AND (bd."nBundleid" IS NULL OR b."nBundleid" IS NOT NULL)
         AND CASE cState
               WHEN 'unnumbered' THEN coalesce(bd."cRefpage", '') = ''
               ELSE coalesce(trim(bd."cTab"), '') = ''
             END
    ),
    picked AS (
      SELECT p.*, count(*) OVER () AS total
        FROM pdf p
       ORDER BY coalesce(trim(p."cTab"), '') = '', p.sorted_tab, p."cTab", p."cFilename", p."nBundledetailid"
       LIMIT nLimit
    ),
    -- the folders above each listed file, its own folder first (depth 0); stops at 50 levels
    up AS (
      SELECT f."nBundledetailid", bm."nBundleid", bm."cBundlename", bm."nParentBundleid", 0 AS depth
        FROM picked f JOIN "BundleMaster" bm ON bm."nBundleid" = f."nBundleid"
      UNION ALL
      SELECT u."nBundledetailid", bm."nBundleid", bm."cBundlename", bm."nParentBundleid", u.depth + 1
        FROM up u JOIN "BundleMaster" bm ON bm."nBundleid" = u."nParentBundleid"
       WHERE u.depth < 50
    ),
    paths AS (
      SELECT "nBundledetailid",
             json_agg(json_build_object('id', "nBundleid", 'name', "cBundlename") ORDER BY depth DESC) AS path
        FROM up GROUP BY "nBundledetailid"
    )
    SELECT 1 AS msg, f.total::int AS "nTotal", f."nBundledetailid", f."nBundleid", f."cFilename", f."cTab", f."cPage",
           coalesce(pa.path, '[]'::json) AS "jPath"
      FROM picked f LEFT JOIN paths pa ON pa."nBundledetailid" = f."nBundledetailid"
     ORDER BY coalesce(trim(f."cTab"), '') = '', f.sorted_tab, f."cTab", f."cFilename", f."nBundledetailid";
  RETURN ref;
END;
$function$;

COMMIT;
