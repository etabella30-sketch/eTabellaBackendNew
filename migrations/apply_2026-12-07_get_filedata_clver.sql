-- Applies dev_etabella_tech_uuid_2026-12-07_get_filedata_clver.sql to etabella_tech_uuid (eTabella 3.0 production).
-- Stops before changing anything when the database is not etabella_tech_uuid, BDAttributes."cLVer" is missing, or
-- et_get_filedata is not exactly the body it replaces (md5 aa18615e423b6c04223f98958e89883f). Replaces one function;
-- touches no table data. Rollback: \i dev_etabella_tech_uuid_2026-12-07_get_filedata_clver_rollback.sql

\set ON_ERROR_STOP on

DO $guard$
BEGIN
  IF current_database() <> 'etabella_tech_uuid' THEN
    RAISE EXCEPTION 'ABORT: connected to %, not etabella_tech_uuid', current_database();
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'BDAttributes' AND column_name = 'cLVer') THEN
    RAISE EXCEPTION 'ABORT: BDAttributes."cLVer" is missing';
  END IF;
  IF md5(pg_get_functiondef('public.et_get_filedata(json, refcursor)'::regprocedure)) <> 'aa18615e423b6c04223f98958e89883f' THEN
    RAISE EXCEPTION 'ABORT: et_get_filedata is not the expected body; nothing changed';
  END IF;
  RAISE NOTICE 'checks passed on %', current_database();
END $guard$;

\ir dev_etabella_tech_uuid_2026-12-07_get_filedata_clver.sql

SELECT md5(pg_get_functiondef('public.et_get_filedata(json, refcursor)'::regprocedure)) AS body_md5_now;
