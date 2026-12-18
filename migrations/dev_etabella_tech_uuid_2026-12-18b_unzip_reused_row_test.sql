-- =====================================================================================================================
-- TEST of dev_etabella_tech_uuid_2026-12-18b_unzip_reused_row.sql (et_upload_unzip). ISOLATED COPY ONLY (database
-- "etabella" in iso-postgres). Everything runs in ONE transaction that ends with ROLLBACK: no row stays. REPEATABLE READ,
-- so uploads running on the copy at the same time cannot change what is compared; it only writes rows it made itself.
--   docker exec -i iso-postgres psql -U postgres -d etabella -v ON_ERROR_STOP=1 < this file
-- Prints one PASS / FAIL line per check, the totals, then (after the ROLLBACK) read-only counts proving nothing stayed.
-- Runs before 18b too (test first): with the old body in place B00, D02-D04, R02-R06, R11, R12 and S02 FAIL; with
-- 18b in place every check passes.
--   B   which body is in place
--   N   a new ZIP path: a new row with the call's settings, the file saved, +1 in its batch (as before)
--   D   the same call again for the same file (the merge run again), also after the unpacking finished or failed: +0
--   R   a later upload of a path whose row an earlier upload made (finished): the row takes the later upload's
--       OCR on/off, OCR type, conversion, section, folder, identifier and user; what the unpacking reads is that; +1
--       once in the later upload's own batch, the earlier batch untouched
--   S   a third upload of the same path that leaves the options out, while the row is still 'P': the row gets what a
--       new row would get (OCR off, no conversion, section root); its file is counted once in its own batch
--   O   rows of other cases (one with the very same path text), and every other JobMaster / UploadMaster /
--       UploadDetail row, are untouched
-- Test data: picked read-only from the copy (a case with two sections, the first with a folder; another case; two users),
-- plus upload batches, upload files and job rows this test inserts (marked u18b), all rolled back.
-- =====================================================================================================================
\set ON_ERROR_STOP 1
\pset pager off
SET client_min_messages = warning;
SET lock_timeout = '5s';
SET statement_timeout = '120s';

BEGIN ISOLATION LEVEL REPEATABLE READ;

DO $guard$
BEGIN
  IF current_database() <> 'etabella' THEN
    RAISE EXCEPTION 'This test runs on the isolated copy "etabella" only (here: "%").', current_database();
  END IF;
END
$guard$;

CREATE TEMP TABLE _t (n serial PRIMARY KEY, name text NOT NULL, ok boolean NOT NULL, detail text);
CREATE TEMP TABLE _v (k text PRIMARY KEY, v text);

CREATE FUNCTION pg_temp.v(p_k text) RETURNS text LANGUAGE sql STABLE AS $$ SELECT v FROM _v WHERE k = p_k $$;
CREATE FUNCTION pg_temp.t_ok(p_name text, p_ok boolean, p_detail text) RETURNS boolean LANGUAGE sql AS $$
  INSERT INTO _t (name, ok, detail) VALUES (p_name, COALESCE(p_ok, false), left(p_detail, 400)) RETURNING ok $$;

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

-- The parameter the upload server sends (merge.processor.ts jobObj -> jobStart). A NULL option is left out of the JSON.
CREATE FUNCTION pg_temp.p(p_user text, p_case text, p_path text, p_sec text, p_bun text, p_ident text, p_ud text,
                          p_conv text, p_isconv boolean, p_ocr boolean, p_ocrtype int) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('nUDid', p_ud, 'nMasterid', p_user, 'cPath', p_path, 'nCaseid', p_case,
           'nSectionid', p_sec, 'nBundleid', coalesce(p_bun, ''), 'identifier', p_ident, 'bIsconvert', p_isconv,
           'converttype', p_conv, 'bIsocr', p_ocr, 'nOcrtype', p_ocrtype)) $$;

-- Calls et_upload_unzip and keeps the job id it answers under p_key. A call that raises is a FAIL of check p_name.
CREATE FUNCTION pg_temp.unzip(p_name text, p_key text, p jsonb) RETURNS void LANGUAGE plpgsql AS $$
DECLARE res jsonb;
BEGIN
  BEGIN
    res := pg_temp.t_call('et_upload_unzip', p);
  EXCEPTION WHEN others THEN
    PERFORM pg_temp.t_ok(p_name, false, 'RAISED ' || SQLSTATE || ': ' || SQLERRM);
    RETURN;
  END;
  INSERT INTO _v (k, v) VALUES (p_key, res -> 0 ->> 'nJobid') ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v;
  PERFORM pg_temp.t_ok(p_name, jsonb_array_length(res) = 1 AND (res -> 0 ->> 'msg') = '1'
                               AND (res -> 0 ->> 'value') = 'Updated' AND (res -> 0 ->> 'nJobid') IS NOT NULL, res::text);
END $$;

CREATE FUNCTION pg_temp.job(p_id text) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT to_jsonb(j) FROM public."JobMaster" j WHERE j."nJobid"::text = p_id $$;
CREATE FUNCTION pg_temp.completed(p_batch_key text) RETURNS int LANGUAGE sql STABLE AS $$
  SELECT m."nCompleted" FROM public."UploadMaster" m WHERE m."nUPid"::text = pg_temp.v(p_batch_key) $$;

-- An upload batch (as et_upload_checkduplicacy makes it, plus its counts).
CREATE FUNCTION pg_temp.batch(p_key text, p_case text, p_sec text, p_user text, p_completed int) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  WITH m AS (INSERT INTO public."UploadMaster" ("nCaseid", "nBundleid", "nSectionid", "nUserid", "dCreateDt", "nCompleted", "nTotal")
             VALUES (p_case::uuid, NULL, p_sec::uuid, p_user::uuid, now(), p_completed, 1) RETURNING "nUPid")
  INSERT INTO _v (k, v) SELECT p_key, m."nUPid"::text FROM m;
END $$;

-- An upload file of a batch: saved (isUploaded true, 'C') or not finished yet (the table's defaults, as uploads start).
CREATE FUNCTION pg_temp.file(p_key text, p_batch_key text, p_saved boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_saved THEN
    WITH d AS (INSERT INTO public."UploadDetail" ("nUPid", "cUnicid", "cName", "cStatus", "cSize", "cType", "dCreateDt", "isUploaded")
               VALUES (pg_temp.v(p_batch_key)::uuid, 'u18b-' || p_key, 'u18b-test-' || p_key || '.zip', 'C', '1024', 'ZIP', now(), true)
               RETURNING "nUDid")
    INSERT INTO _v (k, v) SELECT p_key, d."nUDid"::text FROM d;
  ELSE
    WITH d AS (INSERT INTO public."UploadDetail" ("nUPid", "cUnicid", "cName", "cSize", "cType", "dCreateDt")
               VALUES (pg_temp.v(p_batch_key)::uuid, 'u18b-' || p_key, 'u18b-test-' || p_key || '.zip', '1024', 'ZIP', now())
               RETURNING "nUDid")
    INSERT INTO _v (k, v) SELECT p_key, d."nUDid"::text FROM d;
  END IF;
END $$;

-- A JobMaster row an earlier upload made (the columns et_upload_unzip inserts, plus its status), a day old.
CREATE FUNCTION pg_temp.jobrow(p_key text, p_path text, p_user text, p_case text, p_sec text, p_bun text, p_ident text,
                               p_ud text, p_conv text, p_isconv boolean, p_ocr boolean, p_ocrtype int, p_status text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  WITH j AS (INSERT INTO public."JobMaster" ("cPath", "nUserid", "nCaseid", "dCreatedt", "nBundleid", "nSectionid", "identifier",
                                             "nUDid", "converttype", "bIsconvert", "bIsocr", "nOcrtype", "cStatus")
             VALUES (p_path, p_user::uuid, p_case::uuid, now() - interval '1 day', p_bun::uuid, p_sec::uuid, p_ident,
                     p_ud::uuid, p_conv, p_isconv, p_ocr, p_ocrtype, p_status)
             RETURNING "nJobid")
  INSERT INTO _v (k, v) SELECT p_key, j."nJobid"::text FROM j;
END $$;

-- Fingerprints of every row this test did not make (compared at the end).
CREATE FUNCTION pg_temp.fp_jobs() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(coalesce(string_agg(j::text, '|' ORDER BY j."nJobid"), '')) FROM public."JobMaster" j
   WHERE coalesce(j."cPath", '') NOT LIKE '%file\_u18b\_%' $$;
CREATE FUNCTION pg_temp.fp_batches() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(coalesce(string_agg(m::text, '|' ORDER BY m."nUPid"), '')) FROM public."UploadMaster" m
   WHERE m."nUPid"::text NOT IN (SELECT v FROM _v WHERE k LIKE 'batch\_%') $$;
CREATE FUNCTION pg_temp.fp_files() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT md5(coalesce(string_agg(d::text, '|' ORDER BY d."nUDid"), '')) FROM public."UploadDetail" d
   WHERE d."nUDid"::text NOT IN (SELECT v FROM _v WHERE k LIKE 'file\_%') $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Test data (read-only picks): case A with two sections, the first holding a folder; another case B; two users.
INSERT INTO _v (k, v)
SELECT l.k, l.v
  FROM (SELECT s1."nCaseid"::text AS case_a, s1."nSectionid"::text AS sec_a1, s2."nSectionid"::text AS sec_a2,
               (SELECT b."nBundleid"::text FROM public."BundleMaster" b WHERE b."nSectionid" = s1."nSectionid" ORDER BY b."nBundleid" LIMIT 1) AS bun_a1,
               (SELECT b."nBundleid"::text FROM public."BundleMaster" b WHERE b."nSectionid" = s2."nSectionid" ORDER BY b."nBundleid" LIMIT 1) AS bun_a2
          FROM public."SectionMaster" s1
          JOIN public."SectionMaster" s2 ON s2."nCaseid" = s1."nCaseid" AND s2."nSectionid" <> s1."nSectionid"
         WHERE EXISTS (SELECT 1 FROM public."BundleMaster" b WHERE b."nSectionid" = s1."nSectionid")
         ORDER BY s1."nCaseid", s1."nSectionid", s2."nSectionid" LIMIT 1) p
 CROSS JOIN LATERAL (VALUES ('case_a', p.case_a), ('sec_a1', p.sec_a1), ('sec_a2', p.sec_a2),
                            ('bun_a1', p.bun_a1), ('bun_a2', p.bun_a2)) l(k, v);
INSERT INTO _v (k, v)
SELECT l.k, l.v
  FROM (SELECT s."nCaseid"::text AS case_b, s."nSectionid"::text AS sec_b FROM public."SectionMaster" s
         WHERE s."nCaseid"::text <> pg_temp.v('case_a') ORDER BY 1, 2 LIMIT 1) p
 CROSS JOIN LATERAL (VALUES ('case_b', p.case_b), ('sec_b', p.sec_b)) l(k, v);
INSERT INTO _v (k, v) SELECT 'user_x', u."nUserid"::text FROM public."UserMaster" u ORDER BY u."nUserid" LIMIT 1;
INSERT INTO _v (k, v) SELECT 'user_y', u."nUserid"::text FROM public."UserMaster" u ORDER BY u."nUserid" OFFSET 1 LIMIT 1;
-- Two new ZIP paths of case A, in the form the server builds (doc/case<case>/<name>.ZIP), unique to this run.
INSERT INTO _v (k, v)
SELECT 'p' || i, 'doc/case' || pg_temp.v('case_a') || '/file_u18b_' || replace(gen_random_uuid()::text, '-', '') || '.ZIP'
  FROM generate_series(1, 2) i;

DO $pre$
DECLARE missing text;
BEGIN
  SELECT string_agg(k, ', ') INTO missing
    FROM unnest(ARRAY['case_a', 'sec_a1', 'sec_a2', 'bun_a1', 'case_b', 'sec_b', 'user_x', 'user_y', 'p1', 'p2']) k
   WHERE pg_temp.v(k) IS NULL;
  IF missing IS NOT NULL THEN RAISE EXCEPTION 'Test data precondition failed, not found: %', missing; END IF;
END
$pre$;

-- Upload batches and files. batch_0/file_0: the earlier upload of path p2 (saved, counted). batch_b/file_b: case B.
SELECT pg_temp.batch('batch_0', pg_temp.v('case_a'), pg_temp.v('sec_a1'), pg_temp.v('user_x'), 1),
       pg_temp.batch('batch_1', pg_temp.v('case_a'), pg_temp.v('sec_a1'), pg_temp.v('user_x'), 0),
       pg_temp.batch('batch_2', pg_temp.v('case_a'), pg_temp.v('sec_a2'), pg_temp.v('user_y'), 0),
       pg_temp.batch('batch_3', pg_temp.v('case_a'), pg_temp.v('sec_a1'), pg_temp.v('user_x'), 0),
       pg_temp.batch('batch_b', pg_temp.v('case_b'), pg_temp.v('sec_b'), pg_temp.v('user_x'), 1);
SELECT pg_temp.file('file_0', 'batch_0', true), pg_temp.file('file_1', 'batch_1', false),
       pg_temp.file('file_2', 'batch_2', false), pg_temp.file('file_3', 'batch_3', false),
       pg_temp.file('file_b', 'batch_b', true);
-- job_0: the row the earlier upload of p2 made (OCR on, convert 'C', type 1, folder bun_a1), unpacking finished ('C').
-- job_b: a row in case B with the very same path text, also finished.
SELECT pg_temp.jobrow('job_0', pg_temp.v('p2'), pg_temp.v('user_x'), pg_temp.v('case_a'), pg_temp.v('sec_a1'),
                      pg_temp.v('bun_a1'), 'u18b-earlier', pg_temp.v('file_0'), 'C', true, true, 1, 'C'),
       pg_temp.jobrow('job_b', pg_temp.v('p2'), pg_temp.v('user_x'), pg_temp.v('case_b'), pg_temp.v('sec_b'),
                      NULL, 'u18b-other-case', pg_temp.v('file_b'), 'C', true, true, 1, 'C');

INSERT INTO _v (k, v) VALUES ('job_0_before', pg_temp.job(pg_temp.v('job_0'))::text),
                             ('job_b_before', pg_temp.job(pg_temp.v('job_b'))::text),
                             ('file_0_before', (SELECT to_jsonb(d)::text FROM public."UploadDetail" d WHERE d."nUDid"::text = pg_temp.v('file_0'))),
                             ('fp_jobs', pg_temp.fp_jobs()), ('fp_batches', pg_temp.fp_batches()), ('fp_files', pg_temp.fp_files());

-- =====================================================================================================================
-- B. Which body is in place
SELECT pg_temp.t_ok('B00 the 18b body of et_upload_unzip is in place', md5(replace(p.prosrc, chr(13), '')) = 'fba41e8673d79f33a8aff35fb17fa688',
                    'md5 ' || md5(replace(p.prosrc, chr(13), '')))
  FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'et_upload_unzip';

-- =====================================================================================================================
-- N. A new ZIP path: behaves as before
DO $n$
DECLARE j jsonb;
BEGIN
  PERFORM pg_temp.unzip('N01 new path: the call answers msg 1, Updated and a job id', 'job_n',
    pg_temp.p(pg_temp.v('user_x'), pg_temp.v('case_a'), pg_temp.v('p1'), pg_temp.v('sec_a1'), pg_temp.v('bun_a1'),
              'u18b-fresh', pg_temp.v('file_1'), 'C', true, true, 1));
  PERFORM pg_temp.t_ok('N02 one new JobMaster row for the path, the one answered',
    (SELECT count(*) = 1 AND bool_and(j2."nJobid"::text = pg_temp.v('job_n')) FROM public."JobMaster" j2 WHERE j2."cPath" = pg_temp.v('p1')),
    (SELECT count(*)::text || ' rows' FROM public."JobMaster" j2 WHERE j2."cPath" = pg_temp.v('p1')));
  j := pg_temp.job(pg_temp.v('job_n'));
  PERFORM pg_temp.t_ok('N03 the new row holds the call''s settings and a creation date',
    j ->> 'nUserid' = pg_temp.v('user_x') AND j ->> 'nCaseid' = pg_temp.v('case_a') AND j ->> 'nSectionid' = pg_temp.v('sec_a1')
    AND j ->> 'nBundleid' = pg_temp.v('bun_a1') AND j ->> 'identifier' = 'u18b-fresh' AND j ->> 'nUDid' = pg_temp.v('file_1')
    AND j ->> 'converttype' = 'C' AND (j ->> 'bIsconvert')::boolean AND (j ->> 'bIsocr')::boolean
    AND (j ->> 'nOcrtype')::int = 1 AND j ->> 'dCreatedt' IS NOT NULL, j::text);
  PERFORM pg_temp.t_ok('N04 the upload file is saved (isUploaded true, C)',
    (SELECT d."isUploaded" IS TRUE AND d."cStatus" = 'C' FROM public."UploadDetail" d WHERE d."nUDid"::text = pg_temp.v('file_1')),
    (SELECT d."isUploaded"::text || ' ' || d."cStatus" FROM public."UploadDetail" d WHERE d."nUDid"::text = pg_temp.v('file_1')));
  PERFORM pg_temp.t_ok('N05 its batch counts it: nCompleted 0 -> 1', pg_temp.completed('batch_1') = 1,
    'nCompleted ' || coalesce(pg_temp.completed('batch_1')::text, 'NULL'));
END
$n$;

-- =====================================================================================================================
-- D. The same call again for the same file (the merge run again): counted once
DO $d$
BEGIN
  PERFORM pg_temp.unzip('D01 repeat: answers the same job row, no new row', 'job_d',
    pg_temp.p(pg_temp.v('user_x'), pg_temp.v('case_a'), pg_temp.v('p1'), pg_temp.v('sec_a1'), pg_temp.v('bun_a1'),
              'u18b-fresh', pg_temp.v('file_1'), 'C', true, true, 1));
  PERFORM pg_temp.t_ok('D01b repeat: the job id is the first call''s and the path still has one row',
    pg_temp.v('job_d') = pg_temp.v('job_n') AND (SELECT count(*) FROM public."JobMaster" j2 WHERE j2."cPath" = pg_temp.v('p1')) = 1,
    pg_temp.v('job_d') || ' / ' || pg_temp.v('job_n'));
  PERFORM pg_temp.t_ok('D02 repeat while unpacking (row P): nCompleted stays 1', pg_temp.completed('batch_1') = 1,
    'nCompleted ' || coalesce(pg_temp.completed('batch_1')::text, 'NULL'));

  -- the unpacking finished (et_upload_unzip_update_bundledetail sets C), then the merge runs again
  UPDATE public."JobMaster" SET "cStatus" = 'C' WHERE "nJobid"::text = pg_temp.v('job_n');
  PERFORM pg_temp.unzip('D03a repeat after the unpacking finished: answers', 'job_d',
    pg_temp.p(pg_temp.v('user_x'), pg_temp.v('case_a'), pg_temp.v('p1'), pg_temp.v('sec_a1'), pg_temp.v('bun_a1'),
              'u18b-fresh', pg_temp.v('file_1'), 'C', true, true, 1));
  PERFORM pg_temp.t_ok('D03 repeat after the unpacking finished (row C): nCompleted stays 1, row back to P',
    pg_temp.completed('batch_1') = 1 AND pg_temp.job(pg_temp.v('job_n')) ->> 'cStatus' = 'P',
    'nCompleted ' || coalesce(pg_temp.completed('batch_1')::text, 'NULL') || ', row ' || (pg_temp.job(pg_temp.v('job_n')) ->> 'cStatus'));

  -- the unpacking failed (et_upload_job_failed sets F), then the merge runs again
  UPDATE public."JobMaster" SET "cStatus" = 'F' WHERE "nJobid"::text = pg_temp.v('job_n');
  PERFORM pg_temp.unzip('D04a repeat after the unpacking failed: answers', 'job_d',
    pg_temp.p(pg_temp.v('user_x'), pg_temp.v('case_a'), pg_temp.v('p1'), pg_temp.v('sec_a1'), pg_temp.v('bun_a1'),
              'u18b-fresh', pg_temp.v('file_1'), 'C', true, true, 1));
  PERFORM pg_temp.t_ok('D04 repeat after the unpacking failed (row F): nCompleted stays 1', pg_temp.completed('batch_1') = 1,
    'nCompleted ' || coalesce(pg_temp.completed('batch_1')::text, 'NULL'));
END
$d$;

-- =====================================================================================================================
-- R. A later upload of p2, whose row the earlier upload made (finished): the row takes the later upload's settings
DO $r$
DECLARE j jsonb; b jsonb; g jsonb;
BEGIN
  b := pg_temp.v('job_0_before')::jsonb;
  PERFORM pg_temp.unzip('R01a later upload of the same path: answers', 'job_r',
    pg_temp.p(pg_temp.v('user_y'), pg_temp.v('case_a'), pg_temp.v('p2'), pg_temp.v('sec_a2'), pg_temp.v('bun_a2'),
              'u18b-later', pg_temp.v('file_2'), 'N', false, false, 0));
  PERFORM pg_temp.t_ok('R01 the earlier upload''s row is reused (its id answered, still one row for the path in case A)',
    pg_temp.v('job_r') = pg_temp.v('job_0')
    AND (SELECT count(*) FROM public."JobMaster" j2 WHERE j2."cPath" = pg_temp.v('p2') AND j2."nCaseid"::text = pg_temp.v('case_a')) = 1,
    coalesce(pg_temp.v('job_r'), 'NULL') || ' / ' || pg_temp.v('job_0'));
  j := pg_temp.job(pg_temp.v('job_0'));
  PERFORM pg_temp.t_ok('R02 OCR on/off is the later upload''s: bIsocr false (was true)', (j ->> 'bIsocr')::boolean = false, j::text);
  PERFORM pg_temp.t_ok('R03 conversion is the later upload''s: converttype N, bIsconvert false (were C, true)',
    j ->> 'converttype' = 'N' AND (j ->> 'bIsconvert')::boolean = false, j::text);
  PERFORM pg_temp.t_ok('R04 section and folder are the later upload''s (were sec_a1, bun_a1)',
    j ->> 'nSectionid' = pg_temp.v('sec_a2') AND (j ->> 'nBundleid') IS NOT DISTINCT FROM pg_temp.v('bun_a2'), j::text);
  PERFORM pg_temp.t_ok('R05 identifier and user are the later upload''s (were u18b-earlier, user_x)',
    j ->> 'identifier' = 'u18b-later' AND j ->> 'nUserid' = pg_temp.v('user_y'), j::text);
  PERFORM pg_temp.t_ok('R06 OCR type is the later upload''s: nOcrtype 0 (was 1)', (j ->> 'nOcrtype')::int = 0, j::text);
  PERFORM pg_temp.t_ok('R07 status P and the later upload''s file, as before', j ->> 'cStatus' = 'P' AND j ->> 'nUDid' = pg_temp.v('file_2'), j::text);
  PERFORM pg_temp.t_ok('R08 path, case and creation date kept',
    j -> 'cPath' = b -> 'cPath' AND j -> 'nCaseid' = b -> 'nCaseid' AND j -> 'dCreatedt' = b -> 'dCreatedt', j::text);
  PERFORM pg_temp.t_ok('R09 the later upload''s batch counts its file once: nCompleted 0 -> 1', pg_temp.completed('batch_2') = 1,
    'nCompleted ' || coalesce(pg_temp.completed('batch_2')::text, 'NULL'));
  PERFORM pg_temp.t_ok('R10 the earlier upload''s batch and file are untouched (nCompleted 1)',
    pg_temp.completed('batch_0') = 1
    AND (SELECT to_jsonb(d)::text FROM public."UploadDetail" d WHERE d."nUDid"::text = pg_temp.v('file_0')) = pg_temp.v('file_0_before'),
    'nCompleted ' || coalesce(pg_temp.completed('batch_0')::text, 'NULL'));
  -- what the unpacking reads (UnzipProcessor -> getJobDetail -> et_upload_getjobdetail)
  BEGIN
    g := pg_temp.t_call('et_upload_getjobdetail', jsonb_build_object('nJobid', pg_temp.v('job_0'))) -> 0;
  EXCEPTION WHEN others THEN
    g := jsonb_build_object('raised', SQLSTATE || ': ' || SQLERRM);
  END;
  PERFORM pg_temp.t_ok('R11 et_upload_getjobdetail (what the unpacking reads) answers the later upload''s settings',
    g ->> 'nUserid' = pg_temp.v('user_y') AND g ->> 'nSectionid' = pg_temp.v('sec_a2')
    AND (g ->> 'nBundleid') IS NOT DISTINCT FROM pg_temp.v('bun_a2') AND g ->> 'identifier' = 'u18b-later'
    AND g ->> 'converttype' = 'N' AND (g ->> 'bIsconvert')::boolean = false AND (g ->> 'bIsocr')::boolean = false
    AND (g ->> 'nOcrtype')::int = 0 AND g ->> 'cName' = 'u18b-test-file_2.zip', coalesce(g::text, 'no row'));
  PERFORM pg_temp.unzip('R12a the later upload''s call repeated: answers', 'job_r',
    pg_temp.p(pg_temp.v('user_y'), pg_temp.v('case_a'), pg_temp.v('p2'), pg_temp.v('sec_a2'), pg_temp.v('bun_a2'),
              'u18b-later', pg_temp.v('file_2'), 'N', false, false, 0));
  PERFORM pg_temp.t_ok('R12 the later upload''s call repeated: its batch stays at 1', pg_temp.completed('batch_2') = 1,
    'nCompleted ' || coalesce(pg_temp.completed('batch_2')::text, 'NULL'));
END
$r$;

-- =====================================================================================================================
-- S. A third upload of p2 that leaves the options out, while the row is still P (the later upload's unpacking running)
DO $s$
DECLARE j jsonb; later int := pg_temp.completed('batch_2');
BEGIN
  PERFORM pg_temp.unzip('S01a third upload, options left out, section root: answers', 'job_s',
    pg_temp.p(pg_temp.v('user_x'), pg_temp.v('case_a'), pg_temp.v('p2'), pg_temp.v('sec_a1'), NULL,
              'u18b-third', pg_temp.v('file_3'), NULL, NULL, NULL, NULL));
  PERFORM pg_temp.t_ok('S01 the same row is reused', pg_temp.v('job_s') = pg_temp.v('job_0'), coalesce(pg_temp.v('job_s'), 'NULL'));
  j := pg_temp.job(pg_temp.v('job_0'));
  PERFORM pg_temp.t_ok('S02 the row gets what a new row would: OCR off, no conversion, no OCR type, section root, this upload',
    (j ->> 'bIsocr')::boolean = false AND (j ->> 'bIsconvert')::boolean = false AND j ->> 'converttype' IS NULL
    AND j ->> 'nOcrtype' IS NULL AND j ->> 'nBundleid' IS NULL AND j ->> 'nSectionid' = pg_temp.v('sec_a1')
    AND j ->> 'identifier' = 'u18b-third' AND j ->> 'nUserid' = pg_temp.v('user_x') AND j ->> 'nUDid' = pg_temp.v('file_3'), j::text);
  PERFORM pg_temp.t_ok('S03 its file is counted once in its own batch although the row was still P (0 -> 1); the later upload''s batch unchanged',
    pg_temp.completed('batch_3') = 1 AND pg_temp.completed('batch_2') IS NOT DISTINCT FROM later,
    'batch_3 ' || coalesce(pg_temp.completed('batch_3')::text, 'NULL') || ', batch_2 ' || coalesce(pg_temp.completed('batch_2')::text, 'NULL'));
END
$s$;

-- =====================================================================================================================
-- O. Nothing else changed
SELECT pg_temp.t_ok('O01 the row of case B with the very same path text is untouched',
  pg_temp.job(pg_temp.v('job_b'))::text = pg_temp.v('job_b_before'), pg_temp.job(pg_temp.v('job_b'))::text);
SELECT pg_temp.t_ok('O02 every other JobMaster row is unchanged', pg_temp.fp_jobs() = pg_temp.v('fp_jobs'), pg_temp.fp_jobs());
SELECT pg_temp.t_ok('O03 every other UploadMaster row is unchanged', pg_temp.fp_batches() = pg_temp.v('fp_batches'), pg_temp.fp_batches());
SELECT pg_temp.t_ok('O04 every other UploadDetail row is unchanged', pg_temp.fp_files() = pg_temp.v('fp_files'), pg_temp.fp_files());
SELECT pg_temp.t_ok('O05 the only new JobMaster row is the one the new path made (3 test rows: job_0, job_b, job_n)',
  count(*) = 3, count(*)::text || ' rows') FROM public."JobMaster" j WHERE j."cPath" LIKE '%file\_u18b\_%';

-- =====================================================================================================================
SELECT n AS "#", CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM _t ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed, count(*) AS checks FROM _t;

ROLLBACK;

-- After the ROLLBACK (read-only): nothing stayed.
SELECT 'after rollback' AS "check",
       (SELECT count(*) FROM public."JobMaster" WHERE "cPath" LIKE '%file\_u18b\_%') AS test_job_rows,
       (SELECT count(*) FROM public."UploadDetail" WHERE "cName" LIKE 'u18b-test-%') AS test_upload_files;
