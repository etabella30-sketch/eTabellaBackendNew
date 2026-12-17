import { Injectable } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { UtilityService } from '../utility/utility.service';
import { ocrEngineFor, ocrQuality, ocrQualityField } from './ocr-quality';

/**
 * OCR plan item 2f (FE qa-reports/ocr-cpu-2026-12-16): "Make text searchable (OCR)" on the upload page starts a run of
 * the 3.0 OCR worker, through et_ocr3_start, the procedure the Documents screen's "OCR..." uses. The run shows in
 * Admin > Processes and on the OCR progress page; the original stays as storage version 1.
 *
 * The worker reads the stored copy of the file, so the start is queued only after the copy to storage has finished
 * (the copy job, a conversion, a ZIP entry). Only jobs made here start a run: the old folder / file OCR routes of
 * this app put other jobs on the same queue, and those must not start runs without the Documents screen's
 * "Run OCR" permission.
 *
 * Quick OCR (owner yes 2026-12-17): the page's OCR quality (cOcrquality, see ocr-quality.ts) rides in the job. Quick
 * asks et_ocr3_start for Tesseract ('tesseract'); Standard, nothing or anything else for PP-OCR ('ppocr'). The worker
 * already reads a 'tesseract' run with Tesseract only, and the run records the engine for Admin > Processes.
 */
export const OCR_UPLOAD_SOURCE = 'upload';

/** A start that cannot reach the database is tried again: after 30 s, 1, 2 and 4 min. */
export const OCR_HANDOFF_OPTIONS = Object.freeze({
    attempts: 5,
    backoff: { type: 'exponential', delay: 30_000 },
    timeout: 60_000,
    removeOnComplete: true,
    removeOnFail: false,
});

export interface UploadOcrJob {
    cSource: typeof OCR_UPLOAD_SOURCE;
    nBundledetailid: string;
    data: { nCaseid: string; nMasterid: string; identifier?: string; nUDid?: string | null; nUPid?: string; cOcrquality?: 'quick' };
}

export interface UploadOcrFields {
    nCaseid: string;
    nBundledetailid: string;
    nMasterid: string;
    identifier?: string;
    nUDid?: string | null;
    nUPid?: string;
    /** The page's OCR quality, as sent: only 'quick' is kept (see ocr-quality.ts). */
    cOcrquality?: unknown;
}

export function uploadOcrJob(f: UploadOcrFields): UploadOcrJob {
    return {
        cSource: OCR_UPLOAD_SOURCE,
        nBundledetailid: f.nBundledetailid,
        data: {
            nCaseid: f.nCaseid, nMasterid: f.nMasterid, identifier: f.identifier, nUDid: f.nUDid, nUPid: f.nUPid,
            ...ocrQualityField(f.cOcrquality),
        },
    };
}

export function isUploadOcrJob(value: unknown): value is UploadOcrJob {
    return !!value && typeof value === 'object' && (value as { cSource?: unknown }).cSource === OCR_UPLOAD_SOURCE;
}

export type OcrHandoffResult = { started: true; nProcessid: string } | { started: false; reason: string };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const NOT_VALID = 'The request is not valid.';

@Injectable()
export class OcrHandoffService {
    constructor(private readonly db: DbService, private readonly utility: UtilityService, private readonly log: LogService) { }

    /**
     * Starts one automatic OCR run for the file, by the person who uploaded it, with the engine of the upload's OCR
     * quality (Quick: Tesseract; otherwise PP-OCR, the default). Tells the
     * upload page the run (OCR-JOB with nProcessid) or why there is none (OCR-ERROR). Throws when the database does
     * not answer, so the queue tries again; a refusal is final.
     */
    async start(job: UploadOcrJob): Promise<OcrHandoffResult> {
        const { nBundledetailid } = job;
        const { nCaseid, nMasterid, identifier, nUDid } = job.data ?? ({} as UploadOcrJob['data']);
        const page = { identifier, nMasterid, nCaseid, nBundledetailid, nUDid };
        const where = `upload/${job.data?.nUPid ?? 'ocr'}/${identifier ?? nBundledetailid}`;

        if (![nCaseid, nBundledetailid, nMasterid].every((id) => typeof id === 'string' && UUID.test(id))) {
            return this.refused(page, NOT_VALID, where);
        }
        // Only the exact word 'quick' picks Tesseract, whatever else a queued job holds.
        const cEngine = ocrEngineFor(job.data?.cOcrquality);
        const res = await this.db.executeRef('ocr3_start', {
            nCaseid, jFiles: [nBundledetailid], nMasterid, cTrigger: 'automatic', cEngine, cLanguages: 'eng',
        });
        const row = res?.success ? (res.data?.[0]?.[0] as Record<string, unknown> | undefined) : undefined;
        if (!row) {
            this.log.error(`OCR start for ${nBundledetailid} got no answer: ${res?.error ?? 'no row'}`, where);
            throw new Error('OCR could not be started');
        }
        if (row['msg'] !== 1 || typeof row['nProcessid'] !== 'string') {
            return this.refused(page, typeof row['value'] === 'string' ? row['value'] : NOT_VALID, where);
        }
        const nProcessid = row['nProcessid'];
        const quality = ocrQuality(job.data?.cOcrquality) === 'quick' ? 'Quick' : 'Standard';
        this.log.info(`OCR run ${nProcessid} queued for ${nBundledetailid}: ${quality} (${cEngine})`, where);
        this.utility.emit({ event: 'OCR-JOB', data: { ...page, nProcessid } });
        return { started: true, nProcessid };
    }

    private refused(page: Record<string, unknown>, reason: string, where: string): OcrHandoffResult {
        this.log.error(`OCR start for ${page['nBundledetailid']} refused: ${reason}`, where);
        this.utility.emit({ event: 'OCR-ERROR', data: { ...page, cReason: reason } });
        return { started: false, reason };
    }
}
