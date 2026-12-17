-- Test for dev_etabella_tech_uuid_2026-12-04_admin_caselist_caller_scope.sql.
-- THROWAWAY DATABASE ONLY: it creates its own minimal tables. Never run it against a shared or live database.
--
--   psql -v ON_ERROR_STOP=1 -v before=<path>/sp-audit/sp/public/et_admindashboard.sql \
--        -v before_arch=<path>/sp-audit/sp/public/et_admin_archivecase__1.sql \
--        -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-04_admin_caselist_caller_scope.sql -f <this file>
--
-- The table shapes are the columns the two functions read, nothing more (an assumption about types: uuid keys, as
-- the functions cast them). Every check raises on failure; the last line printed is "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"  ("nUserid" uuid PRIMARY KEY, "cFname" text, "cLname" text, "cProfile" text, "isAdmin" boolean);
CREATE TABLE "CaseMaster"  ("nCaseid" uuid PRIMARY KEY, "cCasename" text, "cCaseno" text, "dUpdateDt" timestamptz, "dCreateDt" timestamptz, "isArchived" boolean);
CREATE TABLE "TeamMaster"  ("nTeamid" uuid PRIMARY KEY, "cTeamname" text, "nCaseid" uuid);
CREATE TABLE "TeamRelation" ("nTeamid" uuid, "nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "TicketMaster" ("nTicketid" uuid PRIMARY KEY, "nCaseid" uuid, "isCleared" boolean);

-- Ids: users 0000000u, cases 000000c?, teams 00000t??.
INSERT INTO "UserMaster" VALUES
  ('00000000-0000-0000-0000-000000000001', 'Sue',   'Super',     NULL, true),   -- super admin, member of nothing
  ('00000000-0000-0000-0000-000000000002', 'Cara',  'Claimant',  NULL, false),  -- Case Admin of case A (Claimant team)
  ('00000000-0000-0000-0000-000000000003', 'Colin', 'Claimant',  NULL, false),  -- Claimant team, ordinary member
  ('00000000-0000-0000-0000-000000000004', 'Rita',  'Respondent',NULL, false),  -- Case Admin of case A (Respondent team)
  ('00000000-0000-0000-0000-000000000005', 'Tom',   'Tribunal',  NULL, false),  -- Tribunal team, ordinary member
  ('00000000-0000-0000-0000-000000000006', 'Ina',   'Inactive',  NULL, false);  -- Case Admin of case B, membership not active

INSERT INTO "CaseMaster" VALUES
  ('00000000-0000-0000-0000-0000000000ca', 'Alpha v Beta',  'A-1', '2026-12-01', '2026-01-01', false),
  ('00000000-0000-0000-0000-0000000000cb', 'Gamma v Delta', 'B-2', '2026-11-01', '2026-01-01', false),
  ('00000000-0000-0000-0000-0000000000cc', 'Old v Closed',  'C-3', '2026-10-01', '2026-01-01', true);

INSERT INTO "TeamMaster" VALUES
  ('00000000-0000-0000-0000-00000000a001', 'Claimant',   '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-00000000a002', 'Respondent', '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-00000000a003', 'Tribunal',   '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-00000000b001', 'Claimant',   '00000000-0000-0000-0000-0000000000cb'),
  ('00000000-0000-0000-0000-00000000c001', 'Claimant',   '00000000-0000-0000-0000-0000000000cc'),
  ('00000000-0000-0000-0000-00000000c002', 'Respondent', '00000000-0000-0000-0000-0000000000cc');

-- role 8632... = Case Admin; 1111... = any other role.
INSERT INTO "TeamRelation" VALUES
  ('00000000-0000-0000-0000-00000000a001', '00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000002', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  ('00000000-0000-0000-0000-00000000a001', '00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111', 'A'),
  ('00000000-0000-0000-0000-00000000a002', '00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000004', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  ('00000000-0000-0000-0000-00000000a003', '00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000005', '11111111-1111-1111-1111-111111111111', 'A'),
  -- case B: Cara is an ordinary member there (not Case Admin); Ina is Case Admin but not active
  ('00000000-0000-0000-0000-00000000b001', '00000000-0000-0000-0000-0000000000cb', '00000000-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111', 'A'),
  ('00000000-0000-0000-0000-00000000b001', '00000000-0000-0000-0000-0000000000cb', '00000000-0000-0000-0000-000000000006', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D'),
  -- archived case C: Cara is Case Admin on Claimant, Rita an ordinary member on Respondent
  ('00000000-0000-0000-0000-00000000c001', '00000000-0000-0000-0000-0000000000cc', '00000000-0000-0000-0000-000000000002', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  ('00000000-0000-0000-0000-00000000c002', '00000000-0000-0000-0000-0000000000cc', '00000000-0000-0000-0000-000000000004', '11111111-1111-1111-1111-111111111111', 'A');

INSERT INTO "TicketMaster" VALUES
  ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000ca', false),
  ('00000000-0000-0000-0000-0000000000f2', '00000000-0000-0000-0000-0000000000ca', true);

-- Runs one of the two list functions and returns its three cursors as sorted json: {cases, teams, users}.
CREATE FUNCTION test_list(fn text, params json) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE rec record; out jsonb := '{}'; part jsonb; cur refcursor; names text[] := ARRAY['cases','teams','users']; i int;
BEGIN
  EXECUTE format('SELECT count(*) FROM %I($1, ''t1'', ''t2'', ''t3'')', fn) USING params INTO i;
  FOR i IN 1..3 LOOP
    cur := ('t' || i)::refcursor;
    part := '[]';
    LOOP
      FETCH cur INTO rec;
      EXIT WHEN NOT FOUND;
      part := part || jsonb_build_array(to_jsonb(rec));
    END LOOP;
    CLOSE cur;
    out := out || jsonb_build_object(names[i], (SELECT coalesce(jsonb_agg(e ORDER BY e::text), '[]') FROM jsonb_array_elements(part) e));
  END LOOP;
  RETURN out;
END $$;

CREATE FUNCTION test_eq(label text, actual anyelement, expected anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF actual IS DISTINCT FROM expected THEN
    RAISE EXCEPTION 'FAILED: % - expected %, got %', label, expected, actual;
  END IF;
  RAISE NOTICE 'ok: %', label;
END $$;

-- json helpers: the sorted list of one key across a cursor's rows.
CREATE FUNCTION test_col(result jsonb, part text, key text) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(e ->> key, ',' ORDER BY e ->> key), '') FROM jsonb_array_elements(result -> part) e
$$;

-- ---------------------------------------------------------------- BEFORE (what the dump holds)
\i :before
\i :before_arch

CREATE TABLE test_before AS
  SELECT test_list('et_admindashboard',  '{"nMasterid":"00000000-0000-0000-0000-000000000001","pageNumber":1,"cSearch":""}') AS active,
         test_list('et_admin_archivecase','{"nMasterid":"00000000-0000-0000-0000-000000000001","pageNumber":1}') AS archived,
         test_list('et_admindashboard',  '{"nMasterid":"00000000-0000-0000-0000-000000000002","pageNumber":1,"cSearch":""}') AS active_as_case_admin;

-- Characterization of the finding: before the change a Case Admin's id gets every case, team and member.
SELECT test_eq('BEFORE: a Case Admin is sent every active case', test_col(active_as_case_admin, 'cases', 'cCaseno'), 'A-1,B-2') FROM test_before;
SELECT test_eq('BEFORE: a Case Admin is sent the other parties'' teams', test_col(active_as_case_admin, 'teams', 'cTeamname'), 'Claimant,Claimant,Respondent,Tribunal') FROM test_before;

-- ---------------------------------------------------------------- AFTER
\i :after

-- 1. Super admin: byte-for-byte the same rows as before, both lists.
SELECT test_eq('super admin: active list unchanged',
  test_list('et_admindashboard', '{"nMasterid":"00000000-0000-0000-0000-000000000001","pageNumber":1,"cSearch":""}'), active) FROM test_before;
SELECT test_eq('super admin: archived list unchanged',
  test_list('et_admin_archivecase', '{"nMasterid":"00000000-0000-0000-0000-000000000001","pageNumber":1}'), archived) FROM test_before;
SELECT test_eq('super admin: search still narrows',
  test_col(test_list('et_admindashboard', '{"nMasterid":"00000000-0000-0000-0000-000000000001","pageNumber":1,"cSearch":"gamma"}'), 'cases', 'cCaseno'), 'B-2');

-- 2. Case Admin (Cara: Case Admin of A on the Claimant team, ordinary member of B).
CREATE TABLE test_cara AS
  SELECT test_list('et_admindashboard', '{"nMasterid":"00000000-0000-0000-0000-000000000002","pageNumber":1,"cSearch":""}') AS r;
SELECT test_eq('Case Admin: only the case they are Case Admin of', test_col(r, 'cases', 'cCaseno'), 'A-1') FROM test_cara;
SELECT test_eq('Case Admin: only their own team', test_col(r, 'teams', 'cTeamname'), 'Claimant') FROM test_cara;
SELECT test_eq('Case Admin: only members of their own team', test_col(r, 'users', 'cFname'), 'Cara,Colin') FROM test_cara;
SELECT test_eq('Case Admin: no other team id inside a member row',
  (SELECT string_agg(DISTINCT t, ',') FROM test_cara, jsonb_array_elements(r -> 'users') u, jsonb_array_elements_text(u -> 'teams') t),
  '00000000-0000-0000-0000-00000000a001');
SELECT test_eq('Case Admin: ticket count of the case still shown',
  (SELECT (r -> 'cases' -> 0 ->> 'nTotaltickets')::int FROM test_cara), 1);

-- 3. The other party's Case Admin sees their own side, not Cara's.
SELECT test_eq('other Case Admin: own team only',
  test_col(test_list('et_admindashboard', '{"nMasterid":"00000000-0000-0000-0000-000000000004","pageNumber":1,"cSearch":""}'), 'users', 'cFname'), 'Rita');

-- 4. Ordinary member, inactive Case Admin, no caller: nothing at all.
SELECT test_eq('ordinary member: nothing',
  test_list('et_admindashboard', '{"nMasterid":"00000000-0000-0000-0000-000000000005","pageNumber":1,"cSearch":""}'), '{"cases":[],"teams":[],"users":[]}'::jsonb);
SELECT test_eq('inactive Case Admin membership: nothing',
  test_list('et_admindashboard', '{"nMasterid":"00000000-0000-0000-0000-000000000006","pageNumber":1,"cSearch":""}'), '{"cases":[],"teams":[],"users":[]}'::jsonb);
SELECT test_eq('no caller id: nothing',
  test_list('et_admindashboard', '{"pageNumber":1,"cSearch":""}'), '{"cases":[],"teams":[],"users":[]}'::jsonb);
SELECT test_eq('empty caller id: nothing',
  test_list('et_admindashboard', '{"nMasterid":"","pageNumber":1,"cSearch":""}'), '{"cases":[],"teams":[],"users":[]}'::jsonb);

-- 5. Archived list follows the same rule.
CREATE TABLE test_cara_arch AS
  SELECT test_list('et_admin_archivecase', '{"nMasterid":"00000000-0000-0000-0000-000000000002","pageNumber":1}') AS r;
SELECT test_eq('archived, Case Admin: own archived case', test_col(r, 'cases', 'cCaseno'), 'C-3') FROM test_cara_arch;
SELECT test_eq('archived, Case Admin: own team only', test_col(r, 'teams', 'cTeamname'), 'Claimant') FROM test_cara_arch;
SELECT test_eq('archived, Case Admin: own team members only', test_col(r, 'users', 'cFname'), 'Cara') FROM test_cara_arch;
SELECT test_eq('archived, ordinary member of that case: nothing',
  test_list('et_admin_archivecase', '{"nMasterid":"00000000-0000-0000-0000-000000000004","pageNumber":1}'), '{"cases":[],"teams":[],"users":[]}'::jsonb);

\echo ALL CHECKS PASSED
