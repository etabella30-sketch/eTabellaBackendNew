-- 2026-12-13g_download_dedupe_per_person.down.sql
--
-- Rollback of 2026-12-13g_download_dedupe_per_person.up.sql: removes exactly the lines it added to
-- download.et_insert_download_process (the reuse look-up again ignores the creator and the includes, as before).
-- The result must be one of the known bodies listed in the up script; anything else is refused and nothing changes.
-- No data is written. Packages made while 13g was live stay as they are.
--
-- Safety: one transaction; lock_timeout 5s; etabella_tech_uuid (or etabella.expected_database) only. On production it
-- runs only with the owner's explicit yes (it re-opens finding X1).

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
  src text; m text; nsrc text;
  ins_a CONSTANT text := E'\n          AND pm."nCreateId" = nMasterid                      -- 2026-12-13g (X1): only your own package\n          AND pm."jInclude" IS NOT DISTINCT FROM jIncludeVal  -- 2026-12-13g (X1): only the same includes';
  ins_b CONSTANT text := E'\n          AND pm."nCreateId" = nMasterid                      -- 2026-12-13g (X1): only your own package';
BEGIN
  SELECT p.prosrc INTO src FROM pg_proc p WHERE p.oid = to_regprocedure('download.et_insert_download_process(json, refcursor)');
  IF src IS NULL THEN
    RAISE EXCEPTION 'Drift: download.et_insert_download_process(json, refcursor) does not exist. Nothing was changed.';
  END IF;
  m := md5(replace(src, chr(13), ''));
  IF m IN ('c8f6bea8a97928ac8583f155b25b4d77', 'bd65529f06cb97b22e504fff08d4bcd1', '28fcd9e21a65a1a1b092d16baac04562', 'b61296bec0d0db432b484c731959a8b1', 'b94efbdf5604ab529313331e14ffab2a', '33ad4be7b057b28c41c98911a5a3ec69') THEN
    RAISE NOTICE '2026-12-13g is not applied: nothing to do.';
    RETURN;
  END IF;
  IF m NOT IN ('a2f796c4fc6a1b8c8ee1f7e617022a52', '15ccf8803c0feb4edae197509b8a2c08', 'ad96b9e314ef770761531e3892a9f454', 'c8481b6444d16b83be889d0570abaf64', '1119e2ac713ab5afe412906c5f6ca5bf', '168a5973294a28ac0bc9e9c62a57ab56') THEN
    RAISE EXCEPTION 'Drift: download.et_insert_download_process has an unexpected body (md5 %). Nothing was changed.', m;
  END IF;
  nsrc := replace(replace(src, ins_a, ''), ins_b, '');
  IF md5(replace(nsrc, chr(13), '')) NOT IN ('c8f6bea8a97928ac8583f155b25b4d77', 'bd65529f06cb97b22e504fff08d4bcd1', '28fcd9e21a65a1a1b092d16baac04562', 'b61296bec0d0db432b484c731959a8b1', 'b94efbdf5604ab529313331e14ffab2a', '33ad4be7b057b28c41c98911a5a3ec69') THEN
    RAISE EXCEPTION 'Internal check failed: the restored body is not one of the known bodies. Nothing was changed.';
  END IF;
  EXECUTE 'CREATE OR REPLACE FUNCTION download.et_insert_download_process(parameter json, ref refcursor)'
       || ' RETURNS refcursor LANGUAGE plpgsql AS ' || quote_literal(nsrc);
  RAISE NOTICE '2026-12-13g rolled back (body md5 % -> %).', m, md5(replace(nsrc, chr(13), ''));
END $$;

COMMIT;
