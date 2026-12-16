-- Test of dev_etabella_tech_uuid_2026-12-16d_ocr_worker.sql on a THROWAWAY database (etabella_rg) only.
-- Creates minimal stand-ins (CaseMaster, SectionMaster, UserMaster, BundleDetail, BDAttributes, OCRLog), runs the
-- 12-15 Processes migration (-v base=<file>) and then this migration (-v after=<file>), and checks every rule.
-- Each check prints "PASS <name>"; the first failure stops the run with an error.
-- Without -v after the procedures are missing and the run fails (the RED step).
-- Run it inside one transaction that is rolled back (nothing stays behind, nothing has to be deleted): copies of the
-- two migrations with their own BEGIN;/COMMIT; lines removed, and a wrapper "BEGIN; \i test; ROLLBACK;"
-- (see ocr3-sqltest.sh next to this file). The stand-ins are created only if missing.
\set ON_ERROR_STOP 1
SET client_min_messages = notice;

CREATE TABLE IF NOT EXISTS "CaseMaster" ("nCaseid" uuid PRIMARY KEY, "cCaseno" text, "cCasename" text);
CREATE TABLE IF NOT EXISTS "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid, "cFolder" text);
CREATE TABLE IF NOT EXISTS "UserMaster" ("nUserid" uuid PRIMARY KEY, "cFname" text, "cLname" text);
CREATE TABLE IF NOT EXISTS "BundleDetail" ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "cFilename" varchar, "cPath" varchar);
CREATE TABLE IF NOT EXISTS "BDAttributes" ("nBDAid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid,
  "cFVer" varchar, "cLVer" varchar, "nEStatus" smallint, "cIsPaginate" boolean, "jPagination" jsonb);
CREATE TABLE IF NOT EXISTS "OCRLog" ("nOLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid, "nUDid" uuid,
  "cStatus" character(3), "nUserid" uuid, "nCaseid" uuid, "dCreateDt" timestamp DEFAULT now(), "dStartDt" timestamp,
  "dEndDt" timestamp);
DO $seed$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM "CaseMaster") THEN
  INSERT INTO "CaseMaster" VALUES ('11111111-1111-1111-1111-111111111111', 'ICC 1', 'Alpha v Beta'),
                                  ('22222222-2222-2222-2222-222222222222', 'ICC 2', 'Gamma v Delta');
  INSERT INTO "SectionMaster" VALUES ('a1111111-1111-1111-1111-111111111111', '11111111-1111-1111-1111-111111111111', 'Bundle 1'),
                                     ('a2222222-2222-2222-2222-222222222222', '22222222-2222-2222-2222-222222222222', 'Bundle 2');
  INSERT INTO "UserMaster" VALUES ('c0000000-0000-0000-0000-00000000000a', 'Ann', 'Admin');
  INSERT INTO "BundleDetail" VALUES
    ('d0000000-0000-0000-0000-000000000001', 'a1111111-1111-1111-1111-111111111111', 'Agreement.pdf', 'doc/case1/agreement.pdf'),
    ('d0000000-0000-0000-0000-000000000002', 'a1111111-1111-1111-1111-111111111111', 'Annex B.pdf', 'doc/case1/annexb.pdf'),
    ('d0000000-0000-0000-0000-000000000003', 'a1111111-1111-1111-1111-111111111111', 'Witness.pdf', 'doc/case1/witness.pdf'),
    ('d0000000-0000-0000-0000-000000000009', 'a2222222-2222-2222-2222-222222222222', 'Other case.pdf', 'doc/case2/other.pdf');
  INSERT INTO "BDAttributes" ("nBundledetailid", "cFVer", "cLVer", "nEStatus", "cIsPaginate") VALUES
    ('d0000000-0000-0000-0000-000000000001', 'v1-agr', 'v1-agr', 1, false),
    ('d0000000-0000-0000-0000-000000000002', 'v1-ann', 'v2-ann-stamped', 1, true),
    ('d0000000-0000-0000-0000-000000000003', 'v1-wit', 'v1-wit', 1, false),
    ('d0000000-0000-0000-0000-000000000009', 'v1-oth', 'v1-oth', 1, false);
  END IF;
END
$seed$;
-- Pagination stand-ins and columns (added inside the rolled-back transaction).
ALTER TABLE "UserMaster" ADD COLUMN IF NOT EXISTS "isAdmin" boolean DEFAULT false;
ALTER TABLE "BundleDetail" ADD COLUMN IF NOT EXISTS "cTab" varchar, ADD COLUMN IF NOT EXISTS "cRefpage" varchar,
  ADD COLUMN IF NOT EXISTS "cStatus" varchar DEFAULT 'C';
ALTER TABLE "BDAttributes" ADD COLUMN IF NOT EXISTS "nPtaskid" uuid;
CREATE TABLE IF NOT EXISTS "Paginationtask" ("nPtaskid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nUserid" uuid, "nCaseid" uuid,
  "nNooffile" int, "nNoofcomp" int, "nStartBDid" uuid, "cStatus" character(1), "dCreateDt" timestamp, "dUpdateDt" timestamp,
  "jIds" jsonb, "jsonData" jsonb);
CREATE TABLE IF NOT EXISTS "PTaskDetail" ("nPTDid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nPtaskid" uuid, "nID" uuid,
  "cTab" varchar, "cRefpage" varchar, "bIspaginate" boolean DEFAULT false);
CREATE TABLE IF NOT EXISTS "UserLog" ("nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nLCatid" int, "nUserid" uuid,
  "jOther" jsonb, "dCreateDt" timestamp DEFAULT now());
CREATE TABLE IF NOT EXISTS "TeamRelation" ("nTRid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nUserid" uuid, "nCaseid" uuid,
  "nRoleid" uuid, "cStatus" character(1) DEFAULT 'A');
UPDATE "UserMaster" SET "isAdmin" = true WHERE "nUserid" = 'c0000000-0000-0000-0000-00000000000a';
-- f2 is numbered (paginated) with a saved style; f1 and f3 are not. cIsPaginate is "pagination running", not "paginated".
UPDATE "BundleDetail" SET "cTab" = 'A' || right("nBundledetailid"::text, 1), "cStatus" = 'C',
       "cRefpage" = CASE WHEN "nBundledetailid" = 'd0000000-0000-0000-0000-000000000002' THEN '12-20' END;
UPDATE "BDAttributes" SET "cIsPaginate" = false, "nPtaskid" = NULL,
       "jPagination" = CASE WHEN "nBundledetailid" = 'd0000000-0000-0000-0000-000000000002'
                            THEN '{"fs":"14","ft":"arial","fc":"#000","bc":"#fff","position":"BR","isHide":false,"label":"both"}'::jsonb END;

\i :base
\if :{?after}
\i :after
\endif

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

DO $t$
DECLARE
  r jsonb; run1 uuid; run2 uuid; run3 uuid; job1 uuid; job2 uuid; job3 uuid; n int;
  case1 constant text := '11111111-1111-1111-1111-111111111111';
  ann constant text := 'c0000000-0000-0000-0000-00000000000a';
BEGIN
  -- ---- D12: 'paused' in the shared Processes procedures ----------------------------------------------------------
  run1 := (pg_temp.one('et_process_start', jsonb_build_object('cKind','ocr','nCaseid',case1,'nMasterid',ann,'bCancellable',true))->>'nProcessid')::uuid;
  UPDATE "ProcessRun" SET "cStatus" = 'paused', "dUpdateDt" = now() - interval '2 hours' WHERE "nProcessid" = run1;
  PERFORM pg_temp.ok('a run can be paused', (SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = run1) = 'paused');
  PERFORM pg_temp.ok('a paused run is never shown as stalled', et_process_status_now('paused', now() - interval '2 hours') = 'paused');
  PERFORM pg_temp.ok('waiting/running still become stalled', et_process_status_now('running', now() - interval '2 hours') = 'stalled');
  r := pg_temp.many('et_process_list', jsonb_build_object('cView','all','cStatus','open'));
  PERFORM pg_temp.ok('a paused run is listed as open', r @> jsonb_build_array(jsonb_build_object('nProcessid', run1, 'cStatus', 'paused')), r);
  r := pg_temp.many('et_process_summary', jsonb_build_object('cView','all'));
  PERFORM pg_temp.ok('summary counts paused runs', r @> '[{"cKind":"ocr","nPaused":1}]'::jsonb, r);
  r := pg_temp.one('et_process_cancel', jsonb_build_object('cView','all','nProcessid',run1,'nMasterid',ann));
  PERFORM pg_temp.ok('a paused run can be cancelled', (r->>'msg')::int = 1 AND (SELECT "bCancel" FROM "ProcessRun" WHERE "nProcessid" = run1), r);
END
$t$;

DO $t$
DECLARE
  r jsonb; run1 uuid; run2 uuid; run3 uuid; job1 uuid; job2 uuid; job3 uuid; pt uuid; n int;
  case1 constant text := '11111111-1111-1111-1111-111111111111';
  ann constant text := 'c0000000-0000-0000-0000-00000000000a';
  f1 constant text := 'd0000000-0000-0000-0000-000000000001';
  f2 constant text := 'd0000000-0000-0000-0000-000000000002';
  f3 constant text := 'd0000000-0000-0000-0000-000000000003';
  f9 constant text := 'd0000000-0000-0000-0000-000000000009';
BEGIN
  -- ---- enqueue ----------------------------------------------------------------------------------------------------
  run1 := (pg_temp.one('et_process_start', jsonb_build_object('cKind','ocr','nCaseid',case1,'nMasterid',ann,'bCancellable',true))->>'nProcessid')::uuid;
  r := pg_temp.one('et_ocr3_enqueue', jsonb_build_object('nProcessid', run1, 'cEngine', 'ppocr',
         'jFiles', jsonb_build_array(jsonb_build_object('nBundledetailid', f1),
                                     jsonb_build_object('nBundledetailid', f2, 'cPages', '3-7, 12'),
                                     jsonb_build_object('nBundledetailid', f9),          -- other case: refused
                                     jsonb_build_object('nBundledetailid', f1))::text)); -- duplicate; j-param as JSON text
  PERFORM pg_temp.ok('enqueue adds the case''s files once, refuses another case''s', (r->>'msg')::int = 1
      AND (r->>'nQueued')::int = 2 AND (r->>'nRefused')::int = 2, r);
  PERFORM pg_temp.ok('enqueue sets the run total and keeps the order',
      (SELECT "nTotal" FROM "ProcessRun" WHERE "nProcessid" = run1) = 2
      AND (SELECT array_agg("nBundledetailid"::text ORDER BY "nOrder") FROM "OcrJob" WHERE "nProcessid" = run1) = ARRAY[f1, f2]);
  r := pg_temp.one('et_ocr3_enqueue', jsonb_build_object('nProcessid', run1, 'jFiles', jsonb_build_array(jsonb_build_object('nBundledetailid', f3, 'cPages', 'all of it'))));
  PERFORM pg_temp.ok('enqueue refuses a bad page range', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_enqueue', jsonb_build_object('nProcessid', run1, 'cEngine', 'gpu', 'jFiles', jsonb_build_array(jsonb_build_object('nBundledetailid', f3))));
  PERFORM pg_temp.ok('enqueue refuses an unknown engine', (r->>'msg')::int = -1, r);

  -- ---- claim ------------------------------------------------------------------------------------------------------
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w1"}');
  job1 := (r->>'nJobid')::uuid;
  PERFORM pg_temp.ok('claim gives the first file with what the worker needs', (r->>'msg')::int = 1
      AND r->>'nBundledetailid' = f1 AND r->>'cPath' = 'doc/case1/agreement.pdf' AND r->>'cFVer' = 'v1-agr'
      AND r->>'cEngine' = 'ppocr' AND r->>'cLanguages' = 'eng' AND r->>'cFilename' = 'Agreement.pdf', r);
  PERFORM pg_temp.ok('claim marks job and run running', (SELECT "cStatus" = 'running' AND "cWorker" = 'w1' FROM "OcrJob" WHERE "nJobid" = job1)
      AND (SELECT "cStatus" = 'running' AND "cCurrent" = 'Agreement.pdf' FROM "ProcessRun" WHERE "nProcessid" = run1));
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w2"}');
  job2 := (r->>'nJobid')::uuid;
  PERFORM pg_temp.ok('a second worker gets the next file', r->>'nBundledetailid' = f2 AND r->>'cPages' = '3-7, 12', r);
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w3"}');
  PERFORM pg_temp.ok('nothing left to claim', (r->>'msg')::int = 0, r);

  -- ---- progress / heartbeat / stop -------------------------------------------------------------------------------
  r := pg_temp.one('et_ocr3_progress', jsonb_build_object('nJobid', job1, 'cWorker', 'w2', 'cStep', 'reading pages'));
  PERFORM pg_temp.ok('another worker may not write a job', (r->>'msg')::int = -1 AND (r->>'bStop')::boolean, r);
  r := pg_temp.one('et_ocr3_progress', jsonb_build_object('nJobid', job1, 'cWorker', 'w1', 'nPageCount', 4, 'nToOcr', 2,
         'nCurrentPage', 2, 'cStep', 'reading pages', 'nPagesDone', 1, 'cCurrent', 'Agreement.pdf - page 2 of 4',
         'jPages', jsonb_build_array(jsonb_build_object('nPage', 1, 'cKind', 'text', 'cStatus', 'skipped'),
                                     jsonb_build_object('nPage', 2, 'cKind', 'scan', 'cStatus', 'done', 'nConf', 96.5, 'nWords', 210, 'nSeconds', 9.4, 'cEngine', 'ppocrv6-small')),
         'jEvents', jsonb_build_array(jsonb_build_object('nPage', 2, 'cText', 'page 2 done, 96%, 9.4 s'))));
  PERFORM pg_temp.ok('progress saves job, pages, events and keeps the run fresh', (r->>'msg')::int = 1 AND NOT (r->>'bStop')::boolean
      AND (SELECT "nCurrentPage" = 2 AND "nPagesDone" = 1 AND "cStep" = 'reading pages' AND "nPageCount" = 4 FROM "OcrJob" WHERE "nJobid" = job1)
      AND (SELECT count(*) FROM "OcrPage" WHERE "nJobid" = job1) = 2
      AND (SELECT "nConf" FROM "OcrPage" WHERE "nJobid" = job1 AND "nPage" = 2) = 96.5
      AND (SELECT count(*) FROM "OcrEvent" WHERE "nProcessid" = run1) = 1
      AND (SELECT "cCurrent" FROM "ProcessRun" WHERE "nProcessid" = run1) = 'Agreement.pdf - page 2 of 4', r);
  r := pg_temp.one('et_ocr3_progress', jsonb_build_object('nJobid', job1, 'cWorker', 'w1',
         'jPages', jsonb_build_array(jsonb_build_object('nPage', 2, 'cKind', 'scan', 'cStatus', 'failed', 'cError', 'boom'))));
  PERFORM pg_temp.ok('a page row is updated, not added twice', (SELECT count(*) FROM "OcrPage" WHERE "nJobid" = job1) = 2
      AND (SELECT "cStatus" FROM "OcrPage" WHERE "nJobid" = job1 AND "nPage" = 2) = 'failed');
  r := pg_temp.one('et_ocr3_heartbeat', jsonb_build_object('cWorker', 'w1', 'cHost', 'ocr-1', 'nSlots', 7, 'cVersion', '1.0', 'nJobid', job1));
  PERFORM pg_temp.ok('heartbeat records the worker', (r->>'msg')::int = 1 AND NOT (r->>'bStop')::boolean
      AND (SELECT "nSlots" = 7 AND "cHost" = 'ocr-1' FROM "OcrWorker" WHERE "cWorker" = 'w1'), r);

  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run1, 'cAction', 'pause', 'nMasterid', ann));
  PERFORM pg_temp.ok('pause', (r->>'msg')::int = 1 AND (SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = run1) = 'paused', r);
  r := pg_temp.one('et_ocr3_progress', jsonb_build_object('nJobid', job1, 'cWorker', 'w1'));
  PERFORM pg_temp.ok('a paused run tells its worker to stop', (r->>'bStop')::boolean AND r->>'cStop' = 'paused', r);
  r := pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', job1, 'cWorker', 'w1', 'cResult', 'requeue'));
  PERFORM pg_temp.ok('a stopped job goes back to the queue with its progress', (r->>'msg')::int = 1
      AND (SELECT "cStatus" = 'queued' AND "cWorker" IS NULL AND "nPagesDone" = 1 FROM "OcrJob" WHERE "nJobid" = job1), r);
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w3"}');
  PERFORM pg_temp.ok('a paused run''s files are not claimed', (r->>'msg')::int = 0, r);
  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run1, 'cAction', 'resume', 'nMasterid', ann));
  PERFORM pg_temp.ok('resume', (r->>'msg')::int = 1 AND (SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = run1) = 'running', r);

  r := pg_temp.one('et_ocr3_control', jsonb_build_object('cAction', 'pause_all', 'nMasterid', ann));
  PERFORM pg_temp.ok('pause all', (r->>'msg')::int = 1 AND (SELECT "bPauseAll" FROM "OcrControl"), r);
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w3"}');
  PERFORM pg_temp.ok('nothing is claimed while all OCR is paused', (r->>'msg')::int = 0 AND r->>'value' = 'paused all', r);
  r := pg_temp.one('et_ocr3_heartbeat', jsonb_build_object('cWorker', 'w2', 'nJobid', job2));
  PERFORM pg_temp.ok('pause all stops running jobs too', (r->>'bStop')::boolean AND r->>'cStop' = 'paused all', r);
  PERFORM pg_temp.one('et_ocr3_control', jsonb_build_object('cAction', 'resume_all', 'nMasterid', ann));

  -- ---- finish ---------------------------------------------------------------------------------------------------
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w1"}');
  PERFORM pg_temp.ok('resumed job is claimed again with its pages done', (r->>'nJobid')::uuid = job1 AND (r->>'nPagesDone')::int = 1, r);
  r := pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', job1, 'cWorker', 'w1', 'cResult', 'done', 'cNewVer', 'v2-agr-ocr',
         'nConf', 95.1, 'nPagesDone', 2, 'nPageCount', 4, 'nToOcr', 2));
  PERFORM pg_temp.ok('done: the searchable copy becomes the shown version, the original stays', (r->>'msg')::int = 1
      AND (SELECT "cFVer" = 'v1-agr' AND "cOcrVer" = 'v2-agr-ocr' AND "cLVer" = 'v2-agr-ocr' AND "nEStatus" IS NULL
             FROM "BDAttributes" WHERE "nBundledetailid" = f1::uuid), r);
  PERFORM pg_temp.ok('done: OCR log C, job done, not paginated so no re-pagination',
      (SELECT count(*) FROM "OCRLog" WHERE "nBundledetailid" = f1::uuid AND "cStatus" = 'C' AND "nCaseid" = case1::uuid) = 1
      AND (SELECT "cStatus" = 'done' AND "cRepaginate" IS NULL FROM "OcrJob" WHERE "nJobid" = job1)
      AND (SELECT "nDone" FROM "ProcessRun" WHERE "nProcessid" = run1) = 1);
  r := pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', job1, 'cWorker', 'w1', 'cResult', 'done', 'cNewVer', 'again'));
  PERFORM pg_temp.ok('a finished job cannot be finished again', (r->>'msg')::int = -1
      AND (SELECT "cOcrVer" FROM "BDAttributes" WHERE "nBundledetailid" = f1::uuid) = 'v2-agr-ocr', r);
  r := pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', job2, 'cWorker', 'w2', 'cResult', 'done'));
  PERFORM pg_temp.ok('done needs the new version id', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', job2, 'cWorker', 'w2', 'cResult', 'partial', 'cNewVer', 'v3-ann-ocr',
         'nPagesDone', 4, 'nPagesFailed', 1, 'cError', '1 page could not be read'));
  PERFORM pg_temp.ok('paginated file: marked for pagination again; the stamped version is not touched',
      (SELECT "cRepaginate" FROM "OcrJob" WHERE "nJobid" = job2) = 'pending'
      AND (SELECT "cFVer" = 'v1-ann' AND "cOcrVer" = 'v3-ann-ocr' FROM "BDAttributes" WHERE "nBundledetailid" = f2::uuid), r);
  PERFORM pg_temp.ok('last file finished: run is partial, summary has the page counts',
      (SELECT "cStatus" = 'partial' AND "dEndDt" IS NOT NULL AND "nDone" = 2 AND ("jSummary"->>'nPartial')::int = 1
              AND ("jSummary"->>'nPagesRead')::int = 6 AND ("jSummary"->>'nRepaginate')::int = 1
         FROM "ProcessRun" WHERE "nProcessid" = run1));

  r := pg_temp.one('et_ocr3_versions', jsonb_build_object('nBundledetailid', f2));
  PERFORM pg_temp.ok('versions for pagination', r->>'cFVer' = 'v1-ann' AND r->>'cOcrVer' = 'v3-ann-ocr'
      AND (r->>'bNumbered')::boolean AND NOT (r->>'bOcrBusy')::boolean, r);
  r := pg_temp.one('et_ocr3_repaginate_next', '{}');
  PERFORM pg_temp.ok('pagination task for the file with its saved numbers and style', (r->>'msg')::int = 1
      AND r->>'nJobid' = job2::text AND r->>'nCaseid' = case1 AND jsonb_array_length(r->'jsonData') = 1
      AND r->'jsonData'->0->>'nID' = f2 AND r->'jsonData'->0->>'cRefpage' = '12-20' AND r->'jsonData'->0->>'cTab' = 'A2'
      AND r->'jsonData'->0->>'cPath' = 'doc/case1/annexb.pdf' AND r->'jsonData'->0->'jPagination'->>'label' = 'both'
      AND r->'jsonData'->0->'jPagination'->>'fs' = '14' AND r->'jUsers' @> to_jsonb(ARRAY[ann])
      AND (SELECT "cRepaginate" FROM "OcrJob" WHERE "nJobid" = job2) = 'queued'
      AND EXISTS (SELECT 1 FROM "Paginationtask" p JOIN "PTaskDetail" d ON d."nPtaskid" = p."nPtaskid"
                   WHERE p."nPtaskid" = (r->>'nPtaskid')::uuid AND p."cStatus" = 'P' AND p."nNooffile" = 1
                     AND p."nUserid" = ann::uuid AND d."nID" = f2::uuid AND d."cRefpage" = '12-20')
      AND EXISTS (SELECT 1 FROM "UserLog" WHERE "nLogid" = (r->>'nLogid')::uuid AND "nLCatid" = 25), r);
  r := pg_temp.one('et_ocr3_repaginate_next', '{}');
  PERFORM pg_temp.ok('and only once', (r->>'msg')::int = 0, r);
  r := pg_temp.one('et_ocr3_repaginate_done', jsonb_build_object('nJobid', job2, 'cResult', 'done'));
  PERFORM pg_temp.ok('re-pagination done', (r->>'msg')::int = 1 AND (SELECT "cRepaginate" FROM "OcrJob" WHERE "nJobid" = job2) = 'done', r);
  -- a file whose page numbers were removed in the meantime: nothing to stamp, recorded as failed with the reason
  UPDATE "OcrJob" SET "cRepaginate" = 'pending' WHERE "nJobid" = job1;
  r := pg_temp.one('et_ocr3_repaginate_next', '{}');
  PERFORM pg_temp.ok('a file without page numbers any more is not paginated again', (r->>'msg')::int = 0
      AND (SELECT "cRepaginate" = 'failed' AND "cError" LIKE '%page numbers%' FROM "OcrJob" WHERE "nJobid" = job1)
      AND (SELECT count(*) FROM "Paginationtask") = 1, r);

  -- ---- failures, stale workers, cancel, retry -------------------------------------------------------------------
  run2 := (pg_temp.one('et_process_start', jsonb_build_object('cKind','ocr','nCaseid',case1,'nMasterid',ann,'bCancellable',true))->>'nProcessid')::uuid;
  PERFORM pg_temp.one('et_ocr3_enqueue', jsonb_build_object('nProcessid', run2, 'jFiles', jsonb_build_array(
            jsonb_build_object('nBundledetailid', f3), jsonb_build_object('nBundledetailid', f1))));
  job3 := (pg_temp.one('et_ocr3_claim', '{"cWorker":"w1"}')->>'nJobid')::uuid;
  UPDATE "OcrJob" SET "dHeartbeat" = now() - interval '10 minutes' WHERE "nJobid" = job3;
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w2"}');
  PERFORM pg_temp.ok('a job whose worker stopped answering is taken over', (r->>'nJobid')::uuid = job3
      AND (SELECT "nLost" = 1 AND "cWorker" = 'w2' FROM "OcrJob" WHERE "nJobid" = job3), r);
  r := pg_temp.one('et_ocr3_versions', jsonb_build_object('nBundledetailid', f3));
  PERFORM pg_temp.ok('versions say when OCR is working on the file (pagination then deletes no version)',
      (r->>'bOcrBusy')::boolean AND NOT (r->>'bNumbered')::boolean, r);
  UPDATE "OcrJob" SET "dHeartbeat" = now() - interval '10 minutes', "nLost" = 2 WHERE "nJobid" = job3;
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w3"}');
  PERFORM pg_temp.ok('after the third lost worker the file fails instead', (SELECT "cStatus" = 'failed' FROM "OcrJob" WHERE "nJobid" = job3)
      AND (SELECT count(*) FROM "OCRLog" WHERE "nBundledetailid" = f3::uuid AND "cStatus" = 'F') = 1
      AND EXISTS (SELECT 1 FROM "ProcessRunItem" WHERE "nProcessid" = run2 AND "cResult" = 'failed' AND "nBundledetailid" = f3::uuid), r);
  -- w3 got the next file (f1 of run2): fail it as already searchable
  r := pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', (r->>'nJobid'), 'cWorker', 'w3', 'cResult', 'skipped', 'cError', 'Already searchable'));
  PERFORM pg_temp.ok('already searchable = skipped; run with one failed and one skipped is failed',
      (SELECT "cStatus" = 'failed' AND "nSkipped" = 1 AND "nFailed" = 1 AND ("jSummary"->>'nAlreadySearchable')::int = 1
         FROM "ProcessRun" WHERE "nProcessid" = run2), r);
  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run2, 'cAction', 'retry_failed', 'nMasterid', ann));
  PERFORM pg_temp.ok('retry failed reopens the run with only the failed file queued', (r->>'msg')::int = 1
      AND (SELECT "cStatus" = 'waiting' AND "dEndDt" IS NULL AND "nFailed" = 0 FROM "ProcessRun" WHERE "nProcessid" = run2)
      AND (SELECT "cStatus" = 'queued' AND "nLost" = 0 FROM "OcrJob" WHERE "nJobid" = job3), r);
  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run2, 'cAction', 'pause', 'nMasterid', ann));
  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run2, 'cAction', 'cancel', 'nMasterid', ann));
  PERFORM pg_temp.ok('cancel of a paused run with nothing running ends it at once', (r->>'msg')::int = 1
      AND (SELECT "cStatus" = 'cancelled' AND "bCancel" FROM "ProcessRun" WHERE "nProcessid" = run2)
      AND (SELECT "cStatus" FROM "OcrJob" WHERE "nJobid" = job3) = 'cancelled', r);
  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run2, 'cAction', 'explode'));
  PERFORM pg_temp.ok('unknown action refused', (r->>'msg')::int = -1, r);

  -- ---- a file that pagination is working on right now waits; a stale "pagination running" flag does not block ------
  run3 := (pg_temp.one('et_process_start', jsonb_build_object('cKind','ocr','nCaseid',case1,'nMasterid',ann,'bCancellable',true))->>'nProcessid')::uuid;
  PERFORM pg_temp.one('et_ocr3_enqueue', jsonb_build_object('nProcessid', run3, 'jFiles', jsonb_build_array(jsonb_build_object('nBundledetailid', f3))));
  INSERT INTO "Paginationtask" ("nUserid", "nCaseid", "cStatus", "dCreateDt", "dUpdateDt") VALUES (ann::uuid, case1::uuid, 'P', now(), now())
  RETURNING "nPtaskid" INTO pt;
  UPDATE "BDAttributes" SET "cIsPaginate" = true, "nPtaskid" = pt WHERE "nBundledetailid" = f3::uuid;
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w1"}');
  PERFORM pg_temp.ok('a file being paginated is not OCR''d yet', (r->>'msg')::int = 0, r);
  UPDATE "Paginationtask" SET "cStatus" = 'C' WHERE "nPtaskid" = pt;   -- the flag stays set, as it does on prod
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"w1"}');
  PERFORM pg_temp.ok('once pagination has finished (stale flag left behind) the file is taken', (r->>'msg')::int = 1
      AND r->>'nBundledetailid' = f3, r);
  PERFORM pg_temp.one('et_ocr3_finish', jsonb_build_object('nJobid', r->>'nJobid', 'cWorker', 'w1', 'cResult', 'failed', 'cError', 'test'));

  -- ---- nothing deleted --------------------------------------------------------------------------------------------
  PERFORM pg_temp.ok('no row was deleted', (SELECT count(*) FROM "OcrJob") = 5 AND (SELECT count(*) FROM "BDAttributes") = 4
      AND (SELECT count(*) FROM "BundleDetail") = 4);
END
$t$;
