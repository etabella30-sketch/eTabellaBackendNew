-- Test of dev_etabella_tech_uuid_2026-12-16e_ocr_screens.sql on a THROWAWAY database (etabella_rg) only.
-- Loads the 12-15 Processes migration (-v base), the 16d OCR worker migration (-v ocr) and then this migration
-- (-v after), on minimal stand-ins, and checks every rule. Each check prints "PASS <name>"; the first failure stops.
-- Without -v after the procedures are missing and the run fails (the RED step).
-- Runs inside ONE transaction that is rolled back (see ocr3e-sqltest.sh): nothing stays behind, nothing is deleted.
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
CREATE TABLE IF NOT EXISTS "BundleMaster" ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid, "nParentBundleid" uuid,
  "cBundletag" varchar, "cBundlename" varchar);
ALTER TABLE "UserMaster" ADD COLUMN IF NOT EXISTS "isAdmin" boolean DEFAULT false;
ALTER TABLE "BundleDetail" ADD COLUMN IF NOT EXISTS "cTab" varchar, ADD COLUMN IF NOT EXISTS "cRefpage" varchar,
  ADD COLUMN IF NOT EXISTS "cStatus" varchar DEFAULT 'C', ADD COLUMN IF NOT EXISTS "nBundleid" uuid,
  ADD COLUMN IF NOT EXISTS "cIsindex" boolean, ADD COLUMN IF NOT EXISTS "cPage" varchar;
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

-- Seed (own ids, so rows already in the throwaway database do not matter).
INSERT INTO "CaseMaster" VALUES ('e1111111-0000-0000-0000-000000000001', 'OCR 1', 'Alpha v Beta'),
                                ('e2222222-0000-0000-0000-000000000002', 'OCR 2', 'Gamma v Delta') ON CONFLICT DO NOTHING;
INSERT INTO "SectionMaster" VALUES ('5e000000-0000-0000-0000-000000000001', 'e1111111-0000-0000-0000-000000000001', 'Hearing bundle'),
                                   ('5e000000-0000-0000-0000-000000000002', 'e1111111-0000-0000-0000-000000000001', 'Exhibits'),
                                   ('5e000000-0000-0000-0000-000000000009', 'e2222222-0000-0000-0000-000000000002', 'Other') ON CONFLICT DO NOTHING;
INSERT INTO "UserMaster" ("nUserid", "cFname", "cLname") VALUES ('0e000000-0000-0000-0000-00000000000a', 'Ann', 'Admin'),
                                                                ('0e000000-0000-0000-0000-00000000000b', 'Bob', 'Member') ON CONFLICT DO NOTHING;
INSERT INTO "BundleMaster" VALUES
  ('f0000000-0000-0000-0000-000000000001', '5e000000-0000-0000-0000-000000000001', NULL, 'A', 'Pleadings'),
  ('f0000000-0000-0000-0000-000000000002', '5e000000-0000-0000-0000-000000000001', 'f0000000-0000-0000-0000-000000000001', 'A1', 'Claim'),
  ('f0000000-0000-0000-0000-000000000003', '5e000000-0000-0000-0000-000000000001', NULL, 'B', 'Witness'),
  ('f0000000-0000-0000-0000-000000000004', '5e000000-0000-0000-0000-000000000002', NULL, 'X', 'Exhibits') ON CONFLICT DO NOTHING;
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "cFilename", "cPath", "cTab", "cStatus", "nBundleid", "cIsindex", "cPage") VALUES
  ('de000000-0000-0000-0000-000000000001', '5e000000-0000-0000-0000-000000000001', 'Statement of claim.pdf', 'doc/c1/e1.pdf', 'A1', 'C', 'f0000000-0000-0000-0000-000000000001', false, '10'),
  ('de000000-0000-0000-0000-000000000002', '5e000000-0000-0000-0000-000000000001', 'Annex.pdf', 'doc/c1/e2.PDF', 'A2', 'C', 'f0000000-0000-0000-0000-000000000002', NULL, ' 5 '),
  ('de000000-0000-0000-0000-000000000003', '5e000000-0000-0000-0000-000000000001', 'Witness one.pdf', 'doc/c1/e3.pdf', 'B1', 'C', 'f0000000-0000-0000-0000-000000000003', false, NULL),
  ('de000000-0000-0000-0000-000000000004', '5e000000-0000-0000-0000-000000000001', 'Still uploading.pdf', 'doc/c1/e4.pdf', 'A3', 'P', 'f0000000-0000-0000-0000-000000000001', false, '3'),
  ('de000000-0000-0000-0000-000000000005', '5e000000-0000-0000-0000-000000000001', 'Notes.docx', 'doc/c1/e5.docx', 'A4', 'C', 'f0000000-0000-0000-0000-000000000001', false, '2'),
  ('de000000-0000-0000-0000-000000000006', '5e000000-0000-0000-0000-000000000001', 'Index.pdf', 'doc/c1/e6.pdf', NULL, 'C', 'f0000000-0000-0000-0000-000000000001', true, '4'),
  ('de000000-0000-0000-0000-000000000007', '5e000000-0000-0000-0000-000000000002', 'Exhibit C-1.pdf', 'doc/c1/e7.pdf', 'C-1', 'C', 'f0000000-0000-0000-0000-000000000004', false, 'x12'),
  ('de000000-0000-0000-0000-000000000009', '5e000000-0000-0000-0000-000000000009', 'Other case.pdf', 'doc/c2/e9.pdf', 'Z1', 'C', NULL, false, '7')
  ON CONFLICT DO NOTHING;

\i :base
\i :ocr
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
  r jsonb; l jsonb; run1 uuid; run2 uuid; run3 uuid; other uuid; jobA uuid; jobB uuid; ev bigint; nDetail int;
  case1 constant text := 'e1111111-0000-0000-0000-000000000001';
  case2 constant text := 'e2222222-0000-0000-0000-000000000002';
  sec1  constant text := '5e000000-0000-0000-0000-000000000001';
  sec2  constant text := '5e000000-0000-0000-0000-000000000002';
  sec9  constant text := '5e000000-0000-0000-0000-000000000009';
  fldA  constant text := 'f0000000-0000-0000-0000-000000000001';
  fldX  constant text := 'f0000000-0000-0000-0000-000000000004';
  e1 constant text := 'de000000-0000-0000-0000-000000000001';
  e2 constant text := 'de000000-0000-0000-0000-000000000002';
  e3 constant text := 'de000000-0000-0000-0000-000000000003';
  e6 constant text := 'de000000-0000-0000-0000-000000000006';
  e7 constant text := 'de000000-0000-0000-0000-000000000007';
  e9 constant text := 'de000000-0000-0000-0000-000000000009';
  ann constant text := '0e000000-0000-0000-0000-00000000000a';
  bob constant text := '0e000000-0000-0000-0000-00000000000b';
BEGIN
  SELECT count(*) INTO nDetail FROM "BundleDetail";

  -- ---- scope: which files a run would read ------------------------------------------------------------------------
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundleid', fldA));
  PERFORM pg_temp.ok('folder = finished PDFs of it and the folders below (not unfinished, not .docx, not index)',
      (r->>'msg')::int = 1 AND (r->>'nFiles')::int = 2 AND (r->>'nPages')::int = 15 AND (r->>'nNoPages')::int = 0
      AND (r->>'nBusy')::int = 0 AND r->>'cScope' = 'A Pleadings and its folders', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1));
  PERFORM pg_temp.ok('section = every finished PDF of the section, files without a page count counted apart',
      (r->>'msg')::int = 1 AND (r->>'nFiles')::int = 3 AND (r->>'nPages')::int = 15 AND (r->>'nNoPages')::int = 1
      AND r->>'cScope' = 'Hearing bundle (whole section)', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundledetailid', e6));
  PERFORM pg_temp.ok('an index file picked on its own is read', (r->>'nFiles')::int = 1 AND r->>'cScope' = 'Index.pdf', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec2, 'nBundledetailid', e7));
  PERFORM pg_temp.ok('a page count that is not a number counts as unknown', (r->>'nFiles')::int = 1 AND (r->>'nNoPages')::int = 1, r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundleid', fldX));
  PERFORM pg_temp.ok('a folder of another section is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The folder is not in this section.', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec9));
  PERFORM pg_temp.ok('a section of another case is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The section is not in this case.', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundledetailid', e9));
  PERFORM pg_temp.ok('a file of another case is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The file is not in this section.', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'jFiles', jsonb_build_array(e1, e9, e7, e1)));
  PERFORM pg_temp.ok('picked files: only the case''s own, each once', (r->>'nFiles')::int = 2 AND r->>'cScope' = '3 picked files', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'jFiles', jsonb_build_array(e1)::text));
  PERFORM pg_temp.ok('picked files sent as JSON text are read', (r->>'nFiles')::int = 1 AND r->>'cScope' = '1 picked file', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'jFiles', '[]'::jsonb));
  PERFORM pg_temp.ok('no picked file is refused', (r->>'msg')::int = -1 AND r->>'value' = 'Pick between 1 and 2,000 files.', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'jFiles', (SELECT jsonb_agg(gen_random_uuid()) FROM generate_series(1, 2001))));
  PERFORM pg_temp.ok('more than 2,000 picked files is refused', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', 'not-a-uuid', 'nSectionid', sec1));
  PERFORM pg_temp.ok('a value that is not an id is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1));
  PERFORM pg_temp.ok('no section and no files is refused', (r->>'msg')::int = -1, r);

  -- ---- start --------------------------------------------------------------------------------------------------------
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundleid', fldA,
         'cEngine', 'ppocr', 'cLanguages', 'eng', 'nMasterid', ann, 'cTrigger', 'evil'));
  run1 := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('start a folder: one run, its files in reading order',
      (r->>'msg')::int = 1 AND (r->>'nTotal')::int = 2 AND (r->>'nBusy')::int = 0
      AND (SELECT "cKind" = 'ocr' AND "cStatus" = 'waiting' AND "nUserid" = ann::uuid AND "nTotal" = 2 AND "cTrigger" = 'manual'
                  AND "nCaseid" = case1::uuid AND "nBundleid" = fldA::uuid AND "bCancellable" AND "jSummary"->>'cEngine' = 'ppocr'
             FROM "ProcessRun" WHERE "nProcessid" = run1)
      AND (SELECT array_agg("nBundledetailid"::text ORDER BY "nOrder") FROM "OcrJob" WHERE "nProcessid" = run1) = ARRAY[e1, e2]
      AND (SELECT bool_and("cPages" IS NULL AND "cEngine" = 'ppocr' AND "cStatus" = 'queued') FROM "OcrJob" WHERE "nProcessid" = run1), r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundleid', fldA, 'nMasterid', ann));
  PERFORM pg_temp.ok('the same folder again: nothing to add, nothing created', (r->>'msg')::int = -1
      AND r->>'value' LIKE 'Every PDF here is already waiting for OCR%'
      AND (SELECT count(*) FROM "ProcessRun" WHERE "cKind" = 'ocr' AND "nCaseid" = case1::uuid) = 1, r);
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1));
  PERFORM pg_temp.ok('scope counts the files of an open run as busy', (r->>'nFiles')::int = 1 AND (r->>'nBusy')::int = 2, r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'cEngine', 'tesseract', 'nMasterid', bob));
  run2 := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('a section with two files already open: only the third', (r->>'msg')::int = 1 AND (r->>'nTotal')::int = 1
      AND (r->>'nBusy')::int = 2 AND (SELECT "nBundledetailid"::text FROM "OcrJob" WHERE "nProcessid" = run2) = e3
      AND (SELECT "cEngine" FROM "OcrJob" WHERE "nProcessid" = run2) = 'tesseract', r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec2, 'nBundleid', fldX, 'cPages', '1-3', 'nMasterid', ann));
  PERFORM pg_temp.ok('pages for a folder are refused', (r->>'msg')::int = -1 AND r->>'value' = 'Pages can be chosen for one file only.', r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundledetailid', e6, 'cPages', '1-3; drop', 'nMasterid', ann));
  PERFORM pg_temp.ok('pages that are not like 3-7, 12 are refused', (r->>'msg')::int = -1 AND r->>'value' LIKE 'The pages are not valid.%', r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundledetailid', e6, 'cPages', '1-3, 5', 'nMasterid', ann));
  run3 := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('one file with pages', (r->>'msg')::int = 1 AND (SELECT "cPages" FROM "OcrJob" WHERE "nProcessid" = run3) = '1-3, 5'
      AND (SELECT "nBundledetailid" FROM "ProcessRun" WHERE "nProcessid" = run3) = e6::uuid, r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'jFiles', jsonb_build_array(e7), 'cPages', '2', 'nMasterid', ann));
  other := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('one picked file may have pages too', (r->>'msg')::int = 1
      AND (SELECT "cPages" FROM "OcrJob" WHERE "nProcessid" = other) = '2'
      AND (SELECT "nSectionid" IS NULL AND "cScope" = '1 picked file' FROM "ProcessRun" WHERE "nProcessid" = other), r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'jFiles', jsonb_build_array(e9), 'nMasterid', ann));
  PERFORM pg_temp.ok('only files of another case: nothing to read', (r->>'msg')::int = -1 AND r->>'value' = 'There is no PDF to read here.', r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case2, 'nSectionid', sec9, 'cEngine', 'gpu', 'nMasterid', ann));
  PERFORM pg_temp.ok('an unknown engine is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case2, 'nSectionid', sec9, 'cLanguages', 'eng; rm', 'nMasterid', ann));
  PERFORM pg_temp.ok('a language that is not a code is refused', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case2, 'nSectionid', sec9));
  PERFORM pg_temp.ok('no person: refused', (r->>'msg')::int = -1
      AND NOT EXISTS (SELECT 1 FROM "ProcessRun" WHERE "nCaseid" = case2::uuid), r);
  r := pg_temp.one('et_ocr3_control', jsonb_build_object('nProcessid', run1, 'cAction', 'cancel', 'nMasterid', ann));
  r := pg_temp.one('et_ocr3_scope', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundleid', fldA));
  PERFORM pg_temp.ok('a cancelled run frees its files', (r->>'nFiles')::int = 2 AND (r->>'nBusy')::int = 0, r);
  r := pg_temp.one('et_ocr3_start', jsonb_build_object('nCaseid', case1, 'nSectionid', sec1, 'nBundleid', fldA, 'nMasterid', ann));
  run1 := (r->>'nProcessid')::uuid;
  PERFORM pg_temp.ok('the folder can be started again', (r->>'msg')::int = 1 AND (r->>'nTotal')::int = 2, r);

  -- ---- the progress page: run, files, pages, live log -----------------------------------------------------------------
  SELECT "nJobid" INTO jobA FROM "OcrJob" WHERE "nProcessid" = run1 AND "nOrder" = 1;
  SELECT "nJobid" INTO jobB FROM "OcrJob" WHERE "nProcessid" = run1 AND "nOrder" = 2;
  UPDATE "ProcessRun" SET "cStatus" = 'running', "dStartDt" = now(), "dUpdateDt" = now() WHERE "nProcessid" = run1;
  UPDATE "OcrJob" SET "cStatus" = 'running', "cStep" = 'reading', "nPageCount" = 10, "nToOcr" = 8, "nPagesDone" = 4,
         "nCurrentPage" = 5, "dStartDt" = now() WHERE "nJobid" = jobA;
  INSERT INTO "OcrPage" ("nJobid", "nPage", "cKind", "cStatus", "nConf", "nWords", "nSeconds", "cEngine") VALUES
    (jobA, 1, 'scanned', 'done', 95.5, 120, 2.1, 'ppocr'), (jobA, 2, 'text', 'skipped', NULL, NULL, 0.1, NULL),
    (jobA, 3, 'scanned', 'done', 61.0, 40, 2.4, 'ppocr'), (jobA, 4, 'scanned', 'done', 88.0, 90, 2.0, 'ppocr'),
    (jobA, 6, 'scanned', 'done', 91.0, 77, 2.2, 'ppocr');
  INSERT INTO "OcrWorker" ("cWorker", "cHost", "nSlots", "dHeartbeat") VALUES ('w-test', 'test-host', 7, now())
    ON CONFLICT ("cWorker") DO UPDATE SET "dHeartbeat" = now();
  INSERT INTO "OcrEvent" ("nProcessid", "nJobid", "nPage", "cLevel", "cText") VALUES (run1, jobA, NULL, 'info', 'Checking pages')
    RETURNING "nEventid" INTO ev;
  INSERT INTO "OcrEvent" ("nProcessid", "nJobid", "nPage", "cLevel", "cText") VALUES
    (run1, jobA, 1, 'info', 'Page 1 read'), (run1, jobA, 3, 'warn', 'Page 3 low confidence');

  r := pg_temp.one('et_ocr3_run', jsonb_build_object('cView', 'own', 'nCaseid', case1, 'nMasterid', ann, 'nProcessid', run1));
  PERFORM pg_temp.ok('the run as its starter sees it: counts, pages, now and next, worker',
      (r->>'msg')::int = 1 AND r->>'cStatus' = 'running' AND r->>'cEngine' = 'ppocr' AND r->>'cUser' = 'Ann Admin'
      AND (r->>'nWorking')::int = 1 AND (r->>'nWaiting')::int = 1 AND (r->>'nDone')::int = 0
      AND (r->>'nToRead')::int = 8 AND (r->>'nPagesRead')::int = 4 AND (r->>'nNotChecked')::int = 1
      AND (r->>'nPagesNotChecked')::int = 5 AND (r->>'nLowConf')::int = 1 AND (r->>'nRead5Min')::int = 4
      AND r->'jNow'->>'cFilename' = 'Statement of claim.pdf' AND (r->'jNow'->>'nCurrentPage')::int = 5
      AND (r->'jNow'->>'nPageCount')::int = 10 AND r->'jNow'->>'cStep' = 'reading'
      AND r->'jNext'->0->>'cFilename' = 'Annex.pdf' AND (r->'jNext'->0->>'nPages')::int = 5
      AND (r->>'nWorkersOnline')::int >= 1 AND (r->>'bPauseAll')::boolean = false, r);
  r := pg_temp.one('et_ocr3_run', jsonb_build_object('cView', 'own', 'nCaseid', case1, 'nMasterid', bob, 'nProcessid', run1));
  PERFORM pg_temp.ok('someone else''s run is not found in the own view', (r->>'msg')::int = -1 AND r->>'value' = 'Process not found.', r);
  r := pg_temp.one('et_ocr3_run', jsonb_build_object('cView', 'case', 'nCaseid', case2, 'nMasterid', ann, 'nProcessid', run1));
  PERFORM pg_temp.ok('a run of another case is not found in the case view', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_run', jsonb_build_object('cView', 'case', 'nCaseid', case1, 'nMasterid', bob, 'nProcessid', run1));
  PERFORM pg_temp.ok('the case view sees every run of its case', (r->>'msg')::int = 1, r);
  r := pg_temp.one('et_ocr3_run', jsonb_build_object('cView', 'super', 'nCaseid', case1, 'nMasterid', ann, 'nProcessid', run1));
  PERFORM pg_temp.ok('an unknown view is refused', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_process_start', jsonb_build_object('cKind', 'hyperlink', 'nCaseid', case1, 'nMasterid', ann));
  r := pg_temp.one('et_ocr3_run', jsonb_build_object('cView', 'all', 'nProcessid', r->>'nProcessid'));
  PERFORM pg_temp.ok('a run of another kind is not an OCR run', (r->>'msg')::int = -1, r);

  l := pg_temp.many('et_ocr3_files', jsonb_build_object('cView', 'all', 'nProcessid', run1));
  PERFORM pg_temp.ok('files: the one being read first, then reading order, with its folder', jsonb_array_length(l) = 2
      AND l->0->>'nJobid' = jobA::text AND l->0->>'cStatus' = 'running' AND (l->0->>'nCurrentPage')::int = 5
      AND l->0->>'cFolder' = 'A Pleadings' AND l->1->>'cFolder' = 'A1 Claim' AND (l->0->>'nResultTotal')::int = 2, l);
  l := pg_temp.many('et_ocr3_files', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'cFilter', 'waiting'));
  PERFORM pg_temp.ok('files filtered to waiting', jsonb_array_length(l) = 1 AND l->0->>'nJobid' = jobB::text, l);
  l := pg_temp.many('et_ocr3_files', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'nPage', 2, 'nPageSize', 1));
  PERFORM pg_temp.ok('files paged', jsonb_array_length(l) = 1 AND l->0->>'nJobid' = jobB::text AND (l->0->>'nResultTotal')::int = 2, l);
  r := pg_temp.one('et_ocr3_files', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'cFilter', 'drop table'));
  PERFORM pg_temp.ok('an unknown filter is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_ocr3_files', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'nPageSize', 500));
  PERFORM pg_temp.ok('a page size over 200 is refused', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_files', jsonb_build_object('cView', 'own', 'nCaseid', case1, 'nMasterid', bob, 'nProcessid', run1));
  PERFORM pg_temp.ok('files of someone else''s run are not found', (r->>'msg')::int = -1 AND r->>'value' = 'Process not found.', r);

  l := pg_temp.many('et_ocr3_pages', jsonb_build_object('cView', 'case', 'nCaseid', case1, 'nMasterid', bob, 'nJobid', jobA));
  PERFORM pg_temp.ok('pages of one file, in order', jsonb_array_length(l) = 5 AND (l->0->>'nPage')::int = 1
      AND l->1->>'cStatus' = 'skipped' AND (l->4->>'nPage')::int = 6 AND (l->2->>'nConf')::numeric = 61.0, l);
  r := pg_temp.one('et_ocr3_pages', jsonb_build_object('cView', 'own', 'nCaseid', case1, 'nMasterid', bob, 'nJobid', jobA));
  PERFORM pg_temp.ok('pages of someone else''s file are not found', (r->>'msg')::int = -1 AND r->>'value' = 'File not found.', r);
  r := pg_temp.one('et_ocr3_pages', jsonb_build_object('cView', 'all', 'nJobid', gen_random_uuid()));
  PERFORM pg_temp.ok('pages of an unknown file are not found', (r->>'msg')::int = -1, r);

  l := pg_temp.many('et_ocr3_events', jsonb_build_object('cView', 'own', 'nCaseid', case1, 'nMasterid', ann, 'nProcessid', run1));
  PERFORM pg_temp.ok('live log: oldest first, with the file name', jsonb_array_length(l) = 3 AND (l->0->>'nEventid')::bigint = ev
      AND l->2->>'cLevel' = 'warn' AND l->2->>'cFilename' = 'Statement of claim.pdf', l);
  l := pg_temp.many('et_ocr3_events', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'nAfter', ev));
  PERFORM pg_temp.ok('live log after a line: only the newer lines', jsonb_array_length(l) = 2 AND (l->0->>'nEventid')::bigint > ev, l);
  l := pg_temp.many('et_ocr3_events', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'nLimit', 1));
  PERFORM pg_temp.ok('live log without a line: the last ones', jsonb_array_length(l) = 1 AND l->0->>'cText' = 'Page 3 low confidence', l);
  r := pg_temp.one('et_ocr3_events', jsonb_build_object('cView', 'own', 'nCaseid', case1, 'nMasterid', bob, 'nProcessid', run1));
  PERFORM pg_temp.ok('live log of someone else''s run is not found', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_ocr3_events', jsonb_build_object('cView', 'all', 'nProcessid', run1, 'nLimit', 0));
  PERFORM pg_temp.ok('a live log limit under 1 is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);

  -- ---- nothing deleted --------------------------------------------------------------------------------------------
  PERFORM pg_temp.ok('no document row was changed in number', (SELECT count(*) FROM "BundleDetail") = nDetail);
END
$t$;
