-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 12:52:47-12:53:00 IST on the owner's "Yes, option 1",
-- file md5 050f071a (before this header). Before: sym.fn_bundle_parent_move md5 33a6d5c5, the 4 folders as described
-- below, BundleMaster 27147 rows. After: fn md5 c4954bf7; 6 rows changed (98bd0fb6 -> 1f8c62d7 depth 1 desc 833;
-- 0bc9531a depth 2 desc 728; 17e50e1e depth 2 desc 105; cb8ac769 -> 4441d3a6 depth 1 desc 9; 1f8c62d7 desc 1124 -> 1957;
-- 4441d3a6 desc 29 -> 38); row counts unchanged; owner's Case Home size table = tile (6,207 docs, 33,583,975,034 bytes);
-- the 4 folders stay hidden from the two members who hide Bundle A and Bundle J - Factual Exhibits. One dry run in a
-- rolled-back transaction first. Evidence shows Bundle J (833) under Bundle J - Factual Exhibits (1,957).
-- =====================================================================================================================
-- Folder moves: trigger fix + repair of the folder loop on case "Prvo Plinarsko Drustvo d.o.o. v Gazprom Export LLC"
-- (2026-12-16, owner: repair (a) then option 1; write-up S1-caseactivity-counts-findings-2026-12-16.md, sections
-- "Bundle J folder loop" and "Repair (a) approved").
--
-- 1. TRIGGER FIX. sym.fn_bundle_parent_move() (migration 2026-05-20_bundle_file_counts; it sits in schema "sym" because
--    the role's search_path is sym, public) fails on EVERY real change of a folder's parent:
--      recursive query "down" column 2 has type smallint in non-recursive term but type integer overall
--    ("nHierarchyDepth" is SMALLINT, 2026-05-20_bundle_depth; "depth + 1" is integer). So every folder move has failed
--    since 2026-05-20, Admin > Documents "Move to" for folders included. Two changes, nothing else:
--      a. the depth cascade casts the start depth: NEW."nHierarchyDepth"::int;
--      b. the two upward walks (take the moved files off the old ancestors, add them to the new ones) start at and go on
--         through folders other than the moved one. A valid move never meets the moved folder above itself; inside a
--         parent loop it does, and a BEFORE trigger may not update its own row ("tuple to be updated was already
--         modified by an operation triggered by the current command").
-- 2. LOOP REPAIR (case ca881056-8ae4-4a66-a793-47d9347d4de4, shared Master Bundle section b2fbd99c-...): "Bundle J"
--    98bd0fb6 and "Bundle_J1" 0bc9531a were each other's parent (old cut/paste, before 2026-05-20), with
--    "Bundle_J2_Respondent's Factual Exhibits" 17e50e1e under Bundle J; "Bundle A2_ POs, PTs, Hearing Schedule, JSs"
--    cb8ac769 pointed at a parent (89c106a2) that no longer exists. 842 documents could not be browsed.
--      Bundle J    -> under "Bundle J - Factual Exhibits" 1f8c62d7 (its hides apply: two members hide that bundle)
--      Bundle A2_  -> under "Bundle A - Arbitration Submissions and Orders" 4441d3a6 (same two members hide it)
--    The trigger then fixes depths and the counts of the old and new ancestors. One counter it cannot get right from
--    inside a loop: the formerly looped folders' "nFileCountDescendant" is recounted from their sub-trees (only
--    Bundle_J1 changes: 833 -> 728). Only applied when the four folders are exactly as found on 2026-12-16; already
--    repaired: skipped; any other state: the whole script stops. On a database without these folders: skipped.
-- 3. CHECKS before COMMIT: the moved folders hang where intended, and in that section every folder's depth and
--    descendant count equal a full recount. Any difference stops the whole script.
--
-- One transaction. Refuses to run on any database but etabella_tech_uuid and the scratch test databases, and when
-- sym.fn_bundle_parent_move() is neither the 2026-05-20 version nor this fixed one. Re-runnable.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_bundle_parent_move_fix_rollback.sql (puts the loop, the counters and the
-- old trigger back exactly). Test (scratch database only): dev_etabella_tech_uuid_2026-12-16_bundle_parent_move_fix_test.sql.
-- No coreapi or front-end change.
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
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Drift: sym.fn_bundle_parent_move() does not exist. Nothing was changed.';
  END IF;
  IF v_src NOT IN ('33a6d5c5d59da48282a9df04216ce20f', 'c4954bf719431446a649f97a9cd8d38b') THEN
    RAISE EXCEPTION 'Drift: sym.fn_bundle_parent_move() is not the 2026-05-20 version (md5 %). Nothing was changed.', v_src;
  END IF;
END
$guard$;

-- 1. Trigger fix (the 2026-05-20 function with the two changes above).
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
      FROM "BundleMaster" WHERE "nBundleid" = OLD."nParentBundleid" AND "nBundleid" <> NEW."nBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle AND b."nBundleid" <> NEW."nBundleid"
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
      FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid" AND "nBundleid" <> NEW."nBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle AND b."nBundleid" <> NEW."nBundleid"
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
           NEW."nHierarchyDepth"::int AS depth,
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

-- 2. Loop repair.
DO $repair$
DECLARE
  v_found int;
  v_before int;
  v_after int;
BEGIN
  SELECT count(*) INTO v_found FROM public."BundleMaster"
   WHERE "nBundleid" IN ('98bd0fb6-381a-482d-91e9-42c1824476b7', '0bc9531a-91c7-4b60-a11f-77179e811cc2',
                         '17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8', 'cb8ac769-553f-478a-ad49-26c6f616600b');
  IF v_found = 0 THEN
    RAISE NOTICE 'Loop repair: the folders are not in this database; skipped.';
    RETURN;
  END IF;

  -- as found on 2026-12-16
  SELECT count(*) INTO v_before FROM public."BundleMaster" b
   WHERE (b."nBundleid", b."nParentBundleid", b."nSectionid", coalesce(b."nFileCount", -1)) IN (
     ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, '0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid, 0),
     ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid, 728),
     ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid, 105),
     ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, '89c106a2-6e1a-43b6-8f4b-43ce82829dbf'::uuid, 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid, 9))
     AND NOT EXISTS (SELECT 1 FROM public."BundleMaster" x WHERE x."nBundleid" = '89c106a2-6e1a-43b6-8f4b-43ce82829dbf');
  -- already repaired
  SELECT count(*) INTO v_after FROM public."BundleMaster" b
   WHERE (b."nBundleid", b."nParentBundleid") IN (
     ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
     ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid),
     ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid),
     ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, '4441d3a6-6add-4bdd-b554-39806bc031d2'::uuid));
  IF v_after = 4 THEN
    RAISE NOTICE 'Loop repair: already done; skipped.';
    RETURN;
  END IF;
  IF v_before <> 4 THEN
    RAISE EXCEPTION 'Drift: the four folders are not as found on 2026-12-16 (% of 4 match). Nothing was changed.', v_before;
  END IF;
  IF (SELECT count(*) FROM public."BundleMaster" t JOIN public."SectionMaster" s ON s."nSectionid" = t."nSectionid"
       WHERE t."nBundleid" IN ('1f8c62d7-63b4-45f0-8755-bc7c18410aa6', '4441d3a6-6add-4bdd-b554-39806bc031d2')
         AND t."nParentBundleid" IS NULL AND t."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'
         AND s."cFoldertype" = 'MB' AND s."nUserid" IS NULL) <> 2 THEN
    RAISE EXCEPTION 'Drift: Bundle J - Factual Exhibits or Bundle A is no longer a top-level shared folder of the section. Nothing was changed.';
  END IF;

  UPDATE public."BundleMaster" SET "nParentBundleid" = '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'
   WHERE "nBundleid" = '98bd0fb6-381a-482d-91e9-42c1824476b7' AND "nParentBundleid" = '0bc9531a-91c7-4b60-a11f-77179e811cc2';
  UPDATE public."BundleMaster" SET "nParentBundleid" = '4441d3a6-6add-4bdd-b554-39806bc031d2'
   WHERE "nBundleid" = 'cb8ac769-553f-478a-ad49-26c6f616600b' AND "nParentBundleid" = '89c106a2-6e1a-43b6-8f4b-43ce82829dbf';

  -- the formerly looped folders: descendant count = files in their own sub-tree (the tree has no loop any more)
  WITH RECURSIVE sub(top, id) AS (
    SELECT b."nBundleid", b."nBundleid" FROM public."BundleMaster" b
     WHERE b."nBundleid" IN ('98bd0fb6-381a-482d-91e9-42c1824476b7', '0bc9531a-91c7-4b60-a11f-77179e811cc2', '17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8')
    UNION
    SELECT s.top, c."nBundleid" FROM public."BundleMaster" c JOIN sub s ON c."nParentBundleid" = s.id
  ), want AS (
    SELECT s.top, sum(coalesce(b."nFileCount", 0))::int n FROM sub s JOIN public."BundleMaster" b ON b."nBundleid" = s.id GROUP BY s.top
  )
  UPDATE public."BundleMaster" b SET "nFileCountDescendant" = w.n
    FROM want w WHERE b."nBundleid" = w.top AND b."nFileCountDescendant" IS DISTINCT FROM w.n;
  RAISE NOTICE 'Loop repair: done.';
END
$repair$;

-- 3. Checks: the section's folders all hang from a top-level folder and carry the depth and descendant count of a full
--    recount; otherwise everything above is undone.
DO $check$
DECLARE v_bad int; v_unreached int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public."BundleMaster" WHERE "nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1') THEN
    RETURN;
  END IF;
  WITH RECURSIVE sec AS (
    SELECT * FROM public."BundleMaster" WHERE "nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'
  ), sub(top, id) AS (
    SELECT "nBundleid", "nBundleid" FROM sec
    UNION
    SELECT s.top, c."nBundleid" FROM sec c JOIN sub s ON c."nParentBundleid" = s.id
  ), want AS (
    SELECT s.top, sum(coalesce(b."nFileCount", 0))::int n FROM sub s JOIN sec b ON b."nBundleid" = s.id GROUP BY s.top
  ), dep AS (
    SELECT "nBundleid", 0 AS d, ARRAY["nBundleid"] AS path FROM sec WHERE "nParentBundleid" IS NULL
    UNION ALL
    SELECT c."nBundleid", dep.d + 1, dep.path || c."nBundleid" FROM sec c JOIN dep ON c."nParentBundleid" = dep."nBundleid"
     WHERE NOT c."nBundleid" = ANY (dep.path)
  )
  SELECT count(*) FILTER (WHERE b."nFileCountDescendant" IS DISTINCT FROM w.n OR b."nHierarchyDepth" IS DISTINCT FROM dep.d),
         count(*) FILTER (WHERE dep.d IS NULL)
    INTO v_bad, v_unreached
    FROM sec b JOIN want w ON w.top = b."nBundleid" LEFT JOIN dep ON dep."nBundleid" = b."nBundleid";
  IF v_bad > 0 OR v_unreached > 0 THEN
    RAISE EXCEPTION 'Check failed: % folder(s) with a depth or count different from a full recount, % not reachable from a top-level folder. Everything is undone.', v_bad, v_unreached;
  END IF;
  RAISE NOTICE 'Check: section b2fbd99c, every folder reachable, depths and counts equal a full recount.';
END
$check$;

COMMIT;
