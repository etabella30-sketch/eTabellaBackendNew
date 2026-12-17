-- =====================================================================================================================
-- Rollback of dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql. NOT APPLIED; run only with the owner's yes.
--
-- That migration replaced nothing that existed before (every function and table it creates is new), so the rollback
-- only removes what it added:
--   1. the 19 new functions (the features stop; no data is touched);
--   2. the 3 new tables "FolderOrder", "FolderOrderLog", "AutotabRun", ONLY when they are empty. A table that holds
--      rows (a saved sub-folder order, its log, a numbering run that can still be undone) is KEPT and a NOTICE says so:
--      this script never deletes data. Removing a table with rows is a separate decision for the owner.
-- Tab and folder references that "Number tabs" saved stay as they are (their old values are in "BatchlogDetail" and
-- in "AutotabRun" while it is kept).
-- Test: dev_etabella_tech_uuid_2026-12-14_folder_order_autotab_test_rollback.sql (throwaway database only).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

-- C. Number tabs
DROP FUNCTION IF EXISTS public.et_admin_autotab_undo(json, refcursor);
DROP FUNCTION IF EXISTS public.et_admin_autotab_apply(json, refcursor);
DROP FUNCTION IF EXISTS public.et_admin_autotab_preview(json, refcursor);
DROP FUNCTION IF EXISTS public.et_autotab_build(record);
DROP FUNCTION IF EXISTS public.et_autotab_request(json);
DROP FUNCTION IF EXISTS public.et_autotab_plan(uuid, uuid, text, text, boolean, boolean, boolean, boolean);
-- B. Sub-folder order
DROP FUNCTION IF EXISTS public.et_admin_folder_order_reset(json, refcursor);
DROP FUNCTION IF EXISTS public.et_admin_folder_order_save(json, refcursor);
DROP FUNCTION IF EXISTS public.et_admin_folder_order_get(json, refcursor);
DROP FUNCTION IF EXISTS public.et_folder_order_json(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_folder_effective_order(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_folder_order_request(json);
DROP FUNCTION IF EXISTS public.et_admin_section_refusal(uuid, uuid, uuid);
-- A. Smart A-Z
DROP FUNCTION IF EXISTS public.et_sibling_smart_order(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_smart_sort_key(text, jsonb);
DROP FUNCTION IF EXISTS public.et_smart_series(text);
DROP FUNCTION IF EXISTS public.et_smart_groups(text[]);
DROP FUNCTION IF EXISTS public.et_smart_number_words(text[], int);
DROP FUNCTION IF EXISTS public.et_smart_tokens(text);

COMMIT;

-- The new tables: removed only when empty; a table with rows is kept.
DO $tables$
DECLARE
  t text;
  n bigint;
BEGIN
  FOREACH t IN ARRAY ARRAY['AutotabRun', 'FolderOrderLog', 'FolderOrder'] LOOP
    IF to_regclass(format('public.%I', t)) IS NULL THEN
      CONTINUE;
    END IF;
    -- lock first, so no row can arrive between the count and the drop
    EXECUTE format('LOCK TABLE public.%I IN ACCESS EXCLUSIVE MODE', t);
    EXECUTE format('SELECT count(*) FROM public.%I', t) INTO n;
    IF n = 0 THEN
      EXECUTE format('DROP TABLE public.%I', t);
      RAISE NOTICE 'Removed the empty table "%".', t;
    ELSE
      RAISE NOTICE 'Kept the table "%": it holds % row(s). Removing it would delete data and needs the owner''s approval.', t, n;
    END IF;
  END LOOP;
END
$tables$;
