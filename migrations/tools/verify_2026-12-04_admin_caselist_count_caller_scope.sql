-- READ ONLY check of the caller rule on et_admindashboard_count. Prints counts only. Changes nothing.
\set ON_ERROR_STOP 1
BEGIN READ ONLY;
DO $$
declare
  role_ca constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  u uuid; who text; c1 refcursor; got int; expected int; arch boolean;
begin
  if current_database() <> 'etabella_tech_uuid' then raise exception 'wrong database %', current_database(); end if;
  if pg_get_functiondef('public.et_admindashboard_count(json, refcursor)'::regprocedure) not like '%isSuper%' then
    raise exception 'et_admindashboard_count does not carry the caller rule';
  end if;

  foreach who in array array['super admin', 'case admin (not super)', 'plain user (not super, no case admin role)'] loop
    u := null;
    if who = 'super admin' then
      select um."nUserid" into u from "UserMaster" um where um."isAdmin" = true limit 1;
    elsif who like 'case admin%' then
      select tr."nUserid" into u from "TeamRelation" tr
        join "UserMaster" um on um."nUserid" = tr."nUserid" and coalesce(um."isAdmin", false) = false
        join "CaseMaster" c on c."nCaseid" = tr."nCaseid" and c."isArchived" = false
       where tr."nRoleid" = role_ca and tr."cStatus" = 'A' limit 1;
    else
      select um."nUserid" into u from "UserMaster" um
       where coalesce(um."isAdmin", false) = false
         and not exists (select 1 from "TeamRelation" tr where tr."nUserid" = um."nUserid" and tr."nRoleid" = role_ca)
       limit 1;
    end if;
    if u is null then raise notice '% : no such user found, NOT CHECKED', who; continue; end if;

    foreach arch in array array[false, true] loop
      if who = 'super admin' then
        select count(*)::int into expected from "CaseMaster" c where c."isArchived" = arch;
      else
        select count(distinct c."nCaseid")::int into expected from "TeamRelation" tr
          join "CaseMaster" c on c."nCaseid" = tr."nCaseid" and c."isArchived" = arch
         where tr."nUserid" = u and tr."nRoleid" = role_ca and tr."cStatus" = 'A';
      end if;
      c1 := 'k1';
      perform public.et_admindashboard_count(json_build_object('nMasterid', u, 'cSearch', '', 'bIsarchived', arch)::json, c1);
      fetch c1 into got; close c1;
      raise notice '% , archived=% : total % (expected %) -> %', who, arch, got, expected,
        case when got = expected then 'OK' else 'FAIL' end;
    end loop;
  end loop;
end $$;
ROLLBACK;
