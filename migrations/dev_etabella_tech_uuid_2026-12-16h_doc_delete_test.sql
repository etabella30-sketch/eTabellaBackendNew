-- Test for dev_etabella_tech_uuid_2026-12-16h_doc_delete.sql (et_docdel, et_docdel_restore, "DeletedItem").
-- THROWAWAY ONLY. migrations/docdel-sqltest.sh runs it in its own schema inside ONE transaction that is rolled back:
-- nothing is left behind and nothing has to be deleted. Every check raises on failure; the last line printed is
-- "ALL CHECKS PASSED".
--
-- Table shapes = the columns the functions read or write, with the live generated columns (sorted_*, tsv_*) and the
-- live file-count triggers (sym.fn_bundle_filecount_bd_change / fn_bundle_delete_cascade, copied as they are).

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nCaseid" uuid, "cFolder" varchar,
  "cFoldertype" varchar DEFAULT 'M', "cIcon" varchar DEFAULT 'mst.svg', "dCreateDt" timestamp, "nUserid" uuid, "nSectionOrder" smallint);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nSectionid" uuid, "nParentBundleid" uuid,
  "cBundlename" varchar, "cBundletag" varchar, "dCreateDt" timestamp DEFAULT now(), "nFileCount" int DEFAULT 0,
  "nFileCountDescendant" int DEFAULT 0, "nHierarchyDepth" smallint DEFAULT 0,
  sorted_name text GENERATED ALWAYS AS (lower("cBundlename")) STORED,
  tsv_bundlename tsvector GENERATED ALWAYS AS (to_tsvector('simple', COALESCE("cBundlename", ''))) STORED);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundleid" uuid, "nSectionid" uuid,
  "cFilename" varchar, "cPath" varchar, "cStatus" varchar DEFAULT 'C', "cTab" varchar, "cPage" varchar, "dIntrestDt" varchar,
  "dCreateDt" timestamp DEFAULT now(), "ZnBundledetailid" int,
  sorted_tab text GENERATED ALWAYS AS (lower("cTab")) STORED,
  tsv_filename tsvector GENERATED ALWAYS AS (to_tsvector('simple', COALESCE("cFilename", ''))) STORED);
CREATE TABLE "BDAttributes"  ("nBundledetailid" uuid, "cIsPaginate" boolean, "nPtaskid" uuid);
CREATE TABLE "Paginationtask" ("nPtaskid" uuid, "nQPtaskid" uuid, "cStatus" char(1));
CREATE TABLE "OcrJob"        ("nBundledetailid" uuid, "cStatus" varchar, "cRepaginate" varchar);
CREATE TABLE "ProcessRun"    ("nProcessid" uuid DEFAULT gen_random_uuid(), "cKind" varchar, "nCaseid" uuid, "cStatus" varchar);
CREATE TABLE "FactMaster"    ("nFSid" uuid DEFAULT gen_random_uuid(), "nBundledetailid" uuid);
CREATE TABLE "HyperLink"     ("nHid" uuid DEFAULT gen_random_uuid(), "nBundledetailid" uuid);

-- the live file-count triggers (bodies as on production 2026-12-16)
CREATE FUNCTION t_filecount() RETURNS trigger LANGUAGE plpgsql AS $f$
DECLARE v_old_b uuid; v_new_b uuid;
BEGIN
  IF (TG_OP = 'INSERT' AND NEW."cStatus" = 'C') THEN v_new_b := NEW."nBundleid";
  ELSIF (TG_OP = 'DELETE' AND OLD."cStatus" = 'C') THEN v_old_b := OLD."nBundleid";
  END IF;
  IF v_old_b IS NOT NULL THEN
    UPDATE "BundleMaster" SET "nFileCount" = "nFileCount" - 1 WHERE "nBundleid" = v_old_b;
    WITH RECURSIVE up AS (SELECT "nBundleid", "nParentBundleid", ARRAY["nBundleid"] AS path, false AS is_cycle
                            FROM "BundleMaster" WHERE "nBundleid" = v_old_b
                          UNION ALL
                          SELECT b."nBundleid", b."nParentBundleid", up.path || b."nBundleid", b."nBundleid" = ANY(up.path)
                            FROM "BundleMaster" b JOIN up ON b."nBundleid" = up."nParentBundleid" WHERE NOT up.is_cycle)
    UPDATE "BundleMaster" bm SET "nFileCountDescendant" = bm."nFileCountDescendant" - 1
      FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;
  IF v_new_b IS NOT NULL THEN
    UPDATE "BundleMaster" SET "nFileCount" = "nFileCount" + 1 WHERE "nBundleid" = v_new_b;
    WITH RECURSIVE up AS (SELECT "nBundleid", "nParentBundleid", ARRAY["nBundleid"] AS path, false AS is_cycle
                            FROM "BundleMaster" WHERE "nBundleid" = v_new_b
                          UNION ALL
                          SELECT b."nBundleid", b."nParentBundleid", up.path || b."nBundleid", b."nBundleid" = ANY(up.path)
                            FROM "BundleMaster" b JOIN up ON b."nBundleid" = up."nParentBundleid" WHERE NOT up.is_cycle)
    UPDATE "BundleMaster" bm SET "nFileCountDescendant" = bm."nFileCountDescendant" + 1
      FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;
  RETURN COALESCE(NEW, OLD);
END $f$;
CREATE FUNCTION t_delete_cascade() RETURNS trigger LANGUAGE plpgsql AS $f$
BEGIN
  IF OLD."nParentBundleid" IS NOT NULL AND OLD."nFileCountDescendant" > 0 THEN
    WITH RECURSIVE up AS (SELECT "nBundleid", "nParentBundleid", ARRAY["nBundleid"] AS path, false AS is_cycle
                            FROM "BundleMaster" WHERE "nBundleid" = OLD."nParentBundleid"
                          UNION ALL
                          SELECT b."nBundleid", b."nParentBundleid", up.path || b."nBundleid", b."nBundleid" = ANY(up.path)
                            FROM "BundleMaster" b JOIN up ON b."nBundleid" = up."nParentBundleid" WHERE NOT up.is_cycle)
    UPDATE "BundleMaster" bm SET "nFileCountDescendant" = bm."nFileCountDescendant" - OLD."nFileCountDescendant"
      FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;
  RETURN OLD;
END $f$;
-- the live folder insert trigger's INSERT branch (fn_bundle_parent_move): depth from the parent
CREATE FUNCTION t_parent_move() RETURNS trigger LANGUAGE plpgsql AS $f$
DECLARE v_new_depth int;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW."nParentBundleid" IS NULL THEN NEW."nHierarchyDepth" := 0;
    ELSE
      SELECT "nHierarchyDepth" + 1 INTO v_new_depth FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid";
      NEW."nHierarchyDepth" := COALESCE(v_new_depth, 0);
    END IF;
  END IF;
  RETURN NEW;
END $f$;
CREATE TRIGGER trg_bundlemaster_parent_move BEFORE INSERT OR UPDATE OF "nParentBundleid" ON "BundleMaster" FOR EACH ROW EXECUTE FUNCTION t_parent_move();
CREATE TRIGGER trg_bundledetail_filecount AFTER INSERT OR DELETE ON "BundleDetail" FOR EACH ROW EXECUTE FUNCTION t_filecount();
CREATE TRIGGER trg_bundlemaster_delete_cascade AFTER DELETE ON "BundleMaster" FOR EACH ROW EXECUTE FUNCTION t_delete_cascade();

-- id helper: u('d1') = 00000000-0000-0000-0000-0000000000d1
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;

-- users: 1 super admin; 2 case admin of ca; 3 ordinary member of ca; 4 inactive case admin of ca; 5 case admin of cb
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false), (u('4'), false), (u('5'), false);
INSERT INTO "TeamRelation" VALUES (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), u('11'), 'A'), (u('ca'), u('4'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D'),
  (u('cb'), u('5'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A');
-- sections of ca: 51 Master Bundle, 52 Generic, 53 Core Bundle, 54 a private kind; 59 is in case cb
INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder", "cFoldertype") VALUES
  (u('51'), u('ca'), 'Master Bundle', 'MB'), (u('52'), u('ca'), 'Generic', 'M'), (u('53'), u('ca'), 'Core', 'CO'),
  (u('54'), u('ca'), 'Private', 'TS'), (u('59'), u('cb'), 'Other case', 'M');
-- folders. 52: f1 > f2 > f3, f4. 53: fc hangs under f1 (cross-section link, must survive), f5 (OCR running),
-- f6 (paginating). 51: m1. 59: e9.
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('f1'), u('52'), NULL,   'Pleadings', 'P'), (u('f2'), u('52'), u('f1'), 'Exhibits', 'E'),
  (u('f3'), u('52'), u('f2'), 'Deep', NULL),     (u('f4'), u('52'), NULL,   'Other', NULL),
  (u('fc'), u('53'), u('f1'), 'Linked', NULL),   (u('f5'), u('53'), NULL,   'OCR busy', NULL),
  (u('f6'), u('53'), NULL,   'Paginating', NULL), (u('a1'), u('51'), NULL,   'Master', NULL),
  (u('e9'), u('59'), NULL,   'Other case', NULL);
-- files (the trigger keeps the folder counts)
INSERT INTO "BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus", "cTab", "dIntrestDt", "ZnBundledetailid") VALUES
  (u('d1'), NULL,    u('52'), 'One.pdf',    'doc/ca/1.pdf', 'C', 'T1', '01/02/2024', 101),
  (u('d2'), u('f1'), u('52'), 'Two.pdf',    'doc/ca/2.pdf', 'C', 'T2', NULL, 102),
  (u('d3'), u('f3'), u('52'), 'Three.pdf',  'doc/ca/3.pdf', 'C', NULL, NULL, 103),
  (u('d4'), u('f4'), u('52'), 'Four.pdf',   'doc/ca/4.pdf', 'F', NULL, NULL, 104),
  (u('d5'), u('e9'), u('59'), 'Five.pdf',   'doc/cb/5.pdf', 'C', NULL, NULL, 105),
  (u('d6'), u('a1'), u('51'), 'Master.pdf', 'doc/ca/6.pdf', 'C', NULL, NULL, 106),
  (u('d7'), u('fc'), u('53'), 'Linked.pdf', 'doc/ca/7.pdf', 'C', NULL, NULL, 107),
  (u('d8'), u('f5'), u('53'), 'Ocr.pdf',    'doc/ca/8.pdf', 'C', NULL, NULL, 108),
  (u('d9'), u('f6'), u('53'), 'Pag.pdf',    'doc/ca/9.pdf', 'C', NULL, NULL, 109),
  (u('de'), NULL,    u('53'), 'Upload.pdf', 'doc/ca/q.pdf', 'P', NULL, NULL, 110);
INSERT INTO "OcrJob" VALUES (u('d8'), 'running', NULL), (u('d2'), 'done', 'done');
-- d9: paginating (flag with its task open); d4: a leftover flag of a finished task, which must not block
INSERT INTO "Paginationtask" VALUES (u('a5'), NULL, 'P'), (u('a6'), NULL, 'C');
INSERT INTO "BDAttributes" VALUES (u('d9'), true, u('a5')), (u('d2'), false, NULL), (u('d4'), true, u('a6'));
INSERT INTO "FactMaster" ("nBundledetailid") VALUES (u('d2')), (u('d2')), (u('d3')), (u('d6'));
INSERT INTO "HyperLink" ("nBundledetailid") VALUES (u('d2')), (u('d1'));

\i :fn

-- one call, its row as jsonb
CREATE FUNCTION t_call(fn text, params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE c refcursor := 't_cursor'; rec record;
BEGIN
  EXECUTE format('SELECT %I($1, $2)', fn) USING params::json, c;
  FETCH c INTO rec;
  CLOSE c;
  RETURN to_jsonb(rec);
END $$;
CREATE FUNCTION t_check(ok boolean, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF ok IS NOT TRUE THEN RAISE EXCEPTION 'CHECK FAILED: %', what; END IF; END $$;
-- a call that must be refused with this sentence (start of it)
CREATE FUNCTION t_refused(params jsonb, sentence text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r jsonb := t_call('et_docdel', params);
BEGIN
  PERFORM t_check((r ->> 'msg')::int = -1 AND (r ->> 'value') LIKE sentence || '%',
                  format('refused "%s" for %s, got %s', sentence, params, r));
END $$;

CREATE TABLE t_before AS SELECT * FROM "BundleDetail";
CREATE TABLE t_before_folders AS SELECT * FROM "BundleMaster";
CREATE TABLE t_before_sections AS SELECT * FROM "SectionMaster";

DO $$
DECLARE r jsonb; del uuid; ca uuid := u('ca');
BEGIN
  -- who may delete
  PERFORM t_refused(jsonb_build_object('nMasterid', u('3'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f1'))), 'Case Admin rights required');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('4'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f1'))), 'Case Admin rights required');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('5'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f1'))), 'Case Admin rights required');
  PERFORM t_refused(jsonb_build_object('nMasterid', NULL, 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f1'))), 'The case or the user is missing');
  -- the request itself
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', '["not an id"]'::jsonb), 'The request is not valid');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('d1')), 'cMode', 'drop'), 'The request is not valid');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca), 'Pick between 1 and 500');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('d1'), u('d1'))), 'The same item is listed more than once');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'cMode', 'apply', 'jFiles', jsonb_build_array(u('d1'))), 'The request is not valid');
  -- ids of another case, named as this case or as the other one
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('d1'), u('d5'))), '1 of the picked items are not in this case');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('e9'))), '1 of the picked items are not in this case');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jSections', jsonb_build_array(u('59'))), '1 of the picked items are not in this case');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('cb'), 'jFiles', jsonb_build_array(u('d5'))), 'Case Admin rights required');
  -- sections that are never deleted here
  PERFORM t_refused(jsonb_build_object('nMasterid', u('1'), 'nCaseid', ca, 'jSections', jsonb_build_array(u('51'))), 'The Master Bundle section cannot be deleted');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('1'), 'nCaseid', ca, 'jSections', jsonb_build_array(u('54'))), 'This kind of section cannot be deleted here');
  -- work still running on a file in scope
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f5'))), '1 file(s) are in an OCR run');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f6'))), '1 file(s) are being paginated');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('de'))), '1 file(s) are still being uploaded or converted');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('1'), 'nCaseid', ca, 'jSections', jsonb_build_array(u('53'))), '1 file(s) are still being uploaded or converted');
  INSERT INTO "ProcessRun" ("cKind", "nCaseid", "cStatus") VALUES ('hyperlink', ca, 'running');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('d1'))), 'Auto-hyperlink is running in this case');
  UPDATE "ProcessRun" SET "cStatus" = 'done';
  INSERT INTO "ProcessRun" ("cKind", "nCaseid", "cStatus") VALUES ('pagination', ca, 'waiting'), ('pagination', u('cb'), 'running');
  PERFORM t_refused(jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('d1'))), 'Pagination is running in this case');
  UPDATE "ProcessRun" SET "cStatus" = 'done' WHERE "nCaseid" = ca;
  -- a run in another case and a leftover pagination flag do not block
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f4'))));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nFiles')::int = 1, format('leftover flag does not block: %s', r));
  -- a refusal changed nothing
  PERFORM t_check((SELECT count(*) FROM "DeletedItem") = 0, 'no archive row after refusals');
  PERFORM t_check((SELECT count(*) FROM "BundleDetail") = 10 AND (SELECT count(*) FROM "BundleMaster") = 9, 'nothing removed after refusals');

  -- preview of folder f1: f1 > f2 > f3 (fc is in another section and stays), files d2 and d3, 3 Marks, 1 link
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f1'))));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nSections')::int = 0 AND (r ->> 'nFolders')::int = 3
                  AND (r ->> 'nFiles')::int = 2 AND (r ->> 'nMarks')::int = 3 AND (r ->> 'nLinks')::int = 1
                  AND r -> 'jNames' = '["Pleadings"]'::jsonb, format('preview f1: %s', r));
  -- preview of section 52 as the super admin: 4 folders, 4 files (d4 failed upload too), 3 Marks, 2 links
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('1'), 'nCaseid', ca, 'jSections', jsonb_build_array(u('52'))));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nSections')::int = 1 AND (r ->> 'nFolders')::int = 4
                  AND (r ->> 'nFiles')::int = 4 AND (r ->> 'nMarks')::int = 3 AND (r ->> 'nLinks')::int = 2, format('preview 52: %s', r));
  -- a file picked inside a picked folder is counted once
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFolders', jsonb_build_array(u('f1')), 'jFiles', jsonb_build_array(u('d3'))));
  PERFORM t_check((r ->> 'nFiles')::int = 2 AND (r ->> 'nFolders')::int = 3, format('overlap counted once: %s', r));
  -- files in the Master Bundle section can be deleted (only the section itself cannot)
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'jFiles', jsonb_build_array(u('d6'))));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nFiles')::int = 1, format('MB file preview: %s', r));
  PERFORM t_check((SELECT count(*) FROM "DeletedItem") = 0 AND (SELECT count(*) FROM "BundleDetail") = 10, 'preview changes nothing');

  -- apply with counts that no longer match: nothing happens, the new counts come back
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'cMode', 'apply', 'jFolders', jsonb_build_array(u('f1')),
                                              'nSections', 0, 'nFolders', 3, 'nFiles', 1));
  PERFORM t_check((r ->> 'msg')::int = 2 AND (r ->> 'nFiles')::int = 2, format('stale counts: %s', r));
  PERFORM t_check((SELECT count(*) FROM "DeletedItem") = 0 AND (SELECT count(*) FROM "BundleDetail") = 10, 'stale apply changes nothing');

  -- apply folder f1 as the case admin
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'cMode', 'apply', 'jFolders', jsonb_build_array(u('f1')),
                                              'nSections', 0, 'nFolders', 3, 'nFiles', 2));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nFolders')::int = 3 AND (r ->> 'nFiles')::int = 2 AND r ->> 'nDeleteid' IS NOT NULL, format('apply f1: %s', r));
  del := (r ->> 'nDeleteid')::uuid;
  PERFORM t_check(NOT EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nBundleid" IN (u('f1'), u('f2'), u('f3'))), 'f1 tree removed');
  PERFORM t_check(NOT EXISTS (SELECT 1 FROM "BundleDetail" WHERE "nBundledetailid" IN (u('d2'), u('d3'))), 'd2 d3 removed');
  PERFORM t_check(EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nBundleid" = u('fc')) AND EXISTS (SELECT 1 FROM "BundleDetail" WHERE "nBundledetailid" = u('d7')), 'other section kept');
  PERFORM t_check((SELECT count(*) FROM "BundleDetail") = 8 AND (SELECT count(*) FROM "BundleMaster") = 6, 'only the f1 tree removed');
  PERFORM t_check((SELECT count(*) FROM "DeletedItem" WHERE "nDeleteid" = del) = 5
                  AND (SELECT count(*) FROM "DeletedItem" WHERE "nDeleteid" = del AND "cKind" = 'folder') = 3
                  AND (SELECT count(*) FROM "DeletedItem" WHERE "nDeleteid" = del AND "cKind" = 'file') = 2
                  AND NOT EXISTS (SELECT 1 FROM "DeletedItem" WHERE "nDeleteid" = del AND ("nUserid" <> u('2') OR "nCaseid" <> ca OR "dRestoreDt" IS NOT NULL)),
                  'archive rows: 3 folders, 2 files, who, case');
  PERFORM t_check((SELECT "jRow" ->> 'cPath' FROM "DeletedItem" WHERE "nItemid" = u('d2')) = 'doc/ca/2.pdf', 'archive keeps the stored path');
  PERFORM t_check((SELECT count(*) FROM "FactMaster") = 4 AND (SELECT count(*) FROM "HyperLink") = 2 AND (SELECT count(*) FROM "OcrJob") = 2, 'Marks, links, OCR history left in place');

  -- restore: only a super admin; puts the rows back exactly, counts included
  r := t_call('et_docdel_restore', jsonb_build_object('nMasterid', u('2'), 'nDeleteid', del));
  PERFORM t_check((r ->> 'msg')::int = -1 AND r ->> 'value' LIKE 'Super admin rights required%', format('restore by case admin: %s', r));
  r := t_call('et_docdel_restore', jsonb_build_object('nMasterid', u('1'), 'nDeleteid', u('ff')));
  PERFORM t_check((r ->> 'msg')::int = -1 AND r ->> 'value' LIKE 'Nothing to restore%', format('restore unknown: %s', r));
  r := t_call('et_docdel_restore', jsonb_build_object('nMasterid', u('1'), 'nDeleteid', del));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nFolders')::int = 3 AND (r ->> 'nFiles')::int = 2, format('restore: %s', r));
  PERFORM t_check(NOT EXISTS (SELECT * FROM t_before EXCEPT SELECT * FROM "BundleDetail")
                  AND NOT EXISTS (SELECT * FROM "BundleDetail" EXCEPT SELECT * FROM t_before), 'files back exactly');
  PERFORM t_check((SELECT "nFileCountDescendant" FROM t_before_folders WHERE "nBundleid" = u('f1')) = 3, 'fixture: f1 counts d2, d3 and d7 of fc');
  PERFORM t_check(NOT EXISTS (SELECT * FROM t_before_folders EXCEPT SELECT * FROM "BundleMaster")
                  AND NOT EXISTS (SELECT * FROM "BundleMaster" EXCEPT SELECT * FROM t_before_folders), 'folders back exactly, depth and file counts too');
  PERFORM t_check(NOT EXISTS (SELECT 1 FROM "DeletedItem" WHERE "nDeleteid" = del AND ("dRestoreDt" IS NULL OR "nRestoreUserid" <> u('1'))), 'restore recorded');
  r := t_call('et_docdel_restore', jsonb_build_object('nMasterid', u('1'), 'nDeleteid', del));
  PERFORM t_check((r ->> 'msg')::int = -1 AND r ->> 'value' LIKE 'This delete has been restored already%', format('restore twice: %s', r));

  -- apply section 52 as the super admin: the section, its 4 folders and 4 files
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('1'), 'nCaseid', ca, 'cMode', 'apply', 'jSections', jsonb_build_array(u('52')),
                                              'nSections', 1, 'nFolders', 4, 'nFiles', 4));
  PERFORM t_check((r ->> 'msg')::int = 1, format('apply 52: %s', r));
  del := (r ->> 'nDeleteid')::uuid;
  PERFORM t_check(NOT EXISTS (SELECT 1 FROM "SectionMaster" WHERE "nSectionid" = u('52'))
                  AND NOT EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nSectionid" = u('52'))
                  AND NOT EXISTS (SELECT 1 FROM "BundleDetail" WHERE "nSectionid" = u('52')), 'section 52 removed with its contents');
  PERFORM t_check((SELECT count(*) FROM "SectionMaster") = 4 AND (SELECT count(*) FROM "BundleDetail") = 6, 'other sections kept');
  PERFORM t_check((SELECT count(*) FROM "DeletedItem" WHERE "nDeleteid" = del) = 9, 'archive: 1 section, 4 folders, 4 files');
  -- a file of the section cannot be restored alone into a section that is gone; the whole delete restores
  r := t_call('et_docdel_restore', jsonb_build_object('nMasterid', u('1'), 'nDeleteid', del));
  PERFORM t_check((r ->> 'msg')::int = 1 AND (r ->> 'nSections')::int = 1, format('restore 52: %s', r));
  PERFORM t_check(NOT EXISTS (SELECT * FROM t_before EXCEPT SELECT * FROM "BundleDetail")
                  AND NOT EXISTS (SELECT * FROM "BundleDetail" EXCEPT SELECT * FROM t_before)
                  AND NOT EXISTS (SELECT * FROM t_before_folders EXCEPT SELECT * FROM "BundleMaster")
                  AND NOT EXISTS (SELECT * FROM "BundleMaster" EXCEPT SELECT * FROM t_before_folders)
                  AND NOT EXISTS (SELECT * FROM t_before_sections EXCEPT SELECT * FROM "SectionMaster")
                  AND NOT EXISTS (SELECT * FROM "SectionMaster" EXCEPT SELECT * FROM t_before_sections), 'everything back exactly');

  -- a restore refuses when an item exists again, and changes nothing
  r := t_call('et_docdel', jsonb_build_object('nMasterid', u('2'), 'nCaseid', ca, 'cMode', 'apply', 'jFiles', jsonb_build_array(u('d1')),
                                              'nSections', 0, 'nFolders', 0, 'nFiles', 1));
  del := (r ->> 'nDeleteid')::uuid;
  INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "cFilename") VALUES (u('d1'), u('52'), 'Someone else');
  r := t_call('et_docdel_restore', jsonb_build_object('nMasterid', u('1'), 'nDeleteid', del));
  PERFORM t_check((r ->> 'msg')::int = -1 AND r ->> 'value' LIKE 'Some of the items exist again%', format('restore clash: %s', r));
  PERFORM t_check((SELECT "cFilename" FROM "BundleDetail" WHERE "nBundledetailid" = u('d1')) = 'Someone else', 'clash changed nothing');
END $$;

\i :rollback
DO $$
BEGIN
  PERFORM t_check(to_regprocedure('et_docdel(json, refcursor)') IS NULL AND to_regprocedure('et_docdel_restore(json, refcursor)') IS NULL, 'rollback drops the functions');
  PERFORM t_check(to_regclass('"DeletedItem"') IS NOT NULL, 'rollback keeps an archive that holds rows');
END $$;
\i :fn
DO $$ BEGIN PERFORM t_check(to_regprocedure('et_docdel(json, refcursor)') IS NOT NULL, 're-apply after rollback'); END $$;

SELECT 'ALL CHECKS PASSED';
