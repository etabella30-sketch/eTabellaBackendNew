-- 2026-12-11a_my_admin_scope.test.sql
--
-- Scratch-database test of 2026-12-11a_my_admin_scope.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10g_case_members_bulk_add.test.sql first: the fixture is built, every
--     migration of the roles chain up to 2026-12-10g is loaded in release order and their checks run. Helpers used from
--     those files: pg_temp.u, c, du, ca, call, one, state, diff, mark, same, h.
--   * Fixture additions (after G1; production has the column): "CaseMaster"."isArchived" boolean NOT NULL default false.
--     Two new teams of c1 (91, 92) and new people, so the changes the earlier tests left on teams 11 / 13 and on their
--     people play no part:
--       u84 Default User on team 91                     u85 Default User on teams 91 and 92
--       u86 Default User on 91 + Case Admin INACTIVE on 92
--       u87 Case Admin on 91                            u88 Case Admin on 91, View case denied ("UserPermission" row, VC)
--       u89 Case Admin on 91, access ended              u90 Witness on 91 + Default User on 92
--       u91 Case Admin INACTIVE on 91 only
--     Existing: u80 super admin (Default User of c1), u82 in no case, u42 Case Admin of c2.
--   * Then this file tests:
--       PRE  nothing of this script exists; the check says 'ready';
--       G0   the up script in another database: refused, nothing changed;
--       G1   the up script without "CaseMaster"."isArchived": refused, nothing changed;
--       G2   the up script while one of its functions has another body: refused, nothing changed;
--       U00  the up script: exactly the five functions are new, nothing else differs; 'applied';
--       U01  a second run changes nothing;
--       C01  et_my_case_catalogue: a super admin has every key (also in a case they are not in); nobody else outside the
--            case; an inactive row alone gives nothing;
--       C02  a plain Default User: every old-code key without a "UserPermission" row + the new keys on in the role;
--       C03  the own change beats the role (allow and deny); an inactive own change counts for nothing;
--       C04  the team change beats the role, Deny wins across teams; the own change beats the team; a Case Admin holder
--            gets no team change; a team change on an INACTIVE row counts for nothing;
--       C05  two roles: a key is on only when on in both; an inactive row's role does not count;
--       C06  an old-code key with a "UserPermission" row is off (View case for u88);
--       A01  et_my_case_allows: super admin true (also archived); the key; unknown key / NULLs false; archived case false;
--            access ended false;
--       M01  et_my_admin_cases: only active Case Admin, View case on, not archived, access not ended; counts and teams;
--       R01  et_pm_my_admin: refusals, a case admin, a super admin, someone with none;
--       R02  et_pm_my_catalogue: refusals ('Invalid request', 'Not in case'), keys in order, bCaseAdmin, super admin;
--       N01  no body of this script writes anything; the reads above changed no row;
--       D1   the rollback: refused when a function was changed by hand; then exactly the state before U00; again: no change;
--       D2   the up script again: 'applied'.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: throw the scratch database away.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-11a_my_admin_scope.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10g_case_members_bulk_add.test.sql
\echo '---- 2026-12-11a_my_admin_scope: the fixture is ready (2026-12-10g test passed) ----'

-- Helpers of this file (bodies checked when first called: some use functions the up script adds).
SET check_function_bodies = off;
CREATE FUNCTION pg_temp.eq11a(p_label text, got anyelement, want anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL % got % expected %', p_label, got, want; END IF;
END $$;
CREATE FUNCTION pg_temp.t91() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000091'::uuid $$;
CREATE FUNCTION pg_temp.t92() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '30000000-0000-4000-8000-000000000092'::uuid $$;
-- pg_temp.wit() (Witness) comes from the 2026-12-10g test.
-- mine(case, user): et_my_case_catalogue as an array, in its order.
CREATE FUNCTION pg_temp.mine(p_case uuid, p_user uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(m."cKey" ORDER BY m.n), '{}') FROM public.et_my_case_catalogue(p_case, p_user) WITH ORDINALITY m("cKey", n) $$;
CREATE FUNCTION pg_temp.has(p_case uuid, p_user uuid, p_key text) RETURNS boolean LANGUAGE sql AS $$
  SELECT p_key = ANY (pg_temp.mine(p_case, p_user)) $$;
-- plain(case, role, user): what a person with ONE role, no change and no team change has: the old-code keys without a
-- "UserPermission" row, and the new keys on in the role. Written independently of the script.
CREATE FUNCTION pg_temp.plain(p_case uuid, p_role uuid, p_user uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}') FROM public."PermissionCatalogue" c
   WHERE (c."nPMid" IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                                 WHERE up."nCaseid" = p_case AND up."nUserid" = p_user AND up."nPMid" = c."nPMid"))
      OR (c."nPMid" IS NULL AND c."cKey" = ANY (public.et_case_role_on(p_case, p_role))) $$;
CREATE FUNCTION pg_temp.allkeys() RETURNS text[] LANGUAGE sql AS $$
  SELECT array_agg(c."cKey" ORDER BY c."nOrder") FROM public."PermissionCatalogue" c $$;
-- chk11a(): the header's read-only check.
CREATE FUNCTION pg_temp.chk11a() RETURNS text LANGUAGE sql AS $$
  SELECT CASE WHEN count(p.oid) = 0 THEN 'ready'
              WHEN count(p.oid) = 5 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) THEN 'applied'
              ELSE 'refuse' END
    FROM (VALUES ('public.et_my_case_catalogue(uuid, uuid)',      '9ed268ea0d9eddad35e455a2086fbaa4'),
                 ('public.et_my_case_allows(uuid, uuid, text)',   'b2ccf475b7b7df65ba0e3be602e06b67'),
                 ('public.et_my_admin_cases(uuid)',               'cad038de2e52e4af299dcb1af02db0eb'),
                 ('public.et_pm_my_admin(json, refcursor)',       '94e7dfd0fe6f93a50aeb7a696344eebf'),
                 ('public.et_pm_my_catalogue(json, refcursor)',   '658f0e6b9c4ea388e004e0b824f80351')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) $$;

RESET check_function_bodies;

-- PRE
DO $$ BEGIN
  PERFORM pg_temp.eq11a('PRE check query', pg_temp.chk11a(), 'ready');
  IF NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'case.view_case' AND "nPMid" = 16) THEN
    RAISE EXCEPTION 'FAIL PRE setup: case.view_case should be the old code 16 (VC)';
  END IF;
  IF NOT ('reader.compare_documents' = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())))
     OR 'docs.paginate' = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())) THEN
    RAISE EXCEPTION 'FAIL PRE setup: Default User in c1 should have reader.compare_documents on and docs.paginate off';
  END IF;
  RAISE NOTICE 'PASS PRE nothing of 2026-12-11a exists; the check says ready: OK';
END $$;

-- G0 another database.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('11a G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11a_my_admin_scope.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('11a G0', 'the up script in another database: refused, nothing changed');

-- G1 "CaseMaster"."isArchived" missing (the fixture has no such column yet).
CALL pg_temp.mark('11a G1');
\echo 'G1: loading the up script while "CaseMaster"."isArchived" is missing. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11a_my_admin_scope.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same('11a G1', 'the up script without CaseMaster.isArchived: refused, nothing changed');

-- Fixture additions (see the header).
ALTER TABLE public."CaseMaster" ADD COLUMN "isArchived" boolean NOT NULL DEFAULT false;
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cClr") VALUES
  (pg_temp.t91(), pg_temp.c(1), 'ZZ 11a Team A', '#123456'),
  (pg_temp.t92(), pg_temp.c(1), 'ZZ 11a Team B', NULL);
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  (pg_temp.u(84), 'A84', 'Plain', 'a84@example.test', false, 'A'),
  (pg_temp.u(85), 'A85', 'TwoTeams', 'a85@example.test', false, 'A'),
  (pg_temp.u(86), 'A86', 'InactiveCA', 'a86@example.test', false, 'A'),
  (pg_temp.u(87), 'A87', 'CaseAdmin', 'a87@example.test', false, 'A'),
  (pg_temp.u(88), 'A88', 'NoView', 'a88@example.test', false, 'A'),
  (pg_temp.u(89), 'A89', 'Ended', 'a89@example.test', false, 'A'),
  (pg_temp.u(90), 'A90', 'TwoRoles', 'a90@example.test', false, 'A'),
  (pg_temp.u(91), 'A91', 'OnlyInactive', 'a91@example.test', false, 'A');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt", "dAccessEnd") VALUES
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(84), pg_temp.du(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(85), pg_temp.du(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t92(), pg_temp.u(85), pg_temp.du(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(86), pg_temp.du(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t92(), pg_temp.u(86), pg_temp.ca(), 'I', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(87), pg_temp.ca(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(88), pg_temp.ca(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(89), pg_temp.ca(), 'A', '2026-12-11', now() - interval '1 day'),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(90), pg_temp.wit(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t92(), pg_temp.u(90), pg_temp.du(), 'A', '2026-12-11', NULL),
  (pg_temp.c(1), pg_temp.t91(), pg_temp.u(91), pg_temp.ca(), 'I', '2026-12-11', NULL);
INSERT INTO public."UserPermission" ("nPMid", "cType", "nCaseid", "nUserid") VALUES (16, 'VC', pg_temp.c(1), pg_temp.u(88));
CREATE TEMP TABLE t11a_pre AS SELECT pg_temp.state() AS st;

-- G2 one of its functions exists with another body.
CREATE FUNCTION public.et_my_admin_cases(p_user uuid)
RETURNS TABLE("nCaseid" uuid, "cCasename" text, "cCaseno" text, "dUpdateDt" timestamp, "nUsers" int, "nTeams" int, "jTeams" jsonb)
LANGUAGE sql STABLE AS $fn$ SELECT NULL::uuid, NULL::text, NULL::text, NULL::timestamp, 0, 0, '[]'::jsonb WHERE false $fn$;
CALL pg_temp.mark('11a G2');
\echo 'G2: loading the up script while one of its functions has another body. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11a_my_admin_scope.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('11a G2', 'the up script over a function of its name with another body: refused, nothing changed');
DROP FUNCTION public.et_my_admin_cases(uuid);
DO $$ BEGIN
  PERFORM pg_temp.eq11a('G2 cleanup', pg_temp.diff((SELECT st FROM t11a_pre), pg_temp.state()), NULL::text);
END $$;

-- U00 the up script.
\ir 2026-12-11a_my_admin_scope.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('U00 what the up script changed', pg_temp.diff((SELECT st FROM t11a_pre), pg_temp.state()),
    'bodies:et_my_admin_cases(uuid), bodies:et_my_case_allows(uuid,uuid,text), bodies:et_my_case_catalogue(uuid,uuid), bodies:et_pm_my_admin(json,refcursor), bodies:et_pm_my_catalogue(json,refcursor)');
  PERFORM pg_temp.eq11a('U00 check query', pg_temp.chk11a(), 'applied');
  RAISE NOTICE 'PASS U00 the up script: exactly the five functions are new, nothing else changed; the check says applied: OK';
END $$;
CREATE TEMP TABLE t11a_u00 AS SELECT pg_temp.state() AS st;

-- U01 a second run.
\ir 2026-12-11a_my_admin_scope.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('U01 second run', pg_temp.diff((SELECT st FROM t11a_u00), pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- C01 super admin, outsiders, inactive only.
DO $$ BEGIN
  PERFORM pg_temp.eq11a('C01 super admin in c1', pg_temp.mine(pg_temp.c(1), pg_temp.u(80)), pg_temp.allkeys());
  PERFORM pg_temp.eq11a('C01 super admin in c2 (not a member)', pg_temp.mine(pg_temp.c(2), pg_temp.u(80)), pg_temp.allkeys());
  PERFORM pg_temp.eq11a('C01 in no case', pg_temp.mine(pg_temp.c(1), pg_temp.u(82)), '{}'::text[]);
  PERFORM pg_temp.eq11a('C01 member of another case', pg_temp.mine(pg_temp.c(1), pg_temp.u(42)), '{}'::text[]);
  PERFORM pg_temp.eq11a('C01 inactive Case Admin only', pg_temp.mine(pg_temp.c(1), pg_temp.u(91)), '{}'::text[]);
  PERFORM pg_temp.eq11a('C01 NULL case', pg_temp.mine(NULL, pg_temp.u(80)), '{}'::text[]);
  PERFORM pg_temp.eq11a('C01 NULL user', pg_temp.mine(pg_temp.c(1), NULL), '{}'::text[]);
  RAISE NOTICE 'PASS C01 super admin every key; nobody else outside the case; an inactive row alone gives nothing: OK';
END $$;

-- C02 plain Default User; Case Admin.
DO $$ BEGIN
  PERFORM pg_temp.eq11a('C02 plain Default User', pg_temp.mine(pg_temp.c(1), pg_temp.u(84)), pg_temp.plain(pg_temp.c(1), pg_temp.du(), pg_temp.u(84)));
  PERFORM pg_temp.eq11a('C02 Case Admin', pg_temp.mine(pg_temp.c(1), pg_temp.u(87)), pg_temp.plain(pg_temp.c(1), pg_temp.ca(), pg_temp.u(87)));
  PERFORM pg_temp.eq11a('C02 Default User has View case', pg_temp.has(pg_temp.c(1), pg_temp.u(84), 'case.view_case'), true);
  PERFORM pg_temp.eq11a('C02 Default User: compare on', pg_temp.has(pg_temp.c(1), pg_temp.u(84), 'reader.compare_documents'), true);
  PERFORM pg_temp.eq11a('C02 Default User: paginate off', pg_temp.has(pg_temp.c(1), pg_temp.u(84), 'docs.paginate'), false);
  RAISE NOTICE 'PASS C02 one role, no change: old codes without a denial + the role''s new keys: OK';
END $$;

-- C03 own changes.
INSERT INTO public."UserCatalogueOverride" ("nCaseid", "nUserid", "cKey", "bAllow", "bActive") VALUES
  (pg_temp.c(1), pg_temp.u(84), 'docs.paginate', true, true),
  (pg_temp.c(1), pg_temp.u(84), 'reader.compare_documents', false, true),
  (pg_temp.c(1), pg_temp.u(85), 'docs.paginate', true, false);
DO $$ BEGIN
  PERFORM pg_temp.eq11a('C03 own allow beats the role', pg_temp.has(pg_temp.c(1), pg_temp.u(84), 'docs.paginate'), true);
  PERFORM pg_temp.eq11a('C03 own deny beats the role', pg_temp.has(pg_temp.c(1), pg_temp.u(84), 'reader.compare_documents'), false);
  PERFORM pg_temp.eq11a('C03 inactive own change counts for nothing', pg_temp.has(pg_temp.c(1), pg_temp.u(85), 'docs.paginate'), false);
  RAISE NOTICE 'PASS C03 the own change beats the role; an inactive one counts for nothing: OK';
END $$;

-- C04 team changes.
INSERT INTO public."TeamCatalogueOverride" ("nCaseid", "nTeamid", "cKey", "bAllow", "bActive") VALUES
  (pg_temp.c(1), pg_temp.t91(), 'reader.compare_documents', false, true),
  (pg_temp.c(1), pg_temp.t91(), 'docs.paginate', true, true),
  (pg_temp.c(1), pg_temp.t92(), 'docs.paginate', false, true),
  (pg_temp.c(1), pg_temp.t92(), 'reader.compare_documents', true, true);
INSERT INTO public."UserCatalogueOverride" ("nCaseid", "nUserid", "cKey", "bAllow", "bActive") VALUES
  (pg_temp.c(1), pg_temp.u(85), 'reader.compare_documents', true, true);
DO $$
DECLARE ca_cmp boolean := 'reader.compare_documents' = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.ca()));
        ca_pag boolean := 'docs.paginate' = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.ca()));
BEGIN
  -- u84: own changes (C03) still win over team 91.
  PERFORM pg_temp.eq11a('C04 own beats team (deny kept)', pg_temp.has(pg_temp.c(1), pg_temp.u(84), 'reader.compare_documents'), false);
  -- u86: team 91 only counts (92 is an inactive row): compare off by team, paginate on by team.
  PERFORM pg_temp.eq11a('C04 team deny beats the role', pg_temp.has(pg_temp.c(1), pg_temp.u(86), 'reader.compare_documents'), false);
  PERFORM pg_temp.eq11a('C04 team allow beats the role; inactive row''s team ignored', pg_temp.has(pg_temp.c(1), pg_temp.u(86), 'docs.paginate'), true);
  -- u85: teams 91 + 92 disagree on paginate: Deny wins; compare: team 91 deny vs 92 allow -> deny, but own allow wins.
  PERFORM pg_temp.eq11a('C04 Deny wins across teams', pg_temp.has(pg_temp.c(1), pg_temp.u(85), 'docs.paginate'), false);
  PERFORM pg_temp.eq11a('C04 own allow beats the teams', pg_temp.has(pg_temp.c(1), pg_temp.u(85), 'reader.compare_documents'), true);
  -- u87: Case Admin on team 91: no team change, the role decides.
  PERFORM pg_temp.eq11a('C04 Case Admin holder: no team change (compare)', pg_temp.has(pg_temp.c(1), pg_temp.u(87), 'reader.compare_documents'), ca_cmp);
  PERFORM pg_temp.eq11a('C04 Case Admin holder: no team change (paginate)', pg_temp.has(pg_temp.c(1), pg_temp.u(87), 'docs.paginate'), ca_pag);
  RAISE NOTICE 'PASS C04 team change beats the role, Deny wins, own beats team, none for a Case Admin, inactive rows ignored: OK';
END $$;

-- C05 two roles; an inactive row's role.
DO $$
DECLARE k text;
BEGIN
  -- A new key on in exactly one of Witness and Default User (no team change on teams 91 / 92 for it).
  SELECT c."cKey" INTO k FROM public."PermissionCatalogue" c
   WHERE c."nPMid" IS NULL
     AND (c."cKey" = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())))
         <> (c."cKey" = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.wit())))
     AND NOT EXISTS (SELECT 1 FROM public."TeamCatalogueOverride" o WHERE o."cKey" = c."cKey" AND o."nTeamid" IN (pg_temp.t91(), pg_temp.t92()))
     AND NOT EXISTS (SELECT 1 FROM public."UserCatalogueOverride" o WHERE o."cKey" = c."cKey" AND o."nUserid" = pg_temp.u(84))
   ORDER BY c."nOrder" LIMIT 1;
  IF k IS NULL THEN RAISE EXCEPTION 'FAIL C05 setup: no new key on in exactly one of Witness and Default User'; END IF;
  PERFORM pg_temp.eq11a('C05 on in one of two roles = off', pg_temp.has(pg_temp.c(1), pg_temp.u(90), k), false);
  PERFORM pg_temp.eq11a('C05 the same key for a plain Default User = its role value', pg_temp.has(pg_temp.c(1), pg_temp.u(84), k),
                        k = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())));
  -- All new keys of u90 = on in BOTH roles, minus the two keys teams 91 and 92 disagree on (Deny wins, C04).
  PERFORM pg_temp.eq11a('C05 two roles: the new keys are the keys on in both',
    (SELECT COALESCE(array_agg(x ORDER BY x), '{}') FROM unnest(pg_temp.mine(pg_temp.c(1), pg_temp.u(90))) x
      WHERE x IN (SELECT "cKey" FROM public."PermissionCatalogue" WHERE "nPMid" IS NULL)),
    (SELECT COALESCE(array_agg(x ORDER BY x), '{}')
       FROM unnest(public.et_case_role_on(pg_temp.c(1), pg_temp.du())) x
      WHERE x = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.wit()))
        AND x IN (SELECT "cKey" FROM public."PermissionCatalogue" WHERE "nPMid" IS NULL)
        AND x NOT IN ('reader.compare_documents', 'docs.paginate')));
  SELECT c."cKey" INTO k FROM public."PermissionCatalogue" c
   WHERE c."nPMid" IS NULL AND c."cKey" = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.ca()))
     AND NOT (c."cKey" = ANY (public.et_case_role_on(pg_temp.c(1), pg_temp.du())))
     AND NOT EXISTS (SELECT 1 FROM public."TeamCatalogueOverride" o WHERE o."cKey" = c."cKey" AND o."nTeamid" IN (pg_temp.t91(), pg_temp.t92()))
   ORDER BY c."nOrder" LIMIT 1;
  IF k IS NULL THEN RAISE EXCEPTION 'FAIL C05 setup: no new key on in Case Admin and off in Default User'; END IF;
  PERFORM pg_temp.eq11a('C05 an inactive Case Admin row gives nothing', pg_temp.has(pg_temp.c(1), pg_temp.u(86), k), false);
  PERFORM pg_temp.eq11a('C05 an active Case Admin has it', pg_temp.has(pg_temp.c(1), pg_temp.u(87), k), true);
  RAISE NOTICE 'PASS C05 two roles: on only when on in both; an inactive row''s role does not count: OK';
END $$;

-- C06 an old-code key with a denial.
DO $$ BEGIN
  PERFORM pg_temp.eq11a('C06 View case denied', pg_temp.has(pg_temp.c(1), pg_temp.u(88), 'case.view_case'), false);
  PERFORM pg_temp.eq11a('C06 the rest as the role', pg_temp.mine(pg_temp.c(1), pg_temp.u(88)), pg_temp.plain(pg_temp.c(1), pg_temp.ca(), pg_temp.u(88)));
  RAISE NOTICE 'PASS C06 an old-code key with a UserPermission row is off: OK';
END $$;

-- A01 et_my_case_allows.
DO $$ BEGIN
  PERFORM pg_temp.eq11a('A01 super admin', public.et_my_case_allows(pg_temp.c(2), pg_temp.u(80), 'case.edit_case_details'), true);
  PERFORM pg_temp.eq11a('A01 case admin, key as computed', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(87), 'case.edit_case_details'),
                        pg_temp.has(pg_temp.c(1), pg_temp.u(87), 'case.edit_case_details'));
  PERFORM pg_temp.eq11a('A01 own deny', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(84), 'reader.compare_documents'), false);
  PERFORM pg_temp.eq11a('A01 own allow', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(84), 'docs.paginate'), true);
  PERFORM pg_temp.eq11a('A01 not in case', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(82), 'case.view_case'), false);
  PERFORM pg_temp.eq11a('A01 unknown key', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(80), 'no.such_key'), false);
  PERFORM pg_temp.eq11a('A01 NULL key', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(80), NULL), false);
  PERFORM pg_temp.eq11a('A01 NULL case', public.et_my_case_allows(NULL, pg_temp.u(80), 'case.view_case'), false);
  PERFORM pg_temp.eq11a('A01 NULL user', public.et_my_case_allows(pg_temp.c(1), NULL, 'case.view_case'), false);
  PERFORM pg_temp.eq11a('A01 access ended', public.et_my_case_allows(pg_temp.c(1), pg_temp.u(89), 'case.view_case'), false);
  PERFORM pg_temp.eq11a('A01 case admin of c2 before archiving', public.et_my_case_allows(pg_temp.c(2), pg_temp.u(42), 'case.view_case'),
                        pg_temp.has(pg_temp.c(2), pg_temp.u(42), 'case.view_case'));
  RAISE NOTICE 'PASS A01 et_my_case_allows: super admin, the key, unknown / NULL, not in case, access ended: OK';
END $$;

-- M01 "My cases".
DO $$
DECLARE r record; want_users int; want_teams int;
BEGIN
  PERFORM pg_temp.eq11a('M01 case admin u87', (SELECT array_agg(m."nCaseid") FROM public.et_my_admin_cases(pg_temp.u(87)) m), ARRAY[pg_temp.c(1)]);
  SELECT * INTO STRICT r FROM public.et_my_admin_cases(pg_temp.u(87));
  SELECT count(DISTINCT "nUserid") INTO want_users FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "cStatus" = 'A';
  SELECT count(*) INTO want_teams FROM public."TeamMaster" t WHERE t."nCaseid" = pg_temp.c(1)
     AND EXISTS (SELECT 1 FROM public."TeamRelation" m WHERE m."nTeamid" = t."nTeamid" AND m."cStatus" = 'A');
  PERFORM pg_temp.eq11a('M01 people count', r."nUsers", want_users);
  PERFORM pg_temp.eq11a('M01 team count', r."nTeams", want_teams);
  PERFORM pg_temp.eq11a('M01 team list length', jsonb_array_length(r."jTeams"), want_teams);
  PERFORM pg_temp.eq11a('M01 team list holds team 91 with its colour',
    (SELECT e->>'cClr' FROM jsonb_array_elements(r."jTeams") e WHERE (e->>'nTeamid')::uuid = pg_temp.t91()), '#123456');
  PERFORM pg_temp.eq11a('M01 team list: a team without active member is not listed',
    (SELECT count(*) FROM jsonb_array_elements(r."jTeams") e WHERE NOT EXISTS (
       SELECT 1 FROM public."TeamRelation" m WHERE m."nTeamid" = (e->>'nTeamid')::uuid AND m."cStatus" = 'A'))::int, 0);
  PERFORM pg_temp.eq11a('M01 name and number', r."cCasename" || '|' || COALESCE(r."cCaseno", ''),
    (SELECT "cCasename" || '|' || COALESCE("cCaseno", '') FROM public."CaseMaster" WHERE "nCaseid" = pg_temp.c(1)));
  PERFORM pg_temp.eq11a('M01 View case denied', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(88)))::int, 0);
  PERFORM pg_temp.eq11a('M01 access ended', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(89)))::int, 0);
  PERFORM pg_temp.eq11a('M01 inactive Case Admin', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(91)))::int, 0);
  PERFORM pg_temp.eq11a('M01 inactive Case Admin row next to an active Default User', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(86)))::int, 0);
  PERFORM pg_temp.eq11a('M01 Default User', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(84)))::int, 0);
  PERFORM pg_temp.eq11a('M01 super admin who is no Case Admin', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(80)))::int, 0);
  PERFORM pg_temp.eq11a('M01 NULL', (SELECT count(*) FROM public.et_my_admin_cases(NULL))::int, 0);
  PERFORM pg_temp.eq11a('M01 Case Admin of c2', (SELECT array_agg(m."nCaseid") FROM public.et_my_admin_cases(pg_temp.u(42)) m), ARRAY[pg_temp.c(2)]);
  RAISE NOTICE 'PASS M01 My cases: active Case Admin + View case + not archived + access not ended; counts and teams: OK';
END $$;

-- R01 et_pm_my_admin.
DO $$
DECLARE r jsonb;
BEGIN
  r := pg_temp.one('et_pm_my_admin', '{}'::jsonb);
  PERFORM pg_temp.eq11a('R01 no id', r->>'value', 'Invalid request');
  r := pg_temp.one('et_pm_my_admin', jsonb_build_object('nMasterid', 'not-a-uuid'));
  PERFORM pg_temp.eq11a('R01 not a uuid', (r->>'msg')::int, -1);
  r := pg_temp.one('et_pm_my_admin', jsonb_build_object('nMasterid', pg_temp.u(87)));
  PERFORM pg_temp.eq11a('R01 case admin msg', (r->>'msg')::int, 1);
  PERFORM pg_temp.eq11a('R01 case admin bSuper', (r->>'bSuper')::boolean, false);
  PERFORM pg_temp.eq11a('R01 case admin cases', (SELECT array_agg((e->>'nCaseid')::uuid) FROM jsonb_array_elements(r->'jCases') e), ARRAY[pg_temp.c(1)]);
  PERFORM pg_temp.eq11a('R01 case row keys', (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(r->'jCases'->0) k),
    ARRAY['cCasename', 'cCaseno', 'dUpdateDt', 'jTeams', 'nCaseid', 'nTeams', 'nUsers']);
  r := pg_temp.one('et_pm_my_admin', jsonb_build_object('nMasterid', pg_temp.u(80)));
  PERFORM pg_temp.eq11a('R01 super admin', (r->>'bSuper')::boolean, true);
  r := pg_temp.one('et_pm_my_admin', jsonb_build_object('nMasterid', pg_temp.u(84)));
  PERFORM pg_temp.eq11a('R01 nobody: no cases', r->'jCases', '[]'::jsonb);
  RAISE NOTICE 'PASS R01 et_pm_my_admin: refusals, case admin, super admin, none: OK';
END $$;

-- R02 et_pm_my_catalogue.
DO $$
DECLARE r jsonb;
BEGIN
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(87)));
  PERFORM pg_temp.eq11a('R02 no case', r->>'value', 'Invalid request');
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(87), 'nCaseid', 'x'));
  PERFORM pg_temp.eq11a('R02 bad case', r->>'value', 'Invalid request');
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(82), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.eq11a('R02 not in case', r->>'value', 'Not in case');
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(91), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.eq11a('R02 inactive row only', r->>'value', 'Not in case');
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(87), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.eq11a('R02 case admin keys in order', (SELECT array_agg(e ORDER BY n) FROM jsonb_array_elements_text(r->'jOn') WITH ORDINALITY x(e, n)),
                        pg_temp.mine(pg_temp.c(1), pg_temp.u(87)));
  PERFORM pg_temp.eq11a('R02 case admin bCaseAdmin', (r->>'bCaseAdmin')::boolean, true);
  PERFORM pg_temp.eq11a('R02 case admin bSuper', (r->>'bSuper')::boolean, false);
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(84), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.eq11a('R02 Default User bCaseAdmin', (r->>'bCaseAdmin')::boolean, false);
  r := pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(80), 'nCaseid', pg_temp.c(2)));
  PERFORM pg_temp.eq11a('R02 super admin outside the case', jsonb_array_length(r->'jOn'), cardinality(pg_temp.allkeys()));
  PERFORM pg_temp.eq11a('R02 super admin bSuper', (r->>'bSuper')::boolean, true);
  RAISE NOTICE 'PASS R02 et_pm_my_catalogue: refusals, keys in order, bCaseAdmin, super admin: OK';
END $$;

-- A02 / M02 archived case (changes the fixture: c2 archived from here on).
UPDATE public."CaseMaster" SET "isArchived" = true WHERE "nCaseid" = pg_temp.c(2);
DO $$ BEGIN
  PERFORM pg_temp.eq11a('A02 archived case: case admin', public.et_my_case_allows(pg_temp.c(2), pg_temp.u(42), 'case.view_case'), false);
  PERFORM pg_temp.eq11a('A02 archived case: super admin', public.et_my_case_allows(pg_temp.c(2), pg_temp.u(80), 'case.view_case'), true);
  PERFORM pg_temp.eq11a('M02 archived case leaves My cases', (SELECT count(*) FROM public.et_my_admin_cases(pg_temp.u(42)))::int, 0);
  RAISE NOTICE 'PASS A02 / M02 an archived case: super admin only, out of My cases: OK';
END $$;

-- N01 no body writes; the reads changed no row.
DO $$
DECLARE before jsonb := pg_temp.state();
BEGIN
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid IN (
               to_regprocedure('public.et_my_case_catalogue(uuid, uuid)'), to_regprocedure('public.et_my_case_allows(uuid, uuid, text)'),
               to_regprocedure('public.et_my_admin_cases(uuid)'), to_regprocedure('public.et_pm_my_admin(json, refcursor)'),
               to_regprocedure('public.et_pm_my_catalogue(json, refcursor)'))
               AND p.prosrc ~* '\m(insert|update|delete|truncate|drop|alter|create)\M') THEN
    RAISE EXCEPTION 'FAIL N01 a body of this script holds a writing statement';
  END IF;
  PERFORM pg_temp.mine(pg_temp.c(1), pg_temp.u(87));
  PERFORM public.et_my_case_allows(pg_temp.c(1), pg_temp.u(87), 'case.edit_case_details');
  PERFORM count(*) FROM public.et_my_admin_cases(pg_temp.u(87));
  PERFORM pg_temp.one('et_pm_my_admin', jsonb_build_object('nMasterid', pg_temp.u(87)));
  PERFORM pg_temp.one('et_pm_my_catalogue', jsonb_build_object('nMasterid', pg_temp.u(87), 'nCaseid', pg_temp.c(1)));
  PERFORM pg_temp.eq11a('N01 rows after the reads', pg_temp.diff(before, pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS N01 no body of this script writes; the reads changed nothing: OK';
END $$;

-- D1 the rollback.
CREATE TEMP TABLE t11a_src AS SELECT pg_temp.src('public.et_my_case_allows(uuid, uuid, text)') AS src;
CALL pg_temp.mark('11a D1 hand', 'public.et_my_case_allows(uuid, uuid, text)');
\echo 'D1: loading the down script while a function was changed by hand. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-11a_my_admin_scope.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
CALL pg_temp.same('11a D1 hand', 'the down script while a function was changed by hand: refused, nothing changed');
DO $$ BEGIN
  -- Put the test's own hand change back.
  PERFORM pg_temp.set_body('public.et_my_case_allows(uuid, uuid, text)', (SELECT src FROM t11a_src));
  PERFORM pg_temp.eq11a('D1 hand change undone', pg_temp.chk11a(), 'applied');
END $$;
CREATE TEMP TABLE t11a_d1 AS SELECT pg_temp.state() AS st;
\ir 2026-12-11a_my_admin_scope.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('D1 what the down script changed', pg_temp.diff((SELECT st FROM t11a_d1), pg_temp.state()),
    'bodies:et_my_admin_cases(uuid), bodies:et_my_case_allows(uuid,uuid,text), bodies:et_my_case_catalogue(uuid,uuid), bodies:et_pm_my_admin(json,refcursor), bodies:et_pm_my_catalogue(json,refcursor)');
  PERFORM pg_temp.eq11a('D1 check query after the rollback', pg_temp.chk11a(), 'ready');
  RAISE NOTICE 'PASS D1 the rollback: exactly the five functions go, nothing else changed: OK';
END $$;
CREATE TEMP TABLE t11a_d1b AS SELECT pg_temp.state() AS st;
\ir 2026-12-11a_my_admin_scope.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('D1 second rollback', pg_temp.diff((SELECT st FROM t11a_d1b), pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS D1 a second rollback changes nothing: OK';
END $$;

-- D2 the up script again.
\ir 2026-12-11a_my_admin_scope.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq11a('D2 check query', pg_temp.chk11a(), 'applied');
  PERFORM pg_temp.eq11a('D2 same state as before the rollback', pg_temp.diff((SELECT st FROM t11a_d1), pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS D2 the up script again: applied: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-11a_my_admin_scope (PRE G0 G1 G2 U00 U01 C01 C02 C03 C04 C05 C06 A01 M01 R01 R02 A02 N01 D1 D2): OK'
