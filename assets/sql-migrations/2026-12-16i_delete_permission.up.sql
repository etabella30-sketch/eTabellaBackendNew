-- 2026-12-16i_delete_permission.up.sql
--
-- NOT APPLIED on etabella_tech_uuid. Needs the owner's approval of this exact script before it is run there.
--
-- Admin Documents delete (plan FE docs/superpowers/plans/2026-12-16-admin-delete.md; owner 2026-12-16 "Yes, as
-- recommended", D-2): the role pages (global roles on /admin/roles and case roles on a case's "Roles & permissions")
-- offer "Delete files, folders and sections" in the Documents card, Document Store group, last. Sensitive; off for
-- every role when it first appears (a super admin can always delete; a Case Admin needs it ticked).
--
-- What it does
-- ------------
-- One new row in "PermissionCatalogue":
--   ('docs.delete_files_and_folders', 'Documents', 'Document Store', 'Delete files, folders and sections', bSensitive
--    true, nOrder 188, nPMid NULL, cShowHeading 'Documents', cShowGroup 'Document Store', nShowOrder 188, bShowGlobal
--    true, bShowCase true, cCaseLabel NULL)
-- No grant row of any role is written, so the key is off for every role, global or case. No function, table, column or
-- index is created, changed or removed; no existing row is changed. nOrder and nShowOrder are UNIQUE and taken up to
-- 187 (docs.run_ocr, 2026-12-16f): the row takes 188 for both. The role pages group the catalogue by heading and
-- group, so it shows inside Documents > Document Store, after "Copy files".
-- Enforced by coreapi's delete routes (apps/coreapi docdelete module: Case Admin + View case + this key).
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Drift guard by shape: the catalogue must hold 187 rows, 'docs.run_ocr' must be there, and nothing may use the
--     key, nOrder 188 or nShowOrder 188; or this script's result must be there already (a second run inserts nothing).
--     Anything else stops with "Drift" and nothing is changed.
--   * The catalogue is locked (SHARE ROW EXCLUSIVE: reads go on, other writers wait) between the check and the insert.
--   * After the insert every other row must be byte for byte as before (md5 before = after) and the catalogue must hold
--     188 rows; otherwise the transaction stops and nothing is kept.
--   * Test: 2026-12-16i_delete_permission.test.sql (rolled back; isolated stack only).
--   * Rollback: 2026-12-16i_delete_permission.down.sql (removes the one row; refuses while any role, team or person has
--     a stored value for it, so it never loses a setting).
--
-- Read-only check before applying ('ready' on a first run, 'applied' after):
--   SELECT CASE WHEN EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders') THEN 'applied'
--               WHEN (SELECT count(*) FROM public."PermissionCatalogue") = 187
--                    AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "nOrder" = 188 OR "nShowOrder" = 188)
--               THEN 'ready' ELSE 'drift' END AS state;

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" does not exist; nothing was changed';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

-- The other rows as they are now (count and md5), kept for this transaction only.
SELECT set_config('etabella.delete_key_before', count(*)::text || ':' || md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")), true)
  FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.delete_files_and_folders';

DO $$
DECLARE n int; done boolean;
BEGIN
  SELECT count(*) INTO n FROM public."PermissionCatalogue";
  SELECT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c
                  WHERE c."cKey" = 'docs.delete_files_and_folders' AND c."cHeading" = 'Documents' AND c."cGroup" = 'Document Store'
                    AND c."cLabel" = 'Delete files, folders and sections' AND c."bSensitive" AND c."nOrder" = 188 AND c."nPMid" IS NULL
                    AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Document Store' AND c."nShowOrder" = 188
                    AND c."bShowGlobal" AND c."bShowCase" AND c."cCaseLabel" IS NULL) INTO done;
  IF done AND n = 188 THEN
    RETURN;   -- applied already
  END IF;
  IF n <> 187
     OR NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.run_ocr')
     OR EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.delete_files_and_folders' OR "nOrder" = 188 OR "nShowOrder" = 188) THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" holds % rows, or the key, nOrder 188 or nShowOrder 188 is taken (see the header); nothing was changed', n;
  END IF;
END $$;

INSERT INTO public."PermissionCatalogue" ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid",
                                          "cShowHeading", "cShowGroup", "nShowOrder", "bShowGlobal", "bShowCase", "cCaseLabel")
VALUES ('docs.delete_files_and_folders', 'Documents', 'Document Store', 'Delete files, folders and sections', true, 188, NULL,
        'Documents', 'Document Store', 188, true, true, NULL)
ON CONFLICT DO NOTHING;

DO $$
DECLARE n int; h text; b text := current_setting('etabella.delete_key_before');
BEGIN
  SELECT count(*), md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")) INTO n, h
    FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.delete_files_and_folders';
  IF n::text || ':' || h IS DISTINCT FROM b OR (SELECT count(*) FROM public."PermissionCatalogue") <> 188 THEN
    RAISE EXCEPTION 'Catalogue check: another row changed or the count is not 188 after the insert; nothing was changed';
  END IF;
END $$;

COMMIT;
