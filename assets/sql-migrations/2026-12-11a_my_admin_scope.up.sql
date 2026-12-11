-- 2026-12-11a_my_admin_scope.up.sql
--
-- Why
-- ---
-- Owner 2026-12-11 (plan docs/superpowers/plans/2026-12-11-role-layouts-and-case-card.md in the front-end repo, decisions
-- D1-D10 approved "as recommended"): two admin layouts. A super admin keeps the platform admin; a CASE ADMIN gets their
-- own admin, limited to the cases they administer, showing only what their permissions allow, card by card (Case card
-- first). The server and the front end need two answers about the SIGNED-IN user that nothing gives today:
--   * which cases do I administer (the case admin's "My cases");
--   * which permissions (catalogue keys) are on for me in this case (what the screens show and the server checks).
--
-- Design
-- ------
--   * Additive only: five new functions. No table, row or existing function body changes. Read only (STABLE / no
--     writes), no locks.
--   * Case admin of a case (D1) = an ACTIVE "TeamRelation" row of the person in the case with exactly the Case Admin role
--     (8632ee5c-...), as et_case_role_allowed (2026-12-10) and CaseAdminMiddleware decide it.
--   * A person's permissions in a case = the keys of "PermissionCatalogue" that are on for them:
--       - a super admin ("UserMaster"."isAdmin"): every key, in every case (D9);
--       - a person with no ACTIVE "TeamRelation" row in the case: none;
--       - a key with an old code (nPMid): on unless "UserPermission" holds a row for the person, case and module. That
--         table is the person's denied list (role denials + the person's and teams' changes, kept by et_perm_recompute),
--         the list permission/permissionlist answers. Read strictly: the module's switch ("PermissionEnforce") plays no
--         part here (D7; the app's own use of the 16 codes still follows the switches);
--       - a new key (no nPMid), the order of 2026-12-10f: the person's own active change ("UserCatalogueOverride"), else
--         the verdict of their teams' active changes ("TeamCatalogueOverride", Deny wins; skipped for a Case Admin
--         holder, i.e. a role based on Case Admin: et_role_base), else the role: on in EVERY role the person holds in the
--         case on an ACTIVE row (et_case_role_on), off without one. Unlike et_user_catalogue_role / et_team_catalogue_verdict
--         (the admin's Permissions dialog), only ACTIVE "TeamRelation" rows count here.
--   * A check (et_my_case_allows) also needs the case to exist, not to be archived (D10) and the person's access to the
--     case not to have ended (et_case_access_ended); a super admin passes always.
--   * "My cases" (et_my_admin_cases): the cases where the person is an active Case Admin, not archived, access not ended,
--     with View case (case.view_case) on for them (D7). Newest change first.
--
-- What
-- ----
--   et_my_case_catalogue(p_case uuid, p_user uuid) RETURNS TABLE("cKey" text), STABLE
--       The keys on for the person in the case (see above), in "nOrder".
--   et_my_case_allows(p_case uuid, p_user uuid, p_key text) RETURNS boolean, STABLE
--       Super admin: true. Otherwise the case exists, is not archived, the access has not ended, and p_key is in
--       et_my_case_catalogue. Any NULL argument or an unknown key: false.
--   et_my_admin_cases(p_user uuid) RETURNS TABLE("nCaseid" uuid, "cCasename" text, "cCaseno" text, "dUpdateDt"
--       timestamp, "nUsers" int, "nTeams" int, "jTeams" jsonb), STABLE
--       "nUsers" = people with an active row in the case; "nTeams" / "jTeams" = the case's teams with an active member
--       ([{ nTeamid, cTeamname, cClr }] by name).
--   et_pm_my_admin(json, refcursor) RETURNS refcursor        in { nMasterid }
--       { msg 1, bSuper, jCases: [{ nCaseid, cCasename, cCaseno, dUpdateDt, nUsers, nTeams, jTeams }] }.
--       Refusal { msg -1, value 'Invalid request' } when nMasterid is missing or not a uuid.
--   et_pm_my_catalogue(json, refcursor) RETURNS refcursor    in { nMasterid, nCaseid }
--       { msg 1, bSuper, bCaseAdmin, jOn: [keys] }. Refusals, one row { msg -1, value }: 'Invalid request' (an id missing
--       or not a uuid), 'Not in case' (not a super admin and no active row in the case).
--   coreapi passes the TOKEN's user as nMasterid (JwtMiddleware), never a value of the request.
--
-- Rows
-- ----
-- This script deletes and changes NO row: it creates five functions.
--
-- Safety
-- ------
--   * One transaction; the database guard of the other 2026-11/12 migrations: etabella_tech_uuid only, unless the session
--     setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: after 2026-12-10f (the override tables) and 2026-12-05 (et_case_access_ended); "CaseMaster" must have
--     "isArchived". The script refuses otherwise.
--   * Drift guard: each of the five functions must be missing (first run) or have this script's own body (a second run
--     changes nothing). Anything else stops with "Drift". Body hash = md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))).
--       et_my_case_catalogue(uuid, uuid)         9ed268ea0d9eddad35e455a2086fbaa4
--       et_my_case_allows(uuid, uuid, text)      b2ccf475b7b7df65ba0e3be602e06b67
--       et_my_admin_cases(uuid)                  cad038de2e52e4af299dcb1af02db0eb
--       et_pm_my_admin(json, refcursor)          94e7dfd0fe6f93a50aeb7a696344eebf
--       et_pm_my_catalogue(json, refcursor)      658f0e6b9c4ea388e004e0b824f80351
--   * Test: 2026-12-11a_my_admin_scope.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-11a_my_admin_scope.down.sql (drops the five functions; no data).
-- Read-only check before applying ('ready' = first run, 'applied' = ran before, 'refuse' = see the guard):
--   SELECT CASE WHEN count(p.oid) = 0 THEN 'ready'
--               WHEN count(p.oid) = 5 AND bool_and(md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own) THEN 'applied'
--               ELSE 'refuse' END AS verdict
--     FROM (VALUES <the five (signature, hash) pairs above>) f(sig, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-11a_my_admin_scope.up.sql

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
     OR to_regclass('public."UserCatalogueOverride"') IS NULL
     OR to_regclass('public."TeamCatalogueOverride"') IS NULL
     OR to_regclass('public."UserPermission"') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'CaseMaster' AND column_name = 'isArchived')
     OR to_regprocedure('public.et_case_role_on(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_base(uuid)') IS NULL
     OR to_regprocedure('public.et_case_access_ended(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Drift: a prerequisite is missing (apply 2026-12-05, 2026-12-10b and 2026-12-10f first; "CaseMaster"."isArchived" must exist); nothing was changed';
  END IF;
  SELECT count(p.oid),
         count(p.oid) FILTER (WHERE md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own)
    INTO n_any, n_own
    FROM (VALUES ('public.et_my_case_catalogue(uuid, uuid)',      '9ed268ea0d9eddad35e455a2086fbaa4'),
                 ('public.et_my_case_allows(uuid, uuid, text)',   'b2ccf475b7b7df65ba0e3be602e06b67'),
                 ('public.et_my_admin_cases(uuid)',               'cad038de2e52e4af299dcb1af02db0eb'),
                 ('public.et_pm_my_admin(json, refcursor)',       '94e7dfd0fe6f93a50aeb7a696344eebf'),
                 ('public.et_pm_my_catalogue(json, refcursor)',   '658f0e6b9c4ea388e004e0b824f80351')) f(sig, own)
    LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
  IF n_any <> 0 AND NOT (n_any = 5 AND n_own = 5) THEN
    RAISE EXCEPTION 'Drift: % of the five functions exist, % with this script''s body (see the header); nothing was changed', n_any, n_own;
  END IF;
END $$;

-- The keys on for a person in a case. See the header.
CREATE OR REPLACE FUNCTION public.et_my_case_catalogue(p_case uuid, p_user uuid)
RETURNS TABLE("cKey" text) LANGUAGE sql STABLE AS $fn$
  WITH sup AS (SELECT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_user AND u."isAdmin") AS yes),
       act AS (SELECT tr."nTeamid", tr."nRoleid" FROM public."TeamRelation" tr
                WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user AND tr."cStatus" = 'A'),
       roles AS (SELECT DISTINCT a."nRoleid" FROM act a WHERE a."nRoleid" IS NOT NULL),
       role_on AS (SELECT public.et_case_role_on(p_case, r."nRoleid") AS keys FROM roles r),
       ca AS (SELECT EXISTS (SELECT 1 FROM act a
                              WHERE public.et_role_base(a."nRoleid") = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid) AS yes),
       team AS (SELECT o."cKey", bool_and(o."bAllow") AS "bAllow"
                  FROM act a
                  JOIN public."TeamCatalogueOverride" o
                    ON o."nCaseid" = p_case AND o."nTeamid" = a."nTeamid" AND o."bActive"
                 WHERE NOT (SELECT yes FROM ca)
                 GROUP BY o."cKey"),
       own AS (SELECT o."cKey", o."bAllow" FROM public."UserCatalogueOverride" o
                WHERE o."nCaseid" = p_case AND o."nUserid" = p_user AND o."bActive")
  SELECT c."cKey"::text
    FROM public."PermissionCatalogue" c
   WHERE p_case IS NOT NULL AND p_user IS NOT NULL
     AND ((SELECT yes FROM sup)
          OR (EXISTS (SELECT 1 FROM act)
              AND CASE WHEN c."nPMid" IS NOT NULL THEN
                         NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                      WHERE up."nCaseid" = p_case AND up."nUserid" = p_user AND up."nPMid" = c."nPMid")
                       ELSE COALESCE((SELECT own."bAllow" FROM own WHERE own."cKey" = c."cKey"),
                                     (SELECT team."bAllow" FROM team WHERE team."cKey" = c."cKey"),
                                     (EXISTS (SELECT 1 FROM role_on)
                                      AND NOT EXISTS (SELECT 1 FROM role_on WHERE NOT (c."cKey" = ANY (role_on.keys)))))
                  END))
   ORDER BY c."nOrder";
$fn$;

-- May the person do p_key in the case now? See the header.
CREATE OR REPLACE FUNCTION public.et_my_case_allows(p_case uuid, p_user uuid, p_key text)
RETURNS boolean LANGUAGE sql STABLE AS $fn$
  SELECT COALESCE(
           p_case IS NOT NULL AND p_user IS NOT NULL AND p_key IS NOT NULL
           AND EXISTS (SELECT 1 FROM public."PermissionCatalogue" k WHERE k."cKey" = p_key)
           AND (EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_user AND u."isAdmin")
                OR (EXISTS (SELECT 1 FROM public."CaseMaster" cm WHERE cm."nCaseid" = p_case AND NOT COALESCE(cm."isArchived", false))
                    AND NOT public.et_case_access_ended(p_user, p_case)
                    AND EXISTS (SELECT 1 FROM public.et_my_case_catalogue(p_case, p_user) m WHERE m."cKey" = p_key))),
         false);
$fn$;

-- The cases a person administers ("My cases"). See the header.
CREATE OR REPLACE FUNCTION public.et_my_admin_cases(p_user uuid)
RETURNS TABLE("nCaseid" uuid, "cCasename" text, "cCaseno" text, "dUpdateDt" timestamp, "nUsers" int, "nTeams" int, "jTeams" jsonb)
LANGUAGE sql STABLE AS $fn$
  SELECT cm."nCaseid", cm."cCasename"::text, cm."cCaseno"::text, cm."dUpdateDt"::timestamp,
         (SELECT count(DISTINCT m."nUserid")::int FROM public."TeamRelation" m
           WHERE m."nCaseid" = cm."nCaseid" AND m."cStatus" = 'A'),
         (SELECT count(*)::int FROM public."TeamMaster" t
           WHERE t."nCaseid" = cm."nCaseid"
             AND EXISTS (SELECT 1 FROM public."TeamRelation" m WHERE m."nTeamid" = t."nTeamid" AND m."cStatus" = 'A')),
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('nTeamid', t."nTeamid", 'cTeamname', t."cTeamname", 'cClr', t."cClr")
                                    ORDER BY t."cTeamname", t."nTeamid"), '[]'::jsonb)
            FROM public."TeamMaster" t
           WHERE t."nCaseid" = cm."nCaseid"
             AND EXISTS (SELECT 1 FROM public."TeamRelation" m WHERE m."nTeamid" = t."nTeamid" AND m."cStatus" = 'A'))
    FROM public."CaseMaster" cm
   WHERE p_user IS NOT NULL
     AND EXISTS (SELECT 1 FROM public."TeamRelation" tr
                  WHERE tr."nCaseid" = cm."nCaseid" AND tr."nUserid" = p_user AND tr."cStatus" = 'A'
                    AND tr."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
     AND NOT COALESCE(cm."isArchived", false)
     AND NOT public.et_case_access_ended(p_user, cm."nCaseid")
     AND EXISTS (SELECT 1 FROM public.et_my_case_catalogue(cm."nCaseid", p_user) m WHERE m."cKey" = 'case.view_case')
   ORDER BY cm."dUpdateDt" DESC NULLS LAST, cm."cCasename", cm."nCaseid";
$fn$;

-- GET permission/myadmin. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_my_admin(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_user uuid; v_ok boolean := true;
BEGIN
  BEGIN
    v_user := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_user IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg,
           EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_user AND u."isAdmin") AS "bSuper",
           COALESCE((SELECT jsonb_agg(to_jsonb(m) - 'ordinality' ORDER BY m.ordinality)
                       FROM public.et_my_admin_cases(v_user) WITH ORDINALITY AS m), '[]'::jsonb) AS "jCases";
  RETURN ref;
END $fn$;

-- GET permission/mycatalogue. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_my_catalogue(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_user uuid; v_case uuid; v_ok boolean := true; v_super boolean;
BEGIN
  BEGIN
    v_user := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_user IS NULL OR v_case IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN ref;
  END IF;
  v_super := EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_user AND u."isAdmin");
  IF NOT v_super AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" tr
                                  WHERE tr."nCaseid" = v_case AND tr."nUserid" = v_user AND tr."cStatus" = 'A') THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not in case'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, v_super AS "bSuper",
           EXISTS (SELECT 1 FROM public.et_my_admin_cases(v_user) m WHERE m."nCaseid" = v_case) AS "bCaseAdmin",
           COALESCE((SELECT jsonb_agg(m."cKey" ORDER BY m.n)
                       FROM public.et_my_case_catalogue(v_case, v_user) WITH ORDINALITY m("cKey", n)), '[]'::jsonb) AS "jOn";
  RETURN ref;
END $fn$;

COMMIT;
