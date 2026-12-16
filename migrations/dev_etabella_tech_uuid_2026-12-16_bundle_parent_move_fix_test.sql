-- =====================================================================================================================
-- TEST for dev_etabella_tech_uuid_2026-12-16_bundle_parent_move_fix.sql. Scratch databases only (etabella_scratch_loopfix*:
-- sym trigger functions and the triggers of production, the 46 folders of section b2fbd99c). Run AFTER the fix script;
-- every change made here is rolled back at the end. Prints PASS lines; the first failure stops it (FAIL n).
-- Before the fix it fails at check 1 (old trigger) and, with the old trigger forced, every move fails with the smallint
-- error (red run, 2026-12-16).
-- =====================================================================================================================
\set ON_ERROR_STOP on
DO $g$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_loopfix%' THEN
    RAISE EXCEPTION 'Test database only (etabella_scratch_loopfix*); refused on "%".', current_database();
  END IF;
END $g$;
BEGIN;

-- folders of the section whose depth or descendant count differ from a full recount, or that no top-level folder reaches
CREATE FUNCTION pg_temp.bad_folders() RETURNS int LANGUAGE sql AS $f$
  WITH RECURSIVE sec AS (SELECT * FROM public."BundleMaster" WHERE "nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'),
  sub(top, id) AS (SELECT "nBundleid", "nBundleid" FROM sec UNION SELECT s.top, c."nBundleid" FROM sec c JOIN sub s ON c."nParentBundleid" = s.id),
  want AS (SELECT s.top, sum(coalesce(b."nFileCount", 0))::int n FROM sub s JOIN sec b ON b."nBundleid" = s.id GROUP BY s.top),
  dep AS (SELECT "nBundleid", 0 AS d, ARRAY["nBundleid"] AS path FROM sec WHERE "nParentBundleid" IS NULL
          UNION ALL SELECT c."nBundleid", dep.d + 1, dep.path || c."nBundleid" FROM sec c JOIN dep ON c."nParentBundleid" = dep."nBundleid" WHERE NOT c."nBundleid" = ANY (dep.path))
  SELECT count(*)::int FROM sec b JOIN want w ON w.top = b."nBundleid" LEFT JOIN dep ON dep."nBundleid" = b."nBundleid"
   WHERE b."nFileCountDescendant" IS DISTINCT FROM w.n OR dep.d IS NULL OR b."nHierarchyDepth" IS DISTINCT FROM dep.d;
$f$;
CREATE FUNCTION pg_temp.f(p uuid) RETURNS public."BundleMaster" LANGUAGE sql AS $f$ SELECT * FROM public."BundleMaster" WHERE "nBundleid" = p $f$;

DO $t$ BEGIN
  IF (SELECT md5(replace(prosrc, E'\r', '')) FROM pg_proc WHERE pronamespace = 'sym'::regnamespace AND proname = 'fn_bundle_parent_move')
     <> 'c4954bf719431446a649f97a9cd8d38b' THEN RAISE EXCEPTION 'FAIL 1: sym.fn_bundle_parent_move() is not the fixed version'; END IF;
  RAISE NOTICE 'PASS 1 fixed trigger in place';
END $t$;

DO $t$ DECLARE j public."BundleMaster"; j1 public."BundleMaster"; j2 public."BundleMaster"; a2 public."BundleMaster"; BEGIN
  j  := pg_temp.f('98bd0fb6-381a-482d-91e9-42c1824476b7'); j1 := pg_temp.f('0bc9531a-91c7-4b60-a11f-77179e811cc2');
  j2 := pg_temp.f('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'); a2 := pg_temp.f('cb8ac769-553f-478a-ad49-26c6f616600b');
  IF j."nParentBundleid" <> '1f8c62d7-63b4-45f0-8755-bc7c18410aa6' OR j."nHierarchyDepth" <> 1 OR j."nFileCountDescendant" <> 833
    THEN RAISE EXCEPTION 'FAIL 2: Bundle J parent/depth/count %/%/%', j."nParentBundleid", j."nHierarchyDepth", j."nFileCountDescendant"; END IF;
  IF j1."nParentBundleid" <> j."nBundleid" OR j1."nHierarchyDepth" <> 2 OR j1."nFileCountDescendant" <> 728
    THEN RAISE EXCEPTION 'FAIL 2: Bundle_J1 %/%/%', j1."nParentBundleid", j1."nHierarchyDepth", j1."nFileCountDescendant"; END IF;
  IF j2."nParentBundleid" <> j."nBundleid" OR j2."nHierarchyDepth" <> 2 OR j2."nFileCountDescendant" <> 105
    THEN RAISE EXCEPTION 'FAIL 2: Bundle_J2 %/%/%', j2."nParentBundleid", j2."nHierarchyDepth", j2."nFileCountDescendant"; END IF;
  IF a2."nParentBundleid" <> '4441d3a6-6add-4bdd-b554-39806bc031d2' OR a2."nHierarchyDepth" <> 1 OR a2."nFileCountDescendant" <> 9
    THEN RAISE EXCEPTION 'FAIL 2: Bundle A2_ %/%/%', a2."nParentBundleid", a2."nHierarchyDepth", a2."nFileCountDescendant"; END IF;
  RAISE NOTICE 'PASS 2 repaired folders: parents, depths and counts';
END $t$;

DO $t$ BEGIN
  IF pg_temp.bad_folders() <> 0 THEN RAISE EXCEPTION 'FAIL 3: % folder(s) differ from a full recount', pg_temp.bad_folders(); END IF;
  RAISE NOTICE 'PASS 3 whole section equals a full recount';
END $t$;

-- 4: ordinary moves keep every folder right (each rolled back to a savepoint)
SAVEPOINT m;
UPDATE public."BundleMaster" SET "nParentBundleid" = '2cb93da6-cb17-4d06-bd2b-844fb335c102' WHERE "cBundletag" = 'A4' AND "nParentBundleid" = '4441d3a6-6add-4bdd-b554-39806bc031d2';
DO $t$ BEGIN IF pg_temp.bad_folders() <> 0 THEN RAISE EXCEPTION 'FAIL 4a: sub-folder A4 under Bundle B'; END IF; RAISE NOTICE 'PASS 4a sub-folder to another bundle'; END $t$;
ROLLBACK TO SAVEPOINT m;
UPDATE public."BundleMaster" SET "nParentBundleid" = NULL WHERE "cBundletag" = 'A3' AND "nParentBundleid" = '4441d3a6-6add-4bdd-b554-39806bc031d2';
DO $t$ BEGIN IF pg_temp.bad_folders() <> 0 THEN RAISE EXCEPTION 'FAIL 4b: A3 to the top level'; END IF; RAISE NOTICE 'PASS 4b sub-folder to the top level'; END $t$;
ROLLBACK TO SAVEPOINT m;
UPDATE public."BundleMaster" SET "nParentBundleid" = 'bf946bbb-fd05-4a62-9c20-583c1a4ed33b' WHERE "nBundleid" = '9023b6d9-bf13-4d11-a754-00d39b7e460d';
DO $t$ BEGIN IF pg_temp.bad_folders() <> 0 OR (pg_temp.f('9023b6d9-bf13-4d11-a754-00d39b7e460d'))."nHierarchyDepth" <> 1 THEN RAISE EXCEPTION 'FAIL 4c: Bundle I with sub-folders under Bundle H'; END IF; RAISE NOTICE 'PASS 4c bundle with sub-folders under another bundle'; END $t$;
ROLLBACK TO SAVEPOINT m;
UPDATE public."BundleMaster" SET "nParentBundleid" = '2cb93da6-cb17-4d06-bd2b-844fb335c102' WHERE "nBundleid" = '17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8';
DO $t$ BEGIN IF pg_temp.bad_folders() <> 0 OR (pg_temp.f('98bd0fb6-381a-482d-91e9-42c1824476b7'))."nFileCountDescendant" <> 728 THEN RAISE EXCEPTION 'FAIL 4d: Bundle_J2 (105 files) out of Bundle J'; END IF; RAISE NOTICE 'PASS 4d repaired folder moves on, counts follow'; END $t$;
ROLLBACK TO SAVEPOINT m;
INSERT INTO public."BundleMaster" ("nBundleid", "nParentBundleid", "nSectionid", "cBundlename", "nFileCount", "nFileCountDescendant")
VALUES (gen_random_uuid(), '0bc9531a-91c7-4b60-a11f-77179e811cc2', 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1', 'test new folder', 0, 0);
DO $t$ BEGIN IF pg_temp.bad_folders() <> 0 OR (SELECT "nHierarchyDepth" FROM public."BundleMaster" WHERE "cBundlename" = 'test new folder') <> 3 THEN RAISE EXCEPTION 'FAIL 4e: new folder under Bundle_J1'; END IF; RAISE NOTICE 'PASS 4e new folder under Bundle_J1 at depth 3'; END $t$;
ROLLBACK TO SAVEPOINT m;

ROLLBACK;
\echo ALL TEST CHECKS PASSED
