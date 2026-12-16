-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 15:26:10-15:26:11 IST, from the S2 session, on the owner's yes in
-- chat ("Yes, apply fixed file"). File applied = this script as committed in bfca0acea (LF, file md5
-- 97bc9a9cb3c9bf971572d0ef33aeaf23; this header is the only later change). Read-only checks: before 15:25:54 doc info
-- 0df06e49, gate and et_doc_visible absent; after, the three "after" md5s below, jit=off, owner vultradmin.
-- Live probe (read only, 50 calls, 15:25:56 and 15:26:29 IST): 27 calls for documents the caller may see gave the same
-- doc-info row and the gate allows them; 8 documents in hidden folders and 9 in other members' private sections lost
-- their row (1 -> 0) and the gate refuses them; 6 with no row before (file hides, not on the case) still none.
-- DOC_ACCESS_GUARD_ENABLED is still off: the gate decides nothing yet. Rollback not run.
-- 2026-12-16 15:19:07 IST: the first production run (owner's yes) stopped in this guard and changed nothing ("function
-- public.et_can_access_filedata(json,refcursor) does not exist"): the guard named a function that does not exist yet
-- as a '...'::regprocedure constant, which Postgres resolves before IF can skip it. The production branch never ran in
-- the tests (scratch database names skip it). Fixed with to_regprocedure(...); etabella.s2_prod_guard=on now runs the
-- production checks on a scratch copy (PGOPTIONS='-c etabella.s2_prod_guard=on'); function bodies unchanged.
--
-- Finding S2 (High, 2026-12-16; FE side-session note S2-folder-hides-ignored-findings-2026-12-16.md), Phase 2 part 2 =
-- opening one document by id. Owner 2026-12-16: "approve S2 Phase 2" (D5 a: write the open-document gate now; switching
-- DOC_ACCESS_GUARD_ENABLED on is a separate yes). Requires Phase 1 (helpers et_hidden_folder_ids, et_section_visible)
-- and is meant to follow part 1 (dev_etabella_tech_uuid_2026-12-16_folder_hides_listing.sql); it does not depend on it.
-- What callers got before this script (S2-d):
--   et_individual_doc_info (individual/getDocinfo: name, tab, storage path of one document) answered any document of a
--   case the caller is on, in a hidden folder or in another member's private section included (it tested file hides only);
--   et_can_access_filedata, the gate coreapi runs before et_get_filedata when DOC_ACCESS_GUARD_ENABLED is on, existed
--   nowhere: switching the guard on would have refused every document.
-- After this script:
--   (1) et_doc_visible(user, document) (new, read only): the folder listing's rules for one document (see its comments);
--   (2) et_individual_doc_info answers no row for a document et_doc_visible refuses; otherwise unchanged (same
--       membership test, same file-hide test, same columns);
--   (3) et_can_access_filedata (new, read only): one row "allowed" = super admin, or active member of the case whose
--       access has not ended, and et_doc_visible; by tab, every document of the case with that tab must be open.
--       It decides nothing until DOC_ACCESS_GUARD_ENABLED=true (coreapi; realtime-server session/filedata reads the
--       same switch after its code change). Turning it on is the owner's separate decision.
--   (4) all three run with jit off.
-- et_get_filedata is NOT changed: the upload service also calls it (OCR, native-file conversion, file info). The
-- routes that serve people run the gate in front of it.
--
-- Production bodies (read only 2026-12-16), md5 of pg_get_functiondef with carriage returns removed:
--   public.et_individual_doc_info(json,refcursor)  before 0df06e49791704103938bac78f4b663d  after 587c6ff82e80f743e846bd1e7e18d473
--   public.et_can_access_filedata(json,refcursor)  before (none)                            after 30c406e9fb91e7ad503fcd0d23693cd0
--   public.et_doc_visible(uuid,uuid)               before (none)                            after c62e208012140c5184ead1b3e0ff4450
-- No table, no row: nothing is written when the script runs. Re-runnable (CREATE OR REPLACE).
-- Refuses to run on any database but etabella_tech_uuid (and the test databases); on production it refuses when a
-- helper is missing, et_individual_doc_info is neither the body this was written against nor this script's own, or a
-- function it creates already exists with another body.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_folder_hides_doc_open_rollback.sql (switch DOC_ACCESS_GUARD_ENABLED off
-- first: without et_can_access_filedata the guard refuses every document).
-- Test (new schema-only scratch database): dev_etabella_tech_uuid_2026-12-16_folder_hides_doc_open_test.sql.
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') AND current_database() NOT LIKE 'etabella\_scratch\_s2%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF to_regprocedure('public.et_hidden_folder_ids(uuid)') IS NULL OR to_regprocedure('public.et_section_visible(uuid,uuid)') IS NULL
     OR to_regprocedure('public.et_case_access_ended(uuid,uuid)') IS NULL OR to_regclass('public."LocationShare"') IS NULL THEN
    RAISE EXCEPTION 'Phase 1 helpers, et_case_access_ended or LocationShare missing; nothing changed.';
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

CREATE OR REPLACE FUNCTION public.et_doc_visible(p_user uuid, p_doc uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET jit TO 'off'
AS $function$
DECLARE
  d record;
  hid uuid[];
BEGIN
  -- 2026-12-16 S2 Phase 2: may p_user see document p_doc (its details, its file)? The folder listing's rules for one
  -- document. Case membership is NOT tested here: each caller tests it as it always did. Read only.
  --   no:  no such document; a file hide (BDPermission) of p_user on it (super admins too, as listing and search);
  --   yes: a super admin (folder hides do not limit them, D2 a);
  --   no:  its own folder is hidden from p_user, or below a hidden folder at any depth, also when it is assigned or
  --        shared elsewhere (D3 a);
  --   yes: p_user may read its section (shared section, own private section, or shared with them: et_section_visible);
  --   yes: it is assigned into a section p_user may read, into a folder not hidden from them;
  --   yes: it was Quick-View shared with p_user (LocationShare);
  --   no:  otherwise.
  IF p_user IS NULL OR p_doc IS NULL THEN
    RETURN false;
  END IF;
  SELECT b."nSectionid", b."nBundleid" INTO d FROM "BundleDetail" b WHERE b."nBundledetailid" = p_doc;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = p_user AND x."nBundledetailid" = p_doc) THEN
    RETURN false;
  END IF;
  IF coalesce((SELECT u."isAdmin" FROM "UserMaster" u WHERE u."nUserid" = p_user), false) THEN
    RETURN true;
  END IF;
  hid := ARRAY(SELECT public.et_hidden_folder_ids(p_user));
  IF d."nBundleid" IS NOT NULL AND d."nBundleid" = ANY (hid) THEN
    RETURN false;
  END IF;
  IF public.et_section_visible(p_user, d."nSectionid") THEN
    RETURN true;
  END IF;
  IF EXISTS (SELECT 1 FROM "BDAssignment" a
               LEFT JOIN "BundleMaster" f ON f."nBundleid" = a."nBundleid"
              WHERE a."nBundledetailid" = p_doc
                AND (a."nBundleid" IS NULL OR NOT a."nBundleid" = ANY (hid))
                AND public.et_section_visible(p_user, coalesce(f."nSectionid", a."nSectionid"))) THEN
    RETURN true;
  END IF;
  RETURN EXISTS (SELECT 1 FROM "LocationShare" ls WHERE ls."nUserid" = p_user AND ls."nBundledetailid" = p_doc);
END;
$function$;

CREATE OR REPLACE FUNCTION public.et_can_access_filedata(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
 SET jit TO 'off'
AS $function$
DECLARE
  nMasterid uuid;
  nBundledetailid uuid;
  cTab text;
  nCaseid uuid;
  bSuper boolean;
  bAllowed boolean := false;
BEGIN
  -- 2026-12-16 S2 Phase 2: the open-document gate. coreapi's DocumentsService.fileData (bundles/filedata) and
  -- realtime-server's session/filedata run it before et_get_filedata when DOC_ACCESS_GUARD_ENABLED is 'true'; it answers
  -- one row, "allowed". It answers for the document(s) et_get_filedata would read:
  --   cTab not blank: the documents of case nCaseid whose tab is cTab (trimmed, case ignored, as et_get_filedata).
  --     et_get_filedata opens any one of them (LIMIT 1, no order), so EVERY one must be open to the caller;
  --   else: nBundledetailid.
  -- Open = the caller is a super admin, or an active member of the document's case (TeamRelation 'A') whose access has
  -- not ended (realtime-server's CASE_MEMBER_SQL), and et_doc_visible. Read only: it writes no RecentFiles row.
  nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  nBundledetailid := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
  cTab := parameter ->> 'cTab';
  nCaseid := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  IF nMasterid IS NOT NULL THEN
    bSuper := coalesce((SELECT u."isAdmin" FROM "UserMaster" u WHERE u."nUserid" = nMasterid), false);
    IF coalesce(cTab, '') <> '' THEN
      IF nCaseid IS NOT NULL
         AND (bSuper OR EXISTS (SELECT 1 FROM "TeamRelation" t
                                 WHERE t."nCaseid" = nCaseid AND t."nUserid" = nMasterid AND t."cStatus" = 'A'
                                   AND NOT public.et_case_access_ended(nMasterid, nCaseid))) THEN
        bAllowed := EXISTS (SELECT 1 FROM "BundleDetail" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
                             WHERE s."nCaseid" = nCaseid AND trim(upper(b."cTab")) = trim(upper(cTab)))
                AND NOT EXISTS (SELECT 1 FROM "BundleDetail" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
                                 WHERE s."nCaseid" = nCaseid AND trim(upper(b."cTab")) = trim(upper(cTab))
                                   AND NOT public.et_doc_visible(nMasterid, b."nBundledetailid"));
      END IF;
    ELSIF nBundledetailid IS NOT NULL THEN
      bAllowed := EXISTS (SELECT 1 FROM "BundleDetail" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
                           WHERE b."nBundledetailid" = nBundledetailid
                             AND (bSuper OR EXISTS (SELECT 1 FROM "TeamRelation" t
                                                     WHERE t."nCaseid" = s."nCaseid" AND t."nUserid" = nMasterid AND t."cStatus" = 'A'
                                                       AND NOT public.et_case_access_ended(nMasterid, s."nCaseid"))))
              AND public.et_doc_visible(nMasterid, nBundledetailid);
    END IF;
  END IF;
  OPEN ref1 FOR SELECT bAllowed AS allowed;
  RETURN NEXT ref1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.et_individual_doc_info(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 SET jit TO 'off'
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
where (p."nBDPid" is null and havePermission) and b."nBundledetailid" = nBundledetailid
-- 2026-12-16 S2 Phase 2: not a document the caller may not see (folder hides, private sections: et_doc_visible)
and public.et_doc_visible(nMasterid, b."nBundledetailid");

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

COMMIT;
