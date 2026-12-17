CREATE OR REPLACE FUNCTION public.et_admindashboard_count(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare
    nMasterid uuid;
    cSearch text;
    bIsarchived boolean;
BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
cSearch := coalesce(parameter ->>'cSearch', '');
bIsarchived := coalesce((parameter ->>'bIsarchived')::boolean, false);

/*
 select * from et_admindashboard_count('{"nMasterid":"<uuid>","cSearch":"","bIsarchived":false}','r1');FETCH All in "r1";
*/

OPEN ref1 FOR
select count(*)::int as "nTotalCount"
from "CaseMaster"
where "isArchived" = bIsarchived
  and upper("cCasename" || "cCaseno") like ('%' || upper(cSearch) || '%');

RETURN NEXT ref1;

END;
$function$
;
