-- =====================================================================================================================
-- S2 Phase 2 (listing) regression on REAL data: a restored copy of the iso database, never production.
--
--   psql -d etabella_scratch_s2_<x> -v before=<..._folder_hides_listing_rollback.sql>
--        -v migration=<..._folder_hides_listing.sql> -f <this file>
--
-- It records what the four listing procedures answer real people in real sections with production's bodies (-v before),
-- applies the migration, asks again and compares:
--   parity   members with no folder hide, no file hide, not super admins (and private-section owners and the people the
--            section is shared with): byte-identical answers, page by page.
--   hider    people with folder or file hides (and a super admin with hides): only rows removed.
--   private  someone else's private section, not shared with the caller: nothing after.
--   xsec     X1 / F1: folder-name search where matches sit under another member's private folder: only rows removed.
--   xcase    X-CASE: et_bundledetail with no nBundleid at all (page 1 only).
-- and on every answer after: no row of another case; for callers who are not super admins no hidden folder, no
-- hidden file, no document whose own folder is hidden, no folder of a private section the caller may not see.
--
-- It needs the Phase 1 helpers (et_hidden_folder_ids, et_section_visible) and BundleMaster's production columns
-- nFileCount / nHierarchyDepth (the iso copy lacks them; the listing bodies read them). Its tables are session temp
-- tables: it drops, deletes and leaves behind nothing; it changes the four procedures' bodies only (before, then the
-- migration).
-- =====================================================================================================================
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_%' THEN
    RAISE EXCEPTION 'S2 listing regression: database % is not a scratch copy (etabella_scratch_s2_*)', current_database();
  END IF;
  IF (SELECT count(*) FROM pg_proc WHERE proname IN ('et_hidden_folder_ids', 'et_section_visible')) < 2 THEN
    RAISE EXCEPTION 'S2 listing regression: apply the Phase 1 migration (search_folder_hides) first';
  END IF;
END $guard$;

\if :{?before}
\else
\echo == -v before is required (the Phase 2 listing rollback script = the production bodies)
\quit
\endif
\if :{?migration}
\else
\echo == -v migration is required (the Phase 2 listing migration)
\quit
\endif

ALTER TABLE "BundleMaster" ADD COLUMN IF NOT EXISTS "nFileCount" integer DEFAULT 0;
ALTER TABLE "BundleMaster" ADD COLUMN IF NOT EXISTS "nHierarchyDepth" smallint DEFAULT 0;

\echo == installing the production bodies from :before
\i :before

SELECT f AS fn, md5(replace(pg_get_functiondef(f::regprocedure), chr(13), '')) AS md5_before
  FROM unnest(ARRAY['public.et_bundles(json,refcursor)', 'public.et_bundledetail(json,refcursor)',
                    'public.et_bundle_search(json,refcursor)', 'elastic.et_bundles(json,refcursor)']) f ORDER BY 1;

-- ===== the calls =====
CREATE TEMP TABLE reg_calls(n serial PRIMARY KEY, cls text, kind text, who uuid, sec uuid, caseid uuid, base jsonb,
                            maxpages int, label text);
CREATE TEMP TABLE reg_rows(ph text, n int, pg int, ord int, doc text, folder text);
-- fp = every row in order; fp_set = the rows as a set, without et_bundles' row number "serial"; fp_shape = the rows in
-- order without their ids (two rows that tie on every sorted value, e.g. two folders of one name and tag, may come in
-- either order, with either body: production's ROW_NUMBER() has no tie-break); err = what the call raised, if it did
CREATE TEMP TABLE reg_runs(ph text, n int, pages int, complete boolean, nrows int, fp text, fp_set text, fp_shape text,
                           err text, ms numeric);

-- kind L = et_bundles, D = et_bundledetail, F = et_bundle_search (case-wide when case_wide), E = elastic.et_bundles
CREATE FUNCTION pg_temp.add(cls text, kind text, who uuid, sec uuid, extra jsonb, maxpages int, label text,
                            case_wide boolean DEFAULT false) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE cid uuid := (SELECT s."nCaseid" FROM "SectionMaster" s WHERE s."nSectionid" = sec); b jsonb;
BEGIN
  b := jsonb_build_object('nMasterid', who, 'nUserid', who, 'pageNumber', 1);
  IF case_wide THEN b := b || jsonb_build_object('nCaseid', cid); ELSE b := b || jsonb_build_object('nSectionid', sec); END IF;
  IF kind = 'D' THEN b := b || '{"cFiletype":"ALL","cSortby":"cTab","cSorttype":"ASC"}'::jsonb; END IF;
  INSERT INTO reg_calls(cls, kind, who, sec, caseid, base, maxpages, label) VALUES (cls, kind, who, sec, cid, b || extra, maxpages, label);
END $f$;
-- up to three folders two levels below f (else its children): the "content search hits" for elastic.et_bundles
CREATE FUNCTION pg_temp.below(f uuid) RETURNS uuid[] LANGUAGE sql STABLE AS $f$
  SELECT coalesce(
    (SELECT array_agg(x ORDER BY x) FROM (SELECT g."nBundleid" x FROM "BundleMaster" c JOIN "BundleMaster" g ON g."nParentBundleid" = c."nBundleid"
      WHERE c."nParentBundleid" = f ORDER BY 1 LIMIT 3) t),
    (SELECT array_agg(x ORDER BY x) FROM (SELECT c."nBundleid" x FROM "BundleMaster" c WHERE c."nParentBundleid" = f ORDER BY 1 LIMIT 3) t),
    '{}')
$f$;
-- the folder calls for one person in one section: two top folders (most sub-folders first; never the 45,419-document
-- private bundle 0058ca82, which takes minutes a page with either body)
CREATE FUNCTION pg_temp.add_folders(cls text, who uuid, sec uuid, dpages int) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE f record; g uuid[];
BEGIN
  FOR f IN SELECT b."nBundleid" FROM "BundleMaster" b
            WHERE b."nSectionid" = sec AND b."nParentBundleid" IS NULL AND b."nBundleid"::text NOT LIKE '0058ca82%'
            ORDER BY (SELECT count(*) FROM "BundleMaster" c WHERE c."nParentBundleid" = b."nBundleid") DESC, b."nBundleid" LIMIT 2 LOOP
    PERFORM pg_temp.add(cls, 'L', who, sec, jsonb_build_object('nBundleid', f."nBundleid"), 60, 'sub-folders of a top folder');
    PERFORM pg_temp.add(cls, 'D', who, sec, jsonb_build_object('nBundleid', f."nBundleid"), dpages, 'contents of a top folder');
    g := pg_temp.below(f."nBundleid");
    IF cardinality(g) > 0 THEN
      PERFORM pg_temp.add(cls, 'E', who, sec, jsonb_build_object('nBundleid', f."nBundleid", 'jElasticBundles', to_jsonb(g)::text), 60, 'content hits below a top folder');
      PERFORM pg_temp.add(cls, 'E', who, sec, jsonb_build_object('jElasticBundles', to_jsonb(g)::text), 60, 'content hits from the section root');
    END IF;
  END LOOP;
END $f$;

DO $gen$
DECLARE m record; h record; f record;
BEGIN
  -- parity in shared sections: per section two case members with no hide rows anywhere, not super admins, plus the
  -- 12-15 test user (the Phase 1 regression's people and sections)
  FOR m IN
    WITH secs(sec) AS (VALUES ('b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid), ('b375d44e-7cc1-4b07-9166-a2d6ac457325'),
                              ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899'), ('716f3dbc-ad45-4d7b-a495-f5ca823528cd'),
                              ('deb833f5-5274-497a-bbaa-e30124ab3602'), ('ffe9032e-e84f-461c-98f3-4a5238c0f4bf'))
    SELECT s.sec, x.u FROM secs s JOIN "SectionMaster" sm ON sm."nSectionid" = s.sec
    CROSS JOIN LATERAL (
      SELECT DISTINCT up."nUserid" u FROM "UserPermission" up
       WHERE up."nCaseid" = sm."nCaseid" AND up."nUserid" IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM "BMPermission" z WHERE z."nUserid" = up."nUserid")
         AND NOT EXISTS (SELECT 1 FROM "BDPermission" z WHERE z."nUserid" = up."nUserid")
         AND NOT coalesce((SELECT um."isAdmin" FROM "UserMaster" um WHERE um."nUserid" = up."nUserid"), false)
       ORDER BY 1 LIMIT 2) x
    UNION SELECT 'd6e2c4f3-2687-4bb3-bb30-4ca4e4682899', '7c987b4c-8228-4254-b6ed-d265be6ffa23'
    UNION SELECT 'b375d44e-7cc1-4b07-9166-a2d6ac457325', '7c987b4c-8228-4254-b6ed-d265be6ffa23'
    ORDER BY 1, 2
  LOOP
    PERFORM pg_temp.add('parity', 'L', m.u, m.sec, '{}', 60, 'section root');
    PERFORM pg_temp.add('parity', 'D', m.u, m.sec, '{"nBundleid":null}', 5, 'loose documents (front end root)');
    PERFORM pg_temp.add('parity', 'F', m.u, m.sec, '{"cSearch":"a"}', 60, 'case-wide folder search a', true);
    PERFORM pg_temp.add('parity', 'F', m.u, m.sec, '{"cSearch":"order"}', 60, 'case-wide folder search order', true);
    PERFORM pg_temp.add_folders('parity', m.u, m.sec, 5);
  END LOOP;

  -- parity in private sections: owners and the people each is shared with
  FOR m IN SELECT * FROM (VALUES
      ('721993c5-38fe-4753-a5b9-c331c466c448'::uuid, 'd138a36a-49c5-4503-8c06-17b241175b15'::uuid),
      ('173e108d-d6ad-4c50-9087-b98dcdd8340c', 'd138a36a-49c5-4503-8c06-17b241175b15'),
      ('043c3b64-0e14-494d-af52-eeff4cc407f5', '75d6cc16-d83e-4e8c-ac64-8c492e90484b'),
      ('409acb78-363f-4af5-ac38-f64c035a8897', '75d6cc16-d83e-4e8c-ac64-8c492e90484b')) v(u, sec) LOOP
    PERFORM pg_temp.add('parity', 'L', m.u, m.sec, '{}', 60, 'private section root');
    PERFORM pg_temp.add_folders('parity', m.u, m.sec, 5);
  END LOOP;

  -- folder hiders (Prvo Plinarsko) and a super admin with hides: the topmost hidden folders, their parents, their names
  FOR h IN SELECT * FROM (VALUES
      ('621686b2-ad4d-4efe-91a5-db3a40d60ddc'::uuid, 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid),
      ('23f6bf44-52db-4db3-939b-aaf34e5b8df7', 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'),
      ('68ee25ad-4caf-4741-92bc-96b78f2a83b6', 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1')) v(u, sec) LOOP
    PERFORM pg_temp.add('hider', 'L', h.u, h.sec, '{}', 60, 'section root');
    PERFORM pg_temp.add('hider', 'D', h.u, h.sec, '{"nBundleid":null}', 120, 'loose documents (front end root)');
    FOR f IN SELECT p."nBundleid" hb, b."nParentBundleid" par, b."cBundlename" nm
               FROM "BMPermission" p JOIN "BundleMaster" b ON b."nBundleid" = p."nBundleid"
              WHERE p."nUserid" = h.u AND b."nSectionid" = h.sec
                AND NOT EXISTS (SELECT 1 FROM "BMPermission" q WHERE q."nUserid" = h.u AND q."nBundleid" = b."nParentBundleid")
              ORDER BY p."nBundleid" LIMIT 3 LOOP
      PERFORM pg_temp.add('hider', 'D', h.u, h.sec, jsonb_build_object('nBundleid', f.hb), 120, 'contents of a hidden folder');
      IF f.par IS NOT NULL THEN
        PERFORM pg_temp.add('hider', 'L', h.u, h.sec, jsonb_build_object('nBundleid', f.par), 60, 'sub-folders of a hidden folder''s parent');
        PERFORM pg_temp.add('hider', 'D', h.u, h.sec, jsonb_build_object('nBundleid', f.par), 120, 'contents of a hidden folder''s parent');
        PERFORM pg_temp.add('hider', 'E', h.u, h.sec, jsonb_build_object('nBundleid', f.par, 'jElasticBundles', to_jsonb(ARRAY[f.hb])::text), 60, 'content hit in a hidden folder');
      END IF;
      PERFORM pg_temp.add('hider', 'F', h.u, h.sec, jsonb_build_object('cSearch', left(f.nm, 20)), 60, 'case-wide search for a hidden folder''s name', true);
    END LOOP;
  END LOOP;

  -- file hiders: the folders that hold their hidden files
  FOR h IN SELECT * FROM (VALUES
      ('f26890cd-2229-4326-9a77-91fc827a1986'::uuid, 'b375d44e-7cc1-4b07-9166-a2d6ac457325'::uuid),
      ('3503c281-718f-4d7b-a6f8-36a250f69c49', '716f3dbc-ad45-4d7b-a495-f5ca823528cd'),
      ('298b5f11-5dc4-4f59-a4f3-4bb2b5886ae8', '716f3dbc-ad45-4d7b-a495-f5ca823528cd'),
      ('bacb6857-2400-41f2-ad57-bc170760be67', 'deb833f5-5274-497a-bbaa-e30124ab3602')) v(u, sec) LOOP
    PERFORM pg_temp.add('hider', 'D', h.u, h.sec, '{"nBundleid":null}', 120, 'loose documents (front end root)');
    FOR f IN SELECT DISTINCT d."nBundleid" fb FROM "BDPermission" x JOIN "BundleDetail" d ON d."nBundledetailid" = x."nBundledetailid"
              WHERE x."nUserid" = h.u AND d."nSectionid" = h.sec AND d."nBundleid" IS NOT NULL ORDER BY 1 LIMIT 2 LOOP
      PERFORM pg_temp.add('hider', 'D', h.u, h.sec, jsonb_build_object('nBundleid', f.fb), 120, 'contents of a folder with a hidden file');
    END LOOP;
  END LOOP;

  -- someone else's private section, not shared with the caller: nothing after
  -- (ba58b3cb is a case member with no UserMaster row: production's et_bundledetail raises "SQL query is NULL" for it)
  FOR h IN SELECT * FROM (VALUES
      ('165f3c55-00d5-465e-a983-97fb9cc010cf'::uuid, '75d6cc16-d83e-4e8c-ac64-8c492e90484b'::uuid),
      ('84a77af8-6182-4de8-af03-c78a5411344a', 'd138a36a-49c5-4503-8c06-17b241175b15'),
      ('ba58b3cb-2d35-49bd-ba81-fca9800a16ea', '75d6cc16-d83e-4e8c-ac64-8c492e90484b'),
      ('23f6bf44-52db-4db3-939b-aaf34e5b8df7', 'd138a36a-49c5-4503-8c06-17b241175b15')) v(u, sec) LOOP
    PERFORM pg_temp.add('private', 'L', h.u, h.sec, '{}', 60, 'private section root');
    PERFORM pg_temp.add('private', 'D', h.u, h.sec, '{"nBundleid":null}', 60, 'private loose documents');
    PERFORM pg_temp.add_folders('private', h.u, h.sec, 60);
  END LOOP;

  -- X1 / F1: in case abc3a614, 348 folders of members' core bundles hang under folders of b030441c's private section
  -- 84eccda8; 7504531b (not a super admin) owns one of them (section a64df624)
  PERFORM pg_temp.add('xsec', 'F', '7504531b-023e-4db5-997a-10a09f4e339f', 'a64df624-296a-4397-be32-ebadfb835d81', '{"cSearch":"aaassss"}', 60, 'case-wide search, match under another member''s private folder', true);
  PERFORM pg_temp.add('xsec', 'F', '7504531b-023e-4db5-997a-10a09f4e339f', 'a64df624-296a-4397-be32-ebadfb835d81', '{"cSearch":"affddf"}', 60, 'case-wide search, match under another member''s private folder', true);
  PERFORM pg_temp.add('xsec', 'F', '7504531b-023e-4db5-997a-10a09f4e339f', 'a64df624-296a-4397-be32-ebadfb835d81', '{"cSearch":"a"}', 60, 'case-wide search a', true);

  -- X-CASE: no nBundleid at all; page 1 only (each page took about 3 s with production's body)
  PERFORM pg_temp.add('xcase', 'D', '3503c281-718f-4d7b-a6f8-36a250f69c49', '716f3dbc-ad45-4d7b-a495-f5ca823528cd', '{}', 1, 'no nBundleid in the request');
  PERFORM pg_temp.add('xcase', 'D', '7c987b4c-8228-4254-b6ed-d265be6ffa23', 'd6e2c4f3-2687-4bb3-bb30-4ca4e4682899', '{}', 1, 'no nBundleid in the request');
END $gen$;

SELECT cls, kind, count(*) AS calls FROM reg_calls GROUP BY ROLLUP (cls, kind) ORDER BY 1 NULLS LAST, 2 NULLS LAST;

-- ===== runner: every page until an empty page, the same page again (a body that ignores pageNumber) or maxpages =====
CREATE FUNCTION pg_temp.reg_run(ph text, cn int) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE cl reg_calls; c refcursor; r record; j jsonb; pg int := 0; got int; pacc text; prev text; acc text := '';
        buf jsonb[]; t0 timestamptz := clock_timestamp(); fin boolean := false; ord int := 0; total int := 0; p json;
        allrows jsonb[] := '{}';
BEGIN
  SELECT * INTO cl FROM reg_calls WHERE n = cn;
  BEGIN
  LOOP
    pg := pg + 1; got := 0; pacc := ''; buf := '{}';
    p := (cl.base || jsonb_build_object('pageNumber', pg))::json;
    IF cl.kind = 'L' THEN SELECT x INTO c FROM public.et_bundles(p, 'reg') x;
    ELSIF cl.kind = 'D' THEN SELECT x INTO c FROM public.et_bundledetail(p, 'reg') x;
    ELSIF cl.kind = 'F' THEN SELECT x INTO c FROM public.et_bundle_search(p, 'reg') x;
    ELSE SELECT x INTO c FROM elastic.et_bundles(p, 'reg') x; END IF;
    LOOP FETCH c INTO r; EXIT WHEN NOT FOUND;
      j := to_jsonb(r); got := got + 1; pacc := pacc || j::text || E'\n'; buf := buf || j;
    END LOOP;
    CLOSE c;
    IF got = 0 OR pacc = prev THEN fin := true; pg := pg - 1; EXIT; END IF;
    INSERT INTO reg_rows SELECT ph, cn, pg, ord + i, e ->> 'nBundledetailid', e ->> 'nBundleid'
      FROM unnest(buf) WITH ORDINALITY u(e, i);
    ord := ord + got; total := total + got; acc := acc || pacc; prev := pacc; allrows := allrows || buf;
    EXIT WHEN pg >= cl.maxpages;
  END LOOP;
  EXCEPTION WHEN OTHERS THEN   -- (a statement timeout is not caught: that call then has no run, a failure below)
    INSERT INTO reg_runs VALUES (ph, cn, 0, false, 0, NULL, NULL, NULL, SQLERRM, round(extract(epoch FROM clock_timestamp() - t0) * 1000, 1));
    RETURN;
  END;
  INSERT INTO reg_runs VALUES (ph, cn, pg, fin, total, md5(acc),
    (SELECT md5(coalesce(string_agg((e - 'serial')::text, E'\n' ORDER BY (e - 'serial')::text), '')) FROM unnest(allrows) e),
    (SELECT md5(coalesce(string_agg((e - 'nBundleid' - 'nBundledetailid')::text, E'\n' ORDER BY i), '')) FROM unnest(allrows) WITH ORDINALITY u(e, i)),
    NULL, round(extract(epoch FROM clock_timestamp() - t0) * 1000, 1));
END $f$;

-- one statement per call, so one slow or failing call cannot take the others with it (a missing run is a failure below)
\set ON_ERROR_STOP 0
SET statement_timeout = '300s';
SELECT format('SELECT pg_temp.reg_run(%L, %s)', 'before', n) FROM reg_calls ORDER BY n \gexec
\set ON_ERROR_STOP 1
SET statement_timeout = 0;

\echo == applying :migration
\i :migration
SELECT f AS fn, md5(replace(pg_get_functiondef(f::regprocedure), chr(13), '')) AS md5_after
  FROM unnest(ARRAY['public.et_bundles(json,refcursor)', 'public.et_bundledetail(json,refcursor)',
                    'public.et_bundle_search(json,refcursor)', 'elastic.et_bundles(json,refcursor)']) f ORDER BY 1;

\set ON_ERROR_STOP 0
SET statement_timeout = '300s';
SELECT format('SELECT pg_temp.reg_run(%L, %s)', 'after', n) FROM reg_calls ORDER BY n \gexec
\set ON_ERROR_STOP 1
SET statement_timeout = 0;

-- ===== checks =====
CREATE FUNCTION pg_temp.u(t text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE WHEN t ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN t::uuid END
$f$;
CREATE TEMP TABLE who_super AS
SELECT DISTINCT c.who, coalesce((SELECT um."isAdmin" FROM "UserMaster" um WHERE um."nUserid" = c.who), false) AS sup FROM reg_calls c;
CREATE TEMP TABLE hid AS
SELECT DISTINCT w.who, h AS b FROM who_super w CROSS JOIN LATERAL public.et_hidden_folder_ids(w.who) h;
CREATE UNIQUE INDEX ON hid (who, b);

-- why a row may not be in an answer (NULL = allowed)
CREATE TEMP TABLE row_why AS
SELECT r.ph, r.n, r.ord, r.doc, r.folder,
  CASE
    WHEN d."nBundledetailid" IS NULL AND fm."nBundleid" IS NULL THEN NULL   -- names no folder or document (counted below)
    WHEN coalesce(dsec."nCaseid", fsec."nCaseid") IS DISTINCT FROM c.caseid THEN 'other case'
    WHEN w.sup THEN NULL
    WHEN EXISTS (SELECT 1 FROM hid WHERE hid.who = c.who AND hid.b = pg_temp.u(r.folder)) THEN 'hidden folder'
    WHEN r.doc IS NOT NULL AND EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = c.who AND x."nBundledetailid" = pg_temp.u(r.doc)) THEN 'hidden file'
    WHEN r.doc IS NOT NULL AND EXISTS (SELECT 1 FROM hid WHERE hid.who = c.who AND hid.b = d."nBundleid") THEN 'document whose own folder is hidden'
    WHEN r.doc IS NULL AND NOT coalesce(public.et_section_visible(c.who, fm."nSectionid"), false) THEN 'folder of a private section'
    WHEN r.doc IS NOT NULL AND NOT coalesce(public.et_section_visible(c.who, c.sec), false) THEN 'document in a private section'
  END AS why
FROM reg_rows r JOIN reg_calls c USING (n) JOIN who_super w ON w.who = c.who
LEFT JOIN "BundleDetail" d ON d."nBundledetailid" = pg_temp.u(r.doc)
LEFT JOIN "SectionMaster" dsec ON dsec."nSectionid" = d."nSectionid"
LEFT JOIN "BundleMaster" fm ON fm."nBundleid" = pg_temp.u(r.folder)
LEFT JOIN "SectionMaster" fsec ON fsec."nSectionid" = fm."nSectionid";

CREATE TEMP TABLE results(name text, ok boolean, detail text);
-- every call ran, before and after
INSERT INTO results
SELECT format('ran %s %s %s %s %s', c.n, c.cls, c.kind, c.who, c.label),
       b.n IS NOT NULL AND a.n IS NOT NULL AND (a.err IS NULL OR a.err = b.err),
       format('before %s / after %s', coalesce(b.err, CASE WHEN b.n IS NULL THEN 'MISSING' ELSE 'ok' END),
                                      coalesce(a.err, CASE WHEN a.n IS NULL THEN 'MISSING' ELSE 'ok' END))
  FROM reg_calls c LEFT JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' LEFT JOIN reg_runs a ON a.n = c.n AND a.ph = 'after';
\echo == calls that raised an error (accepted only when the production body raised the same one)
SELECT c.n, c.cls, c.kind, c.who, c.sec, c.label, b.err AS err_before, a.err AS err_after
  FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 WHERE b.err IS NOT NULL OR a.err IS NOT NULL ORDER BY 1;
-- parity: identical answers (rows that tie on every sorted value may swap places: same rows, same order of values)
INSERT INTO results
SELECT format('parity %s %s %s %s in %s: %s', c.n, c.kind, c.who, c.label, c.sec, c.base - 'nMasterid' - 'nUserid' - 'pageNumber' - 'nSectionid' - 'nCaseid' - 'cFiletype' - 'cSortby' - 'cSorttype'),
       b.nrows = a.nrows AND b.pages = a.pages AND b.err IS NOT DISTINCT FROM a.err
         AND (b.fp IS NOT DISTINCT FROM a.fp OR (b.complete AND a.complete AND b.fp_set = a.fp_set AND b.fp_shape = a.fp_shape)),
       format('before %s rows / %s pages / %s %s %s, after %s rows / %s pages / %s %s %s', b.nrows, b.pages, b.fp, b.fp_set, b.fp_shape,
              a.nrows, a.pages, a.fp, a.fp_set, a.fp_shape)
  FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 WHERE c.cls = 'parity';
-- every other call only loses rows (when both answers were read to the end)
INSERT INTO results
SELECT format('only removals %s %s %s %s %s', c.n, c.cls, c.kind, c.who, c.label),
       NOT EXISTS (SELECT 1 FROM reg_rows ra WHERE ra.ph = 'after' AND ra.n = c.n
                     AND NOT EXISTS (SELECT 1 FROM reg_rows rb WHERE rb.ph = 'before' AND rb.n = c.n
                                       AND rb.doc IS NOT DISTINCT FROM ra.doc AND rb.folder IS NOT DISTINCT FROM ra.folder)),
       format('before %s rows, after %s rows', b.nrows, a.nrows)
  FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 WHERE c.cls <> 'parity' AND b.complete AND a.complete;
-- private: nothing after
INSERT INTO results
SELECT format('private empty %s %s %s %s', c.n, c.kind, c.who, c.label), a.nrows = 0, format('after %s rows (before %s)', a.nrows, b.nrows)
  FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 WHERE c.cls = 'private';
-- no row after that the caller may not have, in any call
INSERT INTO results
SELECT format('allowed rows %s %s %s %s %s', c.n, c.cls, c.kind, c.who, c.label),
       NOT EXISTS (SELECT 1 FROM row_why y WHERE y.ph = 'after' AND y.n = c.n AND y.why IS NOT NULL),
       (SELECT string_agg(format('%s x%s', why, k), ', ') FROM (SELECT y.why, count(*) k FROM row_why y WHERE y.ph = 'after' AND y.n = c.n AND y.why IS NOT NULL GROUP BY 1) z)
  FROM reg_calls c;

\pset footer off
\echo == rows the production bodies answered that the caller may not have (rows read; per class and reason)
SELECT c.cls, c.kind, y.why, count(*) AS rows_before, count(DISTINCT c.n) AS calls
  FROM row_why y JOIN reg_calls c USING (n) WHERE y.ph = 'before' AND y.why IS NOT NULL GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;
\echo == rows that name no known folder or document (not judged)
SELECT r.ph, c.kind, count(*) AS rows FROM reg_rows r JOIN reg_calls c USING (n)
 WHERE NOT EXISTS (SELECT 1 FROM "BundleDetail" d WHERE d."nBundledetailid" = pg_temp.u(r.doc))
   AND NOT EXISTS (SELECT 1 FROM "BundleMaster" b WHERE b."nBundleid" = pg_temp.u(r.folder))
 GROUP BY 1, 2 ORDER BY 1, 2;
\echo == rows and time per class (before / after)
SELECT c.cls, c.kind, count(*) AS calls, sum(b.nrows) AS rows_before, sum(a.nrows) AS rows_after,
       sum(b.ms) AS ms_before, sum(a.ms) AS ms_after, count(*) FILTER (WHERE NOT (b.complete AND a.complete)) AS not_read_to_end
  FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 GROUP BY ROLLUP (1, 2) ORDER BY 1 NULLS LAST, 2 NULLS LAST;
\echo == parity calls that differ only in the order of tied rows
SELECT c.n, c.kind, c.label, b.nrows FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 WHERE c.cls = 'parity' AND b.fp IS DISTINCT FROM a.fp AND b.fp_set = a.fp_set AND b.fp_shape = a.fp_shape;
\echo == the slowest calls after
SELECT c.n, c.cls, c.kind, c.label, b.ms AS ms_before, a.ms AS ms_after, a.pages
  FROM reg_calls c JOIN reg_runs b ON b.n = c.n AND b.ph = 'before' JOIN reg_runs a ON a.n = c.n AND a.ph = 'after'
 ORDER BY a.ms DESC LIMIT 8;

SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS result, name, CASE WHEN ok THEN '' ELSE detail END AS detail
  FROM results WHERE NOT ok ORDER BY name;
SELECT left(name, strpos(name || ' ', ' ') - 1) AS check_kind, count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed
  FROM results GROUP BY 1 ORDER BY 1;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM results \gset
\echo == :passed passed, :failed failed
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 listing regression: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
