# Upload records: server API for the upload page (2026-12-17)

Upload service (`apps/upload`, served as `uploadapi`). Everything below is behind one switch:

```
UPLOAD_RECORDS_ENABLED=true     # anything else, or unset = off (default)
```

Production does not have the procedures of migrations 17a-17d yet, so the switch stays **off** there until they are
applied. With the switch off:

- the new route answers **404** and checks or asks nothing;
- every existing route, queue job and socket event is exactly as before (proved by the "switch off" tests in each spec);
- `GET upload/status` accepts the new optional `nUDid` but does not look at it.

With the switch on, a record that cannot be written (database down, a refusal) is logged as a warning under
`upload/records` and **never fails or slows an upload**: all record writes on the upload path run in the background.

## 1. Changes to existing routes

### GET `upload/status` (open / resume an upload) - new optional query field

| Field | Type | Notes |
|---|---|---|
| `nUDid` | uuid, optional | The upload file (`UploadDetail`) this identifier uploads. **Send it** (from `check-duplicacy`'s `jResult`). |

When the switch is on and `nUDid` is sent:

- it must be a file of `nUPid` in `nCaseid` (same 403 as a wrong batch: *You are not permitted to use this case*);
- a file that was **cancelled** or has **expired** is refused: **409** `{ code: 'cancelled' | 'expired', message }`,
  nothing is claimed;
- the server remembers `identifier → (case, batch, file)` for 9 days (7-day retention + 2), so the cleaner can mark the
  file *expired* when it removes its parts. Without `nUDid` the cleaner cannot mark that file (it is only logged).

### POST `upload/complete-upload` - unchanged request

With the switch on, a file that was cancelled or has expired gets **409** `{ code: 'cancelled' | 'expired', message }`
before anything is claimed, queued or counted. The page should show the file as *Cancelled* / *Expired* and not retry.

### POST `upload/set-upload-status` - unchanged request

With the switch on, the batch is audited as started (`uploaded`, `step: 'batch_started'`, `nTotal`).

### Socket events - one new reason

| Event | When | Data |
|---|---|---|
| `FILE-INSERT-FAILED` | the file was cancelled / expired after `complete-upload` was accepted (cancel from Processes or another tab) | `{ identifier, nMasterid, msg: -1, reason: 'CANCELLED' \| 'EXPIRED' }` |
| `ZIP-FAILED` | a ZIP's unpacking was cancelled (before it started or at its next entry) | as for the ZIP limits: `{ identifier, nJobid, nMasterid, code: 'UPLOAD_CANCELLED', message, saved, failed, notUnpacked, failures }` - documents already saved stay |

The page already handles `FILE-INSERT-FAILED` (with `reason: 'REPLACE-NOT-STORED'`) and `ZIP-FAILED` with `code`.

## 2. New route

### POST `upload/cancel-remaining` - Cancel remaining upload (PLAN 5, D5)

Signed-in user (same cookie / bearer as the other upload routes). Body (JSON):

| Field | Type | Notes |
|---|---|---|
| `nCaseid` | uuid | case of the batch |
| `nUPid` | uuid | the batch |
| `jUDids` | uuid[] 1-5,000, optional | the files to cancel. **Leave it out to cancel the whole batch**: the server then takes every file of that batch not yet saved, and its ZIPs still unpacking. Send larger lists in several requests. |
| `cReason` | string <= 500, optional | kept in the audit log |
| `cSource` | `'upload-page'` (default) or `'processes'` | where it was asked |

Unknown fields: 400 (global validation).

Checks, in order: the case, the batch and every file named must be in the case and the user allowed on it (403
*You are not permitted to use this case*); the per-case access limit; the upload permission; then the procedure
`et_upload_mark_ended`: only the person who **started the batch**, a **Case Admin** of the case or an
**administrator** may cancel (403 with the procedure's words).

What it does - **never deletes anything**:

- files not yet saved (status `F`) become **cancelled** (`X`); their parts stay on disk until the cleaner removes them;
- **saved documents are never touched** (counted in `nSaved`);
- files already cancelled / expired are counted in `nAlready`;
- a ZIP of the scope that is still unpacking (its upload row is already saved, so it counts in `nSaved`) gets an audit
  row (`cancelled`, step `unpacking`) once the procedure allowed the cancel; the unpacking stops at its next entry
  (checked at most every 3 s) and the entries already saved stay (socket `ZIP-FAILED`, `code: 'UPLOAD_CANCELLED'`);
- an open load file of the batch is ended (`cancelled`) by the procedure;
- the server ignores later work for those files: `status` / `complete-upload` answer 409, a join not started is
  skipped, the final save is skipped (`FILE-INSERT-FAILED`, `reason: 'CANCELLED'`).

**200**:

```json
{ "msg": 1, "value": "2 file(s) cancelled. 1 already saved stay in the case.",
  "nMarked": 2, "nSaved": 1, "nAlready": 0, "nOther": 0, "nUnpacking": 0 }
```

Use `nSaved` for the confirmation's "final saved count". Errors: 400 malformed, 403 not allowed (message shown as is),
404 switch off, 503 could not be done (try again).

What the page must do on Cancel remaining upload: stop sending parts of the batch's unfinished files itself (pause
the queue), call this route once (no `jUDids` for the whole batch), then show the counts. Files already past
`complete-upload` may still finish if their final save started before the cancel (they are then counted as saved).

## 3. What the server records (with the switch on)

### Audit log (`UploadAudit`, `et_upload_audit_add`, migration 17a)

The procedure accepts only these actions: `uploaded, paused, resumed, cancelled, expired, failed, retried, skipped,
replaced, kept_both, loadfile_added, match_confirmed, match_chosen, match_rejected, import_confirmed, details_applied,
checksum_mismatch`. The steps the brief asked for are written with an accepted action and `jDetails.step`:

| Moment | `cAction` | `jDetails` | Person / source |
|---|---|---|---|
| batch announced (`set-upload-status`) | `uploaded` | `{ step: 'batch_started', nTotal }` | the user / `upload-page` |
| `complete-upload` accepted | `uploaded` | `{ step: 'received', cName, nBytes, nParts }` | the user / `upload-page` |
| file saved as a document | `uploaded` | `{ step: 'saved', cPath, cName, cStatus }` | the uploader / `upload-app` |
| file replaced a document | `replaced` | `{ step: 'saved', cOldPath, cNewPath, cName, cStatus }` | the uploader / `upload-app` |
| file not saved | `failed` | `{ step: 'save' \| 'replace' \| 'unpack_start', cReason, cName }` | the uploader / `upload-app` |
| ZIP accepted for unpacking | `uploaded` | `{ step: 'unpack_queued', nJobid, cName }` | the uploader / `upload-app` |
| ZIP entry saved | `uploaded` (with the entry's document) | `{ step: 'saved', cPath, cEntryPath }` | the uploader / `upload-app` |
| ZIP entry refused (limits, unsafe, encrypted...) | `skipped` | `{ step: 'zip_entry', cEntryPath, code, cReason }` | the uploader / `upload-app` |
| ZIP entry failed while unpacking | `failed` | same | the uploader / `upload-app` |
| ZIP unpacked | `uploaded` | `{ step: 'unpacked', nJobid, nTotal, nSaved, nFailed, nRefused }` | the uploader / `upload-app` |
| ZIP stopped (limit / cancel) | `failed` / `cancelled` | `{ step: 'unpack_stopped', nJobid, code, cReason, counts }` | the uploader / `upload-app` |
| Cancel remaining upload | `cancelled` per file + one batch row (the procedure); per unpacking ZIP `{ step: 'unpacking', nJobid }` | | the user / `upload-page` or `processes` |
| expired by the cleaner | `expired` (the procedure) | | no person / `cleaner` |
| stored file already recorded with another checksum | `checksum_mismatch` | `{ cPath, cVersion, nBytes, cSha256, cRole, cReason }` | system / `upload-app` |

### Stored files (`UploadStoredFile`, `et_upload_stored_add`, migration 17b)

| Stored | `cRole` | SHA-256 from |
|---|---|---|
| a joined upload stored as a document | `document` | the join (`joinWhole`, computed while joining; not read again) |
| a ZIP accepted for unpacking | `zip` (no document) | the join |
| a ZIP entry stored as it is | `zipentry` | a hashing stage in the unpack pipeline (computed while written; not read again) |
| a converted PDF of a ZIP entry | `converted` | read once after conversion, before the copy removes it (it is a new file) |

Not recorded (yet): a stand-alone file converted to PDF by the `convert` queue (Convert = replace), a join queued by a
server older than Phase 1 (no checksum known).

## 4. Load file (item 4) - NOT DONE in this change

The procedures (17c) exist on the isolated copy and the server already has the hook the apply step needs
(`UploadRecordsService.onSaved(listener)`, called after every document of a batch is saved - normal files right after
the save, ZIP entries after the ZIP's final status is written, with `cEntryPath`). Not built yet:

- routes to register a load file (store the file under `doc/case<id>/...`, Q6), send rows, match, decide / confirm,
  read status and rows;
- applying a confirmed row's details through `et_admin_update_bundle_details` (Batch file path) and recording
  `et_upload_loadfile_applied`.

Open questions that block a correct apply: Q4 (`et_admin_update_bundle_details` accepts Case Admins only; the plan
checks the uploader's *Edit columns in bulk* key), Q6 (storage folder of the load file), and the ZIP entry statuses
(`et_admin_update_bundle_details` refuses a document that is not `C`).
