-- 2026-12-04d_global_roles.down.sql
--
-- Rollback of 2026-12-04d_global_roles.up.sql. Roll back the matching coreapi and front end first (the admin Roles page
-- calls the et_global_* functions this script drops).
--
-- !!! WARNING: DESTRUCTIVE. This script DROPS TABLE public."GlobalRole", public."CaseRoleSeed" and public."GlobalRoleLog".
-- !!! Once a global custom role exists, "GlobalRole" holds the only record of which RoleMaster rows are global roles and
-- !!! which default role each is based on; "GlobalRoleLog" holds the only record of who changed a global role, a template
-- !!! or applied one to all cases; "CaseRoleSeed" marks which cases are seeded. Dropping them destroys those records and
-- !!! they cannot be rebuilt from the other tables. Do NOT run it without the owner's separate, explicit approval of this
-- !!! exact operation (Golden Rule 1). When any of the three tables holds a row the script refuses to run unless the
-- !!! session setting etabella.drop_global_roles is 'yes'.
-- !!! In practice a rollback ALWAYS needs that setting, i.e. the owner's approval of a destructive drop: CaseRoleSeed gets
-- !!! a row from every case seed (every new case, and the first role-level change a Case Admin makes in an old case),
-- !!! every template change (it marks every case), every global role create and every apply. So the tables hold rows
-- !!! as soon as the migration has been in use for any time at all. Plan the rollback as a destructive operation from
-- !!! the start; the empty-table path exists for a rollback straight after a failed release.
--
-- What it does
--   1. Restores the nine functions the up script replaced to the bodies 2026-12-04_case_roles.up.sql (A) and
--      2026-12-04b_role_team_independent.up.sql (B) wrote, copied verbatim (LF line ends, as committed) from those files:
--      A: et_role_valid_for_case, et_role_base, et_role_denials, et_case_seed_default_roles, et_case_rolebuilder,
--         et_rolelist, et_pm_rolepermission, et_pm_reset_permission; B: et_admin_insertupdate_case.
--   2. Drops the twelve functions the up script created: et_global_role_apply, et_global_role_apply_preview,
--      et_global_role_template, et_global_rolebuilder, et_global_rolelist, et_global_role_plan, et_global_role_changes,
--      et_seeded_cases, et_global_roles_lock, et_global_denied_arg, et_role_template, et_case_seeded.
--   3. Drops tables public."GlobalRoleLog", public."CaseRoleSeed" and public."GlobalRole".
-- What it does NOT do
--   * It deletes and changes no row of RoleMaster, PermissionDefault, RolePermission, UserPermission or TeamRelation.
--     The RoleMaster rows of global custom roles (nSrno NULL) stay, with their PermissionDefault (template) rows, their
--     RolePermission rows in every case and any TeamRelation row that holds them.
--   * Consequences, to decide on before rolling back (changing those rows is a data change that needs its own approval):
--       - A's functions see a global custom role as neither a default nor a case role: it is no longer listed
--         (et_rolelist, et_pm_rolepermission), no longer valid in any case (assigning it is refused), and a person who
--         holds one keeps their current UserPermission rows until their role is changed.
--       - A case whose only seeded rows were removed (all default roles allowed everything there), and that was marked
--         seeded only in "CaseRoleSeed", reads the default templates again (A's rule: a RolePermission row of a default
--         role). Rows of the case are not changed.
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session
-- setting etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each of the twenty-one functions is hashed as
--      md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), by exact signature, and the script runs only when every one
--      is the body the up script wrote (the "this script's own" column of its header). Any other body (a later
--      migration's version, a hand edit) or a missing function stops with "Drift" and nothing is changed, so the
--      rollback never puts A's or B's body over a version it did not write. A database holding the first version of the
--      up script (commit e9f18414, before fix round 1, never released) is refused here too: roll it back with that
--      commit's own .down.sql.
--   2. Release order: roll back anything built on this migration first. Exactly what is checked: the script refuses while
--      the body text (pg_proc.prosrc) of any function other than this migration's twenty-one, in any schema except pg_*
--      and information_schema, contains one of the twelve new function names as a whole word, or "GlobalRole",
--      "CaseRoleSeed" or "GlobalRoleLog" with their double quotes, in any letter case (PostgreSQL folds an unquoted
--      PUBLIC.ET_GLOBAL_ROLE_CHANGES to et_global_role_changes). Dropping those functions or tables would break such a
--      function. Not checked here: a name built at run time (dynamic SQL), and callers outside the database (coreapi,
--      see the first line). Views and foreign keys that use these objects are PostgreSQL dependencies: the DROPs below
--      have no CASCADE, so they fail and nothing is changed. A false positive (for example a name in a comment) can only
--      make this rollback refuse, never let it run.
--   3. The data guard above (etabella.drop_global_roles).
-- Release order of the whole set: this rollback first, then 2026-12-04c, 2026-12-04b, 2026-12-04_case_roles (A's and B's
-- rollbacks refuse while this migration is applied: their drift guards see this script's bodies).
-- Test: 2026-12-04d_global_roles.test.sql (U1, AB, G3, G4, RO, D1, D2, D2b, D3).
-- Run (only after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SELECT set_config('etabella.drop_global_roles', 'yes', false)" -f 2026-12-04d_global_roles.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the global roles rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies of the twenty-one functions.
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1,  'et_rolelist(json, refcursor)',                     '7ce0fef111e71d5a7ef300ea643d5a29'),
              (2,  'et_pm_rolepermission(json, refcursor, refcursor)', 'd5b9a2d683cd2af731f2f56e0486e9ac'),
              (3,  'et_pm_reset_permission(json, refcursor)',          'd915bc8b37ba4f210601fabdcd4f36d4'),
              (4,  'et_role_valid_for_case(uuid, uuid)',               '4884c915bfd50f6de4b11036058e0416'),
              (5,  'et_role_base(uuid)',                               'b67b22c48ddead4c5b698c42e95048bf'),
              (6,  'et_role_denials(uuid, uuid)',                      '05e7521bb7c8346e63084500f0922072'),
              (7,  'et_case_seed_default_roles(uuid)',                 '1966d79c9177a33df850a150c9c643e2'),
              (8,  'et_case_rolebuilder(json, refcursor)',             '4b229368460624227e1643c5971fbdf8'),
              (9,  'et_admin_insertupdate_case(json, refcursor)',      '7a11b646f3820f4f79f6b854bd3d8cb9'),
              (10, 'et_case_seeded(uuid)',                             'b6b54c776bae7807244a5e00377a4ff5'),
              (11, 'et_role_template(uuid)',                           'a3e235caae07cbdee58562448c74d1f0'),
              (12, 'et_global_denied_arg(jsonb)',                      'b743bf8bbaab066f63fc0f6ab21e35c9'),
              (13, 'et_global_roles_lock(boolean)',                    '861a75274116d9cf0f55d29b92abb11b'),
              (14, 'et_seeded_cases()',                                '6f407d11c242c5ca313fd11ec8b8801a'),
              (15, 'et_global_role_changes(uuid[])',                   'b50573fd9c7ab9c97bb7fef135fbc27d'),
              (16, 'et_global_role_plan(uuid)',                        '2d38e3d28cefe3bafca4ef7bb49f65bf'),
              (17, 'et_global_rolelist(json, refcursor)',              'e347c1c14f5390fd93ee630326137e10'),
              (18, 'et_global_rolebuilder(json, refcursor)',           '983006668c84cfb61e2059ec2b144a71'),
              (19, 'et_global_role_template(json, refcursor)',         'd81955e66d5e08f7cbe4b601db2a5fa5'),
              (20, 'et_global_role_apply_preview(json, refcursor)',    '18f834e5698d8452c1e44cbc747c52e9'),
              (21, 'et_global_role_apply(json, refcursor)',            'ab39f0afe00acd65587c9421f06936a1')
            ) t(n, fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body 2026-12-04d_global_roles.up.sql wrote, see the header); nothing was changed', bad;
  END IF;
  -- Release order (see the header): nothing outside this migration may still call what this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND p.prosrc ~* '\m(et_case_seeded|et_role_template|et_global_denied_arg|et_global_roles_lock|et_seeded_cases|et_global_role_changes|et_global_role_plan|et_global_rolelist|et_global_rolebuilder|et_global_role_template|et_global_role_apply_preview|et_global_role_apply)\M|"GlobalRole"|"CaseRoleSeed"|"GlobalRoleLog"'
     AND p.oid NOT IN (SELECT r.oid FROM (SELECT to_regprocedure(s) AS oid FROM unnest(ARRAY[
           'public.et_rolelist(json, refcursor)', 'public.et_pm_rolepermission(json, refcursor, refcursor)',
           'public.et_pm_reset_permission(json, refcursor)', 'public.et_role_valid_for_case(uuid, uuid)', 'public.et_role_base(uuid)',
           'public.et_role_denials(uuid, uuid)', 'public.et_case_seed_default_roles(uuid)', 'public.et_case_rolebuilder(json, refcursor)',
           'public.et_admin_insertupdate_case(json, refcursor)', 'public.et_case_seeded(uuid)', 'public.et_role_template(uuid)',
           'public.et_global_denied_arg(jsonb)', 'public.et_global_roles_lock(boolean)', 'public.et_seeded_cases()',
           'public.et_global_role_changes(uuid[])', 'public.et_global_role_plan(uuid)',
           'public.et_global_rolelist(json, refcursor)', 'public.et_global_rolebuilder(json, refcursor)',
           'public.et_global_role_template(json, refcursor)', 'public.et_global_role_apply_preview(json, refcursor)',
           'public.et_global_role_apply(json, refcursor)']) s) r
                      WHERE r.oid IS NOT NULL);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back what is built on 2026-12-04d_global_roles first: % still call one of its functions or read "GlobalRole", "CaseRoleSeed" or "GlobalRoleLog"; nothing was changed', bad;
  END IF;
  -- Data guard (see the header).
  IF COALESCE(current_setting('etabella.drop_global_roles', true), '') <> 'yes' THEN
    IF (to_regclass('public."GlobalRole"') IS NOT NULL AND EXISTS (SELECT 1 FROM public."GlobalRole"))
       OR (to_regclass('public."CaseRoleSeed"') IS NOT NULL AND EXISTS (SELECT 1 FROM public."CaseRoleSeed"))
       OR (to_regclass('public."GlobalRoleLog"') IS NOT NULL AND EXISTS (SELECT 1 FROM public."GlobalRoleLog")) THEN
      RAISE EXCEPTION 'GlobalRole / CaseRoleSeed / GlobalRoleLog hold rows (% / % / %): dropping them destroys them. Set etabella.drop_global_roles = yes only with the owner''s approval of this exact operation',
        (SELECT count(*) FROM public."GlobalRole"), (SELECT count(*) FROM public."CaseRoleSeed"), (SELECT count(*) FROM public."GlobalRoleLog");
    END IF;
  END IF;
END $$;

-- 1. A's and B's bodies, verbatim.
-- ---- A: et_role_valid_for_case, from 2026-12-04_case_roles.up.sql
CREATE OR REPLACE FUNCTION public.et_role_valid_for_case(p_role uuid, p_case uuid)
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT EXISTS (
    SELECT 1 FROM public."RoleMaster" r
     WHERE r."nRoleid" = p_role AND r."cRStatus" = 'A'
       AND (r."nSrno" IS NOT NULL
            OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid" AND cr."nCaseid" = p_case)));
$fn$;

-- ---- A: et_role_base, from 2026-12-04_case_roles.up.sql
CREATE OR REPLACE FUNCTION public.et_role_base(p_role uuid)
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT cr."nBaseRoleid" FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role), p_role);
$fn$;

-- ---- A: et_role_denials, from 2026-12-04_case_roles.up.sql
CREATE OR REPLACE FUNCTION public.et_role_denials(p_case uuid, p_role uuid)
RETURNS TABLE("nPMid" int) LANGUAGE sql STABLE AS $fn$
  SELECT rp."nPMid"
    FROM public."RolePermission" rp
   WHERE rp."nCaseid" = p_case AND rp."nRoleid" = p_role AND rp."nPMid" IS NOT NULL
     AND (EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role)
          OR EXISTS (SELECT 1 FROM public."RolePermission" s JOIN public."RoleMaster" m ON m."nRoleid" = s."nRoleid"
                      WHERE s."nCaseid" = p_case AND m."nSrno" IS NOT NULL))
  UNION
  SELECT pd."nPMid"
    FROM public."PermissionDefault" pd
   WHERE pd."nRoleid" = p_role AND pd."bStatus" = false AND pd."nPMid" IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role)
     AND NOT EXISTS (SELECT 1 FROM public."RolePermission" s JOIN public."RoleMaster" m ON m."nRoleid" = s."nRoleid"
                      WHERE s."nCaseid" = p_case AND m."nSrno" IS NOT NULL);
$fn$;

-- ---- A: et_case_seed_default_roles, from 2026-12-04_case_roles.up.sql
CREATE OR REPLACE FUNCTION public.et_case_seed_default_roles(p_case uuid)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = p_case) THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || p_case::text, 0));
  IF EXISTS (SELECT 1 FROM public."RolePermission" s JOIN public."RoleMaster" m ON m."nRoleid" = s."nRoleid"
              WHERE s."nCaseid" = p_case AND m."nSrno" IS NOT NULL) THEN
    RETURN;
  END IF;
  -- The rows case creation seeds (et_admin_insertupdate_case): same columns, values and cType.
  INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
  SELECT pd."nPMid", 'R', p_case, r."nRoleid", now()
    FROM public."RoleMaster" r
    JOIN public."PermissionDefault" pd ON pd."nRoleid" = r."nRoleid"
   WHERE pd."bStatus" = false AND r."nSrno" IS NOT NULL;
END $fn$;

-- ---- A: et_case_rolebuilder, from 2026-12-04_case_roles.up.sql
CREATE OR REPLACE FUNCTION public.et_case_rolebuilder(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_role uuid; v_copy uuid;
  v_perm text := parameter->>'permission';
  v_name text := regexp_replace(COALESCE(parameter->>'cRole', ''), '^\s+|\s+$', '', 'g');
  o_msg int := -1; o_value text; o_role uuid; o_users int;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    v_copy := NULLIF(parameter->>'nCopyRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_case := NULL;
  END;

  IF v_perm IS NULL OR v_perm NOT IN ('N', 'E', 'D') OR v_case IS NULL
     OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case) THEN
    o_value := 'Invalid request';
  ELSE
    -- One role change at a time per case: two creates or renames cannot both pass the name check.
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));

    IF v_perm = 'N' THEN
      v_role := NULL;
    ELSE
      o_role := v_role;
      IF EXISTS (SELECT 1 FROM public."RoleMaster" r WHERE r."nRoleid" = v_role AND r."nSrno" IS NOT NULL) THEN
        o_value := 'Default role cannot be changed';
      ELSIF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r JOIN public."CaseRole" cr ON cr."nRoleid" = r."nRoleid"
                         WHERE r."nRoleid" = v_role AND cr."nCaseid" = v_case AND r."cRStatus" = 'A') THEN
        o_value := 'Role not found';
      ELSE
        -- Hold the role row: an assignment that locks it (FOR SHARE) waits for this remove or rename to finish.
        PERFORM 1 FROM public."RoleMaster" r WHERE r."nRoleid" = v_role FOR UPDATE;
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm IN ('N', 'E') THEN
      IF v_name = '' THEN
        o_value := 'Name required';
      ELSIF length(v_name) > 50 THEN
        o_value := 'Name too long';
      ELSIF EXISTS (SELECT 1 FROM public."RoleMaster" r
                     WHERE lower(regexp_replace(r."cRole", '^\s+|\s+$', '', 'g')) = lower(v_name)
                       AND r."nRoleid" IS DISTINCT FROM v_role
                       AND (r."nSrno" IS NOT NULL
                            OR (r."cRStatus" = 'A'
                                AND EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid" AND cr."nCaseid" = v_case)))) THEN
        o_value := 'Name already used';
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm = 'N' AND NOT public.et_role_valid_for_case(v_copy, v_case) THEN
      o_value := 'Copy source not found';
    END IF;

    IF o_value IS NULL AND v_perm = 'D' THEN
      SELECT count(*)::int INTO o_users FROM public."TeamRelation" t WHERE t."nCaseid" = v_case AND t."nRoleid" = v_role;
      IF o_users > 0 THEN
        o_value := 'Role has users';
      END IF;
    END IF;

    IF o_value IS NULL THEN
      o_msg := 1;
      IF v_perm = 'N' THEN
        o_role := gen_random_uuid();
        INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES (o_role, v_name, 'A', NULL);
        INSERT INTO public."CaseRole" ("nRoleid", "nCaseid", "nBaseRoleid", "nCreateid")
          VALUES (o_role, v_case, public.et_role_base(v_copy), v_actor);
        INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "cType", "dModifydt")
          SELECT v_case, d."nPMid", o_role, 'R', now() FROM public.et_role_denials(v_case, v_copy) d;
        o_value := 'Created';
        o_users := 0;
      ELSIF v_perm = 'E' THEN
        UPDATE public."RoleMaster" SET "cRole" = v_name WHERE "nRoleid" = v_role;
        SELECT count(*)::int INTO o_users FROM public."TeamRelation" t WHERE t."nCaseid" = v_case AND t."nRoleid" = v_role;
        o_value := 'Renamed';
      ELSE
        UPDATE public."RoleMaster" SET "cRStatus" = 'D' WHERE "nRoleid" = v_role;
        o_value := 'Removed';
      END IF;
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, o_role AS "nRoleid", o_users AS "nUsers";
  RETURN ref;
END $fn$;

-- ---- A: et_rolelist, from 2026-12-04_case_roles.up.sql
CREATE OR REPLACE FUNCTION public.et_rolelist(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;isAdmin boolean; nCaseid uuid; bCaseRoles boolean := false;
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
-- An nCaseid that is not a uuid ("undefined", "" or an old integer id from a legacy caller) counts as absent: the
-- previous body ignored nCaseid, so such a call must keep returning the defaults instead of failing.
begin
	nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
exception when invalid_text_representation then
	nCaseid := NULL;
end;
select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
/*
 select * from et_rolelist('{"nMasterid":29}','r1');FETCH All in "r1";
 select * from et_rolelist('{"nMasterid":"<uuid>","nCaseid":"<uuid>"}','r1');FETCH All in "r1";
*/

-- 2026-12-04 case roles: without nCaseid the five default roles only (nSrno set). With nCaseid also the case's active
-- custom roles, for a super admin or a member of the case; anyone else gets the defaults only.
if nCaseid IS NOT NULL then
	bCaseRoles := coalesce(isAdmin, false)
		or exists (select 1 from "TeamRelation" tr where tr."nUserid" = nMasterid and tr."nCaseid" = nCaseid);
end if;

OPEN ref1 FOR
select r."nRoleid",r."cRole",r."cRStatus",
	(r."nSrno" IS NULL) as "bCustom",
	case when r."nSrno" IS NULL then cr."nBaseRoleid" end as "nBaseRoleid"
From "RoleMaster" r
left join "CaseRole" cr on cr."nRoleid" = r."nRoleid" and cr."nCaseid" = nCaseid and bCaseRoles
where r."nSrno" IS NOT NULL or (cr."nRoleid" IS NOT NULL and r."cRStatus" = 'A')
order by r."nSrno" nulls last, r."cRole"
;
RETURN NEXT ref1;

END;
$function$;

-- ---- A: et_pm_rolepermission, from 2026-12-04_case_roles.up.sql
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
	-- 2026-12-04 case roles: the caller's role in THIS case (a user holds one role per case)
	select "nRoleid" into nRoleid from "TeamRelation" where "nUserid" = nMasterid and "nCaseid" = nCaseid;
 end if;

OPEN ref1 FOR

select nRoleid, r."nRoleid",r."cRole", case when count(tr."nUserid") > 0 then 'A' else 'I' end "cStatus",max(tr."dModifyDt") as "dLastmodified",
	(r."nSrno" IS NULL) as "bCustom",
	case when r."nSrno" IS NULL then cr."nBaseRoleid" end as "nBaseRoleid",
	(select count(*)::int from "TeamRelation" h where h."nCaseid" = nCaseid and h."nRoleid" = r."nRoleid") as "nUsers"
From "RoleMaster" r
left join "CaseRole" cr on cr."nRoleid" = r."nRoleid" and cr."nCaseid" = nCaseid
left join "RolePermission" rp on rp."nCaseid" = nCaseid and rp."nRoleid" = r."nRoleid"
left join "TeamRelation" tr on tr."nCaseid" = nCaseid and tr."nRoleid" = r."nRoleid" and tr."cStatus" = 'A'
left join "UserMaster" um on um."nUserid" = tr."nUserid" and um."cStatus" = 'A'
 where case when isAdmin = false and nRoleid IS NOT NULL then nRoleid != r."nRoleid" else true end
   and (r."nSrno" IS NOT NULL or (cr."nRoleid" IS NOT NULL and r."cRStatus" = 'A'))
group by r."nRoleid",r."cRole",r."cRStatus",r."nSrno",cr."nBaseRoleid"
order by r."nSrno" nulls last, r."cRole"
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

-- ---- A: et_pm_reset_permission, from 2026-12-04_case_roles.up.sql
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

	-- 2026-12-04 case roles: a role that is not valid in this case (a custom role of another case, a removed or an
	-- unknown role) is refused and nothing is written; otherwise its rows would land in the wrong case.
	if not public.et_role_valid_for_case(nRoleid, nCaseid) then
		OPEN ref1 FOR
		select -1 as msg,'Role not found' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;

	-- 2026-12-04 case roles (fix round 1): a never-seeded case is first seeded for ALL five default roles, so this reset
	-- cannot leave it "seeded" for one role only (the other default roles would then have no denial at all).
	perform public.et_case_seed_default_roles(nCaseid);

	-- 2026-12-04 case roles: the defaults of the role's base role. A custom role has no PermissionDefault rows; for a
	-- default role the base is the role itself, so the five defaults reset exactly as before.
	nBaseRoleid := public.et_role_base(nRoleid);

	-- DELETE FROM "RolePermission" r
	-- USING "PermissionDefault" pd WHERE r."nCaseid" = nCaseid
	--   AND r."nRoleid" = nRoleid AND pd."nRoleid" = r."nRoleid" AND pd."bStatus" = false AND r."nPMid" <> pd."nPMid";

	-- DELETE FROM "UserPermission" up
	-- USING "TeamRelation" tr
	-- LEFT JOIN "PermissionDefault" pd ON pd."nPMid" = up."nPMid" AND pd."nRoleid" = nRoleid AND pd."bStatus" = false
	-- WHERE up."nCaseid" = nCaseid AND tr."nCaseid" = nCaseid AND tr."nRoleid" = nRoleid AND up."nUserid" = tr."nUserid" AND pd."nPMid" IS NULL;

	delete from "RolePermission" r where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" not in (select "nPMid" from "PermissionDefault" pd where "bStatus" = false and pd."nRoleid" = nBaseRoleid) ;

	delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" not in (select "nPMid" from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid) and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid) ;

			insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
			select nCaseid,"nPMid",nRoleid,now() from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid and
			"nPMid" not in (select "nPMid" from "RolePermission" r where r."nCaseid" = nCaseid and r."nRoleid" = nRoleid) ;



		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,pd."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		join "PermissionDefault" pd on pd."nRoleid" = nBaseRoleid
		where  pd."bStatus" = false and  tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid;
else

	delete from "UserPermission" where "nCaseid" = nCaseid and "nUserid" = nUserid ;

	-- 2026-12-04 case roles: the user's denials are their role's denials IN THIS CASE (et_role_denials), not the
	-- PermissionDefault rows of the role: a custom role has no PermissionDefault rows (its holder would get no denial
	-- at all), and a seeded case may have changed a default role's denials.
	insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,d."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		cross join lateral public.et_role_denials(nCaseid, tr."nRoleid") d
		where  tr."nUserid" = nUserid and  tr."nCaseid" = nCaseid ;
end if;

OPEN ref1 FOR

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;

END;
$function$;

-- ---- B: et_admin_insertupdate_case, from 2026-12-04b_role_team_independent.up.sql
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

-- 2. The twelve new functions (no CASCADE: anything still depending on them stops the rollback).
DROP FUNCTION public.et_global_role_apply(json, refcursor);
DROP FUNCTION public.et_global_role_apply_preview(json, refcursor);
DROP FUNCTION public.et_global_role_template(json, refcursor);
DROP FUNCTION public.et_global_rolebuilder(json, refcursor);
DROP FUNCTION public.et_global_rolelist(json, refcursor);
DROP FUNCTION public.et_global_role_plan(uuid);
DROP FUNCTION public.et_global_role_changes(uuid[]);
DROP FUNCTION public.et_seeded_cases();
DROP FUNCTION public.et_global_roles_lock(boolean);
DROP FUNCTION public.et_global_denied_arg(jsonb);
DROP FUNCTION public.et_role_template(uuid);
DROP FUNCTION public.et_case_seeded(uuid);

-- 3. The three tables (DESTRUCTIVE, see the header; no CASCADE).
DROP TABLE public."GlobalRoleLog";
DROP TABLE public."CaseRoleSeed";
DROP TABLE public."GlobalRole";
COMMIT;
