-- Applies dev_etabella_tech_uuid_2026-12-07_admin_pagination_files.sql to etabella_tech_uuid (eTabella 3.0 production).
-- Creates ONE new read-only function, public.et_admin_pagination_files(json, refcursor). Touches no table data.
-- Stops before changing anything when the database is not etabella_tech_uuid, the function exists already, or a column
-- it reads is missing. Rollback: DROP FUNCTION public.et_admin_pagination_files(json, refcursor);

\set ON_ERROR_STOP on

DO $guard$
BEGIN
  IF current_database() <> 'etabella_tech_uuid' THEN
    RAISE EXCEPTION 'ABORT: connected to %, not etabella_tech_uuid', current_database();
  END IF;
  IF to_regprocedure('public.et_admin_pagination_files(json, refcursor)') IS NOT NULL THEN
    RAISE EXCEPTION 'ABORT: et_admin_pagination_files exists already; nothing changed';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND (
        (table_name = 'BundleDetail' AND column_name IN ('sorted_tab', 'cRefpage', 'cTab', 'cFilename', 'cPage', 'cIsindex'))
     OR (table_name = 'BundleMaster' AND column_name IN ('nParentBundleid', 'cBundlename')))) <> 8 THEN
    RAISE EXCEPTION 'ABORT: a column the function reads is missing; nothing changed';
  END IF;
  RAISE NOTICE 'checks passed on %', current_database();
END $guard$;

\ir dev_etabella_tech_uuid_2026-12-07_admin_pagination_files.sql

SELECT to_regprocedure('public.et_admin_pagination_files(json, refcursor)') IS NOT NULL AS created;
