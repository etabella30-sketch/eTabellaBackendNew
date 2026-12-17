-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 17:43:12 IST, on the owner's yes in chat ("Yes, after the check"),
-- after the fix-wave re-review passed. File applied = this script as committed in 175fcc50e (LF, file md5 8cb7ed3c...;
-- this header is the only later change). psql -v ON_ERROR_STOP=1, one transaction, exit 0. Before: no Overview
-- functions, no CaseKeyDate, S1 helper et_case_home_visible_docs(uuid,uuid) present. After (read-only check):
-- et_case_overview_changes c5fe7c72, jit=off. A timing run in a rolled-back transaction came first (largest case ~0.75 s summary).
--
-- Admin > Case > Overview, "Recent changes" (plan .superpowers/sdd/2026-12-16-case-overview, Task 6): the newest
-- changes of one case, read from the logs that are written today. No general audit log exists; "team created" and
-- "person added to a team" are not logged (the legacy et_log_* writers fail) and are left out. Called by coreapi
-- GET case-overview/changes, which decides the scope from the signed-in user and passes it in: super admin = bSuper
-- true (every row); case admin = bSuper false and jTeams = the caller's own teams. Hard rule: a team never sees another
-- team's work. This function trusts bSuper / jTeams and checks no access itself; it fails closed (bSuper missing =
-- false; jTeams missing, empty or not an array = no teams, so only the case-level rows).
--
-- READ ONLY: STABLE, writes nothing.
--
-- Parameter (json): nCaseid uuid, nMasterid uuid (the signed-in caller: uploads count only the files they can open;
-- final review FI3; missing = the function raises, fail closed), bSuper boolean, jTeams json array of team uuids (or
-- JSON text holding one; ignored when bSuper), nLimit (rows; default 8; not a whole number or below 1 = 8; at most 50).
-- Answer: rows "cId" text, "dWhen" timestamptz, "cText" text, newest first ("dWhen" DESC, then "cId" DESC), at most
-- nLimit. Names are "cFname" || ' ' || "cLname", trimmed; a user who is not there is 'Someone' (actor) or 'someone'
-- (person). Text only: nothing here is HTML.
--
-- Actors (who did it; task review fix 1, controller ruling): when bSuper is false an actor is named only if they are a
-- super admin ("UserMaster"."isAdmin", the flag coreapi's JwtMiddleware reads for @IsAdmin()) or an active member of
-- a jTeams team in THIS case, and are still a user. Every other actor (another team's people, someone on no team, an
-- actor who is no user) is 'Someone', and their id is "none" in the cId. Documents are grouped by that masked actor,
-- so one day's uploads by unnamed actors are one row ("Someone added N documents"); named uploaders keep their own
-- rows. The same masking for the permission rows (grouped by masked actor), roles and access ends. bSuper true: every
-- actor as before.
--
--   Source                                         cText                                         Case admin sees it when
--   "BundleDetail" the caller can open (as       <Name> added <N> documents / 1 document    always (case-level)
--     2026-12-16a: et_case_home_visible_docs:      one row per creator and server-local day;
--     shared Master Bundle, live, no index files,   dWhen = the group's latest document
--     no orphans, minus files and folders hidden
--     from the caller; final review FI3)
--   "CaseRoleLog"                                  <Name> created / changed / reset the role <R>  always (case-level)
--   "UserCatalogueOverrideLog" +                   <Actor> changed permissions for <Person>       the person is an active
--     "UserPermissionOverrideLog"                   one row per actor, person and minute           member of jTeams
--   "TeamCatalogueOverrideLog" +                   <Actor> changed permissions for the team <T>   "nTeamid" in jTeams
--     "TeamPermissionOverrideLog"                   one row per actor, team and minute
--   "CaseMemberImportLog" ("nAdded" > 0: an import <Actor> added <N> people / 1 person from     never (super only)
--     that added nobody changed nothing)            Excel
--   "UserLog" category 22 written by coreapi       <Actor> changed when <Person>'s access ends    the person is an active
--     access-limit-audit.ts: "jOther" cKind                                                         member of jTeams
--     'case_access_limit', cResult 'updated' (a
--     refused or failed attempt changed nothing),
--     nCaseid = this case (lower-case uuid text);
--     the actor is "UserLog"."nUserid", the person
--     "jOther" nUserid
--   "Active member of jTeams" = a "TeamRelation" row of THIS case with "cStatus" 'A' and "nTeamid" in jTeams.
--
-- cId (unique, stable; the kind first; coreapi's second team filter reads the third part):
--   documents:<creator|none>:<YYYY-MM-DD>   role:<nLogid>   people-import:<nLogid>   access-end:<nLogid>:<person|none>
--   person-permissions:<actor|none>:<person>:<UTC minute YYYYMMDDHH24MI>
--   team-permissions:<actor|none>:<team>:<UTC minute YYYYMMDDHH24MI>
--   ("none" = no actor, or an actor the team view may not name.)
--
-- Times: "BundleDetail"."dCreateDt", "CaseRoleLog"."dUpdateDt" and "UserLog"."dCreateDt" are server-local wall times
-- (timestamp without time zone, written with now()): they are returned with the server's zone attached
-- (AT TIME ZONE current_setting('TimeZone')). The permission and import logs are timestamptz already.
--
-- Needs public.et_case_home_visible_docs(uuid, uuid) (S1, migration dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts).
-- Runs with SET jit = off (final review FI2, the S1 lesson: JIT compiling costs ~1 s a call on production).
--
-- Changes: CREATE of one NEW function, public.et_case_overview_changes(json, refcursor). No table, column, index,
-- trigger or grant is touched. Re-runnable (CREATE OR REPLACE). Refuses to run on any database but
-- etabella_tech_uuid (and the test databases).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16c_case_overview_changes_rollback.sql (drops the function).
-- Test (isolated test database only, rolled back): dev_etabella_tech_uuid_2026-12-16c_case_overview_changes_test.sql.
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

CREATE OR REPLACE FUNCTION public.et_case_overview_changes(parameter json, ref refcursor)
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
  cLimit  text;
  nLimit  int := 8;
  cZone   text := current_setting('TimeZone');
BEGIN
  nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  IF nMasterid IS NULL THEN
    RAISE EXCEPTION 'et_case_overview_changes: nMasterid is required';
  END IF;
  bSuper  := coalesce(NULLIF(parameter ->> 'bSuper', '')::boolean, false);
  jTeams  := CASE WHEN json_typeof(parameter -> 'jTeams') = 'string' THEN (parameter ->> 'jTeams')::jsonb
                  ELSE (parameter -> 'jTeams')::jsonb END;
  IF jsonb_typeof(jTeams) = 'array' THEN
    SELECT coalesce(array_agg(v::uuid), '{}') INTO teamIds FROM jsonb_array_elements_text(jTeams) v;
  END IF;
  cLimit := btrim(parameter ->> 'nLimit');
  IF cLimit ~ '^[0-9]+$' THEN
    nLimit := least(cLimit::numeric, 50)::int;
    IF nLimit < 1 THEN nLimit := 8; END IF;
  END IF;

  -- Each source keeps its own newest nLimit rows (same order as the answer), so the union is never larger than six
  -- times nLimit and the answer is exactly the newest nLimit of all.
  OPEN ref FOR
    WITH members AS (
      -- The people a team view may read about: active members of jTeams in THIS case (none when jTeams is empty).
      SELECT DISTINCT tr."nUserid" AS who
        FROM "TeamRelation" tr
       WHERE tr."nCaseid" = nCaseid
         AND tr."cStatus" = 'A'
         AND tr."nTeamid" = ANY (teamIds)
         AND tr."nUserid" IS NOT NULL
    ), seen AS (
      -- The actors a team view may name: users who are an active member of jTeams in THIS case, or a super admin.
      SELECT um."nUserid" AS who
        FROM "UserMaster" um
       WHERE um."nUserid" IN (SELECT m.who FROM members m)
          OR um."isAdmin" IS TRUE
    ), documents AS (
      SELECT 'documents:' || coalesce(g.who::text, 'none') || ':' || to_char(g.day, 'YYYY-MM-DD') AS cid,
             g.last_at AT TIME ZONE cZone AS at_,
             g.who AS actor,
             ' added ' || CASE WHEN g.n = 1 THEN '1 document' ELSE g.n || ' documents' END AS verb,
             false AS bperson, NULL::uuid AS person, ''::text AS tail
        FROM (SELECT CASE WHEN bSuper OR bd."nCreateId" IN (SELECT v.who FROM seen v) THEN bd."nCreateId" END AS who,
                     date_trunc('day', bd."dCreateDt") AS day,
                     count(*) AS n, max(bd."dCreateDt") AS last_at
                -- Only files the caller can open (final review FI3): S1's visible-documents helper.
                FROM public.et_case_home_visible_docs(nCaseid, nMasterid) v
                JOIN "BundleDetail" bd ON bd."nBundledetailid" = v."nBundledetailid"
               WHERE bd."dCreateDt" IS NOT NULL
               GROUP BY 1, 2) g
       ORDER BY at_ DESC, cid DESC
       LIMIT nLimit
    ), roles AS (
      SELECT 'role:' || l."nLogid" AS cid,
             l."dUpdateDt" AT TIME ZONE cZone AS at_,
             CASE WHEN bSuper OR l."nUpdateid" IN (SELECT v.who FROM seen v) THEN l."nUpdateid" END AS actor,
             CASE l."cAction" WHEN 'create' THEN ' created ' WHEN 'reset' THEN ' reset ' ELSE ' changed ' END
               || CASE WHEN coalesce(btrim(l."cRole"), '') = '' THEN 'a role' ELSE 'the role ' || btrim(l."cRole") END AS verb,
             false AS bperson, NULL::uuid AS person, ''::text AS tail
        FROM "CaseRoleLog" l
       WHERE l."nCaseid" = nCaseid
       ORDER BY at_ DESC, cid DESC
       LIMIT nLimit
    ), person_permissions AS (
      SELECT 'person-permissions:' || coalesce(g.who::text, 'none') || ':' || g.whom || ':'
               || to_char(g.minute AT TIME ZONE 'UTC', 'YYYYMMDDHH24MI') AS cid,
             g.last_at AS at_,
             g.who AS actor,
             ' changed permissions for ' AS verb,
             true AS bperson, g.whom AS person, ''::text AS tail
        FROM (SELECT CASE WHEN bSuper OR x.who IN (SELECT v.who FROM seen v) THEN x.who END AS who,
                     x.whom, date_trunc('minute', x.at_) AS minute, max(x.at_) AS last_at
                FROM (SELECT l."nMasterid" AS who, l."nUserid" AS whom, l."dLogDt" AS at_
                        FROM "UserCatalogueOverrideLog" l
                       WHERE l."nCaseid" = nCaseid
                      UNION ALL
                      SELECT l."nMasterid", l."nUserid", l."dLogDt"
                        FROM "UserPermissionOverrideLog" l
                       WHERE l."nCaseid" = nCaseid) x
               WHERE bSuper OR x.whom IN (SELECT m.who FROM members m)
               GROUP BY 1, 2, 3) g
       ORDER BY at_ DESC, cid DESC
       LIMIT nLimit
    ), team_permissions AS (
      SELECT 'team-permissions:' || coalesce(g.who::text, 'none') || ':' || g.team || ':'
               || to_char(g.minute AT TIME ZONE 'UTC', 'YYYYMMDDHH24MI') AS cid,
             g.last_at AS at_,
             g.who AS actor,
             CASE WHEN coalesce(btrim(t."cTeamname"), '') = '' THEN ' changed permissions for a team'
                  ELSE ' changed permissions for the team ' || btrim(t."cTeamname") END AS verb,
             false AS bperson, NULL::uuid AS person, ''::text AS tail
        FROM (SELECT CASE WHEN bSuper OR x.who IN (SELECT v.who FROM seen v) THEN x.who END AS who,
                     x.team, date_trunc('minute', x.at_) AS minute, max(x.at_) AS last_at
                FROM (SELECT l."nMasterid" AS who, l."nTeamid" AS team, l."dLogDt" AS at_
                        FROM "TeamCatalogueOverrideLog" l
                       WHERE l."nCaseid" = nCaseid
                      UNION ALL
                      SELECT l."nMasterid", l."nTeamid", l."dLogDt"
                        FROM "TeamPermissionOverrideLog" l
                       WHERE l."nCaseid" = nCaseid) x
               WHERE bSuper OR x.team = ANY (teamIds)
               GROUP BY 1, 2, 3) g
        LEFT JOIN "TeamMaster" t ON t."nTeamid" = g.team AND t."nCaseid" = nCaseid
       ORDER BY at_ DESC, cid DESC
       LIMIT nLimit
    ), imports AS (
      SELECT 'people-import:' || l."nLogid" AS cid,
             l."dCreateDt" AS at_,
             l."nMasterid" AS actor,
             ' added ' || CASE WHEN l."nAdded" = 1 THEN '1 person' ELSE l."nAdded" || ' people' END || ' from Excel' AS verb,
             false AS bperson, NULL::uuid AS person, ''::text AS tail
        FROM "CaseMemberImportLog" l
       WHERE bSuper
         AND l."nCaseid" = nCaseid
         AND l."nAdded" > 0
       ORDER BY at_ DESC, cid DESC
       LIMIT nLimit
    ), access_ends AS (
      SELECT 'access-end:' || u."nLogid" || ':' || coalesce(p.whom::text, 'none') AS cid,
             u."dCreateDt" AT TIME ZONE cZone AS at_,
             CASE WHEN bSuper OR u."nUserid" IN (SELECT v.who FROM seen v) THEN u."nUserid" END AS actor,
             ' changed when ' AS verb,
             true AS bperson, p.whom AS person, '''s access ends'::text AS tail
        FROM "UserLog" u
        CROSS JOIN LATERAL (
          SELECT CASE WHEN u."jOther" ->> 'nUserid' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                      THEN (u."jOther" ->> 'nUserid')::uuid END AS whom) p
       WHERE u."nLCatid" = 22
         AND u."jOther" ->> 'cKind' = 'case_access_limit'
         AND u."jOther" ->> 'cResult' = 'updated'
         AND lower(u."jOther" ->> 'nCaseid') = nCaseid::text
         AND u."dCreateDt" IS NOT NULL
         AND (bSuper OR p.whom IN (SELECT m.who FROM members m))
       ORDER BY at_ DESC, cid DESC
       LIMIT nLimit
    )
    SELECT r.cid AS "cId",
           r.at_ AS "dWhen",
           coalesce(NULLIF(btrim(coalesce(a."cFname", '') || ' ' || coalesce(a."cLname", '')), ''), 'Someone')
             || r.verb
             || CASE WHEN r.bperson
                     THEN coalesce(NULLIF(btrim(coalesce(p."cFname", '') || ' ' || coalesce(p."cLname", '')), ''), 'someone')
                            || r.tail
                     ELSE '' END AS "cText"
      FROM (SELECT * FROM documents
            UNION ALL SELECT * FROM roles
            UNION ALL SELECT * FROM person_permissions
            UNION ALL SELECT * FROM team_permissions
            UNION ALL SELECT * FROM imports
            UNION ALL SELECT * FROM access_ends) r
      LEFT JOIN "UserMaster" a ON a."nUserid" = r.actor
      LEFT JOIN "UserMaster" p ON p."nUserid" = r.person
     ORDER BY r.at_ DESC, r.cid DESC
     LIMIT nLimit;
  RETURN ref;
END;
$function$;

COMMIT;
