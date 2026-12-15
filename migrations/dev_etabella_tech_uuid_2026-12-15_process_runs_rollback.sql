-- ROLLBACK of dev_etabella_tech_uuid_2026-12-15_process_runs.sql: drops the 9 procedures it added.
-- The tables "ProcessRun" and "ProcessRunItem" and their rows are KEPT (no data is deleted). Dropping them would delete
-- the process history and needs its own approval; the statements are left below, commented out, for that case only.
-- Roll back coreapi (GET/POST processes...) and the services that call et_process_* with it.
DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;
DROP FUNCTION IF EXISTS public.et_process_start(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_update(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_item(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_list(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_get(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_summary(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_cancel(json, refcursor);
DROP FUNCTION IF EXISTS public.et_process_visible(text, uuid, uuid);
DROP FUNCTION IF EXISTS public.et_process_status_now(text, timestamptz);
-- ONLY with separate approval (deletes the process history):
-- DROP TABLE IF EXISTS public."ProcessRunItem";
-- DROP TABLE IF EXISTS public."ProcessRun";
COMMIT;
