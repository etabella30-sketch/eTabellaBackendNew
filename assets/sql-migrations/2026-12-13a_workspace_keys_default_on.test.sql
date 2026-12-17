-- 2026-12-13a_workspace_keys_default_on.test.sql
--
-- Scratch-database test of 2026-12-13a_workspace_keys_default_on.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-11c_reader_keys_default_on.test.sql first: the fixture is built, every
--     migration of the roles chain up to 2026-12-11c is loaded in release order and their checks run. Helpers used from
--     those files: pg_temp.eq11a.
--   * Then this file tests:
--       PRE  the check says 'ready'; at least one active role lacks a Workspace value; a member X whose role
--            has no value for work.create_task is refused it; a stored Off (role R2, work.delete_task) and a stored
--            On are set up as an owner's choices;
--       G0   the up script in another database: refused, nothing changed;
--       U00  the up script: every active role holds a value for each of the 14 Workspace keys without an old
--            code; the values stored before are byte for byte the same; every new value is On; inactive roles, the old-
--            code keys, every other key, the case values and the person / team changes are untouched; X now allowed;
--            R2's members still refused delete_task; the check says 'applied';
--       U01  a second run changes nothing;
--       U02  a role made after the script, then the script again: nothing is added for it;
--       D1   one new value changed afterwards (a choice) and the rollback: that value stays, every other new value goes,
--            the rest is as before U00; the check says 'ready';
--       D2   the rollback again: nothing changed;
--       D3   the up script again: 'applied'.
--   * Expected ERROR lines are announced with \echo before each refused load.

\set ON_ERROR_STOP on
\ir 2026-12-11c_reader_keys_default_on.test.sql

SET client_min_messages = notice;

-- The state the scripts may change, and the state they must not.
CREATE FUNCTION pg_temp.grants13a() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"), ''))
    FROM public."RoleCatalogueGrant" g $$;
CREATE FUNCTION pg_temp.rest13a() RETURNS text LANGUAGE sql AS $$
  SELECT md5(concat_ws('#',
    (SELECT md5(COALESCE(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder", c."cKey"), '')) FROM public."PermissionCatalogue" c),
    (SELECT md5(COALESCE(string_agg(to_jsonb(k)::text, '|' ORDER BY k::text), '')) FROM public."CaseRoleCatalogueGrant" k),
    (SELECT md5(COALESCE(string_agg(to_jsonb(o)::text, '|' ORDER BY o::text), '')) FROM public."UserCatalogueOverride" o),
    (SELECT md5(COALESCE(string_agg(to_jsonb(t)::text, '|' ORDER BY t::text), '')) FROM public."TeamCatalogueOverride" t),
    (SELECT md5(COALESCE(string_agg(to_jsonb(r)::text, '|' ORDER BY r."nRoleid"), '')) FROM public."RoleMaster" r),
    (SELECT md5(COALESCE(string_agg(to_jsonb(p)::text, '|' ORDER BY p::text), '')) FROM public."UserPermission" p))) $$;
-- The header's read-only check, as a function (the log table may not exist).
CREATE FUNCTION pg_temp.chk13a() RETURNS text LANGUAGE plpgsql AS $$
DECLARE n int;
BEGIN
  IF to_regclass('public."RoleGrantSeedLog"') IS NULL THEN RETURN 'ready'; END IF;
  EXECUTE 'SELECT count(*) FROM public."RoleGrantSeedLog" WHERE "cBatch" = ''2026-12-13a''' INTO n;
  RETURN CASE WHEN n > 0 THEN 'applied' ELSE 'ready' END;
END $$;
CREATE FUNCTION pg_temp.keys13a() RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(c."cKey" ORDER BY c."nOrder") FROM public."PermissionCatalogue" c
   WHERE c."cKey" LIKE 'work.%' AND c."nPMid" IS NULL $$;
CREATE FUNCTION pg_temp.missing13a() RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."RoleMaster" r CROSS JOIN unnest(pg_temp.keys13a()) k("cKey")
   WHERE r."cRStatus" = 'A'
     AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = k."cKey") $$;

CREATE TEMP TABLE t13a (k text PRIMARY KEY, v text);

-- PRE
DO $$
DECLARE x_case uuid; x_user uuid; x_role uuid; r2 uuid; r3 uuid; m2_case uuid; m2_user uuid;
BEGIN
  PERFORM pg_temp.eq11a('13a PRE workspace keys', array_length(pg_temp.keys13a(), 1), 14);
  PERFORM pg_temp.eq11a('13a PRE check', pg_temp.chk13a(), 'ready');
  IF pg_temp.missing13a() = 0 THEN RAISE EXCEPTION 'FAIL 13a PRE: every active role already holds every Workspace value'; END IF;

  -- X: a live member (not super admin) whose ONE role has no value for work.create_task and no person / team change.
  SELECT tr."nCaseid", tr."nUserid", tr."nRoleid" INTO x_case, x_user, x_role
    FROM public."TeamRelation" tr
    JOIN public."CaseMaster" cm ON cm."nCaseid" = tr."nCaseid" AND NOT COALESCE(cm."isArchived", false)
    JOIN public."RoleMaster" r ON r."nRoleid" = tr."nRoleid" AND r."cRStatus" = 'A'
    JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid" AND NOT COALESCE(u."isAdmin", false)
   WHERE tr."cStatus" = 'A'
     AND NOT public.et_case_access_ended(tr."nUserid", tr."nCaseid")
     AND (SELECT count(DISTINCT t2."nRoleid") FROM public."TeamRelation" t2
           WHERE t2."nCaseid" = tr."nCaseid" AND t2."nUserid" = tr."nUserid" AND t2."cStatus" = 'A') = 1
     AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = tr."nRoleid" AND g."cKey" LIKE 'work.%')
     AND NOT EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant" k WHERE k."nRoleid" = tr."nRoleid" AND k."cKey" LIKE 'work.%')
     AND NOT EXISTS (SELECT 1 FROM public."UserCatalogueOverride" o WHERE o."nUserid" = tr."nUserid" AND o."cKey" LIKE 'work.%')
     AND NOT EXISTS (SELECT 1 FROM public."TeamCatalogueOverride" o WHERE o."nTeamid" = tr."nTeamid" AND o."cKey" LIKE 'work.%')
   ORDER BY tr."nUserid" LIMIT 1;
  IF x_user IS NULL THEN RAISE EXCEPTION 'FAIL 13a PRE: no member X found in the fixture'; END IF;
  PERFORM pg_temp.eq11a('13a PRE X refused create_task', public.et_my_case_allows(x_case, x_user, 'work.create_task'), false);

  -- R2: another active role (not X's) with a member M2; the owner stored Off for delete_task and On for create_task.
  SELECT tr."nRoleid", tr."nCaseid", tr."nUserid" INTO r2, m2_case, m2_user
    FROM public."TeamRelation" tr
    JOIN public."CaseMaster" cm ON cm."nCaseid" = tr."nCaseid" AND NOT COALESCE(cm."isArchived", false)
    JOIN public."RoleMaster" r ON r."nRoleid" = tr."nRoleid" AND r."cRStatus" = 'A'
    JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid" AND NOT COALESCE(u."isAdmin", false)
   WHERE tr."cStatus" = 'A' AND tr."nRoleid" <> x_role
     AND NOT public.et_case_access_ended(tr."nUserid", tr."nCaseid")
     AND (SELECT count(DISTINCT t2."nRoleid") FROM public."TeamRelation" t2
           WHERE t2."nCaseid" = tr."nCaseid" AND t2."nUserid" = tr."nUserid" AND t2."cStatus" = 'A') = 1
     AND NOT EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant" k WHERE k."nRoleid" = tr."nRoleid" AND k."cKey" LIKE 'work.%')
     AND NOT EXISTS (SELECT 1 FROM public."UserCatalogueOverride" o WHERE o."nUserid" = tr."nUserid" AND o."cKey" LIKE 'work.%')
     AND NOT EXISTS (SELECT 1 FROM public."TeamCatalogueOverride" o WHERE o."nTeamid" = tr."nTeamid" AND o."cKey" LIKE 'work.%')
   ORDER BY tr."nUserid" LIMIT 1;
  IF r2 IS NULL THEN RAISE EXCEPTION 'FAIL 13a PRE: no second role R2 found in the fixture'; END IF;
  INSERT INTO public."RoleCatalogueGrant" ("nRoleid", "cKey", "bOn", "dUpdateDt")
  VALUES (r2, 'work.delete_task', false, now() - interval '1 day'), (r2, 'work.create_task', true, now() - interval '1 day')
  ON CONFLICT ("nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "dUpdateDt" = EXCLUDED."dUpdateDt";

  -- an inactive role: never touched
  SELECT r."nRoleid" INTO r3 FROM public."RoleMaster" r WHERE r."cRStatus" <> 'A' ORDER BY r."nRoleid" LIMIT 1;

  INSERT INTO t13a VALUES ('x_case', x_case::text), ('x_user', x_user::text), ('r2', r2::text),
                          ('m2_case', m2_case::text), ('m2_user', m2_user::text), ('r3', COALESCE(r3::text, '')),
                          ('missing', pg_temp.missing13a()::text),
                          ('grants', pg_temp.grants13a()), ('rest', pg_temp.rest13a()),
                          ('stored', (SELECT md5(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"))
                                        FROM public."RoleCatalogueGrant" g));
  RAISE NOTICE 'PASS 13a PRE ready; % missing values; member X refused create_task; R2 holds a stored Off and On: OK',
    pg_temp.missing13a();
END $$;

-- G0 another database name: refused, nothing changed.
\echo 'G0: loading the up script with another expected database. It must be refused: the ERROR lines below are expected.'
SET etabella.expected_database = 'etabella_tech_uuid_other';
\set ON_ERROR_STOP off
\ir 2026-12-13a_workspace_keys_default_on.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false);
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13a G0 grants', pg_temp.grants13a(), (SELECT v FROM t13a WHERE k = 'grants'));
  PERFORM pg_temp.eq11a('13a G0 rest', pg_temp.rest13a(), (SELECT v FROM t13a WHERE k = 'rest'));
  PERFORM pg_temp.eq11a('13a G0 check', pg_temp.chk13a(), 'ready');
  RAISE NOTICE 'PASS 13a G0 another database: refused, nothing changed: OK';
END $$;

-- U00 the up script.
\ir 2026-12-13a_workspace_keys_default_on.up.sql
DO $$
DECLARE n_new int; n_on int;
BEGIN
  PERFORM pg_temp.eq11a('13a U00 missing after', pg_temp.missing13a(), 0);
  PERFORM pg_temp.eq11a('13a U00 rest untouched', pg_temp.rest13a(), (SELECT v FROM t13a WHERE k = 'rest'));
  -- the values stored before: byte for byte the same
  PERFORM pg_temp.eq11a('13a U00 stored values kept',
    (SELECT md5(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey")) FROM public."RoleCatalogueGrant" g
      WHERE NOT EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l
                         WHERE l."cBatch" = '2026-12-13a' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey")),
    (SELECT v FROM t13a WHERE k = 'stored'));
  SELECT count(*), count(*) FILTER (WHERE g."bOn") INTO n_new, n_on
    FROM public."RoleGrantSeedLog" l JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = l."nRoleid" AND g."cKey" = l."cKey"
   WHERE l."cBatch" = '2026-12-13a';
  PERFORM pg_temp.eq11a('13a U00 new values = missing before', n_new, (SELECT v::int FROM t13a WHERE k = 'missing'));
  PERFORM pg_temp.eq11a('13a U00 every new value On', n_on, n_new);
  PERFORM pg_temp.eq11a('13a U00 only Workspace keys without an old code',
    (SELECT count(*)::int FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13a'
        AND NOT (l."cKey" = ANY (pg_temp.keys13a()))), 0);
  PERFORM pg_temp.eq11a('13a U00 inactive roles untouched',
    (SELECT count(*)::int FROM public."RoleGrantSeedLog" l JOIN public."RoleMaster" r ON r."nRoleid" = l."nRoleid"
      WHERE l."cBatch" = '2026-12-13a' AND r."cRStatus" <> 'A'), 0);
  PERFORM pg_temp.eq11a('13a U00 X allowed create_task', public.et_my_case_allows(
    (SELECT v::uuid FROM t13a WHERE k = 'x_case'), (SELECT v::uuid FROM t13a WHERE k = 'x_user'), 'work.create_task'), true);
  PERFORM pg_temp.eq11a('13a U00 R2 member still refused delete_task', public.et_my_case_allows(
    (SELECT v::uuid FROM t13a WHERE k = 'm2_case'), (SELECT v::uuid FROM t13a WHERE k = 'm2_user'), 'work.delete_task'), false);
  PERFORM pg_temp.eq11a('13a U00 R2 member allowed edit_task (new value)', public.et_my_case_allows(
    (SELECT v::uuid FROM t13a WHERE k = 'm2_case'), (SELECT v::uuid FROM t13a WHERE k = 'm2_user'), 'work.edit_task'), true);
  PERFORM pg_temp.eq11a('13a U00 check', pg_temp.chk13a(), 'applied');
  DELETE FROM t13a WHERE k = 'after';
  INSERT INTO t13a VALUES ('after', pg_temp.grants13a());
  RAISE NOTICE 'PASS 13a U00 the up script: % new values, all On; stored values, other tables and inactive roles untouched; applied: OK', n_new;
END $$;

-- U01 a second run changes nothing.
\ir 2026-12-13a_workspace_keys_default_on.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13a U01 grants', pg_temp.grants13a(), (SELECT v FROM t13a WHERE k = 'after'));
  PERFORM pg_temp.eq11a('13a U01 rest', pg_temp.rest13a(), (SELECT v FROM t13a WHERE k = 'rest'));
  RAISE NOTICE 'PASS 13a U01 a second run changes nothing: OK';
END $$;

-- U02 a role made after the script, then the script again: nothing added for it.
DO $$
DECLARE nr uuid;
BEGIN
  INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus") VALUES (gen_random_uuid(), 'ZZ 13a later role', 'A')
  RETURNING "nRoleid" INTO nr;
  INSERT INTO t13a VALUES ('later', nr::text);
END $$;
\ir 2026-12-13a_workspace_keys_default_on.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13a U02 later role has no value',
    (SELECT count(*)::int FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = (SELECT v::uuid FROM t13a WHERE k = 'later')), 0);
  PERFORM pg_temp.eq11a('13a U02 grants', pg_temp.grants13a(), (SELECT v FROM t13a WHERE k = 'after'));
  DELETE FROM public."RoleMaster" WHERE "nRoleid" = (SELECT v::uuid FROM t13a WHERE k = 'later');
  RAISE NOTICE 'PASS 13a U02 a role made later gets nothing from a second run: OK';
END $$;

-- D1 a new value changed afterwards stays; the rollback removes the other new values.
DO $$
DECLARE r uuid;
BEGIN
  SELECT l."nRoleid" INTO r FROM public."RoleGrantSeedLog" l
   WHERE l."cBatch" = '2026-12-13a' AND l."cKey" = 'work.save_views_and_templates' ORDER BY l."nRoleid" LIMIT 1;
  UPDATE public."RoleCatalogueGrant" SET "bOn" = false, "dUpdateDt" = now() + interval '1 second'
   WHERE "nRoleid" = r AND "cKey" = 'work.save_views_and_templates';
  INSERT INTO t13a VALUES ('choice', r::text);
END $$;
\ir 2026-12-13a_workspace_keys_default_on.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13a D1 the later choice stays', (SELECT "bOn" FROM public."RoleCatalogueGrant"
     WHERE "nRoleid" = (SELECT v::uuid FROM t13a WHERE k = 'choice') AND "cKey" = 'work.save_views_and_templates'), false);
  PERFORM pg_temp.eq11a('13a D1 everything else as before U00',
    (SELECT md5(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey")) FROM public."RoleCatalogueGrant" g
      WHERE NOT (g."nRoleid" = (SELECT v::uuid FROM t13a WHERE k = 'choice') AND g."cKey" = 'work.save_views_and_templates')),
    (SELECT v FROM t13a WHERE k = 'stored'));
  PERFORM pg_temp.eq11a('13a D1 rest', pg_temp.rest13a(), (SELECT v FROM t13a WHERE k = 'rest'));
  PERFORM pg_temp.eq11a('13a D1 check', pg_temp.chk13a(), 'ready');
  DELETE FROM t13a WHERE k = 'afterdown';
  INSERT INTO t13a VALUES ('afterdown', pg_temp.grants13a());
  RAISE NOTICE 'PASS 13a D1 the rollback: new values gone, a later choice kept, ready: OK';
END $$;

-- D2 the rollback again: nothing changed.
\ir 2026-12-13a_workspace_keys_default_on.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13a D2 grants', pg_temp.grants13a(), (SELECT v FROM t13a WHERE k = 'afterdown'));
  RAISE NOTICE 'PASS 13a D2 the rollback again: nothing changed: OK';
END $$;

-- D3 the up script again.
\ir 2026-12-13a_workspace_keys_default_on.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13a D3 check', pg_temp.chk13a(), 'applied');
  PERFORM pg_temp.eq11a('13a D3 the kept choice still Off', (SELECT "bOn" FROM public."RoleCatalogueGrant"
     WHERE "nRoleid" = (SELECT v::uuid FROM t13a WHERE k = 'choice') AND "cKey" = 'work.save_views_and_templates'), false);
  RAISE NOTICE 'PASS 13a D3 the up script again: applied, the kept choice untouched: OK';
END $$;

\echo '==== 2026-12-13a_workspace_keys_default_on: ALL PASS ===='
