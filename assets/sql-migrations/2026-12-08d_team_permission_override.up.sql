-- 2026-12-08d_team_permission_override.up.sql
--
-- Why
-- ---
-- Team permission changes (design 2026-12-08 "Team permission changes", Task 1, "Migration D"). A team picks a role; the
-- admin then switches single permissions on or off for that team only (owner's example: the role has no Realtime, this
-- team gets Realtime). Owner decision 2026-12-08: a team change applies to everyone in the team, current and new members.
--
-- Design
-- ------
--   * "UserPermission" stays the single effective list every reader uses (a row = denied). Nothing that reads
--     permissions changes here.
--   * Per team and permission one of three states: From role (no active row), Allow, Deny. "TeamPermissionOverride" holds
--     one row per case + team + permission ("bAllow" true = Allow, false = Deny); a change put back to the role is kept
--     with "bActive" false. "TeamPermissionOverrideLog" is append only. No function of this script deletes a row of
--     either table.
--   * Order, top wins: the mandatory checks (account, membership, access limit, private groups, shares; not touched
--     here); the person's own change (Migration A); the team's change; the role. A person on two or more teams of the
--     case: Deny wins when their teams disagree (as with roles).
--   * Skipped: a team change never gives or takes a permission of a super admin (UserMaster."isAdmin") or of a holder of
--     the Case Admin role in the case (8632ee5c-e854-411c-b83d-c21656ad39ac, or a custom role based on it: et_role_base).
--     et_team_perm_verdict has no row for them, and et_perm_recompute does not touch their rows at all.
--   * Like Migration A's person layer, the team layer touches only permissions that have an active team change: older
--     per-person differences on other permissions stay exactly as they are (decision D8). Known consequence (design):
--     when a team change is put back to From role, the members get the role's value for that one permission; an older
--     per-person difference on that same permission is not restored.
--   * Locks: the order of et_pm_user_override_set (Migration A): the global roles key shared,
--     hashtextextended('et_case_rolebuilder:' || case, 0), then hashtextextended('et_user_perm:' || case, 0), each taken
--     before the first row of the case is held or written. et_perm_recompute takes the et_user_perm key itself (its
--     callers hold the earlier keys already, or take none of them).
--   * One call = one statement = one transaction: a failure inside (for instance in the "UserPermission" write) leaves the
--     team change rows, the log and "UserPermission" exactly as they were (test T15).
--
-- What
-- ----
--   New tables (empty; created only when missing):
--     "TeamPermissionOverride"     "nTPOid" uuid PK default gen_random_uuid(), "nCaseid" uuid NOT NULL, "nTeamid" uuid NOT
--         NULL, "nPMid" int NOT NULL, "bAllow" boolean NOT NULL, "bActive" boolean NOT NULL default true, "nCreateId" uuid,
--         "dCreateDt" timestamptz default now(), "nUpdateId" uuid, "dUpdateDt" timestamptz.
--         Unique index ("nCaseid", "nTeamid", "nPMid"); index ("nCaseid", "nTeamid") WHERE "bActive".
--     "TeamPermissionOverrideLog"  "nLogid" uuid PK default gen_random_uuid(), "nCaseid" uuid NOT NULL, "nTeamid" uuid NOT
--         NULL, "nPMid" int (NULL = all of the team's changes), "cAction" text NOT NULL, one of 'allow', 'deny', 'role',
--         'cleared-team-removed' (CHECK), "nMasterid" uuid, "dLogDt" timestamptz NOT NULL default now().
--   New functions:
--     et_team_perm_verdict(p_case uuid, p_user uuid) RETURNS TABLE("nPMid" int, "bAllow" boolean), STABLE
--         The team verdict for the person: over the person's "TeamRelation" rows of the case (any status) and the active
--         changes of those teams, one row per permission, "bAllow" false when any of the teams denies (Deny wins). No row
--         at all for a skipped person (see the design).
--     et_perm_recompute(p_case uuid, p_users uuid[], p_pms int[]) RETURNS void
--         For those people (with a "TeamRelation" row in the case, not skipped) and those permissions (that exist in
--         "PermissionModule"): denied = the person's active change if any, else the team verdict if any, else the role
--         (et_user_role_denied); the "UserPermission" row is removed, or added once when missing, to match. A NULL case,
--         NULL or empty users or permissions: nothing.
--     et_pm_team_override_set(parameter json, ref refcursor) RETURNS refcursor
--         in { nMasterid, nCaseid, nTeamid, nPMid, cState ('role' | 'allow' | 'deny') }, all required. One row back.
--         Refusals { msg -1, value }, nothing written, in this order:
--           'Invalid request'   an id missing, empty or not a uuid; nPMid not a whole number or not in
--                               "PermissionModule"; cState not exactly one of the three;
--           'Team not in case'  nTeamid is not a team of nCaseid (checked after the locks).
--         Success { msg 1, value 'Updated', nTeamid, nPMid, cOverride ('allow' | 'deny' | null), nMembers (the team's
--         members in the case, skipped people included) }:
--           'allow' / 'deny': the team's row for the permission is inserted, or updated to that state and active;
--           'role': an active row is made inactive (who, when); no row is made when there is none;
--           then one log row, then et_perm_recompute(case, members of the team, ARRAY[permission]).
--           'role' when the team has no active change on that permission is a no-op: nothing is written (no row, no log
--           row, no recompute: an older per-person difference on it stays); the answer is the same success row.
--         Who may call it (super admin, or Case Admin of the case) is decided by coreapi.
--     et_pm_team_modules(parameter json, ref1 refcursor) RETURNS SETOF refcursor
--         in { nCaseid, nTeamid (absent for a team not created yet), nRoleid (optional: the role picked in the dialog) }.
--         Per module { nPMid, cModule, cType, bRole (allowed by et_role_denials(case, role); null without a role or
--         with a role that is not valid in the case), cOverride (the team's active change: 'allow' | 'deny' | null) },
--         ordered by "nSerial", "nPMid". Read only. Refused, one row { msg -1, value }: 'Invalid request' (nCaseid
--         missing, an id that is not a uuid), 'Team not in case' (nTeamid given and not a team of nCaseid).
--   Replaced (names, parameters and answers as before; the previous body copied, only this added):
--     et_user_overrides_apply(uuid, uuid[])       previous body: 2026-12-08_user_permission_override.up.sql
--         The team layer first: for each person of the case (p_users NULL = everyone) and each permission with a team
--         verdict, where the person has no active change of their own on it: an Allow removes the denial row(s), a Deny
--         adds one when there is none. Then the person layer, as before. The six role-level writers (Migration B) call
--         it, so a role toggle, a role reset and the global apply keep a team change. The team part is skipped when the
--         case has no active team change (one EXISTS): such a case costs what it cost before.
--     et_user_override_drift(uuid)                previous body: 2026-12-08_user_permission_override.up.sql
--         As before, plus a team effect that is missing: 'team-allow-but-denied' / 'team-deny-but-allowed' (people on a
--         team with an active change, no own active change on that permission).
--     et_pm_user_modules(json, refcursor)         previous body: 2026-12-08_user_permission_override.up.sql
--         Each row gains cTeam ('allow' | 'deny' | null): the team verdict for the person (null for a skipped person).
--     et_user_team_management(json, refcursor)    previous body: 2026-12-08c_team_default_role.up.sql
--         A team given (join, move, role change): the per-case key first; the permissions with an active change on the
--         new team or on a team the person is on now are recomputed for the person after the membership write.
--         Removed from the case: as before (their rows go).
--     et_admin_case_teamsetup(json, refcursor)    previous body: 2026-12-08c_team_default_role.up.sql
--         For each person the call adds (new to the case) or moves (a row on another team): the permissions with an
--         active change on the team they go to or on a team they are on now, recomputed after the membership writes.
--     et_teambuilder(json, refcursor)             previous body: 2026-12-08c_team_default_role.up.sql
--         'D' (after its refusals): the three keys; the team's active changes are marked inactive (who, when; no row
--         removed) and ONE log row 'cleared-team-removed' (no module) is written; the members who leave the case with
--         the team are recomputed before their membership rows go (their remaining rows then hold the role's value), the
--         members who stay in the case (on another team too) after. Then every member who stays in the case gets
--         et_user_overrides_apply (the layer of the team(s) they stay on), also when the removed team had no change.
--     et_teams(json, refcursor)                   previous body: 2026-12-08c_team_default_role.up.sql
--         Each row gains "nPermChanges" int: the number of the team's active changes.
--     et_global_userrole_set(json, refcursor)     previous body: 2026-12-08b_override_survives_role_writes.up.sql
--         A person's role change from the users list: after the person's rows are rewritten to the new role's,
--         et_user_overrides_apply(case, ARRAY[person]) lays the team layer on top again (none when the new role is Case
--         Admin or based on it).
--     et_pm_reset_permission(json, refcursor)     previous body: 2026-12-08b_override_survives_role_writes.up.sql
--         Per person ("Reset to role"): after the person's rows are rewritten to the role's, et_user_overrides_apply(case,
--         ARRAY[person]) lays the team layer on top again; the person's own changes are cleared as before. The role
--         branch is unchanged (it calls et_user_overrides_apply already).
--     et_pm_update_modules(json, refcursor)       previous body: 2026-12-08b_override_survives_role_writes.up.sql
--         Per user (the old per-user call): the value sent is compared with the value the person has without an own
--         change, the team verdict when there is one, else the role's value; 'role' only when equal, else 'allow' /
--         'deny'. So a Deny where the team allows (or an Allow where it denies) is kept as the person's own change. The
--         role branch is unchanged.
--
-- Rows
-- ----
-- This script deletes and changes NO row: it creates two empty tables and fourteen function bodies (test T01: every row of
-- every table is the same before and after).
-- When they are CALLED: et_pm_team_override_set writes the two new tables and, through et_perm_recompute, the
-- "UserPermission" rows of the team's members for that one permission; et_user_overrides_apply, et_perm_recompute and
-- the two member functions write "UserPermission" rows of the people named for the permissions a team change decides;
-- et_teambuilder 'D' marks the team's changes inactive, writes one log row and recomputes its members.
--
-- Safety
-- ------
--   * One transaction; the same database guard as the other 2026-11/12 migrations: etabella_tech_uuid only, unless the
--     session setting etabella.expected_database names another database (the scratch test sets it).
--   * Release order: after 2026-12-08_user_permission_override (A), 2026-12-08b_override_survives_role_writes (B) and
--     2026-12-08c_team_default_role (C); the script refuses otherwise. Roll back in reverse: this one first.
--   * Drift guard: see below. The guards run before anything is created; a refusal leaves the database as it was.
--   * Test: 2026-12-08d_team_permission_override.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-08d_team_permission_override.down.sql. It DROPS the two tables (destructive once they hold rows)
--     and refuses unless the session setting etabella.drop_team_permission_overrides is 'yes'.
--
-- Drift guard
-- -----------
-- Before creating anything the script hashes the live body of each function, if there is one, as
-- md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and runs only when:
--   function                                              previous body                      this script's own
--   et_user_overrides_apply(uuid, uuid[])                 20daf3df210d024be06cf8b555fb437a   1014cfc790777295115b0d56ec2ee7c7
--   et_pm_user_modules(json, refcursor)                   d7ee6dbedd41ffc70d224d367dc2a419   b899551278bba3e7918ceef9b80d05df
--   et_user_override_drift(uuid)                          1bacc83581f25a3e3b1cb12d115f7d56   713e727093b252d4af9553ea44ce2b04
--   et_user_team_management(json, refcursor)              9d1e170da5aace729965b2abd09ffc01   2603a5df3df3bf87d76a07680c869044
--   et_admin_case_teamsetup(json, refcursor)              961562bed59bb493fa69b00169376c4c   dfa8415343e38db907ca4919cc0e7f08
--   et_teambuilder(json, refcursor)                       447eadf4b303347c716f84a19fa73865   49144d1b8763ad3b77555e9ad1e54fd5
--   et_teams(json, refcursor)                             ea48543aece9653edf73566f3d08b69c   84f75f88c2ad0a86444af9698773bfed
--   et_pm_update_modules(json, refcursor)                 4a8be982853c0078b29959da3be8cdc1   e77d529a5e40ee21fd4f201d22983ca1
--   et_pm_reset_permission(json, refcursor)               07ee724dcf4bee710cbc6356f0a8e1bd   bea9107e9cefb26fc01d914f1b82efe4
--   et_global_userrole_set(json, refcursor)               632efb211492c92e0137082d7db3f037   ac6713af943276adc1fffd17b5387034
--   et_team_perm_verdict(uuid, uuid)                    (missing)                          8fafa47304927c0dc0d61277d2808e0a
--   et_perm_recompute(uuid, uuid[], integer[])            (missing)                          19500f5abdd2e6512a5e0de8f959c38d
--   et_pm_team_override_set(json, refcursor)              (missing)                          92fa014da49c5585b207715f807ddce8
--   et_pm_team_modules(json, refcursor)                   (missing)                          c7778fdd79657b846774e79c0c85273e
-- Each must have its previous body (first run) or this script's own (a second run changes nothing). Anything else (a
-- hand edit, a function of that name made by someone else, a later migration's version) stops with "Drift". On a first
-- run (none of the four new functions exists) neither table may exist: a table of that name is someone else's or a
-- half-done run. The hashes were computed from this file's text and checked after loading it.
-- Read-only check before applying (state must be 'previous' for the first ten and 'missing' for the others; 'already'
-- = this script ran before), and the two tables must not exist:
--   SELECT f.sig, md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) AS live,
--          CASE WHEN p.oid IS NULL THEN 'missing'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.own THEN 'already'
--               WHEN md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) = f.prev THEN 'previous'
--               ELSE 'differs' END AS state
--     FROM (VALUES ('public.et_user_overrides_apply(uuid, uuid[])', '20daf3df210d024be06cf8b555fb437a', '1014cfc790777295115b0d56ec2ee7c7'),
--                  ('public.et_pm_user_modules(json, refcursor)', 'd7ee6dbedd41ffc70d224d367dc2a419', 'b899551278bba3e7918ceef9b80d05df'),
--                  ('public.et_user_override_drift(uuid)', '1bacc83581f25a3e3b1cb12d115f7d56', '713e727093b252d4af9553ea44ce2b04'),
--                  ('public.et_user_team_management(json, refcursor)', '9d1e170da5aace729965b2abd09ffc01', '2603a5df3df3bf87d76a07680c869044'),
--                  ('public.et_admin_case_teamsetup(json, refcursor)', '961562bed59bb493fa69b00169376c4c', 'dfa8415343e38db907ca4919cc0e7f08'),
--                  ('public.et_teambuilder(json, refcursor)', '447eadf4b303347c716f84a19fa73865', '49144d1b8763ad3b77555e9ad1e54fd5'),
--                  ('public.et_teams(json, refcursor)', 'ea48543aece9653edf73566f3d08b69c', '84f75f88c2ad0a86444af9698773bfed'),
--                  ('public.et_pm_update_modules(json, refcursor)', '4a8be982853c0078b29959da3be8cdc1', 'e77d529a5e40ee21fd4f201d22983ca1'),
--                  ('public.et_pm_reset_permission(json, refcursor)', '07ee724dcf4bee710cbc6356f0a8e1bd', 'bea9107e9cefb26fc01d914f1b82efe4'),
--                  ('public.et_global_userrole_set(json, refcursor)', '632efb211492c92e0137082d7db3f037', 'ac6713af943276adc1fffd17b5387034'),
--                  ('public.et_team_perm_verdict(uuid, uuid)', NULL, '8fafa47304927c0dc0d61277d2808e0a'),
--                  ('public.et_perm_recompute(uuid, uuid[], integer[])', NULL, '19500f5abdd2e6512a5e0de8f959c38d'),
--                  ('public.et_pm_team_override_set(json, refcursor)', NULL, '92fa014da49c5585b207715f807ddce8'),
--                  ('public.et_pm_team_modules(json, refcursor)', NULL, 'c7778fdd79657b846774e79c0c85273e')) f(sig, prev, own)
--     LEFT JOIN pg_proc p ON p.oid = to_regprocedure(f.sig);
--   SELECT to_regclass('public."TeamPermissionOverride"') AS override_table, to_regclass('public."TeamPermissionOverrideLog"') AS log_table;
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-08d_team_permission_override.up.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the team permission override migration';
  END IF;
  IF to_regclass('public."UserPermissionOverride"') IS NULL OR to_regclass('public."TeamMaster"') IS NULL
     OR to_regprocedure('public.et_user_role_denied(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_user_overrides_clear(uuid, uuid[], text, uuid)') IS NULL
     OR to_regprocedure('public.et_team_default_role(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_base(uuid)') IS NULL OR to_regprocedure('public.et_role_denials(uuid, uuid)') IS NULL
     OR to_regprocedure('public.et_role_valid_for_case(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-08_user_permission_override, 2026-12-08b_override_survives_role_writes and 2026-12-08c_team_default_role first; nothing was changed';
  END IF;
END $$;

-- Drift guard (see the header).
DO $$
DECLARE f record; live text; bad text;
BEGIN
  FOR f IN SELECT * FROM (VALUES
      ('public.et_user_overrides_apply(uuid, uuid[])',         '20daf3df210d024be06cf8b555fb437a', '1014cfc790777295115b0d56ec2ee7c7'),
      ('public.et_pm_user_modules(json, refcursor)',           'd7ee6dbedd41ffc70d224d367dc2a419', 'b899551278bba3e7918ceef9b80d05df'),
      ('public.et_user_override_drift(uuid)',                  '1bacc83581f25a3e3b1cb12d115f7d56', '713e727093b252d4af9553ea44ce2b04'),
      ('public.et_user_team_management(json, refcursor)',      '9d1e170da5aace729965b2abd09ffc01', '2603a5df3df3bf87d76a07680c869044'),
      ('public.et_admin_case_teamsetup(json, refcursor)',      '961562bed59bb493fa69b00169376c4c', 'dfa8415343e38db907ca4919cc0e7f08'),
      ('public.et_teambuilder(json, refcursor)',               '447eadf4b303347c716f84a19fa73865', '49144d1b8763ad3b77555e9ad1e54fd5'),
      ('public.et_teams(json, refcursor)',                     'ea48543aece9653edf73566f3d08b69c', '84f75f88c2ad0a86444af9698773bfed'),
      ('public.et_pm_update_modules(json, refcursor)',         '4a8be982853c0078b29959da3be8cdc1', 'e77d529a5e40ee21fd4f201d22983ca1'),
      ('public.et_pm_reset_permission(json, refcursor)',       '07ee724dcf4bee710cbc6356f0a8e1bd', 'bea9107e9cefb26fc01d914f1b82efe4'),
      ('public.et_global_userrole_set(json, refcursor)',       '632efb211492c92e0137082d7db3f037', 'ac6713af943276adc1fffd17b5387034'),
      ('public.et_team_perm_verdict(uuid, uuid)',              NULL, '8fafa47304927c0dc0d61277d2808e0a'),
      ('public.et_perm_recompute(uuid, uuid[], integer[])',    NULL, '19500f5abdd2e6512a5e0de8f959c38d'),
      ('public.et_pm_team_override_set(json, refcursor)',      NULL, '92fa014da49c5585b207715f807ddce8'),
      ('public.et_pm_team_modules(json, refcursor)',           NULL, 'c7778fdd79657b846774e79c0c85273e')) v(sig, prev, own) LOOP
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
  -- First run (none of the four new functions exists yet): neither table may exist either.
  IF NOT EXISTS (SELECT 1 FROM unnest(ARRAY['et_team_perm_verdict(uuid, uuid)', 'et_perm_recompute(uuid, uuid[], integer[])',
                                            'et_pm_team_override_set(json, refcursor)', 'et_pm_team_modules(json, refcursor)']) s
                  WHERE to_regprocedure('public.' || s) IS NOT NULL) THEN
    SELECT string_agg(t, ', ') INTO bad FROM unnest(ARRAY['TeamPermissionOverride', 'TeamPermissionOverrideLog']) t
     WHERE to_regclass(format('public.%I', t)) IS NOT NULL;
    IF bad IS NOT NULL THEN
      RAISE EXCEPTION 'Table % already exists while none of this script''s functions does (a half-done run or someone else''s table, see the header); nothing was changed', bad;
    END IF;
  END IF;
END $$;

-- A team change: one row per case + team + permission. Never deleted by the application ("bActive" false = put back to
-- the role, or the team was removed).
CREATE TABLE IF NOT EXISTS public."TeamPermissionOverride" (
  "nTPOid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL, "nTeamid" uuid NOT NULL, "nPMid" int NOT NULL,
  "bAllow" boolean NOT NULL, "bActive" boolean NOT NULL DEFAULT true,
  "nCreateId" uuid, "dCreateDt" timestamptz DEFAULT now(),
  "nUpdateId" uuid, "dUpdateDt" timestamptz);
CREATE UNIQUE INDEX IF NOT EXISTS "TeamPermissionOverride_case_team_pm_key"
  ON public."TeamPermissionOverride" ("nCaseid", "nTeamid", "nPMid");
CREATE INDEX IF NOT EXISTS "TeamPermissionOverride_case_team_active_idx"
  ON public."TeamPermissionOverride" ("nCaseid", "nTeamid") WHERE "bActive";
-- The history of team changes: append only.
CREATE TABLE IF NOT EXISTS public."TeamPermissionOverrideLog" (
  "nLogid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid" uuid NOT NULL, "nTeamid" uuid NOT NULL, "nPMid" int,
  "cAction" text NOT NULL CHECK ("cAction" IN ('allow', 'deny', 'role', 'cleared-team-removed')),
  "nMasterid" uuid, "dLogDt" timestamptz NOT NULL DEFAULT now());

-- New: the team verdict for a person in a case: per permission with an active change on one of the person's teams of
-- the case, Allow (true) or Deny (false); Deny wins. No row for a super admin or a holder of the Case Admin role (or of
-- a custom role based on it) in the case.
CREATE OR REPLACE FUNCTION public.et_team_perm_verdict(p_case uuid, p_user uuid)
RETURNS TABLE("nPMid" int, "bAllow" boolean) LANGUAGE sql STABLE AS $fn$
  SELECT o."nPMid", bool_and(o."bAllow")
    FROM public."TeamRelation" tr
    JOIN public."TeamPermissionOverride" o
      ON o."nCaseid" = tr."nCaseid" AND o."nTeamid" = tr."nTeamid" AND o."bActive"
   WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user
     AND NOT EXISTS (SELECT 1 FROM public."UserMaster" sa WHERE sa."nUserid" = p_user AND sa."isAdmin")
     AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" ca
                      WHERE ca."nCaseid" = p_case AND ca."nUserid" = p_user
                        AND public.et_role_base(ca."nRoleid") = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
   GROUP BY o."nPMid";
$fn$;

-- New: set the "UserPermission" rows of these people for these permissions to: the person's active change, else the
-- team verdict, else the role. People with no "TeamRelation" row in the case, and skipped people (super admin, Case
-- Admin), are not touched. One row at most is added per person and permission.
CREATE OR REPLACE FUNCTION public.et_perm_recompute(p_case uuid, p_users uuid[], p_pms int[])
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL OR p_users IS NULL OR p_pms IS NULL OR cardinality(p_users) = 0 OR cardinality(p_pms) = 0 THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || p_case::text, 0));
  WITH tgt AS (
    SELECT m.u, pm.p,
           COALESCE((SELECT NOT o."bAllow" FROM public."UserPermissionOverride" o
                      WHERE o."nCaseid" = p_case AND o."nUserid" = m.u AND o."nPMid" = pm.p AND o."bActive"),
                    (SELECT NOT v."bAllow" FROM public.et_team_perm_verdict(p_case, m.u) v WHERE v."nPMid" = pm.p),
                    EXISTS (SELECT 1 FROM public.et_user_role_denied(p_case, m.u) d WHERE d."nPMid" = pm.p)) AS denied
      FROM (SELECT DISTINCT tr."nUserid" AS u FROM public."TeamRelation" tr
             WHERE tr."nCaseid" = p_case AND tr."nUserid" = ANY (p_users)
               AND NOT EXISTS (SELECT 1 FROM public."UserMaster" sa WHERE sa."nUserid" = tr."nUserid" AND sa."isAdmin")
               AND NOT EXISTS (SELECT 1 FROM public."TeamRelation" ca
                                WHERE ca."nCaseid" = p_case AND ca."nUserid" = tr."nUserid"
                                  AND public.et_role_base(ca."nRoleid") = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)) m
     CROSS JOIN (SELECT DISTINCT pmod."nPMid" AS p FROM public."PermissionModule" pmod WHERE pmod."nPMid" = ANY (p_pms)) pm
  ), del AS (
    -- Allowed: the person's denial row(s) of that permission go.
    DELETE FROM public."UserPermission" up
     USING tgt
     WHERE NOT tgt.denied AND up."nCaseid" = p_case AND up."nUserid" = tgt.u AND up."nPMid" = tgt.p
    RETURNING 1
  )
  -- Denied: one denial row when there is none.
  INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt")
  SELECT p_case, tgt.p, tgt.u, now()
    FROM tgt
   WHERE tgt.denied
     AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                      WHERE up."nCaseid" = p_case AND up."nUserid" = tgt.u AND up."nPMid" = tgt.p);
END $fn$;

-- Replaced (previous body: 2026-12-08_user_permission_override.up.sql): the team layer first (only permissions with an
-- active team change, only people without an active change of their own on it), then the person layer as before.
CREATE OR REPLACE FUNCTION public.et_user_overrides_apply(p_case uuid, p_users uuid[])
RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  IF p_case IS NULL THEN
    RETURN;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || p_case::text, 0));
  -- 2026-12-08d team changes: the team layer first. For each person of the case (named, or everyone) and each
  -- permission the team verdict decides (et_team_perm_verdict: none for a super admin or a Case Admin), where the
  -- person has no active change of their own on it: Allow removes the denial row(s), Deny adds one when there is none.
  -- Skipped entirely when the case has no active team change (one EXISTS on the partial index): a case without team
  -- changes costs what it cost before this migration.
  IF EXISTS (SELECT 1 FROM public."TeamPermissionOverride" t WHERE t."nCaseid" = p_case AND t."bActive") THEN
    DELETE FROM public."UserPermission" up
     USING (SELECT DISTINCT tr."nUserid" AS u FROM public."TeamRelation" tr
             WHERE tr."nCaseid" = p_case AND tr."nUserid" IS NOT NULL
               AND (p_users IS NULL OR tr."nUserid" = ANY (p_users))) m
     CROSS JOIN LATERAL public.et_team_perm_verdict(p_case, m.u) v
     WHERE v."bAllow"
       AND NOT EXISTS (SELECT 1 FROM public."UserPermissionOverride" po
                        WHERE po."nCaseid" = p_case AND po."nUserid" = m.u AND po."nPMid" = v."nPMid" AND po."bActive")
       AND up."nCaseid" = p_case AND up."nUserid" = m.u AND up."nPMid" = v."nPMid";
    INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid", "dCreateDt")
    SELECT p_case, v."nPMid", m.u, now()
      FROM (SELECT DISTINCT tr."nUserid" AS u FROM public."TeamRelation" tr
             WHERE tr."nCaseid" = p_case AND tr."nUserid" IS NOT NULL
               AND (p_users IS NULL OR tr."nUserid" = ANY (p_users))) m
     CROSS JOIN LATERAL public.et_team_perm_verdict(p_case, m.u) v
     WHERE NOT v."bAllow"
       AND NOT EXISTS (SELECT 1 FROM public."UserPermissionOverride" po
                        WHERE po."nCaseid" = p_case AND po."nUserid" = m.u AND po."nPMid" = v."nPMid" AND po."bActive")
       AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                        WHERE up."nCaseid" = p_case AND up."nUserid" = m.u AND up."nPMid" = v."nPMid");
  END IF;
  -- Then the person layer, as before.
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

-- Replaced (previous body: 2026-12-08_user_permission_override.up.sql): as before, plus a missing team effect.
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
             AND EXISTS (SELECT 1 FROM public."TeamRelation" tr WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = o."nUserid")
          UNION ALL
          -- 2026-12-08d team changes: a team verdict whose effect is missing, for people on a team with an active change
          -- who have no active change of their own on that permission (their own change wins and is checked above).
          SELECT m."nUserid", v."nPMid", m."nCaseid",
                 CASE WHEN v."bAllow" AND EXISTS (SELECT 1 FROM public."UserPermission" up
                                                   WHERE up."nCaseid" = m."nCaseid" AND up."nUserid" = m."nUserid" AND up."nPMid" = v."nPMid")
                        THEN 'team-allow-but-denied'
                      WHEN NOT v."bAllow" AND NOT EXISTS (SELECT 1 FROM public."UserPermission" up
                                                           WHERE up."nCaseid" = m."nCaseid" AND up."nUserid" = m."nUserid" AND up."nPMid" = v."nPMid")
                        THEN 'team-deny-but-allowed'
                 END
            FROM (SELECT DISTINCT tm."nCaseid", tm."nUserid"
                    FROM public."TeamRelation" tm
                   WHERE (p_case IS NULL OR tm."nCaseid" = p_case) AND tm."nUserid" IS NOT NULL
                     AND EXISTS (SELECT 1 FROM public."TeamPermissionOverride" t
                                  WHERE t."nCaseid" = tm."nCaseid" AND t."nTeamid" = tm."nTeamid" AND t."bActive")) m
           CROSS JOIN LATERAL public.et_team_perm_verdict(m."nCaseid", m."nUserid") v
           WHERE NOT EXISTS (SELECT 1 FROM public."UserPermissionOverride" po
                              WHERE po."nCaseid" = m."nCaseid" AND po."nUserid" = m."nUserid" AND po."nPMid" = v."nPMid" AND po."bActive")) x
   WHERE x.problem IS NOT NULL
   ORDER BY x."nCaseid", x."nUserid", x."nPMid";
$fn$;

-- Replaced (previous body: 2026-12-08_user_permission_override.up.sql): each row gains cTeam (the team verdict).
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
	  where o."nCaseid" = v_case and o."nUserid" = v_user and o."nPMid" = p."nPMid" and o."bActive") as "cOverride",
	-- 2026-12-08d team changes: the verdict of the person's team(s), if any (none for a super admin or a Case Admin)
	(select case when v."bAllow" then 'allow' else 'deny' end
	   from public.et_team_perm_verdict(v_case, v_user) v where v."nPMid" = p."nPMid") as "cTeam"
from public."PermissionModule" p
order by p."nSerial", p."nPMid";

RETURN NEXT ref1;

END;
$fn$;

-- New: set one permission of one team in one case to Allow, Deny or From role, then recompute that permission for the
-- team's members. See the header.
CREATE OR REPLACE FUNCTION public.et_pm_team_override_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_master uuid; v_case uuid; v_team uuid; v_pm int; v_ok boolean := true;
  v_pm_t text := btrim(COALESCE(parameter->>'nPMid', ''));
  v_state text := parameter->>'cState';
  v_refuse text; v_members uuid[]; o_override text; v_changed int := 1;
BEGIN
  BEGIN
    v_master := NULLIF(parameter->>'nMasterid', '')::uuid;
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_team := NULLIF(parameter->>'nTeamid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  -- A whole number, checked as text before the cast (no cast can fail), at most 9 digits (no int overflow).
  IF v_pm_t ~ '^[0-9]{1,9}$' THEN
    v_pm := v_pm_t::int;
  END IF;
  IF NOT v_ok OR v_master IS NULL OR v_case IS NULL OR v_team IS NULL OR v_pm IS NULL
     OR v_state IS NULL OR v_state NOT IN ('role', 'allow', 'deny')
     OR NOT EXISTS (SELECT 1 FROM public."PermissionModule" m WHERE m."nPMid" = v_pm) THEN
    v_refuse := 'Invalid request';
  ELSE
    -- The keys of et_pm_user_override_set in its order: no role change of the case, no individual change and no other
    -- team change of the case runs meanwhile.
    PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
    -- After the locks, its own statement: a team removed meanwhile (et_teambuilder 'D' takes the same keys) is gone.
    IF NOT EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."nTeamid" = v_team AND tm."nCaseid" = v_case) THEN
      v_refuse := 'Team not in case';
    END IF;
  END IF;
  IF v_refuse IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, v_refuse AS value;
    RETURN ref;
  END IF;

  IF v_state = 'role' THEN
    UPDATE public."TeamPermissionOverride" o
       SET "bActive" = false, "nUpdateId" = v_master, "dUpdateDt" = now()
     WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."nPMid" = v_pm AND o."bActive";
    GET DIAGNOSTICS v_changed = ROW_COUNT;
  ELSE
    INSERT INTO public."TeamPermissionOverride" ("nCaseid", "nTeamid", "nPMid", "bAllow", "bActive", "nCreateId", "nUpdateId", "dUpdateDt")
    VALUES (v_case, v_team, v_pm, v_state = 'allow', true, v_master, v_master, now())
    ON CONFLICT ("nCaseid", "nTeamid", "nPMid")
    DO UPDATE SET "bAllow" = EXCLUDED."bAllow", "bActive" = true, "nUpdateId" = EXCLUDED."nUpdateId", "dUpdateDt" = EXCLUDED."dUpdateDt";
  END IF;
  -- The team's members in the case (any status).
  SELECT array_agg(DISTINCT tr."nUserid") INTO v_members
    FROM public."TeamRelation" tr
   WHERE tr."nCaseid" = v_case AND tr."nTeamid" = v_team AND tr."nUserid" IS NOT NULL;
  -- 'role' where the team has no active change on the permission (no row made inactive) is a no-op: no log row and no
  -- recompute, so an older per-person difference on that permission stays (decision D8). Otherwise one log row, then
  -- that one permission for the members (skipped people are left as they are).
  IF v_changed > 0 THEN
    INSERT INTO public."TeamPermissionOverrideLog" ("nCaseid", "nTeamid", "nPMid", "cAction", "nMasterid")
    VALUES (v_case, v_team, v_pm, v_state, v_master);
    PERFORM public.et_perm_recompute(v_case, v_members, ARRAY[v_pm]);
  END IF;

  SELECT CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END INTO o_override
    FROM public."TeamPermissionOverride" o
   WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."nPMid" = v_pm AND o."bActive";
  OPEN ref FOR SELECT 1 AS msg, 'Updated'::text AS value, v_team AS "nTeamid", v_pm AS "nPMid",
                      o_override AS "cOverride", COALESCE(cardinality(v_members), 0) AS "nMembers";
  RETURN ref;
END $fn$;

-- New: the permissions of a team for the team dialog: per module the role's value (when a valid role is given) and the
-- team's active change. Read only.
CREATE OR REPLACE FUNCTION public.et_pm_team_modules(parameter json, ref1 refcursor)
RETURNS SETOF refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_case uuid; v_team uuid; v_role uuid; v_ok boolean := true;
BEGIN
  BEGIN
    v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
    v_team := NULLIF(parameter->>'nTeamid', '')::uuid;
    v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
  END;
  IF NOT v_ok OR v_case IS NULL THEN
    OPEN ref1 FOR SELECT -1 AS msg, 'Invalid request'::text AS value;
    RETURN NEXT ref1;
    RETURN;
  END IF;
  IF v_team IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public."TeamMaster" tm WHERE tm."nTeamid" = v_team AND tm."nCaseid" = v_case) THEN
    OPEN ref1 FOR SELECT -1 AS msg, 'Team not in case'::text AS value;
    RETURN NEXT ref1;
    RETURN;
  END IF;
  -- A role that is not valid in the case (unknown, removed, a custom role of another case): as no role.
  IF v_role IS NOT NULL AND NOT public.et_role_valid_for_case(v_role, v_case) THEN
    v_role := NULL;
  END IF;
  OPEN ref1 FOR
  SELECT p."nPMid", p."cModule", p."cType",
         -- allowed by the role picked in the dialog (null without one)
         CASE WHEN v_role IS NULL THEN NULL
              ELSE NOT EXISTS (SELECT 1 FROM public.et_role_denials(v_case, v_role) d WHERE d."nPMid" = p."nPMid") END AS "bRole",
         -- the team's active change, if any (none for a team not created yet)
         (SELECT CASE WHEN o."bAllow" THEN 'allow' ELSE 'deny' END
            FROM public."TeamPermissionOverride" o
           WHERE o."nCaseid" = v_case AND o."nTeamid" = v_team AND o."nPMid" = p."nPMid" AND o."bActive") AS "cOverride"
    FROM public."PermissionModule" p
   ORDER BY p."nSerial", p."nPMid";
  RETURN NEXT ref1;
END $fn$;

-- Replaced (previous body: 2026-12-08c_team_default_role.up.sql): a team given: the per-case key first, then the
-- permissions with an active change on the new or a current team of the person, recomputed after the membership write.
CREATE OR REPLACE FUNCTION public.et_user_team_management(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid uuid; nCaseid uuid; nUserid uuid; nTeamid uuid; nRoleid uuid; nOldroleid uuid; nTRid uuid;
bMember boolean; bRoleChanged boolean;
aTeamPms int[];

BEGIN

nMasterid := NULLIF(parameter ->>'nMasterid','00000000-0000-0000-0000-000000000000')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','00000000-0000-0000-0000-000000000000')::uuid;
nUserid := NULLIF(parameter ->>'nUserid','00000000-0000-0000-0000-000000000000')::uuid;
nTeamid := NULLIF(parameter ->>'nTeamid','00000000-0000-0000-0000-000000000000')::uuid;
nRoleid := NULLIF(parameter ->>'nRoleid','00000000-0000-0000-0000-000000000000')::uuid;

/*
select * from "UserMaster" order by 1 desc
select * from "BMPermission"
select * from "BDPermission"
select * from "UserSetting" where "nUserid" = 304
110
select * from "TeamRelation" where "nCaseid" = 22 and "nUserid" = 2
select * from "TeamMaster"  where "nCaseid" = 22
"BDUserlinks" , 

select * from et_user_team_management ('{"nUserid":304,"cFname":"Action 4","cLname":"Kamen 3","cEmail":"Action2@gmail.com","cPassword":"","cProfile":"test2.png","nTZid":18,"nRoleid":1,"nCaseid":22,"nTeamid":109,"permission":"E","nMasterid":2}','r1');fetch all in "r1";

select * From "TeamRelation" where "nUserid" = 304
select * from "UserPermission" where "nUserid" = 304
select * From "BMPermission" where "nUserid" = 304;
select * From "BDPermission" where "nUserid" = 304;
delete from "UserPermission" where "nUserid" = 304;
drop sequence UserPermission_pkey 
SELECT setval('"TeamRelation_nTRid_seq"',(select max("nTRid") from "TeamRelation" ) )

*/

-- 2026-12-06e (Task 27 I2, owner 2026-12-06): only a super admin may demote or remove another Case Admin of the case (a
-- TeamRelation row of the case with the Case Admin role, any cStatus). Refused when the caller is not a super admin, the
-- target is not the caller, and the call would remove the user from the case (no team) or give a role other than Case
-- Admin (nRoleid absent = keep, and re-sending Case Admin, are a team move and stay allowed). Refused: one row
-- { msg -1, value '...' } and nothing is written.
if nUserid IS DISTINCT FROM nMasterid
   and not exists (select 1 from "UserMaster" sa where sa."nUserid" = nMasterid and sa."isAdmin" is true)
   and exists (select 1 from "TeamRelation" ca where ca."nCaseid" = nCaseid and ca."nUserid" = nUserid
                 and ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)
   and (nTeamid IS NULL or (nRoleid IS NOT NULL and nRoleid <> '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)) then
	open ref for
	select -1 as msg, 'A case admin cannot change or remove another case admin' as value;
	RETURN ref;
end if;

--delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;

if(nTeamid IS NOT NULL and nTeamid !='00000000-0000-0000-0000-000000000000') then 
	-- 2026-12-08d team permission changes: the per-case key first (before any row of the case is held or written, the
	-- order of the other writers), then the permissions with an active change on the new team or on a team the person is
	-- on now (old and new team); they are recomputed for the person after the membership write below.
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
	aTeamPms := (select array_agg(distinct o."nPMid") from public."TeamPermissionOverride" o
	              where o."nCaseid" = nCaseid and o."bActive"
	                and (o."nTeamid" = nTeamid
	                     or o."nTeamid" in (select ot."nTeamid" from "TeamRelation" ot where ot."nCaseid" = nCaseid and ot."nUserid" = nUserid)));
	-- nOldroleid := (select "nRoleid" from "UserSetting" where  "nUserid" = nUserid and "nCaseid" = nCaseid);
	
	
	/*if( coalesce(nOldroleid,0) > 0 and nOldroleid != nRoleid)then 
	
		delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;
		
		if exists(select * from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" =  nRoleid)then
			insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
			select nCaseid,"nPMid","cType",nUserid,now() from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" =  nRoleid;
		else
			insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
			select nCaseid,"nPMid","cType",nUserid,now() From fun_defaultpermission(nRoleid);
		end if;
		
		update "UserSetting" set "nRoleid" = nRoleid where "nUserid" = nUserid and "nCaseid" = nCaseid;
		
	else
	
		insert into "UserPermission"("nCaseid","nPMid","cType","nUserid","dCreateDt")
		select nCaseid,"nPMid","cType",nUserid,now() From fun_defaultpermission(nRoleid);
	
	end if;*/

	
	-- 2026-12-04 case roles (D4): the role is the user's in this case, never the team's.
	--   nRoleid absent (or the zero uuid): a member keeps their role (each TeamRelation row its own; before, the role
	--   was set to NULL); a new member gets Default User.
	--   nRoleid given: its RoleMaster row is held FOR SHARE first, so a concurrent remove (et_case_rolebuilder 'D':
	--   FOR UPDATE on the row, refused while the role has holders) cannot pass in between; then the role must be valid
	--   in this case (a default role or an active custom role of the case), else 'Invalid role' and nothing is written.
	--   The check is a separate statement after the lock, so it reads the row as the remove left it.
	bMember := exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid);
	-- Fix round 1: coreapi re-sends the member's CURRENT role on every team move, and that role may no longer be valid in
	-- the case (a legacy role, an inactive or removed custom role). A member whose rows ALL hold the role sent is treated
	-- exactly like nRoleid absent = keep: no lock, no check, no UserPermission write. A member whose rows hold another
	-- role (NULL included), or different roles, and a new member are checked as below.
	if(nRoleid IS NOT NULL and bMember
	   and not exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid and "nRoleid" IS DISTINCT FROM nRoleid)) then
		nRoleid := NULL;
	end if;
	if(nRoleid IS NOT NULL) then
		perform 1 from "RoleMaster" where "nRoleid" = nRoleid and "nSrno" IS NULL for share;
		if not public.et_role_valid_for_case(nRoleid, nCaseid) then
			open ref for
			select -1 as msg,'Invalid role' as value;
			RETURN ref;
		end if;
	elsif(not bMember) then
		-- 2026-12-08c team default role: a person new to the case with no role sent gets the team's default role when
		-- it is still valid for the case (et_team_default_role), else Default User as before. The team is held FOR
		-- SHARE (its default role cannot change meanwhile) and a custom default role too (as a role that is sent).
		perform 1 from "TeamMaster" lk where lk."nTeamid" = nTeamid and lk."nCaseid" = nCaseid for share;
		perform 1 from "RoleMaster" rm where rm."nSrno" IS NULL
		   and rm."nRoleid" = (select dt."nDefaultRoleid" from "TeamMaster" dt where dt."nTeamid" = nTeamid and dt."nCaseid" = nCaseid) for share;
		nRoleid := coalesce(public.et_team_default_role(nTeamid, nCaseid), (select "nRoleid" from "RoleMaster" where "nSrno" = 2));
	end if;

	-- The role changes (a TeamRelation row of the user in this case holds another one): the user's UserPermission rows of
	-- the case are replaced by the new role's denials in this case (et_role_denials; before: the PermissionDefault rows
	-- of the new role, none at all for a custom role). No change: UserPermission is not touched.
	bRoleChanged := nRoleid IS NOT NULL
		and exists (select 1 from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid and "nRoleid" IS DISTINCT FROM nRoleid);
	if(bRoleChanged) then
		-- 2026-12-08b individual changes: a role change clears the person's individual changes in the case (marked
		-- inactive, logged 'cleared-role-change'); the rows below are then the new role's only.
		perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'cleared-role-change', nMasterid);
		delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;
		insert into "UserPermission" ("nCaseid","nPMid","nUserid")
		select nCaseid,d."nPMid",nUserid from public.et_role_denials(nCaseid, nRoleid) d;
	end if;

	-- if(nRoleid is null) then 
	-- 	select "nRoleid" into nRoleid from "RoleMaster" where "nSrno" = 2 limit 1;
	-- end if;
	
	raise notice 'nRoleid %',nRoleid;
	-- 2026-12-04 case roles: a new member is seeded from their role's denials in this case (et_role_denials) when they
	-- hold no UserPermission row of the case yet (the legacy guard). A member was handled above.
	-- 2026-12-08b individual changes: a person new to the case starts with the role's permissions only. A change left
	-- active from an earlier membership (a removal that did not go through this function or
	-- et_admin_case_teamsetup) is marked inactive and logged 'cleared-removed', so it does not come back.
	if(not bMember) then
		perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'cleared-removed', nMasterid);
	end if;
	if(not bMember) and not exists (select 1 from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid) then
		insert into "UserPermission" ("nCaseid","nPMid","nUserid")
		select nCaseid,d."nPMid",nUserid from public.et_role_denials(nCaseid, nRoleid) d;
	end if;

	
	if exists (select * from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid) then
		-- 2026-12-04 case roles: nRoleid NULL here = a member keeps the role of each of their rows
		update "TeamRelation" set "nTeamid" = nTeamid, "nRoleid" = coalesce(nRoleid, "nRoleid") where "nCaseid" = nCaseid and "nUserid" = nUserid;
	else
		insert into "TeamRelation" ("nUserid","nTeamid","nCaseid","nRoleid")
		values(nUserid,nTeamid,nCaseid,nRoleid);
	end if;
	-- 2026-12-08d team permission changes: the permissions collected above, for the person, now that the membership is
	-- written (their own change, else the verdict of their team(s) now, else the role).
	perform public.et_perm_recompute(nCaseid, ARRAY[nUserid], aTeamPms);
	-- select * from "PermissionModule"
	-- select * from "UserPermission"
	-- values(nCaseid,15,nUserid);
	
	
	/*insert into "TeamRelation" ("nUserid","nTeamid","nCaseid","nRoleid")
	values(nUserid,nTeamid,nCaseid,nRoleid);*/
	
	--nTRid = (select max("nTRid") From "TeamRelation");
	
	/*
	insert into "BMPermission" ("nUserid","nBundleid","nTRid")
	select nUserid,"nBundleid" ,nTRid
	from "BundleMaster" bm
	join "SectionMaster" sm on sm."nSectionid" = bm."nSectionid"
	where sm."nCaseid" = nCaseid;
	
	
	insert into "BDPermission" ("nUserid","nBundledetailid","nTRid")
	select nUserid,"nBundledetailid" ,nTRid
	from "BundleDetail" bm
	join "SectionMaster" sm on sm."nSectionid" = bm."nSectionid"
	where sm."nCaseid" = nCaseid;
	
	
	if not exists(select * from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid )then
		insert into "UserSetting"("nUserid","nCaseid","jNotification","cDef_noti","jShares_noti","cPresentation_noti","cText_noti","jNotify_byuser","cTwoway_auth","nQuota","nRoleid","jMfscolumn")
		values(nUserid,nCaseid,'{"email":"Y","online":"Y"}'::jsonb,'Y','{"fact": "Y","task": "Y","issue": "Y","doclink": "Y","weblink": "Y","f_location": "Y"}'::jsonb,'Y','Y','[]'::jsonb,'Y',1000000000000,nRoleid,'[1,2,3,4,5,6,7]'::jsonb);
	end if;*/

else
	
	-- 2026-12-08b individual changes: a person removed from the case: their individual changes are marked inactive
	-- and logged 'cleared-removed' (before any row of theirs is removed).
	perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'cleared-removed', nMasterid);
	delete from "TeamRelation" where "nCaseid" = nCaseid and "nUserid" = nUserid;
	delete from "UserSetting" where "nUserid" = nUserid and "nCaseid" = nCaseid;
	delete from "UserPermission" where "nUserid" = nUserid and "nCaseid" = nCaseid;

end if;

open ref for 
select 1 as msg,'Success' as value;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- Replaced (previous body: 2026-12-08c_team_default_role.up.sql): each person added or moved: the permissions with an
-- active change on the team they go to or on a team they are on now, recomputed after the membership writes.
CREATE OR REPLACE FUNCTION public.et_admin_case_teamsetup(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nMasterid        uuid;
    nCaseid          uuid;
    jUsers           jsonb;

    nRole_witness uuid;
    nRole_default uuid;
    aTouchU uuid[];
    aTouchP int[];
	
BEGIN
    nMasterid := (parameter ->> 'nMasterid')::uuid;
    nCaseid   := (parameter ->> 'nCaseid')::uuid;
    jUsers    := (parameter ->> 'jUsers')::jsonb;

	
nRole_witness := (select "nRoleid" from "RoleMaster" where "nSrno" = 3); -- 4

nRole_default := (select "nRoleid" from "RoleMaster" where "nSrno" = 2); -- 3
	
/*

select * from public.et_admin_case_teamsetup ('{"nCaseid":"7e377fca-5227-487f-a292-0b6187c7ef09","jUsers":"[{\"u\":\"b1812980-6984-49a1-8495-b65ba39a38d5\",\"t\":\"8f54d570-2612-4a9b-bc9b-d56fcf63ebce\"},{\"u\":\"556f6dc5-2ade-4892-b419-a758d6eb7d83\",\"t\":\"8f54d570-2612-4a9b-bc9b-d56fcf63ebce\"},{\"u\":\"9f8e3d90-f3e9-41a5-989f-35add81276ec\",\"t\":\"18d3c882-7a01-4e4f-b64a-a292881600fd\"},{\"u\":\"fb7e70b6-ce0a-4177-932b-f8216cbbfde4\",\"t\":\"1812ca17-4495-4665-9949-0432b1ce2845\"}]","nMasterid":"fb7e70b6-ce0a-4177-932b-f8216cbbfde4"}','r1');fetch all in "r1";

select CONCAT('[{"u":','"', "nUserid"::text, '"}]')::jsonb ,*from "TeamRelation"

select * From "RoleMaster"
*/

    -- 2026-12-06e (Task 27 I2, owner 2026-12-06): only a super admin may remove another Case Admin of the case (a
    -- TeamRelation row of the case with the Case Admin role, any cStatus) by leaving them out of jUsers. The test is the
    -- removal's own (the DELETE below), so it refuses exactly when that DELETE would remove such a row. A Case Admin who
    -- leaves themselves out, a move (only "nTeamid" changes) and every ordinary member are unchanged. Refused: one row
    -- { msg -1, value '...' } and nothing is written.
    IF NOT EXISTS (SELECT 1 FROM "UserMaster" sa WHERE sa."nUserid" = nMasterid AND sa."isAdmin" IS TRUE)
       AND EXISTS (SELECT 1 FROM "TeamRelation" ca
                    WHERE ca."nCaseid" = nCaseid
                      AND ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                      AND ca."nUserid" IS DISTINCT FROM nMasterid
                      AND NOT (jUsers @> CONCAT('[{"u":"', ca."nUserid", '"}]')::jsonb)) THEN
        OPEN ref FOR SELECT -1 AS msg, 'A case admin cannot change or remove another case admin'::text AS value;
        RETURN ref;
    END IF;

    -- 2026-12-08b individual changes: this migration's per-case key first (before any row of the case is written), then
    -- the individual changes of the members this call removes (the predicate of the DELETE below) are marked
    -- inactive and logged 'cleared-removed'. The same for a person this call adds as a NEW member (no row in the
    -- case, an existing team): a change left active from an earlier membership does not come back.
    PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
    -- 2026-12-08c team default role: the teams this call names are held FOR SHARE (before any row of the case is
    -- written), so a team's default role cannot change between the two statements below that choose a new
    -- member's role.
    PERFORM 1 FROM "TeamMaster" lk
     WHERE lk."nCaseid" = nCaseid
       AND lk."nTeamid" IN (SELECT lt.t FROM jsonb_to_recordset(jUsers) AS lt(u uuid,t uuid))
     FOR SHARE OF lk;
    PERFORM public.et_user_overrides_clear(nCaseid,
              (SELECT array_agg(DISTINCT rm."nUserid") FROM "TeamRelation" rm
                WHERE rm."nCaseid" = nCaseid AND rm."nUserid" IS NOT NULL
                  AND NOT (jUsers @> CONCAT('[{"u":"', rm."nUserid", '"}]')::jsonb)),
              'cleared-removed', nMasterid);
    PERFORM public.et_user_overrides_clear(nCaseid,
              (SELECT array_agg(DISTINCT nw.u) FROM jsonb_to_recordset(jUsers) AS nw(u uuid,t uuid)
                 JOIN "TeamMaster" nt ON nt."nTeamid" = nw.t
                WHERE nw.u IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM "TeamRelation" mb WHERE mb."nCaseid" = nCaseid AND mb."nUserid" = nw.u)),
              'cleared-removed', nMasterid);

    -- 2026-12-08d team permission changes: for each person this call adds (new to the case) or moves (a row of theirs is
    -- on another team), the permissions with an active change on the team they go to or on a team they are on now (old
    -- and new team), as (person, permission) pairs; they are recomputed after the membership writes below. A person this
    -- call removes needs none (their rows go). Read before any row of the case is written (the key is held above).
    SELECT array_agg(x.u), array_agg(x.p) INTO aTouchU, aTouchP
      FROM (SELECT DISTINCT j.u, o."nPMid" AS p
              FROM jsonb_to_recordset(jUsers) AS j(u uuid,t uuid)
              JOIN public."TeamPermissionOverride" o
                ON o."nCaseid" = nCaseid AND o."bActive"
               AND (o."nTeamid" = j.t
                    OR o."nTeamid" IN (SELECT ot."nTeamid" FROM "TeamRelation" ot WHERE ot."nCaseid" = nCaseid AND ot."nUserid" = j.u))
             WHERE j.u IS NOT NULL
               AND (NOT EXISTS (SELECT 1 FROM "TeamRelation" mb WHERE mb."nCaseid" = nCaseid AND mb."nUserid" = j.u)
                    OR EXISTS (SELECT 1 FROM "TeamRelation" mv WHERE mv."nCaseid" = nCaseid AND mv."nUserid" = j.u
                                  AND mv."nTeamid" IS DISTINCT FROM j.t))) x;

    -- remove relations not in the incoming JSON
    -- DELETE FROM "TeamRelation"
    -- WHERE "nCaseid" = nCaseid
    --   AND NOT (jUsers @> CONCAT('[{"u":"', "nUserid", '"}]')::jsonb);

	WITH deleted AS (
	  DELETE FROM "TeamRelation" tr
	  WHERE tr."nCaseid" = nCaseid
		 AND NOT (jUsers @> CONCAT('[{"u":"', "nUserid", '"}]')::jsonb)
	  RETURNING tr."nCaseid", tr."nUserid"
	)
	DELETE FROM "UserPermission" up
	USING deleted d
	WHERE up."nCaseid" = d."nCaseid"
	  AND up."nUserid" = d."nUserid";

    -- update existing relations
    -- 2026-12-04 case roles (D4): a user already in the case only moves team. Their role and their UserPermission rows
    -- are not touched, whatever the team type (before: the role became Witness or Default User when the team type
    -- changed), and an "r" sent for them is ignored: roles change only through et_user_team_management.
    UPDATE "TeamRelation" tr
    SET
      "nTeamid" = t."t"
    FROM (
      SELECT
        tm."u"::uuid,
        tm."t"::uuid
      FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
    ) AS t
    WHERE tr."nCaseid" = nCaseid
      AND tr."nUserid" = t."u";

			    -- grant bundle-view permission to any new users
			    -- INSERT INTO "UserPermission"("nCaseid","nPMid","nUserid")
			    -- SELECT
			    --   nCaseid,
			    --   15,
			    --   u
			    -- FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
			    -- WHERE NOT EXISTS (
			    --   SELECT 1 FROM "TeamRelation" tr
			    --   WHERE tr."nCaseid" = nCaseid
			    --     AND tr."nUserid" = tm.u
			    -- );

				-- 2026-12-04 case roles: hold the custom roles about to be given to new users (FOR SHARE) before the
				-- statements below validate them, so a concurrent remove (et_case_rolebuilder 'D': FOR UPDATE on the row,
				-- refused while the role has holders) cannot pass in between and leave a holder of a removed role. Default
				-- roles are never removed, so they are not held.
				PERFORM 1 FROM "RoleMaster" rm
				WHERE rm."nSrno" IS NULL
				  AND rm."nRoleid" IN (SELECT tm.r FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				                        WHERE NOT EXISTS (SELECT 1 FROM "TeamRelation" tr
				                                           WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u))
				FOR SHARE OF rm;

				-- 2026-12-08c team default role: the same hold for a custom role that is a team's default role and is about
				-- to be given to a new member of that team.
				PERFORM 1 FROM "RoleMaster" rm
				WHERE rm."nSrno" IS NULL
				  AND rm."nRoleid" IN (SELECT dt."nDefaultRoleid" FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid)
				                        JOIN "TeamMaster" dt ON dt."nTeamid" = tm.t AND dt."nCaseid" = nCaseid
				                       WHERE NOT EXISTS (SELECT 1 FROM "TeamRelation" tr
				                                          WHERE tr."nCaseid" = nCaseid AND tr."nUserid" = tm.u))
				FOR SHARE OF rm;

				-- 2026-12-04 case roles: a new member's role is r when it is valid in this case (a default role or an
				-- active custom role of the case), else Witness on a witness team, else Default User (as before when no r
				-- is sent); their denials are that role's denials IN THIS CASE (et_role_denials), not PermissionDefault.
				insert into "UserPermission" ("nPMid","nCaseid","nUserid")
				select d."nPMid",nCaseid,tm.u from jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
				left join "TeamMaster" team on team."nTeamid" = tm.t
				cross join lateral public.et_role_denials(nCaseid,
					CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
					     -- 2026-12-08c: no valid r: the team's default role when it is still valid for the case (et_team_default_role)
					     WHEN public.et_team_default_role(tm.t, nCaseid) IS NOT NULL THEN public.et_team_default_role(tm.t, nCaseid)
					     WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END) d
				where NOT EXISTS (
			      SELECT 1 FROM "TeamRelation" tr
			      WHERE tr."nCaseid" = nCaseid
			        AND tr."nUserid" = tm.u
			    );
	

-- select * from "RoleMaster"
    -- insert any remaining new relations
    INSERT INTO "TeamRelation"("nUserid","nTeamid","nCaseid","nRoleid")
    SELECT
      tm."u",
      tm."t",
      nCaseid,
      -- 2026-12-04 case roles: r when it is valid in this case, else as before (the same rule as UserPermission above)
      CASE WHEN public.et_role_valid_for_case(tm.r, nCaseid) THEN tm.r
           -- 2026-12-08c: no valid r: the team's default role when it is still valid for the case (et_team_default_role)
           WHEN public.et_team_default_role(tm.t, nCaseid) IS NOT NULL THEN public.et_team_default_role(tm.t, nCaseid)
           WHEN team."cFlag" = 'W' THEN nRole_witness ELSE nRole_default END
    FROM jsonb_to_recordset(jUsers) AS tm(u uuid,t uuid,r uuid)
    JOIN "TeamMaster" team ON team."nTeamid" = tm.t
    WHERE NOT EXISTS (
      SELECT 1 FROM "TeamRelation" tr
      WHERE tr."nCaseid" = nCaseid
        AND tr."nUserid" = tm.u
    );

    -- 2026-12-08d team permission changes: the pairs collected above, per person, now that the memberships are written.
    PERFORM public.et_perm_recompute(nCaseid, ARRAY[g.u], g.p)
       FROM (SELECT x.u, array_agg(x.p) AS p FROM unnest(aTouchU, aTouchP) AS x(u, p) GROUP BY x.u) g;

    OPEN ref FOR
        SELECT 1 AS msg, "nCaseid", "cCasename", "cCaseno"
        FROM "CaseMaster"
        WHERE "nCaseid" = nCaseid;
    RETURN ref;
END;
$function$;

-- Replaced (previous body: 2026-12-08c_team_default_role.up.sql): 'D' marks the team's changes inactive, logs
-- 'cleared-team-removed' and recomputes the members (those who leave the case before their rows go); the members who
-- stay in the case get et_user_overrides_apply after.
CREATE OR REPLACE FUNCTION public.et_teambuilder(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nMasterid UUID;nCaseid UUID;cPermission text;
nTeamid UUID;cTeamname text;cClr text;
bHasDefault boolean; bBadDefault boolean := false; nDefaultRoleid UUID;
aPermPms int[]; aPermUsers uuid[]; aMembers uuid[]; aStayers uuid[];
BEGIN

nMasterid := (parameter ->>'nMasterid')::UUID;
nCaseid := (parameter ->>'nCaseid')::UUID;
nTeamid := (parameter ->>'nTeamid')::UUID;
cTeamname := parameter ->>'cTeamname';
cClr := parameter ->>'cClr';
cPermission := parameter ->>'permission';

-- 2026-12-08c team default role ("Role for new members"). The key nDefaultRoleid is read ONLY when it is present in
-- the request: present with a role id = set it; present with null = clear it; absent = the column is left as it is
-- (an older caller that does not know the key never clears it). 'N' and 'E' only.
-- Refused, one row { msg -1, value 'Invalid role' }, nothing written: a value that is not a uuid (the empty string
-- too); a role that is not valid in this case (et_role_valid_for_case: not an active default or global role and not
-- an active custom role of THIS case); the Case Admin role, or a custom role based on it, unless the caller is a
-- super admin (a team default of Case Admin would promote every new member).
bHasDefault := cPermission in ('N', 'E') and ((parameter::jsonb) ? 'nDefaultRoleid');
if bHasDefault then
    begin
        nDefaultRoleid := (parameter ->>'nDefaultRoleid')::UUID;
    exception when invalid_text_representation then
        bBadDefault := true;
    end;
    if bBadDefault
       or (nDefaultRoleid is not null
           and (not public.et_role_valid_for_case(nDefaultRoleid, nCaseid)
                or (public.et_role_base(nDefaultRoleid) = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid
                    and not exists (select 1 from "UserMaster" sa where sa."nUserid" = nMasterid and sa."isAdmin" is true)))) then
        open ref for
            select -1 as msg,'Invalid role' as value;
        RETURN ref;
    end if;
end if;

/*
 select * from et_teambuilder('{"nMasterid":2,"nTeamid":883,"cTeamname":"ALPHA DEMO 2","cClr":"red","permission":"N","nCaseid":22}','r1');FETCH All in "r1"
 
 select * from "TeamMaster" order by 1 desc limit 1
*/

    if(cPermission = 'N')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) )then
            insert into "TeamMaster"("cTeamname","nCaseid","dCreateDt","nCreateId","cClr","nDefaultRoleid")
            values(cTeamname,nCaseid,now(),nMasterid,cClr,case when bHasDefault then nDefaultRoleid end) 
			returning "nTeamid" into nTeamid
            ;
            
            open ref for 
                select 1 as msg,'Team created successful' as value,nTeamid as "nTeamid";
            
        else
            open ref for
                select -1 as msg,'Team already exists' as value;
        end if;

    end if;
    
    
    
    
    -- 2026-12-06f (Task 27 fix 3, C1): 'E' and 'D' act only on a team of nCaseid (before: on the team id alone, so a
    -- Case Admin of one case could rename or delete a team of another case). A team id that is not a team of nCaseid,
    -- or none at all, gets one row { msg -1, value 'Team not found' } and nothing is written.
    if(cPermission in ('E', 'D') and not exists (select 1 from "TeamMaster" tm where tm."nTeamid" = nTeamid and tm."nCaseid" = nCaseid))then
        open ref for
            select -1 as msg,'Team not found' as value;
        RETURN ref;
    end if;

    if(cPermission = 'E')then

        if not exists (select * from "TeamMaster" where "nCaseid" = nCaseid and upper(trim("cTeamname")) = upper(trim(cTeamname)) and "nTeamid"!=nTeamid )then
            
            update "TeamMaster" set "cTeamname" = cTeamname ,"cClr" = cClr,"dUpdateDt"=now(),"nUpdateId"=nMasterid,"nDefaultRoleid" = case when bHasDefault then nDefaultRoleid else "nDefaultRoleid" end where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
            
            open ref for 
                select 1 as msg,'Team updated successful' as value,nTeamid as "nTeamid";
            
        else
            open ref for
                select -1 as msg,'Team already exists' as value;
        end if;

    end if;
    
    
    
    if(cPermission = 'D')then
        
        -- 2026-12-06f (Task 27 I2, owner 2026-12-06): only a super admin may remove another Case Admin of the case (a
        -- TeamRelation row of the case with the Case Admin role, any cStatus) by deleting a team they are on. Refused: one
        -- row { msg -1, value '...' } and nothing is written.
        if not exists (select 1 from "UserMaster" sa where sa."nUserid" = nMasterid and sa."isAdmin" is true)
           and exists (select 1 from "TeamRelation" tr
                        where tr."nTeamid" = nTeamid and tr."nCaseid" = nCaseid
                          and tr."nUserid" is distinct from nMasterid
                          and exists (select 1 from "TeamRelation" ca
                                       where ca."nCaseid" = nCaseid and ca."nUserid" = tr."nUserid"
                                         and ca."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid)) then
            open ref for
                select -1 as msg,'A case admin cannot change or remove another case admin' as value;
            RETURN ref;
        end if;

        -- 2026-12-08d team permission changes: the keys of the permission writers in their order (the global roles key
        -- shared, the case's role key, the per-case key), before any row of the case is written. Then the team's active
        -- changes are marked inactive (kept, with who and when; no row removed) and ONE log row 'cleared-team-removed'
        -- (no module) is written. The members who leave the case with this team are recomputed now, while they still
        -- have a row in the case (the team no longer counts: its changes are inactive), so their remaining
        -- "UserPermission" rows hold their own change or the role's value; the members who stay in the case after their
        -- rows of this team are gone (below).
        perform pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
        perform pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || nCaseid::text, 0));
        perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
        aMembers := (select array_agg(distinct tr."nUserid") from "TeamRelation" tr
                      where tr."nCaseid" = nCaseid and tr."nTeamid" = nTeamid and tr."nUserid" is not null);
        with ch as (
            update public."TeamPermissionOverride" o
               set "bActive" = false, "nUpdateId" = nMasterid, "dUpdateDt" = now()
             where o."nCaseid" = nCaseid and o."nTeamid" = nTeamid and o."bActive"
            returning o."nPMid"
        )
        select array_agg(distinct ch."nPMid") into aPermPms from ch;
        if aPermPms is not null then
            insert into public."TeamPermissionOverrideLog" ("nCaseid", "nTeamid", "nPMid", "cAction", "nMasterid")
            values (nCaseid, nTeamid, null, 'cleared-team-removed', nMasterid);
            aPermUsers := aMembers;
            perform public.et_perm_recompute(nCaseid,
                      (select array_agg(lv.u) from unnest(aPermUsers) as lv(u)
                        where not exists (select 1 from "TeamRelation" ot
                                           where ot."nCaseid" = nCaseid and ot."nUserid" = lv.u and ot."nTeamid" is distinct from nTeamid)),
                      aPermPms);
        end if;

        delete from "UserSetting" us where "nCaseid" = nCaseid and
        exists (select * from "TeamRelation" tr where tr."nTeamid" = nTeamid and tr."nCaseid" = nCaseid and tr."nUserid" = us."nUserid");
        
        delete from "TeamMaster" where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
        
        delete from "TeamRelation" where "nTeamid" = nTeamid and "nCaseid" = nCaseid;
        
        -- 2026-12-08d team permission changes: the members still in the case (on another team), now that their rows of
        -- this team are gone (nothing when the team had no active change).
        perform public.et_perm_recompute(nCaseid, aPermUsers, aPermPms);
        -- Every member still in the case gets the layer of the team(s) they stay on, and their own changes, again (also
        -- when the removed team had no change: one who held Case Admin only through this team is no longer skipped).
        aStayers := (select array_agg(distinct ot."nUserid") from "TeamRelation" ot
                      where ot."nCaseid" = nCaseid and ot."nUserid" = any (aMembers));
        if aStayers is not null then
            perform public.et_user_overrides_apply(nCaseid, aStayers);
        end if;

        open ref for
            select 1 as msg,'Team deleted' as value;
    end if;

 RETURN ref;                                                       -- Return the cursor to the caller
    END;
$function$;

-- Replaced (previous body: 2026-12-08c_team_default_role.up.sql): each row gains nPermChanges.
CREATE OR REPLACE FUNCTION public.et_teams(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid;nCaseid uuid;
BEGIN
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
nCaseid := NULLIF(parameter ->>'nCaseid','')::uuid;
/*
 select * from et_teams('{"nMasterid":2,"pageNumber":1,"nCaseid":22}','r1');FETCH All in "r1"
 
 
*/
	
OPEN ref1 FOR 
select t."nTeamid",t."cTeamname",t."cFlag",t."cClr"
-- 2026-12-08c team default role: the role a person new to the case gets on this team, NULL when none is set or the
-- one set is no longer valid for the case
,public.et_team_default_role(t."nTeamid", nCaseid) as "nDefaultRoleid"
-- 2026-12-08d team permission changes: the number of the team's active changes (the chip "N changes")
,(select count(*)::int from public."TeamPermissionOverride" o
   where o."nCaseid" = nCaseid and o."nTeamid" = t."nTeamid" and o."bActive") as "nPermChanges"
--,case when count(u."nTeamid") > 0 then jsonb_agg(distinct u) else '[]'::jsonb  end as "users"
from "TeamMaster" t
/*left join (
	select u."nUserid",u."cFname",u."cLname",u."cProfile",tr."nTeamid"
	from "UserMaster" u
	join "UserSetting" us on us."nCaseid" = nCaseid and us."nUserid" = u."nUserid"
	join "TeamRelation" tr on tr."nUserid" = u."nUserid"
) u on u."nTeamid" = t."nTeamid"*/
where t."nCaseid" = nCaseid
--group by  t."nTeamid",t."cTeamname",t."cFlag"
;
RETURN NEXT ref1;
/*
OPEN ref2 FOR 
   	select u."nUserid",u."cFname",u."cLname",u."cProfile",tr."nTeamid"
	from "UserMaster" u
	--join "UserSetting" us on  us."nUserid" = u."nUserid"
	join "TeamRelation" tr on tr."nUserid" = u."nUserid"
 	join "TeamMaster" tm on tm."nTeamid" = tr."nTeamid"
	where tm."nCaseid" = nCaseid
	;
RETURN NEXT ref2;*/
	 
END;
$function$;

-- Replaced (previous body: 2026-12-08b_override_survives_role_writes.up.sql): after the person's rows are rewritten to
-- the new role's, et_user_overrides_apply(case, ARRAY[person]) lays the team layer on top again.
CREATE OR REPLACE FUNCTION public.et_global_userrole_set(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE
  v_actor uuid; v_user uuid; v_case uuid; v_role uuid; v_ok boolean := true;
  o_msg int := -1; o_value text; o_user uuid; o_case uuid; o_role uuid; o_prev uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" a WHERE a."nUserid" = v_actor AND a."isAdmin") THEN
    o_value := 'Not allowed';
  ELSE
    BEGIN
      v_user := NULLIF(parameter->>'nUserid', '')::uuid;
      v_case := NULLIF(parameter->>'nCaseid', '')::uuid;
      v_role := NULLIF(parameter->>'nRoleid', '')::uuid;
    EXCEPTION WHEN invalid_text_representation THEN v_ok := false;
    END;
    IF NOT v_ok OR v_user IS NULL OR v_case IS NULL OR v_role IS NULL THEN
      o_value := 'Invalid request';
    ELSE
      o_user := v_user; o_case := v_case; o_role := v_role;
      -- The keys of 2026-12-04d's case-level writers, in their order: no global role change or apply (global key held
      -- exclusively there), and no case role change, seed or role toggle of this case, runs until this one ends.
      PERFORM pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
      PERFORM pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || v_case::text, 0));
      -- 2026-12-08b individual changes: this migration's per-case key, in the order of et_pm_user_override_set and
      -- before the person's rows are held.
      PERFORM pg_advisory_xact_lock(hashtextextended('et_user_perm:' || v_case::text, 0));
      -- As et_user_team_management: a custom role is held FOR SHARE, so a concurrent remove cannot pass in between.
      PERFORM 1 FROM public."RoleMaster" rm WHERE rm."nRoleid" = v_role AND rm."nSrno" IS NULL FOR SHARE;
      -- The person's rows in the case: one change of this person in this case at a time.
      PERFORM 1 FROM public."TeamRelation" lk WHERE lk."nCaseid" = v_case AND lk."nUserid" = v_user FOR UPDATE;
      -- Every check below is its own statement, after the locks: it reads the rows as a concurrent change left them.
      IF NOT EXISTS (SELECT 1 FROM public."TeamRelation" m
                       JOIN public."UserMaster" mu ON mu."nUserid" = m."nUserid"
                       JOIN public."CaseMaster" mc ON mc."nCaseid" = m."nCaseid"
                      WHERE m."nCaseid" = v_case AND m."nUserid" = v_user AND m."cStatus" = 'A') THEN
        o_value := 'User not in case';
      ELSE
        -- The role the list shows: the most recently changed active row's.
        SELECT pr."nRoleid" INTO o_prev
          FROM public."TeamRelation" pr
         WHERE pr."nCaseid" = v_case AND pr."nUserid" = v_user AND pr."cStatus" = 'A'
         ORDER BY pr."dModifyDt" DESC NULLS LAST, pr."nTRid"
         LIMIT 1;
        IF NOT public.et_role_valid_for_case(v_role, v_case) THEN
          o_value := 'Invalid role';
        ELSIF NOT EXISTS (SELECT 1 FROM public."TeamRelation" sr
                           WHERE sr."nCaseid" = v_case AND sr."nUserid" = v_user AND sr."nRoleid" IS DISTINCT FROM v_role) THEN
          o_value := 'Same role';
        ELSE
          -- The role part of et_user_team_management's role change: every row of the person in the case (inactive rows
          -- too: one role per person per case) gets the role; then their UserPermission rows of the case are replaced
          -- by the new role's denials in this case (per-user exceptions reset).
          -- 2026-12-08b individual changes: a role change clears the person's individual changes in the case
          -- (marked inactive, logged 'cleared-role-change'); the rows below are then the new role's only.
          PERFORM public.et_user_overrides_clear(v_case, ARRAY[v_user], 'cleared-role-change', v_actor);
          UPDATE public."TeamRelation" t SET "nRoleid" = v_role WHERE t."nCaseid" = v_case AND t."nUserid" = v_user;
          DELETE FROM public."UserPermission" up WHERE up."nUserid" = v_user AND up."nCaseid" = v_case;
          INSERT INTO public."UserPermission" ("nCaseid", "nPMid", "nUserid")
            SELECT v_case, d."nPMid", v_user FROM public.et_role_denials(v_case, v_role) d;
          -- 2026-12-08d team changes: the changes of the person's team(s) are laid on top of the new role's rows (none
          -- when the new role is Case Admin or based on it, nor for a super admin: et_team_perm_verdict).
          PERFORM public.et_user_overrides_apply(v_case, ARRAY[v_user]);
          o_msg := 1;
          o_value := 'Updated';
        END IF;
      END IF;
    END IF;
  END IF;

  OPEN ref FOR SELECT o_msg AS msg, o_value AS value, o_user AS "nUserid", o_case AS "nCaseid", o_role AS "nRoleid",
                      o_prev AS "nPreviousRoleid";
  RETURN ref;
END $fn$;

-- Replaced (previous body: 2026-12-08b_override_survives_role_writes.up.sql): per person ("Reset to role"), after the
-- person's rows are rewritten to the role's, et_user_overrides_apply(case, ARRAY[person]); the role branch as before.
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

	-- 2026-12-08b individual changes: this migration's per-case key, after the keys the seed took (the global key
	-- shared, then the case's: the order of et_pm_user_override_set) and before any row is written.
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));

	-- The template the role resets to: a case role has no PermissionDefault rows and resets to its base default's
	-- (2026-12-04 case roles); a default role or a global custom role (2026-12-04d) resets to its own template.
	nBaseRoleid := coalesce((select cr."nBaseRoleid" from "CaseRole" cr where cr."nRoleid" = nRoleid), nRoleid);

	delete from "RolePermission" r where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" not in (select "nPMid" from "PermissionDefault" pd where "bStatus" = false and pd."nRoleid" = nBaseRoleid) ;

	delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" not in (select "nPMid" from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid) and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid) ;

			insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
			select nCaseid,"nPMid",nRoleid,now() from "PermissionDefault" where "bStatus" = false and "nRoleid" = nBaseRoleid and
			"nPMid" not in (select "nPMid" from "RolePermission" r where r."nCaseid" = nCaseid and r."nRoleid" = nRoleid) ;



		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select distinct nCaseid,pd."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		join "PermissionDefault" pd on pd."nRoleid" = nBaseRoleid
		where  pd."bStatus" = false and  tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid
		-- 2026-12-08b (D6): only a denial the holder does not hold yet, each once: no duplicate rows any more.
		and not exists (select 1 from "UserPermission" up where up."nCaseid" = nCaseid and up."nUserid" = tr."nUserid" and up."nPMid" = pd."nPMid");

	-- 2026-12-08b individual changes: the holders follow the template above; their active individual changes are
	-- laid on top again.
	perform public.et_user_overrides_apply(nCaseid, coalesce((select array_agg(distinct tr."nUserid") from "TeamRelation" tr
		where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and tr."nUserid" is not null), '{}'::uuid[]));
else

	-- 2026-12-08b individual changes: "Reset to role" for one person. The keys of et_pm_user_override_set in its
	-- order (the global key shared: gives up after about 2 s with an answer, as the role branch does; the case's key;
	-- this migration's per-case key), then the person's active individual changes are marked inactive and logged
	-- ('reset-all'); the reseed below then gives the role's values, each denial once.
	if not public.et_global_roles_lock(false) then
		OPEN ref1 FOR
		select -1 as msg,'Roles are being updated, try again' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;
	perform pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || nCaseid::text, 0));
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
	perform public.et_user_overrides_clear(nCaseid, ARRAY[nUserid], 'reset-all', nMasterid);

	delete from "UserPermission" where "nCaseid" = nCaseid and "nUserid" = nUserid ;

	-- 2026-12-04 case roles: the user's denials are their role's denials IN THIS CASE (et_role_denials).
	insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select distinct nCaseid,d."nPMid",tr."nUserid",now()
		from "TeamRelation" tr
		cross join lateral public.et_role_denials(nCaseid, tr."nRoleid") d
		where  tr."nUserid" = nUserid and  tr."nCaseid" = nCaseid ;

	-- 2026-12-08d team changes: the changes of the person's team(s) are laid on top of the role's rows again (none for a
	-- super admin or a Case Admin); the person's own changes were cleared above.
	perform public.et_user_overrides_apply(nCaseid, ARRAY[nUserid]);
end if;

OPEN ref1 FOR

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;

END;
$function$;

-- Replaced (previous body: 2026-12-08b_override_survives_role_writes.up.sql): per user, 'role' only when the value sent
-- is the team verdict (when there is one) or else the role's value; the role branch as before.
CREATE OR REPLACE FUNCTION public.et_pm_update_modules(parameter json, ref1 refcursor)
 RETURNS SETOF refcursor
 LANGUAGE plpgsql
AS $function$
declare nMasterid uuid; nCaseid uuid; nRoleid uuid; nUserid uuid; bValue boolean; nPMid int;
v_state text; v_cur refcursor := 'et_pm_update_modules_user'; v_row record;
BEGIN

nMasterid := (parameter ->>'nMasterid')::uuid;
nCaseid := (parameter ->>'nCaseid')::uuid;
nRoleid := (parameter ->>'nRoleid')::uuid;
nUserid := (parameter ->>'nUserid')::uuid;
bValue := (parameter ->>'bValue')::boolean;
nPMid := (parameter ->>'nPMid')::int;

/*
 select * from et_pm_update_modules('{""nMasterid"":2,""nRoleid"":2,""cStatus"":""A"",""nCaseid"":22}','r1');FETCH All in ""r1""

select * From ""PermissionModule""
select * From ""RolePermission""
select * From ""UserPermission""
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

	-- 2026-12-04 case roles (fix round 1): a never-seeded case is first seeded for ALL five default roles
	-- (et_case_seed_default_roles, migration A), so this edit cannot leave it "seeded" for the edited role only (the
	-- other default roles would then have no denial at all).
	perform public.et_case_seed_default_roles(nCaseid);

	-- 2026-12-08b individual changes: this migration's per-case key, after the keys the seed took (the global key
	-- shared, then the case's: the order of et_pm_user_override_set) and before any row is written.
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));

	if(bValue) then
		delete from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" = nPMid;		
		delete from "UserPermission" where "nCaseid" = nCaseid and "nPMid" = nPMid and "nUserid" in (select "nUserid" from "TeamRelation" where "nRoleid" = nRoleid and "nCaseid" = nCaseid);		
	else
		if not exists(select * from "RolePermission" where "nCaseid" = nCaseid and "nRoleid" = nRoleid and "nPMid" = nPMid) then
				insert into "RolePermission"("nCaseid","nPMid","nRoleid","dModifydt")
				values(nCaseid,nPMid,nRoleid,now());
		end if;
		
		
		insert into "UserPermission" ("nCaseid","nPMid","nUserid","dCreateDt")
		select nCaseid,nPMid,tr."nUserid",now() 
		from "TeamRelation" tr where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and not exists (
			select * from "UserPermission" up where up."nCaseid" = nCaseid and up."nPMid" = nPMid and up."nUserid" = tr."nUserid"
		);
		
		
	end if;

	-- 2026-12-08b individual changes: the holders of the role followed the role above; the active individual
	-- changes of those holders are laid on top again (an Allow stays allowed, a Deny stays denied).
	perform public.et_user_overrides_apply(nCaseid, coalesce((select array_agg(distinct tr."nUserid") from "TeamRelation" tr
		where tr."nCaseid" = nCaseid and tr."nRoleid" = nRoleid and tr."nUserid" is not null), '{}'::uuid[]));

else

	-- 2026-12-08b individual changes: the per-user branch writes no bare "UserPermission" row any more. It records an
	-- individual change through et_pm_user_override_set: state 'role' when bValue is the value the person's role(s)
	-- give, else 'allow' / 'deny'. No user (and no role), no case or no bValue: refused, nothing written. The
	-- setter's own refusals (Invalid request, User not in case, Not allowed) are passed on as { msg -1, value }.
	if nUserid IS NULL or nCaseid IS NULL or bValue IS NULL then
		OPEN ref1 FOR
		select -1 as msg,'Invalid request' as value;
		RETURN NEXT ref1;
		RETURN;
	end if;
	-- The setter's keys in the setter's order, so the role's value is read as the last role change left it.
	perform pg_advisory_xact_lock_shared(hashtextextended('et_global_roles', 0));
	perform pg_advisory_xact_lock(hashtextextended('et_case_rolebuilder:' || nCaseid::text, 0));
	perform pg_advisory_xact_lock(hashtextextended('et_user_perm:' || nCaseid::text, 0));
	-- 2026-12-08d team changes: 'role' when bValue is the value the person has without an own change: the team verdict
	-- when one of their teams has an active change on the permission (et_team_perm_verdict; none for a super admin or a
	-- Case Admin), else the role's value. So a 'deny' where the team allows is kept as the person's own Deny.
	v_state := case when bValue = coalesce((select v."bAllow" from public.et_team_perm_verdict(nCaseid, nUserid) v where v."nPMid" = nPMid),
	                                       (not exists (select 1 from public.et_user_role_denied(nCaseid, nUserid) d where d."nPMid" = nPMid))) then 'role'
	                when bValue then 'allow' else 'deny' end;
	perform public.et_pm_user_override_set(json_build_object('nMasterid', nMasterid, 'nCaseid', nCaseid, 'nUserid', nUserid,
		'nPMid', nPMid, 'cState', v_state), v_cur);
	fetch v_cur into v_row;
	close v_cur;
	OPEN ref1 FOR
	select v_row.msg as msg, v_row.value as value;
	RETURN NEXT ref1;
	RETURN;
end if;

OPEN ref1 FOR 

select 1 as msg,'Updated' as value;

RETURN NEXT ref1;
	 
END;
$function$;

COMMIT;
