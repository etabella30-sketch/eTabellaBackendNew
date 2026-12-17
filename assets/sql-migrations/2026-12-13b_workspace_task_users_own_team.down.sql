-- 2026-12-13b_workspace_task_users_own_team.down.sql
--
-- Rollback of 2026-12-13b: puts back the 2026-08-20 body of public.et_workspace_task_users (every TeamRelation row of
-- the case). coreapi still filters the list by TASK_ASSIGNABLE_SQL. Changes no data. Refuses a body that is neither.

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
  IF src IS NULL OR (src NOT LIKE '%2026-12-13b%' AND md5(src) <> '176075b05ee1af965c9d7767ea254e6a') THEN
    RAISE EXCEPTION 'Drift: et_workspace_task_users is missing or has an unexpected body. Nothing was changed.';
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
    ORDER BY u."cFname", u."cLname";

    RETURN ref;
END;
$function$;

COMMIT;
