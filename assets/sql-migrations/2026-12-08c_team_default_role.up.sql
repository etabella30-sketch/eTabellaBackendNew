-- 2026-12-08c_team_default_role.up.sql
--
-- Why
-- ---
-- Team default role (plan 2026-12-08 "Individual Permission Changes and Team Default Role", Task 4, "Migration C").
-- A case admin can give a team a "Role for new members". It is an ONBOARDING rule, not continuous inheritance: it is
-- used only when a person new to the case is added to the team and no role is picked for them. Existing members are
-- never touched by it, and changing or clearing it changes nobody.
--
-- What
-- ----
--   Column  "TeamMaster"."nDefaultRoleid" uuid NULL (no default, no backfill: every existing team keeps NULL = today's
--           behaviour). Added only when it is missing.
--   New     et_team_default_role(p_team uuid, p_case uuid) RETURNS uuid, STABLE
--           The team's default role when the team is a team of p_case and the role is still valid for the case
--           (et_role_valid_for_case: an active default or global role, or an active custom role of that case), else
--           NULL. A default role that was removed later, or that belongs to another case, simply stops matching.
--   Replaced (names, parameters and answers as before; the previous body copied, only this added):
--     et_teambuilder(json, refcursor)             previous body: 2026-12-06f_teambuilder_case_scope.up.sql
--       'N' and 'E' read the key nDefaultRoleid ONLY when it is present in the request:
--         present with a role id   set it;
--         present with null        clear it;
--         absent                   'E': the column is left as it is; 'N': NULL.
--       Refused, one row { msg -1, value 'Invalid role' }, nothing written:
--         a value that is not a uuid (the empty string too: it does NOT clear);
--         a role that is not valid in this case (unknown, removed or inactive, a custom role of another case);
--         the Case Admin role (8632ee5c-e854-411c-b83d-c21656ad39ac), or a custom role based on it (et_role_base), when
--         the caller (nMasterid) is not a super admin (UserMaster."isAdmin"): a team default of Case Admin would
--         promote every new member.
--       'D' ignores the key. Answers are otherwise unchanged ({ msg, value, nTeamid }).
--     et_teams(json, refcursor), et_combo_teams(json, refcursor)   previous bodies: sp-audit/sp/public/*.sql
--       Each row gains "nDefaultRoleid" = et_team_default_role(team, case): NULL when none is set or the one set is no
--       longer valid. The other columns are as before.
--     et_admin_case_teamsetup(json, refcursor)    previous body: 2026-12-08b_override_survives_role_writes.up.sql
--       Role of a NEW member, first match wins: r when it is valid in the case; the team's default role
--       (et_team_default_role); Witness on a witness team; Default User. In both places it is chosen (the
--       "UserPermission" rows and the "TeamRelation" row). A member already in the case only moves team, as before.
--     et_user_team_management(json, refcursor)    previous body: 2026-12-08b_override_survives_role_writes.up.sql
--       A NEW member with no role sent: the team's default role (et_team_default_role), else Default User as before.
--       A role that is sent wins. A member already in the case keeps their role, as before.
--   Both member functions hold the team row(s) FOR SHARE while they choose the role (a team's default role cannot change
--   between the statements that use it), and a custom default role FOR SHARE as they already do for a role that is sent
--   (a concurrent remove cannot leave a holder of a removed role).
--
-- Rows
-- ----
-- This script deletes and changes NO row. ALTER TABLE ... ADD COLUMN (nullable, no default: no row is rewritten) and
-- CREATE OR REPLACE FUNCTION only (test U01).
-- When CALLED, et_teambuilder writes "TeamMaster"."nDefaultRoleid" of the one team it creates or edits, and only when
-- the key is sent.
--
-- Not replicated: the SymmetricDS trigger functions list fixed columns, so "nDefaultRoleid" is not replicated (finding
-- F11; no trigger is changed here).
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: after 2026-12-08_user_permission_override and 2026-12-08b_override_survives_role_writes (the two
--     member functions must hold Migration B's bodies; the script refuses otherwise). Roll back in reverse.
--   * Drift guard: see below. It runs before anything is created or replaced; a refusal leaves the database as it was.
--   * Test: 2026-12-08c_team_default_role.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-08c_team_default_role.down.sql. It DROPS the column (destructive once a team has a default
--     role) and refuses unless the session setting etabella.drop_team_default_role is 'yes'.
--
-- Drift guard
-- -----------
-- The live body of each function is hashed as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and the script runs
-- only when each is its previous body (first run) or this script's own (a second run changes nothing):
--   function                                    previous body                      this script's own
--   et_teambuilder(json, refcursor)             67bec52536e781e4ae74db7f5761de34   447eadf4b303347c716f84a19fa73865
--   et_teams(json, refcursor)                   1f770e12ff96de58911cf9b9abd6f516   ea48543aece9653edf73566f3d08b69c
--   et_combo_teams(json, refcursor)             f9fddfc641061c898735c9664c4d771d   15f36b3f855c97bd050b0d597245ab70
--   et_admin_case_teamsetup(json, refcursor)    b6e864b186882f3a808d41a9a4d92b0c   961562bed59bb493fa69b00169376c4c
--   et_user_team_management(json, refcursor)    1e5a78653fbe31eae6f6c3b96b80c077   9d1e170da5aace729965b2abd09ffc01
--   et_team_default_role(uuid, uuid)            (missing)                          86137b2523a90e8cfff7c7f85eb71074
-- Anything else (a hand edit, a later migration's version, a missing function, someone else's et_team_default_role)
-- stops with "Drift". A column "TeamMaster"."nDefaultRoleid" that already exists must be of type uuid; on a first run
-- (et_team_default_role missing) it must not exist at all (someone else's column or a half-done run).
-- The hashes were computed from the files' text and checked after loading.
-- Read-only check before applying (state must be 'previous' for the first five and 'missing' for the last; 'already' =
-- this script ran before), and the column must not exist:
--   SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own THEN 'already'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('public.et_teambuilder(json, refcursor)', '67bec52536e781e4ae74db7f5761de34', '447eadf4b303347c716f84a19fa73865'),
--                  ('public.et_teams(json, refcursor)', '1f770e12ff96de58911cf9b9abd6f516', 'ea48543aece9653edf73566f3d08b69c'),
--                  ('public.et_combo_teams(json, refcursor)', 'f9fddfc641061c898735c9664c4d771d', '15f36b3f855c97bd050b0d597245ab70'),
--                  ('public.et_admin_case_teamsetup(json, refcursor)', 'b6e864b186882f3a808d41a9a4d92b0c', '961562bed59bb493fa69b00169376c4c'),
--                  ('public.et_user_team_management(json, refcursor)', '1e5a78653fbe31eae6f6c3b96b80c077', '9d1e170da5aace729965b2abd09ffc01'),
--                  ('public.et_team_default_role(uuid, uuid)', NULL, '86137b2523a90e8cfff7c7f85eb71074')) f(sig, prev, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
--   SELECT column_name, data_type FROM information_schema.columns
--    WHERE table_schema = 'public' AND table_name = 'TeamMaster' AND column_name = 'nDefaultRoleid';
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-08c_team_default_role.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the team default role migration';
  END IF;
  IF to_regclass('public."TeamMaster"') IS NULL OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_base(uuid)') IS NULL
     OR to_regprocedure('public.et_user_overrides_clear(uuid, uuid[], text, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles .. 2026-12-04d_global_roles, 2026-12-08_user_permission_override and 2026-12-08b_override_survives_role_writes first; nothing was changed';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE f record; live text; col text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_teambuilder(json, refcursor)',          '67bec52536e781e4ae74db7f5761de34', '447eadf4b303347c716f84a19fa73865'),
      ('public.et_teams(json, refcursor)',                '1f770e12ff96de58911cf9b9abd6f516', 'ea48543aece9653edf73566f3d08b69c'),
      ('public.et_combo_teams(json, refcursor)',          'f9fddfc641061c898735c9664c4d771d', '15f36b3f855c97bd050b0d597245ab70'),
      ('public.et_admin_case_teamsetup(json, refcursor)', 'b6e864b186882f3a808d41a9a4d92b0c', '961562bed59bb493fa69b00169376c4c'),
      ('public.et_user_team_management(json, refcursor)', '1e5a78653fbe31eae6f6c3b96b80c077', '9d1e170da5aace729965b2abd09ffc01'),
      ('public.et_team_default_role(uuid, uuid)',         NULL, '86137b2523a90e8cfff7c7f85eb71074')) v(sig, prev, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF f.prev IS NOT NULL AND live IS NULL THEN
      RAISE EXCEPTION 'Drift: % does not exist (it must have its previous body or this script''s own, see the header); nothing was changed', f.sig;
    END IF;
    IF live IS NOT NULL AND live <> f.own AND live IS DISTINCT FROM f.prev THEN
      RAISE EXCEPTION 'Drift: % has md5 % (it must be % or this script''s own body, see the header); nothing was changed',
        f.sig, live, CASE WHEN f.prev IS NULL THEN 'missing' ELSE 'the previous body' END;
    END IF;
  END LOOP;
  SELECT c.data_type INTO col FROM information_schema.columns c
   WHERE c.table_schema = 'public' AND c.table_name = 'TeamMaster' AND c.column_name = 'nDefaultRoleid';
  IF col IS NOT NULL AND col <> 'uuid' THEN
    RAISE EXCEPTION 'Drift: "TeamMaster"."nDefaultRoleid" exists with type % (it must be uuid, see the header); nothing was changed', col;
  END IF;
  IF col IS NOT NULL AND to_regprocedure('public.et_team_default_role(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Drift: "TeamMaster"."nDefaultRoleid" already exists while et_team_default_role does not (a half-done run or someone else''s column, see the header); nothing was changed';
  END IF;
END $$;

-- The column. Only when it is missing, so a second run adds nothing. Nullable, no default: no row is rewritten.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamMaster' AND column_name = 'nDefaultRoleid') THEN
    EXECUTE 'ALTER TABLE public."TeamMaster" ADD COLUMN "nDefaultRoleid" uuid';
  END IF;
END $$;

-- New: the role a person new to the case gets on this team: the team's default role when the team is a team of the
-- case and the role is still valid for the case (et_role_valid_for_case), else NULL.
CREATE OR REPLACE FUNCTION public.et_team_default_role(p_team uuid, p_case uuid)
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT t."nDefaultRoleid"
    FROM public."TeamMaster" t
   WHERE t."nTeamid" = p_team AND t."nCaseid" = p_case
     AND t."nDefaultRoleid" IS NOT NULL
     AND public.et_role_valid_for_case(t."nDefaultRoleid", p_case);
$fn$;

-- Replaced (previous body: 2026-12-06f_teambuilder_case_scope.up.sql): 'N' / 'E' read the key nDefaultRoleid when it
-- is present (set, clear, or 'Invalid role'); absent = the column is left as it is.
CREATE OR REPLACE FUNCTION public.et_teambuilder(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid UUID;nCaseid UUID;cPermission text;
nTeamid UUID;cTeamname text;cClr text;
bHasDefault boolean; bBadDefault boolean := false; nDefaultRoleid UUID;
BEGIN

nMasterid := (parameter ->>'nMasterid')::UUID;
nCaseid := (parameter ->>'nCaseid')::UUID;
nTeamid := (parameter ->>'nTeamid')::UUID;
cTeamname := parameter ->>'cTeamname';
cClr := parameter ->>'cClr';
cPermission := parameter ->>'permission';

-- 2026-12-08c team default role ("Role for new members"). The key nDefaultRoleid is read ONLY when it is present in
-- the request: present with a role id = set it; present with null = clear it; absent = the column is left as it is
-- (an older caller that does not know the key never clears it). 'N' and 'E' only.
-- Refused, one row { msg -1, value 'Invalid role' }, nothing written: a value that is not a uuid (the empty string
-- too); a role that is not valid in this case (et_role_valid_for_case: not an active default or global role and not
-- an active custom role of THIS case); the Case Admin role, or a custom role based on it, unless the caller is a
-- super admin (a team default of Case Admin would promote every new member).
bHasDefault := cPermission in ('N', 'E') and ((parameter::jsonb) ? 'nDefaultRoleid');
if bHasDefault then
    begin
        nDefaultRoleid := (parameter ->>'nDefaultRoleid')::UUID;
    exception when invalid_text_representation then
        bBadDefault := true;
    end;
    if bBadDefault
       or (nDefaultRoleid is not null
           and (not public.et_role_valid_for_case(nDefaultRoleid, nCaseid)
                or (public.et_role_base(nDefaultRoleid) = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                    and not exists (select 1 from "UserMaster" sa where sa."nUserid" = nMasterid and sa."isAdmin" is true)))) then
        open ref for
            select -1 as msg,'Invalid role' as value;
        RETURN ref;
    end if;
end if;

/*
 select * from et_teambuilder('{"nMasterid":2,"nTeamid":883,"cTeamname":"ALPHA DEMO 2","cClr":"red","permission":"N","nCaseid":22}','r1');FETCH All in "r1"
 
 select * from "TeamMaster" order by 1 desc limit 1
*/

    if(cPermission = 'N')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) )then
            insert into "TeamMaster"("cTeamname","nCaseid","dCreateDt","nCreateId","cClr","nDefaultRoleid")
            values(cTeamname,nCaseid,now(),nMasterid,cClr,case when bHasDefault then nDefaultRoleid end) 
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
            
            update "TeamMaster" set "cTeamname" = cTeamname ,"cClr" = cClr,"dUpdateDt"=now(),"nUpdateId"=nMasterid,"nDefaultRoleid" = case when bHasDefault then nDefaultRoleid else "nDefaultRoleid" end where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
            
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

-- Replaced (previous body: sp-audit/sp/public/et_teams.sql): each row gains nDefaultRoleid.
CREATE OR REPLACE FUNCTION public.et_teams(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;nCaseid uuid;
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
/*
 select * from et_teams('{"nMasterid":2,"pageNumber":1,"nCaseid":22}','r1');FETCH All in "r1"
 
 
*/
	
OPEN ref1 FOR 
select t."nTeamid",t."cTeamname",t."cFlag",t."cClr"
-- 2026-12-08c team default role: the role a person new to the case gets on this team, NULL when none is set or the
-- one set is no longer valid for the case
,public.et_team_default_role(t."nTeamid", nCaseid) as "nDefaultRoleid"
--,case when count(u."nTeamid") > 0 then jsonb_agg(distinct u) else '[]'::jsonb  end as "users"
from "TeamMaster" t
/*left join (
	select u."nUserid",u."cFname",u."cLname",u."cProfile",tr."nTeamid"
	from "UserMaster" u
	join "UserSetting" us on us."nCaseid" = nCaseid and us."nUserid" = u."nUserid"
	join "TeamRelation" tr on tr."nUserid" = u."nUserid"
) u on u."nTeamid" = t."nTeamid"*/
where t."nCaseid" = nCaseid
--group by  t."nTeamid",t."cTeamname",t."cFlag"
;
RETURN NEXT ref1;
/*
OPEN ref2 FOR 
   	select u."nUserid",u."cFname",u."cLname",u."cProfile",tr."nTeamid"
	from "UserMaster" u
	--join "UserSetting" us on  us."nUserid" = u."nUserid"
	join "TeamRelation" tr on tr."nUserid" = u."nUserid"
 	join "TeamMaster" tm on tm."nTeamid" = tr."nTeamid"
	where tm."nCaseid" = nCaseid
	;
RETURN NEXT ref2;*/
	 
END;
$function$;

-- Replaced (previous body: sp-audit/sp/public/et_combo_teams.sql): each row gains nDefaultRoleid.
CREATE OR REPLACE FUNCTION public.et_combo_teams(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;nCaseid uuid;
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
/*
 select * from et_combo_teams('{""nMasterid"":2,""nCaseid"":22}','r1');FETCH All in ""r1"";
 
 
*/
	
OPEN ref1 FOR 
select "nTeamid","cTeamname","cFlag","cClr"
-- 2026-12-08c team default role: the role a person new to the case gets on this team, NULL when none is set or the
-- one set is no longer valid for the case
,public.et_team_default_role("nTeamid", nCaseid) as "nDefaultRoleid"
from "TeamMaster" where "nCaseid" = nCaseid;
RETURN NEXT ref1;
	 
END;
$function$;

-- Replaced (previous body: 2026-12-08b_override_survives_role_writes.up.sql): a new member's role is r when valid, else
-- the team's default role, else Witness on a witness team, else Default User (both places it is chosen).
CREATE OR REPLACE FUNCTION public.et_admin_case_teamsetup(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nMasterid        uuid;
    nCaseid          uuid;
    jUsers           jsonb;

    nRole_witness uuid;
    nRole_default uuid;
	
BEGIN
    nMasterid := (parameter ->> 'nMasterid')::uuid;
    nCaseid   := (parameter ->> 'nCaseid')::uuid;
    jUsers    := (parameter ->> 'jUsers')::jsonb;

	
nRole_witness := (select "nRoleid" from "RoleMaster" where "nSrno" = 3); -- 4

nRole_default := (select "nRoleid" from "RoleMaster" where "nSrno" = 2); -- 3
	
/*

select * from public.et_admin_case_teamsetup ('{"nCaseid":"7e377fca-5227-487f-a292-0b6187c7ef09","jUsers":"[{\"u\":\"b1812980-6984-49a1-8495-b65ba39a38d5\",\"t\":\"8f54d570-2612-4a9b-bc9b-d56fcf63ebce\"},{\"u\":\"556f6dc5-2ade-4892-b419-a758d6eb7d83\",\"t\":\"8f54d570-2612-4a9b-bc9b-d56fcf63ebce\"},{\"u\":\"9f8e3d90-f3e9-41a5-989f-35add81276ec\",\"t\":\"18d3c882-7a01-4e4f-b64a-a292881600fd\"},{\"u\":\"fb7e70b6-ce0a-4177-932b-f8216cbbfde4\",\"t\":\"1812ca17-4495-4665-9949-0432b1ce2845\"}]","nMasterid":"fb7e70b6-ce0a-4177-932b-f8216cbbfde4"}','r1');fetch all in "r1";

select CONCAT('[{"u":','"', "nUserid"::text, '"}]')::jsonb ,*from "TeamRelation"

select * From "RoleMaster"
*/

    -- 2026-12-06e (Task 27 I2, owner 2026-12-06): only a super admin may remove another Case Admin of the case (a
    -- TeamRelation row of the case with the Case Admin role, any cStatus) by leaving them out of jUsers. The test is the
    -- removal's own (the DELETE below), so it refuses exactly when that DELETE would remove such a row. A Case Admin who
    -- leaves themselves out, a move (only "nTeamid" changes) and every ordinary member are unchanged. Refused: one row
    -- { msg -1, value '...' } and nothing is written.
    IF NOT EXISTS (SELECT 1 FROM "UserMaster" sa WHERE sa."nUserid" = nMasterid AND sa."isAdmin" IS TRUE)
       AND EXISTS (SELECT 1 FROM "TeamRelation" ca
                    WHERE ca."nCaseid" = nCaseid
                      AND ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                      AND ca."nUserid" IS DISTINCT FROM nMasterid
                      AND NOT (jUsers @> CONCAT('[{"u":"', ca."nUserid", '"}]')::jsonb)) THEN
        OPEN ref FOR SELECT -1 AS msg, 'A case admin cannot change or remove another case admin'::text AS value;
        RETURN ref;
    END IF;

    -- 2026-12-08b individual changes: this migration's per-case key first (before any row of the case is written), then
    -- the individual changes of the members this call removes (the predicate of the DELETE below) are marked
    -- inactive and logged 'cleared-removed'. The same for a person this call adds as a NEW member (no row in the
    -- case, an existing team): a change left active from an earlier membership does not come back.
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
    -- 2026-12-08c team default role: the teams this call names are held FOR SHARE (before any row of the case is
    -- written), so a team's default role cannot change between the two statements below that choose a new
    -- member's role.
    PERFORM 1 FROM "TeamMaster" lk
     WHERE lk."nCaseid" = nCaseid
       AND lk."nTeamid" IN (SELECT lt.t FROM jsonb_to_recordset(jUsers) AS lt(u uuid,t uuid))
     FOR SHARE OF lk;
    PERFORM public.et_user_overrides_clear(nCaseid,
              (SELECT array_agg(DISTINCT rm."nUserid") FROM "TeamRelation" rm
                WHERE rm."nCaseid" = nCaseid AND rm."nUserid" IS NOT NULL
                  AND NOT (jUsers @> CONCAT('[{"u":"', rm."nUserid", '"}]')::jsonb)),
              'cleared-removed', nMasterid);
    PERFORM public.et_user_overrides_clear(nCaseid,
              (SELECT array_agg(DISTINCT nw.u) FROM jsonb_to_recordset(jUsers) AS nw(u uuid,t uuid)
                 JOIN "TeamMaster" nt ON nt."nTeamid" = nw.t
                WHERE nw.u IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM "TeamRelation" mb WHERE mb."nCaseid" = nCaseid AND mb."nUserid" = nw.u)),
              'cleared-removed', nMasterid);

    -- remove relations not in the incoming JSON
    -- DELETE FROM "TeamRelation"
    -- WHERE "nCaseid" = nCaseid
    --   AND NOT (jUsers @> CONCAT('[{"u":"', "nUserid", '"}]')::jsonb);

	WITH deleted AS (
	  DELETE FROM "TeamRelation" tr
	  WHERE tr."nCaseid" = nCaseid
		 AND NOT (jUsers @> CONCAT('[{"u":"', "nUserid", '"}]')::jsonb)
	  RETURNING tr."nCaseid", tr."nUserid"
	)
	DELETE FROM "UserPermission" up
	USING deleted d
	WHERE up."nCaseid" = d."nCaseid"
	  AND up."nUserid" = d."nUserid";

    -- update existing relations
    -- 2026-12-04 case roles (D4): a user already in the case only moves team. Their role and their UserPermission rows
    -- are not touched, whatever the team type (before: the role became Witness or Default User when the team type
    -- changed), and an "r" sent for them is ignored: roles change only through et_user_team_management.
    UPDATE "TeamRelation" tr
    SET
      "nTeamid" = t."t"
    FROM (
      SELECT
        tm."u"::uuid,
        tm."t"::uuid
      FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
    ) AS t
    WHERE tr."nCaseid" = nCaseid
      AND tr."nUserid" = t."u";

			    -- grant bundle-view permission to any new users
			    -- INSERT INTO "UserPermission"("nCaseid","nPMid","nUserid")
			    -- SELECT
			    --   nCaseid,
			    --   15,
			    --   u
			    -- FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
			    -- WHERE NOT EXISTS (
			    --   SELECT 1 FROM "TeamRelation" tr
			    --   WHERE tr."nCaseid" = nCaseid
			    --     AND tr."nUserid" = tm.u
			    -- );

				-- 2026-12-04 case roles: hold the custom roles about to be given to new users (FOR SHARE) before the
				-- statements below validate them, so a concurrent remove (et_case_rolebuilder 'D': FOR UPDATE on the row,
				-- refused while the role has holders) cannot pass in between and leave a holder of a removed role. Default
				-- roles are never removed, so they are not held.
				PERFORM 1 FROM "RoleMaster" rm
				WHERE rm."nSrno" IS NULL
				  AND rm."nRoleid" IN (SELECT tm.r FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				                        WHERE NOT EXISTS (SELECT 1 FROM "TeamRelation" tr
				                                           WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u))
				FOR SHARE OF rm;

				-- 2026-12-08c team default role: the same hold for a custom role that is a team's default role and is about
				-- to be given to a new member of that team.
				PERFORM 1 FROM "RoleMaster" rm
				WHERE rm."nSrno" IS NULL
				  AND rm."nRoleid" IN (SELECT dt."nDefaultRoleid" FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
				                        JOIN "TeamMaster" dt ON dt."nTeamid" = tm.t AND dt."nCaseid" = nCaseid
				                       WHERE NOT EXISTS (SELECT 1 FROM "TeamRelation" tr
				                                          WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u))
				FOR SHARE OF rm;

				-- 2026-12-04 case roles: a new member's role is r when it is valid in this case (a default role or an
				-- active custom role of the case), else Witness on a witness team, else Default User (as before when no r
				-- is sent); their denials are that role's denials IN THIS CASE (et_role_denials), not PermissionDefault.
				insert into "UserPermission" ("nPMid","nCaseid","nUserid")
				select d."nPMid",nCaseid,tm.u from jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				left join "TeamMaster" team on team."nTeamid" = tm.t
				cross join lateral public.et_role_denials(nCaseid,
					CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
					     -- 2026-12-08c: no valid r: the team's default role when it is still valid for the case (et_team_default_role)
					     WHEN public.et_team_default_role(tm.t, nCaseid) IS NOT NULL THEN public.et_team_default_role(tm.t, nCaseid)
					     WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END) d
				where NOT EXISTS (
			      SELECT 1 FROM "TeamRelation" tr
			      WHERE tr."nCaseid" = nCaseid
			        AND tr."nUserid" = tm.u
			    );
	

-- select * from "RoleMaster"
    -- insert any remaining new relations
    INSERT INTO "TeamRelation"("nUserid","nTeamid","nCaseid","nRoleid")
    SELECT
      tm."u",
      tm."t",
      nCaseid,
      -- 2026-12-04 case roles: r when it is valid in this case, else as before (the same rule as UserPermission above)
      CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
           -- 2026-12-08c: no valid r: the team's default role when it is still valid for the case (et_team_default_role)
           WHEN public.et_team_default_role(tm.t, nCaseid) IS NOT NULL THEN public.et_team_default_role(tm.t, nCaseid)
           WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END
    FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
    JOIN "TeamMaster" team ON team."nTeamid" = tm.t
    WHERE NOT EXISTS (
      SELECT 1 FROM "TeamRelation" tr
      WHERE tr."nCaseid" = nCaseid
        AND tr."nUserid" = tm.u
    );

    OPEN ref FOR
        SELECT 1 AS msg, "nCaseid", "cCasename", "cCaseno"
        FROM "CaseMaster"
        WHERE "nCaseid" = nCaseid;
    RETURN ref;
END;
$function$;

-- Replaced (previous body: 2026-12-08b_override_survives_role_writes.up.sql): a new member with no role sent gets the
-- team's default role, else Default User.
CREATE OR REPLACE FUNCTION public.et_user_team_management(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid; nCaseid uuid; nUserid uuid; nTeamid uuid; nRoleid uuid; nOldroleid uuid; nTRid uuid;
bMember boolean; bRoleChanged boolean;

BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','00000000-0000-0000-0000-000000000000')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','00000000-0000-0000-0000-000000000000')::uuid;
nUserid := NULLIF(parameter ->>'nUserid','00000000-0000-0000-0000-000000000000')::uuid;
nTeamid := NULLIF(parameter ->>'nTeamid','00000000-0000-0000-0000-000000000000')::uuid;
nRoleid := NULLIF(parameter ->>'nRoleid','00000000-0000-0000-0000-000000000000')::uuid;

/*
select * from "UserMaster" order by 1 desc
select * from "BMPermission"
select * from "BDPermission"
select * from "UserSetting" where "nUserid" = 304
110
select * from "TeamRelation" where "nCaseid" = 22 and "nUserid" = 2
select * from "TeamMaster"  where "nCaseid" = 22
"BDUserlinks" , 

select * from et_user_team_management ('{"nUserid":304,"cFname":"Action 4","cLname":"Kamen 3","cEmail":"Action2@gmail.com","cPassword":"","cProfile":"test2.png","nTZid":18,"nRoleid":1,"nCaseid":22,"nTeamid":109,"permission":"E","nMasterid":2}','r1');fetch all in "r1";

select * From "TeamRelation" where "nUserid" = 304
select * from "UserPermission" where "nUserid" = 304
select * From "BMPermission" where "nUserid" = 304;
select * From "BDPermission" where "nUserid" = 304;
delete from "UserPermission" where "nUserid" = 304;
drop sequence UserPermission_pkey 
SELECT setval('"TeamRelation_nTRid_seq"',(select max("nTRid") from "TeamRelation" ) )

*/

-- 2026-12-06e (Task 27 I2, owner 2026-12-06): only a super admin may demote or remove another Case Admin of the case (a
-- TeamRelation row of the case with the Case Admin role, any cStatus). Refused when the caller is not a super admin, the
-- target is not the caller, and the call would remove the user from the case (no team) or give a role other than Case
-- Admin (nRoleid absent = keep, and re-sending Case Admin, are a team move and stay allowed). Refused: one row
-- { msg -1, value '...' } and nothing is written.
if nUserid IS DISTINCT FROM nMasterid
   and not exists (select 1 from "UserMaster" sa where sa."nUserid" = nMasterid and sa."isAdmin" is true)
   and exists (select 1 from "TeamRelation" ca where ca."nCaseid" = nCaseid and ca."nUserid" = nUserid
                 and ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
   and (nTeamid IS NULL or (nRoleid IS NOT NULL and nRoleid <> '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)) then
	open ref for
	select -1 as msg, 'A case admin cannot change or remove another case admin' as value;
	RETURN ref;
end if;

--delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;

if(nTeamid IS NOT NULL and nTeamid !='00000000-0000-0000-0000-000000000000') then 
	-- nOldroleid := (select "nRoleid" from "UserSetting" where  "nUserid" = nUserid and "nCaseid" = nCaseid);
	
	
	/*if( coalesce(nOldroleid,0) > 0 and nOldroleid != nRoleid)then 
	
		delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;
		
		if exists(select * from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" =  nRoleid)then
			insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
			select nCaseid,"nPMid","cType",nUserid,now() from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" =  nRoleid;
		else
			insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
			select nCaseid,"nPMid","cType",nUserid,now() From fun_defaultpermission(nRoleid);
		end if;
		
		update "UserSetting" set "nRoleid" = nRoleid where "nUserid" = nUserid and "nCaseid" = nCaseid;
		
	else
	
		insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
		select nCaseid,"nPMid","cType",nUserid,now() From fun_defaultpermission(nRoleid);
	
	end if;*/

	
	-- 2026-12-04 case roles (D4): the role is the user's in this case, never the team's.
	--   nRoleid absent (or the zero uuid): a member keeps their role (each TeamRelation row its own; before, the role
	--   was set to NULL); a new member gets Default User.
	--   nRoleid given: its RoleMaster row is held FOR SHARE first, so a concurrent remove (et_case_rolebuilder 'D':
	--   FOR UPDATE on the row, refused while the role has holders) cannot pass in between; then the role must be valid
	--   in this case (a default role or an active custom role of the case), else 'Invalid role' and nothing is written.
	--   The check is a separate statement after the lock, so it reads the row as the remove left it.
	bMember := exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid);
	-- Fix round 1: coreapi re-sends the member's CURRENT role on every team move, and that role may no longer be valid in
	-- the case (a legacy role, an inactive or removed custom role). A member whose rows ALL hold the role sent is treated
	-- exactly like nRoleid absent = keep: no lock, no check, no UserPermission write. A member whose rows hold another
	-- role (NULL included), or different roles, and a new member are checked as below.
	if(nRoleid IS NOT NULL and bMember
	   and not exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid and "nRoleid" IS DISTINCT FROM nRoleid)) then
		nRoleid := NULL;
	end if;
	if(nRoleid IS NOT NULL) then
		perform 1 from "RoleMaster" where "nRoleid" = nRoleid and "nSrno" IS NULL for share;
		if not public.et_role_valid_for_case(nRoleid, nCaseid) then
			open ref for
			select -1 as msg,'Invalid role' as value;
			RETURN ref;
		end if;
	elsif(not bMember) then
		-- 2026-12-08c team default role: a person new to the case with no role sent gets the team's default role when
		-- it is still valid for the case (et_team_default_role), else Default User as before. The team is held FOR
		-- SHARE (its default role cannot change meanwhile) and a custom default role too (as a role that is sent).
		perform 1 from "TeamMaster" lk where lk."nTeamid" = nTeamid and lk."nCaseid" = nCaseid for share;
		perform 1 from "RoleMaster" rm where rm."nSrno" IS NULL
		   and rm."nRoleid" = (select dt."nDefaultRoleid" from "TeamMaster" dt where dt."nTeamid" = nTeamid and dt."nCaseid" = nCaseid) for share;
		nRoleid := coalesce(public.et_team_default_role(nTeamid, nCaseid), (select "nRoleid" from "RoleMaster" where "nSrno" = 2));
	end if;

	-- The role changes (a TeamRelation row of the user in this case holds another one): the user's UserPermission rows of
	-- the case are replaced by the new role's denials in this case (et_role_denials; before: the PermissionDefault rows
	-- of the new role, none at all for a custom role). No change: UserPermission is not touched.
	bRoleChanged := nRoleid IS NOT NULL
		and exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid and "nRoleid" IS DISTINCT FROM nRoleid);
	if(bRoleChanged) then
		-- 2026-12-08b individual changes: a role change clears the person's individual changes in the case (marked
		-- inactive, logged 'cleared-role-change'); the rows below are then the new role's only.
		perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'cleared-role-change', nMasterid);
		delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;
		insert into "UserPermission" ("nCaseid","nPMid","nUserid")
		select nCaseid,d."nPMid",nUserid from public.et_role_denials(nCaseid, nRoleid) d;
	end if;

	-- if(nRoleid is null) then 
	-- 	select "nRoleid" into nRoleid from "RoleMaster" where "nSrno" = 2 limit 1;
	-- end if;
	
	raise notice 'nRoleid %',nRoleid;
	-- 2026-12-04 case roles: a new member is seeded from their role's denials in this case (et_role_denials) when they
	-- hold no UserPermission row of the case yet (the legacy guard). A member was handled above.
	-- 2026-12-08b individual changes: a person new to the case starts with the role's permissions only. A change left
	-- active from an earlier membership (a removal that did not go through this function or
	-- et_admin_case_teamsetup) is marked inactive and logged 'cleared-removed', so it does not come back.
	if(not bMember) then
		perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'cleared-removed', nMasterid);
	end if;
	if(not bMember) and not exists (select 1 from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid) then
		insert into "UserPermission" ("nCaseid","nPMid","nUserid")
		select nCaseid,d."nPMid",nUserid from public.et_role_denials(nCaseid, nRoleid) d;
	end if;

	
	if exists (select * from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid) then
		-- 2026-12-04 case roles: nRoleid NULL here = a member keeps the role of each of their rows
		update "TeamRelation" set "nTeamid" = nTeamid, "nRoleid" = coalesce(nRoleid, "nRoleid") where "nCaseid" = nCaseid and "nUserid" = nUserid;
	else
		insert into "TeamRelation" ("nUserid","nTeamid","nCaseid","nRoleid")
		values(nUserid,nTeamid,nCaseid,nRoleid);
	end if;
	-- select * from "PermissionModule"
	-- select * from "UserPermission"
	-- values(nCaseid,15,nUserid);
	
	
	/*insert into "TeamRelation" ("nUserid","nTeamid","nCaseid","nRoleid")
	values(nUserid,nTeamid,nCaseid,nRoleid);*/
	
	--nTRid = (select max("nTRid") From "TeamRelation");
	
	/*
	insert into "BMPermission" ("nUserid","nBundleid","nTRid")
	select nUserid,"nBundleid" ,nTRid
	from "BundleMaster" bm
	join "SectionMaster" sm on sm."nSectionid" = bm."nSectionid"
	where sm."nCaseid" = nCaseid;
	
	
	insert into "BDPermission" ("nUserid","nBundledetailid","nTRid")
	select nUserid,"nBundledetailid" ,nTRid
	from "BundleDetail" bm
	join "SectionMaster" sm on sm."nSectionid" = bm."nSectionid"
	where sm."nCaseid" = nCaseid;
	
	
	if not exists(select * from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid )then
		insert into "UserSetting"("nUserid","nCaseid","jNotification","cDef_noti","jShares_noti","cPresentation_noti","cText_noti","jNotify_byuser","cTwoway_auth","nQuota","nRoleid","jMfscolumn")
		values(nUserid,nCaseid,'{"email":"Y","online":"Y"}'::jsonb,'Y','{"fact": "Y","task": "Y","issue": "Y","doclink": "Y","weblink": "Y","f_location": "Y"}'::jsonb,'Y','Y','[]'::jsonb,'Y',1000000000000,nRoleid,'[1,2,3,4,5,6,7]'::jsonb);
	end if;*/

else
	
	-- 2026-12-08b individual changes: a person removed from the case: their individual changes are marked inactive
	-- and logged 'cleared-removed' (before any row of theirs is removed).
	perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'cleared-removed', nMasterid);
	delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;
	delete from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid;
	delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;

end if;

open ref for 
select 1 as msg,'Success' as value;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

COMMIT;
