-- =====================================================================================================================
-- APPLIED on production (etabella_tech_uuid) 2026-12-16 18:19:17 IST, on the owner's yes in chat ("Apply migrations 16d to
-- 16g on production"), in order 16d, 16e, 16f, 16g, after a read-only check (no OCR objects yet; et_process_* = the
-- 2026-12-15 bodies; catalogue 186 rows). File applied = this script as committed in 83e2d2c4d (LF, file md5 c0506a40...),
-- psql exit 0, one transaction. Also on the isolated test stack.
--
-- OCR Phase 2, slice 2a (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md; owner 2026-12-16 "Yes, start Phase 2"): what the
-- OCR dialog and the OCR progress page read and start. Needs 2026-12-16d (OCR worker) first.
--
-- NEW procedures (parameter json, ref refcursor), called by coreapi only, which checks who may call them first:
--   et_ocr3_scope   the files a run would read (counts for the dialog)          reads only
--   et_ocr3_start   one OCR run ("ProcessRun" kind 'ocr') + one "OcrJob" per file  writes those new rows
--   et_ocr3_run     one run for the progress page (counts, pages, speed, now, next, worker)   reads only
--   et_ocr3_files   the run's files, filtered and paged                           reads only
--   et_ocr3_pages   one file's pages                                              reads only
--   et_ocr3_events  the run's live log after a given line                         reads only
-- helper et_ocr3_scope_files (SQL, STABLE): the files of a scope.
-- Reads follow the Processes rule (et_process_visible: super admin every run, Case Admin the case's runs, anyone else
-- the runs they started); coreapi passes the view it worked out from the token, never one sent by the browser.
-- Files: finished ('C') PDFs, as Auto hyperlink (et_autolink_scope): a folder includes every folder below it, a section
-- every PDF in it, an index file only when picked on its own; or picked files (up to 2,000) of the case. A file already
-- waiting or being read in another open OCR run is left out (counted), so no file is in two open runs.
-- Nothing in this script deletes or changes an existing row. Re-runnable (CREATE OR REPLACE).
-- Rollback: dev_etabella_tech_uuid_2026-12-16e_ocr_screens_rollback.sql (drops these 8 functions and the one index; keeps every row).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella', 'etabella_ocr_it') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF to_regclass('public."OcrJob"') IS NULL OR to_regprocedure('public.et_ocr3_control(json, refcursor)') IS NULL
     OR to_regprocedure('public.et_process_visible(text, uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'Apply 2026-12-15 (Processes) and 2026-12-16d (OCR worker) first.';
  END IF;
END
$guard$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_scope_files(case, section, folder, file, picked ids): the files of a scope, in reading order, with their page
-- count when known ("BundleDetail"."cPage") and whether another open OCR run already has them.
CREATE OR REPLACE FUNCTION public.et_ocr3_scope_files(pcase uuid, psection uuid, pfolder uuid, pfile uuid, pids uuid[])
 RETURNS TABLE (id uuid, name text, pages integer, busy boolean, ord bigint)
 LANGUAGE sql
 STABLE
AS $function$
  WITH RECURSIVE tree AS (
    SELECT b."nBundleid" FROM "BundleMaster" b WHERE $3 IS NOT NULL AND b."nBundleid" = $3 AND b."nSectionid" = $2
    UNION
    SELECT c."nBundleid" FROM "BundleMaster" c JOIN tree t ON c."nParentBundleid" = t."nBundleid" WHERE c."nSectionid" = $2
  )
  SELECT d."nBundledetailid", d."cFilename"::text,
         CASE WHEN trim(COALESCE(d."cPage", '')) ~ '^\d{1,7}$' THEN trim(d."cPage")::int END,
         EXISTS (SELECT 1 FROM "OcrJob" j JOIN "ProcessRun" r ON r."nProcessid" = j."nProcessid"
                  WHERE j."nBundledetailid" = d."nBundledetailid" AND j."cStatus" IN ('queued','running')
                    AND r."cStatus" IN ('waiting','running','paused') AND NOT r."bCancel"),
         row_number() OVER (ORDER BY d."cTab" NULLS LAST, d."cFilename", d."nBundledetailid")
    FROM "BundleDetail" d
    JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid" AND s."nCaseid" = $1
   WHERE d."cStatus" = 'C' AND upper(COALESCE(d."cPath", '')) LIKE '%.PDF'
     AND CASE WHEN $5 IS NOT NULL THEN d."nBundledetailid" = ANY ($5)
              WHEN $4 IS NOT NULL THEN d."nBundledetailid" = $4 AND d."nSectionid" = $2
              ELSE d."nSectionid" = $2 AND COALESCE(d."cIsindex", false) = false
                   AND ($3 IS NULL OR d."nBundleid" IN (SELECT t."nBundleid" FROM tree t)) END
   ORDER BY d."cTab" NULLS LAST, d."cFilename", d."nBundledetailid"
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Reads and checks a scope request. Answers the reason when it is not valid, else NULL with the scope's label.
CREATE OR REPLACE FUNCTION public.et_ocr3_scope_check(parameter json, OUT ok boolean, OUT reason text, OUT label text,
                                                      OUT vcase uuid, OUT vsection uuid, OUT vfolder uuid, OUT vfile uuid,
                                                      OUT vids uuid[])
 LANGUAGE plpgsql
 STABLE
AS $function$
BEGIN
  ok := false;
  BEGIN
    vcase    := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vsection := NULLIF(parameter ->> 'nSectionid', '')::uuid;
    vfolder  := NULLIF(parameter ->> 'nBundleid', '')::uuid;
    vfile    := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
    vids := CASE json_typeof(parameter -> 'jFiles')
              WHEN 'array'  THEN ARRAY(SELECT DISTINCT x::uuid FROM json_array_elements_text(parameter -> 'jFiles') x)
              WHEN 'string' THEN ARRAY(SELECT DISTINCT x::uuid FROM json_array_elements_text((parameter ->> 'jFiles')::json) x)
            END;
  EXCEPTION WHEN others THEN
    reason := 'The request is not valid.';
    RETURN;
  END;
  IF vcase IS NULL THEN
    reason := 'The request is not valid.';
    RETURN;
  END IF;
  IF vids IS NOT NULL THEN
    IF cardinality(vids) = 0 OR cardinality(vids) > 2000 THEN
      reason := 'Pick between 1 and 2,000 files.';
      RETURN;
    END IF;
    vsection := NULL; vfolder := NULL; vfile := NULL;
    label := CASE WHEN cardinality(vids) = 1 THEN '1 picked file' ELSE cardinality(vids) || ' picked files' END;
    ok := true;
    RETURN;
  END IF;
  IF vsection IS NULL THEN
    reason := 'The request is not valid.';
    RETURN;
  END IF;
  SELECT COALESCE(NULLIF(trim(s."cFolder"), ''), 'Section') || ' (whole section)' INTO label
    FROM "SectionMaster" s WHERE s."nSectionid" = vsection AND s."nCaseid" = vcase;
  IF NOT FOUND THEN
    reason := 'The section is not in this case.';
    RETURN;
  END IF;
  IF vfolder IS NOT NULL THEN
    SELECT COALESCE(NULLIF(concat_ws(' ', NULLIF(trim(b."cBundletag"), ''), NULLIF(trim(b."cBundlename"), '')), ''), 'Folder')
           || ' and its folders' INTO label
      FROM "BundleMaster" b WHERE b."nBundleid" = vfolder AND b."nSectionid" = vsection;
    IF NOT FOUND THEN
      reason := 'The folder is not in this section.';
      RETURN;
    END IF;
  END IF;
  IF vfile IS NOT NULL THEN
    SELECT d."cFilename" INTO label FROM "BundleDetail" d
     WHERE d."nBundledetailid" = vfile AND d."nSectionid" = vsection AND (vfolder IS NULL OR d."nBundleid" = vfolder);
    IF NOT FOUND THEN
      reason := 'The file is not in this section.';
      RETURN;
    END IF;
  END IF;
  ok := true;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_scope: {nCaseid, nSectionid?, nBundleid?, nBundledetailid?, jFiles?}
--   -> msg 1, cScope, nFiles (that would be read), nPages (their known page count), nNoPages (files with no page
--      count), nBusy (left out: already in an open OCR run)                         or msg -1 with the reason.
CREATE OR REPLACE FUNCTION public.et_ocr3_scope(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE c record;
BEGIN
  c := et_ocr3_scope_check(parameter);
  IF NOT c.ok THEN
    OPEN ref FOR SELECT -1 AS msg, c.reason AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, 'OK' AS value, c.label AS "cScope",
           count(*) FILTER (WHERE NOT f.busy)::int AS "nFiles",
           COALESCE(sum(f.pages) FILTER (WHERE NOT f.busy), 0)::int AS "nPages",
           count(*) FILTER (WHERE NOT f.busy AND f.pages IS NULL)::int AS "nNoPages",
           count(*) FILTER (WHERE f.busy)::int AS "nBusy"
      FROM et_ocr3_scope_files(c.vcase, c.vsection, c.vfolder, c.vfile, c.vids) f;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_start: {nCaseid, nSectionid?, nBundleid?, nBundledetailid?, jFiles?, cPages? (one file only), cEngine
--   ppocr|tesseract, cLanguages, nMasterid, cTrigger?} -> msg 1, nProcessid, nTotal, nBusy, cScope   or msg -1.
-- Creates the run and its files in one go; nothing is created when no file is left to read.
CREATE OR REPLACE FUNCTION public.et_ocr3_start(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  c record; vMaster uuid; vEngine text; vLang text; vPages text; vRun uuid; vTotal int; vBusy int; vSingle boolean;
  vIds uuid[];
BEGIN
  c := et_ocr3_scope_check(parameter);
  IF NOT c.ok THEN
    OPEN ref FOR SELECT -1 AS msg, c.reason AS value;
    RETURN ref;
  END IF;
  BEGIN
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
  EXCEPTION WHEN others THEN
    vMaster := NULL;
  END;
  vEngine := COALESCE(NULLIF(parameter ->> 'cEngine', ''), 'ppocr');
  vLang   := COALESCE(NULLIF(parameter ->> 'cLanguages', ''), 'eng');
  vPages  := NULLIF(trim(COALESCE(parameter ->> 'cPages', '')), '');
  vSingle := c.vfile IS NOT NULL OR COALESCE(cardinality(c.vids), 0) = 1;   -- never NULL: a NULL here let pages through
  IF vMaster IS NULL OR vEngine NOT IN ('ppocr','tesseract') OR vLang !~ '^[a-z_]{3,8}(\+[a-z_]{3,8}){0,4}$' THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  IF vPages IS NOT NULL AND (NOT vSingle OR length(vPages) > 200
       OR vPages !~ '^\s*\d+(\s*[-–]\s*\d+)?(\s*,\s*\d+(\s*[-–]\s*\d+)?)*\s*$') THEN
    OPEN ref FOR SELECT -1 AS msg, CASE WHEN NOT vSingle THEN 'Pages can be chosen for one file only.'
                                        ELSE 'The pages are not valid. Use pages like 3-7, 12.' END AS value;
    RETURN ref;
  END IF;

  -- One start at a time per case, so two people starting the same folder cannot put a file in two open runs.
  PERFORM pg_advisory_xact_lock(hashtext('ocr3_start:' || c.vcase::text));
  SELECT COALESCE(array_agg(f.id ORDER BY f.ord) FILTER (WHERE NOT f.busy), '{}'), count(*) FILTER (WHERE f.busy)::int
    INTO vIds, vBusy
    FROM et_ocr3_scope_files(c.vcase, c.vsection, c.vfolder, c.vfile, c.vids) f;
  vTotal := cardinality(vIds);
  IF vTotal = 0 THEN
    OPEN ref FOR SELECT -1 AS msg,
      CASE WHEN vBusy > 0 THEN 'Every PDF here is already waiting for OCR or being read. See Admin > Processes.'
           ELSE 'There is no PDF to read here.' END AS value;
    RETURN ref;
  END IF;

  INSERT INTO "ProcessRun" ("cKind", "nCaseid", "nSectionid", "nBundleid", "nBundledetailid", "cScope", "nUserid",
                            "cTrigger", "cStatus", "nTotal", "bCancellable", "jSummary")
  VALUES ('ocr', c.vcase, c.vsection, c.vfolder, c.vfile, left(c.label, 500), vMaster,
          CASE WHEN parameter ->> 'cTrigger' = 'automatic' THEN 'automatic' ELSE 'manual' END, 'waiting', vTotal, true,
          jsonb_build_object('cEngine', vEngine, 'cLanguages', vLang, 'nBusy', vBusy))
  RETURNING "nProcessid" INTO vRun;
  INSERT INTO "OcrJob" ("nProcessid", "nBundledetailid", "nOrder", "cPages", "cEngine", "cLanguages")
  SELECT vRun, x.id, x.n, CASE WHEN vSingle THEN vPages END, vEngine, vLang
    FROM unnest(vIds) WITH ORDINALITY x(id, n);
  OPEN ref FOR SELECT 1 AS msg, 'OCR started.' AS value, vRun AS "nProcessid", vTotal AS "nTotal", vBusy AS "nBusy",
                      c.label AS "cScope";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_run: {cView, nCaseid, nMasterid, nProcessid} -> one row for the progress page, or msg -1 'Process not found.'
-- Speed = pages read in the last 5 minutes. Worker: how many sent a heartbeat in the last 90 seconds, and the last one.
CREATE OR REPLACE FUNCTION public.et_ocr3_run(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vView text; vCase uuid; vMaster uuid; vId uuid;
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
  IF vId IS NULL OR vView IS NULL OR vView NOT IN ('all','case','own')
     OR NOT EXISTS (SELECT 1 FROM et_process_visible(vView, vCase, vMaster) r WHERE r."nProcessid" = vId AND r."cKind" = 'ocr') THEN
    OPEN ref FOR SELECT -1 AS msg, 'Process not found.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    WITH j AS (SELECT * FROM "OcrJob" WHERE "nProcessid" = vId),
         p AS (SELECT p.* FROM "OcrPage" p JOIN j ON j."nJobid" = p."nJobid"),
         cur AS (SELECT j."nJobid", j."nOrder", j."nCurrentPage", j."nPageCount", j."nToOcr", j."nPagesDone", j."cStep",
                        b."cFilename", b."nBundledetailid"
                   FROM j LEFT JOIN "BundleDetail" b ON b."nBundledetailid" = j."nBundledetailid"
                  WHERE j."cStatus" = 'running' ORDER BY j."dStartDt" DESC NULLS LAST LIMIT 1)
    SELECT 1 AS msg, r."nProcessid", r."nCaseid", r."cScope", r."nUserid",
           NULLIF(trim(concat_ws(' ', u."cFname", u."cLname")), '') AS "cUser",
           et_process_status_now(r."cStatus", r."dUpdateDt") AS "cStatus", r."bCancel",
           r."jSummary" ->> 'cEngine' AS "cEngine", r."jSummary" ->> 'cLanguages' AS "cLanguages",
           r."nTotal", r."dCreateDt", r."dStartDt", r."dUpdateDt", r."dEndDt",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'queued')::int    AS "nWaiting",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'running')::int   AS "nWorking",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'done')::int      AS "nDone",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'partial')::int   AS "nPartial",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'skipped')::int   AS "nSearchable",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'failed')::int    AS "nFailed",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'cancelled')::int AS "nCancelled",
           COALESCE((SELECT sum(j."nToOcr") FROM j), 0)::int      AS "nToRead",
           COALESCE((SELECT sum(j."nPagesDone") FROM j), 0)::int  AS "nPagesRead",
           COALESCE((SELECT sum(j."nPagesFailed") FROM j), 0)::int AS "nPagesFailed",
           (SELECT count(*) FROM j WHERE j."cStatus" = 'queued' AND j."nToOcr" IS NULL)::int AS "nNotChecked",
           COALESCE((SELECT sum(CASE WHEN trim(COALESCE(b."cPage", '')) ~ '^\d{1,7}$' THEN trim(b."cPage")::int END)
                       FROM j JOIN "BundleDetail" b ON b."nBundledetailid" = j."nBundledetailid"
                      WHERE j."cStatus" = 'queued' AND j."nToOcr" IS NULL), 0)::int AS "nPagesNotChecked",
           (SELECT count(*) FROM p WHERE p."cStatus" = 'done' AND p."nConf" < 70)::int AS "nLowConf",
           (SELECT count(*) FROM p WHERE p."cStatus" = 'done' AND p."dUpdateDt" > now() - interval '5 minutes')::int AS "nRead5Min",
           (SELECT row_to_json(cur) FROM cur) AS "jNow",
           COALESCE((SELECT json_agg(json_build_object('nOrder', x."nOrder", 'cFilename', x."cFilename",
                                                       'nPages', CASE WHEN trim(COALESCE(x."cPage", '')) ~ '^\d{1,7}$'
                                                                      THEN trim(x."cPage")::int END) ORDER BY x."nOrder")
                       FROM (SELECT j."nOrder", b."cFilename", b."cPage" FROM j
                               LEFT JOIN "BundleDetail" b ON b."nBundledetailid" = j."nBundledetailid"
                              WHERE j."cStatus" = 'queued' ORDER BY j."nOrder" LIMIT 3) x), '[]'::json) AS "jNext",
           (SELECT count(*) FROM "OcrWorker" w WHERE w."dHeartbeat" > now() - interval '90 seconds')::int AS "nWorkersOnline",
           (SELECT max(w."dHeartbeat") FROM "OcrWorker" w) AS "dWorkerSeen",
           COALESCE((SELECT o."bPauseAll" FROM "OcrControl" o WHERE o."nId" = 1), false) AS "bPauseAll",
           now() AS "dNow"
      FROM "ProcessRun" r
      LEFT JOIN "UserMaster" u ON u."nUserid" = r."nUserid"
     WHERE r."nProcessid" = vId;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_files: {cView, nCaseid, nMasterid, nProcessid, cFilter all|working|waiting|done|searchable|failed|cancelled,
--   nPage (from 1), nPageSize 1..200 (default 50)} -> the run's files in reading order with nResultTotal.
CREATE OR REPLACE FUNCTION public.et_ocr3_files(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vView text; vCase uuid; vMaster uuid; vId uuid; vFilter text; vPage int; vSize int; vStatuses text[];
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId     := NULLIF(parameter ->> 'nProcessid', '')::uuid;
    vPage   := COALESCE(NULLIF(parameter ->> 'nPage', '')::int, 1);
    vSize   := COALESCE(NULLIF(parameter ->> 'nPageSize', '')::int, 50);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  vFilter := COALESCE(NULLIF(parameter ->> 'cFilter', ''), 'all');
  vStatuses := CASE vFilter WHEN 'all' THEN ARRAY['queued','running','done','partial','skipped','failed','cancelled']
                            WHEN 'working' THEN ARRAY['running'] WHEN 'waiting' THEN ARRAY['queued']
                            WHEN 'done' THEN ARRAY['done','partial'] WHEN 'searchable' THEN ARRAY['skipped']
                            WHEN 'failed' THEN ARRAY['failed','partial'] WHEN 'cancelled' THEN ARRAY['cancelled'] END;
  IF vId IS NULL OR vStatuses IS NULL OR vPage < 1 OR vSize < 1 OR vSize > 200 OR vView IS NULL OR vView NOT IN ('all','case','own')
     OR NOT EXISTS (SELECT 1 FROM et_process_visible(vView, vCase, vMaster) r WHERE r."nProcessid" = vId AND r."cKind" = 'ocr') THEN
    OPEN ref FOR SELECT -1 AS msg, CASE WHEN vId IS NULL OR vStatuses IS NULL OR vPage < 1 OR vSize < 1 OR vSize > 200
                                        THEN 'The request is not valid.' ELSE 'Process not found.' END AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, j."nJobid", j."nOrder", j."nBundledetailid", b."cFilename", b."cTab",
           NULLIF(concat_ws(' ', NULLIF(trim(m."cBundletag"), ''), NULLIF(trim(m."cBundlename"), '')), '') AS "cFolder",
           j."cPages", j."cStatus", j."cStep", j."nPageCount", j."nToOcr", j."nPagesDone", j."nPagesFailed",
           j."nCurrentPage", j."nConf", j."cError", j."cRepaginate", j."dStartDt", j."dEndDt",
           count(*) OVER ()::int AS "nResultTotal"
      FROM "OcrJob" j
      LEFT JOIN "BundleDetail" b ON b."nBundledetailid" = j."nBundledetailid"
      LEFT JOIN "BundleMaster" m ON m."nBundleid" = b."nBundleid"
     WHERE j."nProcessid" = vId AND j."cStatus" = ANY (vStatuses)
     ORDER BY CASE j."cStatus" WHEN 'running' THEN 0 ELSE 1 END, j."nOrder"
     LIMIT vSize OFFSET (vPage - 1) * vSize;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_pages: {cView, nCaseid, nMasterid, nJobid} -> the file's page rows (pages read, kept or failed).
CREATE OR REPLACE FUNCTION public.et_ocr3_pages(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vView text; vCase uuid; vMaster uuid; vJob uuid; vRun uuid;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vJob    := NULLIF(parameter ->> 'nJobid', '')::uuid;
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  SELECT j."nProcessid" INTO vRun FROM "OcrJob" j WHERE j."nJobid" = vJob;
  IF vRun IS NULL OR vView IS NULL OR vView NOT IN ('all','case','own')
     OR NOT EXISTS (SELECT 1 FROM et_process_visible(vView, vCase, vMaster) r WHERE r."nProcessid" = vRun) THEN
    OPEN ref FOR SELECT -1 AS msg, 'File not found.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, p."nPage", p."cKind", p."cStatus", p."nConf", p."nWords", p."nSeconds", p."cEngine", p."cError"
      FROM "OcrPage" p WHERE p."nJobid" = vJob ORDER BY p."nPage";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_ocr3_events: {cView, nCaseid, nMasterid, nProcessid, nAfter?, nLimit 1..200 (default 100)} -> the live log:
-- the lines after nAfter, oldest first; without nAfter the last nLimit lines, oldest first.
CREATE OR REPLACE FUNCTION public.et_ocr3_events(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE vView text; vCase uuid; vMaster uuid; vId uuid; vAfter bigint; vLimit int;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vId     := NULLIF(parameter ->> 'nProcessid', '')::uuid;
    vAfter  := NULLIF(parameter ->> 'nAfter', '')::bigint;
    vLimit  := COALESCE(NULLIF(parameter ->> 'nLimit', '')::int, 100);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView := parameter ->> 'cView';
  IF vId IS NULL OR vLimit < 1 OR vLimit > 200 OR vView IS NULL OR vView NOT IN ('all','case','own')
     OR NOT EXISTS (SELECT 1 FROM et_process_visible(vView, vCase, vMaster) r WHERE r."nProcessid" = vId AND r."cKind" = 'ocr') THEN
    OPEN ref FOR SELECT -1 AS msg, CASE WHEN vId IS NULL OR vLimit < 1 OR vLimit > 200 THEN 'The request is not valid.'
                                        ELSE 'Process not found.' END AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, x.* FROM (
      SELECT e."nEventid", e."dCreateDt", e."cLevel", e."cText", e."nPage", b."cFilename"
        FROM "OcrEvent" e
        LEFT JOIN "OcrJob" j ON j."nJobid" = e."nJobid"
        LEFT JOIN "BundleDetail" b ON b."nBundledetailid" = j."nBundledetailid"
       WHERE e."nProcessid" = vId AND (vAfter IS NULL OR e."nEventid" > vAfter)
       ORDER BY CASE WHEN vAfter IS NULL THEN -e."nEventid" ELSE e."nEventid" END
       LIMIT vLimit) x
     ORDER BY x."nEventid";
  RETURN ref;
END
$function$;

CREATE INDEX IF NOT EXISTS "OcrJob_run_order" ON public."OcrJob" ("nProcessid", "nOrder");

COMMIT;
