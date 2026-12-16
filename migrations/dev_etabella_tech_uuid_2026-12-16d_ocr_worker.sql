-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 18:18:45 IST, on the owner's yes in chat ("Apply migrations 16d to
-- 16g on production"), in order 16d, 16e, 16f, 16g, after a read-only check (no OCR objects yet; et_process_* = the
-- 2026-12-15 bodies; catalogue 186 rows). File applied = this script as committed in e4045eec3 (LF, file md5 31072781...),
-- psql exit 0, one transaction. Also on the isolated test stack.
--
-- OCR worker, Phase 1 (plan qa-reports/ocr-cpu-2026-12-16/PHASE1.md; owner 2026-12-16 "Yes, start Phase 1",
-- "Yes, (a) + paused"). The new OCR worker (assets/pythons/ocr) takes its work from these tables, one document at a
-- time, and writes its progress here page by page; Admin > Processes and the OCR progress view read it.
--
-- CHANGED (shared Processes, decision D12): "ProcessRun"."cStatus" may also be 'paused'. et_process_list counts a
--   paused run as open, et_process_summary adds nPaused, et_process_cancel also cancels a paused run.
--   et_process_status_now is unchanged: it only calls waiting/running runs 'stalled', so a paused run never is.
--   Guard: refuses to run if those three procedures are not the 2026-12-15 versions (or this file's).
-- NEW column (decision D1/D11): "BDAttributes"."cOcrVer" = storage version id of the searchable copy. The original
--   stays the oldest version ("cFVer"); the searchable copy becomes the shown one ("cLVer"). Pagination stamps
--   "cOcrVer" when set and never deletes it (apps/pagination).
-- NEW tables: "OcrJob" (one per document per run: the queue), "OcrPage" (one per page read or skipped),
--   "OcrEvent" (the live log), "OcrWorker" (each worker's heartbeat), "OcrControl" (one row: "Pause all OCR").
-- NEW procedures (parameter json, ref refcursor; called by the worker and, in Phase 2, by coreapi):
--   et_ocr3_enqueue, et_ocr3_claim, et_ocr3_progress, et_ocr3_heartbeat, et_ocr3_finish, et_ocr3_control,
--   et_ocr3_versions, et_ocr3_repaginate_next, et_ocr3_repaginate_done
--   helpers: et_ocr3_stop_reason, et_ocr3_fail_job, et_ocr3_close_run, et_ocr3_paginating.
-- et_ocr3_repaginate_next WRITES (like et_pagination_section_filedata) one "Paginationtask", one "PTaskDetail" and
--   one "UserLog" row per file it hands back to pagination. "Paginated" = "BundleDetail"."cRefpage" set;
--   "BDAttributes"."cIsPaginate" only means a pagination run is working on the file.
-- Nothing in this script deletes a row, and no procedure deletes one. Existing rows are not changed.
-- Re-runnable (IF NOT EXISTS / CREATE OR REPLACE). Refuses any database but etabella_tech_uuid and the test ones.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-16d_ocr_worker_rollback.sql. TEST: ..._test.sql (via ocr3-sqltest.sh).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DO $drift$
DECLARE vBad text;
BEGIN
  -- 808ff5fa / 3d848c4a / 8517cf81 = the 2026-12-15 bodies of et_process_list / _summary / _cancel
  SELECT string_agg(p.proname, ', ') INTO vBad
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace
     AND p.proname IN ('et_process_list', 'et_process_summary', 'et_process_cancel')
     AND p.prosrc NOT LIKE '%ocr3: paused%'
     AND left(md5(p.prosrc), 8) NOT IN ('808ff5fa', '3d848c4a', '8517cf81');
  IF vBad IS NOT NULL THEN
    RAISE EXCEPTION 'These procedures changed since 2026-12-15 and would be overwritten: %. Stop and compare first.', vBad;
  END IF;
  IF (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace
        AND proname IN ('et_process_list', 'et_process_summary', 'et_process_cancel')) <> 3 THEN
    RAISE EXCEPTION 'The Processes migration of 2026-12-15 must be applied first.';
  END IF;
END
$drift$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- D12: 'paused'. Widening the allowed list changes no row.
ALTER TABLE public."ProcessRun" DROP CONSTRAINT IF EXISTS "ProcessRun_cStatus_check";
ALTER TABLE public."ProcessRun" ADD CONSTRAINT "ProcessRun_cStatus_check"
  CHECK ("cStatus" IN ('waiting','running','paused','done','partial','failed','cancelled'));

-- D1/D11: the searchable copy's version. Nullable, no default: no row is rewritten.
ALTER TABLE public."BDAttributes" ADD COLUMN IF NOT EXISTS "cOcrVer" varchar(200);

CREATE TABLE IF NOT EXISTS public."OcrControl" (
  "nId"          smallint PRIMARY KEY DEFAULT 1 CHECK ("nId" = 1),
  "bPauseAll"    boolean NOT NULL DEFAULT false,
  "nPauseUserid" uuid,
  "dUpdateDt"    timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public."OcrControl" ("nId") VALUES (1) ON CONFLICT ("nId") DO NOTHING;

CREATE TABLE IF NOT EXISTS public."OcrJob" (
  "nJobid"          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  "nProcessid"      uuid NOT NULL REFERENCES public."ProcessRun" ("nProcessid"),
  "nBundledetailid" uuid NOT NULL,
  "nOrder"          integer NOT NULL,
  "cPages"          varchar(200),                      -- page range as typed ('3-7, 12'); NULL = every page
  "cEngine"         varchar(12) NOT NULL DEFAULT 'ppocr' CHECK ("cEngine" IN ('ppocr','tesseract')),
  "cLanguages"      varchar(60) NOT NULL DEFAULT 'eng',
  "cStatus"         varchar(10) NOT NULL DEFAULT 'queued'
                    CHECK ("cStatus" IN ('queued','running','done','partial','skipped','failed','cancelled')),
  "nPageCount"      integer,
  "nToOcr"          integer,
  "nPagesDone"      integer NOT NULL DEFAULT 0,
  "nPagesFailed"    integer NOT NULL DEFAULT 0,
  "nCurrentPage"    integer,
  "cStep"           varchar(40),
  "nConf"           numeric(5,1),
  "cError"          text,
  "cSrcVer"         varchar(200),                      -- version read (the original)
  "cSeenVer"        varchar(200),                      -- shown version when the job started (changed-file check)
  "cNewVer"         varchar(200),                      -- version written (the searchable copy)
  "cRepaginate"     varchar(8) CHECK ("cRepaginate" IN ('pending','queued','done','failed')),
  "cWorker"         varchar(100),
  "dHeartbeat"      timestamptz,
  "nAttempts"       integer NOT NULL DEFAULT 0,
  "nLost"           integer NOT NULL DEFAULT 0,        -- times a worker stopped answering on this job
  "dCreateDt"       timestamptz NOT NULL DEFAULT now(),
  "dStartDt"        timestamptz,
  "dEndDt"          timestamptz,
  UNIQUE ("nProcessid", "nBundledetailid")
);
CREATE INDEX IF NOT EXISTS "OcrJob_open" ON public."OcrJob" ("nProcessid", "nOrder") WHERE "cStatus" IN ('queued','running');
CREATE INDEX IF NOT EXISTS "OcrJob_file" ON public."OcrJob" ("nBundledetailid");
CREATE INDEX IF NOT EXISTS "OcrJob_repaginate" ON public."OcrJob" ("dEndDt") WHERE "cRepaginate" = 'pending';

CREATE TABLE IF NOT EXISTS public."OcrPage" (
  "nJobid"    uuid NOT NULL REFERENCES public."OcrJob" ("nJobid"),
  "nPage"     integer NOT NULL CHECK ("nPage" >= 1),     -- 1-based, as people count pages
  "cKind"     varchar(8),
  "cStatus"   varchar(8) NOT NULL CHECK ("cStatus" IN ('done','skipped','failed')),
  "nConf"     numeric(5,1),
  "nWords"    integer,
  "nSeconds"  numeric(8,2),
  "cEngine"   varchar(40),
  "cError"    text,
  "dUpdateDt" timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY ("nJobid", "nPage")
);

CREATE TABLE IF NOT EXISTS public."OcrEvent" (
  "nEventid"   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  "nProcessid" uuid NOT NULL,
  "nJobid"     uuid,
  "nPage"      integer,
  "cLevel"     varchar(5) NOT NULL DEFAULT 'info' CHECK ("cLevel" IN ('info','warn','error')),
  "cText"      varchar(500) NOT NULL,
  "dCreateDt"  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS "OcrEvent_run" ON public."OcrEvent" ("nProcessid", "nEventid" DESC);

CREATE TABLE IF NOT EXISTS public."OcrWorker" (
  "cWorker"    varchar(100) PRIMARY KEY,
  "cHost"      varchar(200),
  "nSlots"     integer,
  "cVersion"   varchar(40),
  "dStartDt"   timestamptz NOT NULL DEFAULT now(),
  "dHeartbeat" timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------------------------------------------------
-- Shared Processes procedures: the 2026-12-15 bodies with 'paused' added (marked "ocr3: paused").

CREATE OR REPLACE FUNCTION public.et_process_list(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vView text; vCase uuid; vMaster uuid; vKind text; vStatus text; vPage int; vSize int;
BEGIN
  -- ocr3: paused (2026-12-16) - a paused run is open and listed with the running ones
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
          OR (vStatus = 'open' AND v."cShown" IN ('waiting','running','paused','stalled'))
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
     ORDER BY (f."cShown" IN ('waiting','running','paused','stalled')) DESC, f."dCreateDt" DESC, f."nProcessid"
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
  -- ocr3: paused (2026-12-16) - nPaused added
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
           count(*) FILTER (WHERE v."cShown" = 'paused')::int AS "nPaused",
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
  -- ocr3: paused (2026-12-16) - a paused run can be cancelled too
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
  IF vStatus NOT IN ('waiting','running','paused') THEN
    OPEN ref FOR SELECT -1 AS msg, 'This process has already finished.' AS value;
    RETURN ref;
  END IF;
  IF NOT vCancellable THEN
    OPEN ref FOR SELECT -1 AS msg, 'This process cannot be cancelled here.' AS value;
    RETURN ref;
  END IF;
  UPDATE "ProcessRun" SET "bCancel" = true, "nCancelUserid" = vMaster, "cMessage" = 'Cancel requested.', "dUpdateDt" = now()
   WHERE "nProcessid" = vId AND "cStatus" IN ('waiting','running','paused');
  OPEN ref FOR SELECT 1 AS msg, 'Cancel requested. The process stops after the file it is working on.' AS value;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Helpers (not called from outside).

-- Why a job should stop now: 'paused all' | 'cancelled' | 'paused' | NULL (go on).
CREATE OR REPLACE FUNCTION public.et_ocr3_stop_reason(njobid uuid)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  SELECT CASE WHEN COALESCE((SELECT c."bPauseAll" FROM "OcrControl" c WHERE c."nId" = 1), false) THEN 'paused all'
              WHEN r."bCancel" OR r."cStatus" = 'cancelled' THEN 'cancelled'
              WHEN r."cStatus" = 'paused' THEN 'paused'
         END
    FROM "OcrJob" j JOIN "ProcessRun" r ON r."nProcessid" = j."nProcessid"
   WHERE j."nJobid" = $1
$function$;

-- Pagination is working on this file right now: "cIsPaginate" (set when a pagination run starts, cleared per file
-- when it ends) AND its pagination task is still in progress ('P', touched in the last 6 hours). The flag alone is not
-- enough: failed runs leave it set (3054 such files on the test copy of production).
CREATE OR REPLACE FUNCTION public.et_ocr3_paginating(nbundledetailid uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM "BDAttributes" a JOIN "Paginationtask" p ON p."nPtaskid" = a."nPtaskid"
     WHERE a."nBundledetailid" = $1 AND a."cIsPaginate" AND p."cStatus" = 'P'
       AND COALESCE(p."dUpdateDt", p."dCreateDt") > now() - interval '6 hours')
$function$;

-- A job failed: job row, OCR log 'F', and the run's list of failed files.
CREATE OR REPLACE FUNCTION public.et_ocr3_fail_job(njobid uuid, creason text)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE j "OcrJob"%ROWTYPE;
BEGIN
  UPDATE "OcrJob" SET "cStatus" = 'failed', "cError" = left(COALESCE(creason, 'OCR failed.'), 1000), "dEndDt" = now(),
         "cWorker" = NULL, "cStep" = NULL
   WHERE "nJobid" = njobid RETURNING * INTO j;
  IF NOT FOUND THEN RETURN; END IF;
  INSERT INTO "OCRLog" ("nBundledetailid", "cStatus", "nUserid", "nCaseid", "dStartDt", "dEndDt")
  SELECT j."nBundledetailid", 'F', r."nUserid", r."nCaseid", j."dStartDt", now()
    FROM "ProcessRun" r WHERE r."nProcessid" = j."nProcessid";
  INSERT INTO "ProcessRunItem" ("nProcessid", "nBundledetailid", "cName", "cResult", "cReason")
  SELECT j."nProcessid", j."nBundledetailid", (SELECT b."cFilename" FROM "BundleDetail" b WHERE b."nBundledetailid" = j."nBundledetailid"),
         'failed', left(COALESCE(creason, 'OCR failed.'), 1000);
END
$function$;

-- Recount a run from its jobs; close it when no job is queued or running.
CREATE OR REPLACE FUNCTION public.et_ocr3_close_run(nprocessid uuid)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE vRun "ProcessRun"%ROWTYPE; c record; vStatus text;
BEGIN
  SELECT * INTO vRun FROM "ProcessRun" WHERE "nProcessid" = nprocessid FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  SELECT count(*) FILTER (WHERE "cStatus" IN ('done','partial'))  AS nd,
         count(*) FILTER (WHERE "cStatus" = 'partial')            AS np,
         count(*) FILTER (WHERE "cStatus" = 'failed')             AS nf,
         count(*) FILTER (WHERE "cStatus" = 'skipped')            AS ns,
         count(*) FILTER (WHERE "cStatus" IN ('queued','running')) AS nopen,
         count(*)                                                  AS nt,
         COALESCE(sum("nPagesDone"), 0)                            AS pr,
         COALESCE(sum("nPagesFailed"), 0)                          AS pf,
         count(*) FILTER (WHERE "cRepaginate" IS NOT NULL)         AS nrp
    INTO c FROM "OcrJob" WHERE "nProcessid" = nprocessid;
  UPDATE "ProcessRun" SET
    "nDone" = c.nd, "nFailed" = c.nf, "nSkipped" = c.ns, "nTotal" = greatest("nTotal", c.nt),
    "jSummary" = "jSummary" || jsonb_build_object('nPartial', c.np, 'nAlreadySearchable', c.ns, 'nPagesRead', c.pr,
                                                  'nPagesFailed', c.pf, 'nRepaginate', c.nrp),
    "dUpdateDt" = now()
  WHERE "nProcessid" = nprocessid;
  IF c.nopen = 0 AND vRun."cStatus" IN ('waiting','running','paused') THEN
    vStatus := CASE WHEN vRun."bCancel" THEN 'cancelled'
                    WHEN c.nf > 0 AND c.nd = 0 THEN 'failed'
                    WHEN c.nf > 0 OR c.np > 0 THEN 'partial'
                    ELSE 'done' END;
    UPDATE "ProcessRun" SET "cStatus" = vStatus, "dEndDt" = now(), "cCurrent" = NULL,
           "cMessage" = CASE WHEN vStatus = 'cancelled' THEN 'Cancelled.' ELSE "cMessage" END
     WHERE "nProcessid" = nprocessid;
  END IF;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_enqueue: files for an OCR run (kind 'ocr', not finished). jFiles = [{nBundledetailid, cPages?}] (JSON or
-- JSON text). Files outside the run's case, unknown files and repeats are refused (counted, not added). One page
-- range that is not like '3-7, 12' refuses the whole request.
CREATE OR REPLACE FUNCTION public.et_ocr3_enqueue(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vId uuid; vFiles jsonb; vEngine text; vLang text; vRun "ProcessRun"%ROWTYPE; vOrder int; vQueued int := 0;
  vRefused int := 0; e jsonb; vFile uuid;
BEGIN
  BEGIN
    vId    := NULLIF(parameter ->> 'nProcessid', '')::uuid;
    vFiles := CASE json_typeof(parameter -> 'jFiles') WHEN 'array' THEN (parameter -> 'jFiles')::jsonb
                                                      WHEN 'string' THEN (parameter ->> 'jFiles')::jsonb END;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vEngine := COALESCE(NULLIF(parameter ->> 'cEngine', ''), 'ppocr');
  vLang   := COALESCE(NULLIF(parameter ->> 'cLanguages', ''), 'eng');
  IF vId IS NULL OR vFiles IS NULL OR jsonb_typeof(vFiles) <> 'array' OR vEngine NOT IN ('ppocr','tesseract')
     OR vLang !~ '^[a-z_]{3,8}(\+[a-z_]{3,8}){0,4}$' THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(vFiles) x
              WHERE NULLIF(trim(x ->> 'cPages'), '') IS NOT NULL
                AND (length(x ->> 'cPages') > 200
                     OR (x ->> 'cPages') !~ '^\s*\d+(\s*[-–]\s*\d+)?(\s*,\s*\d+(\s*[-–]\s*\d+)?)*\s*$')) THEN
    OPEN ref FOR SELECT -1 AS msg, 'A page range is not valid. Use pages like 3-7, 12.' AS value;
    RETURN ref;
  END IF;
  SELECT * INTO vRun FROM "ProcessRun" WHERE "nProcessid" = vId FOR UPDATE;
  IF NOT FOUND OR vRun."cKind" <> 'ocr' THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  IF vRun."cStatus" NOT IN ('waiting','running','paused') OR vRun."bCancel" THEN
    OPEN ref FOR SELECT -1 AS msg, 'This process has already finished.' AS value;
    RETURN ref;
  END IF;
  SELECT COALESCE(max("nOrder"), 0) INTO vOrder FROM "OcrJob" WHERE "nProcessid" = vId;
  FOR e IN SELECT x.value FROM jsonb_array_elements(vFiles) WITH ORDINALITY x(value, n) ORDER BY x.n LOOP
    BEGIN
      vFile := NULLIF(e ->> 'nBundledetailid', '')::uuid;
    EXCEPTION WHEN others THEN
      vFile := NULL;
    END;
    IF vFile IS NULL OR NOT EXISTS (
         SELECT 1 FROM "BundleDetail" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid"
          WHERE b."nBundledetailid" = vFile AND s."nCaseid" = vRun."nCaseid") THEN
      vRefused := vRefused + 1;
      CONTINUE;
    END IF;
    INSERT INTO "OcrJob" ("nProcessid", "nBundledetailid", "nOrder", "cPages", "cEngine", "cLanguages")
    VALUES (vId, vFile, vOrder + 1, NULLIF(trim(e ->> 'cPages'), ''), vEngine, vLang)
    ON CONFLICT ("nProcessid", "nBundledetailid") DO NOTHING;
    IF FOUND THEN
      vOrder := vOrder + 1;
      vQueued := vQueued + 1;
    ELSE
      vRefused := vRefused + 1;
    END IF;
  END LOOP;
  UPDATE "ProcessRun" SET "nTotal" = (SELECT count(*) FROM "OcrJob" WHERE "nProcessid" = vId), "dUpdateDt" = now()
   WHERE "nProcessid" = vId;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vQueued AS "nQueued", vRefused AS "nRefused";
  RETURN ref;
END
$function$;

-- et_ocr3_claim: the next document for worker cWorker (oldest run first, then file order). First tidies up:
-- queued files of cancelled runs are cancelled; a job whose worker sent no heartbeat for 5 minutes goes back to the
-- queue (the third time it fails instead). Answers msg 0 when there is nothing to do or all OCR is paused.
CREATE OR REPLACE FUNCTION public.et_ocr3_claim(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vWorker text; vJob "OcrJob"%ROWTYPE; s record;
BEGIN
  vWorker := left(NULLIF(trim(parameter ->> 'cWorker'), ''), 100);
  IF vWorker IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  FOR s IN SELECT r."nProcessid" FROM "ProcessRun" r
            WHERE r."cKind" = 'ocr' AND r."bCancel" AND r."cStatus" IN ('waiting','running','paused')
            FOR UPDATE SKIP LOCKED LOOP
    UPDATE "OcrJob" SET "cStatus" = 'cancelled', "dEndDt" = now() WHERE "nProcessid" = s."nProcessid" AND "cStatus" = 'queued';
    PERFORM et_ocr3_close_run(s."nProcessid");
  END LOOP;
  FOR s IN SELECT j."nJobid", j."nProcessid", j."nLost" FROM "OcrJob" j
            WHERE j."cStatus" = 'running' AND (j."dHeartbeat" IS NULL OR j."dHeartbeat" < now() - interval '5 minutes')
            FOR UPDATE SKIP LOCKED LOOP
    IF s."nLost" >= 2 THEN
      PERFORM et_ocr3_fail_job(s."nJobid", 'The OCR worker stopped answering 3 times on this file.');
      PERFORM et_ocr3_close_run(s."nProcessid");
    ELSE
      UPDATE "OcrJob" SET "cStatus" = 'queued', "cWorker" = NULL, "cStep" = NULL, "nLost" = "nLost" + 1
       WHERE "nJobid" = s."nJobid";
    END IF;
  END LOOP;
  IF COALESCE((SELECT "bPauseAll" FROM "OcrControl" WHERE "nId" = 1), false) THEN
    OPEN ref FOR SELECT 0 AS msg, 'paused all' AS value;
    RETURN ref;
  END IF;
  SELECT j.* INTO vJob FROM "OcrJob" j JOIN "ProcessRun" r ON r."nProcessid" = j."nProcessid"
   WHERE j."cStatus" = 'queued' AND r."cStatus" IN ('waiting','running') AND NOT r."bCancel"
     AND NOT et_ocr3_paginating(j."nBundledetailid")   -- waits until pagination of that file has finished
   ORDER BY r."dCreateDt", j."nOrder"
   LIMIT 1
   FOR UPDATE OF j SKIP LOCKED;
  IF NOT FOUND THEN
    OPEN ref FOR SELECT 0 AS msg, 'nothing to do' AS value;
    RETURN ref;
  END IF;
  UPDATE "OcrJob" j SET "cStatus" = 'running', "cWorker" = vWorker, "dHeartbeat" = now(),
         "dStartDt" = COALESCE(j."dStartDt", now()), "nAttempts" = j."nAttempts" + 1, "cError" = NULL,
         "cSrcVer" = (SELECT a."cFVer" FROM "BDAttributes" a WHERE a."nBundledetailid" = j."nBundledetailid" LIMIT 1),
         "cSeenVer" = (SELECT a."cLVer" FROM "BDAttributes" a WHERE a."nBundledetailid" = j."nBundledetailid" LIMIT 1)
   WHERE j."nJobid" = vJob."nJobid";
  UPDATE "ProcessRun" SET "cStatus" = 'running', "dStartDt" = COALESCE("dStartDt", now()), "dUpdateDt" = now(),
         "cCurrent" = (SELECT b."cFilename" FROM "BundleDetail" b WHERE b."nBundledetailid" = vJob."nBundledetailid")
   WHERE "nProcessid" = vJob."nProcessid";
  OPEN ref FOR
    SELECT 1 AS msg, 'OK' AS value, j."nJobid", j."nProcessid", j."nBundledetailid", r."nCaseid", r."nUserid",
           b."cFilename", b."cPath", a."cFVer", a."cLVer", a."cOcrVer", (COALESCE(b."cRefpage", '') <> '') AS "bNumbered",
           j."cPages", j."cEngine", j."cLanguages", j."nPagesDone", j."nAttempts"
      FROM "OcrJob" j
      JOIN "ProcessRun" r ON r."nProcessid" = j."nProcessid"
      LEFT JOIN "BundleDetail" b ON b."nBundledetailid" = j."nBundledetailid"
      LEFT JOIN LATERAL (SELECT * FROM "BDAttributes" x WHERE x."nBundledetailid" = j."nBundledetailid" LIMIT 1) a ON true
     WHERE j."nJobid" = vJob."nJobid";
  RETURN ref;
END
$function$;

-- et_ocr3_progress: the worker's progress on its job (only the fields given), page rows (upserted), log lines, and
-- the line shown in Processes. Answers bStop/cStop so the worker stops between pages when asked.
CREATE OR REPLACE FUNCTION public.et_ocr3_progress(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vId uuid; vWorker text; vJob "OcrJob"%ROWTYPE; vPages jsonb; vEvents jsonb; vStop text;
  vCount int; vToOcr int; vCur int; vDone int; vFailed int; vConf numeric;
BEGIN
  BEGIN
    vId     := NULLIF(parameter ->> 'nJobid', '')::uuid;
    vCount  := NULLIF(parameter ->> 'nPageCount', '')::int;
    vToOcr  := NULLIF(parameter ->> 'nToOcr', '')::int;
    vCur    := NULLIF(parameter ->> 'nCurrentPage', '')::int;
    vDone   := NULLIF(parameter ->> 'nPagesDone', '')::int;
    vFailed := NULLIF(parameter ->> 'nPagesFailed', '')::int;
    vConf   := NULLIF(parameter ->> 'nConf', '')::numeric;
    vPages  := CASE json_typeof(parameter -> 'jPages') WHEN 'array' THEN (parameter -> 'jPages')::jsonb
                                                       WHEN 'string' THEN (parameter ->> 'jPages')::jsonb END;
    vEvents := CASE json_typeof(parameter -> 'jEvents') WHEN 'array' THEN (parameter -> 'jEvents')::jsonb
                                                        WHEN 'string' THEN (parameter ->> 'jEvents')::jsonb END;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value, false AS "bStop", NULL::text AS "cStop";
    RETURN ref;
  END;
  vWorker := NULLIF(parameter ->> 'cWorker', '');
  SELECT * INTO vJob FROM "OcrJob" WHERE "nJobid" = vId FOR UPDATE;
  IF NOT FOUND OR vJob."cWorker" IS DISTINCT FROM vWorker OR vJob."cStatus" <> 'running' THEN
    OPEN ref FOR SELECT -1 AS msg, 'This job is no longer yours.' AS value, true AS "bStop", 'lost'::text AS "cStop";
    RETURN ref;
  END IF;
  UPDATE "OcrJob" SET
    "nPageCount"   = COALESCE(vCount, "nPageCount"),
    "nToOcr"       = COALESCE(vToOcr, "nToOcr"),
    "nCurrentPage" = COALESCE(vCur, "nCurrentPage"),
    "nPagesDone"   = COALESCE(vDone, "nPagesDone"),
    "nPagesFailed" = COALESCE(vFailed, "nPagesFailed"),
    "nConf"        = COALESCE(vConf, "nConf"),
    "cStep"        = CASE WHEN parameter ->> 'cStep' IS NULL THEN "cStep" ELSE left(NULLIF(parameter ->> 'cStep', ''), 40) END,
    "dHeartbeat"   = now()
  WHERE "nJobid" = vId;
  IF vPages IS NOT NULL AND jsonb_typeof(vPages) = 'array' THEN
    INSERT INTO "OcrPage" ("nJobid", "nPage", "cKind", "cStatus", "nConf", "nWords", "nSeconds", "cEngine", "cError", "dUpdateDt")
    SELECT DISTINCT ON ((p.value ->> 'nPage')::int)
           vId, (p.value ->> 'nPage')::int, left(p.value ->> 'cKind', 8), p.value ->> 'cStatus',
           CASE WHEN p.value ->> 'nConf' ~ '^\d{1,3}(\.\d+)?$' THEN round((p.value ->> 'nConf')::numeric, 1) END,
           CASE WHEN p.value ->> 'nWords' ~ '^\d{1,9}$' THEN (p.value ->> 'nWords')::int END,
           CASE WHEN p.value ->> 'nSeconds' ~ '^\d{1,6}(\.\d+)?$' THEN round((p.value ->> 'nSeconds')::numeric, 2) END,
           left(p.value ->> 'cEngine', 40), left(p.value ->> 'cError', 1000), now()
      FROM jsonb_array_elements(vPages) WITH ORDINALITY p(value, n)
     WHERE p.value ->> 'nPage' ~ '^\d{1,7}$' AND (p.value ->> 'nPage')::int >= 1
       AND p.value ->> 'cStatus' IN ('done','skipped','failed')
     ORDER BY (p.value ->> 'nPage')::int, p.n DESC
    ON CONFLICT ("nJobid", "nPage") DO UPDATE SET
      "cKind" = EXCLUDED."cKind", "cStatus" = EXCLUDED."cStatus", "nConf" = EXCLUDED."nConf", "nWords" = EXCLUDED."nWords",
      "nSeconds" = EXCLUDED."nSeconds", "cEngine" = EXCLUDED."cEngine", "cError" = EXCLUDED."cError", "dUpdateDt" = now();
  END IF;
  IF vEvents IS NOT NULL AND jsonb_typeof(vEvents) = 'array' THEN
    INSERT INTO "OcrEvent" ("nProcessid", "nJobid", "nPage", "cLevel", "cText")
    SELECT vJob."nProcessid", vId,
           CASE WHEN x.value ->> 'nPage' ~ '^\d{1,7}$' THEN (x.value ->> 'nPage')::int END,
           CASE WHEN x.value ->> 'cLevel' IN ('info','warn','error') THEN x.value ->> 'cLevel' ELSE 'info' END,
           left(x.value ->> 'cText', 500)
      FROM jsonb_array_elements(vEvents) WITH ORDINALITY x(value, n)
     WHERE NULLIF(x.value ->> 'cText', '') IS NOT NULL
     ORDER BY x.n
     LIMIT 200;
  END IF;
  UPDATE "ProcessRun" SET "dUpdateDt" = now(),
         "cCurrent" = CASE WHEN parameter ->> 'cCurrent' IS NULL THEN "cCurrent" ELSE left(NULLIF(parameter ->> 'cCurrent', ''), 500) END
   WHERE "nProcessid" = vJob."nProcessid" AND "cStatus" IN ('waiting','running','paused');
  vStop := et_ocr3_stop_reason(vId);
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vStop IS NOT NULL AS "bStop", vStop AS "cStop";
  RETURN ref;
END
$function$;

-- et_ocr3_heartbeat: the worker is alive (and, with nJobid, still on that job). Answers bStop/cStop and bPauseAll.
CREATE OR REPLACE FUNCTION public.et_ocr3_heartbeat(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vWorker text; vJobid uuid; vSlots int; vRun uuid; vStop text; vPauseAll boolean;
BEGIN
  BEGIN
    vJobid := NULLIF(parameter ->> 'nJobid', '')::uuid;
    vSlots := NULLIF(parameter ->> 'nSlots', '')::int;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vWorker := left(NULLIF(trim(parameter ->> 'cWorker'), ''), 100);
  IF vWorker IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  INSERT INTO "OcrWorker" ("cWorker", "cHost", "nSlots", "cVersion")
  VALUES (vWorker, left(NULLIF(parameter ->> 'cHost', ''), 200), vSlots, left(NULLIF(parameter ->> 'cVersion', ''), 40))
  ON CONFLICT ("cWorker") DO UPDATE SET
    "cHost" = COALESCE(EXCLUDED."cHost", "OcrWorker"."cHost"), "nSlots" = COALESCE(EXCLUDED."nSlots", "OcrWorker"."nSlots"),
    "cVersion" = COALESCE(EXCLUDED."cVersion", "OcrWorker"."cVersion"), "dHeartbeat" = now();
  vPauseAll := COALESCE((SELECT "bPauseAll" FROM "OcrControl" WHERE "nId" = 1), false);
  IF vJobid IS NOT NULL THEN
    UPDATE "OcrJob" SET "dHeartbeat" = now() WHERE "nJobid" = vJobid AND "cWorker" = vWorker AND "cStatus" = 'running'
    RETURNING "nProcessid" INTO vRun;
    IF vRun IS NULL THEN
      vStop := 'lost';
    ELSE
      UPDATE "ProcessRun" SET "dUpdateDt" = now() WHERE "nProcessid" = vRun AND "cStatus" IN ('waiting','running','paused');
      vStop := et_ocr3_stop_reason(vJobid);
    END IF;
  ELSIF vPauseAll THEN
    vStop := 'paused all';
  END IF;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, vStop IS NOT NULL AS "bStop", vStop AS "cStop", vPauseAll AS "bPauseAll";
  RETURN ref;
END
$function$;

-- et_ocr3_finish: the end of a job. cResult:
--   done / partial  the searchable copy is stored as version cNewVer: it becomes the shown version ("cLVer") and the
--                   OCR version ("cOcrVer"); the original ("cFVer") is untouched; search re-indexes ("nEStatus" NULL);
--                   OCR log 'C'; a paginated file is marked for pagination again (D11 a)
--   skipped         nothing to read (already searchable)        failed     OCR log 'F' and a failed-file row
--   requeue         stopped between pages (pause): back in the queue, its pages kept for the next worker
--   cancelled       stopped because the run was cancelled
CREATE OR REPLACE FUNCTION public.et_ocr3_finish(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  vId uuid; vWorker text; vResult text; vNew text; vJob "OcrJob"%ROWTYPE; vPag boolean; vRun "ProcessRun"%ROWTYPE;
  vDone int; vFailed int; vCount int; vToOcr int; vConf numeric;
BEGIN
  BEGIN
    vId     := NULLIF(parameter ->> 'nJobid', '')::uuid;
    vDone   := NULLIF(parameter ->> 'nPagesDone', '')::int;
    vFailed := NULLIF(parameter ->> 'nPagesFailed', '')::int;
    vCount  := NULLIF(parameter ->> 'nPageCount', '')::int;
    vToOcr  := NULLIF(parameter ->> 'nToOcr', '')::int;
    vConf   := NULLIF(parameter ->> 'nConf', '')::numeric;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vWorker := NULLIF(parameter ->> 'cWorker', '');
  vResult := parameter ->> 'cResult';
  vNew    := left(NULLIF(trim(parameter ->> 'cNewVer'), ''), 200);
  IF vId IS NULL OR vResult IS NULL OR vResult NOT IN ('done','partial','skipped','failed','requeue','cancelled') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF vResult IN ('done','partial') AND vNew IS NULL THEN
    OPEN ref FOR SELECT -1 AS msg, 'The new version is missing.' AS value;
    RETURN ref;
  END IF;
  SELECT * INTO vJob FROM "OcrJob" WHERE "nJobid" = vId FOR UPDATE;
  IF NOT FOUND OR vJob."cWorker" IS DISTINCT FROM vWorker OR vJob."cStatus" <> 'running' THEN
    OPEN ref FOR SELECT -1 AS msg, 'This job is no longer yours.' AS value;
    RETURN ref;
  END IF;
  SELECT * INTO vRun FROM "ProcessRun" WHERE "nProcessid" = vJob."nProcessid";
  UPDATE "OcrJob" SET "nPagesDone" = COALESCE(vDone, "nPagesDone"), "nPagesFailed" = COALESCE(vFailed, "nPagesFailed"),
         "nPageCount" = COALESCE(vCount, "nPageCount"), "nToOcr" = COALESCE(vToOcr, "nToOcr"), "nConf" = COALESCE(vConf, "nConf")
   WHERE "nJobid" = vId;
  IF vResult = 'requeue' THEN
    UPDATE "OcrJob" SET "cStatus" = 'queued', "cWorker" = NULL, "cStep" = NULL, "dHeartbeat" = NULL WHERE "nJobid" = vId;
  ELSIF vResult = 'cancelled' THEN
    UPDATE "OcrJob" SET "cStatus" = 'cancelled', "cWorker" = NULL, "cStep" = NULL, "dEndDt" = now() WHERE "nJobid" = vId;
  ELSIF vResult = 'failed' THEN
    PERFORM et_ocr3_fail_job(vId, NULLIF(parameter ->> 'cError', ''));
  ELSIF vResult = 'skipped' THEN
    UPDATE "OcrJob" SET "cStatus" = 'skipped', "cWorker" = NULL, "cStep" = NULL, "dEndDt" = now(),
           "cError" = left(NULLIF(parameter ->> 'cError', ''), 1000) WHERE "nJobid" = vId;
    INSERT INTO "ProcessRunItem" ("nProcessid", "nBundledetailid", "cName", "cResult", "cReason")
    SELECT vJob."nProcessid", vJob."nBundledetailid",
           (SELECT b."cFilename" FROM "BundleDetail" b WHERE b."nBundledetailid" = vJob."nBundledetailid"),
           'skipped', left(COALESCE(NULLIF(parameter ->> 'cError', ''), 'Nothing to read.'), 1000);
  ELSE
    -- numbered = paginated ("BundleDetail"."cRefpage" set, the rule of et_admin_pagination_overview)
    SELECT COALESCE(b."cRefpage", '') <> '' INTO vPag FROM "BundleDetail" b WHERE b."nBundledetailid" = vJob."nBundledetailid";
    IF NOT EXISTS (SELECT 1 FROM "BDAttributes" WHERE "nBundledetailid" = vJob."nBundledetailid") THEN
      INSERT INTO "BDAttributes" ("nBundledetailid", "cFVer", "cLVer", "cOcrVer") VALUES (vJob."nBundledetailid", vJob."cSrcVer", vNew, vNew);
    ELSE
      UPDATE "BDAttributes" SET "cOcrVer" = vNew, "cLVer" = vNew, "nEStatus" = NULL WHERE "nBundledetailid" = vJob."nBundledetailid";
    END IF;
    UPDATE "OcrJob" SET "cStatus" = vResult, "cNewVer" = vNew, "cWorker" = NULL, "cStep" = NULL, "dEndDt" = now(),
           "cError" = left(NULLIF(parameter ->> 'cError', ''), 1000),
           "cRepaginate" = CASE WHEN COALESCE(vPag, false) THEN 'pending' END
     WHERE "nJobid" = vId;
    INSERT INTO "OCRLog" ("nBundledetailid", "cStatus", "nUserid", "nCaseid", "dStartDt", "dEndDt")
    VALUES (vJob."nBundledetailid", 'C', vRun."nUserid", vRun."nCaseid", vJob."dStartDt", now());
  END IF;
  PERFORM et_ocr3_close_run(vJob."nProcessid");
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, COALESCE(vPag, false) AS "bRepaginate";
  RETURN ref;
END
$function$;

-- et_ocr3_control: pause / resume / cancel / retry_failed one OCR run (nProcessid), or pause_all / resume_all.
-- Who may do it is checked by the caller (coreapi, Phase 2); nMasterid is recorded.
CREATE OR REPLACE FUNCTION public.et_ocr3_control(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vId uuid; vMaster uuid; vAction text; vRun "ProcessRun"%ROWTYPE;
BEGIN
  BEGIN
    vId     := NULLIF(parameter ->> 'nProcessid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vAction := parameter ->> 'cAction';
  IF vAction IS NULL OR vAction NOT IN ('pause','resume','cancel','retry_failed','pause_all','resume_all') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF vAction IN ('pause_all','resume_all') THEN
    UPDATE "OcrControl" SET "bPauseAll" = (vAction = 'pause_all'), "nPauseUserid" = vMaster, "dUpdateDt" = now() WHERE "nId" = 1;
    OPEN ref FOR SELECT 1 AS msg, CASE WHEN vAction = 'pause_all' THEN 'All OCR is paused.' ELSE 'OCR goes on.' END AS value;
    RETURN ref;
  END IF;
  SELECT * INTO vRun FROM "ProcessRun" WHERE "nProcessid" = vId FOR UPDATE;
  IF NOT FOUND OR vRun."cKind" <> 'ocr' THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  IF vAction = 'pause' THEN
    IF vRun."cStatus" NOT IN ('waiting','running') OR vRun."bCancel" THEN
      OPEN ref FOR SELECT -1 AS msg, 'Only a waiting or running OCR run can be paused.' AS value;
      RETURN ref;
    END IF;
    UPDATE "ProcessRun" SET "cStatus" = 'paused', "cMessage" = 'Paused.', "dUpdateDt" = now() WHERE "nProcessid" = vId;
    OPEN ref FOR SELECT 1 AS msg, 'Paused. The page being read is finished first.' AS value;
  ELSIF vAction = 'resume' THEN
    IF vRun."cStatus" <> 'paused' OR vRun."bCancel" THEN
      OPEN ref FOR SELECT -1 AS msg, 'This OCR run is not paused.' AS value;
      RETURN ref;
    END IF;
    UPDATE "ProcessRun" SET "cStatus" = CASE WHEN "dStartDt" IS NULL THEN 'waiting' ELSE 'running' END,
           "cMessage" = NULL, "dUpdateDt" = now() WHERE "nProcessid" = vId;
    OPEN ref FOR SELECT 1 AS msg, 'Resumed.' AS value;
  ELSIF vAction = 'cancel' THEN
    IF vRun."cStatus" NOT IN ('waiting','running','paused') THEN
      OPEN ref FOR SELECT -1 AS msg, 'This process has already finished.' AS value;
      RETURN ref;
    END IF;
    UPDATE "ProcessRun" SET "bCancel" = true, "nCancelUserid" = vMaster, "cMessage" = 'Cancel requested.', "dUpdateDt" = now()
     WHERE "nProcessid" = vId;
    UPDATE "OcrJob" SET "cStatus" = 'cancelled', "dEndDt" = now() WHERE "nProcessid" = vId AND "cStatus" = 'queued';
    PERFORM et_ocr3_close_run(vId);
    OPEN ref FOR SELECT 1 AS msg, 'Cancelled. Finished files keep their searchable copy.' AS value;
  ELSE -- retry_failed
    IF vRun."bCancel" OR vRun."cStatus" = 'cancelled'
       OR NOT EXISTS (SELECT 1 FROM "OcrJob" WHERE "nProcessid" = vId AND "cStatus" = 'failed') THEN
      OPEN ref FOR SELECT -1 AS msg, 'There are no failed files to retry.' AS value;
      RETURN ref;
    END IF;
    UPDATE "OcrJob" SET "cStatus" = 'queued', "cError" = NULL, "nLost" = 0, "dEndDt" = NULL, "cWorker" = NULL
     WHERE "nProcessid" = vId AND "cStatus" = 'failed';
    UPDATE "ProcessRun" SET "cStatus" = CASE WHEN "cStatus" IN ('done','partial','failed') THEN 'waiting' ELSE "cStatus" END,
           "dEndDt" = NULL, "cMessage" = NULL, "dUpdateDt" = now() WHERE "nProcessid" = vId;
    PERFORM et_ocr3_close_run(vId);
    OPEN ref FOR SELECT 1 AS msg, 'The failed files are queued again.' AS value;
  END IF;
  RETURN ref;
END
$function$;

-- et_ocr3_versions: what pagination needs (D11 a): cFVer (original), cOcrVer (searchable copy: stamp it when set,
-- never delete it), bNumbered (the file has page numbers), bOcrBusy (OCR is writing this file now: delete no version).
CREATE OR REPLACE FUNCTION public.et_ocr3_versions(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vId uuid;
BEGIN
  BEGIN
    vId := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  OPEN ref FOR
    SELECT 1 AS msg, 'OK' AS value, a."cFVer", a."cOcrVer", a."cLVer",
           (COALESCE(b."cRefpage", '') <> '') AS "bNumbered",
           EXISTS (SELECT 1 FROM "OcrJob" j WHERE j."nBundledetailid" = vId AND j."cStatus" = 'running') AS "bOcrBusy"
      FROM "BundleDetail" b
      LEFT JOIN LATERAL (SELECT * FROM "BDAttributes" x WHERE x."nBundledetailid" = b."nBundledetailid" LIMIT 1) a ON true
     WHERE b."nBundledetailid" = vId;
  RETURN ref;
END
$function$;

-- et_ocr3_repaginate_next: the next file OCR'd after it was paginated (D11 a), as a pagination task with the file's
-- OWN saved values, so it gets exactly the same stamp again: "BundleDetail"."cRefpage" (its numbers), "cTab", and
-- "BDAttributes"."jPagination" (style and label, saved by et_pagination_update_progress; default style if none).
-- Writes what et_pagination_section_filedata writes for one file: a "Paginationtask" ('P'), its "PTaskDetail" row and
-- a "UserLog" row (25). Answers the same row as that function (msg 1, jsonData, nPtaskid, nCaseid, jUsers, nLogid)
-- plus nJobid; the pagination app queues it and reports back with et_ocr3_repaginate_done.
-- Skips (leaves pending) files that pagination is working on; marks failed, with the reason, files that cannot be
-- stamped any more (no page numbers, no tab reference, removed). msg 0 = nothing to do.
CREATE OR REPLACE FUNCTION public.et_ocr3_repaginate_next(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  caseAdminRole constant uuid := '8632ee5c-e854-411c-b83d-c21656ad39ac';   -- as et_pagination_section_filedata
  defaultStyle constant jsonb := '{"fs":"16","ft":"arial","fc":"#000","bc":"#fff","cb":"#ffffff00","position":"BR","isHide":false}';
  vJob "OcrJob"%ROWTYPE; vRun "ProcessRun"%ROWTYPE; f record; vReason text; vStyle jsonb; vData jsonb;
  vPtask uuid; vUsers jsonb; vLog uuid; n int := 0;
BEGIN
  LOOP
    n := n + 1;
    EXIT WHEN n > 50;
    SELECT * INTO vJob FROM "OcrJob" j
     WHERE j."cRepaginate" = 'pending' AND NOT et_ocr3_paginating(j."nBundledetailid")
     ORDER BY j."dEndDt" LIMIT 1 FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN
      OPEN ref FOR SELECT 0 AS msg, 'nothing to do' AS value;
      RETURN ref;
    END IF;
    SELECT * INTO vRun FROM "ProcessRun" WHERE "nProcessid" = vJob."nProcessid";
    SELECT b."nBundledetailid", b."cTab", b."cPath", b."cRefpage", b."cStatus", a."cFVer", a."jPagination"
      INTO f
      FROM "BundleDetail" b
      LEFT JOIN LATERAL (SELECT * FROM "BDAttributes" x WHERE x."nBundledetailid" = b."nBundledetailid" LIMIT 1) a ON true
     WHERE b."nBundledetailid" = vJob."nBundledetailid";
    vReason := CASE
      WHEN f."nBundledetailid" IS NULL OR COALESCE(f."cStatus", '') <> 'C' THEN 'The file was removed.'
      WHEN COALESCE(f."cRefpage", '') = '' THEN 'The file has no page numbers any more.'
      WHEN COALESCE(trim(f."cTab"), '') = '' THEN 'The file has no tab reference any more.'
      WHEN vRun."nUserid" IS NULL THEN 'Nobody to run pagination for (automatic OCR run).'
    END;
    IF vReason IS NOT NULL THEN
      UPDATE "OcrJob" SET "cRepaginate" = 'failed', "cError" = vReason WHERE "nJobid" = vJob."nJobid";
      CONTINUE;
    END IF;
    vStyle := CASE WHEN jsonb_typeof(f."jPagination") = 'object' THEN f."jPagination" ELSE defaultStyle END;
    vData := jsonb_build_array(jsonb_build_object(
               'nID', f."nBundledetailid", 'cTab', f."cTab", 'cPath', f."cPath", 'cRefpage', f."cRefpage",
               'jPagination', vStyle, 'cPTab', '', 'nPStart', 0, 'cFVer', f."cFVer"));
    INSERT INTO "Paginationtask" ("nUserid", "nCaseid", "nNooffile", "nNoofcomp", "nStartBDid", "cStatus", "dCreateDt", "jIds", "jsonData")
    VALUES (vRun."nUserid", vRun."nCaseid", 1, 0, f."nBundledetailid", 'P', now(), jsonb_build_array(f."nBundledetailid"), vStyle)
    RETURNING "nPtaskid" INTO vPtask;
    INSERT INTO "PTaskDetail" ("nPtaskid", "nID", "cTab", "cRefpage") VALUES (vPtask, f."nBundledetailid", f."cTab", f."cRefpage");
    SELECT jsonb_agg(DISTINCT u) INTO vUsers FROM (
      SELECT vRun."nUserid" AS u
      UNION SELECT "nUserid" FROM "UserMaster" WHERE "isAdmin" = true
      UNION SELECT "nUserid" FROM "TeamRelation" WHERE "nCaseid" = vRun."nCaseid" AND "nRoleid" = caseAdminRole AND "cStatus" = 'A'
    ) x WHERE u IS NOT NULL;
    INSERT INTO "UserLog" ("nLCatid", "nUserid", "jOther")
    VALUES (25, vRun."nUserid", jsonb_build_object('cSource', 'ocr', 'nJobid', vJob."nJobid", 'nProcessid', vJob."nProcessid",
                                                   'nBundledetailid', f."nBundledetailid"))
    RETURNING "nLogid" INTO vLog;
    UPDATE "OcrJob" SET "cRepaginate" = 'queued' WHERE "nJobid" = vJob."nJobid";
    OPEN ref FOR
      SELECT 1 AS msg, 'OK' AS value, vJob."nJobid" AS "nJobid", vJob."nBundledetailid" AS "nBundledetailid",
             vData AS "jsonData", vPtask AS "nPtaskid", vRun."nCaseid" AS "nCaseid", vUsers AS "jUsers", vLog AS "nLogid",
             vRun."nUserid" AS "nMasterid", true AS "isPagination";
    RETURN ref;
  END LOOP;
  OPEN ref FOR SELECT 0 AS msg, 'nothing to do' AS value;
  RETURN ref;
END
$function$;

-- et_ocr3_repaginate_done: the pagination app reports on a file et_ocr3_repaginate_next handed it: 'done' (the
-- pagination task is queued; it shows in Processes as its own pagination run) or 'failed' (with cError).
CREATE OR REPLACE FUNCTION public.et_ocr3_repaginate_done(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vId uuid; vResult text;
BEGIN
  BEGIN
    vId := NULLIF(parameter ->> 'nJobid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vResult := parameter ->> 'cResult';
  IF vId IS NULL OR vResult IS NULL OR vResult NOT IN ('done','failed') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  UPDATE "OcrJob" SET "cRepaginate" = vResult,
         "cError" = CASE WHEN vResult = 'failed' THEN left(COALESCE(NULLIF(parameter ->> 'cError', ''), 'Pagination could not be applied again.'), 1000) ELSE "cError" END
   WHERE "nJobid" = vId AND "cRepaginate" = 'queued';
  IF NOT FOUND THEN
    OPEN ref FOR SELECT -1 AS msg, 'Nothing was waiting for pagination here.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value;
  RETURN ref;
END
$function$;

COMMIT;
