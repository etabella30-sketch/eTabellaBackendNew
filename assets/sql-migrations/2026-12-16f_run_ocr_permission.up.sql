-- 2026-12-16f_run_ocr_permission.up.sql
--
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 18:19:22 IST, on the owner's yes in chat ("Apply migrations 16d to
-- 16g on production"), in order 16d, 16e, 16f, 16g, after a read-only check (no OCR objects yet; et_process_* = the
-- 2026-12-15 bodies; catalogue 186 rows). File applied = this script as committed in 83e2d2c4d (LF, file md5 1af17a45...),
-- psql exit 0, one transaction. Also on the isolated test stack.
--
-- OCR Phase 2 (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md, K1; owner 2026-12-16 "Yes, start Phase 2"): the role
-- pages (global roles on /admin/roles and case roles on a case's "Roles & permissions") offer "Run OCR on existing
-- documents" in the Documents card, Pagination group, after "Auto hyperlink". As Auto hyperlink (2026-12-10d):
-- Sensitive; off for every role when it first appears. (The upload page's tick box keeps its own key,
-- docs.run_ocr_on_upload.)
--
-- What it does
-- ------------
-- One new row in "PermissionCatalogue":
--   ('docs.run_ocr', 'Documents', 'Pagination', 'Run OCR on existing documents', bSensitive true, nOrder 187, nPMid NULL,
--    cShowHeading 'Documents', cShowGroup 'Pagination', nShowOrder 187, bShowGlobal true, bShowCase true, cCaseLabel NULL)
-- No grant row of any role is written, so the key is off for every role, global or case; a super admin can always run
-- OCR. No function, table, column or index is created, changed or removed; no existing row is changed.
-- nOrder and nShowOrder are UNIQUE and taken up to 186: the row takes 187 for both. The role pages group the catalogue
-- by heading and group, so it shows inside Documents > Pagination, after Auto hyperlink (nShowOrder 59).
-- Enforced by coreapi's OCR routes (apps/coreapi ocr module: Case Admin + View case + this key, via et_my_case_allows).
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Drift guard (the catalogue's exact hash differs between databases since 2026-12-13i, so the guard is by shape):
--     the catalogue must hold 186 rows, 'docs.auto_hyperlink' must be there, and nothing may use the key, nOrder 187
--     or nShowOrder 187; or this script's result must be there already (a second run inserts nothing). Anything else
--     stops with "Drift" and nothing is changed.
--   * The catalogue is locked (SHARE ROW EXCLUSIVE: reads go on, other writers wait) between the check and the insert.
--   * After the insert every other row must be byte for byte as before (md5 before = after) and the catalogue must hold
--     187 rows; otherwise the transaction stops and nothing is kept.
--   * Test: 2026-12-16f_run_ocr_permission.test.sql (rolled back; isolated stack only).
--   * Rollback: 2026-12-16f_run_ocr_permission.down.sql (removes the one row; refuses while any role has a stored value
--     for it, so it never loses a role's setting).
--
-- Read-only check before applying ('ready' on a first run, 'applied' after):
--   SELECT CASE WHEN EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.run_ocr') THEN 'applied'
--               WHEN (SELECT count(*) FROM public."PermissionCatalogue") = 186
--                    AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "nOrder" = 187 OR "nShowOrder" = 187)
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
SELECT set_config('etabella.ocr_key_before', count(*)::text || ':' || md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")), true)
  FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.run_ocr';

DO $$
DECLARE n int; done boolean;
BEGIN
  SELECT count(*) INTO n FROM public."PermissionCatalogue";
  SELECT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c
                  WHERE c."cKey" = 'docs.run_ocr' AND c."cHeading" = 'Documents' AND c."cGroup" = 'Pagination'
                    AND c."cLabel" = 'Run OCR on existing documents' AND c."bSensitive" AND c."nOrder" = 187 AND c."nPMid" IS NULL
                    AND c."cShowHeading" = 'Documents' AND c."cShowGroup" = 'Pagination' AND c."nShowOrder" = 187
                    AND c."bShowGlobal" AND c."bShowCase" AND c."cCaseLabel" IS NULL) INTO done;
  IF done AND n = 187 THEN
    RETURN;   -- applied already
  END IF;
  IF n <> 186
     OR NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.auto_hyperlink')
     OR EXISTS (SELECT 1 FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.run_ocr' OR "nOrder" = 187 OR "nShowOrder" = 187) THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" holds % rows, or the key, nOrder 187 or nShowOrder 187 is taken (see the header); nothing was changed', n;
  END IF;
END $$;

INSERT INTO public."PermissionCatalogue" ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid",
                                          "cShowHeading", "cShowGroup", "nShowOrder", "bShowGlobal", "bShowCase", "cCaseLabel")
VALUES ('docs.run_ocr', 'Documents', 'Pagination', 'Run OCR on existing documents', true, 187, NULL,
        'Documents', 'Pagination', 187, true, true, NULL)
ON CONFLICT DO NOTHING;

DO $$
DECLARE n int; h text; b text := current_setting('etabella.ocr_key_before');
BEGIN
  SELECT count(*), md5(string_agg(to_jsonb(c)::text, '|' ORDER BY c."nOrder")) INTO n, h
    FROM public."PermissionCatalogue" c WHERE c."cKey" <> 'docs.run_ocr';
  IF n::text || ':' || h IS DISTINCT FROM b OR (SELECT count(*) FROM public."PermissionCatalogue") <> 187 THEN
    RAISE EXCEPTION 'Catalogue check: another row changed or the count is not 187 after the insert; nothing was changed';
  END IF;
END $$;

COMMIT;
