-- =====================================================================================================================
-- S2 Phase 2 part 2 (open a document by id) regression on REAL data: a restored copy of the iso database, never
-- production.
--
--   psql -d etabella_scratch_s2_<x> -v before=<..._folder_hides_doc_open_rollback.sql>
--        -v migration=<..._folder_hides_doc_open.sql> -f <this file>
--
-- It asks et_individual_doc_info about real documents for real people with production's body (-v before), applies the
-- migration, asks again, and asks the new gate et_can_access_filedata:
--   parity   members with no folder or file hide, not super admins, in shared sections: documents of the section and
--            documents assigned into it: the same row as before, and the gate allows each one;
--   hider    folder hiders: documents in their hidden folders: no row after, the gate refuses; documents of the same
--            section outside them: the same row, the gate allows; a super admin with hides: the same row, allowed;
--   filehide documents hidden on their own: no row before or after, the gate refuses;
--   private  documents of a private section (core / fact / transcript-fact bundle) a member of its case may not see:
--            no row after, the gate refuses;
--   notmember a hider who is not on the section's case: no row before or after, the gate refuses;
-- and it reports how many real Quick View shares (LocationShare) the gate would refuse, and why.
-- Its tables are session temp tables: it drops, deletes and leaves behind nothing; it changes only the procedure
-- bodies (before, then the migration). Needs the Phase 1 helpers.
-- =====================================================================================================================
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_%' THEN
    RAISE EXCEPTION 'S2 doc-open regression: database % is not a scratch copy (etabella_scratch_s2_*)', current_database();
  END IF;
  IF (SELECT count(*) FROM pg_proc WHERE proname IN ('et_hidden_folder_ids', 'et_section_visible')) < 2 THEN
    RAISE EXCEPTION 'S2 doc-open regression: apply the Phase 1 migration (search_folder_hides) first';
  END IF;
END $guard$;

\if :{?before}
\else
\echo == -v before is required (the doc-open rollback script = the production state)
\quit
\endif
\if :{?migration}
\else
\echo == -v migration is required (the doc-open migration)
\quit
\endif

\echo == installing the production state from :before
\i :before

CREATE TEMP TABLE oc(n serial PRIMARY KEY, cls text, who uuid, doc uuid, label text);
DO $gen$
DECLARE m record; member boolean;
BEGIN
  -- members without hides (the listing regression's people) in shared sections: 20 documents of the section, 5 assigned into it
  FOR m IN
    WITH secs(sec) AS (VALUES ('b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid), ('b375d44e-7cc1-4b07-9166-a2d6ac457325'),
                              ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899'), ('716f3dbc-ad45-4d7b-a495-f5ca823528cd'),
                              ('deb833f5-5274-497a-bbaa-e30124ab3602'), ('ffe9032e-e84f-461c-98f3-4a5238c0f4bf'))
    SELECT s.sec, x.u FROM secs s JOIN "SectionMaster" sm ON sm."nSectionid" = s.sec
    CROSS JOIN LATERAL (
      SELECT DISTINCT t."nUserid" u FROM "TeamRelation" t JOIN "UserMaster" um ON um."nUserid" = t."nUserid"
       WHERE t."nCaseid" = sm."nCaseid" AND t."cStatus" = 'A' AND NOT public.et_case_access_ended(t."nUserid", t."nCaseid")
         AND NOT coalesce(um."isAdmin", false)
         AND NOT EXISTS (SELECT 1 FROM "BMPermission" z WHERE z."nUserid" = t."nUserid")
         AND NOT EXISTS (SELECT 1 FROM "BDPermission" z WHERE z."nUserid" = t."nUserid")
       ORDER BY 1 LIMIT 2) x
    ORDER BY 1, 2
  LOOP
    INSERT INTO oc(cls, who, doc, label)
    SELECT 'parity', m.u, d."nBundledetailid", 'document of the section' FROM "BundleDetail" d
     WHERE d."nSectionid" = m.sec ORDER BY d."nBundledetailid" LIMIT 20;
    INSERT INTO oc(cls, who, doc, label)
    SELECT 'parity', m.u, a."nBundledetailid", 'assigned into the section' FROM "BDAssignment" a
      JOIN "BundleDetail" d ON d."nBundledetailid" = a."nBundledetailid"
     WHERE a."nSectionid" = m.sec AND d."nSectionid" <> m.sec ORDER BY a."nBundledetailid" LIMIT 5;
  END LOOP;

  -- folder hiders in Prvo Plinarsko and a super admin with hides there
  FOR m IN SELECT * FROM (VALUES ('621686b2-ad4d-4efe-91a5-db3a40d60ddc'::uuid, false), ('23f6bf44-52db-4db3-939b-aaf34e5b8df7', false),
                                 ('68ee25ad-4caf-4741-92bc-96b78f2a83b6', true)) v(u, sup) LOOP
    member := m.sup OR EXISTS (SELECT 1 FROM "TeamRelation" t JOIN "SectionMaster" s ON s."nCaseid" = t."nCaseid"
                                WHERE s."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1' AND t."nUserid" = m.u
                                  AND t."cStatus" = 'A' AND NOT public.et_case_access_ended(m.u, t."nCaseid"));
    INSERT INTO oc(cls, who, doc, label)
    SELECT CASE WHEN m.sup THEN 'parity' ELSE 'hider' END, m.u, d."nBundledetailid",
           CASE WHEN m.sup THEN 'super admin: document in a folder hidden from them' ELSE 'document in a hidden folder' END
      FROM "BundleDetail" d
     WHERE d."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'
       AND d."nBundleid" IN (SELECT public.et_hidden_folder_ids(m.u))
     ORDER BY d."nBundledetailid" LIMIT 20;
    INSERT INTO oc(cls, who, doc, label)
    SELECT CASE WHEN member THEN 'parity' ELSE 'notmember' END, m.u, d."nBundledetailid",
           'document of the section outside the hidden folders' FROM "BundleDetail" d
     WHERE d."nSectionid" = 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'
       AND d."nBundleid" NOT IN (SELECT public.et_hidden_folder_ids(m.u))
       AND NOT EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = m.u AND x."nBundledetailid" = d."nBundledetailid")
     ORDER BY d."nBundledetailid" LIMIT 10;
  END LOOP;

  -- documents hidden on their own
  INSERT INTO oc(cls, who, doc, label)
  SELECT 'filehide', x."nUserid", x."nBundledetailid", 'file hide' FROM "BDPermission" x
    JOIN "UserMaster" um ON um."nUserid" = x."nUserid" ORDER BY x."nUserid", x."nBundledetailid" LIMIT 20;

  -- private sections with documents of their own, and an active member of the case (not a super admin, not shared)
  -- who may not see them (found 2026-12-16 on the iso copy)
  INSERT INTO oc(cls, who, doc, label)
  SELECT 'private', v.u, d."nBundledetailid", 'another member''s private section' FROM (VALUES
      ('165f3c55-00d5-465e-a983-97fb9cc010cf'::uuid, '1ca54b79-f80c-4c15-94f4-698624ffb270'::uuid),   -- CB
      ('1738c925-5190-47e7-915a-ea03d34f652a', 'a601c511-fac8-450e-9fca-cb128c9c3cb4'),                 -- CF
      ('00d3c56b-ad07-4760-bd73-19e79b831138', '7bf58765-3a01-4599-976b-c067bdff2b33'),                 -- CF
      ('03f9f6b7-d4c5-49b8-9663-946b61da5772', '13420d7e-8b4a-4b7b-ad8c-206414b06eed'),                 -- TF
      ('84a77af8-6182-4de8-af03-c78a5411344a', 'e281f082-197a-48dc-bdc5-b02289888c90')) v(u, sec)       -- CF
  CROSS JOIN LATERAL (SELECT d."nBundledetailid" FROM "BundleDetail" d WHERE d."nSectionid" = v.sec
                       ORDER BY d."nBundledetailid" LIMIT 20) d;
END $gen$;
SELECT cls, count(*) AS calls, count(DISTINCT who) AS people FROM oc GROUP BY ROLLUP (cls) ORDER BY 1 NULLS LAST;

CREATE FUNCTION pg_temp.info(who uuid, doc uuid, OUT nrows int, OUT fp text) LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; acc text := '';
BEGIN
  nrows := 0;
  SELECT public.et_individual_doc_info(json_build_object('nMasterid', who, 'nBundledetailid', doc), 'info') INTO c;
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; nrows := nrows + 1; acc := acc || to_jsonb(r)::text || E'\n'; END LOOP;
  CLOSE c;
  fp := md5(acc);
END $f$;
CREATE FUNCTION pg_temp.gate(who uuid, doc uuid) RETURNS boolean LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; v boolean; n int := 0;
BEGIN
  EXECUTE 'SELECT x FROM public.et_can_access_filedata($1, ''gate'') x' INTO c USING json_build_object('nMasterid', who, 'nBundledetailid', doc);
  LOOP FETCH c INTO r; EXIT WHEN NOT FOUND; n := n + 1; v := r.allowed; END LOOP;
  CLOSE c;
  RETURN CASE WHEN n = 1 THEN v END;
END $f$;

\timing on
CREATE TEMP TABLE ib AS SELECT o.n, r.* FROM oc o, LATERAL pg_temp.info(o.who, o.doc) r;
\timing off

\echo == applying :migration
\i :migration

\timing on
CREATE TEMP TABLE ia AS SELECT o.n, r.* FROM oc o, LATERAL pg_temp.info(o.who, o.doc) r;
CREATE TEMP TABLE ga AS SELECT o.n, pg_temp.gate(o.who, o.doc) AS allowed FROM oc o;
\timing off

CREATE TEMP TABLE results(name text, ok boolean, detail text);
INSERT INTO results
SELECT format('%s %s: %s %s', o.cls, o.n, o.who, o.label),
       CASE o.cls WHEN 'parity' THEN b.nrows = 1 AND a.nrows = 1 AND b.fp = a.fp AND g.allowed IS TRUE
                  WHEN 'filehide' THEN b.nrows = 0 AND a.nrows = 0 AND g.allowed IS FALSE
                  WHEN 'notmember' THEN b.nrows = 0 AND a.nrows = 0 AND g.allowed IS FALSE
                  ELSE a.nrows = 0 AND g.allowed IS FALSE END,
       format('doc %s: rows before %s after %s, same row %s, gate %s', o.doc, b.nrows, a.nrows, b.fp = a.fp, coalesce(g.allowed::text, 'no answer'))
  FROM oc o JOIN ib b USING (n) JOIN ia a USING (n) JOIN ga g USING (n);

\pset footer off
\echo == doc info rows before and after, and the gate, per class
SELECT o.cls, count(*) AS calls, sum(b.nrows) AS rows_before, sum(a.nrows) AS rows_after,
       count(*) FILTER (WHERE g.allowed) AS gate_allows, count(*) FILTER (WHERE NOT g.allowed) AS gate_refuses
  FROM oc o JOIN ib b USING (n) JOIN ia a USING (n) JOIN ga g USING (n) GROUP BY ROLLUP (1) ORDER BY 1 NULLS LAST;

\echo == real Quick View shares (LocationShare): what the gate would answer the recipient, and why it refuses
CREATE TEMP TABLE qv AS
SELECT ls."nUserid" AS who, ls."nBundledetailid" AS doc, pg_temp.gate(ls."nUserid", ls."nBundledetailid") AS allowed,
       s."nCaseid" AS caseid,
       coalesce((SELECT um."isAdmin" FROM "UserMaster" um WHERE um."nUserid" = ls."nUserid"), false) AS sup,
       EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = s."nCaseid" AND t."nUserid" = ls."nUserid" AND t."cStatus" = 'A'
                 AND NOT public.et_case_access_ended(ls."nUserid", s."nCaseid")) AS member,
       public.et_doc_visible(ls."nUserid", ls."nBundledetailid") AS visible
  FROM "LocationShare" ls LEFT JOIN "BundleDetail" d ON d."nBundledetailid" = ls."nBundledetailid"
  LEFT JOIN "SectionMaster" s ON s."nSectionid" = d."nSectionid";
SELECT count(*) AS shares, count(*) FILTER (WHERE allowed) AS allowed,
       count(*) FILTER (WHERE NOT allowed AND caseid IS NULL) AS refused_no_document,
       count(*) FILTER (WHERE NOT allowed AND caseid IS NOT NULL AND NOT sup AND NOT member) AS refused_not_on_case,
       count(*) FILTER (WHERE NOT allowed AND (sup OR member) AND NOT visible) AS refused_hidden_from_recipient
  FROM qv;

SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, detail FROM results WHERE NOT ok ORDER BY name;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM results \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 doc-open regression: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
