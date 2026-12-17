-- 2026-12-10d_auto_hyperlink_permission.down.sql
--
-- Rollback of 2026-12-10d_auto_hyperlink_permission.up.sql: removes the one "PermissionCatalogue" row it added
-- ('docs.auto_hyperlink'). Nothing else is removed or changed.
--
-- It never loses a role's setting: while any "RoleCatalogueGrant" or "CaseRoleCatalogueGrant" row exists for
-- 'docs.auto_hyperlink' (a role, global or in a case, was saved with a value for Auto hyperlink, on or off) it refuses
-- and changes nothing. Removing such rows is a separate decision for the owner, not part of this script.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * The catalogue must be exactly the up script's 186 rows (hash 548bdc59a601967d9e373c0bc09d0871), or already
--     2026-12-09c's 185 rows (hash 1d86ca45a08674ae6a984b0a255751c9: a second run changes nothing). Anything else stops
--     with "Drift" and nothing is changed.
--   * After the delete the catalogue must be exactly 2026-12-09c's 185 rows; otherwise nothing is kept.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL OR to_regclass('public."RoleCatalogueGrant"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" or "RoleCatalogueGrant" does not exist (2026-12-09c is not applied); nothing was changed';
  END IF;
END $$;

-- Reads go on; writers of the catalogue and of role values wait until this transaction ends.
LOCK TABLE public."PermissionCatalogue" IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public."RoleCatalogueGrant" IN SHARE ROW EXCLUSIVE MODE;
DO $$
BEGIN
  IF to_regclass('public."CaseRoleCatalogueGrant"') IS NOT NULL THEN
    EXECUTE 'LOCK TABLE public."CaseRoleCatalogueGrant" IN SHARE ROW EXCLUSIVE MODE';
  END IF;
END $$;

DO $$
DECLARE n int; h text; g int; cg int := 0;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF NOT ((n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871') OR (n = 185 AND h = '1d86ca45a08674ae6a984b0a255751c9')) THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" holds % rows with hash % (expected 2026-12-10d''s 186 rows or 2026-12-09c''s 185, see the header); nothing was changed', n, h;
  END IF;
  SELECT count(*) INTO g FROM public."RoleCatalogueGrant" r WHERE r."cKey" = 'docs.auto_hyperlink';
  IF to_regclass('public."CaseRoleCatalogueGrant"') IS NOT NULL THEN
    EXECUTE 'SELECT count(*) FROM public."CaseRoleCatalogueGrant" WHERE "cKey" = $1' INTO cg USING 'docs.auto_hyperlink';
  END IF;
  IF g + cg > 0 THEN
    RAISE EXCEPTION 'Refused: % global and % case role values are stored for Auto hyperlink (docs.auto_hyperlink); removing the permission would lose them; nothing was changed', g, cg;
  END IF;
END $$;

DELETE FROM public."PermissionCatalogue" WHERE "cKey" = 'docs.auto_hyperlink' AND "nOrder" = 186;

DO $$
DECLARE n int; h text;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF n <> 185 OR h IS DISTINCT FROM '1d86ca45a08674ae6a984b0a255751c9' THEN
    RAISE EXCEPTION 'Catalogue check: "PermissionCatalogue" holds % rows with hash % after the delete (expected 2026-12-09c''s 185 rows); nothing was changed', n, h;
  END IF;
END $$;

COMMIT;
