-- 2026-12-06h_inactive_row_case_lists.test.sql
--
-- Scratch-database test of 2026-12-06h_inactive_row_case_lists.up.sql (Task 30 fix round 1, I3). Also runs the .down.sql once (round trip)
-- inside the same scratch database.
--
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). It creates the cut-down tables the four functions read, loads 2026-12-05, 06c, 06d and
-- 06g (et_user_endedcases calls et_case_access_ended), installs the four bodies as they were before 06h (copied from the
-- acl database with pg_get_functiondef; their md5 is checked against the drift-guard values), records every answer,
-- then runs this script's up script (unless psql variable skip_up is set: the red run) and checks. Nothing is deleted
-- or updated; the only writes are the fixture's own INSERTs.
-- Run:
--   psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06h_inactive_row_case_lists.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'refusing to run on database % (only etabella_scratch_acl_*)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
  "cFname" character varying, "cLname" character varying, "cEmail" character varying, "cProfile" character varying,
  "cStatus" character varying DEFAULT 'A', "isAdmin" boolean DEFAULT false, "dLastlogindt" timestamp without time zone,
  "dCreateDt" timestamp without time zone DEFAULT now(), "nTZid" integer);
CREATE TABLE public."CaseMaster" (
  "nCaseid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cCasename" character varying, "cCaseno" character varying,
  "isArchived" boolean DEFAULT false, "dUpdateDt" timestamp without time zone DEFAULT '2026-01-01');
CREATE TABLE public."TeamMaster" (
  "nTeamid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "cTeamname" character varying);
CREATE TABLE public."RoleMaster" (
  "nRoleid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cRole" character varying);
CREATE TABLE public."TeamRelation" (
  "nTRid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "nTeamid" uuid, "nUserid" uuid,
  "nRoleid" uuid, "cStatus" character(1) DEFAULT 'A'::bpchar, "dModifyDt" timestamp without time zone DEFAULT now());
CREATE TABLE public."TicketMaster" (
  "nTicketid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "nCreateId" uuid);
CREATE TABLE public."RSessionMaster" (
  "nSesid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "cName" character varying,
  "dStartDt" timestamp without time zone, "cStatus" character varying, "cSType" character varying,
  "dDelDt" timestamp without time zone);
CREATE TABLE public."RSessionDetail" (
  "nSDid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nSesid" uuid, "nUserid" uuid, "dDelDt" timestamp without time zone);
CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid,p_user uuid) RETURNS boolean
LANGUAGE sql STABLE AS $$
 SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" r JOIN public."UserMaster" u ON u."nUserid"=p_user
 WHERE r."nSesid"=p_session AND r."dDelDt" IS NULL AND
   (u."isAdmin" IS TRUE OR EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid"=r."nCaseid" AND t."nUserid"=p_user AND t."cStatus"='A')
    OR EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL)))
$$;

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
\ir 2026-12-05_case_access_limit.up.sql
\ir 2026-12-06c_access_limit_case_admin_target.up.sql
\ir 2026-12-06d_access_limit_super_admin_never_ended.up.sql
\ir 2026-12-06g_inactive_row_no_case_access.up.sql

-- The four bodies before 2026-12-06h (acl database, pg_get_functiondef, 2026-12-06).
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

CREATE FUNCTION pg_temp.h(fn text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
   WHERE p.proname = fn AND p.pronamespace = 'public'::regnamespace $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;
SELECT pg_temp.check('H0 fixture: the installed bodies are the acl bodies the drift guard names as "before"', pg_temp.h('et_ticket_caselist') = 'a548c4fc8f93391d791429d2990eff26' AND pg_temp.h('et_activity_casels') = 'b315f9b434c820808b7300a408a54f27' AND pg_temp.h('et_dashboard_info') = 'c0b16f780c4dea96f5af725341d32885' AND pg_temp.h('et_user_endedcases') = '4807dc23bc0252a79fed48ddc3559de4', (SELECT string_agg(f || '=' || pg_temp.h(f), ' ') FROM unnest(ARRAY['et_ticket_caselist', 'et_activity_casels', 'et_dashboard_info', 'et_user_endedcases']::text[]) f));

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur; RETURN out;
END $$;
-- Every answer the four functions give one caller, as one jsonb value: {ticket, activity, dash1, dash2, dash3, ended}.
CREATE FUNCTION pg_temp.answers(who int) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE p json := json_build_object('nMasterid', pg_temp.u(who)); o jsonb := '{}'::jsonb;
BEGIN
  PERFORM public.et_ticket_caselist(p, 't1');       o := o || jsonb_build_object('ticket', pg_temp.fetch_all('t1'));
  PERFORM public.et_activity_casels(p, 'a1');       o := o || jsonb_build_object('activity', pg_temp.fetch_all('a1'));
  PERFORM public.et_dashboard_info(p, 'd1', 'd2', 'd3');
  o := o || jsonb_build_object('dash1', (SELECT jsonb_agg(x ORDER BY x->>'nCaseid') FROM jsonb_array_elements(pg_temp.fetch_all('d1')) x),
                               'dash2', (SELECT jsonb_agg(x ORDER BY x->>'nSesid') FROM jsonb_array_elements(pg_temp.fetch_all('d2')) x),
                               'dash3', pg_temp.fetch_all('d3'));
  PERFORM public.et_user_endedcases(p, 'e1');       o := o || jsonb_build_object('ended', pg_temp.fetch_all('e1')->0->'jRows');
  RETURN o;
END $$;
CREATE FUNCTION pg_temp.cases(j jsonb) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(string_agg(DISTINCT x->>'nCaseid', ',' ORDER BY x->>'nCaseid'), '') FROM jsonb_array_elements(COALESCE(j, '[]'::jsonb)) x $$;

-- Fixture. Users: 1 ordinary member, 2 non-admin Case Admin, 3 platform admin (no rows), 4 active-only member.
-- Cases: 1 active rows only, 2 the inactive case (users 1 and 2 have only inactive rows there), 3 mixed (user 1 has an
-- inactive and an active row), 4 archived. Limits ended long ago on the rows of users 1 and 4 (so "Access ended" lists).
INSERT INTO public."RoleMaster" ("nRoleid", "cRole") VALUES ('2133ed3e-2878-4083-a597-eedd61307ac4', 'Case Admin'),
  ('30000000-0000-4000-8000-000000000001', 'Member');
INSERT INTO public."UserMaster" ("nUserid", "cFname", "isAdmin") VALUES
  (pg_temp.u(1), 'member', false), (pg_temp.u(2), 'case admin', false), (pg_temp.u(3), 'admin', true), (pg_temp.u(4), 'steady', false);
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno", "isArchived") VALUES
  (pg_temp.c(1), 'A case', '1', false), (pg_temp.c(2), 'B case', '2', false), (pg_temp.c(3), 'C case', '3', false), (pg_temp.c(4), 'D case', '4', true);
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "nRoleid", "cStatus", "dAccessEnd") VALUES
  (pg_temp.c(1), pg_temp.u(1), '30000000-0000-4000-8000-000000000001', 'A', '2001-01-01Z'),
  (pg_temp.c(2), pg_temp.u(1), '30000000-0000-4000-8000-000000000001', 'I', '2001-01-01Z'),
  (pg_temp.c(3), pg_temp.u(1), '30000000-0000-4000-8000-000000000001', 'I', NULL),
  (pg_temp.c(3), pg_temp.u(1), '30000000-0000-4000-8000-000000000001', 'A', '2001-01-01Z'),
  (pg_temp.c(1), pg_temp.u(2), '2133ed3e-2878-4083-a597-eedd61307ac4', 'A', NULL),
  (pg_temp.c(2), pg_temp.u(2), '2133ed3e-2878-4083-a597-eedd61307ac4', 'I', NULL),
  (pg_temp.c(4), pg_temp.u(2), '2133ed3e-2878-4083-a597-eedd61307ac4', 'A', NULL),
  (pg_temp.c(1), pg_temp.u(4), '30000000-0000-4000-8000-000000000001', 'A', '2001-01-01Z'),
  (pg_temp.c(3), pg_temp.u(4), '2133ed3e-2878-4083-a597-eedd61307ac4', 'A', NULL);
INSERT INTO public."TicketMaster" ("nCaseid", "nCreateId") VALUES
  (pg_temp.c(1), pg_temp.u(1)), (pg_temp.c(2), pg_temp.u(1)), (pg_temp.c(2), pg_temp.u(1)), (pg_temp.c(3), pg_temp.u(1)),
  (pg_temp.c(1), pg_temp.u(4)), (pg_temp.c(3), pg_temp.u(4)), (pg_temp.c(2), pg_temp.u(2));
INSERT INTO public."RSessionMaster" ("nCaseid", "cName", "dStartDt", "cStatus", "cSType") VALUES
  (pg_temp.c(1), 'Day 1', '2026-12-06 09:00', 'R', 'N'), (pg_temp.c(2), 'Day 1', '2026-12-06 09:00', 'R', 'N');

CREATE TEMP TABLE t_before AS SELECT n, pg_temp.answers(n) AS a FROM generate_series(1, 4) n;
-- The red run (-v skip_up=1) shows the old answers fail the checks below.

\if :{?skip_up}
\echo 'skip_up set: the 2026-12-06h up script is NOT applied (red run)'
\else
\ir 2026-12-06h_inactive_row_case_lists.up.sql
\endif

CREATE TEMP TABLE t_after AS SELECT n, pg_temp.answers(n) AS a FROM generate_series(1, 4) n;
CREATE FUNCTION pg_temp.a(n int, k text) RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT a->k FROM t_after WHERE t_after.n = $1 $$;
CREATE FUNCTION pg_temp.b(n int, k text) RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT a->k FROM t_before WHERE t_before.n = $1 $$;

SELECT pg_temp.check('T1 ticket case list: user 1 sees cases 1 and 3, not the inactive case 2',
  pg_temp.cases(pg_temp.a(1, 'ticket')) = pg_temp.c(1) || ',' || pg_temp.c(3), pg_temp.cases(pg_temp.a(1, 'ticket')));
SELECT pg_temp.check('T2 ticket case list: user 2 sees cases 1 and 4, not the inactive case 2',
  pg_temp.cases(pg_temp.a(2, 'ticket')) = pg_temp.c(1) || ',' || pg_temp.c(4), pg_temp.cases(pg_temp.a(2, 'ticket')));
SELECT pg_temp.check('T3 ticket case list: user 1 sees case 3 once (one inactive and one active row)',
  jsonb_array_length(pg_temp.a(1, 'ticket')) = 2, pg_temp.a(1, 'ticket')::text);
SELECT pg_temp.check('A1 activity case list: the inactive Case Admin row of user 2 in case 2 no longer counts (case 1 only; 4 is archived)',
  pg_temp.cases(pg_temp.a(2, 'activity')) = pg_temp.c(1)::text, pg_temp.cases(pg_temp.a(2, 'activity')));
SELECT pg_temp.check('A2 activity case list: the platform admin still sees every case that is not archived',
  pg_temp.cases(pg_temp.a(3, 'activity')) = pg_temp.c(1) || ',' || pg_temp.c(2) || ',' || pg_temp.c(3), pg_temp.cases(pg_temp.a(3, 'activity')));
SELECT pg_temp.check('A3 activity case list: an ordinary member still sees none', pg_temp.a(1, 'activity') = '[]'::jsonb, pg_temp.a(1, 'activity')::text);
SELECT pg_temp.check('D1 dashboard cursor 1: user 1 ticket counts only for cases 1 and 3 (not the 2 tickets in the inactive case 2)',
  pg_temp.cases(pg_temp.a(1, 'dash1')) = pg_temp.c(1) || ',' || pg_temp.c(3), pg_temp.a(1, 'dash1')::text);
SELECT pg_temp.check('D2 dashboard cursor 1: user 2 (ticket only in the inactive case 2) gets no row',
  COALESCE(pg_temp.a(2, 'dash1'), 'null'::jsonb) = 'null'::jsonb, COALESCE(pg_temp.a(2, 'dash1')::text, 'null'));
SELECT pg_temp.check('D3 dashboard cursors 2 and 3 unchanged for every user',
  NOT EXISTS (SELECT 1 FROM generate_series(1, 4) n
               WHERE pg_temp.a(n, 'dash2') IS DISTINCT FROM pg_temp.b(n, 'dash2') OR pg_temp.a(n, 'dash3') IS DISTINCT FROM pg_temp.b(n, 'dash3')), '');
SELECT pg_temp.check('E1 ended cases: user 1 is shown cases 1 and 3 ("Access ended" on an active row), not the inactive case 2',
  pg_temp.cases(pg_temp.a(1, 'ended')) = pg_temp.c(1) || ',' || pg_temp.c(3), pg_temp.a(1, 'ended')::text);
SELECT pg_temp.check('U1 unchanged: every answer of the active-only user 4 and of the platform admin 3 is the same as before',
  pg_temp.a(4, 'ticket') = pg_temp.b(4, 'ticket') AND pg_temp.a(4, 'activity') = pg_temp.b(4, 'activity')
  AND pg_temp.a(4, 'dash1') = pg_temp.b(4, 'dash1') AND pg_temp.a(4, 'ended') = pg_temp.b(4, 'ended')
  AND (SELECT a FROM t_after WHERE n = 3) = (SELECT a FROM t_before WHERE n = 3)
  AND jsonb_array_length(pg_temp.a(4, 'ended')) = 1, (SELECT a FROM t_after WHERE n = 4)::text);
SELECT pg_temp.check('U2 the before answers did list the inactive case 2 (the fixture shows the defect)',
  pg_temp.cases(pg_temp.b(1, 'ticket')) LIKE '%' || pg_temp.c(2) || '%' AND pg_temp.cases(pg_temp.b(2, 'activity')) LIKE '%' || pg_temp.c(2) || '%'
  AND pg_temp.cases(pg_temp.b(1, 'dash1')) LIKE '%' || pg_temp.c(2) || '%' AND pg_temp.cases(pg_temp.b(1, 'ended')) LIKE '%' || pg_temp.c(2) || '%', '');
SELECT pg_temp.check('S1 after up: the four bodies are the 2026-12-06h bodies the drift guard names', pg_temp.h('et_ticket_caselist') = '331e9ca3a24b901d54b7db6e3793efd1' AND pg_temp.h('et_activity_casels') = '7496d6912e588d5dc3ace9049e979f1d' AND pg_temp.h('et_dashboard_info') = 'a9ac745eb6c635bd80d875a16ba57ebf' AND pg_temp.h('et_user_endedcases') = '1e02a4f33419a358558043c486ce8795', (SELECT string_agg(f || '=' || pg_temp.h(f), ' ') FROM unnest(ARRAY['et_ticket_caselist', 'et_activity_casels', 'et_dashboard_info', 'et_user_endedcases']::text[]) f));

-- S2 a second run changes nothing; then the down script restores the previous bodies and the up script applies again
\ir 2026-12-06h_inactive_row_case_lists.up.sql
SELECT pg_temp.check('S2 second run: bodies unchanged', pg_temp.h('et_ticket_caselist') = '331e9ca3a24b901d54b7db6e3793efd1' AND pg_temp.h('et_activity_casels') = '7496d6912e588d5dc3ace9049e979f1d' AND pg_temp.h('et_dashboard_info') = 'a9ac745eb6c635bd80d875a16ba57ebf' AND pg_temp.h('et_user_endedcases') = '1e02a4f33419a358558043c486ce8795', (SELECT string_agg(f || '=' || pg_temp.h(f), ' ') FROM unnest(ARRAY['et_ticket_caselist', 'et_activity_casels', 'et_dashboard_info', 'et_user_endedcases']::text[]) f));
\ir 2026-12-06h_inactive_row_case_lists.down.sql
SELECT pg_temp.check('S3 down: the previous bodies are back', pg_temp.h('et_ticket_caselist') = 'a548c4fc8f93391d791429d2990eff26' AND pg_temp.h('et_activity_casels') = 'b315f9b434c820808b7300a408a54f27' AND pg_temp.h('et_dashboard_info') = 'c0b16f780c4dea96f5af725341d32885' AND pg_temp.h('et_user_endedcases') = '4807dc23bc0252a79fed48ddc3559de4', (SELECT string_agg(f || '=' || pg_temp.h(f), ' ') FROM unnest(ARRAY['et_ticket_caselist', 'et_activity_casels', 'et_dashboard_info', 'et_user_endedcases']::text[]) f));
SELECT pg_temp.check('S3 down: the old answers are back (user 1 and user 2)',
  pg_temp.answers(1) = (SELECT a FROM t_before WHERE n = 1) AND pg_temp.answers(2) = (SELECT a FROM t_before WHERE n = 2), '');
\ir 2026-12-06h_inactive_row_case_lists.up.sql
SELECT pg_temp.check('S4 up again after down: the 2026-12-06h bodies', pg_temp.h('et_ticket_caselist') = '331e9ca3a24b901d54b7db6e3793efd1' AND pg_temp.h('et_activity_casels') = '7496d6912e588d5dc3ace9049e979f1d' AND pg_temp.h('et_dashboard_info') = 'a9ac745eb6c635bd80d875a16ba57ebf' AND pg_temp.h('et_user_endedcases') = '1e02a4f33419a358558043c486ce8795', (SELECT string_agg(f || '=' || pg_temp.h(f), ' ') FROM unnest(ARRAY['et_ticket_caselist', 'et_activity_casels', 'et_dashboard_info', 'et_user_endedcases']::text[]) f));

\echo 'ALL TASK 30 FIX ROUND 1 (I3) CASE LIST TESTS PASSED'
