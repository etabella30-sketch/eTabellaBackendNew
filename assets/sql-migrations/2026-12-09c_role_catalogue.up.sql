-- 2026-12-09c_role_catalogue.up.sql
--
-- Why
-- ---
-- Owner 2026-12-09 (role creation flow of the Admin 3.0 redesign, RoleEdit): a super admin creates and edits a global
-- role against a catalogue of 185 permissions in 12 headings, not only the 16 legacy permission modules. This script adds
-- the storage and the database side of that flow: the catalogue, a role's values for the 169 new permissions, the role's
-- details (purpose, what it applies to, the role it was based on, a revision), and four functions for the admin page.
-- Nothing here enforces the new permissions yet: the 16 legacy modules keep working exactly as today.
--
-- Design
-- ------
--   * "PermissionCatalogue" holds the 185 permissions of the design (the CATS array of RoleEdit.dc.html), in its order
--     (nOrder 1..185). cKey = <heading prefix>.<snake label> (prefixes case, people, access, docs, reader, work, rt, tr,
--     pres, exp, act, box), written out below; gen-role-catalogue-seed.py derives the rows again from the design file.
--     The design's "Export annotated PDF" is exp.marked_pdf, "Export PDF with marks" (the UI says Mark).
--   * 16 rows carry nPMid: the legacy module (PermissionModule) the permission IS. Their value for a role is NOT stored
--     here: it stays the role's template (PermissionDefault, et_role_template), written only by 2026-12-04d's
--     et_global_rolebuilder and et_global_role_template, so the base role, the seeding of cases, the log rows and every
--     case are exactly as today. The 169 other rows are new permissions: their value lives in "RoleCatalogueGrant"
--     (no row, or bOn false = off). An unticked permission is an update to bOn false, never a delete: no function of
--     this script deletes a row.
--   * "RoleDetail": one row per role saved through et_global_role_save: cPurpose (at most 200 characters), cAppliesTo
--     (sessions | case | party | teams), nBasedOnRoleid (the role a create copied; NULL = Blank; set on create only),
--     nRev (+1 on every save), who and when.
--   * cVersion (text) = '<the role's latest "GlobalRoleLog"."nLogid", or 0>.<its "RoleDetail"."nRev", or 0>'. Every
--     template change, rename, remove and apply of 2026-12-04d moves the first part; every save moves the second. An edit
--     must send back the cVersion it was opened with.
--   * et_global_role_save does not write roles itself. Create: et_global_rolebuilder 'N' with nCopyRoleid =
--     nBasedOnRoleid or Default User (Blank) and jDenied = the nPMid whose key is not in jOn. Edit: et_global_rolebuilder
--     'E' when a global custom role is given another cRole (a default role's name is never changed; a different cRole for
--     a default is ignored), then et_global_role_template with the computed jDenied (the same template writes nothing).
--     jDenied also keeps every module the catalogue does not list (a module added after this script): on an edit those
--     the role denies today, on a create those the copied role denies, on a create from Blank every such module of
--     "PermissionModule" (final review I1: the page never shows such a module, so a save never allows it).
--     Then the grant rows (only those whose value changes) and the RoleDetail row. The calls and the upserts run in ONE
--     BEGIN ... EXCEPTION block: a refusal of an inner call raises, the block is rolled back, and the save answers that
--     refusal with nothing written.
--   * Locks: the save takes the global key EXCLUSIVELY (et_global_roles_lock(true), as every global change of
--     2026-12-04d) before it checks the role and its version; the inner calls take it again (re-entrant in the same
--     transaction). So the version check, the calls and the upserts see no other global change. The three read functions
--     take no lock.
--   * Who: super admins only. Each function checks it (UserMaster.isAdmin) and answers 'Not allowed' to anyone else and
--     to a missing or malformed nMasterid.
--
-- What
-- ----
--   New tables (CREATE TABLE IF NOT EXISTS):
--     "PermissionCatalogue" ("cKey" text PK, "cHeading" text NOT NULL, "cGroup" text NOT NULL, "cLabel" text NOT NULL,
--                            "bSensitive" boolean NOT NULL, "nOrder" int NOT NULL UNIQUE, "nPMid" int UNIQUE)   185 rows
--     "RoleCatalogueGrant"  ("nRoleid" uuid NOT NULL, "cKey" text NOT NULL, "bOn" boolean NOT NULL,
--                            "dUpdateDt" timestamp NOT NULL, PK ("nRoleid", "cKey"))   empty; rows only for keys whose
--                            nPMid IS NULL
--     "RoleDetail"          ("nRoleid" uuid PK, "cPurpose" text, "cAppliesTo" text CHECK (sessions | case | party |
--                            teams), "nBasedOnRoleid" uuid, "nRev" int NOT NULL, "nUpdateid" uuid,
--                            "dUpdateDt" timestamp NOT NULL)   empty
--   New functions (input: one json object; output: a refcursor):
--     et_pm_catalogue(json, refcursor)          in { nMasterid }. Rows by nOrder: { cKey, cHeading, cGroup, cLabel,
--         bSensitive, nOrder, nPMid }. Refusal: one row { msg -1, value 'Not allowed' }.
--     et_global_role_detail(json, refcursor)    in { nMasterid, nRoleid } (a default or an active global role). One row
--         { msg 1, value 'Detail', nRoleid, cRole, bDefault, nBaseRoleid (et_role_base), cPurpose, cAppliesTo,
--         nBasedOnRoleid, jOn, cVersion }; jOn = jsonb array of cKey in nOrder: the catalogue rows whose nPMid is set and
--         not in et_role_template(role), and the rows whose grant row has bOn. Refusals, in this order: Not allowed,
--         Invalid request (nRoleid missing or malformed), Role not found; a refusal row has the same keys, all but msg,
--         value and nRoleid NULL.
--     et_global_role_coverage(json, refcursor)  in { nMasterid }. Rows { nRoleid, cHeading, nOn int } for the five
--         defaults and every active global role (the roles of et_global_rolelist): one row per heading with at least one
--         permission on (as jOn above). Refusal: one row { msg -1, value 'Not allowed' }.
--     et_global_role_save(json, refcursor)      in { nMasterid, nRoleid (edit) | null (create), cRole, nBasedOnRoleid
--         (create only; null = Blank), jOn (JSON array of cKey, or a JSON string holding one), cPurpose, cAppliesTo,
--         cVersion (edit) }. One row { msg, value, nRoleid, cVersion }; value 'Saved' (nRoleid = the role, cVersion its
--         new version). Refusals, checked in this order, nothing written: Not allowed; Invalid request (nRoleid or
--         nBasedOnRoleid malformed, jOn not an array of text, cAppliesTo not one of the four or missing on create,
--         cPurpose longer than 200 characters after trimming, cVersion missing on edit); Unknown permission (a jOn key
--         not in the catalogue); Roles are being updated, try again (the global key stayed taken for about 2 s); Role not
--         found (edit of anything but a default or an active global role); Changed since you opened it (edit, cVersion
--         differs; the row carries the current cVersion); then what et_global_rolebuilder / et_global_role_template
--         refuse (Name required, Name too long, Name already used, Copy source not found, ...). A refusal row: nRoleid =
--         the nRoleid sent (NULL on create), cVersion NULL except for 'Changed since you opened it'.
--         Values written: cPurpose trimmed ('' = NULL) and cAppliesTo as sent, on create and on edit (on an edit a missing
--         cAppliesTo is allowed and stored as NULL); nBasedOnRoleid on create only; nRev + 1; nUpdateid = nMasterid.
--   Nothing else: no existing function is replaced, no existing table or row is touched.
--
-- Rows
-- ----
-- This script inserts the 185 rows of "PermissionCatalogue" (INSERT ... ON CONFLICT DO NOTHING) and creates the three
-- tables and four functions. No DELETE, UPDATE, TRUNCATE, DROP or ALTER of anything that exists. At run time only
-- et_global_role_save writes: through et_global_rolebuilder / et_global_role_template exactly what they write today
-- (see 2026-12-04d_global_roles.up.sql, Rows), then INSERT ... ON CONFLICT DO UPDATE of "RoleCatalogueGrant" (only rows
-- whose bOn changes; an OFF row is inserted only over an existing ON row, never for a key that has no row) and of
-- "RoleDetail" (one row per role). No function of this script deletes a row.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-04d_global_roles first (the drift guard below requires its bodies of et_global_rolebuilder and
--     et_global_role_template, the two functions et_global_role_save calls). Independent of 2026-12-08* and 2026-12-09*.
--   * On a first run (none of the four functions exists) none of the three tables may exist either: a leftover table (a
--     half-done manual run, someone else's table) is not adopted; the script stops instead.
--   * After loading, every new function must hold this script's own body and the catalogue exactly this script's 185 rows
--     (row hash below), and every "PermissionModule"."nPMid" must have a catalogue row (a 17th module stops the script with
--     "Drift" naming it, instead of being a module the role page never shows); otherwise the transaction stops and
--     nothing is kept.
--   * coreapi routes (not part of this script): et_pm_catalogue, et_global_role_detail and et_global_role_coverage only
--     read and may be served on GET; et_global_role_save writes and must be POST only.
--   * Test: 2026-12-09c_role_catalogue.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-09c_role_catalogue.down.sql (drops the four functions and the three tables: DESTRUCTIVE once
--     roles were saved, see that file).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes live bodies as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), looked up
-- by exact signature, and runs only when
--   the two functions the save calls hold 2026-12-04d's bodies:
--     et_global_rolebuilder(json, refcursor)      983006668c84cfb61e2059ec2b144a71
--     et_global_role_template(json, refcursor)    d81955e66d5e08f7cbe4b601db2a5fa5
--   and every function it creates is missing (first run) or this script's own body (a second run changes nothing):
--     et_pm_catalogue(json, refcursor)            28823957c0e070bfe3c0194aa9b28e94
--     et_global_role_detail(json, refcursor)      5e6b1d995a244c97fde0b658ace81d28
--     et_global_role_coverage(json, refcursor)    e0488ef9ba68479e8478e2b140406c51
--     et_global_role_save(json, refcursor)        d1775de6e43680139dc4b96bfdc07efe
--   or, for et_global_role_save only, the body of this script's first revision (commit b7957ce50), which this run
--   replaces: b4c9b10901f0b7849575b93e45b60dea.
-- Anything else stops with "Drift" and nothing is changed.
-- The catalogue after loading: 185 rows, md5(string_agg(row::text, '|' ORDER BY "nOrder")) = 1d86ca45a08674ae6a984b0a255751c9.
-- Read-only check before applying (state must be 'matches' for the first two rows and 'missing' for the others on a
-- first run; over the first revision, et_global_role_save 'differs' with live = b4c9b10901f0b7849575b93e45b60dea):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.h THEN 'matches' ELSE 'differs' END AS state
--     FROM (VALUES ('et_global_rolebuilder(json, refcursor)', '983006668c84cfb61e2059ec2b144a71'),
--                  ('et_global_role_template(json, refcursor)', 'd81955e66d5e08f7cbe4b601db2a5fa5'),
--                  ('et_pm_catalogue(json, refcursor)', '28823957c0e070bfe3c0194aa9b28e94'),
--                  ('et_global_role_detail(json, refcursor)', '5e6b1d995a244c97fde0b658ace81d28'),
--                  ('et_global_role_coverage(json, refcursor)', 'e0488ef9ba68479e8478e2b140406c51'),
--                  ('et_global_role_save(json, refcursor)', 'd1775de6e43680139dc4b96bfdc07efe')) v(fn, h)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- and, on a first run, no table of these names may exist yet (every column must be NULL):
--   SELECT to_regclass('public."PermissionCatalogue"'), to_regclass('public."RoleCatalogueGrant"'), to_regclass('public."RoleDetail"');
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-09c_role_catalogue.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the role catalogue migration';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.prev,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1, 'et_global_rolebuilder(json, refcursor)',   '983006668c84cfb61e2059ec2b144a71'),
              (2, 'et_global_role_template(json, refcursor)', 'd81955e66d5e08f7cbe4b601db2a5fa5')
            ) t(n, fn, prev)) v
   WHERE v.live IS NULL OR v.live <> v.prev;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body 2026-12-04d_global_roles.up.sql left, see the header); nothing was changed', bad;
  END IF;
  SELECT string_agg(v.fn || ' has md5 ' || v.live, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.own, t.prev,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (3, 'et_pm_catalogue(json, refcursor)',         '28823957c0e070bfe3c0194aa9b28e94', NULL),
              (4, 'et_global_role_detail(json, refcursor)',   '5e6b1d995a244c97fde0b658ace81d28', NULL),
              (5, 'et_global_role_coverage(json, refcursor)', 'e0488ef9ba68479e8478e2b140406c51', NULL),
              -- prev: the body of this script's first revision (commit b7957ce50), replaced by this one.
              (6, 'et_global_role_save(json, refcursor)',     'd1775de6e43680139dc4b96bfdc07efe', 'b4c9b10901f0b7849575b93e45b60dea')
            ) t(n, fn, own, prev)) v
   WHERE v.live IS NOT NULL AND v.live <> v.own AND v.live IS DISTINCT FROM v.prev;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (a function this script creates already exists with another body, see the header); nothing was changed', bad;
  END IF;
  -- First run (none of the four functions exists yet): none of the three tables may exist either.
  IF NOT EXISTS (SELECT 1 FROM unnest(ARRAY['et_pm_catalogue(json, refcursor)', 'et_global_role_detail(json, refcursor)',
                                            'et_global_role_coverage(json, refcursor)', 'et_global_role_save(json, refcursor)']) s
                  WHERE to_regprocedure('public.' || s) IS NOT NULL) THEN
    SELECT string_agg(t, ', ') INTO bad FROM unnest(ARRAY['PermissionCatalogue', 'RoleCatalogueGrant', 'RoleDetail']) t
     WHERE to_regclass(format('public.%I', t)) IS NOT NULL;
    IF bad IS NOT NULL THEN
      RAISE EXCEPTION 'Table % already exists while none of this script''s functions does (a half-done run or someone else''s table, see the header); nothing was changed', bad;
    END IF;
  END IF;
END $$;

-- The permission catalogue: the 185 permissions of the design, in its order. nPMid: the legacy module the permission is.
CREATE TABLE IF NOT EXISTS public."PermissionCatalogue" (
  "cKey" text PRIMARY KEY, "cHeading" text NOT NULL, "cGroup" text NOT NULL, "cLabel" text NOT NULL,
  "bSensitive" boolean NOT NULL, "nOrder" int NOT NULL UNIQUE, "nPMid" int UNIQUE);
-- A role's value of a new permission (a catalogue key whose nPMid IS NULL). No row, or bOn false = off.
CREATE TABLE IF NOT EXISTS public."RoleCatalogueGrant" (
  "nRoleid" uuid NOT NULL, "cKey" text NOT NULL, "bOn" boolean NOT NULL, "dUpdateDt" timestamp NOT NULL,
  PRIMARY KEY ("nRoleid", "cKey"));
-- The details of a role saved through et_global_role_save.
CREATE TABLE IF NOT EXISTS public."RoleDetail" (
  "nRoleid" uuid PRIMARY KEY, "cPurpose" text,
  "cAppliesTo" text CHECK ("cAppliesTo" IN ('sessions', 'case', 'party', 'teams')),
  "nBasedOnRoleid" uuid, "nRev" int NOT NULL, "nUpdateid" uuid, "dUpdateDt" timestamp NOT NULL);

-- The 185 rows (gen-role-catalogue-seed.py, from RoleEdit.dc.html of the Admin 3.0 redesign). A second run inserts nothing.
INSERT INTO public."PermissionCatalogue" ("cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid") VALUES
  ('case.view_case', 'Case', 'Case record', 'View case', false, 1, 16),
  ('case.create_case', 'Case', 'Case record', 'Create case', false, 2, NULL),
  ('case.edit_case_details', 'Case', 'Case record', 'Edit case details', false, 3, NULL),
  ('case.archive_and_unarchive_case', 'Case', 'Lifecycle', 'Archive and unarchive case', true, 4, NULL),
  ('case.delete_case', 'Case', 'Lifecycle', 'Delete case', true, 5, NULL),
  ('case.set_rt_simulation_document_source', 'Case', 'Setup', 'Set RT Simulation document source', false, 6, NULL),
  ('people.add_existing_user_to_case', 'People and teams', 'Users', 'Add existing user to case', false, 7, NULL),
  ('people.create_new_user', 'People and teams', 'Users', 'Create new user', true, 8, NULL),
  ('people.edit_user', 'People and teams', 'Users', 'Edit user', false, 9, NULL),
  ('people.set_a_users_password', 'People and teams', 'Users', 'Set a user''s password', true, 10, NULL),
  ('people.set_access_end_date', 'People and teams', 'Users', 'Set access end date', true, 11, NULL),
  ('people.remove_user_from_case', 'People and teams', 'Users', 'Remove user from case', true, 12, NULL),
  ('people.create_team', 'People and teams', 'Teams', 'Create team', false, 13, NULL),
  ('people.edit_team', 'People and teams', 'Teams', 'Edit team', false, 14, NULL),
  ('people.move_user_between_teams', 'People and teams', 'Teams', 'Move user between teams', false, 15, NULL),
  ('people.delete_team', 'People and teams', 'Teams', 'Delete team', true, 16, NULL),
  ('people.view_participants', 'People and teams', 'Participants', 'View participants', false, 17, 2),
  ('people.add_participant', 'People and teams', 'Participants', 'Add participant', false, 18, NULL),
  ('people.edit_participant', 'People and teams', 'Participants', 'Edit participant', false, 19, NULL),
  ('people.delete_participant', 'People and teams', 'Participants', 'Delete participant', true, 20, NULL),
  ('people.create_role_or_organisation', 'People and teams', 'Participants', 'Create role or organisation', false, 21, NULL),
  ('people.export_participants', 'People and teams', 'Participants', 'Export participants', false, 22, NULL),
  ('access.create_or_copy_role', 'Roles and access', 'Case roles', 'Create or copy role', false, 23, NULL),
  ('access.rename_role', 'Roles and access', 'Case roles', 'Rename role', false, 24, NULL),
  ('access.remove_role', 'Roles and access', 'Case roles', 'Remove role', true, 25, NULL),
  ('access.edit_role_permissions', 'Roles and access', 'Case roles', 'Edit role permissions', true, 26, NULL),
  ('access.reset_role_to_default', 'Roles and access', 'Case roles', 'Reset role to default', true, 27, NULL),
  ('access.create_and_rename_global_role', 'Roles and access', 'Global roles', 'Create and rename global role', false, 28, NULL),
  ('access.remove_global_role', 'Roles and access', 'Global roles', 'Remove global role', true, 29, NULL),
  ('access.edit_global_role_template', 'Roles and access', 'Global roles', 'Edit global role template', true, 30, NULL),
  ('access.apply_global_role_to_all_cases', 'Roles and access', 'Global roles', 'Apply global role to all cases', true, 31, NULL),
  ('access.change_a_users_role', 'Roles and access', 'Person and team', 'Change a user''s role', true, 32, NULL),
  ('access.change_a_persons_permissions', 'Roles and access', 'Person and team', 'Change a person''s permissions', true, 33, NULL),
  ('access.reset_a_person_to_role', 'Roles and access', 'Person and team', 'Reset a person to role', true, 34, NULL),
  ('access.change_a_teams_permissions', 'Roles and access', 'Person and team', 'Change a team''s permissions', true, 35, NULL),
  ('access.change_permission_switches', 'Roles and access', 'Switches', 'Change permission switches', true, 36, NULL),
  ('access.view_refusal_log', 'Roles and access', 'Switches', 'View refusal log', false, 37, NULL),
  ('access.share_bundles_and_files_with_teams', 'Roles and access', 'Sharing', 'Share bundles and files with teams', false, 38, 4),
  ('access.remove_team_access', 'Roles and access', 'Sharing', 'Remove team access', true, 39, NULL),
  ('access.share_facts_and_doclinks', 'Roles and access', 'Sharing', 'Share facts and DocLinks', false, 40, NULL),
  ('access.share_document_by_link', 'Roles and access', 'Sharing', 'Share document by link', true, 41, NULL),
  ('access.send_quick_view_invitation', 'Roles and access', 'Sharing', 'Send Quick View invitation', false, 42, NULL),
  ('access.edit_own_profile', 'Roles and access', 'Profile', 'Edit own profile', false, 43, 12),
  ('docs.view_bundles_and_files', 'Documents', 'Bundles and files', 'View bundles and files', false, 44, NULL),
  ('docs.open_preview', 'Documents', 'Bundles and files', 'Open preview', false, 45, NULL),
  ('docs.download_files', 'Documents', 'Bundles and files', 'Download files', false, 46, 10),
  ('docs.download_with_hyperlinked_documents', 'Documents', 'Bundles and files', 'Download with hyperlinked documents', false, 47, NULL),
  ('docs.download_original_file', 'Documents', 'Bundles and files', 'Download original file', false, 48, NULL),
  ('docs.view_document_properties', 'Documents', 'Document Store', 'View document properties', false, 49, 13),
  ('docs.create_folder', 'Documents', 'Document Store', 'Create folder', false, 50, NULL),
  ('docs.rename_file_or_folder', 'Documents', 'Document Store', 'Rename file or folder', false, 51, NULL),
  ('docs.edit_file_details', 'Documents', 'Document Store', 'Edit file details', false, 52, NULL),
  ('docs.edit_tab_and_folder_references', 'Documents', 'Document Store', 'Edit tab and folder references', false, 53, NULL),
  ('docs.edit_columns_in_bulk', 'Documents', 'Document Store', 'Edit columns in bulk', false, 54, NULL),
  ('docs.move_files', 'Documents', 'Document Store', 'Move files', true, 55, NULL),
  ('docs.copy_files', 'Documents', 'Document Store', 'Copy files', false, 56, NULL),
  ('docs.download_tabs_to_excel', 'Documents', 'Tabs in Excel', 'Download tabs to Excel', false, 57, NULL),
  ('docs.import_tabs_from_excel', 'Documents', 'Tabs in Excel', 'Import tabs from Excel', true, 58, NULL),
  ('docs.upload_files', 'Documents', 'Upload', 'Upload files', false, 59, 7),
  ('docs.upload_to_master_bundle', 'Documents', 'Upload', 'Upload to master bundle', false, 60, 8),
  ('docs.run_ocr_on_upload', 'Documents', 'Upload', 'Run OCR on upload', false, 61, NULL),
  ('docs.replace_duplicate_documents', 'Documents', 'Upload', 'Replace duplicate documents', true, 62, NULL),
  ('docs.paginate', 'Documents', 'Pagination', 'Paginate', true, 63, NULL),
  ('docs.stop_pagination', 'Documents', 'Pagination', 'Stop pagination', false, 64, NULL),
  ('docs.assign_to_private_bundle', 'Documents', 'Private Bundle', 'Assign to Private Bundle', false, 65, NULL),
  ('docs.create_private_bundle_folder', 'Documents', 'Private Bundle', 'Create Private Bundle folder', false, 66, NULL),
  ('docs.remove_from_private_bundle', 'Documents', 'Private Bundle', 'Remove from Private Bundle', false, 67, NULL),
  ('docs.delete_private_bundle_folder', 'Documents', 'Private Bundle', 'Delete Private Bundle folder', true, 68, NULL),
  ('docs.search_documents_and_file_content', 'Documents', 'Search', 'Search documents and file content', false, 69, NULL),
  ('docs.save_searches', 'Documents', 'Search', 'Save searches', false, 70, NULL),
  ('docs.print', 'Documents', 'Output', 'Print', false, 71, 11),
  ('docs.copy_text', 'Documents', 'Output', 'Copy text', false, 72, 14),
  ('reader.open_documents_in_the_reader', 'Reader and analysis', 'Reader', 'Open documents in the reader', false, 73, NULL),
  ('reader.find_in_document', 'Reader and analysis', 'Reader', 'Find in document', false, 74, NULL),
  ('reader.compare_documents', 'Reader and analysis', 'Reader', 'Compare documents', false, 75, NULL),
  ('reader.open_adjacent_documents', 'Reader and analysis', 'Reader', 'Open adjacent documents', false, 76, NULL),
  ('reader.follow_hyperlinks', 'Reader and analysis', 'Reader', 'Follow hyperlinks', false, 77, NULL),
  ('reader.view_document_associations', 'Reader and analysis', 'Reader', 'View document associations', false, 78, NULL),
  ('reader.draw_and_highlight_marks', 'Reader and analysis', 'Marks', 'Draw and highlight marks', false, 79, 9),
  ('reader.view_team_marks_in_marknav', 'Reader and analysis', 'Marks', 'View team marks in MarkNav', false, 80, NULL),
  ('reader.capture_qfact', 'Reader and analysis', 'QFacts', 'Capture QFact', false, 81, 6),
  ('reader.edit_qfact', 'Reader and analysis', 'QFacts', 'Edit QFact', false, 82, NULL),
  ('reader.delete_qfact', 'Reader and analysis', 'QFacts', 'Delete QFact', true, 83, NULL),
  ('reader.convert_qfact_to_fact', 'Reader and analysis', 'QFacts', 'Convert QFact to Fact', false, 84, NULL),
  ('reader.change_issues_on_many_qfacts', 'Reader and analysis', 'QFacts', 'Change issues on many QFacts', true, 85, NULL),
  ('reader.create_fact', 'Reader and analysis', 'Facts', 'Create Fact', false, 86, NULL),
  ('reader.edit_fact', 'Reader and analysis', 'Facts', 'Edit Fact', false, 87, NULL),
  ('reader.delete_fact', 'Reader and analysis', 'Facts', 'Delete Fact', true, 88, NULL),
  ('reader.set_review_and_dispute_status', 'Reader and analysis', 'Facts', 'Set review and dispute status', false, 89, NULL),
  ('reader.add_fact_links', 'Reader and analysis', 'Facts', 'Add fact links', false, 90, NULL),
  ('reader.comment_on_facts', 'Reader and analysis', 'Facts', 'Comment on facts', false, 91, NULL),
  ('reader.create_doclink', 'Reader and analysis', 'DocLinks', 'Create DocLink', false, 92, NULL),
  ('reader.open_doclink', 'Reader and analysis', 'DocLinks', 'Open DocLink', false, 93, NULL),
  ('reader.delete_doclink', 'Reader and analysis', 'DocLinks', 'Delete DocLink', true, 94, NULL),
  ('reader.create_claim', 'Reader and analysis', 'Claims and issues', 'Create claim', false, 95, NULL),
  ('reader.edit_claim', 'Reader and analysis', 'Claims and issues', 'Edit claim', false, 96, NULL),
  ('reader.delete_claim', 'Reader and analysis', 'Claims and issues', 'Delete claim', true, 97, NULL),
  ('reader.create_issue', 'Reader and analysis', 'Claims and issues', 'Create issue', false, 98, NULL),
  ('reader.edit_issue', 'Reader and analysis', 'Claims and issues', 'Edit issue', false, 99, NULL),
  ('reader.delete_issue', 'Reader and analysis', 'Claims and issues', 'Delete issue', true, 100, NULL),
  ('reader.reorder_claims_and_issues', 'Reader and analysis', 'Claims and issues', 'Reorder claims and issues', false, 101, NULL),
  ('reader.pre_select_and_pin_issues', 'Reader and analysis', 'Claims and issues', 'Pre-select and pin issues', false, 102, NULL),
  ('reader.set_highlight_ranking', 'Reader and analysis', 'Claims and issues', 'Set highlight ranking', false, 103, NULL),
  ('reader.create_group', 'Reader and analysis', 'Private Analysis Groups', 'Create group', false, 104, NULL),
  ('reader.rename_group', 'Reader and analysis', 'Private Analysis Groups', 'Rename group', false, 105, NULL),
  ('reader.delete_group', 'Reader and analysis', 'Private Analysis Groups', 'Delete group', true, 106, NULL),
  ('reader.put_marks_in_a_group', 'Reader and analysis', 'Private Analysis Groups', 'Put marks in a group', false, 107, NULL),
  ('work.open_workspace', 'Workspace', 'Access', 'Open Workspace', false, 108, 1),
  ('work.use_advanced_mode', 'Workspace', 'Access', 'Use Advanced mode', false, 109, NULL),
  ('work.save_views_and_templates', 'Workspace', 'Views', 'Save views and templates', false, 110, NULL),
  ('work.share_a_view_with_the_case_team', 'Workspace', 'Views', 'Share a view with the case team', true, 111, NULL),
  ('work.delete_views', 'Workspace', 'Views', 'Delete views', true, 112, NULL),
  ('work.view_tasks', 'Workspace', 'Tasks', 'View tasks', false, 113, 3),
  ('work.create_task', 'Workspace', 'Tasks', 'Create task', false, 114, NULL),
  ('work.edit_task', 'Workspace', 'Tasks', 'Edit task', false, 115, NULL),
  ('work.assign_users_to_a_task', 'Workspace', 'Tasks', 'Assign users to a task', false, 116, NULL),
  ('work.change_task_status', 'Workspace', 'Tasks', 'Change task status', false, 117, NULL),
  ('work.link_task_to_fact_or_documents', 'Workspace', 'Tasks', 'Link task to fact or documents', false, 118, NULL),
  ('work.delete_task', 'Workspace', 'Tasks', 'Delete task', true, 119, NULL),
  ('work.use_case_prep', 'Workspace', 'Case preparation', 'Use case prep', false, 120, NULL),
  ('work.run_rt_simulation', 'Workspace', 'Case preparation', 'Run RT Simulation', false, 121, NULL),
  ('work.view_case_timeline', 'Workspace', 'Case preparation', 'View case timeline', false, 122, NULL),
  ('work.open_witness_view', 'Workspace', 'Case preparation', 'Open witness view', false, 123, NULL),
  ('rt.view_live_feed', 'Realtime', 'Live feed', 'View live feed', false, 124, 15),
  ('rt.quick_mark', 'Realtime', 'Live feed', 'Quick Mark', false, 125, NULL),
  ('rt.mark_in_realtime', 'Realtime', 'Live feed', 'Mark in Realtime', false, 126, NULL),
  ('rt.compare_with_another_day', 'Realtime', 'Live feed', 'Compare with another day', false, 127, NULL),
  ('rt.search_and_word_index', 'Realtime', 'Live feed', 'Search and Word Index', false, 128, NULL),
  ('rt.open_referenced_documents', 'Realtime', 'Live feed', 'Open referenced documents', false, 129, NULL),
  ('rt.start_session', 'Realtime', 'Session control', 'Start session', false, 130, NULL),
  ('rt.stop_session', 'Realtime', 'Session control', 'Stop session', true, 131, NULL),
  ('rt.close_stale_session', 'Realtime', 'Session control', 'Close stale session', true, 132, NULL),
  ('rt.delete_session', 'Realtime', 'Session control', 'Delete session', true, 133, NULL),
  ('rt.reveal_eclipse_password', 'Realtime', 'Session control', 'Reveal Eclipse password', true, 134, NULL),
  ('rt.use_direct_cloud', 'Realtime', 'Venue session', 'Use direct cloud', false, 135, NULL),
  ('rt.split_to_direct_cloud', 'Realtime', 'Venue session', 'Split to direct cloud', true, 136, NULL),
  ('rt.force_close_incomplete_session', 'Realtime', 'Venue session', 'Force close incomplete session', true, 137, NULL),
  ('rt.acknowledge_warnings', 'Realtime', 'Venue session', 'Acknowledge warnings', false, 138, NULL),
  ('rt.create_and_edit_transcript_theme', 'Realtime', 'Themes', 'Create and edit transcript theme', false, 139, NULL),
  ('rt.set_default_theme', 'Realtime', 'Themes', 'Set default theme', false, 140, NULL),
  ('tr.view_transcripts', 'Transcripts', 'Transcripts', 'View transcripts', false, 141, NULL),
  ('tr.open_transcript_index', 'Transcripts', 'Transcripts', 'Open Transcript Index', false, 142, NULL),
  ('tr.duplicate_transcript', 'Transcripts', 'Transcripts', 'Duplicate transcript', false, 143, NULL),
  ('tr.import_transcript', 'Transcripts', 'Production', 'Import transcript', false, 144, NULL),
  ('tr.save_transcript_as_draft', 'Transcripts', 'Production', 'Save transcript as draft', false, 145, NULL),
  ('tr.publish_transcript', 'Transcripts', 'Production', 'Publish transcript', true, 146, NULL),
  ('tr.re_publish_transcript', 'Transcripts', 'Production', 'Re-publish transcript', true, 147, NULL),
  ('tr.upload_final_transcript', 'Transcripts', 'Production', 'Upload final transcript', false, 148, NULL),
  ('tr.delete_transcript', 'Transcripts', 'Production', 'Delete transcript', true, 149, NULL),
  ('tr.download_transcript_pdf', 'Transcripts', 'Output', 'Download transcript PDF', false, 150, NULL),
  ('tr.export_transcript_to_word', 'Transcripts', 'Output', 'Export transcript to Word', false, 151, NULL),
  ('tr.print_transcript_as_pdf', 'Transcripts', 'Output', 'Print transcript as PDF', false, 152, NULL),
  ('tr.print_word_index', 'Transcripts', 'Output', 'Print Word Index', false, 153, NULL),
  ('pres.open_master_index_as_presenter', 'Presentation', 'Presentation', 'Open Master Index as presenter', false, 154, 5),
  ('exp.open_outputs', 'Exports and outputs', 'Case package', 'Open Outputs', false, 155, NULL),
  ('exp.prepare_case_package', 'Exports and outputs', 'Case package', 'Prepare case package', false, 156, NULL),
  ('exp.burn_marks_into_package_pdfs', 'Exports and outputs', 'Case package', 'Burn marks into package PDFs', true, 157, NULL),
  ('exp.export_master_index', 'Exports and outputs', 'Data exports', 'Export Master Index', false, 158, NULL),
  ('exp.export_facts_qfacts_and_doclinks', 'Exports and outputs', 'Data exports', 'Export facts, QFacts and DocLinks', false, 159, NULL),
  ('exp.export_tags_and_tasks', 'Exports and outputs', 'Data exports', 'Export tags and tasks', false, 160, NULL),
  ('exp.export_transcript_index', 'Exports and outputs', 'Data exports', 'Export transcript index', false, 161, NULL),
  ('exp.marked_pdf', 'Exports and outputs', 'Data exports', 'Export PDF with marks', false, 162, NULL),
  ('exp.export_linked_bundle', 'Exports and outputs', 'Data exports', 'Export linked bundle', false, 163, NULL),
  ('exp.export_timeline', 'Exports and outputs', 'Data exports', 'Export timeline', false, 164, NULL),
  ('exp.download_output', 'Exports and outputs', 'Manage outputs', 'Download output', false, 165, NULL),
  ('exp.regenerate_output', 'Exports and outputs', 'Manage outputs', 'Regenerate output', false, 166, NULL),
  ('exp.share_output_link', 'Exports and outputs', 'Manage outputs', 'Share output link', true, 167, NULL),
  ('exp.delete_output', 'Exports and outputs', 'Manage outputs', 'Delete output', true, 168, NULL),
  ('exp.delete_all_outputs', 'Exports and outputs', 'Manage outputs', 'Delete all outputs', true, 169, NULL),
  ('act.view_case_activity', 'Activity and notifications', 'Activity', 'View case activity', false, 170, NULL),
  ('act.use_notification_inbox', 'Activity and notifications', 'Activity', 'Use notification inbox', false, 171, NULL),
  ('box.add_venue_box', 'Venue boxes', 'Box management', 'Add venue box', false, 172, NULL),
  ('box.issue_enrolment_code', 'Venue boxes', 'Box management', 'Issue enrolment code', true, 173, NULL),
  ('box.confirm_box_fingerprint', 'Venue boxes', 'Box management', 'Confirm box fingerprint', true, 174, NULL),
  ('box.quarantine_or_re_approve_box', 'Venue boxes', 'Box management', 'Quarantine or re-approve box', true, 175, NULL),
  ('box.assign_or_remove_case', 'Venue boxes', 'Box management', 'Assign or remove case', false, 176, NULL),
  ('box.resolve_orphan_sessions', 'Venue boxes', 'Box management', 'Resolve orphan sessions', true, 177, NULL),
  ('box.revoke_box', 'Venue boxes', 'Box management', 'Revoke box', true, 178, NULL),
  ('box.change_transmitter_settings', 'Venue boxes', 'On the box', 'Change transmitter settings', true, 179, NULL),
  ('box.connect_and_test_transmitter', 'Venue boxes', 'On the box', 'Connect and test transmitter', false, 180, NULL),
  ('box.show_reporter_credentials', 'Venue boxes', 'On the box', 'Show reporter credentials', true, 181, NULL),
  ('box.issue_operator_code', 'Venue boxes', 'On the box', 'Issue operator code', true, 182, NULL),
  ('box.issue_and_revoke_room_codes', 'Venue boxes', 'On the box', 'Issue and revoke room codes', true, 183, NULL),
  ('box.download_diagnostics_and_log', 'Venue boxes', 'On the box', 'Download diagnostics and log', false, 184, NULL),
  ('box.clear_connectivity_log', 'Venue boxes', 'On the box', 'Clear connectivity log', true, 185, NULL)
ON CONFLICT DO NOTHING;

-- New: the catalogue, in its order (super admin).
CREATE OR REPLACE FUNCTION public.et_pm_catalogue(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid"
      FROM public."PermissionCatalogue" c
     ORDER BY c."nOrder";
  RETURN ref;
END $fn$;

-- New: one default or active global role as the edit page shows it (super admin). See the header.
CREATE OR REPLACE FUNCTION public.et_global_role_detail(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true; v_den int[];
  o_value text;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;

  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_role IS NULL THEN
    o_value := 'Invalid request';
  ELSIF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                     WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                       AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
    o_value := 'Role not found';
  END IF;
  IF o_value IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, o_value AS value, v_role AS "nRoleid", NULL::text AS "cRole", NULL::boolean AS "bDefault",
                        NULL::uuid AS "nBaseRoleid", NULL::text AS "cPurpose", NULL::text AS "cAppliesTo",
                        NULL::uuid AS "nBasedOnRoleid", NULL::jsonb AS "jOn", NULL::text AS "cVersion";
    RETURN ref;
  END IF;

  v_den := public.et_role_template(v_role);
  OPEN ref FOR
    SELECT 1 AS msg, 'Detail'::text AS value, r."nRoleid", r."cRole"::text AS "cRole", (r."nSrno" IS NOT NULL) AS "bDefault",
           public.et_role_base(r."nRoleid") AS "nBaseRoleid", d."cPurpose", d."cAppliesTo", d."nBasedOnRoleid",
           -- ON: a legacy module the template allows, or a new permission whose grant row has bOn; in catalogue order.
           (SELECT COALESCE(jsonb_agg(c."cKey" ORDER BY c."nOrder"), '[]'::jsonb)
              FROM public."PermissionCatalogue" c
             WHERE (c."nPMid" IS NOT NULL AND NOT (c."nPMid" = ANY (v_den)))
                OR (c."nPMid" IS NULL AND EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g
                                                   WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey" AND g."bOn"))) AS "jOn",
           (SELECT COALESCE(max(l."nLogid"), 0) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = r."nRoleid")::text
             || '.' || COALESCE(d."nRev", 0)::text AS "cVersion"
      FROM public."RoleMaster" r
      LEFT JOIN public."RoleDetail" d ON d."nRoleid" = r."nRoleid"
     WHERE r."nRoleid" = v_role;
  RETURN ref;
END $fn$;

-- New: per role and heading, how many permissions are on (super admin). The roles of et_global_rolelist: the five
-- defaults and every active global role. One pass: each role's template is read once.
CREATE OR REPLACE FUNCTION public.et_global_role_coverage(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    WITH roles AS (SELECT r."nRoleid" AS id, r."cRole", r."nSrno"
                     FROM public."RoleMaster" r
                     LEFT JOIN public."GlobalRole" g ON g."nRoleid" = r."nRoleid"
                    WHERE r."nSrno" IS NOT NULL OR (g."nRoleid" IS NOT NULL AND r."cRStatus" = 'A')),
         tpl AS (SELECT roles.id, public.et_role_template(roles.id) AS den FROM roles),
         onk AS (SELECT tpl.id, c."cHeading", c."nOrder"
                   FROM tpl JOIN public."PermissionCatalogue" c ON c."nPMid" IS NOT NULL AND NOT (c."nPMid" = ANY (tpl.den))
                 UNION ALL
                 SELECT gr."nRoleid", c."cHeading", c."nOrder"
                   FROM public."RoleCatalogueGrant" gr
                   JOIN public."PermissionCatalogue" c ON c."cKey" = gr."cKey" AND c."nPMid" IS NULL
                  WHERE gr."bOn" AND gr."nRoleid" IN (SELECT roles.id FROM roles))
    SELECT onk.id AS "nRoleid", onk."cHeading", count(*)::int AS "nOn"
      FROM onk JOIN roles ON roles.id = onk.id
     GROUP BY onk.id, roles."nSrno", roles."cRole", onk."cHeading"
     ORDER BY roles."nSrno" NULLS LAST, roles."cRole", onk.id, min(onk."nOrder");
  RETURN ref;
END $fn$;

-- New: create or edit a global role against the catalogue (super admin). See the header.
CREATE OR REPLACE FUNCTION public.et_global_role_save(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_based uuid; v_ok boolean := true; v_create boolean;
  v_name text := regexp_replace(parameter->>'cRole', '^\s+|\s+$', '', 'g');
  v_purpose text := NULLIF(regexp_replace(COALESCE(parameter->>'cPurpose', ''), '^\s+|\s+$', '', 'g'), '');
  v_applies text := parameter->>'cAppliesTo';
  v_given text := NULLIF(parameter->>'cVersion', '');
  v_raw jsonb := (parameter::jsonb)->'jOn';
  v_on text[]; v_den int[]; v_cur refcursor; v_row record;
  o_value text; o_version text;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    v_based := NULLIF(parameter->>'nBasedOnRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  v_create := v_role IS NULL;
  -- jOn: a JSON array of keys (strings), or a JSON string holding one; each key once.
  IF v_raw IS NOT NULL AND jsonb_typeof(v_raw) = 'string' THEN
    BEGIN
      v_raw := (v_raw #>> '{}')::jsonb;
    EXCEPTION WHEN invalid_text_representation THEN
      v_raw := NULL;
    END;
  END IF;
  IF v_raw IS NULL OR jsonb_typeof(v_raw) <> 'array'
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_raw) e WHERE jsonb_typeof(e) <> 'string') THEN
    v_ok := false;
  ELSE
    SELECT COALESCE(array_agg(DISTINCT e #>> '{}'), '{}'::text[]) INTO v_on FROM jsonb_array_elements(v_raw) e;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok
        OR (v_create AND v_applies IS NULL)
        OR (v_applies IS NOT NULL AND v_applies NOT IN ('sessions', 'case', 'party', 'teams'))
        OR COALESCE(length(v_purpose), 0) > 200
        OR (NOT v_create AND v_given IS NULL) THEN
    o_value := 'Invalid request';
  ELSIF EXISTS (SELECT 1 FROM unnest(v_on) k WHERE NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = k)) THEN
    o_value := 'Unknown permission';
  -- One global change at a time, and no case seed or case role change meanwhile (2026-12-04d); held until the end of the
  -- transaction, so the version read below cannot move before the commit. The builders take it again (re-entrant).
  ELSIF NOT public.et_global_roles_lock(true) THEN
    o_value := 'Roles are being updated, try again';
  ELSIF NOT v_create
        AND NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                         WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                           AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
    o_value := 'Role not found';
  ELSIF NOT v_create THEN
    o_version := (SELECT COALESCE(max(l."nLogid"), 0) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = v_role)::text
                 || '.' || COALESCE((SELECT d."nRev" FROM public."RoleDetail" d WHERE d."nRoleid" = v_role), 0)::text;
    IF o_version IS DISTINCT FROM v_given THEN
      o_value := 'Changed since you opened it';
    ELSE
      o_version := NULL;
    END IF;
  END IF;

  IF o_value IS NULL THEN
    -- The legacy modules the role denies: those whose key is not in jOn; and every module the catalogue does not list
    -- (one added later) that the role denies today (edit) or the role it copies denies (create), or, for a create from
    -- Blank, every such module of "PermissionModule". A module the page never showed keeps its denial.
    SELECT COALESCE(array_agg(x.m ORDER BY x.m), '{}'::int[]) INTO v_den
      FROM (SELECT c."nPMid" AS m FROM public."PermissionCatalogue" c
             WHERE c."nPMid" IS NOT NULL AND NOT (c."cKey" = ANY (v_on))
            UNION
            SELECT t.m FROM unnest(public.et_role_template(COALESCE(v_role, v_based))) t(m)
             WHERE (NOT v_create OR v_based IS NOT NULL)
               AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."nPMid" = t.m)
            UNION
            SELECT pm."nPMid" FROM public."PermissionModule" pm
             WHERE v_create AND v_based IS NULL AND pm."nPMid" IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."nPMid" = pm."nPMid")) x;
    -- The calls and the upserts in one block: a refusal of a call raises 'ETRS1', the block is rolled back and the save
    -- answers that refusal; nothing is written.
    BEGIN
      IF v_create THEN
        v_cur := 'et_global_role_save_build';
        PERFORM public.et_global_rolebuilder(jsonb_build_object('nMasterid', v_actor, 'permission', 'N', 'cRole', v_name,
                  'nCopyRoleid', COALESCE(v_based, 'acbac68b-0921-457d-8a6a-543197cfa312'::uuid), 'jDenied', to_jsonb(v_den))::json, v_cur);
        FETCH v_cur INTO v_row;
        CLOSE v_cur;
        IF v_row.msg IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
        END IF;
        v_role := v_row."nRoleid";
      ELSE
        -- A global custom role given another name: renamed by the builder. A default role's name never changes.
        IF v_name IS NOT NULL
           AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = v_role)
           AND v_name IS DISTINCT FROM (SELECT r."cRole"::text FROM public."RoleMaster" r WHERE r."nRoleid" = v_role) THEN
          v_cur := 'et_global_role_save_build';
          PERFORM public.et_global_rolebuilder(jsonb_build_object('nMasterid', v_actor, 'permission', 'E', 'nRoleid', v_role,
                    'cRole', v_name)::json, v_cur);
          FETCH v_cur INTO v_row;
          CLOSE v_cur;
          IF v_row.msg IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
          END IF;
        END IF;
        v_cur := 'et_global_role_save_template';
        PERFORM public.et_global_role_template(jsonb_build_object('nMasterid', v_actor, 'nRoleid', v_role,
                  'jDenied', to_jsonb(v_den))::json, v_cur);
        FETCH v_cur INTO v_row;
        CLOSE v_cur;
        IF v_row.msg IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
        END IF;
      END IF;

      -- The new permissions: only the rows whose value changes (a missing row counts as off).
      INSERT INTO public."RoleCatalogueGrant" AS g ("nRoleid", "cKey", "bOn", "dUpdateDt")
      SELECT v_role, c."cKey", c."cKey" = ANY (v_on), now()
        FROM public."PermissionCatalogue" c
        LEFT JOIN public."RoleCatalogueGrant" x ON x."nRoleid" = v_role AND x."cKey" = c."cKey"
       WHERE c."nPMid" IS NULL
         AND (c."cKey" = ANY (v_on)) IS DISTINCT FROM COALESCE(x."bOn", false)
      ON CONFLICT ("nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "dUpdateDt" = EXCLUDED."dUpdateDt";

      INSERT INTO public."RoleDetail" AS d ("nRoleid", "cPurpose", "cAppliesTo", "nBasedOnRoleid", "nRev", "nUpdateid", "dUpdateDt")
      VALUES (v_role, v_purpose, v_applies, CASE WHEN v_create THEN v_based END, 1, v_actor, now())
      ON CONFLICT ("nRoleid") DO UPDATE SET "cPurpose" = EXCLUDED."cPurpose", "cAppliesTo" = EXCLUDED."cAppliesTo",
             "nRev" = d."nRev" + 1, "nUpdateid" = EXCLUDED."nUpdateid", "dUpdateDt" = EXCLUDED."dUpdateDt";
    EXCEPTION WHEN SQLSTATE 'ETRS1' THEN
      o_value := SQLERRM;
      IF v_create THEN
        v_role := NULL;
      END IF;
    END;
  END IF;

  IF o_value IS NULL THEN
    o_version := (SELECT COALESCE(max(l."nLogid"), 0) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = v_role)::text
                 || '.' || COALESCE((SELECT d."nRev" FROM public."RoleDetail" d WHERE d."nRoleid" = v_role), 0)::text;
  END IF;
  OPEN ref FOR SELECT CASE WHEN o_value IS NULL THEN 1 ELSE -1 END AS msg, COALESCE(o_value, 'Saved') AS value,
                      v_role AS "nRoleid", o_version AS "cVersion";
  RETURN ref;
END $fn$;

-- The bodies just loaded must be this script's own, and the catalogue exactly its 185 rows (a changed file, or a
-- catalogue changed by hand before a second run, stops here and nothing is kept).
DO $$
DECLARE bad text; n int; h text;
BEGIN
  SELECT string_agg(v.fn || ' has md5 ' || COALESCE(v.live, 'none'), '; ' ORDER BY v.fn)
    INTO bad
    FROM (SELECT t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              ('et_pm_catalogue(json, refcursor)',         '28823957c0e070bfe3c0194aa9b28e94'),
              ('et_global_role_detail(json, refcursor)',   '5e6b1d995a244c97fde0b658ace81d28'),
              ('et_global_role_coverage(json, refcursor)', 'e0488ef9ba68479e8478e2b140406c51'),
              ('et_global_role_save(json, refcursor)',     'd1775de6e43680139dc4b96bfdc07efe')
            ) t(fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Hash check: % after loading (expected this script''s own bodies, see the header); nothing was changed', bad;
  END IF;
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF n <> 185 OR h IS DISTINCT FROM '1d86ca45a08674ae6a984b0a255751c9' THEN
    RAISE EXCEPTION 'Catalogue check: "PermissionCatalogue" holds % rows with hash % (expected this script''s 185 rows, see the header); nothing was changed', n, h;
  END IF;
  -- Every legacy module must be in the catalogue (read only): a module added later is not shown by the role page, so
  -- it must be catalogued before this script runs. Kept last (see the test, G4).
  SELECT string_agg(pm."nPMid"::text, ', ' ORDER BY pm."nPMid") INTO bad
    FROM public."PermissionModule" pm
   WHERE NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."nPMid" = pm."nPMid");
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionModule" has no "PermissionCatalogue" row for % (the role page would not show it; add it to the catalogue first, see the header); nothing was changed', bad;
  END IF;
END $$;

COMMIT;
