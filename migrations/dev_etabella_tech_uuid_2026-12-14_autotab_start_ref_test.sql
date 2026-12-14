-- Test for dev_etabella_tech_uuid_2026-12-14_autotab_start_ref.sql: "Number tabs below this folder", finding R2 of
-- COMPARE-WITH-2.0-2026-12-14.md (owner 2026-12-14 evening):
--   (1) one counter with "Set the folder references too": the folder numbered from follows the rule of every folder
--       below it (2.0: "DA2 - Part 1" = DA2.1-261); by level and top level only do not change;
--   (2) the start a numbering takes when none is typed = the folder's last start, kept by the server
--       (et_autotab_start_for), and the read route et_admin_autotab_start.
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg
--        -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_start_ref.sql
--        -v rollback=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_start_ref_rollback.sql -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED". Run with -v after=<an empty file> it
-- must fail at check 1 (the folder numbered from gets the start itself before this change).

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

-- ids: u('b11') = 00000000-0000-0000-0000-000000000b11; s() gives the short form back ('b11')
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;
CREATE FUNCTION s(id uuid) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT ltrim(right(id::text, 4), '0') $$;

-- users: 1 super admin, 2 case admin of ca, 3 member of ca
INSERT INTO "UserMaster" VALUES (u('1'), true), (u('2'), false), (u('3'), false);
INSERT INTO "TeamRelation" VALUES
  (u('ca'), u('2'), '8632ee5c-e854-411c-b83d-c21656ad39ac', 'A'),
  (u('ca'), u('3'), '11111111-1111-1111-1111-111111111111', 'A');
INSERT INTO "SectionMaster" VALUES (u('ae1'), u('ca')), (u('ae2'), u('ca'));

-- section ae1:
--   b0 "DA2 - Part 1" DA2, only sub-folders (as the client's 2.0 folder)
--     b1 Appendix        -     f1 a.pdf, f2 b.pdf
--       b11 Plant        -     f3 c.pdf
--     b2 WPS             -     (only sub-folders)
--       b21 April 2021   -     f4 d.pdf
--       b22 May 2021     -     f5 e.pdf
--   c0 "DB2 Appendices" DB2, files of its own f6 f.pdf, f7 g.pdf; c1 More: f8 h.pdf
--   d0 "DA4 part 3" DA4, one file below: d1 inner: f9 i.pdf
--   e1..e9: references the start is worked out from (no run)
--     e1 DA3.1-874 (a range)            e2 C-12 (an exhibit, not a range)
--     e3 DG2.1, e31 below: fa 'dg2.1 '  e4 D19.1, fb D19.1.1 (no file has D19.1)
--     e5 DB3.94                         e6 (none)
--     e7 ' DA5.1 - 3 '                  e8 DA2.16-257 (a range inside another numbering: kept as it is)
--     e9 DH4.1, fc DH4.1 deleted (only live files count)
-- section ae2: e0 X1.1-2 (another section)
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('b0'), u('ae1'), NULL, 'DA2 - Part 1', 'DA2'),
  (u('b1'), u('ae1'), u('b0'), 'Appendix', NULL),
  (u('b11'), u('ae1'), u('b1'), 'Plant', NULL),
  (u('b2'), u('ae1'), u('b0'), 'WPS', NULL),
  (u('b21'), u('ae1'), u('b2'), 'April 2021', NULL),
  (u('b22'), u('ae1'), u('b2'), 'May 2021', NULL),
  (u('c0'), u('ae1'), NULL, 'DB2 Appendices', 'DB2'),
  (u('c1'), u('ae1'), u('c0'), 'More', NULL),
  (u('d0'), u('ae1'), NULL, 'DA4 part 3', 'DA4'),
  (u('d1'), u('ae1'), u('d0'), 'inner', NULL),
  (u('e1'), u('ae1'), NULL, 'e1', 'DA3.1-874'),
  (u('e2'), u('ae1'), NULL, 'e2', 'C-12'),
  (u('e3'), u('ae1'), NULL, 'e3', 'DG2.1'),
  (u('e31'), u('ae1'), u('e3'), 'e31', NULL),
  (u('e4'), u('ae1'), NULL, 'e4', 'D19.1'),
  (u('e5'), u('ae1'), NULL, 'e5', 'DB3.94'),
  (u('e6'), u('ae1'), NULL, 'e6', NULL),
  (u('e7'), u('ae1'), NULL, 'e7', ' DA5.1 - 3 '),
  (u('e8'), u('ae1'), NULL, 'e8', 'DA2.16-257'),
  (u('e9'), u('ae1'), NULL, 'e9', 'DH4.1'),
  (u('e0'), u('ae2'), NULL, 'e0', 'X1.1-2');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
  (u('f1'), u('ae1'), u('b1'), NULL, 'a.pdf', 'C'),
  (u('f2'), u('ae1'), u('b1'), NULL, 'b.pdf', 'C'),
  (u('f3'), u('ae1'), u('b11'), NULL, 'c.pdf', 'C'),
  (u('f4'), u('ae1'), u('b21'), NULL, 'd.pdf', 'C'),
  (u('f5'), u('ae1'), u('b22'), NULL, 'e.pdf', 'C'),
  (u('f6'), u('ae1'), u('c0'), NULL, 'f.pdf', 'C'),
  (u('f7'), u('ae1'), u('c0'), NULL, 'g.pdf', 'C'),
  (u('f8'), u('ae1'), u('c1'), NULL, 'h.pdf', 'C'),
  (u('f9'), u('ae1'), u('d1'), NULL, 'i.pdf', 'C'),
  (u('fa'), u('ae1'), u('e31'), 'dg2.1 ', 'j.pdf', 'C'),
  (u('fb'), u('ae1'), u('e4'), 'D19.1.1', 'k.pdf', 'C'),
  (u('fc'), u('ae1'), u('e9'), 'DH4.1', 'l.pdf', 'D');

-- the procedures as on production: smart A-Z, phase 1 to 3, by level, the folder order of one counter, top level only
\ir dev_etabella_tech_uuid_2026-12-14_autotab_by_level_test_setup.sql
\ir dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order.sql
\ir dev_etabella_tech_uuid_2026-12-14_autotab_level_top.sql

CREATE FUNCTION t_call(fn text, params jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur refcursor; r record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'c') USING params INTO cur;
  FETCH cur INTO r; CLOSE cur;
  RETURN to_jsonb(r);
END $$;
CREATE FUNCTION t_req(usr text, folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('nMasterid', u(usr), 'nCaseid', u('ca'), 'nSectionid', u('ae1'), 'nBundleid', u(folder)) || opts $$;
CREATE FUNCTION t_preview(folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT t_call('et_admin_autotab_preview', t_req('2', folder, opts)) $$;
-- "f1=DA2.1 ..." in walk order: the files, then the folders, of a preview
CREATE FUNCTION t_files(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(s((f ->> 'nBundledetailid')::uuid) || '=' || COALESCE(f ->> 'cNew', '∅'), ' ' ORDER BY (f ->> 'nWalk')::int)
    FROM jsonb_array_elements(r -> 'jFiles') f $$;
CREATE FUNCTION t_folders(r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(s((f ->> 'nBundleid')::uuid) || '=' || COALESCE(f ->> 'cNew', '∅'), ' ' ORDER BY (f ->> 'nWalk')::int)
    FROM jsonb_array_elements(r -> 'jFolders') f $$;
CREATE FUNCTION t_ref(folder text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE("cBundletag", '∅') FROM "BundleMaster" WHERE "nBundleid" = u(folder) $$;
CREATE FUNCTION t_expect(got jsonb, msg int, value_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF (got ->> 'msg')::int <> msg OR (got ->> 'value') NOT LIKE value_like THEN
    RAISE EXCEPTION 'expected msg % / "%", got %', msg, value_like, left(got::text, 600);
  END IF;
END $$;
CREATE FUNCTION t_same(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;
CREATE FUNCTION t_md5(fn text) RETURNS text LANGUAGE sql AS $$
  SELECT md5(pg_get_functiondef(p.oid)) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = fn $$;
-- apply a preview as it is (its fingerprint), as user 2
CREATE FUNCTION t_apply(folder text, opts jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT t_call('et_admin_autotab_apply', t_req('2', folder, opts || jsonb_build_object('cFingerprint',
                t_preview(folder, opts) ->> 'cFingerprint'))) $$;

-- 0. The test starts from production's bodies (md5 of pg_get_functiondef on etabella_tech_uuid, 2026-12-14), and
--    keeps what by level, top level only and one counter with files of its own give (they must not move).
SELECT t_same(t_md5('et_autotab_plan'), 'dc53d5bb5b2e1f764082318fc4af5386', '0 et_autotab_plan as on production');
SELECT t_same(t_md5('et_autotab_request'), 'a7d63ea4a0772054805a4a83200b129c', '0 et_autotab_request as on production');
SELECT t_same(t_md5('et_admin_autotab_preview'), '4723a23cb590cb427c7aacfef9dee142', '0 preview as on production');
CREATE TABLE t_saved (k text PRIMARY KEY, v text);
INSERT INTO t_saved SELECT 'level', t_preview('b0', '{"cStyle":"level","cStart":"DA2"}') ->> 'cFingerprint';
INSERT INTO t_saved SELECT 'top', t_preview('b0', '{"cStyle":"level","cLevels":"top","cStart":"DA2"}') ->> 'cFingerprint';
INSERT INTO t_saved SELECT 'own files', t_preview('c0') ->> 'cFingerprint';

\i :after

-- 1. One counter from DA2, defaults: the folder numbered from holds only sub-folders, so it gets the range of its tabs
--    (2.0: DA2.1-261), as WPS below it does; a folder with files of its own gets its first file's tab.
DO $$
DECLARE r jsonb := t_preview('b0', '{"cStart":"DA2"}');
BEGIN
  PERFORM t_same(t_files(r), 'f1=DA2.1 f2=DA2.2 f3=DA2.3 f4=DA2.4 f5=DA2.5', '1 files');
  PERFORM t_same(t_folders(r), 'b0=DA2.1-5 b1=DA2.1 b11=DA2.3 b2=DA2.4-5 b21=DA2.4 b22=DA2.5', '1 folders: b0 the range');
  PERFORM t_same(r ->> 'nFoldersChanged', '6', '1 six folder references change (b0 too)');
END $$;

-- 2. Files of its own, "first file gets the start" (the default): the first file's tab is the start, so nothing changes
--    (same fingerprint as before); with ".1" the folder gets its first file's tab, DB2.1 (2.0's "DB2 - Appendices").
SELECT t_same(t_folders(t_preview('c0')), 'c0=DB2 c1=DB2.2', '2 own files, cover: DB2');
SELECT t_same(t_preview('c0') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'own files'), '2 fingerprint as before');
SELECT t_same(t_files(t_preview('c0', '{"cCover":"one"}')), 'f6=DB2.1 f7=DB2.2 f8=DB2.3', '2 own files, .1: files');
SELECT t_same(t_folders(t_preview('c0', '{"cCover":"one"}')), 'c0=DB2.1 c1=DB2.3', '2 own files, .1: DB2.1');

-- 3. One file below: its tab (2.0's DA4.1).
SELECT t_same(t_folders(t_preview('d0')), 'd0=DA4.1 d1=DA4.1', '3 one file below');

-- 4. Folder references off: every folder keeps its reference, b0 too.
SELECT t_same(t_folders(t_preview('b0', '{"bFolderRefs":false}')), 'b0=DA2 b1=∅ b11=∅ b2=∅ b21=∅ b22=∅', '4 references off');

-- 5. Only blanks: b0 has a reference and keeps it; the blank ones are filled as before.
SELECT t_same(t_folders(t_preview('b0', '{"cScope":"blank"}')), 'b0=DA2 b1=DA2.1 b11=DA2.3 b2=DA2.4-5 b21=DA2.4 b22=DA2.5',
              '5 only blanks');

-- 6. By level and top level only: not changed (the folder keeps its own number).
SELECT t_same(t_preview('b0', '{"cStyle":"level","cStart":"DA2"}') ->> 'cFingerprint', (SELECT v FROM t_saved WHERE k = 'level'),
              '6 by level unchanged');
SELECT t_same(t_preview('b0', '{"cStyle":"level","cLevels":"top","cStart":"DA2"}') ->> 'cFingerprint',
              (SELECT v FROM t_saved WHERE k = 'top'), '6 top level only unchanged');
SELECT t_same((t_folders(t_preview('b0', '{"cStyle":"level","cStart":"DA2"}')) LIKE 'b0=DA2 %')::text, 'true', '6 by level: b0 = DA2');

-- 7. The start worked out from the reference (no run yet).
SELECT t_same(COALESCE(et_autotab_start_for(u('ae1'), u(x.f)), '∅'), x.want, '7 start of ' || x.f || ' (' || x.why || ')')
  FROM (VALUES ('b0', 'DA2', 'plain'), ('e1', 'DA3', 'range'), ('e2', 'C-12', 'an exhibit is not a range'),
               ('e3', 'DG2', 'a file below has DG2.1'), ('e4', 'D19.1', 'no file has D19.1'), ('e5', 'DB3.94', 'plain'),
               ('e6', '∅', 'none'), ('e7', 'DA5', 'range with spaces'), ('e8', 'DA2.16-257', 'a range inside another numbering: as it is'),
               ('e9', 'DH4.1', 'only a deleted file has it'), ('f9', '∅', 'not a folder'), ('e0', '∅', 'another section'))
       AS x(f, want, why);

-- 8. The read route: a case admin or a super admin of the section's case; the folder must be in the section.
SELECT t_expect(t_call('et_admin_autotab_start', t_req('3', 'b0')), -1, '%');
SELECT t_same(t_call('et_admin_autotab_start', t_req('2', 'b0')) ->> 'cStart', 'DA2', '8 case admin: DA2');
SELECT t_same(t_call('et_admin_autotab_start', t_req('1', 'e1')) ->> 'cStart', 'DA3', '8 super admin: DA3');
SELECT t_expect(t_call('et_admin_autotab_start', t_req('2', 'e6')), 1, 'OK');
SELECT t_same(t_call('et_admin_autotab_start', t_req('2', 'e6')) ->> 'cStart', NULL, '8 none known: NULL');
SELECT t_expect(t_call('et_admin_autotab_start', t_req('2', 'e0')), -1, 'The folder is not in this section.');
SELECT t_expect(t_call('et_admin_autotab_start', t_req('2', 'b0') - 'nBundleid'), -1, 'The folder is not in this section.');
SELECT t_expect(t_call('et_admin_autotab_start', t_req('2', 'b0') || '{"nBundleid":"x"}'), -1, 'The request is not valid.');

-- 9. Numbered from DA2 and saved: b0 = DA2.1-5; the start is still DA2 (box and server), and numbering again from it
--    changes nothing.
SELECT t_expect(t_apply('b0', '{"cStart":"DA2"}'), 1, 'Saved%');
SELECT t_same(t_ref('b0'), 'DA2.1-5', '9 saved: the range');
SELECT t_same(et_autotab_start_for(u('ae1'), u('b0')), 'DA2', '9 start: DA2');
DO $$
DECLARE r jsonb := t_preview('b0');   -- no start sent: the server takes DA2
BEGIN
  PERFORM t_same(r ->> 'cStart', 'DA2', '9 no start sent: DA2');
  PERFORM t_same(concat_ws('/', r ->> 'nFilesChanged', r ->> 'nFoldersChanged'), '0/0', '9 numbered again: nothing changes');
END $$;

-- 10. The last start is the run's, not the reference's: ZZ with no separator gives d0 ZZ1 (one file), start ZZ.
SELECT t_expect(t_apply('d0', '{"cStart":"ZZ","cSeparator":"none"}'), 1, 'Saved%');
SELECT t_same(t_ref('d0'), 'ZZ1', '10 saved ZZ1');
SELECT t_same(et_autotab_start_for(u('ae1'), u('d0')), 'ZZ', '10 start from the run: ZZ');
SELECT t_same(t_preview('d0') ->> 'cStart', 'ZZ', '10 no start sent: ZZ');
--     undone: the run no longer counts; the reference is DA4 again
SELECT t_expect(t_call('et_admin_autotab_undo', jsonb_build_object('nMasterid', u('2'), 'nCaseid', u('ca'),
  'nRunid', (SELECT "nRunid" FROM "AutotabRun" WHERE "nBundleid" = u('d0') AND "dUndoDt" IS NULL))), 1, 'Undone%');
SELECT t_same(t_ref('d0'), 'DA4', '10 undone: DA4');
SELECT t_same(et_autotab_start_for(u('ae1'), u('d0')), 'DA4', '10 undone: start DA4');
--     saved again, then the reference changed by hand: the reference wins; emptied: the run again
SELECT t_expect(t_apply('d0', '{"cStart":"ZZ","cSeparator":"none"}'), 1, 'Saved%');
UPDATE "BundleMaster" SET "cBundletag" = 'K5' WHERE "nBundleid" = u('d0');
SELECT t_same(et_autotab_start_for(u('ae1'), u('d0')), 'K5', '10 changed by hand: K5');
UPDATE "BundleMaster" SET "cBundletag" = ' zz9 ' WHERE "nBundleid" = u('d0');
SELECT t_same(et_autotab_start_for(u('ae1'), u('d0')), 'ZZ', '10 still begins with the start (case, spaces): ZZ');
UPDATE "BundleMaster" SET "cBundletag" = NULL WHERE "nBundleid" = u('d0');
SELECT t_same(et_autotab_start_for(u('ae1'), u('d0')), 'ZZ', '10 emptied: ZZ');

-- 11. Rollback: the two bodies exactly as on production, the two new functions gone.
\i :rollback
SELECT t_same(t_md5('et_autotab_plan'), 'dc53d5bb5b2e1f764082318fc4af5386', '11 et_autotab_plan back');
SELECT t_same(t_md5('et_autotab_request'), 'a7d63ea4a0772054805a4a83200b129c', '11 et_autotab_request back');
SELECT t_same(t_md5('et_admin_autotab_preview'), '4723a23cb590cb427c7aacfef9dee142', '11 preview untouched');
SELECT t_same((SELECT count(*)::text FROM pg_proc WHERE proname IN ('et_autotab_start_for', 'et_admin_autotab_start')), '0',
              '11 new functions dropped');
SELECT t_same(t_folders(t_preview('c0', '{"cCover":"one"}')), 'c0=DB2 c1=DB2.3', '11 after rollback: the start again');

SELECT 'ALL CHECKS PASSED' AS result;
