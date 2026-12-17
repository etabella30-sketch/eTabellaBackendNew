-- Test of dev_etabella_tech_uuid_2026-12-15_autolink_kinds.sql (migration C) on a THROWAWAY database only.
-- Each run makes its own schema (nothing is dropped), loads migration B's et_autolink_save (psql -v before=<file with
-- B's function>), optionally migration C (-v after=<file>), then checks every rule. Each check prints "PASS <name>";
-- the first failure stops the run. Without -v after it runs against B's version and fails (the RED step).
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

SELECT 'kinds_' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS') AS s \gset
CREATE SCHEMA :"s";
SET search_path = :"s", public;

CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid, "cFolder" text);
CREATE TABLE "BundleDetail" ("nBundledetailid" uuid PRIMARY KEY, "nBundleid" uuid, "nSectionid" uuid, "cTab" text, "cExhibitno" text,
                             "cFilename" text, "cPath" text, "cStatus" text, "cIsindex" boolean);
CREATE TABLE "HyperLink" ("nHLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid, "nUserid" uuid, "nUpdateid" uuid,
                          "cStatus" varchar DEFAULT 'A', "cType" varchar DEFAULT 'T', "dCreateDt" timestamp DEFAULT now(), "dUpdateDt" timestamp);
CREATE TABLE "Annotations" ("nAId" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "uuid" varchar, "type" varchar, "rects" jsonb, "lines" jsonb,
                            "page" int, "dCreateDt" timestamp DEFAULT now(), "nHLid" uuid, "isHyperlink" boolean DEFAULT false,
                            "nFSid" uuid, "nDocid" uuid);

INSERT INTO "SectionMaster" VALUES ('a1000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Master Bundle');
INSERT INTO "BundleDetail" VALUES
  ('d1000000-0000-0000-0000-000000000001', NULL, 'a1000000-0000-0000-0000-000000000001', 'A1', 'C-1 / R-1', 'Claim.pdf', 'doc/d1.pdf', 'C', false),
  ('d2000000-0000-0000-0000-000000000002', NULL, 'a1000000-0000-0000-0000-000000000001', 'A2', 'C-2', 'Reply.pdf', 'doc/d2.pdf', 'C', false),
  ('d3000000-0000-0000-0000-000000000003', NULL, 'a1000000-0000-0000-0000-000000000001', 'A3', NULL, 'Note.pdf', 'doc/d3.pdf', 'C', false);
-- A Mark on file 1 (no nHLid): never touched.
INSERT INTO "Annotations" ("nAId", "type", "rects", "lines", "page", "nHLid", "isHyperlink") VALUES
  ('a0000000-0000-0000-0000-0000000000aa', 'highlight', '[]', '[]', 1, NULL, false);

\i :before
\if :{?after}
\i :after
\endif

CREATE FUNCTION pg_temp.one(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record;
BEGIN
  c := public.et_autolink_save(p::json, 'c_save');
  FETCH c INTO r; CLOSE c;
  RETURN to_jsonb(r);
END $f$;
CREATE FUNCTION pg_temp.ok(name text, cond boolean, detail jsonb DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, COALESCE(detail::text, ''); END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;
-- The auto links of a file by kind, e.g. 'T:2,E:1'.
CREATE FUNCTION pg_temp.links(f uuid) RETURNS text LANGUAGE sql AS $f$
  SELECT 'T:' || count(*) FILTER (WHERE h."cType" = 'T') || ',E:' || count(*) FILTER (WHERE h."cType" = 'E')
    FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = f;
$f$;
SET client_min_messages = notice;

DO $t$
DECLARE
  C1 uuid := '11111111-1111-1111-1111-111111111111';
  D1 uuid := 'd1000000-0000-0000-0000-000000000001'; D2 uuid := 'd2000000-0000-0000-0000-000000000002';
  D3 uuid := 'd3000000-0000-0000-0000-000000000003'; U uuid := 'c0000000-0000-0000-0000-00000000000a';
  r jsonb; tUpd timestamp; eUpd timestamp; n int;
  LT jsonb := jsonb_build_object('page', 1, 'x0', 1, 'y0', 1, 'x1', 9, 'y1', 9, 'target', 'd2000000-0000-0000-0000-000000000002', 'kind', 'T');
  LE jsonb := jsonb_build_object('page', 2, 'x0', 1, 'y0', 1, 'x1', 9, 'y1', 9, 'target', 'd3000000-0000-0000-0000-000000000003', 'kind', 'E');
BEGIN
  -- Start: file 1 has 2 tab links and 1 exhibit link (a run of both kinds, without cKinds = as today).
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'nMasterid', U, 'jLinks', jsonb_build_array(LT, LT, LE)));
  PERFORM pg_temp.ok('without cKinds: both kinds are stored, as before', (r->>'msg')::int = 1 AND (r->>'nAdded')::int = 3
           AND pg_temp.links(D1) = 'T:2,E:1', r);
  PERFORM pg_temp.ok('the result says which kinds were replaced', r->>'cKinds' = 'TE', r);

  -- A tab run: replaces the tab links only, keeps the exhibit link.
  UPDATE "HyperLink" SET "dUpdateDt" = '2000-01-01' WHERE "nBundledetailid" = D1;
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'nMasterid', U, 'cKinds', 'T', 'jLinks', jsonb_build_array(LT)));
  PERFORM pg_temp.ok('tab run: replaces the tab links, keeps the exhibit links', (r->>'msg')::int = 1 AND (r->>'nRemoved')::int = 2
           AND (r->>'nAdded')::int = 1 AND pg_temp.links(D1) = 'T:1,E:1' AND r->>'cKinds' = 'T', r);
  SELECT "dUpdateDt" INTO eUpd FROM "HyperLink" WHERE "nBundledetailid" = D1 AND "cType" = 'E';
  SELECT "dUpdateDt" INTO tUpd FROM "HyperLink" WHERE "nBundledetailid" = D1 AND "cType" = 'T';
  PERFORM pg_temp.ok('tab run: the exhibit HyperLink row is not touched', eUpd = '2000-01-01' AND tUpd > '2000-01-01');

  -- An exhibit run: replaces the exhibit links only, keeps the tab links; a tab link sent in an exhibit run is dropped.
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'nMasterid', U, 'cKinds', 'E', 'jLinks', jsonb_build_array(LE, LE, LT)));
  PERFORM pg_temp.ok('exhibit run: replaces the exhibit links, keeps the tab links', (r->>'msg')::int = 1 AND (r->>'nRemoved')::int = 1
           AND (r->>'nAdded')::int = 2 AND pg_temp.links(D1) = 'T:1,E:2', r);
  PERFORM pg_temp.ok('exhibit run: a tab link sent is dropped, not stored', (r->>'nDropped')::int = 1, r);

  -- Both again (cKinds 'TE', also 'et' in any case): replaces both.
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'cKinds', 'et', 'jLinks', jsonb_build_array(LE)));
  PERFORM pg_temp.ok('both: replaces both kinds (lower case accepted)', (r->>'msg')::int = 1 AND (r->>'nRemoved')::int = 3
           AND pg_temp.links(D1) = 'T:0,E:1' AND r->>'cKinds' = 'TE', r);

  -- A kind the run does not link never gets a HyperLink row.
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D3, 'cKinds', 'T', 'jLinks', jsonb_build_array(LT)));
  SELECT count(*) INTO n FROM "HyperLink" WHERE "nBundledetailid" = D3;
  PERFORM pg_temp.ok('tab run on a new file: only a tab HyperLink row is made', (r->>'msg')::int = 1 AND n = 1
           AND EXISTS (SELECT 1 FROM "HyperLink" WHERE "nBundledetailid" = D3 AND "cType" = 'T'), r);

  -- An unknown kind refuses the call and changes nothing.
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'cKinds', 'X', 'jLinks', '[]'::jsonb));
  PERFORM pg_temp.ok('an unknown kind is refused and changes nothing', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.'
           AND pg_temp.links(D1) = 'T:0,E:1', r);

  -- An empty tab run removes the tab links only.
  r := pg_temp.one(jsonb_build_object('nCaseid', C1, 'nBundledetailid', D3, 'cKinds', 'E', 'jLinks', '[]'::jsonb));
  PERFORM pg_temp.ok('an exhibit run with no links keeps the tab links', (r->>'msg')::int = 1 AND (r->>'nRemoved')::int = 0
           AND pg_temp.links(D3) = 'T:1,E:0', r);

  PERFORM pg_temp.ok('a Mark is never touched', EXISTS (SELECT 1 FROM "Annotations" WHERE "nAId" = 'a0000000-0000-0000-0000-0000000000aa'));
  PERFORM pg_temp.ok('another file''s links are never touched', pg_temp.links(D2) = 'T:0,E:0');
END $t$;
