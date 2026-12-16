-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16h_doc_delete.sql. Needs the owner's approval before it is run on
-- etabella_tech_uuid. Drops the two functions. "DeletedItem" is dropped only when it is empty: an archive that holds
-- deleted rows is kept, so nothing that was deleted becomes unrecoverable.
BEGIN;
DROP FUNCTION IF EXISTS public.et_docdel_restore(json, refcursor);
DROP FUNCTION IF EXISTS public.et_docdel(json, refcursor);
DO $$
BEGIN
  IF to_regclass('public."DeletedItem"') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public."DeletedItem") THEN
    DROP TABLE public."DeletedItem";
  END IF;
END $$;
COMMIT;
