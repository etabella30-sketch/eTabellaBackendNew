-- Read-only probe: what a case member import (migration 2026-12-10g) costs in realtime entry checks.
-- Plan: eTabella angular 21/docs/superpowers/plans/2026-12-11-case-users-import-timing.md, Task 1.
--
-- Each TeamRelation row the import inserts fires rt_entry_team_after; for every RUNNING session of the case that runs
-- rt_entry_notify, which checks rt_entry_eligible(session, user) for EVERY row of "UserMaster". This script times one
-- such pass (3 runs per session), shows its plan, the indexes and triggers involved, and the table sizes.
--
-- Safe by construction:
--   * it refuses to run unless the database is the one named by -v expect_db=<name>;
--   * everything after the guard runs in BEGIN TRANSACTION READ ONLY (a write fails), statement_timeout 120s,
--     lock_timeout 2s; it takes no explicit lock and runs no DDL;
--   * it prints counts, ids, timings, plans and table names only (no names, no emails).
--
-- Run:  psql -X -v expect_db=<database> -f 2026-12-11-import-cost-probe.sql
-- Exit: 0 = done; 3 = refused or failed (psql's ON_ERROR_STOP code).

\set ON_ERROR_STOP on
\pset pager off

\if :{?expect_db}
\else
  DO $missing$ BEGIN RAISE EXCEPTION 'ABORT: pass -v expect_db=<database name>'; END $missing$;
\endif

SELECT set_config('probe.expect_db', :'expect_db', false) AS probe_expect_db \gset
DO $guard$
BEGIN
  IF current_database() IS DISTINCT FROM current_setting('probe.expect_db') THEN
    RAISE EXCEPTION 'ABORT wrong database: % (expected %)', current_database(), current_setting('probe.expect_db');
  END IF;
END $guard$;

BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '120s';
SET LOCAL lock_timeout = '2s';

\echo '== probe'
SELECT current_database() AS database, now() AS at, version() AS server,
       current_setting('transaction_read_only') AS read_only_tx,
       current_setting('default_transaction_read_only') AS read_only_session;

SELECT to_regprocedure('public.rt_entry_eligible(uuid,uuid)') IS NOT NULL AS has_rt,
       to_regprocedure('public.et_case_access_ended(uuid,uuid)') IS NOT NULL AS has_ended \gset

\echo '== sizes'
SELECT (SELECT count(*) FROM public."UserMaster")                                                  AS accounts,
       (SELECT count(*) FROM public."TeamRelation")                                                AS team_rows,
       (SELECT count(*) FROM public."TeamRelation" WHERE "cStatus" = 'A')                         AS active_team_rows,
       (SELECT count(*) FROM public."RSessionMaster" WHERE "cStatus" = 'R' AND "dDelDt" IS NULL)  AS running_sessions;

\echo '== running sessions by case (the import pays once per running session of its case, per person)'
SELECT r."nCaseid", count(*) AS running, min(r."dStartDt") AS oldest_start, max(r."dStartDt") AS newest_start
  FROM public."RSessionMaster" r
 WHERE r."cStatus" = 'R' AND r."dDelDt" IS NULL
 GROUP BY r."nCaseid"
 ORDER BY count(*) DESC, min(r."dStartDt")
 LIMIT 10;

\if :has_rt
  \echo '== running sessions that have an entry event (only these cost anything)'
  SELECT count(*) AS running_with_entry_event
    FROM public."RSessionMaster"
   WHERE "cStatus" = 'R' AND "dDelDt" IS NULL AND "nEntryEventid" IS NOT NULL;

  \echo '== one pass (ms): rt_entry_eligible for every account, 3 runs per session (running sessions first)'
  DO $pass$
  DECLARE
    s  record;
    t0 timestamptz;
    n  bigint;
    i  int;
    ms numeric[];
  BEGIN
    FOR s IN SELECT "nSesid", "nCaseid", "cStatus" FROM public."RSessionMaster"
              WHERE "dDelDt" IS NULL
              ORDER BY ("cStatus" = 'R') DESC, "dStartDt" DESC NULLS LAST
              LIMIT 3 LOOP
      ms := '{}';
      FOR i IN 1..3 LOOP
        t0 := clock_timestamp();
        SELECT count(*) INTO n FROM public."UserMaster" u WHERE public.rt_entry_eligible(s."nSesid", u."nUserid");
        ms := ms || round((extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric, 1);
      END LOOP;
      RAISE NOTICE 'pass: session % case % status %: % eligible; ms per run %', s."nSesid", s."nCaseid", s."cStatus", n, ms;
    END LOOP;
  END $pass$;

  SELECT count(*) > 0 AS has_ses FROM public."RSessionMaster" WHERE "dDelDt" IS NULL \gset
  \if :has_ses
    SELECT "nSesid" AS probe_ses FROM public."RSessionMaster"
     WHERE "dDelDt" IS NULL ORDER BY ("cStatus" = 'R') DESC, "dStartDt" DESC NULLS LAST LIMIT 1 \gset
    \echo '== plan of one pass (first session above)'
    EXPLAIN (ANALYZE, BUFFERS, VERBOSE OFF)
    SELECT count(*) FROM public."UserMaster" u WHERE public.rt_entry_eligible(:'probe_ses'::uuid, u."nUserid");
  \else
    \echo 'no session at all: pass and plan skipped'
  \endif
\else
  \echo 'rt_entry_eligible missing: realtime parts skipped'
\endif

\if :has_ended
  \echo '== et_case_access_ended for every account of the busiest case (ms, 3 runs)'
  DO $ended$
  DECLARE
    c  uuid;
    t0 timestamptz;
    n  bigint;
    i  int;
    ms numeric[] := '{}';
  BEGIN
    SELECT "nCaseid" INTO c FROM public."TeamRelation" GROUP BY "nCaseid" ORDER BY count(*) DESC LIMIT 1;
    IF c IS NULL THEN RAISE NOTICE 'ended: no case with members'; RETURN; END IF;
    FOR i IN 1..3 LOOP
      t0 := clock_timestamp();
      SELECT count(*) INTO n FROM public."UserMaster" u WHERE public.et_case_access_ended(u."nUserid", c);
      ms := ms || round((extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric, 1);
    END LOOP;
    RAISE NOTICE 'ended: case %: % ended; ms per run %', c, n, ms;
  END $ended$;
\endif

\echo '== indexes'
SELECT tablename, indexdef
  FROM pg_indexes
 WHERE schemaname = 'public'
   AND tablename IN ('TeamRelation', 'RSessionDetail', 'RSessionMaster', 'UserMaster', 'RealtimeAvailabilityNotification')
 ORDER BY tablename, indexname;

\echo '== TeamRelation triggers'
SELECT tgname, tgenabled, pg_get_triggerdef(oid) AS definition
  FROM pg_trigger
 WHERE tgrelid = 'public."TeamRelation"'::regclass AND NOT tgisinternal
 ORDER BY tgname;

\echo '== largest tables'
SELECT n.nspname AS schema, c.relname AS table_name, pg_size_pretty(pg_total_relation_size(c.oid)) AS total_size
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind IN ('r', 'p') AND n.nspname NOT IN ('pg_catalog', 'information_schema')
 ORDER BY pg_total_relation_size(c.oid) DESC
 LIMIT 15;

COMMIT;
\echo '== done'
