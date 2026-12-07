-- 2026-12-07b_assignment_marker_sql.test.sql
--
-- Scratch-database test of 2026-12-07b_assignment_marker_sql.up.sql / .down.sql (Task 31 fix round 3, I1 + I2 + out of scope 3).
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates cut-down tables and stub helpers, installs the bodies as they were before
-- 07b (acl copies for the five public functions; the rt-edge bodies from 2026-10-03_rt_edge_12 / 2026-10-01_rt_edge_06;
-- md5 checked), then the up script (unless psql variable skip_up is set: the red run), and checks for each function that
-- a person whose only row is a preference row (bAssigned false) is not eligible / not sent / not listed, while a really
-- assigned person is; a soft-deleted assignment is not sent; the split copies the marker. Then second run, down, up.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-07b_assignment_marker_sql.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'refusing to run on database % (only etabella_scratch_acl_*)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE TABLE public."UserMaster" ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean DEFAULT false, "cFname" text, "cLname" text,
  "cProfile" text, "cToken" text, "cStatus" text);
CREATE TABLE public."CaseMaster" ("nCaseid" uuid PRIMARY KEY, "cCaseno" text, "cCasename" text, "isArchived" boolean DEFAULT false);
CREATE TABLE public."TeamRelation" ("nTRid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "nUserid" uuid,
  "cStatus" character(1), "nRoleid" uuid);
CREATE TABLE public."RSessionMaster" ("nSesid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "cName" text,
  "dStartDt" timestamp, "nDays" int, "nLines" int, "nPageno" int, "cUnicuserid" text, "nRTSid" uuid, "cNotifytype" text,
  "cTimezone" text, "cStatus" text, "cProtocol" text, "cSType" text DEFAULT 'R', "dDelDt" timestamp, "dUpdatedt" timestamp,
  "bRefresh" boolean, "cFeedSource" text, "bEverEdge" boolean, "cApply" text, "nIngestEpoch" int, "cSyncState" text,
  "nRebaseSeq" int, "cParserVer" text, "nHearingOpid" uuid, "nPrevPartSesid" uuid, "nPartNo" smallint, "nEdgeid" uuid,
  "cReporterIp" text, "nReporterPort" int, "cReporterSerial" text, "nReporterBaud" int);
CREATE TABLE public."RSessionDetail" ("nSDid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nSesid" uuid, "nUserid" uuid,
  "cUsertype" character varying, "dDelDt" timestamp, "cDefHIssues" jsonb, "cDefIssues" jsonb, "nLID" uuid,
  "bAssigned" boolean NOT NULL DEFAULT false);
CREATE TABLE public."RtEdgeNode" ("nEdgeid" uuid PRIMARY KEY, "cStatus" text, "dDelDt" timestamp);
CREATE TABLE public."RtEdgeCase" ("nEdgeid" uuid, "nCaseid" uuid, "dCreatedt" timestamp DEFAULT now());
CREATE TABLE public.t_notes ("nUserid" uuid, title text);

-- Stubs for the helpers the bodies call (signatures as on acl / in 2026-10-01_rt_edge_04_helpers.sql).
CREATE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean LANGUAGE sql STABLE AS $s$ SELECT false $s$;
CREATE FUNCTION public.insert_notification(title text, message text, userid uuid, ddate timestamp) RETURNS uuid LANGUAGE sql
  AS $s$ INSERT INTO public.t_notes VALUES (userid, title); SELECT gen_random_uuid() $s$;
CREATE FUNCTION public.rtedge_text(p_text text) RETURNS text LANGUAGE sql IMMUTABLE AS $s$ SELECT NULLIF(btrim(p_text), '') $s$;
CREATE FUNCTION public.rtedge_uuid(p_text text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $s$ SELECT NULLIF(btrim(p_text), '')::uuid $s$;
CREATE FUNCTION public.rtedge_timestamp(p_text text) RETURNS timestamp LANGUAGE sql IMMUTABLE AS $s$ SELECT NULLIF(btrim(p_text), '')::timestamp $s$;
CREATE FUNCTION public.rtedge_is_admin(p_user uuid) RETURNS boolean LANGUAGE sql STABLE AS $s$ SELECT true $s$;
CREATE FUNCTION public.rtedge_case_admin_role() RETURNS uuid LANGUAGE sql STABLE AS $s$ SELECT NULL::uuid $s$;
CREATE FUNCTION public.rtedge_local_now(p_tz text) RETURNS timestamp LANGUAGE sql STABLE AS $s$ SELECT now()::timestamp $s$;
CREATE FUNCTION public.rtedge_successor(p_ses uuid) RETURNS uuid LANGUAGE sql STABLE
  AS $s$ SELECT r."nSesid" FROM public."RSessionMaster" r WHERE r."nPrevPartSesid" = p_ses AND r."dDelDt" IS NULL LIMIT 1 $s$;
CREATE FUNCTION public.rtedge_event(p_edge uuid, p_ses uuid, p_type text, p_data jsonb, p_by uuid) RETURNS bigint LANGUAGE sql AS $s$ SELECT 1::bigint $s$;

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The bodies before 2026-12-07b.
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
    OR (EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL)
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
where "nSesid" = nSesid;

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
join "RSessionDetail" d on d."nSesid" = nSesid and d."nUserid" = u."nUserid"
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
	where d."nUserid" = nUserid and rs."nCaseid" = nCaseid and rs."cStatus" = 'R' and "dStartDt"::date= now()::date 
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
	where d."nUserid" = nuserid and  rs."cSType" != 'D' 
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

CREATE OR REPLACE FUNCTION public.et_rtedge_assignments(parameter json, ref1 refcursor, ref2 refcursor, ref3 refcursor, ref4 refcursor, ref5 refcursor)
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
           AND r."dDelDt" IS NULL AND d."nUserid" IS NOT NULL;
    RETURN NEXT ref4;

    OPEN ref5 FOR
        SELECT u."nUserid", u."cFname", u."cLname"
          FROM public."UserMaster" u
         WHERE v_ok AND u."isAdmin" IS TRUE;
    RETURN NEXT ref5;
END
$function$;

CREATE OR REPLACE FUNCTION public.et_rtedge_session_split(parameter json, ref refcursor)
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

    INSERT INTO public."RSessionDetail" ("nSesid", "nUserid", "cUsertype", "cDefIssues", "cDefHIssues")
    SELECT v_p2, d."nUserid", d."cUsertype", d."cDefIssues", d."cDefHIssues"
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
$function$;


CREATE FUNCTION pg_temp.h(sig text) RETURNS text LANGUAGE sql AS $h$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure(sig) $h$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $c$ BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $c$;
SELECT pg_temp.check('H0 fixture: the installed bodies are the ones the drift guard names as known', pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'af60cdb4388927e6dc697367c7a73529' AND pg_temp.h('public.et_realtime_assignedusers(json, refcursor)') = '0625b4fff1084fc31274f74cac5691cc' AND pg_temp.h('public.et_realtime_notification_users(json, refcursor)') = 'b29cfdb610d493beaca872878452011b' AND pg_temp.h('public.et_realtime_livesession_bycaseid(json, refcursor)') = '444c7fedf28fa3b85acecdc3f2f73a37' AND pg_temp.h('public.get_livesession(uuid)') = '072ead67574ccc51ed82a9653451224b' AND pg_temp.h('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') = '41bff62a0189720685ec400c897be81b' AND pg_temp.h('public.et_rtedge_session_split(json, refcursor)') = 'c6d6269be5eda8efa778be74eb16dd5c', '');

-- Fixture. Case C, session S (live today, venue box E), people:
--   A assigned (bAssigned true), P preference-only (false, cDefHIssues), D assigned but soft-deleted, none on the team.
INSERT INTO public."UserMaster" ("nUserid", "cFname") VALUES
  ('a0000000-0000-4000-8000-00000000000a', 'A'), ('a0000000-0000-4000-8000-00000000000b', 'P'), ('a0000000-0000-4000-8000-00000000000d', 'D'),
  ('a0000000-0000-4000-8000-0000000000ff', 'Admin');
INSERT INTO public."CaseMaster" VALUES ('c0000000-0000-4000-8000-000000000001', 'C-1', 'Case one');
INSERT INTO public."RtEdgeNode" VALUES ('e0000000-0000-4000-8000-000000000001', 'A', NULL);
INSERT INTO public."RtEdgeCase" ("nEdgeid", "nCaseid") VALUES ('e0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001');
INSERT INTO public."RSessionMaster" ("nSesid", "nCaseid", "cName", "dStartDt", "cStatus", "cSType", "cNotifytype", "cTimezone",
  "cFeedSource", "cSyncState", "nEdgeid", "nHearingOpid") VALUES
  ('50000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'S', now()::timestamp - interval '1 minute', 'R', 'R', 'O', 'UTC',
   'E', 'L', 'e0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-0000000000ff');
INSERT INTO public."RSessionDetail" ("nSesid", "nUserid", "cUsertype", "dDelDt", "cDefHIssues", "bAssigned") VALUES
  ('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000a', 'O', NULL, NULL, true),
  ('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000b', NULL, NULL, '[]', false),
  ('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000d', 'O', now(), NULL, true);

-- Opens cursors with `call` (a SELECT that opens them), then returns column `col` of every row of cursor `cur`, sorted.
CREATE FUNCTION pg_temp.cur(call text, cur text, col text) RETURNS text[] LANGUAGE plpgsql AS $i$
DECLARE c refcursor := cur; r record; out text[] := '{}'; n text;
BEGIN
  EXECUTE call;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; out := out || (to_jsonb(r) ->> col); END LOOP;
  -- close every cursor the call opened (multi-cursor functions), so the next call may reuse the names
  FOR n IN SELECT name FROM pg_cursors WHERE name ~ '^[a-z][a-z0-9]*$' LOOP EXECUTE format('CLOSE %I', n); END LOOP;
  RETURN (SELECT coalesce(array_agg(x ORDER BY x), '{}') FROM unnest(out) x);
END $i$;

\if :{?skip_up}
\echo 'skip_up set: checking the OLD bodies (expected to FAIL at E1)'
\else
\ir 2026-12-07b_assignment_marker_sql.up.sql
\endif

SELECT pg_temp.check('E1 rt_entry_eligible: a preference-only row is not an assignment',
  public.rt_entry_eligible('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000b') IS FALSE, '');
SELECT pg_temp.check('E2 rt_entry_eligible: a real assignee is eligible; a soft-deleted one is not',
  public.rt_entry_eligible('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000a')
  AND NOT public.rt_entry_eligible('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000d'), '');

SELECT pg_temp.check('A1 et_realtime_assignedusers: only the real, undeleted assignee is ticked',
  pg_temp.cur($q$SELECT public.et_realtime_assignedusers('{"nSesid":"50000000-0000-4000-8000-000000000001"}', 'au')$q$, 'au', 'nUserid')
  = ARRAY['a0000000-0000-4000-8000-00000000000a'],
  array_to_string(pg_temp.cur($q$SELECT public.et_realtime_assignedusers('{"nSesid":"50000000-0000-4000-8000-000000000001"}', 'au')$q$, 'au', 'nUserid'), ','));
SELECT pg_temp.check('N1 et_realtime_notification_users: only the real, undeleted assignee is told',
  pg_temp.cur($q$SELECT public.et_realtime_notification_users('{"nSesid":"50000000-0000-4000-8000-000000000001"}', 'nu')$q$, 'nu', 'nUserid')
  = ARRAY['a0000000-0000-4000-8000-00000000000a'], '');
SELECT pg_temp.check('L1 et_realtime_livesession_bycaseid: the assignee gets the live session, the preference-only person does not',
  pg_temp.cur($q$SELECT public.et_realtime_livesession_bycaseid('{"nCaseid":"c0000000-0000-4000-8000-000000000001","nUserid":"a0000000-0000-4000-8000-00000000000a"}', 'l1')$q$, 'l1', 'nSesid')
  = ARRAY['50000000-0000-4000-8000-000000000001']
  AND pg_temp.cur($q$SELECT public.et_realtime_livesession_bycaseid('{"nCaseid":"c0000000-0000-4000-8000-000000000001","nUserid":"a0000000-0000-4000-8000-00000000000b"}', 'l2')$q$, 'l2', 'nSesid') = '{}'
  AND pg_temp.cur($q$SELECT public.et_realtime_livesession_bycaseid('{"nCaseid":"c0000000-0000-4000-8000-000000000001","nUserid":"a0000000-0000-4000-8000-00000000000d"}', 'l3')$q$, 'l3', 'nSesid') = '{}', '');
SELECT pg_temp.check('G1 get_livesession(uuid): the assignee only',
  public.get_livesession('a0000000-0000-4000-8000-00000000000a'::uuid) = '50000000-0000-4000-8000-000000000001'
  AND public.get_livesession('a0000000-0000-4000-8000-00000000000b'::uuid) IS NULL
  AND public.get_livesession('a0000000-0000-4000-8000-00000000000d'::uuid) IS NULL, '');
SELECT pg_temp.check('R1 et_rtedge_assignments ref4: the box gets the real, undeleted assignee as a session assignee, nobody else',
  pg_temp.cur($q$SELECT count(*) FROM public.et_rtedge_assignments('{"nEdgeid":"e0000000-0000-4000-8000-000000000001"}', 'r1', 'r2', 'r3', 'r4', 'r5')$q$, 'r4', 'nUserid')
  = ARRAY['a0000000-0000-4000-8000-00000000000a'],
  array_to_string(pg_temp.cur($q$SELECT count(*) FROM public.et_rtedge_assignments('{"nEdgeid":"e0000000-0000-4000-8000-000000000001"}', 'r1', 'r2', 'r3', 'r4', 'r5')$q$, 'r4', 'nUserid'), ','));
-- The split last (it ends the session).
CREATE TEMP TABLE t_split AS SELECT 1 AS done;
SELECT pg_temp.check('P0 et_rtedge_session_split answers msg 1',
  pg_temp.cur($q$SELECT public.et_rtedge_session_split('{"nSesid":"50000000-0000-4000-8000-000000000001","nMasterid":"a0000000-0000-4000-8000-0000000000ff"}', 'sp')$q$, 'sp', 'msg') = ARRAY['1'], '');
SELECT pg_temp.check('P1 et_rtedge_session_split: Part 2 keeps the marker (assignee true, preference row false, deleted row not copied)',
  (SELECT array_agg(d."nUserid"::text || ':' || d."bAssigned"::text ORDER BY d."nUserid")
     FROM public."RSessionDetail" d JOIN public."RSessionMaster" r ON r."nSesid" = d."nSesid"
    WHERE r."nPrevPartSesid" = '50000000-0000-4000-8000-000000000001')
  = ARRAY['a0000000-0000-4000-8000-00000000000a:true', 'a0000000-0000-4000-8000-00000000000b:false'],
  (SELECT array_to_string(array_agg(d."nUserid"::text || ':' || d."bAssigned"::text ORDER BY d."nUserid"), ',')
     FROM public."RSessionDetail" d JOIN public."RSessionMaster" r ON r."nSesid" = d."nSesid"
    WHERE r."nPrevPartSesid" = '50000000-0000-4000-8000-000000000001'));

\if :{?skip_up}
\echo 'skip_up: stop here'
\quit
\endif

SELECT pg_temp.check('S1 after up: the 2026-12-07b bodies', pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'ea1a40780251287d616c580538595d9e' AND pg_temp.h('public.et_realtime_assignedusers(json, refcursor)') = '1d1ad6e8ef43ee35a8ad9000309bd4e2' AND pg_temp.h('public.et_realtime_notification_users(json, refcursor)') = '9454105bbdab15d3312e7f13ae95c745' AND pg_temp.h('public.et_realtime_livesession_bycaseid(json, refcursor)') = '3d9722523bf17579f4ac6e41188a48c4' AND pg_temp.h('public.get_livesession(uuid)') = '6fb3e9d5bda05592fca2f18f0c3ca562' AND pg_temp.h('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') = 'c5434d86a8835fa992737a32a4831001' AND pg_temp.h('public.et_rtedge_session_split(json, refcursor)') = '58d506c80e50ffd2f912184f776e2dec', '');
\ir 2026-12-07b_assignment_marker_sql.up.sql
SELECT pg_temp.check('S2 second run: unchanged', pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'ea1a40780251287d616c580538595d9e' AND pg_temp.h('public.et_realtime_assignedusers(json, refcursor)') = '1d1ad6e8ef43ee35a8ad9000309bd4e2' AND pg_temp.h('public.et_realtime_notification_users(json, refcursor)') = '9454105bbdab15d3312e7f13ae95c745' AND pg_temp.h('public.et_realtime_livesession_bycaseid(json, refcursor)') = '3d9722523bf17579f4ac6e41188a48c4' AND pg_temp.h('public.get_livesession(uuid)') = '6fb3e9d5bda05592fca2f18f0c3ca562' AND pg_temp.h('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') = 'c5434d86a8835fa992737a32a4831001' AND pg_temp.h('public.et_rtedge_session_split(json, refcursor)') = '58d506c80e50ffd2f912184f776e2dec', '');
\ir 2026-12-07b_assignment_marker_sql.down.sql
SELECT pg_temp.check('S3 down: the known bodies are back', pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'af60cdb4388927e6dc697367c7a73529' AND pg_temp.h('public.et_realtime_assignedusers(json, refcursor)') = '0625b4fff1084fc31274f74cac5691cc' AND pg_temp.h('public.et_realtime_notification_users(json, refcursor)') = 'b29cfdb610d493beaca872878452011b' AND pg_temp.h('public.et_realtime_livesession_bycaseid(json, refcursor)') = '444c7fedf28fa3b85acecdc3f2f73a37' AND pg_temp.h('public.get_livesession(uuid)') = '072ead67574ccc51ed82a9653451224b' AND pg_temp.h('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') = '41bff62a0189720685ec400c897be81b' AND pg_temp.h('public.et_rtedge_session_split(json, refcursor)') = 'c6d6269be5eda8efa778be74eb16dd5c', '');
SELECT pg_temp.check('S3b down: a preference-only row counts again (old behaviour restored)',
  public.rt_entry_eligible('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-00000000000b') IS TRUE, '');
\ir 2026-12-07b_assignment_marker_sql.up.sql
SELECT pg_temp.check('S4 up again after down', pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'ea1a40780251287d616c580538595d9e' AND pg_temp.h('public.et_realtime_assignedusers(json, refcursor)') = '1d1ad6e8ef43ee35a8ad9000309bd4e2' AND pg_temp.h('public.et_realtime_notification_users(json, refcursor)') = '9454105bbdab15d3312e7f13ae95c745' AND pg_temp.h('public.et_realtime_livesession_bycaseid(json, refcursor)') = '3d9722523bf17579f4ac6e41188a48c4' AND pg_temp.h('public.get_livesession(uuid)') = '6fb3e9d5bda05592fca2f18f0c3ca562' AND pg_temp.h('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') = 'c5434d86a8835fa992737a32a4831001' AND pg_temp.h('public.et_rtedge_session_split(json, refcursor)') = '58d506c80e50ffd2f912184f776e2dec', '');
-- Without the venue-box schema the rt-edge parts are skipped and the rest still applies.
DROP FUNCTION public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor);
DROP FUNCTION public.et_rtedge_session_split(json, refcursor);
\ir 2026-12-07b_assignment_marker_sql.down.sql
SELECT pg_temp.check('S5 no rt-edge schema: down applies to the rest and does not create the rt-edge functions',
  to_regprocedure('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') IS NULL
  AND to_regprocedure('public.et_rtedge_session_split(json, refcursor)') IS NULL
  AND pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'af60cdb4388927e6dc697367c7a73529', '');
\ir 2026-12-07b_assignment_marker_sql.up.sql
SELECT pg_temp.check('S6 no rt-edge schema: up applies to the rest', pg_temp.h('public.rt_entry_eligible(uuid, uuid)') = 'ea1a40780251287d616c580538595d9e'
  AND to_regprocedure('public.et_rtedge_assignments(json, refcursor, refcursor, refcursor, refcursor, refcursor)') IS NULL, '');

\echo 'ALL TASK 31 FIX ROUND 3 (07b) ASSIGNMENT MARKER SQL TESTS PASSED'
