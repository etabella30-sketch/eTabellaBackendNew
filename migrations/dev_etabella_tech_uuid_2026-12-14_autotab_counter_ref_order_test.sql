-- Test for dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order.sql: "Number tabs below this folder", one
-- counter, the order of sub-folders (owner 2026-12-14, finding R1 of COMPARE-WITH-2.0-2026-12-14.md):
--   1. an order saved with "Arrange sub-folders" wins;
--   2. otherwise the sub-folders whose reference already belongs to this numbering (the start reference, the
--      separator, then a number: DA2.179 or DA2.16-257 when numbering from DA2) come first, in reference order;
--   3. then the others (no reference, or one from elsewhere: OLD, DB2.5, DA20.1), smart A-Z as before.
-- THROWAWAY DATABASE ONLY (named etabella_rg): it creates its own minimal tables. Never run it against a shared or
-- live database.
--
--   psql -v ON_ERROR_STOP=1 -d etabella_rg
--        -v after=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order.sql
--        -v rollback=<path>/migrations/dev_etabella_tech_uuid_2026-12-14_autotab_counter_ref_order_rollback.sql
--        -f <this file>
--
-- Every check raises on failure; the last line printed is "ALL CHECKS PASSED". The month folders copy the client's
-- 2.0 "WPS" folder (QD-SBG, DA2 - Part 1): 2.0 numbered them in plain name order (April, August, December, May), which
-- 3.0's smart A-Z would turn into date order.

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

-- ids: u('f11') = 00000000-0000-0000-0000-000000000f11
CREATE FUNCTION u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT ('00000000-0000-0000-0000-' || lpad(t, 12, '0'))::uuid $$;

INSERT INTO "UserMaster" VALUES (u('1'), true);
INSERT INTO "SectionMaster" VALUES (u('a1'), u('ca'));

-- a1: c0 "WPS" (DA2.179-257)
--       c1 April 2021     DA2.179          apr.pdf
--         c11 Week 10     DA2.180          wk10.pdf   (its reference belongs: before Week 9)
--         c12 Week 9      -                wk9.pdf
--       c2 August 2021    ' da2.181 '      aug.pdf    (case and spaces do not matter)
--       c3 December 2021  DA2.196-199      dec.pdf    (a range belongs too)
--       c4 May 2021       DA2.226          may.pdf
--       c5 Zeta           OLD              zeta.pdf   (a reference from elsewhere: A-Z with the others)
--       c6 Annex          DB2.5            annex.pdf
--       c7 Beta           DA20.1           beta.pdf   (starts with "DA2" but not "DA2." and a number)
--       c8 Notes          -                notes.pdf
--     b0 "bundle d" (D), numbered from D with no separator
--       b1 x register     D19              x.pdf
--       b2 a daily        D35              a.pdf
--       b3 b annex        DA2.1            b.pdf      (D then a letter: not this numbering)
--       b4 c plain        D                c.pdf      (no number after D: not this numbering)
INSERT INTO "BundleMaster" ("nBundleid", "nSectionid", "nParentBundleid", "cBundlename", "cBundletag") VALUES
  (u('c0'), u('a1'), NULL, 'WPS', 'DA2.179-257'),
  (u('c1'), u('a1'), u('c0'), 'April 2021', 'DA2.179'),
  (u('c11'), u('a1'), u('c1'), 'Week 10', 'DA2.180'),
  (u('c12'), u('a1'), u('c1'), 'Week 9', NULL),
  (u('c2'), u('a1'), u('c0'), 'August 2021', ' da2.181 '),
  (u('c3'), u('a1'), u('c0'), 'December 2021', 'DA2.196-199'),
  (u('c4'), u('a1'), u('c0'), 'May 2021', 'DA2.226'),
  (u('c5'), u('a1'), u('c0'), 'Zeta', 'OLD'),
  (u('c6'), u('a1'), u('c0'), 'Annex', 'DB2.5'),
  (u('c7'), u('a1'), u('c0'), 'Beta', 'DA20.1'),
  (u('c8'), u('a1'), u('c0'), 'Notes', NULL),
  (u('b0'), u('a1'), NULL, 'bundle d', 'D'),
  (u('b1'), u('a1'), u('b0'), 'x register', 'D19'),
  (u('b2'), u('a1'), u('b0'), 'a daily', 'D35'),
  (u('b3'), u('a1'), u('b0'), 'b annex', 'DA2.1'),
  (u('b4'), u('a1'), u('b0'), 'c plain', 'D');
INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "nBundleid", "cTab", "cFilename", "cStatus") VALUES
  (u('d1'), u('a1'), u('c1'), 'DA2.179', 'apr.pdf', 'C'),
  (u('d11'), u('a1'), u('c11'), 'DA2.180', 'wk10.pdf', 'C'),
  (u('d12'), u('a1'), u('c12'), NULL, 'wk9.pdf', 'C'),
  (u('d2'), u('a1'), u('c2'), 'DA2.181', 'aug.pdf', 'C'),
  (u('d3'), u('a1'), u('c3'), 'DA2.196', 'dec.pdf', 'C'),
  (u('d4'), u('a1'), u('c4'), 'DA2.226', 'may.pdf', 'C'),
  (u('d5'), u('a1'), u('c5'), NULL, 'zeta.pdf', 'C'),
  (u('d6'), u('a1'), u('c6'), NULL, 'annex.pdf', 'C'),
  (u('d7'), u('a1'), u('c7'), NULL, 'beta.pdf', 'C'),
  (u('d8'), u('a1'), u('c8'), NULL, 'notes.pdf', 'C'),
  (u('e1'), u('a1'), u('b1'), 'D19', 'x.pdf', 'C'),
  (u('e2'), u('a1'), u('b2'), 'D35', 'a.pdf', 'C'),
  (u('e3'), u('a1'), u('b3'), NULL, 'b.pdf', 'C'),
  (u('e4'), u('a1'), u('b4'), NULL, 'c.pdf', 'C');

-- the procedures as on production: smart A-Z, phase 1 to 3, by level
\ir dev_etabella_tech_uuid_2026-12-14_autotab_by_level_test_setup.sql

CREATE FUNCTION eq(got text, want text, what text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF got IS DISTINCT FROM want THEN RAISE EXCEPTION '%: expected "%", got "%"', what, want, got; END IF; END $$;

-- the files in numbering order with their new tab (one counter, no cover, files before sub-folders, all files)
CREATE FUNCTION walk(root text, st text, sp text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(p."cName" || ' ' || p."cNew", ', ' ORDER BY p."nWalk")
    FROM public.et_autotab_plan(u('a1'), u(root), st, sp, false, false, false, true) p WHERE p."cKind" = 'file' $$;

-- the order of the sub-folders of one folder as smart A-Z (et_folder_effective_order) gives it: what one counter did
-- before this change, and still does when no reference belongs
CREATE FUNCTION smart(parent text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(m."cBundlename", ', ' ORDER BY e."nOrder")
    FROM public.et_folder_effective_order(u('a1'), u(parent)) e JOIN "BundleMaster" m ON m."nBundleid" = e."nBundleid" $$;
CREATE FUNCTION folders(root text, st text, sp text, parent text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(p."cName", ', ' ORDER BY p."nWalk")
    FROM public.et_autotab_plan(u('a1'), u(root), st, sp, false, false, false, true) p
   WHERE p."cKind" = 'folder' AND p."nParentid" = u(parent) $$;

\i :after

-- 1. No saved order: the references of this numbering first, in number order (DA2.179 < DA2.181 < DA2.196-199 <
--    DA2.226: 2.0's April, August, December, May); then the rest smart A-Z (Annex, Beta, Notes, Zeta).
SELECT eq(walk('c0', 'DA2', '.'),
  'apr.pdf DA2.1, wk10.pdf DA2.2, wk9.pdf DA2.3, aug.pdf DA2.4, dec.pdf DA2.5, may.pdf DA2.6, '
  'annex.pdf DA2.7, beta.pdf DA2.8, notes.pdf DA2.9, zeta.pdf DA2.10', '1 WPS from DA2');
SELECT eq(folders('c0', 'DA2', '.', 'c0'),
  'April 2021, August 2021, December 2021, May 2021, Annex, Beta, Notes, Zeta', '1 WPS sub-folders');
SELECT eq(folders('c0', 'DA2', '.', 'c1'), 'Week 10, Week 9', '1 deeper too: Week 10 (DA2.180) before Week 9 (none)');

-- 2. No separator: from D, D19 and D35 belong; DA2.1 (a letter after D) and D (no number) do not.
SELECT eq(walk('b0', 'D', ''), 'x.pdf D1, a.pdf D2, b.pdf D3, c.pdf D4', '2 bundle d from D');

-- 3. No reference belongs (numbering from Q): exactly the smart A-Z order, as before this change.
SELECT eq(folders('c0', 'Q', '.', 'c0'), smart('c0'), '3 WPS from Q = smart A-Z');
SELECT eq(folders('c0', 'Q', '.', 'c1'), smart('c1'), '3 April from Q = smart A-Z');
SELECT eq(folders('b0', 'Q', '', 'b0'), smart('b0'), '3 bundle d from Q = smart A-Z');

-- 4. An order saved with "Arrange sub-folders" wins over the references.
INSERT INTO "FolderOrder" ("nSectionid", "nParentBundleid", "jOrder")
VALUES (u('a1'), u('c0'), jsonb_build_array(u('c5'), u('c4'), u('c8'), u('c1'), u('c6'), u('c2'), u('c7'), u('c3')));
SELECT eq(folders('c0', 'DA2', '.', 'c0'),
  'Zeta, May 2021, Notes, April 2021, Annex, August 2021, Beta, December 2021', '4 saved order wins');
-- "Back to A-Z" switches the saved order off: the references decide again
UPDATE "FolderOrder" SET "bActive" = false WHERE "nParentBundleid" = u('c0');
SELECT eq(folders('c0', 'DA2', '.', 'c0'),
  'April 2021, August 2021, December 2021, May 2021, Annex, Beta, Notes, Zeta', '4 after Back to A-Z');

-- 5. Rollback: the one-counter procedure exactly as before (body md5 as on production) and the helper gone.
\i :rollback
SELECT eq(md5(prosrc), 'fe2601ce8485a744929c57a9a14d802f', '5 rollback body') FROM pg_proc WHERE proname = 'et_autotab_plan';
SELECT eq((SELECT count(*) FROM pg_proc WHERE proname = 'et_autotab_sibling_order')::text, '0', '5 helper dropped');
SELECT eq(folders('c0', 'Q', '.', 'c0'), smart('c0'), '5 after rollback = smart A-Z');

SELECT 'ALL CHECKS PASSED' AS result;
