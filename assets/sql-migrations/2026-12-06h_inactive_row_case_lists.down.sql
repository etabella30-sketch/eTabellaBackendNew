-- 2026-12-06h_inactive_row_case_lists.down.sql
--
-- Rollback of 2026-12-06h_inactive_row_case_lists.up.sql: restores the four bodies as they were before it (the acl copy of 2026-12-06,
-- read with pg_get_functiondef). CREATE OR REPLACE FUNCTION only; no row is read for change, deleted or updated.
-- Drift guard: each body must be the 2026-12-06h body or the previous one (a second run changes nothing):
--       et_ticket_caselist   a548c4fc8f93391d791429d2990eff26 (before) | 331e9ca3a24b901d54b7db6e3793efd1 (here)
--       et_activity_casels   b315f9b434c820808b7300a408a54f27 (before) | 7496d6912e588d5dc3ace9049e979f1d (here)
--       et_dashboard_info    c0b16f780c4dea96f5af725341d32885 (before) | a9ac745eb6c635bd80d875a16ba57ebf (here)
--       et_user_endedcases   4807dc23bc0252a79fed48ddc3559de4 (before) | 1e02a4f33419a358558043c486ce8795 (here)
-- Run only with the owner's approval of this exact operation:
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-06h_inactive_row_case_lists.down.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the inactive row case list migration';
  END IF;
END $$;

DO $$
DECLARE
  h_et_ticket_caselist text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_ticket_caselist(json, refcursor)'));
  h_et_activity_casels text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_activity_casels(json, refcursor)'));
  h_et_dashboard_info text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_dashboard_info(json, refcursor, refcursor, refcursor)'));
  h_et_user_endedcases text := (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                  WHERE p.oid = to_regprocedure('public.et_user_endedcases(json, refcursor)'));
BEGIN
  IF h_et_ticket_caselist IS NULL OR h_et_activity_casels IS NULL OR h_et_dashboard_info IS NULL OR h_et_user_endedcases IS NULL THEN
    RAISE EXCEPTION 'et_ticket_caselist / et_activity_casels / et_dashboard_info / et_user_endedcases do not all exist; nothing was changed';
  END IF;
  IF h_et_ticket_caselist NOT IN ('a548c4fc8f93391d791429d2990eff26', '331e9ca3a24b901d54b7db6e3793efd1') THEN
    RAISE EXCEPTION 'Drift: et_ticket_caselist (md5 %) is neither the body before 2026-12-06h nor the 2026-12-06h body; nothing was changed', h_et_ticket_caselist;
  END IF;
  IF h_et_activity_casels NOT IN ('b315f9b434c820808b7300a408a54f27', '7496d6912e588d5dc3ace9049e979f1d') THEN
    RAISE EXCEPTION 'Drift: et_activity_casels (md5 %) is neither the body before 2026-12-06h nor the 2026-12-06h body; nothing was changed', h_et_activity_casels;
  END IF;
  IF h_et_dashboard_info NOT IN ('c0b16f780c4dea96f5af725341d32885', 'a9ac745eb6c635bd80d875a16ba57ebf') THEN
    RAISE EXCEPTION 'Drift: et_dashboard_info (md5 %) is neither the body before 2026-12-06h nor the 2026-12-06h body; nothing was changed', h_et_dashboard_info;
  END IF;
  IF h_et_user_endedcases NOT IN ('4807dc23bc0252a79fed48ddc3559de4', '1e02a4f33419a358558043c486ce8795') THEN
    RAISE EXCEPTION 'Drift: et_user_endedcases (md5 %) is neither the body before 2026-12-06h nor the 2026-12-06h body; nothing was changed', h_et_user_endedcases;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.et_ticket_caselist(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;
BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;

	
    OPEN ref1 FOR
	select t."nCaseid",t."cCasename",t."cCaseno"
	From "CaseMaster" t 
	join "TeamRelation" tr on tr."nCaseid" = t."nCaseid" 
	where tr."nUserid" = nMasterid order by "cCasename";
	
    RETURN NEXT ref1;
    
	
	
	 
END;
$function$
;

CREATE OR REPLACE FUNCTION public.et_activity_casels(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;isAdmin boolean;
BEGIN
-- select * from et_activity_casels('{"nMasterid":367}','r')
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
-- select * from "CaseMaster"
select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
	
    OPEN ref1 FOR 
	select  c."nCaseid",c."cCasename",c."cCaseno",c."dUpdateDt" 
    FROM  "CaseMaster" c
	left join "TeamRelation" t on t."nCaseid" = c."nCaseid" and t."nUserid" = nMasterid
	where "isArchived" = false and case when isAdmin = true then true else t."nRoleid" = '2133ed3e-2878-4083-a597-eedd61307ac4'::uuid end
	group by c."nCaseid",c."cCasename",c."cCaseno",c."dUpdateDt"
	order by c."cCasename";	
		
    RETURN NEXT ref1;
    
	
END;
$function$
;

CREATE OR REPLACE FUNCTION public.et_dashboard_info(parameter json, ref1 refcursor, ref2 refcursor, ref3 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nMasterid  uuid;
BEGIN
    nMasterid := (parameter ->> 'nMasterid')::uuid;

    -- 1st cursor: ticket counts
    OPEN ref1 FOR
    SELECT
      count(DISTINCT t."nTicketid") AS "totaltickets",
      t."nCaseid"
    FROM "TeamRelation" tr
    JOIN "TicketMaster"    t ON t."nCaseid" = tr."nCaseid"
                          AND t."nCreateId" = nMasterid
    WHERE tr."nUserid" = nMasterid
    GROUP BY t."nCaseid";
    RETURN NEXT ref1;

    -- 2nd cursor: today's sessions
    OPEN ref2 FOR
    WITH latest_sessions AS (
      SELECT
        rs."nSesid",
        rs."cName",
        rs."nCaseid",
        rs."dStartDt",
        rs."cStatus",
        LEAD(rs."dStartDt") OVER (
          PARTITION BY rs."nCaseid" ORDER BY rs."dStartDt"
        ) AS next_dStartDt
      FROM "RSessionMaster" rs
      LEFT JOIN "RSessionDetail" d ON d."nSesid" = rs."nSesid"
      WHERE rs."cSType" != 'D'
    )
    SELECT
      "nSesid", "cName", "nCaseid", "dStartDt"
    FROM latest_sessions
    WHERE "cStatus" = 'R'
    GROUP BY "nSesid", "cName", "nCaseid", "dStartDt";
    RETURN NEXT ref2;

    -- 3rd cursor: placeholder
    OPEN ref3 FOR
    SELECT 1 AS msg;
    RETURN NEXT ref3;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.et_user_endedcases(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE v_actor uuid; v_super boolean;
BEGIN
  BEGIN v_actor := NULLIF(parameter->>'nMasterid', '')::uuid; EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL; END;
  v_super := EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin" IS TRUE);
  OPEN ref FOR
    SELECT 1 AS msg,
           COALESCE((SELECT jsonb_agg(jsonb_build_object('nCaseid', x."nCaseid", 'cCasename', c."cCasename",
                                                         'cCaseno', c."cCaseno", 'dAccessEnd', x.d)
                                      ORDER BY c."cCasename", x."nCaseid")
                       FROM (SELECT t."nCaseid", max(t."dAccessEnd") AS d
                               FROM public."TeamRelation" t
                              WHERE t."nUserid" = v_actor
                              GROUP BY t."nCaseid") x
                       JOIN public."CaseMaster" c ON c."nCaseid" = x."nCaseid"
                      WHERE NOT v_super AND public.et_case_access_ended(v_actor, x."nCaseid")), '[]'::jsonb) AS "jRows";
  RETURN ref;
END $function$
;

COMMIT;
