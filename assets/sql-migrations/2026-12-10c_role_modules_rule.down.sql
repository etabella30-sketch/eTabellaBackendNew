-- 2026-12-10c_role_modules_rule.down.sql
--
-- Rollback of 2026-12-10c_role_modules_rule.up.sql: puts 2026-12-04b's body of et_pm_role_modules(json, refcursor) back,
-- exactly as 2026-12-04b_role_team_independent.up.sql has it (the same text; this file has LF line ends where that file
-- may have CRLF, which the hash below does not see). After it, the role cards of a never-seeded case show every module
-- allowed again for system and global roles (the raw "RolePermission" rows; see the up script's header).
--
-- Rows
-- ----
-- None: one function body is replaced; no table, column or row is created, changed or removed. Not destructive.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Runs only when et_pm_role_modules holds the up script's body (7b9d45deb315bfef159dddb35be2edc3) or already 2026-12-04b's
--     (f97c638e361d3ee5fe5f6eb9ba2b0e7d: a second run changes nothing). Anything else stops with "Drift" and nothing is
--     changed: a later migration's body is never overwritten.
--   * After loading, et_pm_role_modules must hold 2026-12-04b's body (f97c638e361d3ee5fe5f6eb9ba2b0e7d); otherwise the
--     transaction stops and nothing is kept.
--   * Tested by 2026-12-10c_role_modules_rule.test.sql (D1, D2).
-- Read-only check before rolling back (the up script's header query: 'is 2026-12-10c' on the et_pm_role_modules row).
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10c_role_modules_rule.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the role modules rule rollback';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE v_live text;
BEGIN
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_live
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_role_modules(json, refcursor)');
  IF v_live IS NULL OR v_live NOT IN ('7b9d45deb315bfef159dddb35be2edc3', 'f97c638e361d3ee5fe5f6eb9ba2b0e7d') THEN
    RAISE EXCEPTION 'Drift: et_pm_role_modules(json, refcursor) %, expected the up script''s body (7b9d45deb315bfef159dddb35be2edc3) or 2026-12-04b''s (f97c638e361d3ee5fe5f6eb9ba2b0e7d); nothing was changed',
      COALESCE('has md5 ' || v_live, 'does not exist');
  END IF;
END $$;

-- Restored (2026-12-04b_role_team_independent.up.sql, unchanged).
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

-- The body just loaded must be 2026-12-04b's (a changed file stops here and nothing is kept).
DO $$
DECLARE v_live text;
BEGIN
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_live
    FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_role_modules(json, refcursor)');
  IF v_live IS DISTINCT FROM 'f97c638e361d3ee5fe5f6eb9ba2b0e7d' THEN
    RAISE EXCEPTION 'Hash check: et_pm_role_modules(json, refcursor) has md5 % after loading (expected 2026-12-04b''s body); nothing was changed',
      COALESCE(v_live, 'none');
  END IF;
END $$;

COMMIT;
