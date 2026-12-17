-- Test of dev_etabella_tech_uuid_2026-12-15_process_runs.sql on a THROWAWAY database (etabella_rg) only.
-- Creates minimal stand-ins of CaseMaster, SectionMaster and UserMaster, runs the migration (psql -v after=<file>),
-- then checks every rule. Each check prints "PASS <name>"; the first failure stops the run with an error.
-- Without -v after the procedures are missing and the run fails (the RED step).
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

CREATE TABLE "CaseMaster" ("nCaseid" uuid PRIMARY KEY, "cCaseno" text, "cCasename" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid, "cFolder" text);
CREATE TABLE "UserMaster" ("nUserid" uuid PRIMARY KEY, "cFname" text, "cLname" text);
INSERT INTO "CaseMaster" VALUES ('11111111-1111-1111-1111-111111111111', 'ICC 1', 'Alpha v Beta'),
                                ('22222222-2222-2222-2222-222222222222', 'ICC 2', 'Gamma v Delta');
INSERT INTO "SectionMaster" VALUES ('a1111111-1111-1111-1111-111111111111', '11111111-1111-1111-1111-111111111111', 'Master Bundle'),
                                   ('a2222222-2222-2222-2222-222222222222', '22222222-2222-2222-2222-222222222222', 'Bundle 2');
INSERT INTO "UserMaster" VALUES ('c0000000-0000-0000-0000-00000000000a', 'Ann', 'Admin'),
                                ('c0000000-0000-0000-0000-00000000000b', 'Ben', 'Member');

\if :{?after}
\i :after
\endif

-- Helpers: first row of a procedure's cursor as jsonb; all rows as jsonb array.
CREATE FUNCTION pg_temp.one(fn text, p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'c_' || fn) INTO c USING p;
  FETCH c INTO r; CLOSE c;
  RETURN to_jsonb(r);
END $f$;
CREATE FUNCTION pg_temp.many(fn text, p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc jsonb := '[]'::jsonb;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'm_' || fn) INTO c USING p;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; acc := acc || jsonb_build_array(to_jsonb(r)); END LOOP;
  CLOSE c;
  RETURN acc;
END $f$;
CREATE FUNCTION pg_temp.ok(name text, cond boolean, got jsonb DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %: %', name, got; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;
SET client_min_messages = notice;

DO $t$
DECLARE
  A uuid := 'c0000000-0000-0000-0000-00000000000a'; B uuid := 'c0000000-0000-0000-0000-00000000000b';
  C1 uuid := '11111111-1111-1111-1111-111111111111'; C2 uuid := '22222222-2222-2222-2222-222222222222';
  S1 uuid := 'a1111111-1111-1111-1111-111111111111'; S2 uuid := 'a2222222-2222-2222-2222-222222222222';
  r jsonb; run1 uuid; run2 uuid; run3 uuid; runB uuid; l jsonb;
BEGIN
  -- start
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'cKind', 'hyperlink', 'nMasterid', A,
                                                           'cScope', 'DA2 and its folders', 'nTotal', 40, 'bCancellable', true));
  PERFORM pg_temp.ok('start answers 1 and an id', (r->>'msg')::int = 1 AND r->>'nProcessid' IS NOT NULL, r);
  run1 := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('start: waiting, manual, totals, cancellable', EXISTS (SELECT 1 FROM "ProcessRun" WHERE "nProcessid" = run1
           AND "cStatus" = 'waiting' AND "cTrigger" = 'manual' AND "nTotal" = 40 AND "nUserid" = A AND "dStartDt" IS NULL AND "bCancellable"));
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C1, 'nSectionid', S2, 'cKind', 'hyperlink', 'nMasterid', A));
  PERFORM pg_temp.ok('start refuses a section of another case', (r->>'msg')::int = -1 AND r->>'value' = 'The section is not in this case.', r);
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C1, 'cKind', 'shell', 'nMasterid', A));
  PERFORM pg_temp.ok('start refuses an unknown kind', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', 'not-a-uuid', 'cKind', 'hyperlink'));
  PERFORM pg_temp.ok('start refuses a bad id', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'cKind', 'pagination', 'cStatus', 'running'));
  run2 := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('start without a person = automatic, running has a start time, not cancellable by default',
           EXISTS (SELECT 1 FROM "ProcessRun" WHERE "nProcessid" = run2 AND "cTrigger" = 'automatic' AND "nUserid" IS NULL AND "dStartDt" IS NOT NULL
                   AND NOT "bCancellable"));
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C1, 'cKind', 'ocr', 'bCancellable', 'maybe'));
  PERFORM pg_temp.ok('start refuses a cancellable that is not true/false', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'cKind', 'upload', 'nMasterid', B));
  runB := (r->>'nProcessid')::uuid;
  r := pg_temp.one('et_process_start', jsonb_build_object('nCaseid', C2, 'nSectionid', S2, 'cKind', 'hyperlink', 'nMasterid', A));
  run3 := (r->>'nProcessid')::uuid;

  -- update
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'cStatus', 'running', 'nDone', 3, 'cCurrent', 'A3.pdf',
                                                            'jSummary', jsonb_build_object('nLinks', 12)));
  PERFORM pg_temp.ok('update answers 1 and bCancel false', (r->>'msg')::int = 1 AND (r->>'bCancel')::boolean = false, r);
  PERFORM pg_temp.ok('update sets status, counts, current, start time, summary',
           EXISTS (SELECT 1 FROM "ProcessRun" WHERE "nProcessid" = run1 AND "cStatus" = 'running' AND "nDone" = 3
                   AND "cCurrent" = 'A3.pdf' AND "dStartDt" IS NOT NULL AND "jSummary" = '{"nLinks": 12}' AND "nTotal" = 40));
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'nFailed', 1, 'jSummary', jsonb_build_object('nAmbiguous', 2)));
  PERFORM pg_temp.ok('update keeps what is not given and merges the summary',
           EXISTS (SELECT 1 FROM "ProcessRun" WHERE "nProcessid" = run1 AND "nDone" = 3 AND "nFailed" = 1 AND "cCurrent" = 'A3.pdf'
                   AND "jSummary" = '{"nLinks": 12, "nAmbiguous": 2}'));
  -- the services' database layer (QueryBuilder) sends every j... field as JSON TEXT, not as an object (e2e 2026-12-15)
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'jSummary', '{"aAmbiguous":["B1"]}'));
  PERFORM pg_temp.ok('update keeps a summary sent as JSON text, as the services send it', (r->>'msg')::int = 1
           AND (SELECT "jSummary" FROM "ProcessRun" WHERE "nProcessid" = run1) = '{"nLinks": 12, "nAmbiguous": 2, "aAmbiguous": ["B1"]}', r);
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'nDone', 3, 'jSummary', 'not json'));
  PERFORM pg_temp.ok('update ignores a summary text that is not JSON and keeps the rest', (r->>'msg')::int = 1
           AND (SELECT "jSummary" FROM "ProcessRun" WHERE "nProcessid" = run1) = '{"nLinks": 12, "nAmbiguous": 2, "aAmbiguous": ["B1"]}', r);
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'nDone', -1));
  PERFORM pg_temp.ok('update refuses a negative count', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', 'f0000000-0000-0000-0000-000000000000', 'nDone', 1));
  PERFORM pg_temp.ok('update of an unknown run', (r->>'msg')::int = -1 AND r->>'value' = 'Process not found.', r);

  -- item
  r := pg_temp.one('et_process_item', jsonb_build_object('nProcessid', run1, 'cName', 'Scan.pdf', 'cResult', 'skipped', 'cReason', 'No text: needs OCR'));
  PERFORM pg_temp.ok('item answers 1', (r->>'msg')::int = 1, r);
  r := pg_temp.one('et_process_item', jsonb_build_object('nProcessid', run1, 'cName', 'X.pdf', 'cResult', 'done'));
  PERFORM pg_temp.ok('item refuses a result other than failed/skipped', (r->>'msg')::int = -1, r);

  -- list: case view sees the case's runs, open ones first; own view only the person's; other case not seen
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'case', 'nCaseid', C1));
  PERFORM pg_temp.ok('case view lists the 3 runs of case 1', jsonb_array_length(l) = 3 AND (l->0->>'nResultTotal')::int = 3, l);
  PERFORM pg_temp.ok('list names case, section and person', l @> jsonb_build_array(jsonb_build_object('nProcessid', run1,
           'cCase', 'ICC 1 Alpha v Beta', 'cSection', 'Master Bundle', 'cUser', 'Ann Admin', 'cStatus', 'running')), l);
  PERFORM pg_temp.ok('automatic run has no person', l @> jsonb_build_array(jsonb_build_object('nProcessid', run2, 'cUser', NULL, 'cTrigger', 'automatic')), l);
  PERFORM pg_temp.ok('list says which runs can be cancelled', l @> jsonb_build_array(jsonb_build_object('nProcessid', run1, 'bCancellable', true),
           jsonb_build_object('nProcessid', run2, 'bCancellable', false)), l);
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'own', 'nCaseid', C1, 'nMasterid', B));
  PERFORM pg_temp.ok('own view lists only Ben''s upload', jsonb_array_length(l) = 1 AND l->0->>'nProcessid' = runB::text, l);
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'own', 'nCaseid', C1));
  PERFORM pg_temp.ok('own view without a person lists nothing', jsonb_array_length(l) = 0, l);
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'all'));
  PERFORM pg_temp.ok('all view lists both cases', jsonb_array_length(l) = 4, l);
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'all', 'nCaseid', C2));
  PERFORM pg_temp.ok('all view filtered to case 2', jsonb_array_length(l) = 1 AND l->0->>'nProcessid' = run3::text, l);
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'cKind', 'upload'));
  PERFORM pg_temp.ok('kind filter', jsonb_array_length(l) = 1 AND l->0->>'cKind' = 'upload', l);
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'nPageSize', 2, 'nPage', 2));
  PERFORM pg_temp.ok('paging: page 2 of size 2 has 1 row, total 3', jsonb_array_length(l) = 1 AND (l->0->>'nResultTotal')::int = 3, l);
  r := pg_temp.one('et_process_list', jsonb_build_object('cView', 'boss', 'nCaseid', C1));
  PERFORM pg_temp.ok('list refuses an unknown view', (r->>'msg')::int = -1, r);

  -- stalled: waiting/running with no update for 10 minutes is shown as stalled (nothing written)
  UPDATE "ProcessRun" SET "dUpdateDt" = now() - interval '11 minutes' WHERE "nProcessid" = run2;
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'cStatus', 'stalled'));
  PERFORM pg_temp.ok('stalled shown and filtered', jsonb_array_length(l) = 1 AND l->0->>'nProcessid' = run2::text, l);
  PERFORM pg_temp.ok('stalled not written', (SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = run2) = 'running');
  l := pg_temp.many('et_process_list', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'cStatus', 'open'));
  PERFORM pg_temp.ok('open = waiting + running + stalled', jsonb_array_length(l) = 3, l);

  -- get: one run with its items; not visible = not found
  r := pg_temp.one('et_process_get', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'nProcessid', run1));
  PERFORM pg_temp.ok('get returns the run and its skipped file', (r->>'msg')::int = 1 AND (r->>'nItems')::int = 1
           AND r->'jItems'->0->>'cReason' = 'No text: needs OCR' AND r->>'cUser' = 'Ann Admin', r);
  r := pg_temp.one('et_process_get', jsonb_build_object('cView', 'case', 'nCaseid', C2, 'nProcessid', run1));
  PERFORM pg_temp.ok('get from another case = not found', (r->>'msg')::int = -1 AND r->>'value' = 'Process not found.', r);
  r := pg_temp.one('et_process_get', jsonb_build_object('cView', 'own', 'nCaseid', C1, 'nMasterid', B, 'nProcessid', run1));
  PERFORM pg_temp.ok('get of someone else''s run in own view = not found', (r->>'msg')::int = -1, r);

  -- a run that cannot be cancelled here (pagination keeps its own Stop) is refused and left alone
  r := pg_temp.one('et_process_cancel', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'nMasterid', A, 'nProcessid', run2));
  PERFORM pg_temp.ok('cancel of a run that cannot be cancelled here', (r->>'msg')::int = -1
           AND r->>'value' = 'This process cannot be cancelled here.' AND NOT (SELECT "bCancel" FROM "ProcessRun" WHERE "nProcessid" = run2), r);
  -- cancel: sets the flag; update then answers bCancel true; a finished run cannot be cancelled or updated
  r := pg_temp.one('et_process_cancel', jsonb_build_object('cView', 'own', 'nCaseid', C1, 'nMasterid', B, 'nProcessid', run1));
  PERFORM pg_temp.ok('cancel of a run not visible = not found', (r->>'msg')::int = -1 AND NOT (SELECT "bCancel" FROM "ProcessRun" WHERE "nProcessid" = run1), r);
  r := pg_temp.one('et_process_cancel', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'nMasterid', A, 'nProcessid', run1));
  PERFORM pg_temp.ok('cancel answers 1 and sets the flag', (r->>'msg')::int = 1 AND (SELECT "bCancel" AND "nCancelUserid" = A FROM "ProcessRun" WHERE "nProcessid" = run1), r);
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'nDone', 4));
  PERFORM pg_temp.ok('update tells the service to stop', (r->>'bCancel')::boolean = true, r);
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'cStatus', 'cancelled'));
  PERFORM pg_temp.ok('finish sets the end time', (r->>'msg')::int = 1 AND (SELECT "dEndDt" IS NOT NULL FROM "ProcessRun" WHERE "nProcessid" = run1), r);
  r := pg_temp.one('et_process_update', jsonb_build_object('nProcessid', run1, 'nDone', 9));
  PERFORM pg_temp.ok('a finished run is not changed again', (r->>'msg')::int = -1 AND (SELECT "nDone" FROM "ProcessRun" WHERE "nProcessid" = run1) = 4, r);
  r := pg_temp.one('et_process_cancel', jsonb_build_object('cView', 'case', 'nCaseid', C1, 'nProcessid', run1));
  PERFORM pg_temp.ok('cancel of a finished run', (r->>'msg')::int = -1 AND r->>'value' = 'This process has already finished.', r);

  -- summary: one row per kind, in a fixed order
  l := pg_temp.many('et_process_summary', jsonb_build_object('cView', 'case', 'nCaseid', C1));
  PERFORM pg_temp.ok('summary has the 9 kinds', jsonb_array_length(l) = 9 AND l->0->>'cKind' = 'upload' AND l->4->>'cKind' = 'hyperlink', l);
  PERFORM pg_temp.ok('summary counts', l @> jsonb_build_array(
           jsonb_build_object('cKind', 'upload', 'nWaiting', 1),
           jsonb_build_object('cKind', 'pagination', 'nStalled', 1, 'nRunning', 0),
           jsonb_build_object('cKind', 'hyperlink', 'cLastStatus', 'cancelled', 'nRunning', 0)), l);

  -- nothing deletes: rows are all still there
  PERFORM pg_temp.ok('no row was deleted', (SELECT count(*) FROM "ProcessRun") = 4 AND (SELECT count(*) FROM "ProcessRunItem") = 1);
END
$t$;
