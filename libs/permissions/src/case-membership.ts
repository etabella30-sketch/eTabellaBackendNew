/**
 * Case membership: the TeamRelation rule the dev-only SP et_is_case_member encodes and that realtime-server's
 * session gates already spell out in SQL (session-access-gate.ts CASE_MEMBER_SQL, download/export *-access.ts).
 * The text lives here so PgCaseAccess (platform-cloud, Phase 1) and later slices run one query; the helpers around
 * it are pure so the box can share them without a database (R2, permissions.purity.spec.ts).
 *
 * Deliberately NOT part of this rule: the `cStatus = 'A'` test some create gates add (coreapi fact-access.ts,
 * realtime-server fact-create-gate.ts) and the global-admin exemption. Reads use plain membership today; a slice
 * that needs the stricter form adds it in its own commit, with its behaviour-change list (G2: ACTIVE_CASE_MEMBER_SQL
 * below, used by coreapi caseactivity/download only; PgCaseAccess and the realtime-server gates keep the plain rule).
 */
import { isUuidText } from '@app/api-kernel';

/**
 * One row when user $2 is on case $1 (any team, any role) with an ACTIVE row, nothing otherwise. Task 30 R1 (owner
 * 2026-12-06, "Yes, block all"): a row whose cStatus is not 'A' counts as no membership (it was any cStatus).
 */
export const CASE_MEMBER_SQL = `SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A' LIMIT 1`;

/**
 * The stricter form for a read gate that must stop at once when a person is taken off a case or disabled (G2): one row
 * when user $2 holds an ACTIVE TeamRelation row on case $1 and the account is ACTIVE (same rule as the shared case
 * file rule KEY_CASE_ACCESS_SQL). Same parameters as CASE_MEMBER_SQL, so hasCaseMemberRow / caseMemberParams apply.
 */
export const ACTIVE_CASE_MEMBER_SQL = `SELECT 1 FROM "TeamRelation" t JOIN "UserMaster" um ON um."nUserid" = t."nUserid" AND um."cStatus" = 'A' WHERE t."nCaseid" = $1 AND t."nUserid" = $2 AND t."cStatus" = 'A' LIMIT 1`;

/**
 * Hyphenated RFC 4122 form, the only shape ids reach the gates in. The sql above compares against uuid columns, so
 * anything else can never match; refusing it before the query also keeps a cast error from being read as a fault.
 * The test itself is the kernel's (actor-fields.ts UUID_TEXT_RE), re-exported here so the gates, the shared DTOs
 * and the box can never disagree on what a uuid looks like.
 */
export { isUuidText };

/**
 * The parameter pair for CASE_MEMBER_SQL, or null when either id is not a uuid: the caller then refuses without a
 * query (fails closed), the rule every realtime-server gate applies to non-UUID ids.
 */
export function caseMemberParams(nCaseid: unknown, nUserid: unknown): readonly [string, string] | null {
  if (!isUuidText(nCaseid) || !isUuidText(nUserid)) return null;
  return [nCaseid, nUserid];
}

/** What CASE_MEMBER_SQL's answer means: a member when at least one row came back. */
export function hasCaseMemberRow(rows: readonly unknown[] | null | undefined): boolean {
  return Array.isArray(rows) && rows.length > 0;
}

/*
 * The stricter form for the session LISTS (Task 20 fix round 1, review I2; owner 2026-12-05: "Yes, refuse inactive" -
 * an inactive team member must not see a case's sessions). One text for both hosts, so they cannot drift:
 *  - realtime-server session/list and session/todaysessions (session rows) and session/caselist (case rows),
 *    session-access-gate.ts sessionsCallerMayList / casesCallerMayList;
 *  - coreapi user-dashboard/dashinfo's live-session card (dash-sessions-access.ts).
 * Each is realtime-server's any-status session rule (session-access-gate.ts SESSIONS_ACCESS_BATCH_SQL and
 * CASES_SESSIONS_AUDIENCE_BATCH_SQL; session-list-access.spec.ts there pins the difference) with one test added to the
 * TeamRelation path: `t."cStatus" = 'A'`, the active-member test of CASE_OBJECTS_ACCESS_SQL's bMember
 * (case-object-change.ts). The assignment path (RSessionDetail) and the ended test (public.et_case_access_ended, on
 * both paths) are unchanged, and global admins never reach these texts. So a global admin, an active team member whose
 * access has not ended, or a person assigned to the session whose access has not ended lists it; an inactive team row
 * alone lists nothing. Behaviour change: those four routes only. The any-status texts stay for their other callers
 * (the socket / session-open rule SESSION_ACCESS_SQL, transcript reads, session/getSessionsByCaseId(s)).
 * Task 20 fix round 2, F1 (owner 2026-12-05 "Yes, refuse those too"): those other callers need the active row now as
 * well. realtime-server's SESSIONS_ACCESS_BATCH_SQL (transcript list and source-path reads) and
 * CASES_SESSIONS_AUDIENCE_BATCH_SQL (session/getSessionsByCaseIds) ARE these two texts; its single-session and
 * single-case texts (SESSION_ACCESS_SQL, CASE_SESSIONS_AUDIENCE_SQL) carry the same active test.
 * Task 20 fix round 3, F2 (owner 2026-12-05): no any-status session text is left; requests a venue box relays with a
 * person's edge token ask SESSION_ACCESS_SQL too, and realtime-server's edge-token authenticator checks that person's
 * standing in every case a request reaches with CASES_LIST_AUDIENCE_SQL below, on every request.
 */

/** $1 = session ids (uuid[]), $2 = the caller: the ids of sessions, not deleted, the caller may list. */
export const SESSIONS_LIST_ACCESS_SQL = `SELECT r."nSesid" FROM "RSessionMaster" r
 WHERE r."nSesid" = ANY($1::uuid[]) AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2 AND t."cStatus" = 'A'
                  AND NOT public.et_case_access_ended($2, r."nCaseid")))`;

/**
 * Task 24: SESSIONS_LIST_ACCESS_SQL without its two ended tests, for realtime-server's re-check of session rooms already
 * joined while CASE_ACCESS_ENFORCE is off (the access limit waits for the switch; an inactive or removed team row and a
 * removed assignment do not). Pinned word for word to the text above (case-membership.session-lists.spec.ts).
 * $1 = session ids (uuid[]), $2 = the caller.
 */
export const SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL = `SELECT r."nSesid" FROM "RSessionMaster" r
 WHERE r."nSesid" = ANY($1::uuid[]) AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE)
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2 AND t."cStatus" = 'A'))`;

/** $1 = case ids (uuid[]), $2 = the caller: the cases whose sessions the caller may list. */
export const CASES_LIST_AUDIENCE_SQL = `SELECT c.id AS "nCaseid" FROM unnest($1::uuid[]) AS c(id)
 WHERE EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = c.id AND t."nUserid" = $2 AND t."cStatus" = 'A'
                 AND NOT public.et_case_access_ended($2, c.id))
    OR EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = c.id AND r."dDelDt" IS NULL AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($2, c.id))`;

/**
 * Task 20 fix round 3b (M1, coordinator ruling 2026-12-05): CASES_LIST_AUDIENCE_SQL without its two ended tests. The
 * access limit (dAccessEnd) applies only while CASE_ACCESS_ENFORCE is on, so realtime-server's edge-token standing
 * check asks this text while the switch is off: an ACTIVE team row or an assignment in a session not deleted still
 * decides, only the ended test waits for the switch. Pinned word for word to the text above
 * (case-membership.session-lists.spec.ts). $1 = case ids (uuid[]), $2 = the caller.
 */
export const CASES_LIST_AUDIENCE_LIMIT_OFF_SQL = `SELECT c.id AS "nCaseid" FROM unnest($1::uuid[]) AS c(id)
 WHERE EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = c.id AND t."nUserid" = $2 AND t."cStatus" = 'A')
    OR EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = c.id AND r."dDelDt" IS NULL AND d."nUserid" = $2 AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE)`;

/*
 * Task 20 fix round 2 (review concern B1; owner 2026-12-05 "Yes, own FACTs"): coreapi navigation/sharedusers 'F' also
 * serves a caller who OWNS the FACT (FactMaster."nUserid", the owner test of et_fact_permissions) and is assigned to a
 * session of the FACT's case, when neither the platform-admin nor the active-member test passed (people who work on a
 * case through a session assignment only, with no team row). Nothing wider: a non-owner, an owner assigned only in
 * another case, or an owner with no assignment gets nothing from this text.
 * "Assigned" is the assignment path of CASES_LIST_AUDIENCE_SQL above, verbatim with the case and the caller swapped in
 * (case-membership.fact-owner.spec.ts pins it): a non-deleted session of the case with an RSessionDetail row for the
 * caller, and NOT public.et_case_access_ended(caller, case). That ended test is the existing rule's, unchanged: true
 * only when the caller has TeamRelation rows in the case and all of them have passed "dAccessEnd"; an assignment-only
 * caller (no row) is never ended, and no end date can be set for them (et_case_accesslimit_set answers 'Not a member').
 */

/** $1 = the caller (uuid), $2 = one FACT id (uuid): at most one row, the FACT's case and the owner-and-assigned answer. */
export const FACT_OWNER_SESSION_ASSIGNED_SQL = `SELECT f."nCaseid"::text AS "nCaseid",
  (f."nUserid" = $1::uuid
   AND EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = f."nCaseid" AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($1::uuid, f."nCaseid"))) AS "bOwnerAssigned"
 FROM "FactMaster" f WHERE f."nFSid" = $2::uuid AND f."nCaseid" IS NOT NULL LIMIT 1`;

/*
 * Task 20 fix round 3 (B2; owner 2026-12-05 "Yes, same rule"): the remaining DocLink detail reads (realtime-server
 * doclink/docdetail and doclink/docshared) take the same own-work exception with the DocLink's owner
 * (DocMaster."nUserid", the owner test of doclink.ts DOCLINK_VIEW_SQL). The FACT text above over DocMaster, in batch form
 * (docdetail names many DocLinks): one row per DocLink in $2 that has a case. Owner test and assignment clause are the
 * FACT text's word for word (case-membership.fact-owner.spec.ts pins both).
 */

/** $1 = the caller (uuid), $2 = DocLink ids (uuid[]): per DocLink of a case, its id, its case and the owner-and-assigned answer. */
export const DOCLINK_OWNER_SESSION_ASSIGNED_SQL = `SELECT dm."nDocid"::text AS "nRefid", dm."nCaseid"::text AS "nCaseid",
  (dm."nUserid" = $1::uuid
   AND EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = dm."nCaseid" AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($1::uuid, dm."nCaseid"))) AS "bOwnerAssigned"
 FROM "DocMaster" dm WHERE dm."nDocid" = ANY($2::uuid[]) AND dm."nCaseid" IS NOT NULL`;

/*
 * Task 26 (controller ruling 2026-12-06: the remaining C1 routes take Task 20 fix round 3 B2's rule for reads AND
 * writes): the own-work exception for the other objects those routes name. Each is the DocLink text above over another
 * table, word for word: the owner test is the object's own "nUserid" (the owner test of the route's SP / gate), the
 * assignment clause is the FACT text's, one row per object of a case in $2. case-membership.own-work.spec.ts pins every
 * one to the FACT / DocLink texts, so they cannot drift. $1 = the caller (uuid), $2 = object ids (uuid[]).
 */

/** Quick marks (RHighlights; owner "nUserid", the owner test of QUICK_MARK_OWNER_SQL): issue/deleteHighlights, issue/removemultihighlights, fact/deleteHighlights. */
export const QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL = `SELECT h."nHid"::text AS "nRefid", h."nCaseid"::text AS "nCaseid",
  (h."nUserid" = $1::uuid
   AND EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = h."nCaseid" AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($1::uuid, h."nCaseid"))) AS "bOwnerAssigned"
 FROM "RHighlights" h WHERE h."nHid" = ANY($2::uuid[]) AND h."nCaseid" IS NOT NULL`;

/** Web links (WebMaster; owner "nUserid", the owner test of public.et_web_delete): weblink/deleteweb. */
export const WEBLINK_OWNER_SESSION_ASSIGNED_SQL = `SELECT w."nWebid"::text AS "nRefid", w."nCaseid"::text AS "nCaseid",
  (w."nUserid" = $1::uuid
   AND EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = w."nCaseid" AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($1::uuid, w."nCaseid"))) AS "bOwnerAssigned"
 FROM "WebMaster" w WHERE w."nWebid" = ANY($2::uuid[]) AND w."nCaseid" IS NOT NULL`;

/** Saved searches (SavedSearch; owner "nUserid", the owner test of public.et_savedsearch_delete): DELETE bundles/saved-search. */
export const SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL = `SELECT ss."nSearchid"::text AS "nRefid", ss."nCaseid"::text AS "nCaseid",
  (ss."nUserid" = $1::uuid
   AND EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = ss."nCaseid" AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($1::uuid, ss."nCaseid"))) AS "bOwnerAssigned"
 FROM "SavedSearch" ss WHERE ss."nSearchid" = ANY($2::uuid[]) AND ss."nCaseid" IS NOT NULL`;

/**
 * Documents named by the assign routes (assign/viewcontact, viewtag, viewTask, assignContact, assigntag,
 * unassigncontact, unassigntag). Those routes only ever read or write the CALLER'S OWN rows (BDContacts / BDTags with
 * "nUserid" = nMasterid; et_assign_task_list's own tasks are kept by TASKS_OWNED_SQL below), so ownership is given by
 * the SP and the exception is the assignment clause alone, over the document's case (CASE_OBJECTS_ACCESS_SQL.document's
 * resolver, word for word). One row per document of a case in $2; "bOwnerAssigned" keeps the column name the team
 * helper reads.
 */
export const DOCUMENT_SESSION_ASSIGNED_SQL = `SELECT i.id::text AS "nRefid", t."nCaseid"::text AS "nCaseid",
  (EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
                WHERE r."nCaseid" = t."nCaseid" AND r."dDelDt" IS NULL AND d."nUserid" = $1::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE
                  AND NOT public.et_case_access_ended($1::uuid, t."nCaseid"))) AS "bOwnerAssigned"
 FROM unnest($2::uuid[]) AS i(id)
 JOIN LATERAL (SELECT s."nCaseid" FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"
     JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid") WHERE b."nBundledetailid" = i.id LIMIT 1) t ON t."nCaseid" IS NOT NULL`;

/** $1 = the caller (uuid), $2 = task ids (uuid[]): the tasks among them the caller owns (TaskMaster."nUserid", the owner test of et_assign_task_list). */
export const TASKS_OWNED_SQL = `SELECT t."nTaskid"::text AS "nTaskid" FROM "TaskMaster" t WHERE t."nTaskid" = ANY($2::uuid[]) AND t."nUserid" = $1::uuid`;
