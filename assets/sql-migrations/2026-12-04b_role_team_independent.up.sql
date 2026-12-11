-- 2026-12-04b_role_team_independent.up.sql
--
-- Why
-- ---
-- Owner, 2026-12-04 (spec docs/superpowers/specs/2026-12-04-roles-permissions-per-case-design.md, D4): a user's role
-- belongs to that user in one case and is independent of the team. Moving a user to another team in the case never
-- changes their role or their permissions, and a role in case A says nothing about case B. New members get the denials
-- of their role IN THE CASE (et_role_denials), so a custom role, or a default role whose permissions were changed for
-- the case, also applies to later joiners.
--
-- Needs 2026-12-04_case_roles.up.sql (CaseRole, et_role_valid_for_case, et_role_base, et_role_denials,
-- et_case_seed_default_roles) applied first; this script refuses to run without those functions.
--
-- What (all CREATE OR REPLACE FUNCTION, same names, parameter names and return types)
-- ----
--   et_admin_case_teamsetup     jUsers items are read as { u, t, r? }.
--       A user already in the case: only "nTeamid" changes; "nRoleid" and UserPermission are not touched, and r is
--       ignored. (Before: the role was swapped to Witness or Default User whenever the team type changed.)
--       A user new to the case: role = r when et_role_valid_for_case(r, case), else Witness on a team with cFlag 'W',
--       else Default User (so callers that send no r get what they got before); UserPermission from
--       et_role_denials(case, role) instead of PermissionDefault. The custom roles given as r are locked FOR SHARE
--       first, so a concurrent remove cannot leave a holder of a removed role.
--       A malformed r aborts the whole teamsetup call, as a malformed u or t always did.
--       Unchanged: removal of the users missing from jUsers (with their UserPermission rows of the case), the reply.
--   et_user_team_management     team branch:
--       nRoleid absent (or the zero uuid) = keep: a member keeps their role (each TeamRelation row its own); a new member
--       gets Default User. (Before: the role was set to NULL.)
--       nRoleid equal to the role on EVERY TeamRelation row of a member in the case = keep as well (fix round 1): coreapi
--       re-sends the member's current role on every team move, and that role may no longer be valid in the case (a
--       legacy role, an inactive or removed custom role). No lock, no check, no UserPermission write; the team moves.
--       Any other given nRoleid (a new member; a member holding another role, NULL included, or different roles on two
--       rows) is locked FOR SHARE (a custom role), then must pass et_role_valid_for_case, else the reply is
--       { msg -1, value 'Invalid role' } and nothing is written.
--       The role changes: the user's UserPermission rows of the case are replaced by et_role_denials(case, new role).
--       (Before: by the PermissionDefault rows of the new role, so a custom role gave no denial at all.) The role does
--       not change: UserPermission is not touched. (Before: re-seeded when the user had no row.) A new member is seeded
--       from et_role_denials when they hold no UserPermission row of the case (the legacy guard).
--       Unchanged: the NULL-team branch (remove the user from the case) and the reply { msg 1, value 'Success' }.
--   et_pm_get_case_permission   member: { msg 1, nRoleid, nBaseRoleid } (nBaseRoleid: the default role a custom role is
--       based on, else NULL); non-member: { msg -1 } as before.
--   et_admin_case_assignedusers rows { t, u, r } gain b: the default role a custom role is based on, else NULL.
--   et_admin_insertupdate_case  a new case's RolePermission is seeded for the five default roles only
--       (nSrno IS NOT NULL), never for another RoleMaster row that has PermissionDefault rows. Nothing else changes.
--   et_pm_role_modules, et_pm_update_modules  a given nRoleid that is not valid in the case (a custom role of another
--       case, a removed or an unknown role) is refused with one row { msg -1, value 'Role not found' } and nothing is
--       written. Everything else is unchanged: et_pm_role_modules without nRoleid lists every module as allowed, and
--       the user branch of et_pm_update_modules is the same.
--       et_pm_update_modules role branch, for a valid role (fix round 1): et_case_seed_default_roles(case) (migration A)
--       runs before any write, so the first edit of a role in a never-seeded case seeds ALL five default roles from
--       PermissionDefault first, instead of leaving the case "seeded" for the edited role only.
--
-- Rows
-- ----
-- This script deletes and changes no row: it only replaces functions. At run time the functions write what they wrote
-- before, except: et_admin_case_teamsetup no longer changes the role of a user already in the case;
-- et_user_team_management replaces a user's UserPermission rows of the case only when their role changes, and writes
-- nothing for an invalid role; et_pm_update_modules writes nothing for a role that is not valid in the case, and for a
-- valid role in a case that holds no RolePermission row of a default role it first inserts the five default roles'
-- PermissionDefault denials (et_case_seed_default_roles, insert-only).
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Drift guard: see below. The guards run before anything is replaced; a refusal leaves the database as it was.
--   * Test: 2026-12-04b_role_team_independent.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-04b_role_team_independent.down.sql (restores the seven previous bodies; no row is touched).
--     Roll this migration back BEFORE 2026-12-04_case_roles: these bodies call its et_role_* functions (that rollback
--     refuses while they do).
--
-- Drift guard
-- -----------
-- Before replacing anything the script hashes the live body of each of the seven functions as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as 2026-11-14_private_issue_claim_multi.up.sql and
-- 2026-12-04c_permission_enforce.up.sql do), looked up by exact signature, and runs only when every one is either its
-- previous body or this script's own body below (a second run changes nothing). The previous body of each is its
-- sp-audit body (sp-audit/sp/public/<name>.sql): 2026-12-04_case_roles, which runs before this script, replaces none of
-- the seven.
--   function                                     previous (sp-audit)               this script's own
--   et_admin_case_teamsetup(json, refcursor)     cdeea9bfb5f6de435ae61c9a02088747  b0535075594745ab010d538a5f24b5a6
--   et_user_team_management(json, refcursor)     96d97be517593c4213a0eb96708de842  94200b626528f40ce5cf909b7a69a92a
--   et_pm_get_case_permission(json, refcursor)   9fc59f05f63f15ffebad69dbbb720b51  0cdcf5373567b60c125415a1a77b92a0
--   et_admin_case_assignedusers(json, refcursor) 784987190140ed5a445b92857f79f4c2  5415b5930b7a3ade04496738937ec893
--   et_admin_insertupdate_case(json, refcursor)  4d953de2a8f1c984a44dacf3c7a7046a  dfe3dbb34a59fef49b69fbbc46bade3f
--   et_pm_role_modules(json, refcursor)          f77e40c342f93299e231ad1851986dd1  f97c638e361d3ee5fe5f6eb9ba2b0e7d
--   et_pm_update_modules(json, refcursor)        eb04571fd1ad81ba6cbf52651ddd0a64  ed9935ac3879be9443d47089d26f9420
-- Anything else (a hand edit, a later migration's version) stops with "Drift", and a missing function stops too, so the
-- script never puts its body over a version it was not written for; once a later migration has replaced one of the
-- seven, running this script again is refused, because it would undo that migration. The hashes were computed from the
-- file text (the text between the $function$ quotes; every run of space, tab, CR, LF, VT or FF becomes one space;
-- leading / trailing spaces trimmed; md5 of the UTF-8 bytes) and checked against a scratch database after loading each
-- body.
-- Read-only check before applying (each row must show state = matches; missing = no such function, differs = another
-- body; the script refuses on either, except a differs row whose live hash is this script's own, above: already run):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live, v.prev,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.prev THEN 'matches'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('et_admin_case_teamsetup(json, refcursor)', 'cdeea9bfb5f6de435ae61c9a02088747'),
--                  ('et_user_team_management(json, refcursor)', '96d97be517593c4213a0eb96708de842'),
--                  ('et_pm_get_case_permission(json, refcursor)', '9fc59f05f63f15ffebad69dbbb720b51'),
--                  ('et_admin_case_assignedusers(json, refcursor)', '784987190140ed5a445b92857f79f4c2'),
--                  ('et_admin_insertupdate_case(json, refcursor)', '4d953de2a8f1c984a44dacf3c7a7046a'),
--                  ('et_pm_role_modules(json, refcursor)', 'f77e40c342f93299e231ad1851986dd1'),
--                  ('et_pm_update_modules(json, refcursor)', 'eb04571fd1ad81ba6cbf52651ddd0a64')) v(fn, prev)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04b_role_team_independent.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the role / team migration';
  END IF;
  IF to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL OR to_regprocedure('public.et_role_base(uuid)') IS NULL
     OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL OR to_regprocedure('public.et_case_seed_default_roles(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles.up.sql first: et_role_valid_for_case, et_role_base, et_role_denials or et_case_seed_default_roles is missing';
  END IF;
END $$;

-- Drift guard (see the header): every function this script replaces must be its sp-audit body or this script's own.
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.prev, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1, 'et_admin_case_teamsetup(json, refcursor)',     'cdeea9bfb5f6de435ae61c9a02088747', 'b0535075594745ab010d538a5f24b5a6'),
              (2, 'et_user_team_management(json, refcursor)',     '96d97be517593c4213a0eb96708de842', '94200b626528f40ce5cf909b7a69a92a'),
              (3, 'et_pm_get_case_permission(json, refcursor)',   '9fc59f05f63f15ffebad69dbbb720b51', '0cdcf5373567b60c125415a1a77b92a0'),
              (4, 'et_admin_case_assignedusers(json, refcursor)', '784987190140ed5a445b92857f79f4c2', '5415b5930b7a3ade04496738937ec893'),
              (5, 'et_admin_insertupdate_case(json, refcursor)',  '4d953de2a8f1c984a44dacf3c7a7046a', 'dfe3dbb34a59fef49b69fbbc46bade3f'),
              (6, 'et_pm_role_modules(json, refcursor)',          'f77e40c342f93299e231ad1851986dd1', 'f97c638e361d3ee5fe5f6eb9ba2b0e7d'),
              (7, 'et_pm_update_modules(json, refcursor)',        'eb04571fd1ad81ba6cbf52651ddd0a64', 'ed9935ac3879be9443d47089d26f9420')
            ) t(n, fn, prev, own)) v
   WHERE v.live IS NULL OR v.live NOT IN (v.prev, v.own);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the sp-audit body or this script''s own, see the header); nothing was changed', bad;
  END IF;
END $$;

-- Replaced (previous body: sp-audit/sp/public/et_admin_case_teamsetup.sql): a user already in the case only moves team (role, UserPermission and r untouched); a user
-- new to the case gets r when it is valid in the case, else Witness on a witness team, else Default User, and is
-- seeded from et_role_denials. Removal of users missing from jUsers is unchanged.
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

				-- 2026-12-04 case roles: a new member's role is r when it is valid in this case (a default role or an
				-- active custom role of the case), else Witness on a witness team, else Default User (as before when no r
				-- is sent); their denials are that role's denials IN THIS CASE (et_role_denials), not PermissionDefault.
				insert into "UserPermission" ("nPMid","nCaseid","nUserid")
				select d."nPMid",nCaseid,tm.u from jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				left join "TeamMaster" team on team."nTeamid" = tm.t
				cross join lateral public.et_role_denials(nCaseid,
					CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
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

-- Replaced (previous body: sp-audit/sp/public/et_user_team_management.sql): team branch: no nRoleid = keep (Default User for a new member); the role
-- every row of a member already holds = keep too; any other nRoleid must be
-- valid in the case, else Invalid role; UserPermission is replaced from et_role_denials only when the role changes;
-- a new member is seeded from et_role_denials. The NULL-team branch is unchanged.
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
		nRoleid := (select "nRoleid" from "RoleMaster" where "nSrno" = 2);
	end if;

	-- The role changes (a TeamRelation row of the user in this case holds another one): the user's UserPermission rows of
	-- the case are replaced by the new role's denials in this case (et_role_denials; before: the PermissionDefault rows
	-- of the new role, none at all for a custom role). No change: UserPermission is not touched.
	bRoleChanged := nRoleid IS NOT NULL
		and exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid and "nRoleid" IS DISTINCT FROM nRoleid);
	if(bRoleChanged) then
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
	
	delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;
	delete from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid;
	delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;

end if;

open ref for 
select 1 as msg,'Success' as value;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- Replaced (previous body: sp-audit/sp/public/et_pm_get_case_permission.sql): a member gets { msg 1, nRoleid, nBaseRoleid }; a non-member { msg -1 } as before.
CREATE OR REPLACE FUNCTION public.et_pm_get_case_permission(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid;
nCaseid uuid;
-- select * from et_individual_doc_info('{""nBundledetailid"":287419,""nUserid"":10}','r');fetch all in ""r""
-- select ""cFilesize"" from ""BundleDetail"" where 
BEGIN
nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;

    if exists (SELECT 1 FROM "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nMasterid) then 
		-- 2026-12-04 case roles: also the caller's role in this case and, for a custom role, the default role
		-- it is based on (nBaseRoleid; NULL for a default role). One row, also for a user with two rows here.
		open ref for select 1 msg, tr."nRoleid", NULLIF(public.et_role_base(tr."nRoleid"), tr."nRoleid") as "nBaseRoleid"
			from "TeamRelation" tr where tr."nCaseid" = nCaseid and tr."nUserid" = nMasterid
			order by tr."dModifyDt" desc nulls last, tr."nTRid" limit 1;
	else 
		open ref for select -1 msg;
	end if;
	
 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- Replaced (previous body: sp-audit/sp/public/et_admin_case_assignedusers.sql): rows { t, u, r } gain b (base default role of a custom role, else NULL).
CREATE OR REPLACE FUNCTION public.et_admin_case_assignedusers(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nUserid uuid;nCaseid uuid;

BEGIN

nUserid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
/*
select * from et_admin_case_assignedusers ('{"nCaseid":"22-uuid-format","nMasterid":"2-uuid-format"}','refcursor'); FETCH All in "refcursor";

*/

open ref for 
select "nTeamid" as t,"nUserid" as u,"nRoleid" as r,
	-- 2026-12-04 case roles: b = the default role a custom role is based on, else NULL
	NULLIF(public.et_role_base("nRoleid"), "nRoleid") as b
from "TeamRelation" 
where "nCaseid" = nCaseid;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- Replaced (previous body: sp-audit/sp/public/et_admin_insertupdate_case.sql): a new case is seeded for the five default roles only (nSrno IS NOT NULL).
CREATE OR REPLACE FUNCTION public.et_admin_insertupdate_case(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nUserid       uuid;
    nCaseid       uuid;
    cCasename     text;
    cDesc         text;
    permission    text;
    cCaseno       text;
    cClaimant     text;
    cRespondent   text;
    cTClaimant    text;
    cTRespondent  text;
    cIndexheader  text;
    nICid         uuid;
    -- Hearing schedule (2026-09-14): venue wall-clock start, IANA zone, length in days.
    dHearingDt        timestamp;
    cHearingTimezone  text;
    nHearingDays      integer;
BEGIN
    nUserid      := NULLIF(parameter ->> 'nMasterid','')::uuid;
    nCaseid      := NULLIF(parameter ->> 'nCaseid','')::uuid;
    cCasename    :=  parameter ->> 'cCasename';
    cDesc        :=  parameter ->> 'cDesc';
    permission   :=  parameter ->> 'permission';
    cCaseno      :=  parameter ->> 'cCaseno';
    cClaimant    :=  parameter ->> 'cClaimant';
    cRespondent  :=  parameter ->> 'cRespondent';
    cTClaimant   :=  parameter ->> 'cTClaimant';
    cTRespondent :=  parameter ->> 'cTRespondent';
    cIndexheader :=  parameter ->> 'cIndexheader';
    dHearingDt       := NULLIF(parameter ->> 'dHearingDt','')::timestamp;
    cHearingTimezone := NULLIF(parameter ->> 'cHearingTimezone','');
    nHearingDays     := NULLIF(parameter ->> 'nHearingDays','')::integer;

    IF permission = 'N' THEN
        IF NOT EXISTS (
            SELECT *
              FROM "UserMaster"
             WHERE "nUserid" = nUserid
               AND "isAdmin" = true
        ) THEN
            OPEN ref FOR
                SELECT -1 as msg, 'Admin rights required' as value;
        ELSE
            IF NOT EXISTS (
                SELECT 1
                  FROM "CaseMaster"
                 WHERE upper("cCasename") = upper(cCasename)
                    OR upper("cCaseno")   = upper(cCaseno)
            ) THEN
                INSERT INTO "CaseMaster"(
                    "cCasename","dCreateDt","nCreateId","cDesc","cCaseno",
                    "cClaimant","cRespondent","cTClaimant","cTRespondent","cIndexheader",
                    "cTranscriptMode",
                    "dHearingDt","cHearingTimezone","nHearingDays"
                )
                VALUES(
                    cCasename, now(), nUserid, cDesc, cCaseno,
                    cClaimant, cRespondent, cTClaimant, cTRespondent, cIndexheader,
                    'HTML',
                    dHearingDt, cHearingTimezone, nHearingDays
                )
                RETURNING "nCaseid" INTO nCaseid;

                INSERT INTO "TeamMaster"(
                    "cTeamname","dCreateDt","nCreateId","nCaseid","cFlag","cClr"
                )
                SELECT
                    "cCodename", now(), nUserid, nCaseid,
                    COALESCE(("jOther"->>'flag')::text, ''),
                    ("jOther"->>'cClr')::text
                  FROM "Codemaster"
                 WHERE "nCategoryid" = 11
              ORDER BY "nSerialno";

                INSERT INTO "SectionMaster"(
                    "cFolder","cIcon","nCaseid","nUserid","cFoldertype","cMsg"
                )
                SELECT
                    "cCodename", "jOther"->>'icon', nCaseid, NULL,
                    "jOther"->>'cFlag', ("jOther"->>'cMsg')::text
                  FROM "Codemaster"
                 WHERE "nCategoryid" = 13
                   AND ("jOther"->>'cFlag')::text IN ('MB','TS')
              ORDER BY "nSerialno";

                INSERT INTO "IssueCategory"(
                    "nCaseid","cCategory","nUserid","dCreateDt","cICtype"
                )
                VALUES(
                    nCaseid, 'Unassigned',
                    null,
                    now(), 'U'
                )
                RETURNING "nICid" INTO nICid;

                INSERT INTO "RIssueMaster"(
                    "cIName","cColor","nICid","nUserid","dCreatedt","nCaseid"
                )
                VALUES(
                    'Unassigned', 'FFA94D',
                    nICid,
                    null,
                    now(), nCaseid
                );

                -- 2026-12-04 case roles: the five default roles only (nSrno set). A custom role, or any other
                -- RoleMaster row that has PermissionDefault rows, is never seeded into a new case.
                insert into "RolePermission" ("nPMid","cType","nCaseid","nRoleid","dModifydt")
                select "nPMid",'R',nCaseid,r."nRoleid",now() from "RoleMaster" r
                join "PermissionDefault" pd on pd."nRoleid" = r."nRoleid" where "bStatus" = false and r."nSrno" IS NOT NULL ;

                OPEN ref FOR
                    SELECT 1 as msg, 'Case Created' as value, "nCaseid"
                      FROM "CaseMaster"
                     WHERE "nCaseid" = nCaseid;

                INSERT INTO public."LogCaseMaster"(
                    "nLCatid","nCaseid","cCasename","cCaseno","nMasterid"
                )
                SELECT
                    7, "nCaseid", "cCasename", "cCaseno", nUserid
                  FROM "CaseMaster"
                 WHERE "nCaseid" = nCaseid;
            ELSE
                OPEN ref FOR
                    SELECT -1 as msg, 'Case already exists' as value;
            END IF;
        END IF;
    END IF;

    IF permission = 'E' THEN
        IF EXISTS (
            SELECT 1
              FROM "TeamRelation" t
             WHERE t."nCaseid" = nCaseid
               AND t."nUserid" = nUserid
               AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
            UNION
            SELECT 1
              FROM "UserMaster"
             WHERE "nUserid" = nUserid
               AND "isAdmin" = true
        ) THEN
            IF NOT EXISTS (
                SELECT 1
                  FROM "CaseMaster"
                 WHERE (
                       upper("cCasename") = upper(cCasename)
                    OR upper("cCaseno")   = upper(cCaseno)
                   )
                   AND "nCaseid" <> nCaseid
            ) THEN
                UPDATE "CaseMaster"
                   SET "cCasename"  = cCasename,
                       "cCaseno"    = cCaseno,
                       "cDesc"      = cDesc,
                       "cClaimant"  = cClaimant,
                       "cRespondent"= cRespondent,
                       "cTClaimant" = cTClaimant,
                       "cTRespondent"= cTRespondent,
                       "cIndexheader"= cIndexheader,
                       -- Key-presence guarded: a client that does not send the hearing keys
                       -- (the legacy admin app) leaves the stored schedule untouched; the
                       -- new admin always sends them, with '' / null to clear.
                       "dHearingDt"       = CASE WHEN (parameter::jsonb) ? 'dHearingDt'       THEN dHearingDt       ELSE "dHearingDt"       END,
                       "cHearingTimezone" = CASE WHEN (parameter::jsonb) ? 'cHearingTimezone' THEN cHearingTimezone ELSE "cHearingTimezone" END,
                       "nHearingDays"     = CASE WHEN (parameter::jsonb) ? 'nHearingDays'     THEN nHearingDays     ELSE "nHearingDays"     END,
                       "dUpdateDt"  = now(),
                       "nUpdateId"  = nUserid
                 WHERE "nCaseid"   = nCaseid;

                OPEN ref FOR
                    SELECT 1 as msg, 'Case updated' as value, "nCaseid"
                      FROM "CaseMaster"
                     WHERE "nCaseid" = nCaseid;
            ELSE
                OPEN ref FOR
                    SELECT -1 as msg, 'Case already exists' as value;
            END IF;

            INSERT INTO public."LogCaseMaster"(
                "nLCatid","nCaseid","cCasename","cCaseno","nMasterid"
            )
            SELECT
                8, "nCaseid", "cCasename", "cCaseno", nUserid
              FROM "CaseMaster"
             WHERE "nCaseid" = nCaseid;
        ELSE
            OPEN ref FOR
                SELECT -1 as msg, 'Admin rights required' as value;
        END IF;
    END IF;

    RETURN ref;
END;
$function$;

-- Replaced (previous body: sp-audit/sp/public/et_pm_role_modules.sql): a given nRoleid that is not valid in the case: { msg -1, value Role not found }.
CREATE OR REPLACE FUNCTION public.et_pm_role_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
/*
 select * from et_pm_role_modules('{""nMasterid"":2,""nRoleid"":2,""cStatus"":""A"",""nCaseid"":22}','r1');FETCH All in ""r1""

select * From ""PermissionModule""
*/

	
-- 2026-12-04 case roles: a role that is not valid in this case (a custom role of another case, a removed or an
-- unknown role) is refused and nothing is listed. With no nRoleid the list is as before.
if(nRoleid IS NOT NULL and not public.et_role_valid_for_case(nRoleid, nCaseid)) then
	OPEN ref1 FOR
	select -1 as msg,'Role not found' as value;
	RETURN NEXT ref1;
	RETURN;
end if;

OPEN ref1 FOR 

select p."nPMid",p."cModule",case when count(rp."nRPid")>0 then false else true end as "bValue"
from "PermissionModule" p
left join "RolePermission" rp on rp."nCaseid" = nCaseid and rp."nRoleid" = nRoleid and rp."nPMid" = p."nPMid"
group by p."nPMid",p."cModule";

RETURN NEXT ref1;

	 
END;
$function$;

-- Replaced (previous body: sp-audit/sp/public/et_pm_update_modules.sql): role branch: an nRoleid that is not valid in the case: { msg -1, value Role not found },
-- nothing written; a valid one first seeds a never-seeded case for all default roles. The user branch is unchanged.
CREATE OR REPLACE FUNCTION public.et_pm_update_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid; bValue boolean; nPMid int;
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

else

	if(bValue) then
		delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" = nUserid;
	else
		if not exists(select * from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" = nUserid) then
			insert into "UserPermission"("nCaseid","nPMid","nUserid","dCreateDt")
			values(nCaseid,nPMid,nUserid,now());
		end if;
	end if;
end if;

OPEN ref1 FOR 

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;
	 
END;
$function$;
COMMIT;
