-- 2026-12-07a_rsessiondetail_assigned_marker.up.sql
--
-- Why
-- ---
-- Task 31 fix round 2 (I3; owner decision 2026-12-06 "Add a marker"). A row in "RSessionDetail" is written by a real
-- assignment (session/assign: et_realtime_assignment; the desktop/venue session sync: et_realtime_sync_sessions) and
-- ALSO by preference paths (issue/setdefault: et_realtime_defaultvalueupdate; issue/updateHighlightIssueIds:
-- et_realtime_update_default_h_issue; the venue box upload of a person's default issues: et_realtime_sync_sessiondetail).
-- The access checks read any undeleted row as an assignment, so a preference row let a removed member back into a case.
-- No existing column separates the two (task-31-report.md, Fix round 1, I3).
--
-- What
-- ----
--   * "RSessionDetail"."bAssigned" boolean NOT NULL DEFAULT false (new column; every existing row reads false).
--   * et_realtime_assignment (replaced): new rows get "bAssigned" = true, and a person in the list who already has a
--     row on the session (the old body kept that row untouched) gets "bAssigned" = true. Everything else unchanged
--     (including the delete of people left out of the list).
--   * et_realtime_sync_sessions (replaced): the team rows it inserts for a newly synced session get "bAssigned" = true.
--   * Not changed (stay false): et_realtime_defaultvalueupdate, et_realtime_update_default_h_issue,
--     et_realtime_sync_sessiondetail (venue box upload: only rows that carry default issues / highlight preferences,
--     apps/realtime/src/services/sync/sync.service.ts sessionDetail(); not an assignment), et_realtime_insertupdate_session
--     (soft delete only).
--   The apps read "bAssigned" IS TRUE AND "dDelDt" IS NULL wherever an assignment grants access.
--
-- Rows
-- ----
-- ALTER TABLE ADD COLUMN (with its default) and CREATE OR REPLACE FUNCTION only. No existing value is changed; no
-- DELETE, UPDATE, TRUNCATE or DROP. Old rows stay false until a separate, approved decision
-- (2026-12-07a_rsessiondetail_assigned_marker_backfill.sql is the candidate).
--
-- Safety
-- ------
--   * One transaction; database guard as the other 2026-12 migrations (etabella.expected_database, default
--     etabella_tech_uuid).
--   * Column guard: "bAssigned" must be absent, or boolean NOT NULL DEFAULT false (a second run); anything else stops.
--   * Drift guard (md5 of the whitespace-collapsed body); anything else stops with "Drift" and changes nothing:
--       et_realtime_assignment 9dc945f018d045e32cc25b7701948f56 (before) | 9c102ade5b10e436be929d10715107cb (here)
--       et_realtime_sync_sessions 175a680531bfecc817c12f3b43de477a (2026-12-06i) | fac6e48009ad80820bbf6569af59184c (here)
--     A second run changes nothing.
--   * Same signatures, language, volatility and owner as before (not SECURITY DEFINER).
--   * SymmetricDS: the capture triggers on "RSessionDetail" list their columns; the new column is not captured until
--     the triggers are rebuilt (the engine is not running).
--   * Test: 2026-12-07a_rsessiondetail_assigned_marker.test.sql (new scratch database only).
--   * Rollback: 2026-12-07a_rsessiondetail_assigned_marker.down.sql (restores the previous bodies, drops the column). Not run.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-07a_rsessiondetail_assigned_marker.up.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the RSessionDetail assignment marker migration';
  END IF;
END $$;

DO $$
DECLARE
  h_a text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_assignment(json, refcursor)'));
  h_s text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)'));
  c record;
BEGIN
  IF h_a IS NULL OR h_s IS NULL THEN
    RAISE EXCEPTION 'et_realtime_assignment / et_realtime_sync_sessions do not exist; nothing was changed';
  END IF;
  IF h_a NOT IN ('9dc945f018d045e32cc25b7701948f56', '9c102ade5b10e436be929d10715107cb') THEN
    RAISE EXCEPTION 'Drift: et_realtime_assignment (md5 %) is neither the known body nor this script''s own; nothing was changed', h_a;
  END IF;
  IF h_s NOT IN ('175a680531bfecc817c12f3b43de477a', 'fac6e48009ad80820bbf6569af59184c') THEN
    RAISE EXCEPTION 'Drift: et_realtime_sync_sessions (md5 %) is neither the 2026-12-06i body nor this script''s own; nothing was changed', h_s;
  END IF;
  SELECT data_type, is_nullable, column_default INTO c FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'RSessionDetail' AND column_name = 'bAssigned';
  IF FOUND AND (c.data_type <> 'boolean' OR c.is_nullable <> 'NO' OR c.column_default IS DISTINCT FROM 'false') THEN
    RAISE EXCEPTION 'Drift: "RSessionDetail"."bAssigned" exists as % nullable=% default=%; nothing was changed', c.data_type, c.is_nullable, c.column_default;
  END IF;
END $$;

ALTER TABLE public."RSessionDetail" ADD COLUMN IF NOT EXISTS "bAssigned" boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN public."RSessionDetail"."bAssigned" IS 'true only when a real assignment wrote or confirmed the row (et_realtime_assignment, et_realtime_sync_sessions); preference rows stay false (2026-12-07a)';

CREATE OR REPLACE FUNCTION public.et_realtime_assignment(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nCaseid uuid;nSesid uuid;jUserid jsonb;nRTSid uuid;cNotifytype text;

BEGIN

nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
nSesid := NULLIF(parameter ->>'nSesid','')::uuid;
jUserid := parameter ->>'jUserid';
nRTSid := NULLIF(parameter ->>'nRTSid','')::uuid;
cNotifytype := parameter ->>'cNotifytype';
/*
select * from et_realtime_assignment ('{"nCaseid":22,"nSesid":3,"nRTSid":1,"cNotifytype":"N","jUserid":"[{\"u\":4,\"t\":\"O\"},{\"u\":59,\"t\":\"O\"},{\"u\":123,\"t\":\"T\"},{\"u\":304,\"t\":\"T\"},{\"u\":36,\"t\":\"T\"},{\"u\":142,\"t\":\"T\"},{\"u\":216,\"t\":\"T\"}]","cUnicuserid":"mw0a2bm2od"}','r1');fetch all in "r1";
select * from "RSessionMaster"
select * from "RSessionDetail" where "nSesid" = 10
select * from "RealtimeServers"
select * from "UserMaster"
*/

update "RSessionMaster" set "nRTSid" = nRTSid,"cNotifytype"=cNotifytype  where "nSesid" = nSesid;

delete from "RSessionDetail" where "nSesid" = nSesid and (jUserid @> ('{"u":"'|| "nUserid" ||'"}')::jsonb ) = false;

insert into "RSessionDetail"("nSesid","nUserid","cUsertype","bAssigned")
select nSesid,t."u",t."t",true From jsonb_to_recordset(jUserid) as t("u" uuid,"t" text) 
where not exists (select * from "RSessionDetail" sd where sd."nSesid" = nSesid and sd."nUserid" = t."u");

-- 2026-12-07a: a person already on the session (for example a row issue/setdefault made) is now really assigned.
update "RSessionDetail" sd set "bAssigned" = true
from jsonb_to_recordset(jUserid) as t("u" uuid,"t" text)
where sd."nSesid" = nSesid and sd."nUserid" = t."u" and sd."bAssigned" is distinct from true;

open ref for
select 1 as msg,'Assigned' as value,nSesid as "nSesid"
;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

CREATE OR REPLACE FUNCTION public.et_realtime_sync_sessions(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    jSessions jsonb;jUsers jsonb;jServers jsonb;rec RECORD;x record;
    nUId uuid;nRTSid uuid;nCaseid uuid;nSesid uuid;jUpdatedSessions jsonb;jDeleted jsonb;
    v_zero_uuid uuid := '00000000-0000-0000-0000-000000000000'::uuid;

BEGIN
    jSessions := parameter ->> 'jSessions';
    jUsers := parameter ->> 'jUsers';
    jServers := parameter ->> 'jServers';
	jDeleted := parameter ->> 'jDeleted';

-- select * from et_realtime_sync_sessions ('{"jSessions":"[]","jUsers":"[]","jServers":"[]"}','r1');fetch all in "r1";

drop table if exists temp_users;
create temp table temp_users as 
select NULLIF(COALESCE("nUserid"::text, ''), '')::uuid as "nUserid","nId","cEmail" from jsonb_to_recordset(jUsers) as ("cEmail" text,"nId" int,"nUserid" text);

drop table if exists temp_servers;
create temp table temp_servers as 
select * from jsonb_to_recordset(jServers) as ("nId" int,"nUserid" uuid,"cName" text,"cUrl" text,"nPort" int,"nRTSid" uuid);

drop table if exists temp_sessions;
create temp table temp_sessions as 
select * from jsonb_to_recordset(jSessions) as ("nId" int,"nUserid" uuid,"nSesid" uuid,"nRTSid" uuid,"cCaseno" text,"cName" text,"cUnicuserid" text,"dStartDt" timestamp,"nDays" int,"nLines" int,"nPageno" int,"cTimezone" text,"cStatus" text,"cMsg" text,"cRStatus" text,"nCaseid" uuid,"cProtocol" text);

drop table if exists temp_deleted_session;
create temp table temp_deleted_session as 
select * from jsonb_to_recordset(jDeleted) as ("nId" int,"nSesid" uuid);

update "temp_users" t set "nUserid" = u."nUserid" from "UserMaster" u where upper(trim(u."cEmail")) = upper(trim(t."cEmail"));

update "RSessionMaster" s set "cStatus" = 'C',"dDelDt" = now() from temp_deleted_session t where t."nSesid" = s."nSesid";

   FOR x IN SELECT * FROM temp_servers
	LOOP
		if exists (select * from "RealtimeServers" r where r."cUrl" = x."cUrl" and r."nPort" = x."nPort") then
			select "nRTSid" into nRTSid from "RealtimeServers" r where r."cUrl" = x."cUrl" and r."nPort" = x."nPort" limit 1;
		else
			insert into "RealtimeServers"("cUrl","nPort","cName")
			values(x."cUrl",x."nPort",x."cName") returning "nRTSid" into nRTSid;		
		end if;

		update temp_servers t set "nRTSid" = nRTSid where t."nId" = x."nId";
   END LOOP;

   FOR rec IN SELECT * FROM temp_sessions
	LOOP
		select * into x from temp_sessions t where t."nId" = rec."nId";
		select s."nRTSid" into nRTSid from "temp_servers" s where s."nId" = x."nRTSid" limit 1;
		if(x."nSesid" IS NOT NULL) then
			update "RSessionMaster" r set "cName" = x."cName","dStartDt" = x."dStartDt",
			"nLines" = x."nLines","nPageno" = x."nPageno", "nRTSid" = COALESCE(nRTSid, v_zero_uuid),"cStatus" = coalesce(x."cRStatus",'P'),
			"dUpdatedt" = now(),"cProtocol" = x."cProtocol"
			where r."nSesid" = x."nSesid";
			nSesid = x."nSesid";
		else
			select "nCaseid" into nCaseid from "CaseMaster" c where trim(upper(c."cCaseno")) = trim(upper(x."cCaseno")) limit 1;
			if(nCaseid IS NOT NULL) then
			    INSERT INTO "RSessionMaster"("nCaseid", "cName", "dStartDt", "nDays", "nLines", "nPageno", "cUnicuserid","nRTSid","cNotifytype","cTimezone","cStatus","cProtocol")
			    values(nCaseid,x."cName",x."dStartDt",x."nDays",x."nLines",x."nPageno",x."cUnicuserid",COALESCE(nRTSid, v_zero_uuid),'O',x."cTimezone",coalesce(x."cRStatus",'P'),x."cProtocol") returning "nSesid" into nSesid;
				
				insert into "RSessionDetail" ("nSesid","nUserid","cUsertype","bAssigned")
					select nSesid,t."nUserid",'T',true 
					From "TeamRelation" t where "nCaseid" = nCaseid and t."cStatus" = 'A';

				update temp_sessions t set "cStatus" = 'C',"nSesid" = nSesid,"nCaseid"=nCaseid where t."nId" = x."nId";
			else
				update temp_sessions t set "cStatus" = 'F',"cMsg" = 'Case no invalid' where t."nId" = x."nId";
			end if;
		end if;
   END LOOP;

jUpdatedSessions = (
	select jsonb_agg(t) 
		from ( 
			select s."nId",s."nSesid",s."nCaseid",s."cStatus",s."cMsg",coalesce(s."cRStatus",'P') as "cRStatus",
			s."dStartDt" as "dDate",((s."dStartDt"::Date)::timestamp + interval '1 day') "dEnddt",
			coalesce(c."cCasename",'') as "cCasename",coalesce(c."cCaseno",'') as "cCaseno",
			coalesce(c."cClaimant",'') as "cClaimant",coalesce(c."cRespondent",'') as "cRespondent",
			coalesce(c."cIndexheader",'') as "cIndexheader",coalesce(c."cDesc",'') as "cDesc",
			coalesce(c."cTClaimant",'') as "cTClaimant",coalesce(c."cTRespondent",'') as "cTRespondent"
			from "temp_sessions" s
			left join "CaseMaster" c on c."nCaseid" = s."nCaseid"
		)t
	);
	
	
jUpdatedSessions = (
	select jsonb_agg(t) 
		from ( 
	
			select s."nSesid" "nId",s."nSesid",s."nCaseid",s."cStatus",'' "cMsg",'C' as "cRStatus",
			s."dStartDt" as "dDate",((s."dStartDt"::Date)::timestamp + interval '1 day') "dEnddt"  ,
			coalesce(c."cCasename",'') as "cCasename",coalesce(c."cCaseno",'') as "cCaseno",
			coalesce(c."cClaimant",'') as "cClaimant",coalesce(c."cRespondent",'') as "cRespondent",
			coalesce(c."cIndexheader",'') as "cIndexheader",coalesce(c."cDesc",'') as "cDesc",
			coalesce(c."cTClaimant",'') as "cTClaimant",coalesce(c."cTRespondent",'') as "cTRespondent"
			from "RSessionMaster"  s
			left join "CaseMaster" c on c."nCaseid" = s."nCaseid"
			where s."nSesid" in (  'b5f2d9f8-f3cb-4297-8d7f-65812b904cb2')
	
		)t
	);

	
open ref for select 1 as msg,coalesce(jUpdatedSessions,'[]'::jsonb) as "jUpdatedSessions";

    RETURN ref;
END;
$function$;

COMMIT;
