-- =====================================================================================================================
-- DRAFT 2026-12-17. NOT APPLIED anywhere. Needs the owner's yes before it is applied on the isolated test copy, and
-- again before production (etabella_tech_uuid). Plan: qa-reports/upload-redesign-2026-12-17/PLAN.md section 9 G4,
-- sections 5, 6 and 7.6. Plain-English guide: docs/upload-redesign-2026-12-17/DB-DRAFTS.md (change 1).
--
-- Upload audit log (G4). One row for each thing that happened to an upload: who did it (NULL = the system), what,
-- case, batch (UploadMaster."nUPid"), upload file (UploadDetail."nUDid"), document, time, and details as JSON (for
-- "details_applied": the old -> new value of every field). APPEND-ONLY: a trigger refuses every UPDATE, DELETE and
-- TRUNCATE of the table, whoever runs it.
--
-- NEW table      "UploadAudit"
-- NEW function   fn_upload_append_only()  trigger body: refuses the change (also used by 2026-12-17b and 2026-12-17c)
-- NEW triggers   trg_uploadaudit_no_change (BEFORE UPDATE OR DELETE, per row), trg_uploadaudit_no_truncate
-- NEW helpers    (read-only; also used by 2026-12-17b/c/d)
--   et_upload17_jsonb(json)              a j-parameter as jsonb (the query builder may send JSON as a string)
--   et_upload17_member(user, case)       active global admin, or active member of the case on an active account
--                                        (the rule of apps/upload/src/auth/upload-access.ts UPLOAD_JOBS_ACCESS_SQL)
--   et_upload17_case_admin(user, case)   active global admin, or active Case Admin of the case
--   et_upload17_doc_case(document)       the case of a document (its section, or its folder's section)
-- NEW procedures (parameter json, ref refcursor):
--   et_upload_audit_add    written by the upload app and coreapi, server side only. Up to 5,000 events per call, all or
--                          nothing. Checks: the case exists; a person (nMasterid) is an active member of it (system
--                          events: no person, source 'upload-app' or 'cleaner'); the batch, every upload file and every
--                          document named are in that case; 'expired' is recorded by the system only.
--   et_upload_audit_list   read by coreapi. Who sees what is decided by coreapi and passed as cView, exactly as for
--                          Processes: 'all' (super admin), 'case' (Case Admin of nCaseid), 'own' (only batches the
--                          person started; "nOwnerid" on every row).
--
-- NO foreign key to "UploadMaster" / "UploadDetail" on purpose: today "Clear completed" (et_upload_clearcompletes) and
-- exports/delete-files (et_upload_deletefiles) DELETE those rows; a foreign key would make both fail. The log keeps
-- the ids as plain values and the batch owner on each row, so it stays readable after such a delete.
--
-- Nothing in this script changes or deletes an existing row. No existing table or procedure is changed.
-- Re-runnable (IF NOT EXISTS / CREATE OR REPLACE). Refuses any database but etabella_tech_uuid and the test ones, and
-- refuses to run when an object of the same name exists that is not this migration's.
-- ROLLBACK: dev_etabella_tech_uuid_2026-12-17a_upload_audit_log_rollback.sql (drops the procedures and helpers; the
--   table, its rows and its guard triggers are KEPT: a log is never deleted, removing it needs its own approval).
-- CHECK (read-only, after applying): dev_etabella_tech_uuid_2026-12-17a_upload_audit_log_check_readonly.sql
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DO $pre$
BEGIN
  IF to_regclass('public."UploadMaster"') IS NULL OR to_regclass('public."UploadDetail"') IS NULL
     OR to_regclass('public."BundleDetail"') IS NULL OR to_regclass('public."BundleMaster"') IS NULL
     OR to_regclass('public."SectionMaster"') IS NULL OR to_regclass('public."TeamRelation"') IS NULL
     OR to_regclass('public."UserMaster"') IS NULL OR to_regclass('public."CaseMaster"') IS NULL THEN
    RAISE EXCEPTION 'A table this script relies on is missing. Stop and compare first.';
  END IF;
  -- IF NOT EXISTS would silently keep a same-named table that is not this migration's.
  IF to_regclass('public."UploadAudit"') IS NOT NULL
     AND obj_description(to_regclass('public."UploadAudit"'), 'pg_class') IS DISTINCT FROM 'upload17a: upload audit log (G4), append-only' THEN
    RAISE EXCEPTION 'A table "UploadAudit" exists and is not this migration''s. Stop and compare first.';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p
              WHERE p.pronamespace = 'public'::regnamespace
                AND p.proname IN ('et_upload_audit_add', 'et_upload_audit_list', 'fn_upload_append_only',
                                  'et_upload17_jsonb', 'et_upload17_member', 'et_upload17_case_admin', 'et_upload17_doc_case')
                AND p.prosrc NOT LIKE '%upload17%') THEN
    RAISE EXCEPTION 'A procedure with one of this script''s names exists and is not this migration''s. Stop and compare first.';
  END IF;
END
$pre$;

BEGIN;

-- ---------------------------------------------------------------------------------------------------------------------
-- The table. Ids are plain values (see the header: no foreign keys).
CREATE TABLE IF NOT EXISTS public."UploadAudit" (
  "nAuditid"        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  "nCaseid"         uuid NOT NULL,
  "nUPid"           uuid,                 -- the upload batch (UploadMaster)
  "nUDid"           uuid,                 -- the upload file (UploadDetail); a ZIP's entries carry the ZIP's row
  "nBundledetailid" uuid,                 -- the document, when there is one
  "nUserid"         uuid,                 -- who did it; NULL = the system (upload app, cleaner)
  "nOwnerid"        uuid,                 -- who started the batch (for the 'own' view; kept here, see the header)
  "cSource"         varchar(20) NOT NULL
                    CHECK ("cSource" IN ('upload-page', 'processes', 'upload-app', 'cleaner', 'coreapi')),
  "cAction"         varchar(30) NOT NULL CHECK ("cAction" ~ '^[a-z][a-z_]{2,29}$'),   -- the list is checked in et_upload_audit_add
  "jDetails"        jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof("jDetails") = 'object'),
  "dCreateDt"       timestamptz NOT NULL DEFAULT clock_timestamp()
);
COMMENT ON TABLE public."UploadAudit" IS 'upload17a: upload audit log (G4), append-only';

CREATE INDEX IF NOT EXISTS "UploadAudit_case_time" ON public."UploadAudit" ("nCaseid", "dCreateDt" DESC);
CREATE INDEX IF NOT EXISTS "UploadAudit_batch"     ON public."UploadAudit" ("nUPid", "nAuditid") WHERE "nUPid" IS NOT NULL;
CREATE INDEX IF NOT EXISTS "UploadAudit_document"  ON public."UploadAudit" ("nBundledetailid", "nAuditid") WHERE "nBundledetailid" IS NOT NULL;
CREATE INDEX IF NOT EXISTS "UploadAudit_time"      ON public."UploadAudit" USING brin ("dCreateDt");

-- ---------------------------------------------------------------------------------------------------------------------
-- Append-only guard. A BEFORE trigger that raises: the UPDATE / DELETE / TRUNCATE is refused and nothing changes.
CREATE OR REPLACE FUNCTION public.fn_upload_append_only()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  -- upload17: append-only guard (2026-12-17a). Used by "UploadAudit", "UploadStoredFile", "UploadLoadFileApply"
  -- and the TRUNCATE guard of the load-file tables.
  RAISE EXCEPTION USING ERRCODE = 'insufficient_privilege',
    MESSAGE = format('%s is append-only: its rows cannot be changed or deleted.', TG_TABLE_NAME),
    HINT = 'Add a new row instead.';
  RETURN NULL;
END
$function$;

DO $t$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadAudit"'::regclass AND tgname = 'trg_uploadaudit_no_change') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadaudit_no_change BEFORE UPDATE OR DELETE ON public."UploadAudit"
      FOR EACH ROW EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public."UploadAudit"'::regclass AND tgname = 'trg_uploadaudit_no_truncate') THEN
    EXECUTE $c$CREATE TRIGGER trg_uploadaudit_no_truncate BEFORE TRUNCATE ON public."UploadAudit"
      FOR EACH STATEMENT EXECUTE FUNCTION public.fn_upload_append_only()$c$;
  END IF;
END
$t$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Helpers (read-only).
CREATE OR REPLACE FUNCTION public.et_upload17_jsonb(p json)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  -- upload17: a j-parameter as jsonb. The query builder may send JSON as a string; JSON null and SQL NULL give NULL.
  SELECT CASE WHEN p IS NULL OR json_typeof(p) = 'null' THEN NULL
              WHEN json_typeof(p) = 'string' THEN (p #>> '{}')::jsonb
              ELSE p::jsonb END
$function$;

CREATE OR REPLACE FUNCTION public.et_upload17_member(p_user uuid, p_case uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  -- upload17: an active global admin, or an active member (TeamRelation 'A') of the case on an active account
  -- (apps/upload/src/auth/upload-access.ts UPLOAD_JOBS_ACCESS_SQL). The per-case access limit stays in the app.
  SELECT p_user IS NOT NULL AND p_case IS NOT NULL AND (
         EXISTS (SELECT 1 FROM "UserMaster" u
                  WHERE u."nUserid" = p_user AND u."isAdmin" = true AND u."cStatus" = 'A')
      OR EXISTS (SELECT 1 FROM "TeamRelation" tr
                   JOIN "UserMaster" u ON u."nUserid" = tr."nUserid" AND u."cStatus" = 'A'
                  WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user AND tr."cStatus" = 'A'))
$function$;

CREATE OR REPLACE FUNCTION public.et_upload17_case_admin(p_user uuid, p_case uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  -- upload17: an active global admin, or an active Case Admin of the case on an active account
  -- (et_admin_update_bundle_details' rule; RoleMaster 8632ee5c... = "Case Admin", libs/permissions CASE_ADMIN_ROLE_ID)
  SELECT p_user IS NOT NULL AND p_case IS NOT NULL AND (
         EXISTS (SELECT 1 FROM "UserMaster" u
                  WHERE u."nUserid" = p_user AND u."isAdmin" = true AND u."cStatus" = 'A')
      OR EXISTS (SELECT 1 FROM "TeamRelation" tr
                   JOIN "UserMaster" u ON u."nUserid" = tr."nUserid" AND u."cStatus" = 'A'
                  WHERE tr."nCaseid" = p_case AND tr."nUserid" = p_user AND tr."cStatus" = 'A'
                    AND tr."nRoleid" = '8632ee5c-e854-411c-b83d-c21656ad39ac'::uuid))
$function$;

CREATE OR REPLACE FUNCTION public.et_upload17_doc_case(p_doc uuid)
 RETURNS uuid
 LANGUAGE sql
 STABLE
AS $function$
  -- upload17: the case of a document, through its section or its folder's section (UPLOAD_CASE_ACCESS_SQL's reading)
  SELECT s."nCaseid"
    FROM "BundleDetail" bd
    LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
    JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
   WHERE bd."nBundledetailid" = p_doc
   LIMIT 1
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_audit_add
-- parameter: nCaseid (required), nUPid (optional), nMasterid (the person; NULL = system), cSource (required),
--   jEvents: [{cAction, nUDid?, nBundledetailid?, jDetails?}, ...]  (1 to 5,000)
--   or a single event at the top level: cAction, nUDid, nBundledetailid, jDetails.
-- jDetails conventions (not enforced): details_applied {nLoadfileid, nRowno, nBlogid, changes: [{field, old, new}]};
--   match_* {nLoadfileid, nRowno, target}; cancelled / expired {cReason}; replaced {nOldBundledetailid, cOldVer};
--   uploaded {cName, nBytes, cSha256}.
-- Answer: msg 1, nAdded  |  msg -1, value = the reason (nothing written).
CREATE OR REPLACE FUNCTION public.et_upload_audit_add(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: audit add (2026-12-17a)
  cActions constant text[] := ARRAY[
    'uploaded', 'paused', 'resumed', 'cancelled', 'expired', 'failed', 'retried', 'skipped', 'replaced', 'kept_both',
    'loadfile_added', 'match_confirmed', 'match_chosen', 'match_rejected', 'import_confirmed', 'details_applied',
    'checksum_mismatch'];
  cSources constant text[] := ARRAY['upload-page', 'processes', 'upload-app', 'cleaner', 'coreapi'];
  maxEvents constant int := 5000;
  vCase uuid; vBatch uuid; vUser uuid; vSource text; jEvents jsonb;
  vBatchCase uuid; vOwner uuid; nAdded int; cRefusal text;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vBatch  := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vUser   := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vSource := NULLIF(btrim(parameter ->> 'cSource'), '');
    jEvents := et_upload17_jsonb(parameter -> 'jEvents');
    IF jEvents IS NULL AND NULLIF(btrim(parameter ->> 'cAction'), '') IS NOT NULL THEN
      jEvents := jsonb_build_array(jsonb_build_object(
        'cAction', parameter ->> 'cAction',
        'nUDid', parameter ->> 'nUDid',
        'nBundledetailid', parameter ->> 'nBundledetailid',
        'jDetails', COALESCE(et_upload17_jsonb(parameter -> 'jDetails'), '{}'::jsonb)));
    END IF;
  EXCEPTION WHEN others THEN
    cRefusal := 'The request is not valid.';
  END;
  IF cRefusal IS NULL AND (vCase IS NULL OR vSource IS NULL OR NOT (vSource = ANY (cSources))
                           OR jEvents IS NULL OR jsonb_typeof(jEvents) <> 'array') THEN
    cRefusal := 'The request is not valid.';
  END IF;
  IF cRefusal IS NULL AND (jsonb_array_length(jEvents) < 1 OR jsonb_array_length(jEvents) > maxEvents) THEN
    cRefusal := format('Send between 1 and %s events at a time.', maxEvents);
  END IF;
  IF cRefusal IS NULL AND NOT EXISTS (SELECT 1 FROM "CaseMaster" c WHERE c."nCaseid" = vCase) THEN
    cRefusal := 'Case not found.';
  END IF;
  IF cRefusal IS NULL AND vUser IS NULL AND vSource NOT IN ('upload-app', 'cleaner') THEN
    cRefusal := 'A person is required for this event.';
  END IF;
  IF cRefusal IS NULL AND vUser IS NOT NULL AND NOT et_upload17_member(vUser, vCase) THEN
    cRefusal := 'Case access required.';
  END IF;
  IF cRefusal IS NULL AND vBatch IS NOT NULL THEN
    SELECT um."nCaseid", um."nUserid" INTO vBatchCase, vOwner FROM "UploadMaster" um WHERE um."nUPid" = vBatch;
    IF vBatchCase IS DISTINCT FROM vCase THEN
      cRefusal := 'This upload is not in this case.';
    END IF;
  END IF;

  CREATE TEMP TABLE IF NOT EXISTS _ua17_ev (o int, act text, udid uuid, doc uuid, det jsonb) ON COMMIT DROP;
  TRUNCATE _ua17_ev;  -- this session's own temp table of this call, never a real table
  IF cRefusal IS NULL THEN
    BEGIN
      INSERT INTO _ua17_ev
      SELECT x.o::int,
             NULLIF(btrim(x.e ->> 'cAction'), ''),
             NULLIF(x.e ->> 'nUDid', '')::uuid,
             NULLIF(x.e ->> 'nBundledetailid', '')::uuid,
             CASE WHEN x.e -> 'jDetails' IS NULL OR jsonb_typeof(x.e -> 'jDetails') = 'null' THEN '{}'::jsonb
                  WHEN jsonb_typeof(x.e -> 'jDetails') = 'string' THEN (x.e ->> 'jDetails')::jsonb
                  ELSE x.e -> 'jDetails' END
        FROM jsonb_array_elements(jEvents) WITH ORDINALITY AS x(e, o);
    EXCEPTION WHEN others THEN
      cRefusal := 'An event of the list is not valid.';
    END;
  END IF;
  IF cRefusal IS NULL THEN
    SELECT format('Event %s: %s', t.o, t.why) INTO cRefusal FROM (
      SELECT e.o, 1 AS k, 'the action is not known.' AS why FROM _ua17_ev e
       WHERE e.act IS NULL OR NOT (e.act = ANY (cActions))
      UNION ALL
      SELECT e.o, 2, 'an expiry is recorded by the system only.' FROM _ua17_ev e
       WHERE e.act = 'expired' AND vUser IS NOT NULL
      UNION ALL
      SELECT e.o, 3, 'the details must be a JSON object.' FROM _ua17_ev e
       WHERE jsonb_typeof(e.det) <> 'object'
      UNION ALL
      SELECT e.o, 4, 'the details are too long.' FROM _ua17_ev e
       WHERE length(e.det::text) > 32000
      UNION ALL
      SELECT e.o, 5, 'the upload file is not in this upload.' FROM _ua17_ev e
       WHERE e.udid IS NOT NULL AND NOT EXISTS (
             SELECT 1 FROM "UploadDetail" ud JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid"
              WHERE ud."nUDid" = e.udid AND um."nCaseid" = vCase AND (vBatch IS NULL OR ud."nUPid" = vBatch))
      UNION ALL
      SELECT e.o, 6, 'the document is not in this case.' FROM _ua17_ev e
       WHERE e.doc IS NOT NULL AND et_upload17_doc_case(e.doc) IS DISTINCT FROM vCase
    ) t ORDER BY t.o, t.k LIMIT 1;
  END IF;
  IF cRefusal IS NOT NULL THEN
    OPEN ref FOR SELECT -1 AS msg, cRefusal AS value;
    RETURN ref;
  END IF;

  INSERT INTO "UploadAudit" ("nCaseid", "nUPid", "nUDid", "nBundledetailid", "nUserid", "nOwnerid", "cSource", "cAction", "jDetails")
  SELECT vCase, COALESCE(vBatch, ud."nUPid"), e.udid, e.doc, vUser, COALESCE(vOwner, um."nUserid", vUser), vSource, e.act, e.det
    FROM _ua17_ev e
    LEFT JOIN "UploadDetail" ud ON ud."nUDid" = e.udid
    LEFT JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid"
   ORDER BY e.o;
  GET DIAGNOSTICS nAdded = ROW_COUNT;
  OPEN ref FOR SELECT 1 AS msg, 'OK' AS value, nAdded AS "nAdded";
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- et_upload_audit_list
-- parameter: cView ('all' | 'case' | 'own', decided by coreapi), nCaseid, nMasterid, and optional filters nUPid,
--   nBundledetailid, cAction; nPage (from 1), nPageSize (1 to 500, default 100). Newest first.
CREATE OR REPLACE FUNCTION public.et_upload_audit_list(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$
DECLARE
  -- upload17: audit list (2026-12-17a)
  vView text; vCase uuid; vMaster uuid; vBatch uuid; vDoc uuid; vAction text; vPage int; vSize int;
BEGIN
  BEGIN
    vCase   := NULLIF(parameter ->> 'nCaseid', '')::uuid;
    vMaster := NULLIF(parameter ->> 'nMasterid', '')::uuid;
    vBatch  := NULLIF(parameter ->> 'nUPid', '')::uuid;
    vDoc    := NULLIF(parameter ->> 'nBundledetailid', '')::uuid;
    vPage   := greatest(COALESCE(NULLIF(parameter ->> 'nPage', '')::int, 1), 1);
    vSize   := least(greatest(COALESCE(NULLIF(parameter ->> 'nPageSize', '')::int, 100), 1), 500);
  EXCEPTION WHEN others THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END;
  vView   := parameter ->> 'cView';
  vAction := NULLIF(btrim(parameter ->> 'cAction'), '');
  IF vView IS NULL OR vView NOT IN ('all', 'case', 'own') THEN
    OPEN ref FOR SELECT -1 AS msg, 'The request is not valid.' AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT 1 AS msg, a."nAuditid", a."nCaseid", a."nUPid", a."nUDid", a."nBundledetailid", a."nUserid",
           CASE WHEN a."nUserid" IS NULL THEN NULL
                ELSE NULLIF(trim(concat_ws(' ', u."cFname", u."cLname")), '') END AS "cUser",
           a."cSource", a."cAction", a."jDetails", a."dCreateDt",
           count(*) OVER ()::int AS "nResultTotal"
      FROM "UploadAudit" a
      LEFT JOIN "UserMaster" u ON u."nUserid" = a."nUserid"
     WHERE CASE vView
             WHEN 'all'  THEN (vCase IS NULL OR a."nCaseid" = vCase)
             WHEN 'case' THEN vCase IS NOT NULL AND a."nCaseid" = vCase
             WHEN 'own'  THEN vCase IS NOT NULL AND vMaster IS NOT NULL AND a."nCaseid" = vCase AND a."nOwnerid" = vMaster
             ELSE false
           END
       AND (vBatch IS NULL OR a."nUPid" = vBatch)
       AND (vDoc IS NULL OR a."nBundledetailid" = vDoc)
       AND (vAction IS NULL OR a."cAction" = vAction)
     ORDER BY a."nAuditid" DESC
     LIMIT vSize OFFSET (vPage - 1) * vSize;
  RETURN ref;
END
$function$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Checks before COMMIT (any failure rolls the whole script back).
DO $c$
BEGIN
  IF (SELECT count(*) FROM pg_trigger t
       WHERE t.tgrelid = 'public."UploadAudit"'::regclass
         AND t.tgname IN ('trg_uploadaudit_no_change', 'trg_uploadaudit_no_truncate') AND t.tgenabled = 'O') <> 2 THEN
    RAISE EXCEPTION 'Check failed: the two append-only triggers of "UploadAudit" are not both in place and enabled.';
  END IF;
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%upload17%'
        AND p.proname IN ('et_upload_audit_add', 'et_upload_audit_list', 'fn_upload_append_only',
                          'et_upload17_jsonb', 'et_upload17_member', 'et_upload17_case_admin', 'et_upload17_doc_case')) <> 7 THEN
    RAISE EXCEPTION 'Check failed: not all 7 functions of this script are in place.';
  END IF;
END
$c$;

COMMIT;
