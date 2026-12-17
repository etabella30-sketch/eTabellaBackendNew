-- =====================================================================================================================
-- APPLIED to the ISOLATED test database (2026-12-15) and, on the owner's "Yes, apply on prod", to etabella_tech_uuid
-- on 2026-12-15 19:45 IST. Function md5 before 1590812766708655e8b3f65eba718ead (the 2026-12-07 version), after
-- 7324ed8392335072280ec51762da5871 (same as the tested isolated copy); Paginationtask/PTaskDetail rows unchanged.
--
-- Pagination dialog redesign (owner prototype 2026-12-15): what the stamp shows. A whole-section run
-- (et_pagination_section_filedata, 2026-12-07) keeps only the style keys fs, ft, fc, bc, cb, position, isHide of the
-- dialog's settings, so "Exhibit number only", "both", the layout and the long-reference options were dropped and
-- every section run stamped tab references only.
--
-- Change: ONLY the list of kept keys grows by label, layout, exPosition, exFs, exPage, wrap, shrink, minFs. Nothing
-- else in the function changes: the script reads the live definition, checks the 12-07 key list is in it exactly
-- once, and re-creates the function with that list replaced. Run twice: the second run sees the new list, does nothing.
-- The values are checked by the pagination app (sectionStyle DTO) and again by the stamper (paginate.py).
--
-- Writes no row. ROLLBACK: dev_etabella_tech_uuid_2026-12-15_pagination_section_label_keys_rollback.sql
-- Test: dev_etabella_tech_uuid_2026-12-15_pagination_section_label_keys_test.sql (rolls back everything it does).
-- =====================================================================================================================

BEGIN;

DO $migration$
DECLARE
  old_list constant text := $k$WHERE key IN ('fs', 'ft', 'fc', 'bc', 'cb', 'position', 'isHide');$k$;
  new_list constant text := $k$WHERE key IN ('fs', 'ft', 'fc', 'bc', 'cb', 'position', 'isHide', 'label', 'layout', 'exPosition', 'exFs', 'exPage', 'wrap', 'shrink', 'minFs');$k$;
  def text;
BEGIN
  def := pg_get_functiondef('public.et_pagination_section_filedata(json, refcursor)'::regprocedure);
  IF position(new_list IN def) > 0 THEN
    RAISE NOTICE 'et_pagination_section_filedata already keeps the label keys: nothing to do';
    RETURN;
  END IF;
  IF (length(def) - length(replace(def, old_list, ''))) / length(old_list) <> 1 THEN
    RAISE EXCEPTION 'et_pagination_section_filedata is not the 2026-12-07 version (its key list was not found once): stopped, nothing changed';
  END IF;
  EXECUTE replace(def, old_list, new_list);
  RAISE NOTICE 'et_pagination_section_filedata now keeps the label keys';
END;
$migration$;

COMMIT;
