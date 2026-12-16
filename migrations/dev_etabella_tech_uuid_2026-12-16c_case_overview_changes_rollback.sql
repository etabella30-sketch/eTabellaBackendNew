-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16c_case_overview_changes.sql: drops the one function it added.
-- No table or data is touched. Roll back coreapi GET case-overview/changes (the only caller) with it.
\set ON_ERROR_STOP on

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;
DROP FUNCTION IF EXISTS public.et_case_overview_changes(json, refcursor);
COMMIT;
