-- =====================================================================================================================
-- APPLIED to etabella_tech_uuid on 2026-12-04 with the owner's approval of this exact script (SQL below unchanged).
--
-- Admin Cases list: the result now depends on who asks (owner rule 2026-12-04).
--   * Super admin ("UserMaster"."isAdmin" = true): every case, every team, every member. Same rows as before.
--   * Anyone else: only the cases where they hold the Case Admin role (active membership), and inside those cases only
--     the team(s) they belong to and the members of those teams. No other party's team or member is returned.
--   * No caller id (nMasterid missing): nothing.
--
-- Today only a super admin reaches these routes (coreapi AdminMiddleware), so nothing changes for anybody on the day
-- this is applied. It makes the rule hold in the data for the day a Case Admin is let into the admin Cases page.
--
-- Changes: CREATE OR REPLACE of two functions. No table, no row, no index, no grant is touched.
--   public.et_admindashboard(json, refcursor, refcursor, refcursor)     -> GET /admin-dashboard/caselist
--   public.et_admin_archivecase(json, refcursor, refcursor, refcursor)  -> GET /admin-dashboard/archiveCase
-- Not in this script: public.et_admindashboard_count (GET /admin-dashboard/caselistcount). Its body is not in the
-- repository; it needs the same caller rule once its live definition has been read.
--
-- BEFORE APPLYING: the bodies below were written against sp-audit/sp/public/et_admindashboard.sql and
-- et_admin_archivecase__1.sql. Compare them with the live definitions first (read only):
--   SELECT pg_get_functiondef('public.et_admindashboard(json, refcursor, refcursor, refcursor)'::regprocedure);
--   SELECT pg_get_functiondef('public.et_admin_archivecase(json, refcursor, refcursor, refcursor)'::regprocedure);
-- If live differs from the dump in anything but the caller rule, stop: this draft must be rebased on live.
--
-- ROLLBACK: re-run the two definitions saved from pg_get_functiondef above.
-- Test: dev_etabella_tech_uuid_2026-12-04_admin_caselist_caller_scope_test.sql (throwaway database only).
-- =====================================================================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.et_admindashboard(parameter json, ref1 refcursor, ref2 refcursor, ref3 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid UUID; pageNumber int; offsetCount int; perPage int default 10; jCases jsonb;
allcases UUID[];
cSearch text;
isSuper boolean;
-- RoleMaster id of the per-case "Case Admin" role (libs/permissions CASE_ADMIN_ROLE_ID).
caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','')::UUID;
cSearch := parameter ->>'cSearch';
pageNumber := coalesce((parameter ->>'pageNumber')::int, 1);
offsetCount := (pageNumber - 1) * perPage;

-- Who asks: read from the user's own row at call time, never from the request.
isSuper := EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true);

allcases = (array (
     select c."nCaseid" from "CaseMaster" c
    where c."isArchived" = false
    and upper(c."cCasename" || c."cCaseno") like ('%' || upper(cSearch) || '%')
    and (
        isSuper
        or exists (
            select 1 from "TeamRelation" me
            where me."nCaseid" = c."nCaseid" and me."nUserid" = nMasterid
              and me."nRoleid" = caseAdminRole and me."cStatus" = 'A'
        )
    )
    order by coalesce(c."dUpdateDt",c."dCreateDt") desc
        LIMIT perPage
        OFFSET offsetCount
));

    OPEN ref1 FOR
    select c."nCaseid",c."cCasename",c."cCaseno",c."dUpdateDt",count(t."nTicketid")::int as "nTotaltickets"
    FROM "CaseMaster" c
    left join "TicketMaster" t on t."nCaseid" = c."nCaseid" and t."isCleared" = false
    where c."nCaseid" = ANY(allcases)
    group by c."nCaseid",c."cCasename",c."cCaseno",c."dUpdateDt"
    order by c."dUpdateDt" desc
    ;

    RETURN NEXT ref1;

    -- Teams: all of them for a super admin, else only the caller's own team(s).
    OPEN ref2 FOR
    SELECT t."nTeamid", t."cTeamname", t."nCaseid"
    FROM "TeamMaster" t
    where t."nCaseid" = ANY(allcases)
      and (
          isSuper
          or exists (
              select 1 from "TeamRelation" me
              where me."nTeamid" = t."nTeamid" and me."nUserid" = nMasterid and me."cStatus" = 'A'
          )
      )
    GROUP BY t."nTeamid", t."cTeamname", t."nCaseid";

    RETURN NEXT ref2;

    -- Members: only rows of a team the caller may see, so "teams" never names another party's team either.
    OPEN ref3 FOR
     SELECT jsonb_agg(DISTINCT t."nTeamid") AS "teams", u."nUserid", u."cFname", u."cLname", u."cProfile",t."nRoleid"
    FROM "TeamRelation" t
    JOIN "UserMaster" u ON u."nUserid" = t."nUserid"
    where t."nCaseid" = ANY(allcases)
      and (
          isSuper
          or exists (
              select 1 from "TeamRelation" me
              where me."nTeamid" = t."nTeamid" and me."nUserid" = nMasterid and me."cStatus" = 'A'
          )
      )
    GROUP BY u."nUserid", u."cFname", u."cLname", u."cProfile",t."nRoleid";

     RETURN NEXT ref3;

END;
$function$;


CREATE OR REPLACE FUNCTION public.et_admin_archivecase(parameter json, ref1 refcursor, ref2 refcursor, ref3 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;pageNumber int;offsetCount int;perPage int default 10;jCases jsonb;allcases_uuid uuid[];
isSuper boolean;
caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
pageNumber := coalesce((parameter ->>'pageNumber')::int,1);
offsetCount := (pageNumber - 1) * perPage;

isSuper := EXISTS (SELECT 1 FROM "UserMaster" um WHERE um."nUserid" = nMasterid AND um."isAdmin" = true);

allcases_uuid = (array (
     select c."nCaseid" from "CaseMaster" c
     where c."isArchived" = true
       and (
           isSuper
           or exists (
               select 1 from "TeamRelation" me
               where me."nCaseid" = c."nCaseid" and me."nUserid" = nMasterid
                 and me."nRoleid" = caseAdminRole and me."cStatus" = 'A'
           )
       )
     order by coalesce(c."dUpdateDt",c."dCreateDt") desc
        LIMIT perPage
        OFFSET offsetCount
));

    OPEN ref1 FOR
    select c."nCaseid",c."cCasename",c."cCaseno",c."dUpdateDt"
    FROM "CaseMaster" c
    where c."nCaseid" = ANY(allcases_uuid)
    group by c."nCaseid",c."cCasename",c."cCaseno",c."dUpdateDt"
    order by c."dUpdateDt" desc;

    RETURN NEXT ref1;

    OPEN ref2 FOR
    SELECT t."nTeamid", t."cTeamname", t."nCaseid"
    FROM "TeamMaster" t
    where t."nCaseid" = ANY(allcases_uuid)
      and (
          isSuper
          or exists (
              select 1 from "TeamRelation" me
              where me."nTeamid" = t."nTeamid" and me."nUserid" = nMasterid and me."cStatus" = 'A'
          )
      )
    GROUP BY t."nTeamid", t."cTeamname", t."nCaseid";

    RETURN NEXT ref2;

    OPEN ref3 FOR
     SELECT jsonb_agg(DISTINCT t."nTeamid") AS "teams", u."cFname", u."cLname", u."cProfile",t."nRoleid"
    FROM "TeamRelation" t
    JOIN "UserMaster" u ON u."nUserid" = t."nUserid"
    where t."nCaseid" = ANY(allcases_uuid)
      and (
          isSuper
          or exists (
              select 1 from "TeamRelation" me
              where me."nTeamid" = t."nTeamid" and me."nUserid" = nMasterid and me."cStatus" = 'A'
          )
      )
    GROUP BY u."cFname", u."cLname", u."cProfile",t."nRoleid";

     RETURN NEXT ref3;

END;
$function$;

COMMIT;
