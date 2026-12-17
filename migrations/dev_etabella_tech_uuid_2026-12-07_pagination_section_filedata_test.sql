-- Test for dev_etabella_tech_uuid_2026-12-07_pagination_section_filedata.sql.
-- THROWAWAY DATABASE ONLY: it creates its own minimal tables. Never run it against a shared or live database.
--
--   psql -v ON_ERROR_STOP=1 -v sort=<path>/sp-audit/sp/public/split_hierarchical_sort_multi.sql \
--        -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-07_pagination_section_filedata.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"     ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"   ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster"  ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"   ("nBundleid" uuid PRIMARY KEY);
CREATE TABLE "BundleDetail"   ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50),
  "cStatus" text, "cFiletype" text, "cIsindex" boolean, "cRefpage" text, "cPage" text, "cPath" text, "cFilename" text);
CREATE TABLE "BDAttributes"   ("nBundledetailid" uuid, "cFVer" text);
CREATE TABLE "Paginationtask" ("nPtaskid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nUserid" uuid, "nCaseid" uuid, "nNooffile" int,
  "nNoofcomp" int, "nStartBDid" uuid, "cStatus" char(1), "dCreateDt" timestamp, "jIds" jsonb, "jsonData" jsonb);
CREATE TABLE "PTaskDetail"    ("nPTDid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nPtaskid" uuid, "nID" uuid, "cTab" varchar(50), "cRefpage" varchar(20));
CREATE TABLE "UserLog"        ("nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nLCatid" int, "nUserid" uuid, "jOther" jsonb);

-- users: 1 super admin, 2 active case admin of A (the caller), 3 inactive case admin of A, 4 ordinary member of A
INSERT INTO "UserMaster" VALUES ('00000000-0000-0000-0000-000000000001', true), ('00000000-0000-0000-0000-000000000002', false),
  ('00000000-0000-0000-0000-000000000003', false), ('00000000-0000-0000-0000-000000000004', false);
INSERT INTO "TeamRelation" VALUES
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000002', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000003', '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D'),
  ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-000000000004', '11111111-1111-1111-1111-111111111111', 'A');
INSERT INTO "SectionMaster" VALUES ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-0000000000ca'),
  ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000cb');
INSERT INTO "BundleMaster" VALUES ('00000000-0000-0000-0000-00000000f001');
-- section a1. Paginated: A1 (numbered), A2, A3 (in no folder), A10 (sorts after A3). Never: no tab, no pages, TXT,
-- deleted, index, folder gone.
INSERT INTO "BundleDetail" VALUES
  ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A1',  'C', 'PDF', false, '40-42', '1-3', 'doc/x/d1.pdf', 'd1.pdf'),
  ('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A2',  'C', 'pdf', false, NULL,    '1-5', 'doc/x/d2.pdf', 'd2.pdf'),
  ('00000000-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A10', 'C', 'PDF', NULL,  '',      '1-2', 'doc/x/d3.pdf', 'd3.pdf'),
  ('00000000-0000-0000-0000-0000000000d4', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', '  ',  'C', 'PDF', false, NULL,    '1-1', 'doc/x/d4.pdf', 'd4.pdf'),
  ('00000000-0000-0000-0000-0000000000d5', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A5',  'C', 'PDF', false, NULL,    NULL,  'doc/x/d5.pdf', 'd5.pdf'),
  ('00000000-0000-0000-0000-0000000000d6', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A6',  'C', 'TXT', false, NULL,    '1-0', 'doc/x/d6.txt', 'd6.txt'),
  ('00000000-0000-0000-0000-0000000000d7', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A7',  'D', 'PDF', false, NULL,    '1-1', 'doc/x/d7.pdf', 'd7.pdf'),
  ('00000000-0000-0000-0000-0000000000d8', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000f001', 'A8',  'C', 'PDF', true,  NULL,    '1-1', 'doc/x/d8.pdf', 'd8.pdf'),
  ('00000000-0000-0000-0000-0000000000d9', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000dead', 'A9',  'C', 'PDF', false, NULL,    '1-1', 'doc/x/d9.pdf', 'd9.pdf'),
  ('00000000-0000-0000-0000-0000000000da', '00000000-0000-0000-0000-0000000000a1', NULL,                                   'A3',  'C', 'PDF', false, NULL,    '1-1', 'doc/x/da.pdf', 'da.pdf'),
  -- section a2: everything already paginated
  ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000a2', NULL,                                   'B1',  'C', 'PDF', false, '1-4',   '1-4', 'doc/x/e1.pdf', 'e1.pdf');
INSERT INTO "BDAttributes" SELECT "nBundledetailid", 'v1' FROM "BundleDetail";

\i :sort
\i :after

DO $$
DECLARE rec record; before text; c refcursor := 'c'; refs text; ids text; nTasks int;
  caller constant text := '00000000-0000-0000-0000-000000000002';
  caseA constant text := '00000000-0000-0000-0000-0000000000ca';
  sA constant text := '00000000-0000-0000-0000-0000000000a1';
  style constant json := '{"fs":"24","ft":"tibo","fc":"#112233","bc":"#ffffff00","cb":"#ffffff00","position":"TR","isHide":false,"evil":"x"}';
BEGIN
  SELECT md5(string_agg(t::text, ',' ORDER BY "nBundledetailid")) INTO before FROM "BundleDetail" t;

  -- 1. each file its own pages, only files without pagination, in tab order (A2, A3, A10), with the style chosen
  PERFORM et_pagination_section_filedata(json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA,
    'jPagination', style, 'bOwnpages', true, 'bIncludenumbered', false), 'c');
  FETCH c INTO rec; CLOSE c;
  IF rec.msg <> 1 THEN RAISE EXCEPTION '1: refused: %', row_to_json(rec); END IF;
  SELECT string_agg((e ->> 'cTab') || '=' || (e ->> 'cRefpage'), ',') INTO refs FROM jsonb_array_elements(rec."jsonData") e;
  IF refs <> 'A2=1-5,A3=1-1,A10=1-2' THEN RAISE EXCEPTION '1: files/refs wrong: %', refs; END IF;
  IF (rec."jsonData" -> 0 -> 'jPagination') <> '{"fs":"24","ft":"tibo","fc":"#112233","bc":"#ffffff00","cb":"#ffffff00","position":"TR","isHide":false}'::jsonb THEN
    RAISE EXCEPTION '1: style wrong: %', rec."jsonData" -> 0 -> 'jPagination';
  END IF;
  IF (rec."jsonData" -> 0 ->> 'cPath') <> 'doc/x/d2.pdf' OR (rec."jsonData" -> 0 ->> 'cFVer') <> 'v1' OR (rec."jsonData" -> 0 ->> 'nPStart') <> '0' THEN
    RAISE EXCEPTION '1: stamper fields wrong: %', rec."jsonData" -> 0;
  END IF;
  -- the run is written: a task, its files, a log row; progress goes to the caller, super admins, active Case Admins
  IF (SELECT count(*) FROM "Paginationtask" WHERE "nPtaskid" = rec."nPtaskid" AND "cStatus" = 'P' AND "nNooffile" = 3 AND "nCaseid" = caseA::uuid) <> 1 THEN
    RAISE EXCEPTION '1: task not written';
  END IF;
  SELECT string_agg("cTab" || '=' || "cRefpage", ',' ORDER BY "cRefpage", "cTab") INTO refs FROM "PTaskDetail" WHERE "nPtaskid" = rec."nPtaskid";
  IF refs <> 'A3=1-1,A10=1-2,A2=1-5' THEN RAISE EXCEPTION '1: task files wrong: %', refs; END IF;
  IF (SELECT count(*) FROM "UserLog" WHERE "nLogid" = rec."nLogid" AND "nLCatid" = 25) <> 1 THEN RAISE EXCEPTION '1: no log row'; END IF;
  SELECT string_agg(x, ',' ORDER BY x) INTO ids FROM jsonb_array_elements_text(rec."jUsers") x;
  IF ids <> '00000000-0000-0000-0000-000000000001,00000000-0000-0000-0000-000000000002' THEN RAISE EXCEPTION '1: jUsers wrong: %', ids; END IF;

  -- 2. the same again while it waits: refused, nothing written
  SELECT count(*) INTO nTasks FROM "Paginationtask";
  PERFORM et_pagination_section_filedata(json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA,
    'jPagination', style, 'bOwnpages', true, 'bIncludenumbered', false), 'c');
  FETCH c INTO rec; CLOSE c;
  IF rec.msg <> -1 OR rec.value <> 'Pagination already in queue' THEN RAISE EXCEPTION '2: not refused: %', row_to_json(rec); END IF;
  IF (SELECT count(*) FROM "Paginationtask") <> nTasks THEN RAISE EXCEPTION '2: a task was written'; END IF;

  -- 3. own pages, also the files that already have pagination: A1 comes back with its own pages
  PERFORM et_pagination_section_filedata(json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA,
    'bOwnpages', true, 'bIncludenumbered', true), 'c');
  FETCH c INTO rec; CLOSE c;
  IF rec.msg <> 1 THEN RAISE EXCEPTION 'refused: %', row_to_json(rec); END IF;
  SELECT string_agg((e ->> 'cTab') || '=' || (e ->> 'cRefpage'), ',') INTO refs FROM jsonb_array_elements(rec."jsonData") e;
  IF rec.msg <> 1 OR refs <> 'A1=1-3,A2=1-5,A3=1-1,A10=1-2' THEN RAISE EXCEPTION '3: wrong: % %', rec.msg, refs; END IF;
  -- no style sent: the default style
  IF (rec."jsonData" -> 0 -> 'jPagination') <> '{"fs":"16","ft":"arial","fc":"#000","bc":"#fff","cb":"#ffffff00","position":"BR","isHide":false}'::jsonb THEN
    RAISE EXCEPTION '3: default style wrong: %', rec."jsonData" -> 0 -> 'jPagination';
  END IF;

  -- 4. one continuous run from 10 (same files and style as 3, other numbers: not a repeat): every file (bIncludenumbered false is overruled), numbers follow on in tab order
  PERFORM et_pagination_section_filedata(json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA,
    'bOwnpages', false, 'nStart', 10, 'bIncludenumbered', false), 'c');
  FETCH c INTO rec; CLOSE c;
  IF rec.msg <> 1 THEN RAISE EXCEPTION 'refused: %', row_to_json(rec); END IF;
  SELECT string_agg((e ->> 'cTab') || '=' || (e ->> 'cRefpage'), ',') INTO refs FROM jsonb_array_elements(rec."jsonData") e;
  IF rec.msg <> 1 OR refs <> 'A1=10-12,A2=13-17,A3=18-18,A10=19-20' THEN RAISE EXCEPTION '4: wrong: % %', rec.msg, refs; END IF;
  IF rec."nStartpage" <> 10 THEN RAISE EXCEPTION '4: nStartpage %', rec."nStartpage"; END IF;
  -- the same continuous run again while it waits: refused
  PERFORM et_pagination_section_filedata(json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA,
    'bOwnpages', false, 'nStart', 10), 'c');
  FETCH c INTO rec; CLOSE c;
  IF rec.msg <> -1 OR rec.value <> 'Pagination already in queue' THEN RAISE EXCEPTION '4: repeat not refused: %', row_to_json(rec); END IF;

  -- 5. refusals, each without writing anything
  SELECT count(*) INTO nTasks FROM "Paginationtask";
  FOR rec IN SELECT * FROM (VALUES
      ('bad start 0',      json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA, 'bOwnpages', false, 'nStart', 0)),
      ('bad start text',   json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA, 'bOwnpages', false, 'nStart', '1; drop table x')),
      ('start too big',    json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', sA, 'bOwnpages', false, 'nStart', 1000001)),
      ('other case',       json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', '00000000-0000-0000-0000-0000000000b1')),
      ('no section',       json_build_object('nMasterid', caller, 'nCaseid', caseA)),
      ('no user',          json_build_object('nCaseid', caseA, 'nSectionid', sA)),
      ('broken id',        json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', 'x')),
      ('all paginated',    json_build_object('nMasterid', caller, 'nCaseid', caseA, 'nSectionid', '00000000-0000-0000-0000-0000000000a2'))
    ) v(what, p) LOOP
    DECLARE r2 record; BEGIN
      PERFORM et_pagination_section_filedata(rec.p, 'c');
      FETCH c INTO r2; CLOSE c;
      IF r2.msg <> -1 THEN RAISE EXCEPTION '5: % was not refused', rec.what; END IF;
      RAISE NOTICE '5: % -> %', rec.what, r2.value;
    END;
  END LOOP;
  IF (SELECT count(*) FROM "Paginationtask") <> nTasks THEN RAISE EXCEPTION '5: a refusal wrote a task'; END IF;

  -- the documents themselves are not touched (cRefpage is written later, file by file, by the stamper's progress)
  IF before <> (SELECT md5(string_agg(t::text, ',' ORDER BY "nBundledetailid")) FROM "BundleDetail" t) THEN
    RAISE EXCEPTION 'BundleDetail changed';
  END IF;
  RAISE NOTICE 'ALL CHECKS PASSED';
END $$;
