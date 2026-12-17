-- Test for dev_etabella_tech_uuid_2026-12-14_batch_file_details.sql (the 2026-12-07 checks, then Description, Author,
-- BDAttributes and 3,000 rows). THROWAWAY DATABASE ONLY: it creates its own minimal tables. Never run it against a
-- shared or live database.
--
--   psql -v ON_ERROR_STOP=1 -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_batch_file_details.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED".

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid, "nParentBundleid" uuid, "cBundletag" varchar(50),
  "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50),
  "cFilename" varchar(500), "cExhibitno" varchar(100), "dIntrestDt" varchar(250), "cStatus" text,
  "dUpdateDt" timestamp, "nUpdateId" uuid, "cDesc" varchar(1000), "cAuthor" varchar(250));
CREATE TABLE "BDAttributes" ("nBundledetailid" uuid, "cDescription" text);
CREATE TABLE "Batchlog" ("nBlogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "cFilename" text, "cColumn" text,
  "dCreateDt" timestamp DEFAULT now(), "cStatus" varchar DEFAULT 'P', "dUpdateDt" timestamp, "cBundleids" uuid[],
  "nCaseid" uuid, "nSectionid" uuid, "nCreateId" uuid, "nUpdateid" uuid);
CREATE TABLE "BatchlogDetail" ("nBLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), column_name text, old_value text,
  new_value text, change_time timestamp DEFAULT CURRENT_TIMESTAMP, "isChange" boolean DEFAULT false, "nBlogid" uuid,
  "nBundledetailid" uuid);

-- ids: u('d1') = 00000000-0000-0000-0000-0000000000d1
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;

-- users: 1 super admin, 2 case admin of case ca, 3 ordinary member, 4 inactive case admin
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false), (u('4'), false);
INSERT INTO "TeamRelation" VALUES
  (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), '11111111-1111-1111-1111-111111111111', 'A'),
  (u('ca'), u('4'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'D');
-- sections: a1 in case ca, b1 in case cb
INSERT INTO "SectionMaster" VALUES (u('a1'), u('ca')), (u('b1'), u('cb'));
-- folders: f1 (ref A) and f2 (ref B) in a1, f9 in b1
INSERT INTO "BundleMaster" VALUES (u('f1'), u('a1'), NULL, 'A', NULL, NULL), (u('f2'), u('a1'), NULL, 'B', NULL, NULL),
  (u('f9'), u('b1'), NULL, 'Z', NULL, NULL);
-- documents: d1, d2 in f1; d3 at the top of a1; d4 deleted in f1; d5 in b1; d6 in f2 named like d1
INSERT INTO "BundleDetail" VALUES
  (u('d1'), u('a1'), u('f1'), 'T1', 'One.pdf', 'E-1', '2024-01-02', 'C', NULL, NULL),
  (u('d2'), u('a1'), u('f1'), NULL, 'Two.pdf', NULL, 'N/A', 'C', NULL, NULL),
  (u('d3'), u('a1'), NULL, '', 'Three.pdf', '', NULL, 'C', NULL, NULL),
  (u('d4'), u('a1'), u('f1'), 'OLD', 'Gone.pdf', NULL, NULL, 'D', NULL, NULL),
  (u('d5'), u('b1'), u('f9'), 'B1', 'Five.pdf', NULL, NULL, 'C', NULL, NULL),
  (u('d6'), u('a1'), u('f2'), NULL, 'Six.pdf', NULL, NULL, 'C', NULL, NULL);
UPDATE "BundleDetail" SET "cDesc" = 'Old one', "cAuthor" = 'Ann' WHERE "nBundledetailid" = u('d1');
INSERT INTO "BDAttributes" VALUES (u('d1'), 'Old one'), (u('d2'), NULL);

\i :after

CREATE FUNCTION t_call(params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  cur := public.et_admin_update_bundle_details(params::json, 'c');
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
-- as coreapi sends it: the arrays as JSON strings
CREATE FUNCTION t_req(usr text, files jsonb, folders jsonb DEFAULT '[]', sec text DEFAULT 'a1', cas text DEFAULT 'ca') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nMasterid', u(usr), 'nCaseid', u(cas), 'nSectionid', u(sec), 'jFiles', files::text, 'jFolders', folders::text)
$$;
CREATE FUNCTION t_f(id text, k1 text, v1 text, k2 text DEFAULT NULL, v2 text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('nBundledetailid', u(id))) || jsonb_build_object(k1, v1)
         || CASE WHEN k2 IS NULL THEN '{}'::jsonb ELSE jsonb_build_object(k2, v2) END $$;
CREATE FUNCTION t_state() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT string_agg(right("nBundledetailid"::text, 2) || '=' || concat_ws('|', COALESCE("cTab", '∅'), COALESCE("cFilename", '∅'),
            COALESCE("cExhibitno", '∅'), COALESCE("dIntrestDt", '∅')), ' ' ORDER BY "nBundledetailid") FROM "BundleDetail")
      || ' / ' || (SELECT string_agg(right("nBundleid"::text, 2) || '=' || COALESCE("cBundletag", '∅'), ' ' ORDER BY "nBundleid") FROM "BundleMaster") $$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, got;
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;

DO $$
DECLARE before text := t_state(); r jsonb; one jsonb := jsonb_build_array(t_f('d1', 'cTab', 'X'));
BEGIN
  -- Refusals: nothing changes, nothing is logged.
  PERFORM t_expect(t_call(t_req('3', one)), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call(t_req('4', one)), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d5', 'cTab', 'X')), '[]', 'b1', 'cb')), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d5', 'cTab', 'X')), '[]', 'b1')), -1, 'This section is not in this case.');
  PERFORM t_expect(t_call(jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'jFiles', one::text)), -1, 'The case, the section or the user is missing.');
  PERFORM t_expect(t_call(jsonb_build_object('nMasterid', u('2'), 'nCaseid', 'nope', 'nSectionid', u('a1'))), -1, 'The request is not valid.');
  PERFORM t_expect(t_call(t_req('2', '[]')), -1, 'Send between 1 and 3000 rows at a time.');
  PERFORM t_expect(t_call(t_req('2', (SELECT jsonb_agg(t_f('d1', 'cTab', i::text)) FROM generate_series(1, 3001) i))), -1, 'Send between 1 and 3000 rows at a time.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cDescription', repeat('x', 1001))))), -1, 'Description can have at most 1000 characters.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cAuthor', repeat('x', 251))))), -1, 'Author can have at most 250 characters.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cTab', 'X'), t_f('d1', 'cExhibitno', 'Y')))), -1, 'The same file or folder is listed more than once.');
  PERFORM t_expect(t_call(t_req('2', '[{"cTab":"X"}]')), -1, 'A row of the list has no id.');
  PERFORM t_expect(t_call(t_req('2', '[]', '[{"cBundletag":"X"}]')), -1, 'A row of the list has no id.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cFilename', '  ')))), -1, 'A file name cannot be empty.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cFilename', 'a/b.pdf')))), -1, 'A file name cannot contain / or \\.');  -- \\ = one \ in LIKE
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cTab', repeat('x', 51))))), -1, 'Tab can have at most 50 characters.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cExhibitno', repeat('x', 101))))), -1, 'Exhibit no. can have at most 100 characters.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'dIntrestDt', repeat('x', 251))))), -1, 'Date can have at most 250 characters.%');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cFilename', repeat('x', 501))))), -1, 'Name can have at most 500 characters.%');
  PERFORM t_expect(t_call(t_req('2', '[]', jsonb_build_array(jsonb_build_object('nBundleid', u('f1'), 'cBundletag', repeat('x', 51))))), -1, 'Bundle can have at most 50 characters.%');
  PERFORM t_expect(t_call(t_req('2', '[]', jsonb_build_array(jsonb_build_object('nBundleid', u('f1'), 'cBundletag', ' ')))), -1, 'A folder reference cannot be empty.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cTab', 'X'), t_f('d5', 'cTab', 'Y')))), -1, '1 file(s) are not in this section. Nothing was saved.');
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d4', 'cTab', 'X')))), -1, '1 file(s) are not in this section. Nothing was saved.');
  PERFORM t_expect(t_call(t_req('2', '[]', jsonb_build_array(jsonb_build_object('nBundleid', u('f9'), 'cBundletag', 'Q')))), -1, '1 folder(s) are not in this section. Nothing was saved.');
  -- a name another live file of the same folder has (any case, spaces trimmed)
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d2', 'cFilename', ' one.PDF ')))), -1, 'Another file in the same folder already has this name: one.PDF. Nothing was saved.');
  -- two picked files given the same new name in one folder
  PERFORM t_expect(t_call(t_req('2', jsonb_build_array(t_f('d1', 'cFilename', 'Same.pdf'), t_f('d2', 'cFilename', 'same.pdf')))), -1, 'Another file in the same folder already has this name: %');
  PERFORM t_same(t_state(), before, 'refusals changed nothing');
  PERFORM t_same((SELECT count(*)::text FROM "Batchlog"), '0', 'refusals logged nothing');

  -- Allowed: a swap of names inside a folder is fine (final names are unique); a name used in ANOTHER folder or
  -- section is fine; blank clears exhibit; values are trimmed; a folder reference that does not change is not counted.
  r := t_call(t_req('2', jsonb_build_array(
         t_f('d1', 'cFilename', 'Two.pdf', 'cTab', ' 7 '),
         t_f('d2', 'cFilename', 'One.pdf', 'dIntrestDt', ' 2025-02-03 '),
         t_f('d3', 'cFilename', 'Gone.pdf', 'cExhibitno', 'C-9'),
         t_f('d6', 'cFilename', 'Five.pdf', 'cExhibitno', '')),
         jsonb_build_array(jsonb_build_object('nBundleid', u('f1'), 'cBundletag', ' A2 '),
                           jsonb_build_object('nBundleid', u('f2'), 'cBundletag', 'B'))));
  PERFORM t_expect(r, 1, 'Updated');
  PERFORM t_same(t_state(),
    'd1=7|Two.pdf|E-1|2024-01-02 d2=∅|One.pdf|∅|2025-02-03 d3=|Gone.pdf|C-9|∅ d4=OLD|Gone.pdf|∅|∅ d5=B1|Five.pdf|∅|∅ d6=∅|Five.pdf|∅|∅ / f1=A2 f2=B f9=Z',
    'saved values');
  -- 7 cells changed: d1 name+tab, d2 name+date, d3 name+exhibit, d6 name; d6 exhibit '' was NULL already; f1 ref; f2 same
  PERFORM t_same(r ->> 'nChanged', '8', 'changed cells (7 file cells + 1 folder)');
  PERFORM t_same((SELECT count(*)::text FROM "Batchlog" WHERE "cStatus" = 'C' AND "nCreateId" = u('2') AND "cFilename" = 'Edit columns'), '1', 'one batch log');
  PERFORM t_same((SELECT "cColumn" FROM "Batchlog"), '["Bundle","cBundletag"],["Tab","cTab"],["Name","cFilename"],["Exhibit no.","cExhibitno"],["Date","dIntrestDt"],["Description","cDesc"],["Author","cAuthor"]', 'logged columns');
  -- file cells logged per file; the folder reference per live file of that folder (as the legacy batch file does)
  PERFORM t_same((SELECT string_agg(right("nBundledetailid"::text, 2) || ':' || column_name || ':' || COALESCE(old_value, '∅') || '>' || COALESCE(new_value, '∅'), ' '
                    ORDER BY "nBundledetailid", column_name) FROM "BatchlogDetail"),
    'd1:Bundle:A>A2 d1:Name:One.pdf>Two.pdf d1:Tab:T1>7 d2:Bundle:A>A2 d2:Date:N/A>2025-02-03 d2:Name:Two.pdf>One.pdf d3:Exhibit no.:>C-9 d3:Name:Three.pdf>Gone.pdf d6:Name:Six.pdf>Five.pdf',
    'logged cells');
  PERFORM t_same((SELECT count(*)::text FROM "BundleDetail" WHERE "nUpdateId" = u('2') AND "dUpdateDt" IS NOT NULL), '4', 'changed files stamped');
  PERFORM t_same((SELECT count(*)::text FROM "BundleMaster" WHERE "nUpdateId" = u('2')), '1', 'changed folder stamped');
  PERFORM t_same((r -> 'jFiles' -> 0 ->> 'cTab'), '7', 'returns the saved rows');
  PERFORM t_same((r -> 'jFolders' -> 0 ->> 'cBundletag'), 'A2', 'returns the saved folders');

  -- No real change: nothing logged; super admin allowed; plain JSON arrays accepted.
  r := t_call(jsonb_build_object('nMasterid', u('1'), 'nCaseid', u('ca'), 'nSectionid', u('a1'),
         'jFiles', jsonb_build_array(t_f('d1', 'cTab', '7')), 'jFolders', '[]'::jsonb));
  PERFORM t_expect(r, 1, 'Updated');
  PERFORM t_same(r ->> 'nChanged', '0', 'no change');
  PERFORM t_same((SELECT count(*)::text FROM "Batchlog"), '1', 'no change, no new log');
  PERFORM t_same((SELECT concat_ws('|', "cDesc", "cAuthor") FROM "BundleDetail" WHERE "nBundledetailid" = u('d1')), 'Old one|Ann', 'Description and Author untouched when not sent');
END $$;

-- 2026-12-14: Description and Author (batch file in Excel)
DO $$
DECLARE r jsonb;
BEGIN
  r := t_call(jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nSectionid', u('a1'), 'cSource', 'Case_Bundle A.xlsx',
         'jFiles', jsonb_build_array(
           jsonb_build_object('nBundledetailid', u('d1'), 'cDescription', ' ', 'cAuthor', ' Ken '),
           jsonb_build_object('nBundledetailid', u('d2'), 'cDescription', ' Opening speech ', 'cAuthor', ''),
           jsonb_build_object('nBundledetailid', u('d3'), 'cDescription', NULL::text, 'cTab', '')),
         'jFolders', '[]'::jsonb));
  PERFORM t_expect(r, 1, 'Updated');
  -- d1: description cleared, author changed; d2: description set, blank author was already empty; d3: nothing changes
  PERFORM t_same(r ->> 'nChanged', '3', 'description and author cells');
  PERFORM t_same((SELECT string_agg(right("nBundledetailid"::text, 2) || '=' || COALESCE("cDesc", '∅') || '|' || COALESCE("cAuthor", '∅'), ' ' ORDER BY "nBundledetailid")
                    FROM "BundleDetail" WHERE "nBundledetailid" IN (u('d1'), u('d2'), u('d3'))),
    'd1=∅|Ken d2=Opening speech|∅ d3=∅|∅', 'saved description and author (blank = NULL, trimmed)');
  PERFORM t_same((SELECT string_agg(right("nBundledetailid"::text, 2) || '=' || COALESCE("cDescription", '∅'), ' ' ORDER BY "nBundledetailid") FROM "BDAttributes"),
    'd1=∅ d2=Opening speech', 'BDAttributes follows the description, as the one-file edit');
  PERFORM t_same((SELECT string_agg(right(d."nBundledetailid"::text, 2) || ':' || d.column_name || ':' || COALESCE(d.old_value, '∅') || '>' || COALESCE(d.new_value, '∅'), ' '
                    ORDER BY d."nBundledetailid", d.column_name)
                    FROM "BatchlogDetail" d JOIN "Batchlog" l ON l."nBlogid" = d."nBlogid" WHERE l."cFilename" = 'Case_Bundle A.xlsx'),
    'd1:Author:Ann>Ken d1:Description:Old one>∅ d2:Description:∅>Opening speech', 'logged under the file name');
  PERFORM t_same(r -> 'jFiles' -> 1 ->> 'cDescription', 'Opening speech', 'returns the saved description');
END $$;

-- 2026-12-14: 3,000 files in one save (one batch file), quickly
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus")
SELECT ('00000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid, u('a1'), u('f2'), NULL, 'Big ' || i || '.pdf', 'C'
  FROM generate_series(1, 3000) i;
DO $$
DECLARE r jsonb; t0 timestamptz := clock_timestamp(); ms numeric;
BEGIN
  r := t_call(jsonb_build_object('nMasterid', u('1'), 'nCaseid', u('ca'), 'nSectionid', u('a1'),
         'jFiles', (SELECT jsonb_agg(jsonb_build_object('nBundledetailid', ('00000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid,
                      'cTab', 'B' || i, 'cDescription', 'Text ' || i, 'cFilename', 'Big ' || (3001 - i) || '.pdf'))
                      FROM generate_series(1, 3000) i)::text,
         'jFolders', '[]'));
  ms := round(extract(epoch FROM clock_timestamp() - t0) * 1000);
  RAISE NOTICE '3000 rows saved in % ms', ms;
  PERFORM t_expect(r, 1, 'Updated');
  -- every file: tab, description and a name (names reversed end to end, 3,000 is even so every name changes; all
  -- still unique only after the whole list: the clash check sees the final names)
  PERFORM t_same(r ->> 'nChanged', '9000', '3000 tabs + 3000 descriptions + 3000 names');
  PERFORM t_same((SELECT count(*)::text FROM "BundleDetail" WHERE "cTab" LIKE 'B%' AND "cDesc" LIKE 'Text %' AND "nBundleid" = u('f2')), '3000', 'all saved');
  IF ms > 20000 THEN RAISE EXCEPTION '3000 rows took % ms', ms; END IF;
  -- a clash with d6 of the same folder (renamed Five.pdf above), any letter case: refused, nothing saved
  r := t_call(jsonb_build_object('nMasterid', u('1'), 'nCaseid', u('ca'), 'nSectionid', u('a1'),
         'jFiles', jsonb_build_array(jsonb_build_object('nBundledetailid', '00000000-0000-4000-8000-000000000001', 'cFilename', 'five.PDF')), 'jFolders', '[]'));
  PERFORM t_expect(r, -1, 'Another file in the same folder already has this name: five.PDF. Nothing was saved.');
  PERFORM t_same((SELECT "cFilename" FROM "BundleDetail" WHERE "nBundledetailid" = '00000000-0000-4000-8000-000000000001'), 'Big 3000.pdf', 'refused, kept');
END $$;

\echo ALL CHECKS PASSED
