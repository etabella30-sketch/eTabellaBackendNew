-- 2026-12-07a_rsessiondetail_assigned_marker.test.sql
--
-- Scratch-database test of 2026-12-07a_rsessiondetail_assigned_marker.up.sql (Task 31 fix round 2, I3), with one down/up round trip and the backfill.
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates the cut-down tables the functions touch, installs the bodies as they were
-- before 07a (acl copies; md5 checked), then the up script (unless psql variable skip_up is set: the red run), and checks:
--   M1 the column, default false, existing rows unchanged; M2 a real assignment marks new rows; M3 a real assignment
--   marks an EXISTING preference row (the old body left it untouched); M4 a preference-style insert stays false;
--   M5 the sync team insert marks its rows (by text: the acl sync body stops earlier, 42883, see 2026-12-06i N0);
--   B1 the backfill sets true where cUsertype IS NOT NULL only and changes nothing else; S* second run, down, up again.
-- Nothing outside the scratch database is touched; the writes are the fixture's and the functions' own.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-07a_rsessiondetail_assigned_marker.test.sql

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
CREATE TABLE public."RSessionDetail" ("nSDid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nSesid" uuid, "nUserid" uuid, "cUsertype" character varying,
  "dDelDt" timestamp, "cDefHIssues" jsonb, "nLID" uuid, last_modified_at timestamptz DEFAULT now());

-- The acl table's BEFORE UPDATE trigger that stamps last_modified_at (the backfill must not let it change any value).
CREATE SCHEMA sym;
CREATE FUNCTION sym.update_last_updated_at_column() RETURNS trigger LANGUAGE plpgsql AS $t$ BEGIN NEW.last_modified_at = NOW(); RETURN NEW; END; $t$;
CREATE TRIGGER update_public_rsessiondetail_modtime BEFORE UPDATE ON public."RSessionDetail" FOR EACH ROW EXECUTE FUNCTION sym.update_last_updated_at_column();

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The bodies before 2026-12-07a (acl database, pg_get_functiondef, 2026-12-07).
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

insert into "RSessionDetail"("nSesid","nUserid","cUsertype")
select nSesid,t."u",t."t" From jsonb_to_recordset(jUserid) as t("u" uuid,"t" text) 
where not exists (select * from "RSessionDetail" sd where sd."nSesid" = nSesid and sd."nUserid" = t."u");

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
				
				insert into "RSessionDetail" ("nSesid","nUserid","cUsertype")
					select nSesid,t."nUserid",'T' 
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

CREATE FUNCTION pg_temp.h(sig text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure(sig) $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;
SELECT pg_temp.check('H0 fixture: the installed bodies are the acl bodies the drift guard names as before',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9dc945f018d045e32cc25b7701948f56'
  AND pg_temp.h('public.et_realtime_sync_sessions(json, refcursor)') = '175a680531bfecc817c12f3b43de477a',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') || ' / ' || pg_temp.h('public.et_realtime_sync_sessions(json, refcursor)'));

-- Fixture: case K1, session S1. p1 has a PREFERENCE row (as issue/setdefault writes it: no cUsertype), p2 a typed row
-- (an earlier assignment, 'O'), p3 nothing yet.
INSERT INTO public."CaseMaster" ("nCaseid", "cCaseno", "cCasename") VALUES ('c0000000-0000-4000-8000-000000000001', 'K-1', 'K one');
INSERT INTO public."RSessionMaster" ("nSesid", "nCaseid", "cName") VALUES ('50000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'S1');
INSERT INTO public."RSessionDetail" ("nSesid", "nUserid", "cUsertype", "cDefHIssues", last_modified_at) VALUES
  ('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', NULL, '[{"nIid":"x"}]', '2026-01-01T00:00:00Z'),
  ('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000002', 'O', NULL, '2026-01-02T00:00:00Z');
CREATE TEMP TABLE t_before AS SELECT "nSDid", "nSesid", "nUserid", "cUsertype", "dDelDt", "cDefHIssues", "nLID", last_modified_at FROM public."RSessionDetail";

\if :{?skip_up}
\echo 'skip_up set: the 2026-12-07a up script is NOT applied (red run)'
\else
\ir 2026-12-07a_rsessiondetail_assigned_marker.up.sql
\endif

CREATE FUNCTION pg_temp.marker(u text) RETURNS boolean LANGUAGE plpgsql STABLE AS $$
DECLARE v boolean;
BEGIN
  EXECUTE 'SELECT bool_and(d."bAssigned") FROM public."RSessionDetail" d WHERE d."nUserid" = $1::uuid' INTO v USING u;
  RETURN v;
EXCEPTION WHEN undefined_column THEN RETURN NULL;
END $$;

SELECT pg_temp.check('M1 the column exists, boolean NOT NULL DEFAULT false',
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'RSessionDetail' AND column_name = 'bAssigned'
           AND data_type = 'boolean' AND is_nullable = 'NO' AND column_default = 'false'), '');
SELECT pg_temp.check('M1 existing rows read false and no other value changed',
  pg_temp.marker('a0000000-0000-4000-8000-000000000001') IS FALSE AND pg_temp.marker('a0000000-0000-4000-8000-000000000002') IS FALSE
  AND NOT EXISTS (SELECT "nSDid", "nSesid", "nUserid", "cUsertype", "dDelDt", "cDefHIssues", "nLID", last_modified_at FROM public."RSessionDetail"
                  EXCEPT SELECT * FROM t_before), '');

-- A real assignment of p1 (who has only the preference row) and p3 (new); p2 is left out (the SP removes left-out rows,
-- as before 07a).
CREATE FUNCTION pg_temp.assign(users text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE c refcursor := 'assign_ref';
BEGIN
  PERFORM public.et_realtime_assignment(json_build_object('nCaseid', 'c0000000-0000-4000-8000-000000000001',
    'nSesid', '50000000-0000-4000-8000-000000000001', 'nRTSid', NULL, 'cNotifytype', 'N', 'jUserid', users), 'assign_ref');
  CLOSE c;
END $$;
SELECT pg_temp.assign('[{"u":"a0000000-0000-4000-8000-000000000001","t":"O"},{"u":"a0000000-0000-4000-8000-000000000003","t":"O"}]');
SELECT pg_temp.check('M2 a real assignment: the new row is marked',
  pg_temp.marker('a0000000-0000-4000-8000-000000000003') IS TRUE, coalesce(pg_temp.marker('a0000000-0000-4000-8000-000000000003')::text, 'null'));
-- P1 (pre-existing, unchanged by 07a): the SP's delete test `jUserid @> '{"u":..}'` is always false (a jsonb ARRAY never
-- contains a bare object), so every assignment hard-deletes EVERY row of the session and inserts the list again: the
-- listed people lose their default-issue preferences, the others lose their rows. Reported for a ruling.
SELECT pg_temp.check('P1 pre-existing: a jsonb array never contains a bare object (the delete removes every row)',
  NOT ('[{"u":"x","t":"O"}]'::jsonb @> '{"u":"x"}'::jsonb), '');
SELECT pg_temp.check('M3 a real assignment of a person who had a preference row: exactly one row, typed and marked',
  pg_temp.marker('a0000000-0000-4000-8000-000000000001') IS TRUE
  AND (SELECT count(*) FROM public."RSessionDetail" WHERE "nUserid" = 'a0000000-0000-4000-8000-000000000001') = 1
  AND (SELECT "cUsertype" FROM public."RSessionDetail" WHERE "nUserid" = 'a0000000-0000-4000-8000-000000000001') = 'O',
  coalesce(pg_temp.marker('a0000000-0000-4000-8000-000000000001')::text, 'null'));
-- M3b the defence for an existing row (reached only if the delete ever keeps listed rows): the update marks it.
SELECT pg_temp.check('M3b the body marks an existing row of a listed person (update after the insert)',
  (SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_assignment(json, refcursor)'))
    LIKE '%update "RSessionDetail" sd set "bAssigned" = true%where sd."nSesid" = nSesid and sd."nUserid" = t."u" and sd."bAssigned" is distinct from true;%', '');

-- A preference path (et_realtime_defaultvalueupdate / et_realtime_update_default_h_issue insert like this: no marker).
INSERT INTO public."RSessionDetail" ("nSesid", "nUserid", "cDefHIssues") VALUES ('50000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000004', '[]');
SELECT pg_temp.check('M4 a preference-style row stays false', pg_temp.marker('a0000000-0000-4000-8000-000000000004') IS FALSE,
  coalesce(pg_temp.marker('a0000000-0000-4000-8000-000000000004')::text, 'null'));

CREATE FUNCTION pg_temp.team_insert() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT regexp_replace(substring(p.prosrc FROM 'insert into "RSessionDetail"[^;]*;'), '\s+', ' ', 'g') FROM pg_proc p
   WHERE p.oid = to_regprocedure('public.et_realtime_sync_sessions(json, refcursor)') $$;
SELECT pg_temp.check('M5 the sync team insert marks its rows (active team rows only, as 2026-12-06i)',
  pg_temp.team_insert() = 'insert into "RSessionDetail" ("nSesid","nUserid","cUsertype","bAssigned") select nSesid,t."nUserid",''T'',true From "TeamRelation" t where "nCaseid" = nCaseid and t."cStatus" = ''A'';',
  pg_temp.team_insert());
SELECT pg_temp.check('S1 after up: the 2026-12-07a bodies',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9c102ade5b10e436be929d10715107cb' AND pg_temp.h('public.et_realtime_sync_sessions(json, refcursor)') = 'fac6e48009ad80820bbf6569af59184c',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') || ' / ' || pg_temp.h('public.et_realtime_sync_sessions(json, refcursor)'));

-- The backfill (candidate): true where cUsertype IS NOT NULL; nothing else changes (last_modified_at kept).
UPDATE public."RSessionDetail" SET "bAssigned" = false WHERE "nUserid" = 'a0000000-0000-4000-8000-000000000003';  -- scratch only: an old typed row
CREATE TEMP TABLE t_pre_backfill AS SELECT "nSDid", "nSesid", "nUserid", "cUsertype", "dDelDt", "cDefHIssues", "nLID", last_modified_at, "bAssigned" FROM public."RSessionDetail";
\ir 2026-12-07a_rsessiondetail_assigned_marker_backfill.sql
SELECT pg_temp.check('B1 backfill: typed rows true, untyped rows false',
  NOT EXISTS (SELECT 1 FROM public."RSessionDetail" WHERE "bAssigned" IS DISTINCT FROM ("cUsertype" IS NOT NULL)), '');
SELECT pg_temp.check('B1 backfill: no other column changed (last_modified_at kept)',
  NOT EXISTS (SELECT "nSDid", "nSesid", "nUserid", "cUsertype", "dDelDt", "cDefHIssues", "nLID", last_modified_at FROM public."RSessionDetail"
              EXCEPT SELECT "nSDid", "nSesid", "nUserid", "cUsertype", "dDelDt", "cDefHIssues", "nLID", last_modified_at FROM t_pre_backfill), '');
\ir 2026-12-07a_rsessiondetail_assigned_marker_backfill.sql
SELECT pg_temp.check('B2 backfill second run changes nothing', NOT EXISTS (SELECT 1 FROM public."RSessionDetail" WHERE "bAssigned" IS DISTINCT FROM ("cUsertype" IS NOT NULL)), '');

\ir 2026-12-07a_rsessiondetail_assigned_marker.up.sql
SELECT pg_temp.check('S2 second run: bodies and values unchanged',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9c102ade5b10e436be929d10715107cb' AND pg_temp.marker('a0000000-0000-4000-8000-000000000001') IS TRUE, '');
\ir 2026-12-07a_rsessiondetail_assigned_marker.down.sql
SELECT pg_temp.check('S3 down: the previous bodies are back and the column is gone',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9dc945f018d045e32cc25b7701948f56'
  AND pg_temp.h('public.et_realtime_sync_sessions(json, refcursor)') = '175a680531bfecc817c12f3b43de477a'
  AND NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'RSessionDetail' AND column_name = 'bAssigned'), '');
\ir 2026-12-07a_rsessiondetail_assigned_marker.up.sql
SELECT pg_temp.check('S4 up again after down: the 2026-12-07a bodies, every row false',
  pg_temp.h('public.et_realtime_assignment(json, refcursor)') = '9c102ade5b10e436be929d10715107cb'
  AND NOT EXISTS (SELECT 1 FROM public."RSessionDetail" WHERE "bAssigned"), '');

\echo 'ALL TASK 31 FIX ROUND 2 (I3) ASSIGNMENT MARKER TESTS PASSED'
