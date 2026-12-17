-- 2026-12-09_team_side_description.up.sql
--
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 15:15:22 IST on the owner's "Yes, apply it", after
-- the owner reported that a team's Side did not save (the old et_teambuilder ignored cSide and still answered msg 1).
-- Run with psql -v ON_ERROR_STOP=1, one transaction, exit 0; file md5 845262c9d00e4927ffef05fc45dafa5c (= commit
-- c79e7d35d). Test re-run the same day on a throwaway scratch database: ALL TESTS PASSED.
-- Before (read-only check): et_teambuilder 49144d1b, et_teams 84f75f88 ('previous'), no cSide / cDescription column.
-- After (read-only check): et_teambuilder a0ff2c55, et_teams 14dbf3e1 ('already'), columns cSide and cDescription.
--
-- Why
-- ---
-- Admin 3.0 Teams (owner 2026-12-09): a team of a case has a SIDE and a DESCRIPTION. Both are labels shown in the team
-- list and set in "Create team" / "Edit team". They change no permission, no role and no membership: nothing reads
-- them but the team list.
--
-- What
-- ----
--   Columns "TeamMaster"."cSide" varchar(1) NULL and "TeamMaster"."cDescription" varchar(500) NULL (no default, no
--           backfill: every existing team keeps NULL = "Side not set", no description). Added only when missing.
--           cSide: 'C' claimant side, 'R' respondent side, 'T' tribunal, 'S' service provider. It is NOT "cFlag"
--           ("cFlag" 'W' drives the witness role and is left alone).
--   Replaced (names, parameters and answers as before; the previous body copied, only this added):
--     et_teambuilder(json, refcursor)   previous body: 2026-12-08d_team_permission_override.up.sql
--       'N' and 'E' read the keys cSide and cDescription ONLY when they are present in the request:
--         present with a value   set it;
--         present with null      clear it;
--         absent                 'E': the column is left as it is; 'N': NULL (an older caller never clears them).
--       Refused, one row { msg -1, value '...' }, nothing written:
--         'Invalid side'           a side that is not C, R, T or S (the empty string too);
--         'Description too long'   more than 500 characters after the white space at both ends is removed.
--       A blank description is stored as NULL. 'D' ignores the keys. The role check ('Invalid role') runs first.
--     et_teams(json, refcursor)         previous body: 2026-12-08d_team_permission_override.up.sql
--       Each row gains "cSide" and "cDescription". The other columns are as before.
--   Nothing else: no row is written, no other function is touched (et_combo_teams does not list the new columns).
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s (ADD COLUMN of a nullable column with no default is a catalogue change only).
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-08d_team_permission_override first.
--   * Deletes nothing and overwrites no value.
--   * Test: 2026-12-09_team_side_description.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-09_team_side_description.down.sql. It DROPS the two columns (destructive once they hold values) and refuses unless the
--     session setting etabella.drop_team_side_description is 'yes'.
--
-- Drift guard
-- -----------
-- Before changing anything the script hashes the live body of each function as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and runs only when:
--   function                            previous body                      this script's own
--   et_teambuilder(json, refcursor)     49144d1b8763ad3b77555e9ad1e54fd5   a0ff2c55475da16b86e6f355113779b0
--   et_teams(json, refcursor)           84f75f88c2ad0a86444af9698773bfed   14dbf3e1eb964292decfb2769c349215
-- Each must have its previous body (first run) or this script's own (a second run changes nothing). Anything else
-- stops with "Drift". On a first run (both functions have the previous body) neither column may exist: a column of that
-- name is someone else's or a half-done run.
-- Read-only check before applying (state must be 'previous' for both; 'already' = this script ran before), and the
-- second query must return no row:
--   SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own THEN 'already'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('public.et_teambuilder(json, refcursor)', '49144d1b8763ad3b77555e9ad1e54fd5', 'a0ff2c55475da16b86e6f355113779b0'),
--                  ('public.et_teams(json, refcursor)', '84f75f88c2ad0a86444af9698773bfed', '14dbf3e1eb964292decfb2769c349215')) f(sig, prev, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
--   SELECT column_name FROM information_schema.columns
--    WHERE table_schema = 'public' AND table_name = 'TeamMaster' AND column_name IN ('cSide', 'cDescription');
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-09_team_side_description.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the team side and description migration';
  END IF;
END $$;
DO $$ BEGIN
  IF to_regclass('public."TeamMaster"') IS NULL OR to_regclass('public."TeamPermissionOverride"') IS NULL
     OR to_regprocedure('public.et_team_default_role(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_perm_recompute(uuid, uuid[], integer[])') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-08c_team_default_role and 2026-12-08d_team_permission_override first; nothing was changed';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE f record; live text; n_prev int := 0; bad text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_teambuilder(json, refcursor)', '49144d1b8763ad3b77555e9ad1e54fd5', 'a0ff2c55475da16b86e6f355113779b0'),
      ('public.et_teams(json, refcursor)',       '84f75f88c2ad0a86444af9698773bfed', '14dbf3e1eb964292decfb2769c349215')) v(sig, prev, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS NULL THEN
      RAISE EXCEPTION 'Drift: % does not exist (it must have its previous body or this script''s own, see the header); nothing was changed', f.sig;
    END IF;
    IF live <> f.own AND live <> f.prev THEN
      RAISE EXCEPTION 'Drift: % has md5 % (it must be the previous body or this script''s own body, see the header); nothing was changed', f.sig, live;
    END IF;
    IF live = f.prev THEN n_prev := n_prev + 1; END IF;
  END LOOP;
  -- First run (both functions still have the previous body): neither column may exist.
  IF n_prev = 2 THEN
    SELECT string_agg(c.column_name, ', ') INTO bad FROM information_schema.columns c
     WHERE c.table_schema = 'public' AND c.table_name = 'TeamMaster' AND c.column_name IN ('cSide', 'cDescription');
    IF bad IS NOT NULL THEN
      RAISE EXCEPTION 'Drift: "TeamMaster" already has % (not made by this script); nothing was changed', bad;
    END IF;
  END IF;
END $$;

ALTER TABLE public."TeamMaster" ADD COLUMN IF NOT EXISTS "cSide" character varying(1);
ALTER TABLE public."TeamMaster" ADD COLUMN IF NOT EXISTS "cDescription" character varying(500);
COMMENT ON COLUMN public."TeamMaster"."cSide" IS 'Side of the team: C claimant, R respondent, T tribunal, S service provider; NULL = not set (2026-12-09)';
COMMENT ON COLUMN public."TeamMaster"."cDescription" IS 'What the team does on the case, up to 500 characters; NULL = none (2026-12-09)';

-- ---- et_teambuilder, from 2026-12-08d_team_permission_override.up.sql, plus cSide and cDescription
CREATE OR REPLACE FUNCTION public.et_teambuilder(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid UUID;nCaseid UUID;cPermission text;
nTeamid UUID;cTeamname text;cClr text;
bHasDefault boolean; bBadDefault boolean := false; nDefaultRoleid UUID;
bHasSide boolean; cSide text; bHasDesc boolean; cDescription text;
aPermPms int[]; aPermUsers uuid[]; aMembers uuid[]; aStayers uuid[];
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

-- 2026-12-09 team side and description. Each key is read ONLY when it is present in the request ('N' and 'E'): present
-- with a value = set it; present with null = clear it; absent = the column is left as it is ('N': NULL).
-- cSide: 'C' claimant side, 'R' respondent side, 'T' tribunal, 'S' service provider. Anything else (the empty string
-- too) is refused: one row { msg -1, value 'Invalid side' }, nothing written.
-- cDescription: white space at both ends removed; a blank one is stored as NULL; more than 500 characters is refused:
-- one row { msg -1, value 'Description too long' }, nothing written.
bHasSide := cPermission in ('N', 'E') and ((parameter::jsonb) ? 'cSide');
bHasDesc := cPermission in ('N', 'E') and ((parameter::jsonb) ? 'cDescription');
if bHasSide then
    cSide := parameter ->>'cSide';
    if cSide is not null and cSide not in ('C', 'R', 'T', 'S') then
        open ref for
            select -1 as msg,'Invalid side' as value;
        RETURN ref;
    end if;
end if;
if bHasDesc then
    cDescription := nullif(btrim(parameter ->>'cDescription', E' \t\r\n'), '');
    if length(cDescription) > 500 then
        open ref for
            select -1 as msg,'Description too long' as value;
        RETURN ref;
    end if;
end if;

/*
 select * from et_teambuilder('{"nMasterid":2,"nTeamid":883,"cTeamname":"ALPHA DEMO 2","cClr":"red","permission":"N","nCaseid":22}','r1');FETCH All in "r1"
 
 select * from "TeamMaster" order by 1 desc limit 1
*/

    if(cPermission = 'N')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) )then
            insert into "TeamMaster"("cTeamname","nCaseid","dCreateDt","nCreateId","cClr","nDefaultRoleid","cSide","cDescription")
            values(cTeamname,nCaseid,now(),nMasterid,cClr,case when bHasDefault then nDefaultRoleid end,case when bHasSide then cSide end,case when bHasDesc then cDescription end) 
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
            
            update "TeamMaster" set "cTeamname" = cTeamname ,"cClr" = cClr,"dUpdateDt"=now(),"nUpdateId"=nMasterid,"nDefaultRoleid" = case when bHasDefault then nDefaultRoleid else "nDefaultRoleid" end,"cSide" = case when bHasSide then cSide else "cSide" end,"cDescription" = case when bHasDesc then cDescription else "cDescription" end where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
            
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

        -- 2026-12-08d team permission changes: the keys of the permission writers in their order (the global roles key
        -- shared, the case's role key, the per-case key), before any row of the case is written. Then the team's active
        -- changes are marked inactive (kept, with who and when; no row removed) and ONE log row 'cleared-team-removed'
        -- (no module) is written. The members who leave the case with this team are recomputed now, while they still
        -- have a row in the case (the team no longer counts: its changes are inactive), so their remaining
        -- "UserPermission" rows hold their own change or the role's value; the members who stay in the case after their
        -- rows of this team are gone (below).
        perform pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
        perform pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || nCaseid::text, 0));
        perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
        aMembers := (select array_agg(distinct tr."nUserid") from "TeamRelation" tr
                      where tr."nCaseid" = nCaseid and tr."nTeamid" = nTeamid and tr."nUserid" is not null);
        with ch as (
            update public."TeamPermissionOverride" o
               set "bActive" = false, "nUpdateId" = nMasterid, "dUpdateDt" = now()
             where o."nCaseid" = nCaseid and o."nTeamid" = nTeamid and o."bActive"
            returning o."nPMid"
        )
        select array_agg(distinct ch."nPMid") into aPermPms from ch;
        if aPermPms is not null then
            insert into public."TeamPermissionOverrideLog" ("nCaseid", "nTeamid", "nPMid", "cAction", "nMasterid")
            values (nCaseid, nTeamid, null, 'cleared-team-removed', nMasterid);
            aPermUsers := aMembers;
            perform public.et_perm_recompute(nCaseid,
                      (select array_agg(lv.u) from unnest(aPermUsers) as lv(u)
                        where not exists (select 1 from "TeamRelation" ot
                                           where ot."nCaseid" = nCaseid and ot."nUserid" = lv.u and ot."nTeamid" is distinct from nTeamid)),
                      aPermPms);
        end if;

        delete from "UserSetting" us where "nCaseid" = nCaseid and
        exists (select * from "TeamRelation" tr where tr."nTeamid" = nTeamid and tr."nCaseid" = nCaseid and tr."nUserid" = us."nUserid");
        
        delete from "TeamMaster" where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
        
        delete from "TeamRelation" where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
        
        -- 2026-12-08d team permission changes: the members still in the case (on another team), now that their rows of
        -- this team are gone (nothing when the team had no active change).
        perform public.et_perm_recompute(nCaseid, aPermUsers, aPermPms);
        -- Every member still in the case gets the layer of the team(s) they stay on, and their own changes, again (also
        -- when the removed team had no change: one who held Case Admin only through this team is no longer skipped).
        aStayers := (select array_agg(distinct ot."nUserid") from "TeamRelation" ot
                      where ot."nCaseid" = nCaseid and ot."nUserid" = any (aMembers));
        if aStayers is not null then
            perform public.et_user_overrides_apply(nCaseid, aStayers);
        end if;

        open ref for
            select 1 as msg,'Team deleted' as value;
    end if;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- ---- et_teams, from 2026-12-08d_team_permission_override.up.sql, plus cSide and cDescription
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
-- 2026-12-08d team permission changes: the number of the team's active changes (the chip "N changes")
,(select count(*)::int from public."TeamPermissionOverride" o
   where o."nCaseid" = nCaseid and o."nTeamid" = t."nTeamid" and o."bActive") as "nPermChanges"
-- 2026-12-09 team side ('C' claimant, 'R' respondent, 'T' tribunal, 'S' service provider; NULL = not set) and description
,t."cSide",t."cDescription"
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

-- The bodies just loaded must be this script's own (a changed file stops here and nothing is kept).
DO $$
DECLARE f record; live text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_teambuilder(json, refcursor)', 'a0ff2c55475da16b86e6f355113779b0'),
      ('public.et_teams(json, refcursor)',       '14dbf3e1eb964292decfb2769c349215')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS DISTINCT FROM f.own THEN
      RAISE EXCEPTION 'Hash check: % has md5 % after loading, expected %; nothing was changed', f.sig, live, f.own;
    END IF;
  END LOOP;
END $$;

COMMIT;
