-- 2026-12-13i_task_participants_in_documents.test.sql
--
-- Scratch-database test of 2026-12-13i_task_participants_in_documents.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_ (a throwaway Postgres on 127.0.0.1:25433).
--     It builds its own "PermissionCatalogue" (the 2026-12-10e shape: seven columns plus the six display columns) and a
--     "RoleCatalogueGrant", with rows shaped like production's: the six participant permissions under Presentation >
--     Participants at nShowOrder 150-155, Documents rows below 150, other cards around them.
--   * It tests:
--       PRE  the state check says 'ready';
--       G0   the up script with etabella.expected_database naming another database: refused, nothing changed;
--       G1   a seventh permission in Presentation > Participants: refused, nothing changed;
--       G2   one of the six already moved by hand (a mix): refused, nothing changed;
--       G3   a Documents permission placed after the six (the group would not be last): refused, nothing changed;
--       G4   a "Task participants" group already used by another permission: refused, nothing changed;
--       G5   one of the six missing: refused, nothing changed;
--       U00  the up script: the six are Documents > Task participants, same nShowOrder, same everything else; every
--            other row and every role value byte for byte; the state check says 'applied';
--       U01  a second run changes nothing;
--       D1   the rollback: refused in another database; then the table is byte for byte as before U00; the state check
--            says 'ready'; a second down changes nothing;
--       D2   the up script again after the rollback: the same state as after U00;
--       D3   the rollback after one of the six was moved again by hand: refused, nothing changed.
--   * Expected ERROR lines are announced with \echo before each refused load.
--   * Every PASS line ends with OK. Nothing is rolled back at the end: throw the scratch database away.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_<run> -f 2026-12-13i_task_participants_in_documents.test.sql

\set ON_ERROR_STOP on
SET client_min_messages = notice;

DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella_scratch_%' THEN RAISE EXCEPTION 'ABORT: % is not an etabella_scratch_* database', current_database(); END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NOT NULL THEN RAISE EXCEPTION 'ABORT: the database is not empty'; END IF;
END $$;
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;

-- Fixture -------------------------------------------------------------------------------------------------------------
CREATE TABLE public."PermissionCatalogue" (
  "cKey" text PRIMARY KEY,
  "cHeading" text NOT NULL,
  "cGroup" text NOT NULL,
  "cLabel" text NOT NULL,
  "bSensitive" boolean NOT NULL DEFAULT false,
  "nOrder" integer NOT NULL UNIQUE,
  "nPMid" integer,
  "cShowHeading" text NOT NULL,
  "cShowGroup" text NOT NULL,
  "nShowOrder" integer NOT NULL,
  "bShowGlobal" boolean NOT NULL,
  "bShowCase" boolean NOT NULL,
  "cCaseLabel" text
);
CREATE UNIQUE INDEX "PermissionCatalogue_nShowOrder_key" ON public."PermissionCatalogue" ("nShowOrder");
CREATE TABLE public."RoleCatalogueGrant" ("nRoleid" uuid NOT NULL, "cKey" text NOT NULL, "bOn" boolean NOT NULL, PRIMARY KEY ("nRoleid", "cKey"));

INSERT INTO public."PermissionCatalogue" VALUES
  ('case.view_case', 'Case', 'Case record', 'View case', false, 1, 16, 'Case', 'Case record', 1, true, true, NULL),
  ('people.edit_user', 'People and teams', 'Users', 'Edit user', false, 9, NULL, 'People and teams', 'Users', 9, true, true, NULL),
  ('people.view_participants', 'People and teams', 'Participants', 'View participants', false, 17, 2, 'Presentation', 'Participants', 150, true, true, NULL),
  ('people.add_participant', 'People and teams', 'Participants', 'Add participant', false, 18, NULL, 'Presentation', 'Participants', 151, true, true, NULL),
  ('people.edit_participant', 'People and teams', 'Participants', 'Edit participant', false, 19, NULL, 'Presentation', 'Participants', 152, true, true, NULL),
  ('people.delete_participant', 'People and teams', 'Participants', 'Delete participant', true, 20, NULL, 'Presentation', 'Participants', 153, true, true, NULL),
  ('people.create_role_or_organisation', 'People and teams', 'Participants', 'Create role or organisation', false, 21, NULL, 'Presentation', 'Participants', 154, true, false, NULL),
  ('people.export_participants', 'People and teams', 'Participants', 'Export participants', false, 22, NULL, 'Presentation', 'Participants', 155, true, false, NULL),
  ('docs.view_bundles_and_files', 'Documents', 'Bundles and files', 'View bundles and files', false, 40, 3, 'Documents', 'Bundles and files', 38, true, true, NULL),
  ('docs.paginate', 'Documents', 'Pagination', 'Paginate', false, 55, NULL, 'Documents', 'Pagination', 60, true, true, NULL),
  ('tr.download_transcript_pdf', 'Transcripts', 'Output', 'Download transcript PDF', false, 130, NULL, 'Documents', 'Transcript', 68, true, true, NULL),
  ('tr.print_word_index', 'Transcripts', 'Output', 'Print Word Index', false, 133, NULL, 'Documents', 'Transcript', 71, true, true, NULL),
  ('work.view_tasks', 'Workspace', 'Tasks', 'View tasks', false, 100, NULL, 'Workspace', 'Tasks', 100, true, true, NULL),
  ('pres.open_master_index_as_presenter', 'Presentation', 'Presentation', 'Open Master Index as presenter', false, 140, 5, 'Presentation', 'Presentation', 149, true, true, NULL),
  ('exp.open_outputs', 'Exports and outputs', 'Outputs', 'Open outputs', false, 160, NULL, 'Exports and outputs', 'Outputs', 160, true, true, NULL);
INSERT INTO public."RoleCatalogueGrant" VALUES
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'people.view_participants', true),
  ('8632ee5c-e854-411c-b83d-c21656ad39ac', 'people.delete_participant', false),
  ('acbac68b-0921-457d-8a6a-543197cfa312', 'docs.paginate', true);

-- Helpers --------------------------------------------------------------------------------------------------------------
-- six(): the six participant keys.  full(): the whole state, byte for byte.  rest(): the whole state without the two
-- display columns of the six (what the up script must not move).  st(): the kit's state check (ready/applied/refuse).
CREATE FUNCTION pg_temp.six() RETURNS text[] LANGUAGE sql AS $$
  SELECT ARRAY['people.view_participants', 'people.add_participant', 'people.edit_participant', 'people.delete_participant',
               'people.create_role_or_organisation', 'people.export_participants'] $$;
CREATE FUNCTION pg_temp.full() RETURNS text LANGUAGE sql AS $$
  SELECT md5((SELECT string_agg(to_jsonb(c)::text, '|' ORDER BY c."cKey") FROM public."PermissionCatalogue" c)
          || '#' || (SELECT string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey") FROM public."RoleCatalogueGrant" g)) $$;
CREATE FUNCTION pg_temp.rest() RETURNS text LANGUAGE sql AS $$
  SELECT md5((SELECT string_agg(CASE WHEN c."cKey" = ANY (pg_temp.six()) THEN (to_jsonb(c) - 'cShowHeading' - 'cShowGroup')::text
                                     ELSE to_jsonb(c)::text END, '|' ORDER BY c."cKey") FROM public."PermissionCatalogue" c)
          || '#' || (SELECT string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey") FROM public."RoleCatalogueGrant" g)) $$;
CREATE FUNCTION pg_temp.st() RETURNS text LANGUAGE sql AS $$
  SELECT CASE
    WHEN n <> 6 THEN 'refuse'
    WHEN n_new = 6 AND other_tp = 0 THEN 'applied'
    WHEN n_old = 6 AND other_tp = 0 AND other_pp = 0 AND docs_n > 0 AND docs_max < six_min THEN 'ready'
    ELSE 'refuse' END
  FROM (SELECT count(*) FILTER (WHERE c."cKey" = ANY (pg_temp.six())) AS n,
               count(*) FILTER (WHERE c."cKey" = ANY (pg_temp.six()) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants') AS n_old,
               count(*) FILTER (WHERE c."cKey" = ANY (pg_temp.six()) AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Task participants') AS n_new,
               count(*) FILTER (WHERE NOT c."cKey" = ANY (pg_temp.six()) AND c."cShowGroup" = 'Task participants') AS other_tp,
               count(*) FILTER (WHERE NOT c."cKey" = ANY (pg_temp.six()) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants') AS other_pp,
               count(*) FILTER (WHERE NOT c."cKey" = ANY (pg_temp.six()) AND c."cShowHeading" = 'Documents') AS docs_n,
               max(c."nShowOrder") FILTER (WHERE NOT c."cKey" = ANY (pg_temp.six()) AND c."cShowHeading" = 'Documents') AS docs_max,
               min(c."nShowOrder") FILTER (WHERE c."cKey" = ANY (pg_temp.six())) AS six_min
          FROM public."PermissionCatalogue" c) s $$;
CREATE TABLE pg_temp.marks (name text PRIMARY KEY, full_h text, rest_h text);
CREATE PROCEDURE pg_temp.mark(p_name text) LANGUAGE sql AS $$
  INSERT INTO pg_temp.marks VALUES (p_name, pg_temp.full(), pg_temp.rest()) $$;
CREATE PROCEDURE pg_temp.same(p_name text, p_what text) LANGUAGE plpgsql AS $$
BEGIN
  IF (SELECT full_h FROM pg_temp.marks WHERE name = p_name) IS DISTINCT FROM pg_temp.full() THEN
    RAISE EXCEPTION 'FAIL %: %: the state changed', p_name, p_what;
  END IF;
  RAISE NOTICE 'PASS %: % OK', p_name, p_what;
END $$;
-- ok() is a function (called with SELECT): a CALL argument may not hold a subquery.
CREATE FUNCTION pg_temp.ok(p_name text, p_cond boolean, p_what text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', p_name, p_what; END IF;
  RAISE NOTICE 'PASS %: % OK', p_name, p_what;
  RETURN 'ok';
END $$;

-- PRE ------------------------------------------------------------------------------------------------------------------
SELECT pg_temp.ok('PRE', pg_temp.st() = 'ready', 'the state check says ready');
CALL pg_temp.mark('PRE');

-- G0 another database --------------------------------------------------------------------------------------------------
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'G0: loading the up script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('PRE', 'G0 up in another database: refused, nothing changed');

-- G1 a seventh permission in Presentation > Participants ---------------------------------------------------------------
UPDATE public."PermissionCatalogue" SET "cShowGroup" = 'Participants' WHERE "cKey" = 'pres.open_master_index_as_presenter';
CALL pg_temp.mark('G1');
SELECT pg_temp.ok('G1', pg_temp.st() = 'refuse', 'the state check refuses a seventh participant row');
\echo 'G1: loading the up script with a seventh permission in Presentation > Participants. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.up.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
CALL pg_temp.same('G1', 'G1 up with a seventh participant row: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "cShowGroup" = 'Presentation' WHERE "cKey" = 'pres.open_master_index_as_presenter';

-- G2 a mix: one of the six already moved by hand -----------------------------------------------------------------------
UPDATE public."PermissionCatalogue" SET "cShowHeading" = 'Documents', "cShowGroup" = 'Task participants' WHERE "cKey" = 'people.add_participant';
CALL pg_temp.mark('G2');
SELECT pg_temp.ok('G2', pg_temp.st() = 'refuse', 'the state check refuses a mix');
\echo 'G2: loading the up script over a mix. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.up.sql
\set ON_ERROR_STOP on
\echo 'G2: end of the expected ERROR lines.'
CALL pg_temp.same('G2', 'G2 up over a mix: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "cShowHeading" = 'Presentation', "cShowGroup" = 'Participants' WHERE "cKey" = 'people.add_participant';

-- G3 a Documents permission after the six ------------------------------------------------------------------------------
UPDATE public."PermissionCatalogue" SET "nShowOrder" = 170 WHERE "cKey" = 'docs.paginate';
CALL pg_temp.mark('G3');
SELECT pg_temp.ok('G3', pg_temp.st() = 'refuse', 'the state check refuses a Documents permission placed after the six');
\echo 'G3: loading the up script with a Documents permission after the six. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.up.sql
\set ON_ERROR_STOP on
\echo 'G3: end of the expected ERROR lines.'
CALL pg_temp.same('G3', 'G3 up with a Documents permission after the six: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "nShowOrder" = 60 WHERE "cKey" = 'docs.paginate';

-- G4 a Task participants group already used by another permission -------------------------------------------------------
UPDATE public."PermissionCatalogue" SET "cShowGroup" = 'Task participants' WHERE "cKey" = 'work.view_tasks';
CALL pg_temp.mark('G4');
SELECT pg_temp.ok('G4', pg_temp.st() = 'refuse', 'the state check refuses a Task participants group already in use');
\echo 'G4: loading the up script while another permission is in a Task participants group. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.up.sql
\set ON_ERROR_STOP on
\echo 'G4: end of the expected ERROR lines.'
CALL pg_temp.same('G4', 'G4 up with Task participants already in use: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "cShowGroup" = 'Tasks' WHERE "cKey" = 'work.view_tasks';

-- G5 one of the six missing (renamed key; the test's own row, put back afterwards) --------------------------------------
UPDATE public."PermissionCatalogue" SET "cKey" = 'people.export_participants_x' WHERE "cKey" = 'people.export_participants';
CALL pg_temp.mark('G5');
SELECT pg_temp.ok('G5', pg_temp.st() = 'refuse', 'the state check refuses five of six');
\echo 'G5: loading the up script with one of the six missing. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.up.sql
\set ON_ERROR_STOP on
\echo 'G5: end of the expected ERROR lines.'
CALL pg_temp.same('G5', 'G5 up with five of six: refused, nothing changed');
UPDATE public."PermissionCatalogue" SET "cKey" = 'people.export_participants' WHERE "cKey" = 'people.export_participants_x';
CALL pg_temp.same('PRE', 'after G0-G5 the fixture is back as it was');

-- U00 the up script ----------------------------------------------------------------------------------------------------
\ir 2026-12-13i_task_participants_in_documents.up.sql
SELECT pg_temp.ok('U00', pg_temp.st() = 'applied', 'the state check says applied');
SELECT pg_temp.ok('U00', (SELECT count(*) FROM public."PermissionCatalogue" WHERE "cKey" = ANY (pg_temp.six())
                         AND "cShowHeading" = 'Documents' AND "cShowGroup" = 'Task participants') = 6, 'the six are Documents > Task participants');
SELECT pg_temp.ok('U00', (SELECT string_agg("nShowOrder"::text, ',' ORDER BY "nShowOrder") FROM public."PermissionCatalogue"
                         WHERE "cKey" = ANY (pg_temp.six())) = '150,151,152,153,154,155', 'their nShowOrder is unchanged (150-155)');
SELECT pg_temp.ok('U00', (SELECT count(*) FROM public."PermissionCatalogue" WHERE "cShowGroup" = 'Participants') = 0, 'no Participants group is left');
SELECT pg_temp.ok('U00', (SELECT rest_h FROM pg_temp.marks WHERE name = 'PRE') = pg_temp.rest(),
                'every other column, every other row and every role value byte for byte');
CALL pg_temp.mark('U00');

-- U01 a second run -----------------------------------------------------------------------------------------------------
\ir 2026-12-13i_task_participants_in_documents.up.sql
CALL pg_temp.same('U00', 'U01 a second up changes nothing');

-- D1 the rollback ------------------------------------------------------------------------------------------------------
SELECT set_config('etabella.expected_database', 'etabella_some_other_database', false) AS expected_database;
\echo 'D1: loading the down script with etabella.expected_database naming another database. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.down.sql
\set ON_ERROR_STOP on
\echo 'D1: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false) AS expected_database;
CALL pg_temp.same('U00', 'D1 down in another database: refused, nothing changed');
\ir 2026-12-13i_task_participants_in_documents.down.sql
CALL pg_temp.same('PRE', 'D1 down: the table and the role values are byte for byte as before U00');
SELECT pg_temp.ok('D1', pg_temp.st() = 'ready', 'the state check says ready again');
\ir 2026-12-13i_task_participants_in_documents.down.sql
CALL pg_temp.same('PRE', 'D1 a second down changes nothing');

-- D2 up again after the rollback ---------------------------------------------------------------------------------------
\ir 2026-12-13i_task_participants_in_documents.up.sql
CALL pg_temp.same('U00', 'D2 up after the rollback: the same state as after U00');

-- D3 the rollback after a hand edit of one moved row ---------------------------------------------------------------------
UPDATE public."PermissionCatalogue" SET "cShowGroup" = 'Participants (edited)' WHERE "cKey" = 'people.edit_participant';
CALL pg_temp.mark('D3');
\echo 'D3: loading the down script after one of the six was moved again by hand. It must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13i_task_participants_in_documents.down.sql
\set ON_ERROR_STOP on
\echo 'D3: end of the expected ERROR lines.'
CALL pg_temp.same('D3', 'D3 down after a hand edit: refused, nothing changed (no later change lost)');
UPDATE public."PermissionCatalogue" SET "cShowGroup" = 'Task participants' WHERE "cKey" = 'people.edit_participant';
CALL pg_temp.same('U00', 'D3 cleanup: back to the state after U00');

\echo '---- 2026-12-13i_task_participants_in_documents: ALL PASS ----'
