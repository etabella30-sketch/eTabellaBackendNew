# Upload redesign: database drafts for the owner (2026-12-17)

**Status: DRAFTS ONLY. Nothing has been applied to any database.** No SQL that changes anything was run anywhere.
The only database access was read-only SELECTs on the isolated test copy (`iso-postgres`, database `etabella`).

**Every change below needs the owner's approval before it is applied on the test copy, and a second approval before
it is applied on production (`etabella_tech_uuid`).**

Plan: `eTabella angular 21/qa-reports/upload-redesign-2026-12-17/PLAN.md` (rev. 4), sections 4.1, 5, 6, 7, 9 and 14.

## The four changes at a glance

| # | Change | Plan | Files (`migrations/`) | Changes existing tables or procedures? | Risk |
|---|---|---|---|---|---|
| 1 | Upload audit log | G4 | `dev_etabella_tech_uuid_2026-12-17a_upload_audit_log*.sql` | No | LOW |
| 2 | SHA-256 of every stored file | G1 | `dev_etabella_tech_uuid_2026-12-17b_upload_stored_file_sha256*.sql` | No | LOW |
| 3 | Load file storage (Excel / CSV with the batch) | G6, 7, D10-D16 | `dev_etabella_tech_uuid_2026-12-17c_upload_load_file*.sql` | No | LOW to MEDIUM |
| 4 | Upload file statuses *cancelled* and *expired* | 4.1, 5, G9, D2, D5 | `dev_etabella_tech_uuid_2026-12-17d_upload_cancel_expire*.sql` | No table or procedure changed; the new procedure **changes the status letter of unfinished upload rows** when called | MEDIUM |

Each change has three files: the migration, `_rollback.sql`, and `_check_readonly.sql` (a read-only check that runs
in a READ ONLY transaction and is rolled back; run it before and after applying).

**Order:** apply 1 → 2 → 3 → 4. Roll back in the reverse order (4 → 3 → 2 → 1); each rollback refuses to run while a
later change is still in place.

**Common safety features of all four scripts**

- Refuse to run on any database except `etabella_tech_uuid` and the two test copies (`etabella_rg`, `etabella`).
- Additive only: `CREATE TABLE IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION` for new
  names, triggers created only if missing. No `DROP`, `DELETE`, `TRUNCATE` or `UPDATE` of existing rows in any
  migration. Re-running a script is harmless.
- A pre-check stops the script if a table or procedure with one of its names already exists and is not this work's
  (every new procedure carries the marker `upload17` in its body).
- A final check before `COMMIT` confirms every trigger and procedure is in place; otherwise everything is undone.
- **No foreign key to `UploadMaster`, `UploadDetail` or `BundleDetail`.** Two existing procedures hard-delete those
  rows today (`et_upload_clearcompletes`, behind *Clear completed*, and `et_upload_deletefiles`); a foreign key would
  make those buttons fail. The new tables keep their rows even when those rows go (see open question Q1).
- Rollbacks remove only the new procedures. **The new tables and their rows are kept**: they are the audit record,
  and removing them would be a destructive operation needing its own approval.
- All new procedures follow the existing pattern: `(parameter json, ref refcursor)`, called through
  `executeRef('<name without et_>', …)`, answer `msg 1` or `msg -1` with a plain-English reason, and refuse a request
  that cannot be read ("The request is not valid."). Lists are all-or-nothing: one bad item and nothing is saved.
- Access check in every writer, the same rule the upload app uses today (`apps/upload/src/auth/upload-access.ts`):
  an active global administrator, or an active member of the case on an active account. Every id given (batch, upload
  file, document, folder) must belong to that case. The per-case access limit and the permission keys
  (*Edit columns in bulk*, *Import tabs*, Replace) stay checked in the app, as today.
- Readers take `cView` (`all` / `case` / `own`) from coreapi, the same way the Processes screen does today, so
  "who can see the run" decides who can see the log and download the load file (G6, D11).

---

## Change 1: Upload audit log (G4)

**What.** One new table, `"UploadAudit"`, that records every upload event: who (`nUserid`, empty for the server or
cleaner), on whose upload (`nOwnerid`), from where (`cSource`: upload page, Processes, upload app, cleaner, coreapi),
what (`cAction`), the case, the batch (`nUPid`), the upload file (`nUDid`), the document (`nBundledetailid`), the time
(set by the database, not by the caller) and details as JSON (for example old → new values, the reason given, counts).

Actions accepted: uploaded, paused, resumed, cancelled, expired, failed, retried, skipped, replaced, kept_both,
loadfile_added, match_confirmed, match_chosen, match_rejected, import_confirmed, details_applied, checksum_mismatch.

**Append-only.** A trigger refuses every UPDATE and DELETE of a row, and another refuses TRUNCATE, so nothing in the
app can change or remove an entry. (A database superuser could still switch triggers off; see risk R4.)

**New procedures.**
- `et_upload_audit_add`: the app adds up to 5,000 events at once. The person must be a member of the case; only the
  upload app and the cleaner may write an event without a person; *expired* is written by the cleaner only; every
  upload file must be in the batch and the batch in the case; every document must be in the case.
- `et_upload_audit_list`: the log of a case, a batch or a document, newest first, 500 per page, filtered by action.
- Small helpers used by changes 1-4: `et_upload17_jsonb`, `et_upload17_member`, `et_upload17_case_admin`,
  `et_upload17_doc_case`; the trigger function `fn_upload_append_only`.

**Indexes.** By case and time, by batch, by document, and a small time index for date-range reports.

**Touches.** Nothing existing. Reads `UploadMaster`, `UploadDetail`, `UserMaster`, `TeamRelation`, `BundleDetail`,
`BundleMaster`, `SectionMaster`.

**Risk: LOW.** New table and procedures only; nothing calls them until the app is changed. Growth: one row per event
(about one per file uploaded plus a few per batch); the isolated copy has 58,000 upload rows in two years.

**Rollback.** Drops the two procedures and the helpers. The table, its rows and its guard triggers stay.

---

## Change 2: SHA-256 of every stored file (G1, for audit)

**What.** One new table, `"UploadStoredFile"`: for every file the upload puts in storage, the bucket key and version,
the size, the SHA-256, the batch, the upload file, the document and its role (`document`, `zip`, `zipentry`,
`converted`). One row per stored object; the same object can never be recorded with a different checksum, size or
document. Append-only like change 1.

**Why a separate table and not a column on `BundleDetail` or `UploadDetail`.** A new column would be an
`ALTER TABLE` on the busiest tables, and filling it means updating existing rows. A ZIP has one `UploadDetail` row but
gives many documents; a document can have an original and a converted PDF (D13) and later replacements (G7). A
side table records all of them without touching anything existing.

It also proves which documents came from which batch, which change 3 needs: ZIP entries have no `UploadDetail` row
of their own.

**New procedures.**
- `et_upload_stored_add`: the upload app records up to 5,000 stored files at once. Repeating a record is harmless;
  a different checksum for the same object is refused (and should be logged as `checksum_mismatch`).
- `et_upload_stored_list`: the stored files of a batch or a document.

**Touches.** Nothing existing. Requires change 1.

**Risk: LOW.** Same as change 1. The SHA-256 is computed by the upload app (per-part checksums during upload stay on
disk, Phase 1, with no database change).

**Rollback.** Drops the two procedures; the table and rows stay.

---

## Change 3: Load file storage (G6, section 7, D10-D16)

**What.** The Excel or CSV itself goes to the bucket under `doc/case<case id>/…`, like documents, but **is not a
document** (G6). The database keeps three new tables:

| Table | One row per | Holds |
|---|---|---|
| `"UploadLoadFile"` | load file given to a batch | name, type (xlsx / csv), where it came from (own slot, found in the folder, found in the ZIP by the page, found by the server), place inside the folder / ZIP, bucket key and version, size, SHA-256, declared row count, column mapping, the common path start removed (7.3), status, uploader, who confirmed the import and when. A corrected file becomes version 2, 3 …; the earlier one is marked *superseded*, never deleted. |
| `"UploadLoadFileRow"` | spreadsheet row | row number, raw values as read (JSON), folder row or not, the match result (exact / suggested / ambiguous / unmatched / conflict, 7.3), the decision (auto / pending / confirmed / chosen / rejected), the matched upload file (+ path inside the ZIP) or folder, the candidates shown, who decided and when. |
| `"UploadLoadFileApply"` | document (or folder) filled from a row | applied / unchanged / refused / skipped / failed, message, the Batch file log id (`Batchlog`), time. A row matched to an original and its PDF gets two (D13). Append-only. |

Guards: no row of the three tables can be deleted or truncated; row numbers, raw values and the file's identity
(name, key, version, size, checksum, owner, case, batch) cannot be changed once written.

**Status of a load file:** received → (checked or review) → confirmed → applying → done; or superseded, cancelled,
expired.

**New procedures.**
- `et_upload_loadfile_add`: a load file for a batch. Only the person who started the batch; storage key must be under
  the case's own folder; up to 200 MB and 1,000,000 rows; refused once details from an earlier version were used, or
  if the upload was cancelled or expired. Audit: *loadfile_added*.
- `et_upload_loadfile_rows_add`: the raw rows, 5,000 at a time; sending a chunk again is harmless; a row number
  already received with other values is refused; never more rows than declared.
- `et_upload_loadfile_match`: the server's match results. Every file named must be in **this** upload, every folder in
  the upload's section, every candidate in this upload (7.6). Exact → accepted automatically; suggested and ambiguous
  → waiting for the person (D12); unmatched and conflicts → not applied. Checking again clears earlier decisions.
- `et_upload_loadfile_decide`: the person's review. Confirm a suggestion; choose one of the listed candidates; reject.
  **Confirm import / Start upload** (`bConfirm`) turns everything still waiting into *rejected* (not applied) and
  records *import_confirmed* with who and the counts. Audit: *match_confirmed*, *match_chosen*, *match_rejected*.
- `et_upload_loadfile_applied`: the result of writing a row's details, only after the import was confirmed; the
  document must come from the very file the row was matched to (its upload row, or a stored file of it: ZIP entry,
  converted PDF, replacement); *applied* only for accepted matches. Audit: *details_applied* with old → new values.
- `et_upload_loadfile_get`: header and counts; also gives the bucket key for **Download load file**, so only people
  who can see the run can download it (G6, D11).
- `et_upload_loadfile_rows`: the rows, 1,000 per page, with their latest result (validation screen and report, G8).

**These procedures do not write document details.** Writing stays with the Batch file path, which already logs
old → new into `Batchlog` / `BatchlogDetail` (7.6). See open question Q4.

**Touches.** Nothing existing. Requires changes 1 and 2.

**Risk: LOW to MEDIUM.** LOW for the database (new objects only). MEDIUM for privacy: the raw values of a load file
(titles, dates, parties) are kept in the database for as long as the case's upload records (G6 says "kept with the
case's upload records"), and visible to anyone who can see the run. Storage: one row per spreadsheet row (a 100,000-row
load file = 100,000 rows of up to 32 KB of values each; typical rows are well under 1 KB).

**Rollback.** Drops the seven procedures and one helper; the tables and rows stay; the files stay in the bucket.

---

## Change 4: Upload file statuses *cancelled* and *expired* (4.1, 5, G9)

**How statuses are stored today.** `"UploadDetail"."cStatus"`, three characters, default `F`, **no list of allowed
values** in the database. Letters in use: `F` = not finished yet or failed (every file starts as `F`), `C` = saved,
`V` = saved but not verified, `CF` = saved, conversion failed, `OF` = saved, OCR failed. Isolated copy: C 52,273,
F 5,552, V 175 rows; no `X` or `E`.

**Smallest change: two new letters, no table change.** `X` = cancelled, `E` = expired. They are written only by one
new procedure; the table is not altered.

**New procedure `et_upload_mark_ended`.**
- *Cancelled*: called on **Cancel remaining upload** by the person who started the batch, a Case Admin of the case,
  or an administrator (open question Q3).
- *Expired*: called by the cleaner only (7 days with no part arriving, D2).
- Marks **only** the files it is given, only if they belong to the batch, and **only if they are still `F`**. A file
  already saved (C, V, CF, OF) or already ended stays exactly as it is and is counted, so the answer gives the final
  saved count (D5). It never touches a document, a folder, `UploadMaster` or a stored file.
- Locks the rows it decides on, so a file being saved at that moment is either saved or cancelled, never both.
- One audit row per file marked (F → X / E, with the reason) and one for the batch with the counts. The batch's open
  load file becomes *cancelled* / *expired*.
- Refuses to install if any row already uses `X` or `E`.

**This is the only change that alters existing rows, and only at run time.** When the app calls the procedure, the
status letter of unfinished rows changes from `F` to `X` or `E`. Every such change is written to the audit log with
the old value. The owner's approval of this change is also approval of that run-time behaviour.

**Effect on existing screens and reports (not changed by these drafts).**
- `et_upload_report_detail_export` shows `X` / `E` as **"Pending"**; `et_upload_report_summary` counts them as
  **failed** (`nTotal − nCompleted`). Both need a small change before release (phase 2/3), or the report says
  "Pending" for cancelled files.
- The upload page's job tracker ignores letters it does not know (shows no news), so nothing breaks.
- *Clear completed* deletes only `C` rows, so cancelled and expired rows are kept.

**Alternative (not drafted, ask if preferred):** leave `UploadDetail` untouched and record the end in a new side table
(`nUDid`, cancelled / expired, who, when). Nothing is ever overwritten, but every reader (reports, tracker, Processes)
must join the new table to show the state.

**Risk: MEDIUM.** It writes to an existing, busy table at run time, and existing reports mislabel the new letters
until they are updated. On production there may be SymmetricDS triggers on `UploadDetail` (none on the isolated copy):
check read-only before applying.

**Rollback.** Drops the procedure. Rows already marked `X` / `E` **stay marked**: setting them back to `F` would
overwrite data and make finished, cancelled uploads look unfinished. The audit log holds the old value, so a restore
is possible later as its own approved step. The rollback only reports how many rows carry the letters.

---

## Plan items that need NO database change

- **Pause / Resume** (5): page and upload app; parts kept on disk / Redis (Phase 1, done locally). Only the audit
  events *paused* / *resumed* use change 1.
- **Resume after close, one-click resume, re-selection** (4, D1, D3): browser storage + server parts list.
- **Per-part checksums and count / bytes check at completion** (G1 first half): on disk in the upload app.
- **No duplicates on retry** (G2): idempotent parts and `complete-upload` in the upload app.
- **Permission re-check on resume** (G3): app code, existing tables.
- **7-day retention and the cleaner removing temporary parts** (D2, G9): disk / Redis; the cleaner then calls change 4.
- **ZIP limits** (D6, section 8): configuration in the upload app.
- **OCR wording Standard / Quick** (D7), **remove Show sample files** (D8), themed dropdowns, the new page design
  (section 10), Screen Wake Lock: front end only.
- **Reading the Excel / CSV in the page, header mapping, matching engine** (7.2, 7.3): code; only the results are
  stored by change 3.
- **Batch file in Excel matching earlier documents** (D16, 7.8): uses the existing Batch file tables (`Batchlog`);
  could reuse change 3's tables later, not needed now.
- **Report formulas as text** (7.6): export code.

## Not drafted here (they change existing objects; each needs its own approval)

1. **Link Processes runs to an upload batch** (D4, one parent run per batch, child runs per ZIP): `ProcessRun` has no
   batch column; adding one is `ADD COLUMN IF NOT EXISTS` (additive) but `et_process_list` / `et_process_visible`
   must change to show it (existing procedures).
2. **`ProcessRunItem` results *replaced* / *cancelled***: today a CHECK allows only `failed`, `skipped`; adding values
   means dropping and re-adding that CHECK (a DROP, so excluded from these drafts).
3. **Reports showing *Cancelled* / *Expired*** (`et_upload_report_detail_export`, `et_upload_report_summary`): edits
   to existing procedures.
4. **A load-file writer for document details** that checks the uploader's keys instead of Case Admin (see Q4).
5. **Retry one failed file / all failed files** (G5): uses existing statuses; no new table, but the retry SP (if any)
   is app work.

## Open questions for the owner

- **Q1. Clear completed / Delete files remove upload rows today.** `et_upload_clearcompletes` (button *Clear
  completed*) deletes saved `UploadDetail` rows and empty `UploadMaster` rows; `et_upload_deletefiles` deletes
  documents and their upload rows. G9 / D11 say upload records are kept. The new tables keep their own rows either
  way, but the report of an old batch loses its file list once *Clear completed* is pressed. Keep the buttons as they
  are, or change them to hide instead of delete (a separate change)?
- **Q2. Unpacking cancelled half-way.** `et_upload_unzip_extractation` creates the document rows of a ZIP up front
  with status `P`. If a ZIP is cancelled during unpacking, those not-yet-filled document rows stay as `P`. They are not
  touched by change 4 (it never touches documents). How should they be shown or hidden? (Needs app work, maybe a
  separate approved change.)
- **Q3. Who may cancel and who may review matches?** Drafted: cancel = the uploader, a Case Admin of the case, or an
  administrator; review / confirm matches = the uploader only. Should a Case Admin also be able to review and confirm
  someone else's load file from Processes?
- **Q4. Writing details.** `et_admin_update_bundle_details` (Batch file path) accepts Case Admins only and up to 3,000
  rows per call; plan 7.6 checks the uploader's *Edit columns in bulk* key. Use it as is (Case Admins only), or draft
  a successor that checks the key (it writes documents, so it needs its own review)?
- **Q5. Letters X and E.** Confirm with a read-only check on production that no `UploadDetail` row uses them (the
  migration refuses to install otherwise), or choose other letters. Also check production for triggers on
  `UploadDetail`.
- **Q6. Load file storage folder.** Drafted: the file must sit under `doc/case<case id>/…` (2026 documents use this;
  older ones use numeric case folders). Which sub-folder should the upload app use (for example
  `doc/case<id>/loadfiles/<batch>/`)?
- **Q7. Keeping raw Excel values.** Keep all raw row values for the life of the case's upload records (as drafted), or
  only the matched ones?
- **Q8. ZIP entries in the audit log.** Drafted: *uploaded* per upload row (a ZIP is one event; its entries appear in
  `UploadStoredFile`). One event per ZIP entry instead?

## Risks

- **R1. Not executed.** None of the SQL has been run, not even on a throwaway copy (not allowed for this task). Syntax
  and behaviour are **NOT VERIFIED (BLOCKED)** until the owner allows a run on the throwaway `etabella_rg` copy inside
  a transaction that is rolled back (the `ocr3-sqltest.sh` pattern), then the isolated copy.
- **R2. Change 4 overwrites a status at run time** (F → X / E). Logged with the old value, never on saved files.
- **R3. Reports mislabel X / E** until the report procedures are updated.
- **R4. Append-only is enforced by triggers.** A database superuser or the table owner can still disable triggers.
  Only a separate database role for the app would stop that (not drafted).
- **R5. No foreign keys** to existing upload tables (on purpose, see above): ids in the new tables can point at rows
  later deleted by *Clear completed* / *Delete files*.
- **R6. Privacy of load-file values** (change 3): visible to everyone who can see the run.

## What was checked, read-only, on the isolated copy (`iso-postgres`, database `etabella`, PostgreSQL 17.4)

All were SELECTs (information_schema, pg_catalog, counts). Nothing else ran.

| Check | Result |
|---|---|
| `UploadDetail` columns | `cStatus varchar(3) default 'F'`, `isUploaded`, `nBundledetailid`, `cType`, `nUPid`; primary key only, no CHECK, no foreign key, no trigger |
| `UploadDetail` statuses | C/true 52,273; F/false 5,527; V/true 175; F/true 25; no X or E |
| `UploadMaster` | 1,882 batches (2024-12-25 … 2026-12-17); `nSectionid` never empty; primary key only |
| `JobMaster` statuses | C 674, F 16 |
| Procedures that set `UploadDetail.cStatus` | `et_upload_updatefileinfo`, `et_upload_unzip`, `et_upload_replacefile` |
| Readers of the status | report detail export (C → Complete, F → Failed, others → Pending), report summary (failed = total − completed), clear completed (deletes only C) |
| `ProcessRun` / `ProcessRunItem` | CHECK lists for kind / status; `ProcessRunItem.cResult` only failed / skipped |
| Names used by the drafts | no existing table or procedure with any of the new names |
| Storage keys | 2026 documents under `doc/case<uuid>/` (118,904 matching their own case, 315 not); older under numeric folders |
| ZIP rows | `cType = 'ZIP'` |
| `BundleMaster` | `nBundleid`, `nSectionid` present |
| Case Admin role | id `8632ee5c-e854-411c-b83d-c21656ad39ac` named "Case Admin" |

## How to test once approved (proposal)

1. Owner yes for the throwaway copy: run each migration, its `_check_readonly.sql`, a scenario script (add events,
   try UPDATE / DELETE on the audit tables and see them refused, a full load-file flow, cancel and expire on a test
   batch) and each rollback, all inside one transaction that is **rolled back**.
2. Owner yes for the isolated copy: apply 1-4, run the upload e2e tests on the isolated stack only.
3. Owner yes for production: read-only pre-checks (Q5), apply 1 → 4 one by one, each followed by its
   `_check_readonly.sql`.
