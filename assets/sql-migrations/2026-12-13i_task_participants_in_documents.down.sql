-- 2026-12-13i_task_participants_in_documents.down.sql
--
-- Rollback of 2026-12-13i_task_participants_in_documents.up.sql: the six participant permissions show again under
-- Presentation > Participants ("cShowHeading" 'Documents' -> 'Presentation', "cShowGroup" 'Task participants' ->
-- 'Participants'). Nothing else changes; no row is added or deleted; no role value is touched.
--
-- It overwrites the two display values of six rows, so it runs only with the owner's yes.
-- Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
-- Refuses (and changes nothing) unless all six rows hold exactly the up script's values and no other permission is in
-- a "Task participants" group, so a later change is never undone. Already rolled back (all six under Presentation >
-- Participants): a notice, nothing changed.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database). Nothing was changed.', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" does not exist. Nothing was changed.';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
  six CONSTANT text[] := ARRAY['people.view_participants', 'people.add_participant', 'people.edit_participant',
                               'people.delete_participant', 'people.create_role_or_organisation', 'people.export_participants'];
  n int; n_old int; n_new int; other_tp int; n_upd int;
  h_before text; h_after text;
BEGIN
  SELECT count(*) FILTER (WHERE c."cKey" = ANY (six)),
         count(*) FILTER (WHERE c."cKey" = ANY (six) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants'),
         count(*) FILTER (WHERE c."cKey" = ANY (six) AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Task participants'),
         count(*) FILTER (WHERE NOT c."cKey" = ANY (six) AND c."cShowGroup" = 'Task participants')
    INTO n, n_old, n_new, other_tp
    FROM public."PermissionCatalogue" c;

  IF n = 6 AND n_old = 6 THEN
    RAISE NOTICE '2026-12-13i is not applied (the six are under Presentation > Participants): nothing to roll back.';
    RETURN;
  END IF;
  IF n <> 6 OR n_new <> 6 OR other_tp <> 0 THEN
    RAISE EXCEPTION 'Drift: participant rows %, under Documents > Task participants %, other rows in a Task participants group %. Nothing was changed.',
      n, n_new, other_tp;
  END IF;

  SELECT md5(string_agg(CASE WHEN c."cKey" = ANY (six) THEN (to_jsonb(c) - 'cShowHeading' - 'cShowGroup')::text ELSE to_jsonb(c)::text END,
                        '|' ORDER BY c."cKey"))
    INTO h_before FROM public."PermissionCatalogue" c;

  UPDATE public."PermissionCatalogue"
     SET "cShowHeading" = 'Presentation', "cShowGroup" = 'Participants'
   WHERE "cKey" = ANY (six) AND "cShowHeading" = 'Documents' AND "cShowGroup" = 'Task participants';
  GET DIAGNOSTICS n_upd = ROW_COUNT;

  SELECT md5(string_agg(CASE WHEN c."cKey" = ANY (six) THEN (to_jsonb(c) - 'cShowHeading' - 'cShowGroup')::text ELSE to_jsonb(c)::text END,
                        '|' ORDER BY c."cKey"))
    INTO h_after FROM public."PermissionCatalogue" c;

  IF n_upd <> 6 OR h_after IS DISTINCT FROM h_before THEN
    RAISE EXCEPTION 'After-check failed (updated %, everything else unchanged: %). Rolled back, nothing was changed.',
      n_upd, h_after IS NOT DISTINCT FROM h_before;
  END IF;
  RAISE NOTICE '2026-12-13i rolled back: the 6 participant permissions show under Presentation > Participants again.';
END $$;

COMMIT;
