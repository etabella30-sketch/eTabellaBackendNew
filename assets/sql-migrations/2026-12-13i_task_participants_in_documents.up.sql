-- 2026-12-13i_task_participants_in_documents.up.sql
--
-- Owner request 2026-12-13 ("Can you add this into the document and mark as task participant? Document card."; then:
-- all six keys, group name "Task participants"): the role pages show the six participant permissions as the last group
-- of the Documents card, "Task participants", instead of Presentation > Participants.
--
-- What it does
-- ------------
-- For these six rows of "PermissionCatalogue" only, two display columns (2026-12-10e) change:
--   people.view_participants, people.add_participant, people.edit_participant, people.delete_participant,
--   people.create_role_or_organisation, people.export_participants
--   "cShowHeading" 'Presentation' -> 'Documents'
--   "cShowGroup"   'Participants' -> 'Task participants'
-- Their "nShowOrder" (150-155) stays, so the group comes after every Documents group (Documents rows are below 150).
--
-- What it does NOT do
-- -------------------
--   * No other column of these rows changes ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid",
--     "nShowOrder", "bShowGlobal", "bShowCase", "cCaseLabel"); no other row changes; no row is added or deleted.
--   * No role value is written, changed or removed: what each role, case, person or team has stored for these keys
--     stays, and the server checks the same keys as before. Only where the role pages show them moves.
--   * No function, table, column, index or trigger changes.
--
-- Effect on the app
-- -----------------
--   * The role pages (global /admin/roles, a case's Roles & permissions, the person and team Permissions dialogs) read
--     the display columns on their next load. No coreapi or FE build is needed; the FE fallback (MOVED_GROUPS, used only
--     where the display columns are missing) says the same since FE commit of 2026-12-13.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s; the catalogue is locked (SHARE ROW EXCLUSIVE) between the check and the end.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Ready only when: the six rows exist, all six under Presentation > Participants, no other permission is in
--     Presentation > Participants or in a "Task participants" group, the Documents card exists and all its rows come
--     before the six. Already applied (all six under Documents > Task participants, no other row in that group): a
--     notice, nothing changed. Anything else stops with "Drift" and nothing is changed.
--   * After the change: exactly six rows updated, all six under Documents > Task participants, and every other column of
--     the catalogue byte for byte as before (md5 before = after); otherwise the transaction stops and nothing is kept.
--   * Test: 2026-12-13i_task_participants_in_documents.test.sql (new, empty etabella_scratch_* database only).
--   * Rollback: 2026-12-13i_task_participants_in_documents.down.sql (puts Presentation > Participants back; refuses
--     unless the six rows hold exactly this script's values, so it never undoes a later change).
--   * Apply with apply-task-participants-in-documents-2026-12-13i.ps1 (read-only check first; -Apply with the owner's yes).

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database). Nothing was changed.', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL
     OR (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue'
          AND column_name IN ('cShowHeading', 'cShowGroup', 'nShowOrder')) <> 3 THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" or its display columns (2026-12-10e) do not exist. Nothing was changed.';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
  six CONSTANT text[] := ARRAY['people.view_participants', 'people.add_participant', 'people.edit_participant',
                               'people.delete_participant', 'people.create_role_or_organisation', 'people.export_participants'];
  n int; n_old int; n_new int; other_tp int; other_pp int; docs_n int; docs_max int; six_min int; n_upd int;
  h_before text; h_after text;
BEGIN
  SELECT count(*) FILTER (WHERE c."cKey" = ANY (six)),
         count(*) FILTER (WHERE c."cKey" = ANY (six) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants'),
         count(*) FILTER (WHERE c."cKey" = ANY (six) AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Task participants'),
         count(*) FILTER (WHERE NOT c."cKey" = ANY (six) AND c."cShowGroup" = 'Task participants'),
         count(*) FILTER (WHERE NOT c."cKey" = ANY (six) AND c."cShowHeading" = 'Presentation' AND c."cShowGroup" = 'Participants'),
         count(*) FILTER (WHERE NOT c."cKey" = ANY (six) AND c."cShowHeading" = 'Documents'),
         max(c."nShowOrder") FILTER (WHERE NOT c."cKey" = ANY (six) AND c."cShowHeading" = 'Documents'),
         min(c."nShowOrder") FILTER (WHERE c."cKey" = ANY (six))
    INTO n, n_old, n_new, other_tp, other_pp, docs_n, docs_max, six_min
    FROM public."PermissionCatalogue" c;

  IF n = 6 AND n_new = 6 AND other_tp = 0 THEN
    RAISE NOTICE '2026-12-13i already applied: nothing to do.';
    RETURN;
  END IF;
  IF n <> 6 OR n_old <> 6 OR other_tp <> 0 OR other_pp <> 0 OR docs_n = 0 OR docs_max >= six_min THEN
    RAISE EXCEPTION 'Drift: participant rows % (under Presentation > Participants %, under Documents > Task participants %), other rows in Presentation > Participants %, other rows in a Task participants group %, Documents rows % (last order %, first participant order %). Nothing was changed.',
      n, n_old, n_new, other_pp, other_tp, docs_n, docs_max, six_min;
  END IF;

  SELECT md5(string_agg(CASE WHEN c."cKey" = ANY (six) THEN (to_jsonb(c) - 'cShowHeading' - 'cShowGroup')::text ELSE to_jsonb(c)::text END,
                        '|' ORDER BY c."cKey"))
    INTO h_before FROM public."PermissionCatalogue" c;

  UPDATE public."PermissionCatalogue"
     SET "cShowHeading" = 'Documents', "cShowGroup" = 'Task participants'
   WHERE "cKey" = ANY (six) AND "cShowHeading" = 'Presentation' AND "cShowGroup" = 'Participants';
  GET DIAGNOSTICS n_upd = ROW_COUNT;

  SELECT md5(string_agg(CASE WHEN c."cKey" = ANY (six) THEN (to_jsonb(c) - 'cShowHeading' - 'cShowGroup')::text ELSE to_jsonb(c)::text END,
                        '|' ORDER BY c."cKey"))
    INTO h_after FROM public."PermissionCatalogue" c;
  SELECT count(*) INTO n_new FROM public."PermissionCatalogue" c
   WHERE c."cKey" = ANY (six) AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Task participants';

  IF n_upd <> 6 OR n_new <> 6 OR h_after IS DISTINCT FROM h_before THEN
    RAISE EXCEPTION 'After-check failed (updated %, now under Documents > Task participants %, everything else unchanged: %). Rolled back, nothing was changed.',
      n_upd, n_new, h_after IS NOT DISTINCT FROM h_before;
  END IF;
  RAISE NOTICE '2026-12-13i applied: the 6 participant permissions now show under Documents > Task participants (nShowOrder % to %, unchanged).', six_min, six_min + 5;
END $$;

COMMIT;
