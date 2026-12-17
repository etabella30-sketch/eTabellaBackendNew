-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16b_case_key_dates.sql: drops the three functions it added.
-- The table "CaseKeyDate" and its rows are KEPT (no data loss); dropping the table needs its own approval.
-- Roll back the coreapi key-date routes (the only callers) with it.
\set ON_ERROR_STOP on

-- Final review FI5: stop on the first error, and refuse inside the transaction before anything is created or dropped.
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DROP FUNCTION IF EXISTS public.et_case_keydate_list(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_keydate_save(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_keydate_remove(json, refcursor);
COMMIT;
