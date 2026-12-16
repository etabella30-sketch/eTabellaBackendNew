-- =====================================================================================================================
-- ISOLATED TEST STACK — read-only parity report: how far is this database from production (2026-12-16)?
--
--   docker exec -i iso-postgres psql -U postgres -X -d <db> -P pager=off < docker/isolated/db/check-prod-parity.sql
--
-- READ ONLY transaction, SELECT only. Compares this database with production's state as recorded on 2026-12-16 by the
-- read-only production pack (S2 / xsec session notes, Q0b function fingerprints and Q0c triggers) and by the 12-16
-- migrations, UPDATED to production as of 2026-12-16 14:25 IST (S2 Phase 1 search 13:52, section guard index 14:02,
-- F2 14:04, et_bundledetail cross-case hotfix 14:07, section guard 14:08, XS-B1 14:25; read-only fingerprint check
-- after 14:25 in the S1 session notes). "same" = identical body; "differs" = the test would not exercise production's
-- code; "missing" = absent.
-- =====================================================================================================================
BEGIN TRANSACTION READ ONLY;

\qecho '=== triggers on BundleMaster / BundleDetail (production 2026-12-16 14:25: the 7 non-SymmetricDS triggers below)'
WITH want(relname, tgname, fn) AS (VALUES
  ('BundleDetail', 'trg_bundledetail_filecount', 'fn_bundle_filecount_bd_change'),
  ('BundleDetail', 'trg_bundledetail_section_guard', 'fn_bundledetail_section_guard'),
  ('BundleMaster', 'trg_bundlemaster_section_guard', 'fn_bundlemaster_section_guard'),
  ('BundleDetail', 'update_public_bundledetail_modtime', 'update_last_updated_at_column'),
  ('BundleMaster', 'trg_bundlemaster_delete_cascade', 'fn_bundle_delete_cascade'),
  ('BundleMaster', 'trg_bundlemaster_parent_move', 'fn_bundle_parent_move'),
  ('BundleMaster', 'update_public_bundlemaster_modtime', 'update_last_updated_at_column'))
SELECT w.relname, w.tgname, w.fn AS production_fn,
       coalesce(n.nspname || '.' || p.proname, '-') AS here_fn,
       CASE WHEN t.oid IS NULL THEN 'missing' WHEN t.tgenabled = 'D' THEN 'disabled'
            WHEN p.proname = w.fn THEN 'same' ELSE 'differs' END AS status
  FROM want w
  LEFT JOIN pg_class c ON c.relname = w.relname AND c.relnamespace = 'public'::regnamespace
  LEFT JOIN pg_trigger t ON t.tgrelid = c.oid AND t.tgname = w.tgname AND NOT t.tgisinternal
  LEFT JOIN pg_proc p ON p.oid = t.tgfoid
  LEFT JOIN pg_namespace n ON n.oid = p.pronamespace
 ORDER BY 1, 2;

\qecho '=== sym trigger function bodies (md5 of prosrc without CR; production values from the 12-16 migration / S1 copy)'
WITH want(fn, md5) AS (VALUES
  ('fn_bundle_parent_move', 'c4954bf719431446a649f97a9cd8d38b'),
  ('fn_bundle_delete_cascade', 'fcb100cdf1bd7d5ce52230888579159f'),
  ('update_last_updated_at_column', 'd31a175a153fff135ae6993349c1aacd'),
  ('fn_bundle_filecount_bd_change', NULL))
SELECT w.fn, left(w.md5, 8) AS production, left(md5(replace(p.prosrc, E'\r', '')), 8) AS here,
       CASE WHEN p.oid IS NULL THEN 'missing' WHEN w.md5 IS NULL THEN 'not compared (production body not read)'
            WHEN md5(replace(p.prosrc, E'\r', '')) = w.md5 THEN 'same' ELSE 'differs' END AS status
  FROM want w LEFT JOIN pg_proc p ON p.pronamespace = 'sym'::regnamespace AND p.proname = w.fn
 ORDER BY 1;

\qecho '=== derived folder columns (production: nHierarchyDepth smallint, nFileCount / nFileCountDescendant integer)'
SELECT want.col, coalesce(c.data_type, 'missing') AS here
  FROM (VALUES ('nHierarchyDepth'), ('nFileCount'), ('nFileCountDescendant')) want(col)
  LEFT JOIN information_schema.columns c
         ON c.table_schema = 'public' AND c.table_name = 'BundleMaster' AND c.column_name = want.col
 ORDER BY 1;

\qecho '=== procedures (md5_8 of pg_get_functiondef as the production pack prints it; "same (no CR)" = equal once CRs are removed)'
WITH want(fn, prod_raw, prod_nocr) AS (VALUES
  ('et_admin_copy_bundles', '940f5125', NULL),
  ('et_admin_move_bundles', '0d65f1d7', NULL),
  ('et_assign_bundles', 'eaeaed7b', 'eaeaed7bcbcf84852016865a5295a2bb'),
  ('et_bundle_search', '6c8a9bc3', '6c8a9bc30380ba16f4bfeb671f9eea1f'),
  ('et_bundlebuilder', 'a3d4f6a6', NULL),
  ('et_bundledetail', '087cc9f0', NULL),
  ('et_bundledetail_search', 'a10cb75b', NULL),
  ('et_hidden_folder_ids', NULL, NULL),
  ('et_section_visible', NULL, NULL),
  ('fn_bundlemaster_section_guard', '3c64a931', NULL),
  ('fn_bundledetail_section_guard', '3ee5802f', NULL),
  ('et_bundles', '6f50b413', '6f50b4138cd304f9e48d13d576439608'),
  ('et_copy_bundles', '34ee9fd4', NULL),
  ('et_cut_bundles', 'f388f5f7', NULL),
  ('et_share_sectionbundle', 'b2cace1b', NULL),
  ('et_unassign_bundles', '5641b3fa', NULL),
  ('et_activity_bundledata_scoped', NULL, NULL),
  ('et_case_bundle_sizes_scoped', NULL, NULL),
  ('et_get_filedata', NULL, NULL),
  ('et_individual_doc_info', NULL, NULL),
  ('et_download_selected_files', NULL, NULL),
  ('et_download_getdata', NULL, NULL),
  ('et_export_files', NULL, NULL),
  ('et_can_access_filedata', NULL, NULL))
SELECT w.fn, coalesce(w.prod_raw, '?') AS production, coalesce(left(md5(pg_get_functiondef(p.oid)), 8), '-') AS here,
       CASE WHEN p.oid IS NULL THEN 'missing'
            WHEN w.prod_raw IS NULL THEN 'not compared (not in the production pack)'
            WHEN left(md5(pg_get_functiondef(p.oid)), 8) = w.prod_raw THEN 'same'
            WHEN md5(replace(pg_get_functiondef(p.oid), E'\r', '')) = w.prod_nocr THEN 'same (no CR)'
            ELSE 'differs' END AS status
  FROM want w LEFT JOIN pg_proc p ON p.pronamespace = 'public'::regnamespace AND p.proname = w.fn
 ORDER BY 1;

ROLLBACK;
