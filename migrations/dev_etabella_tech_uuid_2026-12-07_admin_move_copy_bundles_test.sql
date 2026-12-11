-- Test for dev_etabella_tech_uuid_2026-12-07_admin_move_bundles.sql and ..._admin_copy_bundles.sql.
-- THROWAWAY DATABASE ONLY: it creates its own minimal tables. Never run it against a shared or live database.
--
--   psql -v ON_ERROR_STOP=1 -v move=<path>/..._admin_move_bundles.sql -v copy=<path>/..._admin_copy_bundles.sql -f <this file>
--
-- Table shapes = the columns the functions read or write. Every check raises on failure; the last line printed is
-- "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nSectionid" uuid, "cBundlename" varchar(250),
  "nParentBundleid" uuid, "cBundletag" varchar(50), "dCreateDt" timestamp DEFAULT now(), "nCreateId" uuid,
  "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundleid" uuid, "nSectionid" uuid,
  "cFilename" varchar, "cPath" varchar, "dCreateDt" timestamp, "nCreateId" uuid, "cStatus" varchar, "cIsindex" boolean,
  "cPage" varchar, "cFilesize" varchar, "cFiletype" varchar, "dIntrestDt" varchar, "cDesc" varchar, "cAuthor" varchar,
  "cTab" varchar, "cExhibitno" varchar, "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "BDAttributes"  ("nBDAid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid, "cPageposition" varchar,
  "nStartfrom" int, "jPagination" jsonb, "cDescription" varchar, "cIsPaginate" boolean, pagerotation jsonb, "nRotate" int,
  "bIsconvert" boolean, "nEStatus" int, "cFVer" varchar);
CREATE TABLE "BDPermission"  ("nBDPid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid, "nTRid" uuid, "nUserid" uuid);
CREATE TABLE "BMPermission"  ("nBMPid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundleid" uuid, "nTRid" uuid, "nUserid" uuid);
CREATE TABLE "CopyFileLog"   ("nCLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBatchid" int, "cPath" varchar, "cNewPath" varchar,
  "dCreateDt" timestamp, "nBDid" uuid, "nBDnewid" uuid, "nBundleid" uuid);

-- id helper: u('d1') = 00000000-0000-0000-0000-0000000000d1
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;

-- users: 1 super admin, 2 case admin of case ca, 3 ordinary member, 4 inactive case admin; 7 and 8 are denied users
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false), (u('4'), false);
INSERT INTO "TeamRelation" VALUES (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), u('11'), 'A'), (u('ca'), u('4'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D');
-- sections: 51, 52 in case ca; 59 in case cb
INSERT INTO "SectionMaster" VALUES (u('51'), u('ca')), (u('52'), u('ca')), (u('59'), u('cb'));
-- folders in 51: f1 > f2 > f3, and g (denied to user 7); x in case cb
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "cBundlename", "nParentBundleid", "cBundletag") VALUES
  (u('f1'), u('51'), 'Pleadings', NULL, 'P'), (u('f2'), u('51'), 'Exhibits', u('f1'), 'E'),
  (u('f3'), u('51'), 'Deep', u('f2'), NULL), (u('a9'), u('51'), 'Locked', NULL, NULL), (u('e9'), u('59'), 'Other case', NULL, NULL);
INSERT INTO "BMPermission" ("nBundleid", "nTRid", "nUserid") VALUES (u('a9'), u('77'), u('7'));
-- documents
INSERT INTO "BundleDetail" ("nBundledetailid", "nBundleid", "nSectionid", "cFilename", "cPath", "cStatus", "cTab", "cExhibitno", "cDesc") VALUES
  (u('d1'), NULL,   u('51'), 'One.pdf',    'doc/caseca/dc_1.pdf',     'C', 'T1', 'X1', 'first'),
  (u('d2'), u('f1'), u('51'), 'Two.pdf',    'doc/caseca/dc_2.pdf',     'C', 'T2', NULL, NULL),
  (u('d3'), u('f3'), u('51'), 'Three.pdf',  'doc/caseca/dc_3.pdf',     'C', NULL, NULL, NULL),
  (u('d4'), u('f2'), u('51'), 'Gone.pdf',   'doc/caseca/dc_4.pdf',     'D', NULL, NULL, NULL),
  (u('d5'), NULL,   u('59'), 'Five.pdf',   'doc/casecb/dc_5.pdf',     'C', NULL, NULL, NULL),
  (u('d7'), u('a9'), u('51'), 'Secret.pdf', 'doc/caseca/dc_7.pdf',     'C', NULL, NULL, NULL),
  (u('d8'), NULL,   u('52'), 'ONE.pdf ',   'doc/caseca/dc_8.pdf',     'C', NULL, NULL, NULL),
  (u('da'), NULL,   u('51'), 'Multi.pdf',  'doc/a.b/c.d.pdf',         'C', NULL, NULL, NULL),
  (u('db'), NULL,   u('51'), 'Plain',      'doc/caseca/noext',        'C', NULL, NULL, NULL);
INSERT INTO "BDAttributes" ("nBundledetailid", "cDescription", "nRotate", "cFVer") VALUES (u('d2'), 'two', 90, 'v2');
INSERT INTO "BDPermission" ("nBundledetailid", "nTRid", "nUserid") VALUES (u('d2'), u('88'), u('8'));

\i :move
\i :copy

CREATE FUNCTION t_call(fn text, params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  IF fn = 'move' THEN cur := public.et_admin_move_bundles(params::json, 'c');
  ELSE cur := public.et_admin_copy_bundles(params::json, 'c'); END IF;
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
-- request as coreapi sends it: the arrays as JSON strings
CREATE FUNCTION t_req(usr text, folders text[], files text[], sec text, folder text DEFAULT NULL, cas text DEFAULT 'ca') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nMasterid', u(usr), 'nCaseid', u(cas), 'nToSectionid', u(sec),
    'nToBundleid', CASE WHEN folder IS NULL THEN NULL ELSE u(folder) END,
    'jFolders', (SELECT COALESCE(jsonb_agg(u(x)), '[]') FROM unnest(folders) x)::text,
    'jFiles', (SELECT COALESCE(jsonb_agg(u(x)), '[]') FROM unnest(files) x)::text)
$$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, got;
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected %, got %', what, want, got; END IF;
END $$;
-- where a document / folder is: section-last2 / folder-last2 (or "-")
CREATE FUNCTION t_doc(id text) RETURNS text LANGUAGE sql AS $$
  SELECT right("nSectionid"::text, 2) || '/' || COALESCE(right("nBundleid"::text, 2), '-') FROM "BundleDetail" WHERE "nBundledetailid" = u(id) $$;
CREATE FUNCTION t_dir(id text) RETURNS text LANGUAGE sql AS $$
  SELECT right("nSectionid"::text, 2) || '/' || COALESCE(right("nParentBundleid"::text, 2), '-') FROM "BundleMaster" WHERE "nBundleid" = u(id) $$;
CREATE FUNCTION t_fp() RETURNS text LANGUAGE sql AS $$
  SELECT md5(COALESCE((SELECT string_agg(t::text, '' ORDER BY t::text) FROM "BundleDetail" t), '') ||
             COALESCE((SELECT string_agg(t::text, '' ORDER BY t::text) FROM "BundleMaster" t), '') ||
             COALESCE((SELECT string_agg(t::text, '' ORDER BY t::text) FROM "BDPermission" t), '') ||
             COALESCE((SELECT string_agg(t::text, '' ORDER BY t::text) FROM "BMPermission" t), '')) $$;

DO $$
DECLARE r jsonb; before text;
BEGIN
  before := t_fp();

  -- ---------------------------------------------------------------- refusals (both functions), nothing written
  FOR i IN 1..2 LOOP
    DECLARE fn text := CASE i WHEN 1 THEN 'move' ELSE 'copy' END;
    BEGIN
      PERFORM t_expect(t_call(fn, t_req('3', '{}', '{d1}', '52')), -1, 'Case Admin rights required.');
      PERFORM t_expect(t_call(fn, t_req('4', '{}', '{d1}', '52')), -1, 'Case Admin rights required.');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d1}', '59')), -1, 'The destination is not in this case.');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d1}', '51', 'e9')), -1, 'The destination folder is not in this case.');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d1}', '52', 'f1')), -1, 'The destination folder is not in this case.');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{}', '52')), -1, 'Pick between 1 and 500%');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d1,d1}', '52')), -1, 'The same file or folder is listed more than once.');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d5}', '52')), -1, '1 file(s) or folder(s) are not in this case.%');
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d4}', '52')), -1, '1 file(s) or folder(s) are not in this case.%');
      PERFORM t_expect(t_call(fn, t_req('2', '{e9}', '{}', '52')), -1, '1 file(s) or folder(s) are not in this case.%');
      PERFORM t_expect(t_call(fn, t_req('2', '{f1}', '{}', '51', 'f3')), -1, 'A folder cannot be % into itself or into one of its own folders.');
      PERFORM t_expect(t_call(fn, t_req('2', '{f1}', '{}', '51', 'f1')), -1, 'A folder cannot be % into itself or into one of its own folders.');
      -- same name, any letter case and spaces: d8 'ONE.pdf ' is at the top of 52
      PERFORM t_expect(t_call(fn, t_req('2', '{}', '{d1}', '52')), -1, 'The destination already has something of the same name: One.pdf. Rename it first.');
      PERFORM t_expect(t_call(fn, '{"nMasterid":"x"}'), -1, 'The request is not valid.');
      PERFORM t_expect(t_call(fn, jsonb_set(t_req('2', '{}', '{d1}', '52'), '{jFiles}', '"{1,2}"')), -1, 'The request is not valid.');
    END;
  END LOOP;
  PERFORM t_expect(t_call('move', t_req('2', '{}', '{d1}', '51')), -1, 'They are already in that folder.');
  PERFORM t_expect(t_call('copy', t_req('2', '{}', '{d1}', '51')), -1, 'The destination already has something of the same name: One.pdf.%');
  PERFORM t_same(t_fp(), before, 'refusals wrote nothing');

  -- ---------------------------------------------------------------- move: folder tree + a file out of a locked folder
  -- d2 sits in f1, so picking it with f1 just moves it along; d7 leaves Locked (denied to user 7)
  r := t_call('move', t_req('2', '{f1}', '{d2,d7}', '52'));
  PERFORM t_expect(r, 1, 'Moved');
  PERFORM t_same(r ->> 'nFolders', '1', 'moved top folders');
  PERFORM t_same(r ->> 'nFiles', '1', 'moved top files');
  PERFORM t_same(t_dir('f1') || ' ' || t_dir('f2') || ' ' || t_dir('f3'), '52/- 52/f1 52/f2', 'tree after move (all in section 52)');
  PERFORM t_same(t_doc('d2') || ' ' || t_doc('d3') || ' ' || t_doc('d4') || ' ' || t_doc('d7'), '52/f1 52/f3 52/f2 52/-', 'documents after move');
  PERFORM t_same((SELECT count(*)::text FROM "BDPermission" WHERE "nBundledetailid" = u('d7') AND "nUserid" = u('7')), '1', 'd7 stays denied to user 7');
  PERFORM t_same((SELECT string_agg(e ->> 'cKind' || ':' || right(e ->> 'id', 2) || '<' || right(e ->> 'nFromSectionid', 2) || '/' || COALESCE(right(e ->> 'nFromBundleid', 2), '-'), ' ' ORDER BY e ->> 'id')
                    FROM jsonb_array_elements(r -> 'jMoved') e), 'file:d7<51/a9 folder:f1<51/-', 'where they came from');

  -- Undo = move back, and a file moved into a locked folder gets its denial
  r := t_call('move', t_req('2', '{}', '{d7}', '51', 'a9'));
  PERFORM t_expect(r, 1, 'Moved');
  PERFORM t_same(t_doc('d7'), '51/a9', 'd7 back');
  r := t_call('move', jsonb_set(jsonb_set(t_req('1', '{}', '{}', '51', 'a9'), '{jFiles}', jsonb_build_array(u('db'))), '{jFolders}', '[]'));
  PERFORM t_expect(r, 1, 'Moved');
  PERFORM t_same((SELECT count(*)::text FROM "BDPermission" WHERE "nBundledetailid" = u('db') AND "nUserid" = u('7')), '1', 'db denied to 7 in Locked');
  -- a folder moved into Locked: the whole tree gets the denial
  r := t_call('move', t_req('2', '{f2}', '{}', '51', 'a9'));
  PERFORM t_expect(r, 1, 'Moved');
  PERFORM t_same(t_dir('f2') || ' ' || t_dir('f3') || ' ' || t_doc('d3'), '51/a9 51/f2 51/f3', 'f2 tree into Locked, back in 51');
  PERFORM t_same((SELECT string_agg(right("nBundleid"::text, 2), ',' ORDER BY "nBundleid") FROM "BMPermission" WHERE "nUserid" = u('7')), 'a9,f2,f3', 'tree denied to 7');

  -- ---------------------------------------------------------------- copy: f1 (now in 52, holds d2) + d1 + da into Locked
  before := (SELECT count(*)::text FROM "BundleDetail");
  r := t_call('copy', t_req('1', '{f1}', '{d1,da}', '51', 'a9'));
  PERFORM t_expect(r, 1, 'Copied');
  PERFORM t_same(r ->> 'nFolders', '1', 'copied folders (f1 only: f2 moved out)');
  PERFORM t_same(r ->> 'nFiles', '3', 'copied files');
  PERFORM t_same((SELECT count(*)::text FROM "BundleDetail"), (before::int + 3)::text, 'three new rows');
  PERFORM t_same((SELECT right("nSectionid"::text, 2) || '/' || right("nParentBundleid"::text, 2) || ' ' || "cBundlename" || ' ' || "cBundletag"
                    FROM "BundleMaster" WHERE "nBundleid" = ((r -> 'newBids') ->> 0)::uuid), '51/a9 Pleadings P', 'folder copy');
  -- copies: same name, new path next to the original, no tab / exhibit, description kept
  PERFORM t_same((SELECT string_agg("cFilename" || '|' || replace("cPath", "nBundledetailid"::text, 'ID') || '|' || COALESCE("cTab", '∅') || '|' || COALESCE("cExhibitno", '∅') || '|' || COALESCE("cDesc", '∅'), ' ; ' ORDER BY "cFilename")
                    FROM "BundleDetail" WHERE "nBundledetailid" = ANY (SELECT jsonb_array_elements_text(r -> 'newBDids')::uuid)),
                 'Multi.pdf|doc/a.b/c.d_ID.pdf|∅|∅|∅ ; One.pdf|doc/caseca/dc_1_ID.pdf|∅|∅|first ; Two.pdf|doc/caseca/dc_2_ID.pdf|∅|∅|∅', 'copied documents');
  -- the copy of d2 sits in the copy of f1, keeps d2's attributes and its denial of user 8; all copies denied to 7
  PERFORM t_same((SELECT right(d."nBundleid"::text, 12) = right(((r -> 'newBids') ->> 0), 12) AND a."nRotate" = 90 AND a."cDescription" = 'two' AND a."cFVer" IS NULL
                    FROM "BundleDetail" d JOIN "BDAttributes" a ON a."nBundledetailid" = d."nBundledetailid"
                   WHERE d."nBundledetailid" = ANY (SELECT jsonb_array_elements_text(r -> 'newBDids')::uuid) AND d."cFilename" = 'Two.pdf')::text, 'true', 'copy of d2');
  PERFORM t_same((SELECT count(*)::text FROM "BDPermission" WHERE "nUserid" = u('8') AND "nBundledetailid" = ANY (SELECT jsonb_array_elements_text(r -> 'newBDids')::uuid)), '1', 'user 8 denial copied');
  PERFORM t_same((SELECT count(*)::text FROM "BDPermission" WHERE "nUserid" = u('7') AND "nBundledetailid" = ANY (SELECT jsonb_array_elements_text(r -> 'newBDids')::uuid)), '3', 'copies in Locked denied to 7');
  PERFORM t_same((SELECT count(*)::text FROM "BMPermission" WHERE "nUserid" = u('7') AND "nBundleid" = ((r -> 'newBids') ->> 0)::uuid), '1', 'folder copy denied to 7');
  -- the queue list and the log
  PERFORM t_same((SELECT string_agg(e ->> 'cPath', ',' ORDER BY e ->> 'cPath') FROM jsonb_array_elements(r -> 'jCopyFiles') e),
                 'doc/a.b/c.d.pdf,doc/caseca/dc_1.pdf,doc/caseca/dc_2.pdf', 'files to copy in storage');
  PERFORM t_same((SELECT string_agg(e ->> 'version', ',') FROM jsonb_array_elements(r -> 'jCopyFiles') e WHERE e ->> 'cPath' = 'doc/caseca/dc_2.pdf'), 'v2', 'version of d2');
  PERFORM t_same((SELECT count(*)::text || '/' || count(DISTINCT "nBatchid")::text FROM "CopyFileLog"), '3/1', 'copy log');
  -- originals untouched
  PERFORM t_same(t_doc('d1') || ' ' || (SELECT "cTab" FROM "BundleDetail" WHERE "nBundledetailid" = u('d1')), '51/- T1', 'original d1');

  -- copying it again into the same place is refused by name; a plain array request works
  PERFORM t_expect(t_call('copy', t_req('1', '{}', '{d1}', '51', 'a9')), -1, 'The destination already has something of the same name: One.pdf.%');
  r := t_call('copy', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nToSectionid', u('52'), 'jFolders', '[]'::jsonb, 'jFiles', jsonb_build_array(u('d3'))));
  PERFORM t_expect(r, 1, 'Copied');
  PERFORM t_same(r ->> 'nFiles', '1', 'plain array copy');
END $$;

\echo ALL CHECKS PASSED
