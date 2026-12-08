-- 2026-12-08d_team_permission_override.down.sql
--
-- Rollback of 2026-12-08d_team_permission_override.up.sql. Roll back the matching coreapi and front end first (the team
-- dialog calls et_pm_team_override_set and et_pm_team_modules, and reads nPermChanges / cTeam).
--
-- !!! WARNING: DESTRUCTIVE. This script DROPS TABLE public."TeamPermissionOverride" and
-- !!! public."TeamPermissionOverrideLog". "TeamPermissionOverride" holds the only record of each team's permission
-- !!! changes (Allow / Deny, who, when); "TeamPermissionOverrideLog" holds the only history of those changes. Dropping
-- !!! them destroys those records and they cannot be rebuilt from the other tables. Do NOT run it without the owner's
-- !!! separate, explicit approval of this exact operation (Golden Rule 1). The script refuses to run unless the session
-- !!! setting etabella.drop_team_permission_overrides is 'yes' (always: also when the tables are empty, so the setting
-- !!! is the one switch).
-- !!! To keep the records, copy them first (read-only):
-- !!!   SELECT * FROM public."TeamPermissionOverride";  SELECT * FROM public."TeamPermissionOverrideLog";
--
-- What it does
--   1. Restores the ten functions the up script replaced to their previous bodies, verbatim:
--        et_user_overrides_apply(uuid, uuid[])       2026-12-08_user_permission_override.up.sql   20daf3df210d024be06cf8b555fb437a
--        et_user_override_drift(uuid)                2026-12-08_user_permission_override.up.sql   1bacc83581f25a3e3b1cb12d115f7d56
--        et_pm_user_modules(json, refcursor)         2026-12-08_user_permission_override.up.sql   d7ee6dbedd41ffc70d224d367dc2a419
--        et_user_team_management(json, refcursor)    2026-12-08c_team_default_role.up.sql         9d1e170da5aace729965b2abd09ffc01
--        et_admin_case_teamsetup(json, refcursor)    2026-12-08c_team_default_role.up.sql         961562bed59bb493fa69b00169376c4c
--        et_teambuilder(json, refcursor)             2026-12-08c_team_default_role.up.sql         447eadf4b303347c716f84a19fa73865
--        et_teams(json, refcursor)                   2026-12-08c_team_default_role.up.sql         ea48543aece9653edf73566f3d08b69c
--        et_global_userrole_set(json, refcursor)     2026-12-08b_override_survives_role_writes    632efb211492c92e0137082d7db3f037
--        et_pm_reset_permission(json, refcursor)     2026-12-08b_override_survives_role_writes    07ee724dcf4bee710cbc6356f0a8e1bd
--        et_pm_update_modules(json, refcursor)       2026-12-08b_override_survives_role_writes    4a8be982853c0078b29959da3be8cdc1
--      (2026-12-08b_override_survives_role_writes = 2026-12-08b_override_survives_role_writes.up.sql.)
--   2. Drops the four functions the up script created: et_pm_team_modules(json, refcursor),
--      et_pm_team_override_set(json, refcursor), et_perm_recompute(uuid, uuid[], integer[]),
--      et_team_perm_verdict(uuid, uuid).
--   3. Drops the two tables (see the warning).
--   It changes no row of any other table. In particular "UserPermission" is left as it is: the denial rows that team
--   changes removed or added stay removed or added; from then on they are ordinary per-person differences, as before
--   this migration (a role-level write resets them).
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session setting
-- etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each of the fourteen functions is hashed as
--      md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and the script runs only when all are the bodies the up script
--      wrote:
--        et_user_overrides_apply(uuid, uuid[])                 1014cfc790777295115b0d56ec2ee7c7
--        et_pm_user_modules(json, refcursor)                   b899551278bba3e7918ceef9b80d05df
--        et_user_override_drift(uuid)                          713e727093b252d4af9553ea44ce2b04
--        et_user_team_management(json, refcursor)              2603a5df3df3bf87d76a07680c869044
--        et_admin_case_teamsetup(json, refcursor)              dfa8415343e38db907ca4919cc0e7f08
--        et_teambuilder(json, refcursor)                       49144d1b8763ad3b77555e9ad1e54fd5
--        et_teams(json, refcursor)                             84f75f88c2ad0a86444af9698773bfed
--        et_pm_update_modules(json, refcursor)                 e77d529a5e40ee21fd4f201d22983ca1
--        et_pm_reset_permission(json, refcursor)               bea9107e9cefb26fc01d914f1b82efe4
--        et_global_userrole_set(json, refcursor)               ac6713af943276adc1fffd17b5387034
--        et_team_perm_verdict(uuid, uuid)                      8fafa47304927c0dc0d61277d2808e0a
--        et_perm_recompute(uuid, uuid[], integer[])            19500f5abdd2e6512a5e0de8f959c38d
--        et_pm_team_override_set(json, refcursor)              92fa014da49c5585b207715f807ddce8
--        et_pm_team_modules(json, refcursor)                   c7778fdd79657b846774e79c0c85273e
--      Any other body (a hand edit, a later migration's version) or a missing function stops with "Drift" and nothing is
--      changed, so the rollback never drops or overwrites a function it did not write.
--   2. Release order: the script refuses while the body text (pg_proc.prosrc) of any other function, in any schema except
--      pg_* and information_schema, contains one of the four new function names as a whole word or the text
--      TeamPermissionOverride, in any letter case. Not checked here: a name built at run time (dynamic SQL), and callers
--      outside the database (coreapi, see the first line). A view that uses a function or a table is a PostgreSQL
--      dependency: the DROPs below have no CASCADE, so they fail and nothing is changed.
--   3. Data guard: the session setting etabella.drop_team_permission_overrides must be 'yes' (see the warning).
-- Test: 2026-12-08d_team_permission_override.test.sql (CY, T19: G3, RO, D1, D2).
-- Run (only after reading it, with the owner's approval of this exact DESTRUCTIVE operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SET etabella.drop_team_permission_overrides = 'yes'" -f 2026-12-08d_team_permission_override.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE f record; live text; bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the team permission override rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies.
  FOR f IN SELECT * FROM (VALUES
      ('public.et_user_overrides_apply(uuid, uuid[])',         '1014cfc790777295115b0d56ec2ee7c7'),
      ('public.et_pm_user_modules(json, refcursor)',           'b899551278bba3e7918ceef9b80d05df'),
      ('public.et_user_override_drift(uuid)',                  '713e727093b252d4af9553ea44ce2b04'),
      ('public.et_user_team_management(json, refcursor)',      '2603a5df3df3bf87d76a07680c869044'),
      ('public.et_admin_case_teamsetup(json, refcursor)',      'dfa8415343e38db907ca4919cc0e7f08'),
      ('public.et_teambuilder(json, refcursor)',               '49144d1b8763ad3b77555e9ad1e54fd5'),
      ('public.et_teams(json, refcursor)',                     '84f75f88c2ad0a86444af9698773bfed'),
      ('public.et_pm_update_modules(json, refcursor)',         'e77d529a5e40ee21fd4f201d22983ca1'),
      ('public.et_pm_reset_permission(json, refcursor)',       'bea9107e9cefb26fc01d914f1b82efe4'),
      ('public.et_global_userrole_set(json, refcursor)',       'ac6713af943276adc1fffd17b5387034'),
      ('public.et_team_perm_verdict(uuid, uuid)',              '8fafa47304927c0dc0d61277d2808e0a'),
      ('public.et_perm_recompute(uuid, uuid[], integer[])',    '19500f5abdd2e6512a5e0de8f959c38d'),
      ('public.et_pm_team_override_set(json, refcursor)',      '92fa014da49c5585b207715f807ddce8'),
      ('public.et_pm_team_modules(json, refcursor)',           'c7778fdd79657b846774e79c0c85273e')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS DISTINCT FROM f.own THEN
      RAISE EXCEPTION 'Drift: % % (it must be the body 2026-12-08d_team_permission_override.up.sql wrote, see the header); nothing was changed',
        f.sig, CASE WHEN live IS NULL THEN 'does not exist' ELSE 'has md5 ' || live END;
    END IF;
  END LOOP;
  -- Release order (see the header): nothing else may still use what this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND (p.prosrc ~* '\m(et_team_perm_verdict|et_perm_recompute|et_pm_team_override_set|et_pm_team_modules)\M'
          OR p.prosrc ~* 'TeamPermissionOverride')
     AND p.oid NOT IN (SELECT r.oid FROM (SELECT to_regprocedure(s)::oid AS oid FROM unnest(ARRAY[
           'public.et_user_overrides_apply(uuid, uuid[])', 'public.et_pm_user_modules(json, refcursor)',
           'public.et_user_override_drift(uuid)', 'public.et_user_team_management(json, refcursor)',
           'public.et_admin_case_teamsetup(json, refcursor)', 'public.et_teambuilder(json, refcursor)',
           'public.et_teams(json, refcursor)', 'public.et_team_perm_verdict(uuid, uuid)',
           'public.et_perm_recompute(uuid, uuid[], integer[])', 'public.et_pm_team_override_set(json, refcursor)',
           'public.et_pm_team_modules(json, refcursor)', 'public.et_pm_update_modules(json, refcursor)',
           'public.et_pm_reset_permission(json, refcursor)', 'public.et_global_userrole_set(json, refcursor)']) s) r
                      WHERE r.oid IS NOT NULL);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back what is built on 2026-12-08d_team_permission_override first: % still call one of its functions or read "TeamPermissionOverride" / "TeamPermissionOverrideLog"; nothing was changed', bad;
  END IF;
  -- Data guard (see the header).
  IF COALESCE(current_setting('etabella.drop_team_permission_overrides', true), '') <> 'yes' THEN
    RAISE EXCEPTION 'This rollback DROPS "TeamPermissionOverride" (% rows) and "TeamPermissionOverrideLog" (% rows): the only record of the team permission changes and their history. Set etabella.drop_team_permission_overrides = yes only with the owner''s approval of this exact operation; nothing was changed',
      (SELECT count(*) FROM public."TeamPermissionOverride"), (SELECT count(*) FROM public."TeamPermissionOverrideLog");
  END IF;
END $$;

-- 1. The previous bodies, verbatim.

-- ---- et_user_overrides_apply, from 2026-12-08_user_permission_override.up.sql
CREATE OR REPLACE FUNCTION public.et_user_overrides_apply(p_case uuid, p_users uuid[])
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || p_case::text, 0));
  -- Allow: the person's denial row(s) of that permission go.
  DELETE FROM public."UserPermission" up
   USING public."UserPermissionOverride" o
   WHERE o."nCaseid" = p_case AND o."bActive" AND o."bAllow"
     AND (p_users IS NULL OR o."nUserid" = ANY (p_users))
     AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = p_case AND tr."nUserid" = o."nUserid")
     AND up."nCaseid" = p_case AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid";
  -- Deny: one denial row when there is none.
  INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt")
  SELECT p_case, o."nPMid", o."nUserid", now()
    FROM public."UserPermissionOverride" o
   WHERE o."nCaseid" = p_case AND o."bActive" AND NOT o."bAllow"
     AND (p_users IS NULL OR o."nUserid" = ANY (p_users))
     AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = p_case AND tr."nUserid" = o."nUserid")
     AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                      WHERE up."nCaseid" = p_case AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid");
END $fn$;

-- ---- et_user_override_drift, from 2026-12-08_user_permission_override.up.sql
CREATE OR REPLACE FUNCTION public.et_user_override_drift(p_case uuid)
RETURNS TABLE("nUserid" uuid, "nPMid" int, "cProblem" text) LANGUAGE sql STABLE AS $fn$
  SELECT x."nUserid", x."nPMid", x.problem
    FROM (SELECT o."nUserid", o."nPMid", o."nCaseid",
                 CASE WHEN o."bAllow" AND EXISTS (SELECT 1 FROM public."UserPermission" up
                                                   WHERE up."nCaseid" = o."nCaseid" AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid")
                        THEN 'allow-but-denied'
                      WHEN NOT o."bAllow" AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                                           WHERE up."nCaseid" = o."nCaseid" AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid")
                        THEN 'deny-but-allowed'
                 END AS problem
            FROM public."UserPermissionOverride" o
           WHERE o."bActive" AND (p_case IS NULL OR o."nCaseid" = p_case)
             AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = o."nUserid")) x
   WHERE x.problem IS NOT NULL
   ORDER BY x."nCaseid", x."nUserid", x."nPMid";
$fn$;

-- ---- et_pm_user_modules, from 2026-12-08_user_permission_override.up.sql
CREATE OR REPLACE FUNCTION public.et_pm_user_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $fn$
declare v_case uuid; v_user uuid;
BEGIN

v_case := NULLIF(parameter ->>'nCaseid','')::uuid;
v_user := NULLIF(parameter ->>'nUserid','')::uuid;

if v_case is null or v_user is null
   or not exists (select 1 from public."TeamRelation" tr where tr."nCaseid" = v_case and tr."nUserid" = v_user) then
	OPEN ref1 FOR
	select -1 as msg, 'User not in case'::text as value;
	RETURN NEXT ref1;
	RETURN;
end if;

OPEN ref1 FOR
select p."nPMid", p."cModule", p."cType",
	-- allowed now: no denial row (as before)
	not exists (select 1 from public."UserPermission" up
	             where up."nCaseid" = v_case and up."nUserid" = v_user and up."nPMid" = p."nPMid") as "bValue",
	-- allowed by the person's role(s) in the case
	not exists (select 1 from public.et_user_role_denied(v_case, v_user) d where d."nPMid" = p."nPMid") as "bRole",
	-- the active individual change, if any
	(select case when o."bAllow" then 'allow' else 'deny' end
	   from public."UserPermissionOverride" o
	  where o."nCaseid" = v_case and o."nUserid" = v_user and o."nPMid" = p."nPMid" and o."bActive") as "cOverride"
from public."PermissionModule" p
order by p."nSerial", p."nPMid";

RETURN NEXT ref1;

END;
$fn$;

-- ---- et_user_team_management, from 2026-12-08c_team_default_role.up.sql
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

-- ---- et_admin_case_teamsetup, from 2026-12-08c_team_default_role.up.sql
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

-- ---- et_teambuilder, from 2026-12-08c_team_default_role.up.sql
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

-- ---- et_teams, from 2026-12-08c_team_default_role.up.sql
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

-- ---- et_global_userrole_set, from 2026-12-08b_override_survives_role_writes.up.sql
CREATE OR REPLACE FUNCTION public.et_global_userrole_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_user uuid; v_case uuid; v_role uuid; v_ok boolean := true;
  o_msg int := -1; o_value text; o_user uuid; o_case uuid; o_role uuid; o_prev uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" a WHERE a."nUserid" = v_actor AND a."isAdmin") THEN
    o_value := 'Not allowed';
  ELSE
    BEGIN
      v_user := NULLIF(parameter->>'nUserid', '')::uuid;
      v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
      v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
    END;
    IF NOT v_ok OR v_user IS NULL OR v_case IS NULL OR v_role IS NULL THEN
      o_value := 'Invalid request';
    ELSE
      o_user := v_user; o_case := v_case; o_role := v_role;
      -- The keys of 2026-12-04d's case-level writers, in their order: no global role change or apply (global key held
      -- exclusively there), and no case role change, seed or role toggle of this case, runs until this one ends.
      PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
      PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
      -- 2026-12-08b individual changes: this migration's per-case key, in the order of et_pm_user_override_set and
      -- before the person's rows are held.
      PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
      -- As et_user_team_management: a custom role is held FOR SHARE, so a concurrent remove cannot pass in between.
      PERFORM 1 FROM public."RoleMaster" rm WHERE rm."nRoleid" = v_role AND rm."nSrno" IS NULL FOR SHARE;
      -- The person's rows in the case: one change of this person in this case at a time.
      PERFORM 1 FROM public."TeamRelation" lk WHERE lk."nCaseid" = v_case AND lk."nUserid" = v_user FOR UPDATE;
      -- Every check below is its own statement, after the locks: it reads the rows as a concurrent change left them.
      IF NOT EXISTS (SELECT 1 FROM public."TeamRelation" m
                       JOIN public."UserMaster" mu ON mu."nUserid" = m."nUserid"
                       JOIN public."CaseMaster" mc ON mc."nCaseid" = m."nCaseid"
                      WHERE m."nCaseid" = v_case AND m."nUserid" = v_user AND m."cStatus" = 'A') THEN
        o_value := 'User not in case';
      ELSE
        -- The role the list shows: the most recently changed active row's.
        SELECT pr."nRoleid" INTO o_prev
          FROM public."TeamRelation" pr
         WHERE pr."nCaseid" = v_case AND pr."nUserid" = v_user AND pr."cStatus" = 'A'
         ORDER BY pr."dModifyDt" DESC NULLS LAST, pr."nTRid"
         LIMIT 1;
        IF NOT public.et_role_valid_for_case(v_role, v_case) THEN
          o_value := 'Invalid role';
        ELSIF NOT EXISTS (SELECT 1 FROM public."TeamRelation" sr
                           WHERE sr."nCaseid" = v_case AND sr."nUserid" = v_user AND sr."nRoleid" IS DISTINCT FROM v_role) THEN
          o_value := 'Same role';
        ELSE
          -- The role part of et_user_team_management's role change: every row of the person in the case (inactive rows
          -- too: one role per person per case) gets the role; then their UserPermission rows of the case are replaced
          -- by the new role's denials in this case (per-user exceptions reset).
          -- 2026-12-08b individual changes: a role change clears the person's individual changes in the case
          -- (marked inactive, logged 'cleared-role-change'); the rows below are then the new role's only.
          PERFORM public.et_user_overrides_clear(v_case, ARRAY[v_user], 'cleared-role-change', v_actor);
          UPDATE public."TeamRelation" t SET "nRoleid" = v_role WHERE t."nCaseid" = v_case AND t."nUserid" = v_user;
          DELETE FROM public."UserPermission" up WHERE up."nUserid" = v_user AND up."nCaseid" = v_case;
          INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid")
            SELECT v_case, d."nPMid", v_user FROM public.et_role_denials(v_case, v_role) d;
          o_msg := 1;
          o_value := 'Updated';
        END IF;
      END IF;
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, o_user AS "nUserid", o_case AS "nCaseid", o_role AS "nRoleid",
                      o_prev AS "nPreviousRoleid";
  RETURN ref;
END $fn$;

-- ---- et_pm_reset_permission, from 2026-12-08b_override_survives_role_writes.up.sql
CREATE OR REPLACE FUNCTION public.et_pm_reset_permission(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid; nBaseRoleid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;

/*
select * from public.et_pm_reset_permission ('{"nCaseid":"e34e9201-d2bd-47b6-bdef-bde17892ad76","nRoleid":"8632ee5c-e854-411c-b83d-c21656ad39ac","nUserid":null,"nMasterid":"ba561c55-81f5-4180-8934-2ce6dcaa096c"}','r1');fetch all in "r1";
*/
if(nRoleid IS NOT NULL) then

	-- 2026-12-04 case roles: a role that is not valid in this case (a custom role of another case, a removed or an
	-- unknown role) is refused and nothing is written; otherwise its rows would land in the wrong case.
	if not public.et_role_valid_for_case(nRoleid, nCaseid) then
		OPEN ref1 FOR
		select -1 as msg,'Role not found' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;

	-- 2026-12-04d: the global key, shared (the seed below takes it too); a global role change that holds it for more
	-- than about 2 s makes this reset give up with an answer instead of an error.
	if not public.et_global_roles_lock(false) then
		OPEN ref1 FOR
		select -1 as msg,'Roles are being updated, try again' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;

	-- 2026-12-04 case roles (fix round 1): a never-seeded case is first seeded for all default (and, 2026-12-04d,
	-- global) roles, so this reset cannot leave it "seeded" for one role only.
	perform public.et_case_seed_default_roles(nCaseid);

	-- 2026-12-08b individual changes: this migration's per-case key, after the keys the seed took (the global key
	-- shared, then the case's: the order of et_pm_user_override_set) and before any row is written.
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));

	-- The template the role resets to: a case role has no PermissionDefault rows and resets to its base default's
	-- (2026-12-04 case roles); a default role or a global custom role (2026-12-04d) resets to its own template.
	nBaseRoleid := coalesce((select cr."nBaseRoleid" from "CaseRole" cr where cr."nRoleid" = nRoleid), nRoleid);

	delete from "RolePermission" r where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" not in (select "nPMid" from "PermissionDefault" pd where "bStatus" = false and pd."nRoleid" = nBaseRoleid) ;

	delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" not in (select "nPMid" from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid) and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid) ;

			insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
			select nCaseid,"nPMid",nRoleid,now() from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid and
			"nPMid" not in (select "nPMid" from "RolePermission" r where r."nCaseid" = nCaseid and r."nRoleid" = nRoleid) ;



		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select distinct nCaseid,pd."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		join "PermissionDefault" pd on pd."nRoleid" = nBaseRoleid
		where  pd."bStatus" = false and  tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid
		-- 2026-12-08b (D6): only a denial the holder does not hold yet, each once: no duplicate rows any more.
		and not exists (select 1 from "UserPermission" up where up."nCaseid" = nCaseid and up."nUserid" = tr."nUserid" and up."nPMid" = pd."nPMid");

	-- 2026-12-08b individual changes: the holders follow the template above; their active individual changes are
	-- laid on top again.
	perform public.et_user_overrides_apply(nCaseid, coalesce((select array_agg(distinct tr."nUserid") from "TeamRelation" tr
		where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and tr."nUserid" is not null), '{}'::uuid[]));
else

	-- 2026-12-08b individual changes: "Reset to role" for one person. The keys of et_pm_user_override_set in its
	-- order (the global key shared: gives up after about 2 s with an answer, as the role branch does; the case's key;
	-- this migration's per-case key), then the person's active individual changes are marked inactive and logged
	-- ('reset-all'); the reseed below then gives the role's values, each denial once.
	if not public.et_global_roles_lock(false) then
		OPEN ref1 FOR
		select -1 as msg,'Roles are being updated, try again' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;
	perform pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || nCaseid::text, 0));
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
	perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'reset-all', nMasterid);

	delete from "UserPermission" where "nCaseid" = nCaseid and "nUserid" = nUserid ;

	-- 2026-12-04 case roles: the user's denials are their role's denials IN THIS CASE (et_role_denials).
	insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select distinct nCaseid,d."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		cross join lateral public.et_role_denials(nCaseid, tr."nRoleid") d
		where  tr."nUserid" = nUserid and  tr."nCaseid" = nCaseid ;
end if;

OPEN ref1 FOR

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;

END;
$function$;

-- ---- et_pm_update_modules, from 2026-12-08b_override_survives_role_writes.up.sql
CREATE OR REPLACE FUNCTION public.et_pm_update_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid; bValue boolean; nPMid int;
v_state text; v_cur refcursor := 'et_pm_update_modules_user'; v_row record;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;
bValue := (parameter ->>'bValue')::boolean;
nPMid := (parameter ->>'nPMid')::int;

/*
 select * from et_pm_update_modules('{""nMasterid"":2,""nRoleid"":2,""cStatus"":""A"",""nCaseid"":22}','r1');FETCH All in ""r1""

select * From ""PermissionModule""
select * From ""RolePermission""
select * From ""UserPermission""
*/

if(nRoleid IS NOT NULL) then

	-- 2026-12-04 case roles: a role that is not valid in this case (a custom role of another case, a removed or an
	-- unknown role) is refused and nothing is written; otherwise its rows would land in the wrong case.
	if not public.et_role_valid_for_case(nRoleid, nCaseid) then
		OPEN ref1 FOR
		select -1 as msg,'Role not found' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;

	-- 2026-12-04 case roles (fix round 1): a never-seeded case is first seeded for ALL five default roles
	-- (et_case_seed_default_roles, migration A), so this edit cannot leave it "seeded" for the edited role only (the
	-- other default roles would then have no denial at all).
	perform public.et_case_seed_default_roles(nCaseid);

	-- 2026-12-08b individual changes: this migration's per-case key, after the keys the seed took (the global key
	-- shared, then the case's: the order of et_pm_user_override_set) and before any row is written.
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));

	if(bValue) then
		delete from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" = nPMid;		
		delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid);		
	else
		if not exists(select * from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" = nPMid) then
				insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
				values(nCaseid,nPMid,nRoleid,now());
		end if;
		
		
		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,nPMid,tr."nUserid",now() 
		from "TeamRelation" tr where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and not exists (
			select * from "UserPermission" up where up."nCaseid" = nCaseid and up."nPMid" = nPMid and up."nUserid" = tr."nUserid"
		);
		
		
	end if;

	-- 2026-12-08b individual changes: the holders of the role followed the role above; the active individual
	-- changes of those holders are laid on top again (an Allow stays allowed, a Deny stays denied).
	perform public.et_user_overrides_apply(nCaseid, coalesce((select array_agg(distinct tr."nUserid") from "TeamRelation" tr
		where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and tr."nUserid" is not null), '{}'::uuid[]));

else

	-- 2026-12-08b individual changes: the per-user branch writes no bare "UserPermission" row any more. It records an
	-- individual change through et_pm_user_override_set: state 'role' when bValue is the value the person's role(s)
	-- give, else 'allow' / 'deny'. No user (and no role), no case or no bValue: refused, nothing written. The
	-- setter's own refusals (Invalid request, User not in case, Not allowed) are passed on as { msg -1, value }.
	if nUserid IS NULL or nCaseid IS NULL or bValue IS NULL then
		OPEN ref1 FOR
		select -1 as msg,'Invalid request' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;
	-- The setter's keys in the setter's order, so the role's value is read as the last role change left it.
	perform pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
	perform pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || nCaseid::text, 0));
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
	v_state := case when bValue = (not exists (select 1 from public.et_user_role_denied(nCaseid, nUserid) d where d."nPMid" = nPMid)) then 'role'
	                when bValue then 'allow' else 'deny' end;
	perform public.et_pm_user_override_set(json_build_object('nMasterid', nMasterid, 'nCaseid', nCaseid, 'nUserid', nUserid,
		'nPMid', nPMid, 'cState', v_state), v_cur);
	fetch v_cur into v_row;
	close v_cur;
	OPEN ref1 FOR
	select v_row.msg as msg, v_row.value as value;
	RETURN NEXT ref1;
	RETURN;
end if;

OPEN ref1 FOR 

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;
	 
END;
$function$;

-- 2. The four functions the up script created.
DROP FUNCTION public.et_pm_team_modules(json, refcursor);
DROP FUNCTION public.et_pm_team_override_set(json, refcursor);
DROP FUNCTION public.et_perm_recompute(uuid, uuid[], integer[]);
DROP FUNCTION public.et_team_perm_verdict(uuid, uuid);

-- 3. The two tables (DESTRUCTIVE: see the warning in the header).
DROP TABLE public."TeamPermissionOverrideLog";
DROP TABLE public."TeamPermissionOverride";

COMMIT;
