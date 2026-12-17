-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-15 15:26:51 IST, owner's yes ("Yes, apply A"), one
-- transaction, exit 0 (file md5 before this line: dffc39d7). md5(prosrc) first 8 after: start 0080d50b, update ec6c82eb,
-- item c1c0db52, list 808ff5fa, get 0ba3f57d, summary 3d848c4a, cancel 8517cf81, visible 147ba329, status_now 7443d9c1;
-- et_process_detail e6c70f83 and et_process_retry 11b65944 untouched; both tables empty.
--
-- Processes (plan qa-reports/auto-hyperlink-2026-12-15/PLAN.md, phase A, owner 2026-12-15 "Go ahead with A + B"):
-- one record for every background process (upload, conversion, OCR, pagination, auto hyperlink, batch file, bundle
-- index, export, download), shown in Admin > Case > Processes and Admin > Processes, kept after the window is closed.
--
-- NEW tables (empty when the script runs; nothing existing is changed or written):
--   "ProcessRun"      one row per run: kind, case, section, folder/file, who started it (NULL = automatic), status,
--                     counts, the file being worked on, a short summary; a cancel flag the service reads.
--   "ProcessRunItem"  one row per FAILED or SKIPPED file of a run (file + reason). Files that succeed get no row.
-- NEW procedures (parameter json, ref refcursor), the services' and coreapi's only way in:
--   et_process_start / et_process_update / et_process_item   written by the services (server side)
--   et_process_list / et_process_get / et_process_summary    read by coreapi GET processes...
--   et_process_cancel                                        coreapi POST processes/cancel
--   et_process_visible / et_process_status_now               helpers (who sees which run; 'stalled')
-- Who sees what is decided by coreapi and passed as cView: 'all' (super admin), 'case' (Case Admin of nCaseid),
-- 'own' (only runs the person started). A run left waiting/running with no update for 10 minutes is shown as
-- 'stalled' (worked out when read; nothing is written). Nothing in this script deletes a row; no procedure deletes.
--
-- Re-runnable (IF NOT EXISTS / CREATE OR REPLACE). Refuses to run on any database but etabella_tech_uuid (and the
-- test databases). ROLLBACK: dev_etabella_tech_uuid_2026-12-15_process_runs_rollback.sql (drops the 9 procedures;
-- the two tables and their rows are KEPT; dropping them needs its own approval).
-- Test (throwaway database only): dev_etabella_tech_uuid_2026-12-15_process_runs_test.sql.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

BEGIN;

CREATE TABLE IF NOT EXISTS public."ProcessRun" (
  "nProcessid"      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "cKind"           varchar(20) NOT NULL
                    CHECK ("cKind" IN ('upload','conversion','ocr','pagination','hyperlink','batchfile','index','export','download')),
  "nCaseid"         uuid NOT NULL,
  "nSectionid"      uuid,
  "nBundleid"       uuid,
  "nBundledetailid" uuid,
  "cScope"          text,
  "nUserid"         uuid,
  "cTrigger"        varchar(12) NOT NULL DEFAULT 'manual' CHECK ("cTrigger" IN ('manual','automatic')),
  "cStatus"         varchar(12) NOT NULL DEFAULT 'waiting'
                    CHECK ("cStatus" IN ('waiting','running','done','partial','failed','cancelled')),
  "nTotal"          integer NOT NULL DEFAULT 0 CHECK ("nTotal" >= 0),
  "nDone"           integer NOT NULL DEFAULT 0 CHECK ("nDone" >= 0),
  "nFailed"         integer NOT NULL DEFAULT 0 CHECK ("nFailed" >= 0),
  "nSkipped"        integer NOT NULL DEFAULT 0 CHECK ("nSkipped" >= 0),
  "cCurrent"        text,
  "cMessage"        text,
  "jSummary"        jsonb NOT NULL DEFAULT '{}'::jsonb,
  "bCancel"         boolean NOT NULL DEFAULT false,
  "bCancellable"    boolean NOT NULL DEFAULT false,     -- false: the run has its own stop (pagination) or none
  "nCancelUserid"   uuid,
  "dCreateDt"       timestamptz NOT NULL DEFAULT now(),
  "dStartDt"        timestamptz,
  "dUpdateDt"       timestamptz NOT NULL DEFAULT now(),
  "dEndDt"          timestamptz
);
CREATE INDEX IF NOT EXISTS "ProcessRun_case_created" ON public."ProcessRun" ("nCaseid", "dCreateDt" DESC);
CREATE INDEX IF NOT EXISTS "ProcessRun_created" ON public."ProcessRun" ("dCreateDt" DESC);
CREATE INDEX IF NOT EXISTS "ProcessRun_open" ON public."ProcessRun" ("cStatus") WHERE "cStatus" IN ('waiting','running');

CREATE TABLE IF NOT EXISTS public."ProcessRunItem" (
  "nItemid"         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nProcessid"      uuid NOT NULL REFERENCES public."ProcessRun" ("nProcessid"),
  "nBundledetailid" uuid,
  "cName"           text,
  "cResult"         varchar(10) NOT NULL CHECK ("cResult" IN ('failed','skipped')),
  "cReason"         text,
  "dCreateDt"       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS "ProcessRunItem_run" ON public."ProcessRunItem" ("nProcessid", "dCreateDt");

-- ---------------------------------------------------------------------------------------------------------------------
-- Written by the services.

-- et_process_start: a new run. nMasterid = who started it (left out/'' = automatic). nSectionid must be in nCaseid.
CREATE OR REPLACE FUNCTION public.et_process_start(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vCase uuid; vSection uuid; vFolder uuid; vFile uuid; vUser uuid; vKind text; vTrigger text; vStatus text;
  vTotal int; vId uuid; vCancellable boolean;
BEGIN
  BEGIN
    vCase    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vSection := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    vFolder  := NULLIF(parameter ->> 'nBundleid', '')::uuid;
    vFile    := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
    vUser    := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vTotal   := COALESCE(NULLIF(parameter ->> 'nTotal', '')::int, 0);
    vCancellable := COALESCE(NULLIF(parameter ->> 'bCancellable', '')::boolean, false);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vKind    := parameter ->> 'cKind';
  vTrigger := COALESCE(NULLIF(parameter ->> 'cTrigger', ''), CASE WHEN vUser IS NULL THEN 'automatic' ELSE 'manual' END);
  vStatus  := COALESCE(NULLIF(parameter ->> 'cStatus', ''), 'waiting');
  IF vCase IS NULL OR vKind IS NULL
     OR vKind NOT IN ('upload','conversion','ocr','pagination','hyperlink','batchfile','index','export','download')
     OR vTrigger NOT IN ('manual','automatic') OR vStatus NOT IN ('waiting','running') OR vTotal < 0 THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF vSection IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM "SectionMaster" s WHERE s."nSectionid" = vSection AND s."nCaseid" = vCase) THEN
    OPEN ref FOR SELECT -1 AS msg, 'The section is not in this case.' AS value;
    RETURN ref;
  END IF;
  INSERT INTO "ProcessRun" ("cKind", "nCaseid", "nSectionid", "nBundleid", "nBundledetailid", "cScope", "nUserid",
                            "cTrigger", "cStatus", "nTotal", "dStartDt", "bCancellable")
  VALUES (vKind, vCase, vSection, vFolder, vFile, left(NULLIF(parameter ->> 'cScope', ''), 500), vUser,
          vTrigger, vStatus, vTotal, CASE WHEN vStatus = 'running' THEN now() END, vCancellable)
  RETURNING "nProcessid" INTO vId;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vId AS "nProcessid";
  RETURN ref;
END
$function$;

-- et_process_update: counts, status, current file, message, summary (each only when given). A finished run
-- (done, partial, failed, cancelled) is not changed again. Answers bCancel so the service can stop.
CREATE OR REPLACE FUNCTION public.et_process_update(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vId uuid; vStatus text; vRow "ProcessRun"%ROWTYPE; vSummary jsonb;
  vTotal int; vDone int; vFailed int; vSkipped int;
BEGIN
  BEGIN
    vId      := NULLIF(parameter ->> 'nProcessid', '')::uuid;
    vTotal   := NULLIF(parameter ->> 'nTotal', '')::int;
    vDone    := NULLIF(parameter ->> 'nDone', '')::int;
    vFailed  := NULLIF(parameter ->> 'nFailed', '')::int;
    vSkipped := NULLIF(parameter ->> 'nSkipped', '')::int;
    vSummary := CASE WHEN parameter -> 'jSummary' IS NULL OR json_typeof(parameter -> 'jSummary') <> 'object' THEN NULL
                     ELSE (parameter -> 'jSummary')::jsonb END;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  -- The services' database layer (QueryBuilder) sends every j... field as JSON TEXT: read that too. A text that is not
  -- a JSON object is ignored, so a broken summary never stops the progress itself from being saved.
  IF vSummary IS NULL AND json_typeof(parameter -> 'jSummary') = 'string' THEN
    BEGIN
      vSummary := (parameter ->> 'jSummary')::jsonb;
      IF jsonb_typeof(vSummary) <> 'object' THEN vSummary := NULL; END IF;
    EXCEPTION WHEN others THEN
      vSummary := NULL;
    END;
  END IF;
  vStatus := NULLIF(parameter ->> 'cStatus', '');
  IF vId IS NULL OR (vStatus IS NOT NULL AND vStatus NOT IN ('waiting','running','done','partial','failed','cancelled'))
     OR least(vTotal, vDone, vFailed, vSkipped) < 0 THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  SELECT * INTO vRow FROM "ProcessRun" WHERE "nProcessid" = vId FOR UPDATE;
  IF NOT FOUND THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  IF vRow."cStatus" IN ('done','partial','failed','cancelled') THEN
    OPEN ref FOR SELECT -1 AS msg, 'This process has already finished.' AS value, vRow."bCancel" AS "bCancel", vRow."cStatus" AS "cStatus";
    RETURN ref;
  END IF;
  UPDATE "ProcessRun" SET
    "cStatus"   = COALESCE(vStatus, "cStatus"),
    "nTotal"    = COALESCE(vTotal, "nTotal"),
    "nDone"     = COALESCE(vDone, "nDone"),
    "nFailed"   = COALESCE(vFailed, "nFailed"),
    "nSkipped"  = COALESCE(vSkipped, "nSkipped"),
    "cCurrent"  = CASE WHEN parameter ->> 'cCurrent' IS NULL THEN "cCurrent" ELSE left(NULLIF(parameter ->> 'cCurrent', ''), 500) END,
    "cMessage"  = CASE WHEN parameter ->> 'cMessage' IS NULL THEN "cMessage" ELSE left(NULLIF(parameter ->> 'cMessage', ''), 1000) END,
    "jSummary"  = CASE WHEN vSummary IS NULL THEN "jSummary" ELSE "jSummary" || vSummary END,
    "dStartDt"  = CASE WHEN "dStartDt" IS NULL AND COALESCE(vStatus, "cStatus") <> 'waiting' THEN now() ELSE "dStartDt" END,
    "dEndDt"    = CASE WHEN vStatus IN ('done','partial','failed','cancelled') THEN now() ELSE "dEndDt" END,
    "dUpdateDt" = now()
  WHERE "nProcessid" = vId
  RETURNING * INTO vRow;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vRow."bCancel" AS "bCancel", vRow."cStatus" AS "cStatus";
  RETURN ref;
END
$function$;

-- et_process_item: one failed or skipped file of a run (the run's counts are kept by et_process_update).
CREATE OR REPLACE FUNCTION public.et_process_item(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vId uuid; vFile uuid; vResult text;
BEGIN
  BEGIN
    vId   := NULLIF(parameter ->> 'nProcessid', '')::uuid;
    vFile := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vResult := parameter ->> 'cResult';
  IF vId IS NULL OR vResult IS NULL OR vResult NOT IN ('failed','skipped') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM "ProcessRun" WHERE "nProcessid" = vId) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  INSERT INTO "ProcessRunItem" ("nProcessid", "nBundledetailid", "cName", "cResult", "cReason")
  VALUES (vId, vFile, left(NULLIF(parameter ->> 'cName', ''), 500), vResult, left(NULLIF(parameter ->> 'cReason', ''), 1000));
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Read by coreapi. cView is set by coreapi, never taken from the browser: 'all' = super admin (nCaseid optional),
-- 'case' = Case Admin of nCaseid (every run of the case), 'own' = runs nMasterid started in nCaseid.

-- et_process_visible: the runs one person may see (shared by list, get, summary and cancel).
CREATE OR REPLACE FUNCTION public.et_process_visible(cview text, ncaseid uuid, nmasterid uuid)
 RETURNS SETOF "ProcessRun"
 LANGUAGE sql
 STABLE
AS $function$
  SELECT r.* FROM "ProcessRun" r
   WHERE CASE $1
           WHEN 'all'  THEN ($2 IS NULL OR r."nCaseid" = $2)
           WHEN 'case' THEN $2 IS NOT NULL AND r."nCaseid" = $2
           WHEN 'own'  THEN $2 IS NOT NULL AND $3 IS NOT NULL AND r."nCaseid" = $2 AND r."nUserid" = $3
           ELSE false
         END
$function$;

-- et_process_status_now: the status as shown; 'stalled' for a waiting/running run with no update for 10 minutes.
CREATE OR REPLACE FUNCTION public.et_process_status_now(cstatus text, dupdatedt timestamptz)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  SELECT CASE WHEN $1 IN ('waiting','running') AND $2 < now() - interval '10 minutes' THEN 'stalled' ELSE $1 END
$function$;

-- et_process_list: runs, newest first with waiting/running ones on top; filters cKind, cStatus ('open', 'finished'
-- or one status, 'stalled' included); nPage from 1, nPageSize 1..100 (default 25).
CREATE OR REPLACE FUNCTION public.et_process_list(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vView text; vCase uuid; vMaster uuid; vKind text; vStatus text; vPage int; vSize int;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vPage   := greatest(COALESCE(NULLIF(parameter ->> 'nPage', '')::int, 1), 1);
    vSize   := least(greatest(COALESCE(NULLIF(parameter ->> 'nPageSize', '')::int, 25), 1), 100);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView   := parameter ->> 'cView';
  vKind   := NULLIF(parameter ->> 'cKind', '');
  vStatus := NULLIF(parameter ->> 'cStatus', '');
  IF vView IS NULL OR vView NOT IN ('all','case','own') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    WITH v AS (
      SELECT r.*, et_process_status_now(r."cStatus", r."dUpdateDt") AS "cShown"
        FROM et_process_visible(vView, vCase, vMaster) r
       WHERE (vKind IS NULL OR r."cKind" = vKind)
    ), f AS (
      SELECT * FROM v
       WHERE vStatus IS NULL
          OR (vStatus = 'open' AND v."cShown" IN ('waiting','running','stalled'))
          OR (vStatus = 'finished' AND v."cShown" IN ('done','partial','failed','cancelled'))
          OR v."cShown" = vStatus
    )
    SELECT 1 AS msg, f."nProcessid", f."cKind", f."nCaseid",
           NULLIF(trim(concat_ws(' ', c."cCaseno", c."cCasename")), '') AS "cCase",
           f."nSectionid", s."cFolder" AS "cSection", f."nBundleid", f."nBundledetailid", f."cScope",
           f."nUserid", CASE WHEN f."nUserid" IS NULL THEN NULL
                             ELSE NULLIF(trim(concat_ws(' ', u."cFname", u."cLname")), '') END AS "cUser",
           f."cTrigger", f."cShown" AS "cStatus", f."nTotal", f."nDone", f."nFailed", f."nSkipped",
           f."cCurrent", f."cMessage", f."jSummary", f."bCancel", f."bCancellable", f."dCreateDt", f."dStartDt", f."dUpdateDt", f."dEndDt",
           count(*) OVER ()::int AS "nResultTotal"
      FROM f
      LEFT JOIN "CaseMaster" c ON c."nCaseid" = f."nCaseid"
      LEFT JOIN "SectionMaster" s ON s."nSectionid" = f."nSectionid"
      LEFT JOIN "UserMaster" u ON u."nUserid" = f."nUserid"
     ORDER BY (f."cShown" IN ('waiting','running','stalled')) DESC, f."dCreateDt" DESC, f."nProcessid"
     LIMIT vSize OFFSET (vPage - 1) * vSize;
  RETURN ref;
END
$function$;

-- et_process_get: one run (same columns as the list) and its failed/skipped files (jItems, first 500; nItems all).
CREATE OR REPLACE FUNCTION public.et_process_get(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vView text; vCase uuid; vMaster uuid; vId uuid;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId     := NULLIF(parameter ->> 'nProcessid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  IF vId IS NULL OR vView IS NULL OR vView NOT IN ('all','case','own') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM et_process_visible(vView, vCase, vMaster) r WHERE r."nProcessid" = vId) THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, r."nProcessid", r."cKind", r."nCaseid",
           NULLIF(trim(concat_ws(' ', c."cCaseno", c."cCasename")), '') AS "cCase",
           r."nSectionid", s."cFolder" AS "cSection", r."nBundleid", r."nBundledetailid", r."cScope",
           r."nUserid", CASE WHEN r."nUserid" IS NULL THEN NULL
                             ELSE NULLIF(trim(concat_ws(' ', u."cFname", u."cLname")), '') END AS "cUser",
           r."cTrigger", et_process_status_now(r."cStatus", r."dUpdateDt") AS "cStatus",
           r."nTotal", r."nDone", r."nFailed", r."nSkipped", r."cCurrent", r."cMessage", r."jSummary", r."bCancel", r."bCancellable",
           r."dCreateDt", r."dStartDt", r."dUpdateDt", r."dEndDt",
           (SELECT count(*)::int FROM "ProcessRunItem" i WHERE i."nProcessid" = r."nProcessid") AS "nItems",
           COALESCE((SELECT json_agg(json_build_object('nBundledetailid', x."nBundledetailid", 'cName', x."cName",
                                                       'cResult', x."cResult", 'cReason', x."cReason", 'dCreateDt', x."dCreateDt")
                                     ORDER BY x."dCreateDt", x."nItemid")
                       FROM (SELECT * FROM "ProcessRunItem" i WHERE i."nProcessid" = r."nProcessid"
                              ORDER BY i."dCreateDt", i."nItemid" LIMIT 500) x), '[]'::json) AS "jItems"
      FROM "ProcessRun" r
      LEFT JOIN "CaseMaster" c ON c."nCaseid" = r."nCaseid"
      LEFT JOIN "SectionMaster" s ON s."nSectionid" = r."nSectionid"
      LEFT JOIN "UserMaster" u ON u."nUserid" = r."nUserid"
     WHERE r."nProcessid" = vId;
  RETURN ref;
END
$function$;

-- et_process_summary: per kind, for the dashboard card: running, waiting, stalled, the oldest waiting run's start,
-- runs that failed (or partly) in the last 24 hours, and the last finished run's status and end.
CREATE OR REPLACE FUNCTION public.et_process_summary(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vView text; vCase uuid; vMaster uuid;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  IF vView IS NULL OR vView NOT IN ('all','case','own') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    WITH v AS (
      SELECT r.*, et_process_status_now(r."cStatus", r."dUpdateDt") AS "cShown"
        FROM et_process_visible(vView, vCase, vMaster) r
    )
    SELECT 1 AS msg, k."cKind",
           count(*) FILTER (WHERE v."cShown" = 'running')::int AS "nRunning",
           count(*) FILTER (WHERE v."cShown" = 'waiting')::int AS "nWaiting",
           count(*) FILTER (WHERE v."cShown" = 'stalled')::int AS "nStalled",
           min(v."dCreateDt") FILTER (WHERE v."cShown" = 'waiting') AS "dOldestWaiting",
           count(*) FILTER (WHERE v."cShown" IN ('failed','partial') AND v."dEndDt" > now() - interval '24 hours')::int AS "nFailed24h",
           (array_agg(v."cShown" ORDER BY v."dEndDt" DESC) FILTER (WHERE v."dEndDt" IS NOT NULL))[1] AS "cLastStatus",
           max(v."dEndDt") AS "dLastEnd"
      FROM (VALUES ('upload'),('conversion'),('ocr'),('pagination'),('hyperlink'),('batchfile'),('index'),('export'),('download')) k("cKind")
      LEFT JOIN v ON v."cKind" = k."cKind"
     GROUP BY k."cKind"
     ORDER BY array_position(ARRAY['upload','conversion','ocr','pagination','hyperlink','batchfile','index','export','download'], k."cKind");
  RETURN ref;
END
$function$;

-- et_process_cancel: asks a waiting/running run to stop (the service reads bCancel and stops after the file it is on).
CREATE OR REPLACE FUNCTION public.et_process_cancel(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vView text; vCase uuid; vMaster uuid; vId uuid; vStatus text; vCancellable boolean;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId     := NULLIF(parameter ->> 'nProcessid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  IF vId IS NULL OR vView IS NULL OR vView NOT IN ('all','case','own') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  SELECT r."cStatus", r."bCancellable" INTO vStatus, vCancellable FROM et_process_visible(vView, vCase, vMaster) r WHERE r."nProcessid" = vId;
  IF vStatus IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  IF vStatus NOT IN ('waiting','running') THEN
    OPEN ref FOR SELECT -1 AS msg, 'This process has already finished.' AS value;
    RETURN ref;
  END IF;
  IF NOT vCancellable THEN
    OPEN ref FOR SELECT -1 AS msg, 'This process cannot be cancelled here.' AS value;
    RETURN ref;
  END IF;
  UPDATE "ProcessRun" SET "bCancel" = true, "nCancelUserid" = vMaster, "cMessage" = 'Cancel requested.', "dUpdateDt" = now()
   WHERE "nProcessid" = vId AND "cStatus" IN ('waiting','running');
  OPEN ref FOR SELECT 1 AS msg, 'Cancel requested. The process stops after the file it is working on.' AS value;
  RETURN ref;
END
$function$;

COMMIT;
