-- =====================================================================================================================
-- TEST of dev_etabella_tech_uuid_2026-12-18a_upload_loadfile_original.sql. ISOLATED COPY ONLY (database "etabella" in
-- iso-postgres), with 2026-12-17a..c and 18a applied. Everything runs in ONE transaction that ends with ROLLBACK: no row
-- stays (identity counters advance; that is not data). The bucket is never touched: the keys here are only text. Run:
--   docker exec -i iso-postgres psql -U postgres -d etabella -v ON_ERROR_STOP=1 < this file
-- Prints one PASS / FAIL line per check, the totals, then (after the ROLLBACK) read-only counts proving nothing stayed.
-- Expected refusals run inside sub-transactions (PL/pgSQL exception blocks = savepoints), so the run continues.
-- Test data: picked read-only from the copy below (a batch with no load file yet whose starter is a non-admin member,
-- a Case Admin, a plain member and a non-member of its case, a Super Admin, another case).
-- =====================================================================================================================
\set ON_ERROR_STOP 1
\pset pager off
SET client_min_messages = warning;
SET lock_timeout = '5s';
SET statement_timeout = '120s';

BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella' OR NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'et_upload_loadfile_original_add') THEN
    RAISE EXCEPTION 'This test runs on the isolated copy "etabella" with 2026-12-18a applied only (here: "%").', current_database();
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

-- A fresh key of the form the app builds: cases/<case>/uploads/<batch>/load-file/<random uuid v4>.<type>
CREATE FUNCTION pg_temp.key(p_case text, p_batch text, p_type text) RETURNS text LANGUAGE sql VOLATILE AS $$
  SELECT 'cases/' || p_case || '/uploads/' || p_batch || '/load-file/' || gen_random_uuid()::text || '.' || p_type $$;

-- Parameter of et_upload_loadfile_original_add.
CREATE FUNCTION pg_temp.op(p_user text, p_case text, p_batch text, p_name text, p_type text, p_bytes bigint, p_sha text, p_key text)
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('nMasterid', p_user, 'nCaseid', p_case, 'nUPid', p_batch, 'cName', p_name, 'cType', p_type,
           'nBytes', p_bytes, 'cSha256', p_sha, 'cKey', p_key) $$;

-- Parameter of et_upload_loadfile_add (17c) for the load file the original belongs to.
CREATE FUNCTION pg_temp.lfp(p_user text, p_case text, p_batch text, p_name text, p_type text, p_bytes bigint, p_sha text)
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('nMasterid', p_user, 'nCaseid', p_case, 'nUPid', p_batch, 'cName', p_name, 'cType', p_type,
           'cSource', 'chosen', 'cPath', 'doc/case' || p_case || '/loadfiles/' || p_batch || '/load-file.' || p_type,
           'cVersion', 'not-stored', 'nBytes', p_bytes, 'cSha256', p_sha, 'nRows', 2,
           'jColumns', jsonb_build_object('Path', 'Path', 'Tab', 'Tab'), 'cPathPrefix', '') $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Test data (read-only picks). batch: no load file yet, started by an active non-admin member of its case, and the case
-- has a non-admin Case Admin, a plain member (not Case Admin) and someone who is not a member.
INSERT INTO _v (k, v)
SELECT l.k, l.v
  FROM (SELECT um."nUPid"::text AS batch, um."nCaseid"::text AS "case", um."nUserid"::text AS owner
          FROM "UploadMaster" um
          JOIN "UserMaster" u ON u."nUserid" = um."nUserid" AND u."cStatus" = 'A' AND u."isAdmin" IS NOT TRUE
         WHERE um."nCaseid" IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM "UploadLoadFile" l WHERE l."nUPid" = um."nUPid")
           AND public.et_upload17_member(um."nUserid", um."nCaseid")
           AND EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" m ON m."nUserid" = tr."nUserid" AND m."cStatus" = 'A'
                        WHERE tr."nCaseid" = um."nCaseid" AND tr."cStatus" = 'A' AND m."isAdmin" IS NOT TRUE
                          AND public.et_upload17_case_admin(tr."nUserid", um."nCaseid"))
           AND EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" m ON m."nUserid" = tr."nUserid" AND m."cStatus" = 'A'
                        WHERE tr."nCaseid" = um."nCaseid" AND tr."cStatus" = 'A' AND tr."nUserid" <> um."nUserid"
                          AND public.et_upload17_member(tr."nUserid", um."nCaseid")
                          AND NOT public.et_upload17_case_admin(tr."nUserid", um."nCaseid"))
         ORDER BY um."nUPid" LIMIT 1) s,
       LATERAL (VALUES ('batch', s.batch), ('case', s."case"), ('owner', s.owner)) l(k, v);

INSERT INTO _v (k, v)
SELECT 'caseadmin', tr."nUserid"::text FROM "TeamRelation" tr JOIN "UserMaster" m ON m."nUserid" = tr."nUserid" AND m."cStatus" = 'A'
 WHERE tr."nCaseid" = pg_temp.v('case')::uuid AND tr."cStatus" = 'A' AND m."isAdmin" IS NOT TRUE
   AND public.et_upload17_case_admin(tr."nUserid", tr."nCaseid")
 ORDER BY (tr."nUserid"::text = pg_temp.v('owner')), tr."nUserid" LIMIT 1;
INSERT INTO _v (k, v)
SELECT 'member', tr."nUserid"::text FROM "TeamRelation" tr JOIN "UserMaster" m ON m."nUserid" = tr."nUserid" AND m."cStatus" = 'A'
 WHERE tr."nCaseid" = pg_temp.v('case')::uuid AND tr."cStatus" = 'A' AND tr."nUserid"::text <> pg_temp.v('owner')
   AND public.et_upload17_member(tr."nUserid", tr."nCaseid") AND NOT public.et_upload17_case_admin(tr."nUserid", tr."nCaseid")
 ORDER BY tr."nUserid" LIMIT 1;
INSERT INTO _v (k, v)
SELECT 'nonmember', u."nUserid"::text FROM "UserMaster" u
 WHERE u."cStatus" = 'A' AND u."isAdmin" IS NOT TRUE AND NOT public.et_upload17_member(u."nUserid", pg_temp.v('case')::uuid)
 ORDER BY u."nUserid" LIMIT 1;
INSERT INTO _v (k, v)
SELECT 'superadmin', u."nUserid"::text FROM "UserMaster" u WHERE u."cStatus" = 'A' AND u."isAdmin" = true
 ORDER BY u."nUserid" LIMIT 1;
INSERT INTO _v (k, v)
SELECT 'case2', c."nCaseid"::text FROM (SELECT DISTINCT um."nCaseid" FROM "UploadMaster" um
                                         WHERE um."nCaseid" IS NOT NULL AND um."nCaseid"::text <> pg_temp.v('case')) c
 ORDER BY c."nCaseid" LIMIT 1;
INSERT INTO _v (k, v) VALUES
  ('sha',   pg_temp.sha('t18a original Index.xlsx')),
  ('sha2',  pg_temp.sha('t18a second original Index.csv')),
  ('audit_before', (SELECT count(*)::text FROM "UploadAudit")),
  ('orig_before',  (SELECT count(*)::text FROM "UploadLoadFileOriginal"));

DO $pre$
DECLARE bad text;
BEGIN
  SELECT string_agg(t.what, '; ') INTO bad FROM (
    SELECT 'no batch found' AS what WHERE pg_temp.v('batch') IS NULL
    UNION ALL SELECT 'no Case Admin' WHERE pg_temp.v('caseadmin') IS NULL
    UNION ALL SELECT 'no plain member' WHERE pg_temp.v('member') IS NULL
    UNION ALL SELECT 'no non-member' WHERE pg_temp.v('nonmember') IS NULL
    UNION ALL SELECT 'no Super Admin' WHERE pg_temp.v('superadmin') IS NULL
    UNION ALL SELECT 'no second case' WHERE pg_temp.v('case2') IS NULL
    UNION ALL SELECT 'member is Case Admin' WHERE public.et_upload17_case_admin(pg_temp.v('member')::uuid, pg_temp.v('case')::uuid)
    UNION ALL SELECT 'nonmember is a member' WHERE public.et_upload17_member(pg_temp.v('nonmember')::uuid, pg_temp.v('case')::uuid)
  ) t;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'Test data precondition failed: %', bad;
  END IF;
END
$pre$;

-- =====================================================================================================================
-- A. Keeping an original (et_upload_loadfile_original_add)
SELECT pg_temp.t_expect('A01 add refused: a member who did not start the upload', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('member'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, 'Only the person who started this upload can give its original load file.');
SELECT pg_temp.t_expect('A02 add refused: not a member of the case', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('nonmember'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, 'Case access required.');
SELECT pg_temp.t_expect('A03 add refused: no load file of the upload has this content yet', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%load file must be sent first%');

-- the load file of the batch (17c), as the page sends it at Start
INSERT INTO _v (k, v)
SELECT 'loadfile', r -> 0 ->> 'nLoadfileid'
  FROM (SELECT pg_temp.t_expect('A04 the load file of the upload is added (17c)', 'et_upload_loadfile_add',
          pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha')), 1) AS r) s;

SELECT pg_temp.t_expect('A05 add refused: key in another case''s folder', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case2'), pg_temp.v('batch'), 'xlsx')),
  -1, '%storage key%');
SELECT pg_temp.t_expect('A06 add refused: key with ..', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             'cases/' || pg_temp.v('case') || '/uploads/' || pg_temp.v('batch') || '/load-file/../../x.xlsx'),
  -1, '%storage key%');
SELECT pg_temp.t_expect('A07 add refused: key without a random uuid name', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             'cases/' || pg_temp.v('case') || '/uploads/' || pg_temp.v('batch') || '/load-file/Index.xlsx'),
  -1, '%storage key%');
SELECT pg_temp.t_expect('A08 add refused: key of another type', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'csv')),
  -1, '%storage key%');
SELECT pg_temp.t_expect('A09 add refused: .xls', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xls', 'xls', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xls')),
  -1, '%must be .xlsx or .csv%');
SELECT pg_temp.t_expect('A10 add refused: name with a folder (path traversal)', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), '../../Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%name%not valid%');
SELECT pg_temp.t_expect('A11 add refused: name that does not end in the type', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.csv', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%does not end in .xlsx%');
SELECT pg_temp.t_expect('A12 add refused: larger than 25 MB', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 26214401, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%25 MB%');
SELECT pg_temp.t_expect('A13 add refused: SHA-256 not 64 hex', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, 'abc',
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%SHA-256%');
SELECT pg_temp.t_expect('A14 add refused: content of no load file of the upload (other SHA-256)', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha2'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%load file must be sent first%');
SELECT pg_temp.t_expect('A15 add refused: the upload is not in this case', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('superadmin'), pg_temp.v('case2'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case2'), pg_temp.v('batch'), 'xlsx')),
  -1, NULL);
SELECT pg_temp.t_ok('A16 add: refusals wrote nothing', (SELECT count(*) FROM "UploadLoadFileOriginal") = pg_temp.v('orig_before')::bigint,
  (SELECT count(*)::text FROM "UploadLoadFileOriginal"));

INSERT INTO _v (k, v) VALUES ('key1', pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx'));
INSERT INTO _v (k, v)
SELECT 'orig1', r -> 0 ->> 'nOriginalid'
  FROM (SELECT pg_temp.t_expect('A17 add: the starter keeps the original (new row, pending, the proposed key)', 'et_upload_loadfile_original_add',
          pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'), pg_temp.v('key1')),
          1) AS r) s;
SELECT pg_temp.t_ok('A18 add: answer is bNew, pending, with the proposed key and the load file',
  x."cStatus" = 'pending' AND x."cKey" = pg_temp.v('key1') AND x."nLoadfileid"::text = pg_temp.v('loadfile')
  AND x."cSha256" = pg_temp.v('sha') AND x."nBytes" = 1234 AND x."nUploaderid"::text = pg_temp.v('owner') AND x."cName" = 'Index.xlsx'
  AND x."dStoredDt" IS NULL,
  row_to_json(x)::text)
  FROM "UploadLoadFileOriginal" x WHERE x."nOriginalid"::text = pg_temp.v('orig1');
SELECT pg_temp.t_ok('A19 add again (retry, another proposed key): the same row and ITS key, nothing new',
  (r -> 0 ->> 'msg') = '1' AND (r -> 0 ->> 'bNew') = 'false' AND (r -> 0 ->> 'cKey') = pg_temp.v('key1')
  AND (r -> 0 ->> 'nOriginalid') = pg_temp.v('orig1')
  AND (SELECT count(*) FROM "UploadLoadFileOriginal" WHERE "nUPid"::text = pg_temp.v('batch')) = 1,
  r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_original_add',
          pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 1234, pg_temp.v('sha'),
                     pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx'))) AS r) s;
SELECT pg_temp.t_expect('A20 add refused: same SHA-256 with another size', 'et_upload_loadfile_original_add',
  pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.xlsx', 'xlsx', 999, pg_temp.v('sha'),
             pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx')),
  -1, '%another size or type%');

-- =====================================================================================================================
-- B. Stored in the bucket (et_upload_loadfile_original_stored)
SELECT pg_temp.t_expect('B01 stored refused: another user', 'et_upload_loadfile_original_stored',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nOriginalid', pg_temp.v('orig1'), 'nBytes', 1234), -1, 'Only the person%');
SELECT pg_temp.t_expect('B02 stored refused: the object has another size', 'et_upload_loadfile_original_stored',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nOriginalid', pg_temp.v('orig1'), 'nBytes', 1000), -1, '%size%');
SELECT pg_temp.t_expect('B03 stored refused: unknown original', 'et_upload_loadfile_original_stored',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nOriginalid', gen_random_uuid(), 'nBytes', 1234), -1, 'Original load file not found.');
SELECT pg_temp.t_expect('B04 open before stored: not found (a pending original is never served)', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('caseadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), -1, 'Original load file not found.');
SELECT pg_temp.t_expect('B05 stored: the starter marks it stored', 'et_upload_loadfile_original_stored',
  jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nOriginalid', pg_temp.v('orig1'), 'nBytes', 1234, 'cVersion', '"etag-t18a"'), 1);
SELECT pg_temp.t_ok('B06 stored: status stored, time set, version kept, identity unchanged',
  x."cStatus" = 'stored' AND x."dStoredDt" IS NOT NULL AND x."cVersion" = '"etag-t18a"' AND x."cKey" = pg_temp.v('key1'),
  row_to_json(x)::text)
  FROM "UploadLoadFileOriginal" x WHERE x."nOriginalid"::text = pg_temp.v('orig1');
SELECT pg_temp.t_ok('B07 stored again (retry): bAlready, still one audit row',
  (r -> 0 ->> 'msg') = '1' AND (r -> 0 ->> 'bAlready') = 'true'
  AND (SELECT count(*) FROM "UploadAudit" a WHERE a."cAction" = 'loadfile_original_stored' AND a."jDetails" ->> 'nOriginalid' = pg_temp.v('orig1')) = 1,
  r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_original_stored',
          jsonb_build_object('nMasterid', pg_temp.v('owner'), 'nOriginalid', pg_temp.v('orig1'), 'nBytes', 1234)) AS r) s;
SELECT pg_temp.t_ok('B08 the audit row names the batch, the uploader and the SHA-256, never the key',
  a."nUPid"::text = pg_temp.v('batch') AND a."nUserid"::text = pg_temp.v('owner') AND a."cSource" = 'upload-page'
  AND a."jDetails" ->> 'cSha256' = pg_temp.v('sha') AND position('cases/' IN a."jDetails"::text) = 0
  AND position(pg_temp.v('key1') IN a."jDetails"::text) = 0,
  a."jDetails"::text)
  FROM "UploadAudit" a WHERE a."cAction" = 'loadfile_original_stored' AND a."jDetails" ->> 'nOriginalid' = pg_temp.v('orig1');

-- =====================================================================================================================
-- C. List (Case Admin of the case or Super Admin; never the key)
SELECT pg_temp.t_expect('C01 list refused: a plain member', 'et_upload_loadfile_original_list',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), -1, 'Only a Case Admin%');
SELECT pg_temp.t_expect('C02 list refused: not a member', 'et_upload_loadfile_original_list',
  jsonb_build_object('nMasterid', pg_temp.v('nonmember'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), -1, 'Only a Case Admin%');
SELECT pg_temp.t_ok('C03 list by the Case Admin: the stored original, without its key',
  jsonb_array_length(r) = 1 AND (r -> 0 ->> 'nOriginalid') = pg_temp.v('orig1') AND NOT (r -> 0 ? 'cKey')
  AND (r -> 0 ->> 'cName') = 'Index.xlsx' AND (r -> 0 ->> 'cSha256') = pg_temp.v('sha') AND position('cases/' IN r::text) = 0,
  r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_original_list',
          jsonb_build_object('nMasterid', pg_temp.v('caseadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'))) AS r) s;
SELECT pg_temp.t_ok('C04 list by a Super Admin: the stored original',
  jsonb_array_length(r) = 1 AND (r -> 0 ->> 'nOriginalid') = pg_temp.v('orig1'), r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_original_list',
          jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'))) AS r) s;
SELECT pg_temp.t_expect('C05 list with another case and this batch: nothing (case and batch must match)', 'et_upload_loadfile_original_list',
  jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case2'), 'nUPid', pg_temp.v('batch')), NULL);

-- =====================================================================================================================
-- D. Open for download (Case Admin of the case or Super Admin; audit, no key in it)
SELECT pg_temp.t_expect('D01 open refused: a plain member', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), -1, 'Only a Case Admin%');
SELECT pg_temp.t_expect('D02 open refused: not a member', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('nonmember'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch')), -1, 'Only a Case Admin%');
SELECT pg_temp.t_expect('D03 open refused: a plain member naming the original', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('member'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nOriginalid', pg_temp.v('orig1')),
  -1, 'Only a Case Admin%');
SELECT pg_temp.t_ok('D04 open by the Case Admin: key, name, type, size, SHA-256',
  (r -> 0 ->> 'msg') = '1' AND (r -> 0 ->> 'cKey') = pg_temp.v('key1') AND (r -> 0 ->> 'cName') = 'Index.xlsx'
  AND (r -> 0 ->> 'cType') = 'xlsx' AND (r -> 0 ->> 'nBytes') = '1234' AND (r -> 0 ->> 'cSha256') = pg_temp.v('sha'),
  r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_original_open',
          jsonb_build_object('nMasterid', pg_temp.v('caseadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'))) AS r) s;
SELECT pg_temp.t_ok('D05 open records who downloaded (source processes), without the key',
  count(*) = 1 AND bool_and(a."nUserid"::text = pg_temp.v('caseadmin') AND a."cSource" = 'processes'
                            AND position('cases/' IN a."jDetails"::text) = 0),
  string_agg(a."jDetails"::text, ' | '))
  FROM "UploadAudit" a WHERE a."cAction" = 'loadfile_original_downloaded' AND a."jDetails" ->> 'nOriginalid' = pg_temp.v('orig1');
SELECT pg_temp.t_expect('D06 open by a Super Admin, naming the original', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nOriginalid', pg_temp.v('orig1')), 1);
SELECT pg_temp.t_expect('D07 open with another case and this batch: not found', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case2'), 'nUPid', pg_temp.v('batch'), 'nOriginalid', pg_temp.v('orig1')),
  -1, 'Original load file not found.');
SELECT pg_temp.t_expect('D08 open refused: id not valid', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nOriginalid', 'x'),
  -1, 'The request is not valid.');

-- a second load file (csv) and its original, left pending: listed nowhere, served nowhere
SELECT pg_temp.t_expect('D09 a second load file of the upload (17c)', 'et_upload_loadfile_add',
  pg_temp.lfp(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.csv', 'csv', 77, pg_temp.v('sha2')), 1);
INSERT INTO _v (k, v)
SELECT 'orig2', r -> 0 ->> 'nOriginalid'
  FROM (SELECT pg_temp.t_expect('D10 its original is kept (pending)', 'et_upload_loadfile_original_add',
          pg_temp.op(pg_temp.v('owner'), pg_temp.v('case'), pg_temp.v('batch'), 'Index.csv', 'csv', 77, pg_temp.v('sha2'),
                     pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'csv')), 1) AS r) s;
SELECT pg_temp.t_expect('D11 a pending original is not served', 'et_upload_loadfile_original_open',
  jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'), 'nOriginalid', pg_temp.v('orig2')),
  -1, 'Original load file not found.');
SELECT pg_temp.t_ok('D12 list still shows only the stored original',
  jsonb_array_length(r) = 1 AND (r -> 0 ->> 'nOriginalid') = pg_temp.v('orig1'), r::text)
  FROM (SELECT pg_temp.t_call('et_upload_loadfile_original_list',
          jsonb_build_object('nMasterid', pg_temp.v('superadmin'), 'nCaseid', pg_temp.v('case'), 'nUPid', pg_temp.v('batch'))) AS r) s;

-- =====================================================================================================================
-- G. Guards: nothing is ever deleted or rewritten
SELECT pg_temp.t_refused('G01 UPDATE of the key refused', $s$UPDATE "UploadLoadFileOriginal" SET "cKey" = "cKey" || 'x'$s$);
SELECT pg_temp.t_refused('G02 UPDATE of the name refused', $s$UPDATE "UploadLoadFileOriginal" SET "cName" = 'Other.xlsx'$s$);
SELECT pg_temp.t_refused('G03 UPDATE of the SHA-256 refused', $s$UPDATE "UploadLoadFileOriginal" SET "cSha256" = repeat('0', 64)$s$);
SELECT pg_temp.t_refused('G04 DELETE refused', $s$DELETE FROM "UploadLoadFileOriginal"$s$);
SELECT pg_temp.t_refused('G05 TRUNCATE refused', $s$TRUNCATE "UploadLoadFileOriginal"$s$);
SELECT pg_temp.t_refused('G06 a stored row cannot go back to pending',
  format($s$UPDATE "UploadLoadFileOriginal" SET "cStatus" = 'pending', "dStoredDt" = NULL WHERE "nOriginalid" = %L$s$, pg_temp.v('orig1')));
SELECT pg_temp.t_refused('G07 a stored row cannot change its version',
  format($s$UPDATE "UploadLoadFileOriginal" SET "cVersion" = 'x' WHERE "nOriginalid" = %L$s$, pg_temp.v('orig1')));
SELECT pg_temp.t_allowed('G08 a pending row may become stored (what the procedure does)',
  format($s$UPDATE "UploadLoadFileOriginal" SET "cStatus" = 'stored', "dStoredDt" = clock_timestamp() WHERE "nOriginalid" = %L$s$, pg_temp.v('orig2')));
SELECT pg_temp.t_refused('G09 INSERT with a key outside the form refused (CHECK)',
  format($s$INSERT INTO "UploadLoadFileOriginal" ("nCaseid", "nUPid", "nLoadfileid", "cName", "cType", "cKey", "nBytes", "cSha256", "nUploaderid")
            VALUES (%L, %L, %L, 'a.xlsx', 'xlsx', 'doc/a.xlsx', 1, %L, %L)$s$,
         pg_temp.v('case'), pg_temp.v('batch'), pg_temp.v('loadfile'), repeat('1', 64), pg_temp.v('owner')), '23514');
SELECT pg_temp.t_refused('G10 INSERT with a key in another case refused (CHECK)',
  format($s$INSERT INTO "UploadLoadFileOriginal" ("nCaseid", "nUPid", "nLoadfileid", "cName", "cType", "cKey", "nBytes", "cSha256", "nUploaderid")
            VALUES (%L, %L, %L, 'a.xlsx', 'xlsx', %L, 1, %L, %L)$s$,
         pg_temp.v('case'), pg_temp.v('batch'), pg_temp.v('loadfile'), pg_temp.key(pg_temp.v('case2'), pg_temp.v('batch'), 'xlsx'),
         repeat('1', 64), pg_temp.v('owner')), '23514');
SELECT pg_temp.t_refused('G11 INSERT with a name holding a folder refused (CHECK)',
  format($s$INSERT INTO "UploadLoadFileOriginal" ("nCaseid", "nUPid", "nLoadfileid", "cName", "cType", "cKey", "nBytes", "cSha256", "nUploaderid")
            VALUES (%L, %L, %L, 'a/b.xlsx', 'xlsx', %L, 1, %L, %L)$s$,
         pg_temp.v('case'), pg_temp.v('batch'), pg_temp.v('loadfile'), pg_temp.key(pg_temp.v('case'), pg_temp.v('batch'), 'xlsx'),
         repeat('1', 64), pg_temp.v('owner')), '23514');
SELECT pg_temp.t_ok('G12 every row still there after the refused statements; orig1 unchanged',
  (SELECT count(*) FROM "UploadLoadFileOriginal") = pg_temp.v('orig_before')::bigint + 2
  AND (SELECT "cKey" FROM "UploadLoadFileOriginal" WHERE "nOriginalid"::text = pg_temp.v('orig1')) = pg_temp.v('key1')
  AND (SELECT "cStatus" FROM "UploadLoadFileOriginal" WHERE "nOriginalid"::text = pg_temp.v('orig2')) = 'pending',
  (SELECT count(*)::text FROM "UploadLoadFileOriginal"));

-- =====================================================================================================================
SELECT n AS "#", CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM _t ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed, count(*) AS checks FROM _t;

ROLLBACK;

-- After the ROLLBACK (read-only): nothing stayed.
SELECT 'after rollback' AS "check",
       (SELECT count(*) FROM "UploadLoadFileOriginal") AS originals,
       (SELECT count(*) FROM "UploadAudit" WHERE "cAction" LIKE 'loadfile_original%') AS original_audit_rows,
       (SELECT count(*) FROM "UploadLoadFile") AS load_files;
