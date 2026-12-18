# Upload runs in Admin › Processes — database needs (2026-12-17)

Upload plan 2026-12-17, section 6, decision D4: after uploading, the user can close the upload page and follow the
server work (join → unzip → save) in Admin › Processes.

## Result: NO database change is needed for the feature

Checked read-only (SELECT only) on the isolated test DB, 2026-12-17:

| What | Live definition | Upload runs need |
|---|---|---|
| `ProcessRun_cKind_check` | includes `'upload'` | kind `upload` — allowed |
| `ProcessRun_cStatus_check` | waiting, running, paused, done, partial, failed, cancelled | running → done / partial / failed |
| `et_process_start` | kind `upload`, status waiting or running, section checked against case | used as is |
| `et_process_update` (md5 of `pg_get_functiondef` `5de68c15…`) | statuses waiting, running, done, partial, failed, cancelled; refuses a finished run; merges `jSummary` at top level | used as is |
| `et_process_item` + `ProcessRunItem_cResult_check` | `failed`, `skipped` | failed files with their reason |
| `et_process_status_now` | open run untouched 10 min → `stalled` | the upload app writes a heartbeat once a minute while chunks arrive |
| Batch id (`nUPid`) | no column | kept in `jSummary.nUPid`; the run id per batch is kept in Redis `upload-run/<nUPid>` (7 days) |

The code is ON by default. `UPLOAD_PROCESS_RUNS_ENABLED=false` (or `0`, `off`, `no`) in the upload app's env turns it
off: no read of `UploadMaster`, no `process_*` call, no Redis key.

The lead should confirm production has the same definitions before deploying (the process-runs migration of
2026-12-15 and the OCR "paused" migration of 2026-12-16d). Read-only check:

```sql
SELECT md5(pg_get_functiondef('public.et_process_update(json,refcursor)'::regprocedure));  -- iso: 5de68c1517a33902d6a899604857a4bc
SELECT md5(pg_get_functiondef('public.et_process_start(json,refcursor)'::regprocedure));   -- iso: 24b043cc970d826b7eb53619c88872cf
SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname IN ('ProcessRun_cKind_check','ProcessRunItem_cResult_check');
```

## Optional later improvements (NOT applied, NOT needed today — each needs the owner's approval)

### U-1 Find a run by its upload batch (index only, no procedure change)

Only useful if something must look a run up by `nUPid` (today nothing does: the upload app keeps the run id in Redis).

```sql
-- apply (additive, idempotent; CONCURRENTLY so writes are not blocked — run outside a transaction)
CREATE INDEX CONCURRENTLY IF NOT EXISTS "ProcessRun_upload_batch"
  ON public."ProcessRun" (("jSummary" ->> 'nUPid'))
  WHERE "cKind" = 'upload';

-- rollback (drops only the index; no data)
DROP INDEX CONCURRENTLY IF EXISTS public."ProcessRun_upload_batch";
```

### U-2 Item results `replaced` and `cancelled`

Today a file the user replaced or cancelled on the page is not written as an item (only `failed` / `skipped` exist).
Widening the CHECK is additive for existing rows.

```sql
-- apply
BEGIN;
ALTER TABLE public."ProcessRunItem" DROP CONSTRAINT IF EXISTS "ProcessRunItem_cResult_check";
ALTER TABLE public."ProcessRunItem" ADD CONSTRAINT "ProcessRunItem_cResult_check"
  CHECK ("cResult"::text = ANY (ARRAY['failed','skipped','replaced','cancelled']::text[])) NOT VALID;
ALTER TABLE public."ProcessRunItem" VALIDATE CONSTRAINT "ProcessRunItem_cResult_check";
COMMIT;

-- rollback (fails, on purpose, if rows with the new values exist; they would have to be reviewed first)
BEGIN;
ALTER TABLE public."ProcessRunItem" DROP CONSTRAINT IF EXISTS "ProcessRunItem_cResult_check";
ALTER TABLE public."ProcessRunItem" ADD CONSTRAINT "ProcessRunItem_cResult_check"
  CHECK ("cResult"::text = ANY (ARRAY['failed','skipped']::text[]));
COMMIT;
```

`et_process_item` would also have to accept the new values (its own list) — not drafted; check its body first.

### U-3 `paused` written by the server for an upload run

Today a batch whose page was closed mid-transfer shows as `stalled` after 10 minutes in the database; the Processes
screen shows it as **Paused** ("Waiting for the upload page: x of y files arrived") when not every file has arrived.
If the owner wants the database itself to say `paused`, `et_process_update` must accept it: in its body, line
`vStatus NOT IN ('waiting','running','done','partial','failed','cancelled')` gains `'paused'`. Draft procedure:
save the current `pg_get_functiondef` to a file (rollback = run that file), change only that list, `CREATE OR REPLACE`,
check the md5 changed and nothing else in the diff. The upload app would then also need a "page gone" signal (it has
none today; the browser does not say when a tab is closed), so this is low value. Not recommended now.

### U-4 Retrying a failed file after the run finished

`et_process_update` refuses updates to a finished run (by design). A file retried from the upload page after its batch
run ended is saved normally but does not change the finished run. Options: (a) accept that (today's behaviour),
(b) start a new run for the retry (no DB change; small code change), (c) let upload runs reopen (procedure change).
Owner decision; nothing drafted.

### U-5 Child runs per ZIP

There is no parent/child link on `ProcessRun`. The ZIP's unpacking is shown as the progress of its batch's run
(`jSummary.jZips`, `cCurrent` "Unpacking Evidence.zip: 1,240 of 5,000"). A separate run per ZIP would need a
`nParentid uuid NULL` column plus `et_process_start` / `et_process_list` changes. Not needed today.
