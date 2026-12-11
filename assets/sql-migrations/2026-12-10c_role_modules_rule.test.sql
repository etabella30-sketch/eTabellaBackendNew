-- 2026-12-10c_role_modules_rule.test.sql
--
-- Scratch-database test of 2026-12-10c_role_modules_rule.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10b_case_role_reset_log.test.sql first: the fixture is built, every
--     migration up to 2026-12-10b is loaded in release order, their checks run (so the 2026-12-10b test passes again
--     here) and the database is left migrated with 2026-12-10b loaded. Helpers used from those files: pg_temp.u, c, wi,
--     du, ca, call, fetch_all, one, state, diff, h, src, set_body, mark, same (table t_state).
--   * Fixture additions: c6, a case that is never seeded, holding one stray "RolePermission" row of a global role
--     (Allow17 9c, a module outside its template: a row that does not seed the case) and one case role (Scribe 10c, made
--     by et_case_rolebuilder as a copy of Witness: its rows are Witness's template; the case stays never-seeded).
--     c4 (2026-12-10's fixture) is never seeded too. c9 is no case.
--   * Then this file tests:
--       PRE  the bodies the up script depends on hold the hashes its header names, et_pm_role_modules holds today's body
--            (2026-12-04b); a copy of today's body (pg_temp.old10c) answers exactly as the live function for every pair;
--            the defect as it is today: in a never-seeded case Witness is listed with every module allowed while
--            et_role_denials denies 14; the header's read-only check query says 'matches' four times;
--       G0   the up script with etabella.expected_database naming another database: refused, nothing changed;
--       G1a..G1c the up script over a hand-edited et_role_denials, et_case_seeded, et_role_valid_for_case: refused, kept;
--       G2   the up script over a hand-edited et_pm_role_modules: refused, kept;
--       G3   the up script while et_pm_role_modules does not exist (renamed away for the test): refused, nothing created;
--       U00  the up script is loaded;
--       B01  never-seeded cases (c4, c6) x the five system roles and every active global role: the template of the role
--            (PermissionDefault, read here directly) = et_role_denials; today's body answered otherwise (Witness in c4:
--            17 of 17 allowed before, 3 of 17 now; Allow17 9c in c6: its stray row before, its template now);
--       B02  seeded cases (c1, c2, c3, c5) x every role valid there: identical to today's body on the same data (the copy
--            pg_temp.old10c, called right after the new body) = the raw "RolePermission" rows = et_role_denials;
--       B03  custom roles of a case, in seeded c1 and in never-seeded c6: identical to today's body = the raw rows;
--       B04  a role that is not valid for the case: the same single refusal row as today's body;
--       B05  no nRoleid (absent or JSON null), in seeded and never-seeded cases: every module allowed, as today's body;
--       B06  an unknown case (c9) and a missing nCaseid: a system or global role answers et_role_denials (its template:
--            the rule, as for any never-seeded case; today's body answered every module allowed); a case role of c1 is
--            refused there, as today;
--       B07  read only: reading every pair (never-seeded and unknown cases included) changes no row of any table and no
--            function, seeds nothing (c4, c6 stay never-seeded, "RolePermission", "UserPermission", "CaseRoleSeed" row
--            counts unchanged); the body holds no INSERT, UPDATE, DELETE, TRUNCATE, DROP or seed call;
--       B08  the row set: for every valid pair, every "PermissionModule" row once, columns exactly nPMid, cModule, bValue,
--            bValue a boolean;
--       B09  the role cards agree with the role page: for every valid pair, the coded catalogue keys et_case_role_on lists
--            are exactly the modules this function allows;
--       U01  the hash of et_pm_role_modules is this script's own; the three bodies it depends on, every other function
--            and every row as before U00; name, arguments, result, language, volatility, security, owner and grants of
--            et_pm_role_modules unchanged; the header's check query says 'is 2026-12-10c'; a second run changes nothing;
--       D1   the rollback: refused in another database and over a changed body; then today's body is back: its hash
--            f97c638e361d3ee5fe5f6eb9ba2b0e7d and its text identical to the one saved at PRE (line ends aside: the older
--            files have CRLF, these LF), every other function and every row unchanged, the answers of today's body again;
--            a second run changes nothing;
--       D2   the up script again after the rollback: the same hashes and answers as after U00.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: leave the scratch database or throw it away.
-- Needs psql (\set, \ir, \echo) and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10c_role_modules_rule.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10b_case_role_reset_log.test.sql
\echo '---- 2026-12-10c_role_modules_rule: the fixture is ready (2026-12-10b test passed) ----'

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- The function of this migration: today's body (2026-12-04b) and this script's own (the same literals as in the up and
-- down scripts); the bodies it depends on (the hashes 2026-12-10b's header records).
CREATE TEMP TABLE t10c_fn (sig text PRIMARY KEY, old text NOT NULL, own text NOT NULL);
INSERT INTO t10c_fn VALUES
  ('public.et_pm_role_modules(json, refcursor)', 'f97c638e361d3ee5fe5f6eb9ba2b0e7d', '7b9d45deb315bfef159dddb35be2edc3');
CREATE TEMP TABLE t10c_dep (sig text PRIMARY KEY, h text NOT NULL);
INSERT INTO t10c_dep VALUES
  ('public.et_role_denials(uuid, uuid)',              '05e7521bb7c8346e63084500f0922072'),
  ('public.et_case_seeded(uuid)',                     'b6b54c776bae7807244a5e00377a4ff5'),
  ('public.et_role_valid_for_case(uuid, uuid)',       '4884c915bfd50f6de4b11036058e0416');

-- Fixture additions (see the header). c6: never seeded. Allow17 9c gets one stray "RolePermission" row there, of a
-- module its template allows (a global role's row does not seed a case: et_case_seeded counts default roles' rows only).
INSERT INTO public."CaseMaster" ("nCaseid", "cCasename", "cCaseno") VALUES (pg_temp.c(6), 'Lambda v Mu', 'C6');
INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
SELECT min(p."nPMid"), 'R', pg_temp.c(6), r."nRoleid", now()
  FROM public."RoleMaster" r CROSS JOIN public."PermissionModule" p
 WHERE r."cRole" = 'Allow17 9c' AND NOT (p."nPMid" = ANY (public.et_role_template(r."nRoleid")))
 GROUP BY r."nRoleid";
-- Scribe 10c: a case role of c6, made as the screen makes one (a copy of Witness): its "RolePermission" rows are the
-- denials of Witness in c6 (its template).
DO $$
DECLARE r jsonb := pg_temp.one('et_case_rolebuilder', jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(6),
                     'permission', 'N', 'cRole', 'Scribe 10c', 'nCopyRoleid', pg_temp.wi()));
BEGIN
  IF r->>'msg' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'setup: Scribe 10c not created: %', r; END IF;
END $$;
CREATE TEMP TABLE t10c_role (name text PRIMARY KEY, id uuid NOT NULL);
INSERT INTO t10c_role
SELECT r."cRole", r."nRoleid" FROM public."RoleMaster" r WHERE r."cRole" IN ('Allow17 9c', 'Scribe 10c', 'Gone 9c')
UNION ALL SELECT 'Clerk 10 removed', r."nRoleid" FROM public."RoleMaster" r WHERE r."cRole" = 'Clerk 10' AND r."cRStatus" = 'D'
UNION ALL SELECT 'Clerk 10 of c2', cr."nRoleid" FROM public."CaseRole" cr JOIN public."RoleMaster" r ON r."nRoleid" = cr."nRoleid"
           WHERE r."cRole" = 'Clerk 10' AND r."cRStatus" = 'A' AND cr."nCaseid" = pg_temp.c(2);
CREATE FUNCTION pg_temp.r10c(p_name text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE x uuid; BEGIN SELECT id INTO STRICT x FROM t10c_role WHERE name = p_name; RETURN x; END $$;

-- Helpers. Every helper that calls a function reads its cursor to the end and closes it (pg_temp.call / fetch_all).
-- body10c(case, role): the query coreapi sends (nMasterid, nCaseid, nRoleid; a NULL one left out).
CREATE FUNCTION pg_temp.body10c(p_case uuid, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', p_case, 'nRoleid', p_role)) $$;
-- srt10c(rows): rows sorted by nPMid (the function promises no order).
CREATE FUNCTION pg_temp.srt10c(rows jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(e ORDER BY (e->>'nPMid')::int, e->>'cModule', e::text), '[]') FROM jsonb_array_elements(rows) e $$;
-- rmb10c(body): et_pm_role_modules (the live body), every row, sorted.   rm10c(case, role): the same for coreapi's query.
CREATE FUNCTION pg_temp.rmb10c(body jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.srt10c(pg_temp.call('et_pm_role_modules', body)) $$;
CREATE FUNCTION pg_temp.rm10c(p_case uuid, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.rmb10c(pg_temp.body10c(p_case, p_role)) $$;
-- The text of today's body, saved before anything runs, and a copy of it as pg_temp.old10c (the old body on the same
-- data at any time).   oldb10c(body) / old10c_rm(case, role): its rows, sorted.
CREATE TEMP TABLE t10c_old AS SELECT pg_temp.src('public.et_pm_role_modules(json, refcursor)') AS src;
DO $$ BEGIN
  EXECUTE format('CREATE FUNCTION pg_temp.old10c(parameter json, ref1 refcursor) RETURNS SETOF refcursor LANGUAGE plpgsql AS %L',
                 (SELECT src FROM t10c_old));
END $$;
CREATE FUNCTION pg_temp.oldb10c(body jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM * FROM pg_temp.old10c(body::json, 'rt_old10c');
  RETURN pg_temp.srt10c(pg_temp.fetch_all('rt_old10c'));
END $$;
CREATE FUNCTION pg_temp.old10c_rm(p_case uuid, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.oldb10c(pg_temp.body10c(p_case, p_role)) $$;
-- The expected answers, sorted, each "PermissionModule" row once (as the function groups them):
--   exp10c(case, role): bValue = the module is not in et_role_denials(case, role) (the rule);
--   tpl10c(role):       bValue = the module is not in the role's template (PermissionDefault bStatus false, read here);
--   raw10c(case, role): bValue = no "RolePermission" row of the role in the case (today's meaning, read here);
--   all10c():           bValue true for every module.
CREATE FUNCTION pg_temp.exp10c(p_case uuid, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('nPMid', x."nPMid", 'cModule', x."cModule", 'bValue', x.ok) ORDER BY x."nPMid", x."cModule"), '[]')
    FROM (SELECT p."nPMid", p."cModule", NOT EXISTS (SELECT 1 FROM public.et_role_denials(p_case, p_role) d WHERE d."nPMid" = p."nPMid") AS ok
            FROM public."PermissionModule" p GROUP BY p."nPMid", p."cModule") x $$;
CREATE FUNCTION pg_temp.tpl10c(p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('nPMid', x."nPMid", 'cModule', x."cModule", 'bValue', x.ok) ORDER BY x."nPMid", x."cModule"), '[]')
    FROM (SELECT p."nPMid", p."cModule",
                 NOT EXISTS (SELECT 1 FROM public."PermissionDefault" pd WHERE pd."nRoleid" = p_role AND pd."bStatus" = false AND pd."nPMid" = p."nPMid") AS ok
            FROM public."PermissionModule" p GROUP BY p."nPMid", p."cModule") x $$;
CREATE FUNCTION pg_temp.raw10c(p_case uuid, p_role uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('nPMid', x."nPMid", 'cModule', x."cModule", 'bValue', x.ok) ORDER BY x."nPMid", x."cModule"), '[]')
    FROM (SELECT p."nPMid", p."cModule",
                 NOT EXISTS (SELECT 1 FROM public."RolePermission" rp WHERE rp."nCaseid" = p_case AND rp."nRoleid" = p_role AND rp."nPMid" = p."nPMid") AS ok
            FROM public."PermissionModule" p GROUP BY p."nPMid", p."cModule") x $$;
CREATE FUNCTION pg_temp.all10c() RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('nPMid', x."nPMid", 'cModule', x."cModule", 'bValue', true) ORDER BY x."nPMid", x."cModule"), '[]')
    FROM (SELECT p."nPMid", p."cModule" FROM public."PermissionModule" p GROUP BY p."nPMid", p."cModule") x $$;
-- nok10c(rows): how many rows say allowed.   refused10c: the refusal row.
CREATE FUNCTION pg_temp.nok10c(rows jsonb) RETURNS int LANGUAGE sql AS $$
  SELECT count(*)::int FROM jsonb_array_elements(rows) e WHERE e->'bValue' = 'true' $$;
CREATE FUNCTION pg_temp.refused10c() RETURNS jsonb LANGUAGE sql AS $$ SELECT '[{"msg": -1, "value": "Role not found"}]'::jsonb $$;
-- pairs10c(): every case of "CaseMaster" x every role valid in it (what the role cards of a case list), with whether the
-- case is seeded and whether the role is a case role.
CREATE FUNCTION pg_temp.pairs10c() RETURNS TABLE (cid uuid, rid uuid, rname text, seeded boolean, custom boolean) LANGUAGE sql AS $$
  SELECT c."nCaseid", r."nRoleid", r."cRole"::text, public.et_case_seeded(c."nCaseid"),
         EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid")
    FROM public."CaseMaster" c CROSS JOIN public."RoleMaster" r
   WHERE public.et_role_valid_for_case(r."nRoleid", c."nCaseid")
   ORDER BY c."nCaseid", r."nRoleid" $$;
-- sysglob10c(): the five system roles and every active global role.
CREATE FUNCTION pg_temp.sysglob10c() RETURNS TABLE (rid uuid, rname text) LANGUAGE sql AS $$
  SELECT r."nRoleid", r."cRole"::text FROM public."RoleMaster" r
   WHERE r."cRStatus" = 'A' AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))
   ORDER BY r."nSrno" NULLS LAST, r."cRole" $$;
-- chk10c(): the header's read-only check query (the same text as in the up script's header), as fn -> state.
CREATE FUNCTION pg_temp.chk10c() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_object_agg(q.fn, q.state) FROM (
SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
       CASE WHEN p.oid IS NULL THEN 'missing'
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.h THEN 'matches'
            WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.own THEN 'is 2026-12-10c'
            ELSE 'differs' END AS state
  FROM (VALUES ('et_role_denials(uuid, uuid)', '05e7521bb7c8346e63084500f0922072', NULL),
               ('et_case_seeded(uuid)', 'b6b54c776bae7807244a5e00377a4ff5', NULL),
               ('et_role_valid_for_case(uuid, uuid)', '4884c915bfd50f6de4b11036058e0416', NULL),
               ('et_pm_role_modules(json, refcursor)', 'f97c638e361d3ee5fe5f6eb9ba2b0e7d', '7b9d45deb315bfef159dddb35be2edc3')) v(fn, h, own)
  LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn)
  ) q $$;
-- attrs10c(): everything of et_pm_role_modules but its text: name, arguments, result, language, volatility, security,
-- strictness, owner, grants, settings.
CREATE FUNCTION pg_temp.attrs10c() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('name', p.proname, 'args', pg_get_function_arguments(p.oid), 'result', pg_get_function_result(p.oid),
                            'lang', l.lanname, 'volatile', p.provolatile, 'secdef', p.prosecdef, 'strict', p.proisstrict,
                            'retset', p.proretset, 'owner', p.proowner::regrole::text, 'acl', p.proacl::text, 'config', p.proconfig)
    FROM pg_proc p JOIN pg_language l ON l.oid = p.prolang WHERE p.oid = to_regprocedure('public.et_pm_role_modules(json, refcursor)') $$;
-- counts10c(): the row counts a seed or a write would move.
CREATE FUNCTION pg_temp.counts10c() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('RolePermission', (SELECT count(*) FROM public."RolePermission"),
                            'UserPermission', (SELECT count(*) FROM public."UserPermission"),
                            'CaseRoleSeed', (SELECT count(*) FROM public."CaseRoleSeed")) $$;

-- PRE the bodies the up script depends on hold the hashes its header names; et_pm_role_modules holds today's body; the
--     copy of today's body answers as the live one for every pair; the defect as it is today.
CREATE TEMP TABLE t10c_attrs AS SELECT pg_temp.attrs10c() AS a;
DO $$
DECLARE bad text; p record; n int := 0; wit uuid := pg_temp.wi(); live jsonb;
BEGIN
  SELECT string_agg(d.sig || ' ' || COALESCE(pg_temp.h(d.sig), 'missing'), '; ') INTO bad FROM t10c_dep d WHERE pg_temp.h(d.sig) IS DISTINCT FROM d.h;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL PRE dependency hashes differ from the header: %', bad; END IF;
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10c_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.old;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL PRE et_pm_role_modules is not today''s body (2026-12-04b): %', bad; END IF;
  IF public.et_case_seeded(pg_temp.c(4)) OR public.et_case_seeded(pg_temp.c(6)) OR NOT public.et_case_seeded(pg_temp.c(1))
     OR EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = pg_temp.c(9)) THEN
    RAISE EXCEPTION 'FAIL PRE fixture: c4 / c6 seeded, c1 not seeded, or c9 exists';
  END IF;
  IF pg_temp.raw10c(pg_temp.c(6), pg_temp.r10c('Scribe 10c')) IS DISTINCT FROM pg_temp.tpl10c(wit)
     OR pg_temp.raw10c(pg_temp.c(6), pg_temp.r10c('Allow17 9c')) = pg_temp.all10c()
     OR pg_temp.raw10c(pg_temp.c(6), pg_temp.r10c('Allow17 9c')) = pg_temp.tpl10c(pg_temp.r10c('Allow17 9c')) THEN
    RAISE EXCEPTION 'FAIL PRE fixture: Scribe 10c rows or Allow17 9c''s stray row in c6';
  END IF;
  IF pg_temp.chk10c() IS DISTINCT FROM '{"et_case_seeded(uuid)": "matches", "et_role_denials(uuid, uuid)": "matches", "et_pm_role_modules(json, refcursor)": "matches", "et_role_valid_for_case(uuid, uuid)": "matches"}'::jsonb THEN
    RAISE EXCEPTION 'FAIL PRE the header''s check query: %', pg_temp.chk10c();
  END IF;
  -- The copy answers as the live body, for every pair and for the refusals.
  FOR p IN SELECT * FROM pg_temp.pairs10c() LOOP
    IF pg_temp.old10c_rm(p.cid, p.rid) IS DISTINCT FROM pg_temp.rm10c(p.cid, p.rid) THEN RAISE EXCEPTION 'FAIL PRE the copy differs for % in %', p.rname, p.cid; END IF;
    n := n + 1;
  END LOOP;
  IF pg_temp.old10c_rm(pg_temp.c(2), pg_temp.r10c('Scribe 10c')) IS DISTINCT FROM pg_temp.rm10c(pg_temp.c(2), pg_temp.r10c('Scribe 10c'))
     OR pg_temp.rm10c(pg_temp.c(2), pg_temp.r10c('Scribe 10c')) IS DISTINCT FROM pg_temp.refused10c() THEN
    RAISE EXCEPTION 'FAIL PRE the copy refuses otherwise';
  END IF;
  -- The defect: Witness in never-seeded c4 is listed with every module allowed; the rule denies 14.
  live := pg_temp.rm10c(pg_temp.c(4), wit);
  IF live IS DISTINCT FROM pg_temp.all10c() OR cardinality(pg_temp.den10(4, wit)) <> 14 OR pg_temp.nok10c(live) <> 17 THEN
    RAISE EXCEPTION 'FAIL PRE the defect is not as described: Witness in c4 %, denials %', live, pg_temp.den10(4, wit);
  END IF;
  RAISE NOTICE 'PASS PRE the 3 bodies the up script depends on hold the hashes of its header, et_pm_role_modules is today''s (f97c638e...), the header check query says matches x4; the copy of today''s body answers as the live one for all % pairs; today: Witness in never-seeded c4 listed 17 of 17 allowed while et_role_denials denies 14: OK', n;
END $$;

-- The state before this migration's up script ever ran.
CREATE TEMP TABLE t10c_pre AS SELECT pg_temp.state() AS st;

-- G0 the up script with etabella.expected_database naming another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10c G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10c G0', 'wrong database: refused, nothing changed');

-- G1a..G1c a body the up script depends on was changed (a hand edit, a later migration): refused, kept.
CALL pg_temp.mark('10c G1a', 'public.et_role_denials(uuid, uuid)');
\echo 'G1a: loading the up script over a hand-edited et_role_denials. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.up.sql
\set ON_ERROR_STOP on
\echo 'G1a: end of the expected ERROR lines.'
CALL pg_temp.same('10c G1a', 'up over a foreign et_role_denials: refused, the body kept, et_pm_role_modules unchanged');
CALL pg_temp.mark('10c G1b', 'public.et_case_seeded(uuid)');
\echo 'G1b: loading the up script over a hand-edited et_case_seeded. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.up.sql
\set ON_ERROR_STOP on
\echo 'G1b: end of the expected ERROR lines.'
CALL pg_temp.same('10c G1b', 'up over a foreign et_case_seeded: refused, the body kept, et_pm_role_modules unchanged');
CALL pg_temp.mark('10c G1c', 'public.et_role_valid_for_case(uuid, uuid)');
\echo 'G1c: loading the up script over a hand-edited et_role_valid_for_case. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.up.sql
\set ON_ERROR_STOP on
\echo 'G1c: end of the expected ERROR lines.'
CALL pg_temp.same('10c G1c', 'up over a foreign et_role_valid_for_case: refused, the body kept, et_pm_role_modules unchanged');

-- G2 et_pm_role_modules itself was changed: refused, kept.
CALL pg_temp.mark('10c G2', 'public.et_pm_role_modules(json, refcursor)');
\echo 'G2: loading the up script over a hand-edited et_pm_role_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('10c G2', 'up over a foreign et_pm_role_modules: refused, the foreign body kept');

-- G3 et_pm_role_modules does not exist (renamed away for the test, renamed back afterwards; nothing is dropped):
--    refused, nothing created.
ALTER FUNCTION public.et_pm_role_modules(json, refcursor) RENAME TO et_pm_role_modules_away10c;
CALL pg_temp.mark('10c G3');
\echo 'G3: loading the up script while et_pm_role_modules does not exist. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.up.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('10c G3', 'up without et_pm_role_modules: refused, nothing created');
ALTER FUNCTION public.et_pm_role_modules_away10c(json, refcursor) RENAME TO et_pm_role_modules;
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10c_pre) OR pg_temp.attrs10c() IS DISTINCT FROM (SELECT a FROM t10c_attrs) THEN
    RAISE EXCEPTION 'FAIL G the guard tests left: %', pg_temp.diff((SELECT st FROM t10c_pre), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS G every refused load left the database as before PRE: OK';
END $$;

-- U00 the up script.
\ir 2026-12-10c_role_modules_rule.up.sql
CREATE TEMP TABLE t10c_up AS SELECT pg_temp.state() AS st;

-- B01 never-seeded cases (c4, c6) x the five system roles and every active global role: the template = the rule.
DO $$
DECLARE r record; k int; new jsonb; old jsonb; n int := 0; nchanged int := 0; fails text[] := '{}'; wit uuid := pg_temp.wi();
        al uuid := pg_temp.r10c('Allow17 9c');
BEGIN
  FOREACH k IN ARRAY ARRAY[4, 6] LOOP
    IF public.et_case_seeded(pg_temp.c(k)) THEN RAISE EXCEPTION 'setup B01: c% is seeded', k; END IF;
    FOR r IN SELECT * FROM pg_temp.sysglob10c() LOOP
      new := pg_temp.rm10c(pg_temp.c(k), r.rid);
      old := pg_temp.old10c_rm(pg_temp.c(k), r.rid);
      IF new IS DISTINCT FROM pg_temp.tpl10c(r.rid) OR new IS DISTINCT FROM pg_temp.exp10c(pg_temp.c(k), r.rid) THEN
        fails := fails || format('%s in c%s: %s allowed, template allows %s', r.rname, k, pg_temp.nok10c(new), pg_temp.nok10c(pg_temp.tpl10c(r.rid)));
      END IF;
      IF old IS DISTINCT FROM pg_temp.raw10c(pg_temp.c(k), r.rid) THEN fails := fails || format('%s in c%s: the old body is not the raw rows', r.rname, k); END IF;
      IF new IS DISTINCT FROM old THEN nchanged := nchanged + 1; END IF;
      n := n + 1;
    END LOOP;
  END LOOP;
  IF (SELECT count(*) FROM pg_temp.sysglob10c() s WHERE s.rid IN (pg_temp.wi(), pg_temp.du(), pg_temp.ca())) <> 3
     OR (SELECT count(*) FROM pg_temp.sysglob10c() s WHERE s.rid NOT IN (SELECT g."nRoleid" FROM public."GlobalRole" g)) <> 5
     OR (SELECT count(*) FROM pg_temp.sysglob10c() s WHERE s.rid IN (SELECT g."nRoleid" FROM public."GlobalRole" g)) < 1 THEN
    fails := fails || 'the role list is not the five system roles plus the global roles'::text;
  END IF;
  -- Witness in c4: 17 of 17 before, 3 of 17 now. Allow17 9c in c6: its stray row before, its template now.
  IF pg_temp.nok10c(pg_temp.rm10c(pg_temp.c(4), wit)) <> 3 OR pg_temp.nok10c(pg_temp.old10c_rm(pg_temp.c(4), wit)) <> 17 THEN
    fails := fails || format('Witness in c4: now %s, before %s', pg_temp.nok10c(pg_temp.rm10c(pg_temp.c(4), wit)), pg_temp.nok10c(pg_temp.old10c_rm(pg_temp.c(4), wit)));
  END IF;
  IF pg_temp.rm10c(pg_temp.c(6), al) IS DISTINCT FROM pg_temp.tpl10c(al) OR pg_temp.old10c_rm(pg_temp.c(6), al) IS DISTINCT FROM pg_temp.raw10c(pg_temp.c(6), al)
     OR pg_temp.rm10c(pg_temp.c(6), al) = pg_temp.old10c_rm(pg_temp.c(6), al) THEN
    fails := fails || 'Allow17 9c in c6'::text;
  END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B01 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B01 never-seeded cases c4, c6 x the 5 system roles and every active global role (% pairs, % answers differ from today''s): each = the role''s template = et_role_denials; Witness in c4 3 of 17 allowed (today 17 of 17); Allow17 9c in c6 its template (today its stray row): OK', n, nchanged;
END $$;

-- B02 seeded cases x every role valid there: identical to today's body on the same data = the raw rows = the rule.
DO $$
DECLARE p record; new jsonb; n int := 0; nc int := 0; fails text[] := '{}';
BEGIN
  FOR p IN SELECT * FROM pg_temp.pairs10c() WHERE seeded LOOP
    new := pg_temp.rm10c(p.cid, p.rid);
    IF new IS DISTINCT FROM pg_temp.old10c_rm(p.cid, p.rid) OR new IS DISTINCT FROM pg_temp.raw10c(p.cid, p.rid)
       OR new IS DISTINCT FROM pg_temp.exp10c(p.cid, p.rid) THEN
      fails := fails || format('%s in %s', p.rname, p.cid);
    END IF;
    n := n + 1;
    IF p.custom THEN nc := nc + 1; END IF;
  END LOOP;
  IF (SELECT count(DISTINCT cid) FROM pg_temp.pairs10c() WHERE seeded) <> 4 OR n < 40 THEN fails := fails || format('only %s pairs', n); END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B02 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B02 seeded cases c1, c2, c3, c5 x every role valid there (% pairs, % of them case roles): identical to today''s body on the same data = the raw "RolePermission" rows = et_role_denials: OK', n, nc;
END $$;

-- B03 custom roles of a case, in seeded c1 and never-seeded c6: identical to today's body = the raw rows.
DO $$
DECLARE p record; new jsonb; n int := 0; fails text[] := '{}'; scribe uuid := pg_temp.r10c('Scribe 10c');
BEGIN
  FOR p IN SELECT * FROM pg_temp.pairs10c() WHERE custom LOOP
    new := pg_temp.rm10c(p.cid, p.rid);
    IF new IS DISTINCT FROM pg_temp.old10c_rm(p.cid, p.rid) OR new IS DISTINCT FROM pg_temp.raw10c(p.cid, p.rid) THEN
      fails := fails || format('%s in %s', p.rname, p.cid);
    END IF;
    n := n + 1;
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_temp.pairs10c() WHERE custom AND rid = scribe AND cid = pg_temp.c(6) AND NOT seeded)
     OR NOT EXISTS (SELECT 1 FROM pg_temp.pairs10c() WHERE custom AND cid = pg_temp.c(1)) THEN
    fails := fails || 'no case role in c1 or Scribe 10c not in never-seeded c6'::text;
  END IF;
  IF pg_temp.nok10c(pg_temp.rm10c(pg_temp.c(6), scribe)) <> 3 THEN fails := fails || format('Scribe 10c %s', pg_temp.rm10c(pg_temp.c(6), scribe)); END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B03 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B03 case roles (% pairs, in seeded c1 and c2 and in never-seeded c6): identical to today''s body = their raw "RolePermission" rows (Scribe 10c in c6: Witness''s 14 denials it was made with): OK', n;
END $$;

-- B04 a role that is not valid for the case: the same single refusal row as today's body.
DO $$
DECLARE b jsonb; fails text[] := '{}'; n int := 0;
BEGIN
  FOR b IN SELECT x FROM unnest(ARRAY[
      pg_temp.body10c(pg_temp.c(2), pg_temp.r10c('Scribe 10c')),         -- a case role of c6 in c2 (seeded)
      pg_temp.body10c(pg_temp.c(4), pg_temp.r10c('Scribe 10c')),         -- a case role of c6 in c4 (never seeded)
      pg_temp.body10c(pg_temp.c(6), pg_temp.r10c('Clerk 10 of c2')),     -- a case role of c2 in c6
      pg_temp.body10c(pg_temp.c(1), pg_temp.r10c('Gone 9c')),            -- a removed global role
      pg_temp.body10c(pg_temp.c(4), pg_temp.r10c('Gone 9c')),
      pg_temp.body10c(pg_temp.c(1), pg_temp.r10c('Clerk 10 removed')),   -- a removed case role
      pg_temp.body10c(pg_temp.c(1), '00000000-0000-4000-8000-0000000000aa'::uuid),   -- no such role
      pg_temp.body10c(pg_temp.c(9), pg_temp.r10c('Scribe 10c'))]) x LOOP  -- a case role in no case
    IF pg_temp.rmb10c(b) IS DISTINCT FROM pg_temp.refused10c() OR pg_temp.oldb10c(b) IS DISTINCT FROM pg_temp.refused10c() THEN
      fails := fails || format('%s: %s (today %s)', b, pg_temp.rmb10c(b), pg_temp.oldb10c(b));
    END IF;
    n := n + 1;
  END LOOP;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B04 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B04 a role not valid for the case (% kinds: another case''s role, a removed global or case role, no such role, a case role in no case): one row { msg -1, value Role not found }, as today: OK', n;
END $$;

-- B05 no nRoleid (absent or JSON null): every module allowed, as today, in seeded and never-seeded cases.
DO $$
DECLARE k int; b jsonb; fails text[] := '{}';
BEGIN
  FOREACH k IN ARRAY ARRAY[1, 4, 6, 9] LOOP
    FOR b IN SELECT x FROM unnest(ARRAY[pg_temp.body10c(pg_temp.c(k), NULL),
                                        pg_temp.body10c(pg_temp.c(k), NULL) || '{"nRoleid": null}'::jsonb]) x LOOP
      IF pg_temp.rmb10c(b) IS DISTINCT FROM pg_temp.all10c() OR pg_temp.oldb10c(b) IS DISTINCT FROM pg_temp.all10c() THEN
        fails := fails || format('%s: %s', b, pg_temp.rmb10c(b));
      END IF;
    END LOOP;
  END LOOP;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B05 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B05 no nRoleid (absent or null) in c1 (seeded), c4, c6 (never seeded) and c9 (no case): every module allowed, as today: OK';
END $$;

-- B06 an unknown case (c9) and a missing nCaseid: a system or global role answers the rule (et_role_denials: its
--     template); today's body answered every module allowed. A case role is refused there, as today (B04).
DO $$
DECLARE r record; fails text[] := '{}'; n int := 0; b jsonb;
BEGIN
  FOR r IN SELECT * FROM pg_temp.sysglob10c() LOOP
    IF pg_temp.rm10c(pg_temp.c(9), r.rid) IS DISTINCT FROM pg_temp.exp10c(pg_temp.c(9), r.rid)
       OR pg_temp.rm10c(pg_temp.c(9), r.rid) IS DISTINCT FROM pg_temp.tpl10c(r.rid)
       OR pg_temp.old10c_rm(pg_temp.c(9), r.rid) IS DISTINCT FROM pg_temp.all10c() THEN
      fails := fails || format('%s in c9', r.rname);
    END IF;
    b := jsonb_build_object('nMasterid', pg_temp.u(0), 'nRoleid', r.rid);
    IF pg_temp.rmb10c(b) IS DISTINCT FROM pg_temp.tpl10c(r.rid) OR pg_temp.oldb10c(b) IS DISTINCT FROM pg_temp.all10c() THEN
      fails := fails || format('%s without nCaseid', r.rname);
    END IF;
    n := n + 1;
  END LOOP;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B06 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B06 no such case (c9) and no nCaseid, % system and global roles: the rule (their template; today every module allowed); a case role there is refused as today (B04): OK', n;
END $$;

-- B07 read only: reading every pair changes nothing and seeds nothing; the body writes nothing.
DO $$
DECLARE before jsonb := pg_temp.state(); cnt jsonb := pg_temp.counts10c(); p record; r record; x jsonb; k int; bad text;
BEGIN
  FOR p IN SELECT * FROM pg_temp.pairs10c() LOOP
    x := pg_temp.rm10c(p.cid, p.rid);
  END LOOP;
  FOREACH k IN ARRAY ARRAY[4, 6, 9] LOOP
    FOR r IN SELECT * FROM pg_temp.sysglob10c() LOOP
      x := pg_temp.rm10c(pg_temp.c(k), r.rid);
      x := pg_temp.rm10c(pg_temp.c(k), NULL);
    END LOOP;
  END LOOP;
  IF pg_temp.state() IS DISTINCT FROM before OR pg_temp.counts10c() IS DISTINCT FROM cnt THEN
    RAISE EXCEPTION 'FAIL B07 a read changed: % (counts % -> %)', pg_temp.diff(before, pg_temp.state()), cnt, pg_temp.counts10c();
  END IF;
  IF public.et_case_seeded(pg_temp.c(4)) OR public.et_case_seeded(pg_temp.c(6)) OR EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = pg_temp.c(9)) THEN
    RAISE EXCEPTION 'FAIL B07 a read seeded a case';
  END IF;
  SELECT string_agg(f.sig, ', ') INTO bad FROM t10c_fn f
   WHERE pg_temp.src(f.sig) ~* '\m(insert|update|delete|truncate|drop|alter|create|et_case_seed_default_roles|et_pm_update_modules|et_pm_reset_permission)\M';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL B07 the body holds a write or a seed: %', bad; END IF;
  RAISE NOTICE 'PASS B07 read only: every pair read (never-seeded and unknown cases too) left every table and function as before (RolePermission %, UserPermission %, CaseRoleSeed % rows), c4 and c6 still never seeded; the body holds no write and no seed call: OK',
    cnt->'RolePermission', cnt->'UserPermission', cnt->'CaseRoleSeed';
END $$;

-- B08 the row set: every "PermissionModule" row once, columns exactly nPMid, cModule, bValue, bValue a boolean.
DO $$
DECLARE p record; rows jsonb; fails text[] := '{}'; n int := 0; nm int := (SELECT count(*) FROM public."PermissionModule");
BEGIN
  FOR p IN SELECT * FROM pg_temp.pairs10c() LOOP
    rows := pg_temp.call('et_pm_role_modules', pg_temp.body10c(p.cid, p.rid));
    IF jsonb_array_length(rows) <> nm
       OR (SELECT count(DISTINCT e->>'nPMid') FROM jsonb_array_elements(rows) e) <> nm
       OR EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE pg_temp.keys10(e) IS DISTINCT FROM ARRAY['bValue', 'cModule', 'nPMid']
                                                                OR jsonb_typeof(e->'bValue') <> 'boolean')
       OR EXISTS (SELECT 1 FROM public."PermissionModule" pm
                   WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rows) e WHERE (e->>'nPMid')::int = pm."nPMid" AND e->>'cModule' = pm."cModule")) THEN
      fails := fails || format('%s in %s: %s', p.rname, p.cid, rows);
    END IF;
    n := n + 1;
  END LOOP;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B08 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B08 every valid pair (%): the % "PermissionModule" rows once each, columns nPMid, cModule, bValue (a boolean): OK', n, nm;
END $$;

-- B09 the role cards agree with the role page: the coded catalogue keys et_case_role_on lists = the modules allowed here.
DO $$
DECLARE p record; fails text[] := '{}'; n int := 0; on_keys text[]; rows jsonb;
BEGIN
  FOR p IN SELECT * FROM pg_temp.pairs10c() LOOP
    on_keys := public.et_case_role_on(p.cid, p.rid);
    rows := pg_temp.rm10c(p.cid, p.rid);
    IF EXISTS (SELECT 1 FROM public."PermissionCatalogue" c
                WHERE c."nPMid" IS NOT NULL
                  AND (c."cKey" = ANY (on_keys)) IS DISTINCT FROM
                      (SELECT bool_and((e->>'bValue')::boolean) FROM jsonb_array_elements(rows) e WHERE (e->>'nPMid')::int = c."nPMid")) THEN
      fails := fails || format('%s in %s', p.rname, p.cid);
    END IF;
    n := n + 1;
  END LOOP;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL B09 %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS B09 every valid pair (%): the coded catalogue keys of et_case_role_on (the role page) are exactly the modules allowed here (the cards): OK', n;
END $$;

-- U01 the hash is this script's own; nothing else changed; a second run changes nothing.
DO $$
DECLARE pre jsonb := (SELECT st FROM t10c_pre); up jsonb := (SELECT st FROM t10c_up); bad text;
BEGIN
  SELECT string_agg(f.sig || ' ' || COALESCE(pg_temp.h(f.sig), 'missing'), '; ') INTO bad FROM t10c_fn f WHERE pg_temp.h(f.sig) IS DISTINCT FROM f.own;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 function hash: %', bad; END IF;
  SELECT string_agg(d.sig, '; ') INTO bad FROM t10c_dep d WHERE pg_temp.h(d.sig) IS DISTINCT FROM d.h;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL U01 a body it depends on changed: %', bad; END IF;
  IF (up->'bodies') - 'et_pm_role_modules(json,refcursor)' IS DISTINCT FROM (pre->'bodies') - 'et_pm_role_modules(json,refcursor)'
     OR NOT (up->'bodies' ? 'et_pm_role_modules(json,refcursor)') THEN
    RAISE EXCEPTION 'FAIL U01 another function changed: %', pg_temp.diff(pre, up);
  END IF;
  IF up->'rows' IS DISTINCT FROM pre->'rows' THEN RAISE EXCEPTION 'FAIL U01 a row changed: %', pg_temp.diff(pre, up); END IF;
  IF pg_temp.attrs10c() IS DISTINCT FROM (SELECT a FROM t10c_attrs) THEN
    RAISE EXCEPTION 'FAIL U01 attributes of et_pm_role_modules: % (before %)', pg_temp.attrs10c(), (SELECT a FROM t10c_attrs);
  END IF;
  IF pg_temp.chk10c() IS DISTINCT FROM '{"et_case_seeded(uuid)": "matches", "et_role_denials(uuid, uuid)": "matches", "et_pm_role_modules(json, refcursor)": "is 2026-12-10c", "et_role_valid_for_case(uuid, uuid)": "matches"}'::jsonb THEN
    RAISE EXCEPTION 'FAIL U01 the header''s check query: %', pg_temp.chk10c();
  END IF;
  RAISE NOTICE 'PASS U01 up: et_pm_role_modules holds this script''s body (7b9d45de...), the 3 bodies it depends on, every other function and every row as before, its name, arguments, result, language, volatility, security, owner and grants unchanged; the check query says is 2026-12-10c: OK';
END $$;
\ir 2026-12-10c_role_modules_rule.up.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10c_up) OR pg_temp.attrs10c() IS DISTINCT FROM (SELECT a FROM t10c_attrs) THEN
    RAISE EXCEPTION 'FAIL U01 the second run changed: %', pg_temp.diff((SELECT st FROM t10c_up), pg_temp.state());
  END IF;
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- The answers after the up script, for D2.
CREATE TEMP TABLE t10c_new AS
SELECT p.cid, p.rid, pg_temp.rm10c(p.cid, p.rid) AS rows FROM pg_temp.pairs10c() p;

-- D1 the rollback.
-- In another database: refused, nothing changed.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10c D1 db');
\echo 'D1 db: loading the down script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.down.sql
\set ON_ERROR_STOP on
\echo 'D1 db: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10c D1 db', 'down in another database: refused, nothing changed');
-- Over a body that is neither this script's nor today's: refused, kept.
CALL pg_temp.mark('10c D1 G', 'public.et_pm_role_modules(json, refcursor)');
\echo 'D1 G: loading the down script over a changed et_pm_role_modules. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10c_role_modules_rule.down.sql
\set ON_ERROR_STOP on
\echo 'D1 G: end of the expected ERROR lines.'
CALL pg_temp.same('10c D1 G', 'down over a changed et_pm_role_modules: refused, the body kept');
-- The rollback.
\ir 2026-12-10c_role_modules_rule.down.sql
CREATE TEMP TABLE t10c_down AS SELECT pg_temp.state() AS st;
DO $$
DECLARE pre jsonb := (SELECT st FROM t10c_pre); st jsonb := (SELECT st FROM t10c_down); p record; fails text[] := '{}'; n int := 0;
BEGIN
  IF pg_temp.h('public.et_pm_role_modules(json, refcursor)') IS DISTINCT FROM 'f97c638e361d3ee5fe5f6eb9ba2b0e7d' THEN
    RAISE EXCEPTION 'FAIL D1 not today''s body: %', pg_temp.h('public.et_pm_role_modules(json, refcursor)');
  END IF;
  -- The text: identical to the one saved at PRE, line ends aside (2026-12-04b's file has CRLF, this one LF).
  IF replace(pg_temp.src('public.et_pm_role_modules(json, refcursor)'), E'\r', '') IS DISTINCT FROM replace((SELECT src FROM t10c_old), E'\r', '') THEN
    RAISE EXCEPTION 'FAIL D1 the restored text differs from today''s';
  END IF;
  IF st->'bodies' IS DISTINCT FROM pre->'bodies' OR st->'rows' IS DISTINCT FROM pre->'rows' THEN
    RAISE EXCEPTION 'FAIL D1 not as before U00: %', pg_temp.diff(pre, st);
  END IF;
  IF pg_temp.attrs10c() IS DISTINCT FROM (SELECT a FROM t10c_attrs) THEN RAISE EXCEPTION 'FAIL D1 attributes: %', pg_temp.attrs10c(); END IF;
  IF pg_temp.chk10c()->>'et_pm_role_modules(json, refcursor)' IS DISTINCT FROM 'matches' THEN RAISE EXCEPTION 'FAIL D1 check query: %', pg_temp.chk10c(); END IF;
  -- Today's answers again.
  FOR p IN SELECT * FROM pg_temp.pairs10c() LOOP
    IF pg_temp.rm10c(p.cid, p.rid) IS DISTINCT FROM pg_temp.old10c_rm(p.cid, p.rid) THEN fails := fails || format('%s in %s', p.rname, p.cid); END IF;
    n := n + 1;
  END LOOP;
  IF pg_temp.nok10c(pg_temp.rm10c(pg_temp.c(4), pg_temp.wi())) <> 17 THEN fails := fails || 'Witness in c4'::text; END IF;
  IF cardinality(fails) > 0 THEN RAISE EXCEPTION 'FAIL D1 answers differ from today''s body: %', array_to_string(fails, ' | '); END IF;
  RAISE NOTICE 'PASS D1 down: et_pm_role_modules is today''s again (f97c638e..., text identical to the saved one line ends aside, attributes unchanged), every other function and every row as before U00, today''s answers for all % pairs: OK', n;
END $$;
\ir 2026-12-10c_role_modules_rule.down.sql
DO $$ BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10c_down) THEN RAISE EXCEPTION 'FAIL D1 the second down changed: %', pg_temp.diff((SELECT st FROM t10c_down), pg_temp.state()); END IF;
  RAISE NOTICE 'PASS D1 a second down changes nothing: OK';
END $$;

-- D2 the up script again: the same hashes and answers as after U00.
\ir 2026-12-10c_role_modules_rule.up.sql
DO $$
DECLARE bad text;
BEGIN
  IF pg_temp.state() IS DISTINCT FROM (SELECT st FROM t10c_up) THEN RAISE EXCEPTION 'FAIL D2 not as after U00: %', pg_temp.diff((SELECT st FROM t10c_up), pg_temp.state()); END IF;
  SELECT string_agg(format('%s in %s', t.rid, t.cid), '; ') INTO bad FROM t10c_new t WHERE pg_temp.rm10c(t.cid, t.rid) IS DISTINCT FROM t.rows;
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'FAIL D2 answers differ from after U00: %', bad; END IF;
  RAISE NOTICE 'PASS D2 up after the rollback: the same functions, rows and answers as after U00: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-10c_role_modules_rule (PRE G0 G1a G1b G1c G2 G3 B01 B02 B03 B04 B05 B06 B07 B08 B09 U01 D1 D2): OK'
