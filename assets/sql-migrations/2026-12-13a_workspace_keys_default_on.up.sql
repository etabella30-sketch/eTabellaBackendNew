-- 2026-12-13a_workspace_keys_default_on.up.sql
--
-- Workspace card, owner decision D2 (a) 2026-12-13 (plan docs/superpowers/plans/2026-12-13-workspace-card.md in the
-- front-end repo): before the 14 Workspace keys without an old code are checked by the screens
-- and the server, every existing role gets them ON where no choice is stored, so nobody loses a Workspace function on
-- release day. A case admin or a super admin turns one off afterwards.
--
-- Why
-- ---
--   A key without an old code (nPMid NULL) is on for a role only through a stored value: the case's value
--   ("CaseRoleCatalogueGrant", unless it follows the role), else the role's ("RoleCatalogueGrant"), else OFF
--   (et_case_role_on). Most roles hold no Workspace value (the isolated stack: none at all), so enforcing the
--   keys as stored would take Advanced mode, saved views and task writes away from their members.
--
-- What it does
-- ------------
--   * For every ACTIVE role ("RoleMaster"."cRStatus" = 'A') and every key "work.%" with nPMid NULL (14 keys) that has
--     NO "RoleCatalogueGrant" row: insert ("nRoleid", "cKey", "bOn" = true, "dUpdateDt" = the run's time).
--   * Records each inserted row in "RoleGrantSeedLog" (additive table, made by 2026-12-11c or here when missing; batch '2026-12-13a') so the rollback removes
--     exactly these rows and nothing else.
--
-- What it does NOT do
-- -------------------
--   * No stored value changes: a role's existing On or Off, every case value ("CaseRoleCatalogueGrant"), every person or
--     team change ("UserCatalogueOverride", "TeamCatalogueOverride") and every old-code denial ("UserPermission") stay.
--   * Inactive roles, keys of other headings and the two old-code Workspace keys (WS, TS) are not touched.
--   * Runs once: when batch '2026-12-13a' is recorded, a second run changes nothing (a role made later keeps what it was
--     made with: a blank role stays blank).
--   * No function changes. No coreapi build needed for this script.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s; "RoleCatalogueGrant" locked against writes (SHARE ROW EXCLUSIVE) while it runs: a
--     role page that saves in those milliseconds waits.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Drift guard: exactly 14 "work.%" keys without an old code must exist.
--   * Test: 2026-12-13a_workspace_keys_default_on.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-13a_workspace_keys_default_on.down.sql (removes the recorded rows still On and unchanged since).
--
-- Read-only checks before applying:
--   SELECT to_regclass('public."RoleGrantSeedLog"') IS NOT NULL AS log_exists;   -- false: 'ready'
--   -- if true: SELECT count(*) FROM public."RoleGrantSeedLog" WHERE "cBatch" = '2026-12-13a';  -- > 0: 'applied'
--   The counts per role: check-workspace-keys-2026-12-13.sql.

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database). Nothing was changed.', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL OR to_regclass('public."RoleCatalogueGrant"') IS NULL
     OR to_regclass('public."RoleMaster"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue", "RoleCatalogueGrant" or "RoleMaster" does not exist. Nothing was changed.';
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public."RoleGrantSeedLog" (
  "cBatch"    text        NOT NULL,
  "nRoleid"   uuid        NOT NULL,
  "cKey"      text        NOT NULL,
  "dInserted" timestamptz NOT NULL,
  PRIMARY KEY ("cBatch", "nRoleid", "cKey")
);
COMMENT ON TABLE public."RoleGrantSeedLog" IS
  'Role values inserted by a seeding migration (batch = the migration), so its rollback removes exactly those rows.';

LOCK TABLE public."RoleCatalogueGrant" IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
  n_keys int; n_ins int; n_log int; t timestamptz := clock_timestamp(); h_before text; h_after text;
BEGIN
  IF EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13a') THEN
    RAISE NOTICE '2026-12-13a already applied: nothing to do.';
    RETURN;
  END IF;

  SELECT count(*) INTO n_keys FROM public."PermissionCatalogue" c WHERE c."cKey" LIKE 'work.%' AND c."nPMid" IS NULL;
  IF n_keys <> 14 THEN
    RAISE EXCEPTION 'Drift: % Workspace keys without an old code (expected 14). Nothing was changed.', n_keys;
  END IF;

  SELECT md5(COALESCE(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"), '')) INTO h_before
    FROM public."RoleCatalogueGrant" g;

  WITH ins AS (
    INSERT INTO public."RoleCatalogueGrant" ("nRoleid", "cKey", "bOn", "dUpdateDt")
    SELECT r."nRoleid", c."cKey", true, t
      FROM public."RoleMaster" r
      CROSS JOIN public."PermissionCatalogue" c
     WHERE r."cRStatus" = 'A' AND c."cKey" LIKE 'work.%' AND c."nPMid" IS NULL
       AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey")
    ON CONFLICT ("nRoleid", "cKey") DO NOTHING
    RETURNING "nRoleid", "cKey"
  )
  INSERT INTO public."RoleGrantSeedLog" ("cBatch", "nRoleid", "cKey", "dInserted")
  SELECT '2026-12-13a', i."nRoleid", i."cKey", t FROM ins i;
  GET DIAGNOSTICS n_log = ROW_COUNT;

  SELECT count(*) INTO n_ins FROM public."RoleCatalogueGrant" g
    JOIN public."RoleGrantSeedLog" l ON l."cBatch" = '2026-12-13a' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey"
   WHERE g."bOn" AND g."dUpdateDt" = t;

  -- the rows that were there before: byte for byte the same
  SELECT md5(COALESCE(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"), '')) INTO h_after
    FROM public."RoleCatalogueGrant" g
   WHERE NOT EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l
                      WHERE l."cBatch" = '2026-12-13a' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey");

  IF n_ins <> n_log OR h_after IS DISTINCT FROM h_before
     OR EXISTS (SELECT 1 FROM public."RoleMaster" r CROSS JOIN public."PermissionCatalogue" c
                 WHERE r."cRStatus" = 'A' AND c."cKey" LIKE 'work.%' AND c."nPMid" IS NULL
                   AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g
                                    WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey")) THEN
    RAISE EXCEPTION 'After-check failed (logged %, inserted On %, stored values unchanged: %). Rolled back, nothing was changed.',
      n_log, n_ins, h_after IS NOT DISTINCT FROM h_before;
  END IF;
  RAISE NOTICE '2026-12-13a applied: % Workspace values turned On for roles that held none.', n_log;
END $$;

COMMIT;
