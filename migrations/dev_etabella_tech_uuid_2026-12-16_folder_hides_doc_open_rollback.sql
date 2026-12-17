-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_folder_hides_doc_open.sql (finding S2 Phase 2 part 2).
-- NOT APPLIED anywhere but scratch copies. Production needs the owner's yes on this exact script.
-- 2026-12-16: same guard fix as the migration (a '...'::regprocedure constant for a function that may not exist made
-- a second run fail instead of passing); etabella.s2_prod_guard=on runs the production checks on a scratch copy.
-- FIRST switch DOC_ACCESS_GUARD_ENABLED off (coreapi, realtime-server): without et_can_access_filedata the guard
-- refuses every document.
-- Puts back production's et_individual_doc_info of 2026-12-16 unchanged, then drops the two functions the migration
-- created (et_can_access_filedata, et_doc_visible: functions only, no table, no row). The Phase 1 helpers stay.
-- It refuses while any other function calls et_doc_visible or et_can_access_filedata (the content-search script
-- does): roll that back first.
-- Re-runnable. On production it refuses unless each body is the one before or the migration's own (md5 of
-- pg_get_functiondef with carriage returns removed):
--   public.et_individual_doc_info(json,refcursor)  before 0df06e49791704103938bac78f4b663d  after 587c6ff82e80f743e846bd1e7e18d473
--   public.et_can_access_filedata(json,refcursor)  before (none)                            after 30c406e9fb91e7ad503fcd0d23693cd0
--   public.et_doc_visible(uuid,uuid)               before (none)                            after c62e208012140c5184ead1b3e0ff4450
-- The test of the migration also uses this script to put production's state in its scratch database.
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') AND current_database() NOT LIKE 'etabella\_scratch\_s2%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p
              WHERE p.prosrc ~* 'et_doc_visible|et_can_access_filedata'
                AND p.pronamespace::regnamespace::text NOT LIKE 'pg\_temp%'
                AND p.oid NOT IN (coalesce(to_regprocedure('public.et_can_access_filedata(json,refcursor)')::oid, 0),
                                  coalesce(to_regprocedure('public.et_doc_visible(uuid,uuid)')::oid, 0),
                                  coalesce(to_regprocedure('public.et_individual_doc_info(json,refcursor)')::oid, 0))) THEN
    RAISE EXCEPTION 'Roll back first what uses et_doc_visible / et_can_access_filedata: %; nothing changed.',
      (SELECT string_agg(p.oid::regprocedure::text, ', ') FROM pg_proc p
        WHERE p.prosrc ~* 'et_doc_visible|et_can_access_filedata'
          AND p.pronamespace::regnamespace::text NOT LIKE 'pg\_temp%'
          AND p.oid NOT IN (coalesce(to_regprocedure('public.et_can_access_filedata(json,refcursor)')::oid, 0),
                            coalesce(to_regprocedure('public.et_doc_visible(uuid,uuid)')::oid, 0),
                            coalesce(to_regprocedure('public.et_individual_doc_info(json,refcursor)')::oid, 0)));
  END IF;
  -- production checks; etabella.s2_prod_guard=on runs them on a scratch copy too (tests only: they only add refusals)
  IF current_database() = 'etabella_tech_uuid' OR current_setting('etabella.s2_prod_guard', true) = 'on' THEN
    IF coalesce(md5(replace(pg_get_functiondef(to_regprocedure('public.et_individual_doc_info(json,refcursor)')), chr(13), '')), '(missing)') NOT IN ('0df06e49791704103938bac78f4b663d', '587c6ff82e80f743e846bd1e7e18d473') THEN
      RAISE EXCEPTION 'public.et_individual_doc_info(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
    IF to_regprocedure('public.et_can_access_filedata(json,refcursor)') IS NOT NULL AND md5(replace(pg_get_functiondef(to_regprocedure('public.et_can_access_filedata(json,refcursor)')), chr(13), '')) <> '30c406e9fb91e7ad503fcd0d23693cd0' THEN
      RAISE EXCEPTION 'public.et_can_access_filedata(json,refcursor) exists with a body this script did not write; nothing changed.';
    END IF;
    IF to_regprocedure('public.et_doc_visible(uuid,uuid)') IS NOT NULL AND md5(replace(pg_get_functiondef(to_regprocedure('public.et_doc_visible(uuid,uuid)')), chr(13), '')) <> 'c62e208012140c5184ead1b3e0ff4450' THEN
      RAISE EXCEPTION 'public.et_doc_visible(uuid,uuid) exists with a body this script did not write; nothing changed.';
    END IF;
  END IF;
END $guard$;

CREATE OR REPLACE FUNCTION public.et_individual_doc_info(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid; nBundledetailid uuid;
havePermission boolean;nCaseid uuid;
-- select * from et_individual_doc_info('{""nBundledetailid"":287419,""nUserid"":10}','r');fetch all in ""r""
-- select ""cFilesize"" from ""BundleDetail"" where 
BEGIN
nMasterid := (parameter ->>'nMasterid')::uuid;
nBundledetailid := (parameter ->>'nBundledetailid')::uuid;

	select "isAdmin" into havePermission from "UserMaster" where "nUserid" = nMasterid;
	
 IF NOT havePermission THEN
    SELECT s."nCaseid" INTO nCaseid FROM "SectionMaster" s
    JOIN "BundleDetail" b ON b."nSectionid" = s."nSectionid"
    WHERE b."nBundledetailid" = nBundledetailid;

    havePermission := EXISTS ( SELECT 1 FROM "TeamRelation" WHERE "nCaseid" = nCaseid AND "nUserid" = nMasterid );
  END IF;
	

open ref for
select bm."nBundleid", bm."cBundlename" "cBundle", b."nBundledetailid", b."cFilename", b."cPath", b."cTab",
b."cExhibitno", b."cFiletype", "cPage", "cRefpage", at."nRotate", at."bIsconvert", b."cFilesize",b."nSectionid", coalesce(nullif(at."cLVer", ''), at."cFVer") version,"cIsindex",bm."cBundletag",sm."cFoldertype"
from "BundleDetail" b 
left join "BundleMaster" bm on bm."nBundleid" = b."nBundleid"
left join "SectionMaster" sm on sm."nSectionid" = b."nSectionid"
left join "BDPermission" p on p."nUserid" = nMasterid and p."nBundledetailid" = b."nBundledetailid"
left join "BDAttributes" at on at."nBundledetailid" = b."nBundledetailid"
where (p."nBDPid" is null and havePermission) and b."nBundledetailid" = nBundledetailid;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

DROP FUNCTION IF EXISTS public.et_can_access_filedata(json, refcursor);
DROP FUNCTION IF EXISTS public.et_doc_visible(uuid, uuid);

COMMIT;
