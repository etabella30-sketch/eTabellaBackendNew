-- 2026-12-04c_permission_enforce.up.sql
--
-- Why
-- ---
-- Owner, 2026-12-04 (spec docs/superpowers/specs/2026-12-04-roles-permissions-per-case-design.md, D3): a user's denied
-- permissions in a case ("UserPermission") have so far only been shown in the UI, never obeyed. Each of the 16
-- permissions ("PermissionModule") gets one global release switch, all OFF at release. The owner sees, per permission,
-- how many people it would limit and turns the switches on one by one. The front end blocks a permission only when it
-- is denied to the user AND its switch is on. Super admins ("UserMaster"."isAdmin" true) are never limited, and only
-- they may list or set the switches.
--
-- What
-- ----
--   * public."PermissionEnforce": one row per permission whose switch was ever set (nPMid, bEnforce, who, when). No
--     row = off. This script inserts no row, so every switch is off at release.
--   * public.et_pm_enforcement_list(json, refcursor): in nMasterid. A super admin gets one row per PermissionModule row,
--     in nSerial order: { nPMid int, cModule, cType, bEnforce boolean, nBlocked int, nBlockedDisabled int }. Both
--     counts are of distinct PEOPLE (users, not memberships: one person denied the module in four cases counts once)
--     who have a UserPermission row for the module in a case that exists in CaseMaster (the rule of
--     et_pm_get_user_permission, which starts from CaseMaster) and where they also have an active TeamRelation row
--     (cStatus 'A'), and whose UserMaster row has isAdmin not true. nBlocked counts those whose account is enabled,
--     nBlockedDisabled those whose account is disabled (owner, 2026-12-04); each person is in exactly one of the two,
--     and both are 0, never NULL, when nobody is denied. Enabled = UserMaster."cStatus" is exactly 'A', the rule sign-in
--     applies (et_signin returns only "cStatus" = 'A' accounts); anything else, NULL included, is disabled. A disabled
--     person's denials and role are kept and count in nBlocked again once the account is enabled. Anyone else, and a
--     missing, NULL or malformed nMasterid: one row { msg -1, value 'Not allowed' }.
--   * public.et_pm_enforcement_set(json, refcursor): in nMasterid, nPMid, bEnforce (a JSON boolean or the text 'true' /
--     'false'). One row back: { msg, value }. Checked in this order, and a refusal writes nothing: not a super admin
--     -> 'Not allowed'; nPMid not an integer or not in PermissionModule -> 'Unknown permission'; bEnforce anything
--     else (missing, null, 'yes', 1, ...) -> 'Invalid value'. Otherwise the module's row is inserted or updated
--     (bEnforce, nModifyid = nMasterid, dModifyDt = now()) -> { msg 1, value 'Updated' }.
--   * Replaced (CREATE OR REPLACE, same name, parameters and return type):
--       et_pm_get_user_permission  the row it returns gains "jEnforced": a jsonb array of the cType of every module
--                             whose switch is on, in nSerial order ('[]' when none, never NULL). Nothing else changes:
--                             the same rows for every caller (member, non-member, super admin, missing case: one row,
--                             as before) and the same jPermission.
--
-- Rows
-- ----
-- This script deletes and changes no existing row: CREATE TABLE IF NOT EXISTS (a new, empty table) and CREATE OR
-- REPLACE FUNCTION. No DELETE, UPDATE, TRUNCATE, DROP or ALTER of anything that exists. At run time only
-- et_pm_enforcement_set writes: one "PermissionEnforce" row (the given module), for a super admin.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: 2026-12-04_case_roles.up.sql (A), 2026-12-04b_role_team_independent.up.sql (B), then this script.
--     This script refuses to run when A's objects are missing (table "CaseRole", function et_role_denials). It does not
--     use anything of B, so B is not checked.
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-04c_permission_enforce.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-04c_permission_enforce.down.sql (restores the previous body of et_pm_get_user_permission, drops
--     the two new functions and the "PermissionEnforce" table: the switch settings are lost, see that file).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of et_pm_get_user_permission(json, refcursor) as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as 2026-11-14_private_issue_claim_multi.up.sql does) and runs
-- only when it is one of:
--   567a23d78dd8c8a46c7c0172895814de  the previous body, sp-audit/sp/public/et_pm_get_user_permission.sql (first run)
--   53290ca4596b2c8c435d502399a41826  this script's own body below (a second run changes nothing)
-- Anything else (a hand edit, a later migration's version) stops with "Drift", and a missing function stops too, so the
-- script never puts its body over a version it was not written for. The hashes were computed from the file text (the
-- text between the $function$ quotes; every run of space, tab, CR, LF, VT or FF becomes one space; leading / trailing
-- spaces trimmed; md5 of the UTF-8 bytes) and checked against a scratch database after loading each body.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04c_permission_enforce.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the permission switch migration';
  END IF;
  IF to_regclass('public."CaseRole"') IS NULL OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles.up.sql first';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE live text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                       WHERE p.oid = to_regprocedure('public.et_pm_get_user_permission(json, refcursor)'));
BEGIN
  IF live IS NULL THEN
    RAISE EXCEPTION 'et_pm_get_user_permission(json, refcursor) does not exist; nothing was changed';
  ELSIF live NOT IN ('567a23d78dd8c8a46c7c0172895814de', '53290ca4596b2c8c435d502399a41826') THEN
    RAISE EXCEPTION 'Drift: the live body of et_pm_get_user_permission (md5 %) is neither the sp-audit body nor this script''s own; nothing was changed', live;
  END IF;
END $$;

-- One row per permission whose switch was ever set; no row = off.
CREATE TABLE IF NOT EXISTS public."PermissionEnforce" (
  "nPMid" int PRIMARY KEY, "bEnforce" boolean NOT NULL DEFAULT false,
  "nModifyid" uuid, "dModifyDt" timestamp);

-- Super admin: every module in nSerial order, with its switch, the number of enabled people it would limit (nBlocked)
-- and the number of disabled accounts with the same denial (nBlockedDisabled), see the header; denials in a case
-- missing from CaseMaster are not counted. Anyone else: one row { msg -1, value 'Not allowed' }.
CREATE OR REPLACE FUNCTION public.et_pm_enforcement_list(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT m."nPMid"::int AS "nPMid", m."cModule", m."cType", COALESCE(e."bEnforce", false) AS "bEnforce",
           COALESCE(b.n, 0)::int AS "nBlocked", COALESCE(b.n_disabled, 0)::int AS "nBlockedDisabled"
      FROM public."PermissionModule" m
      LEFT JOIN public."PermissionEnforce" e ON e."nPMid" = m."nPMid"
      LEFT JOIN (SELECT up."nPMid",
                        count(DISTINCT up."nUserid") FILTER (WHERE u."cStatus" = 'A') AS n,
                        count(DISTINCT up."nUserid") FILTER (WHERE u."cStatus" IS DISTINCT FROM 'A') AS n_disabled
                   FROM public."UserPermission" up
                   JOIN public."CaseMaster" c ON c."nCaseid" = up."nCaseid"
                   JOIN public."UserMaster" u ON u."nUserid" = up."nUserid"
                  WHERE u."isAdmin" IS NOT TRUE
                    AND EXISTS (SELECT 1 FROM public."TeamRelation" tr
                                 WHERE tr."nCaseid" = up."nCaseid" AND tr."nUserid" = up."nUserid"
                                   AND tr."cStatus" = 'A')
                  GROUP BY up."nPMid") b ON b."nPMid" = m."nPMid"
     ORDER BY m."nSerial", m."nPMid";
  RETURN ref;
END $fn$;

-- Super admin: turns one permission's switch on or off (inserts or updates that module's row only). One row back:
-- { msg, value } (see the header for the refusals).
CREATE OR REPLACE FUNCTION public.et_pm_enforcement_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_pm int; v_on text := parameter->>'bEnforce';
  o_msg int := -1; o_value text;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_pm := (parameter->>'nPMid')::int;
  EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN v_pm := NULL;
  END;

  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    o_value := 'Not allowed';
  ELSIF NOT EXISTS (SELECT 1 FROM public."PermissionModule" m WHERE m."nPMid" = v_pm) THEN
    o_value := 'Unknown permission';
  ELSIF v_on IS NULL OR v_on NOT IN ('true', 'false') THEN
    o_value := 'Invalid value';
  ELSE
    INSERT INTO public."PermissionEnforce" ("nPMid", "bEnforce", "nModifyid", "dModifyDt")
      VALUES (v_pm, v_on = 'true', v_actor, now())
      ON CONFLICT ("nPMid") DO UPDATE
        SET "bEnforce" = EXCLUDED."bEnforce", "nModifyid" = EXCLUDED."nModifyid", "dModifyDt" = EXCLUDED."dModifyDt";
    o_msg := 1;
    o_value := 'Updated';
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value;
  RETURN ref;
END $fn$;

-- Replaced: the row gains "jEnforced"; nothing else changes (previous body:
-- sp-audit/sp/public/et_pm_get_user_permission.sql).
CREATE OR REPLACE FUNCTION public.et_pm_get_user_permission(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid; nCaseid uuid;
isAdmin boolean := false;
jEnforced jsonb;

BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;

select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;

-- 2026-12-04 permission switch: the cType of every module whose switch is on, in nSerial order ('[]' when none).
select coalesce(jsonb_agg(pm."cType" order by pm."nSerial", pm."nPMid"), '[]'::jsonb) into jEnforced
from "PermissionEnforce" e
join "PermissionModule" pm on pm."nPMid" = e."nPMid"
where e."bEnforce";

open ref for 
		
    select 1 as msg, jsonb_agg(pm."cType") filter (where up."nPMid" is not null ) "jPermission", jEnforced "jEnforced"
    FROM  "CaseMaster" c
	left join "UserPermission" up on up."nCaseid" = c."nCaseid" and up."nUserid" = nMasterid
	left join "PermissionModule" pm on pm."nPMid" = up."nPMid"
	where c."nCaseid" = nCaseid and case when isAdmin then false -- pm."cType" != 'UM' 
	else true end; 

RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;
COMMIT;
