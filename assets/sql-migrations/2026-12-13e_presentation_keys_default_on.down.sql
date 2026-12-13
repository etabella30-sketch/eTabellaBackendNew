-- 2026-12-13e_presentation_keys_default_on.down.sql
--
-- Rollback of 2026-12-13e_presentation_keys_default_on.up.sql.
--
-- What it does
-- ------------
--   * Removes from "RoleCatalogueGrant" exactly the rows that the up script inserted (recorded in "RoleGrantSeedLog",
--     batch '2026-12-13e') AND that are still as inserted (On, "dUpdateDt" unchanged). A row someone changed afterwards
--     is a stored choice and stays.
--   * Removes the batch's log rows; drops "RoleGrantSeedLog" when no other batch remains.
--
-- What it does NOT do
-- -------------------
--   * No other row of any table changes. When the batch is not recorded, it changes nothing.
--
-- Safety: one transaction; lock_timeout 5s; etabella_tech_uuid (or etabella.expected_database) only. This removes role
-- values: on production it runs only with the owner's explicit yes.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database). Nothing was changed.', current_database();
  END IF;
END $$;

DO $$
DECLARE n_del int; n_kept int; n_left int;
BEGIN
  IF to_regclass('public."RoleGrantSeedLog"') IS NULL THEN
    RAISE NOTICE '2026-12-13e is not applied (no log table): nothing to do.';
    RETURN;
  END IF;
  EXECUTE 'LOCK TABLE public."RoleCatalogueGrant" IN SHARE ROW EXCLUSIVE MODE';
  IF NOT EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13e') THEN
    RAISE NOTICE '2026-12-13e is not applied (no batch rows): nothing to do.';
    RETURN;
  END IF;

  DELETE FROM public."RoleCatalogueGrant" g
   USING public."RoleGrantSeedLog" l
   WHERE l."cBatch" = '2026-12-13e' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey"
     AND g."bOn" AND g."dUpdateDt" = l."dInserted";
  GET DIAGNOSTICS n_del = ROW_COUNT;

  SELECT count(*) INTO n_kept FROM public."RoleGrantSeedLog" l
   WHERE l."cBatch" = '2026-12-13e'
     AND EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = l."nRoleid" AND g."cKey" = l."cKey");

  DELETE FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13e';
  SELECT count(*) INTO n_left FROM public."RoleGrantSeedLog";
  IF n_left = 0 THEN
    EXECUTE 'DROP TABLE public."RoleGrantSeedLog"';
  END IF;
  RAISE NOTICE '2026-12-13e rolled back: % values removed, % changed since and kept.', n_del, n_kept;
END $$;

COMMIT;
