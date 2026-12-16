-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 15:33:54-15:33:55 IST, from the S2 session, on the owner's yes in
-- chat ("Yes, apply", content-search script). File applied = this script as committed in 2d8448fd9 (LF, file md5
-- a6152614f653cf21f8d474d3b5b9f930; this header is the only later change). Its production-only guard was first run on a
-- copy in production's state (forced). Read-only checks: before 15:33:38 et_advance_search 85f8241a, et_doc_visible
-- c62e2080; after 635c462f, jit=off, owner vultradmin. Live probe (read only, 31 calls, 15:33:39 and 15:34:10 IST): members
-- without hides got byte-identical rows (16 calls, 100-1000 hits), a whole-case search lost only 3 other members' private
-- documents, calls without nMasterid unchanged (4), super admin unchanged; folder hiders 50 -> 0 and 100 -> 50 (only
-- the hidden folders' 50 dropped), file hides 27 -> 0, other members' private sections 16 -> 0. About 0.35 ms more per
-- hit (1000 hits: 0.41 s -> 0.77 s). Rollback not run. STILL TO CHECK IN THE APP: see CHECK AFTER APPLYING below.
--
-- Finding S2 (High, 2026-12-16; FE side-session note S2-folder-hides-ignored-findings-2026-12-16.md), Phase 2 part 3 =
-- the content (full-text) search list. Owner 2026-12-16 added content search to Phase 2 ("Yes, send both").
-- Path: Evidence "Enable file content search" -> browser POST {elastic}/search (prod https://etabella.net/elasticsearch,
-- a separate search service, not in these repositories) -> Elasticsearch (index per case, document fields cid / sid /
-- bid / bdid as they were when indexed) -> the service calls elastic.et_advance_search with the hits
-- (jFiles = [{nBundledetailid, matches}], nCaseid, nSectionid, nMasterid) -> the rows go to the browser: id, tab,
-- exhibit number, file name, storage path (cPath), pages, file type, folder tag. (Proof that this procedure is on that
-- path: BE 850f85a80, 2026-09-02, fixed an empty content-search list on production by changing it.)
-- What callers got before this script (S2 content): every hit of the case, whoever asked: documents in folders hidden
-- from them, file-hidden documents, other members' private sections, and to people not (or no longer) on the case.
-- After this script: a row only when the caller (nMasterid) is a super admin, or an active member of the case whose
-- access has not ended, and public.et_doc_visible lets them see the document (the open-document gate's rule). Same
-- columns, same order (matches, highest first). Production's data decides, not the index: moved documents and hides
-- made after indexing are followed, no reindex. Runs with jit off.
-- Without nMasterid nothing is filtered, exactly as before: the service is expected to send the caller (the facet
-- procedure elastic.et_advance_search_filter needs it too). CHECK AFTER APPLYING: a member with a folder hide searches
-- content for a word in a document of the hidden folder; the document must not be listed. If it is, the service does
-- not send nMasterid: report it, the service needs a change.
-- NOT covered here (the search service answers them from Elasticsearch alone; they need a service change):
--   /search/bundles (ids of folders with hits, hidden ones included: the tree itself is drawn by elastic.et_bundles,
--   which the listing script filters), /search/summary (the hit count, hidden documents included), /search/detail (pages
--   and match counts inside one document, asked by document id).
-- Requires Phase 1 and the doc-open script (public.et_doc_visible); apply after them. elastic.et_advance_search_filter
-- (facet ids the service uses to narrow the search) is not changed.
--
-- Production body (read only 2026-12-16), md5 of pg_get_functiondef with carriage returns removed:
--   elastic.et_advance_search(json,refcursor)    before 85f8241a864ffd08e30dd890a881cb02  after 635c462ff875752080375f19a056c1b1
-- No table, no row: nothing is written when the script runs. Re-runnable (CREATE OR REPLACE).
-- Refuses to run on any database but etabella_tech_uuid (and the test databases), when et_doc_visible or
-- et_case_access_ended is missing, and on production when either body is not the one this was written against (or
-- this script's own).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_folder_hides_content_search_rollback.sql (before the doc-open rollback,
-- which refuses while this procedure calls et_doc_visible).
-- Test (new schema-only scratch database): dev_etabella_tech_uuid_2026-12-16_folder_hides_content_search_test.sql;
-- real data (iso copy): dev_etabella_tech_uuid_2026-12-16_folder_hides_content_search_regression_iso.sql.
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') AND current_database() NOT LIKE 'etabella\_scratch\_s2%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF to_regprocedure('public.et_doc_visible(uuid,uuid)') IS NULL OR to_regprocedure('public.et_case_access_ended(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'et_doc_visible (the doc-open script) or et_case_access_ended missing; nothing changed.';
  END IF;
  IF current_database() = 'etabella_tech_uuid' THEN
    IF md5(replace(pg_get_functiondef('elastic.et_advance_search(json,refcursor)'::regprocedure), chr(13), '')) NOT IN ('85f8241a864ffd08e30dd890a881cb02', '635c462ff875752080375f19a056c1b1') THEN
      RAISE EXCEPTION 'elastic.et_advance_search(json,refcursor) is not the body this script was written against; nothing changed.';
    END IF;
    IF md5(replace(pg_get_functiondef('public.et_doc_visible(uuid,uuid)'::regprocedure), chr(13), '')) <> 'c62e208012140c5184ead1b3e0ff4450' THEN
      RAISE EXCEPTION 'public.et_doc_visible(uuid,uuid) is not the doc-open script''s body; nothing changed.';
    END IF;
  END IF;
END $guard$;

CREATE OR REPLACE FUNCTION elastic.et_advance_search(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 SET jit TO 'off'
AS $function$
DECLARE
    nCaseid    uuid;
    nMasterid  uuid;
    nSectionid uuid;
    jFiles     jsonb;
    bMember    boolean := false;
BEGIN
    nCaseid    := (parameter ->> 'nCaseid')::uuid;
    nMasterid  := (parameter ->> 'nMasterid')::uuid;
    nSectionid := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    jFiles     := parameter ->> 'jFiles';

    -- 2026-12-16 S2: the content search list showed every hit of the case to anyone. A row now needs what the
    -- open-document gate needs: the caller is a super admin, or an active member of the case whose access has
    -- not ended, and et_doc_visible (folder hides at any depth, file hides, private sections, assignments, Quick
    -- View shares). Without nMasterid nothing is filtered, as before (the search service sends the caller).
    IF nMasterid IS NOT NULL THEN
        bMember := coalesce((SELECT u."isAdmin" FROM "UserMaster" u WHERE u."nUserid" = nMasterid), false)
                   OR EXISTS (SELECT 1 FROM "TeamRelation" tr
                               WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = nMasterid AND tr."cStatus" = 'A'
                                 AND NOT public.et_case_access_ended(nMasterid, nCaseid));
    END IF;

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
              AND (nMasterid IS NULL
                   OR (bMember AND public.et_doc_visible(nMasterid, b."nBundledetailid")))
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
