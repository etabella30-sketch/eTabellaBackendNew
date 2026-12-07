-- 2026-12-07c_realtime_assignment_keep_rows.down.sql
--
-- Rollback of 2026-12-07c_realtime_assignment_keep_rows.up.sql: restores the 2026-12-07a body of public.et_realtime_assignment(json, refcursor) (the delete-all keep test).
-- CREATE OR REPLACE only; no rows. Same database guard and drift guard (accepts the 2026-12-07a body 9c102ade5b10e436be929d10715107cb,
-- the 2026-12-07c round-3 body 419736c221db52a41c77d4ab0a880d92 and the 2026-12-07c body 9f719767d9ba5386db92f3cd674e0be6).
-- Rows the 2026-12-07c body kept are not touched by this rollback.

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the 2026-12-07c et_realtime_assignment migration';
  END IF;
END $$;

DO $$
DECLARE
  v text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_realtime_assignment(json, refcursor)'));
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'RSessionDetail' AND column_name = 'bAssigned') THEN
    RAISE EXCEPTION '"RSessionDetail"."bAssigned" is missing: run 2026-12-07a first; nothing was changed';
  END IF;
  IF v IS NULL OR v NOT IN ('9c102ade5b10e436be929d10715107cb', '419736c221db52a41c77d4ab0a880d92', '9f719767d9ba5386db92f3cd674e0be6') THEN
    RAISE EXCEPTION 'Drift: public.et_realtime_assignment(json, refcursor) (md5 %) is not the 2026-12-07a body or a 2026-12-07c body (round 3 or round 4); nothing was changed', v;
  END IF;
END $$;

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

COMMIT;
