-- 2026-12-06f_teambuilder_case_scope.test.sql
--
-- Scratch-database test of 2026-12-06f_teambuilder_case_scope.up.sql (Task 27 fix round 3, C1). The .down.sql is not run.
--
-- Where it may run: ONLY a NEW, EMPTY database whose name starts with etabella_scratch_acl_ (refuses any other, and one
-- that already has "UserMaster"). Run it from the sql-migrations folder: it copies the previous (sp-audit) body of
-- et_teambuilder out of 2026-12-06f_teambuilder_case_scope.down.sql into _06f_prev.sql in the current folder (awk),
-- loads it and checks its hash is the sp-audit one. It creates the tables the function touches (cut down), then loads
-- the up script (unless psql variable skip_up is set: the red run) and checks. Nothing is deleted except by
-- et_teambuilder on the fixture's own rows (the allowed deletes the checks expect).
-- Run:
--   cd assets/sql-migrations && psql -d etabella_scratch_acl_<run> -v ON_ERROR_STOP=1 -f 2026-12-06f_teambuilder_case_scope.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 21) <> 'etabella_scratch_acl_' THEN
    RAISE EXCEPTION 'refusing to run on database % (only etabella_scratch_acl_*)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE TABLE public."UserMaster" (
  "nUserid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "cFname" character varying, "isAdmin" boolean DEFAULT false);
CREATE TABLE public."TeamMaster" (
  "nTeamid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "cTeamname" character varying(250),
  "cFlag" character varying(1), "cClr" character varying, "dCreateDt" timestamp without time zone, "nCreateId" uuid,
  "dUpdateDt" timestamp without time zone, "nUpdateId" uuid);
CREATE TABLE public."TeamRelation" (
  "nTRid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nCaseid" uuid, "nTeamid" uuid, "nUserid" uuid,
  "nRoleid" uuid, "cStatus" character(1) DEFAULT 'A'::bpchar);
CREATE TABLE public."UserSetting" (
  "nUSid" uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY, "nUserid" uuid, "nCaseid" uuid);

-- The previous body (sp-audit), copied from this migration's rollback file.
\! awk '/^CREATE OR REPLACE FUNCTION public\.et_teambuilder\(/{p=1} p{print} p && /^\$function\$;/{p=0}' 2026-12-06f_teambuilder_case_scope.down.sql > _06f_prev.sql
\i _06f_prev.sql

CREATE FUNCTION pg_temp.h() RETURNS text LANGUAGE sql AS $$
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_teambuilder(json, refcursor)') $$;
CREATE FUNCTION pg_temp.check(name text, ok boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, detail; END IF;
  RAISE NOTICE 'PASS %', name;
END $$;

SELECT pg_temp.check('P1 the sp-audit body is loaded', pg_temp.h() = 'dc226db81c0a2ef5c005a8d42fba27ce', pg_temp.h());

CREATE FUNCTION pg_temp.u(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('10000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
CREATE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('20000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.t(n int) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('30000000-0000-4000-8000-00000000000' || n::text)::uuid $$;
CREATE FUNCTION pg_temp.fetch_all(cur_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor := cur_name; rec record; out jsonb := '[]'::jsonb;
BEGIN
  LOOP FETCH cur INTO rec; EXIT WHEN NOT FOUND; out := out || jsonb_build_array(to_jsonb(rec)); END LOOP;
  CLOSE cur; RETURN out;
END $$;
-- et_teambuilder as coreapi calls it: actor, case of the request, team (NULL = none), permission.
CREATE FUNCTION pg_temp.tb(actor int, cs int, team int, perm text, name text DEFAULT 'Renamed') RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE 'SELECT public.et_teambuilder($1::json, ''rt_call'')' USING jsonb_strip_nulls(jsonb_build_object(
    'nMasterid', pg_temp.u(actor), 'nCaseid', pg_temp.c(cs), 'nTeamid', CASE WHEN team IS NULL THEN NULL ELSE pg_temp.t(team) END,
    'cTeamname', name, 'cClr', 'red', 'permission', perm));
  RETURN pg_temp.fetch_all('rt_call')->0;
END $$;
CREATE FUNCTION pg_temp.snap() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE((SELECT string_agg(t::text, '|' ORDER BY t."nTeamid") FROM public."TeamMaster" t), '')
          || COALESCE((SELECT string_agg(r::text, '|' ORDER BY r."nTRid") FROM public."TeamRelation" r), '')
          || COALESCE((SELECT string_agg(s::text, '|' ORDER BY s."nUSid") FROM public."UserSetting" s), '')) $$;
CREATE FUNCTION pg_temp.team_exists(team int) RETURNS boolean LANGUAGE sql AS $$
  SELECT EXISTS (SELECT 1 FROM public."TeamMaster" WHERE "nTeamid" = pg_temp.t(team)) $$;
CREATE FUNCTION pg_temp.team_name(team int) RETURNS text LANGUAGE sql AS $$
  SELECT "cTeamname"::text FROM public."TeamMaster" WHERE "nTeamid" = pg_temp.t(team) $$;
CREATE TEMP TABLE replies (n serial PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.keep(r jsonb) RETURNS void LANGUAGE sql AS $$ INSERT INTO replies (r) VALUES (r) $$;
CREATE FUNCTION pg_temp.last() RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM replies ORDER BY n DESC LIMIT 1 $$;

\set CA '''8632ee5c-e854-411c-b83d-c21656ad39ac'''
\set MEMBER '''40000000-0000-4000-8000-000000000002'''
\set NOTFOUND '''{"msg": -1, "value": "Team not found"}'''
\set REFUSED '''{"msg": -1, "value": "A case admin cannot change or remove another case admin"}'''

-- People: u0 super admin; u1 Case Admin of case 1 (the caller); u3 another Case Admin of case 1; u6 Case Admin of case 1
-- on an INACTIVE row; u2, u4 ordinary members of case 1; u5 member of case 2.
-- Teams: t1 (case 1: u3, u2), t2 (case 1: u4), t4 (case 1: u6), t5 (case 1: u1 alone), t3 (case 2: u5).
INSERT INTO public."UserMaster" ("nUserid", "cFname", "isAdmin") VALUES
  (pg_temp.u(0), 'Sam', true), (pg_temp.u(1), 'Ann', false), (pg_temp.u(2), 'Bob', false), (pg_temp.u(3), 'Cara', false),
  (pg_temp.u(4), 'Dan', false), (pg_temp.u(5), 'Eve', false), (pg_temp.u(6), 'Fay', false);
INSERT INTO public."TeamMaster" ("nTeamid", "nCaseid", "cTeamname") VALUES
  (pg_temp.t(1), pg_temp.c(1), 'One'), (pg_temp.t(2), pg_temp.c(1), 'Two'), (pg_temp.t(4), pg_temp.c(1), 'Four'),
  (pg_temp.t(5), pg_temp.c(1), 'Five'), (pg_temp.t(3), pg_temp.c(2), 'Three');
INSERT INTO public."TeamRelation" ("nCaseid", "nTeamid", "nUserid", "nRoleid", "cStatus") VALUES
  (pg_temp.c(1), pg_temp.t(5), pg_temp.u(1), :CA, 'A'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(3), :CA, 'A'),
  (pg_temp.c(1), pg_temp.t(1), pg_temp.u(2), :MEMBER, 'A'),
  (pg_temp.c(1), pg_temp.t(2), pg_temp.u(4), :MEMBER, 'A'),
  (pg_temp.c(1), pg_temp.t(4), pg_temp.u(6), :CA, 'I'),
  (pg_temp.c(2), pg_temp.t(3), pg_temp.u(5), :MEMBER, 'A');
INSERT INTO public."UserSetting" ("nUserid", "nCaseid") VALUES
  (pg_temp.u(2), pg_temp.c(1)), (pg_temp.u(3), pg_temp.c(1)), (pg_temp.u(4), pg_temp.c(1)), (pg_temp.u(5), pg_temp.c(2)),
  (pg_temp.u(5), pg_temp.c(1));

SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- G1 drift: the up script over a changed et_teambuilder is refused and changes nothing (ERROR line expected).
\if :{?skip_up}
\else
CREATE OR REPLACE FUNCTION public.et_teambuilder(parameter json, ref refcursor) RETURNS refcursor LANGUAGE plpgsql
AS $function$ BEGIN OPEN ref FOR SELECT 0 AS msg; RETURN ref; END $function$;
CREATE TEMP TABLE g1 AS SELECT pg_temp.h() AS h;
\echo 'G1: an ERROR "Drift: et_teambuilder ..." is expected next.'
\set ON_ERROR_STOP off
\ir 2026-12-06f_teambuilder_case_scope.up.sql
\set ON_ERROR_STOP on
SELECT pg_temp.check('G1 drift refused, nothing replaced', pg_temp.h() = (SELECT h FROM g1), pg_temp.h());
\i _06f_prev.sql
\endif

\if :{?skip_up}
\echo 'RED RUN: the up script is NOT loaded.'
\else
\ir 2026-12-06f_teambuilder_case_scope.up.sql
SELECT pg_temp.check('U0 own hash after the up script', pg_temp.h() = '67bec52536e781e4ae74db7f5761de34', pg_temp.h());
\ir 2026-12-06f_teambuilder_case_scope.up.sql
SELECT pg_temp.check('U1 a second run changes nothing', pg_temp.h() = '67bec52536e781e4ae74db7f5761de34', pg_temp.h());
\endif

CREATE TEMP TABLE s0 AS SELECT pg_temp.snap() AS h;

-- Refusals (nothing written)
SELECT pg_temp.check('R1 case admin of case 1 deletes a team of case 2: Team not found',
  pg_temp.tb(1, 1, 3, 'D') = :NOTFOUND::jsonb, pg_temp.tb(1, 1, 3, 'D')::text);
SELECT pg_temp.check('R2 case admin of case 1 renames a team of case 2: Team not found',
  pg_temp.tb(1, 1, 3, 'E') = :NOTFOUND::jsonb, pg_temp.tb(1, 1, 3, 'E')::text);
SELECT pg_temp.check('R3 a super admin naming case 1 cannot rename or delete a team of case 2 either',
  pg_temp.tb(0, 1, 3, 'E') = :NOTFOUND::jsonb AND pg_temp.tb(0, 1, 3, 'D') = :NOTFOUND::jsonb, pg_temp.tb(0, 1, 3, 'D')::text);
SELECT pg_temp.check('R4 no team id, or an unknown one: Team not found',
  pg_temp.tb(1, 1, NULL, 'D') = :NOTFOUND::jsonb AND pg_temp.tb(1, 1, 9, 'E') = :NOTFOUND::jsonb, pg_temp.tb(1, 1, 9, 'E')::text);
SELECT pg_temp.check('R5 case admin deletes a team holding another case admin: refused',
  pg_temp.tb(1, 1, 1, 'D') = :REFUSED::jsonb, pg_temp.tb(1, 1, 1, 'D')::text);
SELECT pg_temp.check('R6 ... also when that case admin row is INACTIVE',
  pg_temp.tb(1, 1, 4, 'D') = :REFUSED::jsonb, pg_temp.tb(1, 1, 4, 'D')::text);
SELECT pg_temp.check('R7 TeamMaster, TeamRelation and UserSetting unchanged after R1-R6', pg_temp.snap() = (SELECT h FROM s0), 'changed');

-- Allowed (each call in its own statement, the check in the next)
SELECT pg_temp.keep(pg_temp.tb(1, 1, 2, 'E', 'Two renamed'));
SELECT pg_temp.check('A1 case admin renames a team of their case', (pg_temp.last())->>'msg' = '1' AND pg_temp.team_name(2) = 'Two renamed'
  AND pg_temp.team_name(3) = 'Three', pg_temp.last()::text);
SELECT pg_temp.keep(pg_temp.tb(1, 1, 2, 'D'));
SELECT pg_temp.check('A2 case admin deletes a team of ordinary members of their case',
  (pg_temp.last())->>'msg' = '1' AND NOT pg_temp.team_exists(2)
  AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" WHERE "nUserid" = pg_temp.u(4) AND "nCaseid" = pg_temp.c(1))
  AND NOT EXISTS (SELECT 1 FROM public."UserSetting" WHERE "nUserid" = pg_temp.u(4) AND "nCaseid" = pg_temp.c(1))
  AND pg_temp.team_exists(3) AND EXISTS (SELECT 1 FROM public."TeamRelation" WHERE "nUserid" = pg_temp.u(5)), pg_temp.last()::text);
SELECT pg_temp.keep(pg_temp.tb(1, 1, 5, 'D'));
SELECT pg_temp.check('A3 case admin deletes the team they are alone on (themselves: unchanged)',
  (pg_temp.last())->>'msg' = '1' AND NOT pg_temp.team_exists(5), pg_temp.last()::text);
SELECT pg_temp.keep(pg_temp.tb(0, 1, 1, 'D'));
SELECT pg_temp.check('A4 super admin deletes a team holding a case admin',
  (pg_temp.last())->>'msg' = '1' AND NOT pg_temp.team_exists(1)
  AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" WHERE "nUserid" = pg_temp.u(3)), pg_temp.last()::text);
SELECT pg_temp.keep(pg_temp.tb(1, 1, NULL, 'N', 'New team'));
SELECT pg_temp.check('A5 N creates the team under the request case (unchanged)',
  (pg_temp.last())->>'msg' = '1' AND EXISTS (SELECT 1 FROM public."TeamMaster" WHERE "cTeamname" = 'New team' AND "nCaseid" = pg_temp.c(1)),
  pg_temp.last()::text);
SELECT pg_temp.check('A6 case 2 untouched throughout',
  pg_temp.team_name(3) = 'Three' AND EXISTS (SELECT 1 FROM public."TeamRelation" WHERE "nUserid" = pg_temp.u(5) AND "nCaseid" = pg_temp.c(2))
  AND EXISTS (SELECT 1 FROM public."UserSetting" WHERE "nUserid" = pg_temp.u(5) AND "nCaseid" = pg_temp.c(2)), 'case 2 changed');

\echo 'ALL 06F TEAMBUILDER CASE SCOPE TESTS PASSED'
