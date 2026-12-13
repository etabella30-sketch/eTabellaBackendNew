-- 2026-12-13b_workspace_task_users_own_team.test.sql
--
-- Scratch test of 2026-12-13b (etabella_scratch_* databases on the local scratch server only):
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_<name> -X -v ON_ERROR_STOP=1 -f 2026-12-13b_workspace_task_users_own_team.test.sql
-- Session-scoped temp tables stand in for "TeamRelation" and "UserMaster" (pg_temp is searched first), so the test
-- needs no case data and writes none. It installs the 2026-08-20 body first (verbatim below).
\set ON_ERROR_STOP on
SELECT set_config('etabella.expected_database', current_database(), false);
DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_%' THEN RAISE EXCEPTION 'scratch databases only'; END IF;
END $$;

CREATE TEMP TABLE "TeamRelation"("nUserid" uuid, "nCaseid" uuid, "nTeamid" uuid, "cStatus" text);
CREATE TEMP TABLE "UserMaster"("nUserid" uuid, "cFname" text, "cLname" text, "cProfile" text, "isAdmin" boolean);
-- ME (team A), MATE (A), OTHER (B), ENDED (A, inactive), TWO (A and B), ADMINTEAM (super admin, B), ADMIN (super admin,
-- no row), NOROW (no row). MATE is also on team B of case 2.
INSERT INTO "UserMaster" VALUES
 ('10000000-0000-4000-8000-000000000001','Me','X',NULL,false), ('10000000-0000-4000-8000-000000000002','Mate','X',NULL,false),
 ('10000000-0000-4000-8000-000000000003','Other','X',NULL,false), ('10000000-0000-4000-8000-000000000004','Ended','X',NULL,false),
 ('10000000-0000-4000-8000-000000000005','Norow','X',NULL,false), ('10000000-0000-4000-8000-000000000006','Admin','X',NULL,true),
 ('10000000-0000-4000-8000-000000000007','Two','X',NULL,false), ('10000000-0000-4000-8000-000000000008','Adminteam','X',NULL,true);
INSERT INTO "TeamRelation" VALUES
 ('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000a','A'),
 ('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000a','A'),
 ('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000b','A'),
 ('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000a','I'),
 ('10000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000b','A'),
 ('10000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000a','A'),
 ('10000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-00000000000b','A'),
 ('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-00000000000b','A');

-- The names the picker lists for (case, caller), comma-joined in the function's order.
CREATE FUNCTION pg_temp.picker(c uuid, me uuid) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r refcursor; rec record; out text := '';
BEGIN
  r := public.et_workspace_task_users(json_build_object('nCaseid', c, 'nMasterid', me), 'picker_cur');
  LOOP FETCH r INTO rec; EXIT WHEN NOT FOUND; out := out || CASE WHEN out = '' THEN '' ELSE ',' END || rec."cFname"; END LOOP;
  CLOSE r; RETURN out;
END $$;
CREATE FUNCTION pg_temp.expect(got text, want text, label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL %: got [%], want [%]', label, got, want; END IF;
  RAISE NOTICE 'ok %', label;
END $$;

-- PRE: the 2026-08-20 body (installed here when missing) lists every TeamRelation row of the case.
-- The 2026-08-20 body (2026-08-20_workspace_tasks.up.sql in the front-end repo), verbatim.
CREATE OR REPLACE FUNCTION public.et_workspace_task_users(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nCaseid   uuid;
    nMasterid uuid;
BEGIN
    nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;

    OPEN ref FOR
    SELECT DISTINCT
        u."nUserid",
        u."cFname",
        u."cLname",
        u."cProfile"
    FROM "TeamRelation" tr
    JOIN "UserMaster" u ON u."nUserid" = tr."nUserid"
    WHERE tr."nCaseid" = nCaseid
    ORDER BY u."cFname", u."cLname";

    RETURN ref;
END;
$function$;
BEGIN;
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001'),
  'Adminteam,Ended,Mate,Me,Other,Two', 'PRE old body lists every row');
COMMIT;

\ir 2026-12-13b_workspace_task_users_own_team.up.sql
BEGIN;
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001'), 'Mate,Me,Two', 'U1 member: own team, active');
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000006'), 'Adminteam,Mate,Me,Other,Two', 'U2 super admin without a team row: every active member');
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000008'), 'Adminteam,Other,Two', 'U3 super admin with a team row: own team');
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000004'), '', 'U4 ended caller: nobody');
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000005'), '', 'U5 no row, not admin: nobody');
SELECT pg_temp.expect(pg_temp.picker('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001'), '', 'U6 another case: nobody');
COMMIT;

-- U7: a second run writes nothing new (the body already carries the change).
SELECT md5(prosrc) AS after_up FROM pg_proc WHERE oid = to_regprocedure('public.et_workspace_task_users(json, refcursor)') \gset
\ir 2026-12-13b_workspace_task_users_own_team.up.sql
SELECT pg_temp.expect((SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.et_workspace_task_users(json, refcursor)')), :'after_up', 'U7 second run same body');

-- D1: rollback puts the 2026-08-20 body back.
\ir 2026-12-13b_workspace_task_users_own_team.down.sql
SELECT pg_temp.expect((SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.et_workspace_task_users(json, refcursor)')),
  '176075b05ee1af965c9d7767ea254e6a', 'D1 rollback restores the 2026-08-20 body');

-- G1: any other body is refused and nothing changes.
CREATE OR REPLACE FUNCTION public.et_workspace_task_users(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $f$
BEGIN OPEN ref FOR SELECT 1; RETURN ref; END $f$;
SELECT md5(prosrc) AS drift FROM pg_proc WHERE oid = to_regprocedure('public.et_workspace_task_users(json, refcursor)') \gset
\set ON_ERROR_STOP off
\ir 2026-12-13b_workspace_task_users_own_team.up.sql
\set ON_ERROR_STOP on
SELECT pg_temp.expect((SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.et_workspace_task_users(json, refcursor)')), :'drift', 'G1 unexpected body refused, unchanged');
-- leave the scratch database with the 2026-08-20 body
CREATE OR REPLACE FUNCTION public.et_workspace_task_users(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nCaseid   uuid;
    nMasterid uuid;
BEGIN
    nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;

    OPEN ref FOR
    SELECT DISTINCT
        u."nUserid",
        u."cFname",
        u."cLname",
        u."cProfile"
    FROM "TeamRelation" tr
    JOIN "UserMaster" u ON u."nUserid" = tr."nUserid"
    WHERE tr."nCaseid" = nCaseid
    ORDER BY u."cFname", u."cLname";

    RETURN ref;
END;
$function$;
\echo '==== 2026-12-13b_workspace_task_users_own_team: ALL PASS ===='
