-- =====================================================================================================================
-- SCENARIO TEST of the 2026-12-17a..d upload drafts. ISOLATED COPY ONLY (database "etabella" in iso-postgres).
-- Everything runs in ONE transaction that ends with ROLLBACK: no row stays. (Identity counters of the new tables
-- advance; that is not data.) Run:
--   docker exec -i iso-postgres psql -U postgres -d etabella -v ON_ERROR_STOP=1 < this file
-- Prints one PASS / FAIL line per check, the totals, then (after the ROLLBACK) read-only counts proving nothing stayed.
-- Expected refusals run inside sub-transactions (PL/pgSQL exception blocks = savepoints), so the run continues.
-- Test data: real case / users / batches of the isolated copy, picked read-only on 2026-12-17 and re-checked below.
-- =====================================================================================================================
\set ON_ERROR_STOP 1
\pset pager off
SET client_min_messages = warning;
SET lock_timeout = '5s';
SET statement_timeout = '120s';

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella' OR NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'et_upload_mark_ended') THEN
    RAISE EXCEPTION 'This scenario runs on the isolated copy "etabella" with 2026-12-17a..d applied only (here: "%").', current_database();
  END IF;
END
$guard$;

CREATE TEMP TABLE _t (n serial PRIMARY KEY, name text NOT NULL, ok boolean NOT NULL, detail text);
CREATE TEMP TABLE _v (k text PRIMARY KEY, v text);

CREATE FUNCTION pg_temp.v(p_k text) RETURNS text LANGUAGE sql STABLE AS $$ SELECT v FROM _v WHERE k = p_k $$;
CREATE FUNCTION pg_temp.sha(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT encode(sha256(convert_to(p, 'UTF8')), 'hex') $$;
CREATE FUNCTION pg_temp.t_ok(p_name text, p_ok boolean, p_detail text) RETURNS boolean LANGUAGE sql AS $$
  INSERT INTO _t (name, ok, detail) VALUES (p_name, COALESCE(p_ok, false), left(p_detail, 300)) RETURNING ok $$;

-- Calls a procedure the way the app does (json parameter + named cursor) and returns its rows as a JSON array.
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

-- Expect msg (1 / -1) and, optionally, a value pattern; p_msg NULL = expect no row at all.
CREATE FUNCTION pg_temp.t_expect(p_name text, p_fn text, p jsonb, p_msg int, p_like text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE res jsonb; m int; val text;
BEGIN
  BEGIN
    res := pg_temp.t_call(p_fn, p);
  EXCEPTION WHEN others THEN
    PERFORM pg_temp.t_ok(p_name, false, 'RAISED ' || SQLSTATE || ': ' || SQLERRM);
    RETURN NULL;
  END;
  m := (res -> 0 ->> 'msg')::int;
  val := res -> 0 ->> 'value';
  PERFORM pg_temp.t_ok(p_name,
    CASE WHEN p_msg IS NULL THEN jsonb_array_length(res) = 0
         ELSE m = p_msg AND (p_like IS NULL OR val ILIKE p_like) END,
    'msg=' || COALESCE(m::text, '-') || ' rows=' || jsonb_array_length(res) || ' value=' || COALESCE(val, ''));
  RETURN res;
END $$;

-- A statement that must be refused (default: by the guard triggers, 42501). If it is not refused it is undone.
CREATE FUNCTION pg_temp.t_refused(p_name text, p_sql text, p_state text DEFAULT '42501') RETURNS void LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE EXCEPTION USING ERRCODE = 'TT001', MESSAGE = 'NOT refused, rows affected ' || n;
  EXCEPTION WHEN others THEN
    PERFORM pg_temp.t_ok(p_name, SQLSTATE <> 'TT001' AND (p_state IS NULL OR SQLSTATE = p_state), SQLSTATE || ': ' || SQLERRM);
  END;
END $$;

-- A statement that must be allowed and touch at least one row; undone afterwards.
CREATE FUNCTION pg_temp.t_allowed(p_name text, p_sql text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE EXCEPTION USING ERRCODE = 'TT002', MESSAGE = 'allowed, rows ' || n;
  EXCEPTION WHEN others THEN
    PERFORM pg_temp.t_ok(p_name, SQLSTATE = 'TT002' AND SQLERRM <> 'allowed, rows 0', SQLSTATE || ': ' || SQLERRM);
  END;
END $$;

CREATE FUNCTION pg_temp.lfrow(n int) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN n = 6
    THEN jsonb_build_object('nRowno', 6, 'jValues', jsonb_build_object('Path', 'Docs/Folder A/', 'Tab', 'A'), 'bFolder', true, 'cPathKey', 'folder a/')
    ELSE jsonb_build_object('nRowno', n, 'jValues', jsonb_build_object('Path', 'Docs/f' || n || '.pdf', 'Title', 'T' || n), 'cPathKey', 'f' || n || '.pdf')
  END $$;

CREATE FUNCTION pg_temp.lfp(p_user text, p_case text, p_batch text, p_name text, p_type text, p_path text, p_rows int)
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('nMasterid', p_user, 'nCaseid', p_case, 'nUPid', p_batch, 'cName', p_name, 'cType', p_type,
           'cSource', 'chosen', 'cPath', p_path, 'nBytes', 1234, 'cSha256', pg_temp.sha(p_name), 'nRows', p_rows,
           'jColumns', jsonb_build_object('Path', 'Path', 'Title', 'Title'), 'cPathPrefix', 'Docs/') $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Test data (isolated copy). owner = non-admin Case Admin of case, uploader of batch (C and F rows) and batch2.
INSERT INTO _v (k, v) VALUES
  ('case',         '1b363140-75eb-44fa-8a5a-9380e5e1ffcd'),
  ('section',      'fc9c739a-1722-416c-8167-1bf06b1fa3c3'),
  ('owner',        '2ed4f038-db09-4b0b-bee4-9a1882ee2d2a'),
  ('batch',        '409b1449-ce54-4d1d-9115-2f39ddd4ef3d'),
  ('batch2',       'c1073387-2a7f-45ea-84eb-3157484265c6'),
  ('case2',        'c6654cc9-92b5-404a-8d46-1a119263b1a2'),
  ('batch_c2',     '24ff03c6-6dd4-4a2f-92c9-3c6a07a0ecbc'),
  ('member',       '6f692206-79bb-4041-93e7-a8ef50e5c3e1'),
  ('nonmember',    '2bf972bf-536c-4305-8f4a-d0ccadcf905f'),
  ('folder',       'e7abf5c8-3685-4d15-84c3-c54564e4019e'),
  ('folder_other', 'a00bad60-9cc1-4f8e-863b-e2301be4c29e'),
  ('xcase',        'cdfc2069-c3d4-40dd-86b2-53381e88d611'),
  ('xbatch',       'bb36efb8-73f9-4282-8aad-fe7f9b21760e'),
  ('xowner',       'b030441c-5ca4-4827-8119-7b242be33d79');

-- five saved files of batch with their documents (documents of this case), udC1..5 / docC1..5
INSERT INTO _v (k, v)
SELECT l.k, l.v
  FROM (SELECT x.ud, x.doc, row_number() OVER (ORDER BY x.ud) AS rn
          FROM (SELECT DISTINCT ON (d."nBundledetailid") d."nUDid"::text AS ud, d."nBundledetailid"::text AS doc
                  FROM "UploadDetail" d
                 WHERE d."nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND d."cStatus" = 'C'
                   AND d."nBundledetailid" IS NOT NULL AND upper(COALESCE(d."cType", '')) <> 'ZIP'
                   AND public.et_upload17_doc_case(d."nBundledetailid") = '1b363140-75eb-44fa-8a5a-9380e5e1ffcd'
                 ORDER BY d."nBundledetailid", d."nUDid") x) s,
       LATERAL (VALUES ('udC' || s.rn, s.ud), ('docC' || s.rn, s.doc)) l(k, v)
 WHERE s.rn <= 5;
-- five unfinished files of batch, udF1..5
INSERT INTO _v (k, v)
SELECT 'udF' || s.rn, s.ud
  FROM (SELECT d."nUDid"::text AS ud, row_number() OVER (ORDER BY d."nUDid") AS rn
          FROM "UploadDetail" d WHERE d."nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND d."cStatus" = 'F') s
 WHERE s.rn <= 5;
-- a saved file + document of batch2 (same case, other upload); its document must not also belong to batch (on the
-- isolated copy 7 documents are shared by both batches, which makes them documents of this upload too)
INSERT INTO _v (k, v)
SELECT l.k, l.v
  FROM (SELECT d."nUDid"::text AS ud, d."nBundledetailid"::text AS doc FROM "UploadDetail" d
         WHERE d."nUPid" = 'c1073387-2a7f-45ea-84eb-3157484265c6' AND d."cStatus" = 'C' AND d."nBundledetailid" IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM "UploadDetail" o WHERE o."nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND o."nBundledetailid" = d."nBundledetailid")
         ORDER BY d."nUDid" LIMIT 1) s,
       LATERAL (VALUES ('udB2', s.ud), ('docB2', s.doc)) l(k, v);
-- a document of case2
INSERT INTO _v (k, v)
SELECT 'docCase2', d."nBundledetailid"::text FROM "UploadDetail" d
 WHERE d."nUPid" = '24ff03c6-6dd4-4a2f-92c9-3c6a07a0ecbc' AND d."nBundledetailid" IS NOT NULL
   AND public.et_upload17_doc_case(d."nBundledetailid") = 'c6654cc9-92b5-404a-8d46-1a119263b1a2'
 ORDER BY d."nUDid" LIMIT 1;
-- xbatch: its 2 unfinished and 2 saved files
INSERT INTO _v (k, v)
SELECT CASE WHEN s.st = 'F' THEN 'xF' ELSE 'xC' END || s.rn, s.ud
  FROM (SELECT d."nUDid"::text AS ud, d."cStatus" AS st, row_number() OVER (PARTITION BY d."cStatus" ORDER BY d."nUDid") AS rn
          FROM "UploadDetail" d WHERE d."nUPid" = 'bb36efb8-73f9-4282-8aad-fe7f9b21760e' AND d."cStatus" IN ('C', 'F')) s
 WHERE s.rn <= 2;
INSERT INTO _v (k, v)
SELECT 'B_F_before', count(*)::text FROM "UploadDetail" WHERE "nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND "cStatus" = 'F'
UNION ALL
SELECT 'B_C_before', count(*)::text FROM "UploadDetail" WHERE "nUPid" = '409b1449-ce54-4d1d-9115-2f39ddd4ef3d' AND "cStatus" = 'C'
UNION ALL
SELECT 'X_C_before', count(*)::text FROM "UploadDetail" WHERE "nUPid" = 'bb36efb8-73f9-4282-8aad-fe7f9b21760e' AND "cStatus" = 'C';

DO $pre$
DECLARE bad text;
BEGIN
  SELECT string_agg(t.what, '; ') INTO bad FROM (
    SELECT 'owner not a member' AS what WHERE NOT public.et_upload17_member(pg_temp.v('owner')::uuid, pg_temp.v('case')::uuid)
    UNION ALL SELECT 'owner is admin' WHERE EXISTS (SELECT 1 FROM "UserMaster" WHERE "nUserid" = pg_temp.v('owner')::uuid AND "isAdmin")
    UNION ALL SELECT 'owner not member of case2' WHERE NOT public.et_upload17_member(pg_temp.v('owner')::uuid, pg_temp.v('case2')::uuid)
    UNION ALL SELECT 'member not a member' WHERE NOT public.et_upload17_member(pg_temp.v('member')::uuid, pg_temp.v('case')::uuid)
    UNION ALL SELECT 'member is Case Admin' WHERE public.et_upload17_case_admin(pg_temp.v('member')::uuid, pg_temp.v('case')::uuid)
    UNION ALL SELECT 'nonmember is a member' WHERE public.et_upload17_member(pg_temp.v('nonmember')::uuid, pg_temp.v('case')::uuid)
    UNION ALL SELECT 'batch not of owner/case' WHERE NOT EXISTS (SELECT 1 FROM "UploadMaster" WHERE "nUPid" = pg_temp.v('batch')::uuid
                AND "nCaseid" = pg_temp.v('case')::uuid AND "nUserid" = pg_temp.v('owner')::uuid AND "nSectionid" = pg_temp.v('section')::uuid)
    UNION ALL SELECT 'batch2 not of owner/case' WHERE NOT EXISTS (SELECT 1 FROM "UploadMaster" WHERE "nUPid" = pg_temp.v('batch2')::uuid
                AND "nCaseid" = pg_temp.v('case')::uuid AND "nUserid" = pg_temp.v('owner')::uuid)
    UNION ALL SELECT 'xbatch not of xowner/xcase' WHERE NOT EXISTS (SELECT 1 FROM "UploadMaster" WHERE "nUPid" = pg_temp.v('xbatch')::uuid
                AND "nCaseid" = pg_temp.v('xcase')::uuid AND "nUserid" = pg_temp.v('xowner')::uuid)
    UNION ALL SELECT 'folder not in section' WHERE NOT EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nBundleid" = pg_temp.v('folder')::uuid AND "nSectionid" = pg_temp.v('section')::uuid)
    UNION ALL SELECT 'folder_other in section' WHERE EXISTS (SELECT 1 FROM "BundleMaster" WHERE "nBundleid" = pg_temp.v('folder_other')::uuid AND "nSectionid" = pg_temp.v('section')::uuid)
    UNION ALL SELECT 'test rows missing' WHERE (SELECT count(*) FROM _v WHERE k ~ '^(udC|docC|udF)[1-5]$' OR k IN ('udB2', 'docB2', 'docCase2', 'xF1', 'xF2', 'xC1', 'xC2')) <> 22
    UNION ALL SELECT 'docB2 also a document of batch' WHERE public.et_upload17_doc_in_batch(pg_temp.v('docB2')::uuid, pg_temp.v('batch')::uuid)
    UNION ALL SELECT 'X or E letters already used' WHERE EXISTS (SELECT 1 FROM "UploadDetail" WHERE "cStatus" IN ('X', 'E'))
    UNION ALL SELECT 'new tables not empty' WHERE EXISTS (SELECT 1 FROM "UploadAudit") OR EXISTS (SELECT 1 FROM "UploadStoredFile")
                OR EXISTS (SELECT 1 FROM "UploadLoadFile")
  ) t;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Test data precondition failed: %', bad;
  END IF;
END
$pre$;

\o /dev/null

-- =====================================================================================================================
-- A. Audit log: et_upload_audit_add
SELECT pg_temp.t_expect('A01 audit add: person events (uploaded + paused) saved', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page',
    'jEvents', jsonb_build_array(
      jsonb_build_object('cAction', 'uploaded', 'nUDid', pg_temp.v('udC1'), 'nBundledetailid', pg_temp.v('docC1'), 'jDetails', jsonb_build_object('cName', 't17.pdf')),
      jsonb_build_object('cAction', 'paused'))), 1, 'OK');
SELECT pg_temp.t_ok('A02 audit add: 2 rows, nUserid and nOwnerid = the uploader',
  (SELECT count(*) = 2 AND bool_and("nUserid" = pg_temp.v('owner')::uuid AND "nOwnerid" = pg_temp.v('owner')::uuid)
     FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('batch')::uuid),
  (SELECT count(*)::text FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('batch')::uuid));
SELECT pg_temp.t_expect('A03 audit add: system event (upload-app, no person, single-event form) saved', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'cSource', 'upload-app', 'cAction', 'failed',
    'nUDid', pg_temp.v('udF1'), 'jDetails', '{"cReason":"test"}'), 1, 'OK');
SELECT pg_temp.t_ok('A04 audit add: system row has no person, owner from the batch',
  (SELECT "nUserid" IS NULL AND "nOwnerid" = pg_temp.v('owner')::uuid AND "jDetails" ->> 'cReason' = 'test'
     FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cAction" = 'failed'), 'jDetails sent as JSON text');
SELECT pg_temp.t_expect('A05 audit add refused: non-member', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('nonmember'), 'cSource', 'upload-page', 'cAction', 'paused'),
  -1, 'Case access required.');
SELECT pg_temp.t_expect('A06 audit add refused: batch of another case', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case2'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page', 'cAction', 'paused'),
  -1, 'This upload is not in this case.');
SELECT pg_temp.t_expect('A07 audit add refused: upload file of another case', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case2'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page', 'cAction', 'uploaded', 'nUDid', pg_temp.v('udC1')),
  -1, '%upload file is not in this upload%');
SELECT pg_temp.t_expect('A08 audit add refused: expired written by a person', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page', 'cAction', 'expired'),
  -1, '%expiry is recorded by the system only%');
SELECT pg_temp.t_expect('A09 audit add refused: page event without a person', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'cSource', 'upload-page', 'cAction', 'paused'),
  -1, 'A person is required for this event.');
SELECT pg_temp.t_expect('A10 audit add refused: unknown action', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page', 'cAction', 'deleted'),
  -1, '%action is not known%');
SELECT pg_temp.t_expect('A11 audit add refused: document of another case', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page',
    'cAction', 'uploaded', 'nBundledetailid', pg_temp.v('docCase2')), -1, '%document is not in this case%');
SELECT pg_temp.t_expect('A12 audit add refused: one bad event refuses the whole list', 'et_upload_audit_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'), 'cSource', 'upload-page',
    'jEvents', jsonb_build_array(jsonb_build_object('cAction', 'resumed'), jsonb_build_object('cAction', 'nope'))), -1, 'Event 2:%');
SELECT pg_temp.t_ok('A13 audit add: refusals wrote nothing (3 rows)',
  (SELECT count(*) = 3 FROM "UploadAudit"), (SELECT count(*)::text FROM "UploadAudit"));

-- B. Audit log: et_upload_audit_list
SELECT pg_temp.t_ok('B01 audit list case view: 3 rows, newest first',
  (r -> 0 ->> 'cAction') = 'failed' AND jsonb_array_length(r) = 3, r::text)
  FROM (SELECT pg_temp.t_expect('B01a audit list case view answers', 'et_upload_audit_list',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), 1) AS r) s;
SELECT pg_temp.t_ok('B02 audit list all view (no case): 3 rows', jsonb_array_length(r) = 3, jsonb_array_length(r)::text)
  FROM (SELECT pg_temp.t_expect('B02a audit list all view answers', 'et_upload_audit_list',
          jsonb_build_object('cView', 'all', 'nUPid', pg_temp.v('batch')), 1) AS r) s;
SELECT pg_temp.t_ok('B03 audit list own view (uploader): 3 rows', jsonb_array_length(r) = 3, jsonb_array_length(r)::text)
  FROM (SELECT pg_temp.t_expect('B03a audit list own view answers', 'et_upload_audit_list',
          jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('owner')), 1) AS r) s;
SELECT pg_temp.t_expect('B04 audit list own view (other member): nothing', 'et_upload_audit_list',
  jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('member')), NULL);
SELECT pg_temp.t_expect('B05 audit list case view of another case: nothing', 'et_upload_audit_list',
  jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case2'), 'nUPid', pg_temp.v('batch')), NULL);
SELECT pg_temp.t_ok('B06 audit list filter by action: 1 paused', jsonb_array_length(r) = 1, jsonb_array_length(r)::text)
  FROM (SELECT pg_temp.t_expect('B06a audit list filter answers', 'et_upload_audit_list',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'cAction', 'paused'), 1) AS r) s;
SELECT pg_temp.t_expect('B07 audit list refused: unknown view', 'et_upload_audit_list',
  jsonb_build_object('cView', 'everything', 'nCaseid', pg_temp.v('case')), -1, 'The request is not valid.');
SELECT pg_temp.t_ok('B08 audit list shows the person''s name, none for system',
  (r -> 0 ->> 'cUser') IS NULL AND (r -> 1 ->> 'cUser') IS NOT NULL, r::text)
  FROM (SELECT pg_temp.t_call('et_upload_audit_list', jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'))) AS r) s;

-- =====================================================================================================================
-- D. Stored files: et_upload_stored_add / et_upload_stored_list
SELECT pg_temp.t_ok('D01 stored add: 4 files (document, document, converted, zip)',
  (r -> 0 ->> 'nAdded')::int = 4 AND (r -> 0 ->> 'nAlready')::int = 0, r::text)
  FROM (SELECT pg_temp.t_expect('D01a stored add answers OK', 'et_upload_stored_add',
          jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
            jsonb_build_object('nUDid', pg_temp.v('udC1'), 'nBundledetailid', pg_temp.v('docC1'), 'cRole', 'document',
              'cPath', 'doc/case' || pg_temp.v('case') || '/t17/a.pdf', 'cVersion', 'v1', 'nBytes', 100, 'cSha256', pg_temp.sha('a')),
            jsonb_build_object('nUDid', pg_temp.v('udC2'), 'nBundledetailid', pg_temp.v('docC2'), 'cRole', 'document',
              'cPath', 'doc/case' || pg_temp.v('case') || '/t17/b.pdf', 'nBytes', 200, 'cSha256', upper(pg_temp.sha('b'))),
            jsonb_build_object('nUDid', pg_temp.v('udC1'), 'nBundledetailid', pg_temp.v('docC4'), 'cRole', 'converted',
              'cPath', 'doc/case' || pg_temp.v('case') || '/t17/a-conv.pdf', 'nBytes', 300, 'cSha256', pg_temp.sha('c')),
            jsonb_build_object('cRole', 'zip', 'cPath', 'doc/case' || pg_temp.v('case') || '/t17/x.zip', 'nBytes', 500, 'cSha256', pg_temp.sha('z')))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('D02 stored add: owner from the batch, SHA-256 stored lower-case',
  (SELECT count(*) = 4 AND bool_and("nOwnerid" = pg_temp.v('owner')::uuid) AND bool_and("cSha256" ~ '^[0-9a-f]{64}$')
     FROM "UploadStoredFile" WHERE "nUPid" = pg_temp.v('batch')::uuid), 'rows of batch');
SELECT pg_temp.t_ok('D03 stored add: repeating identical files is harmless (0 added, 2 already)',
  (r -> 0 ->> 'nAdded')::int = 0 AND (r -> 0 ->> 'nAlready')::int = 2, r::text)
  FROM (SELECT pg_temp.t_expect('D03a stored add repeat answers OK', 'et_upload_stored_add',
          jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
            jsonb_build_object('nUDid', pg_temp.v('udC1'), 'nBundledetailid', pg_temp.v('docC1'), 'cRole', 'document',
              'cPath', 'doc/case' || pg_temp.v('case') || '/t17/a.pdf', 'cVersion', 'v1', 'nBytes', 100, 'cSha256', pg_temp.sha('a')),
            jsonb_build_object('cRole', 'zip', 'cPath', 'doc/case' || pg_temp.v('case') || '/t17/x.zip', 'nBytes', 500, 'cSha256', pg_temp.sha('z')))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_expect('D04 stored add refused: same object, different checksum', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('nUDid', pg_temp.v('udC1'), 'nBundledetailid', pg_temp.v('docC1'), 'cRole', 'document',
      'cPath', 'doc/case' || pg_temp.v('case') || '/t17/a.pdf', 'cVersion', 'v1', 'nBytes', 100, 'cSha256', pg_temp.sha('DIFFERENT')))),
  -1, 'Already recorded with a different checksum%');
SELECT pg_temp.t_ok('D05 stored add: new version of the same path is a new object',
  (r -> 0 ->> 'nAdded')::int = 1, r::text)
  FROM (SELECT pg_temp.t_expect('D05a stored add v2 answers OK', 'et_upload_stored_add',
          jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
            jsonb_build_object('nUDid', pg_temp.v('udC1'), 'nBundledetailid', pg_temp.v('docC1'), 'cRole', 'document',
              'cPath', 'doc/case' || pg_temp.v('case') || '/t17/a.pdf', 'cVersion', 'v2', 'nBytes', 101, 'cSha256', pg_temp.sha('a2')))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_expect('D06 stored add refused: zip role with a document', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('nBundledetailid', pg_temp.v('docC1'), 'cRole', 'zip', 'cPath', 'doc/case' || pg_temp.v('case') || '/t17/y.zip', 'nBytes', 1, 'cSha256', pg_temp.sha('y')))),
  -1, '%ZIP is not a document%');
SELECT pg_temp.t_expect('D07 stored add refused: document role without a document', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('cRole', 'document', 'cPath', 'doc/case' || pg_temp.v('case') || '/t17/n.pdf', 'nBytes', 1, 'cSha256', pg_temp.sha('n')))),
  -1, '%ZIP is not a document%');
SELECT pg_temp.t_expect('D08 stored add refused: batch of another case', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case2'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('cRole', 'zip', 'cPath', 'doc/t17/q.zip', 'nBytes', 1, 'cSha256', pg_temp.sha('q')))),
  -1, 'This upload is not in this case.');
SELECT pg_temp.t_expect('D09 stored add refused: document of another case', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('nBundledetailid', pg_temp.v('docCase2'), 'cRole', 'document', 'cPath', 'doc/t17/o.pdf', 'nBytes', 1, 'cSha256', pg_temp.sha('o')))),
  -1, '%document is not in this case%');
SELECT pg_temp.t_expect('D10 stored add refused: upload file of another upload', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('nUDid', pg_temp.v('udB2'), 'nBundledetailid', pg_temp.v('docB2'), 'cRole', 'document', 'cPath', 'doc/t17/p.pdf', 'nBytes', 1, 'cSha256', pg_temp.sha('p')))),
  -1, '%upload file is not in this upload%');
SELECT pg_temp.t_expect('D11 stored add refused: same object twice in one list with different values', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('cRole', 'zip', 'cPath', 'doc/t17/d.zip', 'nBytes', 1, 'cSha256', pg_temp.sha('d1')),
    jsonb_build_object('cRole', 'zip', 'cPath', 'doc/t17/d.zip', 'nBytes', 1, 'cSha256', pg_temp.sha('d2')))),
  -1, '%listed twice%');
SELECT pg_temp.t_expect('D12 stored add refused: checksum not 64 hex', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('cRole', 'zip', 'cPath', 'doc/t17/e.zip', 'nBytes', 1, 'cSha256', 'abc'))),
  -1, '%SHA-256%');
SELECT pg_temp.t_expect('D13 stored add refused: path with ..', 'et_upload_stored_add',
  jsonb_build_object('nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'jFiles', jsonb_build_array(
    jsonb_build_object('cRole', 'zip', 'cPath', 'doc/../e.zip', 'nBytes', 1, 'cSha256', pg_temp.sha('e')))),
  -1, '%storage path%');
SELECT pg_temp.t_ok('D14 stored add: refusals wrote nothing (5 rows)', (SELECT count(*) = 5 FROM "UploadStoredFile"),
  (SELECT count(*)::text FROM "UploadStoredFile"));
SELECT pg_temp.t_ok('D15 stored list by batch (case view): 5', jsonb_array_length(r) = 5, jsonb_array_length(r)::text)
  FROM (SELECT pg_temp.t_expect('D15a stored list answers', 'et_upload_stored_list',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), 1) AS r) s;
SELECT pg_temp.t_ok('D16 stored list by document: 2 versions of docC1', jsonb_array_length(r) = 2, jsonb_array_length(r)::text)
  FROM (SELECT pg_temp.t_expect('D16a stored list answers', 'et_upload_stored_list',
          jsonb_build_object('cView', 'all', 'nBundledetailid', pg_temp.v('docC1')), 1) AS r) s;
SELECT pg_temp.t_ok('D17 stored list own view (uploader): 5', jsonb_array_length(r) = 5, jsonb_array_length(r)::text)
  FROM (SELECT pg_temp.t_expect('D17a stored list answers', 'et_upload_stored_list',
          jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('owner'), 'nUPid', pg_temp.v('batch')), 1) AS r) s;
SELECT pg_temp.t_expect('D18 stored list own view (other member): nothing', 'et_upload_stored_list',
  jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('member'), 'nUPid', pg_temp.v('batch')), NULL);
SELECT pg_temp.t_expect('D19 stored list refused: no batch and no document', 'et_upload_stored_list',
  jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case')), -1, 'The request is not valid.');

-- =====================================================================================================================
-- E. Load file flow on batch
SELECT pg_temp.t_expect('E01 loadfile add refused: member who did not start the upload', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('member'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta.xlsx', 6),
  -1, 'Only the person who started this upload can give it a load file.');
SELECT pg_temp.t_expect('E02 loadfile add refused: non-member', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('nonmember'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta.xlsx', 6),
  -1, 'Case access required.');
SELECT pg_temp.t_expect('E03 loadfile add refused: stored outside the case folder', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case2') || '/t17/meta.xlsx', 6),
  -1, '%storage path%');
SELECT pg_temp.t_expect('E04 loadfile add refused: path with ..', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/../meta.xlsx', 6),
  -1, '%storage path%');
SELECT pg_temp.t_expect('E05 loadfile add refused: .xls', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xls', 'xls', 'doc/case' || pg_temp.v('case') || '/t17/meta.xls', 6),
  -1, '%must be .xlsx or .csv%');
SELECT pg_temp.t_expect('E06 loadfile add refused: name does not match the type', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.csv', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta.csv', 6),
  -1, '%does not end in .xlsx%');
SELECT pg_temp.t_expect('E07 loadfile add refused: batch of another case', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case2'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case2') || '/t17/meta.xlsx', 6),
  -1, 'This upload is not in this case.');
SELECT pg_temp.t_expect('E08 loadfile add refused: found in a ZIP without its place', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta.xlsx', 6)
    || jsonb_build_object('cSource', 'zip'), -1, '%place of the load file%');
INSERT INTO _v (k, v)
SELECT 'lf1', r -> 0 ->> 'nLoadfileid'
  FROM (SELECT pg_temp.t_expect('E09 loadfile add: version 1 saved', 'et_upload_loadfile_add',
          pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta.xlsx', 6),
          1, 'OK') AS r) s;
INSERT INTO _v (k, v)
SELECT 'lf2', r -> 0 ->> 'nLoadfileid'
  FROM (SELECT pg_temp.t_expect('E10 loadfile add: corrected file saved as version 2', 'et_upload_loadfile_add',
          pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta-2.xlsx', 6),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E11 loadfile add: version 1 superseded, version 2 received',
  (SELECT "cStatus" = 'superseded' AND "dEndDt" IS NOT NULL FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lf1')::uuid)
  AND (SELECT "cStatus" = 'received' AND "nVersion" = 2 AND "nSectionid" = pg_temp.v('section')::uuid AND "nOwnerid" = pg_temp.v('owner')::uuid
         FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid),
  (SELECT string_agg("nVersion" || ':' || "cStatus", ', ' ORDER BY "nVersion") FROM "UploadLoadFile" WHERE "nUPid" = pg_temp.v('batch')::uuid));
SELECT pg_temp.t_ok('E12 loadfile add: 2 audit rows loadfile_added',
  (SELECT count(*) = 2 FROM "UploadAudit" WHERE "cAction" = 'loadfile_added' AND "nUPid" = pg_temp.v('batch')::uuid), 'audit');

-- rows
SELECT pg_temp.t_ok('E13 rows add: rows 1-3 (3 added, not complete)',
  (r -> 0 ->> 'nAdded')::int = 3 AND (r -> 0 ->> 'nReceived')::int = 3 AND (r -> 0 ->> 'bComplete')::boolean = false, r::text)
  FROM (SELECT pg_temp.t_expect('E13a rows add answers OK', 'et_upload_loadfile_rows_add',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
            'jRows', jsonb_build_array(pg_temp.lfrow(1), pg_temp.lfrow(2), pg_temp.lfrow(3))), 1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E14 rows add: sending rows 1-3 again adds nothing',
  (r -> 0 ->> 'nAdded')::int = 0 AND (r -> 0 ->> 'nReceived')::int = 3, r::text)
  FROM (SELECT pg_temp.t_expect('E14a rows add repeat answers OK', 'et_upload_loadfile_rows_add',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
            'jRows', jsonb_build_array(pg_temp.lfrow(1), pg_temp.lfrow(2), pg_temp.lfrow(3))::text), 1, 'OK') AS r) s;
SELECT pg_temp.t_expect('E15 rows add refused: row 2 again with other values', 'et_upload_loadfile_rows_add',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 2, 'jValues', jsonb_build_object('Path', 'changed')))),
  -1, '%already received with other values%');
SELECT pg_temp.t_expect('E16 rows add refused: member who did not start the upload', 'et_upload_loadfile_rows_add',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nLoadfileid', pg_temp.v('lf2'), 'jRows', jsonb_build_array(pg_temp.lfrow(4))),
  -1, 'Only the person who started this upload can add rows%');
SELECT pg_temp.t_expect('E17 match refused: not all rows received yet', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'unmatched'))),
  -1, 'Only 3 of the 6 rows%');
SELECT pg_temp.t_expect('E18 rows add refused: same row number twice in one list', 'et_upload_loadfile_rows_add',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'jRows', jsonb_build_array(pg_temp.lfrow(4), pg_temp.lfrow(4))),
  -1, '%listed twice%');
SELECT pg_temp.t_ok('E19 rows add: rows 4-6 complete the file',
  (r -> 0 ->> 'nAdded')::int = 3 AND (r -> 0 ->> 'nReceived')::int = 6 AND (r -> 0 ->> 'bComplete')::boolean, r::text)
  FROM (SELECT pg_temp.t_expect('E19a rows add answers OK', 'et_upload_loadfile_rows_add',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
            'jRows', jsonb_build_array(pg_temp.lfrow(4), pg_temp.lfrow(5), pg_temp.lfrow(6))), 1, 'OK') AS r) s;
SELECT pg_temp.t_expect('E20 rows add refused: more rows than declared', 'et_upload_loadfile_rows_add',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'jRows', jsonb_build_array(pg_temp.lfrow(7))),
  -1, '%declared 6 rows%');

-- match refusals
SELECT pg_temp.t_expect('E21 match refused: file of another upload (7.6)', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'exact', 'nUDid', pg_temp.v('udB2')))),
  -1, 'Item 1: the file is not in this upload.');
SELECT pg_temp.t_expect('E22 match refused: folder outside the upload''s section', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 6, 'cMatch', 'exact', 'nBundleid', pg_temp.v('folder_other')))),
  -1, '%folder is not in the section%');
SELECT pg_temp.t_expect('E23 match refused: path inside a ZIP on a file that is not a ZIP', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'exact', 'nUDid', pg_temp.v('udC2'), 'cEntryPath', 'in/zip.pdf'))),
  -1, '%the file is not in this upload%');
SELECT pg_temp.t_expect('E24 match refused: exact match without a target', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'exact'))),
  -1, '%needs one file or folder%');
SELECT pg_temp.t_expect('E25 match refused: folder row matched to a file', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 6, 'cMatch', 'exact', 'nUDid', pg_temp.v('udC1')))),
  -1, '%folder row is matched to a file%');
SELECT pg_temp.t_expect('E26 match refused: possible match with one candidate', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 3, 'cMatch', 'ambiguous',
      'jCandidates', jsonb_build_array(jsonb_build_object('nUDid', pg_temp.v('udC3')))))),
  -1, '%at least 2 candidates%');
SELECT pg_temp.t_expect('E27 match refused: candidate from another upload', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 3, 'cMatch', 'ambiguous',
      'jCandidates', jsonb_build_array(jsonb_build_object('nUDid', pg_temp.v('udC3')), jsonb_build_object('nUDid', pg_temp.v('udB2')))))),
  -1, '%candidate is not a file of this upload%');
SELECT pg_temp.t_expect('E28 match refused: unmatched row naming a file', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 5, 'cMatch', 'unmatched', 'nUDid', pg_temp.v('udC5')))),
  -1, '%cannot name a file%');
SELECT pg_temp.t_expect('E29 match refused: last chunk while rows are still unchecked', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'bLast', true,
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'exact', 'nUDid', pg_temp.v('udC1')))),
  -1, '%no match result yet%');
SELECT pg_temp.t_expect('E30 match refused: member who did not start the upload', 'et_upload_loadfile_match',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cMatch', 'exact', 'nUDid', pg_temp.v('udC1')))),
  -1, 'Only the person who started this upload can have its load file checked.');
SELECT pg_temp.t_ok('E31 match: refusals saved nothing', (SELECT count(*) = 0 FROM "UploadLoadFileRow"
  WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid AND "cMatch" IS NOT NULL), 'rows with a match result');

-- match (two chunks)
SELECT pg_temp.t_ok('E32 match chunk 1 (not last): status stays received', (r -> 0 ->> 'cStatus') = 'received', r::text)
  FROM (SELECT pg_temp.t_expect('E32a match chunk 1 answers OK', 'et_upload_loadfile_match',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'bLast', false,
            'jRows', jsonb_build_array(
              jsonb_build_object('nRowno', 1, 'cMatch', 'exact', 'nUDid', pg_temp.v('udC1')),
              jsonb_build_object('nRowno', 2, 'cMatch', 'suggested', 'nUDid', pg_temp.v('udC2')),
              jsonb_build_object('nRowno', 3, 'cMatch', 'ambiguous', 'jCandidates', jsonb_build_array(
                jsonb_build_object('nUDid', pg_temp.v('udC3'), 'cName', 'c3.pdf'), jsonb_build_object('nUDid', pg_temp.v('udC5'), 'cName', 'c5.pdf'))))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E33 match last chunk: status review, counts 2 exact / 2 suggested / 1 possible / 1 unmatched',
  (r -> 0 ->> 'cStatus') = 'review' AND (r -> 0 ->> 'nExact')::int = 2 AND (r -> 0 ->> 'nSuggested')::int = 2
  AND (r -> 0 ->> 'nAmbiguous')::int = 1 AND (r -> 0 ->> 'nUnmatched')::int = 1 AND (r -> 0 ->> 'nNotChecked')::int = 0, r::text)
  FROM (SELECT pg_temp.t_expect('E33a match last chunk answers OK', 'et_upload_loadfile_match',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'bLast', true,
            'jRows', jsonb_build_array(
              jsonb_build_object('nRowno', 4, 'cMatch', 'suggested', 'nUDid', pg_temp.v('udC4')),
              jsonb_build_object('nRowno', 5, 'cMatch', 'unmatched'),
              jsonb_build_object('nRowno', 6, 'cMatch', 'exact', 'nBundleid', pg_temp.v('folder')))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E34 match: decisions auto (exact), pending (suggested, possible), none (unmatched)',
  (SELECT string_agg("nRowno" || ':' || COALESCE("cDecision", 'none'), ',' ORDER BY "nRowno") FROM "UploadLoadFileRow"
    WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid) = '1:auto,2:pending,3:pending,4:pending,5:none,6:auto',
  (SELECT string_agg("nRowno" || ':' || COALESCE("cDecision", 'none'), ',' ORDER BY "nRowno") FROM "UploadLoadFileRow"
    WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid));
SELECT pg_temp.t_expect('E35 applied refused: before the import is confirmed (review)', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'))),
  -1, '%only after the import is confirmed%');

-- decide
SELECT pg_temp.t_expect('E36 decide refused: member who did not start the upload', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 2, 'cDecision', 'confirmed'))),
  -1, 'Only the person who started this upload can review its load file.');
SELECT pg_temp.t_expect('E37 decide refused: confirm a possible match (must choose)', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 3, 'cDecision', 'confirmed'))),
  -1, '%only a suggested match can be confirmed%');
SELECT pg_temp.t_expect('E38 decide refused: confirm an exact match', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 1, 'cDecision', 'confirmed'))),
  -1, '%only a suggested match can be confirmed%');
SELECT pg_temp.t_expect('E39 decide refused: choose a file that is not a candidate', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 3, 'cDecision', 'chosen', 'nUDid', pg_temp.v('udC1')))),
  -1, '%not one of the candidates%');
SELECT pg_temp.t_expect('E40 decide refused: choose on a suggested match', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 2, 'cDecision', 'chosen', 'nUDid', pg_temp.v('udC2')))),
  -1, '%several possible matches%');
SELECT pg_temp.t_expect('E41 decide refused: reject an unmatched row', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 5, 'cDecision', 'rejected'))),
  -1, '%only a suggested or possible match can be decided here%');
SELECT pg_temp.t_expect('E42 decide refused: choose without naming a file', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 3, 'cDecision', 'chosen'))),
  -1, NULL);
SELECT pg_temp.t_expect('E43 decide refused: confirm naming a file', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 2, 'cDecision', 'confirmed', 'nUDid', pg_temp.v('udC2')))),
  -1, '%only a chosen file names a file%');
SELECT pg_temp.t_ok('E44 decide: suggested confirmed, possible chosen, one rejected -> checked',
  (r -> 0 ->> 'cStatus') = 'checked' AND (r -> 0 ->> 'nPending')::int = 0 AND (r -> 0 ->> 'nConfirmed')::int = 1
  AND (r -> 0 ->> 'nChosen')::int = 1 AND (r -> 0 ->> 'nRejected')::int = 1, r::text)
  FROM (SELECT pg_temp.t_expect('E44a decide answers OK', 'et_upload_loadfile_decide',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'cSource', 'upload-page',
            'jRows', jsonb_build_array(
              jsonb_build_object('nRowno', 2, 'cDecision', 'confirmed'),
              jsonb_build_object('nRowno', 3, 'cDecision', 'chosen', 'nUDid', pg_temp.v('udC3')),
              jsonb_build_object('nRowno', 4, 'cDecision', 'rejected'))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E45 decide: row 3 now points at the chosen file, decided by the uploader',
  (SELECT "nUDid" = pg_temp.v('udC3')::uuid AND "nDecisionUserid" = pg_temp.v('owner')::uuid AND "dDecisionDt" IS NOT NULL
     FROM "UploadLoadFileRow" WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid AND "nRowno" = 3), 'row 3');
SELECT pg_temp.t_ok('E46 decide: 3 audit rows match_confirmed / match_chosen / match_rejected',
  (SELECT string_agg("cAction", ',' ORDER BY "cAction") FROM "UploadAudit"
    WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cAction" LIKE 'match_%' AND "nUserid" = pg_temp.v('owner')::uuid)
   = 'match_chosen,match_confirmed,match_rejected',
  (SELECT string_agg("cAction", ',' ORDER BY "cAction") FROM "UploadAudit" WHERE "cAction" LIKE 'match_%'));
SELECT pg_temp.t_expect('E47 applied refused: checked but not yet confirmed', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'))),
  -1, '%only after the import is confirmed%');
SELECT pg_temp.t_ok('E48 confirm import: status confirmed, nothing left unreviewed',
  (r -> 0 ->> 'cStatus') = 'confirmed' AND (r -> 0 ->> 'nNotReviewed')::int = 0, r::text)
  FROM (SELECT pg_temp.t_expect('E48a confirm import answers OK', 'et_upload_loadfile_decide',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'bConfirm', true, 'jRows', '[]'::jsonb),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E49 confirm import: who and when recorded; audit import_confirmed with counts',
  (SELECT "nConfirmUserid" = pg_temp.v('owner')::uuid AND "dConfirmDt" IS NOT NULL FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid)
  AND (SELECT ("jDetails" ->> 'nAuto')::int = 2 AND ("jDetails" ->> 'nConfirmed')::int = 1 AND ("jDetails" ->> 'nChosen')::int = 1
            AND ("jDetails" ->> 'nRejected')::int = 1 AND ("jDetails" ->> 'nUnmatched')::int = 1 AND ("jDetails" ->> 'nConflict')::int = 0
         FROM "UploadAudit" WHERE "cAction" = 'import_confirmed' AND "nUPid" = pg_temp.v('batch')::uuid),
  (SELECT "jDetails"::text FROM "UploadAudit" WHERE "cAction" = 'import_confirmed'));
SELECT pg_temp.t_expect('E50 decide refused after the import is confirmed', 'et_upload_loadfile_decide',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jRows', jsonb_build_array(jsonb_build_object('nRowno', 4, 'cDecision', 'rejected'))),
  -1, '%not waiting for a review%');

-- applied
SELECT pg_temp.t_expect('E51 applied refused: member who did not start the upload', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'))),
  -1, '%only on behalf of the person who started%');
SELECT pg_temp.t_expect('E52 applied refused: rejected row', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 4, 'nBundledetailid', pg_temp.v('docC4'), 'cResult', 'applied'))),
  -1, '%only for an accepted match%');
SELECT pg_temp.t_expect('E53 applied refused: unmatched row (no decision)', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 5, 'nBundledetailid', pg_temp.v('docC5'), 'cResult', 'applied'))),
  -1, '%only for an accepted match%');
SELECT pg_temp.t_expect('E54 applied refused: document of another upload (7.6)', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 2, 'nBundledetailid', pg_temp.v('docB2'), 'cResult', 'applied'))),
  -1, '%not one of this upload%');
SELECT pg_temp.t_expect('E55 applied refused: document of this upload but not of the row''s file', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 2, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'))),
  -1, '%did not come from the file this row was matched to%');
SELECT pg_temp.t_expect('E56 applied refused: document result for a folder row', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 6, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'))),
  -1, '%folder result for a file row%');
SELECT pg_temp.t_expect('E57 applied refused: folder outside the section', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 6, 'nBundleid', pg_temp.v('folder_other'), 'cResult', 'applied'))),
  -1, '%folder is not in the section%');
SELECT pg_temp.t_expect('E58 applied refused: same row and target twice', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(
      jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'),
      jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'failed'))),
  -1, '%listed twice%');
SELECT pg_temp.t_ok('E59 applied: refusals wrote nothing', (SELECT count(*) = 0 FROM "UploadLoadFileApply"), 'apply rows');
SELECT pg_temp.t_ok('E60 applied: 6 results (original + PDF of row 1, D13; folder row), status applying',
  (r -> 0 ->> 'nAdded')::int = 6 AND (r -> 0 ->> 'nAlready')::int = 0 AND (r -> 0 ->> 'cStatus') = 'applying', r::text)
  FROM (SELECT pg_temp.t_expect('E60a applied answers OK', 'et_upload_loadfile_applied',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'bLast', false,
            'jResults', jsonb_build_array(
              jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied',
                'jChanges', jsonb_build_array(jsonb_build_object('field', 'Title', 'old', 'x', 'new', 'T1'))),
              jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC4'), 'cResult', 'applied'),
              jsonb_build_object('nRowno', 2, 'nBundledetailid', pg_temp.v('docC2'), 'cResult', 'applied'),
              jsonb_build_object('nRowno', 3, 'nBundledetailid', pg_temp.v('docC3'), 'cResult', 'unchanged'),
              jsonb_build_object('nRowno', 4, 'nBundledetailid', pg_temp.v('docC4'), 'cResult', 'skipped', 'cMessage', 'rejected by the user'),
              jsonb_build_object('nRowno', 6, 'nBundleid', pg_temp.v('folder'), 'cResult', 'applied'))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E61 applied: repeating the same results adds nothing',
  (r -> 0 ->> 'nAdded')::int = 0 AND (r -> 0 ->> 'nAlready')::int = 6, r::text)
  FROM (SELECT pg_temp.t_expect('E61a applied repeat answers OK', 'et_upload_loadfile_applied',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
            'jResults', jsonb_build_array(
              jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC1'), 'cResult', 'applied'),
              jsonb_build_object('nRowno', 1, 'nBundledetailid', pg_temp.v('docC4'), 'cResult', 'applied'),
              jsonb_build_object('nRowno', 2, 'nBundledetailid', pg_temp.v('docC2'), 'cResult', 'applied'),
              jsonb_build_object('nRowno', 3, 'nBundledetailid', pg_temp.v('docC3'), 'cResult', 'unchanged'),
              jsonb_build_object('nRowno', 4, 'nBundledetailid', pg_temp.v('docC4'), 'cResult', 'skipped'),
              jsonb_build_object('nRowno', 6, 'nBundleid', pg_temp.v('folder'), 'cResult', 'applied'))),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E62 applied last call: status done',
  (r -> 0 ->> 'cStatus') = 'done', r::text)
  FROM (SELECT pg_temp.t_expect('E62a applied last answers OK', 'et_upload_loadfile_applied',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'), 'bLast', true, 'jResults', '[]'::jsonb),
          1, 'OK') AS r) s;
SELECT pg_temp.t_ok('E63 applied: 4 audit rows details_applied, old -> new kept for row 1',
  (SELECT count(*) = 4 FROM "UploadAudit" WHERE "cAction" = 'details_applied' AND "nUPid" = pg_temp.v('batch')::uuid)
  AND EXISTS (SELECT 1 FROM "UploadAudit" WHERE "cAction" = 'details_applied' AND "nBundledetailid" = pg_temp.v('docC1')::uuid
                AND "jDetails" -> 'changes' -> 0 ->> 'new' = 'T1'),
  (SELECT count(*)::text FROM "UploadAudit" WHERE "cAction" = 'details_applied'));
SELECT pg_temp.t_expect('E64 applied refused after done', 'et_upload_loadfile_applied',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nLoadfileid', pg_temp.v('lf2'),
    'jResults', jsonb_build_array(jsonb_build_object('nRowno', 2, 'nBundledetailid', pg_temp.v('docC2'), 'cResult', 'applied'))),
  -1, '%only after the import is confirmed%');
SELECT pg_temp.t_expect('E65 loadfile add refused once details were used', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'meta.xlsx', 'xlsx', 'doc/case' || pg_temp.v('case') || '/t17/meta-3.xlsx', 6),
  -1, '%already used%');

-- get / rows
SELECT pg_temp.t_ok('E66 get by id (case view): done, version 2, 6 rows, counts by match / decision / result',
  (r -> 0 ->> 'cStatus') = 'done' AND (r -> 0 ->> 'nVersion')::int = 2 AND (r -> 0 ->> 'nReceived')::int = 6
  AND (r -> 0 -> 'jMatch' ->> 'exact')::int = 2 AND (r -> 0 -> 'jDecision' ->> 'auto')::int = 2
  AND (r -> 0 -> 'jApplied' ->> 'applied')::int = 4 AND (r -> 0 -> 'jApplied' ->> 'unchanged')::int = 1
  AND (r -> 0 -> 'jApplied' ->> 'skipped')::int = 1 AND (r -> 0 ->> 'cPath') LIKE 'doc/case%/t17/meta-2.xlsx', r::text)
  FROM (SELECT pg_temp.t_expect('E66a get answers', 'et_upload_loadfile_get',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nLoadfileid', pg_temp.v('lf2')), 1) AS r) s;
SELECT pg_temp.t_ok('E67 get by batch (all view): newest version', (r -> 0 ->> 'nVersion')::int = 2, r::text)
  FROM (SELECT pg_temp.t_expect('E67a get answers', 'et_upload_loadfile_get',
          jsonb_build_object('cView', 'all', 'nUPid', pg_temp.v('batch')), 1) AS r) s;
SELECT pg_temp.t_expect('E68 get own view (uploader): 1 row', 'et_upload_loadfile_get',
  jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('owner'), 'nUPid', pg_temp.v('batch')), 1);
SELECT pg_temp.t_expect('E69 get own view (other member): nothing (no download key)', 'et_upload_loadfile_get',
  jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('member'), 'nUPid', pg_temp.v('batch')), NULL);
SELECT pg_temp.t_expect('E70 get case view of another case: nothing', 'et_upload_loadfile_get',
  jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case2'), 'nLoadfileid', pg_temp.v('lf2')), NULL);
SELECT pg_temp.t_expect('E71 get refused: no id', 'et_upload_loadfile_get',
  jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case')), -1, 'The request is not valid.');
SELECT pg_temp.t_ok('E72 rows (case view): 6 rows; row 1 has 2 results (original + PDF)',
  jsonb_array_length(r) = 6 AND jsonb_array_length(r -> 0 -> 'jResults') = 2 AND (r -> 0 ->> 'nResultTotal')::int = 6, left(r::text, 250))
  FROM (SELECT pg_temp.t_expect('E72a rows answers', 'et_upload_loadfile_rows',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nLoadfileid', pg_temp.v('lf2')), 1) AS r) s;
SELECT pg_temp.t_ok('E73 rows filter possible match: row 3, chosen file', jsonb_array_length(r) = 1
  AND (r -> 0 ->> 'nUDid') = pg_temp.v('udC3') AND (r -> 0 ->> 'cDecision') = 'chosen', left(r::text, 250))
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_rows',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nLoadfileid', pg_temp.v('lf2'), 'cMatch', 'ambiguous')) AS r) s;
SELECT pg_temp.t_ok('E74 rows filter result applied: rows 1, 2, 6',
  (SELECT string_agg(e ->> 'nRowno', ',') FROM jsonb_array_elements(r) e) = '1,2,6', left(r::text, 250))
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_rows',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nLoadfileid', pg_temp.v('lf2'), 'cResult', 'applied')) AS r) s;
SELECT pg_temp.t_ok('E75 rows filter decision none: row 5', jsonb_array_length(r) = 1 AND (r -> 0 ->> 'nRowno')::int = 5, left(r::text, 250))
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_rows',
          jsonb_build_object('cView', 'case', 'nCaseid', pg_temp.v('case'), 'nLoadfileid', pg_temp.v('lf2'), 'cDecision', 'none')) AS r) s;
SELECT pg_temp.t_expect('E76 rows refused: own view of a non-member', 'et_upload_loadfile_rows',
  jsonb_build_object('cView', 'own', 'nCaseid', pg_temp.v('case'), 'nMasterid', pg_temp.v('nonmember'), 'nLoadfileid', pg_temp.v('lf2')),
  -1, 'Load file not found.');

-- =====================================================================================================================
-- F. Cancel / expire: et_upload_mark_ended
INSERT INTO _v (k, v)
SELECT 'lfx', r -> 0 ->> 'nLoadfileid'
  FROM (SELECT pg_temp.t_expect('F01 loadfile add on xbatch (open load file to be ended)', 'et_upload_loadfile_add',
          pg_temp.lfp(pg_temp.v('xowner'), pg_temp.v('xcase'), pg_temp.v('xbatch'), 'x.xlsx', 'xlsx', 'doc/case' || pg_temp.v('xcase') || '/t17/x.xlsx', 1),
          1, 'OK') AS r) s;
SELECT pg_temp.t_expect('F02 cancel refused: non-member', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('nonmember'),
    'cSource', 'upload-page', 'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'Only the person who started this upload, a Case Admin or an administrator can cancel it.');
SELECT pg_temp.t_expect('F03 cancel refused: member who is not the uploader nor a Case Admin', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('member'),
    'cSource', 'processes', 'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'Only the person who started this upload, a Case Admin or an administrator can cancel it.');
SELECT pg_temp.t_expect('F04 cancel refused: no person', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'cSource', 'upload-page',
    'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'A person is required to cancel an upload.');
SELECT pg_temp.t_expect('F05 expire refused: by a person', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'expired', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'),
    'cSource', 'cleaner', 'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'An upload expires by the cleaner only.');
SELECT pg_temp.t_expect('F06 expire refused: not from the cleaner', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'expired', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'cSource', 'upload-app',
    'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'An upload expires by the cleaner only.');
SELECT pg_temp.t_expect('F07 refused: unknown end', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'deleted', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'),
    'cSource', 'upload-page', 'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'The request is not valid.');
SELECT pg_temp.t_expect('F08 cancel refused: batch of another case', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case2'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'),
    'cSource', 'upload-page', 'jUDids', jsonb_build_array(pg_temp.v('udF1'))),
  -1, 'This upload is not in this case.');
SELECT pg_temp.t_expect('F09 cancel refused: a file of another upload in the list (nothing changed)', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'),
    'cSource', 'upload-page', 'jUDids', jsonb_build_array(pg_temp.v('udF1'), pg_temp.v('udB2'))),
  -1, '%not in this upload. Nothing was changed.');
SELECT pg_temp.t_expect('F10 cancel refused: empty list', 'et_upload_mark_ended',
  jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'),
    'cSource', 'upload-page', 'jUDids', '[]'::jsonb),
  -1, 'Send between 1%');
SELECT pg_temp.t_ok('F11 refusals changed nothing (batch F count, no X / E)',
  (SELECT count(*) FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cStatus" = 'F') = pg_temp.v('B_F_before')::bigint
  AND NOT EXISTS (SELECT 1 FROM "UploadDetail" WHERE "cStatus" IN ('X', 'E')), 'F=' || pg_temp.v('B_F_before'));

-- cancel by the uploader on xbatch (2 F + 2 C listed)
SELECT pg_temp.t_ok('F12 cancel by uploader (xbatch): 2 marked, 2 already saved left alone',
  (r -> 0 ->> 'nMarked')::int = 2 AND (r -> 0 ->> 'nSaved')::int = 2 AND (r -> 0 ->> 'nAlready')::int = 0, r::text)
  FROM (SELECT pg_temp.t_expect('F12a cancel answers OK', 'et_upload_mark_ended',
          jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('xcase'), 'nUPid', pg_temp.v('xbatch'), 'nMasterid', pg_temp.v('xowner'),
            'cSource', 'upload-page', 'cReason', 'scenario test',
            'jUDids', jsonb_build_array(pg_temp.v('xF1'), pg_temp.v('xF2'), pg_temp.v('xC1'), pg_temp.v('xC2'))),
          1, NULL) AS r) s;
SELECT pg_temp.t_ok('F13 cancel: only the F rows became X; C rows untouched',
  (SELECT string_agg("cStatus", ',' ORDER BY "nUDid") FROM "UploadDetail" WHERE "nUDid" IN (pg_temp.v('xF1')::uuid, pg_temp.v('xF2')::uuid)) = 'X,X'
  AND (SELECT string_agg("cStatus", ',') FROM "UploadDetail" WHERE "nUDid" IN (pg_temp.v('xC1')::uuid, pg_temp.v('xC2')::uuid)) = 'C,C'
  AND (SELECT count(*) FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('xbatch')::uuid AND "cStatus" = 'C') = pg_temp.v('X_C_before')::bigint,
  (SELECT string_agg("cStatus" || '=' || n, ',') FROM (SELECT "cStatus", count(*) n FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('xbatch')::uuid GROUP BY 1) z));
SELECT pg_temp.t_ok('F14 cancel: 2 file audit rows (F -> X, reason) + 1 batch row',
  (SELECT count(*) = 2 AND bool_and("jDetails" ->> 'cFrom' = 'F' AND "jDetails" ->> 'cTo' = 'X' AND "jDetails" ->> 'cReason' = 'scenario test'
                                    AND "nUserid" = pg_temp.v('xowner')::uuid)
     FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('xbatch')::uuid AND "cAction" = 'cancelled' AND "nUDid" IS NOT NULL)
  AND (SELECT count(*) = 1 AND bool_and(("jDetails" ->> 'nMarked')::int = 2 AND ("jDetails" ->> 'nSaved')::int = 2)
         FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('xbatch')::uuid AND "cAction" = 'cancelled' AND "jDetails" ->> 'scope' = 'batch'),
  (SELECT count(*)::text FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('xbatch')::uuid AND "cAction" = 'cancelled'));
SELECT pg_temp.t_ok('F15 cancel: the open load file of the batch ended (cancelled)',
  (SELECT "cStatus" = 'cancelled' AND "dEndDt" IS NOT NULL FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lfx')::uuid),
  (SELECT "cStatus" FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lfx')::uuid));
SELECT pg_temp.t_expect('F16 loadfile add refused after cancel', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('xowner'), pg_temp.v('xcase'), pg_temp.v('xbatch'), 'x.xlsx', 'xlsx', 'doc/case' || pg_temp.v('xcase') || '/t17/x2.xlsx', 1),
  -1, '%cancelled or has expired%');
SELECT pg_temp.t_ok('F17 cancel again: nothing marked, 2 already ended',
  (r -> 0 ->> 'nMarked')::int = 0 AND (r -> 0 ->> 'nAlready')::int = 2, r::text)
  FROM (SELECT pg_temp.t_expect('F17a cancel again answers OK', 'et_upload_mark_ended',
          jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('xcase'), 'nUPid', pg_temp.v('xbatch'), 'nMasterid', pg_temp.v('xowner'),
            'cSource', 'processes', 'jUDids', jsonb_build_array(pg_temp.v('xF1'), pg_temp.v('xF2'))),
          1, NULL) AS r) s;

-- cancel by the uploader (non-admin, Case Admin) on batch: 3 F + 2 C listed; the done load file stays done
SELECT pg_temp.t_ok('F18 cancel by uploader (batch): 3 marked, 2 saved left alone',
  (r -> 0 ->> 'nMarked')::int = 3 AND (r -> 0 ->> 'nSaved')::int = 2, r::text)
  FROM (SELECT pg_temp.t_expect('F18a cancel answers OK', 'et_upload_mark_ended',
          jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('owner'),
            'cSource', 'upload-page',
            'jUDids', jsonb_build_array(pg_temp.v('udF1'), pg_temp.v('udF2'), pg_temp.v('udF3'), pg_temp.v('udC1'), pg_temp.v('udC2'))),
          1, NULL) AS r) s;
SELECT pg_temp.t_ok('F19 batch: X 3, F before-3, C unchanged; done load file stays done',
  (SELECT count(*) FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cStatus" = 'X') = 3
  AND (SELECT count(*) FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cStatus" = 'F') = pg_temp.v('B_F_before')::bigint - 3
  AND (SELECT count(*) FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cStatus" = 'C') = pg_temp.v('B_C_before')::bigint
  AND (SELECT "cStatus" = 'done' FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lf2')::uuid)
  AND (SELECT "cStatus" = 'superseded' FROM "UploadLoadFile" WHERE "nLoadfileid" = pg_temp.v('lf1')::uuid),
  (SELECT string_agg("cStatus" || '=' || n, ',') FROM (SELECT "cStatus", count(*) n FROM "UploadDetail" WHERE "nUPid" = pg_temp.v('batch')::uuid GROUP BY 1) z));
SELECT pg_temp.t_ok('F20 expire by the cleaner: 2 marked E, 1 already cancelled',
  (r -> 0 ->> 'nMarked')::int = 2 AND (r -> 0 ->> 'nAlready')::int = 1, r::text)
  FROM (SELECT pg_temp.t_expect('F20a expire answers OK', 'et_upload_mark_ended',
          jsonb_build_object('cEnd', 'expired', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'cSource', 'cleaner',
            'cReason', '7 days without activity',
            'jUDids', jsonb_build_array(pg_temp.v('udF4'), pg_temp.v('udF5'), pg_temp.v('udF1'))::text),
          1, NULL) AS r) s;
SELECT pg_temp.t_ok('F21 expire: rows E, audit without a person from the cleaner',
  (SELECT string_agg("cStatus", ',') FROM "UploadDetail" WHERE "nUDid" IN (pg_temp.v('udF4')::uuid, pg_temp.v('udF5')::uuid)) = 'E,E'
  AND (SELECT "cStatus" FROM "UploadDetail" WHERE "nUDid" = pg_temp.v('udF1')::uuid) = 'X'
  AND (SELECT count(*) = 3 AND bool_and("nUserid" IS NULL AND "cSource" = 'cleaner' AND "nOwnerid" = pg_temp.v('owner')::uuid)
         FROM "UploadAudit" WHERE "nUPid" = pg_temp.v('batch')::uuid AND "cAction" = 'expired'),
  (SELECT count(*)::text FROM "UploadAudit" WHERE "cAction" = 'expired'));
SELECT pg_temp.t_ok('F22 global administrator may cancel another person''s upload (nothing left to mark)',
  (r -> 0 ->> 'nMarked')::int = 0 AND (r -> 0 ->> 'nAlready')::int = 1, r::text)
  FROM (SELECT pg_temp.t_expect('F22a admin cancel answers OK', 'et_upload_mark_ended',
          jsonb_build_object('cEnd', 'cancelled', 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nMasterid', pg_temp.v('xowner'),
            'cSource', 'processes', 'jUDids', jsonb_build_array(pg_temp.v('udF5'))),
          1, NULL) AS r) s;
SELECT pg_temp.t_ok('F23 no document, folder or batch row was touched by cancel / expire',
  (SELECT count(*) FROM "UploadDetail" WHERE "cStatus" IN ('X', 'E')) = 7, 'X/E rows in this transaction = 2 + 3 + 2');

-- =====================================================================================================================
-- G. Guards: UPDATE / DELETE / TRUNCATE refused (rows exist in all five tables now)
SELECT pg_temp.t_ok('G00 every new table has rows to test against',
  (SELECT count(*) FROM "UploadAudit") > 0 AND (SELECT count(*) FROM "UploadStoredFile") > 0 AND (SELECT count(*) FROM "UploadLoadFile") > 0
  AND (SELECT count(*) FROM "UploadLoadFileRow") > 0 AND (SELECT count(*) FROM "UploadLoadFileApply") > 0,
  (SELECT count(*) FROM "UploadAudit") || '/' || (SELECT count(*) FROM "UploadStoredFile") || '/' || (SELECT count(*) FROM "UploadLoadFile")
  || '/' || (SELECT count(*) FROM "UploadLoadFileRow") || '/' || (SELECT count(*) FROM "UploadLoadFileApply"));
SELECT pg_temp.t_refused('G01 UploadAudit UPDATE refused', $s$UPDATE "UploadAudit" SET "cAction" = 'paused'$s$);
SELECT pg_temp.t_refused('G02 UploadAudit DELETE refused', $s$DELETE FROM "UploadAudit"$s$);
SELECT pg_temp.t_refused('G03 UploadAudit TRUNCATE refused', $s$TRUNCATE "UploadAudit"$s$);
SELECT pg_temp.t_refused('G04 UploadStoredFile UPDATE refused', $s$UPDATE "UploadStoredFile" SET "nBytes" = 0$s$);
SELECT pg_temp.t_refused('G05 UploadStoredFile DELETE refused', $s$DELETE FROM "UploadStoredFile"$s$);
SELECT pg_temp.t_refused('G06 UploadStoredFile TRUNCATE refused', $s$TRUNCATE "UploadStoredFile"$s$);
SELECT pg_temp.t_refused('G07 UploadLoadFile UPDATE of the file identity (cName) refused', $s$UPDATE "UploadLoadFile" SET "cName" = 'x.xlsx'$s$);
SELECT pg_temp.t_refused('G08 UploadLoadFile UPDATE of the checksum refused', $s$UPDATE "UploadLoadFile" SET "cSha256" = repeat('0', 64)$s$);
SELECT pg_temp.t_allowed('G09 UploadLoadFile UPDATE of the status allowed (procedures need it)', $s$UPDATE "UploadLoadFile" SET "dUpdateDt" = clock_timestamp()$s$);
SELECT pg_temp.t_refused('G10 UploadLoadFile DELETE refused', $s$DELETE FROM "UploadLoadFile"$s$);
SELECT pg_temp.t_refused('G11 UploadLoadFile TRUNCATE alone refused (foreign key)', $s$TRUNCATE "UploadLoadFile"$s$, '0A000');
SELECT pg_temp.t_refused('G12 TRUNCATE of the three load-file tables together refused (trigger)',
  $s$TRUNCATE "UploadLoadFile", "UploadLoadFileRow", "UploadLoadFileApply"$s$);
SELECT pg_temp.t_refused('G13 UploadLoadFileRow UPDATE of raw values refused', $s$UPDATE "UploadLoadFileRow" SET "jValues" = '{}'$s$);
SELECT pg_temp.t_refused('G14 UploadLoadFileRow UPDATE of the row number refused', $s$UPDATE "UploadLoadFileRow" SET "nRowno" = "nRowno" + 100$s$);
SELECT pg_temp.t_allowed('G15 UploadLoadFileRow UPDATE of the decision allowed', $s$UPDATE "UploadLoadFileRow" SET "dDecisionDt" = clock_timestamp()$s$);
SELECT pg_temp.t_refused('G16 UploadLoadFileRow DELETE refused', $s$DELETE FROM "UploadLoadFileRow"$s$);
SELECT pg_temp.t_refused('G17 UploadLoadFileRow + Apply TRUNCATE refused (trigger)', $s$TRUNCATE "UploadLoadFileRow", "UploadLoadFileApply"$s$);
SELECT pg_temp.t_refused('G18 UploadLoadFileApply UPDATE refused', $s$UPDATE "UploadLoadFileApply" SET "cMessage" = 'x'$s$);
SELECT pg_temp.t_refused('G19 UploadLoadFileApply DELETE refused', $s$DELETE FROM "UploadLoadFileApply"$s$);
SELECT pg_temp.t_refused('G20 UploadLoadFileApply TRUNCATE refused', $s$TRUNCATE "UploadLoadFileApply"$s$);
SELECT pg_temp.t_ok('G21 guards: every row still there after the refused statements',
  (SELECT count(*) FROM "UploadLoadFileRow") = 6 + 0 AND (SELECT count(*) FROM "UploadLoadFileApply") = 6
  AND (SELECT count(*) FROM "UploadStoredFile") = 5,
  (SELECT count(*) FROM "UploadAudit") || ' audit rows');

\o
-- =====================================================================================================================
SELECT n AS "#", CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM _t ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed, count(*) AS checks FROM _t;

ROLLBACK;

-- After the ROLLBACK (read-only): nothing stayed.
SELECT 'after rollback' AS "check",
       (SELECT count(*) FROM "UploadAudit") AS audit, (SELECT count(*) FROM "UploadStoredFile") AS stored,
       (SELECT count(*) FROM "UploadLoadFile") AS load_files, (SELECT count(*) FROM "UploadLoadFileRow") AS lf_rows,
       (SELECT count(*) FROM "UploadLoadFileApply") AS lf_results,
       (SELECT count(*) FROM "UploadDetail" WHERE "cStatus" IN ('X', 'E')) AS x_or_e_rows;
SELECT 'batch ' || "nUPid" AS batch, "cStatus", count(*) FROM "UploadDetail"
 WHERE "nUPid" IN ('409b1449-ce54-4d1d-9115-2f39ddd4ef3d', 'bb36efb8-73f9-4282-8aad-fe7f9b21760e') GROUP BY 1, 2 ORDER BY 1, 2;
SELECT count(*) AS upload17_functions FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND prosrc LIKE '%upload17%';
