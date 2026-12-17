-- 2026-12-10_case_role_catalogue.up.sql
--
-- Why
-- ---
-- Owner 2026-12-10 (case role flow of the Admin 3.0 redesign, the per-case version of 2026-12-09c's global role flow): a
-- Case Admin creates and edits the roles OF ONE CASE against the same catalogue of 185 permissions. This script adds the
-- storage and the database side of that flow: a role's values of the 169 new permissions in one case, a revision per role
-- and case, and three functions for the case admin page (detail, coverage, save). Nothing here enforces the new
-- permissions yet: the 16 legacy modules keep working exactly as today.
--
-- Design
-- ------
--   * The 16 catalogue rows that carry nPMid ARE the legacy modules. Their value for a role in a case is NOT stored here:
--     it stays the role's "RolePermission" rows in the case (et_role_denials: a case role's rows; a default or global
--     role's rows in a seeded case, else its template), written only through the existing case-level functions:
--     et_case_rolebuilder (create, rename) and et_pm_update_modules (one module of one role in one case; it seeds a
--     never-seeded case first through et_case_seed_default_roles, takes the case's keys and moves the holders' rows).
--     No function of this script writes "RolePermission", "UserPermission" or "RoleMaster" itself.
--   * "CaseRoleCatalogueGrant": a role's value of a NEW permission (a catalogue key whose nPMid IS NULL) in one case.
--     No case row = the role's global value ("RoleCatalogueGrant" of 2026-12-09c; no row there = off). A row is written
--     only when the value a save asks for differs from the value the role has in the case now; an unticked permission is
--     an update to bOn false, never a delete: no function of this script deletes a row.
--   * "CaseRoleRevision": one row per role and case saved through et_case_role_save: nRev (+1 on every save), who, when.
--   * Details (cPurpose, cAppliesTo, nBasedOnRoleid) live in 2026-12-09c's "RoleDetail" (one row per role). A case role
--     belongs to one case, so its row is its own: et_case_role_save writes it for a case custom role only. A default or
--     global role's details are the global ones; a case save never writes them (the page shows them read only).
--   * jOn of a role in a case (et_case_role_on): the catalogue keys, in nOrder, of the legacy modules et_role_denials does
--     not list for the role in the case, and of the new permissions whose case row is on, or (no case row) whose global
--     row is on.
--   * cVersion (text) = '<nRev of "CaseRoleRevision", or 0>.<md5 of the role's name and status, its et_role_denials in the
--     case and its jOn in the case>' (et_case_role_version). It moves on every existing write that changes the role in
--     the case (et_pm_update_modules and et_pm_reset_permission of the role, et_case_rolebuilder 'E' / 'D', the global
--     writers of 2026-12-04d and 2026-12-09c: a global rename, a template applied to the case, a global value of a new
--     permission the case follows) without any change to those writers, and on every save of this script (nRev). It does
--     not move when a never-seeded case is seeded (the seed writes the templates the role already read) nor on a change
--     of one person. Two states with the same content have the same version (harmless: nothing differs).
--   * Locks: et_case_role_save takes the keys of the existing case writers in their order, before it checks the role
--     and its version: the global key SHARED (et_global_roles_lock(false), gives up after about 2 s: 'Roles are being
--     updated, try again'), the case's key of et_case_rolebuilder, then the case's key of et_user_perm. The inner calls
--     take them again (re-entrant in the same transaction). So the version check, the calls and the upserts see no other
--     change of the case's roles. The two read functions take no lock.
--   * Who (the rule of CaseAdminMiddleware, which guards these routes in coreapi, never wider): a super admin
--     ("UserMaster"."isAdmin"), or a person with an ACTIVE Case Admin row in "TeamRelation" of THAT case (nRoleid =
--     8632ee5c-e854-411c-b83d-c21656ad39ac, cStatus 'A'). Each function checks it (et_case_role_allowed) and answers
--     'Not allowed' to anyone else and to a missing or malformed nMasterid. The case access limit is not checked here:
--     coreapi's CaseAccessInterceptor applies it to every case route.
--
-- What
-- ----
--   New tables (CREATE TABLE IF NOT EXISTS):
--     "CaseRoleCatalogueGrant" ("nCaseid" uuid NOT NULL, "nRoleid" uuid NOT NULL, "cKey" text NOT NULL,
--                               "bOn" boolean NOT NULL, "dUpdateDt" timestamp NOT NULL, PK ("nCaseid", "nRoleid", "cKey"))
--                               empty; rows only for keys whose nPMid IS NULL
--     "CaseRoleRevision"       ("nCaseid" uuid NOT NULL, "nRoleid" uuid NOT NULL, "nRev" int NOT NULL, "nUpdateid" uuid,
--                               "dUpdateDt" timestamp NOT NULL, PK ("nCaseid", "nRoleid"))   empty
--   New helper functions:
--     et_case_role_allowed(uuid actor, uuid case) boolean   the rule of "Who" above
--     et_case_role_on(uuid case, uuid role) text[]          jOn of the role in the case, in nOrder
--     et_case_role_version(uuid case, uuid role) text       cVersion of the role in the case
--   New functions (input: one json object; output: a refcursor):
--     et_case_role_detail(json, refcursor)    in { nMasterid, nCaseid, nRoleid }. One row { msg 1, value 'Detail',
--         nCaseid, nRoleid, cRole, bDefault (a default role), bCustom (a case role of this case), nBaseRoleid
--         (et_role_base), cPurpose, cAppliesTo, nBasedOnRoleid ("RoleDetail"), jOn (jsonb array, et_case_role_on),
--         jRoleOn (the global on-list of a default or global role, as et_global_role_detail's jOn: its template and its
--         "RoleCatalogueGrant" rows that are on; NULL for a case role), cVersion }. Refusals, in this order: Not allowed;
--         Invalid request (nCaseid or nRoleid missing or malformed, or no such case); Role not found (not valid in the
--         case: et_role_valid_for_case). A refusal row has the same keys, all but msg, value, nCaseid and nRoleid NULL.
--     et_case_role_coverage(json, refcursor)  in { nMasterid, nCaseid }. Rows { nRoleid, cHeading, nOn int } for every
--         role valid in the case (the five defaults, the active global roles, the case's active roles): one row per
--         heading with at least one permission on (as jOn above); defaults first by nSrno, then by name. Refusal: one row
--         { msg -1, value 'Not allowed' } (also for a missing, malformed or unknown case).
--     et_case_role_save(json, refcursor)      in { nMasterid, nCaseid, nRoleid (edit) | null (create), cRole,
--         nBasedOnRoleid (create only; null = Blank), jOn (JSON array of cKey, or a JSON string holding one), cPurpose,
--         cAppliesTo, cVersion (edit) }. One row { msg, value, nRoleid, cVersion }; value 'Saved' (nRoleid = the role,
--         cVersion its new version). Refusals, checked in this order, nothing written: Not allowed; Invalid request
--         (nCaseid missing, malformed or no such case, nRoleid or nBasedOnRoleid malformed, jOn not an array of text,
--         cAppliesTo not one of the four or missing on create, cPurpose longer than 200 characters after trimming,
--         cVersion missing on edit); Unknown permission (a jOn key not in the catalogue); Roles are being updated, try
--         again; Role not found (edit of a role not valid in the case); Changed since you opened it (edit, cVersion
--         differs; the row carries the current cVersion); then what et_case_rolebuilder / et_pm_update_modules refuse
--         (Name required, Name too long, Name already used, Copy source not found, ...). A refusal row: nRoleid = the
--         nRoleid sent (NULL on create), cVersion NULL except for 'Changed since you opened it'.
--         Create: et_case_rolebuilder 'N' (cRole, nCopyRoleid = nBasedOnRoleid or Default User for Blank: the new case
--         role copies that role's denials in the case and its base), then the modules below, the new permissions below,
--         "RoleDetail" and "CaseRoleRevision". Edit: et_case_rolebuilder 'E' when a case role of this case is given
--         another cRole (a default or global role's name is never changed here; cRole is ignored for them), then the
--         same steps. Modules: et_pm_update_modules once per catalogue module whose value differs from jOn (bValue true =
--         allowed); and, on a create from Blank only, once per module the catalogue does not list that the new role does
--         not deny yet (denied: the page never shows such a module, so a Blank role never gets it). On any other save a
--         module the catalogue does not list keeps its value. New permissions: INSERT ... ON CONFLICT DO UPDATE of the
--         keys whose value differs from the role's value in the case. "RoleDetail" (case role of this case only):
--         cPurpose trimmed ('' = NULL), cAppliesTo (an edit that sends none keeps the stored one), nBasedOnRoleid on
--         create only, nRev + 1, nUpdateid = nMasterid. All of it in ONE BEGIN ... EXCEPTION block: a refusal of an
--         inner call raises, the block is rolled back and the save answers that refusal with nothing written.
--   Nothing else: no existing function is replaced, no existing table or row is touched by this script.
--
-- Rows
-- ----
-- This script creates two empty tables and six functions. No INSERT, DELETE, UPDATE, TRUNCATE, DROP or ALTER of anything
-- that exists. At run time only et_case_role_save writes: through et_case_rolebuilder / et_pm_update_modules exactly what
-- they write today (see 2026-12-04d_global_roles.up.sql and 2026-12-08d_team_permission_override.up.sql, including the
-- row removals et_pm_update_modules makes when it allows a module), then INSERT ... ON CONFLICT DO UPDATE of
-- "CaseRoleCatalogueGrant" (only keys whose value changes), "RoleDetail" (case roles only) and "CaseRoleRevision".
-- No function of this script deletes a row.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-09c_role_catalogue first ("PermissionCatalogue", "RoleCatalogueGrant", "RoleDetail" and its
--     et_global_role_detail) and the bodies below of 2026-12-04d and 2026-12-08d.
--   * On a first run (none of the six functions exists) neither table may exist: a leftover table (a half-done manual
--     run, someone else's table) is not adopted; the script stops instead.
--   * After loading, every new function must hold this script's own body; otherwise the transaction stops and nothing
--     is kept.
--   * coreapi routes (not part of this script): et_case_role_detail and et_case_role_coverage only read and are served
--     on GET; et_case_role_save writes and is POST only. All three sit behind CaseAdminMiddleware.
--   * Test: 2026-12-10_case_role_catalogue.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10_case_role_catalogue.down.sql (drops the six functions and the two tables: DESTRUCTIVE once
--     case roles were saved, see that file).
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes live bodies as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), looked up
-- by exact signature, and runs only when
--   the bodies it calls or whose meaning it repeats hold these hashes (the latest migration that wrote each in brackets):
--     et_role_valid_for_case(uuid, uuid)        4884c915bfd50f6de4b11036058e0416   (2026-12-04d)
--     et_role_base(uuid)                        b67b22c48ddead4c5b698c42e95048bf   (2026-12-04d)
--     et_role_denials(uuid, uuid)               05e7521bb7c8346e63084500f0922072   (2026-12-04d)
--     et_role_template(uuid)                    a3e235caae07cbdee58562448c74d1f0   (2026-12-04d)
--     et_case_seeded(uuid)                      b6b54c776bae7807244a5e00377a4ff5   (2026-12-04d)
--     et_case_seed_default_roles(uuid)          1966d79c9177a33df850a150c9c643e2   (2026-12-04d)
--     et_global_roles_lock(boolean)             861a75274116d9cf0f55d29b92abb11b   (2026-12-04d)
--     et_case_rolebuilder(json, refcursor)      4b229368460624227e1643c5971fbdf8   (2026-12-04d)
--     et_pm_update_modules(json, refcursor)     e77d529a5e40ee21fd4f201d22983ca1   (2026-12-08d)
--     et_global_role_detail(json, refcursor)    5e6b1d995a244c97fde0b658ace81d28   (2026-12-09c)
--   and every function it creates is missing (first run) or this script's own body (a second run changes nothing):
--     et_case_role_allowed(uuid, uuid)          751f46f7296a84d8d8f1bd5bcddd9c30
--     et_case_role_on(uuid, uuid)               b71584057d2f82b1480a9674e97d7f79
--     et_case_role_version(uuid, uuid)          a3b1450e15b8d49258f06d3d250843bd
--     et_case_role_detail(json, refcursor)      5321440fbad05805b34373c42a8dfb4b
--     et_case_role_coverage(json, refcursor)    175920eb0d7a43d8e5d5da63365729d4
--     et_case_role_save(json, refcursor)        092c6a34fbdb46aadddf077b52eb139c
-- Anything else stops with "Drift" and nothing is changed.
-- Read-only check before applying (state must be 'matches' for the first ten rows and 'missing' for the others on a first
-- run):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.h THEN 'matches' ELSE 'differs' END AS state
--     FROM (VALUES ('et_role_valid_for_case(uuid, uuid)', '4884c915bfd50f6de4b11036058e0416'),
--                  ('et_role_base(uuid)', 'b67b22c48ddead4c5b698c42e95048bf'),
--                  ('et_role_denials(uuid, uuid)', '05e7521bb7c8346e63084500f0922072'),
--                  ('et_role_template(uuid)', 'a3e235caae07cbdee58562448c74d1f0'),
--                  ('et_case_seeded(uuid)', 'b6b54c776bae7807244a5e00377a4ff5'),
--                  ('et_case_seed_default_roles(uuid)', '1966d79c9177a33df850a150c9c643e2'),
--                  ('et_global_roles_lock(boolean)', '861a75274116d9cf0f55d29b92abb11b'),
--                  ('et_case_rolebuilder(json, refcursor)', '4b229368460624227e1643c5971fbdf8'),
--                  ('et_pm_update_modules(json, refcursor)', 'e77d529a5e40ee21fd4f201d22983ca1'),
--                  ('et_global_role_detail(json, refcursor)', '5e6b1d995a244c97fde0b658ace81d28'),
--                  ('et_case_role_allowed(uuid, uuid)', '751f46f7296a84d8d8f1bd5bcddd9c30'),
--                  ('et_case_role_on(uuid, uuid)', 'b71584057d2f82b1480a9674e97d7f79'),
--                  ('et_case_role_version(uuid, uuid)', 'a3b1450e15b8d49258f06d3d250843bd'),
--                  ('et_case_role_detail(json, refcursor)', '5321440fbad05805b34373c42a8dfb4b'),
--                  ('et_case_role_coverage(json, refcursor)', '175920eb0d7a43d8e5d5da63365729d4'),
--                  ('et_case_role_save(json, refcursor)', '092c6a34fbdb46aadddf077b52eb139c')) v(fn, h)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- and, on a first run, no table of these names may exist yet while 2026-12-09c's do (first two columns NULL, the others
-- not NULL):
--   SELECT to_regclass('public."CaseRoleCatalogueGrant"'), to_regclass('public."CaseRoleRevision"'),
--          to_regclass('public."PermissionCatalogue"'), to_regclass('public."RoleCatalogueGrant"'), to_regclass('public."RoleDetail"');
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10_case_role_catalogue.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case role catalogue migration';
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
              (1,  'et_role_valid_for_case(uuid, uuid)',      '4884c915bfd50f6de4b11036058e0416'),
              (2,  'et_role_base(uuid)',                      'b67b22c48ddead4c5b698c42e95048bf'),
              (3,  'et_role_denials(uuid, uuid)',             '05e7521bb7c8346e63084500f0922072'),
              (4,  'et_role_template(uuid)',                  'a3e235caae07cbdee58562448c74d1f0'),
              (5,  'et_case_seeded(uuid)',                    'b6b54c776bae7807244a5e00377a4ff5'),
              (6,  'et_case_seed_default_roles(uuid)',        '1966d79c9177a33df850a150c9c643e2'),
              (7,  'et_global_roles_lock(boolean)',           '861a75274116d9cf0f55d29b92abb11b'),
              (8,  'et_case_rolebuilder(json, refcursor)',    '4b229368460624227e1643c5971fbdf8'),
              (9,  'et_pm_update_modules(json, refcursor)',   'e77d529a5e40ee21fd4f201d22983ca1'),
              (10, 'et_global_role_detail(json, refcursor)',  '5e6b1d995a244c97fde0b658ace81d28')
            ) t(n, fn, prev)) v
   WHERE v.live IS NULL OR v.live <> v.prev;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body the migration named in the header left); nothing was changed', bad;
  END IF;
  SELECT string_agg(v.fn || ' has md5 ' || v.live, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (11, 'et_case_role_allowed(uuid, uuid)',        '751f46f7296a84d8d8f1bd5bcddd9c30'),
              (12, 'et_case_role_on(uuid, uuid)',             'b71584057d2f82b1480a9674e97d7f79'),
              (13, 'et_case_role_version(uuid, uuid)',        'a3b1450e15b8d49258f06d3d250843bd'),
              (14, 'et_case_role_detail(json, refcursor)',    '5321440fbad05805b34373c42a8dfb4b'),
              (15, 'et_case_role_coverage(json, refcursor)',  '175920eb0d7a43d8e5d5da63365729d4'),
              (16, 'et_case_role_save(json, refcursor)',      '092c6a34fbdb46aadddf077b52eb139c')
            ) t(n, fn, own)) v
   WHERE v.live IS NOT NULL AND v.live <> v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (a function this script creates already exists with another body, see the header); nothing was changed', bad;
  END IF;
  -- 2026-12-09c first: its three tables must exist.
  SELECT string_agg(t, ', ') INTO bad FROM unnest(ARRAY['PermissionCatalogue', 'RoleCatalogueGrant', 'RoleDetail']) t
   WHERE to_regclass(format('public.%I', t)) IS NULL;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Table % does not exist: this script needs 2026-12-09c_role_catalogue first, see the header; nothing was changed', bad;
  END IF;
  -- First run (none of the six functions exists yet): neither table may exist either.
  IF NOT EXISTS (SELECT 1 FROM unnest(ARRAY['et_case_role_allowed(uuid, uuid)', 'et_case_role_on(uuid, uuid)',
                                            'et_case_role_version(uuid, uuid)', 'et_case_role_detail(json, refcursor)',
                                            'et_case_role_coverage(json, refcursor)', 'et_case_role_save(json, refcursor)']) s
                  WHERE to_regprocedure('public.' || s) IS NOT NULL) THEN
    SELECT string_agg(t, ', ') INTO bad FROM unnest(ARRAY['CaseRoleCatalogueGrant', 'CaseRoleRevision']) t
     WHERE to_regclass(format('public.%I', t)) IS NOT NULL;
    IF bad IS NOT NULL THEN
      RAISE EXCEPTION 'Table % already exists while none of this script''s functions does (a half-done run or someone else''s table, see the header); nothing was changed', bad;
    END IF;
  END IF;
END $$;

-- A role's value of a new permission (a catalogue key whose nPMid IS NULL) in one case. No row = the global value.
CREATE TABLE IF NOT EXISTS public."CaseRoleCatalogueGrant" (
  "nCaseid" uuid NOT NULL, "nRoleid" uuid NOT NULL, "cKey" text NOT NULL, "bOn" boolean NOT NULL,
  "dUpdateDt" timestamp NOT NULL,
  PRIMARY KEY ("nCaseid", "nRoleid", "cKey"));
-- One row per role and case saved through et_case_role_save: its revision.
CREATE TABLE IF NOT EXISTS public."CaseRoleRevision" (
  "nCaseid" uuid NOT NULL, "nRoleid" uuid NOT NULL, "nRev" int NOT NULL, "nUpdateid" uuid, "dUpdateDt" timestamp NOT NULL,
  PRIMARY KEY ("nCaseid", "nRoleid"));

-- New: who may use the case role functions (the rule of CaseAdminMiddleware). See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_allowed(p_actor uuid, p_case uuid)
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT p_actor IS NOT NULL
     AND (EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_actor AND u."isAdmin")
          OR (p_case IS NOT NULL
              AND EXISTS (SELECT 1 FROM public."TeamRelation" t
                           WHERE t."nCaseid" = p_case AND t."nUserid" = p_actor
                             AND t."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid AND t."cStatus" = 'A')));
$fn$;

-- New: the catalogue keys that are on for a role in a case, in catalogue order. See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_on(p_case uuid, p_role uuid)
RETURNS text[] LANGUAGE sql STABLE AS $fn$
  WITH den AS (SELECT d."nPMid" FROM public.et_role_denials(p_case, p_role) d)
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}'::text[])
    FROM public."PermissionCatalogue" c
    LEFT JOIN public."CaseRoleCatalogueGrant" k ON k."nCaseid" = p_case AND k."nRoleid" = p_role AND k."cKey" = c."cKey"
    LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = p_role AND g."cKey" = c."cKey"
   WHERE CASE WHEN c."nPMid" IS NOT NULL THEN NOT EXISTS (SELECT 1 FROM den WHERE den."nPMid" = c."nPMid")
              ELSE COALESCE(k."bOn", g."bOn", false) END;
$fn$;

-- New: the version of a role in a case. See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_version(p_case uuid, p_role uuid)
RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE((SELECT v."nRev" FROM public."CaseRoleRevision" v WHERE v."nCaseid" = p_case AND v."nRoleid" = p_role), 0)::text
      || '.' || md5(concat_ws('|',
           (SELECT r."cRole"::text || ':' || COALESCE(r."cRStatus"::text, '') FROM public."RoleMaster" r WHERE r."nRoleid" = p_role),
           (SELECT COALESCE(string_agg(d."nPMid"::text, ',' ORDER BY d."nPMid"), '') FROM public.et_role_denials(p_case, p_role) d),
           array_to_string(public.et_case_role_on(p_case, p_role), ',')));
$fn$;

-- New: one role of a case as the case's role page shows it. See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_detail(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_role uuid; v_ok boolean := true; v_custom boolean; v_tpl int[];
  o_value text;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; v_ok := false;
  END;
  BEGIN
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_role := NULL; v_ok := false;
  END;

  IF NOT public.et_case_role_allowed(v_actor, v_case) THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_case IS NULL OR v_role IS NULL
        OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case) THEN
    o_value := 'Invalid request';
  ELSIF NOT public.et_role_valid_for_case(v_role, v_case) THEN
    o_value := 'Role not found';
  END IF;
  IF o_value IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, o_value AS value, v_case AS "nCaseid", v_role AS "nRoleid", NULL::text AS "cRole",
                        NULL::boolean AS "bDefault", NULL::boolean AS "bCustom", NULL::uuid AS "nBaseRoleid",
                        NULL::text AS "cPurpose", NULL::text AS "cAppliesTo", NULL::uuid AS "nBasedOnRoleid",
                        NULL::jsonb AS "jOn", NULL::jsonb AS "jRoleOn", NULL::text AS "cVersion";
    RETURN ref;
  END IF;

  v_custom := EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = v_role AND cr."nCaseid" = v_case);
  IF NOT v_custom THEN
    v_tpl := public.et_role_template(v_role);
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, 'Detail'::text AS value, v_case AS "nCaseid", r."nRoleid", r."cRole"::text AS "cRole",
           (r."nSrno" IS NOT NULL) AS "bDefault", v_custom AS "bCustom", public.et_role_base(r."nRoleid") AS "nBaseRoleid",
           d."cPurpose", d."cAppliesTo", d."nBasedOnRoleid",
           to_jsonb(public.et_case_role_on(v_case, r."nRoleid")) AS "jOn",
           -- A default or global role: its global on-list (its template and its global rows that are on), in catalogue
           -- order, as the global role page shows it. A case role has none.
           CASE WHEN v_custom THEN NULL::jsonb
                ELSE (SELECT COALESCE(jsonb_agg(c."cKey" ORDER BY c."nOrder"), '[]'::jsonb)
                        FROM public."PermissionCatalogue" c
                       WHERE (c."nPMid" IS NOT NULL AND NOT (c."nPMid" = ANY (v_tpl)))
                          OR (c."nPMid" IS NULL AND EXISTS (SELECT 1 FROM public."RoleCatalogueGrant" g
                                                             WHERE g."nRoleid" = r."nRoleid" AND g."cKey" = c."cKey" AND g."bOn")))
           END AS "jRoleOn",
           public.et_case_role_version(v_case, r."nRoleid") AS "cVersion"
      FROM public."RoleMaster" r
      LEFT JOIN public."RoleDetail" d ON d."nRoleid" = r."nRoleid"
     WHERE r."nRoleid" = v_role;
  RETURN ref;
END $fn$;

-- New: per role of a case and heading, how many permissions are on. See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_coverage(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid; v_case uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_case := NULL;
  END;
  IF v_case IS NULL OR NOT public.et_case_role_allowed(v_actor, v_case)
     OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    WITH roles AS (SELECT r."nRoleid" AS id, r."cRole", r."nSrno"
                     FROM public."RoleMaster" r
                    WHERE (r."nSrno" IS NOT NULL
                           OR EXISTS (SELECT 1 FROM public."GlobalRole" g WHERE g."nRoleid" = r."nRoleid")
                           OR EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = r."nRoleid" AND cr."nCaseid" = v_case))
                      AND public.et_role_valid_for_case(r."nRoleid", v_case)),
         onk AS (SELECT roles.id, k.key FROM roles CROSS JOIN LATERAL unnest(public.et_case_role_on(v_case, roles.id)) k(key))
    SELECT onk.id AS "nRoleid", c."cHeading", count(*)::int AS "nOn"
      FROM onk
      JOIN public."PermissionCatalogue" c ON c."cKey" = onk.key
      JOIN roles ON roles.id = onk.id
     GROUP BY onk.id, roles."nSrno", roles."cRole", c."cHeading"
     ORDER BY roles."nSrno" NULLS LAST, roles."cRole", onk.id, min(c."nOrder");
  RETURN ref;
END $fn$;

-- New: create or edit a role of a case against the catalogue. See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_save(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_role uuid; v_based uuid; v_ok boolean := true; v_create boolean; v_custom boolean;
  v_name text := regexp_replace(parameter->>'cRole', '^\s+|\s+$', '', 'g');
  v_purpose text := NULLIF(regexp_replace(COALESCE(parameter->>'cPurpose', ''), '^\s+|\s+$', '', 'g'), '');
  v_applies text := parameter->>'cAppliesTo';
  v_given text := NULLIF(parameter->>'cVersion', '');
  v_raw jsonb := (parameter::jsonb)->'jOn';
  v_on text[]; v_pm int[]; v_val boolean[]; i int; v_cur refcursor; v_row record;
  o_value text; o_version text;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  BEGIN
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_case := NULL; v_ok := false;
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

  IF NOT public.et_case_role_allowed(v_actor, v_case) THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_case IS NULL
        OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case)
        OR (v_create AND v_applies IS NULL)
        OR (v_applies IS NOT NULL AND v_applies NOT IN ('sessions', 'case', 'party', 'teams'))
        OR COALESCE(length(v_purpose), 0) > 200
        OR (NOT v_create AND v_given IS NULL) THEN
    o_value := 'Invalid request';
  ELSIF EXISTS (SELECT 1 FROM unnest(v_on) k WHERE NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = k)) THEN
    o_value := 'Unknown permission';
  -- The keys of the existing case writers, in their order (et_pm_update_modules: the global key shared through the
  -- seed, the case's key, then et_user_perm's), held until the end of the transaction: the role and its version read
  -- below cannot move before the commit. The inner calls take them again (re-entrant).
  ELSIF NOT public.et_global_roles_lock(false) THEN
    o_value := 'Roles are being updated, try again';
  ELSE
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    IF NOT v_create AND NOT public.et_role_valid_for_case(v_role, v_case) THEN
      o_value := 'Role not found';
    ELSIF NOT v_create THEN
      o_version := public.et_case_role_version(v_case, v_role);
      IF o_version IS DISTINCT FROM v_given THEN
        o_value := 'Changed since you opened it';
      ELSE
        o_version := NULL;
      END IF;
    END IF;
  END IF;

  IF o_value IS NULL THEN
    -- The calls and the upserts in one block: a refusal of a call raises 'ETRS1', the block is rolled back and the save
    -- answers that refusal; nothing is written.
    BEGIN
      IF v_create THEN
        v_cur := 'et_case_role_save_build';
        PERFORM public.et_case_rolebuilder(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'permission', 'N',
                  'cRole', COALESCE(v_name, ''),
                  'nCopyRoleid', COALESCE(v_based, 'acbac68b-0921-457d-8a6a-543197cfa312'::uuid))::json, v_cur);
        FETCH v_cur INTO v_row;
        CLOSE v_cur;
        IF v_row.msg IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
        END IF;
        v_role := v_row."nRoleid";
        v_custom := true;
      ELSE
        v_custom := EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = v_role AND cr."nCaseid" = v_case);
        -- A case role of this case given another name: renamed by the builder. A default or global role's name is
        -- never changed here.
        IF v_custom AND v_name IS NOT NULL
           AND v_name IS DISTINCT FROM (SELECT r."cRole"::text FROM public."RoleMaster" r WHERE r."nRoleid" = v_role) THEN
          v_cur := 'et_case_role_save_build';
          PERFORM public.et_case_rolebuilder(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'permission', 'E',
                    'nRoleid', v_role, 'cRole', v_name)::json, v_cur);
          FETCH v_cur INTO v_row;
          CLOSE v_cur;
          IF v_row.msg IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
          END IF;
        END IF;
      END IF;

      -- The legacy modules to change (bValue true = allowed): each catalogue module whose value in the case differs from
      -- jOn; on a create from Blank also each module the catalogue does not list that the new role does not deny yet.
      SELECT COALESCE(array_agg(x.m ORDER BY x.m), '{}'::int[]), COALESCE(array_agg(x.v ORDER BY x.m), '{}'::boolean[])
        INTO v_pm, v_val
        FROM (SELECT c."nPMid" AS m, (c."cKey" = ANY (v_on)) AS v
                FROM public."PermissionCatalogue" c
               WHERE c."nPMid" IS NOT NULL
                 AND (c."cKey" = ANY (v_on)) = EXISTS (SELECT 1 FROM public.et_role_denials(v_case, v_role) d WHERE d."nPMid" = c."nPMid")
              UNION
              SELECT pm."nPMid", false
                FROM public."PermissionModule" pm
               WHERE v_create AND v_based IS NULL AND pm."nPMid" IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."nPMid" = pm."nPMid")
                 AND NOT EXISTS (SELECT 1 FROM public.et_role_denials(v_case, v_role) d WHERE d."nPMid" = pm."nPMid")) x;
      FOR i IN 1 .. COALESCE(array_length(v_pm, 1), 0) LOOP
        v_cur := 'et_case_role_save_module';
        PERFORM public.et_pm_update_modules(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'nRoleid', v_role,
                  'nPMid', v_pm[i], 'bValue', v_val[i])::json, v_cur);
        FETCH v_cur INTO v_row;
        CLOSE v_cur;
        IF v_row.msg IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not saved');
        END IF;
      END LOOP;

      -- The new permissions: only the keys whose value in the case changes (no case row = the global value, no global
      -- row = off).
      INSERT INTO public."CaseRoleCatalogueGrant" AS k ("nCaseid", "nRoleid", "cKey", "bOn", "dUpdateDt")
      SELECT v_case, v_role, c."cKey", c."cKey" = ANY (v_on), now()
        FROM public."PermissionCatalogue" c
        LEFT JOIN public."CaseRoleCatalogueGrant" x ON x."nCaseid" = v_case AND x."nRoleid" = v_role AND x."cKey" = c."cKey"
        LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = v_role AND g."cKey" = c."cKey"
       WHERE c."nPMid" IS NULL
         AND (c."cKey" = ANY (v_on)) IS DISTINCT FROM COALESCE(x."bOn", g."bOn", false)
      ON CONFLICT ("nCaseid", "nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "dUpdateDt" = EXCLUDED."dUpdateDt";

      -- The details of a case role of this case (a default or global role keeps its global details).
      IF v_custom THEN
        INSERT INTO public."RoleDetail" AS d ("nRoleid", "cPurpose", "cAppliesTo", "nBasedOnRoleid", "nRev", "nUpdateid", "dUpdateDt")
        VALUES (v_role, v_purpose, v_applies, CASE WHEN v_create THEN v_based END, 1, v_actor, now())
        ON CONFLICT ("nRoleid") DO UPDATE SET "cPurpose" = EXCLUDED."cPurpose",
               "cAppliesTo" = COALESCE(EXCLUDED."cAppliesTo", d."cAppliesTo"),
               "nRev" = d."nRev" + 1, "nUpdateid" = EXCLUDED."nUpdateid", "dUpdateDt" = EXCLUDED."dUpdateDt";
      END IF;

      INSERT INTO public."CaseRoleRevision" AS v ("nCaseid", "nRoleid", "nRev", "nUpdateid", "dUpdateDt")
      VALUES (v_case, v_role, 1, v_actor, now())
      ON CONFLICT ("nCaseid", "nRoleid") DO UPDATE SET "nRev" = v."nRev" + 1, "nUpdateid" = EXCLUDED."nUpdateid",
             "dUpdateDt" = EXCLUDED."dUpdateDt";
    EXCEPTION WHEN SQLSTATE 'ETRS1' THEN
      o_value := SQLERRM;
      IF v_create THEN
        v_role := NULL;
      END IF;
    END;
  END IF;

  IF o_value IS NULL THEN
    o_version := public.et_case_role_version(v_case, v_role);
  END IF;
  OPEN ref FOR SELECT CASE WHEN o_value IS NULL THEN 1 ELSE -1 END AS msg, COALESCE(o_value, 'Saved') AS value,
                      v_role AS "nRoleid", o_version AS "cVersion";
  RETURN ref;
END $fn$;

-- The bodies just loaded must be this script's own (a changed file stops here and nothing is kept).
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(v.fn || ' has md5 ' || COALESCE(v.live, 'none'), '; ' ORDER BY v.fn)
    INTO bad
    FROM (SELECT t.fn, t.own,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              ('et_case_role_allowed(uuid, uuid)',        '751f46f7296a84d8d8f1bd5bcddd9c30'),
              ('et_case_role_on(uuid, uuid)',             'b71584057d2f82b1480a9674e97d7f79'),
              ('et_case_role_version(uuid, uuid)',        'a3b1450e15b8d49258f06d3d250843bd'),
              ('et_case_role_detail(json, refcursor)',    '5321440fbad05805b34373c42a8dfb4b'),
              ('et_case_role_coverage(json, refcursor)',  '175920eb0d7a43d8e5d5da63365729d4'),
              ('et_case_role_save(json, refcursor)',      '092c6a34fbdb46aadddf077b52eb139c')
            ) t(fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Hash check: % after loading (expected this script''s own bodies, see the header); nothing was changed', bad;
  END IF;
END $$;

COMMIT;
