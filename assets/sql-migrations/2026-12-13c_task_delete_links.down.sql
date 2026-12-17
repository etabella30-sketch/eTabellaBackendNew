-- 2026-12-13c_task_delete_links.down.sql
--
-- Rollback of 2026-12-13c_task_delete_links.up.sql: puts the 2026-09-30 body of public.et_task_delete back (task
-- deletes leave FMTasks / BDTasks rows again). Links removed while 2026-12-13c was live are not restored.
-- Runs only in etabella_tech_uuid (or the database named by etabella.expected_database); only when the function carries
-- the 2026-12-13c body (md5 without carriage returns 9dbc7bc5de15442eafe768f9462cf46c); when it already has the 2026-09-30 body nothing is written; any
-- other body is refused (nothing changed).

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
        open ref for select 1 msg,'Deleted' value;
    
    else
    
        open ref for select -1 msg,'You do not have a permission for delete' value;

    end if;
 Return ref;
 -- Return the cursor to the caller
    END;
$function$;

COMMIT;
