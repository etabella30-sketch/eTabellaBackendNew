-- Test of dev_etabella_tech_uuid_2026-12-16g_ocr_claim_restart.sql on a THROWAWAY database (etabella_rg) only.
-- Runs the 16d test first (its stand-ins, the 12-15 Processes migration, 16d and every 16d check), then this migration
-- (-v g=<file>), then the checks below. Each check prints "PASS <name>"; the first failure stops the run.
-- Without -v g the first check fails (the RED step). Runs inside ONE transaction that is rolled back (see
-- ocr3g-sqltest.sh): nothing stays behind, nothing is deleted.
\set ON_ERROR_STOP 1
\i :d16test
\if :{?g}
\i :g
\endif

DO $t$
DECLARE
  r jsonb; run1 uuid; jobA uuid; jobB uuid;
  case1 constant text := '11111111-1111-1111-1111-111111111111';
  ann constant text := 'c0000000-0000-0000-0000-00000000000a';
  f1 constant text := 'd0000000-0000-0000-0000-000000000001';
  f3 constant text := 'd0000000-0000-0000-0000-000000000003';
BEGIN
  -- the 16d checks leave open jobs behind; inside this rolled-back test they are set aside so this run is first
  UPDATE "OcrJob" SET "cStatus" = 'cancelled' WHERE "cStatus" IN ('queued', 'running');
  UPDATE "BDAttributes" SET "cIsPaginate" = false;
  run1 := (pg_temp.one('et_process_start', jsonb_build_object('cKind','ocr','nCaseid',case1,'nMasterid',ann,'bCancellable',true))->>'nProcessid')::uuid;
  PERFORM pg_temp.one('et_ocr3_enqueue', jsonb_build_object('nProcessid', run1, 'jFiles', jsonb_build_array(
            jsonb_build_object('nBundledetailid', f3), jsonb_build_object('nBundledetailid', f1))));
  jobA := (pg_temp.one('et_ocr3_claim', '{"cWorker":"ocr-46-202"}')->>'nJobid')::uuid;
  jobB := (SELECT "nJobid" FROM "OcrJob" WHERE "nProcessid" = run1 AND "nJobid" <> jobA);

  -- the worker restarts (same fixed name) while its file is still marked as being read, heartbeat fresh
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"ocr-46-202"}');
  PERFORM pg_temp.ok('a restarted worker takes back the file it had in hand at once, counted as lost once',
      (r->>'nJobid')::uuid = jobA
      AND (SELECT "cStatus" = 'running' AND "cWorker" = 'ocr-46-202' AND "nLost" = 1 FROM "OcrJob" WHERE "nJobid" = jobA)
      AND (SELECT "cStatus" = 'queued' FROM "OcrJob" WHERE "nJobid" = jobB), r);

  -- another worker asking for work leaves a file that is being read (fresh heartbeat) where it is
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"ocr-other"}');
  PERFORM pg_temp.ok('another worker does not take a file that is being read',
      (r->>'nJobid')::uuid = jobB
      AND (SELECT "cWorker" = 'ocr-46-202' AND "nLost" = 1 AND "cStatus" = 'running' FROM "OcrJob" WHERE "nJobid" = jobA), r);

  -- a file that stopped its worker three times fails instead of restarting it for ever
  UPDATE "OcrJob" SET "nLost" = 2 WHERE "nJobid" = jobA;
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"ocr-46-202"}');
  PERFORM pg_temp.ok('the third restart on the same file fails the file',
      (SELECT "cStatus" = 'failed' FROM "OcrJob" WHERE "nJobid" = jobA) AND (r->>'msg')::int = 0, r);

  -- a worker that stopped answering is still taken over after 5 minutes, as before
  UPDATE "OcrJob" SET "dHeartbeat" = now() - interval '10 minutes' WHERE "nJobid" = jobB;
  r := pg_temp.one('et_ocr3_claim', '{"cWorker":"ocr-46-202"}');
  PERFORM pg_temp.ok('a silent worker''s file is taken over after 5 minutes, as before',
      (r->>'nJobid')::uuid = jobB
      AND (SELECT "cWorker" = 'ocr-46-202' AND "nLost" = 1 FROM "OcrJob" WHERE "nJobid" = jobB), r);
  PERFORM pg_temp.ok('the claim answers no worker name with a refusal',
      (pg_temp.one('et_ocr3_claim', '{"cWorker":" "}')->>'msg')::int = -1);
END
$t$;

-- the rollback puts back the 16d text exactly, and 16g can be applied again after it
\if :{?grb}
\i :grb
DO $r$
BEGIN
  PERFORM pg_temp.ok('the rollback puts back et_ocr3_claim as 16d wrote it',
      (SELECT left(md5(replace(prosrc, chr(13), '')), 8) FROM pg_proc WHERE proname = 'et_ocr3_claim') = '8f452acf');
END
$r$;
\i :g
DO $r$
BEGIN
  PERFORM pg_temp.ok('16g applies again after its rollback',
      (SELECT prosrc LIKE '%16g: own leftovers%' FROM pg_proc WHERE proname = 'et_ocr3_claim'));
END
$r$;
\endif
