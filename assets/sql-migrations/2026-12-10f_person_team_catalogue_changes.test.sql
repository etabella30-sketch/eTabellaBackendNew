-- 2026-12-10f_person_team_catalogue_changes.test.sql
--
-- Scratch-database test of 2026-12-10f_person_team_catalogue_changes.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10e_role_page_display_rules.test.sql first: the fixture is built, every
--     migration up to 2026-12-10e is loaded in release order and their checks run; the database is left with 2026-12-10e
--     loaded, the state of production before this script. Helpers used from those files: pg_temp.u, c, du, ca, call, one,
--     state, diff, mark, same, tmd5, moved10.
--   * Fixture additions (before PRE): u80 a super admin who is a member of c1 (team 11), u81 a Default User of c1 on two
--     teams (11 and 13), u82 a person in no case.
--   * Then this file tests:
--       PRE  nothing of this script exists; the header's check says 'ready';
--       G0   the up script in another database: refused, nothing changed;
--       G1   the up script while a table of its name exists without its functions: refused, nothing changed;
--       G2   the up script while one of its functions has another body: refused, nothing changed;
--       U00  the up script: exactly the four tables (empty) and the seven functions are new, nothing else differs; 'applied';
--       U01  a second run changes nothing;
--       R01  et_pm_user_catalogue: the 116 keys the case page shows without nPMid, in nShowOrder, five columns; bRole is
--            et_case_role_on of the person's role; nothing changed yet so bValue = bRole;
--       R02  its refusals: Invalid request, Not allowed (a member, a Case Admin of another case, an inactive Case Admin),
--            User not in case; a Case Admin of the case is answered;
--       W01  et_pm_user_catalogue_set: allow, deny, role (row kept inactive), role again (nothing written, no log);
--       W02  its refusals and those of the team setter and the reset: nothing written;
--       T01  team changes: Deny of the team beats the role; the person's own change beats the team; Deny wins across
--            teams; no team verdict for a super admin or a Case Admin holder; 'role' twice logs once;
--       T02  et_pm_team_catalogue: bRole of the role picked (null without a valid one), the team's change;
--       X01  et_pm_user_catalogue_reset: every active own change inactive, one 'reset-all' row; team changes untouched;
--            a second reset changes nothing;
--       N01  no body of this script deletes anything or writes a legacy table;
--       L01  every legacy table ("UserPermission", the 2026-12-08 override tables, role tables, "TeamRelation",
--            "PermissionCatalogue") is exactly as after U00 after all the writes above;
--       D1   the rollback: refused without etabella.drop_catalogue_overrides; refused when a function was changed by
--            hand; then exactly the state before U00; a second run changes nothing;
--       D2   the up script again: 'applied', empty tables.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: throw the scratch database away.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10f_person_team_catalogue_changes.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10e_role_page_display_rules.test.sql
\echo '---- 2026-12-10f_person_team_catalogue_changes: the fixture is ready (2026-12-10e test passed) ----'

-- Fixture additions.
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  (pg_temp.u(80), 'Sam', 'Super', 'sam@example.test', true, 'A'),
  (pg_temp.u(81), 'Dee', 'Double', 'dee@example.test', false, 'A'),
  (pg_temp.u(82), 'Nia', 'None', 'nia@example.test', false, 'A');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt") VALUES
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(80), pg_temp.du(), 'A', '2026-12-10'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(81), pg_temp.du(), 'A', '2026-12-10'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000013', pg_temp.u(81), pg_temp.du(), 'A', '2026-12-10');

-- Helpers. t1 / t3: teams 11 and 13 of c1; t21: team 21 of c2.
CREATE FUNCTION pg_temp.t1() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000011'::uuid $$;
CREATE FUNCTION pg_temp.t3() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000013'::uuid $$;
CREATE FUNCTION pg_temp.t21() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000021'::uuid $$;
-- uc10f(actor, person): et_pm_user_catalogue in c1, every row. us10f: et_pm_user_catalogue_set, the one row.
CREATE FUNCTION pg_temp.uc10f(actor int, person int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_pm_user_catalogue', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(person))) $$;
CREATE FUNCTION pg_temp.us10f(actor int, person int, k text, st text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_pm_user_catalogue_set', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1),
                     'nUserid', pg_temp.u(person), 'cKey', k, 'cState', st)) $$;
-- tc10f(actor, team, role): et_pm_team_catalogue in c1, every row. ts10f: et_pm_team_catalogue_set, the one row.
CREATE FUNCTION pg_temp.tc10f(actor int, team uuid, role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_pm_team_catalogue', jsonb_strip_nulls(jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1),
                      'nTeamid', team, 'nRoleid', role))) $$;
CREATE FUNCTION pg_temp.ts10f(actor int, team uuid, k text, st text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_pm_team_catalogue_set', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1),
                     'nTeamid', team, 'cKey', k, 'cState', st)) $$;
-- rs10f(actor, person): et_pm_user_catalogue_reset in c1, the one row.
CREATE FUNCTION pg_temp.rs10f(actor int, person int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_pm_user_catalogue_reset', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(person))) $$;
-- row10f(rows, key): the row of that key.
CREATE FUNCTION pg_temp.row10f(rows jsonb, k text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT e FROM jsonb_array_elements(rows) e WHERE e->>'cKey' = k $$;
-- keys10f(): the keys the case page shows without nPMid, in nShowOrder.
CREATE FUNCTION pg_temp.keys10f() RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(c."cKey" ORDER BY c."nShowOrder") FROM public."PermissionCatalogue" c WHERE c."nPMid" IS NULL AND c."bShowCase" $$;
-- n10f(table, where): rows of a table matching a condition.
CREATE FUNCTION pg_temp.n10f(p_table text, p_where text DEFAULT 'true') RETURNS int LANGUAGE plpgsql AS $$
DECLARE n int;
BEGIN
  EXECUTE format('SELECT count(*) FROM public.%I WHERE %s', p_table, p_where) INTO n;
  RETURN n;
END $$;
-- chk10f(): the header's read-only check.
CREATE FUNCTION pg_temp.chk10f() RETURNS text LANGUAGE sql AS $$
  SELECT CASE WHEN count(p.oid) = 0 AND to_regclass('public."UserCatalogueOverride"') IS NULL
                   AND to_regclass('public."UserCatalogueOverrideLog"') IS NULL AND to_regclass('public."TeamCatalogueOverride"') IS NULL
                   AND to_regclass('public."TeamCatalogueOverrideLog"') IS NULL THEN 'ready'
              WHEN count(p.oid) = 7 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) THEN 'applied'
              ELSE 'refuse' END
    FROM (VALUES ('public.et_user_catalogue_role(uuid, uuid)',          'c52ff75642950355cf0b2cdd0304b2f0'),
                 ('public.et_team_catalogue_verdict(uuid, uuid)',       'b093c1662b9af8a2d833df16b2b5c971'),
                 ('public.et_pm_user_catalogue(json, refcursor)',       'a6c3b250ac9e486cd7cfc7e154b117b3'),
                 ('public.et_pm_user_catalogue_set(json, refcursor)',   '39fe0b19460864600df668b4e119c418'),
                 ('public.et_pm_team_catalogue(json, refcursor)',       'b124062d60e1d5e46bf5d74d0c5c6f77'),
                 ('public.et_pm_team_catalogue_set(json, refcursor)',   '7e335c9f1b02f5b1fee189b77d450f1b'),
                 ('public.et_pm_user_catalogue_reset(json, refcursor)', 'd6e8f8d0a14a7dd7eafd532d2c430fc8')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) $$;
-- legacy10f(): every table this script must never write, as one hash.
CREATE FUNCTION pg_temp.legacy10f() RETURNS text LANGUAGE sql AS $$
  SELECT md5(string_agg(t || '=' || COALESCE(pg_temp.tmd5(t), '-'), '|' ORDER BY t))
    FROM unnest(ARRAY['UserPermission', 'UserPermissionOverride', 'UserPermissionOverrideLog', 'TeamPermissionOverride',
                      'TeamPermissionOverrideLog', 'RolePermission', 'RoleCatalogueGrant', 'CaseRoleCatalogueGrant',
                      'TeamRelation', 'TeamMaster', 'PermissionCatalogue', 'UserMaster']) t $$;

-- PRE
DO $$ BEGIN
  IF pg_temp.chk10f() IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'FAIL PRE check query %', pg_temp.chk10f(); END IF;
  IF cardinality(pg_temp.keys10f()) <> 116 THEN RAISE EXCEPTION 'FAIL PRE expected 116 new keys on the case page, found %', cardinality(pg_temp.keys10f()); END IF;
  IF NOT ('reader.compare_documents' = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())))
     OR 'docs.paginate' = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())) THEN
    RAISE EXCEPTION 'FAIL PRE setup: Default User in c1 should have reader.compare_documents on and docs.paginate off';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.open_preview' AND "nPMid" IS NULL AND NOT "bShowCase") THEN
    RAISE EXCEPTION 'FAIL PRE setup: docs.open_preview should be a new key hidden in a case';
  END IF;
  RAISE NOTICE 'PASS PRE nothing of 2026-12-10f exists; the check says ready: OK';
END $$;
CREATE TEMP TABLE t10f_pre AS SELECT pg_temp.state() AS st;

-- G0 another database.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10f G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10f_person_team_catalogue_changes.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10f G0', 'the up script in another database: refused, nothing changed');

-- G1 a table of its name exists without its functions (someone else's table).
CREATE TABLE public."TeamCatalogueOverride" (x int);
CALL pg_temp.mark('10f G1');
\echo 'G1: loading the up script while a table of its name exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10f_person_team_catalogue_changes.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same('10f G1', 'the up script over someone else''s table: refused, nothing changed');
DROP TABLE public."TeamCatalogueOverride";

-- G2 one of its functions exists with another body.
CREATE FUNCTION public.et_user_catalogue_role(p_case uuid, p_user uuid) RETURNS TABLE("cKey" text) LANGUAGE sql STABLE AS $fn$ SELECT 'x'::text $fn$;
CALL pg_temp.mark('10f G2');
\echo 'G2: loading the up script while one of its functions has another body. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10f_person_team_catalogue_changes.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('10f G2', 'the up script over a function of its name with another body: refused, nothing changed');
DROP FUNCTION public.et_user_catalogue_role(uuid, uuid);
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10f_pre) THEN RAISE EXCEPTION 'FAIL G2 cleanup: %', pg_temp.diff((SELECT st FROM t10f_pre), pg_temp.state()); END IF;
END $$;

-- U00 the up script.
\ir 2026-12-10f_person_team_catalogue_changes.up.sql
DO $$
DECLARE want text[]; got text[];
BEGIN
  SELECT array_agg(x ORDER BY x) INTO want FROM (
    SELECT unnest(ARRAY['TeamCatalogueOverride', 'TeamCatalogueOverrideLog', 'UserCatalogueOverride', 'UserCatalogueOverrideLog']) x
    UNION ALL
    SELECT 'function ' || to_regprocedure(s)::text
      FROM unnest(ARRAY['public.et_user_catalogue_role(uuid, uuid)', 'public.et_team_catalogue_verdict(uuid, uuid)',
                        'public.et_pm_user_catalogue(json, refcursor)', 'public.et_pm_user_catalogue_set(json, refcursor)',
                        'public.et_pm_team_catalogue(json, refcursor)', 'public.et_pm_team_catalogue_set(json, refcursor)',
                        'public.et_pm_user_catalogue_reset(json, refcursor)']) s) q;
  got := pg_temp.moved10((SELECT st FROM t10f_pre), pg_temp.state());
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL U00 what changed: % (expected %)', got, want; END IF;
  IF pg_temp.n10f('UserCatalogueOverride') + pg_temp.n10f('UserCatalogueOverrideLog') + pg_temp.n10f('TeamCatalogueOverride')
     + pg_temp.n10f('TeamCatalogueOverrideLog') <> 0 THEN RAISE EXCEPTION 'FAIL U00 a new table holds rows'; END IF;
  IF pg_temp.chk10f() IS DISTINCT FROM 'applied' THEN RAISE EXCEPTION 'FAIL U00 check query %', pg_temp.chk10f(); END IF;
  RAISE NOTICE 'PASS U00 only the four empty tables and the seven functions are new; the check says applied: OK';
END $$;
CREATE TEMP TABLE t10f_up AS SELECT pg_temp.state() AS st, pg_temp.legacy10f() AS legacy;

-- U01 a second run.
\ir 2026-12-10f_person_team_catalogue_changes.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10f_up) THEN RAISE EXCEPTION 'FAIL U01 %', pg_temp.diff((SELECT st FROM t10f_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- R01 the person dialog's rows.
DO $$
DECLARE rows jsonb := pg_temp.uc10f(0, 43); role_on text[] := public.et_case_role_on(pg_temp.c(1), pg_temp.du()); e jsonb;
BEGIN
  IF jsonb_array_length(rows) <> 116 THEN RAISE EXCEPTION 'FAIL R01 % rows', jsonb_array_length(rows); END IF;
  IF ARRAY(SELECT x->>'cKey' FROM jsonb_array_elements(rows) WITH ORDINALITY a(x, n) ORDER BY n) IS DISTINCT FROM pg_temp.keys10f() THEN
    RAISE EXCEPTION 'FAIL R01 keys or order differ from the case page';
  END IF;
  FOR e IN SELECT x FROM jsonb_array_elements(rows) x LOOP
    IF ARRAY(SELECT k FROM jsonb_object_keys(e) k ORDER BY k) IS DISTINCT FROM ARRAY['bRole', 'bValue', 'cKey', 'cOverride', 'cTeam'] THEN
      RAISE EXCEPTION 'FAIL R01 columns %', e;
    END IF;
    IF (e->>'bRole')::boolean IS DISTINCT FROM ((e->>'cKey') = ANY (role_on))
       OR (e->>'bValue')::boolean IS DISTINCT FROM (e->>'bRole')::boolean
       OR e->>'cTeam' IS NOT NULL OR e->>'cOverride' IS NOT NULL THEN
      RAISE EXCEPTION 'FAIL R01 row %', e;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS R01 116 rows in the case page order; bRole = the role''s value; no change yet: OK';
END $$;

-- R02 refusals of the read.
DO $$
DECLARE r jsonb;
BEGIN
  r := pg_temp.one('et_pm_user_catalogue', jsonb_build_object('nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(43)));
  IF r->>'value' IS DISTINCT FROM 'Invalid request' THEN RAISE EXCEPTION 'FAIL R02 no caller: %', r; END IF;
  r := pg_temp.one('et_pm_user_catalogue', jsonb_build_object('nMasterid', 'x', 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(43)));
  IF r->>'value' IS DISTINCT FROM 'Invalid request' THEN RAISE EXCEPTION 'FAIL R02 bad caller id: %', r; END IF;
  FOREACH r IN ARRAY ARRAY[pg_temp.uc10f(43, 43)->0, pg_temp.uc10f(42, 43)->0, pg_temp.uc10f(41, 43)->0] LOOP
    IF r->>'value' IS DISTINCT FROM 'Not allowed' OR (r->>'msg')::int <> -1 THEN RAISE EXCEPTION 'FAIL R02 caller refused: %', r; END IF;
  END LOOP;
  r := pg_temp.uc10f(0, 82)->0;
  IF r->>'value' IS DISTINCT FROM 'User not in case' THEN RAISE EXCEPTION 'FAIL R02 not in case: %', r; END IF;
  IF jsonb_array_length(pg_temp.uc10f(40, 43)) <> 116 THEN RAISE EXCEPTION 'FAIL R02 a Case Admin of c1 is not answered'; END IF;
  RAISE NOTICE 'PASS R02 Invalid request / Not allowed (member, other case''s admin, inactive admin) / User not in case; a Case Admin of the case is answered: OK';
END $$;

-- W01 a person's change.
DO $$
DECLARE r jsonb; k text := 'docs.paginate';
BEGIN
  r := pg_temp.us10f(40, 43, k, 'allow');
  IF (r->>'msg')::int <> 1 OR r->>'cOverride' IS DISTINCT FROM 'allow' OR (r->>'bValue')::boolean IS NOT TRUE OR r->>'cKey' <> k THEN RAISE EXCEPTION 'FAIL W01 allow: %', r; END IF;
  IF pg_temp.n10f('UserCatalogueOverride', format('"cKey" = %L AND "bActive" AND "bAllow"', k)) <> 1 THEN RAISE EXCEPTION 'FAIL W01 allow row'; END IF;
  r := pg_temp.us10f(40, 43, k, 'deny');
  IF r->>'cOverride' IS DISTINCT FROM 'deny' OR (r->>'bValue')::boolean IS NOT FALSE THEN RAISE EXCEPTION 'FAIL W01 deny: %', r; END IF;
  IF pg_temp.n10f('UserCatalogueOverride', format('"cKey" = %L', k)) <> 1 THEN RAISE EXCEPTION 'FAIL W01 deny made a second row'; END IF;
  r := pg_temp.us10f(40, 43, k, 'role');
  IF r->>'cOverride' IS NOT NULL OR (r->>'bValue')::boolean IS NOT FALSE THEN RAISE EXCEPTION 'FAIL W01 role: %', r; END IF;
  IF pg_temp.n10f('UserCatalogueOverride', format('"cKey" = %L AND NOT "bActive"', k)) <> 1 THEN RAISE EXCEPTION 'FAIL W01 role: the row is not kept inactive'; END IF;
  IF pg_temp.n10f('UserCatalogueOverrideLog') <> 3
     OR ARRAY(SELECT "cAction" FROM public."UserCatalogueOverrideLog" ORDER BY "dLogDt", "cAction") IS NULL THEN RAISE EXCEPTION 'FAIL W01 log rows %', pg_temp.n10f('UserCatalogueOverrideLog'); END IF;
  r := pg_temp.us10f(40, 43, k, 'role');
  IF (r->>'msg')::int <> 1 OR pg_temp.n10f('UserCatalogueOverrideLog') <> 3 THEN RAISE EXCEPTION 'FAIL W01 role twice wrote a log row'; END IF;
  r := pg_temp.row10f(pg_temp.uc10f(0, 43), k);
  IF r->>'cOverride' IS NOT NULL OR (r->>'bValue')::boolean IS NOT FALSE THEN RAISE EXCEPTION 'FAIL W01 read back %', r; END IF;
  IF pg_temp.n10f('UserCatalogueOverrideLog', '"cAction" = ''allow''') <> 1 OR pg_temp.n10f('UserCatalogueOverrideLog', '"cAction" = ''deny''') <> 1
     OR pg_temp.n10f('UserCatalogueOverrideLog', '"cAction" = ''role''') <> 1 THEN RAISE EXCEPTION 'FAIL W01 log actions'; END IF;
  RAISE NOTICE 'PASS W01 allow / deny / role on one row, kept inactive; role twice logs once: OK';
END $$;

-- W02 refusals of the writers: nothing written.
CALL pg_temp.mark('10f W02');
DO $$
DECLARE r jsonb;
BEGIN
  FOREACH r IN ARRAY ARRAY[pg_temp.us10f(40, 43, 'case.view_case', 'allow'), pg_temp.us10f(40, 43, 'docs.open_preview', 'allow'),
                           pg_temp.us10f(40, 43, 'no.such_key', 'allow'), pg_temp.us10f(40, 43, 'docs.paginate', 'maybe'),
                           pg_temp.one('et_pm_user_catalogue_set', jsonb_build_object('nMasterid', pg_temp.u(40), 'nCaseid', pg_temp.c(1), 'nUserid', 'x', 'cKey', 'docs.paginate', 'cState', 'allow')),
                           pg_temp.ts10f(40, pg_temp.t1(), 'case.view_case', 'deny'), pg_temp.ts10f(40, pg_temp.t1(), 'docs.open_preview', 'deny'),
                           pg_temp.one('et_pm_user_catalogue_reset', jsonb_build_object('nMasterid', pg_temp.u(40), 'nCaseid', 'x', 'nUserid', pg_temp.u(43)))] LOOP
    IF r->>'value' IS DISTINCT FROM 'Invalid request' THEN RAISE EXCEPTION 'FAIL W02 Invalid request expected: %', r; END IF;
  END LOOP;
  FOREACH r IN ARRAY ARRAY[pg_temp.us10f(43, 43, 'docs.paginate', 'allow'), pg_temp.us10f(42, 43, 'docs.paginate', 'allow'),
                           pg_temp.us10f(40, 80, 'docs.paginate', 'allow'), pg_temp.ts10f(43, pg_temp.t1(), 'docs.paginate', 'deny'),
                           pg_temp.rs10f(43, 43)] LOOP
    IF r->>'value' IS DISTINCT FROM 'Not allowed' THEN RAISE EXCEPTION 'FAIL W02 Not allowed expected: %', r; END IF;
  END LOOP;
  r := pg_temp.us10f(40, 82, 'docs.paginate', 'allow');
  IF r->>'value' IS DISTINCT FROM 'User not in case' THEN RAISE EXCEPTION 'FAIL W02 not in case: %', r; END IF;
  r := pg_temp.ts10f(40, pg_temp.t21(), 'docs.paginate', 'deny');
  IF r->>'value' IS DISTINCT FROM 'Team not in case' THEN RAISE EXCEPTION 'FAIL W02 team of another case: %', r; END IF;
  r := pg_temp.tc10f(40, pg_temp.t21(), NULL)->0;
  IF r->>'value' IS DISTINCT FROM 'Team not in case' THEN RAISE EXCEPTION 'FAIL W02 team read of another case: %', r; END IF;
  r := pg_temp.tc10f(43, pg_temp.t1(), NULL)->0;
  IF r->>'value' IS DISTINCT FROM 'Not allowed' THEN RAISE EXCEPTION 'FAIL W02 team read by a member: %', r; END IF;
END $$;
CALL pg_temp.same('10f W02', 'legacy, hidden or unknown key, bad state or id: Invalid request; own / other case''s admin / super admin target: Not allowed; User not in case; Team not in case');

-- T01 team changes.
DO $$
DECLARE r jsonb; k text := 'reader.compare_documents'; logs int;
BEGIN
  r := pg_temp.ts10f(40, pg_temp.t1(), k, 'deny');
  IF (r->>'msg')::int <> 1 OR r->>'cOverride' IS DISTINCT FROM 'deny'
     OR (r->>'nMembers')::int <> (SELECT count(DISTINCT "nUserid") FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nTeamid" = pg_temp.t1()) THEN
    RAISE EXCEPTION 'FAIL T01 team deny: %', r;
  END IF;
  r := pg_temp.row10f(pg_temp.uc10f(0, 43), k);
  IF (r->>'bRole')::boolean IS NOT TRUE OR r->>'cTeam' IS DISTINCT FROM 'deny' OR (r->>'bValue')::boolean IS NOT FALSE THEN RAISE EXCEPTION 'FAIL T01 team deny beats the role: %', r; END IF;
  IF pg_temp.row10f(pg_temp.uc10f(0, 40), k)->>'cTeam' IS NOT NULL THEN RAISE EXCEPTION 'FAIL T01 a Case Admin holder got the team verdict'; END IF;
  IF pg_temp.row10f(pg_temp.uc10f(0, 80), k)->>'cTeam' IS NOT NULL THEN RAISE EXCEPTION 'FAIL T01 a super admin got the team verdict'; END IF;
  r := pg_temp.us10f(40, 43, k, 'allow');
  IF (r->>'bValue')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'FAIL T01 own allow beats team deny: %', r; END IF;
  r := pg_temp.row10f(pg_temp.uc10f(0, 43), k);
  IF r->>'cOverride' IS DISTINCT FROM 'allow' OR r->>'cTeam' IS DISTINCT FROM 'deny' OR (r->>'bValue')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'FAIL T01 read back %', r; END IF;
  PERFORM pg_temp.ts10f(40, pg_temp.t3(), k, 'allow');
  r := pg_temp.row10f(pg_temp.uc10f(0, 81), k);
  IF r->>'cTeam' IS DISTINCT FROM 'deny' OR (r->>'bValue')::boolean IS NOT FALSE THEN RAISE EXCEPTION 'FAIL T01 deny wins across teams: %', r; END IF;
  PERFORM pg_temp.ts10f(40, pg_temp.t1(), k, 'role');
  r := pg_temp.row10f(pg_temp.uc10f(0, 81), k);
  IF r->>'cTeam' IS DISTINCT FROM 'allow' OR (r->>'bValue')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'FAIL T01 after team 11 back to role: %', r; END IF;
  r := pg_temp.row10f(pg_temp.uc10f(0, 43), k);
  IF r->>'cTeam' IS NOT NULL OR r->>'cOverride' IS DISTINCT FROM 'allow' THEN RAISE EXCEPTION 'FAIL T01 u43 after team back to role: %', r; END IF;
  logs := pg_temp.n10f('TeamCatalogueOverrideLog');
  PERFORM pg_temp.ts10f(40, pg_temp.t1(), k, 'role');
  IF pg_temp.n10f('TeamCatalogueOverrideLog') <> logs THEN RAISE EXCEPTION 'FAIL T01 role twice logged again'; END IF;
  IF logs <> 3 THEN RAISE EXCEPTION 'FAIL T01 % team log rows (expected 3)', logs; END IF;
  RAISE NOTICE 'PASS T01 team deny beats the role; own change beats the team; deny wins across teams; no verdict for super admin or Case Admin; role twice logs once: OK';
END $$;

-- T02 the team dialog's rows.
DO $$
DECLARE rows jsonb; role_on text[] := public.et_case_role_on(pg_temp.c(1), pg_temp.du()); e jsonb;
BEGIN
  rows := pg_temp.tc10f(40, pg_temp.t1(), pg_temp.du());
  IF jsonb_array_length(rows) <> 116 THEN RAISE EXCEPTION 'FAIL T02 % rows', jsonb_array_length(rows); END IF;
  FOR e IN SELECT x FROM jsonb_array_elements(rows) x LOOP
    IF (e->>'bRole')::boolean IS DISTINCT FROM ((e->>'cKey') = ANY (role_on)) OR e->>'cOverride' IS NOT NULL THEN RAISE EXCEPTION 'FAIL T02 team 11 row %', e; END IF;
  END LOOP;
  rows := pg_temp.tc10f(40, pg_temp.t3(), NULL);
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) x WHERE x->>'bRole' IS NOT NULL) THEN RAISE EXCEPTION 'FAIL T02 bRole without a role'; END IF;
  IF pg_temp.row10f(rows, 'reader.compare_documents')->>'cOverride' IS DISTINCT FROM 'allow' THEN RAISE EXCEPTION 'FAIL T02 team 13 change'; END IF;
  rows := pg_temp.tc10f(40, NULL, pg_temp.du());
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) x WHERE x->>'cOverride' IS NOT NULL OR x->>'bRole' IS NULL) THEN RAISE EXCEPTION 'FAIL T02 a team not created yet'; END IF;
  rows := pg_temp.tc10f(40, pg_temp.t1(), 'b0000000-0000-4000-8000-00000000dead'::uuid);
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(rows) x WHERE x->>'bRole' IS NOT NULL) THEN RAISE EXCEPTION 'FAIL T02 an unknown role'; END IF;
  RAISE NOTICE 'PASS T02 team rows: bRole of the role picked (null without a valid role), the team''s change: OK';
END $$;

-- X01 reset to role.
DO $$
DECLARE r jsonb; team_rows text := pg_temp.tmd5('TeamCatalogueOverride'); logs int;
BEGIN
  PERFORM pg_temp.us10f(40, 43, 'docs.paginate', 'deny');
  IF pg_temp.n10f('UserCatalogueOverride', format('"nUserid" = %L AND "bActive"', pg_temp.u(43))) <> 2 THEN RAISE EXCEPTION 'FAIL X01 setup'; END IF;
  logs := pg_temp.n10f('UserCatalogueOverrideLog');
  r := pg_temp.rs10f(40, 43);
  IF (r->>'msg')::int <> 1 OR (r->>'nCleared')::int <> 2 THEN RAISE EXCEPTION 'FAIL X01 reset: %', r; END IF;
  IF pg_temp.n10f('UserCatalogueOverride', format('"nUserid" = %L AND "bActive"', pg_temp.u(43))) <> 0 THEN RAISE EXCEPTION 'FAIL X01 active rows left'; END IF;
  IF pg_temp.n10f('UserCatalogueOverrideLog') <> logs + 1
     OR pg_temp.n10f('UserCatalogueOverrideLog', '"cAction" = ''reset-all'' AND "cKey" IS NULL') <> 1 THEN RAISE EXCEPTION 'FAIL X01 log'; END IF;
  IF pg_temp.tmd5('TeamCatalogueOverride') IS DISTINCT FROM team_rows THEN RAISE EXCEPTION 'FAIL X01 team changes touched'; END IF;
  r := pg_temp.rs10f(40, 43);
  IF (r->>'nCleared')::int <> 0 OR pg_temp.n10f('UserCatalogueOverrideLog') <> logs + 1 THEN RAISE EXCEPTION 'FAIL X01 second reset: %', r; END IF;
  RAISE NOTICE 'PASS X01 reset: own changes inactive, one reset-all row, team changes untouched; a second reset changes nothing: OK';
END $$;

-- N01 no delete, no legacy table written.
DO $$
DECLARE s text;
BEGIN
  FOREACH s IN ARRAY ARRAY['public.et_user_catalogue_role(uuid, uuid)', 'public.et_team_catalogue_verdict(uuid, uuid)',
                           'public.et_pm_user_catalogue(json, refcursor)', 'public.et_pm_user_catalogue_set(json, refcursor)',
                           'public.et_pm_team_catalogue(json, refcursor)', 'public.et_pm_team_catalogue_set(json, refcursor)',
                           'public.et_pm_user_catalogue_reset(json, refcursor)'] LOOP
    IF pg_temp.src(s) ~* '\mdelete\M|\mtruncate\M|\mdrop\M' THEN RAISE EXCEPTION 'FAIL N01 % deletes', s; END IF;
    IF pg_temp.src(s) ~ '"(UserPermission|UserPermissionOverride|UserPermissionOverrideLog|TeamPermissionOverride|RolePermission|RoleCatalogueGrant|CaseRoleCatalogueGrant)"' THEN
      RAISE EXCEPTION 'FAIL N01 % names a legacy table', s;
    END IF;
  END LOOP;
  RAISE NOTICE 'PASS N01 no body deletes anything or names a legacy table: OK';
END $$;

-- L01 legacy tables after every write above.
DO $$ BEGIN
  IF pg_temp.legacy10f() IS DISTINCT FROM (SELECT legacy FROM t10f_up) THEN RAISE EXCEPTION 'FAIL L01 a legacy table changed'; END IF;
  RAISE NOTICE 'PASS L01 every legacy table is as after U00: OK';
END $$;

-- D1 the rollback.
CALL pg_temp.mark('10f D1a');
\echo 'D1a: loading the down script without etabella.drop_catalogue_overrides. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10f_person_team_catalogue_changes.down.sql
\set ON_ERROR_STOP on
\echo 'D1a: end of the expected ERROR lines.'
CALL pg_temp.same('10f D1a', 'down without the drop setting: refused, nothing changed');
SELECT set_config('etabella.drop_catalogue_overrides', 'yes', false) AS drop_setting;
CALL pg_temp.mark('10f D1b', 'public.et_pm_team_catalogue(json, refcursor)');
\echo 'D1b: loading the down script after a function was changed by hand. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10f_person_team_catalogue_changes.down.sql
\set ON_ERROR_STOP on
\echo 'D1b: end of the expected ERROR lines.'
CALL pg_temp.same('10f D1b', 'down after a function was changed by hand: refused, nothing changed');
\ir 2026-12-10f_person_team_catalogue_changes.down.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10f_pre) THEN RAISE EXCEPTION 'FAIL D1 not the state before U00: %', pg_temp.diff((SELECT st FROM t10f_pre), pg_temp.state()); END IF;
  IF pg_temp.chk10f() IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'FAIL D1 check query %', pg_temp.chk10f(); END IF;
END $$;
\ir 2026-12-10f_person_team_catalogue_changes.down.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10f_pre) THEN RAISE EXCEPTION 'FAIL D1 second down changed something'; END IF;
  RAISE NOTICE 'PASS D1 refused without the setting or after a hand change; then exactly the state before U00; a second down changes nothing: OK';
END $$;
SELECT set_config('etabella.drop_catalogue_overrides', '', false) AS drop_setting;

-- D2 the up script again.
\ir 2026-12-10f_person_team_catalogue_changes.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10f_up) THEN RAISE EXCEPTION 'FAIL D2 not as after U00: %', pg_temp.diff((SELECT st FROM t10f_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D2 up after the rollback: the same state as after U00: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-10f_person_team_catalogue_changes (PRE G0 G1 G2 U00 U01 R01 R02 W01 W02 T01 T02 X01 N01 L01 D1 D2): OK'
