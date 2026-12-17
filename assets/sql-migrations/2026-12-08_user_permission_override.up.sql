-- 2026-12-08_user_permission_override.up.sql
--
-- Why
-- ---
-- Individual permission changes (plan 2026-12-08 "Individual Permission Changes and Team Default Role", Task 1,
-- "Migration A"). A person in a case has, per permission, one of three states: From role (no record), Allow, Deny.
-- Until now a per-person difference was only a present or missing "UserPermission" row: nothing recorded that it was
-- meant, who made it or when, and every role-level write wiped it. This script adds the record of the change, its
-- history, and the functions that lay the recorded changes on top of "UserPermission".
--
-- Design
-- ------
--   * "UserPermission" stays the single effective list every reader uses (a row = denied). Nothing that reads
--     permissions changes here.
--   * "UserPermissionOverride": one row per case + person + permission, "bAllow" true = Allow, false = Deny. A change
--     that is put back to the role is kept with "bActive" false. No function of this script deletes a row of it.
--   * "UserPermissionOverrideLog": append only; one row per action. No function of this script updates or deletes a row.
--   * et_user_overrides_apply lays the ACTIVE changes on top of "UserPermission": an Allow removes the person's denial
--     row(s) of that permission; a Deny adds one when there is none. It touches only permissions that have an active
--     change, so older per-person differences already in "UserPermission" stay exactly as they are. Only people with a
--     "TeamRelation" row in the case (any status) are touched.
--   * Precedence, top wins: the mandatory checks (account enabled, active member of the case, access limit, private
--     groups, shares) are not touched by any of this; a super admin has no individual changes (refused); then the
--     individual Allow / Deny; then the role. The release switch still decides whether a denial is enforced at all.
--   * "In the case" for these functions = the person has a "TeamRelation" row in the case, whatever its "cStatus":
--     "UserPermission" is one set per person per case and the role-level writers treat inactive rows the same way
--     (2026-12-04e). An inactive member is still stopped by the membership check, whatever is recorded here.
--   * Who may call et_pm_user_override_set (Case Admin standing, a Case Admin target only by a super admin, nobody their
--     own) is decided by coreapi (Task 3). The function itself refuses a super admin TARGET and a person not in the case.
--   * Locks. Every writer here takes the per-case key hashtextextended('et_user_perm:' || case, 0). The setter first
--     takes the keys of the role-level writers in their order (2026-12-04d / 2026-12-04e: the global roles key SHARED,
--     then hashtextextended('et_case_rolebuilder:' || case, 0)), so a role change of the case and a change for a person
--     run one after the other, and a role-level writer that later calls et_user_overrides_apply (Migration B) takes the
--     keys in the same order.
--   * One call = one statement = one transaction: a failure inside (for instance in the "UserPermission" write) leaves
--     the override row, the log and "UserPermission" exactly as they were (test S32).
--
-- What
-- ----
--   New tables (empty; created only when missing):
--     "UserPermissionOverride"     "nUPOid" uuid PK default gen_random_uuid(), "nCaseid" uuid NOT NULL, "nUserid" uuid NOT
--         NULL, "nPMid" int NOT NULL, "bAllow" boolean NOT NULL, "bActive" boolean NOT NULL default true, "nCreateId" uuid,
--         "dCreateDt" timestamptz default now(), "nUpdateId" uuid, "dUpdateDt" timestamptz.
--         Unique index ("nCaseid", "nUserid", "nPMid"); index ("nCaseid", "nUserid") WHERE "bActive".
--     "UserPermissionOverrideLog"  "nLogid" uuid PK default gen_random_uuid(), "nCaseid" uuid NOT NULL, "nUserid" uuid NOT
--         NULL, "nPMid" int (NULL = all of the person's changes), "cAction" text NOT NULL, one of 'allow', 'deny', 'role',
--         'reset-all', 'cleared-role-change', 'cleared-removed' (CHECK), "nMasterid" uuid, "dLogDt" timestamptz NOT NULL
--         default now().
--   New functions:
--     et_user_role_denied(p_case uuid, p_user uuid) RETURNS TABLE("nPMid" int), STABLE
--         The modules the person's role(s) deny in the case: et_role_denials(case, role) over every "TeamRelation" row of
--         the person in the case, each module once.
--     et_user_overrides_apply(p_case uuid, p_users uuid[]) RETURNS void
--         See the design. p_users NULL = every person of the case. A NULL case: nothing.
--     et_user_overrides_clear(p_case uuid, p_users uuid[], p_action text, p_master uuid) RETURNS int
--         Marks the active changes of those people inactive ("nUpdateId", "dUpdateDt" set), writes ONE log row per
--         person who had one ("nPMid" NULL, "cAction" = p_action) and returns the number of rows changed. p_action must
--         be 'reset-all', 'cleared-role-change' or 'cleared-removed' (anything else: an error, nothing written). A NULL
--         case, NULL users or an empty list: nothing, returns 0 (NULL does NOT mean everyone here). It does not touch
--         "UserPermission": the caller rewrites it.
--     et_user_override_drift(p_case uuid) RETURNS TABLE("nUserid" uuid, "nPMid" int, "cProblem" text), STABLE
--         One row per active change, of a person with a row in the case, whose effect is missing: 'allow-but-denied' /
--         'deny-but-allowed'. A NULL case = every case. For the tests and the release pre-check.
--     et_pm_user_override_set(parameter json, ref refcursor) RETURNS refcursor
--         in { nMasterid, nCaseid, nUserid, nPMid, cState ('role' | 'allow' | 'deny') }, all required. One row back.
--         Refusals { msg -1, value }, nothing written, in this order:
--           'Invalid request'   an id missing, empty or not a uuid; nPMid not a whole number or not in
--                               "PermissionModule"; cState not exactly one of the three;
--           'User not in case'  the person has no "TeamRelation" row in the case;
--           'Not allowed'       the person is a super admin (UserMaster."isAdmin").
--         Success { msg 1, value 'Updated', nUserid, nPMid, cOverride ('allow' | 'deny' | null), bValue (allowed now) }:
--           'allow' / 'deny': the person's row for the permission is inserted, or updated to that state and active;
--           'role': an active row is made inactive, and the permission is set to the role's value (denied by
--           et_user_role_denied: a denial row is added when missing; else the denial row(s) are removed);
--           then one log row, then et_user_overrides_apply(case, ARRAY[person]).
--   Replaced functions (signatures unchanged):
--     et_pm_user_modules(json, refcursor) RETURNS SETOF refcursor   in { nMasterid, nCaseid, nUserid }
--         Per module { nPMid, cModule, cType, bValue (allowed now, as before), bRole (allowed by the role),
--         cOverride ('allow' | 'deny' | null) }, ordered by "nSerial", "nPMid". New: a person with no "TeamRelation"
--         row in the case (or a missing id) gets ONE row { msg -1, value 'User not in case' } instead of 16 rows.
--         Previous body: sp-audit/sp/public/et_pm_user_modules.sql (no migration replaced it before).
--     et_admin_case_assignedusers(json, refcursor) RETURNS refcursor
--         Rows { t, u, r, b } gain o int = the person's number of active individual changes in the case.
--         Previous body: 2026-12-04b_role_team_independent.up.sql.
--
-- Rows
-- ----
-- This script deletes and changes NO row: it creates two empty tables and seven function bodies (test S01 / S33: the
-- checksum of every "UserPermission", "RolePermission" and "TeamRelation" row is the same before and after).
-- When they are CALLED, et_pm_user_override_set and et_user_overrides_apply write "UserPermission" rows of the people
-- named (a denial row removed for an Allow, added for a Deny) and the two new tables; et_user_overrides_clear writes
-- the two new tables only.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: after 2026-12-04_case_roles, 2026-12-04b, 2026-12-04c, 2026-12-04d (et_role_denials, et_role_base
--     and "GlobalRole" must exist; the script refuses otherwise). Roll back in reverse: Migration B of this plan first.
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-08_user_permission_override.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-08_user_permission_override.down.sql. It DROPS the two tables (destructive once they hold rows)
--     and refuses unless the session setting etabella.drop_user_permission_overrides is 'yes'.
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of each function, if there is one, as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) (as the 2026-12-04 migrations do) and runs only when:
--   function                                              previous body                      this script's own
--   et_pm_user_modules(json, refcursor)                   084a31bebe2aa52c5e57a462346494e9   d7ee6dbedd41ffc70d224d367dc2a419
--   et_admin_case_assignedusers(json, refcursor)          5415b5930b7a3ade04496738937ec893   0fbea51358ffbd0d265647a062581397
--   et_user_role_denied(uuid, uuid)                       (missing)                          aae2a7d55a03da3f290fdde5c04c3753
--   et_user_overrides_apply(uuid, uuid[])                 (missing)                          20daf3df210d024be06cf8b555fb437a
--   et_user_overrides_clear(uuid, uuid[], text, uuid)     (missing)                          a1dd34381a3bf4afb829082742b175cd
--   et_user_override_drift(uuid)                          (missing)                          1bacc83581f25a3e3b1cb12d115f7d56
--   et_pm_user_override_set(json, refcursor)              (missing)                          4d3f8da43492c5f666b70a243a1c7da6
-- Each must have its previous body (first run) or this script's own (a second run changes nothing). Anything else (a
-- hand edit, a function of that name made by someone else, a later migration's version) stops with "Drift". On a first
-- run (none of the five new functions exists) neither table may exist: a table of that name is someone else's or a
-- half-done run. The hashes were computed from this file's text (the text between the $fn$ quotes; every run of space,
-- tab, CR, LF, VT or FF becomes one space; leading / trailing spaces trimmed; md5 of the UTF-8 bytes) and checked
-- after loading it.
-- Read-only check before applying (state must be 'previous' for the first two and 'missing' for the others; 'already' =
-- this script ran before), and the two tables must not exist:
--   SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own THEN 'already'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('public.et_pm_user_modules(json, refcursor)', '084a31bebe2aa52c5e57a462346494e9', 'd7ee6dbedd41ffc70d224d367dc2a419'),
--                  ('public.et_admin_case_assignedusers(json, refcursor)', '5415b5930b7a3ade04496738937ec893', '0fbea51358ffbd0d265647a062581397'),
--                  ('public.et_user_role_denied(uuid, uuid)', NULL, 'aae2a7d55a03da3f290fdde5c04c3753'),
--                  ('public.et_user_overrides_apply(uuid, uuid[])', NULL, '20daf3df210d024be06cf8b555fb437a'),
--                  ('public.et_user_overrides_clear(uuid, uuid[], text, uuid)', NULL, 'a1dd34381a3bf4afb829082742b175cd'),
--                  ('public.et_user_override_drift(uuid)', NULL, '1bacc83581f25a3e3b1cb12d115f7d56'),
--                  ('public.et_pm_user_override_set(json, refcursor)', NULL, '4d3f8da43492c5f666b70a243a1c7da6')) f(sig, prev, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
--   SELECT to_regclass('public."UserPermissionOverride"') AS override_table, to_regclass('public."UserPermissionOverrideLog"') AS log_table;
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-08_user_permission_override.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the user permission override migration';
  END IF;
  IF to_regclass('public."GlobalRole"') IS NULL OR to_regclass('public."UserPermission"') IS NULL
     OR to_regclass('public."TeamRelation"') IS NULL OR to_regclass('public."PermissionModule"') IS NULL
     OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL OR to_regprocedure('public.et_role_base(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-04_case_roles, 2026-12-04b_role_team_independent, 2026-12-04c_permission_enforce and 2026-12-04d_global_roles first';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE f record; live text; bad text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_pm_user_modules(json, refcursor)',          '084a31bebe2aa52c5e57a462346494e9', 'd7ee6dbedd41ffc70d224d367dc2a419'),
      ('public.et_admin_case_assignedusers(json, refcursor)', '5415b5930b7a3ade04496738937ec893', '0fbea51358ffbd0d265647a062581397'),
      ('public.et_user_role_denied(uuid, uuid)',              NULL, 'aae2a7d55a03da3f290fdde5c04c3753'),
      ('public.et_user_overrides_apply(uuid, uuid[])',        NULL, '20daf3df210d024be06cf8b555fb437a'),
      ('public.et_user_overrides_clear(uuid, uuid[], text, uuid)', NULL, 'a1dd34381a3bf4afb829082742b175cd'),
      ('public.et_user_override_drift(uuid)',                 NULL, '1bacc83581f25a3e3b1cb12d115f7d56'),
      ('public.et_pm_user_override_set(json, refcursor)',     NULL, '4d3f8da43492c5f666b70a243a1c7da6')) v(sig, prev, own) LOOP
    SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO live
      FROM pg_proc p WHERE p.oid = to_regprocedure(f.sig);
    IF f.prev IS NOT NULL AND live IS NULL THEN
      RAISE EXCEPTION 'Drift: % does not exist (it must have its previous body or this script''s own, see the header); nothing was changed', f.sig;
    END IF;
    IF live IS NOT NULL AND live <> f.own AND live IS DISTINCT FROM f.prev THEN
      RAISE EXCEPTION 'Drift: % has md5 % (it must be % or this script''s own body, see the header); nothing was changed',
        f.sig, live, CASE WHEN f.prev IS NULL THEN 'missing' ELSE 'the previous body' END;
    END IF;
  END LOOP;
  -- First run (none of the five new functions exists yet): neither table may exist either.
  IF NOT EXISTS (SELECT 1 FROM unnest(ARRAY['et_user_role_denied(uuid, uuid)', 'et_user_overrides_apply(uuid, uuid[])',
                                            'et_user_overrides_clear(uuid, uuid[], text, uuid)', 'et_user_override_drift(uuid)',
                                            'et_pm_user_override_set(json, refcursor)']) s
                  WHERE to_regprocedure('public.' || s) IS NOT NULL) THEN
    SELECT string_agg(t, ', ') INTO bad FROM unnest(ARRAY['UserPermissionOverride', 'UserPermissionOverrideLog']) t
     WHERE to_regclass(format('public.%I', t)) IS NOT NULL;
    IF bad IS NOT NULL THEN
      RAISE EXCEPTION 'Table % already exists while none of this script''s functions does (a half-done run or someone else''s table, see the header); nothing was changed', bad;
    END IF;
  END IF;
END $$;

-- An individual change: one row per case + person + permission. Never deleted by the application ("bActive" false = put
-- back to the role).
CREATE TABLE IF NOT EXISTS public."UserPermissionOverride" (
  "nUPOid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL, "nUserid" uuid NOT NULL, "nPMid" int NOT NULL,
  "bAllow" boolean NOT NULL, "bActive" boolean NOT NULL DEFAULT true,
  "nCreateId" uuid, "dCreateDt" timestamptz DEFAULT now(),
  "nUpdateId" uuid, "dUpdateDt" timestamptz);
CREATE UNIQUE INDEX IF NOT EXISTS "UserPermissionOverride_case_user_pm_key"
  ON public."UserPermissionOverride" ("nCaseid", "nUserid", "nPMid");
CREATE INDEX IF NOT EXISTS "UserPermissionOverride_case_user_active_idx"
  ON public."UserPermissionOverride" ("nCaseid", "nUserid") WHERE "bActive";
-- The history of individual changes: append only.
CREATE TABLE IF NOT EXISTS public."UserPermissionOverrideLog" (
  "nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL, "nUserid" uuid NOT NULL, "nPMid" int,
  "cAction" text NOT NULL CHECK ("cAction" IN ('allow', 'deny', 'role', 'reset-all', 'cleared-role-change', 'cleared-removed')),
  "nMasterid" uuid, "dLogDt" timestamptz NOT NULL DEFAULT now());

-- New: the modules the person's role(s) deny in the case, each once (every TeamRelation row of the person in the case).
CREATE OR REPLACE FUNCTION public.et_user_role_denied(p_case uuid, p_user uuid)
RETURNS TABLE("nPMid" int) LANGUAGE sql STABLE AS $fn$
  SELECT DISTINCT d."nPMid"
    FROM public."TeamRelation" tr
    CROSS JOIN LATERAL public.et_role_denials(p_case, tr."nRoleid") d
   WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user AND tr."nRoleid" IS NOT NULL AND d."nPMid" IS NOT NULL;
$fn$;

-- New: lay the active individual changes of the case on top of "UserPermission" (p_users NULL = every person). Only
-- permissions with an active change, only people with a TeamRelation row in the case. The Deny insert uses the columns
-- of the per-user branch of et_pm_update_modules (2026-12-04b).
CREATE OR REPLACE FUNCTION public.et_user_overrides_apply(p_case uuid, p_users uuid[])
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || p_case::text, 0));
  -- Allow: the person's denial row(s) of that permission go.
  DELETE FROM public."UserPermission" up
   USING public."UserPermissionOverride" o
   WHERE o."nCaseid" = p_case AND o."bActive" AND o."bAllow"
     AND (p_users IS NULL OR o."nUserid" = ANY (p_users))
     AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = p_case AND tr."nUserid" = o."nUserid")
     AND up."nCaseid" = p_case AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid";
  -- Deny: one denial row when there is none.
  INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt")
  SELECT p_case, o."nPMid", o."nUserid", now()
    FROM public."UserPermissionOverride" o
   WHERE o."nCaseid" = p_case AND o."bActive" AND NOT o."bAllow"
     AND (p_users IS NULL OR o."nUserid" = ANY (p_users))
     AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = p_case AND tr."nUserid" = o."nUserid")
     AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                      WHERE up."nCaseid" = p_case AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid");
END $fn$;

-- New: mark the active individual changes of these people in the case inactive and log it, one row per person. It does
-- not touch "UserPermission". NULL / empty users or a NULL case: nothing (NULL is not "everyone" here).
CREATE OR REPLACE FUNCTION public.et_user_overrides_clear(p_case uuid, p_users uuid[], p_action text, p_master uuid)
RETURNS int LANGUAGE plpgsql AS $fn$
DECLARE v_n int := 0;
BEGIN
  IF p_action IS NULL OR p_action NOT IN ('reset-all', 'cleared-role-change', 'cleared-removed') THEN
    RAISE EXCEPTION 'et_user_overrides_clear: unknown action %', COALESCE(p_action, 'NULL');
  END IF;
  IF p_case IS NULL OR p_users IS NULL OR cardinality(p_users) = 0 THEN
    RETURN 0;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || p_case::text, 0));
  WITH ch AS (
    UPDATE public."UserPermissionOverride" o
       SET "bActive" = false, "nUpdateId" = p_master, "dUpdateDt" = now()
     WHERE o."nCaseid" = p_case AND o."bActive" AND o."nUserid" = ANY (p_users)
    RETURNING o."nUserid"
  ), lg AS (
    INSERT INTO public."UserPermissionOverrideLog" ("nCaseid", "nUserid", "nPMid", "cAction", "nMasterid")
    SELECT p_case, c."nUserid", NULL::int, p_action, p_master FROM (SELECT DISTINCT ch."nUserid" FROM ch) c
    RETURNING 1
  )
  SELECT count(*)::int INTO v_n FROM ch;
  RETURN v_n;
END $fn$;

-- New: active individual changes whose effect is missing in "UserPermission" (people with a TeamRelation row in the
-- case only: the others are not applied). NULL case = every case.
CREATE OR REPLACE FUNCTION public.et_user_override_drift(p_case uuid)
RETURNS TABLE("nUserid" uuid, "nPMid" int, "cProblem" text) LANGUAGE sql STABLE AS $fn$
  SELECT x."nUserid", x."nPMid", x.problem
    FROM (SELECT o."nUserid", o."nPMid", o."nCaseid",
                 CASE WHEN o."bAllow" AND EXISTS (SELECT 1 FROM public."UserPermission" up
                                                   WHERE up."nCaseid" = o."nCaseid" AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid")
                        THEN 'allow-but-denied'
                      WHEN NOT o."bAllow" AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                                           WHERE up."nCaseid" = o."nCaseid" AND up."nUserid" = o."nUserid" AND up."nPMid" = o."nPMid")
                        THEN 'deny-but-allowed'
                 END AS problem
            FROM public."UserPermissionOverride" o
           WHERE o."bActive" AND (p_case IS NULL OR o."nCaseid" = p_case)
             AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = o."nUserid")) x
   WHERE x.problem IS NOT NULL
   ORDER BY x."nCaseid", x."nUserid", x."nPMid";
$fn$;

-- New: set one permission of one person in one case to Allow, Deny or From role. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_user_override_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_master uuid; v_case uuid; v_user uuid; v_pm int; v_ok boolean := true;
  v_pm_t text := btrim(COALESCE(parameter->>'nPMid', ''));
  v_state text := parameter->>'cState';
  v_refuse text; o_override text; o_value boolean;
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_user := NULLIF(parameter->>'nUserid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  -- A whole number, checked as text before the cast (no cast can fail), at most 9 digits (no int overflow).
  IF v_pm_t ~ '^[0-9]{1,9}$' THEN
    v_pm := v_pm_t::int;
  END IF;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL OR v_user IS NULL OR v_pm IS NULL
     OR v_state IS NULL OR v_state NOT IN ('role', 'allow', 'deny')
     OR NOT EXISTS (SELECT 1 FROM public."PermissionModule" m WHERE m."nPMid" = v_pm) THEN
    v_refuse := 'Invalid request';
  ELSE
    -- The keys of the role-level writers of the case, in their order (2026-12-04d / 2026-12-04e), then this
    -- migration's own key: no role change of the case and no other individual change of the case runs meanwhile.
    PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    -- Every check below is its own statement, after the locks.
    IF NOT EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = v_case AND tr."nUserid" = v_user) THEN
      v_refuse := 'User not in case';
    ELSIF EXISTS (SELECT 1 FROM public."UserMaster" um WHERE um."nUserid" = v_user AND um."isAdmin") THEN
      v_refuse := 'Not allowed';
    END IF;
  END IF;
  IF v_refuse IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, v_refuse AS value;
    RETURN ref;
  END IF;

  IF v_state = 'role' THEN
    UPDATE public."UserPermissionOverride" o
       SET "bActive" = false, "nUpdateId" = v_master, "dUpdateDt" = now()
     WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."nPMid" = v_pm AND o."bActive";
    -- Back to the role's value for this permission.
    IF EXISTS (SELECT 1 FROM public.et_user_role_denied(v_case, v_user) d WHERE d."nPMid" = v_pm) THEN
      INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt")
      SELECT v_case, v_pm, v_user, now()
       WHERE NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                          WHERE up."nCaseid" = v_case AND up."nUserid" = v_user AND up."nPMid" = v_pm);
    ELSE
      DELETE FROM public."UserPermission" up
       WHERE up."nCaseid" = v_case AND up."nUserid" = v_user AND up."nPMid" = v_pm;
    END IF;
  ELSE
    INSERT INTO public."UserPermissionOverride" ("nCaseid", "nUserid", "nPMid", "bAllow", "bActive", "nCreateId", "nUpdateId", "dUpdateDt")
    VALUES (v_case, v_user, v_pm, v_state = 'allow', true, v_master, v_master, now())
    ON CONFLICT ("nCaseid", "nUserid", "nPMid")
    DO UPDATE SET "bAllow" = EXCLUDED."bAllow", "bActive" = true, "nUpdateId" = EXCLUDED."nUpdateId", "dUpdateDt" = EXCLUDED."dUpdateDt";
  END IF;
  INSERT INTO public."UserPermissionOverrideLog" ("nCaseid", "nUserid", "nPMid", "cAction", "nMasterid")
  VALUES (v_case, v_user, v_pm, v_state, v_master);
  PERFORM public.et_user_overrides_apply(v_case, ARRAY[v_user]);

  SELECT CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END INTO o_override
    FROM public."UserPermissionOverride" o
   WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."nPMid" = v_pm AND o."bActive";
  o_value := NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                          WHERE up."nCaseid" = v_case AND up."nUserid" = v_user AND up."nPMid" = v_pm);
  OPEN ref FOR SELECT 1 AS msg, 'Updated'::text AS value, v_user AS "nUserid", v_pm AS "nPMid",
                      o_override AS "cOverride", o_value AS "bValue";
  RETURN ref;
END $fn$;

-- Replaced (previous body: sp-audit/sp/public/et_pm_user_modules.sql): per module bValue as before, plus cType, bRole
-- (allowed by the role) and cOverride; a person with no TeamRelation row in the case: one row { msg -1, User not in case }.
CREATE OR REPLACE FUNCTION public.et_pm_user_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $fn$
declare v_case uuid; v_user uuid;
BEGIN

v_case := NULLIF(parameter ->>'nCaseid','')::uuid;
v_user := NULLIF(parameter ->>'nUserid','')::uuid;

if v_case is null or v_user is null
   or not exists (select 1 from public."TeamRelation" tr where tr."nCaseid" = v_case and tr."nUserid" = v_user) then
	OPEN ref1 FOR
	select -1 as msg, 'User not in case'::text as value;
	RETURN NEXT ref1;
	RETURN;
end if;

OPEN ref1 FOR
select p."nPMid", p."cModule", p."cType",
	-- allowed now: no denial row (as before)
	not exists (select 1 from public."UserPermission" up
	             where up."nCaseid" = v_case and up."nUserid" = v_user and up."nPMid" = p."nPMid") as "bValue",
	-- allowed by the person's role(s) in the case
	not exists (select 1 from public.et_user_role_denied(v_case, v_user) d where d."nPMid" = p."nPMid") as "bRole",
	-- the active individual change, if any
	(select case when o."bAllow" then 'allow' else 'deny' end
	   from public."UserPermissionOverride" o
	  where o."nCaseid" = v_case and o."nUserid" = v_user and o."nPMid" = p."nPMid" and o."bActive") as "cOverride"
from public."PermissionModule" p
order by p."nSerial", p."nPMid";

RETURN NEXT ref1;

END;
$fn$;

-- Replaced (previous body: 2026-12-04b_role_team_independent.up.sql): rows { t, u, r, b } gain o (the person's number of
-- active individual changes in the case).
CREATE OR REPLACE FUNCTION public.et_admin_case_assignedusers(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $fn$

declare nUserid uuid;nCaseid uuid;

BEGIN

nUserid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
/*
select * from et_admin_case_assignedusers ('{"nCaseid":"22-uuid-format","nMasterid":"2-uuid-format"}','refcursor'); FETCH All in "refcursor";

*/

open ref for
select tr."nTeamid" as t,tr."nUserid" as u,tr."nRoleid" as r,
	-- 2026-12-04 case roles: b = the default role a custom role is based on, else NULL
	NULLIF(public.et_role_base(tr."nRoleid"), tr."nRoleid") as b,
	-- 2026-12-08 individual changes: o = the person's number of active individual changes in this case
	(select count(*)::int from public."UserPermissionOverride" o
	  where o."nCaseid" = tr."nCaseid" and o."nUserid" = tr."nUserid" and o."bActive") as o
from "TeamRelation" tr
where tr."nCaseid" = nCaseid;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$fn$;

COMMIT;
