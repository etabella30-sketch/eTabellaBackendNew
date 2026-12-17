-- =====================================================================================================================
-- S2 Phase 2 part 3 (content search list) regression on REAL data: a restored copy of the iso database, never
-- production.
--
--   psql -d etabella_scratch_s2_<x> -v before=<..._folder_hides_content_search_rollback.sql>
--        -v migration=<..._folder_hides_content_search.sql> -f <this file>
--
-- Elasticsearch is not needed: each call hands elastic.et_advance_search a list of real documents as the hits (each
-- with its own match count, so the order is fixed), first with production's body (-v before), then with the migration:
--   parity    members with no folder or file hide, not super admins, searching one shared section: the documents of
--             the section and the documents assigned into it: the same rows, columns and order as before;
--   casewide  the same people searching the whole case (all its documents as hits): every row they lose must be in a
--             private section they may not see; nothing of a shared section is lost;
--   super     a super admin with folder hides: folder hides do not limit them; their file hides do;
--   hider     a folder hider: documents of their hidden folders go, the rest of the section stays;
--   notmember a person not on the case: no row;
--   filehide  documents hidden on their own: no row;
--   private   documents of another member's private section: no row.
-- Every call is also checked against the rule itself: a row is kept exactly when the caller is a super admin or an
-- active member of the case whose access has not ended, and et_doc_visible lets them see the document; the order of
-- the kept rows is the order before. Its tables are session temp tables: it drops, deletes and leaves behind nothing;
-- it changes only elastic.et_advance_search (before, then the migration). Needs Phase 1 and the doc-open script.
-- =====================================================================================================================
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_%' THEN
    RAISE EXCEPTION 'S2 content-search regression: database % is not a scratch copy (etabella_scratch_s2_*)', current_database();
  END IF;
  IF to_regprocedure('public.et_doc_visible(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'S2 content-search regression: apply Phase 1 and the doc-open script first';
  END IF;
END $guard$;

\if :{?before}
\else
\echo == -v before is required (the content-search rollback script = the production state)
\quit
\endif
\if :{?migration}
\else
\echo == -v migration is required (the content-search migration)
\quit
\endif

\echo == installing the production state from :before
\i :before
SELECT md5(replace(pg_get_functiondef('public.et_doc_visible(uuid,uuid)'::regprocedure), chr(13), '')) AS doc_visible_md5_crless,
       md5(replace(pg_get_functiondef('elastic.et_advance_search(json,refcursor)'::regprocedure), chr(13), '')) AS advance_search_md5_crless;

CREATE TEMP TABLE oc(n serial PRIMARY KEY, cls text, who uuid, cas uuid, sec uuid, files jsonb, label text);
CREATE FUNCTION pg_temp.hits(ids uuid[]) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT coalesce(jsonb_agg(jsonb_build_object('nBundledetailid', x.id, 'matches', cardinality(ids) - x.o + 1) ORDER BY x.o), '[]')
    FROM unnest(ids) WITH ORDINALITY x(id, o)
$f$;

DO $gen$
DECLARE m record; cas uuid;
BEGIN
  -- members without hides in shared sections (the earlier regressions' sections and people)
  FOR m IN
    WITH secs(sec) AS (VALUES ('b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid), ('b375d44e-7cc1-4b07-9166-a2d6ac457325'),
                              ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899'), ('716f3dbc-ad45-4d7b-a495-f5ca823528cd'),
                              ('deb833f5-5274-497a-bbaa-e30124ab3602'), ('ffe9032e-e84f-461c-98f3-4a5238c0f4bf'))
    SELECT s.sec, sm."nCaseid" AS cas, x.u FROM secs s JOIN "SectionMaster" sm ON sm."nSectionid" = s.sec
    CROSS JOIN LATERAL (
      SELECT DISTINCT t."nUserid" u FROM "TeamRelation" t JOIN "UserMaster" um ON um."nUserid" = t."nUserid"
       WHERE t."nCaseid" = sm."nCaseid" AND t."cStatus" = 'A' AND NOT public.et_case_access_ended(t."nUserid", t."nCaseid")
         AND NOT coalesce(um."isAdmin", false)
         AND NOT EXISTS (SELECT 1 FROM "BMPermission" z WHERE z."nUserid" = t."nUserid")
         AND NOT EXISTS (SELECT 1 FROM "BDPermission" z WHERE z."nUserid" = t."nUserid")
       ORDER BY 1 LIMIT 2) x
    ORDER BY 1, 3
  LOOP
    INSERT INTO oc(cls, who, cas, sec, files, label)
    SELECT 'parity', m.u, m.cas, m.sec, pg_temp.hits(ARRAY(
             SELECT d."nBundledetailid" FROM "BundleDetail" d WHERE d."nSectionid" = m.sec AND d."cStatus" = 'C'
              ORDER BY d."nBundledetailid" LIMIT 300)), 'one shared section';
    INSERT INTO oc(cls, who, cas, sec, files, label)
    SELECT 'parity', m.u, m.cas, NULL, pg_temp.hits(ARRAY(
             SELECT d."nBundledetailid" FROM "BundleDetail" d WHERE d."nSectionid" = m.sec AND d."cStatus" = 'C'
              ORDER BY d."nBundledetailid" LIMIT 300)), 'documents of one shared section, the whole case searched';
    INSERT INTO oc(cls, who, cas, sec, files, label)
    SELECT 'casewide', m.u, m.cas, NULL, pg_temp.hits(ARRAY(
             SELECT d."nBundledetailid" FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
              WHERE s."nCaseid" = m.cas AND d."cStatus" = 'C' ORDER BY d."nBundledetailid" LIMIT 3000)), 'every document of the case';
  END LOOP;

  SELECT sm."nCaseid" INTO cas FROM "SectionMaster" sm WHERE sm."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1';
  -- folder hiders and a super admin with hides, in the hiders' section: hidden folders' documents first, then the rest
  FOR m IN SELECT * FROM (VALUES ('621686b2-ad4d-4efe-91a5-db3a40d60ddc'::uuid, 'hider'), ('23f6bf44-52db-4db3-939b-aaf34e5b8df7', 'notmember'),
                                 ('68ee25ad-4caf-4741-92bc-96b78f2a83b6', 'super')) v(u, cls) LOOP
    INSERT INTO oc(cls, who, cas, sec, files, label)
    SELECT m.cls, m.u, cas, NULL, pg_temp.hits(ARRAY(
             (SELECT d."nBundledetailid" FROM "BundleDetail" d
               WHERE d."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1' AND d."cStatus" = 'C'
                 AND d."nBundleid" IN (SELECT public.et_hidden_folder_ids(m.u)) ORDER BY 1 LIMIT 100)
             UNION ALL
             (SELECT d."nBundledetailid" FROM "BundleDetail" d
               WHERE d."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1' AND d."cStatus" = 'C'
                 AND d."nBundleid" NOT IN (SELECT public.et_hidden_folder_ids(m.u)) ORDER BY 1 LIMIT 100))),
           'hidden folders'' documents and others of the section';
  END LOOP;

  -- documents hidden on their own, asked by the person who hid them, in that document's case
  INSERT INTO oc(cls, who, cas, sec, files, label)
  SELECT 'filehide', x.u, x.cas, NULL, pg_temp.hits(x.ids), 'file hides'
    FROM (SELECT p."nUserid" u, s."nCaseid" cas, (array_agg(p."nBundledetailid" ORDER BY p."nBundledetailid"))[1:20] ids
            FROM "BDPermission" p JOIN "UserMaster" um ON um."nUserid" = p."nUserid"
            JOIN "BundleDetail" d ON d."nBundledetailid" = p."nBundledetailid" AND d."cStatus" = 'C'
            JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
           GROUP BY 1, 2 ORDER BY 1, 2 LIMIT 5) x;

  -- another member's private section (core / fact / transcript-fact bundle) with documents of its own
  INSERT INTO oc(cls, who, cas, sec, files, label)
  SELECT 'private', v.u, sm."nCaseid", NULL, pg_temp.hits(ARRAY(
           SELECT d."nBundledetailid" FROM "BundleDetail" d WHERE d."nSectionid" = v.sec AND d."cStatus" = 'C'
            ORDER BY d."nBundledetailid" LIMIT 100)), 'another member''s private section'
    FROM (VALUES ('165f3c55-00d5-465e-a983-97fb9cc010cf'::uuid, '1ca54b79-f80c-4c15-94f4-698624ffb270'::uuid),
                 ('1738c925-5190-47e7-915a-ea03d34f652a', 'a601c511-fac8-450e-9fca-cb128c9c3cb4'),
                 ('00d3c56b-ad07-4760-bd73-19e79b831138', '7bf58765-3a01-4599-976b-c067bdff2b33'),
                 ('03f9f6b7-d4c5-49b8-9663-946b61da5772', '13420d7e-8b4a-4b7b-ad8c-206414b06eed'),
                 ('84a77af8-6182-4de8-af03-c78a5411344a', 'e281f082-197a-48dc-bdc5-b02289888c90')) v(u, sec)
    JOIN "SectionMaster" sm ON sm."nSectionid" = v.sec;
END $gen$;
SELECT cls, count(*) AS calls, count(DISTINCT who) AS people, sum(jsonb_array_length(files)) AS hits
  FROM oc GROUP BY ROLLUP (cls) ORDER BY 1 NULLS LAST;

-- one call: the ids in cursor order and a fingerprint of every column of every row
CREATE FUNCTION pg_temp.adv(who uuid, cas uuid, sec uuid, files jsonb, OUT ids uuid[], OUT fp text) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc text := '';
BEGIN
  ids := '{}';
  SELECT elastic.et_advance_search(jsonb_strip_nulls(jsonb_build_object('nMasterid', who, 'nCaseid', cas, 'nSectionid', sec, 'jFiles', files))::json, 'adv') INTO c;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; ids := ids || (to_jsonb(r) ->> 'nBundledetailid')::uuid; acc := acc || to_jsonb(r)::text || E'\n'; END LOOP;
  CLOSE c;
  fp := md5(acc);
END $f$;

\timing on
CREATE TEMP TABLE rb AS SELECT o.n, r.* FROM oc o, LATERAL pg_temp.adv(o.who, o.cas, o.sec, o.files) r;
\timing off

-- the largest case on the copy, its first 10,000 documents as one hit list (the service sends one page of hits; this
-- is a worst case), a member of the case (timing only)
CREATE TEMP TABLE big AS
SELECT x.cas, x.u, pg_temp.hits(ARRAY(SELECT d."nBundledetailid" FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
                                       WHERE s."nCaseid" = x.cas AND d."cStatus" = 'C' ORDER BY 1 LIMIT 10000)) AS files
  FROM (SELECT s."nCaseid" cas, (SELECT t."nUserid" FROM "TeamRelation" t JOIN "UserMaster" um ON um."nUserid" = t."nUserid"
                                  WHERE t."nCaseid" = s."nCaseid" AND t."cStatus" = 'A' AND NOT coalesce(um."isAdmin", false)
                                    AND NOT public.et_case_access_ended(t."nUserid", t."nCaseid") ORDER BY 1 LIMIT 1) u
          FROM "BundleDetail" d JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid" WHERE d."cStatus" = 'C'
         GROUP BY 1 ORDER BY count(*) DESC LIMIT 1) x;
SELECT cas, u, jsonb_array_length(files) AS hits FROM big;
\echo == largest case, body before the migration:
\timing on
SELECT cardinality(r.ids) AS rows_before FROM big b, LATERAL pg_temp.adv(b.u, b.cas, NULL, b.files) r;
\timing off

\echo == applying :migration
\i :migration
SELECT md5(replace(pg_get_functiondef('elastic.et_advance_search(json,refcursor)'::regprocedure), chr(13), '')) AS advance_search_md5_after;

\timing on
CREATE TEMP TABLE ra AS SELECT o.n, r.* FROM oc o, LATERAL pg_temp.adv(o.who, o.cas, o.sec, o.files) r;
\timing off
\echo == largest case, body after the migration:
\timing on
SELECT cardinality(r.ids) AS rows_after FROM big b, LATERAL pg_temp.adv(b.u, b.cas, NULL, b.files) r;
\timing off

CREATE TEMP TABLE results(name text, ok boolean, detail text);
-- the rule, call by call: kept = member and et_doc_visible, in the order before
INSERT INTO results
SELECT format('%s %s: rule', o.cls, o.n), a.ids = coalesce(ARRAY(
         SELECT x.id FROM unnest(b.ids) WITH ORDINALITY x(id, k)
          WHERE (coalesce((SELECT um."isAdmin" FROM "UserMaster" um WHERE um."nUserid" = o.who), false)
                 OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = o.cas AND t."nUserid" = o.who AND t."cStatus" = 'A'
                              AND NOT public.et_case_access_ended(o.who, o.cas)))
            AND public.et_doc_visible(o.who, x.id) ORDER BY x.k), '{}'),
       format('%s: %s rows before, %s after', o.label, cardinality(b.ids), cardinality(a.ids))
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n);
INSERT INTO results
SELECT format('parity %s: same rows, columns and order', o.n), b.fp = a.fp,
       format('%s rows before, %s after (%s)', cardinality(b.ids), cardinality(a.ids), o.label)
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n) WHERE o.cls = 'parity';
INSERT INTO results
SELECT format('casewide %s: only private documents lost', o.n),
       NOT EXISTS (SELECT 1 FROM unnest(b.ids) x(id) JOIN "BundleDetail" d ON d."nBundledetailid" = x.id
                     JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid"
                    WHERE x.id <> ALL (a.ids) AND s."nUserid" IS NULL),
       format('%s rows before, %s after', cardinality(b.ids), cardinality(a.ids))
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n) WHERE o.cls = 'casewide';
INSERT INTO results
SELECT format('%s %s: no row after', o.cls, o.n), cardinality(a.ids) = 0, format('%s rows before, %s after', cardinality(b.ids), cardinality(a.ids))
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n) WHERE o.cls IN ('notmember', 'filehide', 'private');
INSERT INTO results
SELECT format('hider %s: hidden folders gone, the rest kept', o.n),
       NOT EXISTS (SELECT 1 FROM unnest(a.ids) x(id) JOIN "BundleDetail" d ON d."nBundledetailid" = x.id
                    WHERE d."nBundleid" IN (SELECT public.et_hidden_folder_ids(o.who)))
       AND cardinality(a.ids) > 0,
       format('%s rows before, %s after', cardinality(b.ids), cardinality(a.ids))
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n) WHERE o.cls = 'hider';
INSERT INTO results
SELECT format('super %s: folder hides do not limit, file hides do', o.n),
       a.ids = ARRAY(SELECT x.id FROM unnest(b.ids) WITH ORDINALITY x(id, k)
                      WHERE NOT EXISTS (SELECT 1 FROM "BDPermission" p WHERE p."nUserid" = o.who AND p."nBundledetailid" = x.id) ORDER BY x.k),
       format('%s rows before, %s after', cardinality(b.ids), cardinality(a.ids))
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n) WHERE o.cls = 'super';

SELECT o.cls, count(*) AS calls, sum(cardinality(b.ids)) AS rows_before, sum(cardinality(a.ids)) AS rows_after
  FROM oc o JOIN rb b USING (n) JOIN ra a USING (n) GROUP BY ROLLUP (o.cls) ORDER BY 1 NULLS LAST;
SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM results ORDER BY ok, name;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM results \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 content-search regression: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
