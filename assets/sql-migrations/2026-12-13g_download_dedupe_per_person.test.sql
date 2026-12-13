-- 2026-12-13g_download_dedupe_per_person.test.sql
--
-- Scratch-database test of 2026-12-13g_download_dedupe_per_person.up.sql and of its rollback (.down.sql).
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_ (a throwaway local Postgres). It builds the
--     few tables download.et_insert_download_process reads and writes, with this run's own rows only.
--   * Tests:
--       G0  the up script in another database: refused, the body unchanged;
--       G1  an unknown body: the up and the down script refuse, the body unchanged;
--       G2  a body stored with CRLF line ends: applied, and the rollback gives back the exact CRLF text;
--       B1  the body of the isolated stack (before 2026-07-01, reads no includes) and
--       B2  the 2026-07-09 body (reads includes), each:
--             before: member A's package is handed to member B (the finding, X1);
--             up: B gets a package of their own; A gets theirs back; another includes (B2 only) or a third member gets
--                 a new one; a second run changes nothing;
--             down: the exact previous body; the old reuse is back; a second rollback changes nothing.
--   * Expected ERROR lines are announced with \echo before each refused load.

\set ON_ERROR_STOP on
SET client_min_messages = notice;

DO $$ BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_%' THEN
    RAISE EXCEPTION 'This test runs only in an etabella_scratch_* database, not in %.', current_database();
  END IF;
END $$;
SELECT set_config('etabella.expected_database', current_database(), false);

CREATE SCHEMA download;
CREATE TABLE public."SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE public."BundleMaster" ("nBundleid" uuid PRIMARY KEY, "cBundlename" text, "nParentBundleid" uuid, "nSectionid" uuid);
CREATE TABLE public."BMPermission" ("nBMPid" uuid, "nBundleid" uuid, "nUserid" uuid);
CREATE TABLE public."BundleDetail" ("nBundledetailid" uuid PRIMARY KEY, "nBundleid" uuid, "nSectionid" uuid);
CREATE TABLE public."BDPermission" ("nBDPid" uuid, "nBundledetailid" uuid, "nUserid" uuid);
CREATE TABLE public."BDAssignment" ("nBundledetailid" uuid, "nBundleid" uuid);
CREATE TABLE download."ProcessMaster" ("nDPid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nCaseid" uuid, "nSectionid" uuid,
  "cStatus" varchar DEFAULT 'Q', "nCreateId" uuid, "dCreateDt" timestamp DEFAULT now(), "jFiles" jsonb, "jFolders" jsonb,
  "dDelDt" timestamp, "isHyperlink" boolean, "jInclude" jsonb);
CREATE TABLE download."ProcessBatchs" ("nBid" uuid DEFAULT gen_random_uuid(), "nDPid" uuid, "nBundledetailid" uuid);
CREATE TABLE download."ProcessStatusLogs" ("nDLogid" uuid DEFAULT gen_random_uuid(), "nDPid" uuid, "cStatus" varchar, "dLogDt" timestamp);
CREATE TABLE download."Users" ("nUid" uuid DEFAULT gen_random_uuid(), "nDPid" uuid, "nUserid" uuid, "dCreateDt" timestamp, "dDelDt" timestamp);

CREATE TEMP TABLE t13g (k text PRIMARY KEY, v text);

CREATE FUNCTION pg_temp.eq13g(label text, got anyelement, want anyelement) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL %: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok %', label;
END $$;
CREATE FUNCTION pg_temp.body13g() RETURNS text LANGUAGE sql AS $$
  SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('download.et_insert_download_process(json, refcursor)') $$;
CREATE FUNCTION pg_temp.md513g() RETURNS text LANGUAGE sql AS $$ SELECT md5(replace(pg_temp.body13g(), chr(13), '')) $$;
-- One section of one case with one loose document; a new section per base.
CREATE FUNCTION pg_temp.section13g(lab text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE c uuid := gen_random_uuid(); s uuid := gen_random_uuid(); d uuid := gen_random_uuid();
BEGIN
  INSERT INTO public."SectionMaster" VALUES (s, c);
  INSERT INTO public."BundleDetail" VALUES (d, NULL, s);
  INSERT INTO t13g VALUES (lab || '.case', c::text), (lab || '.section', s::text), (lab || '.doc', d::text);
END $$;
-- Asks for the whole section as member u with includes inc; returns the package id (and gives a new package its batch
-- row, as et_insert_download_process_files does in the app).
CREATE FUNCTION pg_temp.ask13g(lab text, u uuid, inc jsonb) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE r refcursor; rec record; d uuid;
BEGIN
  d := (SELECT v::uuid FROM t13g WHERE k = lab || '.doc');
  r := download.et_insert_download_process(json_build_object(
         'nMasterid', u, 'nCaseid', (SELECT v FROM t13g WHERE k = lab || '.case'),
         'nSectionid', (SELECT v FROM t13g WHERE k = lab || '.section'),
         'jFolders', '[]', 'jFiles', '[]', 'isHyperlink', false, 'jInclude', inc::text), 'c13g');
  FETCH r INTO rec; CLOSE r;
  IF rec."nDPid" IS NULL THEN RAISE EXCEPTION 'FAIL %: no package id returned', lab; END IF;
  INSERT INTO download."ProcessBatchs" ("nDPid", "nBundledetailid")
  SELECT rec."nDPid", d WHERE NOT EXISTS (SELECT 1 FROM download."ProcessBatchs" b WHERE b."nDPid" = rec."nDPid");
  RETURN rec."nDPid";
END $$;

-- G0 another database name: refused, the body unchanged. The body used for G0-G2 is the isolated stack's, stored with
-- CRLF line ends (made here from the LF text).
CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$DECLARE
    nMasterid uuid;
    nCaseid uuid;
    nSectionid uuid;

    jFolder jsonb;
    jFiles jsonb;

    nDPid uuid;
    isExistingJob boolean DEFAULT false;

    batch_ids uuid[];
    isHyperlink boolean;
BEGIN

    --------------------------------------------------
    -- READ PARAMETERS
    --------------------------------------------------
    nMasterid := NULLIF(parameter ->> 'nMasterid','')::uuid;
    nCaseid   := NULLIF(parameter ->> 'nCaseid','')::uuid;
    nSectionid:= NULLIF(parameter ->> 'nSectionid','')::uuid;

    jFolder := COALESCE((parameter ->> 'jFolders')::jsonb, '[]'::jsonb);
    jFiles  := COALESCE((parameter ->> 'jFiles')::jsonb,  '[]'::jsonb);

    -- ✅ FIXED BOOLEAN PARSING
    isHyperlink := COALESCE(NULLIF(parameter ->> 'isHyperlink','')::boolean, false);

    --------------------------------------------------
    -- BUILD BUNDLE TREE
    --------------------------------------------------
    WITH RECURSIVE bdl_tree AS (
        SELECT bm."nBundleid", bm."cBundlename", bm."nParentBundleid"
        FROM "BundleMaster" bm
        JOIN "SectionMaster" sm
          ON sm."nSectionid" = bm."nSectionid"
        LEFT JOIN "BMPermission" bp
          ON bp."nBundleid" = bm."nBundleid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBMPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
          AND sm."nCaseid" = nCaseid
          AND bm."nSectionid" = nSectionid
          AND (
                (jsonb_array_length(jFolder) = 0
                 AND jsonb_array_length(jFiles) = 0
                 AND bm."nParentBundleid" IS NULL)
             OR (jsonb_array_length(jFolder) > 0
                 AND jFolder @> to_jsonb(bm."nBundleid"))
          )

        UNION ALL

        SELECT c."nBundleid", c."cBundlename", c."nParentBundleid"
        FROM "BundleMaster" c
        JOIN bdl_tree p
          ON c."nParentBundleid" = p."nBundleid"
        LEFT JOIN "BMPermission" bp
          ON bp."nBundleid" = c."nBundleid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBMPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
    ),

    --------------------------------------------------
    -- FINAL FILE SET
    --------------------------------------------------
    final_data AS (
        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        JOIN bdl_tree t ON t."nBundleid" = bd."nBundleid"
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid

        UNION

        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        JOIN "BDAssignment" ba ON ba."nBundledetailid" = bd."nBundledetailid"
        JOIN bdl_tree p ON ba."nBundleid" = p."nBundleid"
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid

        UNION

        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
          AND bd."nSectionid" = nSectionid
          AND (
                (jsonb_array_length(jFolder) = 0
                 AND jsonb_array_length(jFiles) = 0
                 AND bd."nBundleid" IS NULL)
             OR (jsonb_array_length(jFiles) > 0
                 AND jFiles @> to_jsonb(bd."nBundledetailid"))
          )
    )

    SELECT array_agg("nBundledetailid" ORDER BY "nBundledetailid")
    INTO batch_ids
    FROM final_data;

    --------------------------------------------------
    -- FIND EXISTING PROCESS
    --------------------------------------------------
    SELECT pb."nDPid"
    INTO nDPid
    FROM download."ProcessBatchs" pb
    JOIN download."ProcessMaster" pm
      ON pm."nDPid" = pb."nDPid"
    WHERE pm."cStatus" NOT IN ('E','F')
      AND pm."nCaseid" = nCaseid
      AND pm."nSectionid" = nSectionid
      AND COALESCE(pm."isHyperlink",false) = false
    GROUP BY pb."nDPid"
    HAVING COUNT(DISTINCT pb."nBundledetailid") = cardinality(batch_ids)
       AND bool_and(pb."nBundledetailid" = ANY(batch_ids))
    LIMIT 1;

    IF FOUND THEN
        isExistingJob := true;
    ELSE
        INSERT INTO download."ProcessMaster"
            ("nCaseid","nSectionid","nCreateId","jFiles","jFolders","isHyperlink")
        VALUES
            (nCaseid,nSectionid,nMasterid,jFiles,jFolder,isHyperlink)
        RETURNING "nDPid" INTO nDPid;

        INSERT INTO download."ProcessStatusLogs"
            ("nDPid","cStatus","dLogDt")
        VALUES
            (nDPid,'Q',NOW());
    END IF;

    --------------------------------------------------
    -- RESPONSE
    --------------------------------------------------
    IF isExistingJob
       AND (SELECT "nCreateId"
            FROM download."ProcessMaster"
            WHERE "nDPid" = nDPid) = nMasterid THEN

        OPEN ref FOR
        SELECT -1 AS msg,
               CASE WHEN "cStatus" = 'C'
                    THEN 'Already Downloaded.'
                    ELSE 'Download Already Inprocess'
               END AS value,
               nDPid AS "nDPid",
               isExistingJob AS "isExistingJob"
        FROM download."ProcessMaster"
        WHERE "nDPid" = nDPid;

    ELSE
        INSERT INTO download."Users"
            ("nDPid","nUserid","dCreateDt")
        VALUES
            (nDPid,nMasterid,NOW());

        IF isExistingJob THEN
            OPEN ref FOR
            SELECT 1 AS msg,
                   CASE WHEN "cStatus" = 'C'
                        THEN 'Already Downloaded.'
                        ELSE 'Download Already Inprocess'
                   END AS value,
                   nDPid AS "nDPid",
                   isExistingJob AS "isExistingJob"
            FROM download."ProcessMaster"
            WHERE "nDPid" = nDPid;
        ELSE
            OPEN ref FOR
            SELECT 1 AS msg,
                   'Download Process Started' AS value,
                   nDPid AS "nDPid",
                   isExistingJob AS "isExistingJob";
        END IF;
    END IF;

    RETURN ref;
END;
$function$;
DO $$ BEGIN
  EXECUTE 'CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)'
       || ' RETURNS refcursor LANGUAGE plpgsql AS ' || quote_literal(replace(pg_temp.body13g(), chr(10), chr(13) || chr(10)));
END $$;
INSERT INTO t13g VALUES ('g0.body', pg_temp.body13g());
\echo 'G0: loading the up script with another expected database. It must be refused: the ERROR lines below are expected.'
SET etabella.expected_database = 'etabella_tech_uuid_other';
\set ON_ERROR_STOP off
\ir 2026-12-13g_download_dedupe_per_person.up.sql
\set ON_ERROR_STOP on
\echo 'G0: end of the expected ERROR lines.'
SELECT set_config('etabella.expected_database', current_database(), false);
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g G0 body unchanged', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = 'g0.body'));
  RAISE NOTICE 'PASS 13g G0 another database: refused, nothing changed: OK';
END $$;

-- G2 a CRLF body: applied; the rollback gives back the exact CRLF text.
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g G2 base is CRLF', position(chr(13) IN pg_temp.body13g()) > 0, true);
  PERFORM pg_temp.eq13g('13g G2 base md5', pg_temp.md513g(), 'c8f6bea8a97928ac8583f155b25b4d77');
END $$;
\ir 2026-12-13g_download_dedupe_per_person.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g G2 patched md5', pg_temp.md513g(), 'a2f796c4fc6a1b8c8ee1f7e617022a52');
END $$;
\ir 2026-12-13g_download_dedupe_per_person.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g G2 exact CRLF text back', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = 'g0.body'));
  RAISE NOTICE 'PASS 13g G2 a CRLF body: applied and rolled back to the exact text: OK';
END $$;

-- G1 an unknown body (one comment line added): refused by the up and the down script, the body unchanged.
DO $$ BEGIN
  EXECUTE 'CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)'
       || ' RETURNS refcursor LANGUAGE plpgsql AS ' || quote_literal(pg_temp.body13g() || '-- not a known body' || chr(10));
END $$;
INSERT INTO t13g VALUES ('g1.body', pg_temp.body13g());
\echo 'G1: loading the up and the down script on an unknown body. Both must be refused: the ERROR lines below are expected.'
\set ON_ERROR_STOP off
\ir 2026-12-13g_download_dedupe_per_person.up.sql
\ir 2026-12-13g_download_dedupe_per_person.down.sql
\set ON_ERROR_STOP on
\echo 'G1: end of the expected ERROR lines.'
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g G1 body unchanged', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = 'g1.body'));
  RAISE NOTICE 'PASS 13g G1 an unknown body: both scripts refused, nothing changed: OK';
END $$;

-- B1 base 'iso' (md5 c8f6bea8a97928ac8583f155b25b4d77; reads includes: false)
CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$DECLARE
    nMasterid uuid;
    nCaseid uuid;
    nSectionid uuid;

    jFolder jsonb;
    jFiles jsonb;

    nDPid uuid;
    isExistingJob boolean DEFAULT false;

    batch_ids uuid[];
    isHyperlink boolean;
BEGIN

    --------------------------------------------------
    -- READ PARAMETERS
    --------------------------------------------------
    nMasterid := NULLIF(parameter ->> 'nMasterid','')::uuid;
    nCaseid   := NULLIF(parameter ->> 'nCaseid','')::uuid;
    nSectionid:= NULLIF(parameter ->> 'nSectionid','')::uuid;

    jFolder := COALESCE((parameter ->> 'jFolders')::jsonb, '[]'::jsonb);
    jFiles  := COALESCE((parameter ->> 'jFiles')::jsonb,  '[]'::jsonb);

    -- ✅ FIXED BOOLEAN PARSING
    isHyperlink := COALESCE(NULLIF(parameter ->> 'isHyperlink','')::boolean, false);

    --------------------------------------------------
    -- BUILD BUNDLE TREE
    --------------------------------------------------
    WITH RECURSIVE bdl_tree AS (
        SELECT bm."nBundleid", bm."cBundlename", bm."nParentBundleid"
        FROM "BundleMaster" bm
        JOIN "SectionMaster" sm
          ON sm."nSectionid" = bm."nSectionid"
        LEFT JOIN "BMPermission" bp
          ON bp."nBundleid" = bm."nBundleid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBMPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
          AND sm."nCaseid" = nCaseid
          AND bm."nSectionid" = nSectionid
          AND (
                (jsonb_array_length(jFolder) = 0
                 AND jsonb_array_length(jFiles) = 0
                 AND bm."nParentBundleid" IS NULL)
             OR (jsonb_array_length(jFolder) > 0
                 AND jFolder @> to_jsonb(bm."nBundleid"))
          )

        UNION ALL

        SELECT c."nBundleid", c."cBundlename", c."nParentBundleid"
        FROM "BundleMaster" c
        JOIN bdl_tree p
          ON c."nParentBundleid" = p."nBundleid"
        LEFT JOIN "BMPermission" bp
          ON bp."nBundleid" = c."nBundleid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBMPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
    ),

    --------------------------------------------------
    -- FINAL FILE SET
    --------------------------------------------------
    final_data AS (
        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        JOIN bdl_tree t ON t."nBundleid" = bd."nBundleid"
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid

        UNION

        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        JOIN "BDAssignment" ba ON ba."nBundledetailid" = bd."nBundledetailid"
        JOIN bdl_tree p ON ba."nBundleid" = p."nBundleid"
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid

        UNION

        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
          AND bd."nSectionid" = nSectionid
          AND (
                (jsonb_array_length(jFolder) = 0
                 AND jsonb_array_length(jFiles) = 0
                 AND bd."nBundleid" IS NULL)
             OR (jsonb_array_length(jFiles) > 0
                 AND jFiles @> to_jsonb(bd."nBundledetailid"))
          )
    )

    SELECT array_agg("nBundledetailid" ORDER BY "nBundledetailid")
    INTO batch_ids
    FROM final_data;

    --------------------------------------------------
    -- FIND EXISTING PROCESS
    --------------------------------------------------
    SELECT pb."nDPid"
    INTO nDPid
    FROM download."ProcessBatchs" pb
    JOIN download."ProcessMaster" pm
      ON pm."nDPid" = pb."nDPid"
    WHERE pm."cStatus" NOT IN ('E','F')
      AND pm."nCaseid" = nCaseid
      AND pm."nSectionid" = nSectionid
      AND COALESCE(pm."isHyperlink",false) = false
    GROUP BY pb."nDPid"
    HAVING COUNT(DISTINCT pb."nBundledetailid") = cardinality(batch_ids)
       AND bool_and(pb."nBundledetailid" = ANY(batch_ids))
    LIMIT 1;

    IF FOUND THEN
        isExistingJob := true;
    ELSE
        INSERT INTO download."ProcessMaster"
            ("nCaseid","nSectionid","nCreateId","jFiles","jFolders","isHyperlink")
        VALUES
            (nCaseid,nSectionid,nMasterid,jFiles,jFolder,isHyperlink)
        RETURNING "nDPid" INTO nDPid;

        INSERT INTO download."ProcessStatusLogs"
            ("nDPid","cStatus","dLogDt")
        VALUES
            (nDPid,'Q',NOW());
    END IF;

    --------------------------------------------------
    -- RESPONSE
    --------------------------------------------------
    IF isExistingJob
       AND (SELECT "nCreateId"
            FROM download."ProcessMaster"
            WHERE "nDPid" = nDPid) = nMasterid THEN

        OPEN ref FOR
        SELECT -1 AS msg,
               CASE WHEN "cStatus" = 'C'
                    THEN 'Already Downloaded.'
                    ELSE 'Download Already Inprocess'
               END AS value,
               nDPid AS "nDPid",
               isExistingJob AS "isExistingJob"
        FROM download."ProcessMaster"
        WHERE "nDPid" = nDPid;

    ELSE
        INSERT INTO download."Users"
            ("nDPid","nUserid","dCreateDt")
        VALUES
            (nDPid,nMasterid,NOW());

        IF isExistingJob THEN
            OPEN ref FOR
            SELECT 1 AS msg,
                   CASE WHEN "cStatus" = 'C'
                        THEN 'Already Downloaded.'
                        ELSE 'Download Already Inprocess'
                   END AS value,
                   nDPid AS "nDPid",
                   isExistingJob AS "isExistingJob"
            FROM download."ProcessMaster"
            WHERE "nDPid" = nDPid;
        ELSE
            OPEN ref FOR
            SELECT 1 AS msg,
                   'Download Process Started' AS value,
                   nDPid AS "nDPid",
                   isExistingJob AS "isExistingJob";
        END IF;
    END IF;

    RETURN ref;
END;
$function$;
SELECT pg_temp.section13g('iso');
DO $$
DECLARE a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); j1 uuid; jb uuid;
BEGIN
  PERFORM pg_temp.eq13g('13g B1 base md5', pg_temp.md513g(), 'c8f6bea8a97928ac8583f155b25b4d77');
  INSERT INTO t13g VALUES ('iso.body', pg_temp.body13g()), ('iso.a', a::text), ('iso.b', b::text);
  j1 := pg_temp.ask13g('iso', a, '{"includes": ["annotate", "facts"]}');
  INSERT INTO t13g VALUES ('iso.j1', j1::text);
  -- the finding (X1): B asks for the same section and receives A's package.
  jb := pg_temp.ask13g('iso', b, NULL);
  PERFORM pg_temp.eq13g('13g B1 before: B handed A''s package', jb, j1);
  RAISE NOTICE 'PASS 13g B1 before: the old body hands member A''s package to member B: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.up.sql
DO $$
DECLARE a uuid; b uuid; c uuid := gen_random_uuid(); j1 uuid; j2 uuid; j3 uuid; j4 uuid;
BEGIN
  a := (SELECT v::uuid FROM t13g WHERE k = 'iso.a'); b := (SELECT v::uuid FROM t13g WHERE k = 'iso.b');
  j1 := (SELECT v::uuid FROM t13g WHERE k = 'iso.j1');
  PERFORM pg_temp.eq13g('13g B1 patched md5', pg_temp.md513g(), 'a2f796c4fc6a1b8c8ee1f7e617022a52');
  j2 := pg_temp.ask13g('iso', b, NULL);
  PERFORM pg_temp.eq13g('13g B1 B gets a package of their own', j2 <> j1, true);
  PERFORM pg_temp.eq13g('13g B1 B''s package made by B', (SELECT "nCreateId" FROM download."ProcessMaster" WHERE "nDPid" = j2), b);
  PERFORM pg_temp.eq13g('13g B1 B asks again: same package', pg_temp.ask13g('iso', b, NULL), j2);
  PERFORM pg_temp.eq13g('13g B1 A gets their own package back', pg_temp.ask13g('iso', a, '{"includes": ["annotate", "facts"]}'), j1);
  j3 := pg_temp.ask13g('iso', a, '{"includes": ["tags"]}');
  IF false THEN
    PERFORM pg_temp.eq13g('13g B1 A with other includes: a new package', j3 NOT IN (j1, j2), true);
  ELSE
    PERFORM pg_temp.eq13g('13g B1 A with other includes: includes are not read, own package', j3, j1);
  END IF;
  j4 := pg_temp.ask13g('iso', c, '{"includes": ["annotate", "facts"]}');
  PERFORM pg_temp.eq13g('13g B1 third member with A''s includes: a new package', j4 NOT IN (j1, j2, j3), true);
  PERFORM pg_temp.eq13g('13g B1 no new holder on A''s package',
    (SELECT count(*)::int FROM download."Users" u WHERE u."nDPid" = j1 AND u."nUserid" NOT IN (a, b)), 0);
  INSERT INTO t13g VALUES ('iso.patched', pg_temp.body13g());
  RAISE NOTICE 'PASS 13g B1 up: each member gets their own package; own package reused only with the same includes: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g B1 second run: body unchanged', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = 'iso.patched'));
  RAISE NOTICE 'PASS 13g B1 a second run changes nothing: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.down.sql
DO $$
DECLARE d uuid := gen_random_uuid(); jd uuid;
BEGIN
  PERFORM pg_temp.eq13g('13g B1 down: exact previous body', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = 'iso.body'));
  jd := pg_temp.ask13g('iso', d, NULL);
  PERFORM pg_temp.eq13g('13g B1 down: the old reuse is back',
    EXISTS (SELECT 1 FROM download."ProcessMaster" p WHERE p."nDPid" = jd AND p."nCreateId" <> d), true);
  RAISE NOTICE 'PASS 13g B1 down: the exact previous body and the old reuse are back: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g B1 second rollback: body unchanged', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = 'iso.body'));
  RAISE NOTICE 'PASS 13g B1 a second rollback changes nothing: OK';
END $$;

-- B2 base '0709' (md5 33ad4be7b057b28c41c98911a5a3ec69; reads includes: true)
CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$DECLARE
    nMasterid uuid;
    nCaseid uuid;
    nSectionid uuid;

    jFolder jsonb;
    jFiles jsonb;

    nDPid uuid;
    isExistingJob boolean DEFAULT false;

    batch_ids uuid[];
    isHyperlink boolean;
    bForceNew boolean;
    jIncludeVal jsonb;
BEGIN

    --------------------------------------------------
    -- READ PARAMETERS
    --------------------------------------------------
    nMasterid := NULLIF(parameter ->> 'nMasterid','')::uuid;
    nCaseid   := NULLIF(parameter ->> 'nCaseid','')::uuid;
    nSectionid:= NULLIF(parameter ->> 'nSectionid','')::uuid;

    jFolder := COALESCE((parameter ->> 'jFolders')::jsonb, '[]'::jsonb);
    jFiles  := COALESCE((parameter ->> 'jFiles')::jsonb,  '[]'::jsonb);

    isHyperlink := COALESCE(NULLIF(parameter ->> 'isHyperlink','')::boolean, false);
    -- bForceNew: "Redownload fresh" — skip the dedupe and always build anew.
    bForceNew   := COALESCE(NULLIF(parameter ->> 'bForceNew','')::boolean, false);
    jIncludeVal := NULLIF(parameter ->> 'jInclude','')::jsonb;

    --------------------------------------------------
    -- BUILD BUNDLE TREE
    --------------------------------------------------
    WITH RECURSIVE bdl_tree AS (
        SELECT bm."nBundleid", bm."cBundlename", bm."nParentBundleid"
        FROM "BundleMaster" bm
        JOIN "SectionMaster" sm
          ON sm."nSectionid" = bm."nSectionid"
        LEFT JOIN "BMPermission" bp
          ON bp."nBundleid" = bm."nBundleid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBMPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
          AND sm."nCaseid" = nCaseid
          AND bm."nSectionid" = nSectionid
          AND (
                (jsonb_array_length(jFolder) = 0
                 AND jsonb_array_length(jFiles) = 0
                 AND bm."nParentBundleid" IS NULL)
             OR (jsonb_array_length(jFolder) > 0
                 AND jFolder @> to_jsonb(bm."nBundleid"))
          )

        UNION ALL

        SELECT c."nBundleid", c."cBundlename", c."nParentBundleid"
        FROM "BundleMaster" c
        JOIN bdl_tree p
          ON c."nParentBundleid" = p."nBundleid"
        LEFT JOIN "BMPermission" bp
          ON bp."nBundleid" = c."nBundleid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBMPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
    ),

    --------------------------------------------------
    -- FINAL FILE SET
    --------------------------------------------------
    final_data AS (
        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        JOIN bdl_tree t ON t."nBundleid" = bd."nBundleid"
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid

        UNION

        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        JOIN "BDAssignment" ba ON ba."nBundledetailid" = bd."nBundledetailid"
        JOIN bdl_tree p ON ba."nBundleid" = p."nBundleid"
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid

        UNION

        SELECT bd."nBundledetailid"
        FROM "BundleDetail" bd
        LEFT JOIN "BDPermission" bp
          ON bp."nBundledetailid" = bd."nBundledetailid"
         AND bp."nUserid" = nMasterid
        WHERE COALESCE(bp."nBDPid",'00000000-0000-0000-0000-000000000000'::uuid)
              = '00000000-0000-0000-0000-000000000000'::uuid
          AND bd."nSectionid" = nSectionid
          AND (
                (jsonb_array_length(jFolder) = 0
                 AND jsonb_array_length(jFiles) = 0
                 AND bd."nBundleid" IS NULL)
             OR (jsonb_array_length(jFiles) > 0
                 AND jFiles @> to_jsonb(bd."nBundledetailid"))
          )
    )

    SELECT array_agg("nBundledetailid" ORDER BY "nBundledetailid")
    INTO batch_ids
    FROM final_data;

    --------------------------------------------------
    -- FIND EXISTING PROCESS  (skipped when bForceNew)
    --------------------------------------------------
    IF NOT bForceNew THEN
        SELECT pb."nDPid"
        INTO nDPid
        FROM download."ProcessBatchs" pb
        JOIN download."ProcessMaster" pm
          ON pm."nDPid" = pb."nDPid"
        WHERE pm."cStatus" NOT IN ('E','F','X')   -- 'X' (expired) added 2026-07-09
          AND pm."dDelDt" IS NULL          -- deleted packages must NOT satisfy the dedupe
          AND pm."nCaseid" = nCaseid
          AND pm."nSectionid" = nSectionid
          AND COALESCE(pm."isHyperlink",false) = COALESCE(isHyperlink,false)
        GROUP BY pb."nDPid"
        HAVING COUNT(DISTINCT pb."nBundledetailid") = cardinality(batch_ids)
           AND bool_and(pb."nBundledetailid" = ANY(batch_ids))
        LIMIT 1;

        IF FOUND THEN
            isExistingJob := true;
        END IF;
    END IF;

    IF NOT isExistingJob THEN
        INSERT INTO download."ProcessMaster"
            ("nCaseid","nSectionid","nCreateId","jFiles","jFolders","isHyperlink","jInclude")
        VALUES
            (nCaseid,nSectionid,nMasterid,jFiles,jFolder,isHyperlink,jIncludeVal)
        RETURNING "nDPid" INTO nDPid;

        INSERT INTO download."ProcessStatusLogs"
            ("nDPid","cStatus","dLogDt")
        VALUES
            (nDPid,'Q',NOW());
    END IF;

    --------------------------------------------------
    -- REGISTER HOLDER (idempotent) + RESPONSE
    --------------------------------------------------
    -- Ensure the caller holds this package so it shows in their list. Creator
    -- of an existing job already holds it, so this is a no-op for them.
    IF NOT EXISTS (
        SELECT 1 FROM download."Users"
        WHERE "nDPid" = nDPid AND "nUserid" = nMasterid AND "dDelDt" IS NULL
    ) THEN
        INSERT INTO download."Users" ("nDPid","nUserid","dCreateDt")
        VALUES (nDPid,nMasterid,NOW());
    END IF;

    IF isExistingJob THEN
        -- Existing package (creator or non-creator): report it so the FE can
        -- offer "Redownload fresh". msg is 1 (was -1 for the creator, which the
        -- service threw as a 500).
        OPEN ref FOR
        SELECT 1 AS msg,
               CASE WHEN "cStatus" = 'C'
                    THEN 'Already Downloaded.'
                    ELSE 'Download Already Inprocess'
               END AS value,
               nDPid AS "nDPid",
               true AS "isExistingJob"
        FROM download."ProcessMaster"
        WHERE "nDPid" = nDPid;
    ELSE
        OPEN ref FOR
        SELECT 1 AS msg,
               'Download Process Started' AS value,
               nDPid AS "nDPid",
               false AS "isExistingJob";
    END IF;

    RETURN ref;
END;
$function$;
SELECT pg_temp.section13g('0709');
DO $$
DECLARE a uuid := gen_random_uuid(); b uuid := gen_random_uuid(); j1 uuid; jb uuid;
BEGIN
  PERFORM pg_temp.eq13g('13g B2 base md5', pg_temp.md513g(), '33ad4be7b057b28c41c98911a5a3ec69');
  INSERT INTO t13g VALUES ('0709.body', pg_temp.body13g()), ('0709.a', a::text), ('0709.b', b::text);
  j1 := pg_temp.ask13g('0709', a, '{"includes": ["annotate", "facts"]}');
  INSERT INTO t13g VALUES ('0709.j1', j1::text);
  -- the finding (X1): B asks for the same section and receives A's package.
  jb := pg_temp.ask13g('0709', b, NULL);
  PERFORM pg_temp.eq13g('13g B2 before: B handed A''s package', jb, j1);
  RAISE NOTICE 'PASS 13g B2 before: the old body hands member A''s package to member B: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.up.sql
DO $$
DECLARE a uuid; b uuid; c uuid := gen_random_uuid(); j1 uuid; j2 uuid; j3 uuid; j4 uuid;
BEGIN
  a := (SELECT v::uuid FROM t13g WHERE k = '0709.a'); b := (SELECT v::uuid FROM t13g WHERE k = '0709.b');
  j1 := (SELECT v::uuid FROM t13g WHERE k = '0709.j1');
  PERFORM pg_temp.eq13g('13g B2 patched md5', pg_temp.md513g(), '168a5973294a28ac0bc9e9c62a57ab56');
  j2 := pg_temp.ask13g('0709', b, NULL);
  PERFORM pg_temp.eq13g('13g B2 B gets a package of their own', j2 <> j1, true);
  PERFORM pg_temp.eq13g('13g B2 B''s package made by B', (SELECT "nCreateId" FROM download."ProcessMaster" WHERE "nDPid" = j2), b);
  PERFORM pg_temp.eq13g('13g B2 B asks again: same package', pg_temp.ask13g('0709', b, NULL), j2);
  PERFORM pg_temp.eq13g('13g B2 A gets their own package back', pg_temp.ask13g('0709', a, '{"includes": ["annotate", "facts"]}'), j1);
  j3 := pg_temp.ask13g('0709', a, '{"includes": ["tags"]}');
  IF true THEN
    PERFORM pg_temp.eq13g('13g B2 A with other includes: a new package', j3 NOT IN (j1, j2), true);
  ELSE
    PERFORM pg_temp.eq13g('13g B2 A with other includes: includes are not read, own package', j3, j1);
  END IF;
  j4 := pg_temp.ask13g('0709', c, '{"includes": ["annotate", "facts"]}');
  PERFORM pg_temp.eq13g('13g B2 third member with A''s includes: a new package', j4 NOT IN (j1, j2, j3), true);
  PERFORM pg_temp.eq13g('13g B2 no new holder on A''s package',
    (SELECT count(*)::int FROM download."Users" u WHERE u."nDPid" = j1 AND u."nUserid" NOT IN (a, b)), 0);
  INSERT INTO t13g VALUES ('0709.patched', pg_temp.body13g());
  RAISE NOTICE 'PASS 13g B2 up: each member gets their own package; own package reused only with the same includes: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.up.sql
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g B2 second run: body unchanged', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = '0709.patched'));
  RAISE NOTICE 'PASS 13g B2 a second run changes nothing: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.down.sql
DO $$
DECLARE d uuid := gen_random_uuid(); jd uuid;
BEGIN
  PERFORM pg_temp.eq13g('13g B2 down: exact previous body', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = '0709.body'));
  jd := pg_temp.ask13g('0709', d, NULL);
  PERFORM pg_temp.eq13g('13g B2 down: the old reuse is back',
    EXISTS (SELECT 1 FROM download."ProcessMaster" p WHERE p."nDPid" = jd AND p."nCreateId" <> d), true);
  RAISE NOTICE 'PASS 13g B2 down: the exact previous body and the old reuse are back: OK';
END $$;
\ir 2026-12-13g_download_dedupe_per_person.down.sql
DO $$ BEGIN
  PERFORM pg_temp.eq13g('13g B2 second rollback: body unchanged', pg_temp.body13g(), (SELECT v FROM t13g WHERE k = '0709.body'));
  RAISE NOTICE 'PASS 13g B2 a second rollback changes nothing: OK';
END $$;


\echo '==== 2026-12-13g_download_dedupe_per_person: ALL PASS ===='
