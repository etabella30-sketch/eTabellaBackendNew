-- 2026-12-07a_rsessiondetail_assigned_marker_backfill.sql
--
-- Why
-- ---
-- Task 31 fix round 2 (I3, owner decision 2026-12-06 "Add a marker"). 2026-12-07a adds "RSessionDetail"."bAssigned"
-- (default false) and sets it only on real assignments from then on. Rows written before it all read false, so every
-- existing assignee would lose the session until assigned again. This one-time backfill sets the marker where the only
-- available signal says the row came from an assignment: "cUsertype" IS NOT NULL (session/assign writes the payload's
-- type, the session sync writes 'T'; the preference paths write none). Known limits (task-31-report.md, Fix round 1, I3):
-- a real assignment that found an older preference row kept NULL there and is NOT restored by this file; a preference
-- row never has a type, so none is promoted.
--
-- What
-- ----
--   UPDATE "RSessionDetail" SET "bAssigned" = true WHERE "cUsertype" IS NOT NULL AND "bAssigned" IS NOT TRUE.
--   Only the new column is written. The BEFORE UPDATE trigger that stamps last_modified_at
--   (update_public_rsessiondetail_modtime) is disabled for the update with ALTER TABLE "RSessionDetail" DISABLE TRIGGER
--   and re-enabled with ALTER TABLE ... ENABLE TRIGGER in the same transaction, so no existing value changes. ALTER TABLE
--   takes an ACCESS EXCLUSIVE lock on "RSessionDetail" until COMMIT: every read and write of the table waits for the
--   transaction (seconds on acl; run it in a quiet window).
--   The SymmetricDS capture triggers stay enabled. Their AFTER UPDATE trigger (fsym_on_u_for_pblc_rsssndtl_trg_lv_grp)
--   writes a sym.sym_data row only when its captured columns change ("var_row_data != var_old_data"); "bAssigned" is not
--   one of them, so the backfill adds NO sym.sym_data row (acl, 2026-12-07: 1805302 rows before and after, delta 0).
--
-- Rows
-- ----
-- One UPDATE of one column. No DELETE, TRUNCATE or DROP. Counts are printed before and after.
--
-- Safety
-- ------
--   * One transaction; database guard as the other 2026-12 migrations (etabella.expected_database, default
--     etabella_tech_uuid). Needs 2026-12-07a (the column must exist).
--   * A second run changes nothing (only rows still false are touched).
--   * Production: a separate approval item (owner), not part of 2026-12-07a. The approval covers: one UPDATE of the new
--     column; ALTER TABLE "RSessionDetail" DISABLE / ENABLE TRIGGER update_public_rsessiondetail_modtime (a table lock
--     for the length of the transaction); no sym.sym_data rows (acl delta 0, see What).
--   * Undo (only with approval): there is no record of which rows were false before; 2026-12-07a.down drops the column.
-- Run (after reading it, with the owner's approval of this exact operation):
--   psql ... -d etabella_tech_uuid -v ON_ERROR_STOP=1 -f 2026-12-07a_rsessiondetail_assigned_marker_backfill.sql

BEGIN;
DO $$ BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database for the RSessionDetail assignment marker backfill';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'RSessionDetail' AND column_name = 'bAssigned') THEN
    RAISE EXCEPTION '"RSessionDetail"."bAssigned" does not exist (apply 2026-12-07a first); nothing was changed';
  END IF;
END $$;

SELECT 'before' AS step, count(*) AS rows, count(*) FILTER (WHERE "bAssigned") AS marked,
       count(*) FILTER (WHERE "cUsertype" IS NOT NULL AND "bAssigned" IS NOT TRUE) AS to_mark,
       count(*) FILTER (WHERE "cUsertype" IS NULL) AS untyped
  FROM public."RSessionDetail";

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public."RSessionDetail"'::regclass AND t.tgname = 'update_public_rsessiondetail_modtime') THEN
    EXECUTE 'ALTER TABLE public."RSessionDetail" DISABLE TRIGGER update_public_rsessiondetail_modtime';
  END IF;
END $$;

UPDATE public."RSessionDetail" SET "bAssigned" = true WHERE "cUsertype" IS NOT NULL AND "bAssigned" IS NOT TRUE;

DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public."RSessionDetail"'::regclass AND t.tgname = 'update_public_rsessiondetail_modtime') THEN
    EXECUTE 'ALTER TABLE public."RSessionDetail" ENABLE TRIGGER update_public_rsessiondetail_modtime';
  END IF;
END $$;

SELECT 'after' AS step, count(*) AS rows, count(*) FILTER (WHERE "bAssigned") AS marked,
       count(*) FILTER (WHERE "cUsertype" IS NOT NULL AND "bAssigned" IS NOT TRUE) AS to_mark,
       count(*) FILTER (WHERE "cUsertype" IS NULL) AS untyped
  FROM public."RSessionDetail";
COMMIT;
