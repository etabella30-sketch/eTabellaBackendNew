-- 2026-12-04c_permission_enforce.down.sql
--
-- Rollback of 2026-12-04c_permission_enforce.up.sql. Roll back the matching coreapi and front end first.
--
-- !!! WARNING: DESTRUCTIVE once a switch was set. This script DROPS TABLE public."PermissionEnforce", the only record of
-- !!! which permission switches are on (and who set them, and when). It cannot be rebuilt from other tables. Do NOT run
-- !!! it without the owner's separate, explicit approval of this exact operation (Golden Rule 1). When
-- !!! "PermissionEnforce" holds any row the script refuses to run unless the session setting
-- !!! etabella.drop_permission_enforce is 'yes'.
--
-- What it does
--   1. Restores et_pm_get_user_permission to its previous body, copied verbatim (LF line ends, as committed) from
--      sp-audit/sp/public/et_pm_get_user_permission.sql: its row no longer has "jEnforced".
--   2. Drops the two new functions et_pm_enforcement_set and et_pm_enforcement_list.
--   3. Drops table public."PermissionEnforce".
-- What it does NOT do
--   * It deletes and changes no row of any other table, and leaves 2026-12-04_case_roles and
--     2026-12-04b_role_team_independent in place.
--   * Consequence (behaviour): no switch exists any more, so nothing can be enforced (the state at release). Applying
--     the up script again starts with every switch off.
--
-- Safety: one transaction; the same database guard as the up script. Drift guard: before changing anything the script
-- hashes the live body of et_pm_get_user_permission(json, refcursor) as md5(btrim(regexp_replace(prosrc, '\s+', ' ',
-- 'g'))) and runs only when it is the up script's own body, 53290ca4596b2c8c435d502399a41826 (see the up script's
-- header). Any other body (a later migration's version, a hand edit) or a missing function stops with "Drift" and
-- nothing is changed, so the rollback never puts the sp-audit body over a version it did not write. Then the data guard
-- above ("PermissionEnforce" rows) applies as before.
-- Run (only after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SELECT set_config('etabella.drop_permission_enforce', 'yes', false)" -f 2026-12-04c_permission_enforce.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the permission switch rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own body of et_pm_get_user_permission.
  IF (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
       WHERE p.oid = to_regprocedure('public.et_pm_get_user_permission(json, refcursor)'))
     IS DISTINCT FROM '53290ca4596b2c8c435d502399a41826' THEN
    RAISE EXCEPTION 'Drift: the live body of et_pm_get_user_permission (md5 %) is not the one 2026-12-04c_permission_enforce.up.sql wrote; nothing was changed',
      COALESCE((SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                 WHERE p.oid = to_regprocedure('public.et_pm_get_user_permission(json, refcursor)')), 'none: the function is missing');
  END IF;
  IF to_regclass('public."PermissionEnforce"') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM public."PermissionEnforce") AND COALESCE(current_setting('etabella.drop_permission_enforce', true), '') <> 'yes' THEN
      RAISE EXCEPTION 'PermissionEnforce holds % rows: dropping it destroys them. Set etabella.drop_permission_enforce = yes only with the owner''s approval of this exact operation',
        (SELECT count(*) FROM public."PermissionEnforce");
    END IF;
  END IF;
END $$;

-- ---- from sp-audit/sp/public/et_pm_get_user_permission.sql
CREATE OR REPLACE FUNCTION public.et_pm_get_user_permission(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid; nCaseid uuid;
isAdmin boolean := false;

BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;

select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;

open ref for 
		
    select 1 as msg, jsonb_agg(pm."cType") filter (where up."nPMid" is not null ) "jPermission"
    FROM  "CaseMaster" c
	left join "UserPermission" up on up."nCaseid" = c."nCaseid" and up."nUserid" = nMasterid
	left join "PermissionModule" pm on pm."nPMid" = up."nPMid"
	where c."nCaseid" = nCaseid and case when isAdmin then false -- pm."cType" != 'UM' 
	else true end; 

RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

DROP FUNCTION IF EXISTS public.et_pm_enforcement_set(json, refcursor);
DROP FUNCTION IF EXISTS public.et_pm_enforcement_list(json, refcursor);
DROP TABLE IF EXISTS public."PermissionEnforce";
COMMIT;
