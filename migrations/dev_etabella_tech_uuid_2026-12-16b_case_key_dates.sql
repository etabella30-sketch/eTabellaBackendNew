-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 17:43:11 IST, on the owner's yes in chat ("Yes, after the check"),
-- after the fix-wave re-review passed. File applied = this script as committed in 175fcc50e (LF, file md5 871a3430...;
-- this header is the only later change). psql -v ON_ERROR_STOP=1, one transaction, exit 0. Before: no Overview
-- functions, no CaseKeyDate, S1 helper et_case_home_visible_docs(uuid,uuid) present. After (read-only check):
-- CaseKeyDate created, 0 rows; et_case_keydate_list 2b2e3b4e, _save 20ff44f9, _remove 482812e8. A timing run in a rolled-back transaction came first (largest case ~0.75 s summary).
--
-- Case overview, Key dates (hearing timetable items of a case; plan 2026-12-16-case-overview, Task 4).
-- NEW table (empty when the script runs; nothing existing is changed or written):
--   "CaseKeyDate"  one row per key date: case, date, title (1-200 characters after trimming), done flag, removed flag,
--                  who created / last changed it and when. "Removing" a date only sets bRemoved: no row is ever deleted.
-- NEW procedures (parameter json, ref refcursor) RETURNS refcursor, coreapi's only way in (Task 5 decides who may call
-- them; these functions check no access themselves):
--   et_case_keydate_list    {nCaseid}                                   -> nKeydateid, dDate, cTitle, bDone
--                                                                          (not removed; by date, then title)
--   et_case_keydate_save    {nCaseid, nKeydateid|null, dDate, cTitle, bDone, nMasterid}
--                                                                       -> the saved row (nKeydateid, nCaseid, dDate,
--                                                                          cTitle, bDone). No nKeydateid = add. With one,
--                                                                          it must belong to nCaseid and not be removed,
--                                                                          else no row and nothing is changed.
--                                                                          A blank / over-long title or missing date is
--                                                                          refused with a database error (check / not null).
--   et_case_keydate_remove  {nCaseid, nKeydateid, nMasterid}            -> nKeydateid, or no row (wrong case, unknown,
--                                                                          or already removed).
-- nMasterid (the signed-in user, set from the token by coreapi) becomes nCreateId / nUpdateId.
--
-- Re-runnable (IF NOT EXISTS / CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the
-- test databases). gen_random_uuid() is built in from PostgreSQL 13; earlier migrations here already use it.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16b_case_key_dates_rollback.sql (drops the 3 functions; the table and its
-- rows are KEPT; dropping them needs its own approval).
-- Test (isolated test database only): dev_etabella_tech_uuid_2026-12-16b_case_key_dates_test.sql.
-- =====================================================================================================================
\set ON_ERROR_STOP on

-- Final review FI5: stop on the first error, and refuse inside the transaction before anything is created or dropped.
BEGIN;

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

CREATE TABLE IF NOT EXISTS public."CaseKeyDate" (
  "nKeydateid" uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nCaseid"    uuid NOT NULL,
  "dDate"      date NOT NULL,
  "cTitle"     varchar(200) NOT NULL CHECK (length(btrim("cTitle")) BETWEEN 1 AND 200),
  "bDone"      boolean NOT NULL DEFAULT false,
  "bRemoved"   boolean NOT NULL DEFAULT false,
  "nCreateId"  uuid,
  "dCreateDt"  timestamptz DEFAULT now(),
  "nUpdateId"  uuid,
  "dUpdateDt"  timestamptz
);
CREATE INDEX IF NOT EXISTS "CaseKeyDate_nCaseid_live_idx" ON public."CaseKeyDate" ("nCaseid") WHERE NOT "bRemoved";

-- et_case_keydate_list: the live key dates of a case.
CREATE OR REPLACE FUNCTION public.et_case_keydate_list(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  vCase uuid := NULLIF(parameter ->> 'nCaseid', '')::uuid;
BEGIN
  OPEN ref FOR
    SELECT k."nKeydateid", k."dDate", k."cTitle", k."bDone"
      FROM public."CaseKeyDate" k
     WHERE k."nCaseid" = vCase AND NOT k."bRemoved"
     ORDER BY k."dDate", k."cTitle", k."nKeydateid";
  RETURN ref;
END
$function$;

-- et_case_keydate_save: adds a key date (no nKeydateid) or changes one of this case that is not removed.
CREATE OR REPLACE FUNCTION public.et_case_keydate_save(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vCase   uuid    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  vId     uuid    := NULLIF(parameter ->> 'nKeydateid', '')::uuid;
  vDate   date    := NULLIF(parameter ->> 'dDate', '')::date;
  vTitle  text    := btrim(parameter ->> 'cTitle');
  vDone   boolean := NULLIF(parameter ->> 'bDone', '')::boolean;
  vMaster uuid    := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  vRow    public."CaseKeyDate"%ROWTYPE;
BEGIN
  IF vId IS NULL THEN
    INSERT INTO public."CaseKeyDate" ("nCaseid", "dDate", "cTitle", "bDone", "nCreateId")
    VALUES (vCase, vDate, vTitle, coalesce(vDone, false), vMaster)
    RETURNING * INTO vRow;
  ELSE
    UPDATE public."CaseKeyDate" k
       SET "dDate" = vDate, "cTitle" = vTitle, "bDone" = coalesce(vDone, k."bDone"),
           "nUpdateId" = vMaster, "dUpdateDt" = now()
     WHERE k."nKeydateid" = vId AND k."nCaseid" = vCase AND NOT k."bRemoved"
    RETURNING * INTO vRow;
  END IF;

  IF vRow."nKeydateid" IS NULL THEN
    OPEN ref FOR SELECT NULL::uuid AS "nKeydateid", NULL::uuid AS "nCaseid", NULL::date AS "dDate",
                        NULL::varchar AS "cTitle", NULL::boolean AS "bDone" WHERE false;
  ELSE
    OPEN ref FOR SELECT vRow."nKeydateid" AS "nKeydateid", vRow."nCaseid" AS "nCaseid", vRow."dDate" AS "dDate",
                        vRow."cTitle" AS "cTitle", vRow."bDone" AS "bDone";
  END IF;
  RETURN ref;
END
$function$;

-- et_case_keydate_remove: marks a key date of this case as removed (the row stays).
CREATE OR REPLACE FUNCTION public.et_case_keydate_remove(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vCase   uuid := NULLIF(parameter ->> 'nCaseid', '')::uuid;
  vId     uuid := NULLIF(parameter ->> 'nKeydateid', '')::uuid;
  vMaster uuid := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  vDone   uuid;
BEGIN
  UPDATE public."CaseKeyDate" k
     SET "bRemoved" = true, "nUpdateId" = vMaster, "dUpdateDt" = now()
   WHERE k."nKeydateid" = vId AND k."nCaseid" = vCase AND NOT k."bRemoved"
  RETURNING k."nKeydateid" INTO vDone;

  IF vDone IS NULL THEN
    OPEN ref FOR SELECT NULL::uuid AS "nKeydateid" WHERE false;
  ELSE
    OPEN ref FOR SELECT vDone AS "nKeydateid";
  END IF;
  RETURN ref;
END
$function$;

COMMIT;
