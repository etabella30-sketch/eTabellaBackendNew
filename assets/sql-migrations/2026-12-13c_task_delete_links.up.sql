-- 2026-12-13c_task_delete_links.up.sql
--
-- Workspace card, finding W6, owner option (a) 2026-12-13 (plan docs/superpowers/plans/2026-12-13-workspace-card.md in
-- the front-end repo).
--
-- Why
-- ---
--   et_task_delete (coreapi POST task/taskdelete, creator only) removes the task from TaskMaster, TaskDetail,
--   TaskReminders and TaskShared, but leaves its fact links (FMTasks) and document links (BDTasks). No foreign key or
--   trigger removes them. The fact and document lists count raw link rows (et_fact_get_detail t_tasks,
--   et_workspace_fact_list, et_navigate_factlist, ...), so a fact keeps showing a task that no longer exists.
--
-- What it does
-- ------------
--   * Replaces the body of public.et_task_delete(json, refcursor): same arguments, same answers, same creator-only rule;
--     when the creator deletes a task it now also deletes that task's FMTasks and BDTasks rows, in the same call.
--
-- What it does NOT do
-- -------------------
--   * No table, other function, grant or owner change.
--   * Links already left behind by earlier deletes stay: removing them is a separate, approved operation.
--   * A refused delete (not the creator, unknown task) still removes nothing.
--
-- Safety
-- ------
--   * One transaction; runs only in etabella_tech_uuid, or in the database named by etabella.expected_database.
--   * Drift guard (md5 of the body with carriage returns removed, so a CRLF checkout of this file is recognised): the
--     function must exist with the body of the 2026-09-30 dump (sp-audit/sp/public/et_task_delete.sql, md5 850bb47ab0e5911398c3cc8db9f2a5a0); when it already carries this change (md5 9dbc7bc5de15442eafe768f9462cf46c) nothing is
--     written; any other body is refused (nothing changed).
--   * Test: 2026-12-13c_task_delete_links.test.sql (etabella_scratch_* database only).
--   * Rollback: 2026-12-13c_task_delete_links.down.sql (puts the 2026-09-30 body back).
--   * Apply kit: apply-task-delete-links-2026-12-13c.ps1 (check only by default; -Apply with the owner's yes).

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
   WHERE n.nspname = 'public' AND p.oid = to_regprocedure('public.et_task_delete(json, refcursor)');
  IF src IS NULL THEN
    RAISE EXCEPTION 'Drift: public.et_task_delete(json, refcursor) does not exist. Nothing was changed.';
  END IF;
  IF md5(replace(src, chr(13), '')) NOT IN ('850bb47ab0e5911398c3cc8db9f2a5a0', '9dbc7bc5de15442eafe768f9462cf46c') THEN
    RAISE EXCEPTION 'Drift: et_task_delete has an unexpected body (md5 %). Nothing was changed.', md5(replace(src, chr(13), ''));
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.et_task_delete(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$

declare nTaskid uuid; nMasterid uuid;

BEGIN
nTaskid := NULLIF(parameter ->>'nTaskid','')::uuid;
nMasterid := NULLIF(parameter ->>'nMasterid','')::uuid;
-- select * from et_task_delete ('{""nTaskid"":86,""nMasterid"":43}','r');fetch all in ""r"";
-- select * from et_task_detele ('{""nTaskid"":84,""nMasterid"":43}','r');fetch all in ""r"";

    if exists(select * from "TaskMaster" where "nTaskid" = nTaskid and "nUserid" = nMasterid) then
        delete from "TaskMaster" where "nTaskid" = nTaskid;
        delete from "TaskDetail" where "nTaskid" = nTaskid;
        delete from "TaskReminders" where "nTaskid" = nTaskid;
        delete from "TaskShared" where "nTaskid" = nTaskid;
        -- 2026-12-13c (Workspace card W6): the task's fact and document links go with it.
        delete from "FMTasks" where "nTaskid" = nTaskid;
        delete from "BDTasks" where "nTaskid" = nTaskid;
        open ref for select 1 msg,'Deleted' value;
    
    else
    
        open ref for select -1 msg,'You do not have a permission for delete' value;

    end if;
 Return ref;
 -- Return the cursor to the caller
    END;
$function$;

COMMIT;
