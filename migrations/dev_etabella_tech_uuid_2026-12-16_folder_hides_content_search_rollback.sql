-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_folder_hides_content_search.sql (finding S2 Phase 2 part 3).
-- NOT APPLIED anywhere but scratch copies. Production needs the owner's yes on this exact script.
-- Puts back production's elastic.et_advance_search of 2026-12-16 unchanged (function body only, no table, no row).
-- Run it before the doc-open rollback. Re-runnable. On production it refuses unless the body is the one before or
-- the migration's own (md5 of pg_get_functiondef with carriage returns removed):
--   elastic.et_advance_search(json,refcursor)    before 85f8241a864ffd08e30dd890a881cb02  after 635c462ff875752080375f19a056c1b1
-- The test of the migration also uses this script to put production's state in its scratch database.
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') AND current_database() NOT LIKE 'etabella\_scratch\_s2%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF current_database() = 'etabella_tech_uuid' THEN
    IF md5(replace(pg_get_functiondef('elastic.et_advance_search(json,refcursor)'::regprocedure), chr(13), '')) NOT IN ('85f8241a864ffd08e30dd890a881cb02', '635c462ff875752080375f19a056c1b1') THEN
      RAISE EXCEPTION 'elastic.et_advance_search(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
  END IF;
END $guard$;

CREATE OR REPLACE FUNCTION elastic.et_advance_search(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nCaseid    uuid;
    nMasterid  uuid;
    nSectionid uuid;
    jFiles     jsonb;
BEGIN
    nCaseid    := (parameter ->> 'nCaseid')::uuid;
    nMasterid  := (parameter ->> 'nMasterid')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    jFiles     := parameter ->> 'jFiles';

    OPEN ref FOR
        WITH dts AS (
            SELECT * FROM jsonb_to_recordset(jFiles)
              AS ("nBundledetailid" uuid, "matches" int)
        ), tbl AS (
            SELECT
                b."nBundledetailid",
                b."cTab",
                b."cExhibitno",
                b."cFilename" AS "cName",
                b."cPath",
                COALESCE(b."cRefpage", b."cPage") AS "cPage",
                b."cFiletype",
                b."dIntrestDt",
                b."sorted_tab",
                b."start_date",
                b."end_date",
                t."matches",
				bm."cBundletag"
            FROM "BundleDetail" b
            JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
            JOIN dts t ON t."nBundledetailid" = b."nBundledetailid"
			left join "BundleMaster" bm on bm."nBundleid" = b."nBundleid"
			WHERE b."cStatus" = 'C'
              AND s."nCaseid" = nCaseid
              AND CASE WHEN nSectionid IS NOT NULL
                       THEN b."nSectionid" = nSectionid
                       ELSE TRUE
                  END
        )
        SELECT
            t."nBundledetailid",
            t."cTab",
            t."cExhibitno",
            t."cName",
            t."cPath",
            t."cPage",
            t."cFiletype",
			t."cBundletag"
        FROM tbl t
        ORDER BY t.matches DESC;

    RETURN ref;
END;
$function$;

COMMIT;
