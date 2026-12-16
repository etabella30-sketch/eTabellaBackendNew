-- =====================================================================================================================
-- TEST for 10-sym-bundle-triggers.sql. Scratch databases only (perm_* / etabella_scratch_*). Everything it writes is
-- rolled back at the end. Prints PASS lines; the first failure stops it with FAIL n.
--
--   docker exec -i iso-postgres psql -U postgres -X -d <scratch db> < docker/isolated/db/10-sym-bundle-triggers.test.sql
--
-- RED (2026-12-16): on a schema-only copy of the isolated "etabella" without 10-sym-bundle-triggers.sql it fails at 1
-- (no trigger); with the triggers but the isolated copy's own nullable "nFileCountDescendant" (no default) it fails at
-- 2 (counts stay NULL). With the 2026-05-20 parent-move body it fails at 3 with production's error of 2026-05-20..12-16:
-- recursive query "down" column 2 has type smallint in non-recursive term but type integer overall.
-- =====================================================================================================================
\set ON_ERROR_STOP on
DO $g$ BEGIN
  IF NOT (current_database() LIKE 'etabella\_scratch\_%' OR current_database() LIKE 'perm\_%') THEN
    RAISE EXCEPTION 'Scratch databases only (perm_*, etabella_scratch_*); refused on "%".', current_database();
  END IF;
END $g$;
BEGIN;
SET LOCAL statement_timeout = '20s';

DO $t$ BEGIN
  IF (SELECT count(*) FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
       WHERE NOT t.tgisinternal AND t.tgenabled <> 'D' AND p.pronamespace = 'sym'::regnamespace
         AND (t.tgrelid, t.tgname, p.proname) IN (
             ('public."BundleMaster"'::regclass, 'trg_bundlemaster_parent_move', 'fn_bundle_parent_move'),
             ('public."BundleMaster"'::regclass, 'trg_bundlemaster_delete_cascade', 'fn_bundle_delete_cascade'),
             ('public."BundleDetail"'::regclass, 'trg_bundledetail_filecount', 'fn_bundle_filecount_bd_change'))) <> 3
  THEN RAISE EXCEPTION 'FAIL 1: production''s three folder triggers (sym functions) are not all in place'; END IF;
  RAISE NOTICE 'PASS 1 the three folder triggers call the sym functions';
END $t$;

-- fixture: one section, folders A > A1 > A11, B; files: A 1, A1 2, A11 3, B 1 (live) + 1 deleted in A11
CREATE TEMP TABLE tf(k text PRIMARY KEY, id uuid) ON COMMIT DROP;
INSERT INTO tf VALUES ('sec', gen_random_uuid()), ('A', gen_random_uuid()), ('A1', gen_random_uuid()),
                      ('A11', gen_random_uuid()), ('B', gen_random_uuid());
CREATE FUNCTION pg_temp.i(p text) RETURNS uuid LANGUAGE sql AS $f$ SELECT id FROM tf WHERE k = p $f$;
INSERT INTO public."SectionMaster" ("nSectionid", "cFolder", "cFoldertype") VALUES (pg_temp.i('sec'), 'trigger test', 'MB');
INSERT INTO public."BundleMaster" ("nBundleid", "nParentBundleid", "nSectionid", "cBundlename") VALUES
  (pg_temp.i('A'), NULL, pg_temp.i('sec'), 'A'), (pg_temp.i('B'), NULL, pg_temp.i('sec'), 'B');
INSERT INTO public."BundleMaster" ("nBundleid", "nParentBundleid", "nSectionid", "cBundlename") VALUES
  (pg_temp.i('A1'), pg_temp.i('A'), pg_temp.i('sec'), 'A1');
INSERT INTO public."BundleMaster" ("nBundleid", "nParentBundleid", "nSectionid", "cBundlename") VALUES
  (pg_temp.i('A11'), pg_temp.i('A1'), pg_temp.i('sec'), 'A11');
INSERT INTO public."BundleDetail" ("nBundleid", "nSectionid", "cFilename", "cStatus")
SELECT pg_temp.i(f), pg_temp.i('sec'), f || '-' || g, 'C'
  FROM (VALUES ('A', 1), ('A1', 2), ('A11', 3), ('B', 1)) v(f, n), generate_series(1, v.n) g;
INSERT INTO public."BundleDetail" ("nBundleid", "nSectionid", "cFilename", "cStatus") VALUES (pg_temp.i('A11'), pg_temp.i('sec'), 'gone', 'D');

-- folders of the section whose stored depth / counts differ from a full recount
CREATE FUNCTION pg_temp.bad() RETURNS int LANGUAGE sql AS $f$
  WITH RECURSIVE sec AS (SELECT * FROM public."BundleMaster" WHERE "nSectionid" = pg_temp.i('sec')),
  own AS (SELECT b."nBundleid", count(d."nBundledetailid") FILTER (WHERE d."cStatus" = 'C')::int n
            FROM sec b LEFT JOIN public."BundleDetail" d ON d."nBundleid" = b."nBundleid" GROUP BY 1),
  sub(top, id) AS (SELECT "nBundleid", "nBundleid" FROM sec UNION SELECT s.top, c."nBundleid" FROM sec c JOIN sub s ON c."nParentBundleid" = s.id),
  des AS (SELECT s.top, sum(o.n)::int n FROM sub s JOIN own o ON o."nBundleid" = s.id GROUP BY 1),
  dep AS (SELECT "nBundleid", 0 d, ARRAY["nBundleid"] path FROM sec WHERE "nParentBundleid" IS NULL
          UNION ALL SELECT c."nBundleid", dep.d + 1, dep.path || c."nBundleid" FROM sec c JOIN dep ON c."nParentBundleid" = dep."nBundleid" WHERE NOT c."nBundleid" = ANY (dep.path))
  SELECT count(*)::int FROM sec b JOIN own o USING ("nBundleid") JOIN des ON des.top = b."nBundleid" LEFT JOIN dep USING ("nBundleid")
   WHERE b."nFileCount" IS DISTINCT FROM o.n OR b."nFileCountDescendant" IS DISTINCT FROM des.n OR b."nHierarchyDepth" IS DISTINCT FROM dep.d
$f$;
CREATE FUNCTION pg_temp.f(p text) RETURNS public."BundleMaster" LANGUAGE sql AS $f$ SELECT * FROM public."BundleMaster" WHERE "nBundleid" = pg_temp.i(p) $f$;

DO $t$ BEGIN
  IF pg_temp.bad() <> 0 OR (pg_temp.f('A'))."nFileCountDescendant" IS DISTINCT FROM 6 OR (pg_temp.f('A11'))."nHierarchyDepth" IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'FAIL 2: new folders / files do not keep depth and counts (bad %, A desc %, A11 depth %)',
      pg_temp.bad(), (pg_temp.f('A'))."nFileCountDescendant", (pg_temp.f('A11'))."nHierarchyDepth"; END IF;
  RAISE NOTICE 'PASS 2 inserts keep depth and counts (A holds 6 live files, A11 at depth 2)';
END $t$;

-- 3: a folder move (what Admin > Documents "Move to" does) works and keeps everything right
UPDATE public."BundleMaster" SET "nParentBundleid" = pg_temp.i('B') WHERE "nBundleid" = pg_temp.i('A1');
DO $t$ BEGIN
  IF pg_temp.bad() <> 0 OR (pg_temp.f('B'))."nFileCountDescendant" IS DISTINCT FROM 6 OR (pg_temp.f('A'))."nFileCountDescendant" IS DISTINCT FROM 1
     OR (pg_temp.f('A11'))."nHierarchyDepth" IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'FAIL 3: move A1 under B (bad %)', pg_temp.bad(); END IF;
  RAISE NOTICE 'PASS 3 folder move: counts follow the files, depths follow the folder';
END $t$;

-- 4: to the top level, then a file moves folder, then a file is deleted
UPDATE public."BundleMaster" SET "nParentBundleid" = NULL WHERE "nBundleid" = pg_temp.i('A11');
UPDATE public."BundleDetail" SET "nBundleid" = pg_temp.i('A') WHERE "cFilename" = 'B-1' AND "nSectionid" = pg_temp.i('sec');
DELETE FROM public."BundleDetail" WHERE "cFilename" = 'A1-1' AND "nSectionid" = pg_temp.i('sec');
DO $t$ BEGIN
  IF pg_temp.bad() <> 0 OR (pg_temp.f('A11'))."nHierarchyDepth" IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FAIL 4: top level / file move / file delete (bad %)', pg_temp.bad(); END IF;
  RAISE NOTICE 'PASS 4 to the top level, file moved, file deleted';
END $t$;

-- 5: deleting a folder takes its files off its ancestors
DELETE FROM public."BundleDetail" WHERE "nBundleid" = pg_temp.i('A1');
DELETE FROM public."BundleMaster" WHERE "nBundleid" = pg_temp.i('A1');
DO $t$ BEGIN
  IF (pg_temp.f('B'))."nFileCountDescendant" IS DISTINCT FROM 0 OR pg_temp.bad() <> 0 THEN RAISE EXCEPTION 'FAIL 5: folder delete (B desc %, bad %)', (pg_temp.f('B'))."nFileCountDescendant", pg_temp.bad(); END IF;
  RAISE NOTICE 'PASS 5 folder delete';
END $t$;

-- 6: a parent loop made by hand (as old cut/paste did) does not hang or fail the trigger
UPDATE public."BundleMaster" SET "nParentBundleid" = pg_temp.i('A11') WHERE "nBundleid" = pg_temp.i('A');
UPDATE public."BundleMaster" SET "nParentBundleid" = pg_temp.i('A') WHERE "nBundleid" = pg_temp.i('A11');
DO $t$ BEGIN
  IF (pg_temp.f('A11'))."nParentBundleid" IS DISTINCT FROM pg_temp.i('A') OR (pg_temp.f('A'))."nParentBundleid" IS DISTINCT FROM pg_temp.i('A11') THEN
    RAISE EXCEPTION 'FAIL 6: loop not made'; END IF;
  RAISE NOTICE 'PASS 6 a parent loop is survived (ends, no error)';
END $t$;

ROLLBACK;
\echo ALL TRIGGER TEST CHECKS PASSED
