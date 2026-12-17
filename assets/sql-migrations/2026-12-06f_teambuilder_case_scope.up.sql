-- 2026-12-06f_teambuilder_case_scope.up.sql
--
-- Why
-- ---
-- Task 27 fix round 3, C1 (review task-27-fix2-review.md). team-setup/teambuilder is gated only by CaseAdminMiddleware on
-- body.nCaseid, but et_teambuilder 'E' (rename / recolour) and 'D' (delete the team, its TeamRelation rows and the
-- members' UserSetting rows of the case) acted on the team id alone. A Case Admin of case X could rename or delete a team
-- of case Y, and with 'D' remove another Case Admin of X, against the owner's I2 rule (2026-12-06, "Yes, block it": only
-- a super admin may demote, deactivate or remove a Case Admin). coreapi now refuses these before any SP runs
-- (teambuilder accepts only 'N' / 'E', 'E' needs a team of nCaseid, teamdelete runs with the team's own case); this
-- script is the defence in depth inside et_teambuilder.
--
-- What
-- ----
--   * et_teambuilder (replaced):
--       'E' and 'D': the team must be a team of nCaseid, else one row { msg -1, value 'Team not found' } (the same answer
--         for a team of another case and for no team, so it reveals nothing) and nothing is written. The UPDATE and the
--         DELETEs are also filtered by nCaseid.
--       'D': refused with { msg -1, value 'A case admin cannot change or remove another case admin' } when the caller
--         (nMasterid) is not a super admin (UserMaster.isAdmin) and the team holds a TeamRelation row of someone else who
--         holds the Case Admin role in the case (any cStatus). A Case Admin alone on the team is unchanged.
--       'N' is unchanged (the team is created under nCaseid, as before).
--
-- Rows
-- ----
-- CREATE OR REPLACE FUNCTION only. No DELETE, UPDATE, TRUNCATE, DROP or ALTER is run by this script.
--
-- Safety
-- ------
--   * One transaction; database guard as the other 2026-12 migrations (etabella_tech_uuid unless the session setting
--     etabella.expected_database names another database).
--   * Drift guard: the live body, hashed as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), must be the sp-audit
--     body (sp-audit/sp/public/et_teambuilder.sql; no earlier migration replaces it) or this script's own:
--       et_teambuilder  dc226db81c0a2ef5c005a8d42fba27ce (sp-audit) | 67bec52536e781e4ae74db7f5761de34 (here)
--     Anything else (or a missing function) stops with "Drift" and changes nothing.
--   * Test: 2026-12-06f_teambuilder_case_scope.test.sql (new scratch database only).
--   * Rollback: 2026-12-06f_teambuilder_case_scope.down.sql (restores the sp-audit body). Not run.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06f_teambuilder_case_scope.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the teambuilder case scope migration';
  END IF;
END $$;

DO $$
DECLARE
  h text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
              WHERE p.oid = to_regprocedure('public.et_teambuilder(json, refcursor)'));
BEGIN
  IF h IS NULL OR h NOT IN ('dc226db81c0a2ef5c005a8d42fba27ce', '67bec52536e781e4ae74db7f5761de34') THEN
    RAISE EXCEPTION 'Drift: et_teambuilder (md5 %) is neither the sp-audit body nor this script''s own; nothing was changed', h;
  END IF;
END $$;

-- The sp-audit body plus the case scope of 'E' / 'D' and the Task 27 I2 refusal in 'D'.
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
    
    
    
    
    -- 2026-12-06f (Task 27 fix 3, C1): 'E' and 'D' act only on a team of nCaseid (before: on the team id alone, so a
    -- Case Admin of one case could rename or delete a team of another case). A team id that is not a team of nCaseid,
    -- or none at all, gets one row { msg -1, value 'Team not found' } and nothing is written.
    if(cPermission in ('E', 'D') and not exists (select 1 from "TeamMaster" tm where tm."nTeamid" = nTeamid and tm."nCaseid" = nCaseid))then
        open ref for
            select -1 as msg,'Team not found' as value;
        RETURN ref;
    end if;

    if(cPermission = 'E')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) and "nTeamid"!=nTeamid )then
            
            update "TeamMaster" set "cTeamname" = cTeamname ,"cClr" = cClr,"dUpdateDt"=now(),"nUpdateId"=nMasterid where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
            
            open ref for 
                select 1 as msg,'Team updated successful' as value,nTeamid as "nTeamid";
            
        else
            open ref for
                select -1 as msg,'Team already exists' as value;
        end if;

    end if;
    
    
    
    if(cPermission = 'D')then
        
        -- 2026-12-06f (Task 27 I2, owner 2026-12-06): only a super admin may remove another Case Admin of the case (a
        -- TeamRelation row of the case with the Case Admin role, any cStatus) by deleting a team they are on. Refused: one
        -- row { msg -1, value '...' } and nothing is written.
        if not exists (select 1 from "UserMaster" sa where sa."nUserid" = nMasterid and sa."isAdmin" is true)
           and exists (select 1 from "TeamRelation" tr
                        where tr."nTeamid" = nTeamid and tr."nCaseid" = nCaseid
                          and tr."nUserid" is distinct from nMasterid
                          and exists (select 1 from "TeamRelation" ca
                                       where ca."nCaseid" = nCaseid and ca."nUserid" = tr."nUserid"
                                         and ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)) then
            open ref for
                select -1 as msg,'A case admin cannot change or remove another case admin' as value;
            RETURN ref;
        end if;

        delete from "UserSetting" us where "nCaseid" = nCaseid and
        exists (select * from "TeamRelation" tr where tr."nTeamid" = nTeamid and tr."nCaseid" = nCaseid and tr."nUserid" = us."nUserid");
        
        delete from "TeamMaster" where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
        
        delete from "TeamRelation" where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
        
        open ref for 
            select 1 as msg,'Team deleted' as value;
    end if;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

COMMIT;
