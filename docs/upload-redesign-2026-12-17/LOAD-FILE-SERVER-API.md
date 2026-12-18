# Load file: details written by the server - API for the upload page (2026-12-17)

Upload service (`apps/upload`, served as `uploadapi`). PLAN 7.6 / D13; procedures of migration **17c**
(`et_upload_loadfile_*`) and the Batch file write of 2026-12-14 (`et_admin_update_bundle_details`).

Today the page writes a load file's details itself after each document is saved (coreapi `bundles-creations/updatetabs`
and `updatedetails`), which only works while the page stays open. With these routes the page sends the matched rows
**once, at Start**, and the upload service writes each document's details when the document is saved, also after the
page was closed.

Everything is behind the records switch:

```
UPLOAD_RECORDS_ENABLED=true     # anything else, or unset = off (default)
```

Switch off: both routes answer **404** and check or ask nothing; no saved document is looked up; nothing is written.

**Owner rule (2026-12-17):** only a **Case Admin of the case** or a **Super Admin** may have details written by the
server. It is checked when the rows are sent (403 otherwise) and again by `et_admin_update_bundle_details` each time a
document is written (as the person who started the upload).

## 1. When the page still fills the details itself

| Answer of `POST upload/load-file` | What the page does |
|---|---|
| **200** with `cStatus: 'confirmed'` (last part) | Nothing more: the server writes the details. The page must **not** also call `updatetabs` / `updatedetails` for these rows. |
| **404** (switch off, or an older upload service) | Fill the details itself, as today (only if the person may: Case Admin / Super Admin). |
| **403** | Fill nothing. The person may not have details written (see the words below). The page's own write would be refused by coreapi for the same reason. |
| **400** | A bug of the page or a bad row (the message names the row). Fix the row, or fill the details itself. |
| **409** | The load file conflicts with one already used for this upload, or the upload was cancelled / expired (message). Do not fill. |
| **503** / network error | Try the same part again (sending a part again is harmless). If it keeps failing, fill the details itself. |

Order at Start: **send every part of the load file and wait for `cStatus: 'confirmed'` before the first file is
uploaded.** A document saved before the load file was confirmed is not filled by the server (it is not looked at again).

## 2. POST `upload/load-file`

JWT like every upload route (cookie or `Authorization: Bearer`). The token's user is the caller; `nMasterid` in the body
is written by the token middleware and ignored. Body up to **16 MB** on this route only (every other route keeps 100 kB;
nginx `client_max_body_size` for `/uploadapi/` must allow it).

Send the rows in **parts of 1 to 5,000 rows**, one part after the other (not in parallel), the same header in every part.
A load file may have up to **200,000** rows.

```jsonc
{
  "nCaseid": "uuid",
  "nUPid": "uuid",                  // the batch (from check-duplicacy)
  "nSectionid": "uuid",             // the batch's section
  "fileName": "index.xlsx",         // .xlsx or .csv, no folder, at most 260 characters
  "fileBytes": 123456,              // size of the Excel / CSV (0 to 200 MB)
  "fileSha256": "64 hex",           // SHA-256 of the Excel / CSV as chosen (the file itself is not sent or stored)
  "sheetName": "Sheet1",            // optional, at most 260
  "source": "chosen",               // optional: 'chosen' (default) | 'folder' | 'zip' (found inside the chosen folder / ZIP)
  "innerPath": "Vol 1/index.xlsx",  // required unless source is 'chosen': its place in the folder / ZIP (at most 2000)
  "nRowsTotal": 1250,               // rows sent in ALL parts (1 to 200,000)
  "rows": [
    {
      "rowNo": 2,                   // the sheet row number (1 to 1,000,001), once per load file
      "relPath": "Vol 1/Tab 1/a.pdf", // the path as written in the load file / as picked (report only, at most 2000)
      "nUDid": "uuid",              // the upload file of that path (check-duplicacy jResult); for a ZIP entry: the ZIP's
      "entryPath": "Tab 1/a.pdf",   // only for a ZIP entry: its path inside the ZIP ('/' or '\', no '..')
      "match": "exact",             // optional: 'exact' (default) | 'confirmed' (a suggestion or choice the person accepted)
      "values": {                   // only these keys; text only; trimmed; an empty value is dropped (never erases)
        "tab": "1",                 // at most 50
        "exhibitNo": "R-1",         // at most 100
        "description": "Letter",    // at most 1000
        "date": "2024-01-02",       // at most 250 (written as given)
        "author": "Smith",          // at most 250
        "bundle": "B1"              // the folder reference of the document's folder, at most 50
      }
    }
  ]
}
```

Send only rows the page matched to a file of **this** upload (exact, or a suggestion the person said yes to). Rows with
no file, rejected suggestions and folder rows are not sent. Two rows naming the same file (same `nUDid` +
`entryPath`) are a **conflict**: the server writes neither.

### Answer 200

```jsonc
{ "msg": 1, "nLoadfileid": "uuid", "cStatus": "received", "nReceived": 5000, "nRowsTotal": 12000,
  "bComplete": false, "bAlready": false }
// last part (every row in): matched and confirmed
{ "msg": 1, "nLoadfileid": "uuid", "cStatus": "confirmed", "nReceived": 12000, "nRowsTotal": 12000,
  "bComplete": true, "bAlready": false, "nExact": 11990, "nConfirmed": 8, "nConflict": 2 }
// the same load file sent again after it was confirmed: nothing stored again
{ "msg": 1, "nLoadfileid": "uuid", "cStatus": "confirmed", "bComplete": true, "bAlready": true, ... }
```

Sending a part again is harmless (same rows are not added twice). A **different** load file (other name, size, SHA-256
or row count) before the first one was confirmed replaces it (a new version); after it was confirmed: 409.

### Refusals

| Status | When | `message` |
|---|---|---|
| 404 | switch off | - |
| 403 | not signed in: no token or a token that is not valid ("A token is required for authentication"; the shared sign-in check answers 403, not 401; checked live 12-17) | the page cannot send anything without a sign-in |
| 400 | an unknown field (body or row), a bad id, a value too long, a duplicate row number, a file not of this upload, a path inside a file that is not a ZIP | the words name the row, e.g. *Row 12: Tab can have at most 50 characters.* / *Row 12: the file is not in this upload.* |
| 403 | no access to the case / batch / section, upload not allowed, access limit | *You are not permitted to use this case* (and the existing upload-permission words) |
| 403 | **not a Case Admin of this case and not a Super Admin** | *Only a Case Admin of this case or a Super Admin can have the details of a load file written by the server.* |
| 403 | not the person who started this upload | *Only the person who started this upload can send its load file.* |
| 409 | a row number already received with other values | *Item 1: row 2 was already received with other values.* (17c words) |
| 409 | another load file after this one was confirmed | *Details from a load file are already used for this upload; another load file cannot be added.* |
| 409 | the upload was cancelled or has expired | *This upload was cancelled or has expired.* |
| 503 | database unavailable | *The load file could not be saved. Try again.* |

## 3. What the server does when a document is saved

For every document of the batch that is saved - a plain file, a ZIP entry, the original **and** the PDF copy of a
"Keep both" conversion (D13), a replacement - in the background:

1. the batch's newest load file must be `confirmed` (or `applying`) and of the same case;
2. its row is found by the upload file (`nUDid`) and, for a ZIP entry, the path inside the ZIP; only an accepted row
   (exact or confirmed, no conflict);
3. the row's non-empty values are written with `et_admin_update_bundle_details` as the person who started the upload,
   `cSource` *Load file: index.xlsx* (shown in the Batch file log); Tab / Exhibit no. / Description / Date / Author on
   the document, Bundle on the document's folder; a blank never erases;
4. the result is recorded per row and document (`et_upload_loadfile_applied`): `applied` (with old -> new values and
   the Batch log id), `unchanged`, `refused` (the procedure's words, e.g. *Case Admin rights required.*), `skipped`
   (nothing to write, or a folder reference for a document that is not in a folder), `failed`.

It never fails or slows the upload; a problem is logged under `upload/records` and recorded as `failed` when it can be.

## 4. GET `upload/load-file/results`

Query: `nCaseid`, `nUPid`, optional `nPage` (from 1), `nPageSize` (1 to 1,000, default 200). For the person who started
the upload, a Case Admin of the case or a Super Admin (else 403 *Only the person who started this upload, a Case Admin
of this case or a Super Admin can see its load file.*); 404 while the switch is off.

```jsonc
{
  "msg": 1,
  "loadFile": { "nLoadfileid": "uuid", "cName": "index.xlsx", "cStatus": "applying", "nRows": 1250, "nReceived": 1250,
                "jMatch": { "exact": 1248, "conflict": 2 }, "jDecision": { "auto": 1248, "none": 2 },
                "jApplied": { "applied": 1100, "unchanged": 3, "refused": 1 }, "dCreateDt": "...", "dConfirmDt": "..." },
  "nPage": 1, "nPageSize": 200, "nTotal": 1250,
  "rows": [
    { "rowNo": 2, "relPath": "Vol 1/a.pdf", "nUDid": "uuid", "entryPath": null, "match": "exact", "decision": "auto",
      "state": "filled",            // filled | waiting | no-file | failed | skipped | conflict | not-applied
      "message": null, "values": { "tab": "1" },
      "results": [ { "nBundledetailid": "uuid", "cResult": "applied", "nBlogid": "uuid", "dAppliedDt": "..." } ] }
  ]
}
```

No load file for the batch: `{ "msg": 1, "loadFile": null, "rows": [] }`.

`state`: `filled` = written or already equal; `failed` = refused or failed (see `message`); `skipped` = nothing could be
written; `no-file` = its upload file was cancelled or expired; `waiting` = its document is not saved yet; `conflict` =
two rows named the same file; `not-applied` = not accepted.

## 5. Not done / open

- **The Excel / CSV itself is not stored** (storage not decided). 17c needs a bucket key, size and SHA-256: the record
  carries `cPath doc/case<id>/loadfiles/<nUPid>/load-file.<ext>` with `cVersion 'not-stored'` and the page's size and
  SHA-256. "Download load file" from Processes must not be offered for `cVersion 'not-stored'`.
- **Folder rows** (a row that names a folder, `bFolder`) are not supported yet; a folder's reference comes from the
  `bundle` value of its files' rows (rows of one folder must agree: the last one written wins).
- A row whose ZIP entry was not in the ZIP stays `waiting` (no "no file" result can be recorded without a document).
- The load file never reaches `done` (no "last result" is known); it stays `applying`.
- The Admin > Processes run summary does not count details (the run ends before the last details are written); read
  them from this route.
- Converting a `.msg` e-mail (`convert_email`) with "Keep both" does not tell the copy yet.
