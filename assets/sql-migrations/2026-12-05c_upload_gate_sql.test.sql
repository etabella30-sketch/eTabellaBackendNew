-- 2026-12-05c_upload_gate_sql.test.sql
--
-- Scratch-database test of the case-access SQL of the upload routes (roles per case, Phase 2, UL/UM step 1, SEC-U1):
--   UPLOAD_ROUTE_ACCESS_SQL  apps/coreapi/src/controllers/upload/upload-access.ts (every coreapi /upload route)
--   UPLOAD_JOBS_ACCESS_SQL   apps/upload/src/auth/upload-access.ts (upload app set-upload-status / upload-job)
-- Rule: an active TeamRelation row (cStatus 'A') on an active account (UserMaster.cStatus 'A'), or an active global
-- admin. No migration goes with it: the statements live in the apps.
--
-- Where it may run
-- ----------------
--   * ONLY in a NEW, EMPTY database whose name starts with etabella_scratch_roles_ (the throwaway Postgres on
--     127.0.0.1:25433). It refuses any other database (etabella_tech_uuid included), and a database that already has
--     a "UserMaster" table.
--   * It creates the few tables the statements read (only the columns they touch, plus keys), two cases with a
--     section, a bundle, an upload job and an upload row each, and users (member of A, active admin, member of B,
--     inactive row, inactive account, inactive admin, row with no status), then runs U01-U14 and J01-J11. Each check
--     prints "Unn ok" / "Jnn ok" or stops with an ERROR naming what it got.
--   * The statement texts below are copied verbatim from the apps; tools/ci/guards/upload-gate-sql.spec.ts fails when
--     they drift, so regenerate this file after changing either statement.
-- Needs psql and PostgreSQL 13 or later.
-- Run:
--   psql -h 127.0.0.1 -p 25433 -U postgres -d etabella_scratch_roles_<run> -v ON_ERROR_STOP=1 -f 2026-12-05c_upload_gate_sql.test.sql

\set ON_ERROR_STOP on
DO $guard$ BEGIN
  IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN
    RAISE EXCEPTION 'upload gate SQL test: refusing to run on database % (only a database whose name starts with etabella_scratch_roles_)', current_database();
  END IF;
  IF to_regclass('public."UserMaster"') IS NOT NULL THEN
    RAISE EXCEPTION 'upload gate SQL test: database % already has "UserMaster"; use a new, empty scratch database', current_database();
  END IF;
END $guard$;

CREATE TABLE public."UserMaster" ("nUserid" uuid PRIMARY KEY, "isAdmin" boolean DEFAULT false, "cStatus" text DEFAULT 'A');
CREATE TABLE public."CaseMaster" ("nCaseid" uuid PRIMARY KEY);
CREATE TABLE public."TeamRelation" ("nTRid" uuid DEFAULT gen_random_uuid() PRIMARY KEY, "nCaseid" uuid, "nUserid" uuid, "cStatus" text DEFAULT 'A');
CREATE TABLE public."SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE public."BundleMaster" ("nBundleid" uuid PRIMARY KEY, "nSectionid" uuid);
CREATE TABLE public."UploadMaster" ("nUPid" uuid PRIMARY KEY, "nCaseid" uuid);
CREATE TABLE public."UploadDetail" ("nUDid" uuid PRIMARY KEY, "nUPid" uuid);

-- Users: 11111111-1111-4111-8111-111111111111 member of A (two rows); 22222222-2222-4222-8222-222222222222 active global admin on no team; 33333333-3333-4333-8333-333333333333 member of B;
-- 44444444-4444-4444-8444-444444444444 inactive row of A; 55555555-5555-4555-8555-555555555555 active row of A on an inactive account; 66666666-6666-4666-8666-666666666666 global admin, inactive account; 77777777-7777-4777-8777-777777777777 row of A with no status.
INSERT INTO public."UserMaster" VALUES ('11111111-1111-4111-8111-111111111111', false, 'A'), ('22222222-2222-4222-8222-222222222222', true, 'A'), ('33333333-3333-4333-8333-333333333333', false, 'A'),
  ('44444444-4444-4444-8444-444444444444', false, 'A'), ('55555555-5555-4555-8555-555555555555', false, 'I'), ('66666666-6666-4666-8666-666666666666', true, 'I'), ('77777777-7777-4777-8777-777777777777', false, 'A');
INSERT INTO public."CaseMaster" VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'), ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
INSERT INTO public."TeamRelation" ("nCaseid", "nUserid", "cStatus") VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'A'), ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'A'), ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '33333333-3333-4333-8333-333333333333', 'A'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '44444444-4444-4444-8444-444444444444', 'I'), ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '55555555-5555-4555-8555-555555555555', 'A'), ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '77777777-7777-4777-8777-777777777777', NULL);
INSERT INTO public."SectionMaster" VALUES ('a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'), ('b5b5b5b5-b5b5-4b5b-8b5b-b5b5b5b5b5b5', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
INSERT INTO public."BundleMaster" VALUES ('a6a6a6a6-a6a6-4a6a-8a6a-a6a6a6a6a6a6', 'a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5'), ('b6b6b6b6-b6b6-4b6b-8b6b-b6b6b6b6b6b6', 'b5b5b5b5-b5b5-4b5b-8b5b-b5b5b5b5b5b5');
INSERT INTO public."UploadMaster" VALUES ('a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'), ('b7b7b7b7-b7b7-4b7b-8b7b-b7b7b7b7b7b7', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
INSERT INTO public."UploadDetail" VALUES ('a8a8a8a8-a8a8-4a8a-8a8a-a8a8a8a8a8a8', 'a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7'), ('b8b8b8b8-b8b8-4b8b-8b8b-b8b8b8b8b8b8', 'b7b7b7b7-b7b7-4b7b-8b7b-b7b7b7b7b7b7');

-- The statements, verbatim from the apps.
CREATE TEMP TABLE upload_gate_sql (name text PRIMARY KEY, sql text NOT NULL);

-- apps/coreapi/src/controllers/upload/upload-access.ts
INSERT INTO upload_gate_sql VALUES ('UPLOAD_ROUTE_ACCESS_SQL', $sql$
WITH r AS (
    SELECT
        (SELECT c."nCaseid" FROM "CaseMaster" c WHERE c."nCaseid" = $2::uuid) AS "nCaseCase",
        (SELECT s."nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = $3::uuid) AS "nSectionCase",
        ARRAY(
            SELECT s."nCaseid"
            FROM unnest($4::uuid[]) WITH ORDINALITY AS b("id", "n")
            LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."id"
            LEFT JOIN "SectionMaster" s ON s."nSectionid" = bm."nSectionid"
            ORDER BY b."n"
        ) AS "aBundleCases",
        (SELECT um."nCaseid" FROM "UploadMaster" um WHERE um."nUPid" = $5::uuid) AS "nUploadCase",
        (SELECT um."nCaseid" FROM "UploadDetail" ud JOIN "UploadMaster" um ON um."nUPid" = ud."nUPid" WHERE ud."nUDid" = $6::uuid) AS "nUploadRowCase"
), c AS (
    SELECT DISTINCT x."nCaseid"
    FROM r, unnest(ARRAY[r."nCaseCase", r."nSectionCase", r."nUploadCase", r."nUploadRowCase"] || r."aBundleCases") AS x("nCaseid")
    WHERE x."nCaseid" IS NOT NULL
)
SELECT r."nCaseCase"::text AS "nCaseCase",
       r."nSectionCase"::text AS "nSectionCase",
       r."aBundleCases"::text[] AS "aBundleCases",
       r."nUploadCase"::text AS "nUploadCase",
       r."nUploadRowCase"::text AS "nUploadRowCase",
       ARRAY(SELECT c."nCaseid"::text FROM c) AS "aCases",
       EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
       EXISTS (
           SELECT 1
           FROM c
           JOIN "TeamRelation" tr ON tr."nCaseid" = c."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
           JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
       ) AS "bMember"
FROM r
$sql$);

-- apps/upload/src/auth/upload-access.ts
INSERT INTO upload_gate_sql VALUES ('UPLOAD_JOBS_ACCESS_SQL', $sql$SELECT
  NOT EXISTS (SELECT 1 FROM unnest($2::uuid[]) AS m("id")
               WHERE NOT EXISTS (SELECT 1 FROM "UploadMaster" um WHERE um."nUPid" = m."id")) AS "bFound",
  (EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
    OR NOT EXISTS (SELECT 1 FROM unnest($2::uuid[]) AS m("id")
                    WHERE NOT EXISTS (SELECT 1 FROM "UploadMaster" um
                                        JOIN "TeamRelation" tr ON tr."nCaseid" = um."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
                                        JOIN "UserMaster" ut ON ut."nUserid" = tr."nUserid" AND ut."cStatus" = 'A'
                                       WHERE um."nUPid" = m."id"))) AS "bAllowed",
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
  ARRAY(SELECT DISTINCT um."nCaseid"::text FROM "UploadMaster" um WHERE um."nUPid" = ANY($2::uuid[])) AS "aCases"$sql$);

-- U01 UPLOAD_ROUTE_ACCESS_SQL: member, case only
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":true}'::jsonb THEN RAISE EXCEPTION 'U01 UPLOAD_ROUTE_ACCESS_SQL (member, case only): got %', got; END IF;
  RAISE NOTICE 'U01 ok';
END $t$;

-- U02 UPLOAD_ROUTE_ACCESS_SQL: member, section + bundle + upload job of the case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, NULL::text, 'a5a5a5a5-a5a5-4a5a-8a5a-a5a5a5a5a5a5'::text, ARRAY['a6a6a6a6-a6a6-4a6a-8a6a-a6a6a6a6a6a6']::text[], 'a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7'::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":null,"nSectionCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","aBundleCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"nUploadCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":true}'::jsonb THEN RAISE EXCEPTION 'U02 UPLOAD_ROUTE_ACCESS_SQL (member, section + bundle + upload job of the case): got %', got; END IF;
  RAISE NOTICE 'U02 ok';
END $t$;

-- U03 UPLOAD_ROUTE_ACCESS_SQL: member, upload row only
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, NULL::text, NULL::text, ARRAY[]::text[], NULL::text, 'a8a8a8a8-a8a8-4a8a-8a8a-a8a8a8a8a8a8'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":null,"nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":true}'::jsonb THEN RAISE EXCEPTION 'U03 UPLOAD_ROUTE_ACCESS_SQL (member, upload row only): got %', got; END IF;
  RAISE NOTICE 'U03 ok';
END $t$;

-- U04 UPLOAD_ROUTE_ACCESS_SQL: member of another case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U04 UPLOAD_ROUTE_ACCESS_SQL (member of another case): got %', got; END IF;
  RAISE NOTICE 'U04 ok';
END $t$;

-- U05 UPLOAD_ROUTE_ACCESS_SQL: active global admin on no team
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":true,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U05 UPLOAD_ROUTE_ACCESS_SQL (active global admin on no team): got %', got; END IF;
  RAISE NOTICE 'U05 ok';
END $t$;

-- U06 UPLOAD_ROUTE_ACCESS_SQL: global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U06 UPLOAD_ROUTE_ACCESS_SQL (global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'U06 ok';
END $t$;

-- U07 UPLOAD_ROUTE_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U07 UPLOAD_ROUTE_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'U07 ok';
END $t$;

-- U08 UPLOAD_ROUTE_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U08 UPLOAD_ROUTE_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'U08 ok';
END $t$;

-- U09 UPLOAD_ROUTE_ACCESS_SQL: TeamRelation row with no status
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '77777777-7777-4777-8777-777777777777'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U09 UPLOAD_ROUTE_ACCESS_SQL (TeamRelation row with no status): got %', got; END IF;
  RAISE NOTICE 'U09 ok';
END $t$;

-- U10 UPLOAD_ROUTE_ACCESS_SQL: case of one case, section of another (two cases)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, 'b5b5b5b5-b5b5-4b5b-8b5b-b5b5b5b5b5b5'::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"],"bAdmin":false,"bMember":true}'::jsonb THEN RAISE EXCEPTION 'U10 UPLOAD_ROUTE_ACCESS_SQL (case of one case, section of another (two cases)): got %', got; END IF;
  RAISE NOTICE 'U10 ok';
END $t$;

-- U11 UPLOAD_ROUTE_ACCESS_SQL: bundles: one of the case, one unknown, one of another case (order kept)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::text, NULL::text, ARRAY['a6a6a6a6-a6a6-4a6a-8a6a-a6a6a6a6a6a6', 'deadbeef-dead-4bee-8eef-deadbeefdead', 'b6b6b6b6-b6b6-4b6b-8b6b-b6b6b6b6b6b6']::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","nSectionCase":null,"aBundleCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",null,"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"],"nUploadCase":null,"nUploadRowCase":null,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"],"bAdmin":false,"bMember":true}'::jsonb THEN RAISE EXCEPTION 'U11 UPLOAD_ROUTE_ACCESS_SQL (bundles: one of the case, one unknown, one of another case (order kept)): got %', got; END IF;
  RAISE NOTICE 'U11 ok';
END $t$;

-- U12 UPLOAD_ROUTE_ACCESS_SQL: unknown upload job
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, NULL::text, NULL::text, ARRAY[]::text[], 'deadbeef-dead-4bee-8eef-deadbeefdead'::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":null,"nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":[],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U12 UPLOAD_ROUTE_ACCESS_SQL (unknown upload job): got %', got; END IF;
  RAISE NOTICE 'U12 ok';
END $t$;

-- U13 UPLOAD_ROUTE_ACCESS_SQL: unknown case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, 'deadbeef-dead-4bee-8eef-deadbeefdead'::text, NULL::text, ARRAY[]::text[], NULL::text, NULL::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":null,"nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":null,"aCases":[],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U13 UPLOAD_ROUTE_ACCESS_SQL (unknown case): got %', got; END IF;
  RAISE NOTICE 'U13 ok';
END $t$;

-- U14 UPLOAD_ROUTE_ACCESS_SQL: upload row of another case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_ROUTE_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, NULL::text, NULL::text, ARRAY[]::text[], NULL::text, 'b8b8b8b8-b8b8-4b8b-8b8b-b8b8b8b8b8b8'::text;
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"nCaseCase":null,"nSectionCase":null,"aBundleCases":[],"nUploadCase":null,"nUploadRowCase":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","aCases":["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"],"bAdmin":false,"bMember":false}'::jsonb THEN RAISE EXCEPTION 'U14 UPLOAD_ROUTE_ACCESS_SQL (upload row of another case): got %', got; END IF;
  RAISE NOTICE 'U14 ok';
END $t$;

-- J01 UPLOAD_JOBS_ACCESS_SQL: member, a job of their case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":true,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J01 UPLOAD_JOBS_ACCESS_SQL (member, a job of their case): got %', got; END IF;
  RAISE NOTICE 'J01 ok';
END $t$;

-- J02 UPLOAD_JOBS_ACCESS_SQL: member, jobs of two cases
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7', 'b7b7b7b7-b7b7-4b7b-8b7b-b7b7b7b7b7b7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"]}'::jsonb THEN RAISE EXCEPTION 'J02 UPLOAD_JOBS_ACCESS_SQL (member, jobs of two cases): got %', got; END IF;
  RAISE NOTICE 'J02 ok';
END $t$;

-- J03 UPLOAD_JOBS_ACCESS_SQL: member of another case
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '33333333-3333-4333-8333-333333333333'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J03 UPLOAD_JOBS_ACCESS_SQL (member of another case): got %', got; END IF;
  RAISE NOTICE 'J03 ok';
END $t$;

-- J04 UPLOAD_JOBS_ACCESS_SQL: active global admin
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, ARRAY['b7b7b7b7-b7b7-4b7b-8b7b-b7b7b7b7b7b7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":true,"bAdmin":true,"aCases":["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"]}'::jsonb THEN RAISE EXCEPTION 'J04 UPLOAD_JOBS_ACCESS_SQL (active global admin): got %', got; END IF;
  RAISE NOTICE 'J04 ok';
END $t$;

-- J05 UPLOAD_JOBS_ACCESS_SQL: member, unknown job
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, ARRAY['deadbeef-dead-4bee-8eef-deadbeefdead']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":false,"bAllowed":false,"bAdmin":false,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'J05 UPLOAD_JOBS_ACCESS_SQL (member, unknown job): got %', got; END IF;
  RAISE NOTICE 'J05 ok';
END $t$;

-- J06 UPLOAD_JOBS_ACCESS_SQL: member, a job of their case and an unknown job
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '11111111-1111-4111-8111-111111111111'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7', 'deadbeef-dead-4bee-8eef-deadbeefdead']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":false,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J06 UPLOAD_JOBS_ACCESS_SQL (member, a job of their case and an unknown job): got %', got; END IF;
  RAISE NOTICE 'J06 ok';
END $t$;

-- J07 UPLOAD_JOBS_ACCESS_SQL: active admin, unknown job (found is false)
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '22222222-2222-4222-8222-222222222222'::text, ARRAY['deadbeef-dead-4bee-8eef-deadbeefdead']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":false,"bAllowed":true,"bAdmin":true,"aCases":[]}'::jsonb THEN RAISE EXCEPTION 'J07 UPLOAD_JOBS_ACCESS_SQL (active admin, unknown job (found is false)): got %', got; END IF;
  RAISE NOTICE 'J07 ok';
END $t$;

-- J08 UPLOAD_JOBS_ACCESS_SQL: global admin with an inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '66666666-6666-4666-8666-666666666666'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J08 UPLOAD_JOBS_ACCESS_SQL (global admin with an inactive account): got %', got; END IF;
  RAISE NOTICE 'J08 ok';
END $t$;

-- J09 UPLOAD_JOBS_ACCESS_SQL: inactive TeamRelation row
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '44444444-4444-4444-8444-444444444444'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J09 UPLOAD_JOBS_ACCESS_SQL (inactive TeamRelation row): got %', got; END IF;
  RAISE NOTICE 'J09 ok';
END $t$;

-- J10 UPLOAD_JOBS_ACCESS_SQL: active row, inactive account
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '55555555-5555-4555-8555-555555555555'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J10 UPLOAD_JOBS_ACCESS_SQL (active row, inactive account): got %', got; END IF;
  RAISE NOTICE 'J10 ok';
END $t$;

-- J11 UPLOAD_JOBS_ACCESS_SQL: TeamRelation row with no status
DO $t$ DECLARE got jsonb; BEGIN
  EXECUTE 'SELECT to_jsonb(r) FROM (' || (SELECT sql FROM upload_gate_sql WHERE name = 'UPLOAD_JOBS_ACCESS_SQL') || ') r' INTO got USING '77777777-7777-4777-8777-777777777777'::text, ARRAY['a7a7a7a7-a7a7-4a7a-8a7a-a7a7a7a7a7a7']::text[];
  IF got ? 'aCases' THEN got := jsonb_set(got, '{aCases}', COALESCE((SELECT jsonb_agg(v ORDER BY v) FROM jsonb_array_elements_text(got->'aCases') v), '[]'::jsonb)); END IF;
  IF got IS DISTINCT FROM '{"bFound":true,"bAllowed":false,"bAdmin":false,"aCases":["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]}'::jsonb THEN RAISE EXCEPTION 'J11 UPLOAD_JOBS_ACCESS_SQL (TeamRelation row with no status): got %', got; END IF;
  RAISE NOTICE 'J11 ok';
END $t$;

\echo 'upload gate SQL test: all checks passed'
