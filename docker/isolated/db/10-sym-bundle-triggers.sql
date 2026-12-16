-- =====================================================================================================================
-- ISOLATED TEST STACK — production parity for the folder triggers (2026-12-16, permission regression suite).
--
-- Why: production (etabella_tech_uuid) runs four trigger functions in schema "sym" on "BundleMaster" / "BundleDetail"
-- that the isolated test database never had, so a broken trigger could not show up in any test. One did: since
-- 2026-05-20 every folder move on production failed inside sym.fn_bundle_parent_move() (smallint vs integer), and no
-- test saw it (S1 write-up, 2026-12-16). This file gives an isolated-stack database the same columns, functions and
-- triggers as production.
--
-- What production has (read-only pack 2026-12-16 13:02 IST, Q0c, in the S2 / xsec session notes):
--   BundleDetail  trg_bundledetail_filecount          AFTER INSERT/UPDATE/DELETE  fn_bundle_filecount_bd_change
--   BundleDetail  update_public_bundledetail_modtime  (already on the isolated database)
--   BundleMaster  trg_bundlemaster_parent_move        BEFORE INSERT/UPDATE OF "nParentBundleid"  fn_bundle_parent_move
--   BundleMaster  trg_bundlemaster_delete_cascade     BEFORE DELETE  fn_bundle_delete_cascade
--   BundleMaster  update_public_bundlemaster_modtime  (already on the isolated database)
--   plus the SymmetricDS capture triggers (already on the isolated database, engine dead on both).
-- The functions sit in schema "sym" because the production role's search_path is "sym, public" (2026-05-20 migrations
-- were run without a schema name).
--
-- Sources of the bodies (production was NOT read for this file):
--   sym.fn_bundle_parent_move          migrations/dev_etabella_tech_uuid_2026-12-16_bundle_parent_move_fix.sql, the
--                                      fixed body APPLIED on production 2026-12-16 12:52 (md5 of prosrc without CR
--                                      c4954bf719431446a649f97a9cd8d38b, recorded by that migration on production)
--   sym.fn_bundle_delete_cascade       assets/sql-migrations/2026-05-20_bundle_file_counts.up.sql (prosrc md5 without CR
--                                      fcb100cdf1bd7d5ce52230888579159f = the copy of production's body in the scratch
--                                      database etabella_scratch_loopfix_r2, made by the S1 session)
--   sym.fn_bundle_filecount_bd_change  assets/sql-migrations/2026-05-20_bundle_file_counts.up.sql (production's body not
--                                      compared: needs a read-only production read, the owner's yes)
--   sym.update_last_updated_at_column  unchanged, as the isolated database already has it (prosrc md5 without CR
--                                      d31a175a153fff135ae6993349c1aacd = the S1 copy of production's)
-- Columns: "nHierarchyDepth" SMALLINT (2026-05-20_bundle_depth: SMALLINT is what broke the trigger, so it must be
-- SMALLINT here too), "nFileCount" / "nFileCountDescendant" INTEGER (2026-05-20_bundle_file_counts).
--
-- Backfill: "nFileCount" = live files ("cStatus" = 'C') per folder; "nFileCountDescendant" = sum over the folder and
-- every folder below it; "nHierarchyDepth" = distance from the top. Loop-safe (cycle guards), so a parent loop in
-- the data ends. Only these three derived columns are written; no other column, no row added or removed.
--
-- Runs ONLY on an isolated-stack database: "etabella" (the isolated copy) or a scratch database "etabella_scratch_*"
-- / "perm_*". Refuses etabella_tech_uuid, the DigitalOcean etabella.com.uuid and anything else. One transaction;
-- re-runnable (a second run changes nothing but the recount). Run with
--   docker exec -i iso-postgres psql -U postgres -d <db> -v ON_ERROR_STOP=1 < docker/isolated/db/10-sym-bundle-triggers.sql
-- or through docker/isolated/db/make-scratch-db.sh, which runs it on every new scratch database.
-- Check afterwards: docker/isolated/db/check-prod-parity.sql (read only).
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() IN ('etabella_tech_uuid', 'etabella.com.uuid', 'dev.etabella.com.uuid')
     OR NOT (current_database() = 'etabella' OR current_database() LIKE 'etabella\_scratch\_%' OR current_database() LIKE 'perm\_%') THEN
    RAISE EXCEPTION 'Isolated test databases only (etabella, etabella_scratch_*, perm_*); refused on "%". Nothing was changed.', current_database();
  END IF;
  IF to_regnamespace('sym') IS NULL THEN
    RAISE EXCEPTION 'Schema sym is missing: this is not a copy of the eTabella database. Nothing was changed.';
  END IF;
END
$guard$;

-- 1. Columns (as production). The isolated copy of 2026-09-22 already has "nFileCountDescendant", but as a nullable
--    integer without a default: new folders then get NULL and the trigger's "+ 1" keeps it NULL. Production's is
--    INTEGER NOT NULL DEFAULT 0, so the default and NOT NULL are set here too (after the backfill below fills it).
ALTER TABLE public."BundleMaster"
  ADD COLUMN IF NOT EXISTS "nHierarchyDepth" SMALLINT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS "nFileCount" INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS "nFileCountDescendant" INTEGER NOT NULL DEFAULT 0;
DO $types$
BEGIN
  IF (SELECT string_agg(column_name || ' ' || data_type, ', ' ORDER BY column_name) FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'BundleMaster'
         AND column_name IN ('nHierarchyDepth', 'nFileCount', 'nFileCountDescendant'))
     <> 'nFileCount integer, nFileCountDescendant integer, nHierarchyDepth smallint' THEN
    RAISE EXCEPTION 'BundleMaster count / depth columns have other types than production. Nothing was changed.';
  END IF;
END
$types$;
ALTER TABLE public."BundleMaster"
  ALTER COLUMN "nHierarchyDepth" SET DEFAULT 0,
  ALTER COLUMN "nFileCount" SET DEFAULT 0,
  ALTER COLUMN "nFileCountDescendant" SET DEFAULT 0;

-- 2. Trigger functions (production bodies, see header)
CREATE OR REPLACE FUNCTION sym.fn_bundle_parent_move()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_subtree_total INT;
  v_new_depth     INT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW."nParentBundleid" IS NULL THEN
      NEW."nHierarchyDepth" := 0;
    ELSE
      SELECT "nHierarchyDepth" + 1 INTO v_new_depth
      FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid";
      NEW."nHierarchyDepth" := COALESCE(v_new_depth, 0);
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE — only react if parent really changed.
  IF OLD."nParentBundleid" IS NOT DISTINCT FROM NEW."nParentBundleid" THEN
    RETURN NEW;
  END IF;

  v_subtree_total := COALESCE(NEW."nFileCountDescendant", 0);

  -- Subtract from old ancestor chain (cycle-guarded).
  IF OLD."nParentBundleid" IS NOT NULL AND v_subtree_total > 0 THEN
    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path, false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = OLD."nParentBundleid" AND "nBundleid" <> NEW."nBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle AND b."nBundleid" <> NEW."nBundleid"
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" - v_subtree_total
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;

  -- Add to new ancestor chain (cycle-guarded).
  IF NEW."nParentBundleid" IS NOT NULL AND v_subtree_total > 0 THEN
    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path, false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid" AND "nBundleid" <> NEW."nBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle AND b."nBundleid" <> NEW."nBundleid"
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" + v_subtree_total
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;

  -- Refresh depth for the moved node…
  IF NEW."nParentBundleid" IS NULL THEN
    NEW."nHierarchyDepth" := 0;
  ELSE
    SELECT "nHierarchyDepth" + 1 INTO v_new_depth
    FROM "BundleMaster" WHERE "nBundleid" = NEW."nParentBundleid";
    NEW."nHierarchyDepth" := COALESCE(v_new_depth, 0);
  END IF;

  -- …and cascade depth to its subtree.
  WITH RECURSIVE down AS (
    SELECT NEW."nBundleid"      AS "nBundleid",
           NEW."nHierarchyDepth"::int AS depth,
           ARRAY[NEW."nBundleid"] AS path,
           false AS is_cycle
    UNION ALL
    SELECT b."nBundleid", d.depth + 1,
           d.path || b."nBundleid",
           b."nBundleid" = ANY(d.path)
    FROM "BundleMaster" b
    JOIN down d ON b."nParentBundleid" = d."nBundleid"
    WHERE NOT d.is_cycle
  )
  UPDATE "BundleMaster" bm
  SET "nHierarchyDepth" = down.depth
  FROM down
  WHERE bm."nBundleid" = down."nBundleid"
    AND bm."nBundleid" <> NEW."nBundleid"
    AND NOT down.is_cycle;

  RETURN NEW;
END $function$
;

CREATE OR REPLACE FUNCTION sym.fn_bundle_filecount_bd_change() RETURNS trigger
LANGUAGE plpgsql AS $fn$
DECLARE
  v_old_b uuid;
  v_new_b uuid;
BEGIN
  IF (TG_OP = 'INSERT' AND NEW."cStatus" = 'C') THEN
    v_new_b := NEW."nBundleid";
  ELSIF (TG_OP = 'DELETE' AND OLD."cStatus" = 'C') THEN
    v_old_b := OLD."nBundleid";
  ELSIF (TG_OP = 'UPDATE') THEN
    -- Status flip
    IF OLD."cStatus" IS DISTINCT FROM NEW."cStatus" THEN
      IF NEW."cStatus" = 'C' AND OLD."cStatus" IS DISTINCT FROM 'C' THEN
        v_new_b := NEW."nBundleid";
      ELSIF OLD."cStatus" = 'C' AND NEW."cStatus" IS DISTINCT FROM 'C' THEN
        v_old_b := OLD."nBundleid";
      END IF;
    END IF;
    -- nBundleid move (only counts while in cStatus = 'C')
    IF NEW."cStatus" = 'C' AND OLD."cStatus" = 'C'
       AND OLD."nBundleid" IS DISTINCT FROM NEW."nBundleid" THEN
      v_old_b := OLD."nBundleid";
      v_new_b := NEW."nBundleid";
    END IF;
  END IF;

  IF v_old_b IS NULL AND v_new_b IS NULL THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  -- Old chain → −1 on direct + every ancestor's descendant count.
  IF v_old_b IS NOT NULL THEN
    UPDATE "BundleMaster" SET "nFileCount" = "nFileCount" - 1
    WHERE "nBundleid" = v_old_b;

    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path,
             false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = v_old_b
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" - 1
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;

  -- New chain → +1 on direct + every ancestor.
  IF v_new_b IS NOT NULL THEN
    UPDATE "BundleMaster" SET "nFileCount" = "nFileCount" + 1
    WHERE "nBundleid" = v_new_b;

    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path,
             false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = v_new_b
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" + 1
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;

  RETURN COALESCE(NEW, OLD);
END $fn$;

CREATE OR REPLACE FUNCTION sym.fn_bundle_delete_cascade() RETURNS trigger
LANGUAGE plpgsql AS $fn$
BEGIN
  IF OLD."nParentBundleid" IS NOT NULL AND OLD."nFileCountDescendant" > 0 THEN
    WITH RECURSIVE up AS (
      SELECT "nBundleid", "nParentBundleid",
             ARRAY["nBundleid"] AS path, false AS is_cycle
      FROM "BundleMaster" WHERE "nBundleid" = OLD."nParentBundleid"
      UNION ALL
      SELECT b."nBundleid", b."nParentBundleid",
             up.path || b."nBundleid",
             b."nBundleid" = ANY(up.path)
      FROM "BundleMaster" b
      JOIN up ON b."nBundleid" = up."nParentBundleid"
      WHERE NOT up.is_cycle
    )
    UPDATE "BundleMaster" bm
    SET "nFileCountDescendant" = bm."nFileCountDescendant" - OLD."nFileCountDescendant"
    FROM up WHERE bm."nBundleid" = up."nBundleid" AND NOT up.is_cycle;
  END IF;
  RETURN OLD;
END $fn$;

CREATE OR REPLACE FUNCTION sym.update_last_updated_at_column()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    NEW.last_modified_at = NOW();
    RETURN NEW;
END;
$function$;

-- 3. Backfill the derived columns with the triggers that maintain them switched off for this transaction's own
--    updates (they would otherwise re-walk ancestors on every row). Session-local: other sessions keep firing them.
SET LOCAL session_replication_role = replica;

UPDATE public."BundleMaster" bm SET "nFileCount" = coalesce(c.n, 0)
  FROM public."BundleMaster" b0
  LEFT JOIN (SELECT "nBundleid", count(*)::int n FROM public."BundleDetail" WHERE "cStatus" = 'C' AND "nBundleid" IS NOT NULL GROUP BY 1) c
         ON c."nBundleid" = b0."nBundleid"
 WHERE bm."nBundleid" = b0."nBundleid" AND bm."nFileCount" IS DISTINCT FROM coalesce(c.n, 0);

WITH RECURSIVE sub(top, id) AS (
  SELECT "nBundleid", "nBundleid" FROM public."BundleMaster"
  UNION
  SELECT s.top, c."nBundleid" FROM public."BundleMaster" c JOIN sub s ON c."nParentBundleid" = s.id
), want AS (
  SELECT s.top, sum(b."nFileCount")::int n FROM sub s JOIN public."BundleMaster" b ON b."nBundleid" = s.id GROUP BY s.top
)
UPDATE public."BundleMaster" bm SET "nFileCountDescendant" = w.n
  FROM want w WHERE bm."nBundleid" = w.top AND bm."nFileCountDescendant" IS DISTINCT FROM w.n;

WITH RECURSIVE dep AS (
  SELECT "nBundleid", 0 AS d, ARRAY["nBundleid"] AS path FROM public."BundleMaster" WHERE "nParentBundleid" IS NULL
  UNION ALL
  SELECT c."nBundleid", dep.d + 1, dep.path || c."nBundleid"
    FROM public."BundleMaster" c JOIN dep ON c."nParentBundleid" = dep."nBundleid"
   WHERE NOT c."nBundleid" = ANY (dep.path)
)
UPDATE public."BundleMaster" bm SET "nHierarchyDepth" = dep.d
  FROM dep WHERE bm."nBundleid" = dep."nBundleid" AND bm."nHierarchyDepth" IS DISTINCT FROM dep.d;

-- folders in a parent loop are not reached from the top: depth stays as stored (0 on new columns); the integrity check
-- (tools/db-integrity) reports them. No NULL may remain before NOT NULL:
UPDATE public."BundleMaster" SET "nFileCountDescendant" = "nFileCount" WHERE "nFileCountDescendant" IS NULL;
ALTER TABLE public."BundleMaster" ALTER COLUMN "nFileCountDescendant" SET NOT NULL;

SET LOCAL session_replication_role = origin;

-- 4. Triggers (as production)
DROP TRIGGER IF EXISTS trg_bundledetail_filecount ON public."BundleDetail";
CREATE TRIGGER trg_bundledetail_filecount
AFTER INSERT OR UPDATE OR DELETE ON public."BundleDetail"
FOR EACH ROW EXECUTE FUNCTION sym.fn_bundle_filecount_bd_change();

DROP TRIGGER IF EXISTS trg_bundlemaster_parent_move ON public."BundleMaster";
CREATE TRIGGER trg_bundlemaster_parent_move
BEFORE INSERT OR UPDATE OF "nParentBundleid" ON public."BundleMaster"
FOR EACH ROW EXECUTE FUNCTION sym.fn_bundle_parent_move();

DROP TRIGGER IF EXISTS trg_bundlemaster_delete_cascade ON public."BundleMaster";
CREATE TRIGGER trg_bundlemaster_delete_cascade
BEFORE DELETE ON public."BundleMaster"
FOR EACH ROW EXECUTE FUNCTION sym.fn_bundle_delete_cascade();

-- 5. The bodies must be the production ones (see header); anything else stops the whole script.
DO $check$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT x.fn, x.want, md5(replace(p.prosrc, E'\r', '')) AS got
      FROM (VALUES ('fn_bundle_parent_move', 'c4954bf719431446a649f97a9cd8d38b'),
                   ('fn_bundle_delete_cascade', 'fcb100cdf1bd7d5ce52230888579159f'),
                   ('update_last_updated_at_column', 'd31a175a153fff135ae6993349c1aacd')) x(fn, want)
      LEFT JOIN pg_proc p ON p.pronamespace = 'sym'::regnamespace AND p.proname = x.fn
  LOOP
    IF r.got IS DISTINCT FROM r.want THEN
      RAISE EXCEPTION 'sym.%() is not production''s body (md5 % , want %). Nothing was changed.', r.fn, r.got, r.want;
    END IF;
  END LOOP;
END
$check$;

COMMIT;
