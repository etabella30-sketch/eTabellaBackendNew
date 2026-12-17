-- 2026-12-08b_override_survives_role_writes.up.sql
--
-- Why
-- ---
-- Individual permission changes (plan 2026-12-08 "Individual Permission Changes and Team Default Role", Task 2,
-- "Migration B"). Migration A (2026-12-08_user_permission_override) records a person's Allow / Deny per permission and
-- lays it on top of "UserPermission". The role-level writers knew nothing about it: a role toggle of the same switch, a
-- role "Reset to default" and the global "Apply to all cases" wiped an individual change out of "UserPermission"
-- (finding F2; et_user_override_drift reported it), and the role reset duplicated rows (finding F3, decision D6).
-- This script makes the six writers re-apply, or clear, the individual changes.
--
-- What (six functions replaced; names, parameters and answers as before; the previous body copied, only this added)
-- ----
--   et_pm_update_modules(json, refcursor)      previous body: 2026-12-04b_role_team_independent.up.sql
--     Role branch (nRoleid given): after its writes, et_user_overrides_apply(case, holders of the role).
--     Per-user branch (no nRoleid): no bare "UserPermission" write any more. It records an individual change through
--     et_pm_user_override_set: 'role' when bValue is the value the person's role(s) give, else 'allow' / 'deny'.
--     No nUserid (with no nRoleid), no nCaseid or no bValue: { msg -1, value 'Invalid request' }, nothing written.
--     The setter's refusals come back as { msg -1, value }: 'Invalid request' (also: no nMasterid, an unknown nPMid),
--     'User not in case', 'Not allowed' (the person is a super admin). Success stays { msg 1, value 'Updated' }.
--   et_pm_reset_permission(json, refcursor)    previous body: 2026-12-04d_global_roles.up.sql
--     Role branch: (D6) a holder gets only the template denials they do not hold yet, each once: no duplicate rows;
--     then et_user_overrides_apply(case, holders of the role).
--     Per-user branch ("Reset to role"): et_user_overrides_clear(case, person, 'reset-all', nMasterid) before the
--     reseed; the reseed writes each denial once (a person with two roles got the shared denials twice). It now holds
--     the global key shared and answers { msg -1, value 'Roles are being updated, try again' } when a global role
--     change holds it for more than about 2 s (as the role branch does).
--   et_global_role_apply(json, refcursor)      previous body: 2026-12-04d_global_roles.up.sql
--     After the rows of the change set are written: et_user_overrides_apply(case, aUsers) for each case of it.
--     "GlobalRoleLog" (jRemoved / jAdded = the rows the role-level write removed / added) and the preview counts stay
--     the role-level figures: a row the log lists as added may be removed again by a person's Allow, and the other
--     way round for a Deny.
--   et_global_userrole_set(json, refcursor)    previous body: 2026-12-04e_user_roles_list.up.sql
--     Before the role is changed: et_user_overrides_clear(case, person, 'cleared-role-change', nMasterid).
--   et_user_team_management(json, refcursor)   previous body: 2026-12-06e_case_admin_target_team.up.sql
--     Role changed: clear with 'cleared-role-change'. Removed from the case (no team): clear with 'cleared-removed'.
--     A person NEW to the case: a change left active from an earlier membership is cleared with 'cleared-removed'.
--     A team move that keeps the role: individual changes are kept.
--   et_admin_case_teamsetup(json, refcursor)   previous body: 2026-12-06e_case_admin_target_team.up.sql
--     Members left out of jUsers (removed): clear with 'cleared-removed'. New members: as above.
--   A refused call (Case Admin rule, Invalid role, Same role, ...) clears nothing.
--
-- Locks
-- -----
-- The order of et_pm_user_override_set (Migration A): the global roles key (shared; the global apply: exclusive), the
-- case's et_case_rolebuilder key, then hashtextextended('et_user_perm:' || case, 0). Every writer here takes the
-- et_user_perm key BEFORE its first row write of the case (not only inside et_user_overrides_apply at the end), so a
-- role-level write and a change for a person run one after the other and cannot wait on each other's rows:
--   et_pm_update_modules / et_pm_reset_permission, role branch: after et_case_seed_default_roles (global shared, case key);
--   their per-user branches: the three keys in order; et_global_userrole_set: after its two keys, before it holds the
--   person's rows; et_global_role_apply: every case of the change set, under the exclusive global key;
--   et_admin_case_teamsetup: first thing after its refusal; et_user_team_management: in et_user_overrides_clear, before
--   the rows it removes or rewrites (a team move that keeps the role takes no key, as before).
--
-- Rows
-- ----
-- This script itself deletes and changes NO row: CREATE OR REPLACE FUNCTION only (test U01 / S20c).
-- When they are CALLED, the functions write what they wrote before, plus: "UserPermission" rows of the holders named
-- (through et_user_overrides_apply: a denial row removed for an Allow, added for a Deny), and "UserPermissionOverride" /
-- "UserPermissionOverrideLog" (through et_user_overrides_clear: rows marked inactive, never removed; one log row per
-- person). The role reset no longer writes a "UserPermission" row the holder already holds.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: after 2026-12-08_user_permission_override (its tables and functions must exist; the script
--     refuses otherwise). Roll back in reverse: Migration C of this plan first, then this, then Migration A.
--   * Drift guard: see below. It runs before anything is replaced; a refusal leaves the database as it was.
--   * Test: 2026-12-08b_override_survives_role_writes.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-08b_override_survives_role_writes.down.sql (restores the six previous bodies; drops nothing).
--
-- Drift guard
-- -----------
-- The live body of each function is hashed as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and the script runs
-- only when each is its previous body (first run) or this script's own (a second run changes nothing):
--   function                                    previous body                      this script's own
--   et_pm_update_modules(json, refcursor)       ed9935ac3879be9443d47089d26f9420   4a8be982853c0078b29959da3be8cdc1
--   et_pm_reset_permission(json, refcursor)     d915bc8b37ba4f210601fabdcd4f36d4   07ee724dcf4bee710cbc6356f0a8e1bd
--   et_global_role_apply(json, refcursor)       ab39f0afe00acd65587c9421f06936a1   4fe1427ed24ec6a88646fa3e8d6c6afa
--   et_global_userrole_set(json, refcursor)     020eb9e091dba956fb4d19204ea67e5e   632efb211492c92e0137082d7db3f037
--   et_user_team_management(json, refcursor)    45ed24f79a28c82b703889591b8f5f60   1e5a78653fbe31eae6f6c3b96b80c077
--   et_admin_case_teamsetup(json, refcursor)    22b65cda2c742c1b5eab416a546fc060   b6e864b186882f3a808d41a9a4d92b0c
-- Anything else (a hand edit, a later migration's version, a missing function) stops with "Drift". The hashes were
-- computed from the files' text and checked after loading.
-- Read-only check before applying (state must be 'previous' for all six; 'already' = this script ran before):
--   SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own THEN 'already'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('public.et_pm_update_modules(json, refcursor)', 'ed9935ac3879be9443d47089d26f9420', '4a8be982853c0078b29959da3be8cdc1'),
--                  ('public.et_pm_reset_permission(json, refcursor)', 'd915bc8b37ba4f210601fabdcd4f36d4', '07ee724dcf4bee710cbc6356f0a8e1bd'),
--                  ('public.et_global_role_apply(json, refcursor)', 'ab39f0afe00acd65587c9421f06936a1', '4fe1427ed24ec6a88646fa3e8d6c6afa'),
--                  ('public.et_global_userrole_set(json, refcursor)', '020eb9e091dba956fb4d19204ea67e5e', '632efb211492c92e0137082d7db3f037'),
--                  ('public.et_user_team_management(json, refcursor)', '45ed24f79a28c82b703889591b8f5f60', '1e5a78653fbe31eae6f6c3b96b80c077'),
--                  ('public.et_admin_case_teamsetup(json, refcursor)', '22b65cda2c742c1b5eab416a546fc060', 'b6e864b186882f3a808d41a9a4d92b0c')) f(sig, prev, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
--   SELECT * FROM public.et_user_override_drift(NULL);   -- individual changes a role-level write wiped before this script
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-08b_override_survives_role_writes.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the override survives role writes migration';
  END IF;
  IF to_regclass('public."UserPermissionOverride"') IS NULL OR to_regclass('public."UserPermissionOverrideLog"') IS NULL
     OR to_regprocedure('public.et_user_overrides_apply(uuid, uuid[])') IS NULL
     OR to_regprocedure('public.et_user_overrides_clear(uuid, uuid[], text, uuid)') IS NULL
     OR to_regprocedure('public.et_user_role_denied(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_pm_user_override_set(json, refcursor)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-08_user_permission_override first; nothing was changed';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE f record; live text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_pm_update_modules(json, refcursor)',    'ed9935ac3879be9443d47089d26f9420', '4a8be982853c0078b29959da3be8cdc1'),
      ('public.et_pm_reset_permission(json, refcursor)',  'd915bc8b37ba4f210601fabdcd4f36d4', '07ee724dcf4bee710cbc6356f0a8e1bd'),
      ('public.et_global_role_apply(json, refcursor)',    'ab39f0afe00acd65587c9421f06936a1', '4fe1427ed24ec6a88646fa3e8d6c6afa'),
      ('public.et_global_userrole_set(json, refcursor)',  '020eb9e091dba956fb4d19204ea67e5e', '632efb211492c92e0137082d7db3f037'),
      ('public.et_user_team_management(json, refcursor)', '45ed24f79a28c82b703889591b8f5f60', '1e5a78653fbe31eae6f6c3b96b80c077'),
      ('public.et_admin_case_teamsetup(json, refcursor)', '22b65cda2c742c1b5eab416a546fc060', 'b6e864b186882f3a808d41a9a4d92b0c')) v(sig, prev, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS NULL THEN
      RAISE EXCEPTION 'Drift: % does not exist (it must have its previous body or this script''s own, see the header); nothing was changed', f.sig;
    END IF;
    IF live <> f.own AND live <> f.prev THEN
      RAISE EXCEPTION 'Drift: % has md5 % (it must be the previous body or this script''s own, see the header); nothing was changed', f.sig, live;
    END IF;
  END LOOP;
END $$;

-- Replaced (previous body: 2026-12-04b_role_team_independent.up.sql): role branch: this migration's per-case key, and
-- et_user_overrides_apply for the holders last; per-user branch: an individual change through et_pm_user_override_set.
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

-- Replaced (previous body: 2026-12-04d_global_roles.up.sql): role branch: this migration's per-case key, no duplicate
-- rows (D6), et_user_overrides_apply for the holders last; per-user branch: the keys, et_user_overrides_clear
-- ('reset-all') before the reseed, each denial once.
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

-- Replaced (previous body: 2026-12-04d_global_roles.up.sql): this migration's per-case keys before the write, and
-- et_user_overrides_apply for the holders of each case after it.
CREATE OR REPLACE FUNCTION public.et_global_role_apply(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true; v_plan jsonb;
  v_version bigint; v_cases int; v_people int; v_disabled int;
  o_msg int := -1; o_value text; o_version bigint;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    -- The preview's values, given back (a JSON number, or a string holding one: node-pg hands a bigint over as text).
    v_version := NULLIF(parameter->>'nVersion', '')::bigint;
    v_cases := NULLIF(parameter->>'nCases', '')::int;
    v_people := NULLIF(parameter->>'nPeople', '')::int;
    v_disabled := NULLIF(parameter->>'nPeopleDisabled', '')::int;
  EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN v_ok := false;
  END;

  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_role IS NULL OR v_version IS NULL OR v_cases IS NULL OR v_people IS NULL OR v_disabled IS NULL THEN
    o_value := 'Invalid request';
  -- One global change at a time, and no case seed or case role change meanwhile (they hold this key shared; B's
  -- role-level writes seed first, so they wait as well); gives up after about 2 s.
  ELSIF NOT public.et_global_roles_lock(true) THEN
    o_value := 'Roles are being updated, try again';
  ELSIF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                     WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                       AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
    o_value := 'Role not found';
  ELSE
    -- The change set, recomputed under the exclusive key (nothing that holds the key can change it before the commit),
    -- must still be what the screen showed.
    v_plan := public.et_global_role_plan(v_role);
    o_version := (v_plan->>'nVersion')::bigint;
    IF o_version IS DISTINCT FROM v_version OR (v_plan->>'nCases')::int IS DISTINCT FROM v_cases
       OR (v_plan->>'nPeople')::int IS DISTINCT FROM v_people OR (v_plan->>'nPeopleDisabled')::int IS DISTINCT FROM v_disabled THEN
      o_value := 'Changed since preview';
    ELSE
      -- 1. Every case it changes is marked seeded first, so no write below can leave a case "unseeded".
      INSERT INTO public."CaseRoleSeed" ("nCaseid")
        SELECT (e->>'nCaseid')::uuid FROM jsonb_array_elements(v_plan->'jCases') e
        ON CONFLICT ("nCaseid") DO NOTHING;
      -- 2026-12-08b individual changes: this migration's per-case key of every case in the change set, in case
      -- order, before any row is written (the global key is held exclusively: no setter of an individual change
      -- and no other role-level writer runs meanwhile).
      PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || k.cid, 0))
         FROM (SELECT e->>'nCaseid' AS cid FROM jsonb_array_elements(v_plan->'jCases') e ORDER BY 1) k;
      -- 2. One statement over the change set: the role's rows in each case become exactly its template; its holders
      --    there (those in aUsers) follow module by module, as B's et_pm_update_modules does for a role toggle; the log
      --    row records, per case, what was changed and every UserPermission row removed and added (undo trail).
      WITH pc AS (SELECT x."nCaseid" AS cid, x."aDeny" AS deny, x."aAllow" AS allow, x."jRemoved" AS removed, x."jAdded" AS added
                    FROM jsonb_to_recordset(v_plan->'jCases') AS x("nCaseid" uuid, "aDeny" int[], "aAllow" int[], "jRemoved" jsonb, "jAdded" jsonb)),
           drp AS (DELETE FROM public."RolePermission" rp USING pc
                    WHERE rp."nCaseid" = pc.cid AND rp."nRoleid" = v_role AND rp."nPMid" = ANY (pc.allow)),
           irp AS (INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
                   SELECT d, 'R', pc.cid, v_role, now() FROM pc CROSS JOIN LATERAL unnest(pc.deny) d),
           rmv AS (SELECT DISTINCT pc.cid, r."nUserid" AS uid, r."nPMid" AS pm
                     FROM pc CROSS JOIN LATERAL jsonb_to_recordset(pc.removed) AS r("nUserid" uuid, "nPMid" int)),
           dup AS (DELETE FROM public."UserPermission" up USING rmv
                    WHERE up."nCaseid" = rmv.cid AND up."nUserid" = rmv.uid AND up."nPMid" = rmv.pm
                    RETURNING up."nCaseid" AS cid, up."nUserid" AS uid, up."nPMid" AS pm, to_jsonb(up) AS j),
           iup AS (INSERT INTO public."UserPermission" AS ins ("nCaseid", "nPMid", "nUserid", "dCreateDt")
                   SELECT DISTINCT pc.cid, a."nPMid", a."nUserid", now()
                     FROM pc CROSS JOIN LATERAL jsonb_to_recordset(pc.added) AS a("nUserid" uuid, "nPMid" int)
                    WHERE NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                       WHERE up."nCaseid" = pc.cid AND up."nUserid" = a."nUserid" AND up."nPMid" = a."nPMid")
                   RETURNING ins."nCaseid" AS cid, ins."nUserid" AS uid, ins."nPMid" AS pm, to_jsonb(ins) AS j),
           -- Each deleted / inserted row whole (every column), so an undo can put back exactly what was there.
           dg AS (SELECT dup.cid, jsonb_agg(dup.j ORDER BY dup.uid, dup.pm) AS j FROM dup GROUP BY dup.cid),
           ig AS (SELECT iup.cid, jsonb_agg(iup.j ORDER BY iup.uid, iup.pm) AS j FROM iup GROUP BY iup.cid)
      INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
        SELECT v_role, 'A', v_actor, jsonb_build_object(
                 'nCases', v_cases, 'nPeople', v_people, 'nPeopleDisabled', v_disabled, 'nSkipped', (v_plan->>'nSkipped')::int,
                 'jDenied', v_plan->'jDenied', 'nVersionBefore', v_version,
                 'jCases', COALESCE((SELECT jsonb_agg(jsonb_build_object(
                                              'nCaseid', e->'nCaseid', 'aDeny', e->'aDeny', 'aAllow', e->'aAllow',
                                              'aUsers', e->'aUsers', 'aSkipped', e->'aSkipped',
                                              'jRemoved', COALESCE(dg.j, '[]'::jsonb), 'jAdded', COALESCE(ig.j, '[]'::jsonb))
                                            ORDER BY e->>'nCaseid')
                                       FROM jsonb_array_elements(v_plan->'jCases') e
                                       LEFT JOIN dg ON dg.cid = (e->>'nCaseid')::uuid
                                       LEFT JOIN ig ON ig.cid = (e->>'nCaseid')::uuid), '[]'::jsonb))
      RETURNING "nLogid" INTO o_version;
      -- 3. (2026-12-08b individual changes) The holders followed the template above; in each case the active
      --    individual changes of those holders (aUsers) are laid on top again. The log row above and the preview
      --    counts stay the role-level figures.
      PERFORM public.et_user_overrides_apply((e->>'nCaseid')::uuid,
                COALESCE(ARRAY(SELECT jsonb_array_elements_text(e->'aUsers'))::uuid[], '{}'::uuid[]))
         FROM jsonb_array_elements(v_plan->'jCases') e;
      o_msg := 1;
      o_value := 'Applied';
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid",
                      (v_plan->>'nCases')::int AS "nCases", (v_plan->>'nPeople')::int AS "nPeople",
                      (v_plan->>'nPeopleDisabled')::int AS "nPeopleDisabled", (v_plan->>'nSkipped')::int AS "nSkipped",
                      o_version AS "nVersion", v_plan->'jDenied' AS "jDenied";
  RETURN ref;
END $fn$;

-- Replaced (previous body: 2026-12-04e_user_roles_list.up.sql): this migration's per-case key, and
-- et_user_overrides_clear ('cleared-role-change') before the role is changed.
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

-- Replaced (previous body: 2026-12-06e_case_admin_target_team.up.sql): et_user_overrides_clear on a role change
-- ('cleared-role-change'), on a removal and for a new member ('cleared-removed').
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
		nRoleid := (select "nRoleid" from "RoleMaster" where "nSrno" = 2);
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

-- Replaced (previous body: 2026-12-06e_case_admin_target_team.up.sql): this migration's per-case key, and
-- et_user_overrides_clear ('cleared-removed') for the members removed and for the new members.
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

COMMIT;
