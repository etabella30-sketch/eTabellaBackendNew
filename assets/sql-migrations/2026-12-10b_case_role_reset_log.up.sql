-- 2026-12-10b_case_role_reset_log.up.sql
--
-- Why
-- ---
-- Owner 2026-12-10 (addendum 2026-12-10b of the case role flow, docs/superpowers/specs/2026-12-10-case-role-flow-design.md):
-- "Reset to default" on a case's role page must cover all 185 permissions, not only the 16 legacy modules today's Reset
-- button (permission/resetpermission -> et_pm_reset_permission) resets; and every case role save and reset must be
-- logged. This script adds a "follow global" mark to the case values of 2026-12-10, the log, one new function
-- (et_case_role_reset, served by coreapi as POST permission/caserole/reset) and replaces two of 2026-12-10's own
-- functions so that they read the mark (et_case_role_on) and write the log (et_case_role_save).
--
-- Design
-- ------
--   * The mark: "CaseRoleCatalogueGrant"."bFollow" (boolean, NOT NULL, default false). A marked row stays in the table
--     but is read as no row: the role's value of that key in the case is its global value ("RoleCatalogueGrant"; no row
--     there = off), so the role follows later global changes again. Every reader goes through et_case_role_on (detail,
--     coverage, version and save), which is the only reader replaced here: et_case_role_detail, et_case_role_coverage
--     and et_case_role_version keep their 2026-12-10 bodies and so agree on the rule. A later save that sets a key to a
--     value other than the one the role has in the case now writes that row with bFollow false (the mark goes with the
--     new value); a key the save leaves at its current value keeps its row as it is (a marked row keeps following).
--   * et_case_role_reset(json, refcursor), in { nMasterid, nCaseid, nRoleid }. Refusals, in this order, nothing
--     written: Not allowed (et_case_role_allowed, as every case role function); Invalid request (nCaseid or nRoleid
--     missing or malformed, no such case); Roles are being updated, try again (the global key, shared, as
--     et_case_role_save); Role not found (et_role_valid_for_case); then what et_pm_reset_permission refuses. Under the
--     locks of et_case_role_save (the global key SHARED, then the case's key of et_case_rolebuilder, then the case's key
--     of et_user_perm; the inner call takes them again, re-entrant), in ONE BEGIN ... EXCEPTION block:
--       1. one call of the existing et_pm_reset_permission({ nMasterid, nCaseid, nRoleid }), unchanged: the 16 coded
--          permissions exactly as today's Reset button (it seeds a never-seeded case first; it resets the role's
--          "RolePermission" rows in the case to the template of the role, or of its base for a case role, rewrites its
--          holders' "UserPermission" rows and lays their individual and team changes on top again);
--       2. the 169 new permissions: a default or global role: every "CaseRoleCatalogueGrant" row of the role in the case
--          is marked (bFollow true; the row and its bOn stay); a custom role of the case: each new key gets an explicit
--          row with the global value of its base (et_role_base; no global row = off), unmarked (it does not follow the
--          base afterwards: a case role has no global values of its own);
--       3. "CaseRoleRevision" + 1 (so cVersion always moves and a page opened before the reset is refused with
--          'Changed since you opened it'), and one "CaseRoleLog" row 'reset' (even when nothing changed).
--     A refusal of the inner call raises, the block is rolled back, and the reset answers that refusal: nothing is
--     written. Answer: one row { msg, value, nRoleid, cVersion }: msg 1, value 'Reset', nRoleid the role, cVersion
--     its new version (et_case_role_version); a refusal: msg -1, the refusal, nRoleid as sent (NULL when missing or
--     malformed), cVersion NULL.
--   * "CaseRoleLog": append only, one row per successful et_case_role_save and et_case_role_reset. cAction 'create'
--     (a save that created a case role), 'save' (a save of an existing role), 'reset'. jAdded / jRemoved: the keys (all
--     185 kinds) whose value went on / off, the difference of et_case_role_on before and after, each a jsonb array in
--     catalogue order. cRole: the role's name after the change. A save that changes no value writes no row, unless it
--     renames a case role or changes its purpose or applies-to (then a row with empty lists); the name, purpose and
--     applies-to a save sends for a default or global role are ignored (2026-12-10) and so never logged. A refused save
--     or reset writes nothing. No function updates a log row or removes one.
--
-- What
-- ----
--   ALTER TABLE "CaseRoleCatalogueGrant" ADD COLUMN IF NOT EXISTS "bFollow" boolean NOT NULL DEFAULT false: the ONE
--     ALTER of this script, and safe: it only adds a column (no row is changed: every existing row reads false = not
--     marked = exactly what it meant before), with a constant default (PostgreSQL 11 or later stores it in the catalog:
--     no table rewrite; the ACCESS EXCLUSIVE lock is held for a moment only, lock_timeout 5s), on this feature's own
--     table (2026-12-10_case_role_catalogue; no function outside this feature reads or writes it).
--   New table (CREATE TABLE IF NOT EXISTS), empty:
--     "CaseRoleLog" ("nLogid" bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, "nCaseid" uuid NOT NULL,
--                    "nRoleid" uuid NOT NULL, "cRole" text, "cAction" text NOT NULL ('create' | 'save' | 'reset'),
--                    "jAdded" jsonb NOT NULL (array), "jRemoved" jsonb NOT NULL (array), "nUpdateid" uuid,
--                    "dUpdateDt" timestamp NOT NULL), index ("nCaseid", "nRoleid", "nLogid")
--   Replaced (2026-12-10 bodies -> this script's, nothing else of them changes):
--     et_case_role_on(uuid, uuid)            a marked case row reads as no row
--     et_case_role_save(json, refcursor)     the upsert reads a marked row as no row and clears the mark of the rows it
--                                            writes; one "CaseRoleLog" row (see Design); otherwise as 2026-12-10
--   New:
--     et_case_role_reset(json, refcursor)    see Design
--   Kept: et_case_role_allowed, et_case_role_version, et_case_role_detail, et_case_role_coverage (2026-12-10 bodies) and
--   every other function. The old route permission/resetpermission and et_pm_reset_permission stay as they are.
--
-- Rows
-- ----
-- Loading this script writes no row: one column added (above), one empty table, three function bodies. At run time:
-- et_case_role_save writes what it wrote in 2026-12-10, its upsert also sets "bFollow" false on the rows it writes, plus
-- an INSERT into "CaseRoleLog". et_case_role_reset writes through et_pm_reset_permission exactly what today's Reset
-- writes (including that function's own row removals in "RolePermission" / "UserPermission": unchanged, not part of
-- this script), then "CaseRoleCatalogueGrant" (UPDATE of "bFollow" to true, or INSERT ... ON CONFLICT DO UPDATE of the
-- explicit rows), "CaseRoleRevision" (INSERT ... ON CONFLICT DO UPDATE) and an INSERT into "CaseRoleLog". No function of
-- this script removes a row.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-10_case_role_catalogue first, and the bodies below.
--   * First run: et_case_role_on and et_case_role_save hold their 2026-12-10 bodies, et_case_role_reset does not exist,
--     "CaseRoleCatalogueGrant" has no column "bFollow" and no table "CaseRoleLog" exists. Second run: the three functions
--     hold this script's bodies, the column and the table exist; it changes nothing. Anything else stops with "Drift"
--     (a leftover column or table is not adopted).
--   * After loading, the three functions must hold this script's own bodies; otherwise the transaction stops and nothing
--     is kept.
--   * coreapi route (not part of this script): POST permission/caserole/reset behind JwtMiddleware and
--     CaseAdminMiddleware, as POST permission/caserole/save.
--   * Test: 2026-12-10b_case_role_reset_log.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10b_case_role_reset_log.down.sql (DESTRUCTIVE once a log row or a mark exists, see that file).
--
-- Drift guard
-- -----------
-- Before changing anything the script hashes live bodies as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))), looked up
-- by exact signature, and runs only when
--   the bodies it calls, keeps or whose meaning it repeats hold these hashes (the latest migration that wrote each):
--     et_pm_reset_permission(json, refcursor)   bea9107e9cefb26fc01d914f1b82efe4   (2026-12-08d)
--     et_user_overrides_apply(uuid, uuid[])     1014cfc790777295115b0d56ec2ee7c7   (2026-12-08d)
--     et_role_valid_for_case(uuid, uuid)        4884c915bfd50f6de4b11036058e0416   (2026-12-04d)
--     et_role_base(uuid)                        b67b22c48ddead4c5b698c42e95048bf   (2026-12-04d)
--     et_role_denials(uuid, uuid)               05e7521bb7c8346e63084500f0922072   (2026-12-04d)
--     et_case_seeded(uuid)                      b6b54c776bae7807244a5e00377a4ff5   (2026-12-04d)
--     et_case_seed_default_roles(uuid)          1966d79c9177a33df850a150c9c643e2   (2026-12-04d)
--     et_global_roles_lock(boolean)             861a75274116d9cf0f55d29b92abb11b   (2026-12-04d)
--     et_case_rolebuilder(json, refcursor)      4b229368460624227e1643c5971fbdf8   (2026-12-04d)
--     et_pm_update_modules(json, refcursor)     e77d529a5e40ee21fd4f201d22983ca1   (2026-12-08d)
--     et_case_role_allowed(uuid, uuid)          751f46f7296a84d8d8f1bd5bcddd9c30   (2026-12-10)
--     et_case_role_version(uuid, uuid)          a3b1450e15b8d49258f06d3d250843bd   (2026-12-10)
--     et_case_role_detail(json, refcursor)      5321440fbad05805b34373c42a8dfb4b   (2026-12-10)
--     et_case_role_coverage(json, refcursor)    175920eb0d7a43d8e5d5da63365729d4   (2026-12-10)
--   and the functions it creates are, all three, either (first run) or (second run):
--                                             first run (2026-12-10)              second run (this script)
--     et_case_role_on(uuid, uuid)               b71584057d2f82b1480a9674e97d7f79    fb394d48cafc5912b4c0e3b5efd52f6f
--     et_case_role_save(json, refcursor)        092c6a34fbdb46aadddf077b52eb139c    ed4c6cdb52b7ca7395227d415629ec0e
--     et_case_role_reset(json, refcursor)       missing                             41b3407f9128b965dd83fad3ad4db024
-- Anything else stops with "Drift" and nothing is changed.
-- Read-only check before applying (state must be 'matches' for the first fourteen rows; on a first run 'is 2026-12-10'
-- for the next two and 'missing' for the last):
--   SELECT v.fn, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.h THEN 'matches'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = v.h10 THEN 'is 2026-12-10'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('et_pm_reset_permission(json, refcursor)', 'bea9107e9cefb26fc01d914f1b82efe4', NULL),
--                  ('et_user_overrides_apply(uuid, uuid[])', '1014cfc790777295115b0d56ec2ee7c7', NULL),
--                  ('et_role_valid_for_case(uuid, uuid)', '4884c915bfd50f6de4b11036058e0416', NULL),
--                  ('et_role_base(uuid)', 'b67b22c48ddead4c5b698c42e95048bf', NULL),
--                  ('et_role_denials(uuid, uuid)', '05e7521bb7c8346e63084500f0922072', NULL),
--                  ('et_case_seeded(uuid)', 'b6b54c776bae7807244a5e00377a4ff5', NULL),
--                  ('et_case_seed_default_roles(uuid)', '1966d79c9177a33df850a150c9c643e2', NULL),
--                  ('et_global_roles_lock(boolean)', '861a75274116d9cf0f55d29b92abb11b', NULL),
--                  ('et_case_rolebuilder(json, refcursor)', '4b229368460624227e1643c5971fbdf8', NULL),
--                  ('et_pm_update_modules(json, refcursor)', 'e77d529a5e40ee21fd4f201d22983ca1', NULL),
--                  ('et_case_role_allowed(uuid, uuid)', '751f46f7296a84d8d8f1bd5bcddd9c30', NULL),
--                  ('et_case_role_version(uuid, uuid)', 'a3b1450e15b8d49258f06d3d250843bd', NULL),
--                  ('et_case_role_detail(json, refcursor)', '5321440fbad05805b34373c42a8dfb4b', NULL),
--                  ('et_case_role_coverage(json, refcursor)', '175920eb0d7a43d8e5d5da63365729d4', NULL),
--                  ('et_case_role_on(uuid, uuid)', 'fb394d48cafc5912b4c0e3b5efd52f6f', 'b71584057d2f82b1480a9674e97d7f79'),
--                  ('et_case_role_save(json, refcursor)', 'ed4c6cdb52b7ca7395227d415629ec0e', '092c6a34fbdb46aadddf077b52eb139c'),
--                  ('et_case_role_reset(json, refcursor)', '41b3407f9128b965dd83fad3ad4db024', NULL)) v(fn, h, h10)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure('public.' || v.fn);
-- and, on a first run, both of these must be NULL / false while 2026-12-10's table exists (third column not NULL):
--   SELECT to_regclass('public."CaseRoleLog"'),
--          EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public'
--                     AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow'),
--          to_regclass('public."CaseRoleCatalogueGrant"');
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10b_case_role_reset_log.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case role reset and log migration';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE bad text; v_on text; v_save text; v_reset text; v_col boolean; v_tab boolean; v_first boolean; v_second boolean;
BEGIN
  -- 2026-12-10 first.
  IF to_regclass('public."CaseRoleCatalogueGrant"') IS NULL OR to_regclass('public."CaseRoleRevision"') IS NULL
     OR to_regprocedure('public.et_case_role_on(uuid, uuid)') IS NULL OR to_regprocedure('public.et_case_role_save(json, refcursor)') IS NULL THEN
    RAISE EXCEPTION 'This script needs 2026-12-10_case_role_catalogue first (its tables and functions do not exist); nothing was changed';
  END IF;
  SELECT string_agg(v.fn || CASE WHEN v.live IS NULL THEN ' does not exist' ELSE ' has md5 ' || v.live END, '; ' ORDER BY v.n)
    INTO bad
    FROM (SELECT t.n, t.fn, t.prev,
                 (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                   WHERE p.oid = to_regprocedure('public.' || t.fn)) AS live
            FROM (VALUES
              (1,  'et_pm_reset_permission(json, refcursor)',  'bea9107e9cefb26fc01d914f1b82efe4'),
              (2,  'et_user_overrides_apply(uuid, uuid[])',    '1014cfc790777295115b0d56ec2ee7c7'),
              (3,  'et_role_valid_for_case(uuid, uuid)',       '4884c915bfd50f6de4b11036058e0416'),
              (4,  'et_role_base(uuid)',                       'b67b22c48ddead4c5b698c42e95048bf'),
              (5,  'et_role_denials(uuid, uuid)',              '05e7521bb7c8346e63084500f0922072'),
              (6,  'et_case_seeded(uuid)',                     'b6b54c776bae7807244a5e00377a4ff5'),
              (7,  'et_case_seed_default_roles(uuid)',         '1966d79c9177a33df850a150c9c643e2'),
              (8,  'et_global_roles_lock(boolean)',            '861a75274116d9cf0f55d29b92abb11b'),
              (9,  'et_case_rolebuilder(json, refcursor)',     '4b229368460624227e1643c5971fbdf8'),
              (10, 'et_pm_update_modules(json, refcursor)',    'e77d529a5e40ee21fd4f201d22983ca1'),
              (11, 'et_case_role_allowed(uuid, uuid)',         '751f46f7296a84d8d8f1bd5bcddd9c30'),
              (12, 'et_case_role_version(uuid, uuid)',         'a3b1450e15b8d49258f06d3d250843bd'),
              (13, 'et_case_role_detail(json, refcursor)',     '5321440fbad05805b34373c42a8dfb4b'),
              (14, 'et_case_role_coverage(json, refcursor)',   '175920eb0d7a43d8e5d5da63365729d4')
            ) t(n, fn, prev)) v
   WHERE v.live IS NULL OR v.live <> v.prev;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Drift: % (each must be the body the migration named in the header left); nothing was changed', bad;
  END IF;
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_on FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_case_role_on(uuid, uuid)');
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_save FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_case_role_save(json, refcursor)');
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO v_reset FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_case_role_reset(json, refcursor)');
  v_col := EXISTS (SELECT 1 FROM information_schema.columns c
                    WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow');
  v_tab := to_regclass('public."CaseRoleLog"') IS NOT NULL;
  v_first := v_on = 'b71584057d2f82b1480a9674e97d7f79' AND v_save = '092c6a34fbdb46aadddf077b52eb139c' AND v_reset IS NULL
             AND NOT v_col AND NOT v_tab;
  v_second := v_on = 'fb394d48cafc5912b4c0e3b5efd52f6f' AND v_save = 'ed4c6cdb52b7ca7395227d415629ec0e'
              AND v_reset IS NOT DISTINCT FROM '41b3407f9128b965dd83fad3ad4db024' AND v_col AND v_tab
              AND EXISTS (SELECT 1 FROM information_schema.columns c
                           WHERE c.table_schema = 'public' AND c.table_name = 'CaseRoleCatalogueGrant' AND c.column_name = 'bFollow'
                             AND c.data_type = 'boolean' AND c.is_nullable = 'NO');
  IF NOT COALESCE(v_first, false) AND NOT COALESCE(v_second, false) THEN
    RAISE EXCEPTION 'Drift: et_case_role_on has md5 %, et_case_role_save %, et_case_role_reset %, column "bFollow" %, table "CaseRoleLog" % (expected all of the first run or all of the second run, see the header); nothing was changed',
      COALESCE(v_on, 'none'), COALESCE(v_save, 'none'), COALESCE(v_reset, 'none'),
      CASE WHEN v_col THEN 'exists' ELSE 'missing' END, CASE WHEN v_tab THEN 'exists' ELSE 'missing' END;
  END IF;
END $$;

-- The "follow global" mark (the one ALTER of this script: additive, this feature's own table; see the header).
ALTER TABLE public."CaseRoleCatalogueGrant" ADD COLUMN IF NOT EXISTS "bFollow" boolean NOT NULL DEFAULT false;

-- The log of case role saves and resets: append only.
CREATE TABLE IF NOT EXISTS public."CaseRoleLog" (
  "nLogid" bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  "nCaseid" uuid NOT NULL, "nRoleid" uuid NOT NULL, "cRole" text,
  "cAction" text NOT NULL CHECK ("cAction" IN ('create', 'save', 'reset')),
  "jAdded" jsonb NOT NULL CHECK (jsonb_typeof("jAdded") = 'array'),
  "jRemoved" jsonb NOT NULL CHECK (jsonb_typeof("jRemoved") = 'array'),
  "nUpdateid" uuid, "dUpdateDt" timestamp NOT NULL);
CREATE INDEX IF NOT EXISTS "CaseRoleLog_case_role" ON public."CaseRoleLog" ("nCaseid", "nRoleid", "nLogid");

-- Replaced (previous body: 2026-12-10_case_role_catalogue.up.sql): a case row marked "follow global" reads as no row.
CREATE OR REPLACE FUNCTION public.et_case_role_on(p_case uuid, p_role uuid)
RETURNS text[] LANGUAGE sql STABLE AS $fn$
  WITH den AS (SELECT d."nPMid" FROM public.et_role_denials(p_case, p_role) d)
  SELECT COALESCE(array_agg(c."cKey" ORDER BY c."nOrder"), '{}'::text[])
    FROM public."PermissionCatalogue" c
    LEFT JOIN public."CaseRoleCatalogueGrant" k ON k."nCaseid" = p_case AND k."nRoleid" = p_role AND k."cKey" = c."cKey"
                                               AND NOT k."bFollow"
    LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = p_role AND g."cKey" = c."cKey"
   WHERE CASE WHEN c."nPMid" IS NOT NULL THEN NOT EXISTS (SELECT 1 FROM den WHERE den."nPMid" = c."nPMid")
              ELSE COALESCE(k."bOn", g."bOn", false) END;
$fn$;

-- Replaced (previous body: 2026-12-10_case_role_catalogue.up.sql): the upsert reads a marked row as no row and clears
-- the mark of the rows it writes; one "CaseRoleLog" row per save that changes something. See the header.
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
  v_before text[]; v_after text[]; v_renamed boolean := false; v_old_purpose text; v_old_applies text;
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
    -- The calls, the upserts and the log row in one block: a refusal of a call raises 'ETRS1', the block is rolled back
    -- and the save answers that refusal; nothing is written.
    BEGIN
      -- 2026-12-10b: what the role has in the case before this save (nothing for a create), and its details.
      IF v_create THEN
        v_before := '{}'::text[];
      ELSE
        v_before := public.et_case_role_on(v_case, v_role);
        SELECT d."cPurpose", d."cAppliesTo" INTO v_old_purpose, v_old_applies FROM public."RoleDetail" d WHERE d."nRoleid" = v_role;
      END IF;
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
          v_renamed := true;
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

      -- The new permissions: only the keys whose value in the case changes (no case row, or a row marked "follow
      -- global", = the global value; no global row = off). A row written here is unmarked: the mark goes with the value.
      INSERT INTO public."CaseRoleCatalogueGrant" AS k ("nCaseid", "nRoleid", "cKey", "bOn", "bFollow", "dUpdateDt")
      SELECT v_case, v_role, c."cKey", c."cKey" = ANY (v_on), false, now()
        FROM public."PermissionCatalogue" c
        LEFT JOIN public."CaseRoleCatalogueGrant" x ON x."nCaseid" = v_case AND x."nRoleid" = v_role AND x."cKey" = c."cKey"
                                                   AND NOT x."bFollow"
        LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = v_role AND g."cKey" = c."cKey"
       WHERE c."nPMid" IS NULL
         AND (c."cKey" = ANY (v_on)) IS DISTINCT FROM COALESCE(x."bOn", g."bOn", false)
      ON CONFLICT ("nCaseid", "nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "bFollow" = false,
             "dUpdateDt" = EXCLUDED."dUpdateDt";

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

      -- 2026-12-10b: one log row when the save created the role, changed a value, renamed a case role or changed its
      -- purpose or applies-to; the keys that went on and off, in catalogue order.
      v_after := public.et_case_role_on(v_case, v_role);
      IF v_create OR v_renamed OR v_after IS DISTINCT FROM v_before
         OR (v_custom AND (v_old_purpose IS DISTINCT FROM v_purpose
                           OR v_old_applies IS DISTINCT FROM COALESCE(v_applies, v_old_applies))) THEN
        INSERT INTO public."CaseRoleLog" ("nCaseid", "nRoleid", "cRole", "cAction", "jAdded", "jRemoved", "nUpdateid", "dUpdateDt")
        VALUES (v_case, v_role, (SELECT r."cRole"::text FROM public."RoleMaster" r WHERE r."nRoleid" = v_role),
                CASE WHEN v_create THEN 'create' ELSE 'save' END,
                (SELECT COALESCE(jsonb_agg(a.k ORDER BY a.n), '[]'::jsonb) FROM unnest(v_after) WITH ORDINALITY a(k, n)
                  WHERE NOT (a.k = ANY (v_before))),
                (SELECT COALESCE(jsonb_agg(b.k ORDER BY b.n), '[]'::jsonb) FROM unnest(v_before) WITH ORDINALITY b(k, n)
                  WHERE NOT (b.k = ANY (v_after))),
                v_actor, now());
      END IF;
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

-- New: "Reset to default" of one role in one case, all 185 permissions. See the header.
CREATE OR REPLACE FUNCTION public.et_case_role_reset(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_case uuid; v_role uuid; v_ok boolean := true; v_custom boolean; v_base uuid;
  v_before text[]; v_after text[]; v_cur refcursor; v_row record;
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
  EXCEPTION WHEN invalid_text_representation THEN v_role := NULL; v_ok := false;
  END;

  IF NOT public.et_case_role_allowed(v_actor, v_case) THEN
    o_value := 'Not allowed';
  ELSIF NOT v_ok OR v_case IS NULL OR v_role IS NULL
        OR NOT EXISTS (SELECT 1 FROM public."CaseMaster" c WHERE c."nCaseid" = v_case) THEN
    o_value := 'Invalid request';
  -- The keys of et_case_role_save, in its order, held until the end of the transaction; the inner call takes them
  -- again (re-entrant).
  ELSIF NOT public.et_global_roles_lock(false) THEN
    o_value := 'Roles are being updated, try again';
  ELSE
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    IF NOT public.et_role_valid_for_case(v_role, v_case) THEN
      o_value := 'Role not found';
    END IF;
  END IF;

  IF o_value IS NULL THEN
    -- Everything in one block: a refusal of the inner call raises 'ETRS1', the block is rolled back and the reset
    -- answers that refusal; nothing is written.
    BEGIN
      v_before := public.et_case_role_on(v_case, v_role);
      v_custom := EXISTS (SELECT 1 FROM public."CaseRole" cr WHERE cr."nRoleid" = v_role AND cr."nCaseid" = v_case);

      -- 1. The 16 coded permissions: today's Reset, unchanged.
      v_cur := 'et_case_role_reset_pm';
      PERFORM public.et_pm_reset_permission(jsonb_build_object('nMasterid', v_actor, 'nCaseid', v_case, 'nRoleid', v_role)::json, v_cur);
      FETCH v_cur INTO v_row;
      CLOSE v_cur;
      IF v_row.msg IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION USING ERRCODE = 'ETRS1', MESSAGE = COALESCE(v_row.value, 'Not reset');
      END IF;

      -- 2. The 169 new permissions.
      IF v_custom THEN
        -- A custom role of the case: an explicit row per new key with the global value of its base (no global row =
        -- off), unmarked; only the rows that are missing, marked or hold another value are written.
        v_base := public.et_role_base(v_role);
        INSERT INTO public."CaseRoleCatalogueGrant" AS k ("nCaseid", "nRoleid", "cKey", "bOn", "bFollow", "dUpdateDt")
        SELECT v_case, v_role, c."cKey", COALESCE(g."bOn", false), false, now()
          FROM public."PermissionCatalogue" c
          LEFT JOIN public."RoleCatalogueGrant" g ON g."nRoleid" = v_base AND g."cKey" = c."cKey"
          LEFT JOIN public."CaseRoleCatalogueGrant" x ON x."nCaseid" = v_case AND x."nRoleid" = v_role AND x."cKey" = c."cKey"
         WHERE c."nPMid" IS NULL
           AND (x."cKey" IS NULL OR x."bFollow" OR x."bOn" IS DISTINCT FROM COALESCE(g."bOn", false))
        ON CONFLICT ("nCaseid", "nRoleid", "cKey") DO UPDATE SET "bOn" = EXCLUDED."bOn", "bFollow" = false,
               "dUpdateDt" = EXCLUDED."dUpdateDt";
      ELSE
        -- A default or global role: every case row of the role in the case is marked "follow global"; the row and its
        -- value stay, and it reads as no row.
        UPDATE public."CaseRoleCatalogueGrant" k SET "bFollow" = true, "dUpdateDt" = now()
         WHERE k."nCaseid" = v_case AND k."nRoleid" = v_role AND NOT k."bFollow";
      END IF;

      -- 3. The revision (cVersion moves) and one log row, even when nothing changed.
      INSERT INTO public."CaseRoleRevision" AS v ("nCaseid", "nRoleid", "nRev", "nUpdateid", "dUpdateDt")
      VALUES (v_case, v_role, 1, v_actor, now())
      ON CONFLICT ("nCaseid", "nRoleid") DO UPDATE SET "nRev" = v."nRev" + 1, "nUpdateid" = EXCLUDED."nUpdateid",
             "dUpdateDt" = EXCLUDED."dUpdateDt";
      v_after := public.et_case_role_on(v_case, v_role);
      INSERT INTO public."CaseRoleLog" ("nCaseid", "nRoleid", "cRole", "cAction", "jAdded", "jRemoved", "nUpdateid", "dUpdateDt")
      VALUES (v_case, v_role, (SELECT r."cRole"::text FROM public."RoleMaster" r WHERE r."nRoleid" = v_role), 'reset',
              (SELECT COALESCE(jsonb_agg(a.k ORDER BY a.n), '[]'::jsonb) FROM unnest(v_after) WITH ORDINALITY a(k, n)
                WHERE NOT (a.k = ANY (v_before))),
              (SELECT COALESCE(jsonb_agg(b.k ORDER BY b.n), '[]'::jsonb) FROM unnest(v_before) WITH ORDINALITY b(k, n)
                WHERE NOT (b.k = ANY (v_after))),
              v_actor, now());
    EXCEPTION WHEN SQLSTATE 'ETRS1' THEN
      o_value := SQLERRM;
    END;
  END IF;

  IF o_value IS NULL THEN
    o_version := public.et_case_role_version(v_case, v_role);
  END IF;
  OPEN ref FOR SELECT CASE WHEN o_value IS NULL THEN 1 ELSE -1 END AS msg, COALESCE(o_value, 'Reset') AS value,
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
              ('et_case_role_on(uuid, uuid)',             'fb394d48cafc5912b4c0e3b5efd52f6f'),
              ('et_case_role_save(json, refcursor)',      'ed4c6cdb52b7ca7395227d415629ec0e'),
              ('et_case_role_reset(json, refcursor)',     '41b3407f9128b965dd83fad3ad4db024')
            ) t(fn, own)) v
   WHERE v.live IS DISTINCT FROM v.own;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Hash check: % after loading (expected this script''s own bodies, see the header); nothing was changed', bad;
  END IF;
END $$;

COMMIT;
