-- 2026-12-09b_teamsetup_changed_rows.test.sql
--
-- Scratch-database test of 2026-12-09b_teamsetup_changed_rows.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). The guard is the one of 2026-12-08d_team_permission_override.test.sql, which this file loads
--     first: that test builds the fixture, loads every migration up to 2026-12-08d in release order, runs its own
--     checks and leaves the database migrated. This file then tests:
--       P0   the PREVIOUS body (the defect): one person moved = every member row of the case rewritten; the end states
--            of a move, of a call that changes nothing, of an added member and of a removed member are recorded;
--       G0   the up script with etabella.expected_database naming another database: refused;
--       G1   the up script over a foreign body of et_admin_case_teamsetup: refused, the body kept;
--       U01  the up script: one hash, no other function and no row changed; a second run changes nothing;
--       T1   one person moved: ONE row written, the end state the same as with the previous body;
--       T2   a call that changes nothing: NO row written, the same end state;
--       T3   a member added: one row inserted, no existing row written, the same end state;
--       T4   a member removed: no remaining row written, the same end state;
--       T5   a move and the move back, kept: each writes one row, the person is on the team asked, answer msg 1;
--       D1   the rollback: the previous body back, no row changed;
--       D2   the up script again: the same hash.
--   * How writes are counted: a row trigger on "TeamRelation" in the test's own schema t9b notes every INSERT and UPDATE
--     (the stand-in for rt_entry_team_after, the trigger that made the defect slow in production).
--   * How end states are compared: P0 and T1-T4 run each call in a sub-transaction that is rolled back, so both bodies
--     start from the same rows. Every table of the public schema is compared row by row; of "TeamRelation" and
--     "UserPermission" the generated id and the time columns are left out (a new row gets a new id and now()).
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-09b_teamsetup_changed_rows.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-08d_team_permission_override.test.sql
\echo '---- 2026-12-09b_teamsetup_changed_rows: the fixture is ready (2026-12-08d test passed) ----'

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The write counter (outside the public schema, so the state helpers of the fixture do not see it).
CREATE SCHEMA t9b;
CREATE TABLE t9b.fired (n bigserial PRIMARY KEY, op text NOT NULL, u uuid);
CREATE FUNCTION t9b.note() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN INSERT INTO t9b.fired (op, u) VALUES (TG_OP, NEW."nUserid"); RETURN NEW; END $$;
CREATE TRIGGER t9b_note AFTER INSERT OR UPDATE ON public."TeamRelation" FOR EACH ROW EXECUTE FUNCTION t9b.note();

-- snap9(): the rows of every public table; "TeamRelation" and "UserPermission" without id and time columns.
CREATE FUNCTION pg_temp.snap9() RETURNS jsonb LANGUAGE sql AS $$
  SELECT (pg_temp.snap() - 'TeamRelation' - 'UserPermission')
      || jsonb_build_object(
           'TeamRelation', (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), ''))
                              FROM (SELECT tr."nCaseid", tr."nTeamid", tr."nUserid", tr."nRoleid", tr."cStatus" FROM public."TeamRelation" tr) x),
           'UserPermission', (SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), ''))
                                FROM (SELECT up."nCaseid", up."nPMid", up."nUserid", up."cType" FROM public."UserPermission" up) x)) $$;
CREATE FUNCTION pg_temp.diff9(a jsonb, b jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(DISTINCT k, ', ') FROM (
    SELECT e.key AS k FROM jsonb_each(a) e WHERE e.value IS DISTINCT FROM b->e.key
    UNION ALL SELECT e.key FROM jsonb_each(b) e WHERE e.value IS DISTINCT FROM a->e.key) x $$;

-- j9(user, team): jUsers as the screen sends it: every member of c1 on their own team, the given user on the given team.
CREATE FUNCTION pg_temp.j9(p_user uuid DEFAULT NULL, p_team uuid DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('u', m.u, 't', CASE WHEN m.u = p_user THEN p_team ELSE m.t END)), '[]'::jsonb)
    FROM (SELECT tr."nUserid" AS u, (array_agg(tr."nTeamid" ORDER BY tr."nTeamid"))[1] AS t
            FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" IS NOT NULL GROUP BY tr."nUserid") m $$;
-- need9(j): the member rows of c1 whose team is not the one j asks for (the rows a call has to write).
CREATE FUNCTION pg_temp.need9(j jsonb) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."TeamRelation" tr JOIN jsonb_to_recordset(j) AS x(u uuid, t uuid) ON x.u = tr."nUserid"
   WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nTeamid" IS DISTINCT FROM x.t $$;
-- named9(j): the member rows of c1 that j names at all (what the previous body rewrote).
CREATE FUNCTION pg_temp.named9(j jsonb) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."TeamRelation" tr JOIN jsonb_to_recordset(j) AS x(u uuid, t uuid) ON x.u = tr."nUserid"
   WHERE tr."nCaseid" = pg_temp.c(1) $$;
-- try9(j): the call in a sub-transaction that is rolled back: the end state and the rows written.
CREATE FUNCTION pg_temp.try9(j jsonb, OUT st jsonb, OUT upd int, OUT ins int) LANGUAGE plpgsql AS $$
DECLARE mark bigint := COALESCE((SELECT max(n) FROM t9b.fired), 0);
BEGIN
  BEGIN
    PERFORM pg_temp.teamsetup(j);
    st := pg_temp.snap9();
    SELECT count(*) FILTER (WHERE f.op = 'UPDATE'), count(*) FILTER (WHERE f.op = 'INSERT') INTO upd, ins FROM t9b.fired f WHERE f.n > mark;
    RAISE EXCEPTION USING ERRCODE = 'T9B00', MESSAGE = 'undo';
  EXCEPTION WHEN SQLSTATE 'T9B00' THEN NULL;
  END;
END $$;
-- run9(j): the call, kept: the rows written.
CREATE FUNCTION pg_temp.run9(j jsonb, OUT upd int, OUT ins int) LANGUAGE plpgsql AS $$
DECLARE mark bigint := COALESCE((SELECT max(n) FROM t9b.fired), 0);
BEGIN
  PERFORM pg_temp.teamsetup(j);
  SELECT count(*) FILTER (WHERE f.op = 'UPDATE'), count(*) FILTER (WHERE f.op = 'INSERT') INTO upd, ins FROM t9b.fired f WHERE f.n > mark;
END $$;

-- The people of the test: a member of c1 with one row who is no Case Admin and no super admin, another team of c1 for
-- them, and a user who is not in c1.
CREATE TEMP TABLE t9b_pick AS
SELECT m.u AS mover, m.t AS home,
       (SELECT min(tm."nTeamid"::text)::uuid FROM public."TeamMaster" tm WHERE tm."nCaseid" = pg_temp.c(1) AND tm."nTeamid" <> m.t) AS dest,
       (SELECT min(um."nUserid"::text)::uuid FROM public."UserMaster" um
         WHERE NOT COALESCE(um."isAdmin", false)
           AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" x WHERE x."nCaseid" = pg_temp.c(1) AND x."nUserid" = um."nUserid")) AS outsider
  FROM (SELECT tr."nUserid" AS u, min(tr."nTeamid"::text)::uuid AS t FROM public."TeamRelation" tr
         WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" IS NOT NULL
         GROUP BY tr."nUserid"
        HAVING count(*) = 1 AND bool_and(public.et_role_base(tr."nRoleid") IS DISTINCT FROM pg_temp.ca())
         ORDER BY tr."nUserid"::text LIMIT 1) m
 WHERE NOT EXISTS (SELECT 1 FROM public."UserMaster" sa WHERE sa."nUserid" = m.u AND sa."isAdmin");
DO $$
DECLARE p record;
BEGIN
  SELECT * INTO p FROM t9b_pick;
  IF p.mover IS NULL OR p.home IS NULL OR p.dest IS NULL OR p.outsider IS NULL THEN RAISE EXCEPTION 'setup: the fixture has no mover, second team or outsider: %', row_to_json(p); END IF;
  IF pg_temp.named9(pg_temp.j9()) < 3 THEN RAISE EXCEPTION 'setup: c1 needs at least 3 member rows, has %', pg_temp.named9(pg_temp.j9()); END IF;
  IF pg_temp.need9(pg_temp.j9()) <> 0 THEN RAISE EXCEPTION 'setup: a call that names every member on their own team must need no write, needs %', pg_temp.need9(pg_temp.j9()); END IF;
END $$;
-- The four calls of the test.
CREATE TEMP TABLE t9b_call AS
SELECT 'move'::text AS k, pg_temp.j9(p.mover, p.dest) AS j FROM t9b_pick p
UNION ALL SELECT 'same', pg_temp.j9() FROM t9b_pick p
UNION ALL SELECT 'add', pg_temp.j9() || jsonb_build_array(jsonb_build_object('u', p.outsider, 't', p.home)) FROM t9b_pick p
UNION ALL SELECT 'remove', (SELECT jsonb_agg(e) FROM jsonb_array_elements(pg_temp.j9()) e WHERE e->>'u' <> p.mover::text) FROM t9b_pick p;

-- P0 the previous body: what it writes, and the end state of each call.
CREATE TEMP TABLE t9b_old AS
SELECT c.k, c.j, pg_temp.need9(c.j) AS need, pg_temp.named9(c.j) AS named, r.st, r.upd, r.ins
  FROM t9b_call c CROSS JOIN LATERAL pg_temp.try9(c.j) r;
DO $$
DECLARE o record;
BEGIN
  IF pg_temp.h('public.et_admin_case_teamsetup(json, refcursor)') <> 'dfa8415343e38db907ca4919cc0e7f08' THEN RAISE EXCEPTION 'setup: et_admin_case_teamsetup does not hold the 2026-12-08d body'; END IF;
  FOR o IN SELECT * FROM t9b_old LOOP
    IF o.upd <> o.named THEN RAISE EXCEPTION 'FAIL P0 % the previous body wrote % rows, expected every named row (%)', o.k, o.upd, o.named; END IF;
  END LOOP;
  SELECT * INTO o FROM t9b_old WHERE k = 'move';
  IF o.need <> 1 OR o.upd <= o.need THEN RAISE EXCEPTION 'FAIL P0 move: need %, written %', o.need, o.upd; END IF;
  RAISE NOTICE 'PASS P0 the previous body (the defect): one person moved, % rows written where 1 was needed; a call that changes nothing wrote % rows: OK',
    o.upd, (SELECT upd FROM t9b_old WHERE k = 'same');
END $$;

CREATE TEMP TABLE t9b_pre AS SELECT pg_temp.state() AS st;

-- G0 another database named: refused.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09b_teamsetup_changed_rows.up.sql
ROLLBACK;
\set ON_ERROR_STOP on
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9b_pre) THEN RAISE EXCEPTION 'FAIL G0 the refused load changed something: %', pg_temp.diff((SELECT st FROM t9b_pre), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS G0 wrong database: refused, nothing changed: OK';
END $$;

-- G1 a foreign body: refused, the foreign body kept.
CALL pg_temp.mark('G1', 'public.et_admin_case_teamsetup(json, refcursor)');
\echo 'G1: loading the up script over a hand-edited et_admin_case_teamsetup. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09b_teamsetup_changed_rows.up.sql
ROLLBACK;
\set ON_ERROR_STOP on
CALL pg_temp.same('G1', 'a foreign body of et_admin_case_teamsetup: refused, the body kept');

-- U01 the up script.
\ir 2026-12-09b_teamsetup_changed_rows.up.sql
DO $$
DECLARE a jsonb := (SELECT st FROM t9b_pre); b jsonb := pg_temp.state();
BEGIN
  IF pg_temp.h('public.et_admin_case_teamsetup(json, refcursor)') <> '32417f740ea6f5f8f36878942712a7fd' THEN
    RAISE EXCEPTION 'FAIL U01 hash %', pg_temp.h('public.et_admin_case_teamsetup(json, refcursor)'); END IF;
  IF pg_temp.diff(a, b) IS DISTINCT FROM 'bodies:et_admin_case_teamsetup(json,refcursor)' THEN RAISE EXCEPTION 'FAIL U01 changed: %', pg_temp.diff(a, b); END IF;
END $$;
CREATE TEMP TABLE t9b_up AS SELECT pg_temp.state() AS st;
\ir 2026-12-09b_teamsetup_changed_rows.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9b_up) THEN RAISE EXCEPTION 'FAIL U01 the second run changed something: %', pg_temp.diff((SELECT st FROM t9b_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS U01 up: the new body, no other function and no row changed; a second run changes nothing: OK';
END $$;

-- T1-T4 the new body: the rows written, and the same end state as the previous body.
CREATE TEMP TABLE t9b_new AS
SELECT c.k, pg_temp.need9(c.j) AS need, r.st, r.upd, r.ins FROM t9b_call c CROSS JOIN LATERAL pg_temp.try9(c.j) r;
DO $$
DECLARE o record; n record; label text;
BEGIN
  FOR o IN SELECT * FROM t9b_old ORDER BY CASE k WHEN 'move' THEN 1 WHEN 'same' THEN 2 WHEN 'add' THEN 3 ELSE 4 END LOOP
    SELECT * INTO STRICT n FROM t9b_new WHERE k = o.k;
    label := CASE o.k WHEN 'move' THEN 'T1 one person moved' WHEN 'same' THEN 'T2 a call that changes nothing'
                      WHEN 'add' THEN 'T3 a member added' ELSE 'T4 a member removed' END;
    IF n.need <> o.need THEN RAISE EXCEPTION 'FAIL % setup: need % then %', label, o.need, n.need; END IF;
    IF n.upd <> n.need THEN RAISE EXCEPTION 'FAIL % % rows written, % needed', label, n.upd, n.need; END IF;
    IF n.ins <> o.ins THEN RAISE EXCEPTION 'FAIL % % rows inserted, the previous body inserted %', label, n.ins, o.ins; END IF;
    IF n.st IS DISTINCT FROM o.st THEN RAISE EXCEPTION 'FAIL % the end state differs from the previous body in: %', label, pg_temp.diff9(o.st, n.st); END IF;
    IF o.k = 'move' AND n.upd <> 1 THEN RAISE EXCEPTION 'FAIL T1 % rows written', n.upd; END IF;
    IF o.k IN ('same', 'add', 'remove') AND n.upd <> 0 THEN RAISE EXCEPTION 'FAIL % % rows written', label, n.upd; END IF;
    IF o.k = 'add' AND n.ins <> 1 THEN RAISE EXCEPTION 'FAIL T3 % rows inserted', n.ins; END IF;
    RAISE NOTICE 'PASS %: % row(s) written (before: %), % inserted, the end state as with the previous body: OK', label, n.upd, o.upd, n.ins;
  END LOOP;
END $$;

-- T5 a move and the move back, kept.
DO $$
DECLARE p record; r record;
BEGIN
  SELECT * INTO p FROM t9b_pick;
  SELECT * INTO r FROM pg_temp.run9(pg_temp.j9(p.mover, p.dest));
  IF r.upd <> 1 OR r.ins <> 0 THEN RAISE EXCEPTION 'FAIL T5 move: % written, % inserted', r.upd, r.ins; END IF;
  IF (SELECT array_agg(tr."nTeamid") FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = p.mover) IS DISTINCT FROM ARRAY[p.dest] THEN
    RAISE EXCEPTION 'FAIL T5 the person is not on the team asked'; END IF;
  SELECT * INTO r FROM pg_temp.run9(pg_temp.j9(p.mover, p.home));
  IF r.upd <> 1 OR r.ins <> 0 THEN RAISE EXCEPTION 'FAIL T5 move back: % written, % inserted', r.upd, r.ins; END IF;
  IF (SELECT array_agg(tr."nTeamid") FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) AND tr."nUserid" = p.mover) IS DISTINCT FROM ARRAY[p.home] THEN
    RAISE EXCEPTION 'FAIL T5 the person is not back on the first team'; END IF;
  RAISE NOTICE 'PASS T5 a move and the move back, kept: one row written each, the person on the team asked, answer msg 1: OK';
END $$;

-- D1 the rollback, D2 the up script again.
CREATE TEMP TABLE t9b_d AS SELECT pg_temp.state() AS st;
\ir 2026-12-09b_teamsetup_changed_rows.down.sql
DO $$
DECLARE a jsonb := (SELECT st FROM t9b_d); b jsonb := pg_temp.state();
BEGIN
  IF pg_temp.h('public.et_admin_case_teamsetup(json, refcursor)') <> 'dfa8415343e38db907ca4919cc0e7f08' THEN RAISE EXCEPTION 'FAIL D1 hash %', pg_temp.h('public.et_admin_case_teamsetup(json, refcursor)'); END IF;
  IF pg_temp.diff(a, b) IS DISTINCT FROM 'bodies:et_admin_case_teamsetup(json,refcursor)' THEN RAISE EXCEPTION 'FAIL D1 changed: %', pg_temp.diff(a, b); END IF;
  RAISE NOTICE 'PASS D1 the rollback: the previous body back, no other function and no row changed: OK';
END $$;
\ir 2026-12-09b_teamsetup_changed_rows.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t9b_d) THEN RAISE EXCEPTION 'FAIL D2 not the state before the rollback: %', pg_temp.diff((SELECT st FROM t9b_d), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hash, no row changed: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-09b_teamsetup_changed_rows (P0 G0 G1 U01 T1 T2 T3 T4 T5 D1 D2)'
