-- Rollback of dev_etabella_tech_uuid_2026-12-16e_ocr_screens.sql. Run only with the owner's yes.
-- Drops the 8 procedures and the one index it created. No table and no row is touched: OCR runs already started stay
-- in "ProcessRun" / "OcrJob" and the worker keeps reading them (it does not use these procedures).
DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella', 'etabella_ocr_it') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;
DROP FUNCTION IF EXISTS public.et_ocr3_events(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_pages(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_files(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_run(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_start(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_scope(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_scope_check(json);
DROP FUNCTION IF EXISTS public.et_ocr3_scope_files(uuid, uuid, uuid, uuid, uuid[]);
DROP INDEX IF EXISTS public."OcrJob_run_order";
COMMIT;
