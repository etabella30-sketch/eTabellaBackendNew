-- READ ONLY check of the caller rule on et_admindashboard (owner approved and applied 2026-12-04).
-- Runs in a READ ONLY transaction and prints counts only (no names, no ids). Changes nothing.
\set ON_ERROR_STOP 1
BEGIN READ ONLY;
DO $$
declare
  role_ca constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
  u uuid; who text; r record;
  c1 refcursor; c2 refcursor; c3 refcursor;
  nc int; nt int; nu int; bad int; expected int;
begin
  if current_database() <> 'etabella_tech_uuid' then raise exception 'wrong database %', current_database(); end if;

  foreach who in array array['super admin', 'case admin (not super)', 'plain user (not super, no case admin role)'] loop
    u := null;
    if who = 'super admin' then
      select um."nUserid" into u from "UserMaster" um where um."isAdmin" = true limit 1;
      select least(10, count(*))::int into expected from "CaseMaster" c where c."isArchived" = false;
    elsif who like 'case admin%' then
      select tr."nUserid" into u from "TeamRelation" tr
        join "UserMaster" um on um."nUserid" = tr."nUserid" and coalesce(um."isAdmin", false) = false
        join "CaseMaster" c on c."nCaseid" = tr."nCaseid" and c."isArchived" = false
       where tr."nRoleid" = role_ca and tr."cStatus" = 'A' limit 1;
      select least(10, count(distinct c."nCaseid"))::int into expected from "TeamRelation" tr
        join "CaseMaster" c on c."nCaseid" = tr."nCaseid" and c."isArchived" = false
       where tr."nUserid" = u and tr."nRoleid" = role_ca and tr."cStatus" = 'A';
    else
      select um."nUserid" into u from "UserMaster" um
       where coalesce(um."isAdmin", false) = false
         and not exists (select 1 from "TeamRelation" tr where tr."nUserid" = um."nUserid" and tr."nRoleid" = role_ca)
       limit 1;
      expected := 0;
    end if;

    if u is null then raise notice '% : no such user found, NOT CHECKED', who; continue; end if;

    c1 := 'k1'; c2 := 'k2'; c3 := 'k3';
    perform public.et_admindashboard(json_build_object('nMasterid', u, 'cSearch', '', 'pageNumber', 1)::json, c1, c2, c3);

    nc := 0; loop fetch c1 into r; exit when not found; nc := nc + 1; end loop;
    nt := 0; bad := 0;
    loop fetch c2 into r; exit when not found; nt := nt + 1;
      if who <> 'super admin' and not exists (select 1 from "TeamRelation" me
           where me."nTeamid" = r."nTeamid" and me."nUserid" = u and me."cStatus" = 'A') then bad := bad + 1; end if;
    end loop;
    nu := 0; loop fetch c3 into r; exit when not found; nu := nu + 1; end loop;
    close c1; close c2; close c3;

    raise notice '% : cases % (expected %), teams %, member rows %, teams the caller is not in % -> %',
      who, nc, expected, nt, nu, bad, case when nc = expected and bad = 0 then 'OK' else 'FAIL' end;
  end loop;
end $$;
ROLLBACK;
