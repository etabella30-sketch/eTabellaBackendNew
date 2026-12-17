-- =====================================================================================================================
-- ROLLBACK-SCRIPTS TEST of the 2026-12-17a..d upload drafts. ISOLATED COPY ONLY (database "etabella" in iso-postgres).
-- Generated 2026-12-17 from the four _rollback.sql files (their own BEGIN; / COMMIT; lines removed), in the order
-- d, c, b, a, all inside ONE outer transaction that ends with ROLLBACK. Regenerate if a rollback file changes.
-- Before the rollbacks one row is written to each new table (through the procedures) to prove rows are kept.
-- Run: docker exec -i iso-postgres psql -U postgres -d etabella -v ON_ERROR_STOP=1 < this file
-- =====================================================================================================================
\set ON_ERROR_STOP 1
\pset pager off
SET lock_timeout = '5s';
SET statement_timeout = '120s';

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella' THEN
    RAISE EXCEPTION 'This test runs on the isolated copy "etabella" only (here: "%").', current_database();
  END IF;
END
$guard$;

SET LOCAL client_min_messages = warning;
CREATE TEMP TABLE _t (n serial PRIMARY KEY, name text NOT NULL, ok boolean NOT NULL, detail text);
CREATE TEMP TABLE _seed (k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.t_ok(p_name text, p_ok boolean, p_detail text) RETURNS boolean LANGUAGE sql AS $$
  INSERT INTO _t (name, ok, detail) VALUES (p_name, COALESCE(p_ok, false), left(p_detail, 300)) RETURNING ok $$;
CREATE FUNCTION pg_temp.t_call(p_fn text, p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE c refcursor; r record; res jsonb := '[]'::jsonb;
BEGIN
  c := 'tc' || replace(gen_random_uuid()::text, '-', '');
  EXECUTE format('SELECT public.%I($1::json, $2::refcursor)', p_fn) USING p, c;
  LOOP
    FETCH c INTO r;
    EXIT WHEN NOT FOUND;
    res := res || jsonb_build_array(to_jsonb(r));
  END LOOP;
  CLOSE c;
  RETURN res;
END $$;
CREATE FUNCTION pg_temp.s(p_k text) RETURNS text LANGUAGE sql STABLE AS $$ SELECT v FROM _seed WHERE k = p_k $$;
CREATE FUNCTION pg_temp.sha(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT encode(sha256(convert_to(p, 'UTF8')), 'hex') $$;
CREATE FUNCTION pg_temp.t_refused(p_name text, p_sql text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE EXCEPTION USING ERRCODE = 'TT001', MESSAGE = 'NOT refused, rows affected ' || n;
  EXCEPTION WHEN others THEN
    PERFORM pg_temp.t_ok(p_name, SQLSTATE = '42501', SQLSTATE || ': ' || SQLERRM);
  END;
END $$;

-- test data: uploader (non-admin Case Admin), case, batch with saved and unfinished files (as the scenario test)
INSERT INTO _seed (k, v) VALUES
  ('case',  '1b363140-75eb-44fa-8a5a-9380e5e1ffcd'),
  ('owner', '2ed4f038-db09-4b0b-bee4-9a1882ee2d2a'),
  ('batch', '409b1449-ce54-4d1d-9115-2f39ddd4ef3d');
INSERT INTO _seed (k, v)
SELECT l.k, l.v
  FROM (SELECT d."nUDid"::text AS ud, d."nBundledetailid"::text AS doc FROM "UploadDetail" d
         WHERE d."nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND d."cStatus" = 'C' AND d."nBundledetailid" IS NOT NULL
           AND upper(COALESCE(d."cType", '')) <> 'ZIP'
           AND public.et_upload17_doc_case(d."nBundledetailid") = '1b363140-75eb-44fa-8a5a-9380e5e1ffcd'
         ORDER BY d."nUDid" LIMIT 1) x,
       LATERAL (VALUES ('udC', x.ud), ('docC', x.doc)) l(k, v);
INSERT INTO _seed (k, v)
SELECT 'udF', d."nUDid"::text FROM "UploadDetail" d
 WHERE d."nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND d."cStatus" = 'F' ORDER BY d."nUDid" LIMIT 1;

-- one row in each new table, one upload row marked X, all through the procedures
SELECT pg_temp.t_ok('S01 seed: audit event', (r -> 0 ->> 'msg')::int = 1, r::text)
  FROM (SELECT pg_temp.t_call('et_upload_audit_add', jsonb_build_object('nCaseid', pg_temp.s('case'), 'nUPid', pg_temp.s('batch'),
          'nMasterid', pg_temp.s('owner'), 'cSource', 'upload-page', 'cAction', 'paused')) AS r) z;
SELECT pg_temp.t_ok('S02 seed: stored file', (r -> 0 ->> 'msg')::int = 1, r::text)
  FROM (SELECT pg_temp.t_call('et_upload_stored_add', jsonb_build_object('nCaseid', pg_temp.s('case'), 'nUPid', pg_temp.s('batch'),
          'jFiles', jsonb_build_array(jsonb_build_object('nUDid', pg_temp.s('udC'), 'nBundledetailid', pg_temp.s('docC'), 'cRole', 'document',
            'cPath', 'doc/case' || pg_temp.s('case') || '/t17rb/a.pdf', 'nBytes', 1, 'cSha256', pg_temp.sha('a'))))) AS r) z;
INSERT INTO _seed (k, v)
SELECT 'lf', r -> 0 ->> 'nLoadfileid'
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_add', jsonb_build_object('nMasterid', pg_temp.s('owner'), 'nCaseid', pg_temp.s('case'),
          'nUPid', pg_temp.s('batch'), 'cName', 'rb.csv', 'cType', 'csv', 'cSource', 'chosen',
          'cPath', 'doc/case' || pg_temp.s('case') || '/t17rb/rb.csv', 'nBytes', 10, 'cSha256', pg_temp.sha('rb'), 'nRows', 1)) AS r) z;
SELECT pg_temp.t_ok('S03 seed: load file', pg_temp.s('lf') IS NOT NULL, pg_temp.s('lf'));
SELECT pg_temp.t_ok('S04 seed: load file row', (r -> 0 ->> 'msg')::int = 1, r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_rows_add', jsonb_build_object('nMasterid', pg_temp.s('owner'), 'nLoadfileid', pg_temp.s('lf'),
          'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'jValues', jsonb_build_object('Path', 'a.pdf'))))) AS r) z;
SELECT pg_temp.t_ok('S05 seed: match', (r -> 0 ->> 'cStatus') = 'checked', r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_match', jsonb_build_object('nMasterid', pg_temp.s('owner'), 'nLoadfileid', pg_temp.s('lf'),
          'bLast', true, 'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'exact', 'nUDid', pg_temp.s('udC'))))) AS r) z;
SELECT pg_temp.t_ok('S06 seed: confirm import', (r -> 0 ->> 'cStatus') = 'confirmed', r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_decide', jsonb_build_object('nMasterid', pg_temp.s('owner'), 'nLoadfileid', pg_temp.s('lf'),
          'bConfirm', true, 'jRows', '[]'::jsonb)) AS r) z;
SELECT pg_temp.t_ok('S07 seed: details applied', (r -> 0 ->> 'nAdded')::int = 1, r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_applied', jsonb_build_object('nMasterid', pg_temp.s('owner'), 'nLoadfileid', pg_temp.s('lf'),
          'jResults', jsonb_build_array(jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.s('docC'), 'cResult', 'applied')))) AS r) z;
SELECT pg_temp.t_ok('S08 seed: one upload row cancelled (X)', (r -> 0 ->> 'nMarked')::int = 1, r::text)
  FROM (SELECT pg_temp.t_call('et_upload_mark_ended', jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.s('case'), 'nUPid', pg_temp.s('batch'),
          'nMasterid', pg_temp.s('owner'), 'cSource', 'upload-page', 'jUDids', jsonb_build_array(pg_temp.s('udF')))) AS r) z;
CREATE TEMP TABLE _counts AS
SELECT (SELECT count(*) FROM "UploadAudit") AS audit, (SELECT count(*) FROM "UploadStoredFile") AS stored,
       (SELECT count(*) FROM "UploadLoadFile") AS lf, (SELECT count(*) FROM "UploadLoadFileRow") AS lfrow,
       (SELECT count(*) FROM "UploadLoadFileApply") AS lfapply,
       (SELECT count(*) FROM "UploadDetail" WHERE "cStatus" = 'X') AS x_rows;
SELECT pg_temp.t_ok('S09 seed: rows in all five tables + 1 X row before the rollbacks',
  audit > 0 AND stored > 0 AND lf > 0 AND lfrow > 0 AND lfapply > 0 AND x_rows = 1, row_to_json(c)::text) FROM _counts c;
SET LOCAL client_min_messages = notice;

-- ===================================== the four rollback scripts, d -> c -> b -> a =====================================

-- ---------------- dev_etabella_tech_uuid_2026-12-17d_upload_cancel_expire_rollback.sql (its BEGIN; / COMMIT; removed) ----------------
-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17d_upload_cancel_expire.sql. DRAFT 2026-12-17, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops et_upload_mark_ended. After it the app can no longer mark upload files cancelled or expired.
-- Rows ALREADY marked X (cancelled) or E (expired) stay marked: putting them back to 'F' would overwrite data and would
-- make finished, cancelled uploads look unfinished (the cleaner has already removed their temporary parts). Each was
-- recorded in "UploadAudit" (cFrom 'F' -> cTo 'X' / 'E'), so a restore is possible later as its own approved step.
-- This script changes no row; it only reports how many rows carry the letters.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

DO $info$
DECLARE nX int; nE int;
BEGIN
  SELECT count(*) FILTER (WHERE "cStatus" = 'X'), count(*) FILTER (WHERE "cStatus" = 'E') INTO nX, nE FROM public."UploadDetail";
  RAISE NOTICE 'Upload rows marked cancelled (X): %, expired (E): %. They are left as they are.', nX, nE;
END
$info$;

-- (BEGIN; removed: runs inside the outer transaction)

DROP FUNCTION IF EXISTS public.et_upload_mark_ended(json, refcursor);

-- (COMMIT; removed: runs inside the outer transaction)

-- ---------------- dev_etabella_tech_uuid_2026-12-17c_upload_load_file_rollback.sql (its BEGIN; / COMMIT; removed) ----------------
-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17c_upload_load_file.sql. DRAFT 2026-12-17, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops the 7 et_upload_loadfile_* procedures and the helper et_upload17_doc_in_batch. After it the app can no longer
-- store, check, review or apply load files.
-- KEPT on purpose: the tables "UploadLoadFile", "UploadLoadFileRow", "UploadLoadFileApply" with every row, their guard
-- triggers and fn_upload_keep_columns (which the triggers need). They hold the record of what was applied to which
-- document (G4, G6); removing them needs its own approval as a destructive operation. Re-applying the migration keeps
-- the rows. The load files themselves stay in the bucket.
-- Refuses to run while et_upload_mark_ended (2026-12-17d) exists: roll back d first.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_mark_ended') THEN
    RAISE EXCEPTION 'et_upload_mark_ended (2026-12-17d) still exists. Roll it back first.';
  END IF;
END
$guard$;

-- (BEGIN; removed: runs inside the outer transaction)

DROP FUNCTION IF EXISTS public.et_upload_loadfile_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_rows_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_match(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_decide(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_applied(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_get(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_loadfile_rows(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload17_doc_in_batch(uuid, uuid);
-- NOT dropped: the three load-file tables and their rows, their six guard triggers, public.fn_upload_keep_columns().

-- (COMMIT; removed: runs inside the outer transaction)

-- ---------------- dev_etabella_tech_uuid_2026-12-17b_upload_stored_file_sha256_rollback.sql (its BEGIN; / COMMIT; removed) ----------------
-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17b_upload_stored_file_sha256.sql. DRAFT 2026-12-17, NOT APPLIED
-- anywhere. Needs the owner's yes like the migration itself.
--
-- Drops et_upload_stored_add and et_upload_stored_list. After it the upload app can no longer record checksums.
-- KEPT on purpose: the table "UploadStoredFile" with every row and its two guard triggers (integrity records of stored
-- files; removing them needs its own approval as a destructive operation). Re-applying the migration keeps the rows.
-- Refuses to run while the procedures of 2026-12-17c (load file) exist: they read this table. Roll back c first.
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('et_upload_loadfile_applied', 'et_upload_mark_ended')) THEN
    RAISE EXCEPTION 'The procedures of 2026-12-17c/d still exist. Roll those back first (d, then c).';
  END IF;
END
$guard$;

-- (BEGIN; removed: runs inside the outer transaction)

DROP FUNCTION IF EXISTS public.et_upload_stored_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_stored_list(json, refcursor);
-- NOT dropped: public."UploadStoredFile" (table and rows), trg_uploadstoredfile_no_change, trg_uploadstoredfile_no_truncate.

-- (COMMIT; removed: runs inside the outer transaction)

-- ---------------- dev_etabella_tech_uuid_2026-12-17a_upload_audit_log_rollback.sql (its BEGIN; / COMMIT; removed) ----------------
-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-17a_upload_audit_log.sql. DRAFT 2026-12-17, NOT APPLIED anywhere.
-- Needs the owner's yes like the migration itself.
--
-- Drops the procedures et_upload_audit_add and et_upload_audit_list and the helpers et_upload17_* (read-only
-- functions; dropping them loses no data). After it the app can no longer write or read the upload log.
-- KEPT on purpose: the table "UploadAudit" with every row, its two guard triggers and fn_upload_append_only (which the
-- triggers need). An audit log is never deleted (G4); removing the table needs its own approval as a destructive
-- operation. Re-applying the migration later finds the table and keeps its rows.
-- Refuses to run while the procedures of 2026-12-17b/c/d exist: roll those back first (d, then c, then b).
-- =====================================================================================================================

DO $guard$
BEGIN
  IF current_database() NOT IN ('etabella_tech_uuid', 'etabella_rg', 'etabella') THEN
    RAISE EXCEPTION 'This script is for the eTabella 3.0 database (etabella_tech_uuid); it refuses to run on "%".', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
               AND p.proname IN ('et_upload_stored_add', 'et_upload_stored_list', 'et_upload_loadfile_add',
                                 'et_upload_loadfile_rows_add', 'et_upload_loadfile_match', 'et_upload_loadfile_decide',
                                 'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows',
                                 'et_upload_mark_ended')) THEN
    RAISE EXCEPTION 'The procedures of 2026-12-17b/c/d still exist. Roll those back first (d, then c, then b).';
  END IF;
END
$guard$;

-- (BEGIN; removed: runs inside the outer transaction)

DROP FUNCTION IF EXISTS public.et_upload_audit_add(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload_audit_list(json, refcursor);
DROP FUNCTION IF EXISTS public.et_upload17_doc_case(uuid);
DROP FUNCTION IF EXISTS public.et_upload17_case_admin(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_upload17_member(uuid, uuid);
DROP FUNCTION IF EXISTS public.et_upload17_jsonb(json);
-- NOT dropped: public."UploadAudit" (table and rows), trg_uploadaudit_no_change, trg_uploadaudit_no_truncate,
-- public.fn_upload_append_only().

-- (COMMIT; removed: runs inside the outer transaction)

-- ===================================== checks inside the transaction =====================================
SET LOCAL client_min_messages = warning;
SELECT pg_temp.t_ok('R01 the 17 procedures / helpers are gone',
  (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN (
     'et_upload_mark_ended', 'et_upload_loadfile_add', 'et_upload_loadfile_rows_add', 'et_upload_loadfile_match',
     'et_upload_loadfile_decide', 'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows',
     'et_upload17_doc_in_batch', 'et_upload_stored_add', 'et_upload_stored_list', 'et_upload_audit_add', 'et_upload_audit_list',
     'et_upload17_doc_case', 'et_upload17_case_admin', 'et_upload17_member', 'et_upload17_jsonb')) = 0,
  (SELECT COALESCE(string_agg(proname, ', '), 'none left') FROM pg_proc WHERE pronamespace = 'public'::regnamespace
     AND prosrc LIKE '%upload17%' AND proname NOT IN ('fn_upload_append_only', 'fn_upload_keep_columns')));
SELECT pg_temp.t_ok('R02 the 2 guard trigger functions are kept',
  (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace
     AND proname IN ('fn_upload_append_only', 'fn_upload_keep_columns') AND prosrc LIKE '%upload17%') = 2, 'fn_upload_append_only, fn_upload_keep_columns');
SELECT pg_temp.t_ok('R03 the 5 tables are kept',
  (SELECT count(*) FROM unnest(ARRAY['UploadAudit', 'UploadStoredFile', 'UploadLoadFile', 'UploadLoadFileRow', 'UploadLoadFileApply']) n
    WHERE to_regclass(format('public.%I', n)) IS NOT NULL) = 5, '5 tables');
SELECT pg_temp.t_ok('R04 the 10 guard triggers are kept and enabled',
  (SELECT count(*) FROM pg_trigger WHERE tgenabled = 'O' AND tgname IN (
     'trg_uploadaudit_no_change', 'trg_uploadaudit_no_truncate', 'trg_uploadstoredfile_no_change', 'trg_uploadstoredfile_no_truncate',
     'trg_uploadloadfile_keep', 'trg_uploadloadfile_no_truncate', 'trg_uploadloadfilerow_keep', 'trg_uploadloadfilerow_no_truncate',
     'trg_uploadloadfileapply_no_change', 'trg_uploadloadfileapply_no_truncate')) = 10, '10 triggers');
SELECT pg_temp.t_ok('R05 every row is kept (same counts as before the rollbacks), the X row stays X',
  b.audit = (SELECT count(*) FROM "UploadAudit") AND b.stored = (SELECT count(*) FROM "UploadStoredFile")
  AND b.lf = (SELECT count(*) FROM "UploadLoadFile") AND b.lfrow = (SELECT count(*) FROM "UploadLoadFileRow")
  AND b.lfapply = (SELECT count(*) FROM "UploadLoadFileApply")
  AND (SELECT "cStatus" FROM "UploadDetail" WHERE "nUDid" = pg_temp.s('udF')::uuid) = 'X',
  row_to_json(b)::text) FROM _counts b;
SELECT pg_temp.t_refused('R06 after the rollbacks the audit log is still append-only (UPDATE refused)', $s$UPDATE "UploadAudit" SET "cAction" = 'resumed'$s$);
SELECT pg_temp.t_refused('R07 after the rollbacks load-file raw values still cannot change', $s$UPDATE "UploadLoadFileRow" SET "jValues" = '{}'$s$);

SELECT n AS "#", CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM _t ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed, count(*) AS checks FROM _t;

ROLLBACK;

-- ===================================== after the ROLLBACK (read-only): everything is back =====================================
SELECT 'after rollback' AS "check",
  (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN (
     'et_upload_mark_ended', 'et_upload_loadfile_add', 'et_upload_loadfile_rows_add', 'et_upload_loadfile_match',
     'et_upload_loadfile_decide', 'et_upload_loadfile_applied', 'et_upload_loadfile_get', 'et_upload_loadfile_rows',
     'et_upload17_doc_in_batch', 'et_upload_stored_add', 'et_upload_stored_list', 'et_upload_audit_add', 'et_upload_audit_list',
     'et_upload17_doc_case', 'et_upload17_case_admin', 'et_upload17_member', 'et_upload17_jsonb')) AS procedures_17,
  (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND prosrc LIKE '%upload17%') AS upload17_functions_19,
  (SELECT count(*) FROM "UploadAudit") AS audit, (SELECT count(*) FROM "UploadStoredFile") AS stored,
  (SELECT count(*) FROM "UploadLoadFile") AS load_files, (SELECT count(*) FROM "UploadLoadFileRow") AS lf_rows,
  (SELECT count(*) FROM "UploadLoadFileApply") AS lf_results,
  (SELECT count(*) FROM "UploadDetail" WHERE "cStatus" IN ('X', 'E')) AS x_or_e_rows;
