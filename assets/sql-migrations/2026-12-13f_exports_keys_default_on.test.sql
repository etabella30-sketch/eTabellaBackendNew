-- 2026-12-13f_exports_keys_default_on.test.sql
--
-- Scratch-database test of 2026-12-13f_exports_keys_default_on.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (a throwaway local Postgres).
--     This file loads 2026-12-13e_presentation_keys_default_on.test.sql first: the fixture is built, every migration
--     of the roles chain up to 2026-12-13e is loaded in release order and their checks run (13e ends applied). Helpers
--     used from those files: pg_temp.eq11a.
--   * Then this file tests:
--       PRE  the check says 'ready'; at least one active role lacks an Exports and outputs value; a member X whose role
--            has no value for the 15 keys is refused open_outputs and delete_all_outputs; a stored Off (role R2,
--            exp.delete_output) and a stored On are set up as an owner's choices;
--       G0   the up script in another database: refused, nothing changed;
--       U00  the up script: every active role holds a value for each of the 15 keys; the values stored before (13e's
--            included) are byte for byte the same; every new value is On; inactive roles, every other key, the case
--            values and the person / team changes are untouched; X now allowed; R2's members still refused
--            delete_output; 'applied';
--       U01  a second run changes nothing;
--       U02  a role made after the script, then the script again: nothing is added for it;
--       D1   one new value changed afterwards (a choice) and the rollback: that value stays, every other new value
--            goes, the rest is as before U00 (13e's batch and log table kept); the check says 'ready';
--       D2   the rollback again: nothing changed;
--       D3   the up script again: 'applied'.
--   * Expected ERROR lines are announced with \echo before each refused load.

\set ON_ERROR_STOP on
\ir 2026-12-13e_presentation_keys_default_on.test.sql

SET client_min_messages = notice;

CREATE FUNCTION pg_temp.grants13f() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"), ''))
    FROM public."RoleCatalogueGrant" g $$;
CREATE FUNCTION pg_temp.rest13f() RETURNS text LANGUAGE sql AS $$
  SELECT md5(concat_ws('#',
    (SELECT md5(COALESCE(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder", c."cKey"), '')) FROM public."PermissionCatalogue" c),
    (SELECT md5(COALESCE(string_agg(to_jsonb(k)::text, '|' ORDER BY k::text), '')) FROM public."CaseRoleCatalogueGrant" k),
    (SELECT md5(COALESCE(string_agg(to_jsonb(o)::text, '|' ORDER BY o::text), '')) FROM public."UserCatalogueOverride" o),
    (SELECT md5(COALESCE(string_agg(to_jsonb(t)::text, '|' ORDER BY t::text), '')) FROM public."TeamCatalogueOverride" t),
    (SELECT md5(COALESCE(string_agg(to_jsonb(r)::text, '|' ORDER BY r."nRoleid"), '')) FROM public."RoleMaster" r),
    (SELECT md5(COALESCE(string_agg(to_jsonb(p)::text, '|' ORDER BY p::text), '')) FROM public."UserPermission" p),
    (SELECT md5(COALESCE(string_agg(to_jsonb(l)::text, '|' ORDER BY l::text), '')) FROM public."RoleGrantSeedLog" l
      WHERE l."cBatch" <> '2026-12-13f'))) $$;
CREATE FUNCTION pg_temp.chk13f() RETURNS text LANGUAGE plpgsql AS $$
DECLARE n int;
BEGIN
  IF to_regclass('public."RoleGrantSeedLog"') IS NULL THEN RETURN 'ready'; END IF;
  EXECUTE 'SELECT count(*) FROM public."RoleGrantSeedLog" WHERE "cBatch" = ''2026-12-13f''' INTO n;
  RETURN CASE WHEN n > 0 THEN 'applied' ELSE 'ready' END;
END $$;
CREATE FUNCTION pg_temp.keys13f() RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(c."cKey" ORDER BY c."nOrder") FROM public."PermissionCatalogue" c
   WHERE c."cKey" IN ('exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index', 'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index', 'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output', 'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs') AND c."nPMid" IS NULL $$;
CREATE FUNCTION pg_temp.missing13f() RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM public."RoleMaster" r CROSS JOIN unnest(pg_temp.keys13f()) k("cKey")
   WHERE r."cRStatus" = 'A'
     AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = k."cKey") $$;
CREATE FUNCTION pg_temp.card13f(p text) RETURNS boolean LANGUAGE sql AS $$
  SELECT p LIKE 'exp.%' $$;

CREATE TEMP TABLE t13f (k text PRIMARY KEY, v text);

-- PRE
DO $$
DECLARE x_case uuid; x_user uuid; x_role uuid; r2 uuid; r3 uuid; m2_case uuid; m2_user uuid;
BEGIN
  PERFORM pg_temp.eq11a('13f PRE Exports and outputs keys', array_length(pg_temp.keys13f(), 1), 15);
  PERFORM pg_temp.eq11a('13f PRE check', pg_temp.chk13f(), 'ready');
  PERFORM pg_temp.eq11a('13f PRE 13e applied', (SELECT count(*) > 0 FROM public."RoleGrantSeedLog" WHERE "cBatch" = '2026-12-13e'), true);
  IF pg_temp.missing13f() = 0 THEN RAISE EXCEPTION 'FAIL 13f PRE: every active role already holds every Exports and outputs value'; END IF;

  -- X: a live member (not super admin) whose ONE role has no value for the card's keys and no person / team change.
  SELECT tr."nCaseid", tr."nUserid", tr."nRoleid" INTO x_case, x_user, x_role
    FROM public."TeamRelation" tr
    JOIN public."CaseMaster" cm ON cm."nCaseid" = tr."nCaseid" AND NOT COALESCE(cm."isArchived", false)
    JOIN public."RoleMaster" r ON r."nRoleid" = tr."nRoleid" AND r."cRStatus" = 'A'
    JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid" AND NOT COALESCE(u."isAdmin", false)
   WHERE tr."cStatus" = 'A'
     AND NOT public.et_case_access_ended(tr."nUserid", tr."nCaseid")
     AND (SELECT count(DISTINCT t2."nRoleid") FROM public."TeamRelation" t2
           WHERE t2."nCaseid" = tr."nCaseid" AND t2."nUserid" = tr."nUserid" AND t2."cStatus" = 'A') = 1
     AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = tr."nRoleid" AND pg_temp.card13f(g."cKey"))
     AND NOT EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant" k WHERE k."nRoleid" = tr."nRoleid" AND pg_temp.card13f(k."cKey"))
     AND NOT EXISTS (SELECT 1 FROM public."UserCatalogueOverride" o WHERE o."nUserid" = tr."nUserid" AND pg_temp.card13f(o."cKey"))
     AND NOT EXISTS (SELECT 1 FROM public."TeamCatalogueOverride" o WHERE o."nTeamid" = tr."nTeamid" AND pg_temp.card13f(o."cKey"))
   ORDER BY tr."nUserid" LIMIT 1;
  IF x_user IS NULL THEN RAISE EXCEPTION 'FAIL 13f PRE: no member X found in the fixture'; END IF;
  PERFORM pg_temp.eq11a('13f PRE X refused open_outputs', public.et_my_case_allows(x_case, x_user, 'exp.open_outputs'), false);
  PERFORM pg_temp.eq11a('13f PRE X refused delete_all_outputs', public.et_my_case_allows(x_case, x_user, 'exp.delete_all_outputs'), false);

  -- R2: another active role (not X's) with a member M2; the owner stored Off for delete_output and On for open_outputs.
  SELECT tr."nRoleid", tr."nCaseid", tr."nUserid" INTO r2, m2_case, m2_user
    FROM public."TeamRelation" tr
    JOIN public."CaseMaster" cm ON cm."nCaseid" = tr."nCaseid" AND NOT COALESCE(cm."isArchived", false)
    JOIN public."RoleMaster" r ON r."nRoleid" = tr."nRoleid" AND r."cRStatus" = 'A'
    JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid" AND NOT COALESCE(u."isAdmin", false)
   WHERE tr."cStatus" = 'A' AND tr."nRoleid" <> x_role
     AND NOT public.et_case_access_ended(tr."nUserid", tr."nCaseid")
     AND (SELECT count(DISTINCT t2."nRoleid") FROM public."TeamRelation" t2
           WHERE t2."nCaseid" = tr."nCaseid" AND t2."nUserid" = tr."nUserid" AND t2."cStatus" = 'A') = 1
     AND NOT EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant" k WHERE k."nRoleid" = tr."nRoleid" AND pg_temp.card13f(k."cKey"))
     AND NOT EXISTS (SELECT 1 FROM public."UserCatalogueOverride" o WHERE o."nUserid" = tr."nUserid" AND pg_temp.card13f(o."cKey"))
     AND NOT EXISTS (SELECT 1 FROM public."TeamCatalogueOverride" o WHERE o."nTeamid" = tr."nTeamid" AND pg_temp.card13f(o."cKey"))
   ORDER BY tr."nUserid" LIMIT 1;
  IF r2 IS NULL THEN RAISE EXCEPTION 'FAIL 13f PRE: no second role R2 found in the fixture'; END IF;
  INSERT INTO public."RoleCatalogueGrant" ("nRoleid", "cKey", "bOn", "dUpdateDt")
  VALUES (r2, 'exp.delete_output', false, now() - interval '1 day'), (r2, 'exp.open_outputs', true, now() - interval '1 day')
  ON CONFLICT ("nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "dUpdateDt" = EXCLUDED."dUpdateDt";

  SELECT r."nRoleid" INTO r3 FROM public."RoleMaster" r WHERE r."cRStatus" <> 'A' ORDER BY r."nRoleid" LIMIT 1;

  INSERT INTO t13f VALUES ('x_case', x_case::text), ('x_user', x_user::text), ('r2', r2::text),
                          ('m2_case', m2_case::text), ('m2_user', m2_user::text), ('r3', COALESCE(r3::text, '')),
                          ('missing', pg_temp.missing13f()::text),
                          ('grants', pg_temp.grants13f()), ('rest', pg_temp.rest13f()),
                          ('stored', (SELECT md5(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"))
                                        FROM public."RoleCatalogueGrant" g));
  RAISE NOTICE 'PASS 13f PRE ready; % missing values; member X refused open_outputs and delete_all_outputs; R2 holds a stored Off and On: OK',
    pg_temp.missing13f();
END $$;

-- G0 another database name: refused, nothing changed.
\echo 'G0: loading the up script with another expected database. It must be refused: the ERROR lines below are expected.'
SET etabella.expected_database = 'etabella_tech_uuid_other';
\set ON_ERROR_STOP off
\ir 2026-12-13f_exports_keys_default_on.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false);
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13f G0 grants', pg_temp.grants13f(), (SELECT v FROM t13f WHERE k = 'grants'));
  PERFORM pg_temp.eq11a('13f G0 rest', pg_temp.rest13f(), (SELECT v FROM t13f WHERE k = 'rest'));
  PERFORM pg_temp.eq11a('13f G0 check', pg_temp.chk13f(), 'ready');
  RAISE NOTICE 'PASS 13f G0 another database: refused, nothing changed: OK';
END $$;

-- U00 the up script.
\ir 2026-12-13f_exports_keys_default_on.up.sql
DO $$
DECLARE n_new int; n_on int; xc uuid; xu uuid; mc uuid; mu uuid;
BEGIN
  xc := (SELECT v::uuid FROM t13f WHERE k = 'x_case'); xu := (SELECT v::uuid FROM t13f WHERE k = 'x_user');
  mc := (SELECT v::uuid FROM t13f WHERE k = 'm2_case'); mu := (SELECT v::uuid FROM t13f WHERE k = 'm2_user');
  PERFORM pg_temp.eq11a('13f U00 missing after', pg_temp.missing13f(), 0);
  PERFORM pg_temp.eq11a('13f U00 rest untouched', pg_temp.rest13f(), (SELECT v FROM t13f WHERE k = 'rest'));
  PERFORM pg_temp.eq11a('13f U00 stored values kept',
    (SELECT md5(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey")) FROM public."RoleCatalogueGrant" g
      WHERE NOT EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l
                         WHERE l."cBatch" = '2026-12-13f' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey")),
    (SELECT v FROM t13f WHERE k = 'stored'));
  SELECT count(*), count(*) FILTER (WHERE g."bOn") INTO n_new, n_on
    FROM public."RoleGrantSeedLog" l JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = l."nRoleid" AND g."cKey" = l."cKey"
   WHERE l."cBatch" = '2026-12-13f';
  PERFORM pg_temp.eq11a('13f U00 new values = missing before', n_new, (SELECT v::int FROM t13f WHERE k = 'missing'));
  PERFORM pg_temp.eq11a('13f U00 every new value On', n_on, n_new);
  PERFORM pg_temp.eq11a('13f U00 only the 15 Exports and outputs keys',
    (SELECT count(*)::int FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13f'
        AND NOT (l."cKey" = ANY (pg_temp.keys13f()))), 0);
  PERFORM pg_temp.eq11a('13f U00 inactive roles untouched',
    (SELECT count(*)::int FROM public."RoleGrantSeedLog" l JOIN public."RoleMaster" r ON r."nRoleid" = l."nRoleid"
      WHERE l."cBatch" = '2026-12-13f' AND r."cRStatus" <> 'A'), 0);
  PERFORM pg_temp.eq11a('13f U00 X allowed open_outputs', public.et_my_case_allows(xc, xu, 'exp.open_outputs'), true);
  PERFORM pg_temp.eq11a('13f U00 X allowed prepare_case_package', public.et_my_case_allows(xc, xu, 'exp.prepare_case_package'), true);
  PERFORM pg_temp.eq11a('13f U00 X allowed marked_pdf', public.et_my_case_allows(xc, xu, 'exp.marked_pdf'), true);
  PERFORM pg_temp.eq11a('13f U00 X allowed export_timeline', public.et_my_case_allows(xc, xu, 'exp.export_timeline'), true);
  PERFORM pg_temp.eq11a('13f U00 X allowed download_output', public.et_my_case_allows(xc, xu, 'exp.download_output'), true);
  PERFORM pg_temp.eq11a('13f U00 X allowed delete_all_outputs', public.et_my_case_allows(xc, xu, 'exp.delete_all_outputs'), true);
  PERFORM pg_temp.eq11a('13f U00 R2 member still refused delete_output',
    public.et_my_case_allows(mc, mu, 'exp.delete_output'), false);
  PERFORM pg_temp.eq11a('13f U00 R2 member allowed download_output (new value)',
    public.et_my_case_allows(mc, mu, 'exp.download_output'), true);
  PERFORM pg_temp.eq11a('13f U00 13e batch untouched',
    (SELECT count(*)::int FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13e') > 0, true);
  PERFORM pg_temp.eq11a('13f U00 check', pg_temp.chk13f(), 'applied');
  DELETE FROM t13f WHERE k = 'after';
  INSERT INTO t13f VALUES ('after', pg_temp.grants13f());
  RAISE NOTICE 'PASS 13f U00 the up script: % new values, all On; stored values, other tables, 13e and inactive roles untouched; applied: OK', n_new;
END $$;

-- U01 a second run changes nothing.
\ir 2026-12-13f_exports_keys_default_on.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13f U01 grants', pg_temp.grants13f(), (SELECT v FROM t13f WHERE k = 'after'));
  PERFORM pg_temp.eq11a('13f U01 rest', pg_temp.rest13f(), (SELECT v FROM t13f WHERE k = 'rest'));
  RAISE NOTICE 'PASS 13f U01 a second run changes nothing: OK';
END $$;

-- U02 a role made after the script, then the script again: nothing added for it.
DO $$
DECLARE nr uuid;
BEGIN
  INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus") VALUES (gen_random_uuid(), 'ZZ 13f later role', 'A')
  RETURNING "nRoleid" INTO nr;
  INSERT INTO t13f VALUES ('later', nr::text);
END $$;
\ir 2026-12-13f_exports_keys_default_on.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13f U02 later role has no value',
    (SELECT count(*)::int FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = (SELECT v::uuid FROM t13f WHERE k = 'later')), 0);
  PERFORM pg_temp.eq11a('13f U02 grants', pg_temp.grants13f(), (SELECT v FROM t13f WHERE k = 'after'));
  DELETE FROM public."RoleMaster" WHERE "nRoleid" = (SELECT v::uuid FROM t13f WHERE k = 'later');
  RAISE NOTICE 'PASS 13f U02 a role made later gets nothing from a second run: OK';
END $$;

-- D1 a new value changed afterwards stays; the rollback removes the other new values.
DO $$
DECLARE r uuid;
BEGIN
  SELECT l."nRoleid" INTO r FROM public."RoleGrantSeedLog" l
   WHERE l."cBatch" = '2026-12-13f' AND l."cKey" = 'exp.delete_all_outputs' ORDER BY l."nRoleid" LIMIT 1;
  UPDATE public."RoleCatalogueGrant" SET "bOn" = false, "dUpdateDt" = now() + interval '1 second'
   WHERE "nRoleid" = r AND "cKey" = 'exp.delete_all_outputs';
  INSERT INTO t13f VALUES ('choice', r::text);
END $$;
\ir 2026-12-13f_exports_keys_default_on.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13f D1 the later choice stays', (SELECT "bOn" FROM public."RoleCatalogueGrant"
     WHERE "nRoleid" = (SELECT v::uuid FROM t13f WHERE k = 'choice') AND "cKey" = 'exp.delete_all_outputs'), false);
  PERFORM pg_temp.eq11a('13f D1 everything else as before U00',
    (SELECT md5(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey")) FROM public."RoleCatalogueGrant" g
      WHERE NOT (g."nRoleid" = (SELECT v::uuid FROM t13f WHERE k = 'choice') AND g."cKey" = 'exp.delete_all_outputs')),
    (SELECT v FROM t13f WHERE k = 'stored'));
  PERFORM pg_temp.eq11a('13f D1 rest (13e batch and log table kept)', pg_temp.rest13f(), (SELECT v FROM t13f WHERE k = 'rest'));
  PERFORM pg_temp.eq11a('13f D1 check', pg_temp.chk13f(), 'ready');
  DELETE FROM t13f WHERE k = 'afterdown';
  INSERT INTO t13f VALUES ('afterdown', pg_temp.grants13f());
  RAISE NOTICE 'PASS 13f D1 the rollback: new values gone, a later choice kept, 13e kept, ready: OK';
END $$;

-- D2 the rollback again: nothing changed.
\ir 2026-12-13f_exports_keys_default_on.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13f D2 grants', pg_temp.grants13f(), (SELECT v FROM t13f WHERE k = 'afterdown'));
  RAISE NOTICE 'PASS 13f D2 the rollback again: nothing changed: OK';
END $$;

-- D3 the up script again.
\ir 2026-12-13f_exports_keys_default_on.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('13f D3 check', pg_temp.chk13f(), 'applied');
  PERFORM pg_temp.eq11a('13f D3 the kept choice still Off', (SELECT "bOn" FROM public."RoleCatalogueGrant"
     WHERE "nRoleid" = (SELECT v::uuid FROM t13f WHERE k = 'choice') AND "cKey" = 'exp.delete_all_outputs'), false);
  RAISE NOTICE 'PASS 13f D3 the up script again: applied, the kept choice untouched: OK';
END $$;

\echo '==== 2026-12-13f_exports_keys_default_on: ALL PASS ===='
