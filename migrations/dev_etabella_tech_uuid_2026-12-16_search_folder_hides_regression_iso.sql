-- Regression of dev_etabella_tech_uuid_2026-12-16_search_folder_hides.sql on REAL data: a full copy of the isolated
-- stack's database (ids below are that copy's). Runs ONLY in a database whose name starts with etabella_scratch_s2_full
-- and whose search body is still the one before the fix (md5 c44ef437...). Its tables are session temp tables: it drops,
-- deletes and leaves behind nothing.
--   psql -d etabella_scratch_s2_full -v migration=<the migration> -f <this file>
-- Every call runs with the body before, then the migration is applied, then every call runs again:
--   parity   a member without hide rows, a private section's owner, someone it is shared with: page 1 byte-identical
--            and the same nResultTotal;
--   hider    a member with folder or file hides (or a super admin with hides): the whole result, every page, must be
--            exactly the answer before minus the rows hidden from them (computed here separately, without the helpers);
--   private  someone else's private section, not shared with the caller: no rows after.
-- It prints each check and the time per call kind before / after, and ends with an error if any check failed.
\set ON_ERROR_STOP 1
SET client_min_messages = warning;

DO $guard$
BEGIN
  IF current_database() NOT LIKE 'etabella\_scratch\_s2\_full%' THEN
    RAISE EXCEPTION 'This regression runs only in a scratch copy named etabella_scratch_s2_full*, not "%".', current_database();
  END IF;
  IF (SELECT md5(pg_get_functiondef('public.et_bundledetail_search(json,refcursor)'::regprocedure))) <> 'c44ef437711e32ae2b9b5ff09ddf6fe6' THEN
    RAISE EXCEPTION 'The search body in place is not the one before the fix: roll back first.';
  END IF;
END $guard$;

CREATE TEMP TABLE s2_reg_calls(n serial PRIMARY KEY, kind text, who uuid, sec uuid, extra jsonb, label text);
CREATE TEMP TABLE s2_reg_runs(phase text, n int, pages int, total int, fp1 text, ms numeric, PRIMARY KEY (phase, n));
CREATE TEMP TABLE s2_reg_rows(phase text, n int, rowkey text, nbd uuid, nb uuid);

-- ===== who and where =====
-- parity: per shared section, two members of the case with no hide rows anywhere (and not super admins), plus the
-- 12-15 test user; each with the same 9 searches.
WITH secs(sec) AS (VALUES ('b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid), ('b375d44e-7cc1-4b07-9166-a2d6ac457325'),
                          ('d6e2c4f3-2687-4bb3-bb30-4ca4e4682899'), ('716f3dbc-ad45-4d7b-a495-f5ca823528cd'),
                          ('deb833f5-5274-497a-bbaa-e30124ab3602'), ('ffe9032e-e84f-461c-98f3-4a5238c0f4bf')),
members AS (
  SELECT s.sec, m.u FROM secs s JOIN "SectionMaster" sm ON sm."nSectionid" = s.sec
  CROSS JOIN LATERAL (
    SELECT DISTINCT up."nUserid" u FROM "UserPermission" up
     WHERE up."nCaseid" = sm."nCaseid" AND up."nUserid" IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM "BMPermission" x WHERE x."nUserid" = up."nUserid")
       AND NOT EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = up."nUserid")
       AND NOT coalesce((SELECT um."isAdmin" FROM "UserMaster" um WHERE um."nUserid" = up."nUserid"), false)
     ORDER BY 1 LIMIT 2) m
  UNION SELECT 'd6e2c4f3-2687-4bb3-bb30-4ca4e4682899', '7c987b4c-8228-4254-b6ed-d265be6ffa23'
  UNION SELECT 'b375d44e-7cc1-4b07-9166-a2d6ac457325', '7c987b4c-8228-4254-b6ed-d265be6ffa23'
),
searches(extra, label) AS (VALUES
  ('{"cSearch":""}'::jsonb, 'empty'), ('{"cSearch":"a"}', 'a'), ('{"cSearch":"letter"}', 'letter'), ('{"cSearch":"order"}', 'order'),
  ('{"cSearch":"2015"}', '2015'), ('{"cSearch":"C-01"}', 'C-01'), ('{"cSearch":"b","searchName":"S"}', 'starts b'),
  ('{"cSearch":"A","contentType":"cTab"}', 'tab A'), ('{"cSearch":"","cFields":"{\"cFilename\":\"a\"}","dFrom":"2015-01-01"}', 'fields+date'))
INSERT INTO s2_reg_calls(kind, who, sec, extra, label)
SELECT 'parity', m.u, m.sec, s.extra, s.label FROM members m CROSS JOIN searches s ORDER BY m.sec, m.u, s.label;

-- parity in private sections: owners and the people each is shared with. (Private bundle 0058ca82, 45,419 assigned
-- documents, is left out: one page takes minutes on the body before too.)
INSERT INTO s2_reg_calls(kind, who, sec, extra, label)
SELECT 'parity', w.u, w.sec, s.extra, s.label FROM (VALUES
  ('721993c5-38fe-4753-a5b9-c331c466c448'::uuid, 'd138a36a-49c5-4503-8c06-17b241175b15'::uuid),
  ('173e108d-d6ad-4c50-9087-b98dcdd8340c', 'd138a36a-49c5-4503-8c06-17b241175b15'),
  ('043c3b64-0e14-494d-af52-eeff4cc407f5', '75d6cc16-d83e-4e8c-ac64-8c492e90484b'),
  ('409acb78-363f-4af5-ac38-f64c035a8897', '75d6cc16-d83e-4e8c-ac64-8c492e90484b')) w(u, sec)
CROSS JOIN (VALUES ('{"cSearch":""}'::jsonb, 'empty'), ('{"cSearch":"a"}', 'a'), ('{"cSearch":"order"}', 'order')) s(extra, label);

-- hiders: folder hides (Prvo Plinarsko, the 12-15 test section), file hides (two sections), a super admin with hides
INSERT INTO s2_reg_calls(kind, who, sec, extra, label)
SELECT 'hider', w.u, w.sec, s.extra::jsonb, s.label FROM (VALUES
  ('621686b2-ad4d-4efe-91a5-db3a40d60ddc'::uuid, 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1'::uuid),
  ('23f6bf44-52db-4db3-939b-aaf34e5b8df7', 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1')) w(u, sec)
CROSS JOIN (VALUES ('{"cSearch":"J1.1"}', 'J1.1'), ('{"cSearch":"Exhibits"}', 'Exhibits'), ('{"cSearch":"C-01"}', 'C-01'),
                   ('{"cSearch":"K1.","searchName":"S"}', 'starts K1.')) s(extra, label);
INSERT INTO s2_reg_calls(kind, who, sec, extra, label) VALUES
  ('hider', 'f26890cd-2229-4326-9a77-91fc827a1986', 'b375d44e-7cc1-4b07-9166-a2d6ac457325', '{"cSearch":"letter"}', 'letter'),
  ('hider', 'f26890cd-2229-4326-9a77-91fc827a1986', 'b375d44e-7cc1-4b07-9166-a2d6ac457325', '{"cSearch":"mecon"}', 'mecon'),
  ('hider', '3503c281-718f-4d7b-a6f8-36a250f69c49', '716f3dbc-ad45-4d7b-a495-f5ca823528cd', '{"cSearch":"a"}', 'a'),
  ('hider', '298b5f11-5dc4-4f59-a4f3-4bb2b5886ae8', '716f3dbc-ad45-4d7b-a495-f5ca823528cd', '{"cSearch":"a"}', 'a'),
  ('hider', 'bacb6857-2400-41f2-ad57-bc170760be67', 'deb833f5-5274-497a-bbaa-e30124ab3602', '{"cSearch":""}', 'empty'),
  ('hider', '68ee25ad-4caf-4741-92bc-96b78f2a83b6', 'd1246f4c-0cfb-4ece-89a2-3c1a282cb4fd', '{"cSearch":""}', 'empty (super admin, someone else''s core bundle)'),
  ('hider', '68ee25ad-4caf-4741-92bc-96b78f2a83b6', 'b2fbd99c-0477-4bc5-b68f-5c539aae61a1', '{"cSearch":"J1.1"}', 'J1.1 (super admin)');

-- private: someone else's core bundle, not shared with the caller and not a super admin -> nothing after
INSERT INTO s2_reg_calls(kind, who, sec, extra, label) VALUES
  ('private', 'ba58b3cb-2d35-49bd-ba81-fca9800a16ea', '75d6cc16-d83e-4e8c-ac64-8c492e90484b', '{"cSearch":"a"}', 'same-case member, not shared'),
  ('private', '23f6bf44-52db-4db3-939b-aaf34e5b8df7', 'd138a36a-49c5-4503-8c06-17b241175b15', '{"cSearch":""}', 'other member''s core bundle');

-- ===== runner =====
CREATE OR REPLACE FUNCTION pg_temp.s2_run(ph text, cn int, p json, all_pages boolean) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE c refcursor; r record; pg int := 0; acc text; t0 timestamptz := clock_timestamp(); got int; tot int := 0; fp text;
BEGIN
  LOOP
    pg := pg + 1; acc := ''; got := 0;
    SELECT x INTO c FROM public.et_bundledetail_search((p::jsonb || jsonb_build_object('pageNumber', pg))::json, 's2r') x;
    LOOP FETCH c INTO r; EXIT WHEN NOT FOUND;
      got := got + 1; acc := acc || r::text || E'\n'; tot := r."nResultTotal";
      IF all_pages THEN
        INSERT INTO s2_reg_rows VALUES (ph, cn, CASE WHEN r."nBundledetailid" IS NULL THEN 'dir:' || r."nBundleid"
               ELSE 'doc:' || r."nBundledetailid" || '@' || coalesce(r."nBundleid"::text, '-') END, r."nBundledetailid", r."nBundleid");
      END IF;
    END LOOP;
    CLOSE c;
    IF pg = 1 THEN fp := md5(acc); END IF;
    EXIT WHEN NOT all_pages OR got < 30 OR pg >= 400;
  END LOOP;
  INSERT INTO s2_reg_runs VALUES (ph, cn, pg, CASE WHEN pg = 1 AND got = 0 THEN 0 ELSE tot END, fp,
                                  round(extract(epoch FROM clock_timestamp() - t0) * 1000, 1));
END $f$;
CREATE OR REPLACE FUNCTION pg_temp.s2_param(c s2_reg_calls) RETURNS json LANGUAGE sql AS $f$
  SELECT (jsonb_build_object('nSectionid', c.sec, 'nMasterid', c.who, 'nUserid', c.who, 'pageNumber', 1, 'cFiletype', 'ALL',
          'cSortby', 'cTab', 'cSorttype', 'ASC', 'searchName', 'C', 'contentType', 'All', 'cSearch', '') || c.extra)::json
$f$;

SELECT count(*) AS calls, count(*) FILTER (WHERE kind = 'parity') parity, count(*) FILTER (WHERE kind = 'hider') hider,
       count(*) FILTER (WHERE kind = 'private') private FROM s2_reg_calls;
SELECT pg_temp.s2_run('before', c.n, pg_temp.s2_param(c), c.kind = 'hider') FROM s2_reg_calls c ORDER BY c.n;

\echo == applying :migration
\i :migration

SELECT pg_temp.s2_run('after', c.n, pg_temp.s2_param(c), c.kind = 'hider') FROM s2_reg_calls c ORDER BY c.n;

-- ===== checks =====
-- rows hidden from a caller, computed here without the new helpers: their BMPermission folders and every folder below
-- (UNION walk), their BDPermission documents; super admins only the documents.
CREATE TEMP TABLE hid AS
WITH RECURSIVE w AS (SELECT DISTINCT who FROM s2_reg_calls WHERE kind = 'hider'),
h AS (SELECT p."nUserid" u, p."nBundleid" b FROM "BMPermission" p JOIN w ON w.who = p."nUserid"
       WHERE NOT coalesce((SELECT um."isAdmin" FROM "UserMaster" um WHERE um."nUserid" = p."nUserid"), false)
      UNION
      SELECT h.u, c."nBundleid" FROM "BundleMaster" c JOIN h ON c."nParentBundleid" = h.b)
SELECT u, b FROM h;
CREATE INDEX ON hid(u, b);

CREATE TEMP TABLE results(kind text, n int, label text, ok boolean, detail text);
INSERT INTO results
SELECT c.kind, c.n, format('%s %s in %s: %s', c.kind, left(c.who::text, 8), left(c.sec::text, 8), c.label),
       b.fp1 = a.fp1 AND b.total = a.total, format('before %s %s / after %s %s', b.total, b.fp1, a.total, a.fp1)
  FROM s2_reg_calls c JOIN s2_reg_runs b ON b.phase = 'before' AND b.n = c.n JOIN s2_reg_runs a ON a.phase = 'after' AND a.n = c.n
 WHERE c.kind = 'parity';
INSERT INTO results
SELECT c.kind, c.n, format('%s %s in %s: %s', c.kind, left(c.who::text, 8), left(c.sec::text, 8), c.label),
       a.total = 0, format('before %s / after %s', b.total, a.total)
  FROM s2_reg_calls c JOIN s2_reg_runs b ON b.phase = 'before' AND b.n = c.n JOIN s2_reg_runs a ON a.phase = 'after' AND a.n = c.n
 WHERE c.kind = 'private';
WITH exp AS (
  SELECT c.n, r.rowkey FROM s2_reg_calls c JOIN s2_reg_rows r ON r.phase = 'before' AND r.n = c.n
   WHERE c.kind = 'hider'
     AND NOT (r.nbd IS NOT NULL AND EXISTS (SELECT 1 FROM "BDPermission" x WHERE x."nUserid" = c.who AND x."nBundledetailid" = r.nbd))
     AND NOT (r.nbd IS NULL AND EXISTS (SELECT 1 FROM hid WHERE hid.u = c.who AND hid.b = r.nb))
     AND NOT (r.nbd IS NOT NULL AND EXISTS (SELECT 1 FROM hid JOIN "BundleDetail" d ON d."nBundledetailid" = r.nbd
                                            WHERE hid.u = c.who AND (hid.b = d."nBundleid" OR hid.b = r.nb)))),
got AS (SELECT c.n, r.rowkey FROM s2_reg_calls c JOIN s2_reg_rows r ON r.phase = 'after' AND r.n = c.n WHERE c.kind = 'hider')
INSERT INTO results
SELECT c.kind, c.n, format('%s %s in %s: %s', c.kind, left(c.who::text, 8), left(c.sec::text, 8), c.label),
       NOT EXISTS (SELECT rowkey FROM exp WHERE exp.n = c.n EXCEPT SELECT rowkey FROM got WHERE got.n = c.n)
       AND NOT EXISTS (SELECT rowkey FROM got WHERE got.n = c.n EXCEPT SELECT rowkey FROM exp WHERE exp.n = c.n)
       AND a.total = (SELECT count(*) FROM got WHERE got.n = c.n) AND b.total = (SELECT count(*) FROM s2_reg_rows r WHERE r.phase = 'before' AND r.n = c.n),
       format('before %s rows / expected after %s / after %s (total %s)', b.total, (SELECT count(*) FROM exp WHERE exp.n = c.n),
              (SELECT count(*) FROM got WHERE got.n = c.n), a.total)
  FROM s2_reg_calls c JOIN s2_reg_runs b ON b.phase = 'before' AND b.n = c.n JOIN s2_reg_runs a ON a.phase = 'after' AND a.n = c.n
 WHERE c.kind = 'hider';

\pset footer off
SELECT CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END result, label, detail FROM results WHERE NOT ok OR kind <> 'parity' ORDER BY ok, n;
SELECT kind, count(*) checks, count(*) FILTER (WHERE ok) passed, count(*) FILTER (WHERE NOT ok) failed FROM results GROUP BY kind ORDER BY kind;
SELECT c.kind, count(*) calls, round(sum(b.ms)) ms_before, round(sum(a.ms)) ms_after, max(b.ms) max_before, max(a.ms) max_after
  FROM s2_reg_calls c JOIN s2_reg_runs b ON b.phase = 'before' AND b.n = c.n JOIN s2_reg_runs a ON a.phase = 'after' AND a.n = c.n
 GROUP BY c.kind ORDER BY c.kind;
DO $end$
BEGIN
  IF (SELECT count(*) FROM results WHERE NOT ok) > 0 THEN
    RAISE EXCEPTION 'S2 regression: % check(s) failed', (SELECT count(*) FROM results WHERE NOT ok);
  END IF;
END $end$;
