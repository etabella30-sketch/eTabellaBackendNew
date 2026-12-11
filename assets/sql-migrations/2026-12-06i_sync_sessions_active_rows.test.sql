-- 2026-12-06i_sync_sessions_active_rows.test.sql
--
-- Scratch-database test of 2026-12-06i_sync_sessions_active_rows.up.sql (Task 30 fix round 2, N2), with one down/up round trip.
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates the cut-down tables the function touches, installs the body as it was
-- before 06i (acl copy; md5 checked), then this script's up script (unless psql variable skip_up is set: the red run),
-- and checks the team-row insert (see N0: the acl body cannot run a sync end to end). Nothing is deleted; the writes are the
-- fixture's INSERTs and what the function itself writes inside the scratch database.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06i_sync_sessions_active_rows.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'refusing to run on database % (only etabella_scratch_acl_*)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE TABLE public."UserMaster" ("nUserid" uuid PRIMARY KEY, "cEmail" text);
CREATE TABLE public."CaseMaster" ("nCaseid" uuid PRIMARY KEY, "cCaseno" text, "cCasename" text, "cClaimant" text, "cRespondent" text,
  "cIndexheader" text, "cDesc" text, "cTClaimant" text, "cTRespondent" text);
CREATE TABLE public."TeamRelation" ("nTRid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "nUserid" uuid, "cStatus" character(1));
CREATE TABLE public."RealtimeServers" ("nRTSid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "cUrl" text, "nPort" int, "cName" text);
CREATE TABLE public."RSessionMaster" ("nSesid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "cName" text,
  "dStartDt" timestamp, "nDays" int, "nLines" int, "nPageno" int, "cUnicuserid" text, "nRTSid" uuid, "cNotifytype" text,
  "cTimezone" text, "cStatus" text, "cProtocol" text, "dDelDt" timestamp, "dUpdatedt" timestamp);
CREATE TABLE public."RSessionDetail" ("nSDid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nSesid" uuid, "nUserid" uuid, "cUsertype" text,
  "dDelDt" timestamp);

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The body before 2026-12-06i (acl database, pg_get_functiondef, 2026-12-06).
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
				
				insert into "RSessionDetail" ("nSesid","nUserid","cUsertype")
					select nSesid,t."nUserid",'T' 
					From "TeamRelation" t where "nCaseid" = nCaseid;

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
$function$
;

CREATE FUNCTION pg_temp.h() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)') $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;
SELECT pg_temp.check('H0 fixture: the installed body is the acl body the drift guard names as before', pg_temp.h() = '3e7936bdd827f2e76f6ca2a78eecc85c', pg_temp.h());

-- Fixture: case K1 (cCaseno K-1) with ACTIVE users a1, a2 and INACTIVE user i1 (only an inactive row) and m1 (one
-- inactive and one active row); case K2 with inactive user i2.
INSERT INTO public."UserMaster" VALUES ('a0000000-0000-4000-8000-000000000001', 'a1@x'), ('a0000000-0000-4000-8000-000000000002', 'a2@x'),
  ('a0000000-0000-4000-8000-000000000003', 'i1@x'), ('a0000000-0000-4000-8000-000000000004', 'm1@x'), ('a0000000-0000-4000-8000-000000000005', 'i2@x');
INSERT INTO public."CaseMaster" ("nCaseid", "cCaseno", "cCasename") VALUES ('c0000000-0000-4000-8000-000000000001', 'K-1', 'K one'),
  ('c0000000-0000-4000-8000-000000000002', 'K-2', 'K two');
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "cStatus") VALUES
  ('c0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'A'),
  ('c0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000002', 'A'),
  ('c0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000003', 'I'),
  ('c0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000004', 'I'),
  ('c0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000004', 'A'),
  ('c0000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000005', 'I');

CREATE FUNCTION pg_temp.sync(caseno text, name text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE s uuid; c refcursor := 'sync_ref';
BEGIN
  PERFORM public.et_realtime_sync_sessions(json_build_object(
    'jSessions', json_build_array(json_build_object('nId', 1, 'cCaseno', caseno, 'cName', name, 'dStartDt', '2026-12-06T09:00:00',
                                                     'nDays', 1, 'nLines', 25, 'nPageno', 1, 'cUnicuserid', 'u', 'cTimezone', 'UTC'))::text,
    'jUsers', '[]', 'jServers', '[]', 'jDeleted', '[]'), 'sync_ref');
  CLOSE c;
  SELECT r."nSesid" INTO s FROM public."RSessionMaster" r WHERE r."cName" = name;
  RETURN s;
END $$;
CREATE FUNCTION pg_temp.assigned(s uuid) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT COALESCE(string_agg(right(d."nUserid"::text, 1), ',' ORDER BY d."nUserid"::text), '') FROM public."RSessionDetail" d WHERE d."nSesid" = s $$;

CREATE TEMP TABLE t_old AS SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)');

\if :{?skip_up}
\echo 'skip_up set: the 2026-12-06i up script is NOT applied (red run)'
\else
\ir 2026-12-06i_sync_sessions_active_rows.up.sql
\endif

-- Found while writing this test (Task 30 fix round 2): the acl body fails for ANY entry in jSessions, before it reaches
-- the team insert: `select ... from "temp_servers" s where s."nId" = x."nRTSid"` compares an int with a uuid
-- (SQLSTATE 42883, "operator does not exist: integer = uuid"). So today the sync creates no session and assigns nobody.
-- 06i does not change that (out of the N2 ruling); the checks pin it, and check the team insert by its text.
CREATE FUNCTION pg_temp.sync_state(caseno text, name text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.sync(caseno, name);
  RETURN 'ok';
EXCEPTION WHEN undefined_function THEN RETURN SQLSTATE;
END $$;
CREATE FUNCTION pg_temp.team_insert() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT regexp_replace(substring(p.prosrc FROM 'insert into "RSessionDetail"[^;]*;'), '\s+', ' ', 'g') FROM pg_proc p
   WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)') $$;
SELECT pg_temp.check('N0 pre-existing: a sync of any session stops with 42883 (integer = uuid), nothing is created or assigned',
  pg_temp.sync_state('K-1', 'S one') = '42883' AND NOT EXISTS (SELECT 1 FROM public."RSessionMaster") AND NOT EXISTS (SELECT 1 FROM public."RSessionDetail"),
  pg_temp.sync_state('K-1', 'S one'));
SELECT pg_temp.check('N1 the team-row insert assigns ACTIVE team rows only',
  pg_temp.team_insert() = 'insert into "RSessionDetail" ("nSesid","nUserid","cUsertype") select nSesid,t."nUserid",''T'' From "TeamRelation" t where "nCaseid" = nCaseid and t."cStatus" = ''A'';',
  pg_temp.team_insert());
SELECT pg_temp.check('N2 the only change is that test (the body before 06i plus it)',
  (SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)'))
  = replace((SELECT prosrc FROM t_old), 'where "nCaseid" = nCaseid;', 'where "nCaseid" = nCaseid and t."cStatus" = ''A'';'), '');
SELECT pg_temp.check('S1 after up: the 2026-12-06i body', pg_temp.h() = '175a680531bfecc817c12f3b43de477a', pg_temp.h());

\ir 2026-12-06i_sync_sessions_active_rows.up.sql
SELECT pg_temp.check('S2 second run: body unchanged', pg_temp.h() = '175a680531bfecc817c12f3b43de477a', pg_temp.h());
\ir 2026-12-06i_sync_sessions_active_rows.down.sql
SELECT pg_temp.check('S3 down: the previous body is back', pg_temp.h() = '3e7936bdd827f2e76f6ca2a78eecc85c', pg_temp.h());
SELECT pg_temp.check('S3 down: the old team insert is back (any status)',
  pg_temp.team_insert() NOT LIKE '%cStatus%' AND (SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)')) = (SELECT prosrc FROM t_old), '');
\ir 2026-12-06i_sync_sessions_active_rows.up.sql
SELECT pg_temp.check('S4 up again after down: the 2026-12-06i body', pg_temp.h() = '175a680531bfecc817c12f3b43de477a', pg_temp.h());

\echo 'ALL TASK 30 FIX ROUND 2 (N2) SYNC SESSION TESTS PASSED'
