-- Rollback of dev_etabella_tech_uuid_2026-12-15_autolink.sql (needs the owner's yes, like the migration).
-- Drops the two procedures and the index the migration added. No row of any table is touched: links already stored by
-- runs stay as they are (they are in 2.0's format and the reader keeps showing them).
DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;
DROP FUNCTION IF EXISTS public.et_autolink_scope(json, refcursor);
DROP FUNCTION IF EXISTS public.et_autolink_save(json, refcursor);
DROP INDEX IF EXISTS public."Annotations_nHLid_idx";
COMMIT;
