-- 2026-12-13b_workspace_task_users_own_team.up.sql
--
-- Workspace card, finding W1, owner decision D5 (a) 2026-12-13 (plan docs/superpowers/plans/2026-12-13-workspace-card.md
-- in the front-end repo; the owner's team rule: nothing is visible or shareable outside the user's team on a case).
--
-- Why
-- ---
--   et_workspace_task_users (GET workspace/tasks/users, the task assignee picker) lists EVERY TeamRelation row of the
--   case: people of other teams and members whose access to the case ended. A task given to them shares its subject,
--   notes and linked facts across teams.
--
-- What it does
-- ------------
--   * Replaces the body of public.et_workspace_task_users(json, refcursor): same arguments, same columns, same order;
--     it now lists only ACTIVE members (cStatus 'A') who share an active team with the caller on the case, and for a
--     super admin with no active team row there, every active member. coreapi applies the same rule in code
--     (TASK_ASSIGNABLE_SQL, from the same release), so the two may ship in either order.
--
-- What it does NOT do
-- -------------------
--   * No table, data, other function, grant or owner change. Assignees a task already has stay.
--
-- Safety
-- ------
--   * One transaction; runs only in etabella_tech_uuid, or in the database named by etabella.expected_database.
--   * Drift guard: the function must exist with the body of 2026-08-20_workspace_tasks (md5(prosrc) 176075b05ee1af965c9d7767ea254e6a);
--     when it already carries this change nothing is written; any other body is refused (nothing changed).
--   * Test: 2026-12-13b_workspace_task_users_own_team.test.sql (etabella_scratch_* database only).
--   * Rollback: 2026-12-13b_workspace_task_users_own_team.down.sql (puts the 2026-08-20 body back).
--   * Apply kit: apply-workspace-task-users-2026-12-13b.ps1 (check only by default; -Apply with the owner's yes).

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database). Nothing was changed.', current_database();
  END IF;
END $$;

DO $$
DECLARE src text;
BEGIN
  SELECT p.prosrc INTO src FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.oid = to_regprocedure('public.et_workspace_task_users(json, refcursor)');
  IF src IS NULL THEN
    RAISE EXCEPTION 'Drift: public.et_workspace_task_users(json, refcursor) does not exist. Nothing was changed.';
  END IF;
  IF src NOT LIKE '%2026-12-13b%' AND md5(src) <> '176075b05ee1af965c9d7767ea254e6a' THEN
    RAISE EXCEPTION 'Drift: et_workspace_task_users has an unexpected body (md5 %). Nothing was changed.', md5(src);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.et_workspace_task_users(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
    nCaseid   uuid;
    nMasterid uuid;
BEGIN
    -- 2026-12-13b (Workspace card W1, owner D5 (a)): the people the caller may give a task to: ACTIVE members of the
    -- case who share an active team with the caller there; for a super admin with no active team row on the case, any
    -- active member. coreapi TASK_ASSIGNABLE_SQL is the same rule (the task builders refuse anyone else).
    nCaseid   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    nMasterid := NULLIF(parameter ->> 'nMasterid', '')::uuid;

    OPEN ref FOR
    SELECT DISTINCT
        u."nUserid",
        u."cFname",
        u."cLname",
        u."cProfile"
    FROM "TeamRelation" tr
    JOIN "UserMaster" u ON u."nUserid" = tr."nUserid"
    WHERE tr."nCaseid" = nCaseid
      AND tr."cStatus" = 'A'
      AND (EXISTS (SELECT 1 FROM "TeamRelation" c
                    WHERE c."nCaseid" = nCaseid AND c."nUserid" = nMasterid AND c."cStatus" = 'A' AND c."nTeamid" = tr."nTeamid")
           OR (NOT EXISTS (SELECT 1 FROM "TeamRelation" c
                            WHERE c."nCaseid" = nCaseid AND c."nUserid" = nMasterid AND c."cStatus" = 'A')
               AND EXISTS (SELECT 1 FROM "UserMaster" a WHERE a."nUserid" = nMasterid AND a."isAdmin" = true)))
    ORDER BY u."cFname", u."cLname";

    RETURN ref;
END;
$function$;

COMMIT;
