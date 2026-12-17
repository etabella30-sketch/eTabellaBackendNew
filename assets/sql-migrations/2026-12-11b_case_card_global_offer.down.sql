-- 2026-12-11b_case_card_global_offer.down.sql
--
-- Rollback of 2026-12-11b_case_card_global_offer.up.sql: the global role pages offer Create case, Archive and unarchive
-- case, Delete case and Set RT Simulation document source again ("bShowGlobal" := true for exactly those four rows).
-- Refuses unless all four are in the up script's after state (bShowGlobal false, bShowCase false, nPMid NULL), so it
-- never undoes a later change. Nothing else changes (same masked-hash check as the up script). One transaction.
-- Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database)', current_database();
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
  k text[] := ARRAY['case.create_case', 'case.archive_and_unarchive_case', 'case.delete_case',
                    'case.set_rt_simulation_document_source'];
  n_off int; h_before text; h_after text; n_upd int;
BEGIN
  SELECT count(*) INTO n_off FROM public."PermissionCatalogue" c
   WHERE c."cKey" = ANY (k) AND c."nPMid" IS NULL AND c."bShowCase" = false AND NOT c."bShowGlobal";
  IF n_off <> 4 THEN
    RAISE EXCEPTION 'Refused: the four rows are not in the state 2026-12-11b left (% of 4). Nothing was changed.', n_off;
  END IF;
  SELECT md5(string_agg(CASE WHEN c."cKey" = ANY (k) THEN (to_jsonb(c) - 'bShowGlobal')::text ELSE to_jsonb(c)::text END,
                        '|' ORDER BY c."nOrder", c."cKey")) INTO h_before FROM public."PermissionCatalogue" c;
  UPDATE public."PermissionCatalogue" c SET "bShowGlobal" = true WHERE c."cKey" = ANY (k) AND NOT c."bShowGlobal";
  GET DIAGNOSTICS n_upd = ROW_COUNT;
  SELECT md5(string_agg(CASE WHEN c."cKey" = ANY (k) THEN (to_jsonb(c) - 'bShowGlobal')::text ELSE to_jsonb(c)::text END,
                        '|' ORDER BY c."nOrder", c."cKey")) INTO h_after FROM public."PermissionCatalogue" c;
  IF n_upd <> 4 OR h_after IS DISTINCT FROM h_before THEN
    RAISE EXCEPTION 'After-check failed. Rolled back, nothing was changed.';
  END IF;
  RAISE NOTICE '2026-12-11b rolled back: the four rows are offered on the global role pages again.';
END $$;

COMMIT;
