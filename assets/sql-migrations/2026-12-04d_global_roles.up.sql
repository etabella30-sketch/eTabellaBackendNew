-- 2026-12-04d_global_roles.up.sql
--
-- Why
-- ---
-- Owner decision D5, 2026-12-04 (overrides "custom roles are per case only"): the admin "Roles & permissions" page is the
-- global home of roles. It lists the five legacy default roles and GLOBAL CUSTOM ROLES. A super admin changes a global
-- role's permissions there: that set is the TEMPLATE, the starting set for new cases. A super admin creates a global
-- role; it is available in every case, existing and new. "Apply to all cases" is a separate, explicit action that pushes
-- one role's template into every existing case, overwriting that role's per-case setting; the screen first shows how many
-- cases and people it changes. Inside a case a Case Admin may change a global role's permissions for that case (exactly
-- like the five defaults) but cannot rename or remove it. Only super admins manage global roles. The five defaults keep
-- their names and are never removed; only their template changes. A global custom role can be removed only when nobody
-- holds it in any case (a status change, never a delete). Case-only custom roles (2026-12-04_case_roles, "CaseRole") stay
-- as built.
--
-- Design
-- ------
--   * A global custom role is an ordinary RoleMaster row (nSrno NULL, ZnRoleid NULL, cRStatus 'A'; 'D' once removed)
--     plus a row in the new table public."GlobalRole" (nRoleid, nBaseRoleid, nCreateid, dCreateDt). nBaseRoleid is always
--     one of the five defaults (the copy source's base): the legacy role the server treats it as for old role checks,
--     exactly like CaseRole.nBaseRoleid. A role is never both global and case-only: each builder creates a new RoleMaster
--     id and writes only its own table; each refuses the other kind's ids.
--   * Template = PermissionDefault rows of the role (bStatus false = denied), the table the five defaults already use.
--     PermissionDefault has no key or constraint (sp-audit / schema dump): the functions below never delete a row of it;
--     a template change updates the role's own rows (bStatus) and inserts one row per module that has none.
--   * A global custom role is treated EXACTLY like a default role everywhere a role is answered for a case
--     (decision: hybrid of seeding and reading through, the rule A already uses for the defaults):
--       - in a SEEDED case its RolePermission rows are its setting there (no row = allowed);
--       - in a never-seeded case it reads its template (PermissionDefault), as the defaults do;
--       - creating a global role inserts its template rows into every seeded case at once (so it exists there with its
--         starting set) and nothing into never-seeded cases (they read the template);
--       - seeding a case (a new case, or the first role-level write in an old one) seeds the five defaults AND every
--         active global role from their current templates, all at once.
--     Why not "seed every case on create" only: a never-seeded case would then hold rows for the new role and none for
--     the defaults, i.e. be half-seeded (A's fix round 1 forbids that). Why not "read through always": a case's own
--     setting and "no row = allowed" could not be told apart from "never set", so a Case Admin could never allow
--     everything, and a template change would silently change every case.
--   * "Seeded" (new helper et_case_seeded): the case is marked in the new table public."CaseRoleSeed" OR holds a
--     RolePermission row of a default role (A's rule, kept for cases seeded before this migration). Every seed now also
--     marks the case. The mark makes "seeded" robust where A's rule is not: a case whose seeded denials happen to be
--     empty, or where a Case Admin later allowed everything for every default role, no longer falls back to the templates.
--   * A template change never changes an existing case: before it updates the template it freezes every never-seeded
--     case (seeds it with the CURRENT templates and marks it; insert-only, no effective change). Seeded cases keep their
--     rows. Only new cases, and "apply to all cases", pick up the new template.
--   * "Apply to all cases" for one role (a default or an active global role): in every seeded case where the role's
--     RolePermission set differs from its template, deletes the rows of modules the template allows and inserts rows for
--     modules it denies (the role's rows end exactly equal to the template); and for every TeamRelation row holding the
--     role in such a case, removes the newly allowed modules from the holder's UserPermission and adds the newly denied
--     ones they lack: the same thing B's et_pm_update_modules does for each module a Case Admin toggles. A holder's
--     per-user denials on other modules stay. Never-seeded cases already read the template; nothing else is touched.
--   * Counts (preview, apply, list) follow 2026-12-04c's rule: distinct PEOPLE with an active TeamRelation row
--     (cStatus 'A') holding the role in a case that exists in CaseMaster, UserMaster.isAdmin not true; enabled = cStatus
--     exactly 'A', anything else (NULL too) = disabled. nPeople / nPeopleDisabled count those whose UserPermission (what
--     et_pm_get_user_permission returns) the apply changes; a person changed in several cases counts once.
--   * Names (create / rename of a global role): trimmed, required, at most 50 characters, and, letter case ignored, not
--     the name of a default role, of another active global role, or of an active case role in ANY case (a global role
--     shows in every case's list next to that case's own roles; two equal names there could not be told apart). Case
--     roles in turn may not take an active global role's name (et_case_rolebuilder below). A removed role's name is free.
--   * Locks: every global change (et_global_rolebuilder, et_global_role_template, et_global_role_apply) holds the
--     transaction advisory lock hashtextextended('et_global_roles', 0) EXCLUSIVELY. Every case seed and every case role
--     change (et_case_seed_default_roles, et_case_rolebuilder) holds it SHARED before its per-case lock. So a global
--     change never runs while a case is being seeded or a case role is being created or renamed (no half-seen template,
--     no name clash slipping through), and two global changes run one after the other. B's role-level writes
--     (et_pm_update_modules, A's et_pm_reset_permission) call et_case_seed_default_roles first, so they wait too. Rename
--     and remove also lock the role row FOR UPDATE; B's assignment paths lock it FOR SHARE (nSrno NULL roles).
--   * Every successful global change is recorded in the new table public."GlobalRoleLog" with the actor (nMasterid).
--
-- What
-- ----
--   New tables (CREATE TABLE IF NOT EXISTS, empty):
--     "GlobalRole"    ("nRoleid" uuid PK, "nBaseRoleid" uuid NOT NULL, "nCreateid" uuid, "dCreateDt" timestamp NOT NULL)
--     "CaseRoleSeed"  ("nCaseid" uuid PK, "dSeedDt" timestamp NOT NULL)
--     "GlobalRoleLog" ("nLogid" bigint identity PK, "nRoleid" uuid, "cAction" text NOT NULL ('N' create, 'E' rename,
--                     'D' remove, 'T' template, 'A' apply), "nMasterid" uuid, "jDetail" jsonb, "dCreateDt" timestamp NOT NULL)
--   New helpers (read only): et_case_seeded(uuid) boolean; et_role_template(uuid) int[] (the template, sorted, each
--     module once); et_global_denied_arg(jsonb) -> (aDenied int[], cError text) (reads a jDenied argument);
--     et_global_role_changes(uuid) -> rows (nCaseid, aDeny int[], aAllow int[]) (the seeded cases where the role differs
--     from its template and how); et_global_role_people(uuid) -> (nPeople, nPeopleDisabled).
--   New functions for the admin page (super admin only: coreapi checks it, and each function checks it again and answers
--   one row { msg -1, value 'Not allowed' } to anyone else, or a missing / malformed nMasterid). Input: one json object.
--     et_global_rolelist(json, refcursor)        in { nMasterid }. Rows, defaults by nSrno then active global roles by
--         cRole: { nRoleid, cRole, bDefault, bCustom, nBaseRoleid (NULL for a default), nSrno (NULL for a global role),
--         jDenied (jsonb array of int, sorted), nCasesDiffer int, nHolders int, nHoldersDisabled int }.
--     et_global_rolebuilder(json, refcursor)     in { nMasterid, permission 'N' | 'E' | 'D', cRole, nRoleid, nCopyRoleid,
--         jDenied }. 'N' creates a copy of nCopyRoleid (a default or an active global role) named cRole, with template
--         jDenied when given (a JSON array of module ids, or a string holding one), else the copy's template. 'E' renames
--         nRoleid, 'D' removes it (cRStatus 'D'), both for an active global custom role only. One row back:
--         { msg, value, nRoleid, nUsers } (nUsers: distinct people holding the role in any case). Values: Created,
--         Renamed, Removed; refusals, checked in this order: Not allowed; Invalid request (permission, a uuid or jDenied
--         malformed); Unknown permission (a jDenied module not in PermissionModule); Default role cannot be changed (E/D
--         of a default); Role not found (E/D of anything but an active global custom role); Name required; Name too
--         long; Name already used; Copy source not found; Role has users (D while any TeamRelation row of any case, an
--         inactive one too, holds it).
--     et_global_role_template(json, refcursor)   in { nMasterid, nRoleid, jDenied }. Sets the template of a default or an
--         active global role. One row: { msg, value, nRoleid, jDenied, nCasesDiffer } (jDenied = the new template,
--         nCasesDiffer = the cases now differing from it). Value Updated; refusals: Not allowed, Invalid request,
--         Unknown permission, Role not found. The same template again writes nothing.
--     et_global_role_apply_preview(json, refcursor) and et_global_role_apply(json, refcursor)   in { nMasterid, nRoleid }
--         (a default or an active global role). One row: { msg, value, nRoleid, nCases, nPeople, nPeopleDisabled }.
--         Values Preview / Applied (the apply returns the counts of what it changed, computed exactly like the preview);
--         refusals (counts NULL): Not allowed, Invalid request, Role not found.
--   Replaced (CREATE OR REPLACE, same names, parameters and return types). From 2026-12-04_case_roles (A):
--     et_role_valid_for_case   an active global role is valid in every case (as a default).
--     et_role_base             CaseRole.nBaseRoleid, else GlobalRole.nBaseRoleid, else the role itself.
--     et_role_denials          "seeded" = et_case_seeded (the mark or A's rule); a global role reads like a default.
--     et_case_seed_default_roles  also seeds every active global role's template, marks the case (also one already
--                              seeded by A's rule), and holds the global key shared before the per-case key.
--     et_case_rolebuilder      a case role may not take an active global role's name; E / D of a global role:
--                              'Default role cannot be changed'; holds the global key shared before the per-case key.
--                              Copying a global role into a case role works as copying a default.
--     et_rolelist              with nCaseid (super admin or member): the defaults, the active global roles (by cRole), the
--                              case's active case roles; rows gain bGlobal; bCustom is true for a case role only (a
--                              global role is false: a Case Admin cannot rename or remove it); nBaseRoleid = CaseRole or
--                              GlobalRole base. Without nCaseid, or for anyone else: the five defaults only (unchanged).
--     et_pm_rolepermission     the same roles and flags (ref1 gains bGlobal).
--     et_pm_reset_permission   role branch: the template a role resets to is its own (a default's, a global role's);
--                              a case role still resets to its base default's. Nothing else changes.
--   From 2026-12-04b_role_team_independent (B):
--     et_admin_insertupdate_case  a new case is seeded by et_case_seed_default_roles (defaults + active global roles,
--                              marked) instead of its own INSERT. Nothing else changes.
--   Checked and left unchanged (they already answer through the functions above, so a global role works there):
--     B: et_admin_case_teamsetup, et_user_team_management (validity: et_role_valid_for_case; denials: et_role_denials;
--        FOR SHARE on nSrno NULL roles covers global roles), et_pm_get_case_permission and et_admin_case_assignedusers
--        (base: et_role_base), et_pm_update_modules (validity, then et_case_seed_default_roles, then the toggle),
--        et_pm_role_modules (validity, then the case's RolePermission rows: for a global role exactly as for a default,
--        also in a never-seeded case; see open questions in the task report). C: et_pm_enforcement_list,
--        et_pm_enforcement_set, et_pm_get_user_permission (read UserPermission / PermissionModule only, no role filter).
--
-- Rows
-- ----
-- This script deletes and changes no existing row: CREATE TABLE IF NOT EXISTS (three new, empty tables) and CREATE OR
-- REPLACE FUNCTION. No DELETE, UPDATE, TRUNCATE, DROP or ALTER of anything that exists. At run time:
--   * et_global_rolebuilder inserts RoleMaster, GlobalRole, PermissionDefault (one row per module) and RolePermission
--     (seeded cases) rows on create; updates only "cRole" (rename) or "cRStatus" (remove) of a global custom role.
--   * et_global_role_template inserts the frozen cases' RolePermission rows and CaseRoleSeed marks, then updates the
--     role's own PermissionDefault rows (bStatus) and inserts a row for a module it has none for.
--   * et_global_role_apply DELETES and INSERTS RolePermission rows of THAT role and UserPermission rows of ITS holders
--     in the cases that differ, by design (owner-approved D5 point 4: "overwrites that role's per-case setting").
--   * et_case_seed_default_roles inserts only (RolePermission of never-seeded cases, CaseRoleSeed marks).
--   * Every global change inserts one GlobalRoleLog row.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: A (2026-12-04_case_roles), B (2026-12-04b_role_team_independent), C (2026-12-04c_permission_enforce,
--     not needed by this script), then this script. Its drift guard below requires A's and B's bodies, so it refuses
--     to run before them. Roll back in reverse: this script's rollback first. A's and B's rollbacks refuse while this
--     script is applied (their drift guards see this script's bodies of et_rolelist, et_pm_rolepermission,
--     et_pm_reset_permission and et_admin_insertupdate_case); they were not edited.
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-04d_global_roles.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-04d_global_roles.down.sql (restores A's and B's bodies, drops the new functions and the three
--     tables: DESTRUCTIVE once global roles exist, see that file).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of each function it replaces as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as A, B and C do), looked up by exact signature, and runs only
-- when every one is either its previous body (the body A or B left: first run) or this script's own body below (a second
-- run changes nothing):
--   function                                           previous (A / B own)              this script's own
--   et_rolelist(json, refcursor)                       66849f46880d2c3c65f795786dcdc3b6  7ce0fef111e71d5a7ef300ea643d5a29
--   et_pm_rolepermission(json, refcursor, refcursor)   d8d26cb886c01ada6e2e20e6953dac20  d5b9a2d683cd2af731f2f56e0486e9ac
--   et_pm_reset_permission(json, refcursor)            1def440d74df0aa277761bcff9c7fe1b  294ab9a0dd6155a363a78871e2d3bffc
--   et_role_valid_for_case(uuid, uuid)                 66498c0eb7652dc1bc8b5481a1ad5dd5  4884c915bfd50f6de4b11036058e0416
--   et_role_base(uuid)                                 7826cf517fffd9b2d97e8ed39c80c361  b67b22c48ddead4c5b698c42e95048bf
--   et_role_denials(uuid, uuid)                        df11e5124ef238aea26e4598057a35e1  05e7521bb7c8346e63084500f0922072
--   et_case_seed_default_roles(uuid)                   e0a21e481692526f348ce3406f1d7293  b3f3d2a6c5a2bb9ffeac28ffb2ff9e33
--   et_case_rolebuilder(json, refcursor)               ba46edfc2714a7d8013a75fb9b9ff02b  6f046e82d49ae8aac4dffedfe21ad3ad
--   et_admin_insertupdate_case(json, refcursor)        dfe3dbb34a59fef49b69fbbc46bade3f  0535eb3ba928c3e6b6b61d8aed690093
-- and every function it creates is either missing (first run) or this script's own body (a second run):
--   et_case_seeded(uuid)                               b6b54c776bae7807244a5e00377a4ff5
--   et_role_template(uuid)                             a3e235caae07cbdee58562448c74d1f0
--   et_global_denied_arg(jsonb)                        b743bf8bbaab066f63fc0f6ab21e35c9
--   et_global_role_changes(uuid)                       211348a15d0c8ab97e1cc6d023c1604a
--   et_global_role_people(uuid)                        43278c6626f8c3ebd0bbe410848b2fcf
--   et_global_rolelist(json, refcursor)                0f00d21877a8e91327589175251ac656
--   et_global_rolebuilder(json, refcursor)             c0a4fd2cc60c1b7c143b3808991a42b3
--   et_global_role_template(json, refcursor)           f028a2ea50b57ff51e757065af97afd8
--   et_global_role_apply_preview(json, refcursor)      f120a598ca8d035a6b298dc9d347cc89
--   et_global_role_apply(json, refcursor)              c8de66feb05a003145fc372077ea18a5
-- Anything else (a hand edit, a later migration's version, a function of that name made by someone else) stops with
-- "Drift", and a missing replaced function stops too. The previous hashes of A's five new functions were computed from
-- A's file text (the text between the $fn$ quotes; every run of space, tab, CR, LF, VT or FF becomes one space; leading /
-- trailing spaces trimmed; md5 of the UTF-8 bytes) and checked against a scratch database; the others are in A's and B's
-- headers. This script's own hashes were computed the same way from this file and checked after loading it.
-- Read-only check before applying (each row must show state = matches):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live, v.prev,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.prev THEN 'matches'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('et_rolelist(json, refcursor)', '66849f46880d2c3c65f795786dcdc3b6'),
--                  ('et_pm_rolepermission(json, refcursor, refcursor)', 'd8d26cb886c01ada6e2e20e6953dac20'),
--                  ('et_pm_reset_permission(json, refcursor)', '1def440d74df0aa277761bcff9c7fe1b'),
--                  ('et_role_valid_for_case(uuid, uuid)', '66498c0eb7652dc1bc8b5481a1ad5dd5'),
--                  ('et_role_base(uuid)', '7826cf517fffd9b2d97e8ed39c80c361'),
--                  ('et_role_denials(uuid, uuid)', 'df11e5124ef238aea26e4598057a35e1'),
--                  ('et_case_seed_default_roles(uuid)', 'e0a21e481692526f348ce3406f1d7293'),
--                  ('et_case_rolebuilder(json, refcursor)', 'ba46edfc2714a7d8013a75fb9b9ff02b'),
--                  ('et_admin_insertupdate_case(json, refcursor)', 'dfe3dbb34a59fef49b69fbbc46bade3f')) v(fn, prev)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-04d_global_roles.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the global roles migration';
  END IF;
  IF to_regclass('public."CaseRole"') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles.up.sql and 2026-12-04b_role_team_independent.up.sql first';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.prev, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1, 'et_rolelist(json, refcursor)',                     '66849f46880d2c3c65f795786dcdc3b6', '7ce0fef111e71d5a7ef300ea643d5a29'),
              (2, 'et_pm_rolepermission(json, refcursor, refcursor)', 'd8d26cb886c01ada6e2e20e6953dac20', 'd5b9a2d683cd2af731f2f56e0486e9ac'),
              (3, 'et_pm_reset_permission(json, refcursor)',          '1def440d74df0aa277761bcff9c7fe1b', '294ab9a0dd6155a363a78871e2d3bffc'),
              (4, 'et_role_valid_for_case(uuid, uuid)',               '66498c0eb7652dc1bc8b5481a1ad5dd5', '4884c915bfd50f6de4b11036058e0416'),
              (5, 'et_role_base(uuid)',                               '7826cf517fffd9b2d97e8ed39c80c361', 'b67b22c48ddead4c5b698c42e95048bf'),
              (6, 'et_role_denials(uuid, uuid)',                      'df11e5124ef238aea26e4598057a35e1', '05e7521bb7c8346e63084500f0922072'),
              (7, 'et_case_seed_default_roles(uuid)',                 'e0a21e481692526f348ce3406f1d7293', 'b3f3d2a6c5a2bb9ffeac28ffb2ff9e33'),
              (8, 'et_case_rolebuilder(json, refcursor)',             'ba46edfc2714a7d8013a75fb9b9ff02b', '6f046e82d49ae8aac4dffedfe21ad3ad'),
              (9, 'et_admin_insertupdate_case(json, refcursor)',      'dfe3dbb34a59fef49b69fbbc46bade3f', '0535eb3ba928c3e6b6b61d8aed690093')
            ) t(n, fn, prev, own)) v
   WHERE v.live IS NULL OR v.live NOT IN (v.prev, v.own);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body migration A or B left, or this script''s own, see the header); nothing was changed', bad;
  END IF;
  SELECT string_agg(v.fn || ' has md5 ' || v.live, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (10, 'et_case_seeded(uuid)',                          'b6b54c776bae7807244a5e00377a4ff5'),
              (11, 'et_role_template(uuid)',                        'a3e235caae07cbdee58562448c74d1f0'),
              (12, 'et_global_denied_arg(jsonb)',                   'b743bf8bbaab066f63fc0f6ab21e35c9'),
              (13, 'et_global_role_changes(uuid)',                  '211348a15d0c8ab97e1cc6d023c1604a'),
              (14, 'et_global_role_people(uuid)',                   '43278c6626f8c3ebd0bbe410848b2fcf'),
              (15, 'et_global_rolelist(json, refcursor)',           '0f00d21877a8e91327589175251ac656'),
              (16, 'et_global_rolebuilder(json, refcursor)',        'c0a4fd2cc60c1b7c143b3808991a42b3'),
              (17, 'et_global_role_template(json, refcursor)',      'f028a2ea50b57ff51e757065af97afd8'),
              (18, 'et_global_role_apply_preview(json, refcursor)', 'f120a598ca8d035a6b298dc9d347cc89'),
              (19, 'et_global_role_apply(json, refcursor)',         'c8de66feb05a003145fc372077ea18a5')
            ) t(n, fn, own)) v
   WHERE v.live IS NOT NULL AND v.live <> v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (a function this script creates already exists with another body, see the header); nothing was changed', bad;
  END IF;
END $$;

-- A global custom role: its RoleMaster row plus this row (base = one of the five defaults).
CREATE TABLE IF NOT EXISTS public."GlobalRole" (
  "nRoleid" uuid PRIMARY KEY, "nBaseRoleid" uuid NOT NULL,
  "nCreateid" uuid, "dCreateDt" timestamp NOT NULL DEFAULT now());
-- A case whose role settings live in RolePermission (seeded); see et_case_seeded.
CREATE TABLE IF NOT EXISTS public."CaseRoleSeed" (
  "nCaseid" uuid PRIMARY KEY, "dSeedDt" timestamp NOT NULL DEFAULT now());
-- One row per successful global role change, with the super admin who made it.
CREATE TABLE IF NOT EXISTS public."GlobalRoleLog" (
  "nLogid" bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, "nRoleid" uuid, "cAction" text NOT NULL,
  "nMasterid" uuid, "jDetail" jsonb, "dCreateDt" timestamp NOT NULL DEFAULT now());

-- true: the case is seeded (marked, or holds a RolePermission row of a default role: A's rule). NULL case: false.
CREATE OR REPLACE FUNCTION public.et_case_seeded(p_case uuid)
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT EXISTS (SELECT 1 FROM public."CaseRoleSeed" k WHERE k."nCaseid" = p_case)
      OR EXISTS (SELECT 1 FROM public."RolePermission" s JOIN public."RoleMaster" m ON m."nRoleid" = s."nRoleid"
                  WHERE s."nCaseid" = p_case AND m."nSrno" IS NOT NULL);
$fn$;

-- The template of a role: its PermissionDefault denials (bStatus false), sorted, each module once ('{}' when none).
CREATE OR REPLACE FUNCTION public.et_role_template(p_role uuid)
RETURNS int[] LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE(array_agg(DISTINCT pd."nPMid" ORDER BY pd."nPMid"), '{}'::int[])
    FROM public."PermissionDefault" pd
   WHERE pd."nRoleid" = p_role AND pd."bStatus" = false AND pd."nPMid" IS NOT NULL;
$fn$;

-- Reads a jDenied argument: a JSON array of whole numbers, or a JSON string holding one. aDenied = the modules, sorted,
-- each once; cError = 'Invalid request' (anything else, JSON null included) or 'Unknown permission' (a module that is not
-- in PermissionModule), else NULL.
CREATE OR REPLACE FUNCTION public.et_global_denied_arg(p_value jsonb, OUT "aDenied" int[], OUT "cError" text)
LANGUAGE plpgsql STABLE AS $fn$
DECLARE v jsonb := p_value;
BEGIN
  IF v IS NOT NULL AND jsonb_typeof(v) = 'string' THEN
    BEGIN
      v := (v #>> '{}')::jsonb;
    EXCEPTION WHEN invalid_text_representation THEN
      v := NULL;
    END;
  END IF;
  IF v IS NULL OR jsonb_typeof(v) <> 'array'
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v) e
                 WHERE jsonb_typeof(e) <> 'number' OR (e #>> '{}')::numeric <> trunc((e #>> '{}')::numeric)
                    OR abs((e #>> '{}')::numeric) > 2147483647) THEN
    "cError" := 'Invalid request';
    RETURN;
  END IF;
  SELECT COALESCE(array_agg(DISTINCT (e #>> '{}')::numeric::int ORDER BY (e #>> '{}')::numeric::int), '{}'::int[]) INTO "aDenied"
    FROM jsonb_array_elements(v) e;
  IF EXISTS (SELECT 1 FROM unnest("aDenied") m WHERE NOT EXISTS (SELECT 1 FROM public."PermissionModule" pm WHERE pm."nPMid" = m)) THEN
    "aDenied" := NULL;
    "cError" := 'Unknown permission';
  END IF;
END $fn$;

-- The seeded cases (in CaseMaster) where the role's RolePermission set differs from its template: aDeny = modules the
-- template denies and the case does not, aAllow = modules the case denies and the template does not (both sorted).
-- Never-seeded cases read the template, so they never differ.
CREATE OR REPLACE FUNCTION public.et_global_role_changes(p_role uuid)
RETURNS TABLE("nCaseid" uuid, "aDeny" int[], "aAllow" int[]) LANGUAGE sql STABLE AS $fn$
  SELECT x.id,
         ARRAY(SELECT d FROM unnest(x.tpl) d EXCEPT SELECT d FROM unnest(x.cur) d ORDER BY 1),
         ARRAY(SELECT d FROM unnest(x.cur) d EXCEPT SELECT d FROM unnest(x.tpl) d ORDER BY 1)
    FROM (SELECT c."nCaseid" AS id, public.et_role_template(p_role) AS tpl,
                 COALESCE((SELECT array_agg(DISTINCT rp."nPMid" ORDER BY rp."nPMid") FROM public."RolePermission" rp
                            WHERE rp."nCaseid" = c."nCaseid" AND rp."nRoleid" = p_role AND rp."nPMid" IS NOT NULL), '{}'::int[]) AS cur
            FROM public."CaseMaster" c
           WHERE public.et_case_seeded(c."nCaseid")) x
   WHERE x.cur IS DISTINCT FROM x.tpl;
$fn$;

-- The people "apply to all cases" changes (see the header for who counts): distinct enabled / disabled users with an
-- active membership holding the role in a case that differs, not a super admin, whose UserPermission lacks a newly
-- denied module or holds a newly allowed one.
CREATE OR REPLACE FUNCTION public.et_global_role_people(p_role uuid)
RETURNS TABLE("nPeople" int, "nPeopleDisabled" int) LANGUAGE sql STABLE AS $fn$
  SELECT (count(DISTINCT p.uid) FILTER (WHERE p.enabled))::int,
         (count(DISTINCT p.uid) FILTER (WHERE NOT p.enabled))::int
    FROM (SELECT tr."nUserid" AS uid, (u."cStatus" = 'A') IS TRUE AS enabled
            FROM public.et_global_role_changes(p_role) ch
            JOIN public."TeamRelation" tr ON tr."nCaseid" = ch."nCaseid" AND tr."nRoleid" = p_role AND tr."cStatus" = 'A'
            JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid"
           WHERE u."isAdmin" IS NOT TRUE
             AND (EXISTS (SELECT 1 FROM unnest(ch."aDeny") m
                           WHERE NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                              WHERE up."nCaseid" = ch."nCaseid" AND up."nUserid" = tr."nUserid" AND up."nPMid" = m))
                  OR EXISTS (SELECT 1 FROM public."UserPermission" up
                              WHERE up."nCaseid" = ch."nCaseid" AND up."nUserid" = tr."nUserid" AND up."nPMid" = ANY (ch."aAllow")))) p;
$fn$;

-- Replaced (A's body): true when the role is active AND (a default role, a global custom role, or a case role of p_case).
CREATE OR REPLACE FUNCTION public.et_role_valid_for_case(p_role uuid, p_case uuid)
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT EXISTS (
    SELECT 1 FROM public."RoleMaster" r
     WHERE r."nRoleid" = p_role AND r."cRStatus" = 'A'
       AND (r."nSrno" IS NOT NULL
            OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")
            OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid" AND cr."nCaseid" = p_case)));
$fn$;

-- Replaced (A's body): the default role whose old role checks apply: CaseRole base, else GlobalRole base, else the role.
CREATE OR REPLACE FUNCTION public.et_role_base(p_role uuid)
RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT cr."nBaseRoleid" FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role),
                  (SELECT g."nBaseRoleid" FROM public."GlobalRole" g WHERE g."nRoleid" = p_role),
                  p_role);
$fn$;

-- Replaced (A's body): denied module ids a holder of p_role gets in p_case. A case role: its RolePermission rows in the
-- case (no row = allowed). Any other role (a default, a global role): its rows when the case is seeded
-- (et_case_seeded), else its template. Each id once.
CREATE OR REPLACE FUNCTION public.et_role_denials(p_case uuid, p_role uuid)
RETURNS TABLE("nPMid" int) LANGUAGE sql STABLE AS $fn$
  SELECT rp."nPMid"
    FROM public."RolePermission" rp
   WHERE rp."nCaseid" = p_case AND rp."nRoleid" = p_role AND rp."nPMid" IS NOT NULL
     AND (EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role) OR public.et_case_seeded(p_case))
  UNION
  SELECT pd."nPMid"
    FROM public."PermissionDefault" pd
   WHERE pd."nRoleid" = p_role AND pd."bStatus" = false AND pd."nPMid" IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = p_role)
     AND NOT public.et_case_seeded(p_case);
$fn$;

-- Replaced (A's body): seeds a never-seeded case with the templates of the five defaults AND every active global role,
-- all at once, then marks it (a case already seeded by A's rule is marked too). Insert-only. NULL or unknown case:
-- nothing. Holds the global key shared (no global change runs meanwhile), then the per-case key of et_case_rolebuilder.
CREATE OR REPLACE FUNCTION public.et_case_seed_default_roles(p_case uuid)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = p_case) THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
  PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || p_case::text, 0));
  IF NOT public.et_case_seeded(p_case) THEN
    -- The rows case creation seeds: same columns, values and cType.
    INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
    SELECT pd."nPMid", 'R', p_case, r."nRoleid", now()
      FROM public."RoleMaster" r
      JOIN public."PermissionDefault" pd ON pd."nRoleid" = r."nRoleid"
     WHERE pd."bStatus" = false
       AND (r."nSrno" IS NOT NULL
            OR (r."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")));
  END IF;
  INSERT INTO public."CaseRoleSeed" ("nCaseid") VALUES (p_case) ON CONFLICT ("nCaseid") DO NOTHING;
END $fn$;

-- Replaced (A's body): create ('N'), rename ('E') or remove ('D') a case role of a case. Changes against A: the global
-- key is held shared before the per-case key; a global role counts as a default role (E / D refused, its name taken).
CREATE OR REPLACE FUNCTION public.et_case_rolebuilder(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_role uuid; v_copy uuid;
  v_perm text := parameter->>'permission';
  v_name text := regexp_replace(COALESCE(parameter->>'cRole', ''), '^\s+|\s+$', '', 'g');
  o_msg int := -1; o_value text; o_role uuid; o_users int;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    v_copy := NULLIF(parameter->>'nCopyRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_case := NULL;
  END;

  IF v_perm IS NULL OR v_perm NOT IN ('N', 'E', 'D') OR v_case IS NULL
     OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case) THEN
    o_value := 'Invalid request';
  ELSE
    -- No global role change (et_global_*) runs while this one does: the global names and templates stay put.
    PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
    -- One role change at a time per case: two creates or renames cannot both pass the name check.
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));

    IF v_perm = 'N' THEN
      v_role := NULL;
    ELSE
      o_role := v_role;
      IF EXISTS (SELECT 1 FROM public."RoleMaster" r WHERE r."nRoleid" = v_role
                    AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
        o_value := 'Default role cannot be changed';
      ELSIF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r JOIN public."CaseRole" cr ON cr."nRoleid" = r."nRoleid"
                         WHERE r."nRoleid" = v_role AND cr."nCaseid" = v_case AND r."cRStatus" = 'A') THEN
        o_value := 'Role not found';
      ELSE
        -- Hold the role row: an assignment that locks it (FOR SHARE) waits for this remove or rename to finish.
        PERFORM 1 FROM public."RoleMaster" r WHERE r."nRoleid" = v_role FOR UPDATE;
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm IN ('N', 'E') THEN
      IF v_name = '' THEN
        o_value := 'Name required';
      ELSIF length(v_name) > 50 THEN
        o_value := 'Name too long';
      ELSIF EXISTS (SELECT 1 FROM public."RoleMaster" r
                     WHERE lower(regexp_replace(r."cRole", '^\s+|\s+$', '', 'g')) = lower(v_name)
                       AND r."nRoleid" IS DISTINCT FROM v_role
                       AND (r."nSrno" IS NOT NULL
                            OR (r."cRStatus" = 'A'
                                AND (EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")
                                     OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid" AND cr."nCaseid" = v_case))))) THEN
        o_value := 'Name already used';
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm = 'N' AND NOT public.et_role_valid_for_case(v_copy, v_case) THEN
      o_value := 'Copy source not found';
    END IF;

    IF o_value IS NULL AND v_perm = 'D' THEN
      SELECT count(*)::int INTO o_users FROM public."TeamRelation" t WHERE t."nCaseid" = v_case AND t."nRoleid" = v_role;
      IF o_users > 0 THEN
        o_value := 'Role has users';
      END IF;
    END IF;

    IF o_value IS NULL THEN
      o_msg := 1;
      IF v_perm = 'N' THEN
        o_role := gen_random_uuid();
        INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES (o_role, v_name, 'A', NULL);
        INSERT INTO public."CaseRole" ("nRoleid", "nCaseid", "nBaseRoleid", "nCreateid")
          VALUES (o_role, v_case, public.et_role_base(v_copy), v_actor);
        INSERT INTO public."RolePermission" ("nCaseid", "nPMid", "nRoleid", "cType", "dModifydt")
          SELECT v_case, d."nPMid", o_role, 'R', now() FROM public.et_role_denials(v_case, v_copy) d;
        o_value := 'Created';
        o_users := 0;
      ELSIF v_perm = 'E' THEN
        UPDATE public."RoleMaster" SET "cRole" = v_name WHERE "nRoleid" = v_role;
        SELECT count(*)::int INTO o_users FROM public."TeamRelation" t WHERE t."nCaseid" = v_case AND t."nRoleid" = v_role;
        o_value := 'Renamed';
      ELSE
        UPDATE public."RoleMaster" SET "cRStatus" = 'D' WHERE "nRoleid" = v_role;
        o_value := 'Removed';
      END IF;
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, o_role AS "nRoleid", o_users AS "nUsers";
  RETURN ref;
END $fn$;

-- Replaced (A's body): with nCaseid, also the active global roles; rows gain bGlobal; bCustom = a case role.
CREATE OR REPLACE FUNCTION public.et_rolelist(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;isAdmin boolean; nCaseid uuid; bCaseRoles boolean := false;
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
-- An nCaseid that is not a uuid ("undefined", "" or an old integer id from a legacy caller) counts as absent: the
-- previous body ignored nCaseid, so such a call must keep returning the defaults instead of failing.
begin
	nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
exception when invalid_text_representation then
	nCaseid := NULL;
end;
select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
/*
 select * from et_rolelist('{"nMasterid":29}','r1');FETCH All in "r1";
 select * from et_rolelist('{"nMasterid":"<uuid>","nCaseid":"<uuid>"}','r1');FETCH All in "r1";
*/

-- 2026-12-04 case roles: without nCaseid the five default roles only (nSrno set). With nCaseid, for a super admin or a
-- member of the case, also the active global roles (2026-12-04d) and the case's active custom roles; anyone else gets
-- the defaults only.
if nCaseid IS NOT NULL then
	bCaseRoles := coalesce(isAdmin, false)
		or exists (select 1 from "TeamRelation" tr where tr."nUserid" = nMasterid and tr."nCaseid" = nCaseid);
end if;

-- bCustom: a custom role of this case (a Case Admin may rename or remove it). bGlobal: a global custom role (behaves as
-- a default role in the case). nBaseRoleid: the default role either is based on; NULL for a default role.
OPEN ref1 FOR
select r."nRoleid",r."cRole",r."cRStatus",
	(cr."nRoleid" IS NOT NULL) as "bCustom",
	(g."nRoleid" IS NOT NULL) as "bGlobal",
	coalesce(cr."nBaseRoleid", g."nBaseRoleid") as "nBaseRoleid"
From "RoleMaster" r
left join "CaseRole" cr on cr."nRoleid" = r."nRoleid" and cr."nCaseid" = nCaseid and bCaseRoles
left join "GlobalRole" g on g."nRoleid" = r."nRoleid" and bCaseRoles
where r."nSrno" IS NOT NULL or ((cr."nRoleid" IS NOT NULL or g."nRoleid" IS NOT NULL) and r."cRStatus" = 'A')
order by r."nSrno" nulls last, (g."nRoleid" IS NULL), r."cRole"
;
RETURN NEXT ref1;

END;
$function$;

-- Replaced (A's body): also the active global roles; ref1 gains bGlobal; bCustom = a case role of this case.
CREATE OR REPLACE FUNCTION public.et_pm_rolepermission(parameter json, ref1 refcursor, ref2 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; isAdmin boolean = false;
nRoleid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
/*
 select * from et_pm_rolepermission('{""nMasterid"":2,""pageNumber"":1,""nCaseid"":22}','r1','r2');FETCH All in ""r1"";FETCH All in ""r2""

select * from ""UserMaster"" where ""cFname"" like 'Solanki%'

select * from ""RolePermission""

*/
-- select * from ""TeamRelation""
-- select * from ""UserMaster"" where ""cEmail"" = 'patel@gmail.com'
 select "isAdmin" into isAdmin from "UserMaster" where "nUserid" = nMasterid;
 if(isAdmin = false) then
	-- 2026-12-04 case roles: the caller's role in THIS case (a user holds one role per case)
	select "nRoleid" into nRoleid from "TeamRelation" where "nUserid" = nMasterid and "nCaseid" = nCaseid;
 end if;

OPEN ref1 FOR

select nRoleid, r."nRoleid",r."cRole", case when count(tr."nUserid") > 0 then 'A' else 'I' end "cStatus",max(tr."dModifyDt") as "dLastmodified",
	(cr."nRoleid" IS NOT NULL) as "bCustom",
	(g."nRoleid" IS NOT NULL) as "bGlobal",
	coalesce(cr."nBaseRoleid", g."nBaseRoleid") as "nBaseRoleid",
	(select count(*)::int from "TeamRelation" h where h."nCaseid" = nCaseid and h."nRoleid" = r."nRoleid") as "nUsers"
From "RoleMaster" r
left join "CaseRole" cr on cr."nRoleid" = r."nRoleid" and cr."nCaseid" = nCaseid
left join "GlobalRole" g on g."nRoleid" = r."nRoleid"
left join "RolePermission" rp on rp."nCaseid" = nCaseid and rp."nRoleid" = r."nRoleid"
left join "TeamRelation" tr on tr."nCaseid" = nCaseid and tr."nRoleid" = r."nRoleid" and tr."cStatus" = 'A'
left join "UserMaster" um on um."nUserid" = tr."nUserid" and um."cStatus" = 'A'
 where case when isAdmin = false and nRoleid IS NOT NULL then nRoleid != r."nRoleid" else true end
   and (r."nSrno" IS NOT NULL or ((cr."nRoleid" IS NOT NULL or g."nRoleid" IS NOT NULL) and r."cRStatus" = 'A'))
group by r."nRoleid",r."cRole",r."cRStatus",r."nSrno",cr."nRoleid",cr."nBaseRoleid",g."nRoleid",g."nBaseRoleid"
order by r."nSrno" nulls last, (g."nRoleid" IS NULL), r."cRole"
;

RETURN NEXT ref1;

	 -- select * from ""UserMaster""

OPEN ref2 FOR
select tr."nRoleid",um."nUserid",um."cFname",um."cLname",um."cProfile",tr."cStatus"
from "TeamRelation" tr
join "UserMaster" um on um."nUserid" = tr."nUserid"
where tr."nCaseid" = nCaseid;

RETURN NEXT ref2;


END;
$function$;

-- Replaced (A's body): role branch: the template a role resets to is its own (a default's or a global role's); a case
-- role resets to its base default's, as before. Everything else as A left it.
CREATE OR REPLACE FUNCTION public.et_pm_reset_permission(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid; nBaseRoleid uuid;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;

/*
select * from public.et_pm_reset_permission ('{"nCaseid":"e34e9201-d2bd-47b6-bdef-bde17892ad76","nRoleid":"8632ee5c-e854-411c-b83d-c21656ad39ac","nUserid":null,"nMasterid":"ba561c55-81f5-4180-8934-2ce6dcaa096c"}','r1');fetch all in "r1";
*/
if(nRoleid IS NOT NULL) then

	-- 2026-12-04 case roles: a role that is not valid in this case (a custom role of another case, a removed or an
	-- unknown role) is refused and nothing is written; otherwise its rows would land in the wrong case.
	if not public.et_role_valid_for_case(nRoleid, nCaseid) then
		OPEN ref1 FOR
		select -1 as msg,'Role not found' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;

	-- 2026-12-04 case roles (fix round 1): a never-seeded case is first seeded for all default (and, 2026-12-04d,
	-- global) roles, so this reset cannot leave it "seeded" for one role only.
	perform public.et_case_seed_default_roles(nCaseid);

	-- The template the role resets to: a case role has no PermissionDefault rows and resets to its base default's
	-- (2026-12-04 case roles); a default role or a global custom role (2026-12-04d) resets to its own template.
	nBaseRoleid := coalesce((select cr."nBaseRoleid" from "CaseRole" cr where cr."nRoleid" = nRoleid), nRoleid);

	delete from "RolePermission" r where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" not in (select "nPMid" from "PermissionDefault" pd where "bStatus" = false and pd."nRoleid" = nBaseRoleid) ;

	delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" not in (select "nPMid" from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid) and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid) ;

			insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
			select nCaseid,"nPMid",nRoleid,now() from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid and
			"nPMid" not in (select "nPMid" from "RolePermission" r where r."nCaseid" = nCaseid and r."nRoleid" = nRoleid) ;



		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,pd."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		join "PermissionDefault" pd on pd."nRoleid" = nBaseRoleid
		where  pd."bStatus" = false and  tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid;
else

	delete from "UserPermission" where "nCaseid" = nCaseid and "nUserid" = nUserid ;

	-- 2026-12-04 case roles: the user's denials are their role's denials IN THIS CASE (et_role_denials).
	insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,d."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		cross join lateral public.et_role_denials(nCaseid, tr."nRoleid") d
		where  tr."nUserid" = nUserid and  tr."nCaseid" = nCaseid ;
end if;

OPEN ref1 FOR

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;

END;
$function$;

-- Replaced (B's body): a new case is seeded by et_case_seed_default_roles (the five defaults and every active global
-- role, marked). Nothing else changes.
CREATE OR REPLACE FUNCTION public.et_admin_insertupdate_case(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nUserid       uuid;
    nCaseid       uuid;
    cCasename     text;
    cDesc         text;
    permission    text;
    cCaseno       text;
    cClaimant     text;
    cRespondent   text;
    cTClaimant    text;
    cTRespondent  text;
    cIndexheader  text;
    nICid         uuid;
    -- Hearing schedule (2026-09-14): venue wall-clock start, IANA zone, length in days.
    dHearingDt        timestamp;
    cHearingTimezone  text;
    nHearingDays      integer;
BEGIN
    nUserid      := NULLIF(parameter ->> 'nMasterid','')::uuid;
    nCaseid      := NULLIF(parameter ->> 'nCaseid','')::uuid;
    cCasename    :=  parameter ->> 'cCasename';
    cDesc        :=  parameter ->> 'cDesc';
    permission   :=  parameter ->> 'permission';
    cCaseno      :=  parameter ->> 'cCaseno';
    cClaimant    :=  parameter ->> 'cClaimant';
    cRespondent  :=  parameter ->> 'cRespondent';
    cTClaimant   :=  parameter ->> 'cTClaimant';
    cTRespondent :=  parameter ->> 'cTRespondent';
    cIndexheader :=  parameter ->> 'cIndexheader';
    dHearingDt       := NULLIF(parameter ->> 'dHearingDt','')::timestamp;
    cHearingTimezone := NULLIF(parameter ->> 'cHearingTimezone','');
    nHearingDays     := NULLIF(parameter ->> 'nHearingDays','')::integer;

    IF permission = 'N' THEN
        IF NOT EXISTS (
            SELECT *
              FROM "UserMaster"
             WHERE "nUserid" = nUserid
               AND "isAdmin" = true
        ) THEN
            OPEN ref FOR
                SELECT -1 as msg, 'Admin rights required' as value;
        ELSE
            IF NOT EXISTS (
                SELECT 1
                  FROM "CaseMaster"
                 WHERE upper("cCasename") = upper(cCasename)
                    OR upper("cCaseno")   = upper(cCaseno)
            ) THEN
                INSERT INTO "CaseMaster"(
                    "cCasename","dCreateDt","nCreateId","cDesc","cCaseno",
                    "cClaimant","cRespondent","cTClaimant","cTRespondent","cIndexheader",
                    "cTranscriptMode",
                    "dHearingDt","cHearingTimezone","nHearingDays"
                )
                VALUES(
                    cCasename, now(), nUserid, cDesc, cCaseno,
                    cClaimant, cRespondent, cTClaimant, cTRespondent, cIndexheader,
                    'HTML',
                    dHearingDt, cHearingTimezone, nHearingDays
                )
                RETURNING "nCaseid" INTO nCaseid;

                INSERT INTO "TeamMaster"(
                    "cTeamname","dCreateDt","nCreateId","nCaseid","cFlag","cClr"
                )
                SELECT
                    "cCodename", now(), nUserid, nCaseid,
                    COALESCE(("jOther"->>'flag')::text, ''),
                    ("jOther"->>'cClr')::text
                  FROM "Codemaster"
                 WHERE "nCategoryid" = 11
              ORDER BY "nSerialno";

                INSERT INTO "SectionMaster"(
                    "cFolder","cIcon","nCaseid","nUserid","cFoldertype","cMsg"
                )
                SELECT
                    "cCodename", "jOther"->>'icon', nCaseid, NULL,
                    "jOther"->>'cFlag', ("jOther"->>'cMsg')::text
                  FROM "Codemaster"
                 WHERE "nCategoryid" = 13
                   AND ("jOther"->>'cFlag')::text IN ('MB','TS')
              ORDER BY "nSerialno";

                INSERT INTO "IssueCategory"(
                    "nCaseid","cCategory","nUserid","dCreateDt","cICtype"
                )
                VALUES(
                    nCaseid, 'Unassigned',
                    null,
                    now(), 'U'
                )
                RETURNING "nICid" INTO nICid;

                INSERT INTO "RIssueMaster"(
                    "cIName","cColor","nICid","nUserid","dCreatedt","nCaseid"
                )
                VALUES(
                    'Unassigned', 'FFA94D',
                    nICid,
                    null,
                    now(), nCaseid
                );

                -- 2026-12-04d global roles: the templates of the five default roles and of every active global role,
                -- and the case marked seeded (et_case_seed_default_roles). A case-only custom role, or any other
                -- RoleMaster row that has PermissionDefault rows, is never seeded into a new case.
                perform public.et_case_seed_default_roles(nCaseid);

                OPEN ref FOR
                    SELECT 1 as msg, 'Case Created' as value, "nCaseid"
                      FROM "CaseMaster"
                     WHERE "nCaseid" = nCaseid;

                INSERT INTO public."LogCaseMaster"(
                    "nLCatid","nCaseid","cCasename","cCaseno","nMasterid"
                )
                SELECT
                    7, "nCaseid", "cCasename", "cCaseno", nUserid
                  FROM "CaseMaster"
                 WHERE "nCaseid" = nCaseid;
            ELSE
                OPEN ref FOR
                    SELECT -1 as msg, 'Case already exists' as value;
            END IF;
        END IF;
    END IF;

    IF permission = 'E' THEN
        IF EXISTS (
            SELECT 1
              FROM "TeamRelation" t
             WHERE t."nCaseid" = nCaseid
               AND t."nUserid" = nUserid
               AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
            UNION
            SELECT 1
              FROM "UserMaster"
             WHERE "nUserid" = nUserid
               AND "isAdmin" = true
        ) THEN
            IF NOT EXISTS (
                SELECT 1
                  FROM "CaseMaster"
                 WHERE (
                       upper("cCasename") = upper(cCasename)
                    OR upper("cCaseno")   = upper(cCaseno)
                   )
                   AND "nCaseid" <> nCaseid
            ) THEN
                UPDATE "CaseMaster"
                   SET "cCasename"  = cCasename,
                       "cCaseno"    = cCaseno,
                       "cDesc"      = cDesc,
                       "cClaimant"  = cClaimant,
                       "cRespondent"= cRespondent,
                       "cTClaimant" = cTClaimant,
                       "cTRespondent"= cTRespondent,
                       "cIndexheader"= cIndexheader,
                       -- Key-presence guarded: a client that does not send the hearing keys
                       -- (the legacy admin app) leaves the stored schedule untouched; the
                       -- new admin always sends them, with '' / null to clear.
                       "dHearingDt"       = CASE WHEN (parameter::jsonb) ? 'dHearingDt'       THEN dHearingDt       ELSE "dHearingDt"       END,
                       "cHearingTimezone" = CASE WHEN (parameter::jsonb) ? 'cHearingTimezone' THEN cHearingTimezone ELSE "cHearingTimezone" END,
                       "nHearingDays"     = CASE WHEN (parameter::jsonb) ? 'nHearingDays'     THEN nHearingDays     ELSE "nHearingDays"     END,
                       "dUpdateDt"  = now(),
                       "nUpdateId"  = nUserid
                 WHERE "nCaseid"   = nCaseid;

                OPEN ref FOR
                    SELECT 1 as msg, 'Case updated' as value, "nCaseid"
                      FROM "CaseMaster"
                     WHERE "nCaseid" = nCaseid;
            ELSE
                OPEN ref FOR
                    SELECT -1 as msg, 'Case already exists' as value;
            END IF;

            INSERT INTO public."LogCaseMaster"(
                "nLCatid","nCaseid","cCasename","cCaseno","nMasterid"
            )
            SELECT
                8, "nCaseid", "cCasename", "cCaseno", nUserid
              FROM "CaseMaster"
             WHERE "nCaseid" = nCaseid;
        ELSE
            OPEN ref FOR
                SELECT -1 as msg, 'Admin rights required' as value;
        END IF;
    END IF;

    RETURN ref;
END;
$function$;

-- New: the global list (super admin). See the header for the row.
CREATE OR REPLACE FUNCTION public.et_global_rolelist(parameter json, ref refcursor)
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
    SELECT r."nRoleid", r."cRole", (r."nSrno" IS NOT NULL) AS "bDefault", (g."nRoleid" IS NOT NULL) AS "bCustom",
           g."nBaseRoleid", r."nSrno",
           to_jsonb(public.et_role_template(r."nRoleid")) AS "jDenied",
           (SELECT count(*) FROM public.et_global_role_changes(r."nRoleid"))::int AS "nCasesDiffer",
           COALESCE(h.n, 0)::int AS "nHolders", COALESCE(h.n_disabled, 0)::int AS "nHoldersDisabled"
      FROM public."RoleMaster" r
      LEFT JOIN public."GlobalRole" g ON g."nRoleid" = r."nRoleid"
      LEFT JOIN LATERAL (
        SELECT count(DISTINCT tr."nUserid") FILTER (WHERE u."cStatus" = 'A') AS n,
               count(DISTINCT tr."nUserid") FILTER (WHERE u."cStatus" IS DISTINCT FROM 'A') AS n_disabled
          FROM public."TeamRelation" tr
          JOIN public."CaseMaster" c ON c."nCaseid" = tr."nCaseid"
          JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid"
         WHERE tr."nRoleid" = r."nRoleid" AND tr."cStatus" = 'A' AND u."isAdmin" IS NOT TRUE) h ON true
     WHERE r."nSrno" IS NOT NULL OR (g."nRoleid" IS NOT NULL AND r."cRStatus" = 'A')
     ORDER BY r."nSrno" NULLS LAST, r."cRole", r."nRoleid";
  RETURN ref;
END $fn$;

-- New: create ('N'), rename ('E') or remove ('D') a global custom role (super admin). See the header.
CREATE OR REPLACE FUNCTION public.et_global_rolebuilder(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_copy uuid; v_ok boolean := true; v_base uuid; v_tpl int[]; v_err text; v_old text;
  v_perm text := parameter->>'permission';
  v_name text := regexp_replace(COALESCE(parameter->>'cRole', ''), '^\s+|\s+$', '', 'g');
  v_den jsonb := (parameter::jsonb)->'jDenied';
  o_msg int := -1; o_value text; o_role uuid; o_users int;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    v_copy := NULLIF(parameter->>'nCopyRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;

  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_perm IS NULL OR v_perm NOT IN ('N', 'E', 'D') THEN
    o_value := 'Invalid request';
  ELSIF v_perm = 'N' AND v_den IS NOT NULL AND jsonb_typeof(v_den) <> 'null' THEN
    SELECT a."aDenied", a."cError" INTO v_tpl, v_err FROM public.et_global_denied_arg(v_den) a;
    o_value := v_err;
  END IF;

  IF o_value IS NULL THEN
    -- One global change at a time, and no case seed or case role change meanwhile (they hold this key shared).
    PERFORM pg_advisory_xact_lock(hashtextextended('et_global_roles', 0));

    IF v_perm = 'N' THEN
      v_role := NULL;
    ELSE
      o_role := v_role;
      IF EXISTS (SELECT 1 FROM public."RoleMaster" r WHERE r."nRoleid" = v_role AND r."nSrno" IS NOT NULL) THEN
        o_value := 'Default role cannot be changed';
      ELSIF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r JOIN public."GlobalRole" g ON g."nRoleid" = r."nRoleid"
                         WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A') THEN
        o_value := 'Role not found';
      ELSE
        -- Hold the role row: an assignment that locks it (FOR SHARE) waits for this remove or rename to finish.
        SELECT r."cRole" INTO v_old FROM public."RoleMaster" r WHERE r."nRoleid" = v_role FOR UPDATE;
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm IN ('N', 'E') THEN
      IF v_name = '' THEN
        o_value := 'Name required';
      ELSIF length(v_name) > 50 THEN
        o_value := 'Name too long';
      ELSIF EXISTS (SELECT 1 FROM public."RoleMaster" r
                     WHERE lower(regexp_replace(r."cRole", '^\s+|\s+$', '', 'g')) = lower(v_name)
                       AND r."nRoleid" IS DISTINCT FROM v_role
                       AND (r."nSrno" IS NOT NULL
                            OR (r."cRStatus" = 'A'
                                AND (EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")
                                     OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid"))))) THEN
        o_value := 'Name already used';
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm = 'N'
       AND NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                        WHERE r."nRoleid" = v_copy AND r."cRStatus" = 'A'
                          AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
      o_value := 'Copy source not found';
    END IF;

    IF o_value IS NULL AND v_perm IN ('E', 'D') THEN
      SELECT count(DISTINCT t."nUserid")::int INTO o_users FROM public."TeamRelation" t WHERE t."nRoleid" = v_role;
      IF v_perm = 'D' AND EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nRoleid" = v_role) THEN
        o_value := 'Role has users';
      END IF;
    END IF;

    IF o_value IS NULL THEN
      o_msg := 1;
      IF v_perm = 'N' THEN
        o_role := gen_random_uuid();
        v_base := public.et_role_base(v_copy);
        v_tpl := COALESCE(v_tpl, public.et_role_template(v_copy));
        INSERT INTO public."RoleMaster" ("nRoleid", "cRole", "cRStatus", "nSrno") VALUES (o_role, v_name, 'A', NULL);
        INSERT INTO public."GlobalRole" ("nRoleid", "nBaseRoleid", "nCreateid") VALUES (o_role, v_base, v_actor);
        -- The template: one row per module (and per template module that PermissionModule lacks, from a copied template).
        INSERT INTO public."PermissionDefault" ("nPMid", "bStatus", "nRoleid")
          SELECT m.id, NOT (m.id = ANY (v_tpl)), o_role
            FROM (SELECT pm."nPMid" AS id FROM public."PermissionModule" pm UNION SELECT unnest(v_tpl)) m;
        -- Its starting set in every seeded case; never-seeded cases read the template.
        INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
          SELECT d, 'R', c."nCaseid", o_role, now()
            FROM public."CaseMaster" c CROSS JOIN unnest(v_tpl) d
           WHERE public.et_case_seeded(c."nCaseid");
        o_value := 'Created';
        o_users := 0;
        INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
          VALUES (o_role, 'N', v_actor, jsonb_build_object('cRole', v_name, 'nCopyRoleid', v_copy, 'nBaseRoleid', v_base, 'jDenied', to_jsonb(v_tpl)));
      ELSIF v_perm = 'E' THEN
        UPDATE public."RoleMaster" SET "cRole" = v_name WHERE "nRoleid" = v_role;
        o_value := 'Renamed';
        INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
          VALUES (v_role, 'E', v_actor, jsonb_build_object('cRole', v_name, 'cRoleBefore', v_old));
      ELSE
        UPDATE public."RoleMaster" SET "cRStatus" = 'D' WHERE "nRoleid" = v_role;
        o_value := 'Removed';
        INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
          VALUES (v_role, 'D', v_actor, jsonb_build_object('cRole', v_old));
      END IF;
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, o_role AS "nRoleid", o_users AS "nUsers";
  RETURN ref;
END $fn$;

-- New: set the template of a default or an active global role (super admin). Existing cases do not change: never-seeded
-- cases are frozen with the current templates first. See the header.
CREATE OR REPLACE FUNCTION public.et_global_role_template(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true; v_den int[]; v_err text; v_old int[]; v_frozen int := 0;
  o_msg int := -1; o_value text; o_differ int;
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
  ELSE
    SELECT a."aDenied", a."cError" INTO v_den, v_err FROM public.et_global_denied_arg((parameter::jsonb)->'jDenied') a;
    o_value := v_err;
  END IF;

  IF o_value IS NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('et_global_roles', 0));
    IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                    WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                      AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
      o_value := 'Role not found';
    ELSE
      v_old := public.et_role_template(v_role);
      IF v_old IS DISTINCT FROM v_den THEN
        -- 1. Freeze every never-seeded case with the CURRENT templates (insert-only; no effective change), so the new
        --    template reaches no existing case. Every case seed holds the global key shared, so none runs meanwhile.
        SELECT count(*)::int INTO v_frozen FROM public."CaseMaster" c WHERE NOT public.et_case_seeded(c."nCaseid");
        IF v_frozen > 0 THEN
          WITH u AS (SELECT c."nCaseid" AS id FROM public."CaseMaster" c WHERE NOT public.et_case_seeded(c."nCaseid")),
               k AS (INSERT INTO public."CaseRoleSeed" ("nCaseid") SELECT u.id FROM u ON CONFLICT ("nCaseid") DO NOTHING)
          INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
          SELECT pd."nPMid", 'R', u.id, r."nRoleid", now()
            FROM u
            CROSS JOIN public."RoleMaster" r
            JOIN public."PermissionDefault" pd ON pd."nRoleid" = r."nRoleid"
           WHERE pd."bStatus" = false
             AND (r."nSrno" IS NOT NULL
                  OR (r."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")));
        END IF;
        -- 2. The template: only rows whose denial changes are updated; a module with no row gets one.
        UPDATE public."PermissionDefault" SET "bStatus" = false
         WHERE "nRoleid" = v_role AND "nPMid" = ANY (v_den) AND "bStatus" IS DISTINCT FROM false;
        UPDATE public."PermissionDefault" SET "bStatus" = true
         WHERE "nRoleid" = v_role AND "bStatus" = false AND NOT ("nPMid" = ANY (v_den));
        INSERT INTO public."PermissionDefault" ("nPMid", "bStatus", "nRoleid")
          SELECT pm."nPMid", NOT (pm."nPMid" = ANY (v_den)), v_role
            FROM public."PermissionModule" pm
           WHERE NOT EXISTS (SELECT 1 FROM public."PermissionDefault" pd WHERE pd."nRoleid" = v_role AND pd."nPMid" = pm."nPMid");
        INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
          VALUES (v_role, 'T', v_actor, jsonb_build_object('jDenied', to_jsonb(v_den), 'jDeniedBefore', to_jsonb(v_old), 'nCasesFrozen', v_frozen));
      END IF;
      SELECT count(*)::int INTO o_differ FROM public.et_global_role_changes(v_role);
      o_msg := 1;
      o_value := 'Updated';
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid",
                      CASE WHEN o_msg = 1 THEN to_jsonb(v_den) END AS "jDenied", o_differ AS "nCasesDiffer";
  RETURN ref;
END $fn$;

-- New: what "apply to all cases" would change for one default or active global role (super admin). Writes nothing.
CREATE OR REPLACE FUNCTION public.et_global_role_apply_preview(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true;
  o_msg int := -1; o_value text; o_cases int; o_people int; o_disabled int;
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
  ELSE
    SELECT count(*)::int INTO o_cases FROM public.et_global_role_changes(v_role);
    SELECT p."nPeople", p."nPeopleDisabled" INTO o_people, o_disabled FROM public.et_global_role_people(v_role) p;
    o_msg := 1;
    o_value := 'Preview';
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid", o_cases AS "nCases", o_people AS "nPeople", o_disabled AS "nPeopleDisabled";
  RETURN ref;
END $fn$;

-- New: "apply to all cases" for one default or active global role (super admin). See the header.
CREATE OR REPLACE FUNCTION public.et_global_role_apply(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true; ch record;
  o_msg int := -1; o_value text; o_cases int; o_people int; o_disabled int;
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
  ELSE
    -- One global change at a time, and no case seed or case role change meanwhile (they hold this key shared). B's
    -- role-level writes (et_pm_update_modules) seed first, so they wait as well.
    PERFORM pg_advisory_xact_lock(hashtextextended('et_global_roles', 0));
    IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                    WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                      AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
      o_value := 'Role not found';
    ELSE
      -- The counts first, exactly as the preview computes them, then the changes.
      SELECT count(*)::int INTO o_cases FROM public.et_global_role_changes(v_role);
      SELECT p."nPeople", p."nPeopleDisabled" INTO o_people, o_disabled FROM public.et_global_role_people(v_role) p;
      FOR ch IN SELECT x."nCaseid", x."aDeny", x."aAllow" FROM public.et_global_role_changes(v_role) x LOOP
        -- The role's rows in the case become exactly its template.
        DELETE FROM public."RolePermission" rp
         WHERE rp."nCaseid" = ch."nCaseid" AND rp."nRoleid" = v_role AND rp."nPMid" = ANY (ch."aAllow");
        INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
          SELECT d, 'R', ch."nCaseid", v_role, now() FROM unnest(ch."aDeny") d;
        -- Its holders in the case follow, module by module, as B's et_pm_update_modules does for a role toggle.
        DELETE FROM public."UserPermission" up
         WHERE up."nCaseid" = ch."nCaseid" AND up."nPMid" = ANY (ch."aAllow")
           AND up."nUserid" IN (SELECT tr."nUserid" FROM public."TeamRelation" tr WHERE tr."nCaseid" = ch."nCaseid" AND tr."nRoleid" = v_role);
        INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt")
          SELECT ch."nCaseid", d, h."nUserid", now()
            FROM (SELECT DISTINCT tr."nUserid" FROM public."TeamRelation" tr
                   WHERE tr."nCaseid" = ch."nCaseid" AND tr."nRoleid" = v_role AND tr."nUserid" IS NOT NULL) h
            CROSS JOIN unnest(ch."aDeny") d
           WHERE NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                              WHERE up."nCaseid" = ch."nCaseid" AND up."nUserid" = h."nUserid" AND up."nPMid" = d);
      END LOOP;
      INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
        VALUES (v_role, 'A', v_actor, jsonb_build_object('nCases', o_cases, 'nPeople', o_people, 'nPeopleDisabled', o_disabled,
                                                         'jDenied', to_jsonb(public.et_role_template(v_role))));
      o_msg := 1;
      o_value := 'Applied';
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid", o_cases AS "nCases", o_people AS "nPeople", o_disabled AS "nPeopleDisabled";
  RETURN ref;
END $fn$;
COMMIT;
