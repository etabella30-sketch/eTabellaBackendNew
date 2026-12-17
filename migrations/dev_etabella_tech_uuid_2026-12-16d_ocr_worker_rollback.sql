-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16d_ocr_worker.sql. NOT APPLIED anywhere.
--
-- Puts back the 2026-12-15 bodies of et_process_list, et_process_summary and et_process_cancel (copied unchanged from
-- dev_etabella_tech_uuid_2026-12-15_process_runs.sql), removes the et_ocr3_* procedures, and narrows
-- "ProcessRun"."cStatus" back to the 2026-12-15 list.
-- It refuses to run while any run is 'paused' (resume or cancel those first): no row is changed to make it fit.
-- KEPT on purpose (removing them would lose data and needs its own approval): the tables "OcrJob", "OcrPage",
-- "OcrEvent", "OcrWorker", "OcrControl" and the column "BDAttributes"."cOcrVer". Re-applying the migration later
-- finds them and keeps their rows.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM public."ProcessRun" WHERE "cStatus" = 'paused') THEN
    RAISE EXCEPTION 'Some runs are paused. Resume or cancel them first; this rollback changes no row.';
  END IF;
END
$guard$;

BEGIN;

ALTER TABLE public."ProcessRun" DROP CONSTRAINT IF EXISTS "ProcessRun_cStatus_check";
ALTER TABLE public."ProcessRun" ADD CONSTRAINT "ProcessRun_cStatus_check"
  CHECK ("cStatus" IN ('waiting','running','done','partial','failed','cancelled'));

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

DROP FUNCTION IF EXISTS public.et_ocr3_enqueue(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_claim(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_progress(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_heartbeat(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_finish(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_control(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_versions(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_repaginate_next(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_repaginate_done(json, refcursor);
DROP FUNCTION IF EXISTS public.et_ocr3_close_run(uuid);
DROP FUNCTION IF EXISTS public.et_ocr3_fail_job(uuid, text);
DROP FUNCTION IF EXISTS public.et_ocr3_stop_reason(uuid);
DROP FUNCTION IF EXISTS public.et_ocr3_paginating(uuid);

COMMIT;
