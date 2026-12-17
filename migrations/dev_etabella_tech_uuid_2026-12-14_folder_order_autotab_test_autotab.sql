-- Test 3 of 3 for dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql: "Number tabs below this folder"
-- (PLAN 3.2): preview, apply, undo.
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED". The tree copies the shape of the
-- client's "A11.2 - Appendix 2" (a cover document, sub-folders, a folder ten levels down) with made-up names.

\set ON_ERROR_STOP on

CREATE TABLE "UserMaster"    ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean);
CREATE TABLE "TeamRelation"  ("nCaseid" uuid, "nUserid" uuid, "nRoleid" uuid, "cStatus" text);
CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE "BundleMaster"  ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid, "nParentBundleid" uuid,
  "cBundlename" varchar(250), "cBundletag" varchar(50), "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "BundleDetail"  ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid, "cTab" varchar(50),
  "cFilename" varchar(500), "cStatus" text, "dUpdateDt" timestamp, "nUpdateId" uuid);
CREATE TABLE "Batchlog" ("nBlogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "cFilename" text, "cColumn" text,
  "dCreateDt" timestamp DEFAULT now(), "cStatus" varchar DEFAULT 'P', "dUpdateDt" timestamp, "cBundleids" uuid[],
  "nCaseid" uuid, "nSectionid" uuid, "nCreateId" uuid, "nUpdateid" uuid);
CREATE TABLE "BatchlogDetail" ("nBLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), column_name text, old_value text,
  new_value text, change_time timestamp DEFAULT CURRENT_TIMESTAMP, "isChange" boolean DEFAULT false, "nBlogid" uuid,
  "nBundledetailid" uuid);

-- ids: u('f11') = 00000000-0000-0000-0000-000000000f11; s() gives the short form back ('f11')
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;
CREATE FUNCTION s(id uuid) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT ltrim(right(id::text, 4), '0') $$;

-- users: 1 super admin, 2 case admin of ca, 3 member of ca, 5 case admin of cb
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false), (u('5'), false);
INSERT INTO "TeamRelation" VALUES
  (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), '11111111-1111-1111-1111-111111111111', 'A'),
  (u('cb'), u('5'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A');
INSERT INTO "SectionMaster" VALUES (u('a1'), u('ca')), (u('a2'), u('ca')), (u('b1'), u('cb'));

-- a1:  f0 "A11.2 - Appendix 2" (A11.2)            d01 Appendix 2 cover.pdf
--        f2 "Drawings" (OLD)                      d21 Drawing B.pdf, d22 Drawing A.pdf, d02 deleted
--          f21 "Volume Two"                       d23 x.pdf
--          f22 "Volume One"                       d24 y.pdf
--        f3 "Empty" (E-OLD)
--        f1 "NCR"
--          f11 "Closed NCRs"                      d11 NCR 10.pdf, d12 NCR 2.pdf, d13 NCR 1.pdf
--          f12 "Open NCRs"                        d14 NCR 5.pdf
--        e1 "Zeta" > e2 > ... > ea (10 levels)    d30 deep.pdf in ea
--      fe "Other" (B)                             d90 (outside the run)
-- a2:  fd "Elsewhere"                             d95 (another section of the same case)
-- b1:  fc "Other case"                            d96 A11.2.5 (another case: never a clash)
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('f0'), u('a1'), NULL, 'A11.2 - Appendix 2', 'A11.2'),
  (u('f2'), u('a1'), u('f0'), 'Drawings', 'OLD'),
  (u('f21'), u('a1'), u('f2'), 'Volume Two', NULL), (u('f22'), u('a1'), u('f2'), 'Volume One', NULL),
  (u('f3'), u('a1'), u('f0'), 'Empty', 'E-OLD'),
  (u('f1'), u('a1'), u('f0'), 'NCR', NULL),
  (u('f11'), u('a1'), u('f1'), 'Closed NCRs', NULL), (u('f12'), u('a1'), u('f1'), 'Open NCRs', NULL),
  (u('e1'), u('a1'), u('f0'), 'Zeta', NULL),
  (u('fe'), u('a1'), NULL, 'Other', 'B'),
  (u('fd'), u('a2'), NULL, 'Elsewhere', NULL),
  (u('fc'), u('b1'), NULL, 'Other case', NULL);
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename")
SELECT u('e' || to_hex(i)), u('a1'), u('e' || to_hex(i - 1)), 'Level ' || i FROM generate_series(2, 10) i;
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
  (u('d01'), u('a1'), u('f0'), NULL, 'Appendix 2 cover.pdf', 'C'),
  (u('d21'), u('a1'), u('f2'), NULL, 'Drawing B.pdf', 'C'), (u('d22'), u('a1'), u('f2'), '', 'Drawing A.pdf', 'C'),
  (u('d02'), u('a1'), u('f2'), 'ZZ', 'Deleted.pdf', 'D'),
  (u('d23'), u('a1'), u('f21'), NULL, 'x.pdf', 'C'), (u('d24'), u('a1'), u('f22'), NULL, 'y.pdf', 'C'),
  (u('d11'), u('a1'), u('f11'), NULL, 'NCR 10.pdf', 'C'), (u('d12'), u('a1'), u('f11'), NULL, 'NCR 2.pdf', 'C'),
  (u('d13'), u('a1'), u('f11'), NULL, 'NCR 1.pdf', 'C'), (u('d14'), u('a1'), u('f12'), NULL, 'NCR 5.pdf', 'C'),
  (u('d30'), u('a1'), u('ea'), NULL, 'deep.pdf', 'C'),
  (u('d90'), u('a1'), u('fe'), 'X1', 'Outside.pdf', 'C'),
  (u('d95'), u('a2'), u('fd'), 'A11.2.40', 'Other section.pdf', 'C'),
  (u('d96'), u('b1'), u('fc'), 'A11.2.5', 'Other case.pdf', 'C');

\i :after

CREATE FUNCTION t_call(fn text, params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'c') USING params INTO cur;
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
CREATE FUNCTION t_req(usr text, folder text, opts jsonb DEFAULT '{}', sec text DEFAULT 'a1', cas text DEFAULT 'ca') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('nMasterid', u(usr), 'nCaseid', u(cas), 'nSectionid', u(sec), 'nBundleid', u(folder))) || opts $$;
CREATE FUNCTION t_preview(usr text, folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT t_call('et_admin_autotab_preview', t_req(usr, folder, opts)) $$;
-- "d01=A11.2 d22=A11.2.1 ..." in walk order: the files, then the folders, of a preview
CREATE FUNCTION t_files(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(s((f ->> 'nBundledetailid')::uuid) || '=' || COALESCE(f ->> 'cNew', '∅'), ' ' ORDER BY (f ->> 'nWalk')::int)
    FROM jsonb_array_elements(r -> 'jFiles') f $$;
CREATE FUNCTION t_folders(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(s((f ->> 'nBundleid')::uuid) || '=' || COALESCE(f ->> 'cNew', '∅'), ' ' ORDER BY (f ->> 'nWalk')::int)
    FROM jsonb_array_elements(r -> 'jFolders') f $$;
-- what is saved now: every file's tab and every folder's reference
CREATE FUNCTION t_state() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT string_agg(s("nBundledetailid") || '=' || COALESCE("cTab", '∅'), ' ' ORDER BY "nBundledetailid") FROM "BundleDetail")
      || ' / ' || (SELECT string_agg(s("nBundleid") || '=' || COALESCE("cBundletag", '∅'), ' ' ORDER BY "nBundleid") FROM "BundleMaster") $$;
CREATE FUNCTION t_logs() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT count(*) FROM "Batchlog") || '/' || (SELECT count(*) FROM "BatchlogDetail") || '/' || (SELECT count(*) FROM "AutotabRun") $$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, left(got::text, 600);
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;

CREATE TABLE t_saved (k text PRIMARY KEY, v text);
INSERT INTO t_saved SELECT 'start', t_state();

-- 1. Preview with the defaults: the client's rule (anchor + one running counter, depth ignored, cover = A11.2).
DO $$
DECLARE r jsonb;
BEGIN
  r := t_preview('2', 'f0');
  PERFORM t_expect(r, 1, 'OK');
  PERFORM t_same(t_files(r),
    'd01=A11.2 d22=A11.2.1 d21=A11.2.2 d24=A11.2.3 d23=A11.2.4 d13=A11.2.5 d12=A11.2.6 d11=A11.2.7 d14=A11.2.8 d30=A11.2.9',
    'files: own first (name order), sub-folders in smart order, one counter whatever the depth');
  PERFORM t_same(t_folders(r),
    'f0=A11.2 f2=A11.2.1 f22=A11.2.3 f21=A11.2.4 f3=E-OLD f1=A11.2.5-8 f11=A11.2.5 f12=A11.2.8 '
    || 'e1=A11.2.9 e2=A11.2.9 e3=A11.2.9 e4=A11.2.9 e5=A11.2.9 e6=A11.2.9 e7=A11.2.9 e8=A11.2.9 e9=A11.2.9 ea=A11.2.9',
    'folders: first own tab, a range for a container, an empty folder kept');
  PERFORM t_same(concat_ws(',', r ->> 'cStart', r ->> 'cSeparator', r ->> 'nFiles', r ->> 'nFilesChanged', r ->> 'nFilesRetabbed',
                           r ->> 'nFolders', r ->> 'nFoldersChanged', r ->> 'nEmptyFolders', r ->> 'nClashes'),
                 'A11.2,.,10,10,0,18,16,1,0', 'counts');
  PERFORM t_same((SELECT string_agg(s(x::uuid), ',') FROM jsonb_array_elements_text(r -> 'aEmptyFolders') x), 'f3', 'empty folder listed');
  PERFORM t_same((SELECT concat_ws('|', f ->> 'cFilename', f ->> 'cOld', f ->> 'nDepth', s((f ->> 'nBundleid')::uuid))
                    FROM jsonb_array_elements(r -> 'jFiles') f WHERE f ->> 'nBundledetailid' = u('d30')::text),
                 'deep.pdf|11|ea', 'a file row: name, old tab (none), depth, folder');
  PERFORM t_same(length(r ->> 'cFingerprint')::text, '32', 'fingerprint');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'a preview writes nothing');
  PERFORM t_same(t_logs(), '0/0/0', 'no log');
END $$;

-- 2. The options.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_preview('2', 'f0', '{"cCover":"one"}');
  PERFORM t_same(t_files(r),
    'd01=A11.2.1 d22=A11.2.2 d21=A11.2.3 d24=A11.2.4 d23=A11.2.5 d13=A11.2.6 d12=A11.2.7 d11=A11.2.8 d14=A11.2.9 d30=A11.2.10',
    'cover gets .1');
  PERFORM t_same(t_folders(r),
    'f0=A11.2 f2=A11.2.2 f22=A11.2.4 f21=A11.2.5 f3=E-OLD f1=A11.2.6-9 f11=A11.2.6 f12=A11.2.9 '
    || 'e1=A11.2.10 e2=A11.2.10 e3=A11.2.10 e4=A11.2.10 e5=A11.2.10 e6=A11.2.10 e7=A11.2.10 e8=A11.2.10 e9=A11.2.10 ea=A11.2.10',
    'cover .1: the start folder keeps the start');

  r := t_preview('2', 'f0', '{"cFiles":"after"}');
  PERFORM t_same(t_files(r),
    'd24=A11.2.1 d23=A11.2.2 d22=A11.2.3 d21=A11.2.4 d13=A11.2.5 d12=A11.2.6 d11=A11.2.7 d14=A11.2.8 d30=A11.2.9 d01=A11.2',
    'own files after the sub-folders');
  PERFORM t_same(split_part(t_folders(r), ' ', 2), 'f2=A11.2.3', 'folder = its first own file, even when after');

  r := t_preview('2', 'f0', '{"cStart":"E"}');
  PERFORM t_same(t_files(r), 'd01=E d22=E1 d21=E2 d24=E3 d23=E4 d13=E5 d12=E6 d11=E7 d14=E8 d30=E9', 'letter start: no separator');
  PERFORM t_same(split_part(t_folders(r), ' ', 6) || ' ' || split_part(t_folders(r), ' ', 1), 'f1=E5-8 f0=E', 'letter start ranges');
  PERFORM t_same(r ->> 'cSeparator', '', 'separator none');
  r := t_preview('2', 'f0', '{"cStart":" E ","cSeparator":"dot"}');
  PERFORM t_same(split_part(t_files(r), ' ', 2), 'd22=E.1', 'forced dot, start trimmed');
  r := t_preview('2', 'f0', '{"cSeparator":"none"}');
  PERFORM t_same(split_part(t_files(r), ' ', 2), 'd22=A11.21', 'forced none');

  r := t_preview('2', 'f0', '{"bFolderRefs":false}');
  PERFORM t_same(t_folders(r),
    'f0=A11.2 f2=OLD f22=∅ f21=∅ f3=E-OLD f1=∅ f11=∅ f12=∅ e1=∅ e2=∅ e3=∅ e4=∅ e5=∅ e6=∅ e7=∅ e8=∅ e9=∅ ea=∅', 'folder refs off');
  PERFORM t_same(r ->> 'nFoldersChanged', '0', 'no folder changes');

  -- a sub-folder as the start: only its subtree, its own reference as start
  UPDATE "BundleMaster" SET "cBundletag" = 'N1' WHERE "nBundleid" = u('f1');
  r := t_preview('2', 'f1');
  PERFORM t_same(t_files(r), 'd13=N1.1 d12=N1.2 d11=N1.3 d14=N1.4', 'container start: no cover');
  PERFORM t_same(t_folders(r), 'f1=N1 f11=N1.1 f12=N1.4', 'container start folders');
  UPDATE "BundleMaster" SET "cBundletag" = NULL WHERE "nBundleid" = u('f1');

  -- arranged sub-folders are followed: NCR first
  PERFORM t_expect(t_call('et_admin_folder_order_save', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nSectionid', u('a1'),
                   'nParentBundleid', u('f0'), 'jOrder', jsonb_build_array(u('f1'), u('f2'), u('f3'), u('e1')))), 1, 'Saved');
  r := t_preview('2', 'f0');
  PERFORM t_same(t_files(r),
    'd01=A11.2 d13=A11.2.1 d12=A11.2.2 d11=A11.2.3 d14=A11.2.4 d22=A11.2.5 d21=A11.2.6 d24=A11.2.7 d23=A11.2.8 d30=A11.2.9',
    'custom folder order');
  PERFORM t_expect(t_call('et_admin_folder_order_reset', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nSectionid', u('a1'),
                   'nParentBundleid', u('f0'))), 1, 'Back to A-Z');
END $$;

-- 3. Refusals.
DO $$
BEGIN
  PERFORM t_expect(t_preview('3', 'f0'), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_preview('5', 'f0'), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_autotab_preview', t_req('2', 'fc', '{}', 'b1')), -1, 'This section is not in this case.');
  PERFORM t_expect(t_preview('2', 'fc'), -1, 'The folder is not in this section.');
  PERFORM t_expect(t_preview('2', 'fd'), -1, 'The folder is not in this section.');
  PERFORM t_expect(t_call('et_admin_autotab_preview', t_req('2', 'f0') - 'nBundleid'), -1, 'Choose the folder to number.');
  PERFORM t_expect(t_call('et_admin_autotab_preview', t_req('2', 'f0') || '{"nBundleid":"x"}'), -1, 'The request is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cCover":"two"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cSeparator":"-"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cScope":"some"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cFiles":"middle"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"bFolderRefs":"maybe"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f1'), -1, 'Give the reference to start from.');
  PERFORM t_expect(t_preview('2', 'f0', jsonb_build_object('cStart', repeat('X', 51))), -1, 'The start reference can have at most 50 characters.');
  PERFORM t_expect(t_preview('2', 'f0', jsonb_build_object('cStart', repeat('X', 48))), -1, 'A new tab or folder reference would be longer than 50 characters.');
  PERFORM t_expect(t_preview('2', 'f3'), -1, 'There are no files below this folder.');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'refusals write nothing');
END $$;

-- 4. Clashes: a new tab that a live file outside the run already has, in any section of the case (a tab opens the
--    first file of the case that has it: et_get_filedata), is refused. Another case never counts: d96 keeps A11.2.5,
--    which d13 gets, and the default preview (section 1) has no clash.
DO $$
DECLARE r jsonb;
BEGIN
  UPDATE "BundleDetail" SET "cTab" = 'a11.2.3 ' WHERE "nBundledetailid" = u('d90');
  UPDATE "BundleDetail" SET "cTab" = 'A11.2.8' WHERE "nBundledetailid" = u('d95');
  r := t_preview('2', 'f0');
  PERFORM t_same(r ->> 'nClashes', '2', 'two clashes');
  PERFORM t_same((SELECT string_agg(concat_ws('|', s((c ->> 'nBundledetailid')::uuid), c ->> 'cTab', s((c ->> 'nOtherid')::uuid),
                                              c ->> 'cOtherFilename'), ' ' ORDER BY c ->> 'cTab')
                    FROM jsonb_array_elements(r -> 'jClashes') c),
                 'd24|A11.2.3|d90|Outside.pdf d14|A11.2.8|d95|Other section.pdf',
                 'the clashes: same section (case and spaces ignored) and another section of the case');
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', r ->> 'cFingerprint'))), -1,
                   '2 new tab(s) are already used by other files in this case. Nothing was saved.');
  PERFORM t_same(t_logs(), '0/0/0', 'nothing logged');
  UPDATE "BundleDetail" SET "cTab" = 'X1' WHERE "nBundledetailid" = u('d90');
  UPDATE "BundleDetail" SET "cTab" = 'A11.2.40' WHERE "nBundledetailid" = u('d95');
  UPDATE t_saved SET v = t_state() WHERE k = 'start';
END $$;

-- 5. Apply: fingerprint required and compared; everything saved and logged in one go; then undo.
DO $$
DECLARE r jsonb; a jsonb; fp text;
BEGIN
  r := t_preview('2', 'f0');
  fp := r ->> 'cFingerprint';
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0')), -1, 'Preview first.');
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0', '{"cCover":"one"}') || jsonb_build_object('cFingerprint', fp)), -1,
                   'The files or folders changed since the preview. Preview again; nothing was saved.');
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('3', 'f0', jsonb_build_object('cFingerprint', fp))), -1, 'Case Admin rights required.');
  -- a file renamed after the preview changes the order: refused
  UPDATE "BundleDetail" SET "cFilename" = 'NCR 0.pdf' WHERE "nBundledetailid" = u('d11');
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', fp))), -1,
                   'The files or folders changed since the preview. Preview again; nothing was saved.');
  UPDATE "BundleDetail" SET "cFilename" = 'NCR 10.pdf' WHERE "nBundledetailid" = u('d11');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'refused applies write nothing');

  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', fp)));
  PERFORM t_expect(a, 1, 'Saved');
  PERFORM t_same(concat_ws(',', a ->> 'nFilesChanged', a ->> 'nFoldersChanged', a ->> 'nRunid' IS NOT NULL, a ->> 'nBlogid' IS NOT NULL),
                 '10,16,t,t', 'apply counts');
  PERFORM t_same(t_state(),
    'd01=A11.2 d02=ZZ d11=A11.2.7 d12=A11.2.6 d13=A11.2.5 d14=A11.2.8 d21=A11.2.2 d22=A11.2.1 d23=A11.2.4 d24=A11.2.3 d30=A11.2.9 d90=X1 d95=A11.2.40 d96=A11.2.5'
    || ' / e1=A11.2.9 e2=A11.2.9 e3=A11.2.9 e4=A11.2.9 e5=A11.2.9 e6=A11.2.9 e7=A11.2.9 e8=A11.2.9 e9=A11.2.9 ea=A11.2.9'
    || ' f0=A11.2 f1=A11.2.5-8 f2=A11.2.1 f3=E-OLD fc=∅ fd=∅ fe=B f11=A11.2.5 f12=A11.2.8 f21=A11.2.4 f22=A11.2.3',
    'saved = the preview');
  -- the log: one Batchlog row; a Tab row per file; a Bundle row per live file of each changed folder (12-07 format)
  PERFORM t_same(t_logs(), '1/19/1', 'log rows');
  PERFORM t_same((SELECT concat_ws('|', "cFilename", "cStatus", s("nCaseid"), s("nSectionid"), s("nCreateId"), cardinality("cBundleids")) FROM "Batchlog"),
                 'Number tabs|C|ca|a1|2|17', 'Batchlog row');
  PERFORM t_same((SELECT string_agg(column_name || ':' || n, ',' ORDER BY column_name) FROM
                   (SELECT column_name, count(*) n FROM "BatchlogDetail" GROUP BY column_name) x), 'Bundle:9,Tab:10', 'detail rows');
  PERFORM t_same((SELECT concat_ws('|', old_value, new_value, "isChange") FROM "BatchlogDetail" WHERE "nBundledetailid" = u('d21') AND column_name = 'Bundle'),
                 'OLD|A11.2.1|t', 'folder change logged on its file');
  PERFORM t_same((SELECT COALESCE(old_value, '∅') || '|' || new_value FROM "BatchlogDetail" WHERE "nBundledetailid" = u('d22') AND column_name = 'Tab'),
                 '|A11.2.1', 'blank tab logged as blank');
  PERFORM t_same((SELECT jsonb_array_length("jFiles") || '/' || jsonb_array_length("jFolders") || '/' || s("nUserid") FROM "AutotabRun"), '10/16/2', 'run kept for undo');
  INSERT INTO t_saved VALUES ('run1', a ->> 'nRunid'), ('after1', t_state());

  -- nothing left to change: a new preview applies as "Nothing to change"
  r := t_preview('2', 'f0');
  PERFORM t_same(r ->> 'nFilesChanged' || '/' || (r ->> 'nFoldersChanged'), '0/0', 'nothing to change now');
  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', r ->> 'cFingerprint')));
  PERFORM t_expect(a, 1, 'Nothing to change.');
  PERFORM t_same(t_logs(), '1/19/1', 'no log for nothing');
  -- the old fingerprint no longer matches
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', fp))), -1,
                   'The files or folders changed since the preview. Preview again; nothing was saved.');
END $$;

DO $$
DECLARE a jsonb; run text := (SELECT v FROM t_saved WHERE k = 'run1');
BEGIN
  -- undo refusals
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'))), -1, 'Choose the run to undo.');
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', 'x')), -1, 'The request is not valid.');
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('5'), 'nCaseid', u('cb'), 'nRunid', run)), -1, 'This run is not in this case.');
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('5'), 'nCaseid', u('ca'), 'nRunid', run)), -1, 'Case Admin rights required.');
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', gen_random_uuid())), -1, 'This run is not in this case.');
  -- a tab changed after the run: refused, nothing restored
  UPDATE "BundleDetail" SET "cTab" = 'MANUAL' WHERE "nBundledetailid" = u('d14');
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', run)), -1,
                   '1 file(s) or folder(s) were changed after this run. Nothing was undone.');
  UPDATE "BundleDetail" SET "cTab" = 'A11.2.8' WHERE "nBundledetailid" = u('d14');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'after1'), 'refused undo writes nothing');
  -- undo: every old value back, logged; a second undo is refused
  a := t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', run));
  PERFORM t_expect(a, 1, 'Undone');
  PERFORM t_same(concat_ws(',', a ->> 'nFilesRestored', a ->> 'nFoldersRestored', a ->> 'nSkipped'), '10,16,0', 'undo counts');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'old values back');
  PERFORM t_same((SELECT "cTab" FROM "BundleDetail" WHERE "nBundledetailid" = u('d22')), '', 'the exact old value comes back');
  PERFORM t_same(t_logs(), '2/38/1', 'undo logged');
  PERFORM t_same((SELECT "cFilename" FROM "Batchlog" ORDER BY "dCreateDt" DESC, "cFilename" DESC LIMIT 1), 'Undo number tabs', 'undo Batchlog row');
  PERFORM t_same((SELECT ("dUndoDt" IS NOT NULL) || '|' || s("nUndoUserid") FROM "AutotabRun"), 'true|2', 'run marked undone');
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', run)), -1,
                   'This run was already undone.');
END $$;

-- 6. Only the files without a tab: they get the numbers after the highest one used below the folder.
DO $$
DECLARE r jsonb; a jsonb;
BEGIN
  r := t_preview('2', 'f0');
  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', r ->> 'cFingerprint')));
  PERFORM t_expect(a, 1, 'Saved');
  INSERT INTO t_saved VALUES ('run2', a ->> 'nRunid');
  UPDATE "BundleDetail" SET "cTab" = NULL WHERE "nBundledetailid" IN (u('d12'), u('d30'));
  INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
    (u('d31'), u('a1'), u('ea'), '  ', 'deeper.pdf', 'C');
  r := t_preview('2', 'f0', '{"cScope":"blank"}');
  PERFORM t_same((SELECT string_agg(s((f ->> 'nBundledetailid')::uuid) || '=' || (f ->> 'cNew'), ' ' ORDER BY (f ->> 'nWalk')::int)
                    FROM jsonb_array_elements(r -> 'jFiles') f WHERE (f ->> 'cOld') IS DISTINCT FROM (f ->> 'cNew')),
                 'd12=A11.2.9 d30=A11.2.10 d31=A11.2.11', 'blanks after the highest (8), in walk order');
  PERFORM t_same(r ->> 'nFilesChanged' || '/' || (r ->> 'nFilesRetabbed') || '/' || (r ->> 'nFoldersChanged'), '3/0/0', 'blank mode keeps tabs and references');
  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', '{"cScope":"blank"}') || jsonb_build_object('cFingerprint', r ->> 'cFingerprint'));
  PERFORM t_expect(a, 1, 'Saved');
  INSERT INTO t_saved VALUES ('run3', a ->> 'nRunid');
  -- a renumber of all files now: the files that had a tab and change are counted (the warning)
  r := t_preview('2', 'f0');
  PERFORM t_same(r ->> 'nFilesRetabbed', '3', 'retab warning count');
  -- run 2 cannot be undone any more (run 3 changed its files); run 3 can, a deleted file is skipped
  PERFORM t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', (SELECT v FROM t_saved WHERE k = 'run2'))), -1,
                   '2 file(s) or folder(s) were changed after this run. Nothing was undone.');
  UPDATE "BundleDetail" SET "cStatus" = 'D' WHERE "nBundledetailid" = u('d31');
  a := t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('1'), 'nCaseid', u('ca'), 'nRunid', (SELECT v FROM t_saved WHERE k = 'run3')));
  PERFORM t_expect(a, 1, 'Undone');
  PERFORM t_same(concat_ws(',', a ->> 'nFilesRestored', a ->> 'nFoldersRestored', a ->> 'nSkipped'), '2,0,1', 'deleted file skipped');
  PERFORM t_same((SELECT string_agg(s("nBundledetailid") || '=' || COALESCE("cTab", '∅'), ' ' ORDER BY "nBundledetailid")
                    FROM "BundleDetail" WHERE "nBundledetailid" IN (u('d12'), u('d30'), u('d31'))), 'd12=∅ d30=∅ d31=A11.2.11', 'run 3 undone');
  -- spaces round a tab or reference that is kept are not a change (nothing rewritten, nothing logged)
  UPDATE "BundleDetail" SET "cTab" = ' A11.2.2 ' WHERE "nBundledetailid" = u('d21');
  UPDATE "BundleMaster" SET "cBundletag" = ' A11.2.1 ' WHERE "nBundleid" = u('f2');
  r := t_preview('2', 'f0', '{"cScope":"blank"}');
  PERFORM t_same(r ->> 'nFilesChanged' || '/' || (r ->> 'nFoldersChanged'), '2/0', 'blank mode: a kept tab with spaces is not a change');
  r := t_preview('2', 'f0', '{"bFolderRefs":false}');
  PERFORM t_same(r ->> 'nFoldersChanged', '0', 'folder references off: a reference with spaces is not a change');
  UPDATE "BundleDetail" SET "cTab" = 'A11.2.2' WHERE "nBundledetailid" = u('d21');
  UPDATE "BundleMaster" SET "cBundletag" = 'A11.2.1' WHERE "nBundleid" = u('f2');
END $$;

-- 7. Too many files in one run.
DO $$
BEGIN
  INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES (u('fb'), u('a2'), NULL, 'Big', 'Z');
  INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cFilename", "cStatus")
  SELECT gen_random_uuid(), u('a2'), u('fb'), 'f' || i, 'C' FROM generate_series(1, 25001) i;
  PERFORM t_expect(t_call('et_admin_autotab_preview', t_req('2', 'fb', '{}', 'a2')), -1,
                   'There are 25001 files below this folder; number at most 25000 at a time.');
END $$;

-- 8. Undo puts an old tab back only if no other live file of the case has taken it since the run. A tab another file
--    already shared before the run (an old duplicate) may come back as it was; another case never counts.
DO $$
DECLARE r jsonb; a jsonb; run text;
BEGIN
  UPDATE "BundleDetail" SET "cTab" = 'Q1' WHERE "nBundledetailid" = u('d21');
  UPDATE "BundleDetail" SET "cTab" = 'Q2' WHERE "nBundledetailid" IN (u('d22'), u('d95'));   -- d22 and d95 share Q2 already
  r := t_preview('2', 'f0');
  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cFingerprint', r ->> 'cFingerprint')));
  PERFORM t_expect(a, 1, 'Saved');
  run := a ->> 'nRunid';
  -- after the run d90 (same section, not in the run) takes Q1, and d96 (another case) takes Q1 too
  UPDATE "BundleDetail" SET "cTab" = 'q1 ' WHERE "nBundledetailid" = u('d90');
  UPDATE "BundleDetail" SET "cTab" = 'Q1' WHERE "nBundledetailid" = u('d96');
  a := t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', run));
  PERFORM t_expect(a, -1, '1 old tab(s) are now used by other files in this case. Nothing was undone.');
  PERFORM t_same((SELECT string_agg(concat_ws('|', s((c ->> 'nBundledetailid')::uuid), c ->> 'cTab', s((c ->> 'nOtherid')::uuid),
                                              c ->> 'cOtherFilename'), ' ')
                    FROM jsonb_array_elements(a -> 'jClashes') c),
                 'd21|Q1|d90|Outside.pdf', 'the clash is d21''s Q1, now d90''s; the old Q2 duplicate and the other case are not');
  PERFORM t_same((SELECT "cTab" || '/' || (SELECT ("dUndoDt" IS NULL)::text FROM "AutotabRun" WHERE "nRunid" = run::uuid)
                    FROM "BundleDetail" WHERE "nBundledetailid" = u('d21')), 'A11.2.2/true', 'nothing undone');
  UPDATE "BundleDetail" SET "cTab" = 'X1' WHERE "nBundledetailid" = u('d90');
  a := t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'), 'nRunid', run));
  PERFORM t_expect(a, 1, 'Undone');
  PERFORM t_same((SELECT string_agg(s("nBundledetailid") || '=' || COALESCE("cTab", '∅'), ' ' ORDER BY "nBundledetailid")
                    FROM "BundleDetail" WHERE "nBundledetailid" IN (u('d21'), u('d22'), u('d95'))),
                 'd21=Q1 d22=Q2 d95=Q2', 'old tabs back, the old duplicate too');
  UPDATE "BundleDetail" SET "cTab" = 'A11.2.5' WHERE "nBundledetailid" = u('d96');
END $$;

\echo ALL CHECKS PASSED
