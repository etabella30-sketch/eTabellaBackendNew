-- 2026-12-04_case_roles.down.sql
--
-- Rollback of 2026-12-04_case_roles.up.sql. Roll back the matching coreapi and front end first.
--
-- !!! WARNING: DESTRUCTIVE. This script DROPS TABLE public."CaseRole". Once a custom role exists, that table holds the
-- !!! only record of which case owns each custom role and which default role it was copied from; dropping it destroys
-- !!! that record and it cannot be rebuilt from the other tables. Do NOT run it without the owner's separate, explicit
-- !!! approval of this exact operation (Golden Rule 1). When "CaseRole" holds any row the script refuses to run unless
-- !!! the session setting etabella.drop_case_roles is 'yes'.
--
-- What it does
--   1. Restores et_rolelist, et_pm_rolepermission and et_pm_reset_permission to their previous bodies, copied verbatim
--      (LF line ends, as committed) from sp-audit/sp/public/<name>.sql.
--   2. Drops the five new functions: et_case_seed_default_roles (after the restored et_pm_reset_permission no longer
--      calls it; 2026-12-04b, whose et_pm_update_modules also calls it, must be rolled back first), et_case_rolebuilder,
--      et_role_denials, et_role_base, et_role_valid_for_case. The RolePermission rows et_case_seed_default_roles
--      inserted stay (they are what case creation seeds; see "What it does NOT do").
--   3. Drops table public."CaseRole" (and with it its index).
-- What it does NOT do
--   * It deletes and changes no row of RoleMaster, RolePermission, UserPermission or TeamRelation. The RoleMaster rows of
--     custom roles (nSrno NULL) stay, with their RolePermission rows and any TeamRelation row that holds them.
--   * Consequence: the restored et_rolelist and et_pm_rolepermission list EVERY RoleMaster row again, so after this
--     rollback every custom role of every case (removed ones too) appears in every case's role lists. Decide what to do
--     with those rows before rolling back; changing them is a data change that needs its own approval.
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session
-- setting etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each of the three functions is hashed as
--      md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), by exact signature, and the script runs only when every one
--      is the body the up script wrote (see its header):
--        et_rolelist(json, refcursor)                       66849f46880d2c3c65f795786dcdc3b6
--        et_pm_rolepermission(json, refcursor, refcursor)   d8d26cb886c01ada6e2e20e6953dac20
--        et_pm_reset_permission(json, refcursor)            1def440d74df0aa277761bcff9c7fe1b
--      Any other body (a later migration's version, a hand edit) or a missing function stops with "Drift" and nothing
--      is changed, so the rollback never puts an sp-audit body over a version it did not write.
--   2. Release order: roll back 2026-12-04b_role_team_independent first. Exactly what is checked: the script refuses
--      while the body text (pg_proc.prosrc) of any function other than this migration's eight, in any schema except
--      pg_* and information_schema, contains et_role_valid_for_case, et_role_base, et_role_denials,
--      et_case_seed_default_roles or et_case_rolebuilder as a whole word, or "CaseRole" with its double quotes, in any
--      letter case (PostgreSQL folds an unquoted PUBLIC.ET_ROLE_BASE to et_role_base). Dropping those functions or the
--      table would break such a function. (The drift hashes of the three functions above cannot show this: 2026-12-04b
--      replaces none of them.) Not checked here: a name built at run time (dynamic SQL), and callers outside the
--      database (coreapi, see the first line). Views and foreign keys that use these objects are PostgreSQL
--      dependencies: the DROPs below have no CASCADE, so they fail and nothing is changed. The search is on body text,
--      so a false positive (for example a name in a comment) can only make this rollback refuse, never let it run.
--      Tests: AB2, AB2u.
--   3. The "CaseRole" data guard above (etabella.drop_case_roles), as before.
-- Run (only after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SELECT set_config('etabella.drop_case_roles', 'yes', false)" -f 2026-12-04_case_roles.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case roles rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies of the three functions.
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1, 'et_rolelist(json, refcursor)',                     '66849f46880d2c3c65f795786dcdc3b6'),
              (2, 'et_pm_rolepermission(json, refcursor, refcursor)', 'd8d26cb886c01ada6e2e20e6953dac20'),
              (3, 'et_pm_reset_permission(json, refcursor)',          '1def440d74df0aa277761bcff9c7fe1b')
            ) t(n, fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body 2026-12-04_case_roles.up.sql wrote, see the header); nothing was changed', bad;
  END IF;
  -- Release order (see the header): nothing outside this migration may still call what this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND p.prosrc ~* '\m(et_role_valid_for_case|et_role_base|et_role_denials|et_case_seed_default_roles|et_case_rolebuilder)\M|"CaseRole"'
     AND p.oid NOT IN (SELECT r.oid FROM (SELECT to_regprocedure(s) AS oid FROM unnest(ARRAY[
           'public.et_rolelist(json, refcursor)', 'public.et_pm_rolepermission(json, refcursor, refcursor)',
           'public.et_pm_reset_permission(json, refcursor)', 'public.et_role_valid_for_case(uuid, uuid)', 'public.et_role_base(uuid)',
           'public.et_role_denials(uuid, uuid)', 'public.et_case_seed_default_roles(uuid)', 'public.et_case_rolebuilder(json, refcursor)']) s) r
                      WHERE r.oid IS NOT NULL);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back 2026-12-04b_role_team_independent.down.sql (and anything else built on this migration) first: % still call et_role_valid_for_case, et_role_base, et_role_denials, et_case_seed_default_roles or et_case_rolebuilder, or read "CaseRole"; nothing was changed', bad;
  END IF;
  IF to_regclass('public."CaseRole"') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM public."CaseRole") AND COALESCE(current_setting('etabella.drop_case_roles', true), '') <> 'yes' THEN
      RAISE EXCEPTION 'CaseRole holds % rows: dropping it destroys them. Set etabella.drop_case_roles = yes only with the owner''s approval of this exact operation',
        (SELECT count(*) FROM public."CaseRole");
    END IF;
  END IF;
END $$;

-- ---- from sp-audit/sp/public/et_rolelist.sql
CREATE OR REPLACE FUNCTION public.et_rolelist(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;isAdmin boolean;
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
/*
 select * from et_rolelist('{"nMasterid":29}','r1');FETCH All in "r1";
 
 
*/
	
OPEN ref1 FOR 
select "nRoleid","cRole","cRStatus" 
From "RoleMaster" --where case when isAdmin = false then "nRoleid" != 2 else true end
;
RETURN NEXT ref1;
	 
END;
$function$;

-- ---- from sp-audit/sp/public/et_pm_rolepermission.sql
CREATE OR REPLACE FUNCTION public.et_pm_rolepermission(parameter json, ref1 refcursor, ref2 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; isAdmin boolean = false;
nRoleid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
/*
 select * from et_pm_rolepermission('{""nMasterid"":2,""pageNumber"":1,""nCaseid"":22}','r1','r2');FETCH All in ""r1"";FETCH All in ""r2""

select * from ""UserMaster"" where ""cFname"" like 'Solanki%'

select * from ""RolePermission""

*/
-- select * from ""TeamRelation""
-- select * from ""UserMaster"" where ""cEmail"" = 'patel@gmail.com'
 select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
 if(isAdmin = false) then
	select "nRoleid" into nRoleid from "TeamRelation" where "nUserid" = nMasterid;
 end if;

OPEN ref1 FOR 

select nRoleid, r."nRoleid",r."cRole", case when count(tr."nUserid") > 0 then 'A' else 'I' end "cStatus",max(tr."dModifyDt") as "dLastmodified"
From "RoleMaster" r
left join "RolePermission" rp on rp."nCaseid" = nCaseid and rp."nRoleid" = r."nRoleid"
left join "TeamRelation" tr on tr."nCaseid" = nCaseid and tr."nRoleid" = r."nRoleid" and tr."cStatus" = 'A'
left join "UserMaster" um on um."nUserid" = tr."nUserid" and um."cStatus" = 'A'
 where case when isAdmin = false and nRoleid IS NOT NULL then nRoleid != r."nRoleid" else true end 
group by r."nRoleid",r."cRole",r."cRStatus"
order by r."nRoleid"
;

RETURN NEXT ref1;

	 -- select * from ""UserMaster""
	
OPEN ref2 FOR 
select tr."nRoleid",um."nUserid",um."cFname",um."cLname",um."cProfile",tr."cStatus"
from "TeamRelation" tr 
join "UserMaster" um on um."nUserid" = tr."nUserid" 
where tr."nCaseid" = nCaseid;

RETURN NEXT ref2;
	 
	 
END;
$function$;

-- ---- from sp-audit/sp/public/et_pm_reset_permission.sql
CREATE OR REPLACE FUNCTION public.et_pm_reset_permission(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;

/*
select * from public.et_pm_reset_permission ('{"nCaseid":"e34e9201-d2bd-47b6-bdef-bde17892ad76","nRoleid":"8632ee5c-e854-411c-b83d-c21656ad39ac","nUserid":null,"nMasterid":"ba561c55-81f5-4180-8934-2ce6dcaa096c"}','r1');fetch all in "r1";
 
insert into "PermissionDefault"("nPMid")
select * From "PermissionModule" order by 1
select * From "RolePermission"
select * From "UserPermission"
select * from   "PermissionDefault" ;
-- update "PermissionDefault" set "bStatus" = false where "nPMid" in (15,8)
create table "PermissionDefault"(
	"nPMid" int,
	"bStatus" boolean default true
);
*/
-- select * from "UserPermission"
if(nRoleid IS NOT NULL) then

	-- DELETE FROM "RolePermission" r
	-- USING "PermissionDefault" pd WHERE r."nCaseid" = nCaseid
	--   AND r."nRoleid" = nRoleid AND pd."nRoleid" = r."nRoleid" AND pd."bStatus" = false AND r."nPMid" <> pd."nPMid";
	  
	-- DELETE FROM "UserPermission" up
	-- USING "TeamRelation" tr
	-- LEFT JOIN "PermissionDefault" pd ON pd."nPMid" = up."nPMid" AND pd."nRoleid" = nRoleid AND pd."bStatus" = false
	-- WHERE up."nCaseid" = nCaseid AND tr."nCaseid" = nCaseid AND tr."nRoleid" = nRoleid AND up."nUserid" = tr."nUserid" AND pd."nPMid" IS NULL;
  
	delete from "RolePermission" r where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" not in (select "nPMid" from "PermissionDefault" pd where "bStatus" = false and r."nRoleid" = pd."nRoleid") ;	
	
	delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" not in (select "nPMid" from "PermissionDefault" where "bStatus" = false and "nRoleid" =nRoleid) and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid) ;	
	
			insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
			select nCaseid,"nPMid",nRoleid,now() from "PermissionDefault" where "bStatus" = false and "nRoleid" = nRoleid and 
			"nPMid" not in (select "nPMid" from "RolePermission" r where r."nCaseid" = nCaseid and r."nRoleid" = nRoleid) ;	
	
		
		
		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,pd."nPMid",tr."nUserid",now() 
		from "TeamRelation" tr 
		join "PermissionDefault" pd on pd."nRoleid" = tr."nRoleid"
		where  pd."bStatus" = false and  tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid;		
else
		
	delete from "UserPermission" where "nCaseid" = nCaseid and "nUserid" = nUserid ;
		
	insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,pd."nPMid",tr."nUserid",now() 
		from "TeamRelation" tr 
		join "PermissionDefault" pd on pd."nRoleid" = tr."nRoleid"
		where  tr."nUserid" = nUserid and pd."bStatus" = false and  tr."nCaseid" = nCaseid ;		
end if;

OPEN ref1 FOR 

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;
	 
END;
$function$;

DROP FUNCTION IF EXISTS public.et_case_seed_default_roles(uuid);
DROP FUNCTION IF EXISTS public.et_case_rolebuilder(json, refcursor);
DROP FUNCTION IF EXISTS public.et_role_denials(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_role_base(uuid);
DROP FUNCTION IF EXISTS public.et_role_valid_for_case(uuid, uuid);
DROP TABLE IF EXISTS public."CaseRole";
COMMIT;
