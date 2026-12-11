-- 2026-12-04_case_roles.up.sql
--
-- Why
-- ---
-- Owner, 2026-12-04 (spec docs/superpowers/specs/2026-12-04-roles-permissions-per-case-design.md, D1): an admin of a
-- case can create, rename and remove roles inside that case, each with its own permissions. The five global roles
-- (RoleMaster nSrno 1..5) stay as the defaults of every case and are never renamed, removed or re-keyed.
--
-- What
-- ----
--   * public."CaseRole": one row per custom role. A custom role is an ordinary RoleMaster row (nSrno NULL, ZnRoleid
--     NULL, cRStatus 'A'; 'D' once removed) plus this row, which names the owning case and the default role it was
--     first copied from (nBaseRoleid). RoleMaster keeps its exact shape (it replicates to venue boxes).
--   * public.et_role_valid_for_case(role, case): the role is active AND (a default role OR a custom role of the case).
--   * public.et_role_base(role): the default role whose defaults apply (CaseRole.nBaseRoleid, else the role itself).
--   * public.et_role_denials(case, role): the module ids a holder of the role is denied in the case.
--       custom role:  its RolePermission rows in the case, and nothing else (no row = everything allowed);
--       default role: its RolePermission rows in the case when the case was seeded (the case holds a RolePermission
--                     row of a DEFAULT role), else its PermissionDefault rows with bStatus = false. Rows of a custom
--                     role do not count as seeding: they must not open up the default roles of an unseeded case.
--   * public.et_case_seed_default_roles(case) (fix round 1): seeding is all-or-nothing. When the case holds no
--     RolePermission row of a default role, it inserts the PermissionDefault denials of the five default roles, as case
--     creation does (et_admin_insertupdate_case: same columns, cType 'R'); otherwise, and for a NULL or unknown case, it
--     does nothing. Every role-level write calls it first (et_pm_reset_permission role branch here,
--     et_pm_update_modules role branch in 2026-12-04b), so editing or resetting ONE default role of a never-seeded case
--     can no longer make the case "seeded" for that role only and leave the other default roles with no denial at all.
--     It changes no answer of et_role_denials (an unseeded case already reads PermissionDefault). Reads, team setup and
--     member changes never call it; et_case_rolebuilder 'N' does not either (it writes rows of a custom role only,
--     which never count as seeding).
--   * public.et_case_rolebuilder(json, refcursor): 'N' create (a copy of an existing role of the case), 'E' rename,
--     'D' remove (cRStatus 'D'; refused while any TeamRelation row of the case holds the role). One row back:
--     { msg, value, nRoleid, nUsers }. Refusals: Name required, Name too long, Name already used, Copy source not found,
--     Default role cannot be changed, Role not found, Role has users, Invalid request (malformed request).
--   * Replaced (CREATE OR REPLACE, same names, parameters and return types):
--       et_rolelist           optional nCaseid; rows gain bCustom and nBaseRoleid. Without nCaseid: the five defaults
--                             only (the legacy front end's call keeps its five rows). With nCaseid: plus the case's
--                             active custom roles, for a super admin or a member of the case only. An nCaseid that is
--                             not a uuid ("undefined", "", an old integer id) counts as absent.
--       et_pm_rolepermission  lists the defaults plus the case's active custom roles (not every RoleMaster row); the
--                             caller's role is looked up in THIS case; ref1 gains bCustom, nBaseRoleid, nUsers.
--       et_pm_reset_permission  role branch: a role not valid in the case (et_role_valid_for_case) is refused with
--                             { msg -1, value 'Role not found' } and nothing written; otherwise the case is first seeded
--                             (et_case_seed_default_roles), then the defaults come from et_role_base(nRoleid). User
--                             branch: the user's denials come from et_role_denials(case, the user's role in the case)
--                             instead of the role's PermissionDefault rows.
--     Both lists are ordered: nSrno (defaults first), then cRole.
--
-- Rows
-- ----
-- This script deletes and changes no existing row: CREATE TABLE IF NOT EXISTS (a new, empty table), CREATE INDEX IF
-- NOT EXISTS on it, and CREATE OR REPLACE FUNCTION. No DELETE, UPDATE, TRUNCATE, DROP or ALTER of anything that exists.
-- At run time:
--   * et_case_rolebuilder inserts the new role's RoleMaster, CaseRole and RolePermission rows ('N'), and updates only
--     "cRole" ('E') or "cRStatus" ('D') of a custom role of the given case. It never touches a default role and never
--     deletes a row.
--   * et_pm_reset_permission deletes and re-inserts RolePermission / UserPermission rows as it does today; what changes
--     is where the denials come from (role branch: the base role's defaults; user branch: et_role_denials of the user's
--     role in the case), and a role that is not valid in the case is refused before anything is written.
--   * et_case_seed_default_roles only inserts: the PermissionDefault denials of the five default roles into
--     RolePermission of a case that holds no RolePermission row of a default role. It never deletes or changes a row.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the 2026-11 migrations: etabella_tech_uuid only, unless the session
--     setting etabella.expected_database names another database (the scratch test sets it).
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-04_case_roles.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-04_case_roles.down.sql (restores the three previous bodies, drops the five new functions and
--     the CaseRole table: DESTRUCTIVE once custom roles exist, see that file).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of each function it replaces as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as 2026-11-14_private_issue_claim_multi.up.sql and
-- 2026-12-04c_permission_enforce.up.sql do), looked up by exact signature, and runs only when every one is either its
-- previous body (sp-audit/sp/public/<name>.sql, first run) or this script's own body below (a second run changes
-- nothing):
--   function                                           previous (sp-audit)               this script's own
--   et_rolelist(json, refcursor)                       52729eddfdfc00f4857f90793b6610a4  66849f46880d2c3c65f795786dcdc3b6
--   et_pm_rolepermission(json, refcursor, refcursor)   7879a04de20b774e0254baa905e85963  d8d26cb886c01ada6e2e20e6953dac20
--   et_pm_reset_permission(json, refcursor)            27ba7e4efa4c64c2fc128b415b806b7e  1def440d74df0aa277761bcff9c7fe1b
-- Anything else (a hand edit, a later migration's version) stops with "Drift", and a missing function stops too, so the
-- script never puts its body over a version it was not written for. Consequence, kept on purpose: once a later
-- migration has replaced one of these three functions, running this script again is refused, because it would undo
-- that migration.
-- Relation to 2026-12-04b_role_team_independent (B), which is applied after this script:
--   * Running this script again after B is ACCEPTED and changes nothing (no body of either migration, no CaseRole row):
--     B replaces none of the three functions above (it replaces seven others and only calls the five new ones), so
--     their hashes still match. Test: AB1.
--   * The rollback (2026-12-04_case_roles.down.sql) has a release-order check: it refuses while any function outside
--     this migration still calls one of the five new functions or reads "CaseRole", so B must be rolled back first.
--     The check searches function bodies as text, in any letter case (see that file's header for exactly what it
--     checks); a false positive can only make the rollback refuse, never let it run. Tests: AB2, AB2u.
-- The five functions this script creates are new (no sp-audit body) and have no previous hash. The hashes were computed
-- from the file text (the text between the $function$ quotes; every run of space, tab, CR, LF, VT or FF becomes one
-- space; leading / trailing spaces trimmed; md5 of the UTF-8 bytes) and checked against a scratch database after loading
-- each body.
-- Read-only check before applying (each row must show state = matches; missing = no such function, differs = another
-- body; the script refuses on either, except a differs row whose live hash is this script's own, above: already run):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live, v.prev,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.prev THEN 'matches'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('et_rolelist(json, refcursor)', '52729eddfdfc00f4857f90793b6610a4'),
--                  ('et_pm_rolepermission(json, refcursor, refcursor)', '7879a04de20b774e0254baa905e85963'),
--                  ('et_pm_reset_permission(json, refcursor)', '27ba7e4efa4c64c2fc128b415b806b7e')) v(fn, prev)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04_case_roles.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case roles migration';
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
              (1, 'et_rolelist(json, refcursor)',                     '52729eddfdfc00f4857f90793b6610a4', '66849f46880d2c3c65f795786dcdc3b6'),
              (2, 'et_pm_rolepermission(json, refcursor, refcursor)', '7879a04de20b774e0254baa905e85963', 'd8d26cb886c01ada6e2e20e6953dac20'),
              (3, 'et_pm_reset_permission(json, refcursor)',          '27ba7e4efa4c64c2fc128b415b806b7e', '1def440d74df0aa277761bcff9c7fe1b')
            ) t(n, fn, prev, own)) v
   WHERE v.live IS NULL OR v.live NOT IN (v.prev, v.own);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the sp-audit body or this script''s own, see the header); nothing was changed', bad;
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public."CaseRole" (
  "nRoleid" uuid PRIMARY KEY, "nCaseid" uuid NOT NULL, "nBaseRoleid" uuid NOT NULL,
  "nCreateid" uuid, "dCreateDt" timestamp NOT NULL DEFAULT now());
CREATE INDEX IF NOT EXISTS "CaseRole_nCaseid_idx" ON public."CaseRole" ("nCaseid");

-- true: the role is active AND (a default role OR a custom role of p_case). NULL role: false.
CREATE OR REPLACE FUNCTION public.et_role_valid_for_case(p_role uuid, p_case uuid)
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT EXISTS (
    SELECT 1 FROM public."RoleMaster" r
     WHERE r."nRoleid" = p_role AND r."cRStatus" = 'A'
       AND (r."nSrno" IS NOT NULL
            OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid" AND cr."nCaseid" = p_case)));
$fn$;

-- The default role whose defaults apply: CaseRole.nBaseRoleid, else the role itself. NULL role: NULL.
CREATE OR REPLACE FUNCTION public.et_role_base(p_role uuid)
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT cr."nBaseRoleid" FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role), p_role);
$fn$;

-- Denied module ids a holder of p_role gets in p_case (see the header for the rule). Each id once.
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

-- Seeds a case for ALL five default roles at once (see the header). Insert-only. NULL or unknown case: nothing.
-- Concurrency: takes the per-case advisory lock of et_case_rolebuilder (same key), then checks in a separate statement,
-- which sees the rows of a seed that committed while this one waited, so two first writes in one case seed it once.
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

-- Create ('N'), rename ('E') or remove ('D') a custom role of a case. One row back: { msg, value, nRoleid, nUsers }.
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

-- Replaced: optional nCaseid; rows gain bCustom and nBaseRoleid (previous body: sp-audit/sp/public/et_rolelist.sql).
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

-- Replaced: defaults plus the case's active custom roles; the caller's role is looked up in this case; ref1 gains
-- bCustom, nBaseRoleid, nUsers (previous body: sp-audit/sp/public/et_pm_rolepermission.sql).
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

-- Replaced: role branch refuses a role not valid in the case, seeds a never-seeded case for all default roles, then
-- reads the defaults of et_role_base(nRoleid); user branch seeds from et_role_denials (previous body:
-- sp-audit/sp/public/et_pm_reset_permission.sql).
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
COMMIT;
