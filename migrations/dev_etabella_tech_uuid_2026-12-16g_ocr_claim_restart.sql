-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 18:19:26 IST, on the owner's yes in chat ("Apply migrations 16d to
-- 16g on production"), in order 16d, 16e, 16f, 16g, after a read-only check (no OCR objects yet; et_process_* = the
-- 2026-12-15 bodies; catalogue 186 rows). File applied = this script as committed in 05b3ad5e6 (LF, file md5 d796168e...),
-- psql exit 0, one transaction. Also on the isolated test stack.
--
-- OCR P2 (2026-12-16, owner "Fix P1 and P2 next"): a restarted worker takes back the file it had in hand at once.
-- Needs 2026-12-16d (OCR worker) first.
--
-- CHANGED procedure: et_ocr3_claim (one condition added). A worker asks for work only when it holds none, so a job
-- still "running" under the asking worker's own name was left by its last run (pm2 restart, crash). It goes back to
-- the queue at once instead of after 5 minutes without a heartbeat, and counts as lost like a silent worker (the third
-- time the file fails, so a file that kills the worker cannot restart it for ever).
-- Needs one fixed OCR_WORKER_ID per worker (pm2 config ocr-worker.pm2.config.js); two workers must never share a name.
-- Nothing in this script deletes or changes an existing row. Re-runnable (CREATE OR REPLACE).
-- Rollback: dev_etabella_tech_uuid_2026-12-16g_ocr_claim_restart_rollback.sql (the 16d text of et_ocr3_claim).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella', 'etabella_ocr_it') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DO $drift$
BEGIN
  -- 8f452acf = et_ocr3_claim as 2026-12-16d wrote it (CR removed); a body with the 16g marker is this script's own
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname = 'et_ocr3_claim'
                  AND (left(md5(replace(prosrc, chr(13), '')), 8) = '8f452acf' OR prosrc LIKE '%16g: own leftovers%')) THEN
    RAISE EXCEPTION 'et_ocr3_claim is missing or changed since 2026-12-16d: apply 16d first, or stop and compare.';
  END IF;
END
$drift$;

BEGIN;

-- et_ocr3_claim: the next document for worker cWorker (oldest run first, then file order). First tidies up:
-- queued files of cancelled runs are cancelled; a job whose worker sent no heartbeat for 5 minutes, or a job still
-- "running" under the asking worker's own name (left by its last run: 16g), goes back to the queue (the third time
-- it fails instead). Answers msg 0 when there is nothing to do or all OCR is paused.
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
            WHERE j."cStatus" = 'running'
              AND (j."dHeartbeat" IS NULL OR j."dHeartbeat" < now() - interval '5 minutes'
                   -- 16g: own leftovers. A worker asks for work only with nothing in hand, so a job still "running"
                   -- under its own name was left by its last run (a restart): taken back at once, not after 5 minutes.
                   OR j."cWorker" = vWorker)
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

COMMIT;
