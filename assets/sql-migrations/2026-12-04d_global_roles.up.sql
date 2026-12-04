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
--     case (seeds it with the CURRENT templates; insert-only, no effective change) and marks EVERY case in CaseRoleSeed
--     (also a case seeded by A's rule only). Seeded cases keep their rows. Only new cases, and "apply to all cases", pick
--     up the new template.
--   * Every write of this script that could leave a case "unseeded" (no mark and no default-role row left, so every role
--     there would fall back to the templates) marks the case first: the apply marks every case it changes, a template
--     change marks every case, a create marks every seeded case, a case seed marks its case.
--   * "Apply to all cases" for one role (a default or an active global role): in every seeded case where the role's
--     RolePermission set differs from its template, deletes the rows of modules the template allows and inserts rows for
--     modules it denies (the role's rows end exactly equal to the template); and for every person holding the role in
--     such a case (any TeamRelation row of the role there) whose every ACTIVE membership in that case holds this role,
--     removes the newly allowed modules from their UserPermission and adds the newly denied ones they lack: the same
--     thing B's et_pm_update_modules does for each module a Case Admin toggles. A person who ALSO holds another role
--     there actively is skipped (their UserPermission is shaped by that role too) and counted in nSkipped. A holder's
--     per-user denials on other modules stay. Never-seeded cases already read the template; nothing else is touched.
--     Set-based: the change set (et_global_role_plan) is computed once; one statement then writes it to every table.
--   * The apply is checked against its preview: the preview returns nVersion (the role's latest GlobalRoleLog id, 0 when
--     none: every template change, rename and apply of the role moves it) with its counts. The apply must be given
--     nVersion, nCases, nPeople and nPeopleDisabled back; it recomputes the change set under the global key and refuses
--     ('Changed since preview', with the fresh values, nothing written) unless all four still match.
--   * The apply's GlobalRoleLog row is an undo trail: jCases lists, per case, aDeny (the role's RolePermission modules it
--     inserted), aAllow (the modules whose rows it deleted), aUsers (whose UserPermission it changed), aSkipped, and the
--     UserPermission rows it removed (jRemoved) and added (jAdded), each row whole (to_jsonb of the row: every column,
--     nUPid and dCreateDt included). Undo for one case: delete the jAdded rows by nUPid, re-insert the jRemoved rows
--     (jsonb_populate_recordset), delete the role's aDeny rows and insert aAllow rows (RolePermission: by module only).
--   * Counts (preview, apply, list) follow 2026-12-04c's rule: distinct PEOPLE with an active TeamRelation row
--     (cStatus 'A') holding the role in a case that exists in CaseMaster, UserMaster.isAdmin not true; enabled = cStatus
--     exactly 'A', anything else (NULL too) = disabled. nPeople / nPeopleDisabled count those whose UserPermission (what
--     et_pm_get_user_permission returns) the apply changes; a person changed in several cases counts once. nSkipped:
--     distinct people (not super admins, any account status) whose UserPermission would change but is left alone
--     because they also hold another role actively in that case (someone changed in one case and skipped in another
--     counts in both).
--   * Names (create / rename of a global role): trimmed, required, at most 50 characters, and, letter case ignored, not
--     the name of a default role, of another active global role, or of an active case role in ANY case (a global role
--     shows in every case's list next to that case's own roles; two equal names there could not be told apart). Case
--     roles in turn may not take an active global role's name (et_case_rolebuilder below). A removed role's name is free.
--   * Locks: every global change (et_global_rolebuilder, et_global_role_template, et_global_role_apply) holds the
--     transaction advisory lock hashtextextended('et_global_roles', 0) EXCLUSIVELY. Every case seed and every case role
--     change (et_case_seed_default_roles, et_case_rolebuilder, a new case in et_admin_insertupdate_case, A's role reset)
--     holds it SHARED before its per-case lock. So a global change never runs while a case is being seeded or a case
--     role is being created or renamed (no half-seen template, no name clash slipping through), and two global changes
--     run one after the other. B's role-level writes (et_pm_update_modules) call et_case_seed_default_roles first, so
--     they are covered too. Rename and remove also lock the role row FOR UPDATE; B's assignment paths lock it FOR SHARE
--     (nSrno NULL roles). The preview takes no lock (one read, one snapshot).
--   * Waits on the global key are bounded (et_global_roles_lock): pg_try_advisory_xact_lock / _shared, up to 20 tries
--     0.1 s apart (about 2 s), then the caller gives up and writes nothing: the case and global functions answer
--     { msg -1, value 'Roles are being updated, try again' }; et_case_seed_default_roles, which B's et_pm_update_modules
--     calls and which cannot answer for it, raises that message with SQLSTATE 55P03 (lock_not_available). Why a try
--     loop and not SET LOCAL lock_timeout: lock_timeout would stay set for the rest of the CALLER's transaction and
--     apply to every other lock taken there (row locks, the per-case key, the caller's own statements), and its error
--     can only be turned into an answer by catching it in a subtransaction; the try loop touches this key only, returns
--     a plain boolean and never queues behind (or in front of) another session.
--   * Every successful global change is recorded in the new table public."GlobalRoleLog" with the actor (nMasterid).
--
-- What
-- ----
--   New tables (CREATE TABLE IF NOT EXISTS, empty):
--     "GlobalRole"    ("nRoleid" uuid PK, "nBaseRoleid" uuid NOT NULL, "nCreateid" uuid, "dCreateDt" timestamp NOT NULL)
--     "CaseRoleSeed"  ("nCaseid" uuid PK, "dSeedDt" timestamp NOT NULL)
--     "GlobalRoleLog" ("nLogid" bigint identity PK, "nRoleid" uuid, "cAction" text NOT NULL ('N' create, 'E' rename,
--                     'D' remove, 'T' template, 'A' apply), "nMasterid" uuid, "jDetail" jsonb, "dCreateDt" timestamp NOT NULL)
--   New helpers: et_case_seeded(uuid) boolean (one case); et_seeded_cases() -> rows (nCaseid) (every seeded case at
--     once, set-based); et_role_template(uuid) int[] (the template, sorted, each module once); et_global_denied_arg(jsonb)
--     -> (aDenied int[], cError text) (reads a jDenied argument); et_global_role_changes(uuid[]) -> rows (nRoleid,
--     nCaseid, aDeny int[], aAllow int[]) (for each given role, the seeded cases where it differs from its template and
--     how; one pass for all the roles); et_global_role_plan(uuid) jsonb (what an apply does: nVersion, jDenied, nCases,
--     nPeople, nPeopleDisabled, nSkipped and the change set jCases, see the function); et_global_roles_lock(boolean)
--     boolean (takes the global key, exclusive or shared, giving up after about 2 s; the only helper that is not read
--     only).
--   New functions for the admin page (super admin only: coreapi checks it, and each function checks it again and answers
--   one row { msg -1, value 'Not allowed' } to anyone else, or a missing / malformed nMasterid). Input: one json object.
--   "Busy" below = { msg -1, value 'Roles are being updated, try again' }: the global key stayed taken for about 2 s.
--     et_global_rolelist(json, refcursor)        in { nMasterid }. Rows, defaults by nSrno then active global roles by
--         cRole: { nRoleid, cRole, bDefault, bCustom, nBaseRoleid (NULL for a default), nSrno (NULL for a global role),
--         jDenied (jsonb array of int, sorted), nCasesDiffer int, nHolders int, nHoldersDisabled int }. Unchanged by fix
--         round 1 (now computed in one pass for all roles).
--     et_global_rolebuilder(json, refcursor)     in { nMasterid, permission 'N' | 'E' | 'D', cRole, nRoleid, nCopyRoleid,
--         jDenied }. 'N' creates a copy of nCopyRoleid (a default or an active global role) named cRole, with template
--         jDenied when given (a JSON array of module ids, or a string holding one), else the copy's template. 'E' renames
--         nRoleid, 'D' removes it (cRStatus 'D'), both for an active global custom role only. One row back:
--         { msg, value, nRoleid, nUsers } (nUsers: distinct people holding the role in any case that exists). Values:
--         Created, Renamed, Removed; refusals, checked in this order: Not allowed; Invalid request (permission, a uuid
--         or jDenied malformed); Unknown permission (a jDenied module not in PermissionModule); Roles are being updated,
--         try again (busy); Default role cannot be changed (E/D of a default); Role not found (E/D of anything but an
--         active global custom role); Name required; Name too long; Name already used; Copy source not found; Role has
--         users (D while any TeamRelation row, an inactive one too, holds it in a case that exists in CaseMaster).
--     et_global_role_template(json, refcursor)   in { nMasterid, nRoleid, jDenied }. Sets the template of a default or an
--         active global role. One row: { msg, value, nRoleid, jDenied, nCasesDiffer } (jDenied = the new template,
--         nCasesDiffer = the cases now differing from it). Value Updated; refusals: Not allowed, Invalid request,
--         Unknown permission, Roles are being updated, try again (busy), Role not found. The same template again writes
--         nothing.
--     et_global_role_apply_preview(json, refcursor)   in { nMasterid, nRoleid } (a default or an active global role).
--         Takes no lock. One row: { msg, value, nRoleid, nCases int, nPeople int, nPeopleDisabled int, nSkipped int,
--         nVersion bigint, jDenied (the template, jsonb array) }. Value Preview; refusals (all but msg / value / nRoleid
--         NULL): Not allowed, Invalid request, Role not found.
--     et_global_role_apply(json, refcursor)   in { nMasterid, nRoleid, nVersion, nCases, nPeople, nPeopleDisabled } (the
--         preview's values given back; each a JSON number or a string holding a whole number). One row, the same keys as
--         the preview. Value Applied (the counts of what it changed, = the preview's; nVersion = the id of its own
--         GlobalRoleLog row, i.e. the role's new version). Refusals, in this order: Not allowed; Invalid request (nRoleid
--         or any of the four preview values missing or malformed); Roles are being updated, try again (busy); Role not
--         found; Changed since preview (the version or a count differs now: the row carries the FRESH nCases, nPeople,
--         nPeopleDisabled, nSkipped, nVersion and jDenied; nothing written). Other refusals: all but msg / value / nRoleid
--         NULL.
--   Replaced (CREATE OR REPLACE, same names, parameters and return types). From 2026-12-04_case_roles (A):
--     et_role_valid_for_case   an active global role is valid in every case (as a default).
--     et_role_base             CaseRole.nBaseRoleid, else GlobalRole.nBaseRoleid, else the role itself.
--     et_role_denials          "seeded" = et_case_seeded (the mark or A's rule); a global role reads like a default.
--     et_case_seed_default_roles  also seeds every active global role's template, marks the case (also one already
--                              seeded by A's rule), and holds the global key shared before the per-case key (busy:
--                              raises 'Roles are being updated, try again', SQLSTATE 55P03).
--     et_case_rolebuilder      a case role may not take an active global role's name; E / D of a global role:
--                              'Default role cannot be changed'; holds the global key shared before the per-case key
--                              (busy: { msg -1, value 'Roles are being updated, try again' }, after Invalid request).
--                              Copying a global role into a case role works as copying a default.
--     et_rolelist              with nCaseid (super admin or member): the defaults, the active global roles (by cRole), the
--                              case's active case roles; rows gain bGlobal; bCustom is true for a case role only (a
--                              global role is false: a Case Admin cannot rename or remove it); nBaseRoleid = CaseRole or
--                              GlobalRole base. Without nCaseid, or for anyone else: the five defaults only (unchanged).
--     et_pm_rolepermission     the same roles and flags (ref1 gains bGlobal).
--     et_pm_reset_permission   role branch: the template a role resets to is its own (a default's, a global role's);
--                              a case role still resets to its base default's; busy (after 'Role not found'): { msg -1,
--                              value 'Roles are being updated, try again' }, nothing written. Nothing else changes.
--   From 2026-12-04b_role_team_independent (B):
--     et_admin_insertupdate_case  a new case is seeded by et_case_seed_default_roles (defaults + active global roles,
--                              marked) instead of its own INSERT; busy (after 'Admin rights required', before anything is
--                              written): { msg -1, value 'Roles are being updated, try again' }. Nothing else changes.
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
--   * et_global_rolebuilder inserts RoleMaster, GlobalRole, PermissionDefault (one row per module), RolePermission
--     (seeded cases) and CaseRoleSeed (marks of the seeded cases) rows on create; updates only "cRole" (rename) or
--     "cRStatus" (remove) of a global custom role.
--   * et_global_role_template inserts the frozen cases' RolePermission rows and a CaseRoleSeed mark for every case, then
--     updates the role's own PermissionDefault rows (bStatus) and inserts a row for a module it has none for.
--   * et_global_role_apply inserts CaseRoleSeed marks of the cases it changes, then DELETES and INSERTS RolePermission
--     rows of THAT role and UserPermission rows of ITS holders (only those whose every active membership in the case
--     holds the role) in the cases that differ, by design (owner-approved D5 point 4: "overwrites that role's per-case
--     setting"); its log row records every UserPermission row it removed and added (undo trail).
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
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was. On a
--     first run (none of this script's twelve new functions exists) none of its three tables may exist either: a
--     leftover "GlobalRole", "CaseRoleSeed" or "GlobalRoleLog" (a half-done manual run, someone else's table) is not
--     adopted; the script stops instead.
--   * coreapi routes (not part of this script): et_global_rolelist and et_global_role_apply_preview only read and may be
--     served on GET; et_global_rolebuilder, et_global_role_template and et_global_role_apply write and must be POST only
--     (never on a GET, which a link, a prefetch or another site could trigger).
--   * Indexes: this script adds none. The set-based reads scan RolePermission, UserPermission and TeamRelation by role
--     and by case; see the task report for the recommended indexes (a separate, owner-approved migration).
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
--   et_pm_reset_permission(json, refcursor)            1def440d74df0aa277761bcff9c7fe1b  d915bc8b37ba4f210601fabdcd4f36d4
--   et_role_valid_for_case(uuid, uuid)                 66498c0eb7652dc1bc8b5481a1ad5dd5  4884c915bfd50f6de4b11036058e0416
--   et_role_base(uuid)                                 7826cf517fffd9b2d97e8ed39c80c361  b67b22c48ddead4c5b698c42e95048bf
--   et_role_denials(uuid, uuid)                        df11e5124ef238aea26e4598057a35e1  05e7521bb7c8346e63084500f0922072
--   et_case_seed_default_roles(uuid)                   e0a21e481692526f348ce3406f1d7293  1966d79c9177a33df850a150c9c643e2
--   et_case_rolebuilder(json, refcursor)               ba46edfc2714a7d8013a75fb9b9ff02b  4b229368460624227e1643c5971fbdf8
--   et_admin_insertupdate_case(json, refcursor)        dfe3dbb34a59fef49b69fbbc46bade3f  7a11b646f3820f4f79f6b854bd3d8cb9
-- and every function it creates is either missing (first run) or this script's own body (a second run):
--   et_case_seeded(uuid)                               b6b54c776bae7807244a5e00377a4ff5
--   et_role_template(uuid)                             a3e235caae07cbdee58562448c74d1f0
--   et_global_denied_arg(jsonb)                        b743bf8bbaab066f63fc0f6ab21e35c9
--   et_global_roles_lock(boolean)                      861a75274116d9cf0f55d29b92abb11b
--   et_seeded_cases()                                  6f407d11c242c5ca313fd11ec8b8801a
--   et_global_role_changes(uuid[])                     b50573fd9c7ab9c97bb7fef135fbc27d
--   et_global_role_plan(uuid)                          2d38e3d28cefe3bafca4ef7bb49f65bf
--   et_global_rolelist(json, refcursor)                e347c1c14f5390fd93ee630326137e10
--   et_global_rolebuilder(json, refcursor)             983006668c84cfb61e2059ec2b144a71
--   et_global_role_template(json, refcursor)           d81955e66d5e08f7cbe4b601db2a5fa5
--   et_global_role_apply_preview(json, refcursor)      18f834e5698d8452c1e44cbc747c52e9
--   et_global_role_apply(json, refcursor)              ab39f0afe00acd65587c9421f06936a1
-- Anything else (a hand edit, a later migration's version, a function of that name made by someone else) stops with
-- "Drift", and a missing replaced function stops too. A database that holds the first version of this script (commit
-- e9f18414, before fix round 1, never released) is refused as drift: roll that version back with its own .down.sql
-- first. The previous hashes of A's five new functions were computed from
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
              (3, 'et_pm_reset_permission(json, refcursor)',          '1def440d74df0aa277761bcff9c7fe1b', 'd915bc8b37ba4f210601fabdcd4f36d4'),
              (4, 'et_role_valid_for_case(uuid, uuid)',               '66498c0eb7652dc1bc8b5481a1ad5dd5', '4884c915bfd50f6de4b11036058e0416'),
              (5, 'et_role_base(uuid)',                               '7826cf517fffd9b2d97e8ed39c80c361', 'b67b22c48ddead4c5b698c42e95048bf'),
              (6, 'et_role_denials(uuid, uuid)',                      'df11e5124ef238aea26e4598057a35e1', '05e7521bb7c8346e63084500f0922072'),
              (7, 'et_case_seed_default_roles(uuid)',                 'e0a21e481692526f348ce3406f1d7293', '1966d79c9177a33df850a150c9c643e2'),
              (8, 'et_case_rolebuilder(json, refcursor)',             'ba46edfc2714a7d8013a75fb9b9ff02b', '4b229368460624227e1643c5971fbdf8'),
              (9, 'et_admin_insertupdate_case(json, refcursor)',      'dfe3dbb34a59fef49b69fbbc46bade3f', '7a11b646f3820f4f79f6b854bd3d8cb9')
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
              (13, 'et_global_roles_lock(boolean)',                 '861a75274116d9cf0f55d29b92abb11b'),
              (14, 'et_seeded_cases()',                             '6f407d11c242c5ca313fd11ec8b8801a'),
              (15, 'et_global_role_changes(uuid[])',                'b50573fd9c7ab9c97bb7fef135fbc27d'),
              (16, 'et_global_role_plan(uuid)',                     '2d38e3d28cefe3bafca4ef7bb49f65bf'),
              (17, 'et_global_rolelist(json, refcursor)',           'e347c1c14f5390fd93ee630326137e10'),
              (18, 'et_global_rolebuilder(json, refcursor)',        '983006668c84cfb61e2059ec2b144a71'),
              (19, 'et_global_role_template(json, refcursor)',      'd81955e66d5e08f7cbe4b601db2a5fa5'),
              (20, 'et_global_role_apply_preview(json, refcursor)', '18f834e5698d8452c1e44cbc747c52e9'),
              (21, 'et_global_role_apply(json, refcursor)',         'ab39f0afe00acd65587c9421f06936a1')
            ) t(n, fn, own)) v
   WHERE v.live IS NOT NULL AND v.live <> v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (a function this script creates already exists with another body, see the header); nothing was changed', bad;
  END IF;
  -- First run (none of the twelve new functions exists yet): none of the three tables may exist either.
  IF NOT EXISTS (SELECT 1 FROM unnest(ARRAY['et_case_seeded(uuid)', 'et_role_template(uuid)', 'et_global_denied_arg(jsonb)',
                                            'et_global_roles_lock(boolean)', 'et_seeded_cases()', 'et_global_role_changes(uuid[])',
                                            'et_global_role_plan(uuid)', 'et_global_rolelist(json, refcursor)',
                                            'et_global_rolebuilder(json, refcursor)', 'et_global_role_template(json, refcursor)',
                                            'et_global_role_apply_preview(json, refcursor)', 'et_global_role_apply(json, refcursor)']) s
                  WHERE to_regprocedure('public.' || s) IS NOT NULL) THEN
    SELECT string_agg(t, ', ') INTO bad FROM unnest(ARRAY['GlobalRole', 'CaseRoleSeed', 'GlobalRoleLog']) t
     WHERE to_regclass(format('public.%I', t)) IS NOT NULL;
    IF bad IS NOT NULL THEN
      RAISE EXCEPTION 'Table % already exists while none of this script''s functions does (a half-done run or someone else''s table, see the header); nothing was changed', bad;
    END IF;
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

-- Takes the global key: exclusive for a global change, shared for a case seed or a case role change. Never waits long:
-- up to 20 tries 0.1 s apart (about 2 s; see the header for why not lock_timeout). true = held until the transaction
-- ends (a second call in the same transaction gets it at once), false = gave up (the caller writes nothing).
CREATE OR REPLACE FUNCTION public.et_global_roles_lock(p_exclusive boolean)
RETURNS boolean LANGUAGE plpgsql AS $fn$
DECLARE k bigint := hashtextextended('et_global_roles', 0); got boolean;
BEGIN
  FOR i IN 1..20 LOOP
    IF p_exclusive THEN
      got := pg_try_advisory_xact_lock(k);
    ELSE
      got := pg_try_advisory_xact_lock_shared(k);
    END IF;
    IF got THEN
      RETURN true;
    END IF;
    IF i < 20 THEN
      PERFORM pg_sleep(0.1);
    END IF;
  END LOOP;
  RETURN false;
END $fn$;

-- Every seeded case at once (et_case_seeded for all cases, set-based): the cases in CaseMaster that are marked in
-- CaseRoleSeed or hold a RolePermission row of a default role (A's rule).
CREATE OR REPLACE FUNCTION public.et_seeded_cases()
RETURNS TABLE("nCaseid" uuid) LANGUAGE sql STABLE AS $fn$
  SELECT c."nCaseid"
    FROM public."CaseMaster" c
   WHERE c."nCaseid" IN (SELECT k."nCaseid" FROM public."CaseRoleSeed" k
                         UNION
                         SELECT s."nCaseid" FROM public."RolePermission" s JOIN public."RoleMaster" m ON m."nRoleid" = s."nRoleid"
                          WHERE m."nSrno" IS NOT NULL);
$fn$;

-- For each given role, the seeded cases (in CaseMaster) where its RolePermission set differs from its template: aDeny =
-- modules the template denies and the case does not, aAllow = modules the case denies and the template does not (both
-- sorted). Never-seeded cases read the template, so they never differ. One pass for all the given roles: the seeded
-- cases, the templates and the roles' case rows are each read once and joined (no per-case subquery).
CREATE OR REPLACE FUNCTION public.et_global_role_changes(p_roles uuid[])
RETURNS TABLE("nRoleid" uuid, "nCaseid" uuid, "aDeny" int[], "aAllow" int[]) LANGUAGE sql STABLE AS $fn$
  WITH r AS (SELECT DISTINCT x AS id FROM unnest(p_roles) x WHERE x IS NOT NULL),
       t AS (SELECT r.id, COALESCE(array_agg(DISTINCT pd."nPMid" ORDER BY pd."nPMid") FILTER (WHERE pd."nPMid" IS NOT NULL), '{}'::int[]) AS tpl
               FROM r LEFT JOIN public."PermissionDefault" pd ON pd."nRoleid" = r.id AND pd."bStatus" = false
              GROUP BY r.id),
       s AS (SELECT sc."nCaseid" AS cid FROM public.et_seeded_cases() sc),
       cur AS (SELECT rp."nRoleid" AS id, rp."nCaseid" AS cid, array_agg(DISTINCT rp."nPMid" ORDER BY rp."nPMid") AS den
                 FROM public."RolePermission" rp
                WHERE rp."nRoleid" IN (SELECT r.id FROM r) AND rp."nPMid" IS NOT NULL
                GROUP BY rp."nRoleid", rp."nCaseid"),
       x AS (SELECT t.id, s.cid, t.tpl, COALESCE(cur.den, '{}'::int[]) AS den
               FROM t CROSS JOIN s LEFT JOIN cur ON cur.id = t.id AND cur.cid = s.cid)
  SELECT x.id, x.cid,
         ARRAY(SELECT d FROM unnest(x.tpl) d EXCEPT SELECT d FROM unnest(x.den) d ORDER BY 1),
         ARRAY(SELECT d FROM unnest(x.den) d EXCEPT SELECT d FROM unnest(x.tpl) d ORDER BY 1)
    FROM x
   WHERE x.den IS DISTINCT FROM x.tpl;
$fn$;

-- What "apply to all cases" does for one role, computed once in one read (the preview shows it, the apply checks and
-- writes it). jsonb { nVersion (the role's latest GlobalRoleLog id, 0 when none), jDenied (its template), nCases,
-- nPeople, nPeopleDisabled, nSkipped (see the header for who counts), jCases: one entry per case that differs, sorted:
-- { nCaseid, aDeny, aAllow, aUsers (holders whose UserPermission follows), aSkipped (holders who also hold another role
-- actively there: left alone), jRemoved / jAdded: [{ nUserid, nPMid }] (the UserPermission rows of aUsers to delete /
-- insert) } }. A holder = a person with any TeamRelation row of the role in the case (an inactive one too).
CREATE OR REPLACE FUNCTION public.et_global_role_plan(p_role uuid)
RETURNS jsonb LANGUAGE sql STABLE AS $fn$
  WITH ch AS (SELECT x."nCaseid" AS cid, x."aDeny" AS deny, x."aAllow" AS allow
                FROM public.et_global_role_changes(ARRAY[p_role]) x),
       m AS (SELECT tr."nCaseid" AS cid, tr."nUserid" AS uid,
                    bool_or(tr."nRoleid" = p_role) AS holds,
                    bool_or(tr."nRoleid" = p_role AND tr."cStatus" = 'A') AS active,
                    bool_or(tr."nRoleid" IS DISTINCT FROM p_role AND tr."cStatus" = 'A') AS other
               FROM public."TeamRelation" tr
              WHERE tr."nCaseid" IN (SELECT ch.cid FROM ch) AND tr."nUserid" IS NOT NULL
              GROUP BY tr."nCaseid", tr."nUserid"),
       h AS (SELECT m.cid, m.uid, m.active IS TRUE AS active, m.other IS TRUE AS skipped, ch.deny, ch.allow
               FROM m JOIN ch ON ch.cid = m.cid
              WHERE m.holds),
       rm AS (SELECT h.cid, h.uid, h.skipped, up."nPMid" AS pm
                FROM h JOIN public."UserPermission" up ON up."nCaseid" = h.cid AND up."nUserid" = h.uid
               WHERE up."nPMid" = ANY (h.allow)),
       ad AS (SELECT h.cid, h.uid, h.skipped, d.pm
                FROM h CROSS JOIN LATERAL unnest(h.deny) d(pm)
               WHERE NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                  WHERE up."nCaseid" = h.cid AND up."nUserid" = h.uid AND up."nPMid" = d.pm)),
       aff AS (SELECT rm.cid, rm.uid FROM rm UNION SELECT ad.cid, ad.uid FROM ad),
       pp AS (SELECT h.uid, h.active, h.skipped, (u."cStatus" = 'A') IS TRUE AS enabled
                FROM h
                JOIN aff ON aff.cid = h.cid AND aff.uid = h.uid
                JOIN public."UserMaster" u ON u."nUserid" = h.uid
               WHERE u."isAdmin" IS NOT TRUE),
       hu AS (SELECT h.cid, array_agg(h.uid ORDER BY h.uid) FILTER (WHERE NOT h.skipped) AS users,
                     array_agg(h.uid ORDER BY h.uid) FILTER (WHERE h.skipped) AS skipped
                FROM h GROUP BY h.cid),
       rg AS (SELECT rm.cid, jsonb_agg(jsonb_build_object('nUserid', rm.uid, 'nPMid', rm.pm) ORDER BY rm.uid, rm.pm) AS j
                FROM rm WHERE NOT rm.skipped GROUP BY rm.cid),
       ag AS (SELECT ad.cid, jsonb_agg(jsonb_build_object('nUserid', ad.uid, 'nPMid', ad.pm) ORDER BY ad.uid, ad.pm) AS j
                FROM ad WHERE NOT ad.skipped GROUP BY ad.cid)
  SELECT jsonb_build_object(
    'nVersion', (SELECT COALESCE(max(l."nLogid"), 0) FROM public."GlobalRoleLog" l WHERE l."nRoleid" = p_role),
    'jDenied', to_jsonb(public.et_role_template(p_role)),
    'nCases', (SELECT count(*) FROM ch),
    'nPeople', (SELECT count(DISTINCT pp.uid) FROM pp WHERE pp.active AND NOT pp.skipped AND pp.enabled),
    'nPeopleDisabled', (SELECT count(DISTINCT pp.uid) FROM pp WHERE pp.active AND NOT pp.skipped AND NOT pp.enabled),
    'nSkipped', (SELECT count(DISTINCT pp.uid) FROM pp WHERE pp.skipped),
    'jCases', COALESCE((SELECT jsonb_agg(jsonb_build_object(
                                 'nCaseid', ch.cid, 'aDeny', to_jsonb(ch.deny), 'aAllow', to_jsonb(ch.allow),
                                 'aUsers', to_jsonb(COALESCE(hu.users, '{}'::uuid[])), 'aSkipped', to_jsonb(COALESCE(hu.skipped, '{}'::uuid[])),
                                 'jRemoved', COALESCE(rg.j, '[]'::jsonb), 'jAdded', COALESCE(ag.j, '[]'::jsonb)) ORDER BY ch.cid)
                          FROM ch
                          LEFT JOIN hu ON hu.cid = ch.cid
                          LEFT JOIN rg ON rg.cid = ch.cid
                          LEFT JOIN ag ON ag.cid = ch.cid), '[]'::jsonb));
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
-- nothing. Holds the global key shared (no global change runs meanwhile; gives up after about 2 s with SQLSTATE 55P03
-- 'Roles are being updated, try again': it cannot answer for its callers, e.g. B's et_pm_update_modules), then the
-- per-case key of et_case_rolebuilder.
CREATE OR REPLACE FUNCTION public.et_case_seed_default_roles(p_case uuid)
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = p_case) THEN
    RETURN;
  END IF;
  IF NOT public.et_global_roles_lock(false) THEN
    RAISE EXCEPTION USING ERRCODE = 'lock_not_available', MESSAGE = 'Roles are being updated, try again';
  END IF;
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
-- key is held shared before the per-case key (gives up after about 2 s: 'Roles are being updated, try again'); a global
-- role counts as a default role (E / D refused, its name taken).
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
  ELSIF NOT public.et_global_roles_lock(false) THEN
    -- No global role change (et_global_*) runs while this one does: the global names and templates stay put. A global
    -- change that holds the key for more than about 2 s makes this one give up instead of waiting.
    o_value := 'Roles are being updated, try again';
  ELSE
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
-- role resets to its base default's, as before; it gives up (msg -1, nothing written) when a global role change holds
-- the global key for more than about 2 s. Everything else as A left it.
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

	-- 2026-12-04d: the global key, shared (the seed below takes it too); a global role change that holds it for more
	-- than about 2 s makes this reset give up with an answer instead of an error.
	if not public.et_global_roles_lock(false) then
		OPEN ref1 FOR
		select -1 as msg,'Roles are being updated, try again' as value;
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
-- role, marked); before anything is written it takes the global key shared and gives up (msg -1) when a global role
-- change holds it for more than about 2 s. Nothing else changes.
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
        ELSIF NOT public.et_global_roles_lock(false) THEN
            -- 2026-12-04d: the new case is seeded with the global templates below; a global role change that holds
            -- the global key for more than about 2 s makes this give up before anything is written.
            OPEN ref FOR
                SELECT -1 as msg, 'Roles are being updated, try again' as value;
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

-- New: the global list (super admin). See the header for the row. One pass for all the roles: the templates, the
-- differing cases (et_global_role_changes over every listed role at once) and the holders are each read once.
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
    WITH roles AS (SELECT r."nRoleid" AS id, r."cRole", r."nSrno", g."nRoleid" AS gid, g."nBaseRoleid"
                     FROM public."RoleMaster" r
                     LEFT JOIN public."GlobalRole" g ON g."nRoleid" = r."nRoleid"
                    WHERE r."nSrno" IS NOT NULL OR (g."nRoleid" IS NOT NULL AND r."cRStatus" = 'A')),
         tpl AS (SELECT pd."nRoleid" AS id, array_agg(DISTINCT pd."nPMid" ORDER BY pd."nPMid") AS den
                   FROM public."PermissionDefault" pd
                  WHERE pd."nRoleid" IN (SELECT roles.id FROM roles) AND pd."bStatus" = false AND pd."nPMid" IS NOT NULL
                  GROUP BY pd."nRoleid"),
         diff AS (SELECT ch."nRoleid" AS id, count(*) AS n
                    FROM public.et_global_role_changes(ARRAY(SELECT roles.id FROM roles)) ch
                   GROUP BY ch."nRoleid"),
         hold AS (SELECT tr."nRoleid" AS id,
                         count(DISTINCT tr."nUserid") FILTER (WHERE u."cStatus" = 'A') AS n,
                         count(DISTINCT tr."nUserid") FILTER (WHERE u."cStatus" IS DISTINCT FROM 'A') AS n_disabled
                    FROM public."TeamRelation" tr
                    JOIN public."CaseMaster" c ON c."nCaseid" = tr."nCaseid"
                    JOIN public."UserMaster" u ON u."nUserid" = tr."nUserid"
                   WHERE tr."nRoleid" IN (SELECT roles.id FROM roles) AND tr."cStatus" = 'A' AND u."isAdmin" IS NOT TRUE
                   GROUP BY tr."nRoleid")
    SELECT roles.id AS "nRoleid", roles."cRole", (roles."nSrno" IS NOT NULL) AS "bDefault", (roles.gid IS NOT NULL) AS "bCustom",
           roles."nBaseRoleid", roles."nSrno",
           to_jsonb(COALESCE(tpl.den, '{}'::int[])) AS "jDenied",
           COALESCE(diff.n, 0)::int AS "nCasesDiffer",
           COALESCE(hold.n, 0)::int AS "nHolders", COALESCE(hold.n_disabled, 0)::int AS "nHoldersDisabled"
      FROM roles
      LEFT JOIN tpl ON tpl.id = roles.id
      LEFT JOIN diff ON diff.id = roles.id
      LEFT JOIN hold ON hold.id = roles.id
     ORDER BY roles."nSrno" NULLS LAST, roles."cRole", roles.id;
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

  -- One global change at a time, and no case seed or case role change meanwhile (they hold this key shared); gives up
  -- after about 2 s instead of waiting.
  IF o_value IS NULL AND NOT public.et_global_roles_lock(true) THEN
    o_value := 'Roles are being updated, try again';
  END IF;

  IF o_value IS NULL THEN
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
                                     OR EXISTS (SELECT 1 FROM public."CaseRole" cr JOIN public."CaseMaster" c ON c."nCaseid" = cr."nCaseid"
                                                 WHERE cr."nRoleid" = r."nRoleid"))))) THEN
        o_value := 'Name already used';
      END IF;
    END IF;

    IF o_value IS NULL AND v_perm = 'N'
       AND NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                        WHERE r."nRoleid" = v_copy AND r."cRStatus" = 'A'
                          AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
      o_value := 'Copy source not found';
    END IF;

    -- Memberships of a case that no longer exists in CaseMaster do not count.
    IF o_value IS NULL AND v_perm IN ('E', 'D') THEN
      SELECT count(DISTINCT t."nUserid")::int INTO o_users
        FROM public."TeamRelation" t JOIN public."CaseMaster" c ON c."nCaseid" = t."nCaseid"
       WHERE t."nRoleid" = v_role;
      IF v_perm = 'D' AND EXISTS (SELECT 1 FROM public."TeamRelation" t JOIN public."CaseMaster" c ON c."nCaseid" = t."nCaseid"
                                   WHERE t."nRoleid" = v_role) THEN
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
        -- Its starting set in every seeded case, each of them marked (also one seeded by A's rule only); never-seeded
        -- cases read the template. One statement over the seeded cases (computed once).
        WITH s AS (SELECT sc."nCaseid" AS id FROM public.et_seeded_cases() sc),
             k AS (INSERT INTO public."CaseRoleSeed" ("nCaseid") SELECT s.id FROM s ON CONFLICT ("nCaseid") DO NOTHING)
        INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
          SELECT d, 'R', s.id, o_role, now() FROM s CROSS JOIN unnest(v_tpl) d;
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
-- cases are frozen with the current templates first, and every case is marked. See the header.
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

  -- One global change at a time, and no case seed or case role change meanwhile; gives up after about 2 s.
  IF o_value IS NULL AND NOT public.et_global_roles_lock(true) THEN
    o_value := 'Roles are being updated, try again';
  END IF;

  IF o_value IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                    WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                      AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
      o_value := 'Role not found';
    ELSE
      v_old := public.et_role_template(v_role);
      IF v_old IS DISTINCT FROM v_den THEN
        -- 1. Freeze every never-seeded case with the CURRENT templates (insert-only; no effective change), so the new
        --    template reaches no existing case, and mark EVERY case (also one seeded by A's rule only), so no later
        --    write can leave one "unseeded". One statement over the seeded cases (computed once). Every case seed holds
        --    the global key shared, so none runs meanwhile.
        WITH s AS (SELECT sc."nCaseid" AS id FROM public.et_seeded_cases() sc),
             u AS (SELECT c."nCaseid" AS id FROM public."CaseMaster" c LEFT JOIN s ON s.id = c."nCaseid" WHERE s.id IS NULL),
             f AS (INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
                   SELECT pd."nPMid", 'R', u.id, r."nRoleid", now()
                     FROM u
                     CROSS JOIN public."RoleMaster" r
                     JOIN public."PermissionDefault" pd ON pd."nRoleid" = r."nRoleid"
                    WHERE pd."bStatus" = false
                      AND (r."nSrno" IS NOT NULL
                           OR (r."cRStatus" = 'A' AND EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")))),
             k AS (INSERT INTO public."CaseRoleSeed" ("nCaseid") SELECT c."nCaseid" FROM public."CaseMaster" c ON CONFLICT ("nCaseid") DO NOTHING)
        SELECT count(*)::int INTO v_frozen FROM u;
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
      SELECT count(*)::int INTO o_differ FROM public.et_global_role_changes(ARRAY[v_role]);
      o_msg := 1;
      o_value := 'Updated';
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid",
                      CASE WHEN o_msg = 1 THEN to_jsonb(v_den) END AS "jDenied", o_differ AS "nCasesDiffer";
  RETURN ref;
END $fn$;

-- New: what "apply to all cases" would change for one default or active global role (super admin). Writes nothing and
-- takes no lock (one read: et_global_role_plan). nVersion, nCases, nPeople and nPeopleDisabled are what the apply must be
-- given back.
CREATE OR REPLACE FUNCTION public.et_global_role_apply_preview(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true; v_plan jsonb;
  o_msg int := -1; o_value text;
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
    v_plan := public.et_global_role_plan(v_role);
    o_msg := 1;
    o_value := 'Preview';
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid",
                      (v_plan->>'nCases')::int AS "nCases", (v_plan->>'nPeople')::int AS "nPeople",
                      (v_plan->>'nPeopleDisabled')::int AS "nPeopleDisabled", (v_plan->>'nSkipped')::int AS "nSkipped",
                      (v_plan->>'nVersion')::bigint AS "nVersion", v_plan->'jDenied' AS "jDenied";
  RETURN ref;
END $fn$;

-- New: "apply to all cases" for one default or active global role (super admin), checked against its preview. See the
-- header.
CREATE OR REPLACE FUNCTION public.et_global_role_apply(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_role uuid; v_ok boolean := true; v_plan jsonb;
  v_version bigint; v_cases int; v_people int; v_disabled int;
  o_msg int := -1; o_value text; o_version bigint;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    -- The preview's values, given back (a JSON number, or a string holding one: node-pg hands a bigint over as text).
    v_version := NULLIF(parameter->>'nVersion', '')::bigint;
    v_cases := NULLIF(parameter->>'nCases', '')::int;
    v_people := NULLIF(parameter->>'nPeople', '')::int;
    v_disabled := NULLIF(parameter->>'nPeopleDisabled', '')::int;
  EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN v_ok := false;
  END;

  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_role IS NULL OR v_version IS NULL OR v_cases IS NULL OR v_people IS NULL OR v_disabled IS NULL THEN
    o_value := 'Invalid request';
  -- One global change at a time, and no case seed or case role change meanwhile (they hold this key shared; B's
  -- role-level writes seed first, so they wait as well); gives up after about 2 s.
  ELSIF NOT public.et_global_roles_lock(true) THEN
    o_value := 'Roles are being updated, try again';
  ELSIF NOT EXISTS (SELECT 1 FROM public."RoleMaster" r
                     WHERE r."nRoleid" = v_role AND r."cRStatus" = 'A'
                       AND (r."nSrno" IS NOT NULL OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid"))) THEN
    o_value := 'Role not found';
  ELSE
    -- The change set, recomputed under the exclusive key (nothing that holds the key can change it before the commit),
    -- must still be what the screen showed.
    v_plan := public.et_global_role_plan(v_role);
    o_version := (v_plan->>'nVersion')::bigint;
    IF o_version IS DISTINCT FROM v_version OR (v_plan->>'nCases')::int IS DISTINCT FROM v_cases
       OR (v_plan->>'nPeople')::int IS DISTINCT FROM v_people OR (v_plan->>'nPeopleDisabled')::int IS DISTINCT FROM v_disabled THEN
      o_value := 'Changed since preview';
    ELSE
      -- 1. Every case it changes is marked seeded first, so no write below can leave a case "unseeded".
      INSERT INTO public."CaseRoleSeed" ("nCaseid")
        SELECT (e->>'nCaseid')::uuid FROM jsonb_array_elements(v_plan->'jCases') e
        ON CONFLICT ("nCaseid") DO NOTHING;
      -- 2. One statement over the change set: the role's rows in each case become exactly its template; its holders
      --    there (those in aUsers) follow module by module, as B's et_pm_update_modules does for a role toggle; the log
      --    row records, per case, what was changed and every UserPermission row removed and added (undo trail).
      WITH pc AS (SELECT x."nCaseid" AS cid, x."aDeny" AS deny, x."aAllow" AS allow, x."jRemoved" AS removed, x."jAdded" AS added
                    FROM jsonb_to_recordset(v_plan->'jCases') AS x("nCaseid" uuid, "aDeny" int[], "aAllow" int[], "jRemoved" jsonb, "jAdded" jsonb)),
           drp AS (DELETE FROM public."RolePermission" rp USING pc
                    WHERE rp."nCaseid" = pc.cid AND rp."nRoleid" = v_role AND rp."nPMid" = ANY (pc.allow)),
           irp AS (INSERT INTO public."RolePermission" ("nPMid", "cType", "nCaseid", "nRoleid", "dModifydt")
                   SELECT d, 'R', pc.cid, v_role, now() FROM pc CROSS JOIN LATERAL unnest(pc.deny) d),
           rmv AS (SELECT DISTINCT pc.cid, r."nUserid" AS uid, r."nPMid" AS pm
                     FROM pc CROSS JOIN LATERAL jsonb_to_recordset(pc.removed) AS r("nUserid" uuid, "nPMid" int)),
           dup AS (DELETE FROM public."UserPermission" up USING rmv
                    WHERE up."nCaseid" = rmv.cid AND up."nUserid" = rmv.uid AND up."nPMid" = rmv.pm
                    RETURNING up."nCaseid" AS cid, up."nUserid" AS uid, up."nPMid" AS pm, to_jsonb(up) AS j),
           iup AS (INSERT INTO public."UserPermission" AS ins ("nCaseid", "nPMid", "nUserid", "dCreateDt")
                   SELECT DISTINCT pc.cid, a."nPMid", a."nUserid", now()
                     FROM pc CROSS JOIN LATERAL jsonb_to_recordset(pc.added) AS a("nUserid" uuid, "nPMid" int)
                    WHERE NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                       WHERE up."nCaseid" = pc.cid AND up."nUserid" = a."nUserid" AND up."nPMid" = a."nPMid")
                   RETURNING ins."nCaseid" AS cid, ins."nUserid" AS uid, ins."nPMid" AS pm, to_jsonb(ins) AS j),
           -- Each deleted / inserted row whole (every column), so an undo can put back exactly what was there.
           dg AS (SELECT dup.cid, jsonb_agg(dup.j ORDER BY dup.uid, dup.pm) AS j FROM dup GROUP BY dup.cid),
           ig AS (SELECT iup.cid, jsonb_agg(iup.j ORDER BY iup.uid, iup.pm) AS j FROM iup GROUP BY iup.cid)
      INSERT INTO public."GlobalRoleLog" ("nRoleid", "cAction", "nMasterid", "jDetail")
        SELECT v_role, 'A', v_actor, jsonb_build_object(
                 'nCases', v_cases, 'nPeople', v_people, 'nPeopleDisabled', v_disabled, 'nSkipped', (v_plan->>'nSkipped')::int,
                 'jDenied', v_plan->'jDenied', 'nVersionBefore', v_version,
                 'jCases', COALESCE((SELECT jsonb_agg(jsonb_build_object(
                                              'nCaseid', e->'nCaseid', 'aDeny', e->'aDeny', 'aAllow', e->'aAllow',
                                              'aUsers', e->'aUsers', 'aSkipped', e->'aSkipped',
                                              'jRemoved', COALESCE(dg.j, '[]'::jsonb), 'jAdded', COALESCE(ig.j, '[]'::jsonb))
                                            ORDER BY e->>'nCaseid')
                                       FROM jsonb_array_elements(v_plan->'jCases') e
                                       LEFT JOIN dg ON dg.cid = (e->>'nCaseid')::uuid
                                       LEFT JOIN ig ON ig.cid = (e->>'nCaseid')::uuid), '[]'::jsonb))
      RETURNING "nLogid" INTO o_version;
      o_msg := 1;
      o_value := 'Applied';
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, v_role AS "nRoleid",
                      (v_plan->>'nCases')::int AS "nCases", (v_plan->>'nPeople')::int AS "nPeople",
                      (v_plan->>'nPeopleDisabled')::int AS "nPeopleDisabled", (v_plan->>'nSkipped')::int AS "nSkipped",
                      o_version AS "nVersion", v_plan->'jDenied' AS "jDenied";
  RETURN ref;
END $fn$;
COMMIT;
