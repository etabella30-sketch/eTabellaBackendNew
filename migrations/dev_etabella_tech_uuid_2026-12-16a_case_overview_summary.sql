-- =====================================================================================================================
-- NOT APPLIED to etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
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
-- Parameter (json): nCaseid uuid, bSuper boolean, jTeams json array of team uuids (or JSON text holding one; ignored
-- when bSuper), cDay 'YYYY-MM-DD' and cTz (IANA zone) for "added today".
-- Answer: one row, one column "jSummary" (jsonb):
--   documents  {total, pdf, other, bytes, addedToday, failed}
--              Live documents ("cStatus" 'C') of the case's Master Bundle ('MB') sections that are not private
--              ("SectionMaster"."nUserid" IS NULL), index files and files whose folder is gone left out (the
--              et_activity_bundledata rules). pdf/other by upper(trim("cFiletype")) = 'PDF'. bytes = sum of "cFilesize"
--              parsed as et_case_bundle_sizes does (not a number = 0). addedToday = "dCreateDt" (server-local) inside
--              cDay in cTz and not after now (attention-documents.query.ts). failed = the latest "OCRLog" row is 'F'.
--   pagination {pdf, paginated, notPaginated, noTab}  et_admin_pagination_overview's rules over those documents.
--   realtime   {sessions, published, drafts, live, lastStart}  "RSessionMaster" of the case, "dDelDt" IS NULL, not
--              a demo ("cSType" 'D'). published = isTranscript AND isUploaded; live = "cStatus" 'R'; drafts = the
--              rest (neither); lastStart = max "dStartDt" (server-local) as ISO 8601 UTC text, null if none.
--   people     {signedInWeek}  distinct active members of the case (of jTeams unless bSuper) whose
--              "UserMaster"."dLastlogindt" is in the last 7 days and whose case access has not ended
--              (et_case_access_ended: every active row's "dAccessEnd" passed; never for a super admin).
--   work       [{nTeamid, facts, qfacts, issues, claims, tasksOpen, tasksAll, tasksOverdue, participants, marks}]
--              One row per team with an active member in the case (bSuper) or per jTeams team with one. No work table
--              has a team column: a row is a team's when its "nUserid" is an active member of the team in this case
--              ("TeamRelation" "cStatus" 'A'), so a person on two teams counts in both. Ended access does not matter
--              here: work done while on the team stays the team's.
--
-- Needs public.et_case_access_ended(uuid, uuid) (case access limit, assets/sql-migrations/2026-12-05..06).
--
-- Changes: CREATE of one NEW function, public.et_case_overview_summary(json, refcursor). No table, column, index,
-- trigger or grant is touched. Re-runnable (CREATE OR REPLACE). Refuses to run on any database but
-- etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16a_case_overview_summary_rollback.sql (drops the function).
-- Test (isolated test database only, rolled back): dev_etabella_tech_uuid_2026-12-16a_case_overview_summary_test.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

CREATE OR REPLACE FUNCTION public.et_case_overview_summary(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  nCaseid uuid;
  bSuper  boolean;
  jTeams  jsonb;
  teamIds uuid[] := '{}';
  cDay    date;
  cTz     text;
  dayFrom timestamptz;   -- cDay 00:00 in cTz
  dayTo   timestamptz;   -- the next day 00:00 in cTz (not +24h: DST days are 23 or 25 hours)
BEGIN
  nCaseid := NULLIF(parameter ->> 'nCaseid', '')::uuid;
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
      SELECT bd."nBundledetailid", bd."cFiletype", bd."cFilesize", bd."cRefpage", bd."cTab",
             bd."dCreateDt" AT TIME ZONE current_setting('TimeZone') AS added_at
        FROM "BundleDetail" bd
        JOIN "SectionMaster" s ON s."nSectionid" = bd."nSectionid" AND s."cFoldertype" = 'MB'
        LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
       WHERE s."nCaseid" = nCaseid
         AND s."nUserid" IS NULL
         AND bd."cStatus" = 'C'
         AND bd."cIsindex" = false
         AND (bd."nBundleid" IS NULL OR bm."nBundleid" IS NOT NULL)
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
               'bytes',      coalesce(sum(CASE WHEN d."cFilesize" ~ '^[0-9]+(\.[0-9]+)?$'
                                               THEN d."cFilesize"::numeric ELSE 0 END), 0)::bigint,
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
             r."dStartDt"
        FROM "RSessionMaster" r
       WHERE r."nCaseid" = nCaseid
         AND r."dDelDt" IS NULL
         AND r."cSType" IS DISTINCT FROM 'D'
    ), realtime AS (
      SELECT jsonb_build_object(
               'sessions',  count(*)::int,
               'published', count(*) FILTER (WHERE published)::int,
               'drafts',    count(*) FILTER (WHERE NOT published AND NOT live)::int,
               'live',      count(*) FILTER (WHERE live)::int,
               'lastStart', to_char((max("dStartDt") AT TIME ZONE current_setting('TimeZone')) AT TIME ZONE 'UTC',
                                    'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')) AS j
        FROM sessions
    ), members AS (
      -- Active members of the case in scope, with their team.
      SELECT DISTINCT tr."nTeamid", tr."nUserid"
        FROM "TeamRelation" tr
       WHERE tr."nCaseid" = nCaseid
         AND tr."cStatus" = 'A'
         AND (bSuper OR tr."nTeamid" = ANY (teamIds))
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
             'people',     jsonb_build_object('signedInWeek', (SELECT signed_in_week FROM people)),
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
