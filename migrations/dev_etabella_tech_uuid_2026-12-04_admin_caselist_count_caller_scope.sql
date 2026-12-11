-- =====================================================================================================================
-- APPLIED to etabella_tech_uuid on 2026-12-04 with the owner's approval of this exact SQL (SQL below unchanged).
--
-- Admin Cases list, total count: same caller rule as et_admindashboard / et_admin_archivecase (applied 2026-12-04).
--   super admin (UserMaster.isAdmin)  -> every case, as today
--   anyone else                       -> only cases where the caller holds the Case Admin role (active relation)
-- Without it the pager of a Case Admin would show the total of ALL cases while the list shows only their own.
--
-- Written against the live body saved on 2026-12-04:
--   migrations/backup_2026-12-04_admin_caselist_live/et_admindashboard_count.live.sql   (that file is the rollback)
-- Only change: the isSuper variable and the "and ( isSuper or exists ... )" condition. Function only, no table data.
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admindashboard_count(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare
    nMasterid uuid;
    cSearch text;
    bIsarchived boolean;
    isSuper boolean;
    -- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
    caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
cSearch := coalesce(parameter ->>'cSearch', '');
bIsarchived := coalesce((parameter ->>'bIsarchived')::boolean, false);

-- Who asks: read from the user's own row at call time, never from the request.
isSuper := EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true);

/*
 select * from et_admindashboard_count('{"nMasterid":"<uuid>","cSearch":"","bIsarchived":false}','r1');FETCH All in "r1";
*/

OPEN ref1 FOR
select count(*)::int as "nTotalCount"
from "CaseMaster" c
where c."isArchived" = bIsarchived
  and upper(c."cCasename" || c."cCaseno") like ('%' || upper(cSearch) || '%')
  and (
      isSuper
      or exists (
          select 1 from "TeamRelation" me
          where me."nCaseid" = c."nCaseid" and me."nUserid" = nMasterid
            and me."nRoleid" = caseAdminRole and me."cStatus" = 'A'
      )
  );

RETURN NEXT ref1;

END;
$function$;

COMMIT;
