-- 2026-12-11b_case_card_global_offer.up.sql
--
-- Case card plan C3 (owner 2026-12-11, "Yes, as recommended"): Create case, Archive and unarchive case, Delete case and
-- Set RT Simulation document source are the super admin's (decision D6 of 2026-12-11). They are no role's to grant: the
-- server refuses them to anyone but a super admin whatever a role says. The global role pages (/admin/roles) still offer
-- them as switches, which suggests a role can grant them. This script stops offering them there.
--
-- What it does
-- ------------
--   "PermissionCatalogue"."bShowGlobal" := false for exactly these four rows (each must be bShowGlobal true,
--   bShowCase false, nPMid NULL before):
--     case.create_case, case.archive_and_unarchive_case, case.delete_case, case.set_rt_simulation_document_source
--   Their case-page offer is already off (bShowCase false, 2026-12-10e), so after this script no role page offers them.
--
-- What it does NOT do
-- -------------------
--   * No other column of these rows and no other row changes (checked: the catalogue with the four bShowGlobal values
--     masked hashes the same before and after; the row count stays).
--   * No role value is written, changed or removed ("RoleCatalogueGrant", "CaseRoleCatalogueGrant" untouched). A
--     permission not offered keeps what a role has stored for it; the role pages send it back unchanged on save (10e).
--   * No function changes; et_pm_catalogue already answers "bShowGlobal". No coreapi build needed for this script.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s; the catalogue is locked against writes (SHARE ROW EXCLUSIVE) between the check
--     and the end: a role page that saves in those milliseconds waits.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-10e (the "bShowGlobal" / "bShowCase" columns).
--   * Drift guard: the four rows must all be in the before state (ready) or all in the after state (applied: a second run
--     changes nothing). Any other state stops with "Drift" and nothing is changed.
--   * Test: 2026-12-11b_case_card_global_offer.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-11b_case_card_global_offer.down.sql (sets the four back to true; refuses unless all four are in
--     this script's after state).
--
-- Read-only check before applying ('ready' on a first run, 'applied' after, else 'drift'):
--   SELECT CASE WHEN count(*) = 4 AND bool_and(c."bShowGlobal")     THEN 'ready'
--               WHEN count(*) = 4 AND bool_and(NOT c."bShowGlobal") THEN 'applied' ELSE 'drift' END AS state
--     FROM public."PermissionCatalogue" c
--    WHERE c."cKey" IN ('case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
--                       'case.set_rt_simulation_document_source')
--      AND c."nPMid" IS NULL AND c."bShowCase" = false;

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database)', current_database();
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue' AND column_name = 'bShowGlobal')
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue' AND column_name = 'bShowCase') THEN
    RAISE EXCEPTION 'Needs 2026-12-10e first ("PermissionCatalogue"."bShowGlobal" / "bShowCase"). Nothing was changed.';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
  k text[] := ARRAY['case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
                    'case.set_rt_simulation_document_source'];
  n_all int; n_on int; n_off int; h_before text; h_after text; n_rows_before int; n_rows_after int; n_upd int;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE c."bShowGlobal"), count(*) FILTER (WHERE NOT c."bShowGlobal")
    INTO n_all, n_on, n_off
    FROM public."PermissionCatalogue" c
   WHERE c."cKey" = ANY (k) AND c."nPMid" IS NULL AND c."bShowCase" = false;
  IF n_all = 4 AND n_off = 4 THEN
    RAISE NOTICE '2026-12-11b already applied: nothing to do.';
    RETURN;
  END IF;
  IF NOT (n_all = 4 AND n_on = 4) THEN
    RAISE EXCEPTION 'Drift: the four Case card rows are not in the expected state (found %, offered globally %). Nothing was changed.', n_all, n_on;
  END IF;

  SELECT count(*), md5(string_agg(CASE WHEN c."cKey" = ANY (k) THEN (to_jsonb(c) - 'bShowGlobal')::text ELSE to_jsonb(c)::text END,
                                  '|' ORDER BY c."nOrder", c."cKey"))
    INTO n_rows_before, h_before FROM public."PermissionCatalogue" c;

  UPDATE public."PermissionCatalogue" c SET "bShowGlobal" = false
   WHERE c."cKey" = ANY (k) AND c."nPMid" IS NULL AND c."bShowCase" = false AND c."bShowGlobal";
  GET DIAGNOSTICS n_upd = ROW_COUNT;

  SELECT count(*), md5(string_agg(CASE WHEN c."cKey" = ANY (k) THEN (to_jsonb(c) - 'bShowGlobal')::text ELSE to_jsonb(c)::text END,
                                  '|' ORDER BY c."nOrder", c."cKey"))
    INTO n_rows_after, h_after FROM public."PermissionCatalogue" c;

  IF n_upd <> 4 OR n_rows_after <> n_rows_before OR h_after IS DISTINCT FROM h_before
     OR (SELECT count(*) FROM public."PermissionCatalogue" c WHERE c."cKey" = ANY (k) AND NOT c."bShowGlobal") <> 4 THEN
    RAISE EXCEPTION 'After-check failed (updated %, rows % -> %, rest unchanged: %). Rolled back, nothing was changed.',
      n_upd, n_rows_before, n_rows_after, h_after IS NOT DISTINCT FROM h_before;
  END IF;
  RAISE NOTICE '2026-12-11b applied: the four super admin rows are no longer offered on the global role pages.';
END $$;

COMMIT;
