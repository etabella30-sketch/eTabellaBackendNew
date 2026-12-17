-- 2026-12-13f_exports_keys_default_on.up.sql
--
-- Exports and outputs card, owner decision D2 (a) 2026-12-13 (plan docs/superpowers/plans/
-- 2026-12-13-exports-and-outputs-card.md in the front-end repo): before the 15 Exports and outputs keys are checked by
-- the screens and the server, every existing role gets them ON where no choice is stored, so nobody loses an Outputs
-- function on release day. A case admin or a super admin turns one off afterwards.
--
-- Why
-- ---
--   A key without an old code (nPMid NULL) is on for a role only through a stored value: the case's value
--   ("CaseRoleCatalogueGrant", unless it follows the role), else the role's ("RoleCatalogueGrant"), else OFF
--   (et_case_role_on). No role holds a value for these keys on the isolated stack, so enforcing them as stored would
--   take Outputs, case packages, data exports and output downloads away from every member. Today the old code ED
--   (Export / Download) alone gives all 15; ED keeps its own check after this.
--
-- What it does
-- ------------
--   * For every ACTIVE role ("RoleMaster"."cRStatus" = 'A') and each of these 15 keys (nPMid NULL):
--       exp.open_outputs, exp.prepare_case_package, exp.burn_marks_into_package_pdfs, exp.export_master_index,
--       exp.export_facts_qfacts_and_doclinks, exp.export_tags_and_tasks, exp.export_transcript_index, exp.marked_pdf,
--       exp.export_linked_bundle, exp.export_timeline, exp.download_output, exp.regenerate_output,
--       exp.share_output_link, exp.delete_output, exp.delete_all_outputs
--     that has NO "RoleCatalogueGrant" row: insert ("nRoleid", "cKey", "bOn" = true, "dUpdateDt" = the run's time).
--   * Records each inserted row in "RoleGrantSeedLog" (additive table, made by 2026-12-11c or here when missing; batch
--     '2026-12-13f') so the rollback removes exactly these rows and nothing else.
--
-- What it does NOT do
-- -------------------
--   * No stored value changes: a role's existing On or Off, every case value ("CaseRoleCatalogueGrant"), every person or
--     team change ("UserCatalogueOverride", "TeamCatalogueOverride") and every old-code denial ("UserPermission") stay.
--   * Inactive roles and keys of other headings are not touched.
--   * Runs once: when batch '2026-12-13f' is recorded, a second run changes nothing (a role made later keeps what it was
--     made with: a blank role stays blank).
--   * No function changes. No build needed for this script.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s; "RoleCatalogueGrant" locked against writes (SHARE ROW EXCLUSIVE) while it runs: a
--     role page that saves in those milliseconds waits.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Drift guard: the 15 keys must exist without an old code.
--   * Test: 2026-12-13f_exports_keys_default_on.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-13f_exports_keys_default_on.down.sql (removes the recorded rows still On and unchanged since).
--   * Apply kit: apply-exports-keys-default-on-2026-12-13.ps1 (check only by default; -Apply with the owner's yes).
--
-- Read-only checks before applying:
--   SELECT to_regclass('public."RoleGrantSeedLog"') IS NOT NULL AS log_exists;   -- false: 'ready'
--   -- if true: SELECT count(*) FROM public."RoleGrantSeedLog" WHERE "cBatch" = '2026-12-13f';  -- > 0: 'applied'
--   The counts per role: check-exports-keys-2026-12-13.sql.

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
  IF EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l WHERE l."cBatch" = '2026-12-13f') THEN
    RAISE NOTICE '2026-12-13f already applied: nothing to do.';
    RETURN;
  END IF;

  SELECT count(*) INTO n_keys FROM public."PermissionCatalogue" c WHERE c."cKey" IN ('exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index', 'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index', 'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output', 'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs') AND c."nPMid" IS NULL;
  IF n_keys <> 15 THEN
    RAISE EXCEPTION 'Drift: % of the 15 Exports and outputs keys found without an old code (expected 15). Nothing was changed.', n_keys;
  END IF;

  SELECT md5(COALESCE(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"), '')) INTO h_before
    FROM public."RoleCatalogueGrant" g;

  WITH ins AS (
    INSERT INTO public."RoleCatalogueGrant" ("nRoleid", "cKey", "bOn", "dUpdateDt")
    SELECT r."nRoleid", c."cKey", true, t
      FROM public."RoleMaster" r
      CROSS JOIN public."PermissionCatalogue" c
     WHERE r."cRStatus" = 'A' AND c."cKey" IN ('exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index', 'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index', 'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output', 'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs') AND c."nPMid" IS NULL
       AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey")
    ON CONFLICT ("nRoleid", "cKey") DO NOTHING
    RETURNING "nRoleid", "cKey"
  )
  INSERT INTO public."RoleGrantSeedLog" ("cBatch", "nRoleid", "cKey", "dInserted")
  SELECT '2026-12-13f', i."nRoleid", i."cKey", t FROM ins i;
  GET DIAGNOSTICS n_log = ROW_COUNT;

  SELECT count(*) INTO n_ins FROM public."RoleCatalogueGrant" g
    JOIN public."RoleGrantSeedLog" l ON l."cBatch" = '2026-12-13f' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey"
   WHERE g."bOn" AND g."dUpdateDt" = t;

  -- the rows that were there before: byte for byte the same
  SELECT md5(COALESCE(string_agg(to_jsonb(g)::text, '|' ORDER BY g."nRoleid", g."cKey"), '')) INTO h_after
    FROM public."RoleCatalogueGrant" g
   WHERE NOT EXISTS (SELECT 1 FROM public."RoleGrantSeedLog" l
                      WHERE l."cBatch" = '2026-12-13f' AND l."nRoleid" = g."nRoleid" AND l."cKey" = g."cKey");

  IF n_ins <> n_log OR h_after IS DISTINCT FROM h_before
     OR EXISTS (SELECT 1 FROM public."RoleMaster" r CROSS JOIN public."PermissionCatalogue" c
                 WHERE r."cRStatus" = 'A' AND c."cKey" IN ('exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index', 'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index', 'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output', 'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs') AND c."nPMid" IS NULL
                   AND NOT EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g
                                    WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey")) THEN
    RAISE EXCEPTION 'After-check failed (logged %, inserted On %, stored values unchanged: %). Rolled back, nothing was changed.',
      n_log, n_ins, h_after IS NOT DISTINCT FROM h_before;
  END IF;
  RAISE NOTICE '2026-12-13f applied: % Exports and outputs values turned On for roles that held none.', n_log;
END $$;

COMMIT;
