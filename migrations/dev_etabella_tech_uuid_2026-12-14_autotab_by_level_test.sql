-- Test for dev_etabella_tech_uuid_2026-12-14_autotab_by_level.sql: "Number tabs below this folder", style "By level"
-- (a folder takes the next number in its parent, its contents go one level down: D3 > D3.1 > D3.1.1).
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg
--        -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_by_level_test_setup.sql
--        -v rollback=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_by_level_rollback.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED". The tree copies the shape of the
-- client's "Bundle D- Exhibits" (a by-level bundle: D19 > D19.1 > D19.1.1, a cover D35 in folder D35, a file and a
-- folder with the same reference) with made-up names.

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
INSERT INTO "SectionMaster" VALUES (u('a1'), u('ca')), (u('a2'), u('ca'));

-- a1: f0 "bundle d" (D), its files and folders in the order the list shows them (by tab, then name; no tab last):
--       d01 D3 report jan.pdf
--       d02 D5 annex.pdf
--       f1  D19 register
--             f11 D19.1 registration 1      d12 D19.1.1 a.pdf, d11 D19.1.2 b.pdf
--             d13 D19.2 reg 2.pdf
--             f12 D19.5 registration 5      d14 D19.5.1 vo.pdf, f121 D19.5.3 inspection > d15 D19.5.3.1 letter 1.pdf
--             d17 D19.9 reg 9.pdf
--             d16 D19.10 reg 10.pdf         (D19.10 after D19.9: numbers read as numbers)
--       d03 D21 letter.pdf
--       f2  D35 daily reports               d21 D35 link test.pdf (its cover), d22 D35.1 claimant letter.pdf,
--                                           f21 D35.1 tie folder (same reference as d22) > d23 (no tab) x.pdf
--       f3  D40 empty                       f31 D40.1 still empty (no file anywhere below f3)
--       d04 D43 last.pdf
--       d06 ''  alpha new.pdf               (no tab: last, A-Z)
--       f4  -   beta folder                 d42 n1.pdf, d41 n2.pdf (no tabs)
--       d05 -   zeta new.pdf
--       d07 D3  deleted.pdf (deleted: never numbered)
--     c0 "loop" (L) > c1 > c0 again (a loop in the folder tree)   dc in c1
-- a2: fd "elsewhere" (another section of the same case)            d95 D9
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('f0'), u('a1'), NULL, 'bundle d', 'D'),
  (u('f1'), u('a1'), u('f0'), 'register', 'D19'),
  (u('f11'), u('a1'), u('f1'), 'registration 1', 'D19.1'),
  (u('f12'), u('a1'), u('f1'), 'registration 5', 'D19.5'),
  (u('f121'), u('a1'), u('f12'), 'inspection', 'D19.5.3'),
  (u('f2'), u('a1'), u('f0'), 'daily reports', 'D35'),
  (u('f21'), u('a1'), u('f2'), 'tie folder', 'D35.1'),
  (u('f3'), u('a1'), u('f0'), 'empty', 'D40'),
  (u('f31'), u('a1'), u('f3'), 'still empty', 'D40.1'),
  (u('f4'), u('a1'), u('f0'), 'beta folder', NULL),
  (u('c0'), u('a1'), NULL, 'loop', 'L'),
  (u('c1'), u('a1'), u('c0'), 'loop child', NULL),
  (u('fd'), u('a2'), NULL, 'elsewhere', NULL);
UPDATE "BundleMaster" SET "nParentBundleid" = u('c1') WHERE "nBundleid" = u('c0');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
  (u('d01'), u('a1'), u('f0'), 'D3', 'report jan.pdf', 'C'),
  (u('d02'), u('a1'), u('f0'), 'D5', 'annex.pdf', 'C'),
  (u('d12'), u('a1'), u('f11'), 'D19.1.1', 'a.pdf', 'C'),
  (u('d11'), u('a1'), u('f11'), 'D19.1.2', 'b.pdf', 'C'),
  (u('d13'), u('a1'), u('f1'), 'D19.2', 'reg 2.pdf', 'C'),
  (u('d14'), u('a1'), u('f12'), 'D19.5.1', 'vo.pdf', 'C'),
  (u('d15'), u('a1'), u('f121'), 'D19.5.3.1', 'letter 1.pdf', 'C'),
  (u('d17'), u('a1'), u('f1'), 'D19.9', 'reg 9.pdf', 'C'),
  (u('d16'), u('a1'), u('f1'), 'D19.10', 'reg 10.pdf', 'C'),
  (u('d03'), u('a1'), u('f0'), 'D21', 'letter.pdf', 'C'),
  (u('d21'), u('a1'), u('f2'), 'D35', 'link test.pdf', 'C'),
  (u('d22'), u('a1'), u('f2'), 'D35.1', 'claimant letter.pdf', 'C'),
  (u('d23'), u('a1'), u('f21'), NULL, 'x.pdf', 'C'),
  (u('d04'), u('a1'), u('f0'), 'D43', 'last.pdf', 'C'),
  (u('d06'), u('a1'), u('f0'), '', 'alpha new.pdf', 'C'),
  (u('d42'), u('a1'), u('f4'), NULL, 'n1.pdf', 'C'),
  (u('d41'), u('a1'), u('f4'), NULL, 'n2.pdf', 'C'),
  (u('d05'), u('a1'), u('f0'), NULL, 'zeta new.pdf', 'C'),
  (u('d07'), u('a1'), u('f0'), 'D3', 'deleted.pdf', 'D'),
  (u('dc'), u('a1'), u('c1'), NULL, 'in a loop.pdf', 'C'),
  (u('d95'), u('a2'), u('fd'), 'D9', 'other section.pdf', 'C');

\i :after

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
-- "d01=D1 d02=D2 ..." in walk order: the files, then the folders, of a preview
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
-- the rows that share their place with another item of the same folder (bTie)
CREATE FUNCTION t_ties(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(x.id, ' ' ORDER BY x.id)
    FROM (SELECT s((f ->> 'nBundledetailid')::uuid) AS id FROM jsonb_array_elements(r -> 'jFiles') f WHERE (f ->> 'bTie')::boolean
          UNION ALL
          SELECT s((f ->> 'nBundleid')::uuid) FROM jsonb_array_elements(r -> 'jFolders') f WHERE (f ->> 'bTie')::boolean) x $$;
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

CREATE TABLE t_saved (k text PRIMARY KEY, v text);
INSERT INTO t_saved SELECT 'start', t_state();

-- 1. All files, the first document gets .1 (no cover): every folder takes the next number in its parent, its contents
--    go one level down; the order is the list's (by tab, then name; no tab last, A-Z); an empty folder keeps its place.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_level('f0', '{"cCover":"one"}');
  PERFORM t_expect(r, 1, 'OK');
  PERFORM t_same(t_files(r),
    'd01=D1 d02=D2 d12=D3.1.1 d11=D3.1.2 d13=D3.2 d14=D3.3.1 d15=D3.3.2.1 d17=D3.4 d16=D3.5 d03=D4 '
    || 'd21=D5.1 d22=D5.2 d23=D5.3.1 d04=D7 d06=D8 d42=D9.1 d41=D9.2 d05=D10',
    'files by level');
  PERFORM t_same(t_folders(r), 'f0=D f1=D3 f11=D3.1 f12=D3.3 f121=D3.3.2 f2=D5 f21=D5.3 f3=D6 f31=D6.1 f4=D9',
    'folders take their number, empty ones too');
  PERFORM t_same(t_tree(r),
    'f0 d01 d02 f1 f11 d12 d11 d13 f12 d14 f121 d15 d17 d16 d03 f2 d21 d22 f21 d23 f3 f31 d04 d06 f4 d42 d41 d05',
    'tree order: files and folders together');
  PERFORM t_same(t_ties(r), 'd22 f21', 'a file and a folder with the same reference in one folder');
  PERFORM t_same(concat_ws(',', r ->> 'cStyle', r ->> 'cStart', r ->> 'cSeparator', r ->> 'nFiles', r ->> 'nFilesChanged',
                           r ->> 'nFilesRetabbed', r ->> 'nFolders', r ->> 'nFoldersChanged', r ->> 'nEmptyFolders',
                           r ->> 'nClashes', r ->> 'nTies'),
                 'level,D,,18,18,13,10,9,2,0,2', 'counts');
  PERFORM t_same((SELECT string_agg(s(x::uuid), ',' ORDER BY x) FROM jsonb_array_elements_text(r -> 'aEmptyFolders') x), 'f3,f31',
                 'empty folders listed');
  PERFORM t_same((SELECT concat_ws('|', f ->> 'cFilename', f ->> 'cOld', f ->> 'nDepth', s((f ->> 'nBundleid')::uuid))
                    FROM jsonb_array_elements(r -> 'jFiles') f WHERE f ->> 'nBundledetailid' = u('d15')::text),
                 'letter 1.pdf|D19.5.3.1|4|f121', 'a file row: name, old tab, depth, folder');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'a preview writes nothing');
END $$;

-- 2. The first document of EVERY folder gets the folder's own number (when it comes first in that folder).
DO $$
DECLARE r jsonb;
BEGIN
  r := t_level('f0');   -- cCover 'self' is the default
  PERFORM t_same(t_files(r),
    'd01=D d02=D1 d12=D2.1 d11=D2.1.1 d13=D2.2 d14=D2.3 d15=D2.3.1 d17=D2.4 d16=D2.5 d03=D3 '
    || 'd21=D4 d22=D4.1 d23=D4.2 d04=D6 d06=D7 d42=D8 d41=D8.1 d05=D9',
    'cover in every folder; a folder whose first item is a folder has none');
  PERFORM t_same(t_folders(r), 'f0=D f1=D2 f11=D2.1 f12=D2.3 f121=D2.3.1 f2=D4 f21=D4.2 f3=D5 f31=D5.1 f4=D8', 'cover folders');
  -- d05 gets D9, which d95 (another section of the case) has
  PERFORM t_same(r ->> 'nClashes', '1', 'a clash with another section of the case');
  PERFORM t_same((SELECT s((c ->> 'nBundledetailid')::uuid) || '>' || s((c ->> 'nOtherid')::uuid) FROM jsonb_array_elements(r -> 'jClashes') c),
                 'd05>d95', 'the clash');
END $$;

-- 3. Only files without a tab: what has a tab or a reference keeps it; the rest take the numbers after the highest one
--    used at their level in their folder.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_level('f0', '{"cCover":"one","cScope":"blank"}');
  PERFORM t_same(t_files(r),
    'd01=D3 d02=D5 d12=D19.1.1 d11=D19.1.2 d13=D19.2 d14=D19.5.1 d15=D19.5.3.1 d17=D19.9 d16=D19.10 d03=D21 '
    || 'd21=D35 d22=D35.1 d23=D35.1.1 d04=D43 d06=D44 d42=D45.1 d41=D45.2 d05=D46',
    'only blanks, after the highest number at their level');
  PERFORM t_same(t_folders(r), 'f0=D f1=D19 f11=D19.1 f12=D19.5 f121=D19.5.3 f2=D35 f21=D35.1 f3=D40 f31=D40.1 f4=D45',
    'only blank folder references are filled');
  PERFORM t_same(concat_ws(',', r ->> 'nFilesChanged', r ->> 'nFilesRetabbed', r ->> 'nFoldersChanged', r ->> 'nClashes'),
                 '5,0,1,0', 'blank counts');

  -- with a cover: the first blank file of an all-blank folder gets the folder's number; in f21 that is D35.1, which
  -- d22 already has: a clash, nothing can be saved
  r := t_level('f0', '{"cScope":"blank"}');
  PERFORM t_same(t_files(r),
    'd01=D3 d02=D5 d12=D19.1.1 d11=D19.1.2 d13=D19.2 d14=D19.5.1 d15=D19.5.3.1 d17=D19.9 d16=D19.10 d03=D21 '
    || 'd21=D35 d22=D35.1 d23=D35.1 d04=D43 d06=D44 d42=D45 d41=D45.1 d05=D46',
    'only blanks with a cover');
  PERFORM t_same(r ->> 'nClashes', '1', 'cover clash with a kept tab');
END $$;

-- 4. Separator, start, folder references off, a sub-folder as the start, a loop in the folder tree.
DO $$
DECLARE r jsonb;
BEGIN
  r := t_level('f0', '{"cCover":"one","cStart":"X","cSeparator":"dot"}');
  PERFORM t_same(split_part(t_files(r), ' ', 1) || ' ' || split_part(t_files(r), ' ', 3) || ' ' || split_part(t_folders(r), ' ', 2),
                 'd01=X.1 d12=X.3.1.1 f1=X.3', 'dot after the start; a dot after every number');
  r := t_level('f0', '{"cCover":"one","cStart":"DA2","cSeparator":"none"}');
  PERFORM t_same(split_part(t_files(r), ' ', 1) || ' ' || split_part(t_files(r), ' ', 3) || ' ' || split_part(t_folders(r), ' ', 2),
                 'd01=DA21 d12=DA23.1.1 f1=DA23', 'none: nothing after the start only; deeper levels keep the dot');
  r := t_level('f0', '{"cCover":"one","cStart":"Q"}');
  PERFORM t_same(split_part(t_files(r), ' ', 1) || ' ' || split_part(t_files(r), ' ', 3) || ' ' || (r ->> 'cSeparator'),
                 'd01=Q1 d12=Q3.1.1 ', 'a letter start: no separator');

  r := t_level('f0', '{"cCover":"one","bFolderRefs":false}');
  PERFORM t_same(t_folders(r), 'f0=D f1=D19 f11=D19.1 f12=D19.5 f121=D19.5.3 f2=D35 f21=D35.1 f3=D40 f31=D40.1 f4=∅',
                 'folder references kept as they are');
  PERFORM t_same(split_part(t_files(r), ' ', 3), 'd12=D3.1.1', 'the numbering below still uses the folder numbers');
  PERFORM t_same(r ->> 'nFoldersChanged', '0', 'no folder changes');

  r := t_level('f1', '{"cCover":"one"}');
  PERFORM t_same(t_files(r), 'd12=D19.1.1 d11=D19.1.2 d13=D19.2 d14=D19.3.1 d15=D19.3.2.1 d17=D19.4 d16=D19.5',
                 'a sub-folder as the start: its own reference, its subtree only');
  PERFORM t_same(t_folders(r), 'f1=D19 f11=D19.1 f12=D19.3 f121=D19.3.2', 'sub-folder start folders');

  r := t_level('c0', '{"cCover":"one"}');
  PERFORM t_same(t_files(r) || ' / ' || t_folders(r), 'dc=L1.1 / c0=L c1=L1', 'a loop is walked once');
END $$;

-- 5. The style option: refused when unknown; left out (or '') = one counter, exactly as before.
DO $$
DECLARE a jsonb; b jsonb; c jsonb;
BEGIN
  PERFORM t_expect(t_preview('2', 'f0', '{"cStyle":"tree"}'), -1, 'An option is not valid.');
  PERFORM t_expect(t_preview('2', 'f0', '{"cStyle":3}'), -1, 'An option is not valid.');
  a := t_preview('2', 'f0');
  b := t_preview('2', 'f0', '{"cStyle":"counter"}');
  c := t_preview('2', 'f0', '{"cStyle":""}');
  PERFORM t_same(a ->> 'cFingerprint', b ->> 'cFingerprint', 'counter = left out');
  PERFORM t_same(a ->> 'cFingerprint', c ->> 'cFingerprint', 'counter = empty');
  PERFORM t_same(a ->> 'cStyle', 'counter', 'style shown');
  PERFORM t_same(split_part(t_files(a), ' ', 3), 'd04=D2', 'one counter: own files first, in name order');
  PERFORM t_same((strpos(t_files(a), '.') = 0)::text, 'true', 'one counter: depth ignored (no D3.1)');
  PERFORM t_same(a ->> 'nTies', '0', 'ties are only looked for by level');
  PERFORM t_same((SELECT count(*)::text FROM jsonb_array_elements(a -> 'jFiles') f WHERE f ? 'nTree'), '0', 'no tree order by counter');
  PERFORM t_same((t_level('f0') ->> 'cFingerprint' = a ->> 'cFingerprint')::text, false::text, 'the style is part of the fingerprint');
  PERFORM t_expect(t_preview('3', 'f0', '{"cStyle":"level"}'), -1, 'Case Admin rights required.');
END $$;

-- 6. Apply by level, then undo: everything back as it was; the run remembers the style (and no files option).
DO $$
DECLARE r jsonb; a jsonb; fp text;
BEGIN
  r := t_level('f0', '{"cCover":"one"}');
  fp := r ->> 'cFingerprint';
  -- the fingerprint is the style's: the same request as one counter is refused
  PERFORM t_expect(t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cCover', 'one', 'cFingerprint', fp))), -1,
                   'The files or folders changed since the preview.%');
  a := t_call('et_admin_autotab_apply', t_req('2', 'f0', jsonb_build_object('cStyle', 'level', 'cCover', 'one', 'cFingerprint', fp)));
  PERFORM t_expect(a, 1, 'Saved');
  PERFORM t_same(concat_ws(',', a ->> 'nFilesChanged', a ->> 'nFoldersChanged'), '18,9', 'apply counts');
  PERFORM t_same(t_state(),
    'dc=∅ d01=D1 d02=D2 d03=D4 d04=D7 d05=D10 d06=D8 d07=D3 d11=D3.1.2 d12=D3.1.1 d13=D3.2 d14=D3.3.1 d15=D3.3.2.1 d16=D3.5 '
    || 'd17=D3.4 d21=D5.1 d22=D5.2 d23=D5.3.1 d41=D9.2 d42=D9.1 d95=D9 / c0=L c1=∅ f0=D f1=D3 f2=D5 f3=D6 f4=D9 fd=∅ '
    || 'f11=D3.1 f12=D3.3 f21=D5.3 f31=D6.1 f121=D3.3.2',
    'saved by level');
  PERFORM t_same((SELECT ("jOptions" ->> 'cStyle') || ',' || ("jOptions" ? 'cFiles')::text FROM "AutotabRun"), 'level,false',
                 'the run keeps the style');
  -- the same preview now changes nothing
  PERFORM t_same(t_level('f0', '{"cCover":"one"}') ->> 'nFilesChanged', '0', 'numbered again: nothing changes');
  a := t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'),
                                                          'nRunid', (SELECT "nRunid" FROM "AutotabRun")));
  PERFORM t_expect(a, 1, 'Undone');
  PERFORM t_same(t_state(), (SELECT v FROM t_saved WHERE k = 'start'), 'undo puts everything back');
END $$;

-- 7. Rollback: the one-counter numbering is back exactly as before; the by-level function is gone.
INSERT INTO t_saved SELECT 'counter', t_preview('2', 'f0') ->> 'cFingerprint';
\i :rollback
DO $$
DECLARE r jsonb;
BEGIN
  r := t_preview('2', 'f0');
  PERFORM t_expect(r, 1, 'OK');
  PERFORM t_same(split_part(t_files(r), ' ', 3), 'd04=D2', 'one counter after the rollback');
  PERFORM t_same(r ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'counter'), 'same numbering as with the migration');
  PERFORM t_same((r ? 'cStyle')::text, 'false', 'the preview is the earlier one');
  PERFORM t_same(to_regprocedure('public.et_autotab_plan_level(uuid,uuid,text,text,boolean,boolean,boolean)')::text, NULL,
                 'by-level function dropped');
END $$;

SELECT 'ALL CHECKS PASSED';
