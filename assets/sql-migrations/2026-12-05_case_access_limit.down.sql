-- 2026-12-05_case_access_limit.down.sql
--
-- Rollback of 2026-12-05_case_access_limit.up.sql. Roll back the matching coreapi, realtime-server and front end first
-- (the gate calls et_case_access_ended; the Users page calls et_admin_userlist).
--
-- !!! WARNING: DESTRUCTIVE once a limit was set. This script DROPS COLUMN public."TeamRelation"."dAccessEnd", the only
-- !!! record of every per-case end date that was set. It cannot be rebuilt from other tables. Do NOT run it without the
-- !!! owner's separate, explicit approval of this exact operation (Golden Rule 1). When any TeamRelation row has a
-- !!! "dAccessEnd" the script refuses to run unless the session setting etabella.drop_access_end is 'yes'.
--
-- What it does
--   1. Restores rt_entry_eligible(uuid, uuid) to its previous body, copied verbatim from
--      2026-10-08_realtime_entry.up.sql: ended people are no longer excluded from Realtime entry.
--   2. Drops the six new functions: et_admin_userlist, et_case_accesslimit_list, et_case_accesslimit_set,
--      et_user_endedcases, et_case_access_state, et_case_access_ended.
--   3. Drops the column public."TeamRelation"."dAccessEnd".
-- What it does NOT do
--   * It deletes and changes no row of any table; dropping the column removes that one value from every TeamRelation row.
--   * Consequence (behaviour): nobody is limited any more (the state at release). Applying the up script again starts
--     with no limit on any row.
--
-- Safety: one transaction; the same database guard as the up script. Drift guard: before changing anything the script
-- hashes the live body of rt_entry_eligible(uuid, uuid) as md5(btrim(regexp_replace(prosrc, '\s+', ' ', 'g'))) and runs
-- only when it is the up script's own body, af60cdb4388927e6dc697367c7a73529 (see the up script's header). Any other body (a later migration's
-- version, a hand edit) or a missing function stops with "Drift" and nothing is changed. Then the data guard above
-- (rows with a "dAccessEnd") applies.
-- Run (only after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -c "SELECT set_config('etabella.drop_access_end', 'yes', false)" -f 2026-12-05_case_access_limit.down.sql

BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the case access limit rollback';
  END IF;
  -- Drift guard (see the header): only over the up script's own body of rt_entry_eligible.
  IF (SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
       WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)'))
     IS DISTINCT FROM 'af60cdb4388927e6dc697367c7a73529' THEN
    RAISE EXCEPTION 'Drift: the live body of rt_entry_eligible (md5 %) is not the one 2026-12-05_case_access_limit.up.sql wrote; nothing was changed',
      COALESCE((SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) FROM pg_proc p
                 WHERE p.oid = to_regprocedure('public.rt_entry_eligible(uuid, uuid)')), 'none: the function is missing');
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'TeamRelation' AND column_name = 'dAccessEnd') THEN
    IF COALESCE(current_setting('etabella.drop_access_end', true), '') <> 'yes'
       AND EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."dAccessEnd" IS NOT NULL) THEN
      RAISE EXCEPTION 'TeamRelation holds % rows with a dAccessEnd: dropping the column destroys those limits. Set etabella.drop_access_end = yes only with the owner''s approval of this exact operation',
        (SELECT count(*) FROM public."TeamRelation" t WHERE t."dAccessEnd" IS NOT NULL);
    END IF;
  END IF;
END $$;

-- ---- from 2026-10-08_realtime_entry.up.sql
CREATE OR REPLACE FUNCTION public.rt_entry_eligible(p_session uuid,p_user uuid) RETURNS boolean
LANGUAGE sql STABLE AS $$
 SELECT EXISTS (SELECT 1 FROM public."RSessionMaster" r JOIN public."UserMaster" u ON u."nUserid"=p_user
 WHERE r."nSesid"=p_session AND r."dDelDt" IS NULL AND
   (u."isAdmin" IS TRUE OR EXISTS (SELECT 1 FROM public."TeamRelation" t WHERE t."nCaseid"=r."nCaseid" AND t."nUserid"=p_user AND t."cStatus"='A')
    OR EXISTS (SELECT 1 FROM public."RSessionDetail" d WHERE d."nSesid"=r."nSesid" AND d."nUserid"=p_user AND d."dDelDt" IS NULL)))
$$;

DROP FUNCTION IF EXISTS public.et_admin_userlist(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_accesslimit_list(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_accesslimit_set(json, refcursor);
DROP FUNCTION IF EXISTS public.et_user_endedcases(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_access_state(json, refcursor);
DROP FUNCTION IF EXISTS public.et_case_access_ended(uuid, uuid);
ALTER TABLE public."TeamRelation" DROP COLUMN IF EXISTS "dAccessEnd";
COMMIT;
