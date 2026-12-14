-- Test for dev_etabella_tech_uuid_2026-12-14_autotab_level_top.sql: "Number tabs below this folder", By level, "top
-- level only" (owner 2026-12-14): the start folder's own files and folders are numbered by level (D1, folder D2, D3
-- ...); inside each of its folders everything, however deep, is one sequence: D2.1, D2.2 ... in the order the list
-- shows them; a sub-folder inside gets the tab of its first file below (a folder with only sub-folders: the range
-- D2.7-8); one with no file below keeps its reference.
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg
--        -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_level_top.sql
--        -v rollback=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_level_top_rollback.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED". The tree copies the shape of the
-- client's "Bundle D- Exhibits" > "D2-Documents Transmittal Register" (files four levels down) with made-up names.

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

-- users: 1 super admin, 2 case admin of ca, 3 member of ca
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false);
INSERT INTO "TeamRelation" VALUES
  (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), '11111111-1111-1111-1111-111111111111', 'A');
INSERT INTO "SectionMaster" VALUES (u('a1'), u('ca'));

-- a1: f0 "bundle d" (D), in the order the list shows it (by tab, then name; no tab last):
--       d01 D3 report.pdf
--       f1  D19 register
--             f11 D19.1 registration 1               d11 D19.1.1 a.pdf, d12 D19.1.2 b.pdf
--             d13 D19.2 reg 2.pdf
--             f12 D19.5 registration 5               d14 D19.5.1 vo.pdf
--               f121 D19.5.3 inspection
--                 f12a D19.5.3.1 week 1              d15 D19.5.3.1.1 deep.pdf (four levels below f1)
--                 d16 D19.5.3.2 letter 2.pdf
--             f13 D19.7 only folders
--               f131 D19.7.1 inner                   d17 D19.7.1.1 inner 1.pdf, d18 D19.7.1.2 inner 2.pdf
--             f14 D19.8 empty inside                 (no file)
--             d19 -  zeta new.pdf                    (no tab: last)
--       f2  D35 daily                                d21 D35 link.pdf (its first item), d22 D35.1 letter.pdf
--       d02 D43 last.pdf
--       d03 -   alpha.pdf                            (no tab: last)
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('f0'), u('a1'), NULL, 'bundle d', 'D'),
  (u('f1'), u('a1'), u('f0'), 'register', 'D19'),
  (u('f11'), u('a1'), u('f1'), 'registration 1', 'D19.1'),
  (u('f12'), u('a1'), u('f1'), 'registration 5', 'D19.5'),
  (u('f121'), u('a1'), u('f12'), 'inspection', 'D19.5.3'),
  (u('f12a'), u('a1'), u('f121'), 'week 1', 'D19.5.3.1'),
  (u('f13'), u('a1'), u('f1'), 'only folders', 'D19.7'),
  (u('f131'), u('a1'), u('f13'), 'inner', 'D19.7.1'),
  (u('f14'), u('a1'), u('f1'), 'empty inside', 'D19.8'),
  (u('f2'), u('a1'), u('f0'), 'daily', 'D35');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
  (u('d01'), u('a1'), u('f0'), 'D3', 'report.pdf', 'C'),
  (u('d11'), u('a1'), u('f11'), 'D19.1.1', 'a.pdf', 'C'),
  (u('d12'), u('a1'), u('f11'), 'D19.1.2', 'b.pdf', 'C'),
  (u('d13'), u('a1'), u('f1'), 'D19.2', 'reg 2.pdf', 'C'),
  (u('d14'), u('a1'), u('f12'), 'D19.5.1', 'vo.pdf', 'C'),
  (u('d15'), u('a1'), u('f12a'), 'D19.5.3.1.1', 'deep.pdf', 'C'),
  (u('d16'), u('a1'), u('f121'), 'D19.5.3.2', 'letter 2.pdf', 'C'),
  (u('d17'), u('a1'), u('f131'), 'D19.7.1.1', 'inner 1.pdf', 'C'),
  (u('d18'), u('a1'), u('f131'), 'D19.7.1.2', 'inner 2.pdf', 'C'),
  (u('d19'), u('a1'), u('f1'), NULL, 'zeta new.pdf', 'C'),
  (u('d21'), u('a1'), u('f2'), 'D35', 'link.pdf', 'C'),
  (u('d22'), u('a1'), u('f2'), 'D35.1', 'letter.pdf', 'C'),
  (u('d02'), u('a1'), u('f0'), 'D43', 'last.pdf', 'C'),
  (u('d03'), u('a1'), u('f0'), NULL, 'alpha.pdf', 'C');

-- the procedures as on production: smart A-Z, phase 1 to 3, by level, the folder order of one counter
\ir dev_etabella_tech_uuid_2026-12-14_autotab_by_level_test_setup.sql
\ir dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order.sql

CREATE FUNCTION t_call(fn text, params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'c') USING params INTO cur;
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
CREATE FUNCTION t_req(usr text, folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nMasterid', u(usr), 'nCaseid', u('ca'), 'nSectionid', u('a1'), 'nBundleid', u(folder)) || opts $$;
CREATE FUNCTION t_preview(usr text, folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT t_call('et_admin_autotab_preview', t_req(usr, folder, opts)) $$;
CREATE FUNCTION t_level(folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT t_preview('2', folder, '{"cStyle":"level"}'::jsonb || opts) $$;
CREATE FUNCTION t_top(folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT t_preview('2', folder, '{"cStyle":"level","cLevels":"top"}'::jsonb || opts) $$;
-- "d01=D1 d11=D2.1 ..." in walk order: the files, then the folders, of a preview
CREATE FUNCTION t_files(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(s((f ->> 'nBundledetailid')::uuid) || '=' || COALESCE(f ->> 'cNew', '∅'), ' ' ORDER BY (f ->> 'nWalk')::int)
    FROM jsonb_array_elements(r -> 'jFiles') f $$;
CREATE FUNCTION t_folders(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(s((f ->> 'nBundleid')::uuid) || '=' || COALESCE(f ->> 'cNew', '∅'), ' ' ORDER BY (f ->> 'nWalk')::int)
    FROM jsonb_array_elements(r -> 'jFolders') f $$;
-- files and folders together, in the order of the tree (nTree)
CREATE FUNCTION t_tree(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(x.id, ' ' ORDER BY x.n)
    FROM (SELECT s((f ->> 'nBundledetailid')::uuid) AS id, (f ->> 'nTree')::int AS n FROM jsonb_array_elements(r -> 'jFiles') f
          UNION ALL
          SELECT s((f ->> 'nBundleid')::uuid), (f ->> 'nTree')::int FROM jsonb_array_elements(r -> 'jFolders') f) x $$;
-- what is saved now: every file's tab and every folder's reference
CREATE FUNCTION t_state() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT string_agg(s("nBundledetailid") || '=' || COALESCE("cTab", '∅'), ' ' ORDER BY "nBundledetailid") FROM "BundleDetail")
      || ' / ' || (SELECT string_agg(s("nBundleid") || '=' || COALESCE("cBundletag", '∅'), ' ' ORDER BY "nBundleid") FROM "BundleMaster") $$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, left(got::text, 600);
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;

-- before the migration: what by level and one counter give (their fingerprints must not move)
CREATE TABLE t_saved (k text PRIMARY KEY, v text);
INSERT INTO t_saved SELECT 'start', t_state();
INSERT INTO t_saved SELECT 'level', t_level('f0', '{"cCover":"one"}') ->> 'cFingerprint';
INSERT INTO t_saved SELECT 'level files', t_files(t_level('f0', '{"cCover":"one"}'));
INSERT INTO t_saved SELECT 'counter', t_preview('2', 'f0') ->> 'cFingerprint';

\i :after

-- 1. Top level only, the first document gets .1: f0's own files and folders by level (D1, folder D2, folder D3, D4,
--    D5); inside f1 (D2) everything is one sequence, however deep, in the list's order; a sub-folder inside gets the
--    tab of its first file below, one with only sub-folders the range, one with no file keeps its reference.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_top('f0', '{"cCover":"one"}');
  PERFORM t_expect(r, 1, 'OK');
  PERFORM t_same(t_files(r),
    'd01=D1 d11=D2.1 d12=D2.2 d13=D2.3 d14=D2.4 d15=D2.5 d16=D2.6 d17=D2.7 d18=D2.8 d19=D2.9 d21=D3.1 d22=D3.2 d02=D4 d03=D5',
    'files: by level at the top, one sequence inside');
  PERFORM t_same(t_folders(r),
    'f0=D f1=D2 f11=D2.1 f12=D2.4 f121=D2.5 f12a=D2.5 f13=D2.7-8 f131=D2.7 f14=D19.8 f2=D3',
    'folders: the top ones by level, the ones inside from their files');
  PERFORM t_same(t_tree(r),
    'f0 d01 f1 f11 d11 d12 d13 f12 d14 f121 f12a d15 d16 f13 f131 d17 d18 f14 d19 f2 d21 d22 d02 d03',
    'tree order: the list''s');
  PERFORM t_same(concat_ws(',', r ->> 'cStyle', r ->> 'cLevels', r ->> 'cStart', r ->> 'nFiles', r ->> 'nFilesChanged',
                           r ->> 'nFolders', r ->> 'nEmptyFolders', r ->> 'nClashes', r ->> 'nTies'),
                 'level,top,D,14,14,10,1,0,0', 'counts');
  PERFORM t_same((SELECT (f ->> 'bEmpty') FROM jsonb_array_elements(r -> 'jFolders') f WHERE f ->> 'nBundleid' = u('f14')::text),
                 'true', 'a folder with no file below is shown as empty');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'a preview writes nothing');
END $$;

-- 2. The first document of each top folder gets the folder's own number (when it comes first there); inside, as one
--    counter, no other folder takes one.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_top('f0');
  PERFORM t_same(t_files(r),
    'd01=D d11=D1.1 d12=D1.2 d13=D1.3 d14=D1.4 d15=D1.5 d16=D1.6 d17=D1.7 d18=D1.8 d19=D1.9 d21=D2 d22=D2.1 d02=D3 d03=D4',
    'cover: f0 and f2 start with a file, f1 with a folder');
  PERFORM t_same(t_folders(r), 'f0=D f1=D1 f11=D1.1 f12=D1.4 f121=D1.5 f12a=D1.5 f13=D1.7-8 f131=D1.7 f14=D19.8 f2=D2',
                 'cover: folders');
END $$;

-- 3. Only files without a tab: what has a tab or a reference keeps it; a file inside gets the number after the
--    highest one of its top folder's sequence (D19.n); at the top, after the highest at that level (D43).
DO $$
DECLARE r jsonb;
BEGIN
  r := t_top('f0', '{"cCover":"one","cScope":"blank"}');
  PERFORM t_same(t_files(r),
    'd01=D3 d11=D19.1.1 d12=D19.1.2 d13=D19.2 d14=D19.5.1 d15=D19.5.3.1.1 d16=D19.5.3.2 d17=D19.7.1.1 d18=D19.7.1.2 '
    || 'd19=D19.3 d21=D35 d22=D35.1 d02=D43 d03=D44',
    'only blanks');
  PERFORM t_same(t_folders(r), 'f0=D f1=D19 f11=D19.1 f12=D19.5 f121=D19.5.3 f12a=D19.5.3.1 f13=D19.7 f131=D19.7.1 f14=D19.8 f2=D35',
                 'only blanks: references kept');
  PERFORM t_same(r ->> 'nFilesChanged', '2', 'only the two blanks change');
END $$;

-- 4. Folder references off: files as in 1, every folder keeps its reference. A sub-folder as the start: its folders
--    are the top ones.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_top('f0', '{"cCover":"one","bFolderRefs":false}');
  PERFORM t_same(t_files(r), (SELECT t_files(t_top('f0', '{"cCover":"one"}'))), 'references off: same files');
  PERFORM t_same(t_folders(r),
    'f0=D f1=D19 f11=D19.1 f12=D19.5 f121=D19.5.3 f12a=D19.5.3.1 f13=D19.7 f131=D19.7.1 f14=D19.8 f2=D35',
    'references off: folders unchanged');
  PERFORM t_same(r ->> 'nFoldersChanged', '0', 'references off: no folder changes');

  r := t_top('f1', '{"cCover":"one"}');
  PERFORM t_same(r ->> 'cStart', 'D19', 'the start folder''s reference');
  PERFORM t_same(t_files(r),
    'd11=D19.1.1 d12=D19.1.2 d13=D19.2 d14=D19.3.1 d15=D19.3.2 d16=D19.3.3 d17=D19.4.1 d18=D19.4.2 d19=D19.6',
    'from f1: f11, f12, f13, f14 are the top folders');
  PERFORM t_same(t_folders(r), 'f1=D19 f11=D19.1 f12=D19.3 f121=D19.3.2 f12a=D19.3.2 f13=D19.4 f131=D19.4.1 f14=D19.5',
                 'from f1: an empty top folder takes its number, as by level');
END $$;

-- 5. The option: every level (left out, '', null or 'all') is by level exactly as before, fingerprint included;
--    an unknown value or "top" with one counter is refused; one counter is exactly as before.
DO $$
BEGIN
  PERFORM t_same(t_level('f0', '{"cCover":"one"}') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'level'), 'by level: same fingerprint');
  PERFORM t_same(t_level('f0', '{"cCover":"one","cLevels":"all"}') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'level'),
                 'all = left out');
  PERFORM t_same(t_level('f0', '{"cCover":"one","cLevels":""}') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'level'),
                 'empty = left out');
  PERFORM t_same(t_level('f0', '{"cCover":"one","cLevels":null}') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'level'),
                 'null = left out');
  PERFORM t_same(t_files(t_level('f0', '{"cCover":"one"}')), (SELECT v FROM t_saved WHERE k = 'level files'), 'by level: same files');
  PERFORM t_same(t_level('f0') ->> 'cLevels', 'all', 'by level says every level');
  PERFORM t_same(t_preview('2', 'f0') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'counter'), 'one counter: same fingerprint');
  PERFORM t_same((t_top('f0', '{"cCover":"one"}') ->> 'cFingerprint' = (SELECT v FROM t_saved WHERE k = 'level'))::text, 'false',
                 'top is part of the fingerprint');
  PERFORM t_expect(t_level('f0', '{"cLevels":"first"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_level('f0', '{"cLevels":"TOP"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_level('f0', '{"cLevels":1}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cLevels":"top"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cStyle":"counter","cLevels":"top"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('3', 'f0', '{"cStyle":"level","cLevels":"top"}'), -1, 'Case Admin rights required.');
END $$;

-- 6. Apply top level only, then undo: everything back as it was; the run remembers the option.
DO $$
DECLARE r jsonb; a jsonb; fp text;
BEGIN
  r := t_top('f0', '{"cCover":"one"}');
  fp := r ->> 'cFingerprint';
  -- the fingerprint is the option's: the same request with every level is refused
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cStyle', 'level', 'cCover', 'one',
                   'cFingerprint', fp))), -1, 'The files or folders changed since the preview.%');
  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cStyle', 'level', 'cLevels', 'top', 'cCover', 'one',
              'cFingerprint', fp)));
  PERFORM t_expect(a, 1, 'Saved');
  PERFORM t_same(t_state(),
    'd01=D1 d02=D4 d03=D5 d11=D2.1 d12=D2.2 d13=D2.3 d14=D2.4 d15=D2.5 d16=D2.6 d17=D2.7 d18=D2.8 d19=D2.9 d21=D3.1 d22=D3.2 '
    || '/ f0=D f1=D2 f2=D3 f11=D2.1 f12=D2.4 f13=D2.7-8 f14=D19.8 f121=D2.5 f12a=D2.5 f131=D2.7',
    'saved: top level only');
  PERFORM t_same((SELECT concat_ws(',', "jOptions" ->> 'cStyle', "jOptions" ->> 'cLevels') FROM "AutotabRun"), 'level,top',
                 'the run keeps the option');
  PERFORM t_same(t_top('f0', '{"cCover":"one"}') ->> 'nFilesChanged', '0', 'numbered again: nothing changes');
  a := t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'),
                                                          'nRunid', (SELECT "nRunid" FROM "AutotabRun")));
  PERFORM t_expect(a, 1, 'Undone');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'undo puts everything back');
END $$;

-- 7. Rollback: request, build and preview exactly as by level made them; the new function is gone; by level works.
\i :rollback
DO $$
BEGIN
  PERFORM t_same((SELECT md5(prosrc) FROM pg_proc WHERE proname = 'et_autotab_request'), 'b07474baf3c901adfe256491a844e473', 'request back');
  PERFORM t_same((SELECT md5(prosrc) FROM pg_proc WHERE proname = 'et_autotab_build'), 'a0af37ce3ee8bcb7616194bf9821af99', 'build back');
  PERFORM t_same((SELECT md5(prosrc) FROM pg_proc WHERE proname = 'et_admin_autotab_preview'), '50ca92eaa8f811f3a94fe7aaa3bae988',
                 'preview back');
  PERFORM t_same((SELECT md5(prosrc) FROM pg_proc WHERE proname = 'et_autotab_plan_level'), 'ea7468c9bfe4175ba2072089dd4fa8a1',
                 'by level untouched');
  PERFORM t_same((SELECT count(*)::text FROM pg_proc WHERE proname = 'et_autotab_plan_level_top'), '0', 'new function dropped');
  PERFORM t_same(t_level('f0', '{"cCover":"one"}') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'level'), 'by level after rollback');
END $$;

SELECT 'ALL CHECKS PASSED' AS result;
