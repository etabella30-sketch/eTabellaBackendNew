-- 2026-12-08_user_permission_override.down.sql
--
-- Rollback of 2026-12-08_user_permission_override.up.sql. Roll back the matching coreapi and front end first (the
-- Permissions dialog calls et_pm_user_override_set, and reads bRole / cOverride / o), and Migration B of the same plan
-- (its role-level writers call et_user_overrides_apply / et_user_overrides_clear: this script refuses while they do).
--
-- !!! WARNING: DESTRUCTIVE. This script DROPS TABLE public."UserPermissionOverride" and
-- !!! public."UserPermissionOverrideLog". "UserPermissionOverride" holds the only record of which per-person permission
-- !!! differences were made on purpose (Allow / Deny, who, when); "UserPermissionOverrideLog" holds the only history of
-- !!! those changes. Dropping them destroys those records and they cannot be rebuilt from the other tables. Do NOT run
-- !!! it without the owner's separate, explicit approval of this exact operation (Golden Rule 1). The script refuses
-- !!! to run unless the session setting etabella.drop_user_permission_overrides is 'yes' (always: also when the tables
-- !!! are empty, so the setting is the one switch and nobody has to reason about "empty at that moment").
--
-- What it does
--   1. Restores the two functions the up script replaced to their previous bodies, verbatim:
--        et_pm_user_modules(json, refcursor)            sp-audit/sp/public/et_pm_user_modules.sql   084a31bebe2aa52c5e57a462346494e9
--        et_admin_case_assignedusers(json, refcursor)   2026-12-04b_role_team_independent.up.sql    5415b5930b7a3ade04496738937ec893
--   2. Drops the five functions the up script created: et_pm_user_override_set(json, refcursor),
--      et_user_override_drift(uuid), et_user_overrides_clear(uuid, uuid[], text, uuid),
--      et_user_overrides_apply(uuid, uuid[]), et_user_role_denied(uuid, uuid).
--   3. Drops the two tables (see the warning).
--   It changes no row of any other table. In particular "UserPermission" is left as it is: the denial rows that
--   individual changes removed or added stay removed or added; from then on they are ordinary per-person differences,
--   as before this migration (a role-level write resets them).
--
-- Safety: one transaction; the same database guard as the up script (etabella_tech_uuid only, unless the session setting
-- etabella.expected_database names another database). Then, before changing anything, in this order:
--   1. Drift guard: the live body of each of the seven functions is hashed as
--      md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and the script runs only when all are the bodies the up script
--      wrote:
--        et_pm_user_modules(json, refcursor)                   d7ee6dbedd41ffc70d224d367dc2a419
--        et_admin_case_assignedusers(json, refcursor)          0fbea51358ffbd0d265647a062581397
--        et_user_role_denied(uuid, uuid)                       aae2a7d55a03da3f290fdde5c04c3753
--        et_user_overrides_apply(uuid, uuid[])                 20daf3df210d024be06cf8b555fb437a
--        et_user_overrides_clear(uuid, uuid[], text, uuid)     a1dd34381a3bf4afb829082742b175cd
--        et_user_override_drift(uuid)                          1bacc83581f25a3e3b1cb12d115f7d56
--        et_pm_user_override_set(json, refcursor)              4d3f8da43492c5f666b70a243a1c7da6
--      Any other body (a hand edit, a later migration's version) or a missing function stops with "Drift" and nothing is
--      changed, so the rollback never drops or overwrites a function it did not write.
--   2. Release order: the script refuses while the body text (pg_proc.prosrc) of any other function, in any schema except
--      pg_* and information_schema, contains one of the five new function names as a whole word or the text
--      UserPermissionOverride, in any letter case. Not checked here: a name built at run time (dynamic SQL), and callers
--      outside the database (coreapi, see the first line). A view that uses a function or a table is a PostgreSQL
--      dependency: the DROPs below have no CASCADE, so they fail and nothing is changed.
--   3. Data guard: the session setting etabella.drop_user_permission_overrides must be 'yes' (see the warning).
-- Test: 2026-12-08_user_permission_override.test.sql (S33, G3, RO, D1, D2).
-- Run (only after reading it, with the owner's approval of this exact DESTRUCTIVE operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SET etabella.drop_user_permission_overrides = 'yes'" -f 2026-12-08_user_permission_override.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE f record; live text; bad text;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the user permission override rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own bodies.
  FOR f IN SELECT * FROM (VALUES
      ('public.et_pm_user_modules(json, refcursor)',          'd7ee6dbedd41ffc70d224d367dc2a419'),
      ('public.et_admin_case_assignedusers(json, refcursor)', '0fbea51358ffbd0d265647a062581397'),
      ('public.et_user_role_denied(uuid, uuid)',              'aae2a7d55a03da3f290fdde5c04c3753'),
      ('public.et_user_overrides_apply(uuid, uuid[])',        '20daf3df210d024be06cf8b555fb437a'),
      ('public.et_user_overrides_clear(uuid, uuid[], text, uuid)', 'a1dd34381a3bf4afb829082742b175cd'),
      ('public.et_user_override_drift(uuid)',                 '1bacc83581f25a3e3b1cb12d115f7d56'),
      ('public.et_pm_user_override_set(json, refcursor)',     '4d3f8da43492c5f666b70a243a1c7da6')) v(sig, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF live IS DISTINCT FROM f.own THEN
      RAISE EXCEPTION 'Drift: % % (it must be the body 2026-12-08_user_permission_override.up.sql wrote, see the header); nothing was changed',
        f.sig, CASE WHEN live IS NULL THEN 'does not exist' ELSE 'has md5 ' || live END;
    END IF;
  END LOOP;
  -- Release order (see the header): nothing else may still use what this rollback drops.
  SELECT string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid::regprocedure::text)
    INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND (p.prosrc ~* '\m(et_user_role_denied|et_user_overrides_apply|et_user_overrides_clear|et_user_override_drift|et_pm_user_override_set)\M'
          OR p.prosrc ~* 'UserPermissionOverride')
     AND p.oid NOT IN (SELECT r.oid FROM (SELECT to_regprocedure(s)::oid AS oid FROM unnest(ARRAY[
           'public.et_pm_user_modules(json, refcursor)', 'public.et_admin_case_assignedusers(json, refcursor)',
           'public.et_user_role_denied(uuid, uuid)', 'public.et_user_overrides_apply(uuid, uuid[])',
           'public.et_user_overrides_clear(uuid, uuid[], text, uuid)', 'public.et_user_override_drift(uuid)',
           'public.et_pm_user_override_set(json, refcursor)']) s) r
                      WHERE r.oid IS NOT NULL);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Roll back what is built on 2026-12-08_user_permission_override first: % still call one of its functions or read "UserPermissionOverride" / "UserPermissionOverrideLog"; nothing was changed', bad;
  END IF;
  -- Data guard (see the header).
  IF COALESCE(current_setting('etabella.drop_user_permission_overrides', true), '') <> 'yes' THEN
    RAISE EXCEPTION 'This rollback DROPS "UserPermissionOverride" (% rows) and "UserPermissionOverrideLog" (% rows): the only record of the individual permission changes and their history. Set etabella.drop_user_permission_overrides = yes only with the owner''s approval of this exact operation; nothing was changed',
      (SELECT count(*) FROM public."UserPermissionOverride"), (SELECT count(*) FROM public."UserPermissionOverrideLog");
  END IF;
END $$;

-- 1. The previous bodies, verbatim.
-- ---- et_pm_user_modules, from sp-audit/sp/public/et_pm_user_modules.sql
CREATE OR REPLACE FUNCTION public.et_pm_user_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nUserid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;
/*
 select * from et_pm_role_modules('{""nMasterid"":2,""nRoleid"":2,""cStatus"":""A"",""nCaseid"":22}','r1');FETCH All in ""r1""

select * From ""UserPermission""
*/

	
OPEN ref1 FOR 

select p."nPMid",p."cModule",case when count(up."nUPid")>0 then false else true end as "bValue"
from "PermissionModule" p
left join "UserPermission" up on up."nCaseid" = nCaseid and up."nUserid" = nUserid and up."nPMid" = p."nPMid"
group by p."nPMid",p."cModule";

RETURN NEXT ref1;

	 
END;
$function$;

-- ---- et_admin_case_assignedusers, from 2026-12-04b_role_team_independent.up.sql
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

-- 2. The five functions the up script created.
DROP FUNCTION public.et_pm_user_override_set(json, refcursor);
DROP FUNCTION public.et_user_override_drift(uuid);
DROP FUNCTION public.et_user_overrides_clear(uuid, uuid[], text, uuid);
DROP FUNCTION public.et_user_overrides_apply(uuid, uuid[]);
DROP FUNCTION public.et_user_role_denied(uuid, uuid);

-- 3. The two tables (DESTRUCTIVE: see the warning in the header).
DROP TABLE public."UserPermissionOverrideLog";
DROP TABLE public."UserPermissionOverride";

COMMIT;
