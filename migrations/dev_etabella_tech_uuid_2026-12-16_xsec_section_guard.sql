-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 14:08:09 IST (see below). Section guard for folders and documents (2026-12-16; owner: "D5 yes", then "Yes, send both": one
-- Applied on the owner's "Yes, apply guard" typed in the xsec session, after the index (14:02:35) and F2 (14:04:54).
-- Dry run first (rolled back), then commit; both runs printed current_database() = etabella_tech_uuid. Read-only
-- check after: 13 triggers on the two tables, the 2 guard triggers constraint + deferrable + initially deferred +
-- enabled, functions md5 3c64a931 (folders) / 3ee5802f (documents) = the tested scratch copy; data unchanged (435
-- cross-section links, 2 Case Files documents in a Master Bundle folder, left as the owner decided).
-- table-level guard instead of the per-route fixes F3 Quick Assign and F4 folder create / upload).
-- Write-up: side-session notes xsec-folder-links-findings-2026-12-16.md, "Section guard".
--
-- WHAT IT REFUSES (SQLSTATE 23514 check_violation; the message is what the user sees):
--   Folder (public."BundleMaster"), on INSERT and on UPDATE of "nParentBundleid" / "nSectionid":
--     - its parent folder does not exist ......... "The folder to place this folder in no longer exists."
--     - its parent folder is in another section .. "A folder can only be placed inside a folder of the same section."
--     - its parent is the folder itself or one of its own sub-folders (walk up from the parent with UNION, which stops
--       on any repeat) ............................. "A folder cannot be placed inside itself or one of its own sub-folders."
--     - it changed section but left a sub-folder or a document behind in its old section
--       .............................................. "A folder can only move to another section together with its
--                                                       sub-folders and documents."
--   Document (public."BundleDetail"), on INSERT and on UPDATE of "nBundleid" / "nSectionid":
--     - its folder does not exist .................. "The folder for this document no longer exists."
--     - its folder is in another section ........... "A document can only be placed in a folder of the same section."
--     (A document at the top of its section, "nBundleid" NULL, is fine. Assignments are separate BDAssignment rows and
--      are not touched: on production all 61,637 of them already sit in their folder's section.)
--
-- ONLY THE ROWS BEING CHANGED are checked, and an UPDATE that sets these columns to the values they already had checks
-- nothing. So the cross-section rows left in place (owner D4: 435 links; D6: ALPHA, Demo and Micha are test cases;
-- and 2 documents of a private Case Files section that sit in a shared Master Bundle folder, 2025-09-22/23) keep
-- working: they can be opened, renamed and deleted, their parent can move within its section, and their parent can move
-- to another section (they were already in another section, so nothing new is left behind). Only when such a row's own
-- parent, folder or section is changed must the new place be valid (same section, or the top level of its section).
--
-- WHY AT COMMIT AND NOT IN A "BEFORE" TRIGGER: the app's writers build valid trees through invalid steps inside one
-- transaction, and a BEFORE ROW check would refuse them:
--   - et_assign_bundles (Quick Assign), et_copy_bundles: insert the copied sub-folders still pointing at the source
--     folders (another section), then re-point them at the new copies in a second statement;
--   - et_admin_copy_bundles: inserts a whole tree in one INSERT, so a sub-folder can come before its parent;
--   - et_admin_move_bundles, et_cut_bundles, et_transfer_bundles: change the section of a whole tree in one UPDATE, in
--     no fixed row order, so a sub-folder can be checked before its parent has moved.
-- The guard is therefore a CONSTRAINT TRIGGER, DEFERRABLE INITIALLY DEFERRED: it checks each changed row as it stands
-- at COMMIT. A refused change rolls back the whole transaction, so nothing it touched stays, the counts and depths that
-- trg_bundlemaster_parent_move (sym.fn_bundle_parent_move, fixed 2026-12-16, prosrc md5 c4954bf7) already wrote
-- included. The trigger name order of BEFORE triggers does not apply to it. Loops cannot hang that trigger first: its
-- walks are cycle-guarded (the 2026-12-16 fix).
--
-- HOW THE APP SEES A REFUSAL: the procedure call fails at COMMIT with the message above (db.service query() /
-- executeRef return success false with that text). Nothing is saved. No coreapi or front-end change.
-- Behaviour change for users, only where data would have gone wrong: Quick Assign of a folder whose name is already
-- taken at the target used to hang its sub-folders under the source folder in the other section; it is now refused.
--
-- Not covered (unchanged): a bulk load with session_replication_role = replica skips all ordinary and constraint
-- triggers, this guard included; DELETE is not checked (the delete trigger only fixes counts).
--
-- One transaction. Refuses to run on any database but etabella_tech_uuid and the scratch test databases
-- (etabella_scratch_xsec*), when sym.fn_bundle_parent_move() is not the 2026-12-16 fixed version, and before step 1
-- (dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_index.sql: index on "BundleDetail"("nBundleid"); without it a
-- folder changing section costs one read of every document of its old section at COMMIT). Re-runnable.
-- Takes a short SHARE ROW EXCLUSIVE lock on "BundleMaster" and "BundleDetail" while the triggers are created.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_rollback.sql (drops the two triggers and two functions).
-- TEST (scratch database only): dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_test.sql (cases XSG-*).
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL statement_timeout = '60s';
SET LOCAL lock_timeout = '10s';
DO $guard$
DECLARE v_src text;
BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_xsec%' THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%". Nothing was changed.', current_database();
  END IF;
  SELECT md5(replace(p.prosrc, E'\r', '')) INTO v_src FROM pg_proc p
   WHERE p.pronamespace = 'sym'::regnamespace AND p.proname = 'fn_bundle_parent_move';
  IF v_src IS DISTINCT FROM 'c4954bf719431446a649f97a9cd8d38b' THEN
    RAISE EXCEPTION 'Drift: sym.fn_bundle_parent_move() is not the 2026-12-16 fixed version (md5 %). Nothing was changed.', v_src;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
                  WHERE i.indrelid = 'public."BundleDetail"'::regclass AND c.relname = 'idx_bundledetail_nbundleid'
                    AND i.indisvalid AND i.indisready) THEN
    RAISE EXCEPTION 'Run dev_etabella_tech_uuid_2026-12-16_xsec_section_guard_index.sql first (index on "BundleDetail"("nBundleid")). Nothing was changed.';
  END IF;
END
$guard$;

-- Folder guard: one changed folder, as it stands at COMMIT.
CREATE OR REPLACE FUNCTION public.fn_bundlemaster_section_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path = pg_catalog, public
AS $function$
DECLARE
  r              public."BundleMaster"%ROWTYPE;
  v_parent_sec   uuid;
  v_found        boolean;
  v_loop         boolean;
BEGIN
  -- An UPDATE that set the columns to the values they had changes nothing: nothing to check.
  IF TG_OP = 'UPDATE' AND OLD."nParentBundleid" IS NOT DISTINCT FROM NEW."nParentBundleid"
                      AND OLD."nSectionid" IS NOT DISTINCT FROM NEW."nSectionid" THEN
    RETURN NULL;
  END IF;
  -- The row as it stands now (the check runs at COMMIT); deleted since: nothing to check.
  SELECT * INTO r FROM public."BundleMaster" WHERE "nBundleid" = NEW."nBundleid";
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  IF r."nParentBundleid" IS NOT NULL THEN
    IF r."nParentBundleid" = r."nBundleid" THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = 'A folder cannot be placed inside itself or one of its own sub-folders.',
        DETAIL = format('Folder %s.', r."nBundleid");
    END IF;
    SELECT p."nSectionid", true INTO v_parent_sec, v_found FROM public."BundleMaster" p WHERE p."nBundleid" = r."nParentBundleid";
    IF v_found IS NOT TRUE THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = 'The folder to place this folder in no longer exists.',
        DETAIL = format('Folder %s, parent %s.', r."nBundleid", r."nParentBundleid");
    END IF;
    IF v_parent_sec IS DISTINCT FROM r."nSectionid" THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = 'A folder can only be placed inside a folder of the same section.',
        DETAIL = format('Folder %s in section %s, parent %s in section %s.', r."nBundleid", r."nSectionid", r."nParentBundleid", v_parent_sec);
    END IF;
    WITH RECURSIVE up(id) AS (
      SELECT r."nParentBundleid"
      UNION
      SELECT b."nParentBundleid" FROM public."BundleMaster" b JOIN up ON b."nBundleid" = up.id
       WHERE b."nParentBundleid" IS NOT NULL
    )
    SELECT EXISTS (SELECT 1 FROM up WHERE up.id = r."nBundleid") INTO v_loop;
    IF v_loop THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = 'A folder cannot be placed inside itself or one of its own sub-folders.',
        DETAIL = format('Folder %s, parent %s.', r."nBundleid", r."nParentBundleid");
    END IF;
  END IF;

  -- A section change takes the folder's contents along: nothing that was in the folder's old section may stay there.
  -- (A sub-folder or document that was already in another section, left in place on purpose, is not counted.)
  IF TG_OP = 'UPDATE' AND OLD."nSectionid" IS DISTINCT FROM r."nSectionid" THEN
    IF EXISTS (SELECT 1 FROM public."BundleMaster" c
                WHERE c."nParentBundleid" = r."nBundleid" AND c."nSectionid" = OLD."nSectionid")
       OR EXISTS (SELECT 1 FROM public."BundleDetail" d
                   WHERE d."nBundleid" = r."nBundleid" AND d."nSectionid" = OLD."nSectionid") THEN
      RAISE EXCEPTION USING ERRCODE = 'check_violation',
        MESSAGE = 'A folder can only move to another section together with its sub-folders and documents.',
        DETAIL = format('Folder %s moved from section %s to %s.', r."nBundleid", OLD."nSectionid", r."nSectionid");
    END IF;
  END IF;
  RETURN NULL;
END
$function$;

-- Document guard: one changed document, as it stands at COMMIT.
CREATE OR REPLACE FUNCTION public.fn_bundledetail_section_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path = pg_catalog, public
AS $function$
DECLARE
  v_folder     uuid;
  v_section    uuid;
  v_folder_sec uuid;
  v_found      boolean;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD."nBundleid" IS NOT DISTINCT FROM NEW."nBundleid"
                      AND OLD."nSectionid" IS NOT DISTINCT FROM NEW."nSectionid" THEN
    RETURN NULL;
  END IF;
  SELECT d."nBundleid", d."nSectionid", true INTO v_folder, v_section, v_found
    FROM public."BundleDetail" d WHERE d."nBundledetailid" = NEW."nBundledetailid";
  IF v_found IS NOT TRUE OR v_folder IS NULL THEN
    RETURN NULL;
  END IF;
  v_found := false;
  SELECT b."nSectionid", true INTO v_folder_sec, v_found FROM public."BundleMaster" b WHERE b."nBundleid" = v_folder;
  IF v_found IS NOT TRUE THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation',
      MESSAGE = 'The folder for this document no longer exists.',
      DETAIL = format('Document %s, folder %s.', NEW."nBundledetailid", v_folder);
  END IF;
  IF v_folder_sec IS DISTINCT FROM v_section THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation',
      MESSAGE = 'A document can only be placed in a folder of the same section.',
      DETAIL = format('Document %s in section %s, folder %s in section %s.', NEW."nBundledetailid", v_section, v_folder, v_folder_sec);
  END IF;
  RETURN NULL;
END
$function$;

DO $t$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."BundleMaster"'::regclass AND tgname = 'trg_bundlemaster_section_guard') THEN
    EXECUTE $c$CREATE CONSTRAINT TRIGGER trg_bundlemaster_section_guard
      AFTER INSERT OR UPDATE OF "nParentBundleid", "nSectionid" ON public."BundleMaster"
      DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.fn_bundlemaster_section_guard()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."BundleDetail"'::regclass AND tgname = 'trg_bundledetail_section_guard') THEN
    EXECUTE $c$CREATE CONSTRAINT TRIGGER trg_bundledetail_section_guard
      AFTER INSERT OR UPDATE OF "nBundleid", "nSectionid" ON public."BundleDetail"
      DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.fn_bundledetail_section_guard()$c$;
  END IF;
END
$t$;

-- Checks before COMMIT: both triggers in place, deferred, enabled.
DO $c$
BEGIN
  IF (SELECT count(*) FROM pg_trigger t
       WHERE t.tgname IN ('trg_bundlemaster_section_guard', 'trg_bundledetail_section_guard')
         AND t.tgdeferrable AND t.tginitdeferred AND t.tgenabled = 'O' AND t.tgconstraint <> 0) <> 2 THEN
    RAISE EXCEPTION 'Check failed: the two section guard triggers are not both in place, deferred and enabled. Nothing was changed.';
  END IF;
  RAISE NOTICE 'Section guard in place on "BundleMaster" and "BundleDetail" (checked at COMMIT).';
END
$c$;
COMMIT;
