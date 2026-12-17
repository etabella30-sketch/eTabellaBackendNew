-- 2026-12-10f_person_team_catalogue_changes.up.sql
--
-- Why
-- ---
-- Owner 2026-12-10 ("update this as well as per case admin"; plan docs/superpowers/plans/2026-12-10-person-dialog-case-list.md
-- in the front-end repo): the Permissions dialog of ONE PERSON and of ONE TEAM in a case lists the same 131 permissions as
-- the case role page, each with From role / Allow / Deny. 15 of them are legacy modules (nPMid): their person and team
-- changes already exist (2026-12-08 Migration A and D) and stay exactly as they are. The other 116 (catalogue keys with
-- no nPMid that the case page shows, "bShowCase") have role values only. This script adds the person and team changes of
-- those keys.
--
-- Design
-- ------
--   * Additive only: four new tables and seven new functions. No existing table, row or function body changes.
--   * Nothing enforces these keys yet (as with the role values of 2026-12-09c / 2026-12-10): the effective value is
--     computed when read and copied nowhere. "UserPermission" and the legacy tables are never written here.
--   * Per person (and per team) and key one of three states: From role (no active row), Allow, Deny. A change put back to
--     From role is kept with "bActive" false. No function of this script deletes a row of any table.
--   * Order, top wins (as Migration D): the person's own change; the team's change; the role. A person on two or more
--     teams of the case: Deny wins when their teams disagree. A team change is skipped for a super admin
--     ("UserMaster"."isAdmin") and for a holder of the Case Admin role in the case (8632ee5c-..., or a custom role based on
--     it: et_role_base), as et_team_perm_verdict does.
--   * The role's value of a key for a person = on in EVERY role the person holds in the case (one per "TeamRelation" row
--     with a role), as et_case_role_on (2026-12-10b) answers it; no role row = off. Deny wins, as with the legacy modules.
--   * Only keys the case role page shows may be changed (nPMid IS NULL AND "bShowCase"): a legacy key has its own route,
--     and a key hidden in a case (super admin page only) is refused. The read functions list exactly those keys.
--   * Owner decision D1 (2026-12-10): a change stays until it is changed or the person is reset to the role; a role
--     change, a move between teams or leaving the case does not clear it. D2: "Reset to role" clears these changes too
--     (coreapi's permission/resetpermission calls et_pm_user_catalogue_reset after the legacy reset).
--   * Who: each function checks the caller (nMasterid) with et_case_role_allowed (2026-12-10: a super admin, or an ACTIVE
--     Case Admin of THAT case) and answers 'Not allowed' to anyone else. coreapi adds its own target rules in front
--     (CaseAdminMiddleware; never the caller's own changes; a Case Admin's only by a super admin; the team in the case).
--     A super admin target is refused, as et_pm_user_override_set does.
--   * Locks: the writers take the keys of et_pm_user_override_set in its order (the global roles key shared,
--     'et_case_rolebuilder:' || case, 'et_user_perm:' || case), so they run one after the other with every role and
--     permission change of the case. The read functions take no lock.
--   * One call = one statement = one transaction.
--
-- What
-- ----
--   New tables (empty; created only when missing):
--     "UserCatalogueOverride"     "nUCOid" uuid PK default gen_random_uuid(), "nCaseid" uuid NOT NULL, "nUserid" uuid NOT
--         NULL, "cKey" text NOT NULL REFERENCES "PermissionCatalogue"("cKey"), "bAllow" boolean NOT NULL, "bActive" boolean
--         NOT NULL default true, "nCreateId" uuid, "dCreateDt" timestamptz default now(), "nUpdateId" uuid, "dUpdateDt"
--         timestamptz. Unique ("nCaseid", "nUserid", "cKey"); index ("nCaseid", "nUserid") WHERE "bActive".
--     "UserCatalogueOverrideLog"  "nLogid" uuid PK default gen_random_uuid(), "nCaseid" uuid NOT NULL, "nUserid" uuid NOT
--         NULL, "cKey" text (NULL = all of the person's changes), "cAction" text NOT NULL CHECK in ('allow', 'deny',
--         'role', 'reset-all'), "nMasterid" uuid, "dLogDt" timestamptz NOT NULL default now(). Append only.
--     "TeamCatalogueOverride"     as "UserCatalogueOverride" with "nTCOid" and "nTeamid" for "nUserid".
--     "TeamCatalogueOverrideLog"  as "UserCatalogueOverrideLog" with "nTeamid"; "cAction" in ('allow', 'deny', 'role').
--   New functions:
--     et_user_catalogue_role(p_case uuid, p_user uuid) RETURNS TABLE("cKey" text), STABLE
--         The new keys (nPMid NULL) on in every role the person holds in the case.
--     et_team_catalogue_verdict(p_case uuid, p_user uuid) RETURNS TABLE("cKey" text, "bAllow" boolean), STABLE
--         The verdict of the person's teams' active changes (Deny wins); no row for a super admin or a Case Admin holder.
--     et_pm_user_catalogue(json, refcursor) RETURNS SETOF refcursor    in { nMasterid, nCaseid, nUserid }
--         One row per key the case page shows that has no nPMid, in "nShowOrder": { cKey, bRole, cTeam ('allow' | 'deny'
--         | null), cOverride ('allow' | 'deny' | null), bValue (own change, else team, else role) }.
--         Refusals, one row { msg -1, value }: 'Invalid request' (an id missing or not a uuid), 'Not allowed' (the
--         caller), 'User not in case' (no "TeamRelation" row in the case).
--     et_pm_user_catalogue_set(json, refcursor) RETURNS refcursor      in { nMasterid, nCaseid, nUserid, cKey, cState }
--         Refusals, nothing written, in this order: 'Invalid request' (an id missing or not a uuid; cState not 'role',
--         'allow' or 'deny'; cKey not a key the case page shows without nPMid), 'Not allowed' (the caller); after the
--         locks: 'User not in case', 'Not allowed' (the person is a super admin).
--         Success { msg 1, value 'Updated', nUserid, cKey, cOverride, bValue }: 'allow' / 'deny' inserts the row or sets
--         it to that state and active, and logs; 'role' makes an active row inactive and logs (no active row: nothing
--         written, no log).
--     et_pm_team_catalogue(json, refcursor) RETURNS SETOF refcursor    in { nMasterid, nCaseid, nTeamid?, nRoleid? }
--         The same keys: { cKey, bRole (on in the role picked, null without a valid one), cOverride (the team's change) }.
--         Refusals: 'Invalid request', 'Not allowed', 'Team not in case' (a team given that is not a team of the case).
--     et_pm_team_catalogue_set(json, refcursor) RETURNS refcursor      in { nMasterid, nCaseid, nTeamid, cKey, cState }
--         As et_pm_user_catalogue_set for a team; after the locks 'Team not in case'. Success { msg 1, value 'Updated',
--         nTeamid, cKey, cOverride, nMembers (people of the team in the case) }.
--     et_pm_user_catalogue_reset(json, refcursor) RETURNS refcursor    in { nMasterid, nCaseid, nUserid }
--         Makes every active change of the person in the case inactive; one log row ('reset-all', cKey NULL) when there
--         was one. Refusals: 'Invalid request', 'Not allowed' (the caller). Success { msg 1, value 'Reset', nCleared }.
--         Running it again changes nothing (nCleared 0).
--
-- Rows
-- ----
-- This script deletes and changes NO row: it creates four empty tables and seven functions.
--
-- Safety
-- ------
--   * One transaction; the database guard of the other 2026-11/12 migrations: etabella_tech_uuid only, unless the session
--     setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: after 2026-12-10e (the "bShowCase" column must exist) and 2026-12-10b (et_case_role_on); the script
--     refuses otherwise.
--   * Drift guard: each of the seven functions must be missing (first run; then none of the four tables may exist) or have
--     this script's own body (a second run changes nothing). Anything else stops with "Drift". Body hash =
--     md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))).
--       et_user_catalogue_role(uuid, uuid)            c52ff75642950355cf0b2cdd0304b2f0
--       et_team_catalogue_verdict(uuid, uuid)         b093c1662b9af8a2d833df16b2b5c971
--       et_pm_user_catalogue(json, refcursor)         a6c3b250ac9e486cd7cfc7e154b117b3
--       et_pm_user_catalogue_set(json, refcursor)     39fe0b19460864600df668b4e119c418
--       et_pm_team_catalogue(json, refcursor)         b124062d60e1d5e46bf5d74d0c5c6f77
--       et_pm_team_catalogue_set(json, refcursor)     7e335c9f1b02f5b1fee189b77d450f1b
--       et_pm_user_catalogue_reset(json, refcursor)   d6e8f8d0a14a7dd7eafd532d2c430fc8
--   * Test: 2026-12-10f_person_team_catalogue_changes.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10f_person_team_catalogue_changes.down.sql. It DROPS the four tables (destructive once they hold
--     rows) and refuses unless the session setting etabella.drop_catalogue_overrides is 'yes'.
-- Read-only check before applying ('ready' = first run, 'applied' = ran before, 'refuse' = see the guard):
--   SELECT CASE WHEN count(p.oid) = 0 AND to_regclass('public."UserCatalogueOverride"') IS NULL
--                    AND to_regclass('public."UserCatalogueOverrideLog"') IS NULL AND to_regclass('public."TeamCatalogueOverride"') IS NULL
--                    AND to_regclass('public."TeamCatalogueOverrideLog"') IS NULL THEN 'ready'
--               WHEN count(p.oid) = 7 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) THEN 'applied'
--               ELSE 'refuse' END AS verdict
--     FROM (VALUES <the seven (signature, hash) pairs above>) f(sig, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-10f_person_team_catalogue_changes.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';

-- Guards (see the header). They run before anything is created; a refusal leaves the database as it was.
DO $$
DECLARE
  n_own int; n_any int;
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'PermissionCatalogue' AND column_name = 'bShowCase')
     OR to_regprocedure('public.et_case_role_on(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_case_role_allowed(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_base(uuid)') IS NULL
     OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Drift: a prerequisite is missing (apply 2026-12-10b and 2026-12-10e first); nothing was changed';
  END IF;
  SELECT count(p.oid),
         count(p.oid) FILTER (WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own)
    INTO n_any, n_own
    FROM (VALUES ('public.et_user_catalogue_role(uuid, uuid)',          'c52ff75642950355cf0b2cdd0304b2f0'),
                 ('public.et_team_catalogue_verdict(uuid, uuid)',       'b093c1662b9af8a2d833df16b2b5c971'),
                 ('public.et_pm_user_catalogue(json, refcursor)',       'a6c3b250ac9e486cd7cfc7e154b117b3'),
                 ('public.et_pm_user_catalogue_set(json, refcursor)',   '39fe0b19460864600df668b4e119c418'),
                 ('public.et_pm_team_catalogue(json, refcursor)',       'b124062d60e1d5e46bf5d74d0c5c6f77'),
                 ('public.et_pm_team_catalogue_set(json, refcursor)',   '7e335c9f1b02f5b1fee189b77d450f1b'),
                 ('public.et_pm_user_catalogue_reset(json, refcursor)', 'd6e8f8d0a14a7dd7eafd532d2c430fc8')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
  IF n_any = 0 THEN
    IF to_regclass('public."UserCatalogueOverride"') IS NOT NULL OR to_regclass('public."UserCatalogueOverrideLog"') IS NOT NULL
       OR to_regclass('public."TeamCatalogueOverride"') IS NOT NULL OR to_regclass('public."TeamCatalogueOverrideLog"') IS NOT NULL THEN
      RAISE EXCEPTION 'Drift: a table of this script exists but none of its functions does (someone else''s table or a half-done run); nothing was changed';
    END IF;
  ELSIF NOT (n_any = 7 AND n_own = 7) THEN
    RAISE EXCEPTION 'Drift: % of the seven functions exist, % with this script''s body (see the header); nothing was changed', n_any, n_own;
  END IF;
END $$;

-- A person's change of a new permission: one row per case + person + key. Never deleted ("bActive" false = From role).
CREATE TABLE IF NOT EXISTS public."UserCatalogueOverride" (
  "nUCOid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL,
  "nUserid" uuid NOT NULL,
  "cKey" text NOT NULL REFERENCES public."PermissionCatalogue" ("cKey"),
  "bAllow" boolean NOT NULL,
  "bActive" boolean NOT NULL DEFAULT true,
  "nCreateId" uuid,
  "dCreateDt" timestamptz DEFAULT now(),
  "nUpdateId" uuid,
  "dUpdateDt" timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS "UserCatalogueOverride_case_user_key" ON public."UserCatalogueOverride" ("nCaseid", "nUserid", "cKey");
CREATE INDEX IF NOT EXISTS "UserCatalogueOverride_active" ON public."UserCatalogueOverride" ("nCaseid", "nUserid") WHERE "bActive";

-- The history of a person's changes: append only.
CREATE TABLE IF NOT EXISTS public."UserCatalogueOverrideLog" (
  "nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL,
  "nUserid" uuid NOT NULL,
  "cKey" text,
  "cAction" text NOT NULL CHECK ("cAction" IN ('allow', 'deny', 'role', 'reset-all')),
  "nMasterid" uuid,
  "dLogDt" timestamptz NOT NULL DEFAULT now()
);

-- A team's change of a new permission: one row per case + team + key. Never deleted.
CREATE TABLE IF NOT EXISTS public."TeamCatalogueOverride" (
  "nTCOid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL,
  "nTeamid" uuid NOT NULL,
  "cKey" text NOT NULL REFERENCES public."PermissionCatalogue" ("cKey"),
  "bAllow" boolean NOT NULL,
  "bActive" boolean NOT NULL DEFAULT true,
  "nCreateId" uuid,
  "dCreateDt" timestamptz DEFAULT now(),
  "nUpdateId" uuid,
  "dUpdateDt" timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS "TeamCatalogueOverride_case_team_key" ON public."TeamCatalogueOverride" ("nCaseid", "nTeamid", "cKey");
CREATE INDEX IF NOT EXISTS "TeamCatalogueOverride_active" ON public."TeamCatalogueOverride" ("nCaseid", "nTeamid") WHERE "bActive";

-- The history of a team's changes: append only.
CREATE TABLE IF NOT EXISTS public."TeamCatalogueOverrideLog" (
  "nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL,
  "nTeamid" uuid NOT NULL,
  "cKey" text,
  "cAction" text NOT NULL CHECK ("cAction" IN ('allow', 'deny', 'role')),
  "nMasterid" uuid,
  "dLogDt" timestamptz NOT NULL DEFAULT now()
);

-- The new keys on in every role the person holds in the case (no role row: none).
CREATE OR REPLACE FUNCTION public.et_user_catalogue_role(p_case uuid, p_user uuid)
RETURNS TABLE("cKey" text) LANGUAGE sql STABLE AS $fn$
  WITH r AS (SELECT DISTINCT tr."nRoleid" FROM public."TeamRelation" tr
              WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user AND tr."nRoleid" IS NOT NULL),
       o AS (SELECT r."nRoleid", public.et_case_role_on(p_case, r."nRoleid") AS keys FROM r)
  SELECT c."cKey"
    FROM public."PermissionCatalogue" c
   WHERE c."nPMid" IS NULL
     AND EXISTS (SELECT 1 FROM o)
     AND NOT EXISTS (SELECT 1 FROM o WHERE NOT (c."cKey" = ANY (o.keys)));
$fn$;

-- The verdict of the person's teams' active changes, Deny wins; none for a super admin or a Case Admin holder.
CREATE OR REPLACE FUNCTION public.et_team_catalogue_verdict(p_case uuid, p_user uuid)
RETURNS TABLE("cKey" text, "bAllow" boolean) LANGUAGE sql STABLE AS $fn$
  SELECT o."cKey", bool_and(o."bAllow")
    FROM public."TeamRelation" tr
    JOIN public."TeamCatalogueOverride" o
      ON o."nCaseid" = tr."nCaseid" AND o."nTeamid" = tr."nTeamid" AND o."bActive"
   WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user
     AND NOT EXISTS (SELECT 1 FROM public."UserMaster" sa WHERE sa."nUserid" = p_user AND sa."isAdmin")
     AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" ca
                      WHERE ca."nCaseid" = p_case AND ca."nUserid" = p_user
                        AND public.et_role_base(ca."nRoleid") = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
   GROUP BY o."cKey";
$fn$;

-- The person dialog: per key the case page shows without nPMid, the role's value, the team verdict, the own change and
-- the value now. Read only.
CREATE OR REPLACE FUNCTION public.et_pm_user_catalogue(parameter json, ref1 refcursor)
RETURNS SETOF refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_master uuid; v_case uuid; v_user uuid; v_ok boolean := true; v_refuse text;
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_user := NULLIF(parameter->>'nUserid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL OR v_user IS NULL THEN
    v_refuse := 'Invalid request';
  ELSIF NOT public.et_case_role_allowed(v_master, v_case) THEN
    v_refuse := 'Not allowed';
  ELSIF NOT EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = v_case AND tr."nUserid" = v_user) THEN
    v_refuse := 'User not in case';
  END IF;
  IF v_refuse IS NOT NULL THEN
    OPEN ref1 FOR SELECT -1 AS msg, v_refuse AS value;
    RETURN NEXT ref1;
    RETURN;
  END IF;
  OPEN ref1 FOR
  WITH role_on AS (SELECT r."cKey" FROM public.et_user_catalogue_role(v_case, v_user) r),
       team AS (SELECT v."cKey", v."bAllow" FROM public.et_team_catalogue_verdict(v_case, v_user) v),
       own AS (SELECT o."cKey", o."bAllow" FROM public."UserCatalogueOverride" o
                WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."bActive")
  SELECT c."cKey",
         EXISTS (SELECT 1 FROM role_on WHERE role_on."cKey" = c."cKey") AS "bRole",
         (SELECT CASE WHEN team."bAllow" THEN 'allow' ELSE 'deny' END FROM team WHERE team."cKey" = c."cKey") AS "cTeam",
         (SELECT CASE WHEN own."bAllow" THEN 'allow' ELSE 'deny' END FROM own WHERE own."cKey" = c."cKey") AS "cOverride",
         COALESCE((SELECT own."bAllow" FROM own WHERE own."cKey" = c."cKey"),
                  (SELECT team."bAllow" FROM team WHERE team."cKey" = c."cKey"),
                  EXISTS (SELECT 1 FROM role_on WHERE role_on."cKey" = c."cKey")) AS "bValue"
    FROM public."PermissionCatalogue" c
   WHERE c."nPMid" IS NULL AND c."bShowCase"
   ORDER BY c."nShowOrder";
  RETURN NEXT ref1;
END $fn$;

-- One new permission of one person in one case: Allow, Deny or From role. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_user_catalogue_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_master uuid; v_case uuid; v_user uuid; v_ok boolean := true;
  v_key text := parameter->>'cKey';
  v_state text := parameter->>'cState';
  v_refuse text; v_changed int := 1; o_override text; o_value boolean;
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_user := NULLIF(parameter->>'nUserid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL OR v_user IS NULL
     OR v_state IS NULL OR v_state NOT IN ('role', 'allow', 'deny')
     OR NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = v_key AND c."nPMid" IS NULL AND c."bShowCase") THEN
    v_refuse := 'Invalid request';
  ELSIF NOT public.et_case_role_allowed(v_master, v_case) THEN
    v_refuse := 'Not allowed';
  ELSE
    -- The keys of et_pm_user_override_set (2026-12-08 Migration A) in its order.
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
    UPDATE public."UserCatalogueOverride" o
       SET "bActive" = false, "nUpdateId" = v_master, "dUpdateDt" = now()
     WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."cKey" = v_key AND o."bActive";
    GET DIAGNOSTICS v_changed = ROW_COUNT;
  ELSE
    INSERT INTO public."UserCatalogueOverride" ("nCaseid", "nUserid", "cKey", "bAllow", "bActive", "nCreateId", "nUpdateId", "dUpdateDt")
    VALUES (v_case, v_user, v_key, v_state = 'allow', true, v_master, v_master, now())
    ON CONFLICT ("nCaseid", "nUserid", "cKey")
    DO UPDATE SET "bAllow" = EXCLUDED."bAllow", "bActive" = true, "nUpdateId" = EXCLUDED."nUpdateId", "dUpdateDt" = EXCLUDED."dUpdateDt";
  END IF;
  IF v_changed > 0 THEN
    INSERT INTO public."UserCatalogueOverrideLog" ("nCaseid", "nUserid", "cKey", "cAction", "nMasterid")
    VALUES (v_case, v_user, v_key, v_state, v_master);
  END IF;

  SELECT CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END INTO o_override
    FROM public."UserCatalogueOverride" o
   WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."cKey" = v_key AND o."bActive";
  o_value := COALESCE(o_override = 'allow',
                      (SELECT v."bAllow" FROM public.et_team_catalogue_verdict(v_case, v_user) v WHERE v."cKey" = v_key),
                      EXISTS (SELECT 1 FROM public.et_user_catalogue_role(v_case, v_user) r WHERE r."cKey" = v_key));
  OPEN ref FOR SELECT 1 AS msg, 'Updated'::text AS value, v_user AS "nUserid", v_key AS "cKey",
                      o_override AS "cOverride", o_value AS "bValue";
  RETURN ref;
END $fn$;

-- The team dialog: per key the case page shows without nPMid, the value of the role picked (null without a valid one)
-- and the team's change (none for a team not created yet). Read only.
CREATE OR REPLACE FUNCTION public.et_pm_team_catalogue(parameter json, ref1 refcursor)
RETURNS SETOF refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_master uuid; v_case uuid; v_team uuid; v_role uuid; v_ok boolean := true; v_refuse text; v_on text[];
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_team := NULLIF(parameter->>'nTeamid', '')::uuid;
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL THEN
    v_refuse := 'Invalid request';
  ELSIF NOT public.et_case_role_allowed(v_master, v_case) THEN
    v_refuse := 'Not allowed';
  ELSIF v_team IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."nTeamid" = v_team AND tm."nCaseid" = v_case) THEN
    v_refuse := 'Team not in case';
  END IF;
  IF v_refuse IS NOT NULL THEN
    OPEN ref1 FOR SELECT -1 AS msg, v_refuse AS value;
    RETURN NEXT ref1;
    RETURN;
  END IF;
  -- A role that is not valid in the case (unknown, removed, a custom role of another case): as no role.
  IF v_role IS NOT NULL AND public.et_role_valid_for_case(v_role, v_case) THEN
    v_on := public.et_case_role_on(v_case, v_role);
  END IF;
  OPEN ref1 FOR
  SELECT c."cKey",
         CASE WHEN v_on IS NULL THEN NULL ELSE c."cKey" = ANY (v_on) END AS "bRole",
         (SELECT CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END
            FROM public."TeamCatalogueOverride" o
           WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."cKey" = c."cKey" AND o."bActive") AS "cOverride"
    FROM public."PermissionCatalogue" c
   WHERE c."nPMid" IS NULL AND c."bShowCase"
   ORDER BY c."nShowOrder";
  RETURN NEXT ref1;
END $fn$;

-- One new permission of one team in one case: Allow, Deny or From role. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_team_catalogue_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_master uuid; v_case uuid; v_team uuid; v_ok boolean := true;
  v_key text := parameter->>'cKey';
  v_state text := parameter->>'cState';
  v_refuse text; v_changed int := 1; o_override text; v_members int;
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_team := NULLIF(parameter->>'nTeamid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL OR v_team IS NULL
     OR v_state IS NULL OR v_state NOT IN ('role', 'allow', 'deny')
     OR NOT EXISTS (SELECT 1 FROM public."PermissionCatalogue" c WHERE c."cKey" = v_key AND c."nPMid" IS NULL AND c."bShowCase") THEN
    v_refuse := 'Invalid request';
  ELSIF NOT public.et_case_role_allowed(v_master, v_case) THEN
    v_refuse := 'Not allowed';
  ELSE
    -- The keys of et_pm_team_override_set (2026-12-08 Migration D) in its order.
    PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    IF NOT EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."nTeamid" = v_team AND tm."nCaseid" = v_case) THEN
      v_refuse := 'Team not in case';
    END IF;
  END IF;
  IF v_refuse IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, v_refuse AS value;
    RETURN ref;
  END IF;

  IF v_state = 'role' THEN
    UPDATE public."TeamCatalogueOverride" o
       SET "bActive" = false, "nUpdateId" = v_master, "dUpdateDt" = now()
     WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."cKey" = v_key AND o."bActive";
    GET DIAGNOSTICS v_changed = ROW_COUNT;
  ELSE
    INSERT INTO public."TeamCatalogueOverride" ("nCaseid", "nTeamid", "cKey", "bAllow", "bActive", "nCreateId", "nUpdateId", "dUpdateDt")
    VALUES (v_case, v_team, v_key, v_state = 'allow', true, v_master, v_master, now())
    ON CONFLICT ("nCaseid", "nTeamid", "cKey")
    DO UPDATE SET "bAllow" = EXCLUDED."bAllow", "bActive" = true, "nUpdateId" = EXCLUDED."nUpdateId", "dUpdateDt" = EXCLUDED."dUpdateDt";
  END IF;
  IF v_changed > 0 THEN
    INSERT INTO public."TeamCatalogueOverrideLog" ("nCaseid", "nTeamid", "cKey", "cAction", "nMasterid")
    VALUES (v_case, v_team, v_key, v_state, v_master);
  END IF;

  SELECT CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END INTO o_override
    FROM public."TeamCatalogueOverride" o
   WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."cKey" = v_key AND o."bActive";
  SELECT count(DISTINCT tr."nUserid") INTO v_members
    FROM public."TeamRelation" tr
   WHERE tr."nCaseid" = v_case AND tr."nTeamid" = v_team AND tr."nUserid" IS NOT NULL;
  OPEN ref FOR SELECT 1 AS msg, 'Updated'::text AS value, v_team AS "nTeamid", v_key AS "cKey",
                      o_override AS "cOverride", v_members AS "nMembers";
  RETURN ref;
END $fn$;

-- "Reset to role" of one person: every active change of the new permissions made inactive; one log row. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_user_catalogue_reset(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_master uuid; v_case uuid; v_user uuid; v_ok boolean := true; v_refuse text; v_cleared int := 0;
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_user := NULLIF(parameter->>'nUserid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL OR v_user IS NULL THEN
    v_refuse := 'Invalid request';
  ELSIF NOT public.et_case_role_allowed(v_master, v_case) THEN
    v_refuse := 'Not allowed';
  END IF;
  IF v_refuse IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, v_refuse AS value;
    RETURN ref;
  END IF;
  PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
  PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
  PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
  UPDATE public."UserCatalogueOverride" o
     SET "bActive" = false, "nUpdateId" = v_master, "dUpdateDt" = now()
   WHERE o."nCaseid" = v_case AND o."nUserid" = v_user AND o."bActive";
  GET DIAGNOSTICS v_cleared = ROW_COUNT;
  IF v_cleared > 0 THEN
    INSERT INTO public."UserCatalogueOverrideLog" ("nCaseid", "nUserid", "cKey", "cAction", "nMasterid")
    VALUES (v_case, v_user, NULL, 'reset-all', v_master);
  END IF;
  OPEN ref FOR SELECT 1 AS msg, 'Reset'::text AS value, v_cleared AS "nCleared";
  RETURN ref;
END $fn$;

-- After: the seven bodies are this script's own (the same hashes as the guard).
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n
    FROM (VALUES ('public.et_user_catalogue_role(uuid, uuid)',          'c52ff75642950355cf0b2cdd0304b2f0'),
                 ('public.et_team_catalogue_verdict(uuid, uuid)',       'b093c1662b9af8a2d833df16b2b5c971'),
                 ('public.et_pm_user_catalogue(json, refcursor)',       'a6c3b250ac9e486cd7cfc7e154b117b3'),
                 ('public.et_pm_user_catalogue_set(json, refcursor)',   '39fe0b19460864600df668b4e119c418'),
                 ('public.et_pm_team_catalogue(json, refcursor)',       'b124062d60e1d5e46bf5d74d0c5c6f77'),
                 ('public.et_pm_team_catalogue_set(json, refcursor)',   '7e335c9f1b02f5b1fee189b77d450f1b'),
                 ('public.et_pm_user_catalogue_reset(json, refcursor)', 'd6e8f8d0a14a7dd7eafd532d2c430fc8')) f(sig, own)
    JOIN pg_proc p ON p.oid = to_regprocedure(f.sig)
   WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own;
  IF n <> 7 THEN
    RAISE EXCEPTION 'After-check failed: % of the seven functions have this script''s body; rolled back', n;
  END IF;
END $$;

COMMIT;
