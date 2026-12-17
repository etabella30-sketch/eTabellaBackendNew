-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 17:43:09 IST, on the owner's yes in chat ("Yes, after the check"),
-- after the fix-wave re-review passed. File applied = this script as committed in 175fcc50e (LF, file md5 91452c57...;
-- this header is the only later change). psql -v ON_ERROR_STOP=1, one transaction, exit 0. Before: no Overview
-- functions, no CaseKeyDate, S1 helper et_case_home_visible_docs(uuid,uuid) present. After (read-only check):
-- et_case_overview_summary 04b68f52, jit=off. A timing run in a rolled-back transaction came first (largest case ~0.75 s summary).
--
-- Admin > Case > Overview (plan .superpowers/sdd/2026-12-16-case-overview, Task 1): every count the Overview page
-- needs for one case, in one call. Called by coreapi GET case-overview/summary (Task 2), which decides the scope from
-- the signed-in user and passes it in: super admin = bSuper true (every team); case admin = bSuper false and jTeams =
-- the caller's own teams. Hard rule: a team never sees another team's work, not even as counts. This function trusts
-- bSuper / jTeams and checks no access itself; it fails closed (bSuper missing = false; jTeams missing, empty or not
-- an array = no teams).
--
-- READ ONLY: STABLE, writes nothing.
--
-- Parameter (json): nCaseid uuid, nMasterid uuid (the signed-in caller, for the documents they can open; final review
-- FI3), bSuper boolean, jTeams json array of team uuids (or JSON text holding one; ignored when bSuper), cDay
-- 'YYYY-MM-DD' and cTz (IANA zone) for "added today". nCaseid or nMasterid missing: the function raises (fail closed).
-- Answer: one row, one column "jSummary" (jsonb):
--   documents  {total, pdf, other, bytes, addedToday, failed}
--              The documents the caller can open: public.et_case_home_visible_docs(nCaseid, nMasterid) (S1, migration
--              2026-12-16_case_home_scoped_counts): live ("cStatus" 'C'), non-index files of the case's shared Master
--              Bundle, minus files and folders hidden from the caller ("BDPermission" / "BMPermission", sub-folders of a
--              hidden folder too) and files whose folder is gone; the same set Case Home counts (final review FI3).
--              pdf/other by upper(trim("cFiletype")) = 'PDF'. bytes = sum of "cFilesize" parsed as et_case_bundle_sizes
--              does (not a number = 0). addedToday = "dCreateDt" (server-local) inside
--              cDay in cTz and not after now (attention-documents.query.ts). failed = the latest "OCRLog" row is 'F'.
--   pagination {pdf, paginated, notPaginated, noTab}  et_admin_pagination_overview's rules over those documents.
--   realtime   {sessions, published, drafts, live, lastStart}  "RSessionMaster" of the case, "dDelDt" IS NULL, not
--              a demo ("cSType" 'D'). published = isTranscript AND isUploaded; live = "cStatus" 'R'; drafts = the
--              rest (neither); lastStart = the latest start as ISO 8601 UTC text, null if none. "dStartDt" is
--              the venue wall clock: read in the session's "cTimezone" when Postgres knows that name, else in the server
--              zone (as realtime-server LIVE_SESSIONS_SQL does; final review M-a).
--   people     {signedInWeek, total, roles, overrides, teams, sides}  (final review FI4: ACTIVE rows only)
--              signedInWeek: distinct active members of the case (of jTeams unless bSuper) whose
--              "UserMaster"."dLastlogindt" is in the last 7 days and whose case access has not ended
--              (et_case_access_ended: every active row's "dAccessEnd" passed; never for a super admin).
--              total / roles / overrides / teams: over the active rows ("cStatus" 'A') in scope (of jTeams unless
--              bSuper) of the case's teams: distinct people; distinct roles; distinct people with at least one active
--              "UserPermissionOverride" in the case; teams = [{nTeamid, people}] for each such team with an active member.
--              sides = [{cSide, people}] for each side ('C', 'R', 'T', 'S') with an active member, over EVERY team
--              of the case whatever the scope: counts only, no team id or name (D1: a case admin may see other sides'
--              people counts). Hard rule: no other team's id, name or member leaves for a case admin.
--   work       [{nTeamid, facts, qfacts, issues, claims, tasksOpen, tasksAll, tasksOverdue, participants, marks}]
--              One row per team with an active member in the case (bSuper) or per jTeams team with one. No work table
--              has a team column: a row is a team's when its "nUserid" is an active member of the team in this case
--              ("TeamRelation" "cStatus" 'A'), so a person on two teams counts in both. Ended access does not matter
--              here: work done while on the team stays the team's.
--
-- Needs public.et_case_access_ended(uuid, uuid) (case access limit, assets/sql-migrations/2026-12-05..06).
--
-- Needs public.et_case_home_visible_docs(uuid, uuid) (S1, migration dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts).
--
-- Runs with SET jit = off (final review FI2; the S1 lesson: JIT compiling costs ~1 s a call on production for a plan
-- that runs in milliseconds).
--
-- Changes: CREATE of one NEW function, public.et_case_overview_summary(json, refcursor). No table, column, index,
-- trigger or grant is touched. Re-runnable (CREATE OR REPLACE). Refuses to run on any database but
-- etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16a_case_overview_summary_rollback.sql (drops the function).
-- Test (isolated test database only, rolled back): dev_etabella_tech_uuid_2026-12-16a_case_overview_summary_test.sql.
-- =====================================================================================================================

\set ON_ERROR_STOP on

-- Final review FI5: stop on the first error, and refuse inside the transaction before anything is created or dropped.
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.et_case_overview_summary(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 STABLE
 SET jit = off
AS $function$
DECLARE
  nCaseid   uuid;
  nMasterid uuid;
  bSuper  boolean;
  jTeams  jsonb;
  teamIds uuid[] := '{}';
  cDay    date;
  cTz     text;
  dayFrom timestamptz;   -- cDay 00:00 in cTz
  dayTo   timestamptz;   -- the next day 00:00 in cTz (not +24h: DST days are 23 or 25 hours)
BEGIN
  nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  IF nCaseid IS NULL OR nMasterid IS NULL THEN
    RAISE EXCEPTION 'et_case_overview_summary: nCaseid and nMasterid are required';
  END IF;
  bSuper  := coalesce(NULLIF(parameter ->> 'bSuper', '')::boolean, false);
  jTeams  := CASE WHEN json_typeof(parameter -> 'jTeams') = 'string' THEN (parameter ->> 'jTeams')::jsonb
                  ELSE (parameter -> 'jTeams')::jsonb END;
  IF jsonb_typeof(jTeams) = 'array' THEN
    SELECT coalesce(array_agg(v::uuid), '{}') INTO teamIds FROM jsonb_array_elements_text(jTeams) v;
  END IF;
  cDay    := NULLIF(parameter ->> 'cDay', '')::date;
  cTz     := NULLIF(parameter ->> 'cTz', '');
  dayFrom := cDay::timestamp AT TIME ZONE cTz;
  dayTo   := (cDay + 1)::timestamp AT TIME ZONE cTz;

  OPEN ref FOR
    WITH docs AS (
      -- Only what the caller can open (final review FI3): S1's visible-documents helper, the Case Home set.
      SELECT bd."nBundledetailid", bd."cFiletype", v.bytes, bd."cRefpage", bd."cTab",
             bd."dCreateDt" AT TIME ZONE current_setting('TimeZone') AS added_at
        FROM public.et_case_home_visible_docs(nCaseid, nMasterid) v
        JOIN "BundleDetail" bd ON bd."nBundledetailid" = v."nBundledetailid"
    ), ocr_latest AS (
      SELECT DISTINCT ON (o."nBundledetailid") o."cStatus"
        FROM "OCRLog" o
        JOIN docs d ON d."nBundledetailid" = o."nBundledetailid"
       ORDER BY o."nBundledetailid", o."dCreateDt" DESC NULLS LAST, o."nOLid" DESC
    ), documents AS (
      SELECT jsonb_build_object(
               'total',      count(*)::int,
               'pdf',        count(*) FILTER (WHERE upper(trim(d."cFiletype")) = 'PDF')::int,
               'other',      count(*) FILTER (WHERE upper(trim(d."cFiletype")) IS DISTINCT FROM 'PDF')::int,
               'bytes',      coalesce(sum(d.bytes), 0)::bigint,
               'addedToday', count(*) FILTER (WHERE d.added_at >= dayFrom AND d.added_at < dayTo
                                                AND d.added_at <= now())::int,
               'failed',     (SELECT count(*) FROM ocr_latest WHERE "cStatus" = 'F')::int) AS j
        FROM docs d
    ), pagination AS (
      SELECT jsonb_build_object(
               'pdf',          count(*)::int,
               'paginated',    count(*) FILTER (WHERE coalesce(d."cRefpage", '') <> '')::int,
               'notPaginated', count(*) FILTER (WHERE coalesce(d."cRefpage", '') = '')::int,
               'noTab',        count(*) FILTER (WHERE coalesce(trim(d."cTab"), '') = '')::int) AS j
        FROM docs d
       WHERE upper(d."cFiletype") = 'PDF'
    ), sessions AS (
      SELECT coalesce(r."isTranscript" AND r."isUploaded", false) AS published,
             coalesce(r."cStatus" = 'R', false) AS live,
             r."dStartDt", r."cTimezone"
        FROM "RSessionMaster" r
       WHERE r."nCaseid" = nCaseid
         AND r."dDelDt" IS NULL
         AND r."cSType" IS DISTINCT FROM 'D'
    ), zone_starts AS (
      -- "dStartDt" is the venue wall clock (final review M-a): the latest wall time per zone of the case, each then
      -- read in its zone when Postgres knows the name (as LIVE_SESSIONS_SQL), else in the server zone. Grouped first,
      -- so pg_timezone_names (it reads the zone files: ~10 ms) is scanned once a call, not once per session.
      SELECT s."cTimezone", max(s."dStartDt") AS wall
        FROM sessions s
       WHERE s."dStartDt" IS NOT NULL
       GROUP BY s."cTimezone"
    ), known_zones AS (
      SELECT z.name
        FROM pg_timezone_names z
       WHERE z.name IN (SELECT zs."cTimezone" FROM zone_starts zs WHERE zs."cTimezone" <> '')
    ), session_starts AS (
      SELECT max(zs.wall AT TIME ZONE coalesce(k.name, current_setting('TimeZone'))) AS last_start
        FROM zone_starts zs
        LEFT JOIN known_zones k ON k.name = zs."cTimezone"
    ), realtime AS (
      SELECT jsonb_build_object(
               'sessions',  count(*)::int,
               'published', count(*) FILTER (WHERE published)::int,
               'drafts',    count(*) FILTER (WHERE NOT published AND NOT live)::int,
               'live',      count(*) FILTER (WHERE live)::int,
               'lastStart', (SELECT to_char(st.last_start AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
                              FROM session_starts st)) AS j
        FROM sessions
    ), members AS (
      -- Active members of the case in scope, with their team.
      SELECT DISTINCT tr."nTeamid", tr."nUserid"
        FROM "TeamRelation" tr
       WHERE tr."nCaseid" = nCaseid
         AND tr."cStatus" = 'A'
         AND (bSuper OR tr."nTeamid" = ANY (teamIds))
    ), active_rows AS (
      -- Final review FI4: the board's people figures count ACTIVE rows only, of the case's own teams (the teams list
      -- the board draws), in scope.
      SELECT tr."nTeamid", tr."nUserid", tr."nRoleid"
        FROM "TeamRelation" tr
        JOIN "TeamMaster" t ON t."nTeamid" = tr."nTeamid" AND t."nCaseid" = nCaseid
       WHERE tr."nCaseid" = nCaseid
         AND tr."cStatus" = 'A'
         AND tr."nUserid" IS NOT NULL
         AND (bSuper OR tr."nTeamid" = ANY (teamIds))
    ), people_counts AS (
      SELECT count(DISTINCT a."nUserid")::int AS total,
             count(DISTINCT a."nRoleid")::int AS roles,
             count(DISTINCT a."nUserid") FILTER (WHERE EXISTS (
               SELECT 1 FROM "UserPermissionOverride" o
                WHERE o."nCaseid" = nCaseid AND o."nUserid" = a."nUserid" AND o."bActive"))::int AS overrides
        FROM active_rows a
    ), people_teams AS (
      SELECT a."nTeamid", count(DISTINCT a."nUserid")::int AS people
        FROM active_rows a
       GROUP BY a."nTeamid"
    ), people_sides AS (
      -- Every team of the case, whatever the scope: counts per side only (D1), never a team id or name.
      SELECT t."cSide", count(DISTINCT tr."nUserid")::int AS people
        FROM "TeamRelation" tr
        JOIN "TeamMaster" t ON t."nTeamid" = tr."nTeamid" AND t."nCaseid" = nCaseid
       WHERE tr."nCaseid" = nCaseid
         AND tr."cStatus" = 'A'
         AND tr."nUserid" IS NOT NULL
         AND t."cSide" IN ('C', 'R', 'T', 'S')
       GROUP BY t."cSide"
    ), people AS (
      SELECT count(DISTINCT m."nUserid")::int AS signed_in_week
        FROM members m
        JOIN "UserMaster" u ON u."nUserid" = m."nUserid"
       WHERE u."dLastlogindt" >= now() - interval '7 days'
         AND NOT public.et_case_access_ended(m."nUserid", nCaseid)
    ),
    -- Work of the case per creator; a team's figures are the sums over its members (below).
    facts AS (
      SELECT f."nUserid", count(*) FILTER (WHERE f."cFType" = 'F') AS facts,
                          count(*) FILTER (WHERE f."cFType" = 'QF') AS qfacts
        FROM "FactMaster" f
       WHERE f."nCaseid" = nCaseid
       GROUP BY f."nUserid"
    ), issues AS (
      SELECT i."nUserid", count(*) AS n
        FROM "RIssueMaster" i
        LEFT JOIN "IssueCategory" c ON c."nICid" = i."nICid"
       WHERE coalesce(i."nCaseid", c."nCaseid") = nCaseid
       GROUP BY i."nUserid"
    ), claims AS (
      SELECT c."nUserid", count(*) AS n
        FROM "IssueCategory" c
       WHERE c."nCaseid" = nCaseid
         AND c."cICtype" IS DISTINCT FROM 'U'
       GROUP BY c."nUserid"
    ), tasks AS (
      SELECT t."nUserid",
             count(DISTINCT t."nTaskid") AS n_all,
             count(DISTINCT t."nTaskid") FILTER (WHERE d."cStatus" IS DISTINCT FROM 'C') AS n_open,
             count(DISTINCT t."nTaskid") FILTER (WHERE d."cStatus" IS DISTINCT FROM 'C' AND d."dEndDt" < now()) AS n_overdue
        FROM "TaskMaster" t
        LEFT JOIN "TaskDetail" d ON d."nTaskid" = t."nTaskid"
       WHERE t."nCaseid" = nCaseid
       GROUP BY t."nUserid"
    ), participants AS (
      SELECT p."nUserid", count(*) AS n
        FROM "ContactMaster" p
       WHERE p."nCaseid" = nCaseid
         AND p."cType" = 'C'
       GROUP BY p."nUserid"
    ), marks AS (
      SELECT x."nUserid", count(*) AS n
        FROM (SELECT dm."nUserid" FROM "DocMaster" dm WHERE dm."nCaseid" = nCaseid          -- DocLinks
              UNION ALL
              SELECT h."nUserid" FROM "RHighlights" h WHERE h."nCaseid" = nCaseid) x       -- Quick Marks
       GROUP BY x."nUserid"
    ), work AS (
      SELECT m."nTeamid",
             coalesce(sum(f.facts), 0)::int       AS facts,
             coalesce(sum(f.qfacts), 0)::int      AS qfacts,
             coalesce(sum(i.n), 0)::int           AS issues,
             coalesce(sum(c.n), 0)::int           AS claims,
             coalesce(sum(t.n_open), 0)::int      AS tasks_open,
             coalesce(sum(t.n_all), 0)::int       AS tasks_all,
             coalesce(sum(t.n_overdue), 0)::int   AS tasks_overdue,
             coalesce(sum(p.n), 0)::int           AS participants,
             coalesce(sum(k.n), 0)::int           AS marks
        FROM members m
        LEFT JOIN facts f        ON f."nUserid" = m."nUserid"
        LEFT JOIN issues i       ON i."nUserid" = m."nUserid"
        LEFT JOIN claims c       ON c."nUserid" = m."nUserid"
        LEFT JOIN tasks t        ON t."nUserid" = m."nUserid"
        LEFT JOIN participants p ON p."nUserid" = m."nUserid"
        LEFT JOIN marks k        ON k."nUserid" = m."nUserid"
       WHERE m."nTeamid" IS NOT NULL
       GROUP BY m."nTeamid"
    )
    SELECT jsonb_build_object(
             'documents',  (SELECT j FROM documents),
             'pagination', (SELECT j FROM pagination),
             'realtime',   (SELECT j FROM realtime),
             'people',     jsonb_build_object(
                              'signedInWeek', (SELECT signed_in_week FROM people),
                              'total',        (SELECT total FROM people_counts),
                              'roles',        (SELECT roles FROM people_counts),
                              'overrides',    (SELECT overrides FROM people_counts),
                              'teams',        coalesce((SELECT jsonb_agg(jsonb_build_object('nTeamid', pt."nTeamid", 'people', pt.people)
                                                                ORDER BY pt."nTeamid")
                                                           FROM people_teams pt), '[]'::jsonb),
                              'sides',        coalesce((SELECT jsonb_agg(jsonb_build_object('cSide', ps."cSide", 'people', ps.people)
                                                                ORDER BY ps."cSide")
                                                           FROM people_sides ps), '[]'::jsonb)),
             'work',       coalesce((SELECT jsonb_agg(jsonb_build_object(
                                              'nTeamid', w."nTeamid", 'facts', w.facts, 'qfacts', w.qfacts,
                                              'issues', w.issues, 'claims', w.claims, 'tasksOpen', w.tasks_open,
                                              'tasksAll', w.tasks_all, 'tasksOverdue', w.tasks_overdue,
                                              'participants', w.participants, 'marks', w.marks)
                                            ORDER BY w."nTeamid")
                                       FROM work w), '[]'::jsonb)) AS "jSummary";
  RETURN ref;
END;
$function$;

COMMIT;
