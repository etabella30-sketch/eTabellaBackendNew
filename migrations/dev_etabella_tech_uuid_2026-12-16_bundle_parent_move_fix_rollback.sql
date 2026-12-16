-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_bundle_parent_move_fix.sql: puts back exactly what was there before.
--   * "Bundle J" 98bd0fb6 under "Bundle_J1" 0bc9531a again (the parent loop) and "Bundle A2_" cb8ac769 pointing at the
--     missing 89c106a2 again, with the depths and descendant counts found on 2026-12-16 (Bundle J 0/833, Bundle_J1
--     0/833, Bundle_J2 0/105, Bundle A2_ 0/9); the trigger takes the moved files back off Bundle J - Factual Exhibits
--     and Bundle A. Only when the four folders are in the repaired state; otherwise this part is skipped.
--   * sym.fn_bundle_parent_move() as created on 2026-05-20 (folder moves fail again). Last, because the parent changes
--     above need the fixed trigger.
-- Only "last_modified_at" of the touched rows cannot be put back. One transaction; refuses any database but
-- etabella_tech_uuid and the scratch test databases.
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
DECLARE v_src text;
BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_loopfix%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
  SELECT md5(replace(p.prosrc, E'\r', '')) INTO v_src FROM pg_proc p
   WHERE p.pronamespace = 'sym'::regnamespace AND p.proname = 'fn_bundle_parent_move';
  IF v_src IS DISTINCT FROM 'c4954bf719431446a649f97a9cd8d38b' AND v_src IS DISTINCT FROM '33a6d5c5d59da48282a9df04216ce20f' THEN
    RAISE EXCEPTION 'Drift: sym.fn_bundle_parent_move() is neither the fixed nor the 2026-05-20 version (md5 %). Nothing was changed.', v_src;
  END IF;
END
$guard$;

DO $undo$
BEGIN
  IF (SELECT count(*) FROM public."BundleMaster" b
       WHERE (b."nBundleid", b."nParentBundleid") IN (
         ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
         ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid),
         ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid),
         ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, '4441d3a6-6add-4bdd-b554-39806bc031d2'::uuid))) <> 4 THEN
    RAISE NOTICE 'Folders are not in the repaired state; folder part skipped.';
    RETURN;
  END IF;
  IF (SELECT md5(replace(p.prosrc, E'\r', '')) FROM pg_proc p WHERE p.pronamespace = 'sym'::regnamespace AND p.proname = 'fn_bundle_parent_move')
     <> 'c4954bf719431446a649f97a9cd8d38b' THEN
    RAISE EXCEPTION 'The folders are repaired but the trigger is not the fixed one; the parent changes cannot run. Nothing was changed.';
  END IF;
  UPDATE public."BundleMaster" SET "nParentBundleid" = '0bc9531a-91c7-4b60-a11f-77179e811cc2'
   WHERE "nBundleid" = '98bd0fb6-381a-482d-91e9-42c1824476b7' AND "nParentBundleid" = '1f8c62d7-63b4-45f0-8755-bc7c18410aa6';
  UPDATE public."BundleMaster" SET "nParentBundleid" = '89c106a2-6e1a-43b6-8f4b-43ce82829dbf'
   WHERE "nBundleid" = 'cb8ac769-553f-478a-ad49-26c6f616600b' AND "nParentBundleid" = '4441d3a6-6add-4bdd-b554-39806bc031d2';
  UPDATE public."BundleMaster" b SET "nHierarchyDepth" = v.depth, "nFileCountDescendant" = v.files
    FROM (VALUES ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, 0::smallint, 833),
                 ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, 0::smallint, 833),
                 ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, 0::smallint, 105),
                 ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, 0::smallint, 9)) AS v(id, depth, files)
   WHERE b."nBundleid" = v.id;
  RAISE NOTICE 'Folders put back as found on 2026-12-16.';
END
$undo$;

-- sym.fn_bundle_parent_move() as created on 2026-05-20
CREATE OR REPLACE FUNCTION sym.fn_bundle_parent_move()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_subtree_total INT;
  v_new_depth     INT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW."nParentBundleid" IS NULL THEN
      NEW."nHierarchyDepth" := 0;
    ELSE
      SELECT "nHierarchyDepth" + 1 INTO v_new_depth
      FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid";
      NEW."nHierarchyDepth" := COALESCE(v_new_depth, 0);
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE — only react if parent really changed.
  IF OLD."nParentBundleid" IS NOT DISTINCT FROM NEW."nParentBundleid" THEN
    RETURN NEW;
  END IF;

  v_subtree_total := COALESCE(NEW."nFileCountDescendant", 0);

  -- Subtract from old ancestor chain (cycle-guarded).
  IF OLD."nParentBundleid" IS NOT NULL AND v_subtree_total > 0 THEN
    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path, false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = OLD."nParentBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" - v_subtree_total
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;

  -- Add to new ancestor chain (cycle-guarded).
  IF NEW."nParentBundleid" IS NOT NULL AND v_subtree_total > 0 THEN
    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path, false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" + v_subtree_total
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;

  -- Refresh depth for the moved node…
  IF NEW."nParentBundleid" IS NULL THEN
    NEW."nHierarchyDepth" := 0;
  ELSE
    SELECT "nHierarchyDepth" + 1 INTO v_new_depth
    FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid";
    NEW."nHierarchyDepth" := COALESCE(v_new_depth, 0);
  END IF;

  -- …and cascade depth to its subtree.
  WITH RECURSIVE down AS (
    SELECT NEW."nBundleid"      AS "nBundleid",
           NEW."nHierarchyDepth" AS depth,
           ARRAY[NEW."nBundleid"] AS path,
           false AS is_cycle
    UNION ALL
    SELECT b."nBundleid", d.depth + 1,
           d.path || b."nBundleid",
           b."nBundleid" = ANY(d.path)
    FROM "BundleMaster" b
    JOIN down d ON b."nParentBundleid" = d."nBundleid"
    WHERE NOT d.is_cycle
  )
  UPDATE "BundleMaster" bm
  SET "nHierarchyDepth" = down.depth
  FROM down
  WHERE bm."nBundleid" = down."nBundleid"
    AND bm."nBundleid" <> NEW."nBundleid"
    AND NOT down.is_cycle;

  RETURN NEW;
END $function$

;

COMMIT;
