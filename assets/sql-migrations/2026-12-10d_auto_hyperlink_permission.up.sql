-- 2026-12-10d_auto_hyperlink_permission.up.sql
--
-- Owner request 2026-12-10: the role pages (global roles on /admin/roles and case roles on a case's "Roles &
-- permissions") offer an "Auto hyperlink" permission in the Documents card, Pagination group, after "Stop pagination".
-- Owner rulings: Sensitive (like "Paginate"); off for every role when it first appears.
--
-- What it does
-- ------------
-- One new row in "PermissionCatalogue" (2026-12-09c):
--   ('docs.auto_hyperlink', 'Documents', 'Pagination', 'Auto hyperlink', bSensitive true, nOrder 186, nPMid NULL)
-- Nothing else. No grant row of any role is written: a catalogue key with no "RoleCatalogueGrant" /
-- "CaseRoleCatalogueGrant" row is off (see 2026-12-09c and 2026-12-10), so every role, global or case, starts with
-- Auto hyperlink off. No function, table, column or index is created, changed or removed; no existing row is changed.
--
-- Why nOrder 186 and not 65
-- -------------------------
-- "nOrder" is UNIQUE and 65..185 are taken (Private Bundle onward). Putting the row right after "Stop pagination" (64)
-- would mean renumbering 121 existing rows. Instead it takes the next free number, 186. The role pages group the
-- catalogue by heading and group name (et_pm_catalogue answers every row; the front end's toCatalogue files each row
-- under its heading and group), so the row still shows inside Documents > Pagination, after "Stop pagination".
-- et_global_role_detail / et_case_role_detail list jOn in nOrder: once a role has Auto hyperlink on, it is the last key
-- of its jOn. Nothing depends on jOn order.
--
-- Effect on the app
-- -----------------
--   * The role pages show the new tick box (Documents 30 permissions instead of 29); the catalogue has 186 rows.
--   * Like every catalogue row with nPMid NULL, it is NOT enforced anywhere yet: ticking it changes no screen or API
--     until enforcement is built.
--   * et_global_role_save / et_case_role_save accept the key once the row exists (they refuse keys not in the
--     catalogue).
--   * cVersion of global and case roles does not read the catalogue: an open role page keeps working.
--   * A later run of 2026-12-09c_role_catalogue.up.sql now stops with its own 'Catalogue check' (it expects exactly its
--     185 rows) and changes nothing; that script is applied already and is not to be run again.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-09c first (the table and its 185 rows).
--   * Drift guard: the catalogue must be exactly 2026-12-09c's 185 rows (count 185 and
--       md5(string_agg(row::text, '|' ORDER BY "nOrder")) = 1d86ca45a08674ae6a984b0a255751c9)
--     or exactly this script's result (186 rows, hash 548bdc59a601967d9e373c0bc09d0871: a second run inserts nothing).
--     Anything else stops with "Drift" and nothing is changed.
--   * The catalogue is locked (SHARE ROW EXCLUSIVE: reads go on, other writers wait) between the check and the insert.
--   * After the insert the catalogue must be exactly 186 rows with hash 548bdc59a601967d9e373c0bc09d0871; otherwise the
--     transaction stops and nothing is kept.
--   * Test: 2026-12-10d_auto_hyperlink_permission.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10d_auto_hyperlink_permission.down.sql (removes the one row; refuses while any role has a
--     stored value for Auto hyperlink, so it never loses a role's setting).
--
-- Read-only check before applying ('ready' on a first run, 'applied' after):
--   SELECT CASE WHEN n = 185 AND h = '1d86ca45a08674ae6a984b0a255751c9' THEN 'ready'
--               WHEN n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871' THEN 'applied' ELSE 'drift' END AS state, n, h
--     FROM (SELECT count(*)::int AS n, md5(string_agg(c::text, '|' ORDER BY c."nOrder")) AS h
--             FROM public."PermissionCatalogue" c) s;

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" does not exist (apply 2026-12-09c_role_catalogue first); nothing was changed';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE n int; h text;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF NOT ((n = 185 AND h = '1d86ca45a08674ae6a984b0a255751c9') OR (n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871')) THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" holds % rows with hash % (expected 2026-12-09c''s 185 rows or this script''s 186, see the header); nothing was changed', n, h;
  END IF;
END $$;

INSERT INTO public."PermissionCatalogue" ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid") VALUES
  ('docs.auto_hyperlink', 'Documents', 'Pagination', 'Auto hyperlink', true, 186, NULL)
ON CONFLICT DO NOTHING;

DO $$
DECLARE n int; h text;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF n <> 186 OR h IS DISTINCT FROM '548bdc59a601967d9e373c0bc09d0871' THEN
    RAISE EXCEPTION 'Catalogue check: "PermissionCatalogue" holds % rows with hash % after the insert (expected 186 rows, hash 548bdc59a601967d9e373c0bc09d0871); nothing was changed', n, h;
  END IF;
END $$;

COMMIT;
