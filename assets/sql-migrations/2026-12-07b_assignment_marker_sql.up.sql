-- 2026-12-07b_assignment_marker_sql.up.sql
--
-- Why
-- ---
-- Task 31 fix round 3 (review task-31-fix2-review.md I1, I2, out of scope 3; ruling 2026-12-07). 2026-12-07a added
-- "RSessionDetail"."bAssigned" (true only for a real assignment) and the apps read it, but SQL functions that treat a
-- RSessionDetail row as an assignment still read any row, and the venue-box split copied rows without the marker.
--
-- What (CREATE OR REPLACE only; same signatures, language, volatility; not SECURITY DEFINER)
-- ----
--   * rt_entry_eligible: the assignment branch counts only "bAssigned" IS TRUE AND "dDelDt" IS NULL rows.
--   * et_realtime_assignedusers (the assignment dialog's ticked people), et_realtime_notification_users (who is told a
--     live feed starts), et_realtime_livesession_bycaseid (the caller's live session of a case), get_livesession(uuid):
--     the same condition.
--   * et_rtedge_assignments ref4 (session assignees sent to the venue box): the same condition, plus the "dDelDt" test
--     it never had. Replaced only where the rt-edge schema is installed (not on acl).
--   * et_rtedge_session_split: Part 2's copied rows keep "bAssigned" (and, as before, only undeleted rows are copied).
--     Replaced only where installed.
--   Not changed, on purpose:
--   * et_realtime_sessiondata (public, realtime) and realtime.et_sessiondata: their RSessionDetail existence checks are
--     inside a /* ... */ comment; the live reads are the caller's own preference row (cDefHIssues / cDefIssues), which
--     is unmarked by design.
--   * et_dashboard_info ref2, et_realtime_combo_sessionlist: LEFT JOIN that never filters rows (no access decision).
--   * get_livesession(integer): legacy integer ids, cannot match any uuid row.
--   * et_realtime_assignment: item 7 (owner decision 2026-12-07) is its own migration, 2026-12-07c; the preference
--     writers, the issue-delete cleanups.
--
-- Rows
-- ----
-- None. No INSERT, UPDATE, DELETE, TRUNCATE or DROP.
--
-- Safety
-- ------
--   * One transaction; database guard as 2026-12-07a (etabella.expected_database, default etabella_tech_uuid).
--   * Needs 2026-12-07a (the column); stops otherwise.
--   * Drift guard (md5 of the whitespace-collapsed body), known body | 2026-12-07b body:
--       public.rt_entry_eligible(uuid, uuid): af60cdb4388927e6dc697367c7a73529 | ea1a40780251287d616c580538595d9e
--       public.et_realtime_assignedusers(json, refcursor): 0625b4fff1084fc31274f74cac5691cc | 1d1ad6e8ef43ee35a8ad9000309bd4e2
--       public.et_realtime_notification_users(json, refcursor): b29cfdb610d493beaca872878452011b | 9454105bbdab15d3312e7f13ae95c745
--       public.et_realtime_livesession_bycaseid(json, refcursor): 444c7fedf28fa3b85acecdc3f2f73a37 | 3d9722523bf17579f4ac6e41188a48c4
--       public.get_livesession(uuid): 072ead67574ccc51ed82a9653451224b | 6fb3e9d5bda05592fca2f18f0c3ca562
--       public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor): 41bff62a0189720685ec400c897be81b | c5434d86a8835fa992737a32a4831001 (only when installed)
--       public.et_rtedge_session_split(json, refcursor): c6d6269be5eda8efa778be74eb16dd5c | 58d506c80e50ffd2f912184f776e2dec (only when installed)
--     Anything else stops with "Drift" and changes nothing. A second run changes nothing.
--   * Test: 2026-12-07b_assignment_marker_sql.test.sql (a new scratch database only). Rollback: 2026-12-07b_assignment_marker_sql.down.sql.
--   * Production: NOT applied. It is on the approvals list for a separate yes.
--   * Install order (fix round 4, M5): 2026-10-01_rt_edge_05_sp_device, 2026-10-01_rt_edge_06_sp_session,
--     2026-10-02_rt_edge_11_reporter_connection and 2026-10-03_rt_edge_12_reporter_serial CREATE OR REPLACE
--     et_rtedge_assignments / et_rtedge_session_split with their unmarked bodies. Run this file AGAIN after any later
--     install of those rt-edge SQL files, or the venue box gets unmarked assignees again. The drift guard accepts the
--     bodies a full install through rt_edge_12 leaves; any other body (an older file run alone) stops with "Drift".
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-07b_assignment_marker_sql.up.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the 2026-12-07b assignment marker SQL migration';
  END IF;
END $$;

DO $$
DECLARE
  v text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'RSessionDetail' AND column_name = 'bAssigned') THEN
    RAISE EXCEPTION '"RSessionDetail"."bAssigned" is missing: run 2026-12-07a first; nothing was changed';
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)'));
  IF v IS NULL OR v NOT IN ('af60cdb4388927e6dc697367c7a73529', 'ea1a40780251287d616c580538595d9e') THEN
    RAISE EXCEPTION 'Drift: public.rt_entry_eligible(uuid, uuid) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_assignedusers(json, refcursor)'));
  IF v IS NULL OR v NOT IN ('0625b4fff1084fc31274f74cac5691cc', '1d1ad6e8ef43ee35a8ad9000309bd4e2') THEN
    RAISE EXCEPTION 'Drift: public.et_realtime_assignedusers(json, refcursor) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_notification_users(json, refcursor)'));
  IF v IS NULL OR v NOT IN ('b29cfdb610d493beaca872878452011b', '9454105bbdab15d3312e7f13ae95c745') THEN
    RAISE EXCEPTION 'Drift: public.et_realtime_notification_users(json, refcursor) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_livesession_bycaseid(json, refcursor)'));
  IF v IS NULL OR v NOT IN ('444c7fedf28fa3b85acecdc3f2f73a37', '3d9722523bf17579f4ac6e41188a48c4') THEN
    RAISE EXCEPTION 'Drift: public.et_realtime_livesession_bycaseid(json, refcursor) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.get_livesession(uuid)'));
  IF v IS NULL OR v NOT IN ('072ead67574ccc51ed82a9653451224b', '6fb3e9d5bda05592fca2f18f0c3ca562') THEN
    RAISE EXCEPTION 'Drift: public.get_livesession(uuid) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)'));
  IF v IS NOT NULL AND v NOT IN ('41bff62a0189720685ec400c897be81b', 'c5434d86a8835fa992737a32a4831001') THEN
    RAISE EXCEPTION 'Drift: public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
  v := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_rtedge_session_split(json, refcursor)'));
  IF v IS NOT NULL AND v NOT IN ('c6d6269be5eda8efa778be74eb16dd5c', '58d506c80e50ffd2f912184f776e2dec') THEN
    RAISE EXCEPTION 'Drift: public.et_rtedge_session_split(json, refcursor) (md5 %) is neither the known body nor the 2026-12-07b body; nothing was changed', v;
  END IF;
END $$;
CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid, p_user uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
 SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" r JOIN public."UserMaster" u ON u."nUserid"=p_user
 WHERE r."nSesid"=p_session AND r."dDelDt" IS NULL AND
   (u."isAdmin" IS TRUE
    OR (EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid"=r."nCaseid" AND t."nUserid"=p_user AND t."cStatus"='A')
        AND NOT public.et_case_access_ended(p_user, r."nCaseid"))
    OR (EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE)
        AND NOT public.et_case_access_ended(p_user, r."nCaseid"))))
$function$;

CREATE OR REPLACE FUNCTION public.et_realtime_assignedusers(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare cUnicuserid text;nSesid uuid;

BEGIN

cUnicuserid := parameter ->> 'cUnicuserid';
nSesid := NULLIF(parameter ->> 'nSesid','')::uuid;

/*
select * From "RSessionMaster" order by 1 desc
select * From "RSessionDetail" order by 1 desc

truncate table "RSessionMaster" restart identity
truncate table "RSessionDetail" restart identity

select * from et_realtime_assignedusers('{"cUnicuserid":"asd","nSesid":1}','r');fetch all in "r"

*/

 open ref for 
 
select um."nUserid",um."cFname",um."cLname" ,um."cProfile",true as "isSelected"
from  "UserMaster" um 
join "RSessionDetail" d on d."nUserid" = um."nUserid"
where "nSesid" = nSesid and d."dDelDt" is null and d."bAssigned" is true; -- 2026-12-07b: only a real assignment counts

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

CREATE OR REPLACE FUNCTION public.et_realtime_notification_users(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nCaseid uuid;nSesid uuid;

BEGIN

nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
nSesid := NULLIF(parameter ->>'nSesid','')::uuid;
/*
select * from et_realtime_notification_users ('{""nSesid"":12}','r1');fetch all in ""r1"";
select * from "RSessionMaster" order by 1 desc
select * from "RSessionDetail" where "nSesid" = 10
select * from "RealtimeServers"
select * from "UserMaster" where "nUserid" = 2
select * from "CaseMaster"
*/

open ref for

with tbl as (

select u."nUserid",u."cToken",sm."cNotifytype",sm."dStartDt",sm."dStartDt" as "dDate",'Realtime live feed' as "title",
'Live feed '|| (case when sm."cNotifytype" !='O' then 'will be start' else 'started' end)  || ' @ '|| to_char(sm."dStartDt",'hh:mi AM dd/mm/yyyy') || ' for case ' || cm."cCasename"  as "message",coalesce(u."cFname",'') || ' ' || coalesce(u."cLname",'') as "user"

from "UserMaster" u
join "RSessionDetail" d on d."nSesid" = nSesid and d."nUserid" = u."nUserid" and d."dDelDt" is null and d."bAssigned" is true -- 2026-12-07b: only a real assignment counts
join "RSessionMaster" sm on sm."nSesid" = d."nSesid" 
join "CaseMaster" cm on cm."nCaseid" = sm."nCaseid"
--where nullif(u."cToken",'') is not null
)
select t.* ,case when "cNotifytype" != 'O' then false else true end as "isScheduled",insert_notification("title","message","nUserid",case when "cNotifytype" != 'O' then null else "dStartDt" end) "nNTid"
from tbl t

;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

CREATE OR REPLACE FUNCTION public.et_realtime_livesession_bycaseid(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nCaseid uuid;nUserid uuid;

BEGIN

nCaseid := NULLIF(parameter ->> 'nCaseid','')::uuid;
nUserid := NULLIF(parameter ->> 'nUserid','')::uuid;

-- select * From "RSessionMaster" where "nCaseid" = 22
-- alter table "RSessionMaster" add column "isUploaded" boolean default false
-- select * from et_realtime_livesession_bycaseid('{""nCaseid"":22,""nUserid"":2}','r');fetch all in ""r""

 open ref for 
 
	select rs."nSesid"
	from "RSessionMaster" rs 
	join "RSessionDetail" d on  d."nSesid" = rs."nSesid"
	where d."nUserid" = nUserid and d."dDelDt" is null and d."bAssigned" is true /* 2026-12-07b: only a real assignment counts */ and rs."nCaseid" = nCaseid and rs."cStatus" = 'R' and "dStartDt"::date= now()::date 
	 and  rs."cSType" != 'D' ;
	

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

CREATE OR REPLACE FUNCTION public.get_livesession(nuserid uuid)
 RETURNS uuid
 LANGUAGE plpgsql
AS $function$
DECLARE
       result uuid := NULL;
	
BEGIN
	-- select get_livesession(2)
	
	WITH latest_sessions AS (
    SELECT
        rs."nSesid",
        rs."cName",
        rs."nCaseid",
        rs."dStartDt",
		rs."cStatus",
        LEAD(rs."dStartDt") OVER (PARTITION BY rs."nCaseid" ORDER BY rs."dStartDt") AS next_dStartDt
    FROM "RSessionMaster" rs
	join "RSessionDetail" d on  d."nSesid" = rs."nSesid"
	where d."nUserid" = nuserid and d."dDelDt" is null and d."bAssigned" is true /* 2026-12-07b: only a real assignment counts */ and  rs."cSType" != 'D' 
)
SELECT
    "nSesid"
   	into result
FROM
    latest_sessions
WHERE
   "dStartDt"::date = NOW()::date and "dStartDt" <= NOW() AND (next_dStartDt IS NULL OR next_dStartDt > NOW()) and "cStatus" !='C'
GROUP BY
    "nSesid", "cName", "nCaseid", "dStartDt" limit 1;
	
	
-- select get_livesession()
    RETURN result;
END;
$function$;

DO $x07b$ BEGIN
  IF to_regprocedure('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') IS NOT NULL THEN
    EXECUTE $b07b$CREATE OR REPLACE FUNCTION public.et_rtedge_assignments(parameter json, ref1 refcursor, ref2 refcursor, ref3 refcursor, ref4 refcursor, ref5 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_id     uuid;
    v_status text;
    v_ok     boolean;
BEGIN
    v_id := public.rtedge_uuid(parameter ->> 'nEdgeid');
    SELECT n."cStatus" INTO v_status FROM public."RtEdgeNode" n WHERE n."nEdgeid" = v_id AND n."dDelDt" IS NULL;
    v_ok := COALESCE(v_status = 'A', false);

    OPEN ref1 FOR
        SELECT CASE WHEN v_ok THEN 1 WHEN v_status IS NULL THEN -1 ELSE -2 END AS msg,
               CASE WHEN v_ok THEN 'Assignments'
                    WHEN v_status IS NULL THEN 'Venue box not found'
                    ELSE format('Venue box is not active (status %s)', v_status) END AS value,
               CASE WHEN v_ok THEN NULL
                    WHEN v_status IS NULL THEN 'NOT_FOUND'
                    WHEN v_status = 'Q' THEN 'QUARANTINED'
                    WHEN v_status = 'X' THEN 'REVOKED'
                    ELSE 'NOT_ACTIVE' END AS "cCode",
               v_id AS "nEdgeid", v_status AS "cStatus", now() AS "dServerNow";
    RETURN NEXT ref1;

    OPEN ref2 FOR
        SELECT rc."nCaseid", c."cCaseno", c."cCasename", c."isArchived", rc."dCreatedt" AS "dAssignedAt"
          FROM public."RtEdgeCase" rc
          JOIN public."CaseMaster" c ON c."nCaseid" = rc."nCaseid"
         WHERE v_ok AND rc."nEdgeid" = v_id
         ORDER BY c."cCaseno";
    RETURN NEXT ref2;

    OPEN ref3 FOR
        SELECT r."nSesid", r."nCaseid", r."cName", r."dStartDt", r."cTimezone", r."nLines", r."nPageno", r."nDays",
               r."cProtocol", r."cStatus", r."cSyncState", r."nIngestEpoch", r."nRebaseSeq", r."cParserVer",
               r."nHearingOpid", op."cFname" AS "cHearingOpFname", op."cLname" AS "cHearingOpLname",
               r."nPartNo", r."nPrevPartSesid", public.rtedge_successor(r."nSesid") AS "nNextPartSesid",
               r."cReporterIp", r."nReporterPort",
               r."cReporterSerial", r."nReporterBaud",
               (r."dDelDt" IS NOT NULL) AS "bDeleted",
               CASE WHEN r."cSyncState" = 'L' AND r."dDelDt" IS NULL THEN 'upsert' ELSE 'end' END AS "cOp"
          FROM public."RSessionMaster" r
          LEFT JOIN public."UserMaster" op ON op."nUserid" = r."nHearingOpid"
         WHERE v_ok AND r."nEdgeid" = v_id AND r."cFeedSource" = 'E' AND r."cSyncState" IN ('L', 'S')
         ORDER BY r."dStartDt", r."nSesid";
    RETURN NEXT ref3;

    OPEN ref4 FOR
        SELECT t."nCaseid", NULL::uuid AS "nSesid", t."nUserid", u."cFname", u."cLname", u."cStatus" AS "cUserStatus",
               bool_or(COALESCE(t."nRoleid" = public.rtedge_case_admin_role(), false)) AS "isCaseAdmin", 'T'::text AS "cSource"
          FROM public."TeamRelation" t
          JOIN public."RtEdgeCase" rc ON rc."nCaseid" = t."nCaseid" AND rc."nEdgeid" = v_id
          LEFT JOIN public."UserMaster" u ON u."nUserid" = t."nUserid"
         WHERE v_ok AND t."nUserid" IS NOT NULL
         GROUP BY t."nCaseid", t."nUserid", u."cFname", u."cLname", u."cStatus"
        UNION ALL
        SELECT DISTINCT r."nCaseid", d."nSesid", d."nUserid", u."cFname", u."cLname", u."cStatus",
               false, 'S'::text
          FROM public."RSessionDetail" d
          JOIN public."RSessionMaster" r ON r."nSesid" = d."nSesid"
          LEFT JOIN public."UserMaster" u ON u."nUserid" = d."nUserid"
         WHERE v_ok AND r."nEdgeid" = v_id AND r."cFeedSource" = 'E' AND r."cSyncState" IN ('L', 'S')
           AND r."dDelDt" IS NULL AND d."nUserid" IS NOT NULL
           AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE;  -- 2026-12-07b: only a real assignment counts (and an undeleted row)
    RETURN NEXT ref4;

    OPEN ref5 FOR
        SELECT u."nUserid", u."cFname", u."cLname"
          FROM public."UserMaster" u
         WHERE v_ok AND u."isAdmin" IS TRUE;
    RETURN NEXT ref5;
END
$function$$b07b$;
  END IF;
END $x07b$;

DO $x07b$ BEGIN
  IF to_regprocedure('public.et_rtedge_session_split(json, refcursor)') IS NOT NULL THEN
    EXECUTE $b07b$CREATE OR REPLACE FUNCTION public.et_rtedge_session_split(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_ses       uuid;
    v_by        uuid;
    v_apply     text;
    v_pver      text;
    v_name      text;
    v_start_raw text;
    v_start     timestamp;
    v_unic      text;
    v_user      text;
    v_note      text;
    v_p1        public."RSessionMaster"%ROWTYPE;
    v_next      uuid;
    v_p1no      smallint;
    v_p2        uuid;
    v_copied    integer := 0;
BEGIN
    v_ses       := public.rtedge_uuid(parameter ->> 'nSesid');
    v_by        := public.rtedge_uuid(parameter ->> 'nMasterid');
    v_apply     := COALESCE(upper(public.rtedge_text(parameter ->> 'cApply')), 'L');
    v_pver      := public.rtedge_text(parameter ->> 'cParserVer');
    v_name      := public.rtedge_text(parameter ->> 'cName');
    v_start_raw := public.rtedge_text(parameter ->> 'dStartDt');
    v_start     := public.rtedge_timestamp(v_start_raw);
    v_unic      := public.rtedge_text(parameter ->> 'cUnicuserid');
    v_user      := left(public.rtedge_text(parameter ->> 'cEclipseUsername'), 128);
    v_note      := left(public.rtedge_text(parameter ->> 'cNote'), 400);

    IF v_ses IS NULL THEN
        OPEN ref FOR SELECT -1 AS msg, 'nSesid is required' AS value, 'INVALID' AS "cCode";
        RETURN ref;
    END IF;
    IF v_apply NOT IN ('C', 'L') OR (v_apply = 'C' AND v_pver IS NULL) OR length(v_pver) > 60
       OR (v_start_raw IS NOT NULL AND v_start IS NULL) THEN
        OPEN ref FOR SELECT -1 AS msg, 'cApply is C or L (C needs cParserVer); dStartDt must be a timestamp' AS value, 'INVALID' AS "cCode";
        RETURN ref;
    END IF;

    SELECT * INTO v_p1 FROM public."RSessionMaster" WHERE "nSesid" = v_ses FOR UPDATE;
    IF NOT FOUND OR v_p1."dDelDt" IS NOT NULL THEN
        OPEN ref FOR SELECT -1 AS msg, 'Session not found' AS value, 'NOT_FOUND' AS "cCode";
        RETURN ref;
    END IF;
    IF NOT (public.rtedge_is_admin(v_by) OR COALESCE(v_by = v_p1."nHearingOpid", false)) THEN
        OPEN ref FOR SELECT -3 AS msg, 'Only a super-admin or the session''s hearing operator may split it' AS value, 'NOT_ALLOWED' AS "cCode";
        RETURN ref;
    END IF;
    IF v_p1."cFeedSource" IS DISTINCT FROM 'E' THEN
        OPEN ref FOR SELECT -2 AS msg, 'Only a venue-box session can be split to direct cloud' AS value, 'STATE' AS "cCode";
        RETURN ref;
    END IF;

    -- A repeat (double click, retried request) returns the existing Part 2.
    v_next := public.rtedge_successor(v_ses);
    IF v_next IS NOT NULL THEN
        OPEN ref FOR
            SELECT 1 AS msg, 'Already split' AS value, true AS "bAlready",
                   v_ses AS "nSesid", p2."nSesid" AS "nPart2Sesid", p2."nPartNo", p2."nCaseid", p2."cName", p2."dStartDt",
                   p2."cUnicuserid", p2."cApply", p2."cSyncState", p2."nLines", p2."cTimezone", p2."cProtocol",
                   v_p1."nEdgeid" AS "nEdgeid", 0 AS "nAssigneesCopied"
              FROM public."RSessionMaster" p2
             WHERE p2."nSesid" = v_next;
        RETURN ref;
    END IF;

    IF v_p1."cSyncState" IS NULL OR v_p1."cSyncState" NOT IN ('L', 'S') THEN
        OPEN ref FOR SELECT -2 AS msg, format('The session is sealed (%s); create a new session instead', COALESCE(v_p1."cSyncState"::text, '-')) AS value,
                            'SEALED' AS "cCode";
        RETURN ref;
    END IF;

    v_p1no  := COALESCE(v_p1."nPartNo", 1);
    v_start := COALESCE(v_start, public.rtedge_local_now(v_p1."cTimezone"));
    v_name  := COALESCE(v_name, COALESCE(v_p1."cName", 'Session') || ' (Part ' || (v_p1no + 1)::text || ')');
    v_unic  := COALESCE(v_unic, 'sess:' || gen_random_uuid()::text);

    -- Part 1: ended in the cloud, awaiting its box's tail and seal (the box gets op 'end' on its next hello).
    UPDATE public."RSessionMaster"
       SET "cSyncState" = 'S',
           "cStatus"    = 'C',
           "nPartNo"    = v_p1no,
           "dUpdatedt"  = now()
     WHERE "nSesid" = v_ses;

    -- Part 2: direct to cloud, live now, same case and hearing settings.
    INSERT INTO public."RSessionMaster"
           ("nCaseid", "cName", "dStartDt", "nDays", "nLines", "nPageno", "cUnicuserid", "cStatus", "cNotifytype",
            "cTimezone", "cSType", "cProtocol", "nRTSid", "bRefresh",
            "cFeedSource", "bEverEdge", "cApply", "nIngestEpoch", "cSyncState", "cParserVer", "nHearingOpid",
            "nPrevPartSesid", "nPartNo")
    VALUES (v_p1."nCaseid", v_name, v_start, v_p1."nDays", v_p1."nLines", v_p1."nPageno", v_unic, 'R', v_p1."cNotifytype",
            v_p1."cTimezone", COALESCE(v_p1."cSType", 'R'), v_p1."cProtocol", v_p1."nRTSid", v_p1."bRefresh",
            'D', false, v_apply, 1, CASE WHEN v_apply = 'C' THEN 'L' END, v_pver, v_p1."nHearingOpid",
            v_ses, v_p1no + 1)
    RETURNING "nSesid" INTO v_p2;

    -- 2026-12-07b: Part 2 keeps whether each row is a real assignment ("bAssigned"); preference rows stay false.
    INSERT INTO public."RSessionDetail" ("nSesid", "nUserid", "cUsertype", "cDefIssues", "cDefHIssues", "bAssigned")
    SELECT v_p2, d."nUserid", d."cUsertype", d."cDefIssues", d."cDefHIssues", d."bAssigned"
      FROM public."RSessionDetail" d
     WHERE d."nSesid" = v_ses AND d."dDelDt" IS NULL AND d."nUserid" IS NOT NULL;
    GET DIAGNOSTICS v_copied = ROW_COUNT;

    PERFORM public.rtedge_event(v_p1."nEdgeid", v_ses, 'split',
        jsonb_build_object('nPart2Sesid', v_p2, 'nPartNo', v_p1no + 1, 'cApply', v_apply,
                           'cPrevSyncState', v_p1."cSyncState", 'cEclipseUsername', v_user,
                           'bCredentialCopy', true, 'nAssigneesCopied', v_copied, 'cNote', v_note),
        v_by);
    PERFORM public.rtedge_event(NULL, v_p2, 'split_part',
        jsonb_build_object('nPrevPartSesid', v_ses, 'nPartNo', v_p1no + 1), v_by);

    OPEN ref FOR
        SELECT 1 AS msg, 'Split to direct cloud' AS value, false AS "bAlready",
               v_ses AS "nSesid", p2."nSesid" AS "nPart2Sesid", p2."nPartNo", p2."nCaseid", p2."cName", p2."dStartDt",
               p2."cUnicuserid", p2."cApply", p2."cSyncState", p2."nLines", p2."cTimezone", p2."cProtocol",
               v_p1."nEdgeid" AS "nEdgeid", v_copied AS "nAssigneesCopied"
          FROM public."RSessionMaster" p2
         WHERE p2."nSesid" = v_p2;
    RETURN ref;
END
$function$$b07b$;
  END IF;
END $x07b$;

COMMIT;
