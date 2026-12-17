-- 2026-12-10_case_role_catalogue.test.sql
--
-- Scratch-database test of 2026-12-10_case_role_catalogue.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-09c_role_catalogue.test.sql first: the fixture is built, every migration
--     up to 2026-12-09c is loaded in release order, their checks run (so 2026-12-09c's test passes again here) and the
--     database is left migrated, with a 17th "PermissionModule" row the catalogue does not list (9c's P17). Helpers used
--     from that fixture: pg_temp.u, c, du, ca, wi, one, call, state, diff, h, mark, same, den, sv9c, det9c, nm9c, rd9c, ord9c.
--   * Then this file tests:
--       PRE  the bodies the up script depends on hold the hashes its header names;
--       G0   the up script with etabella.expected_database naming another database: refused, nothing changed;
--       G1a..G1d the up script over a hand-edited et_pm_update_modules, et_case_rolebuilder, et_role_denials,
--            et_global_role_detail: refused, the body kept, nothing created;
--       G2   a function named et_case_role_save already exists with another body: refused, kept;
--       G3   a table "CaseRoleCatalogueGrant" already exists while none of the six functions does: refused, kept;
--       U01  the up script: 2 new tables, 6 new functions (each with its hash), every other function and every row as
--            before; a second run changes nothing;
--       A01  who may call the three functions: a super admin, or an ACTIVE Case Admin row in that case (the rule of
--            CaseAdminMiddleware); a member, an inactive Case Admin, a Case Admin of another case, a missing or
--            malformed nMasterid: Not allowed;
--       D01  et_case_role_detail of a default, a case custom and a global role; its refusals in order;
--       D02  a new permission with no case row reads the role's global value; a global change of it moves cVersion;
--       S01  save: create from Blank;   S02  creates from a case custom role, from a role based on Case Admin, from a
--            global role, and in another case;
--       S03  edit of a default role: only the changed modules, through et_pm_update_modules; name, purpose and applies
--            to ignored; S03b edit of a case custom role (rename, details, a new permission on, then off, then a save
--            that changes nothing); S03c a global role in one case (its global value and the other case untouched);
--       S04  an edit with an old cVersion: Changed since you opened it, the current cVersion, nothing written;
--       S05  cVersion moves on every existing write that changes the role in the case (a module, a reset, a case
--            rename, a global rename), and not on a change of one person;
--       S06  a case never seeded: the first module change seeds it exactly as et_case_seed_default_roles does, the other
--            roles' cVersion does not move; a save of new permissions only does not seed;
--       S07  refusals in order, nothing written each time;
--       B01  while another session holds the global key: Roles are being updated, try again (after Unknown permission,
--            before Role not found and Changed since you opened it), nothing written; the reads still answer;
--       P17  the module the catalogue does not list (9c's 17) keeps its value through every edit and copy;
--       V01  et_case_role_coverage;
--       R01  a removed case role: Role not found, gone from coverage, its rows of this migration kept;
--       D1   the rollback: 9c's rollback refused while this migration is loaded; refused over a changed body, while
--            another function reads a table it drops, without the session setting and with 'no'; with it: 6 functions
--            and 2 tables gone, every other function as before U01, no other row changed;
--       D2   the up script again: the same hashes as after U01, both tables empty, no other row changed.
--   * B01 uses the dblink extension 2026-12-09c's test installed in its schema t9c.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10_case_role_catalogue.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-09c_role_catalogue.test.sql
\echo '---- 2026-12-10_case_role_catalogue: the fixture is ready (2026-12-09c test passed) ----'

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The functions and tables of this migration with the hashes its scripts expect, and the bodies it depends on with the
-- hashes its header names (the same literals as in the up and down scripts).
CREATE TEMP TABLE t10_fn (sig text PRIMARY KEY, own text NOT NULL);
INSERT INTO t10_fn VALUES
  ('public.et_case_role_allowed(uuid, uuid)',         '751f46f7296a84d8d8f1bd5bcddd9c30'),
  ('public.et_case_role_on(uuid, uuid)',              'b71584057d2f82b1480a9674e97d7f79'),
  ('public.et_case_role_version(uuid, uuid)',         'a3b1450e15b8d49258f06d3d250843bd'),
  ('public.et_case_role_detail(json, refcursor)',     '5321440fbad05805b34373c42a8dfb4b'),
  ('public.et_case_role_coverage(json, refcursor)',   '175920eb0d7a43d8e5d5da63365729d4'),
  ('public.et_case_role_save(json, refcursor)',       '092c6a34fbdb46aadddf077b52eb139c');
CREATE TEMP TABLE t10_tab (t text PRIMARY KEY);
INSERT INTO t10_tab VALUES ('CaseRoleCatalogueGrant'), ('CaseRoleRevision');
CREATE TEMP TABLE t10_dep (sig text PRIMARY KEY, h text NOT NULL);
INSERT INTO t10_dep VALUES
  ('public.et_role_valid_for_case(uuid, uuid)',       '4884c915bfd50f6de4b11036058e0416'),
  ('public.et_role_base(uuid)',                       'b67b22c48ddead4c5b698c42e95048bf'),
  ('public.et_role_denials(uuid, uuid)',              '05e7521bb7c8346e63084500f0922072'),
  ('public.et_role_template(uuid)',                   'a3e235caae07cbdee58562448c74d1f0'),
  ('public.et_case_seeded(uuid)',                     'b6b54c776bae7807244a5e00377a4ff5'),
  ('public.et_case_seed_default_roles(uuid)',         '1966d79c9177a33df850a150c9c643e2'),
  ('public.et_global_roles_lock(boolean)',            '861a75274116d9cf0f55d29b92abb11b'),
  ('public.et_case_rolebuilder(json, refcursor)',     '4b229368460624227e1643c5971fbdf8'),
  ('public.et_pm_update_modules(json, refcursor)',    'e77d529a5e40ee21fd4f201d22983ca1'),
  ('public.et_global_role_detail(json, refcursor)',   '5e6b1d995a244c97fde0b658ace81d28');

-- Fixture additions. u40: an ACTIVE Case Admin of c1 who is not a super admin; u41: a Case Admin of c1 on an INACTIVE
-- row; u42: a Case Admin of c2 only; u43: an active Default User member of c1. Their "UserPermission" rows are the
-- denials of their role, as the fixture's members'. c3 and c4: cases that were never seeded (no "RolePermission" row,
-- no "CaseRoleSeed" mark).
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  (pg_temp.u(40), 'Cara', 'Admin', 'cara@example.test', false, 'A'),
  (pg_temp.u(41), 'Ian', 'Inactive', 'ian@example.test', false, 'A'),
  (pg_temp.u(42), 'Otto', 'Other', 'otto@example.test', false, 'A'),
  (pg_temp.u(43), 'Mel', 'Member', 'mel@example.test', false, 'A');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt") VALUES
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(40), pg_temp.ca(), 'A', '2026-12-10'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(41), pg_temp.ca(), 'I', '2026-12-10'),
  (pg_temp.c(2), '30000000-0000-4000-8000-000000000021', pg_temp.u(42), pg_temp.ca(), 'A', '2026-12-10'),
  (pg_temp.c(1), '30000000-0000-4000-8000-000000000011', pg_temp.u(43), pg_temp.du(), 'A', '2026-12-10');
INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid", "dCreateDt")
SELECT DISTINCT d."nPMid", 'R', tr."nCaseid", tr."nUserid", now()
  FROM public."TeamRelation" tr CROSS JOIN LATERAL public.et_role_denials(tr."nCaseid", tr."nRoleid") d
 WHERE tr."nUserid" IN (pg_temp.u(40), pg_temp.u(41), pg_temp.u(42), pg_temp.u(43));
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES
  (pg_temp.c(3), 'Epsilon v Zeta', 'C3'), (pg_temp.c(4), 'Eta v Theta', 'C4');

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it (pg_temp.one / call).
-- det10(case, role[, actor]): et_case_role_detail, the one row.  sv10(actor, body): et_case_role_save, the one row.
-- cov10(case[, actor]): et_case_role_coverage, every row.
CREATE FUNCTION pg_temp.det10(p_case int, p_role uuid, actor int DEFAULT 0) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(p_case), 'nRoleid', p_role)) $$;
CREATE FUNCTION pg_temp.sv10(actor int, body jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.one('et_case_role_save', jsonb_build_object('nMasterid', pg_temp.u(actor)) || body) $$;
CREATE FUNCTION pg_temp.cov10(p_case int, actor int DEFAULT 0) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_case_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(p_case))) $$;
-- den10(case, role): et_role_denials, ascending.
CREATE FUNCTION pg_temp.den10(p_case int, p_role uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(d."nPMid" ORDER BY d."nPMid"), '{}') FROM public.et_role_denials(pg_temp.c(p_case), p_role) d $$;
-- on10(case, role): the keys detail answers in jOn, in its order.  ver10(case, role): its cVersion.
CREATE FUNCTION pg_temp.on10(p_case int, p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x.e ORDER BY x.n), '{}') FROM jsonb_array_elements_text(pg_temp.det10(p_case, p_role)->'jOn') WITH ORDINALITY x(e, n) $$;
CREATE FUNCTION pg_temp.ver10(p_case int, p_role uuid) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.det10(p_case, p_role)->>'cVersion' $$;
-- rows10(table, where): a hash of the rows of a table that match a condition.
CREATE FUNCTION pg_temp.rows10(p_table text, p_where text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE h text;
BEGIN
  EXECUTE format('SELECT md5(COALESCE(string_agg(x::text, ''|'' ORDER BY x::text), '''')) FROM public.%I x WHERE %s', p_table, p_where) INTO h;
  RETURN h;
END $$;
-- moved10(a, b): the tables whose rows differ between two states, sorted; a function body that differs is named too.
CREATE FUNCTION pg_temp.moved10(a jsonb, b jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(x.k ORDER BY x.k), '{}') FROM (
    SELECT e.key AS k FROM jsonb_each(b->'rows') e WHERE e.value IS DISTINCT FROM a->'rows'->e.key
    UNION SELECT e.key FROM jsonb_each(a->'rows') e WHERE NOT (b->'rows' ? e.key)
    UNION SELECT 'function ' || e.key FROM jsonb_each(b->'bodies') e WHERE e.value IS DISTINCT FROM a->'bodies'->e.key) x $$;
-- keys10(row): the keys of a json object, sorted.
CREATE FUNCTION pg_temp.keys10(r jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(k ORDER BY k COLLATE "C") FROM jsonb_object_keys(r) k $$;
CREATE FUNCTION pg_temp.srt10(a text[]) RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(k ORDER BY k COLLATE "C") FROM unnest(a) k $$;
-- The next helpers read this migration's tables, which do not exist yet: not checked at creation.
SET check_function_bodies = off;
-- exp10(case, role): jOn as the brief defines it, computed here independently of the functions: the legacy modules
-- et_role_denials does not list, and the new permissions whose case row is on, or (no case row) whose global row is on.
CREATE FUNCTION pg_temp.exp10(p_case int, p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}') FROM public."PermissionCatalogue" c
   WHERE (c."nPMid" IS NOT NULL AND NOT (c."nPMid" = ANY (pg_temp.den10(p_case, p_role))))
      OR (c."nPMid" IS NULL AND COALESCE(
            (SELECT k."bOn" FROM public."CaseRoleCatalogueGrant" k WHERE k."nCaseid" = pg_temp.c(p_case) AND k."nRoleid" = p_role AND k."cKey" = c."cKey"),
            (SELECT g."bOn" FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = p_role AND g."cKey" = c."cKey"), false)) $$;
-- cg10(case, role): the role's "CaseRoleCatalogueGrant" rows in the case as 'key:on|off', by key.
CREATE FUNCTION pg_temp.cg10(p_case int, p_role uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(k."cKey" || ':' || CASE WHEN k."bOn" THEN 'on' ELSE 'off' END ORDER BY k."cKey"), '{}')
    FROM public."CaseRoleCatalogueGrant" k WHERE k."nCaseid" = pg_temp.c(p_case) AND k."nRoleid" = p_role $$;
-- rev10(case, role): the role's "CaseRoleRevision" row in the case (NULL when none).
CREATE FUNCTION pg_temp.rev10(p_case int, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT to_jsonb(v) FROM public."CaseRoleRevision" v WHERE v."nCaseid" = pg_temp.c(p_case) AND v."nRoleid" = p_role $$;
SET check_function_bodies = on;
-- no10(label, actor, body, value): a refused save: one row { msg -1, value, nRoleid, cVersion } and NOTHING written.
CREATE FUNCTION pg_temp.no10(p_label text, actor int, body jsonb, p_value text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE before jsonb := pg_temp.state(); r jsonb;
BEGIN
  r := pg_temp.sv10(actor, body);
  IF r->>'msg' IS DISTINCT FROM '-1' OR r->>'value' IS DISTINCT FROM p_value OR pg_temp.keys10(r) IS DISTINCT FROM ARRAY['cVersion', 'msg', 'nRoleid', 'value'] THEN
    RAISE EXCEPTION 'FAIL % % -> % (expected msg -1, value %)', p_label, body, r, p_value;
  END IF;
  IF pg_temp.state() IS DISTINCT FROM before THEN RAISE EXCEPTION 'FAIL % refused but changed something: %', p_label, pg_temp.diff(before, pg_temp.state()); END IF;
  RETURN r;
END $$;
-- ok10(label, row): a 'Saved' row: { msg 1, value Saved, nRoleid, cVersion } with cVersion = what detail answers now.
CREATE FUNCTION pg_temp.ok10(p_label text, p_case int, r jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' OR r->>'value' IS DISTINCT FROM 'Saved' OR r->>'nRoleid' IS NULL
     OR pg_temp.keys10(r) IS DISTINCT FROM ARRAY['cVersion', 'msg', 'nRoleid', 'value']
     OR r->>'cVersion' !~ '^[0-9]+\.[0-9a-f]{32}$'
     OR r->>'cVersion' IS DISTINCT FROM pg_temp.ver10(p_case, (r->>'nRoleid')::uuid) THEN
    RAISE EXCEPTION 'FAIL % answered % (expected Saved with the cVersion detail answers: %)', p_label, r, pg_temp.ver10(p_case, (r->>'nRoleid')::uuid);
  END IF;
  RETURN (r->>'nRoleid')::uuid;
END $$;
-- The roles of the test, by name.
CREATE TEMP TABLE t10_role (name text PRIMARY KEY, id uuid NOT NULL);
INSERT INTO t10_role
SELECT r."cRole", r."nRoleid" FROM public."RoleMaster" r
 WHERE r."cRole" IN ('Paralegal', 'Boss', 'Allow17 9c', 'Deny17 9c', 'Blank 9c', 'Gone 9c', 'CopyAllow17 9c');
CREATE FUNCTION pg_temp.r10(p_name text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE x uuid; BEGIN SELECT id INTO STRICT x FROM t10_role WHERE name = p_name; RETURN x; END $$;

-- PRE the bodies the up script depends on hold the hashes its header names; nothing of this migration exists yet.
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(d.sig || ' ' || COALESCE(pg_temp.h(d.sig), 'missing'), '; ') INTO bad FROM t10_dep d WHERE pg_temp.h(d.sig) IS DISTINCT FROM d.h;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL PRE dependency hashes differ from the header: %', bad; END IF;
  IF EXISTS (SELECT 1 FROM t10_fn f WHERE to_regprocedure(f.sig) IS NOT NULL)
     OR EXISTS (SELECT 1 FROM t10_tab t WHERE to_regclass(format('public.%I', t.t)) IS NOT NULL) THEN
    RAISE EXCEPTION 'FAIL PRE a function or table of this migration exists already';
  END IF;
  IF (SELECT count(*) FROM t10_role) <> 7 OR public.et_case_seeded(pg_temp.c(3)) OR public.et_case_seeded(pg_temp.c(4)) THEN
    RAISE EXCEPTION 'FAIL PRE fixture: roles % / c3 or c4 seeded', (SELECT array_agg(name) FROM t10_role);
  END IF;
  RAISE NOTICE 'PASS PRE the 10 bodies the up script depends on hold the hashes of its header; nothing of it exists yet: OK';
END $$;

-- The state before this migration's up script ever ran.
CREATE TEMP TABLE t10_pre AS SELECT pg_temp.state() AS st;

-- G0 the up script with etabella.expected_database naming another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10 G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10 G0', 'wrong database: refused, nothing changed');

-- G1a..G1d a body the up script depends on was changed (a hand edit, a later migration): refused, the body kept.
CALL pg_temp.mark('10 G1a', 'public.et_pm_update_modules(json, refcursor)');
\echo 'G1a: loading the up script over a hand-edited et_pm_update_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('10 G1a', 'up over a foreign et_pm_update_modules: refused, the body kept, nothing created');
CALL pg_temp.mark('10 G1b', 'public.et_case_rolebuilder(json, refcursor)');
\echo 'G1b: loading the up script over a hand-edited et_case_rolebuilder. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('10 G1b', 'up over a foreign et_case_rolebuilder: refused, the body kept, nothing created');
CALL pg_temp.mark('10 G1c', 'public.et_role_denials(uuid, uuid)');
\echo 'G1c: loading the up script over a hand-edited et_role_denials. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('10 G1c', 'up over a foreign et_role_denials: refused, the body kept, nothing created');
CALL pg_temp.mark('10 G1d', 'public.et_global_role_detail(json, refcursor)');
\echo 'G1d: loading the up script over a hand-edited et_global_role_detail (2026-12-09c). It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G1d: end of the expected ERROR lines.'
CALL pg_temp.same('10 G1d', 'up over a foreign et_global_role_detail: refused, the body kept, nothing created');

-- G2 a function named et_case_role_save already exists with another body: refused, kept. Dropped afterwards (a function
--    this test created; no data).
CREATE FUNCTION public.et_case_role_save(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $$ BEGIN RETURN ref; END $$;
CALL pg_temp.mark('10 G2');
\echo 'G2: loading the up script over a foreign et_case_role_save. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('10 G2', 'up over a foreign et_case_role_save: refused, the foreign body kept, nothing created');
DROP FUNCTION public.et_case_role_save(json, refcursor);

-- G3 a table "CaseRoleCatalogueGrant" already exists while none of the six functions does: refused, kept. Dropped
--    afterwards (an empty table this test created).
CREATE TABLE public."CaseRoleCatalogueGrant" (x int);
CALL pg_temp.mark('10 G3');
\echo 'G3: loading the up script while a table "CaseRoleCatalogueGrant" exists. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.up.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('10 G3', 'up while a table of that name exists: refused, the table kept, nothing created');
DROP TABLE public."CaseRoleCatalogueGrant";

-- U01 the up script: 2 tables, 6 functions with their hashes, everything else as before; a second run changes nothing.
\ir 2026-12-10_case_role_catalogue.up.sql
CREATE TEMP TABLE t10_up AS SELECT pg_temp.state() AS st;
DO $$
DECLARE pre jsonb := (SELECT st FROM t10_pre); up jsonb := (SELECT st FROM t10_up); bad text; cols text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 function hashes: %', bad; END IF;
  SELECT string_agg(c.table_name || '.' || c.column_name || ' ' || c.data_type || ' ' || c.is_nullable, ', ' ORDER BY c.table_name, c.ordinal_position) INTO cols
    FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name IN ('CaseRoleCatalogueGrant', 'CaseRoleRevision');
  IF cols IS DISTINCT FROM 'CaseRoleCatalogueGrant.nCaseid uuid NO, CaseRoleCatalogueGrant.nRoleid uuid NO, CaseRoleCatalogueGrant.cKey text NO, CaseRoleCatalogueGrant.bOn boolean NO, CaseRoleCatalogueGrant.dUpdateDt timestamp without time zone NO, CaseRoleRevision.nCaseid uuid NO, CaseRoleRevision.nRoleid uuid NO, CaseRoleRevision.nRev integer NO, CaseRoleRevision.nUpdateid uuid YES, CaseRoleRevision.dUpdateDt timestamp without time zone NO' THEN
    RAISE EXCEPTION 'FAIL U01 columns: %', cols;
  END IF;
  IF (SELECT string_agg(a.attname, ',' ORDER BY k.n) FROM pg_index i CROSS JOIN LATERAL unnest(i.indkey::int2[]) WITH ORDINALITY k(attnum, n)
        JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum
       WHERE i.indrelid = 'public."CaseRoleCatalogueGrant"'::regclass AND i.indisprimary) IS DISTINCT FROM 'nCaseid,nRoleid,cKey'
     OR (SELECT string_agg(a.attname, ',' ORDER BY k.n) FROM pg_index i CROSS JOIN LATERAL unnest(i.indkey::int2[]) WITH ORDINALITY k(attnum, n)
        JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum
       WHERE i.indrelid = 'public."CaseRoleRevision"'::regclass AND i.indisprimary) IS DISTINCT FROM 'nCaseid,nRoleid' THEN
    RAISE EXCEPTION 'FAIL U01 primary keys';
  END IF;
  IF (up->'bodies') - ARRAY(SELECT to_regprocedure(f.sig)::text FROM t10_fn f) IS DISTINCT FROM pre->'bodies' THEN
    RAISE EXCEPTION 'FAIL U01 another function changed: %', pg_temp.diff(pre, up);
  END IF;
  IF (up->'rows') - 'CaseRoleCatalogueGrant' - 'CaseRoleRevision' IS DISTINCT FROM pre->'rows' THEN
    RAISE EXCEPTION 'FAIL U01 a row changed: %', pg_temp.diff(pre, up);
  END IF;
  IF EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant") OR EXISTS (SELECT 1 FROM public."CaseRoleRevision") THEN
    RAISE EXCEPTION 'FAIL U01 the new tables are not empty';
  END IF;
  SELECT string_agg(f.sig, ', ') INTO bad FROM t10_fn f JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) WHERE p.prosrc ~* '\m(delete|truncate|drop)\M';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 a new function holds DELETE, TRUNCATE or DROP: %', bad; END IF;
  RAISE NOTICE 'PASS U01 up: 2 new tables (columns and keys as the header says, empty), 6 new functions with their hashes, every other function and row as before: OK';
END $$;
\ir 2026-12-10_case_role_catalogue.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10_up) THEN RAISE EXCEPTION 'FAIL U01 the second run changed: %', pg_temp.diff((SELECT st FROM t10_up), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- A01 who may call the three functions: a super admin, or an ACTIVE Case Admin row in that case (CaseAdminMiddleware's
--     rule). Everyone else, and a missing or malformed nMasterid: Not allowed.
DO $$
DECLARE wit uuid := pg_temp.wi(); na jsonb := '[{"msg": -1, "value": "Not allowed"}]'; n int; d jsonb; fails text[] := '{}';
        ed jsonb := jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.wi(), 'cVersion', '0.' || repeat('0', 32), 'jOn', '[]'::jsonb);
BEGIN
  -- u43 a member, u41 an inactive Case Admin, u42 Case Admin of c2 only, u9 in no case: refused in c1.
  FOREACH n IN ARRAY ARRAY[43, 41, 42, 9] LOOP
    IF pg_temp.det10(1, wit, n)->>'value' IS DISTINCT FROM 'Not allowed' THEN fails := fails || format('detail u%s', n); END IF;
    IF pg_temp.cov10(1, n) IS DISTINCT FROM na THEN fails := fails || format('coverage u%s', n); END IF;
    PERFORM pg_temp.no10(format('A01 save u%s', n), n, ed, 'Not allowed');
  END LOOP;
  -- No nMasterid, a malformed one.
  IF pg_temp.one('et_case_role_detail', jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', wit))->>'value' IS DISTINCT FROM 'Not allowed'
     OR pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', 'x', 'nCaseid', pg_temp.c(1), 'nRoleid', wit))->>'value' IS DISTINCT FROM 'Not allowed'
     OR pg_temp.call('et_case_role_coverage', jsonb_build_object('nCaseid', pg_temp.c(1))) IS DISTINCT FROM na
     OR pg_temp.call('et_case_role_coverage', jsonb_build_object('nMasterid', 'x', 'nCaseid', pg_temp.c(1))) IS DISTINCT FROM na THEN
    fails := fails || 'missing or malformed nMasterid'::text;
  END IF;
  PERFORM pg_temp.no10('A01 save without nMasterid', 0, jsonb_build_object('nMasterid', NULL) || ed, 'Not allowed');
  PERFORM pg_temp.no10('A01 save with a malformed nMasterid', 0, jsonb_build_object('nMasterid', 'x') || ed, 'Not allowed');
  -- Allowed in c1: u40 (active Case Admin, not a super admin), u0 (super admin, no row in c1), u10 (super admin and Case Admin).
  FOREACH n IN ARRAY ARRAY[40, 0, 10] LOOP
    IF pg_temp.det10(1, wit, n)->>'value' IS DISTINCT FROM 'Detail' THEN fails := fails || format('detail u%s refused', n); END IF;
    IF jsonb_array_length(pg_temp.cov10(1, n)) < 5 OR pg_temp.cov10(1, n)->0 ? 'msg' THEN fails := fails || format('coverage u%s refused', n); END IF;
  END LOOP;
  -- A Case Admin of one case is refused in another (u40 in c2), allowed in their own (u42 in c2).
  IF pg_temp.det10(2, wit, 40)->>'value' IS DISTINCT FROM 'Not allowed' OR pg_temp.cov10(2, 40) IS DISTINCT FROM na THEN fails := fails || 'u40 in c2'::text; END IF;
  PERFORM pg_temp.no10('A01 save u40 in c2', 40, ed || jsonb_build_object('nCaseid', pg_temp.c(2)), 'Not allowed');
  IF pg_temp.det10(2, wit, 42)->>'value' IS DISTINCT FROM 'Detail' THEN fails := fails || 'u42 in c2'::text; END IF;
  -- No case: a Case Admin cannot be told apart from anyone (Not allowed); a super admin gets Invalid request on detail.
  d := pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(40), 'nRoleid', wit));
  IF d->>'value' IS DISTINCT FROM 'Not allowed' THEN fails := fails || format('u40 without case: %s', d); END IF;
  d := pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', wit));
  IF d->>'value' IS DISTINCT FROM 'Invalid request' THEN fails := fails || format('u0 without case: %s', d); END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL A01 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS A01 a member, an inactive Case Admin, a Case Admin of another case, a person in no case and a missing or malformed nMasterid: Not allowed on all three; an active Case Admin of the case and super admins: allowed: OK';
END $$;

-- D01 et_case_role_detail: a default role, a case custom role, a role based on Case Admin, a global role; refusals.
DO $$
DECLARE wit uuid := pg_temp.wi(); d jsonb; g jsonb; fails text[] := '{}'; id uuid;
        keys text[] := pg_temp.srt10(ARRAY['msg', 'value', 'nCaseid', 'nRoleid', 'cRole', 'bDefault', 'bCustom', 'nBaseRoleid', 'cPurpose', 'cAppliesTo', 'nBasedOnRoleid', 'jOn', 'jRoleOn', 'cVersion']);
BEGIN
  d := pg_temp.det10(1, wit, 40);
  IF pg_temp.keys10(d) IS DISTINCT FROM keys THEN fails := fails || format('keys %s', pg_temp.keys10(d)); END IF;
  IF d->>'msg' IS DISTINCT FROM '1' OR d->>'value' IS DISTINCT FROM 'Detail' OR d->>'nCaseid' IS DISTINCT FROM pg_temp.c(1)::text
     OR d->>'nRoleid' IS DISTINCT FROM wit::text OR d->>'cRole' IS DISTINCT FROM 'Witness' OR d->'bDefault' <> 'true' OR d->'bCustom' <> 'false'
     OR d->>'nBaseRoleid' IS DISTINCT FROM wit::text
     OR d->'jOn' IS DISTINCT FROM to_jsonb(pg_temp.exp10(1, wit)) OR jsonb_array_length(d->'jOn') = 0
     OR d->'jRoleOn' IS DISTINCT FROM pg_temp.det9c(wit)->'jOn'
     OR d->>'cVersion' !~ '^0\.[0-9a-f]{32}$'
     OR d->'cPurpose' IS DISTINCT FROM COALESCE(pg_temp.rd9c(wit)->'cPurpose', 'null') OR d->'cAppliesTo' IS DISTINCT FROM COALESCE(pg_temp.rd9c(wit)->'cAppliesTo', 'null')
     OR d->'nBasedOnRoleid' IS DISTINCT FROM COALESCE(pg_temp.rd9c(wit)->'nBasedOnRoleid', 'null') THEN
    fails := fails || format('Witness %s', d);
  END IF;
  -- A case custom role of c1: bCustom, its base, no jRoleOn.
  id := pg_temp.r10('Paralegal');
  d := pg_temp.det10(1, id, 40);
  IF d->'bCustom' <> 'true' OR d->'bDefault' <> 'false' OR d->>'nBaseRoleid' IS DISTINCT FROM pg_temp.du()::text OR d->'jRoleOn' <> 'null'
     OR d->'jOn' IS DISTINCT FROM to_jsonb(pg_temp.exp10(1, id)) OR d->>'cRole' IS DISTINCT FROM 'Paralegal' THEN
    fails := fails || format('Paralegal %s', d);
  END IF;
  IF pg_temp.det10(1, pg_temp.r10('Boss'))->>'nBaseRoleid' IS DISTINCT FROM pg_temp.ca()::text THEN fails := fails || 'Boss base'::text; END IF;
  -- A global role whose c1 value differs from its global one (c1 was frozen before 9c's P17b): jOn the case's, jRoleOn the global.
  id := pg_temp.r10('Deny17 9c');
  d := pg_temp.det10(1, id);
  g := pg_temp.det9c(id);
  IF d->'bCustom' <> 'false' OR d->'bDefault' <> 'false' OR d->'jOn' IS DISTINCT FROM to_jsonb(pg_temp.exp10(1, id))
     OR d->'jRoleOn' IS DISTINCT FROM g->'jOn' OR d->'jOn' = d->'jRoleOn'
     OR d->>'cPurpose' IS DISTINCT FROM g->>'cPurpose' OR d->>'cAppliesTo' IS DISTINCT FROM g->>'cAppliesTo' THEN
    fails := fails || format('Deny17 9c %s / global %s', d, g);
  END IF;
  -- Refusals in order: Not allowed, Invalid request, Role not found; a refusal row has every key, all but msg, value,
  -- nCaseid and nRoleid null.
  d := pg_temp.det10(1, wit, 43);
  IF d IS DISTINCT FROM jsonb_build_object('msg', -1, 'value', 'Not allowed', 'nCaseid', pg_temp.c(1), 'nRoleid', wit, 'cRole', NULL, 'bDefault', NULL,
                                          'bCustom', NULL, 'nBaseRoleid', NULL, 'cPurpose', NULL, 'cAppliesTo', NULL, 'nBasedOnRoleid', NULL,
                                          'jOn', NULL, 'jRoleOn', NULL, 'cVersion', NULL) THEN
    fails := fails || format('refusal row %s', d);
  END IF;
  IF pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(43), 'nCaseid', pg_temp.c(1), 'nRoleid', 'x'))->>'value' IS DISTINCT FROM 'Not allowed'
     OR pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1)))->>'value' IS DISTINCT FROM 'Invalid request'
     OR pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', 'x'))->>'value' IS DISTINCT FROM 'Invalid request'
     OR pg_temp.one('et_case_role_detail', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', 'x', 'nRoleid', wit))->>'value' IS DISTINCT FROM 'Invalid request'
     OR pg_temp.det10(9, pg_temp.r10('Gone 9c'))->>'value' IS DISTINCT FROM 'Invalid request'
     OR pg_temp.det10(2, pg_temp.r10('Paralegal'))->>'value' IS DISTINCT FROM 'Role not found'
     OR pg_temp.det10(1, pg_temp.r10('Gone 9c'))->>'value' IS DISTINCT FROM 'Role not found'
     OR pg_temp.det10(1, gen_random_uuid())->>'value' IS DISTINCT FROM 'Role not found' THEN
    fails := fails || 'refusal order'::text;
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL D01 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS D01 detail: a default, a case custom, a Case-Admin-based and a global role with jOn = the case''s value and jRoleOn = the global one (null for a case role); refusals Not allowed, Invalid request, Role not found in order: OK';
END $$;

-- D02 a new permission with no case row reads the role's global value ("RoleCatalogueGrant"), in every case; a global
--     change of it moves cVersion in the cases.
DO $$
DECLARE id uuid := pg_temp.r10('Allow17 9c'); v1 text := pg_temp.ver10(1, pg_temp.r10('Allow17 9c')); v2 text := pg_temp.ver10(2, pg_temp.r10('Allow17 9c'));
        g jsonb := pg_temp.det9c(pg_temp.r10('Allow17 9c')); r jsonb;
BEGIN
  IF 'exp.marked_pdf' = ANY (pg_temp.on10(1, id)) THEN RAISE EXCEPTION 'setup D02: already on'; END IF;
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', id, 'cVersion', g->>'cVersion', 'jOn', g->'jOn' || '["exp.marked_pdf"]'::jsonb, 'cAppliesTo', g->>'cAppliesTo'));
  IF r->>'value' IS DISTINCT FROM 'Saved' THEN RAISE EXCEPTION 'setup D02: global save %', r; END IF;
  IF NOT ('exp.marked_pdf' = ANY (pg_temp.on10(1, id))) OR NOT ('exp.marked_pdf' = ANY (pg_temp.on10(2, id)))
     OR pg_temp.on10(1, id) IS DISTINCT FROM pg_temp.exp10(1, id) OR NOT (pg_temp.det10(1, id)->'jRoleOn' ? 'exp.marked_pdf') THEN
    RAISE EXCEPTION 'FAIL D02 the global value is not read: % / %', pg_temp.on10(1, id), pg_temp.on10(2, id);
  END IF;
  IF pg_temp.ver10(1, id) = v1 OR pg_temp.ver10(2, id) = v2 OR pg_temp.ver10(1, id) !~ '^0\.' THEN
    RAISE EXCEPTION 'FAIL D02 cVersion did not move with the global value: % -> %', v1, pg_temp.ver10(1, id);
  END IF;
  RAISE NOTICE 'PASS D02 with no case row a new permission reads the global value in every case, and a global change of it moves cVersion: OK';
END $$;

-- S01 save: create from Blank, by u40 (an active Case Admin of c1, not a super admin).
CREATE TEMP TABLE t10_s01 AS SELECT pg_temp.state() AS st, pg_temp.rows10('RolePermission', 'true') AS rp;
DO $$
DECLARE r jsonb; id uuid; b jsonb := (SELECT st FROM t10_s01); fails text[] := '{}'; moved text[];
BEGIN
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', NULL, 'cRole', '  Clerk 10 ', 'nBasedOnRoleid', NULL,
         'jOn', '["exp.marked_pdf", "case.view_case", "act.view_case_activity"]'::jsonb, 'cPurpose', ' Files clerk ', 'cAppliesTo', 'case'));
  id := pg_temp.ok10('S01', 1, r);
  INSERT INTO t10_role VALUES ('Clerk 10', id);
  IF r->>'cVersion' !~ '^1\.' THEN fails := fails || format('version %s', r->>'cVersion'); END IF;
  IF (SELECT to_jsonb(m) - 'nRoleid' FROM public."RoleMaster" m WHERE m."nRoleid" = id) IS DISTINCT FROM
     (SELECT to_jsonb(m) - 'nRoleid' FROM public."RoleMaster" m WHERE m."nRoleid" = id) || '{"cRole": "Clerk 10", "cRStatus": "A", "nSrno": null}'::jsonb THEN
    fails := fails || 'RoleMaster'::text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = id AND cr."nCaseid" = pg_temp.c(1) AND cr."nBaseRoleid" = pg_temp.du() AND cr."nCreateid" = pg_temp.u(40)) THEN
    fails := fails || 'CaseRole'::text;
  END IF;
  -- Every legacy module denied except View case; 17 (not in the catalogue) denied too: a Blank start never allows it.
  IF pg_temp.den10(1, id) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 17] THEN fails := fails || format('denials %s', pg_temp.den10(1, id)); END IF;
  IF pg_temp.cg10(1, id) IS DISTINCT FROM ARRAY['act.view_case_activity:on', 'exp.marked_pdf:on'] THEN fails := fails || format('case rows %s', pg_temp.cg10(1, id)); END IF;
  IF (SELECT to_jsonb(d) - 'dUpdateDt' FROM public."RoleDetail" d WHERE d."nRoleid" = id) IS DISTINCT FROM
     jsonb_build_object('nRoleid', id, 'cPurpose', 'Files clerk', 'cAppliesTo', 'case', 'nBasedOnRoleid', NULL, 'nRev', 1, 'nUpdateid', pg_temp.u(40)) THEN
    fails := fails || format('RoleDetail %s', pg_temp.rd9c(id));
  END IF;
  IF pg_temp.rev10(1, id) - 'dUpdateDt' IS DISTINCT FROM jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'nRev', 1, 'nUpdateid', pg_temp.u(40)) THEN
    fails := fails || format('revision %s', pg_temp.rev10(1, id));
  END IF;
  IF pg_temp.on10(1, id) IS DISTINCT FROM pg_temp.ord9c(ARRAY['exp.marked_pdf', 'case.view_case', 'act.view_case_activity']) THEN fails := fails || format('jOn %s', pg_temp.on10(1, id)); END IF;
  IF public.et_role_valid_for_case(id, pg_temp.c(2)) THEN fails := fails || 'valid in c2'::text; END IF;
  -- Only these tables moved; every "RolePermission" row of another role is as before.
  moved := pg_temp.moved10(b, pg_temp.state());
  IF NOT (moved <@ ARRAY['CaseRole', 'CaseRoleCatalogueGrant', 'CaseRoleRevision', 'CaseRoleSeed', 'RoleDetail', 'RoleMaster', 'RolePermission']) THEN fails := fails || format('moved %s', moved); END IF;
  IF pg_temp.rows10('RolePermission', format('"nRoleid" <> %L', id)) IS DISTINCT FROM (SELECT rp FROM t10_s01) THEN fails := fails || 'another role''s RolePermission rows'::text; END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S01 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S01 create from Blank by a Case Admin: a case role of c1 based on Default User, denials = every unticked module and 17, two new-permission rows, RoleDetail and revision 1, nothing else moved: OK';
END $$;

-- S02 creates from a case custom role, from a role based on Case Admin, from a global role, and in another case.
DO $$
DECLARE r jsonb; id uuid; src uuid; fails text[] := '{}'; j jsonb;
BEGIN
  -- a) From Paralegal (denies 5, 8, 10, 15; allows 17) with Download files (10) and one new permission on.
  src := pg_temp.r10('Paralegal');
  j := pg_temp.det10(1, src)->'jOn' || '["docs.download_files", "act.use_notification_inbox"]'::jsonb;
  r := pg_temp.sv10(0, jsonb_build_object('nCaseid', pg_temp.c(1), 'cRole', 'Copy of Paralegal 10', 'nBasedOnRoleid', src, 'jOn', j, 'cAppliesTo', 'teams'));
  id := pg_temp.ok10('S02a', 1, r);
  INSERT INTO t10_role VALUES ('Copy of Paralegal 10', id);
  IF pg_temp.den10(1, id) IS DISTINCT FROM ARRAY[5, 8, 15] OR (SELECT cr."nBaseRoleid" FROM public."CaseRole" cr WHERE cr."nRoleid" = id) IS DISTINCT FROM pg_temp.du()
     OR pg_temp.rd9c(id)->>'nBasedOnRoleid' IS DISTINCT FROM src::text OR pg_temp.rd9c(id)->>'cAppliesTo' IS DISTINCT FROM 'teams' OR pg_temp.rd9c(id)->'cPurpose' <> 'null'
     OR pg_temp.cg10(1, id) IS DISTINCT FROM ARRAY['act.use_notification_inbox:on'] THEN
    fails := fails || format('a) denials %s, detail %s, rows %s', pg_temp.den10(1, id), pg_temp.rd9c(id), pg_temp.cg10(1, id));
  END IF;
  -- b) From Boss (based on Case Admin), its ticks as they are: the new role is based on Case Admin too.
  src := pg_temp.r10('Boss');
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'cRole', 'Deputy 10', 'nBasedOnRoleid', src, 'jOn', pg_temp.det10(1, src)->'jOn', 'cAppliesTo', 'case'));
  id := pg_temp.ok10('S02b', 1, r);
  INSERT INTO t10_role VALUES ('Deputy 10', id);
  IF (SELECT cr."nBaseRoleid" FROM public."CaseRole" cr WHERE cr."nRoleid" = id) IS DISTINCT FROM pg_temp.ca() OR pg_temp.det10(1, id)->>'nBaseRoleid' IS DISTINCT FROM pg_temp.ca()::text
     OR pg_temp.den10(1, id) IS DISTINCT FROM pg_temp.den10(1, src) THEN
    fails := fails || 'b) base or denials'::text;
  END IF;
  -- c) From a global role in c1 (Deny17 9c denies 5, 8, 15, 17 here): its ticks as they are; 17 stays denied.
  src := pg_temp.r10('Deny17 9c');
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'cRole', 'Copy of Deny17 10', 'nBasedOnRoleid', src, 'jOn', pg_temp.det10(1, src)->'jOn', 'cAppliesTo', 'party'));
  id := pg_temp.ok10('S02c', 1, r);
  INSERT INTO t10_role VALUES ('Copy of Deny17 10', id);
  IF pg_temp.den10(1, id) IS DISTINCT FROM ARRAY[5, 8, 15, 17] THEN fails := fails || format('c) denials %s', pg_temp.den10(1, id)); END IF;
  -- d) In c2 by u42 (Case Admin of c2): a role of c2 only.
  r := pg_temp.sv10(42, jsonb_build_object('nCaseid', pg_temp.c(2), 'cRole', 'Clerk 10', 'jOn', '["case.view_case"]'::jsonb, 'cAppliesTo', 'case'));
  id := pg_temp.ok10('S02d', 2, r);
  INSERT INTO t10_role VALUES ('Clerk 10 of c2', id);
  IF public.et_role_valid_for_case(id, pg_temp.c(1)) OR NOT public.et_role_valid_for_case(id, pg_temp.c(2)) THEN fails := fails || 'd) case'::text; END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S02 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S02 creates from a case role (17 kept allowed), from a role based on Case Admin (base kept), from a global role (17 kept denied) and in another case (the same name allowed there): OK';
END $$;

-- S03 edit of a default role (Witness) in c1 by u40: allow Workspace (1), deny View case (16), one new permission on;
--     another cRole, cPurpose and cAppliesTo are ignored for a default role.
CREATE TEMP TABLE t10_s03 AS
SELECT pg_temp.det10(1, pg_temp.wi()) AS d, pg_temp.state() AS st, pg_temp.den(1) AS u1,
       (SELECT jsonb_agg(to_jsonb(rp) ORDER BY rp."nPMid") FROM public."RolePermission" rp
         WHERE rp."nCaseid" = pg_temp.c(1) AND rp."nRoleid" = pg_temp.wi() AND rp."nPMid" NOT IN (1, 16)) AS kept,
       pg_temp.rows10('RolePermission', format('"nCaseid" <> %L', pg_temp.c(1))) AS other_cases,
       pg_temp.rows10('UserPermission', format('"nCaseid" <> %L', pg_temp.c(1))) AS other_users;
DO $$
DECLARE s record; r jsonb; wit uuid := pg_temp.wi(); j jsonb; fails text[] := '{}'; moved text[];
BEGIN
  SELECT * INTO s FROM t10_s03;
  IF NOT (1 = ANY (pg_temp.den10(1, wit))) OR 16 = ANY (pg_temp.den10(1, wit)) OR 17 = ANY (pg_temp.den10(1, wit)) THEN RAISE EXCEPTION 'setup S03: %', pg_temp.den10(1, wit); END IF;
  SELECT jsonb_agg(k) INTO j FROM jsonb_array_elements_text(s.d->'jOn') k WHERE k <> 'case.view_case';
  j := COALESCE(j, '[]') || '["work.open_workspace", "exp.marked_pdf"]'::jsonb;
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', wit, 'cVersion', s.d->>'cVersion', 'jOn', j,
         'cRole', 'Renamed Witness', 'cPurpose', 'Ignored', 'cAppliesTo', 'party'));
  PERFORM pg_temp.ok10('S03', 1, r);
  IF pg_temp.nm9c(wit) IS DISTINCT FROM 'Witness' THEN fails := fails || 'renamed'::text; END IF;
  IF pg_temp.rd9c(wit) IS NOT NULL THEN fails := fails || format('RoleDetail written %s', pg_temp.rd9c(wit)); END IF;
  IF NOT (16 = ANY (pg_temp.den10(1, wit))) OR 1 = ANY (pg_temp.den10(1, wit)) OR 17 = ANY (pg_temp.den10(1, wit)) THEN fails := fails || format('denials %s', pg_temp.den10(1, wit)); END IF;
  -- Only the two modules that changed were written: the other rows of Witness in c1 are the same rows as before.
  IF (SELECT jsonb_agg(to_jsonb(rp) ORDER BY rp."nPMid") FROM public."RolePermission" rp
       WHERE rp."nCaseid" = pg_temp.c(1) AND rp."nRoleid" = wit AND rp."nPMid" NOT IN (1, 16)) IS DISTINCT FROM s.kept THEN
    fails := fails || 'other Witness rows rewritten'::text;
  END IF;
  -- The holders follow (et_pm_update_modules): u1 (a Witness) now has 16 denied and 1 allowed.
  IF pg_temp.den(1) IS DISTINCT FROM (SELECT array_agg(m ORDER BY m) FROM unnest(s.u1 || 16) m WHERE m <> 1) THEN fails := fails || format('u1 %s (was %s)', pg_temp.den(1), s.u1); END IF;
  IF pg_temp.rows10('RolePermission', format('"nCaseid" <> %L', pg_temp.c(1))) IS DISTINCT FROM s.other_cases
     OR pg_temp.rows10('UserPermission', format('"nCaseid" <> %L', pg_temp.c(1))) IS DISTINCT FROM s.other_users THEN
    fails := fails || 'another case moved'::text;
  END IF;
  IF pg_temp.cg10(1, wit) IS DISTINCT FROM ARRAY['exp.marked_pdf:on'] OR (pg_temp.rev10(1, wit)->>'nRev')::int IS DISTINCT FROM 1 THEN fails := fails || 'case rows or revision'::text; END IF;
  moved := pg_temp.moved10(s.st, pg_temp.state());
  IF moved && ARRAY['RoleMaster', 'RoleDetail', 'GlobalRole', 'GlobalRoleLog', 'PermissionDefault', 'RoleCatalogueGrant', 'CaseRole', 'TeamRelation', 'CaseRoleSeed'] THEN
    fails := fails || format('moved %s', moved);
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S03 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S03 edit of a default role: modules 1 and 16 changed through et_pm_update_modules (holders follow), the other rows untouched, 17 kept, name / purpose / applies to ignored, no other case moved: OK';
END $$;

-- S03b edit of a case custom role (Paralegal of c1): rename, purpose, applies to and a new permission on; then the same
--      permission off (the row is updated, never deleted); then a save that changes nothing.
DO $$
DECLARE id uuid := pg_temp.r10('Paralegal'); d jsonb; r jsonb; st jsonb; fails text[] := '{}'; moved text[]; v text;
BEGIN
  d := pg_temp.det10(1, id);
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion', 'cRole', ' Paralegal 10 ',
         'jOn', d->'jOn' || '["tr.view_transcripts"]'::jsonb, 'cPurpose', 'Bundles', 'cAppliesTo', 'teams'));
  PERFORM pg_temp.ok10('S03b edit', 1, r);
  IF pg_temp.nm9c(id) IS DISTINCT FROM 'Paralegal 10' THEN fails := fails || format('name %s', pg_temp.nm9c(id)); END IF;
  IF (pg_temp.rd9c(id) - 'dUpdateDt') IS DISTINCT FROM jsonb_build_object('nRoleid', id, 'cPurpose', 'Bundles', 'cAppliesTo', 'teams', 'nBasedOnRoleid', NULL, 'nRev', 1, 'nUpdateid', pg_temp.u(40)) THEN
    fails := fails || format('RoleDetail %s', pg_temp.rd9c(id));
  END IF;
  IF cardinality(pg_temp.cg10(1, id)) <> 1 OR (pg_temp.cg10(1, id))[1] NOT LIKE 'tr.%:on' THEN fails := fails || format('rows %s', pg_temp.cg10(1, id)); END IF;
  -- Off again: the same row, now off.
  d := pg_temp.det10(1, id);
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion',
         'jOn', (SELECT jsonb_agg(k) FROM jsonb_array_elements_text(d->'jOn') k WHERE k NOT LIKE 'tr.%'), 'cPurpose', 'Bundles', 'cAppliesTo', 'teams'));
  PERFORM pg_temp.ok10('S03b off', 1, r);
  IF cardinality(pg_temp.cg10(1, id)) <> 1 OR (pg_temp.cg10(1, id))[1] NOT LIKE 'tr.%:off' THEN fails := fails || format('rows after off %s', pg_temp.cg10(1, id)); END IF;
  IF pg_temp.nm9c(id) IS DISTINCT FROM 'Paralegal 10' THEN fails := fails || 'name after a save without cRole'::text; END IF;
  -- A save that changes nothing: Saved, a new cVersion; only the revision and RoleDetail rows move.
  d := pg_temp.det10(1, id);
  st := pg_temp.state();
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion', 'cRole', 'Paralegal 10', 'jOn', d->'jOn', 'cPurpose', 'Bundles', 'cAppliesTo', 'teams'));
  PERFORM pg_temp.ok10('S03b same', 1, r);
  moved := pg_temp.moved10(st, pg_temp.state());
  IF moved IS DISTINCT FROM ARRAY['CaseRoleRevision', 'RoleDetail'] OR r->>'cVersion' = d->>'cVersion' OR (pg_temp.rev10(1, id)->>'nRev')::int <> 3 THEN
    fails := fails || format('unchanged save moved %s, version %s -> %s', moved, d->>'cVersion', r->>'cVersion');
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S03b %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S03b edit of a case role: renamed through et_case_rolebuilder, purpose and applies to written, a new permission on then off (row updated, not deleted), a save that changes nothing moves only its revision and RoleDetail: OK';
END $$;

-- S03c a global role in c1 (Allow17 9c, whose global value of exp.marked_pdf is on since D02): off in c1 only; its
--      global value, its details and c2 do not move; on again in c1 (the row is updated), then off globally: c1 keeps on.
DO $$
DECLARE id uuid := pg_temp.r10('Allow17 9c'); d jsonb; r jsonb; g text; rd jsonb; fails text[] := '{}'; gd jsonb;
BEGIN
  g := pg_temp.rows10('RoleCatalogueGrant', 'true');
  rd := pg_temp.rd9c(id);
  d := pg_temp.det10(1, id);
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion', 'cRole', 'Not this name',
         'jOn', (SELECT jsonb_agg(k) FROM jsonb_array_elements_text(d->'jOn') k WHERE k <> 'exp.marked_pdf'), 'cPurpose', 'Not this purpose', 'cAppliesTo', 'teams'));
  PERFORM pg_temp.ok10('S03c off', 1, r);
  IF pg_temp.cg10(1, id) IS DISTINCT FROM ARRAY['exp.marked_pdf:off'] OR 'exp.marked_pdf' = ANY (pg_temp.on10(1, id))
     OR NOT ('exp.marked_pdf' = ANY (pg_temp.on10(2, id))) OR NOT (pg_temp.det10(1, id)->'jRoleOn' ? 'exp.marked_pdf')
     OR pg_temp.rows10('RoleCatalogueGrant', 'true') IS DISTINCT FROM g OR pg_temp.rd9c(id) IS DISTINCT FROM rd OR pg_temp.nm9c(id) IS DISTINCT FROM 'Allow17 9c' THEN
    fails := fails || format('off: rows %s, c1 %s, c2 %s', pg_temp.cg10(1, id), pg_temp.on10(1, id), pg_temp.on10(2, id));
  END IF;
  d := pg_temp.det10(1, id);
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion', 'jOn', d->'jOn' || '["exp.marked_pdf"]'::jsonb));
  PERFORM pg_temp.ok10('S03c on', 1, r);
  IF pg_temp.cg10(1, id) IS DISTINCT FROM ARRAY['exp.marked_pdf:on'] THEN fails := fails || format('on: rows %s', pg_temp.cg10(1, id)); END IF;
  gd := pg_temp.det9c(id);
  r := pg_temp.sv9c(jsonb_build_object('nRoleid', id, 'cVersion', gd->>'cVersion', 'jOn', (SELECT jsonb_agg(k) FROM jsonb_array_elements_text(gd->'jOn') k WHERE k <> 'exp.marked_pdf'), 'cAppliesTo', gd->>'cAppliesTo'));
  IF r->>'value' IS DISTINCT FROM 'Saved' THEN RAISE EXCEPTION 'setup S03c: global save %', r; END IF;
  IF NOT ('exp.marked_pdf' = ANY (pg_temp.on10(1, id))) OR 'exp.marked_pdf' = ANY (pg_temp.on10(2, id)) OR pg_temp.det10(1, id)->'jRoleOn' ? 'exp.marked_pdf' THEN
    fails := fails || format('global off: c1 %s, c2 %s', pg_temp.on10(1, id), pg_temp.on10(2, id));
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S03c %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S03c a global role in one case: a case row overrides the global value in that case only; name, details and global rows untouched; the other case still follows the global value: OK';
END $$;

-- S04 an edit with an old cVersion: Changed since you opened it, with the current cVersion; nothing written.
DO $$
DECLARE r jsonb; old jsonb := (SELECT d FROM t10_s03);
BEGIN
  r := pg_temp.no10('S04', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.wi(), 'cVersion', old->>'cVersion', 'jOn', old->'jOn'), 'Changed since you opened it');
  IF r->>'cVersion' IS DISTINCT FROM pg_temp.ver10(1, pg_temp.wi()) OR r->>'nRoleid' IS DISTINCT FROM pg_temp.wi()::text THEN RAISE EXCEPTION 'FAIL S04 row %', r; END IF;
  RAISE NOTICE 'PASS S04 an old cVersion: Changed since you opened it with the current cVersion, nothing written: OK';
END $$;

-- S05 cVersion moves on every existing write that changes the role in the case, and not on a change of one person.
DO $$
DECLARE par uuid := pg_temp.r10('Paralegal'); wit uuid := pg_temp.wi(); v text; r jsonb; fails text[] := '{}';
BEGIN
  -- a) et_pm_update_modules, role branch (the old 16-switch editor).
  v := pg_temp.ver10(1, par);
  r := pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', par, 'nPMid', 3, 'bValue', 3 = ANY (pg_temp.den10(1, par))));
  IF r->>'msg' IS DISTINCT FROM '1' OR pg_temp.ver10(1, par) = v THEN fails := fails || format('a) %s', r); END IF;
  -- b) et_case_rolebuilder 'E' (rename).
  v := pg_temp.ver10(1, par);
  r := pg_temp.one('et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'permission', 'E', 'nRoleid', par, 'cRole', 'Paralegal 10b'));
  IF r->>'value' IS DISTINCT FROM 'Renamed' OR pg_temp.ver10(1, par) = v THEN fails := fails || format('b) %s', r); END IF;
  -- c) et_pm_reset_permission, role branch (Witness differs from its template since S03).
  v := pg_temp.ver10(1, wit);
  r := pg_temp.one('et_pm_reset_permission', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nRoleid', wit));
  IF r->>'msg' IS DISTINCT FROM '1' OR pg_temp.ver10(1, wit) = v THEN fails := fails || format('c) %s', r); END IF;
  -- d) et_global_rolebuilder 'E' (a global role renamed).
  v := pg_temp.ver10(1, pg_temp.r10('CopyAllow17 9c'));
  r := pg_temp.one('et_global_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'permission', 'E', 'nRoleid', pg_temp.r10('CopyAllow17 9c'), 'cRole', 'CopyAllow17 9c b'));
  IF r->>'msg' IS DISTINCT FROM '1' OR pg_temp.ver10(1, pg_temp.r10('CopyAllow17 9c')) = v THEN fails := fails || format('d) %s', r); END IF;
  -- e) one person's change (the per-user branch): the role did not change, nor does its cVersion.
  v := pg_temp.ver10(1, wit);
  r := pg_temp.one('et_pm_update_modules', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'nUserid', pg_temp.u(2), 'nPMid', 9, 'bValue', true));
  IF r->>'msg' IS DISTINCT FROM '1' OR pg_temp.ver10(1, wit) IS DISTINCT FROM v THEN fails := fails || format('e) %s', r); END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S05 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S05 cVersion moves with et_pm_update_modules, et_case_rolebuilder E, et_pm_reset_permission and et_global_rolebuilder E, and not with a change of one person: OK';
END $$;

-- S06 a case never seeded (c3): the first module change seeds it exactly as et_case_seed_default_roles does (the
--     defaults and the active global roles get their templates, the case is marked), and the other roles' cVersion does
--     not move. A save of new permissions only (c4) does not seed, as today's writers do not.
DO $$
DECLARE wit uuid := pg_temp.wi(); d jsonb; r jsonb; vdu text := pg_temp.ver10(3, pg_temp.du()); vg text := pg_temp.ver10(3, pg_temp.r10('Deny17 9c'));
        bad text; fails text[] := '{}';
BEGIN
  d := pg_temp.det10(3, wit);
  IF d->'jOn' IS DISTINCT FROM to_jsonb(pg_temp.exp10(3, wit)) OR pg_temp.den10(3, wit) IS DISTINCT FROM public.et_role_template(wit) THEN RAISE EXCEPTION 'setup S06: %', d; END IF;
  r := pg_temp.sv10(0, jsonb_build_object('nCaseid', pg_temp.c(3), 'nRoleid', wit, 'cVersion', d->>'cVersion', 'jOn', d->'jOn' || '["work.open_workspace"]'::jsonb));
  PERFORM pg_temp.ok10('S06 c3', 3, r);
  IF NOT public.et_case_seeded(pg_temp.c(3)) OR NOT EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = pg_temp.c(3)) THEN fails := fails || 'c3 not seeded'::text; END IF;
  IF pg_temp.den10(3, wit) IS DISTINCT FROM ARRAY(SELECT m FROM unnest(public.et_role_template(wit)) m WHERE m <> 1 ORDER BY m) THEN fails := fails || format('Witness in c3 %s', pg_temp.den10(3, wit)); END IF;
  -- Every other default and active global role: its "RolePermission" rows in c3 = its template, as the seed writes them.
  SELECT string_agg(r."cRole", ', ') INTO bad FROM public."RoleMaster" r
   WHERE r."nRoleid" <> wit AND (r."nSrno" IS NOT NULL OR (r."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")))
     AND (SELECT COALESCE(array_agg(rp."nPMid" ORDER BY rp."nPMid"), '{}') FROM public."RolePermission" rp WHERE rp."nCaseid" = pg_temp.c(3) AND rp."nRoleid" = r."nRoleid")
         IS DISTINCT FROM public.et_role_template(r."nRoleid");
  IF bad IS NOT NULL THEN fails := fails || format('not seeded with their template: %s', bad); END IF;
  IF pg_temp.ver10(3, pg_temp.du()) IS DISTINCT FROM vdu OR pg_temp.ver10(3, pg_temp.r10('Deny17 9c')) IS DISTINCT FROM vg THEN fails := fails || 'the seed moved another role''s cVersion'::text; END IF;
  -- c4: new permissions only.
  d := pg_temp.det10(4, wit);
  r := pg_temp.sv10(0, jsonb_build_object('nCaseid', pg_temp.c(4), 'nRoleid', wit, 'cVersion', d->>'cVersion', 'jOn', d->'jOn' || '["exp.marked_pdf"]'::jsonb));
  PERFORM pg_temp.ok10('S06 c4', 4, r);
  IF public.et_case_seeded(pg_temp.c(4)) OR EXISTS (SELECT 1 FROM public."RolePermission" rp WHERE rp."nCaseid" = pg_temp.c(4))
     OR pg_temp.cg10(4, wit) IS DISTINCT FROM ARRAY['exp.marked_pdf:on'] THEN
    fails := fails || 'c4 seeded or row missing'::text;
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL S06 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS S06 a never-seeded case: the first module change seeds it as et_case_seed_default_roles does and moves no other role''s cVersion; new permissions only do not seed: OK';
END $$;

-- S07 refusals in order, nothing written each time.
DO $$
DECLARE wit uuid := pg_temp.wi(); par uuid := pg_temp.r10('Paralegal'); gone uuid := pg_temp.r10('Gone 9c'); r jsonb; v text; id uuid;
        ok jsonb := jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', NULL, 'cRole', 'New 10', 'nBasedOnRoleid', NULL, 'jOn', '["case.view_case"]'::jsonb, 'cAppliesTo', 'case');
        ed jsonb;
BEGIN
  v := pg_temp.ver10(1, wit);
  ed := jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', wit, 'cVersion', v, 'jOn', pg_temp.det10(1, wit)->'jOn');
  -- Not allowed first, whatever else is wrong.
  PERFORM pg_temp.no10('S07 not allowed + malformed role', 43, ed || '{"nRoleid": "x"}', 'Not allowed');
  PERFORM pg_temp.no10('S07 not allowed + unknown key', 43, ok || '{"jOn": ["nope.key"]}', 'Not allowed');
  -- Invalid request.
  PERFORM pg_temp.no10('S07 no case', 0, ok - 'nCaseid', 'Invalid request');
  PERFORM pg_temp.no10('S07 malformed case', 0, ok || '{"nCaseid": "x"}', 'Invalid request');
  PERFORM pg_temp.no10('S07 unknown case', 0, ok || jsonb_build_object('nCaseid', pg_temp.c(9)), 'Invalid request');
  PERFORM pg_temp.no10('S07 malformed nRoleid', 0, ed || '{"nRoleid": "x"}', 'Invalid request');
  PERFORM pg_temp.no10('S07 malformed nBasedOnRoleid', 0, ok || '{"nBasedOnRoleid": "x"}', 'Invalid request');
  PERFORM pg_temp.no10('S07 no jOn', 0, ok - 'jOn', 'Invalid request');
  PERFORM pg_temp.no10('S07 jOn an object', 0, ok || '{"jOn": {"a": 1}}', 'Invalid request');
  PERFORM pg_temp.no10('S07 jOn with a number', 0, ok || '{"jOn": [5]}', 'Invalid request');
  PERFORM pg_temp.no10('S07 jOn null', 0, ok || '{"jOn": null}', 'Invalid request');
  PERFORM pg_temp.no10('S07 cAppliesTo all', 0, ok || '{"cAppliesTo": "all"}', 'Invalid request');
  PERFORM pg_temp.no10('S07 create without cAppliesTo', 0, ok - 'cAppliesTo', 'Invalid request');
  PERFORM pg_temp.no10('S07 cPurpose of 201', 0, ok || jsonb_build_object('cPurpose', repeat('p', 201)), 'Invalid request');
  PERFORM pg_temp.no10('S07 edit without cVersion', 0, ed - 'cVersion', 'Invalid request');
  PERFORM pg_temp.no10('S07 edit with an empty cVersion', 0, ed || '{"cVersion": ""}', 'Invalid request');
  -- Unknown permission (before Role not found).
  PERFORM pg_temp.no10('S07 unknown key', 0, ok || '{"jOn": ["case.view_case", "nope.key"]}', 'Unknown permission');
  PERFORM pg_temp.no10('S07 unknown key, removed role', 0, ed || jsonb_build_object('nRoleid', gone, 'jOn', '["nope.key"]'::jsonb), 'Unknown permission');
  -- Role not found (before Changed since you opened it): a case role of another case, a removed global role, an unknown id.
  r := pg_temp.no10('S07 a case role of c1 in c2', 0, ed || jsonb_build_object('nCaseid', pg_temp.c(2), 'nRoleid', par, 'cVersion', '0.' || repeat('0', 32)), 'Role not found');
  IF r->>'nRoleid' IS DISTINCT FROM par::text OR r->'cVersion' <> 'null' THEN RAISE EXCEPTION 'FAIL S07 refusal row %', r; END IF;
  PERFORM pg_temp.no10('S07 removed role', 0, ed || jsonb_build_object('nRoleid', gone), 'Role not found');
  PERFORM pg_temp.no10('S07 unknown role', 0, ed || jsonb_build_object('nRoleid', gen_random_uuid()), 'Role not found');
  -- What et_case_rolebuilder refuses.
  r := pg_temp.no10('S07 no name', 0, ok - 'cRole', 'Name required');
  IF r->'nRoleid' <> 'null' OR r->'cVersion' <> 'null' THEN RAISE EXCEPTION 'FAIL S07 create refusal row %', r; END IF;
  PERFORM pg_temp.no10('S07 blank name', 0, ok || '{"cRole": "   "}', 'Name required');
  PERFORM pg_temp.no10('S07 name of 51', 0, ok || jsonb_build_object('cRole', repeat('n', 51)), 'Name too long');
  PERFORM pg_temp.no10('S07 a default role''s name', 0, ok || '{"cRole": "case admin"}', 'Name already used');
  PERFORM pg_temp.no10('S07 a global role''s name', 0, ok || '{"cRole": "Deny17 9c"}', 'Name already used');
  PERFORM pg_temp.no10('S07 a case role''s name', 0, ok || '{"cRole": "Clerk 10"}', 'Name already used');
  PERFORM pg_temp.no10('S07 copy source of another case', 0, ok || jsonb_build_object('nCaseid', pg_temp.c(2), 'nBasedOnRoleid', par), 'Copy source not found');
  PERFORM pg_temp.no10('S07 removed copy source', 0, ok || jsonb_build_object('nBasedOnRoleid', gone), 'Copy source not found');
  -- A rename refused in a save that also changes modules and new permissions: nothing of it written.
  r := pg_temp.det10(1, pg_temp.r10('Clerk 10'));
  PERFORM pg_temp.no10('S07 rename to a used name with other changes', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.r10('Clerk 10'),
            'cVersion', r->>'cVersion', 'cRole', 'Witness', 'jOn', '["work.open_workspace", "act.use_notification_inbox"]'::jsonb, 'cAppliesTo', 'case'), 'Name already used');
  RAISE NOTICE 'PASS S07 refusals in order (Not allowed, Invalid request, Unknown permission, Role not found, the builder''s), each a { msg, value, nRoleid, cVersion } row, nothing written each time: OK';
END $$;

-- B01 while another session holds the global key: Roles are being updated, try again (after Unknown permission, before
--     Role not found and Changed since you opened it); nothing written. The reads take no lock and still answer.
DO $$
DECLARE busy text := 'Roles are being updated, try again'; t0 timestamptz; secs numeric; wit uuid := pg_temp.wi();
        ok jsonb := jsonb_build_object('nCaseid', pg_temp.c(1), 'cRole', 'Busy 10', 'jOn', '[]'::jsonb, 'cAppliesTo', 'case');
        ed jsonb := jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', pg_temp.wi(), 'cVersion', pg_temp.ver10(1, pg_temp.wi()), 'jOn', '["case.view_case"]'::jsonb);
BEGIN
  PERFORM t9c.dblink_connect('t10', format('host=127.0.0.1 port=25433 dbname=%s user=postgres', current_database()));
  PERFORM t9c.dblink_exec('t10', 'BEGIN');
  PERFORM * FROM t9c.dblink('t10', 'SELECT 1 FROM (SELECT pg_advisory_xact_lock(hashtextextended(''et_global_roles'', 0))) s') AS t(x int);
  t0 := clock_timestamp();
  PERFORM pg_temp.no10('B01 create', 40, ok, busy);
  secs := extract(epoch FROM clock_timestamp() - t0);
  IF secs < 1.5 OR secs > 6 THEN RAISE EXCEPTION 'FAIL B01 gave up after % s (expected about 2 s)', secs; END IF;
  PERFORM pg_temp.no10('B01 edit', 40, ed, busy);
  PERFORM pg_temp.no10('B01 unknown key while busy', 40, ok || '{"jOn": ["nope.key"]}', 'Unknown permission');
  PERFORM pg_temp.no10('B01 removed role while busy', 40, ed || jsonb_build_object('nRoleid', pg_temp.r10('Gone 9c')), busy);
  PERFORM pg_temp.no10('B01 old version while busy', 40, ed || jsonb_build_object('cVersion', '0.' || repeat('0', 32)), busy);
  IF pg_temp.det10(1, wit, 40)->>'value' IS DISTINCT FROM 'Detail' OR pg_temp.cov10(1, 40)->0 ? 'msg' THEN RAISE EXCEPTION 'FAIL B01 a read waited or refused'; END IF;
  PERFORM t9c.dblink_exec('t10', 'ROLLBACK');
  PERFORM t9c.dblink_disconnect('t10');
  RAISE NOTICE 'PASS B01 global key held elsewhere: Roles are being updated, try again after about % s (after Unknown permission, before Role not found and the version check), nothing written; detail and coverage still answer: OK', round(secs, 1);
END $$;

-- P17 module 17 (not in the catalogue): an edit of a role that denies it in c1 (Deny17 9c) that allows Presentation (5)
--     and turns on a new permission changes 5 only; 17 stays denied. (Witness kept it allowed in S03, a Blank create
--     denied it in S01, copies kept the source's value in S02.)
DO $$
DECLARE id uuid := pg_temp.r10('Deny17 9c'); d jsonb; r jsonb; before int[];
BEGIN
  before := pg_temp.den10(1, id);
  IF before IS DISTINCT FROM ARRAY[5, 8, 15, 17] THEN RAISE EXCEPTION 'setup P17: %', before; END IF;
  d := pg_temp.det10(1, id);
  r := pg_temp.sv10(40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', d->>'cVersion',
         'jOn', d->'jOn' || '["pres.open_master_index_as_presenter", "act.view_case_activity"]'::jsonb));
  PERFORM pg_temp.ok10('P17', 1, r);
  IF pg_temp.den10(1, id) IS DISTINCT FROM ARRAY[8, 15, 17] THEN RAISE EXCEPTION 'FAIL P17 denials %', pg_temp.den10(1, id); END IF;
  RAISE NOTICE 'PASS P17 the module the catalogue does not list keeps its value through edits and copies (here: 5 allowed, 17 still denied): OK';
END $$;

-- V01 et_case_role_coverage.
DO $$
DECLARE rows jsonb := pg_temp.cov10(1, 40); bad text; na jsonb := '[{"msg": -1, "value": "Not allowed"}]'; want uuid[];
BEGIN
  IF pg_temp.keys10(rows->0) IS DISTINCT FROM ARRAY['cHeading', 'nOn', 'nRoleid'] THEN RAISE EXCEPTION 'FAIL V01 row keys %', rows->0; END IF;
  -- Every listed role is valid in c1, has nOn > 0 per row, one row per heading, the counts of its jOn per heading.
  SELECT string_agg(DISTINCT e->>'nRoleid', ', ') INTO bad FROM jsonb_array_elements(rows) e
   WHERE (e->>'nOn')::int < 1 OR NOT public.et_role_valid_for_case((e->>'nRoleid')::uuid, pg_temp.c(1))
      OR (e->>'nOn')::int IS DISTINCT FROM (SELECT count(*)::int FROM public."PermissionCatalogue" c
                                             WHERE c."cHeading" = e->>'cHeading' AND c."cKey" = ANY (pg_temp.exp10(1, (e->>'nRoleid')::uuid)));
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL V01 rows of %', bad; END IF;
  IF (SELECT count(*) FROM (SELECT DISTINCT e->>'nRoleid', e->>'cHeading' FROM jsonb_array_elements(rows) e) x) <> jsonb_array_length(rows) THEN RAISE EXCEPTION 'FAIL V01 a role and heading twice'; END IF;
  -- The roles listed: exactly the roles valid in c1 with at least one permission on.
  SELECT array_agg(r."nRoleid" ORDER BY r."nRoleid") INTO want FROM public."RoleMaster" r
   WHERE public.et_role_valid_for_case(r."nRoleid", pg_temp.c(1)) AND cardinality(pg_temp.exp10(1, r."nRoleid")) > 0;
  IF (SELECT array_agg(DISTINCT (e->>'nRoleid')::uuid ORDER BY (e->>'nRoleid')::uuid) FROM jsonb_array_elements(rows) e) IS DISTINCT FROM want THEN
    RAISE EXCEPTION 'FAIL V01 roles listed differ from the roles valid in c1 with something on';
  END IF;
  IF NOT (pg_temp.r10('Clerk 10') = ANY (want)) OR pg_temp.r10('Clerk 10 of c2') = ANY (want) OR pg_temp.r10('Blank 9c') = ANY (want) OR pg_temp.r10('Gone 9c') = ANY (want)
     OR (SELECT count(*) FROM unnest(want) w WHERE w IN (SELECT m."nRoleid" FROM public."RoleMaster" m WHERE m."nSrno" IS NOT NULL)) <> 5 THEN
    RAISE EXCEPTION 'FAIL V01 the five defaults and c1''s roles are not all listed, or c2''s role, Blank 9c (nothing on) or a removed role is';
  END IF;
  -- The defaults come first, by nSrno.
  IF (SELECT array_agg(m."nSrno" ORDER BY x.n) FROM (SELECT DISTINCT ON ((e->>'nRoleid')::uuid) (e->>'nRoleid')::uuid AS id, n FROM jsonb_array_elements(rows) WITH ORDINALITY e(e, n) ORDER BY (e->>'nRoleid')::uuid, n) x
       JOIN public."RoleMaster" m ON m."nRoleid" = x.id WHERE m."nSrno" IS NOT NULL) IS DISTINCT FROM ARRAY[1, 2, 3, 4, 5]
     OR (SELECT m."nSrno" FROM public."RoleMaster" m WHERE m."nRoleid" = (rows->0->>'nRoleid')::uuid) IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'FAIL V01 order';
  END IF;
  IF pg_temp.cov10(1, 43) IS DISTINCT FROM na OR pg_temp.call('et_case_role_coverage', jsonb_build_object('nMasterid', pg_temp.u(0))) IS DISTINCT FROM na
     OR pg_temp.cov10(9, 0) IS DISTINCT FROM na OR pg_temp.cov10(2, 40) IS DISTINCT FROM na THEN
    RAISE EXCEPTION 'FAIL V01 a refusal';
  END IF;
  RAISE NOTICE 'PASS V01 coverage: exactly the roles valid in the case with something on, one row per heading with its count of jOn, defaults first; Not allowed for a member, no case, an unknown case, another case''s admin: OK';
END $$;

-- R01 a removed case role (et_case_rolebuilder 'D'): detail and save Role not found, gone from coverage; its rows of this
--     migration stay.
DO $$
DECLARE id uuid := pg_temp.r10('Clerk 10'); v text := pg_temp.ver10(1, pg_temp.r10('Clerk 10')); r jsonb; g text; rv jsonb;
BEGIN
  g := pg_temp.rows10('CaseRoleCatalogueGrant', format('"nRoleid" = %L', id));
  rv := pg_temp.rev10(1, id);
  r := pg_temp.one('et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(40), 'nCaseid', pg_temp.c(1), 'permission', 'D', 'nRoleid', id));
  IF r->>'value' IS DISTINCT FROM 'Removed' THEN RAISE EXCEPTION 'setup R01: %', r; END IF;
  IF pg_temp.det10(1, id)->>'value' IS DISTINCT FROM 'Role not found'
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(pg_temp.cov10(1)) e WHERE e->>'nRoleid' = id::text)
     OR pg_temp.rows10('CaseRoleCatalogueGrant', format('"nRoleid" = %L', id)) IS DISTINCT FROM g OR pg_temp.rev10(1, id) IS DISTINCT FROM rv OR rv IS NULL THEN
    RAISE EXCEPTION 'FAIL R01 detail, coverage or rows';
  END IF;
  PERFORM pg_temp.no10('R01 save', 40, jsonb_build_object('nCaseid', pg_temp.c(1), 'nRoleid', id, 'cVersion', v, 'jOn', '[]'::jsonb), 'Role not found');
  RAISE NOTICE 'PASS R01 removed: detail and save Role not found, coverage no longer lists it, its case rows and revision kept: OK';
END $$;

-- D1 the rollback.
-- 9c's rollback is refused while this migration's functions read 9c's tables (release order), nothing changed.
SELECT set_config('etabella.drop_role_catalogue', 'yes', false) AS drop_setting;
CALL pg_temp.mark('10 D1 9c');
\echo 'D1 9c: loading 2026-12-09c''s down script while this migration is loaded. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-09c_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1 9c: end of the expected ERROR lines.'
SELECT set_config('etabella.drop_role_catalogue', '', false) AS drop_setting;
CALL pg_temp.same('10 D1 9c', '2026-12-09c''s down while this migration is loaded: refused, nothing changed');
-- G over a body that is not the up script's: refused, nothing changed.
SELECT set_config('etabella.drop_case_role_catalogue', 'yes', false) AS drop_setting;
CALL pg_temp.mark('10 D1 G', 'public.et_case_role_save(json, refcursor)');
\echo 'D1 G: loading the down script over a changed et_case_role_save. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1 G: end of the expected ERROR lines.'
CALL pg_temp.same('10 D1 G', 'down over a changed body: refused, nothing changed');
-- RO while another function still reads a table it drops: refused. The stand-in is dropped afterwards (a function this
--    test created; no data).
CREATE FUNCTION public.zz_test_crr_reader() RETURNS bigint LANGUAGE sql AS $$ SELECT count(*) FROM public."CaseRoleRevision" $$;
CALL pg_temp.mark('10 D1 RO');
\echo 'D1 RO: loading the down script while another function reads "CaseRoleRevision". It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1 RO: end of the expected ERROR lines.'
CALL pg_temp.same('10 D1 RO', 'down while another function reads a table it drops: refused, nothing changed');
DROP FUNCTION public.zz_test_crr_reader();
-- Without the session setting, and with 'no': refused.
SELECT set_config('etabella.drop_case_role_catalogue', '', false) AS drop_setting;
CALL pg_temp.mark('10 D1 none');
\echo 'D1: loading the down script without etabella.drop_case_role_catalogue. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('10 D1 none', 'down without the session setting: refused, nothing changed');
SELECT set_config('etabella.drop_case_role_catalogue', 'no', false) AS drop_setting;
CALL pg_temp.mark('10 D1 no');
\echo 'D1: loading the down script with etabella.drop_case_role_catalogue = no. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10_case_role_catalogue.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('10 D1 no', 'down with the session setting set to no: refused, nothing changed');
-- With the setting: the six functions and the two tables gone, every other function as before U01, no other row changed.
CREATE TEMP TABLE t10_before_down AS SELECT pg_temp.state() AS st;
SELECT set_config('etabella.drop_case_role_catalogue', 'yes', false) AS drop_setting;
\ir 2026-12-10_case_role_catalogue.down.sql
SELECT set_config('etabella.drop_case_role_catalogue', '', false) AS drop_setting;
DO $$
DECLARE b jsonb := (SELECT st FROM t10_before_down); st jsonb := pg_temp.state(); bad text;
BEGIN
  SELECT string_agg(f.sig, ', ') INTO bad FROM t10_fn f WHERE to_regprocedure(f.sig) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 still there: %', bad; END IF;
  SELECT string_agg(t.t, ', ') INTO bad FROM t10_tab t WHERE to_regclass(format('public.%I', t.t)) IS NOT NULL;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D1 a table is still there: %', bad; END IF;
  IF st->'bodies' IS DISTINCT FROM (SELECT t.st->'bodies' FROM t10_pre t) THEN
    RAISE EXCEPTION 'FAIL D1 the functions are not as before U01: %', pg_temp.diff((SELECT t.st FROM t10_pre t), st);
  END IF;
  IF st->'rows' IS DISTINCT FROM (b->'rows') - 'CaseRoleCatalogueGrant' - 'CaseRoleRevision' THEN
    RAISE EXCEPTION 'FAIL D1 the down script changed a row: %', pg_temp.diff(b, st);
  END IF;
  RAISE NOTICE 'PASS D1 down with the session setting: 6 functions and 2 tables gone, every function hash as before U01, no other row changed: OK';
END $$;

-- D2 the up script again: the same function hashes as after U01, both tables empty, no other row changed.
CREATE TEMP TABLE t10_before_d2 AS SELECT pg_temp.state() AS st;
\ir 2026-12-10_case_role_catalogue.up.sql
DO $$
DECLARE b jsonb := (SELECT st FROM t10_before_d2); bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 function hashes: %', bad; END IF;
  IF pg_temp.state()->'bodies' IS DISTINCT FROM (SELECT st->'bodies' FROM t10_up) THEN RAISE EXCEPTION 'FAIL D2 the functions differ from after U01'; END IF;
  IF EXISTS (SELECT 1 FROM public."CaseRoleCatalogueGrant") OR EXISTS (SELECT 1 FROM public."CaseRoleRevision") THEN RAISE EXCEPTION 'FAIL D2 the tables are not empty'; END IF;
  IF (pg_temp.state()->'rows') - 'CaseRoleCatalogueGrant' - 'CaseRoleRevision' IS DISTINCT FROM b->'rows' THEN RAISE EXCEPTION 'FAIL D2 the up script changed a row'; END IF;
  RAISE NOTICE 'PASS D2 up again after the rollback: the same hashes as after U01, both tables empty, no existing row changed: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-10_case_role_catalogue (PRE G0 G1a G1b G1c G1d G2 G3 U01 A01 D01 D02 S01 S02 S03 S03b S03c S04 S05 S06 S07 B01 P17 V01 R01 D1 D2): OK'
