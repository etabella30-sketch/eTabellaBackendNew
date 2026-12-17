-- 2026-12-06f_teambuilder_case_scope.down.sql
--
-- Rollback of 2026-12-06f_teambuilder_case_scope.up.sql: restores the sp-audit body of et_teambuilder ('E' / 'D' act on
-- the team id alone again; coreapi still refuses cross-case teams). CREATE OR REPLACE FUNCTION only; no row is touched.
-- Not run by the Task 27 work.
--
-- Drift guard: the live body must be the 2026-12-06f body or the sp-audit body (a second run changes nothing):
--   et_teambuilder  67bec52536e781e4ae74db7f5761de34 (2026-12-06f) | dc226db81c0a2ef5c005a8d42fba27ce (sp-audit)
-- Anything else stops and changes nothing.
-- Run (only with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06f_teambuilder_case_scope.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the teambuilder case scope rollback';
  END IF;
END $$;

DO $$
DECLARE
  h text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
              WHERE p.oid = to_regprocedure('public.et_teambuilder(json, refcursor)'));
BEGIN
  IF h IS NULL OR h NOT IN ('67bec52536e781e4ae74db7f5761de34', 'dc226db81c0a2ef5c005a8d42fba27ce') THEN
    RAISE EXCEPTION 'Drift: et_teambuilder (md5 %) is neither the 2026-12-06f body nor the sp-audit body; nothing was changed', h;
  END IF;
END $$;

-- The sp-audit body (sp-audit/sp/public/et_teambuilder.sql), unchanged.
CREATE OR REPLACE FUNCTION public.et_teambuilder(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid UUID;nCaseid UUID;cPermission text;
nTeamid UUID;cTeamname text;cClr text;
BEGIN

nMasterid := (parameter ->>'nMasterid')::UUID;
nCaseid := (parameter ->>'nCaseid')::UUID;
nTeamid := (parameter ->>'nTeamid')::UUID;
cTeamname := parameter ->>'cTeamname';
cClr := parameter ->>'cClr';
cPermission := parameter ->>'permission';

/*
 select * from et_teambuilder('{"nMasterid":2,"nTeamid":883,"cTeamname":"ALPHA DEMO 2","cClr":"red","permission":"N","nCaseid":22}','r1');FETCH All in "r1"
 
 select * from "TeamMaster" order by 1 desc limit 1
*/

    if(cPermission = 'N')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) )then
            insert into "TeamMaster"("cTeamname","nCaseid","dCreateDt","nCreateId","cClr")
            values(cTeamname,nCaseid,now(),nMasterid,cClr) 
			returning "nTeamid" into nTeamid
            ;
            
            open ref for 
                select 1 as msg,'Team created successful' as value,nTeamid as "nTeamid";
            
        else
            open ref for
                select -1 as msg,'Team already exists' as value;
        end if;

    end if;
    
    
    
    
    if(cPermission = 'E')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) and "nTeamid"!=nTeamid )then
            
            update "TeamMaster" set "cTeamname" = cTeamname ,"cClr" = cClr,"dUpdateDt"=now(),"nUpdateId"=nMasterid where "nTeamid" = nTeamid;
            
            open ref for 
                select 1 as msg,'Team updated successful' as value,nTeamid as "nTeamid";
            
        else
            open ref for
                select -1 as msg,'Team already exists' as value;
        end if;

    end if;
    
    
    
    if(cPermission = 'D')then
        

        delete from "UserSetting" us where "nCaseid" = nCaseid and
        exists (select * from "TeamRelation" tr where tr."nTeamid" = nTeamid and tr."nUserid" = us."nUserid");
        
        delete from "TeamMaster" where "nTeamid" = nTeamid;
        
        delete from "TeamRelation" where "nTeamid" = nTeamid;
        
        open ref for 
            select 1 as msg,'Team deleted' as value;
    end if;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

COMMIT;
