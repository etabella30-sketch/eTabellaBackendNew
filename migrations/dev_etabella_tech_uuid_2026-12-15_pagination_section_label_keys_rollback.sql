-- ROLLBACK of dev_etabella_tech_uuid_2026-12-15_pagination_section_label_keys.sql: et_pagination_section_filedata keeps
-- only fs, ft, fc, bc, cb, position, isHide again (section runs stamp tab references only). Writes no row.
BEGIN;

DO $rollback$
DECLARE
  old_list constant text := $k$WHERE key IN ('fs', 'ft', 'fc', 'bc', 'cb', 'position', 'isHide');$k$;
  new_list constant text := $k$WHERE key IN ('fs', 'ft', 'fc', 'bc', 'cb', 'position', 'isHide', 'label', 'layout', 'exPosition', 'exFs', 'exPage', 'wrap', 'shrink', 'minFs');$k$;
  def text;
BEGIN
  def := pg_get_functiondef('public.et_pagination_section_filedata(json, refcursor)'::regprocedure);
  IF position(new_list IN def) = 0 THEN
    RAISE NOTICE 'et_pagination_section_filedata does not keep the label keys: nothing to roll back';
    RETURN;
  END IF;
  EXECUTE replace(def, new_list, old_list);
  RAISE NOTICE 'et_pagination_section_filedata keeps only the 2026-12-07 keys again';
END;
$rollback$;

COMMIT;
