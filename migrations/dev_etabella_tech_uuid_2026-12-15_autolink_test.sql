-- Test of dev_etabella_tech_uuid_2026-12-15_autolink.sql on a THROWAWAY database (etabella_rg) only.
-- Creates minimal stand-ins of SectionMaster, BundleMaster, BundleDetail, HyperLink and Annotations, runs the migration
-- (psql -v after=<file>), then checks every rule. Each check prints "PASS <name>"; the first failure stops the run.
-- Without -v after the procedures are missing and the run fails (the RED step).
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

CREATE TABLE "SectionMaster" ("nSectionid" uuid PRIMARY KEY, "nCaseid" uuid, "cFolder" text);
CREATE TABLE "BundleMaster" ("nBundleid" uuid PRIMARY KEY, "nParentBundleid" uuid, "nSectionid" uuid, "cBundlename" text, "cBundletag" text);
CREATE TABLE "BundleDetail" ("nBundledetailid" uuid PRIMARY KEY, "nBundleid" uuid, "nSectionid" uuid, "cTab" text, "cExhibitno" text,
                             "cFilename" text, "cPath" text, "cStatus" text, "cIsindex" boolean);
CREATE TABLE "HyperLink" ("nHLid" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "nBundledetailid" uuid, "nUserid" uuid, "nUpdateid" uuid,
                          "cStatus" varchar DEFAULT 'A', "cType" varchar DEFAULT 'T', "dCreateDt" timestamp DEFAULT now(), "dUpdateDt" timestamp);
CREATE TABLE "Annotations" ("nAId" uuid PRIMARY KEY DEFAULT gen_random_uuid(), "uuid" varchar, "type" varchar, "rects" jsonb, "lines" jsonb,
                            "page" int, "dCreateDt" timestamp DEFAULT now(), "nHLid" uuid, "isHyperlink" boolean DEFAULT false,
                            "nFSid" uuid, "nDocid" uuid);

-- Case 1: section S1 (folders F1 > F2, and F3); case 2: section S2.
INSERT INTO "SectionMaster" VALUES ('a1000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Master Bundle'),
                                   ('a2000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'Other case');
INSERT INTO "BundleMaster" VALUES ('b1000000-0000-0000-0000-000000000001', NULL, 'a1000000-0000-0000-0000-000000000001', 'Claimant', 'DA1'),
                                  ('b2000000-0000-0000-0000-000000000002', 'b1000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', 'Witness', NULL),
                                  ('b3000000-0000-0000-0000-000000000003', NULL, 'a1000000-0000-0000-0000-000000000001', 'Respondent', 'DB'),
                                  ('b9000000-0000-0000-0000-000000000009', NULL, 'a2000000-0000-0000-0000-000000000002', 'Elsewhere', NULL);
INSERT INTO "BundleDetail" VALUES
  ('d1000000-0000-0000-0000-000000000001', 'b1000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', 'A1', NULL, 'Claim.pdf', 'doc/c1/d1.pdf', 'C', false),
  ('d2000000-0000-0000-0000-000000000002', 'b2000000-0000-0000-0000-000000000002', 'a1000000-0000-0000-0000-000000000001', ' A2 ', 'C-2', 'Statement.pdf', 'doc/c1/d2.PDF', 'C', NULL),
  ('d3000000-0000-0000-0000-000000000003', 'b3000000-0000-0000-0000-000000000003', 'a1000000-0000-0000-0000-000000000001', 'B1', NULL, 'Defence.pdf', 'doc/c1/d3.pdf', 'C', false),
  ('d4000000-0000-0000-0000-000000000004', 'b1000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', 'A3', NULL, 'Note.docx', 'doc/c1/d4.docx', 'C', false),
  ('d5000000-0000-0000-0000-000000000005', 'b1000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', 'A4', NULL, 'Broken.pdf', 'doc/c1/d5.pdf', 'F', false),
  ('d6000000-0000-0000-0000-000000000006', 'b1000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', NULL, 'IX', 'Index.pdf', 'doc/c1/d6.pdf', 'C', true),
  ('d7000000-0000-0000-0000-000000000007', 'b1000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-000000000001', '', '  ', 'NoRef.pdf', 'doc/c1/d7.pdf', 'C', false),
  ('e1000000-0000-0000-0000-000000000001', 'b9000000-0000-0000-0000-000000000009', 'a2000000-0000-0000-0000-000000000002', 'A1', NULL, 'Theirs.pdf', 'doc/c2/e1.pdf', 'C', false);

-- Existing rows that a save must never touch: a Mark on d1 (no nHLid) and an old auto link of d3.
INSERT INTO "HyperLink" ("nHLid", "nBundledetailid", "cStatus", "cType") VALUES ('f3000000-0000-0000-0000-000000000003', 'd3000000-0000-0000-0000-000000000003', 'C', 'T');
INSERT INTO "Annotations" ("nAId", "type", "rects", "lines", "page", "nHLid", "isHyperlink") VALUES
  ('a0000000-0000-0000-0000-0000000000aa', 'highlight', '[]', '[]', 1, NULL, false),
  ('a0000000-0000-0000-0000-0000000000bb', 'strikeout', '[]', '[]', 2, 'f3000000-0000-0000-0000-000000000003', true);

\if :{?after}
\i :after
\endif

CREATE FUNCTION pg_temp.one(fn text, p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, %L)', fn, 'c_' || fn) INTO c USING p;
  FETCH c INTO r; CLOSE c;
  RETURN to_jsonb(r);
END $f$;
CREATE FUNCTION pg_temp.ok(name text, cond boolean, detail jsonb DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %: %', name, COALESCE(detail::text, ''); END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;
SET client_min_messages = notice;

DO $t$
DECLARE
  C1 uuid := '11111111-1111-1111-1111-111111111111'; C2 uuid := '22222222-2222-2222-2222-222222222222';
  S1 uuid := 'a1000000-0000-0000-0000-000000000001'; S2 uuid := 'a2000000-0000-0000-0000-000000000002';
  F1 uuid := 'b1000000-0000-0000-0000-000000000001'; F3 uuid := 'b3000000-0000-0000-0000-000000000003';
  D1 uuid := 'd1000000-0000-0000-0000-000000000001'; D2 uuid := 'd2000000-0000-0000-0000-000000000002';
  D3 uuid := 'd3000000-0000-0000-0000-000000000003'; D6 uuid := 'd6000000-0000-0000-0000-000000000006';
  E1 uuid := 'e1000000-0000-0000-0000-000000000001'; U uuid := 'c0000000-0000-0000-0000-00000000000a';
  r jsonb; ids jsonb; rects jsonb;
BEGIN
  -- ---------- et_autolink_scope ----------
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', 'x', 'nSectionid', S1));
  PERFORM pg_temp.ok('scope: a request that is not valid', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1));
  PERFORM pg_temp.ok('scope: the section is required', (r->>'msg')::int = -1, r);
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S2));
  PERFORM pg_temp.ok('scope: section of another case', (r->>'msg')::int = -1 AND r->>'value' = 'The section is not in this case.', r);
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'nBundleid', 'b9000000-0000-0000-0000-000000000009'));
  PERFORM pg_temp.ok('scope: folder of another section', (r->>'msg')::int = -1 AND r->>'value' = 'The folder is not in this section.', r);
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'nBundledetailid', E1));
  PERFORM pg_temp.ok('scope: file of another section', (r->>'msg')::int = -1 AND r->>'value' = 'The file is not in this section.', r);
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'nBundleid', F3, 'nBundledetailid', D1));
  PERFORM pg_temp.ok('scope: file outside the folder named', (r->>'msg')::int = -1 AND r->>'value' = 'The file is not in this section.', r);

  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1));
  SELECT jsonb_agg(f->>'id' ORDER BY f->>'id') INTO ids FROM jsonb_array_elements(r->'jFiles') f;
  PERFORM pg_temp.ok('scope: whole section = its finished PDFs, not index files', (r->>'msg')::int = 1
           AND ids = jsonb_build_array(D1, D2, D3, 'd7000000-0000-0000-0000-000000000007'), r);
  PERFORM pg_temp.ok('scope: a file carries its storage key and tab', r->'jFiles' @> jsonb_build_array(
           jsonb_build_object('id', D2, 'key', 'doc/c1/d2.PDF', 'tab', 'A2', 'name', 'Statement.pdf')), r);
  PERFORM pg_temp.ok('scope: label of a whole section', r->>'cScope' = 'Master Bundle (whole section)', r);
  SELECT jsonb_agg(x->>'id' ORDER BY x->>'id') INTO ids FROM jsonb_array_elements(r->'jRefs') x;
  PERFORM pg_temp.ok('scope: references = finished files of the whole case with a tab or exhibit no.',
           ids = jsonb_build_array(D1, D2, D3, 'd4000000-0000-0000-0000-000000000004', D6), r->'jRefs');
  PERFORM pg_temp.ok('scope: references are trimmed, blank is null', r->'jRefs' @> jsonb_build_array(
           jsonb_build_object('id', D2, 'tab', 'A2', 'exhibit', 'C-2'), jsonb_build_object('id', D6, 'tab', NULL, 'exhibit', 'IX')), r->'jRefs');

  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'nBundleid', F1));
  SELECT jsonb_agg(f->>'id' ORDER BY f->>'id') INTO ids FROM jsonb_array_elements(r->'jFiles') f;
  PERFORM pg_temp.ok('scope: a folder takes its sub-folders too', ids = jsonb_build_array(D1, D2, 'd7000000-0000-0000-0000-000000000007'), r);
  PERFORM pg_temp.ok('scope: label of a folder', r->>'cScope' = 'DA1 Claimant and its folders', r);

  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'nBundledetailid', D6));
  PERFORM pg_temp.ok('scope: an index file picked on its own is linked', jsonb_array_length(r->'jFiles') = 1
           AND r->'jFiles'->0->>'id' = D6::text AND r->>'cScope' = 'Index.pdf', r);
  r := pg_temp.one('et_autolink_scope', jsonb_build_object('nCaseid', C1, 'nSectionid', S1, 'nBundledetailid', 'd4000000-0000-0000-0000-000000000004'));
  PERFORM pg_temp.ok('scope: a file that is not a PDF gives no file', (r->>'msg')::int = 1 AND jsonb_array_length(r->'jFiles') = 0, r);

  -- ---------- et_autolink_save ----------
  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'jLinks', '{}'::jsonb));
  PERFORM pg_temp.ok('save: links must be a list', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', E1, 'jLinks', '[]'::jsonb));
  PERFORM pg_temp.ok('save: file of another case', (r->>'msg')::int = -1 AND r->>'value' = 'The file is not in this case.', r);

  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'nMasterid', U, 'jLinks', jsonb_build_array(
         jsonb_build_object('page', 1, 'x0', 10, 'y0', 20, 'x1', 40, 'y1', 32, 'target', D2, 'kind', 'T', 'toPage', NULL, 'toPage2', NULL, 'toLine', NULL, 'toLine2', NULL),
         jsonb_build_object('page', 3, 'x0', 50.5, 'y0', 60, 'x1', 80, 'y1', 71.25, 'target', D2, 'kind', 'E', 'toPage', 5, 'toPage2', 7, 'toLine', 3, 'toLine2', 10),
         jsonb_build_object('page', 1, 'x0', 1, 'y0', 1, 'x1', 2, 'y1', 2, 'target', E1, 'kind', 'T'),
         jsonb_build_object('page', 0, 'x0', 1, 'y0', 1, 'x1', 2, 'y1', 2, 'target', D2, 'kind', 'T'),
         jsonb_build_object('page', 1, 'x0', 5, 'y0', 1, 'x1', 2, 'y1', 2, 'target', D2, 'kind', 'T'),
         jsonb_build_object('page', 1, 'x0', 1, 'y0', 1, 'x1', 2, 'y1', 2, 'target', D2, 'kind', 'X'))));
  PERFORM pg_temp.ok('save: links inside the case are stored, others dropped', (r->>'msg')::int = 1 AND (r->>'nAdded')::int = 2
           AND (r->>'nDropped')::int = 4 AND (r->>'nRemoved')::int = 0, r);
  SELECT jsonb_agg(a."rects"->0 ORDER BY a."page") INTO rects FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid"
   WHERE h."nBundledetailid" = D1;
  PERFORM pg_temp.ok('save: rect stored as 2.0 (x, y = bottom, width, height, redirect page 1 by default, page2 0)',
           rects->0 = jsonb_build_object('x', 10, 'y', 32, 'width', 30, 'height', 12, 'redirectpage', 1, 'redirectpage2', 0,
                                         'redirectline', NULL, 'redirectline2', NULL, 'bundledetailid', D2), rects);
  PERFORM pg_temp.ok('save: pin cite and lines kept', rects->1 = jsonb_build_object('x', 50.5, 'y', 71.25, 'width', 29.5, 'height', 11.25,
           'redirectpage', 5, 'redirectpage2', 7, 'redirectline', 3, 'redirectline2', 10, 'bundledetailid', D2), rects);
  PERFORM pg_temp.ok('save: rows are hyperlink strikeouts with 1-based pages and no lines', NOT EXISTS (
           SELECT 1 FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = D1
            AND NOT (a."type" = 'strikeout' AND a."isHyperlink" AND a."lines" = '[]'::jsonb AND a."page" IN (1, 3) AND a."uuid" IS NOT NULL)));
  PERFORM pg_temp.ok('save: one HyperLink row per kind, finished, by whom', (SELECT count(*) FROM "HyperLink" WHERE "nBundledetailid" = D1) = 2
           AND NOT EXISTS (SELECT 1 FROM "HyperLink" WHERE "nBundledetailid" = D1 AND ("cStatus" <> 'C' OR "cType" NOT IN ('T','E')))
           AND EXISTS (SELECT 1 FROM "HyperLink" h JOIN "Annotations" a ON a."nHLid" = h."nHLid" WHERE h."nBundledetailid" = D1
                        AND h."cType" = 'E' AND a."page" = 3));

  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'nMasterid', U, 'jLinks', jsonb_build_array(
         jsonb_build_object('page', 2, 'x0', 1, 'y0', 1, 'x1', 9, 'y1', 9, 'target', D3, 'kind', 'T'))));
  PERFORM pg_temp.ok('save again: the file''s earlier auto links are replaced', (r->>'nRemoved')::int = 2 AND (r->>'nAdded')::int = 1
           AND (SELECT count(*) FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = D1) = 1, r);
  PERFORM pg_temp.ok('save again: HyperLink rows are reused, not added', (SELECT count(*) FROM "HyperLink" WHERE "nBundledetailid" = D1) = 2
           AND EXISTS (SELECT 1 FROM "HyperLink" WHERE "nBundledetailid" = D1 AND "nUpdateid" = U AND "dUpdateDt" IS NOT NULL));
  PERFORM pg_temp.ok('save: a Mark and another file''s auto links are never touched',
           EXISTS (SELECT 1 FROM "Annotations" WHERE "nAId" = 'a0000000-0000-0000-0000-0000000000aa')
           AND EXISTS (SELECT 1 FROM "Annotations" WHERE "nAId" = 'a0000000-0000-0000-0000-0000000000bb'));

  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'jLinks', jsonb_build_array(
         jsonb_build_object('page', 1, 'x0', 1, 'y0', 1, 'x1', 2, 'y1', 2, 'target', 'not-a-uuid', 'kind', 'T'))));
  PERFORM pg_temp.ok('save: a link that cannot be read refuses the whole call and changes nothing',
           (r->>'msg')::int = -1 AND r->>'value' = 'The links are not valid.'
           AND (SELECT count(*) FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = D1) = 1, r);

  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1,
         'jLinks', (SELECT jsonb_agg(jsonb_build_object('page', 1, 'x0', 1, 'y0', 1, 'x1', 2, 'y1', 2, 'target', D2, 'kind', 'T'))
                      FROM generate_series(1, 50001))));
  PERFORM pg_temp.ok('save: more than 50000 links in one file is refused', (r->>'msg')::int = -1 AND r->>'value' = 'Too many links in one file.', r);

  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'jLinks', '[]'::jsonb));
  PERFORM pg_temp.ok('save: no links left = the file has no auto links', (r->>'msg')::int = 1 AND (r->>'nRemoved')::int = 1
           AND NOT EXISTS (SELECT 1 FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = D1), r);

  -- the hyperlink app's database layer (QueryBuilder) sends every j... field as JSON TEXT, not as a list (e2e 2026-12-15)
  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'nMasterid', U, 'jLinks',
         jsonb_build_array(jsonb_build_object('page', 1, 'x0', 10, 'y0', 20, 'x1', 40, 'y1', 32, 'target', D2, 'kind', 'T'))::text));
  PERFORM pg_temp.ok('save: links sent as JSON text, as the app sends them, are stored', (r->>'msg')::int = 1 AND (r->>'nAdded')::int = 1
           AND (SELECT count(*) FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = D1) = 1, r);
  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'jLinks', '{"page":1}'));
  PERFORM pg_temp.ok('save: links text that is not a list is refused', (r->>'msg')::int = -1 AND r->>'value' = 'The request is not valid.', r);
  r := pg_temp.one('et_autolink_save', jsonb_build_object('nCaseid', C1, 'nBundledetailid', D1, 'jLinks', 'not json'));
  PERFORM pg_temp.ok('save: links text that is not JSON is refused and changes nothing', (r->>'msg')::int = -1
           AND (SELECT count(*) FROM "Annotations" a JOIN "HyperLink" h ON h."nHLid" = a."nHLid" WHERE h."nBundledetailid" = D1) = 1, r);

  PERFORM pg_temp.ok('index on Annotations.nHLid', EXISTS (SELECT 1 FROM pg_indexes WHERE tablename = 'Annotations'
           AND indexname = 'Annotations_nHLid_idx'));
END $t$;
