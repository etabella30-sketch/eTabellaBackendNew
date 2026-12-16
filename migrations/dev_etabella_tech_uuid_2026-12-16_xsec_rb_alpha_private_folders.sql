-- =====================================================================================================================
-- APPLIED on etabella_tech_uuid (Vultr, 3.0 production) 2026-12-16 13:54:51 IST on the owner's "Yes, apply R-B" typed
-- in the xsec session (D3: "Approve D2 and D3, leave D4", relayed earlier). Dry run first, then commit; the in-script
-- after-check and a separate read-only check passed: 14 rows top level at depth 0, links 449 -> 435, no self-parent,
-- missing parent or loop.
-- Read-only pre-check 2026-12-16 13:17 IST and a prod dry run (rolled back): guards pass, UPDATE 14, the 30 affected
-- folders equal a full recount after the folder-move trigger, links 449 -> 435, access rows stay in their own section.
-- The COMMIT run was refused by this session's auto-mode guard (the approval reached it through another session);
-- it waits for the owner's yes typed in the session that runs it. Re-run xsec check pack first on the day.
-- Write-up: side-session notes xsec-folder-links-findings-2026-12-16.md, repair R-B, finding X2.
-- =====================================================================================================================
-- Repair R-B: case "ALPHA DEVELOPER 07". Each of 7 members' private "Raj" and "new utility" folders (14 rows) hangs
-- under the SHARED "Raj" 05f6cf5d / "new utility" 6b54cabf (made 2024-06-27 by one 2.0 action). They cannot be browsed
-- by their owners, and an admin Move/Copy of the shared folder would drag them (with their 14 sub-folders) into the
-- shared section. Each goes to the top level of its owner's own Private Bundle. Section unchanged, nothing deleted.
-- Rollback: dev_etabella_tech_uuid_2026-12-16_xsec_rb_alpha_private_folders_rollback.sql
-- Repair R-B (ALPHA DEVELOPER 07, 14 rows), APPROVED by the owner 2026-12-16: "Approve D2 and D3, leave D4"
-- (relayed verbatim by session local_402546e1). Each member's private "Raj" / "new utility" copy, now hanging under the
-- SHARED "Raj" 05f6cf5d / "new utility" 6b54cabf, goes to the top level of its owner's own Private Bundle.
-- Only "nParentBundleid" changes (to NULL); the section stays. No row is deleted.
-- Fires sym.fn_bundle_parent_move (fixed 2026-12-16 12:53, md5 c4954bf7): depth 1 -> 0 for the 14, their sub-folders
-- 2 -> 1; descendant counts move 0 (the sub-trees hold no files). Also the modtime and SymmetricDS capture triggers.
-- Run with psql -v commit=0 (dry run, rolled back) or -v commit=1 (commit).
-- ROLLBACK (if ever needed): the same 14 rows: SET "nParentBundleid" = old_parent WHERE "nBundleid" = cid AND
--   "nParentBundleid" IS NULL (see xsec-prod-rb-rollback.sql).
\set ON_ERROR_STOP on
-- affected set: the 14, everything below them (any section, UNION), and the old parents with all their ancestors
\set aff 'down(id) AS (SELECT cid FROM r_b UNION SELECT c."nBundleid" FROM "BundleMaster" c JOIN down d ON c."nParentBundleid" = d.id), up(id) AS (SELECT DISTINCT old_parent FROM r_b UNION SELECT b."nParentBundleid" FROM "BundleMaster" b JOIN up u ON b."nBundleid" = u.id WHERE b."nParentBundleid" IS NOT NULL), aff(id, part) AS (SELECT id, ''down'' FROM down UNION SELECT id, ''up'' FROM up)'
-- full recount: depth = number of ancestors (cycle-safe walk up); descendant count = sum of nFileCount in the sub-tree (UNION)
\set rec 'anc(id, cur, n, path) AS (SELECT a.id, b."nParentBundleid", 0, ARRAY[a.id] FROM aff a JOIN "BundleMaster" b ON b."nBundleid" = a.id UNION ALL SELECT x.id, p."nParentBundleid", x.n + 1, x.path || p."nBundleid" FROM anc x JOIN "BundleMaster" p ON p."nBundleid" = x.cur WHERE NOT p."nBundleid" = ANY (x.path)), dep AS (SELECT id, max(n) AS d FROM anc WHERE cur IS NULL GROUP BY id), sub(top, id) AS (SELECT id, id FROM aff UNION SELECT s.top, c."nBundleid" FROM "BundleMaster" c JOIN sub s ON c."nParentBundleid" = s.id), want AS (SELECT s.top, sum(coalesce(b."nFileCount", 0))::int n FROM sub s JOIN "BundleMaster" b ON b."nBundleid" = s.id GROUP BY s.top)'

BEGIN;
SET LOCAL statement_timeout = '60s';
SET LOCAL jit = off;
CREATE TEMP TABLE r_b (cid uuid PRIMARY KEY, csec uuid NOT NULL, old_parent uuid NOT NULL) ON COMMIT DROP;
INSERT INTO r_b VALUES
 ('bb1ca88c-c066-405e-a3f7-fdeba63b9d28','122a21c9-a717-4bbd-908a-22519ab614cd','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('fa8efb70-8916-492a-8263-d44e776610f7','94d9d28f-0ed2-4727-9af1-d2a204b0046c','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('5af8160d-46d8-43f3-9e97-f6eb1642d3f4','ea8048bb-5579-48d9-98dd-3d0f353a9588','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('761c7784-3ca7-436c-818e-f3d60358a61d','765f9427-ae82-4f6b-8a1c-d163c6c0ac8e','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('29a27cc7-fb6f-4e04-ac77-538139a76477','84b696cf-3dbd-48f0-be34-b6badab55c1a','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('17a1b22e-4fba-4c01-9f5c-6dae6b0f7dfb','785b125c-41d6-4b8f-815a-25c7f59141b5','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('5873db84-15b5-4b6b-8bfd-d4aa076e7246','2fdfad99-586a-41f3-b69a-7484f6e5c411','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('15f24cef-6942-4dbc-bf03-9d2ed44350a1','122a21c9-a717-4bbd-908a-22519ab614cd','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('e946d4a7-c36f-4468-9ea8-50c824beb2ea','94d9d28f-0ed2-4727-9af1-d2a204b0046c','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('c9e01a74-1d08-4097-b1de-7f2523dfb64e','ea8048bb-5579-48d9-98dd-3d0f353a9588','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('cd0b1ece-db59-4424-9921-31c03f566aa0','765f9427-ae82-4f6b-8a1c-d163c6c0ac8e','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('9184a89c-fcb7-4aad-8a1e-cefd09d80d29','84b696cf-3dbd-48f0-be34-b6badab55c1a','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('ee5a55da-b94d-43d7-b4b5-95719d985e22','785b125c-41d6-4b8f-815a-25c7f59141b5','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('825339b5-af1f-45be-9538-da1ed9b55bc7','2fdfad99-586a-41f3-b69a-7484f6e5c411','05f6cf5d-59fa-4431-8e60-67ad8c4b4018');
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' THEN RAISE EXCEPTION 'ABORT wrong database'; END IF;
  IF (SELECT count(*) FROM "BundleMaster" b JOIN r_b r ON r.cid = b."nBundleid"
       WHERE b."nSectionid" = r.csec AND b."nParentBundleid" = r.old_parent) <> 14 THEN RAISE EXCEPTION 'ABORT rows are not as recorded'; END IF;
  IF EXISTS (SELECT 1 FROM "BundleMaster" k JOIN r_b r ON k."nSectionid" = r.csec AND k."nParentBundleid" IS NULL AND k."nBundleid" <> r.cid
              JOIN "BundleMaster" b ON b."nBundleid" = r.cid WHERE upper(btrim(k."cBundlename")) = upper(btrim(b."cBundlename")))
    THEN RAISE EXCEPTION 'ABORT a same-name top-level folder exists now'; END IF;
END $g$;

-- extra abort-only guards (not in the note's text; they can only stop the repair)
DO $g2$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
                  WHERE t.tgrelid = '"BundleMaster"'::regclass AND t.tgname = 'trg_bundlemaster_parent_move' AND t.tgenabled = 'O'
                    AND md5(replace(p.prosrc, E'\r', '')) = 'c4954bf719431446a649f97a9cd8d38b')
    THEN RAISE EXCEPTION 'ABORT the folder-move trigger is not the fixed 2026-12-16 version'; END IF;
END $g2$;
CREATE TEMP TABLE rb_before ON COMMIT DROP AS
WITH RECURSIVE :aff, :rec
SELECT a.id, a.part, b."nSectionid", b."nParentBundleid", b."nHierarchyDepth", b."nFileCount", b."nFileCountDescendant",
       dep.d AS want_depth, w.n AS want_desc
  FROM aff a JOIN "BundleMaster" b ON b."nBundleid" = a.id LEFT JOIN dep ON dep.id = a.id LEFT JOIN want w ON w.top = a.id;
DO $g3$ DECLARE bad int; BEGIN
  SELECT count(*) INTO bad FROM rb_before
   WHERE "nHierarchyDepth" IS DISTINCT FROM want_depth OR "nFileCountDescendant" IS DISTINCT FROM want_desc;
  IF bad > 0 OR (SELECT count(*) FROM rb_before) <> 30 THEN
    RAISE EXCEPTION 'ABORT before: % of % affected folders differ from a full recount (expected 0 of 30)', bad, (SELECT count(*) FROM rb_before);
  END IF;
  RAISE NOTICE 'guards pass: 14 rows as recorded, no name clash, fixed trigger, 30 affected folders equal a full recount';
END $g3$;

UPDATE "BundleMaster" b SET "nParentBundleid" = NULL FROM r_b r
 WHERE b."nBundleid" = r.cid AND b."nSectionid" = r.csec AND b."nParentBundleid" = r.old_parent;  -- expect UPDATE 14

-- the same affected folders as before (ids from rb_before), recounted now (outside DO: psql expands :rec only here)
CREATE TEMP TABLE rb_after ON COMMIT DROP AS
WITH RECURSIVE aff(id, part) AS (SELECT id, part FROM rb_before), :rec
SELECT a.id, b."nSectionid", b."nHierarchyDepth", b."nFileCount", b."nFileCountDescendant", dep.d AS want_depth, w.n AS want_desc
  FROM aff a JOIN "BundleMaster" b ON b."nBundleid" = a.id LEFT JOIN dep ON dep.id = a.id LEFT JOIN want w ON w.top = a.id;

DO $c$ DECLARE bad int; n_aff int; links int; acc int; BEGIN
  IF (SELECT count(*) FROM "BundleMaster" b JOIN r_b r ON r.cid = b."nBundleid"
       WHERE b."nParentBundleid" IS NULL AND b."nSectionid" = r.csec AND b."nHierarchyDepth" = 0) <> 14
    THEN RAISE EXCEPTION 'ABORT after: the 14 are not top-level with depth 0 in their own section'; END IF;
  SELECT count(*), count(*) FILTER (WHERE ra."nHierarchyDepth" IS DISTINCT FROM ra.want_depth
                                      OR ra."nFileCountDescendant" IS DISTINCT FROM ra.want_desc
                                      OR ra."nFileCount" IS DISTINCT FROM rb."nFileCount"
                                      OR ra."nSectionid" IS DISTINCT FROM rb."nSectionid")
    INTO n_aff, bad
    FROM rb_after ra JOIN rb_before rb ON rb.id = ra.id;
  IF bad > 0 OR n_aff <> 30 THEN RAISE EXCEPTION 'ABORT after: % of % affected folders differ from a full recount', bad, n_aff; END IF;
  -- per-folder access rows on the moved sub-trees point at the folder's own section
  SELECT count(*) INTO acc FROM rb_before rb
    JOIN "BundleMaster" b ON b."nBundleid" = rb.id
    LEFT JOIN "BDShare" s ON s."nBundleid" = rb.id AND s."nSectionid" IS DISTINCT FROM b."nSectionid"
    LEFT JOIN "BDAssignment" x ON x."nBundleid" = rb.id AND x."nSectionid" IS DISTINCT FROM b."nSectionid"
   WHERE rb.part = 'down' AND (s."nBundleid" IS NOT NULL OR x."nBundleid" IS NOT NULL);
  IF acc > 0 THEN RAISE EXCEPTION 'ABORT after: % share/assignment rows point at another section', acc; END IF;
  SELECT count(*) INTO links FROM "BundleMaster" c JOIN "BundleMaster" p ON p."nBundleid" = c."nParentBundleid"
   WHERE c."nSectionid" <> p."nSectionid";
  IF links <> 435 THEN RAISE EXCEPTION 'ABORT after: cross-section links = % (expected 435)', links; END IF;
  RAISE NOTICE 'after-check pass: 14 top-level, 30 affected folders equal a full recount, access rows in own section, links = %', links;
END $c$;

\qecho '== stored depth / descendant count, before -> after, by part'
SELECT rb.part, rb."nHierarchyDepth" AS depth_before, b."nHierarchyDepth" AS depth_after,
       rb."nFileCountDescendant" AS desc_before, b."nFileCountDescendant" AS desc_after, count(*) AS folders
  FROM rb_before rb JOIN "BundleMaster" b ON b."nBundleid" = rb.id
 GROUP BY 1, 2, 3, 4, 5 ORDER BY 1, 2, 3, 4;

\if :commit
COMMIT;
\echo '== COMMITTED'
\else
ROLLBACK;
\echo '== DRY RUN, rolled back'
\endif
