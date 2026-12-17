# Quick OCR on upload (owner yes 2026-12-17)

The upload page offers an OCR quality when "Make text searchable (OCR)" is ticked:

| Page label | Value sent | Engine run | Speed (prod, 8 vCPU, Phase 0) |
|---|---|---|---|
| Standard (Recommended) | `standard` (or nothing) | PP-OCR (`ppocr`), Tesseract only for a page PP-OCR cannot read | about 0.46 pages/s |
| Quick | `quick` | Tesseract only (`tesseract`, `eng`) | about 2.9 pages/s |

## Contract for the page

- **Where:** `POST uploadapi/upload/complete-upload` (the body the page already sends when all parts are in). No other
  call changes; `status`, `upload-chunk` and the rest stay as they are.
- **Field:** `cOcrquality`, a string, next to `bIsocr` and `nOcrtype`.
- **Values:** `'standard'` or `'quick'`. Lower case, exactly. Send it on every file of the batch with `bIsocr: true`
  (a ZIP passes it to every PDF inside it, a converted file to its PDF). With `bIsocr: false` it is ignored.
- **Left out, or any other value** (`'QUICK'`, `'tesseract'`, a number, an object): treated as `'standard'`. The upload
  is never refused for it, and the value is not kept as sent. So a page that does not send it (every page today) gets
  exactly what it gets now.
- `nOcrtype` (2.0 "Normal / Sharp / Sharp + grayscale") is not the quality and is still ignored by the 3.0 OCR; keep
  sending `0`.
- The page's own spec `upload-api.service.spec.ts` lists the complete-upload body's keys ("the sixteen fields"): it needs
  `cOcrquality` added when the page starts sending it.

Example body (only the OCR fields shown):

```json
{ "bIsocr": true, "nOcrtype": 0, "cOcrquality": "quick" }
```

## What the server does with it

1. `MergeChunksReq.cOcrquality` (complete-upload's DTO): any value is turned into `'standard'` or `'quick'` before the
   body is queued (class-transformer `@Transform`, then `@IsIn`), so only those two words reach Redis.
2. The quality rides in the queued jobs, never in the database:
   - a PDF: in the OCR start carried by the copy job (`ocr.data.cOcrquality`);
   - a converted file (Word, image, e-mail...): in the conversion job's data, then in its OCR start;
   - a ZIP: in the unpacking job (`unzip-process` data `cOcrquality`), set on the job detail of every entry, then in each
     entry's OCR start. (`JobMaster` has no column for it and needs none; a retry of the unpacking keeps it.)
   A Standard job carries no quality at all, so it is byte for byte the job of before Quick existed. A job queued before
   this release has none either and runs Standard.
3. `OcrHandoffService.start` asks `et_ocr3_start` for `cEngine: 'tesseract'` when the job says exactly `'quick'`,
   otherwise `'ppocr'`. The log line says `Quick (tesseract)` or `Standard (ppocr)`.
4. The OCR worker (`/opt/etabella-ocr`) already reads a `tesseract` run with Tesseract only (`default_specs` in
   `ocr_worker.py`, unchanged; tests added in `tests/test_ocr_worker.py` pin that choice).

## Where the engine is recorded (no change needed)

`et_ocr3_start` (migration 2026-12-16e, already on prod) already writes the engine:

- `ProcessRun.jSummary.cEngine` of the OCR run: `ppocr` or `tesseract` (Admin > Processes lists `jSummary`;
  `et_ocr3_run` answers it as `cEngine`, which the OCR progress page already reads as `engine`).
- `OcrJob.cEngine` per file.
- `OcrPage.cEngine` per page: the engine that actually read the page (`ppocrv6-small` or `tesseract-fast`; a Standard
  page that PP-OCR could not read shows `tesseract-fast`).

The upload batch's own run (kind `upload`) still says only that OCR was asked for; the OCR run is its own row.

## Database

**No database change.** `et_ocr3_start` already accepts `ppocr | tesseract` (16e), `OcrJob.cEngine` has
`CHECK (cEngine IN ('ppocr','tesseract'))` (16d), and the worker's claim already returns `cEngine` (16g).

## Deploy (production, after review and approval)

1. **Upload app only, first:** copy the new `dist/apps/upload/main.js` to the upload app's folder on 46.202.166.124 and
   restart its pm2 process. It accepts bodies without `cOcrquality` exactly as before, so it can go before the page.
   **Order is strict:** the upload app on prod today refuses unknown body fields (`forbidNonWhitelisted`), so a page that
   sends `cOcrquality` to it gets **400 on complete-upload and the file is not saved**. The page must never go first.
2. **OCR worker: nothing to deploy.** No worker file changed (only a test file in `assets/pythons/ocr/tests`). No need to
   copy anything to `/opt/etabella-ocr` or restart `ocr-worker`. Tesseract 5.3.4 with `eng` is already installed there
   (it is the worker's fallback engine today).
3. **Then the page** that sends `cOcrquality`.

Check after deploy: upload one scanned PDF with Quick; in Admin > Processes its OCR run shows engine `tesseract`, the
upload app log shows `OCR run ... queued for ...: Quick (tesseract)`, and the OCR progress page's pages show
`tesseract-fast`. Upload one with Standard: `ppocr`.

Rollback: roll the page back first (or stop it sending `cOcrquality`), then put the previous upload `main.js` back and
restart. The old upload app answers 400 to any complete-upload that carries `cOcrquality`. OCR jobs already queued
with Quick are still started (the old app ignores the field and runs them Standard).
