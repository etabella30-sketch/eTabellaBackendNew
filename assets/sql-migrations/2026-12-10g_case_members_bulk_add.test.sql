-- 2026-12-10g_case_members_bulk_add.test.sql
--
-- Scratch-database test of 2026-12-10g_case_members_bulk_add.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). This file loads 2026-12-10f_person_team_catalogue_changes.test.sql first: the fixture is built,
--     every migration of the roles chain up to 2026-12-10f is loaded in release order and their checks run.
--   * Fixture additions (before PRE):
--       - the two objects of the case access limit chain (2026-12-05 .. 2026-12-06g) this script reads and production
--         has: the column "TeamRelation"."dAccessEnd" and et_case_access_ended(uuid, uuid) with its 2026-12-06g body,
--         verbatim. The roles chain fixture does not load that chain (it needs the realtime chain first).
--       - teams of c1: Bench (default role Case Admin), Twin and " twin " (two teams of one name), Delta (default role
--         Presenter; its active team changes: permission 8 allowed, permission 5 denied); team Experts of c2;
--         a custom role " BOSS" of c1, so "boss" names two roles of c1 (Boss is the other);
--       - people u50 .. u68 (see the INSERT below): non-members, an inactive account, a super admin, a member M1 with an
--         access end and an individual change, a Case Admin CA of c1, a Case Admin CA2 of c2, a Case Admin CAX of c1
--         whose access has ended, and non-members with left-over individual changes or permission rows in c1.
--   * Then this file tests:
--       PRE  nothing of this script exists; the header's check says 'ready';
--       G0   the up script in another database: refused, nothing changed;
--       G1   the up script while the log table exists without the functions: refused, nothing changed;
--       G2   the up script while one of its functions has another body: refused, nothing changed;
--       U00  the up script: exactly the log table (empty) and the two functions are new, nothing else differs; 'applied';
--       U01  a second run changes nothing;
--       A01  refusals of both functions (Invalid request, Not allowed): nothing written;
--       D01  a dry run: statuses, resolved names, NOTHING written;
--       Q01  jRows sent as JSON text (as coreapi's DbService sends every j... key): the same answer as the list;
--       S01  every row status, in the documented check order;
--       R01  a real import: added rows get the role and the permission rows Add user would give them (checked against
--            et_admin_case_teamsetup in a rolled-back sub-transaction); the access end is stored exactly; every other
--            row of every table is unchanged; one log row;
--       C01  D1: a Case Admin cannot give the Case Admin role (typed or through a team default); a super admin can;
--       P01  replay: the same request id gives the stored rows with bReplay true and writes nothing; another case or
--            caller with that id is refused;
--       E01  et_case_members_export: one row per active membership, the documented columns only, ordered;
--       N01  no body of this script deletes or updates anything;
--       X01  the rollback: refused when a function was changed by hand; then the two functions go, the log table and its
--            rows stay, nothing else changed, the check says 'ready' again; a second run changes nothing;
--       X02  the up script again: 'applied', the log rows kept.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: throw the scratch database away.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -f 2026-12-10g_case_members_bulk_add.test.sql

\set ON_ERROR_STOP on
\ir 2026-12-10f_person_team_catalogue_changes.test.sql
\echo '---- 2026-12-10g_case_members_bulk_add: the fixture is ready (2026-12-10f test passed) ----'

-- Fixture additions: the access limit objects of production this script reads (2026-12-05 column, 2026-12-06g body).
ALTER TABLE public."TeamRelation" ADD COLUMN "dAccessEnd" timestamptz;
CREATE OR REPLACE FUNCTION public.et_case_access_ended(p_userid uuid, p_caseid uuid) RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid AND t."cStatus" = 'A'),
                  (SELECT bool_and(t."dAccessEnd" IS NOT NULL AND t."dAccessEnd" <= now())
                     FROM public."TeamRelation" t
                    WHERE t."nUserid" = p_userid AND t."nCaseid" = p_caseid), false)
     AND NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_userid AND u."isAdmin" IS TRUE)
$fn$;

-- Fixture additions: teams, a role, people.
CREATE FUNCTION pg_temp.tm10g(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('30000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.pres() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'dd234aaf-82bb-475c-a5e4-777f6a347039'::uuid $$;
CREATE FUNCTION pg_temp.wit() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT 'b1316999-8cc8-44e1-973c-04febcdc782b'::uuid $$;
-- gamma(): team Gamma of c1 (made by an earlier test with a random id); para(): its default role (Paralegal 10b).
CREATE FUNCTION pg_temp.gamma() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT t."nTeamid" FROM public."TeamMaster" t WHERE t."nCaseid" = pg_temp.c(1) AND t."cTeamname" = 'Gamma' $$;
CREATE FUNCTION pg_temp.para() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT r."nRoleid" FROM public."RoleMaster" r WHERE r."cRole" = 'Paralegal 10b' $$;
CREATE FUNCTION pg_temp.req(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('40000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname", "cFlag", "nDefaultRoleid") VALUES
  (pg_temp.tm10g(31), pg_temp.c(1), 'Bench', NULL, pg_temp.ca()),
  (pg_temp.tm10g(32), pg_temp.c(1), 'Twin', NULL, NULL),
  (pg_temp.tm10g(33), pg_temp.c(1), ' twin ', NULL, NULL),
  (pg_temp.tm10g(34), pg_temp.c(2), 'Experts', NULL, NULL),
  (pg_temp.tm10g(35), pg_temp.c(1), 'Delta', NULL, pg_temp.pres());
INSERT INTO public."TeamPermissionOverride" ("nCaseid", "nTeamid", "nPMid", "bAllow", "bActive") VALUES
  (pg_temp.c(1), pg_temp.tm10g(35), 8, true, true),
  (pg_temp.c(1), pg_temp.tm10g(35), 5, false, true);
INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES ('50000000-0000-4000-8000-000000000001', ' BOSS', 'A', NULL);
INSERT INTO public."CaseRole" ("nRoleid", "nCaseid", "nBaseRoleid", "nCreateid", "dCreateDt") VALUES
  ('50000000-0000-4000-8000-000000000001', pg_temp.c(1), pg_temp.du(), pg_temp.u(0), now());
INSERT INTO public."UserMaster" ("nUserid", "cFname", "cLname", "cEmail", "isAdmin", "cStatus") VALUES
  (pg_temp.u(50), 'Nora', 'One', 'n1@example.test', false, 'A'),
  (pg_temp.u(51), 'Ned', 'Two', 'n2@example.test', false, 'A'),
  (pg_temp.u(52), 'Nia', 'Three', 'n3@example.test', false, 'A'),
  (pg_temp.u(53), 'Nat', 'Four', 'n4@example.test', false, 'A'),
  (pg_temp.u(54), 'Xan', 'Gone', 'x@example.test', false, 'I'),
  (pg_temp.u(55), 'Sue', 'Super', 's@example.test', true, 'A'),
  (pg_temp.u(56), 'Nell', 'Five', 'n5@example.test', false, 'A'),
  (pg_temp.u(57), 'Nick', 'Six', 'n6@example.test', false, 'A'),
  (pg_temp.u(58), 'Nan', 'Seven', 'n7@example.test', false, 'A'),
  (pg_temp.u(59), 'Noel', 'Eight', 'n8@example.test', false, 'A'),
  (pg_temp.u(60), 'Nina', 'Nine', 'n9@example.test', false, 'A'),
  (pg_temp.u(61), 'Neil', 'Ten', 'n10@example.test', false, 'A'),
  (pg_temp.u(62), 'Mia', 'Member', 'm1@example.test', false, 'A'),
  (pg_temp.u(63), 'Cal', 'Admin', 'ca@example.test', false, 'A'),
  (pg_temp.u(64), 'Cy', 'Other', 'ca2@example.test', false, 'A'),
  (pg_temp.u(65), 'Cass', 'Ended', 'cax@example.test', false, 'A'),
  (pg_temp.u(66), 'Nils', 'Eleven', 'n11@example.test', false, 'A'),
  (pg_temp.u(67), 'Noor', 'Twelve', 'n12@example.test', false, 'A'),
  (pg_temp.u(68), 'Nash', 'Thirteen', 'n13@example.test', false, 'A');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus", "dModifyDt", "dAccessEnd") VALUES
  (pg_temp.c(1), pg_temp.t1(), pg_temp.u(62), pg_temp.du(), 'A', '2026-12-10', '2027-06-01T00:00:00Z'),
  (pg_temp.c(1), pg_temp.t1(), pg_temp.u(63), pg_temp.ca(), 'A', '2026-12-10', NULL),
  (pg_temp.c(2), pg_temp.t21(), pg_temp.u(64), pg_temp.ca(), 'A', '2026-12-10', NULL),
  (pg_temp.c(1), pg_temp.t1(), pg_temp.u(65), pg_temp.ca(), 'A', '2026-12-10', '2026-01-01T00:00:00Z');
INSERT INTO public."UserPermission" ("nPMid", "nCaseid", "nUserid", "dCreateDt") VALUES
  (5, pg_temp.c(1), pg_temp.u(62), now()), (8, pg_temp.c(1), pg_temp.u(62), now()),
  (8, pg_temp.c(1), pg_temp.u(66), now());
INSERT INTO public."UserPermissionOverride" ("nCaseid", "nUserid", "nPMid", "bAllow", "bActive") VALUES
  (pg_temp.c(1), pg_temp.u(62), 15, true, true),
  (pg_temp.c(1), pg_temp.u(53), 8, true, true);
INSERT INTO public."UserCatalogueOverride" ("nCaseid", "nUserid", "cKey", "bAllow", "bActive") VALUES
  (pg_temp.c(1), pg_temp.u(56), 'case.view_case', false, true);

-- Helpers.
-- r10g(n, e[, t, r, a, x]): one import row.
CREATE FUNCTION pg_temp.r10g(n int, e text, t text DEFAULT 'Claimant', r text DEFAULT NULL, a text DEFAULT NULL, x text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$ SELECT jsonb_build_object('n', n, 'e', e, 't', t, 'r', r, 'a', a, 'x', x) $$;
-- body10g(caller, dry, req, rows[, case]): the request body coreapi sends (bSuper as the caller's account says).
CREATE FUNCTION pg_temp.body10g(caller int, dry boolean, rq uuid, rows jsonb, p_case uuid DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nCaseid', COALESCE(p_case, pg_temp.c(1)), 'nMasterid', pg_temp.u(caller),
                            'bSuper', COALESCE((SELECT m."isAdmin" FROM public."UserMaster" m WHERE m."nUserid" = pg_temp.u(caller)), false),
                            'bDryRun', dry, 'cRequestId', rq, 'cFile', 'people.xlsx', 'jRows', rows) $$;
-- imp10g(...): et_case_members_bulk_add, every row.
CREATE FUNCTION pg_temp.imp10g(caller int, dry boolean, rq uuid, rows jsonb, p_case uuid DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.call('et_case_members_bulk_add', pg_temp.body10g(caller, dry, rq, rows, p_case)) $$;
-- sts10g(rows): the cStatus of each row, in order.
CREATE FUNCTION pg_temp.sts10g(res jsonb) RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(array_agg(e->>'cStatus' ORDER BY o), '{}') FROM jsonb_array_elements(res) WITH ORDINALITY x(e, o) $$;
-- eq10g(label, got, want): fail unless equal.
CREATE FUNCTION pg_temp.eq10g(p_label text, got anyelement, want anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL % got % expected %', p_label, got, want; END IF;
END $$;
-- den10g(u): the modules denied to person u in c1, ascending (with duplicates, so a duplicate shows).
CREATE FUNCTION pg_temp.den10g(p_u uuid) RETURNS int[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(p."nPMid" ORDER BY p."nPMid"), '{}') FROM public."UserPermission" p WHERE p."nCaseid" = pg_temp.c(1) AND p."nUserid" = p_u $$;
-- tr10g(u): person u's rows of "TeamRelation" in c1 as 'team|role|status|access end'.
CREATE FUNCTION pg_temp.tr10g(p_u uuid) RETURNS text[] LANGUAGE sql AS $$
  SELECT COALESCE(array_agg(concat_ws('|', t."nTeamid", t."nRoleid", t."cStatus", t."dAccessEnd") ORDER BY t."nTeamid"), '{}')
    FROM public."TeamRelation" t WHERE t."nCaseid" = pg_temp.c(1) AND t."nUserid" = p_u $$;
-- addref10g(u, team): what Add user (et_admin_case_teamsetup by the super admin u0) gives person u on that team of c1:
-- { role, den }. Run in a sub-transaction that is always rolled back: nothing it writes stays.
CREATE FUNCTION pg_temp.addref10g(p_u uuid, p_team uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE res jsonb; users jsonb;
BEGIN
  BEGIN
    users := COALESCE((SELECT jsonb_agg(jsonb_build_object('u', m.u, 't', m.t))
                         FROM (SELECT tr."nUserid" AS u, (array_agg(tr."nTeamid" ORDER BY tr."nTeamid"))[1] AS t
                                 FROM public."TeamRelation" tr WHERE tr."nCaseid" = pg_temp.c(1) GROUP BY tr."nUserid") m), '[]')
             || jsonb_build_array(jsonb_build_object('u', p_u, 't', p_team));
    PERFORM pg_temp.ok('addref10g teamsetup', pg_temp.one('et_admin_case_teamsetup',
              jsonb_build_object('nMasterid', pg_temp.u(0), 'nCaseid', pg_temp.c(1), 'jUsers', users)), NULL);
    res := jsonb_build_object('role', (SELECT t."nRoleid" FROM public."TeamRelation" t WHERE t."nCaseid" = pg_temp.c(1) AND t."nUserid" = p_u),
                              'den', to_jsonb(pg_temp.den10g(p_u)));
    RAISE EXCEPTION USING ERRCODE = 'P0T10', MESSAGE = 'roll back';
  EXCEPTION WHEN SQLSTATE 'P0T10' THEN NULL;
  END;
  RETURN res;
END $$;
-- rest10g(users): every row of every table, except "CaseMemberImportLog" and the rows of "TeamRelation" and
-- "UserPermission" that belong to the given people in c1. Equal before and after an import = nothing else was touched.
CREATE FUNCTION pg_temp.rest10g(p_users uuid[]) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE s jsonb := pg_temp.snap() - 'CaseMemberImportLog' - 'TeamRelation' - 'UserPermission'; h text;
BEGIN
  SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) INTO h FROM public."TeamRelation" x
   WHERE NOT (x."nCaseid" = pg_temp.c(1) AND x."nUserid" = ANY (p_users));
  s := s || jsonb_build_object('TeamRelation', h);
  SELECT md5(COALESCE(string_agg(x::text, '|' ORDER BY x::text), '')) INTO h FROM public."UserPermission" x
   WHERE NOT (x."nCaseid" = pg_temp.c(1) AND x."nUserid" = ANY (p_users));
  RETURN s || jsonb_build_object('UserPermission', h);
END $$;
-- nlog10g(): rows of the log table (NULL when it does not exist).
CREATE FUNCTION pg_temp.nlog10g() RETURNS int LANGUAGE plpgsql AS $$
DECLARE n int;
BEGIN
  IF to_regclass('public."CaseMemberImportLog"') IS NULL THEN RETURN NULL; END IF;
  EXECUTE 'SELECT count(*) FROM public."CaseMemberImportLog"' INTO n;
  RETURN n;
END $$;
-- own10g(): the log table exists with exactly this script's columns (the table a rollback leaves behind).
CREATE FUNCTION pg_temp.own10g() RETURNS boolean LANGUAGE sql AS $$
  SELECT COALESCE((SELECT string_agg(column_name || ' ' || data_type || CASE WHEN is_nullable = 'NO' THEN ' NN' ELSE '' END, ', ' ORDER BY ordinal_position)
                     FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'CaseMemberImportLog')
                  = 'nLogid uuid NN, nCaseid uuid NN, nMasterid uuid NN, cRequestId uuid NN, cFile text, nRows integer NN, nAdded integer NN, jRows jsonb NN, dCreateDt timestamp with time zone NN', false) $$;
-- chk10g(): the header's read-only check ('ready' = first run, or again after the rollback, which keeps the log table).
CREATE FUNCTION pg_temp.chk10g() RETURNS text LANGUAGE sql AS $$
  SELECT CASE WHEN count(p.oid) = 0 AND (to_regclass('public."CaseMemberImportLog"') IS NULL OR pg_temp.own10g()) THEN 'ready'
              WHEN count(p.oid) = 2 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) AND pg_temp.own10g() THEN 'applied'
              ELSE 'refuse' END
    FROM (VALUES ('public.et_case_members_bulk_add(json, refcursor)', '9e3da31801768ff5718c0e5eea07dd20'),
                 ('public.et_case_members_export(json, refcursor)',   'c522ce40181a41ea126893a58b7e5980')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig) $$;

-- PRE
DO $$ BEGIN
  PERFORM pg_temp.eq10g('PRE check query', pg_temp.chk10g(), 'ready');
  PERFORM pg_temp.eq10g('PRE setup: "boss" names two roles valid in c1',
    (SELECT count(*)::int FROM public."RoleMaster" r WHERE lower(btrim(r."cRole")) = 'boss' AND public.et_role_valid_for_case(r."nRoleid", pg_temp.c(1))), 2);
  PERFORM pg_temp.eq10g('PRE setup: CAX has ended', public.et_case_access_ended(pg_temp.u(65), pg_temp.c(1)), true);
  PERFORM pg_temp.eq10g('PRE setup: CA has not ended', public.et_case_access_ended(pg_temp.u(63), pg_temp.c(1)), false);
  PERFORM pg_temp.eq10g('PRE setup: Gamma has the default role Paralegal 10b',
    (SELECT t."nDefaultRoleid" FROM public."TeamMaster" t WHERE t."nTeamid" = pg_temp.gamma()), pg_temp.para());
  PERFORM pg_temp.eq10g('PRE setup: Presenter and Witness ids',
    ARRAY[(SELECT r."cRole" FROM public."RoleMaster" r WHERE r."nRoleid" = pg_temp.pres())::text,
          (SELECT r."cRole" FROM public."RoleMaster" r WHERE r."nRoleid" = pg_temp.wit())::text], ARRAY['Presenter', 'Witness']);
  RAISE NOTICE 'PASS PRE nothing of 2026-12-10g exists; the check says ready: OK';
END $$;

-- G0 another database.
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
CALL pg_temp.mark('10g G0');
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10g_case_members_bulk_add.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('10g G0', 'the up script in another database: refused, nothing changed');

-- G1 the log table exists without the functions (someone else's table or a half-done run).
CREATE TABLE public."CaseMemberImportLog" (x int);
CALL pg_temp.mark('10g G1');
\echo 'G1: loading the up script while a table "CaseMemberImportLog" exists without its functions. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10g_case_members_bulk_add.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same('10g G1', 'the up script while the log table exists without its functions: refused, nothing changed');
DROP TABLE public."CaseMemberImportLog";

-- G2 one of the functions exists with another body.
CREATE FUNCTION public.et_case_members_export(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql AS $f$
BEGIN OPEN ref FOR SELECT 1 AS msg; RETURN ref; END $f$;
CALL pg_temp.mark('10g G2');
\echo 'G2: loading the up script while et_case_members_export exists with another body. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10g_case_members_bulk_add.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('10g G2', 'the up script while one of its functions has another body: refused, nothing changed');
DROP FUNCTION public.et_case_members_export(json, refcursor);

-- U00 the up script.
CREATE TEMP TABLE t10g_pre AS SELECT pg_temp.state() AS st;
\ir 2026-12-10g_case_members_bulk_add.up.sql
DO $$
DECLARE d text := pg_temp.diff((SELECT st FROM t10g_pre), pg_temp.state());
BEGIN
  PERFORM pg_temp.eq10g('U00 what the up script changed', d,
    'bodies:et_case_members_bulk_add(json,refcursor), bodies:et_case_members_export(json,refcursor), rows:CaseMemberImportLog');
  PERFORM pg_temp.eq10g('U00 log table empty', pg_temp.nlog10g(), 0);
  PERFORM pg_temp.eq10g('U00 log table columns', pg_temp.own10g(), true);
  PERFORM pg_temp.eq10g('U00 unique request id index', (SELECT indexdef LIKE 'CREATE UNIQUE INDEX case_member_import_request_uq %("cRequestId")'
    FROM pg_indexes WHERE schemaname = 'public' AND indexname = 'case_member_import_request_uq'), true);
  PERFORM pg_temp.eq10g('U00 check query', pg_temp.chk10g(), 'applied');
  RAISE NOTICE 'PASS U00 the up script: the log table (empty) and the two functions are new, nothing else differs; applied: OK';
END $$;
CREATE TEMP TABLE t10g_u00 AS SELECT pg_temp.state() AS st;

-- U01 a second run.
\ir 2026-12-10g_case_members_bulk_add.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq10g('U01 second run', pg_temp.diff((SELECT st FROM t10g_u00), pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS U01 a second run changes nothing: OK';
END $$;

-- A01 refusals: one row { msg -1, value } and nothing written anywhere.
DO $$
DECLARE ok_rows jsonb := jsonb_build_array(pg_temp.r10g(2, 'n1@example.test'));
        big jsonb := (SELECT jsonb_agg(pg_temp.r10g(i, 'n1@example.test')) FROM generate_series(2, 502) i);
BEGIN
  PERFORM pg_temp.no('A01 no request id', 'et_case_members_bulk_add', pg_temp.body10g(0, false, NULL, ok_rows), 'Invalid request');
  PERFORM pg_temp.no('A01 no case', 'et_case_members_bulk_add', pg_temp.body10g(0, false, pg_temp.req(1), ok_rows) - 'nCaseid', 'Invalid request');
  PERFORM pg_temp.no('A01 rows not a list', 'et_case_members_bulk_add', pg_temp.body10g(0, false, pg_temp.req(1), '{"n":2}'), 'Invalid request');
  PERFORM pg_temp.no('A01 no rows', 'et_case_members_bulk_add', pg_temp.body10g(0, false, pg_temp.req(1), '[]'), 'Invalid request');
  PERFORM pg_temp.no('A01 501 rows', 'et_case_members_bulk_add', pg_temp.body10g(0, false, pg_temp.req(1), big), 'Invalid request');
  PERFORM pg_temp.no('A01 Case Admin of another case', 'et_case_members_bulk_add', pg_temp.body10g(64, false, pg_temp.req(1), ok_rows), 'Not allowed');
  PERFORM pg_temp.no('A01 Case Admin of another case, bSuper claimed', 'et_case_members_bulk_add',
    pg_temp.body10g(64, false, pg_temp.req(1), ok_rows) || '{"bSuper": true}', 'Not allowed');
  PERFORM pg_temp.no('A01 Case Admin whose access ended', 'et_case_members_bulk_add', pg_temp.body10g(65, false, pg_temp.req(1), ok_rows), 'Not allowed');
  PERFORM pg_temp.no('A01 a member who is not Case Admin', 'et_case_members_bulk_add', pg_temp.body10g(62, false, pg_temp.req(1), ok_rows), 'Not allowed');
  PERFORM pg_temp.no('A01 an unknown caller', 'et_case_members_bulk_add', pg_temp.body10g(99, false, pg_temp.req(1), ok_rows), 'Not allowed');
  PERFORM pg_temp.no('A01 dry run, Case Admin of another case', 'et_case_members_bulk_add', pg_temp.body10g(64, true, pg_temp.req(1), ok_rows), 'Not allowed');
  PERFORM pg_temp.no('A01 export, no case', 'et_case_members_export', jsonb_build_object('nMasterid', pg_temp.u(0)), 'Invalid request');
  PERFORM pg_temp.no('A01 export, Case Admin of another case', 'et_case_members_export',
    jsonb_build_object('nCaseid', pg_temp.c(1), 'nMasterid', pg_temp.u(64), 'bSuper', true), 'Not allowed');
  PERFORM pg_temp.no('A01 export, Case Admin whose access ended', 'et_case_members_export',
    jsonb_build_object('nCaseid', pg_temp.c(1), 'nMasterid', pg_temp.u(65), 'bSuper', false), 'Not allowed');
  PERFORM pg_temp.no('A01 export, a member', 'et_case_members_export',
    jsonb_build_object('nCaseid', pg_temp.c(1), 'nMasterid', pg_temp.u(62), 'bSuper', false), 'Not allowed');
  RAISE NOTICE 'PASS A01 refusals of both functions (Invalid request, Not allowed): nothing written: OK';
END $$;

-- D01 a dry run writes nothing.
DO $$
DECLARE before jsonb := pg_temp.state(); res jsonb;
BEGIN
  res := pg_temp.imp10g(0, true, pg_temp.req(1), jsonb_build_array(
           pg_temp.r10g(2, '  N1@Example.TEST ', 'claimant '),
           pg_temp.r10g(3, 'n2@example.test', 'Witnesses'),
           pg_temp.r10g(4, 'n3@example.test', 'DELTA', NULL, '2027-01-01T00:00:00Z'),
           pg_temp.r10g(5, 'n8@example.test', 'Gamma', ' presenter ')));
  PERFORM pg_temp.eq10g('D01 nothing written', pg_temp.diff(before, pg_temp.state()), NULL::text);
  PERFORM pg_temp.eq10g('D01 statuses', pg_temp.sts10g(res), ARRAY['ready', 'ready', 'ready', 'ready']);
  PERFORM pg_temp.eq10g('D01 row 1', (res->0) - 'nUserid', jsonb_build_object('msg', 1, 'n', 2, 'e', 'N1@Example.TEST', 'cName', 'Nora One',
    'cTeam', 'Claimant', 'cRole', 'Default User', 'cStatus', 'ready', 'bReplay', false));
  PERFORM pg_temp.eq10g('D01 row 1 person', (res->0->>'nUserid')::uuid, pg_temp.u(50));
  PERFORM pg_temp.eq10g('D01 row 2 witness team, blank role', res->1->>'cRole', 'Witness');
  PERFORM pg_temp.eq10g('D01 row 3 team default role', res->2->>'cRole', 'Presenter');
  PERFORM pg_temp.eq10g('D01 row 3 team name as stored', res->2->>'cTeam', 'Delta');
  PERFORM pg_temp.eq10g('D01 row 4 typed role as stored', res->3->>'cRole', 'Presenter');
  RAISE NOTICE 'PASS D01 a dry run: statuses and resolved names, NOTHING written: OK';
END $$;

-- Q01 jRows as JSON text: coreapi's DbService sends every j... key as JSON text (QueryBuilderService.setNullValues).
DO $$
DECLARE before jsonb := pg_temp.state(); rows jsonb; as_list jsonb; as_text jsonb;
BEGIN
  rows := jsonb_build_array(pg_temp.r10g(2, '  N1@Example.TEST ', 'claimant '), pg_temp.r10g(3, 'nobody@example.test'));
  as_list := pg_temp.imp10g(0, true, pg_temp.req(1), rows);
  as_text := pg_temp.call('et_case_members_bulk_add',
               jsonb_set(pg_temp.body10g(0, true, pg_temp.req(1), rows), '{jRows}', to_jsonb(rows::text)));
  PERFORM pg_temp.eq10g('Q01 text = list', as_text, as_list);
  PERFORM pg_temp.eq10g('Q01 statuses', pg_temp.sts10g(as_text), ARRAY['ready', 'account_not_found']);
  PERFORM pg_temp.no('Q01 text that is not JSON', 'et_case_members_bulk_add',
    jsonb_set(pg_temp.body10g(0, true, pg_temp.req(1), rows), '{jRows}', to_jsonb('not json'::text)), 'Invalid request');
  PERFORM pg_temp.no('Q01 text of an object', 'et_case_members_bulk_add',
    jsonb_set(pg_temp.body10g(0, true, pg_temp.req(1), rows), '{jRows}', to_jsonb('{"n":2}'::text)), 'Invalid request');
  PERFORM pg_temp.no('Q01 text of an empty list', 'et_case_members_bulk_add',
    jsonb_set(pg_temp.body10g(0, true, pg_temp.req(1), rows), '{jRows}', to_jsonb('[]'::text)), 'Invalid request');
  PERFORM pg_temp.eq10g('Q01 nothing written', pg_temp.diff(before, pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS Q01 jRows as JSON text (as DbService sends it): the same answer as the list: OK';
END $$;

-- S01 every status, in the check order (dry run by the super admin).
DO $$
DECLARE res jsonb;
BEGIN
  res := pg_temp.imp10g(0, true, pg_temp.req(2), jsonb_build_array(
    pg_temp.r10g(2, 'bad@'),                                              -- invalid_email
    pg_temp.r10g(3, ''),                                                  -- invalid_email (blank)
    pg_temp.r10g(4, 'n1@example.test'),                                   -- ready
    pg_temp.r10g(5, ' N1@EXAMPLE.test', 'Nowhere', 'No Such Role'),       -- duplicate_row (before any other check)
    pg_temp.r10g(6, 'nobody@example.test'),                               -- account_not_found
    pg_temp.r10g(7, 'dee@example.test'),                                  -- account_ambiguous
    pg_temp.r10g(8, 'x@example.test'),                                    -- account_inactive
    pg_temp.r10g(9, 'm1@example.test', 'Nowhere', 'No Such Role'),        -- already_member (whatever team and role say)
    pg_temp.r10g(10, 'n2@example.test', 'Experts'),                       -- team_not_found (a team of c2 only)
    pg_temp.r10g(11, 'n3@example.test', 'twin'),                          -- team_ambiguous
    pg_temp.r10g(12, 'n6@example.test', 'Claimant', 'No Such Role'),      -- role_not_found
    pg_temp.r10g(13, 'n7@example.test', 'Claimant', 'Clerk 10'),          -- role_not_found (a custom role of c2)
    pg_temp.r10g(14, 'n8@example.test', 'Claimant', 'boss'),              -- role_ambiguous
    pg_temp.r10g(15, 's@example.test', 'Claimant', NULL, '2027-01-01T00:00:00Z'), -- limit_not_allowed
    pg_temp.r10g(16, 'n9@example.test', 'Claimant', NULL, NULL, 'invalid_date'), -- invalid_date (coreapi could not read it)
    pg_temp.r10g(17, 'n10@example.test', 'Claimant', NULL, '2020-01-01T00:00:00Z'), -- invalid_date (the day has passed)
    pg_temp.r10g(18, 'n4@example.test'),                                  -- old_changes (a permission change)
    pg_temp.r10g(19, 'n5@example.test'),                                  -- old_changes (a newer permission change)
    pg_temp.r10g(20, 'n11@example.test'),                                 -- old_changes (left-over permission rows)
    pg_temp.r10g(21, 'n12@example.test', ''),                             -- team_not_found (blank team)
    pg_temp.r10g(22, 's@example.test', 'Claimant', NULL, NULL, 'invalid_date'))); -- duplicate_row
  PERFORM pg_temp.eq10g('S01 statuses', pg_temp.sts10g(res), ARRAY['invalid_email', 'invalid_email', 'ready', 'duplicate_row',
    'account_not_found', 'account_ambiguous', 'account_inactive', 'already_member', 'team_not_found', 'team_ambiguous',
    'role_not_found', 'role_not_found', 'role_ambiguous', 'limit_not_allowed', 'invalid_date', 'invalid_date', 'old_changes',
    'old_changes', 'old_changes', 'team_not_found', 'duplicate_row']);
  PERFORM pg_temp.eq10g('S01 sheet row numbers echoed in order',
    (SELECT array_agg((e->>'n')::int ORDER BY o) FROM jsonb_array_elements(res) WITH ORDINALITY x(e, o)), ARRAY(SELECT generate_series(2, 22)));
  PERFORM pg_temp.eq10g('S01 no person for an unknown email', res->4->'nUserid', 'null'::jsonb);
  PERFORM pg_temp.eq10g('S01 no person for an ambiguous email', res->5->'nUserid', 'null'::jsonb);
  PERFORM pg_temp.eq10g('S01 typed team kept when not found', res->8->>'cTeam', 'Experts');
  RAISE NOTICE 'PASS S01 every row status, in the documented check order: OK';
END $$;

-- R01 a real import by the super admin.
CREATE TEMP TABLE t10g_ref AS SELECT
  pg_temp.addref10g(pg_temp.u(50), pg_temp.t1()) AS n1,
  pg_temp.addref10g(pg_temp.u(51), pg_temp.t3()) AS n2,
  pg_temp.addref10g(pg_temp.u(52), pg_temp.tm10g(35)) AS n3,
  pg_temp.addref10g(pg_temp.u(60), pg_temp.gamma()) AS n9_gamma;
CREATE TEMP TABLE t10g_r01 AS SELECT pg_temp.rest10g(ARRAY[pg_temp.u(50), pg_temp.u(51), pg_temp.u(52), pg_temp.u(59), pg_temp.u(60)]) AS rest,
  pg_temp.tr10g(pg_temp.u(62)) AS m1_tr, pg_temp.den10g(pg_temp.u(62)) AS m1_den, NULL::jsonb AS res;
UPDATE t10g_r01 SET res = pg_temp.imp10g(0, false, pg_temp.req(3), jsonb_build_array(
    pg_temp.r10g(2, 'n1@example.test', 'claimant '),
    pg_temp.r10g(3, 'n2@example.test', 'Witnesses'),
    pg_temp.r10g(4, 'n3@example.test', 'delta', NULL, '2027-01-01T00:00:00Z'),
    pg_temp.r10g(5, 'n8@example.test', 'Alpha', 'Presenter'),
    pg_temp.r10g(6, 'n9@example.test', 'Gamma'),
    pg_temp.r10g(7, 'm1@example.test', 'Witnesses', 'Presenter'),
    pg_temp.r10g(8, 'n4@example.test'),
    pg_temp.r10g(9, 'nobody@example.test')));
DO $$
DECLARE t record; f record; lg record;
BEGIN
  SELECT * INTO t FROM t10g_r01;
  SELECT * INTO f FROM t10g_ref;
  PERFORM pg_temp.eq10g('R01 statuses', pg_temp.sts10g(t.res),
    ARRAY['added', 'added', 'added', 'added', 'added', 'already_member', 'old_changes', 'account_not_found']);
  PERFORM pg_temp.eq10g('R01 bReplay false', (SELECT bool_or((e->>'bReplay')::boolean) FROM jsonb_array_elements(t.res) e), false);
  -- Role and permission rows: exactly what Add user gives.
  PERFORM pg_temp.eq10g('R01 N1 role as Add user', (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(50)), (f.n1->>'role')::uuid);
  PERFORM pg_temp.eq10g('R01 N1 is Default User', (f.n1->>'role')::uuid, pg_temp.du());
  PERFORM pg_temp.eq10g('R01 N1 permission rows as Add user', to_jsonb(pg_temp.den10g(pg_temp.u(50))), f.n1->'den');
  PERFORM pg_temp.eq10g('R01 N2 role as Add user (Witness)', (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(51)), pg_temp.wit());
  PERFORM pg_temp.eq10g('R01 N2 = Add user', (f.n2->>'role')::uuid, pg_temp.wit());
  PERFORM pg_temp.eq10g('R01 N2 permission rows as Add user', to_jsonb(pg_temp.den10g(pg_temp.u(51))), f.n2->'den');
  PERFORM pg_temp.eq10g('R01 N3 role as Add user (Delta default Presenter)', (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(52)), (f.n3->>'role')::uuid);
  PERFORM pg_temp.eq10g('R01 N3 = Presenter', (f.n3->>'role')::uuid, pg_temp.pres());
  PERFORM pg_temp.eq10g('R01 N3 permission rows as Add user (team changes applied)', to_jsonb(pg_temp.den10g(pg_temp.u(52))), f.n3->'den');
  PERFORM pg_temp.eq10g('R01 N3 permission rows (8 allowed, 5 denied by Delta)', pg_temp.den10g(pg_temp.u(52)), ARRAY[5, 15]);
  PERFORM pg_temp.eq10g('R01 N8 typed role kept', (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(59)), pg_temp.pres());
  PERFORM pg_temp.eq10g('R01 N9 role as Add user (Gamma default)', (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(60)), (f.n9_gamma->>'role')::uuid);
  PERFORM pg_temp.eq10g('R01 N9 = Paralegal 10b', (f.n9_gamma->>'role')::uuid, pg_temp.para());
  PERFORM pg_temp.eq10g('R01 N9 permission rows as Add user', to_jsonb(pg_temp.den10g(pg_temp.u(60))), f.n9_gamma->'den');
  -- The rows written.
  PERFORM pg_temp.eq10g('R01 N1 row', pg_temp.tr10g(pg_temp.u(50)), ARRAY[concat_ws('|', pg_temp.t1(), pg_temp.du(), 'A', NULL)]);
  PERFORM pg_temp.eq10g('R01 N3 access end stored exactly',
    (SELECT "dAccessEnd" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(52)), '2027-01-01T00:00:00Z'::timestamptz);
  -- Nothing else touched: M1, N4's change, every other row of every table.
  PERFORM pg_temp.eq10g('R01 M1 membership unchanged', pg_temp.tr10g(pg_temp.u(62)), t.m1_tr);
  PERFORM pg_temp.eq10g('R01 M1 permission rows unchanged', pg_temp.den10g(pg_temp.u(62)), t.m1_den);
  PERFORM pg_temp.eq10g('R01 every other row unchanged',
    pg_temp.diff(jsonb_build_object('bodies', '{}'::jsonb, 'rows', t.rest),
                 jsonb_build_object('bodies', '{}'::jsonb, 'rows', pg_temp.rest10g(ARRAY[pg_temp.u(50), pg_temp.u(51), pg_temp.u(52), pg_temp.u(59), pg_temp.u(60)]))),
    NULL::text);
  -- One log row.
  PERFORM pg_temp.eq10g('R01 one log row', pg_temp.nlog10g(), 1);
  SELECT * INTO lg FROM public."CaseMemberImportLog";
  PERFORM pg_temp.eq10g('R01 log row', jsonb_build_object('c', lg."nCaseid", 'm', lg."nMasterid", 'r', lg."cRequestId", 'f', lg."cFile", 'n', lg."nRows", 'a', lg."nAdded"),
    jsonb_build_object('c', pg_temp.c(1), 'm', pg_temp.u(0), 'r', pg_temp.req(3), 'f', 'people.xlsx', 'n', 8, 'a', 5));
  PERFORM pg_temp.eq10g('R01 log rows = the answer without bReplay',
    lg."jRows", (SELECT jsonb_agg(e - 'bReplay' ORDER BY o) FROM jsonb_array_elements(t.res) WITH ORDINALITY x(e, o)));
  RAISE NOTICE 'PASS R01 a real import: the role and permission rows Add user gives; access end exact; nothing else touched; one log row: OK';
END $$;

-- C01 D1: only a super admin gives the Case Admin role.
DO $$
DECLARE before jsonb; res jsonb; nca int := (SELECT count(*) FROM public."TeamRelation" WHERE "nRoleid" = pg_temp.ca());
BEGIN
  res := pg_temp.imp10g(63, true, pg_temp.req(4), jsonb_build_array(
    pg_temp.r10g(2, 'n6@example.test', 'Claimant', 'Case Admin'),
    pg_temp.r10g(3, 'n7@example.test', 'Bench'),
    pg_temp.r10g(4, 'n12@example.test', 'Claimant')));
  PERFORM pg_temp.eq10g('C01 dry run as Case Admin', pg_temp.sts10g(res), ARRAY['role_not_allowed', 'role_not_allowed', 'ready']);
  res := pg_temp.imp10g(0, true, pg_temp.req(5), jsonb_build_array(
    pg_temp.r10g(2, 'n6@example.test', 'Claimant', 'case admin'), pg_temp.r10g(3, 'n7@example.test', 'Bench')));
  PERFORM pg_temp.eq10g('C01 dry run as super admin', pg_temp.sts10g(res), ARRAY['ready', 'ready']);
  res := pg_temp.imp10g(63, false, pg_temp.req(6), jsonb_build_array(
    pg_temp.r10g(2, 'n6@example.test', 'Claimant', 'Case Admin'),
    pg_temp.r10g(3, 'n7@example.test', 'Bench'),
    pg_temp.r10g(4, 'n12@example.test', 'Claimant')));
  PERFORM pg_temp.eq10g('C01 real run as Case Admin', pg_temp.sts10g(res), ARRAY['role_not_allowed', 'role_not_allowed', 'added']);
  PERFORM pg_temp.eq10g('C01 no Case Admin role given', (SELECT count(*)::int FROM public."TeamRelation" WHERE "nRoleid" = pg_temp.ca()), nca);
  PERFORM pg_temp.eq10g('C01 refused people not added', pg_temp.tr10g(pg_temp.u(57)) || pg_temp.tr10g(pg_temp.u(58)), '{}'::text[]);
  PERFORM pg_temp.eq10g('C01 log row by the Case Admin', (SELECT "nAdded" FROM public."CaseMemberImportLog" WHERE "cRequestId" = pg_temp.req(6) AND "nMasterid" = pg_temp.u(63)), 1);
  res := pg_temp.imp10g(0, false, pg_temp.req(7), jsonb_build_array(pg_temp.r10g(2, 'n6@example.test', 'Claimant', 'Case Admin')));
  PERFORM pg_temp.eq10g('C01 real run as super admin', pg_temp.sts10g(res), ARRAY['added']);
  PERFORM pg_temp.eq10g('C01 Case Admin given by the super admin', (SELECT "nRoleid" FROM public."TeamRelation" WHERE "nCaseid" = pg_temp.c(1) AND "nUserid" = pg_temp.u(57)), pg_temp.ca());
  RAISE NOTICE 'PASS C01 a Case Admin cannot give the Case Admin role (typed or a team default); a super admin can: OK';
END $$;

-- P01 replay.
DO $$
DECLARE before jsonb := pg_temp.state(); first jsonb := (SELECT res FROM t10g_r01); again jsonb; dry jsonb;
        rows jsonb := jsonb_build_array(pg_temp.r10g(2, 'n13@example.test'));
BEGIN
  again := pg_temp.imp10g(0, false, pg_temp.req(3), jsonb_build_array(pg_temp.r10g(2, 'n13@example.test')));
  PERFORM pg_temp.eq10g('P01 replay writes nothing', pg_temp.diff(before, pg_temp.state()), NULL::text);
  PERFORM pg_temp.eq10g('P01 replay = the stored rows with bReplay true', again,
    (SELECT jsonb_agg(e || '{"bReplay": true}' ORDER BY o) FROM jsonb_array_elements(first) WITH ORDINALITY x(e, o)));
  dry := pg_temp.imp10g(0, true, pg_temp.req(3), rows);
  PERFORM pg_temp.eq10g('P01 a dry run with a used id gives the stored rows too', dry, again);
  PERFORM pg_temp.no('P01 the id from a Case Admin of another case', 'et_case_members_bulk_add', pg_temp.body10g(64, false, pg_temp.req(3), rows, pg_temp.c(2)), 'Not allowed');
  PERFORM pg_temp.no('P01 the id from another caller of the case', 'et_case_members_bulk_add', pg_temp.body10g(63, false, pg_temp.req(3), rows), 'Not allowed');
  PERFORM pg_temp.no('P01 the id for another case', 'et_case_members_bulk_add', pg_temp.body10g(0, false, pg_temp.req(3), rows, pg_temp.c(2)), 'Not allowed');
  PERFORM pg_temp.eq10g('P01 n13 not added', pg_temp.tr10g(pg_temp.u(68)), '{}'::text[]);
  RAISE NOTICE 'PASS P01 replay: the stored rows with bReplay true, nothing written; another case or caller is refused: OK';
END $$;

-- E01 export.
DO $$
DECLARE res jsonb; want jsonb; m jsonb;
BEGIN
  res := pg_temp.call('et_case_members_export', jsonb_build_object('nCaseid', pg_temp.c(1), 'nMasterid', pg_temp.u(0), 'bSuper', true));
  SELECT jsonb_agg(jsonb_build_object('msg', 1, 'cFname', u."cFname", 'cLname', u."cLname", 'cEmail', u."cEmail", 'cTeam', tm."cTeamname",
                                      'cRole', r."cRole", 'dAccessEnd', tr."dAccessEnd", 'nChanges',
                                      (SELECT count(*) FROM public."UserPermissionOverride" o WHERE o."nCaseid" = tr."nCaseid" AND o."nUserid" = tr."nUserid" AND o."bActive")
                                      + (SELECT count(*) FROM public."UserCatalogueOverride" o WHERE o."nCaseid" = tr."nCaseid" AND o."nUserid" = tr."nUserid" AND o."bActive"))
                   ORDER BY tm."cTeamname", u."cLname", u."cFname", u."cEmail")
    INTO want
    FROM public."TeamRelation" tr JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid"
    JOIN public."TeamMaster" tm ON tm."nTeamid" = tr."nTeamid" JOIN public."RoleMaster" r ON r."nRoleid" = tr."nRoleid"
   WHERE tr."nCaseid" = pg_temp.c(1) AND tr."cStatus" = 'A';
  PERFORM pg_temp.eq10g('E01 rows as super admin', res, want);
  PERFORM pg_temp.eq10g('E01 an inactive membership is left out', (SELECT count(*)::int FROM jsonb_array_elements(res) e WHERE e->>'cEmail' = 'lou@example.test'), 0);
  SELECT e INTO m FROM jsonb_array_elements(res) e WHERE e->>'cEmail' = 'm1@example.test';
  PERFORM pg_temp.eq10g('E01 M1 row', m - 'dAccessEnd', jsonb_build_object('msg', 1, 'cFname', 'Mia', 'cLname', 'Member', 'cEmail', 'm1@example.test',
    'cTeam', 'Claimant', 'cRole', 'Default User', 'nChanges', 1));
  PERFORM pg_temp.eq10g('E01 M1 access end', (m->>'dAccessEnd')::timestamptz, '2027-06-01T00:00:00Z'::timestamptz);
  PERFORM pg_temp.eq10g('E01 as Case Admin of the case', pg_temp.call('et_case_members_export',
    jsonb_build_object('nCaseid', pg_temp.c(1), 'nMasterid', pg_temp.u(63), 'bSuper', false)), want);
  RAISE NOTICE 'PASS E01 export: one row per active membership, the documented columns only, ordered: OK';
END $$;

-- N01 no DELETE, UPDATE, TRUNCATE, DROP or ALTER in the new bodies.
DO $$ BEGIN
  PERFORM pg_temp.eq10g('N01 bodies',
    (SELECT count(*)::int FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.et_case_members_bulk_add(json, refcursor)'),
                                                         to_regprocedure('public.et_case_members_export(json, refcursor)'))
        AND p.prosrc ~* '\m(delete|update|truncate|drop|alter)\M'), 0);
  RAISE NOTICE 'PASS N01 no body of this script deletes, updates, truncates, drops or alters anything: OK';
END $$;

-- X01 the rollback.
CALL pg_temp.mark('10g X01 hand', 'public.et_case_members_bulk_add(json, refcursor)');
\echo 'X01: loading the down script while et_case_members_bulk_add was changed by hand. The ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-10g_case_members_bulk_add.down.sql
\set ON_ERROR_STOP on
\echo 'X01: end of the expected ERROR lines.'
CALL pg_temp.same('10g X01 hand', 'the down script while a function was changed by hand: refused, nothing changed');
CREATE TEMP TABLE t10g_x01 AS SELECT pg_temp.state() AS st, pg_temp.nlog10g() AS nlog;
\ir 2026-12-10g_case_members_bulk_add.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq10g('X01 what the down script changed', pg_temp.diff((SELECT st FROM t10g_x01), pg_temp.state()),
    'bodies:et_case_members_bulk_add(json,refcursor), bodies:et_case_members_export(json,refcursor)');
  PERFORM pg_temp.eq10g('X01 log rows kept', pg_temp.nlog10g(), (SELECT nlog FROM t10g_x01));
  PERFORM pg_temp.eq10g('X01 check query after the rollback', pg_temp.chk10g(), 'ready');
  RAISE NOTICE 'PASS X01 the rollback: the two functions go, the log table and its rows stay, nothing else changed: OK';
END $$;
CREATE TEMP TABLE t10g_x01b AS SELECT pg_temp.state() AS st;
\ir 2026-12-10g_case_members_bulk_add.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq10g('X01 second rollback', pg_temp.diff((SELECT st FROM t10g_x01b), pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS X01 a second rollback changes nothing: OK';
END $$;

-- X02 the up script again: the log table with rows is reused.
\ir 2026-12-10g_case_members_bulk_add.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq10g('X02 check query', pg_temp.chk10g(), 'applied');
  PERFORM pg_temp.eq10g('X02 log rows kept', pg_temp.nlog10g(), (SELECT nlog FROM t10g_x01));
  PERFORM pg_temp.eq10g('X02 same state as before the rollback', pg_temp.diff((SELECT st FROM t10g_x01), pg_temp.state()), NULL::text);
  RAISE NOTICE 'PASS X02 the up script again: applied, the log rows kept: OK';
END $$;

\echo 'ALL TESTS PASSED: 2026-12-10g_case_members_bulk_add (PRE G0 G1 G2 U00 U01 A01 D01 Q01 S01 R01 C01 P01 E01 N01 X01 X02): OK'
