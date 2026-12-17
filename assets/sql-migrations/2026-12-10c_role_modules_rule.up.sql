-- 2026-12-10c_role_modules_rule.up.sql
--
-- Why
-- ---
-- The role cards of a case (admin, Case > Roles: the marks of each card, and the re-read after "Reset to default") read
-- GET permission/rolemodules?nCaseid&nRoleid (coreapi PermissionService.getRoleModules -> et_pm_role_modules), which
-- lists the 16 permission modules of a role in a case with bValue = allowed. Today it computes "allowed" from the raw
-- "RolePermission" rows of that case and role (no row = allowed). The rule the rest of the system uses is
-- et_role_denials(case, role) (2026-12-04d): for a system or global role in a NEVER-SEEDED case (et_case_seeded false)
-- the denials are the role's template ("PermissionDefault" rows with bStatus false), not "nothing". So in a never-seeded
-- case the cards show full access for every system and global role while the holders get the template (production
-- 2026-12-09: 47 of 107 cases never seeded; Witness shown 16 of 16 allowed, the rule denies 14). The role page of the
-- same case (et_case_role_detail / et_case_role_on, 2026-12-10) already follows et_role_denials, so the card and the page
-- disagree there.
--
-- Design
-- ------
--   et_pm_role_modules(json, refcursor): when nRoleid is given and valid for the case (et_role_valid_for_case, as
--   before), bValue is true exactly when the module is NOT in et_role_denials(nCaseid, nRoleid). Nothing else changes:
--     * same name, parameters, result (SETOF refcursor), language, volatility (VOLATILE, the default, as before), owner
--       and grants (CREATE OR REPLACE keeps them);
--     * same columns (nPMid, cModule, bValue) and row set (every "PermissionModule" row once, grouped by nPMid and
--       cModule as before, no ORDER BY as before);
--     * same refusal for a role not valid in the case: one row { msg -1, value 'Role not found' };
--     * no nRoleid: every module allowed, as before (the join is off when nRoleid is NULL);
--     * no authorization change (coreapi: JwtMiddleware and CaseAdminMiddleware, as before; the function checks none);
--     * read only: et_role_denials is a STABLE SQL read; nothing is seeded or written (a read must never seed a case).
--   What the answer is, per case and role:
--     * a case role of the case: its "RolePermission" rows in the case (et_role_denials' first branch) = today's answer;
--     * a system or global role in a seeded case: its "RolePermission" rows in the case = today's answer;
--     * a system or global role in a never-seeded case: its template (today: every module allowed, or only its stray
--       rows): THE FIX;
--     * a system or global role with an nCaseid that names no case (or none): et_role_denials of such a case = its
--       template (today: every module allowed). coreapi requires nCaseid and puts CaseAdminMiddleware in front.
--   The body is 2026-12-04b's with four comment lines added and two lines of the final query changed:
--       select ... count(rp."nRPid") ...  ->  select ... count(d."nPMid") ...
--       left join "RolePermission" rp on rp."nCaseid" = nCaseid and rp."nRoleid" = nRoleid and rp."nPMid" = p."nPMid"
--                                         ->  left join public.et_role_denials(nCaseid, nRoleid) d on nRoleid IS NOT NULL and d."nPMid" = p."nPMid"
--
-- Callers (checked 2026-12-10, read only)
-- ---------------------------------------
--   coreapi GET permission/rolemodules (PermissionController.getRolemoduels -> PermissionService.getRoleModules ->
--   executeRef('pm_role_modules')): passes the rows through (a msg -1 row becomes { msg -1, 'Failed to fetch' }).
--   Front end: AdminRoleApiService.modules -> cad-case-roles (the marks of every role card of a case, and the re-read
--   after "Reset to default"): it wants what the holders of the role get in the case, i.e. this rule. No SQL function
--   calls et_pm_role_modules (only comments of et_pm_user_modules / et_pm_update_modules name it). No caller needs the
--   raw "RolePermission" meaning.
--
-- What
-- ----
--   Replaced (2026-12-04b body -> this script's, nothing else of it changes):
--     et_pm_role_modules(json, refcursor)
--   Kept: every other function (et_role_denials, et_case_seeded, et_role_valid_for_case are only read; see the drift
--   guard). No table, column, index or row is created, changed or removed.
--
-- Rows
-- ----
-- Loading this script writes no row: one function body. At run time the function reads "PermissionModule",
-- "RolePermission", "PermissionDefault", "CaseRole", "CaseRoleSeed", "RoleMaster", "GlobalRole" and writes nothing.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * First run: et_pm_role_modules holds 2026-12-04b's body. Second run: it holds this script's body; it changes
--     nothing. Anything else stops with "Drift" and nothing is changed.
--   * After loading, et_pm_role_modules must hold this script's own body; otherwise the transaction stops and nothing is
--     kept.
--   * Test: 2026-12-10c_role_modules_rule.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10c_role_modules_rule.down.sql (puts 2026-12-04b's body back; no row is touched).
--
-- Drift guard
-- -----------
-- Before changing anything the script hashes live bodies as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), looked up
-- by exact signature, and runs only when
--   the bodies it calls hold these hashes (the latest migration that wrote each; the same as 2026-12-10b's header):
--     et_role_denials(uuid, uuid)               05e7521bb7c8346e63084500f0922072   (2026-12-04d)
--     et_case_seeded(uuid)                      b6b54c776bae7807244a5e00377a4ff5   (2026-12-04d)
--     et_role_valid_for_case(uuid, uuid)        4884c915bfd50f6de4b11036058e0416   (2026-12-04d)
--   and the function it replaces is either (first run) or (second run):
--                                             first run (2026-12-04b)             second run (this script)
--     et_pm_role_modules(json, refcursor)       f97c638e361d3ee5fe5f6eb9ba2b0e7d    7b9d45deb315bfef159dddb35be2edc3
-- Anything else (a hand edit, a later migration's body, a missing function) stops with "Drift" and nothing is changed.
-- Read-only check before applying (state must be 'matches' on all four rows; 'is 2026-12-10c' on the last one means this
-- script already ran):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.h THEN 'matches'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.own THEN 'is 2026-12-10c'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('et_role_denials(uuid, uuid)', '05e7521bb7c8346e63084500f0922072', NULL),
--                  ('et_case_seeded(uuid)', 'b6b54c776bae7807244a5e00377a4ff5', NULL),
--                  ('et_role_valid_for_case(uuid, uuid)', '4884c915bfd50f6de4b11036058e0416', NULL),
--                  ('et_pm_role_modules(json, refcursor)', 'f97c638e361d3ee5fe5f6eb9ba2b0e7d', '7b9d45deb315bfef159dddb35be2edc3')) v(fn, h, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- and, read only, what the cards will show differently (one row per case and role whose answer changes; every one must
-- be a never-seeded case, seeded = false):
--   SELECT c."nCaseid", c."cCasename", public.et_case_seeded(c."nCaseid") AS seeded, r."cRole",
--          (SELECT count(*) FROM public."PermissionModule" pm WHERE NOT EXISTS (SELECT 1 FROM public."RolePermission" rp
--             WHERE rp."nCaseid" = c."nCaseid" AND rp."nRoleid" = r."nRoleid" AND rp."nPMid" = pm."nPMid")) AS allowed_now,
--          (SELECT count(*) FROM public."PermissionModule" pm WHERE NOT EXISTS (SELECT 1
--             FROM public.et_role_denials(c."nCaseid", r."nRoleid") d WHERE d."nPMid" = pm."nPMid")) AS allowed_after
--     FROM public."CaseMaster" c CROSS JOIN public."RoleMaster" r
--    WHERE public.et_role_valid_for_case(r."nRoleid", c."nCaseid")
--      AND EXISTS (SELECT 1 FROM public."PermissionModule" pm
--                   WHERE EXISTS (SELECT 1 FROM public."RolePermission" rp WHERE rp."nCaseid" = c."nCaseid" AND rp."nRoleid" = r."nRoleid" AND rp."nPMid" = pm."nPMid")
--                         IS DISTINCT FROM EXISTS (SELECT 1 FROM public.et_role_denials(c."nCaseid", r."nRoleid") d WHERE d."nPMid" = pm."nPMid"))
--    ORDER BY 3, 2, 4;
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10c_role_modules_rule.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the role modules rule migration';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE bad text; v_live text;
BEGIN
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.prev,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1, 'et_role_denials(uuid, uuid)',         '05e7521bb7c8346e63084500f0922072'),
              (2, 'et_case_seeded(uuid)',                'b6b54c776bae7807244a5e00377a4ff5'),
              (3, 'et_role_valid_for_case(uuid, uuid)',  '4884c915bfd50f6de4b11036058e0416')
            ) t(n, fn, prev)) v
   WHERE v.live IS NULL OR v.live <> v.prev;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body the migration named in the header left); nothing was changed', bad;
  END IF;
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_live
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_role_modules(json, refcursor)');
  IF v_live IS NULL OR v_live NOT IN ('f97c638e361d3ee5fe5f6eb9ba2b0e7d', '7b9d45deb315bfef159dddb35be2edc3') THEN
    RAISE EXCEPTION 'Drift: et_pm_role_modules(json, refcursor) %, expected 2026-12-04b''s body (f97c638e361d3ee5fe5f6eb9ba2b0e7d) or this script''s (7b9d45deb315bfef159dddb35be2edc3); nothing was changed',
      COALESCE('has md5 ' || v_live, 'does not exist');
  END IF;
END $$;

-- Replaced (previous body: 2026-12-04b_role_team_independent.up.sql): "allowed" = not in et_role_denials(case, role).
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

-- 2026-12-10c: a module is allowed exactly when et_role_denials(case, role) does not list it: the rule every holder of
-- the role gets in the case (a system or global role in a never-seeded case: its template; otherwise its
-- RolePermission rows in the case). Read only: nothing is seeded or written. With no nRoleid every module is allowed,
-- as before.
OPEN ref1 FOR 

select p."nPMid",p."cModule",case when count(d."nPMid")>0 then false else true end as "bValue"
from "PermissionModule" p
left join public.et_role_denials(nCaseid, nRoleid) d on nRoleid IS NOT NULL and d."nPMid" = p."nPMid"
group by p."nPMid",p."cModule";

RETURN NEXT ref1;

	 
END;
$function$;

-- The body just loaded must be this script's own (a changed file stops here and nothing is kept).
DO $$
DECLARE v_live text;
BEGIN
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_live
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_role_modules(json, refcursor)');
  IF v_live IS DISTINCT FROM '7b9d45deb315bfef159dddb35be2edc3' THEN
    RAISE EXCEPTION 'Hash check: et_pm_role_modules(json, refcursor) has md5 % after loading (expected this script''s own body, see the header); nothing was changed',
      COALESCE(v_live, 'none');
  END IF;
END $$;

COMMIT;
