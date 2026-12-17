-- 2026-12-13g_download_dedupe_per_person.up.sql
--
-- Exports and outputs card, finding X1 (+X3), owner decision D8 (a) 2026-12-13 (plan docs/superpowers/plans/
-- 2026-12-13-exports-and-outputs-card.md in the front-end repo).
--
-- Why
-- ---
--   download.et_insert_download_process (downloadapi POST startdownload) reuses an existing case package when the case,
--   section, linked-bundle flag and document set match. It does not look at who made it or at its includes, and then
--   registers the caller as a holder of that build. A build is made for its creator: its marks are burned in and its
--   facts / QFacts / tags reports are read as the creator (downloadapi annotate-evidence and package-reports use
--   "nCreateId"). So a second member asking for the same section received the first member's private marks and
--   reports, and could hard-delete the first member's package.
--
-- What it does
-- ------------
--   * Patches the body of download.et_insert_download_process(json, refcursor): in the reuse look-up, after
--       AND pm."nSectionid" = nSectionid
--     it adds
--       AND pm."nCreateId" = nMasterid                       (only the caller's own package)
--       AND pm."jInclude" IS NOT DISTINCT FROM jIncludeVal   (only the same includes; added only when the body reads
--                                                             includes)
--     Nothing else in the body changes: the text before and after the added lines is byte for byte the same.
--   * Same arguments, same answers. A member asking again for their own package with the same includes still gets it
--     back; everyone else gets a build of their own.
--
-- What it does NOT do
-- -------------------
--   * No table, column, other function, grant or owner change; no data written.
--   * Packages already shared before this change stay shared (removing a holder row is a separate, approved operation).
--
-- Known bodies (md5 of the body with carriage returns removed); any other body is refused and nothing changes:
--     c8f6bea8a97928ac8583f155b25b4d77  before 2026-07-01 (isolated stack)  (reads no includes: only the first line is added)
--     bd65529f06cb97b22e504fff08d4bcd1  2026-07-01
--     28fcd9e21a65a1a1b092d16baac04562  2026-07-04
--     b61296bec0d0db432b484c731959a8b1  2026-07-08
--     b94efbdf5604ab529313331e14ffab2a  2026-07-08 as dumped (sp-audit)
--     33ad4be7b057b28c41c98911a5a3ec69  2026-07-09
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s; runs only in etabella_tech_uuid, or in the database named by
--     etabella.expected_database.
--   * The patch is checked before it is written: the anchor must occur exactly once and the new body must be one of the
--     known patched bodies. When the body already carries this change, a second run writes nothing.
--   * Test: 2026-12-13g_download_dedupe_per_person.test.sql (etabella_scratch_* database only).
--   * Rollback: 2026-12-13g_download_dedupe_per_person.down.sql (removes exactly the added lines).
--   * Apply kit: apply-download-dedupe-per-person-2026-12-13g.ps1 (check only by default; -Apply with the owner's yes).

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database %: this script is for etabella_tech_uuid (or the database named by etabella.expected_database). Nothing was changed.', current_database();
  END IF;
END $$;

DO $$
DECLARE
  src text; m text; ins text; nsrc text;
  anchor CONSTANT text := 'AND pm."nSectionid" = nSectionid';
  ins_a  CONSTANT text := E'\n          AND pm."nCreateId" = nMasterid                      -- 2026-12-13g (X1): only your own package\n          AND pm."jInclude" IS NOT DISTINCT FROM jIncludeVal  -- 2026-12-13g (X1): only the same includes';
  ins_b  CONSTANT text := E'\n          AND pm."nCreateId" = nMasterid                      -- 2026-12-13g (X1): only your own package';
BEGIN
  SELECT p.prosrc INTO src FROM pg_proc p WHERE p.oid = to_regprocedure('download.et_insert_download_process(json, refcursor)');
  IF src IS NULL THEN
    RAISE EXCEPTION 'Drift: download.et_insert_download_process(json, refcursor) does not exist. Nothing was changed.';
  END IF;
  m := md5(replace(src, chr(13), ''));
  IF m IN ('a2f796c4fc6a1b8c8ee1f7e617022a52', '15ccf8803c0feb4edae197509b8a2c08', 'ad96b9e314ef770761531e3892a9f454', 'c8481b6444d16b83be889d0570abaf64', '1119e2ac713ab5afe412906c5f6ca5bf', '168a5973294a28ac0bc9e9c62a57ab56') THEN
    RAISE NOTICE '2026-12-13g already applied: nothing to do.';
    RETURN;
  END IF;
  IF m NOT IN ('c8f6bea8a97928ac8583f155b25b4d77', 'bd65529f06cb97b22e504fff08d4bcd1', '28fcd9e21a65a1a1b092d16baac04562', 'b61296bec0d0db432b484c731959a8b1', 'b94efbdf5604ab529313331e14ffab2a', '33ad4be7b057b28c41c98911a5a3ec69') THEN
    RAISE EXCEPTION 'Drift: download.et_insert_download_process has an unexpected body (md5 %). Nothing was changed.', m;
  END IF;
  IF (length(src) - length(replace(src, anchor, ''))) / length(anchor) <> 1 THEN
    RAISE EXCEPTION 'Drift: the reuse look-up was not found exactly once. Nothing was changed.';
  END IF;
  ins := CASE WHEN position('jIncludeVal' IN src) > 0 THEN ins_a ELSE ins_b END;
  nsrc := replace(src, anchor, anchor || ins);
  IF md5(replace(nsrc, chr(13), '')) NOT IN ('a2f796c4fc6a1b8c8ee1f7e617022a52', '15ccf8803c0feb4edae197509b8a2c08', 'ad96b9e314ef770761531e3892a9f454', 'c8481b6444d16b83be889d0570abaf64', '1119e2ac713ab5afe412906c5f6ca5bf', '168a5973294a28ac0bc9e9c62a57ab56') THEN
    RAISE EXCEPTION 'Internal check failed: the patched body is not one of the known patched bodies. Nothing was changed.';
  END IF;
  EXECUTE 'CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)'
       || ' RETURNS refcursor LANGUAGE plpgsql AS ' || quote_literal(nsrc);
  RAISE NOTICE '2026-12-13g applied: a package is reused only for its own creator and the same includes (body md5 % -> %).',
    m, md5(replace(nsrc, chr(13), ''));
END $$;

COMMIT;
