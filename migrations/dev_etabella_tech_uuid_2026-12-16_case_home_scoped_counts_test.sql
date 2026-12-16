-- Test of dev_etabella_tech_uuid_2026-12-16_case_home_scoped_counts.sql (finding S1) on a THROWAWAY database only:
-- a NEW, EMPTY database whose name starts with etabella_scratch_s1 (for example on the isolated stack's iso-postgres).
-- It builds minimal stand-ins of the 5 tables the functions read (same column types as etabella_tech_uuid), loads the
-- OLD et_activity_bundledata from sp-audit (to show the old leak and that the old function is left untouched), then:
--   psql -d etabella_scratch_s1_<n> -v after=<the migration> -v rollback=<its rollback> -f <this file>
-- Without -v after the new functions are missing and the run fails (the RED step). Each check prints "PASS <name>";
-- the first failure stops the run with an error.
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s1%' THEN
    RAISE EXCEPTION 'This test runs only in a new, empty database whose name starts with etabella_scratch_s1, not "%".', current_database();
  END IF;
  IF to_regclass('public."SectionMaster"') IS NOT NULL THEN
    RAISE EXCEPTION '% is not empty: use a new database.', current_database();
  END IF;
END $guard$;

CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid, "cFolder" varchar, "cFoldertype" varchar, "nUserid" uuid);
CREATE TABLE "BundleMaster" ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid, "nParentBundleid" uuid,
                             "cBundletag" varchar, "cBundlename" varchar, "sorted_bundletag" text[]);
CREATE TABLE "BundleDetail" ("nBundledetailid" uuid PRIMARY KEY, "nSectionid" uuid, "nBundleid" uuid,
                             "cStatus" varchar, "cIsindex" boolean, "cFiletype" varchar, "cFilesize" varchar);
CREATE TABLE "BMPermission" ("nBMPid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundleid" uuid, "nUserid" uuid);
CREATE TABLE "BDPermission" ("nBDPid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid, "nUserid" uuid);

-- People: A has hide rows, B owns a private bundle and has none, S (a super admin) has none.
--   A  a0000000-...-00000000000a   B  b0000000-...-00000000000b   S  50000000-...-000000000005
-- Case C1 c1000000-..., case C2 c2000000-... (another case: never counted), case C3 c3000000-... (a folder loop).
INSERT INTO "SectionMaster" VALUES
  ('51000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000000', 'Master Bundle', 'MB', NULL),
  ('51000000-0000-4000-8000-000000000002', 'c1000000-0000-4000-8000-000000000000', 'My bundle',     'CB', 'b0000000-0000-4000-8000-00000000000b'),
  ('51000000-0000-4000-8000-000000000003', 'c1000000-0000-4000-8000-000000000000', 'Transcripts',   'TS', NULL),
  ('52000000-0000-4000-8000-000000000001', 'c2000000-0000-4000-8000-000000000000', 'Master Bundle', 'MB', NULL),
  ('53000000-0000-4000-8000-000000000001', 'c3000000-0000-4000-8000-000000000000', 'Master Bundle', 'MB', NULL);

-- C1 Master Bundle: R1 Pleadings (> R1a), R2 Privileged (hidden from A; > R2a), R3 Exhibits (> R3a hidden from A).
INSERT INTO "BundleMaster" VALUES
  ('b1000000-0000-4000-8000-000000000001', '51000000-0000-4000-8000-000000000001', NULL, 'A', 'Pleadings', '{A}'),
  ('b1000000-0000-4000-8000-000000000011', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'A.1', 'Statements', '{A,1}'),
  ('b1000000-0000-4000-8000-000000000002', '51000000-0000-4000-8000-000000000001', NULL, 'B', 'Privileged', '{B}'),
  ('b1000000-0000-4000-8000-000000000021', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000002', 'B.1', 'Witness X', '{B,1}'),
  ('b1000000-0000-4000-8000-000000000003', '51000000-0000-4000-8000-000000000001', NULL, 'C', 'Exhibits', '{C}'),
  ('b1000000-0000-4000-8000-000000000031', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000003', 'C.1', 'Hidden exhibits', '{C,1}'),
  -- B's private bundle folder and a transcript folder (old nBids counted both)
  ('b1000000-0000-4000-8000-0000000000c1', '51000000-0000-4000-8000-000000000002', NULL, 'P', 'B private', '{P}'),
  ('b1000000-0000-4000-8000-0000000000d1', '51000000-0000-4000-8000-000000000003', NULL, 'T', 'Day 1', '{T}'),
  -- C2
  ('b2000000-0000-4000-8000-000000000001', '52000000-0000-4000-8000-000000000001', NULL, 'A', 'Other case', '{A}'),
  -- C3: X and Y are each other's parent (a loop), Z a normal root
  ('b3000000-0000-4000-8000-00000000000a', '53000000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-00000000000b', 'X', 'Loop X', '{X}'),
  ('b3000000-0000-4000-8000-00000000000b', '53000000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-00000000000a', 'Y', 'Loop Y', '{Y}'),
  ('b3000000-0000-4000-8000-00000000000c', '53000000-0000-4000-8000-000000000001', NULL, 'Z', 'Root Z', '{Z}');

INSERT INTO "BundleDetail" VALUES
  ('d1000000-0000-4000-8000-000000000001', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'C', false, 'pdf',   '100'),
  ('d1000000-0000-4000-8000-000000000002', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000011', 'C', false, 'docx',  '50'),
  ('d1000000-0000-4000-8000-000000000003', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000002', 'C', false, 'pdf',   '200'),
  ('d1000000-0000-4000-8000-000000000004', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000021', 'C', false, 'pdf',   '300'),
  ('d1000000-0000-4000-8000-000000000005', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000003', 'C', false, 'pdf',   '10'),
  ('d1000000-0000-4000-8000-000000000006', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000031', 'C', false, 'pdf',   '20'),
  ('d1000000-0000-4000-8000-000000000007', '51000000-0000-4000-8000-000000000001', NULL,                                  'C', false, 'pdf',   '5'),
  ('d1000000-0000-4000-8000-000000000008', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'C', false, 'pdf',   '7'),
  ('d1000000-0000-4000-8000-000000000009', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'C', true,  'pdf',   '999'),
  ('d1000000-0000-4000-8000-000000000010', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'D', false, 'pdf',   '999'),
  ('d1000000-0000-4000-8000-000000000011', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'C', false, ' pdf ', 'abc'),
  ('d1000000-0000-4000-8000-000000000012', '51000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-0000000000ff', 'C', false, 'pdf',   '999'),
  ('d1000000-0000-4000-8000-0000000000c1', '51000000-0000-4000-8000-000000000002', 'b1000000-0000-4000-8000-0000000000c1', 'C', false, 'pdf',   '999'),
  ('d2000000-0000-4000-8000-000000000001', '52000000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 'C', false, 'pdf',   '999'),
  ('d3000000-0000-4000-8000-000000000001', '53000000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-00000000000a', 'C', false, 'pdf',   '1'),
  ('d3000000-0000-4000-8000-000000000002', '53000000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-00000000000c', 'C', false, 'pdf',   '2');
-- d9 index file, d10 deleted, d12 in a folder that does not exist, dc1 in B's private bundle, d2-1 in another case:
-- never counted. d11 has a size that is not a number: counted, 0 bytes, type "PDF".

INSERT INTO "BMPermission" ("nBundleid", "nUserid") VALUES
  ('b1000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-00000000000a'),  -- A: Privileged and all below
  ('b1000000-0000-4000-8000-000000000031', 'a0000000-0000-4000-8000-00000000000a'),  -- A: Hidden exhibits
  ('b2000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-00000000000b'),  -- B: a folder of ANOTHER case
  ('b3000000-0000-4000-8000-00000000000a', 'a0000000-0000-4000-8000-00000000000a');  -- A: the loop in C3
INSERT INTO "BDPermission" ("nBundledetailid", "nUserid") VALUES
  ('d1000000-0000-4000-8000-000000000008', 'a0000000-0000-4000-8000-00000000000a');  -- A: one file in Pleadings

-- The OLD function, as on production (sp-audit), for the side-by-side and the "left untouched" check.
\ir ../sp-audit/sp/public/et_activity_bundledata.sql
;
CREATE TEMP TABLE old_defs AS
  SELECT p.proname, md5(pg_get_functiondef(p.oid)) AS h FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('et_activity_bundledata');

\if :{?after}
\i :after
\endif

-- Helpers. bd(): both cursors of a bundledata function as {types: {TYPE: n}, totals: {...}}.
CREATE FUNCTION pg_temp.bd(fn text, p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c1 refcursor := 'bd_1'; c2 refcursor := 'bd_2'; r record; types jsonb := '{}'::jsonb; totals jsonb;
BEGIN
  EXECUTE format('SELECT count(*) FROM public.%I($1::json, %L, %L)', fn, 'bd_1', 'bd_2') USING p;
  LOOP FETCH c1 INTO r; EXIT WHEN NOT FOUND; types := types || jsonb_build_object(r."cType", r."nTotal"); END LOOP;
  FETCH c2 INTO r; totals := to_jsonb(r);
  CLOSE c1; CLOSE c2;
  RETURN jsonb_build_object('types', types, 'totals', totals);
END $f$;
-- sizes(): every row of et_case_bundle_sizes_scoped as a jsonb array, in order.
CREATE FUNCTION pg_temp.sizes(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor := 'sz_1'; r record; acc jsonb := '[]'::jsonb;
BEGIN
  PERFORM public.et_case_bundle_sizes_scoped(p::json, 'sz_1');
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; acc := acc || jsonb_build_array(to_jsonb(r)); END LOOP;
  CLOSE c;
  RETURN acc;
END $f$;
CREATE FUNCTION pg_temp.ok(name text, cond boolean, got jsonb DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %: %', name, got; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;
CREATE FUNCTION pg_temp.raises(stmt text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE stmt;
  RETURN false;
EXCEPTION WHEN others THEN
  RETURN true;
END $f$;
SET client_min_messages = notice;

DO $t$
DECLARE
  c1 constant text := 'c1000000-0000-4000-8000-000000000000';
  a  constant text := 'a0000000-0000-4000-8000-00000000000a';
  b  constant text := 'b0000000-0000-4000-8000-00000000000b';
  s  constant text := '50000000-0000-4000-8000-000000000005';
  got jsonb; old jsonb; sz jsonb;
BEGIN
  -- The old function: what every member saw (folders of every section, hidden material counted).
  old := pg_temp.bd('et_activity_bundledata', jsonb_build_object('nCaseid', c1, 'nMasterid', a));
  PERFORM pg_temp.ok('OLD counts the private and transcript folders and A''s hidden material',
    old->'totals' = '{"nBids": 8, "nBDids": 9}'::jsonb AND old->'types' = '{"PDF": 8, "DOCX": 1}'::jsonb, old);

  -- B and a super admin without hide rows: the whole shared Master Bundle, and nothing else.
  FOREACH got IN ARRAY ARRAY[pg_temp.bd('et_activity_bundledata_scoped', jsonb_build_object('nCaseid', c1, 'nMasterid', b)),
                             pg_temp.bd('et_activity_bundledata_scoped', jsonb_build_object('nCaseid', c1, 'nMasterid', s))] LOOP
    PERFORM pg_temp.ok('B / S: shared Master Bundle figures (6 folders, not the private or transcript ones; 9 files; 692 bytes)',
      got->'totals' = '{"nBids": 6, "nBDids": 9, "nBytes": 692}'::jsonb AND got->'types' = '{"PDF": 8, "DOCX": 1}'::jsonb, got);
  END LOOP;
  PERFORM pg_temp.ok('B / S: same file figures as the old function', (old->'totals'->'nBDids') = '9'::jsonb AND old->'types' = '{"PDF": 8, "DOCX": 1}'::jsonb, old);

  -- A: Privileged and Witness X (below it), Hidden exhibits and the file d8 are left out.
  got := pg_temp.bd('et_activity_bundledata_scoped', jsonb_build_object('nCaseid', c1, 'nMasterid', a));
  PERFORM pg_temp.ok('A: hidden folders (with their sub-folders) and the hidden file are not counted',
    got->'totals' = '{"nBids": 3, "nBDids": 5, "nBytes": 165}'::jsonb AND got->'types' = '{"PDF": 4, "DOCX": 1}'::jsonb, got);

  -- Sizes for B: every top-level shared folder, then the files in no folder.
  sz := pg_temp.sizes(jsonb_build_object('nCaseid', c1, 'nMasterid', b));
  PERFORM pg_temp.ok('B: sizes rows', sz = jsonb_build_array(
      jsonb_build_object('nBundleid', 'b1000000-0000-4000-8000-000000000001', 'cBundletag', 'A', 'cBundlename', 'Pleadings',  'nDocs', 4, 'nBytes', 157),
      jsonb_build_object('nBundleid', 'b1000000-0000-4000-8000-000000000002', 'cBundletag', 'B', 'cBundlename', 'Privileged', 'nDocs', 2, 'nBytes', 500),
      jsonb_build_object('nBundleid', 'b1000000-0000-4000-8000-000000000003', 'cBundletag', 'C', 'cBundlename', 'Exhibits',   'nDocs', 2, 'nBytes', 30),
      jsonb_build_object('nBundleid', NULL, 'cBundletag', NULL, 'cBundlename', NULL, 'nDocs', 1, 'nBytes', 5)), sz);

  -- Sizes for A: Privileged is not there at all (no name, no count, no bytes); Exhibits without its hidden sub-folder.
  sz := pg_temp.sizes(jsonb_build_object('nCaseid', c1, 'nMasterid', a));
  PERFORM pg_temp.ok('A: sizes rows without the hidden folder', sz = jsonb_build_array(
      jsonb_build_object('nBundleid', 'b1000000-0000-4000-8000-000000000001', 'cBundletag', 'A', 'cBundlename', 'Pleadings', 'nDocs', 3, 'nBytes', 150),
      jsonb_build_object('nBundleid', 'b1000000-0000-4000-8000-000000000003', 'cBundletag', 'C', 'cBundlename', 'Exhibits',  'nDocs', 1, 'nBytes', 10),
      jsonb_build_object('nBundleid', NULL, 'cBundletag', NULL, 'cBundlename', NULL, 'nDocs', 1, 'nBytes', 5)), sz);
  PERFORM pg_temp.ok('A: the hidden folder''s name appears nowhere', position('Privileged' IN sz::text) = 0 AND position('Witness X' IN sz::text) = 0, sz);

  -- The sizes table and the Total bundle size tile agree (D3 a).
  PERFORM pg_temp.ok('A: tile bytes = sum of the sizes rows',
    (SELECT sum((e->>'nBytes')::bigint) FROM jsonb_array_elements(sz) e) = (got->'totals'->>'nBytes')::bigint, sz);

  -- A folder loop ends; a hide row in ANOTHER case changes nothing here.
  got := pg_temp.bd('et_activity_bundledata_scoped', jsonb_build_object('nCaseid', 'c3000000-0000-4000-8000-000000000000', 'nMasterid', a));
  PERFORM pg_temp.ok('C3: a folder loop hidden from A ends (only root Z and its file)',
    got->'totals' = '{"nBids": 1, "nBDids": 1, "nBytes": 2}'::jsonb, got);
  sz := pg_temp.sizes(jsonb_build_object('nCaseid', 'c3000000-0000-4000-8000-000000000000', 'nMasterid', b));
  PERFORM pg_temp.ok('C3: sizes over a loop end (the loop has no top-level folder)',
    sz = jsonb_build_array(jsonb_build_object('nBundleid', 'b3000000-0000-4000-8000-00000000000c', 'cBundletag', 'Z', 'cBundlename', 'Root Z', 'nDocs', 1, 'nBytes', 2)), sz);

  -- No caller or no case: refused, nothing answered.
  PERFORM pg_temp.ok('no caller: bundledata raises',
    pg_temp.raises(format('SELECT public.et_activity_bundledata_scoped(%L::json, %L, %L)', jsonb_build_object('nCaseid', c1), 'x1', 'x2')));
  PERFORM pg_temp.ok('blank caller: sizes raises',
    pg_temp.raises(format('SELECT public.et_case_bundle_sizes_scoped(%L::json, %L)', jsonb_build_object('nCaseid', c1, 'nMasterid', ''), 'x3')));
  PERFORM pg_temp.ok('no case: sizes raises',
    pg_temp.raises(format('SELECT public.et_case_bundle_sizes_scoped(%L::json, %L)', jsonb_build_object('nMasterid', a), 'x4')));

  -- An empty case: zeros, and no "in no folder" row.
  got := pg_temp.bd('et_activity_bundledata_scoped', jsonb_build_object('nCaseid', 'c9000000-0000-4000-8000-000000000000', 'nMasterid', a));
  PERFORM pg_temp.ok('empty case: zeros', got = '{"types": {}, "totals": {"nBids": 0, "nBDids": 0, "nBytes": 0}}'::jsonb, got);
  sz := pg_temp.sizes(jsonb_build_object('nCaseid', 'c9000000-0000-4000-8000-000000000000', 'nMasterid', a));
  PERFORM pg_temp.ok('empty case: no sizes rows', sz = '[]'::jsonb, sz);

  -- The two functions coreapi calls run without JIT: on production (jit on, jit_above_cost 100000) JIT compiling
  -- cost ~1 s per call against ~10 ms of work (dry run 2026-12-16). The helpers carry no SET so they stay inlined.
  PERFORM pg_temp.ok('coreapi entry points run with jit off; helpers stay inlinable (no SET)',
    (SELECT bool_and(p.proconfig @> ARRAY['jit=off']) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
      AND p.proname IN ('et_activity_bundledata_scoped', 'et_case_bundle_sizes_scoped'))
    AND (SELECT bool_and(p.proconfig IS NULL) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
      AND p.proname IN ('et_case_home_visible_folders', 'et_case_home_visible_docs')));

  -- The old function is left untouched, and no row was written.
  PERFORM pg_temp.ok('old et_activity_bundledata unchanged',
    (SELECT h FROM old_defs WHERE proname = 'et_activity_bundledata')
      = (SELECT md5(pg_get_functiondef(p.oid)) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_activity_bundledata'));
  PERFORM pg_temp.ok('no rows written',
    (SELECT count(*) FROM "BMPermission") = 4 AND (SELECT count(*) FROM "BDPermission") = 1
    AND (SELECT count(*) FROM "BundleMaster") = 12 AND (SELECT count(*) FROM "BundleDetail") = 16 AND (SELECT count(*) FROM "SectionMaster") = 5);
END
$t$;

-- Re-runnable: the script again changes nothing and the figures stay.
\if :{?after}
\i :after
\endif
DO $t$
BEGIN
  PERFORM pg_temp.ok('re-run: same figures for A',
    pg_temp.bd('et_activity_bundledata_scoped', '{"nCaseid": "c1000000-0000-4000-8000-000000000000", "nMasterid": "a0000000-0000-4000-8000-00000000000a"}')->'totals'
      = '{"nBids": 3, "nBDids": 5, "nBytes": 165}'::jsonb);
END $t$;

-- Rollback: the 4 new functions go, the old one stays as it was.
\if :{?rollback}
\i :rollback
DO $t$
BEGIN
  PERFORM pg_temp.ok('rollback: the 4 new functions are gone',
    NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                 AND p.proname IN ('et_activity_bundledata_scoped', 'et_case_bundle_sizes_scoped',
                                   'et_case_home_visible_docs', 'et_case_home_visible_folders')));
  PERFORM pg_temp.ok('rollback: old et_activity_bundledata unchanged',
    (SELECT h FROM old_defs WHERE proname = 'et_activity_bundledata')
      = (SELECT md5(pg_get_functiondef(p.oid)) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_activity_bundledata'));
END $t$;
\endif

\echo 'ALL PASS'
