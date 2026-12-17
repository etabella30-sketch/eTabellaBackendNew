/**
 * OCR quality chosen on the upload page (Quick OCR, owner yes 2026-12-17), sent in complete-upload as `cOcrquality`:
 *  - 'standard' (Standard, Recommended): PP-OCR, the accurate engine; the default.
 *  - 'quick' (Quick): Tesseract, several times faster, less accurate.
 * Only the exact string 'quick' picks Tesseract. Anything else, or nothing, is Standard: never refused (a stray value
 * must not fail an upload) and never passed on as it came. The engine names are the ones et_ocr3_start allows
 * ('ppocr' | 'tesseract'); the run records the engine (ProcessRun jSummary.cEngine, OcrJob.cEngine) for Admin > Processes.
 * Pure, no imports: the complete-upload DTO uses it too.
 */
export const OCR_QUALITIES = Object.freeze(['standard', 'quick'] as const);
export type OcrQuality = (typeof OCR_QUALITIES)[number];
export type OcrEngine = 'ppocr' | 'tesseract';

export function ocrQuality(value: unknown): OcrQuality {
    return value === 'quick' ? 'quick' : 'standard';
}

export function ocrEngineFor(value: unknown): OcrEngine {
    return ocrQuality(value) === 'quick' ? 'tesseract' : 'ppocr';
}

/** For a queued job: Quick is written down; Standard adds nothing, so a Standard job is the job of before Quick. */
export function ocrQualityField(value: unknown): { cOcrquality?: 'quick' } {
    return ocrQuality(value) === 'quick' ? { cOcrquality: 'quick' } : {};
}
