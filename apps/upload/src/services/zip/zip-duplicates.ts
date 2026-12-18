/**
 * ZIP files with the name of a document already in that folder (owner: "Fix ZIP bugs", decision "Follow the setting",
 * 2026-12-17). The page's "If a file already exists" answer for a ZIP is sent in complete-upload as `cDuplicates`:
 *  - 'skip': the file is left out (et_upload_unzip_extractation 2026-12-17e marks its row 'skipped');
 *  - anything else, or nothing (the page of before): 'keep', the file becomes a new document beside the existing one.
 * A file inside a ZIP is never written over an existing document. Only the exact string 'skip' skips; a stray value
 * never fails an upload and is never passed on as it came. Pure, no imports: the complete-upload DTO uses it too.
 */
export const ZIP_DUPLICATES = Object.freeze(['keep', 'skip'] as const);
export type ZipDuplicates = (typeof ZIP_DUPLICATES)[number];

export function zipDuplicates(value: unknown): ZipDuplicates {
    return value === 'skip' ? 'skip' : 'keep';
}

/** For a queued job: skip is written down; keep adds nothing, so a keep job is the job of before. */
export function zipDuplicatesField(value: unknown): { cDuplicates?: 'skip' } {
    return zipDuplicates(value) === 'skip' ? { cDuplicates: 'skip' } : {};
}
