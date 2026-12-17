-- 2026-12-13c_task_delete_links.test.sql
--
-- Scratch test of 2026-12-13c (etabella_scratch_* databases on a local scratch server only):
--   psql -h 127.0.0.1 -p <port> -U postgres -d etabella_scratch_<name> -X -v ON_ERROR_STOP=1 -f 2026-12-13c_task_delete_links.test.sql
-- Session-scoped temp tables stand in for the task tables and the two link tables (pg_temp is searched first), so the
-- test needs no case data and writes none. It installs the current body first (verbatim below, md5 checked).
\set ON_ERROR_STOP on
SELECT set_config('etabella.expected_database', current_database(), false);
DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_%' THEN RAISE EXCEPTION 'scratch databases only'; END IF;
END $$;

CREATE TEMP TABLE "TaskMaster"("nTaskid" uuid, "nUserid" uuid, "nCaseid" uuid);
CREATE TEMP TABLE "TaskDetail"("nTaskid" uuid);
CREATE TEMP TABLE "TaskReminders"("nTaskid" uuid);
CREATE TEMP TABLE "TaskShared"("nTaskid" uuid, "nUserid" uuid);
CREATE TEMP TABLE "FMTasks"("nFMTsid" serial, "nFSid" uuid, "nTaskid" uuid);
CREATE TEMP TABLE "BDTasks"("nBDTid" serial, "nBundledetailid" uuid, "nTaskid" uuid, "nUserid" uuid);

-- ME owns T1 (two facts, one document) and T2 (one fact, one document); OTHER owns T3 (one fact, one document).
CREATE FUNCTION pg_temp.seed() RETURNS void LANGUAGE sql AS $$
  TRUNCATE "TaskMaster", "TaskDetail", "TaskReminders", "TaskShared", "FMTasks", "BDTasks";
  INSERT INTO "TaskMaster" VALUES
   ('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001'),
   ('40000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001'),
   ('40000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001');
  INSERT INTO "TaskDetail" SELECT "nTaskid" FROM "TaskMaster";
  INSERT INTO "TaskReminders" SELECT "nTaskid" FROM "TaskMaster";
  INSERT INTO "TaskShared" SELECT "nTaskid", '10000000-0000-4000-8000-000000000002' FROM "TaskMaster";
  INSERT INTO "FMTasks"("nFSid","nTaskid") VALUES
   ('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001'),
   ('50000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000001'),
   ('50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000002'),
   ('50000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000003');
  INSERT INTO "BDTasks"("nBundledetailid","nTaskid","nUserid") VALUES
   ('60000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001'),
   ('60000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001'),
   ('60000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000002');
$$;

-- The procedure's answer for (task, caller): msg and value.
CREATE FUNCTION pg_temp.del(t uuid, me uuid) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r refcursor; rec record;
BEGIN
  r := public.et_task_delete(json_build_object('nTaskid', t, 'nMasterid', me), 'del_cur');
  FETCH r INTO rec; CLOSE r;
  RETURN rec.msg || ' ' || rec.value;
END $$;
-- Rows left for a task in each table: TaskMaster,TaskDetail,TaskReminders,TaskShared,FMTasks,BDTasks.
CREATE FUNCTION pg_temp.left_of(t uuid) RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws(',',
    (SELECT count(*) FROM "TaskMaster" WHERE "nTaskid" = t), (SELECT count(*) FROM "TaskDetail" WHERE "nTaskid" = t),
    (SELECT count(*) FROM "TaskReminders" WHERE "nTaskid" = t), (SELECT count(*) FROM "TaskShared" WHERE "nTaskid" = t),
    (SELECT count(*) FROM "FMTasks" WHERE "nTaskid" = t), (SELECT count(*) FROM "BDTasks" WHERE "nTaskid" = t));
$$;
CREATE FUNCTION pg_temp.expect(got text, want text, label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL %: got [%], want [%]', label, got, want; END IF;
  RAISE NOTICE 'ok %', label;
END $$;

-- The current body (sp-audit/sp/public/et_task_delete.sql, the 2026-09-30 dump of the live function), verbatim.
CREATE OR REPLACE FUNCTION public.et_task_delete(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nTaskid uuid; nMasterid uuid;

BEGIN
nTaskid := NULLIF(parameter ->>'nTaskid','')::uuid;
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
-- select * from et_task_delete ('{""nTaskid"":86,""nMasterid"":43}','r');fetch all in ""r"";
-- select * from et_task_detele ('{""nTaskid"":84,""nMasterid"":43}','r');fetch all in ""r"";

    if exists(select * from "TaskMaster" where "nTaskid" = nTaskid and "nUserid" = nMasterid) then
        delete from "TaskMaster" where "nTaskid" = nTaskid;
        delete from "TaskDetail" where "nTaskid" = nTaskid;
        delete from "TaskReminders" where "nTaskid" = nTaskid;
        delete from "TaskShared" where "nTaskid" = nTaskid;
        open ref for select 1 msg,'Deleted' value;
    
    else
    
        open ref for select -1 msg,'You do not have a permission for delete' value;

    end if;
 Return ref;
 -- Return the cursor to the caller
    END;
$function$;
SELECT pg_temp.expect((SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')),
  '850bb47ab0e5911398c3cc8db9f2a5a0', 'PRE0 the current body, verbatim');

-- PRE: the current body leaves the deleted task's fact and document links behind (finding W6).
SELECT pg_temp.seed();
SELECT pg_temp.expect(pg_temp.del('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001'), '1 Deleted', 'PRE1 creator deletes');
SELECT pg_temp.expect(pg_temp.left_of('40000000-0000-4000-8000-000000000001'), '0,0,0,0,2,1', 'PRE2 old body leaves 2 fact links and 1 document link');

\ir 2026-12-13c_task_delete_links.up.sql

SELECT pg_temp.seed();
SELECT pg_temp.expect(pg_temp.del('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001'), '1 Deleted', 'U1 creator deletes');
SELECT pg_temp.expect(pg_temp.left_of('40000000-0000-4000-8000-000000000001'), '0,0,0,0,0,0', 'U2 the task and its fact and document links are gone');
SELECT pg_temp.expect(pg_temp.left_of('40000000-0000-4000-8000-000000000002'), '1,1,1,1,1,1', 'U3 the creator''s other task keeps its links');
SELECT pg_temp.expect(pg_temp.left_of('40000000-0000-4000-8000-000000000003'), '1,1,1,1,1,1', 'U4 another person''s task keeps its links');
SELECT pg_temp.expect((SELECT count(*)::text FROM "FMTasks" WHERE "nFSid" = '50000000-0000-4000-8000-000000000001'), '1', 'U5 the shared fact keeps its link to the other task');
SELECT pg_temp.expect(pg_temp.del('40000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001'),
  '-1 You do not have a permission for delete', 'U6 not the creator: refused');
SELECT pg_temp.expect(pg_temp.left_of('40000000-0000-4000-8000-000000000003'), '1,1,1,1,1,1', 'U7 refused delete removes nothing, links included');
SELECT pg_temp.expect(pg_temp.del('40000000-0000-4000-8000-0000000000ff','10000000-0000-4000-8000-000000000001'),
  '-1 You do not have a permission for delete', 'U8 unknown task: refused');
SELECT pg_temp.expect((SELECT count(*)::text FROM "FMTasks") || ',' || (SELECT count(*)::text FROM "BDTasks"), '2,2', 'U9 nothing else removed');

-- U10: a second run writes nothing new (the body already carries the change).
SELECT md5(replace(prosrc, chr(13), '')) AS after_up FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)') \gset
\ir 2026-12-13c_task_delete_links.up.sql
SELECT pg_temp.expect((SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')), :'after_up', 'U10 second run same body');

-- D1: rollback puts the current body back (and a second rollback changes nothing).
\ir 2026-12-13c_task_delete_links.down.sql
SELECT pg_temp.expect((SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')),
  '850bb47ab0e5911398c3cc8db9f2a5a0', 'D1 rollback restores the current body');
\ir 2026-12-13c_task_delete_links.down.sql
SELECT pg_temp.expect((SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')),
  '850bb47ab0e5911398c3cc8db9f2a5a0', 'D2 second rollback same body');
SELECT pg_temp.seed();
SELECT pg_temp.del('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001');
SELECT pg_temp.expect(pg_temp.left_of('40000000-0000-4000-8000-000000000001'), '0,0,0,0,2,1', 'D3 after rollback the old behaviour is back');

-- G1: any other body is refused by up and by down, and nothing changes.
CREATE OR REPLACE FUNCTION public.et_task_delete(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $f$
BEGIN OPEN ref FOR SELECT 1 msg, 'drifted' value; RETURN ref; END $f$;
SELECT md5(replace(prosrc, chr(13), '')) AS drift FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)') \gset
\set ON_ERROR_STOP off
\ir 2026-12-13c_task_delete_links.up.sql
\ir 2026-12-13c_task_delete_links.down.sql
\set ON_ERROR_STOP on
SELECT pg_temp.expect((SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')), :'drift', 'G1 unexpected body refused by up and down, unchanged');

-- G2: the wrong database is refused.
SELECT set_config('etabella.expected_database', 'some_other_database', false);
CREATE OR REPLACE FUNCTION public.et_task_delete(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $f$
BEGIN OPEN ref FOR SELECT 1 msg, 'drifted' value; RETURN ref; END $f$;
\set ON_ERROR_STOP off
\ir 2026-12-13c_task_delete_links.up.sql
\set ON_ERROR_STOP on
SELECT pg_temp.expect((SELECT md5(replace(prosrc, chr(13), '')) FROM pg_proc WHERE oid = to_regprocedure('public.et_task_delete(json, refcursor)')), :'drift', 'G2 wrong database refused, unchanged');
SELECT set_config('etabella.expected_database', current_database(), false);

-- leave the scratch database with the current body
CREATE OR REPLACE FUNCTION public.et_task_delete(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nTaskid uuid; nMasterid uuid;

BEGIN
nTaskid := NULLIF(parameter ->>'nTaskid','')::uuid;
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
-- select * from et_task_delete ('{""nTaskid"":86,""nMasterid"":43}','r');fetch all in ""r"";
-- select * from et_task_detele ('{""nTaskid"":84,""nMasterid"":43}','r');fetch all in ""r"";

    if exists(select * from "TaskMaster" where "nTaskid" = nTaskid and "nUserid" = nMasterid) then
        delete from "TaskMaster" where "nTaskid" = nTaskid;
        delete from "TaskDetail" where "nTaskid" = nTaskid;
        delete from "TaskReminders" where "nTaskid" = nTaskid;
        delete from "TaskShared" where "nTaskid" = nTaskid;
        open ref for select 1 msg,'Deleted' value;
    
    else
    
        open ref for select -1 msg,'You do not have a permission for delete' value;

    end if;
 Return ref;
 -- Return the cursor to the caller
    END;
$function$;
\echo '==== 2026-12-13c_task_delete_links: ALL PASS ===='
