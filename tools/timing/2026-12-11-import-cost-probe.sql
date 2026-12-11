-- Read-only probe: what a case member import (migration 2026-12-10g) costs in realtime entry checks.
-- Plan: eTabella angular 21/docs/superpowers/plans/2026-12-11-case-users-import-timing.md, Task 1.
--
-- Each TeamRelation row the import inserts fires rt_entry_team_after; for every RUNNING session of the case that runs
-- rt_entry_notify, which checks rt_entry_eligible(session, user) for EVERY row of "UserMaster". This script times one
-- such pass (up to 3 runs per session), shows the plans, the indexes and triggers involved, and the table sizes.
-- The numbers are a lower bound: the real trigger also inserts into RealtimeAvailabilityNotification per session.
--
-- Safe by construction:
--   * it refuses to run unless the database is the one named by -v expect_db=<name>;
--   * everything after the guard runs in BEGIN TRANSACTION READ ONLY (a write fails), statement_timeout 120s,
--     lock_timeout 2s; it takes no explicit lock and runs no DDL (only ACCESS SHARE locks, held until COMMIT);
--   * it prints counts, ids, timings, plans, function fingerprints and table names only (no names, no emails).
--
-- Order: the cheap diagnostics print first, so a slow pass cannot lose them. Each timed run prints its own line, and
-- a timing loop starts no new run once it has used half the statement timeout.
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
SET LOCAL client_min_messages = notice;

\echo '== probe'
SELECT current_database() AS database, now() AS at, version() AS server,
       current_setting('transaction_read_only') AS read_only_tx,
       current_setting('default_transaction_read_only') AS read_only_session;

SELECT to_regprocedure('public.rt_entry_eligible(uuid,uuid)') IS NOT NULL AS has_rt,
       to_regprocedure('public.et_case_access_ended(uuid,uuid)') IS NOT NULL AS has_ended \gset

\echo '== functions (which versions were timed: volatility s = stable; md5 of the body, whitespace collapsed)'
SELECT f.name, p.provolatile AS volatility, l.lanname AS language,
       md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS body_md5
  FROM (VALUES ('rt_entry_eligible', 'public.rt_entry_eligible(uuid,uuid)'),
               ('et_case_access_ended', 'public.et_case_access_ended(uuid,uuid)'),
               ('rt_entry_notify', 'public.rt_entry_notify(uuid)'),
               ('rt_entry_membership_after', 'public.rt_entry_membership_after()')) AS f(name, sig)
  LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig)
  LEFT JOIN pg_language l ON l.oid = p.prolang
 ORDER BY f.name;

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

SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" WHERE "dDelDt" IS NULL)
   AND EXISTS (SELECT 1 FROM public."UserMaster") AS has_ses \gset
\if :has_ses
  SELECT "nSesid" AS probe_ses, "nCaseid" AS probe_case FROM public."RSessionMaster"
   WHERE "dDelDt" IS NULL ORDER BY ("cStatus" = 'R') DESC, "dStartDt" DESC NULLS LAST LIMIT 1 \gset
  SELECT "nUserid" AS probe_user FROM public."UserMaster" ORDER BY "nUserid" LIMIT 1 \gset

  \echo '== plan of the inner lookups (one account; what rt_entry_eligible and et_case_access_ended do per account)'
  EXPLAIN (ANALYZE, BUFFERS)
  SELECT 1 FROM public."TeamRelation" t
   WHERE t."nCaseid" = :'probe_case'::uuid AND t."nUserid" = :'probe_user'::uuid AND t."cStatus" = 'A';
  EXPLAIN (ANALYZE, BUFFERS)
  SELECT 1 FROM public."RSessionDetail" d
   WHERE d."nSesid" = :'probe_ses'::uuid AND d."nUserid" = :'probe_user'::uuid AND d."dDelDt" IS NULL;
\else
  \echo 'no session or no account: inner lookup plans skipped'
\endif

\if :has_rt
  \echo '== running sessions that have an entry event (only these cost anything)'
  SELECT count(*) AS running_with_entry_event
    FROM public."RSessionMaster"
   WHERE "cStatus" = 'R' AND "dDelDt" IS NULL AND "nEntryEventid" IS NOT NULL;

  \echo '== one pass (ms): rt_entry_eligible for every account, up to 3 runs per session (running sessions first)'
  DO $pass$
  DECLARE
    s         record;
    t_start   timestamptz := clock_timestamp();
    t0        timestamptz;
    n         bigint;
    i         int;
    last_ms   numeric := 0;
    budget_ms numeric;
    skipped   int := 0;
  BEGIN
    SELECT round(COALESCE(NULLIF(setting::numeric, 0), 120000) / 2) INTO budget_ms FROM pg_settings WHERE name = 'statement_timeout';
    FOR s IN SELECT "nSesid", "nCaseid", "cStatus" FROM public."RSessionMaster"
              WHERE "dDelDt" IS NULL
              ORDER BY ("cStatus" = 'R') DESC, "dStartDt" DESC NULLS LAST
              LIMIT 3 LOOP
      FOR i IN 1..3 LOOP
        IF extract(epoch FROM clock_timestamp() - t_start) * 1000 + last_ms > budget_ms THEN
          skipped := skipped + 1;
          CONTINUE;
        END IF;
        t0 := clock_timestamp();
        SELECT count(*) INTO n FROM public."UserMaster" u WHERE public.rt_entry_eligible(s."nSesid", u."nUserid");
        last_ms := round((extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric, 1);
        RAISE NOTICE 'pass: session % case % status % run %: % eligible, % ms', s."nSesid", s."nCaseid", s."cStatus", i, n, last_ms;
      END LOOP;
    END LOOP;
    IF skipped > 0 THEN
      RAISE NOTICE 'pass: time budget (% ms, half the statement timeout) reached: % runs skipped', budget_ms, skipped;
    END IF;
  END $pass$;
\else
  \echo 'rt_entry_eligible missing: realtime parts skipped'
\endif

\if :has_ended
  \echo '== et_case_access_ended for every account of the busiest case (ms, up to 3 runs)'
  DO $ended$
  DECLARE
    c         uuid;
    t_start   timestamptz := clock_timestamp();
    t0        timestamptz;
    n         bigint;
    i         int;
    last_ms   numeric := 0;
    budget_ms numeric;
  BEGIN
    SELECT round(COALESCE(NULLIF(setting::numeric, 0), 120000) / 2) INTO budget_ms FROM pg_settings WHERE name = 'statement_timeout';
    SELECT "nCaseid" INTO c FROM public."TeamRelation" GROUP BY "nCaseid" ORDER BY count(*) DESC LIMIT 1;
    IF c IS NULL THEN RAISE NOTICE 'ended: no case with members'; RETURN; END IF;
    FOR i IN 1..3 LOOP
      IF extract(epoch FROM clock_timestamp() - t_start) * 1000 + last_ms > budget_ms THEN
        RAISE NOTICE 'ended: time budget (% ms, half the statement timeout) reached: % runs skipped', budget_ms, 4 - i;
        EXIT;
      END IF;
      t0 := clock_timestamp();
      SELECT count(*) INTO n FROM public."UserMaster" u WHERE public.et_case_access_ended(u."nUserid", c);
      last_ms := round((extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric, 1);
      RAISE NOTICE 'ended: case % run %: % ended, % ms', c, i, n, last_ms;
    END LOOP;
  END $ended$;
\endif

\if :has_rt
  \if :has_ses
    \echo '== plan of one pass (first session above; last, as it may hit the statement timeout on a slow database)'
    EXPLAIN (ANALYZE, BUFFERS)
    SELECT count(*) FROM public."UserMaster" u WHERE public.rt_entry_eligible(:'probe_ses'::uuid, u."nUserid");
  \endif
\endif

COMMIT;
\echo '== done'
