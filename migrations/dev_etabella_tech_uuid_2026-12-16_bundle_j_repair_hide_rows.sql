-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 13:04:12-13:04:21 IST on the owner's "Yes, add 8 rows",
-- file md5 efdec581 (before this header). BMPermission 1418 -> 1426. One dry run in a rolled-back transaction first.
-- Rows added ("nBMPid"):
--   23f6bf44: 6c905f54-aaef-40cb-b0d2-a51f79e02c70 (98bd0fb6)  4c1485ae-cb75-46e7-b0ec-ee5a80cee9d3 (0bc9531a)
--             0eb911a7-97ad-46ed-b3a9-33695bdd28de (17e50e1e)  0e06d666-c25f-475a-bfc2-15617571acc4 (cb8ac769)
--   621686b2: cee1b687-2975-4885-9e97-9bc465494e3f (98bd0fb6)  9dc9fb6c-3329-4dea-b009-5f2172ae8cff (0bc9531a)
--             385f73e9-7138-4e06-855e-d43542029ac0 (17e50e1e)  413d218b-0e6e-4927-8f06-716c412ef3da (cb8ac769)
-- After: et_bundle_search as either member for "Bundle_J", "Bundle A2", "J1" returns 0 rows (before: the 4 folders plus
-- the hidden Bundle J - Factual Exhibits / Bundle A above them); the owner's results unchanged.
-- =====================================================================================================================
-- Hide rows for the four folders moved by dev_etabella_tech_uuid_2026-12-16_bundle_parent_move_fix.sql (finding R1,
-- 2026-12-16, owner: "Yes, add 8 rows"; write-up S1-caseactivity-counts-findings-2026-12-16.md).
--
-- A folder hide is one "BMPermission" row per folder, written for the folder and the folders below it when the hide is
-- set; readers check the folder's own row. Admin > Documents "Move to" (et_admin_move_bundles) therefore copies the
-- destination's hide rows onto the moved tree. The loop repair moved four folders with a plain UPDATE and copied none,
-- so for the two members who hide "Bundle J - Factual Exhibits" and "Bundle A" the Evidence "Search folders" box
-- (et_bundle_search) returned the four folders AND, through its ancestor walk, the hidden bundles' names, tags and counts.
--
-- This script does what "Move to" would have done: for every member with a hide row on the new parent, a row on each
-- moved folder (same "nTRid"), where none exists yet.
--   "Bundle J - Factual Exhibits" 1f8c62d7 -> "Bundle J" 98bd0fb6, "Bundle_J1" 0bc9531a, "Bundle_J2_..." 17e50e1e
--   "Bundle A - Arbitration Submissions and Orders" 4441d3a6 -> "Bundle A2_ POs, PTs, Hearing Schedule, JSs" cb8ac769
-- On 2026-12-16: members 23f6bf44 and 621686b2 -> 8 rows. Inserts only (access is narrowed, never widened); no row is
-- changed or removed. Runs only when the four folders are in their repaired place. Re-runnable (adds nothing twice).
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_bundle_j_repair_hide_rows_rollback.sql (deletes exactly the rows this
-- script added, by the ids it records in its header after the apply; needs its own approval).
-- =====================================================================================================================

\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_loopfix%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
  IF (SELECT count(*) FROM public."BundleMaster" b
       WHERE (b."nBundleid", b."nParentBundleid") IN (
         ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
         ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid),
         ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, '98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid),
         ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, '4441d3a6-6add-4bdd-b554-39806bc031d2'::uuid))) <> 4 THEN
    RAISE EXCEPTION 'The four folders are not in their repaired place; run the loop repair first. Nothing was changed.';
  END IF;
END
$guard$;

WITH moved(id, parent) AS (
  VALUES ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
         ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
         ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
         ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, '4441d3a6-6add-4bdd-b554-39806bc031d2'::uuid)
), deny AS (
  SELECT DISTINCT ON (p."nUserid", m.id) p."nUserid", m.id, p."nTRid"
    FROM moved m JOIN public."BMPermission" p ON p."nBundleid" = m.parent
)
INSERT INTO public."BMPermission" ("nUserid", "nBundleid", "nTRid")
SELECT d."nUserid", d.id, d."nTRid" FROM deny d
 WHERE NOT EXISTS (SELECT 1 FROM public."BMPermission" x WHERE x."nUserid" = d."nUserid" AND x."nBundleid" = d.id);

-- Check: every member who hides a new parent now hides each folder moved under it; otherwise everything is undone.
DO $check$
DECLARE v_missing int;
BEGIN
  WITH moved(id, parent) AS (
    VALUES ('98bd0fb6-381a-482d-91e9-42c1824476b7'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
           ('0bc9531a-91c7-4b60-a11f-77179e811cc2'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
           ('17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8'::uuid, '1f8c62d7-63b4-45f0-8755-bc7c18410aa6'::uuid),
           ('cb8ac769-553f-478a-ad49-26c6f616600b'::uuid, '4441d3a6-6add-4bdd-b554-39806bc031d2'::uuid))
  SELECT count(*) INTO v_missing FROM moved m JOIN public."BMPermission" p ON p."nBundleid" = m.parent
   WHERE NOT EXISTS (SELECT 1 FROM public."BMPermission" x WHERE x."nUserid" = p."nUserid" AND x."nBundleid" = m.id);
  IF v_missing > 0 THEN
    RAISE EXCEPTION 'Check failed: % hide row(s) still missing. Everything is undone.', v_missing;
  END IF;
  RAISE NOTICE 'Check: every member hiding Bundle J - Factual Exhibits or Bundle A now hides the folders moved under it.';
END
$check$;

COMMIT;
