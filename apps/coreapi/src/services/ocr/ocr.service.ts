import { BadRequestException, ForbiddenException, Injectable } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { OCR_ACTIONS, ocrControlReq, ocrEventsReq, ocrFilesReq, ocrPagesReq, ocrPauseAllReq, ocrRunReq, ocrScopeReq, ocrStartReq } from '../../interfaces/ocr.interface';

/** Same rule as Admin > Processes: decided here from the token, never from the browser. */
type OcrView = 'all' | 'case' | 'own';
type Rows = Record<string, unknown>[];
export type OcrAnswer = { msg: number; value: unknown; nTotal?: number; [k: string]: unknown };

const READ_FAILED = 'Could not read the OCR progress. Try again.';

/**
 * OCR Phase 2 (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md): starts OCR runs and reads their progress through the
 * et_ocr3_* procedures (migrations 2026-12-16d and 16e). Who may start and control a run is checked before this by
 * OcrKeyMiddleware (super admin, or Case Admin with View case and "Run OCR on existing documents"); the database checks
 * that every file is in the case. Reads follow Admin > Processes: super admin every run, Case Admin the case's runs,
 * anyone else the runs they started. The global CaseAccessInterceptor has already refused anyone not in nCaseid.
 */
@Injectable()
export class OcrService {
    constructor(private readonly db: DbService) {}

    private async view(nCaseid: string | undefined, nMasterid: string | undefined, isAdmin: boolean): Promise<OcrView> {
        if (isAdmin) return 'all';
        if (!nCaseid) throw new BadRequestException('Choose a case.');
        return (await isCaseAdmin(this.db, nCaseid, nMasterid ?? '')) ? 'case' : 'own';
    }

    private async rows(fn: string, params: Record<string, unknown>): Promise<Rows | null> {
        const res = await this.db.executeRef(fn, params);
        if (!res?.success) return null;
        return (res.data?.[0] ?? []) as Rows;
    }

    private static refusal(rows: Rows): OcrAnswer | null {
        const first = rows[0];
        return first && first['msg'] !== 1 ? { msg: -1, value: first['value'] ?? 'The request is not valid.' } : null;
    }

    private static target(b: ocrScopeReq): Record<string, unknown> {
        return {
            nCaseid: b.nCaseid, nSectionid: b.nSectionid ?? null, nBundleid: b.nBundleid ?? null,
            nBundledetailid: b.nBundledetailid ?? null, jFiles: b.jFiles?.length ? b.jFiles : null,
        };
    }

    /** The dialog's counts: files that would be read, their pages, files with no page count, files already in a run. */
    async scope(b: ocrScopeReq): Promise<OcrAnswer> {
        const rows = await this.rows('ocr3_scope', OcrService.target(b));
        if (!rows || !rows.length) return { msg: -1, value: 'Could not count the files. Try again.' };
        const refused = OcrService.refusal(rows);
        if (refused) return refused;
        const { cScope, nFiles, nPages, nNoPages, nBusy } = rows[0];
        return { msg: 1, value: { cScope, nFiles, nPages, nNoPages, nBusy } };
    }

    /** One OCR run for the files of the scope; the worker picks it up. */
    async start(b: ocrStartReq): Promise<OcrAnswer> {
        if (!b.nMasterid) throw new BadRequestException('Sign in again.');
        const rows = await this.rows('ocr3_start', {
            ...OcrService.target(b), cPages: b.cPages?.trim() || null, cEngine: b.cEngine ?? 'ppocr', cLanguages: b.cLanguages ?? 'eng',
            nMasterid: b.nMasterid, cTrigger: 'manual',
        });
        if (!rows || !rows.length) return { msg: -1, value: 'OCR could not start. Try again.' };
        const refused = OcrService.refusal(rows);
        if (refused) return refused;
        const { value, nProcessid, nTotal, nBusy, cScope } = rows[0];
        return { msg: 1, value, nProcessid, nTotal: Number(nTotal) || 0, nBusy, cScope };
    }

    /** Pause, resume, cancel or retry the failed files of one run, after checking the run is in the case. */
    async control(b: ocrControlReq, isAdmin: boolean): Promise<OcrAnswer> {
        if (!(OCR_ACTIONS as readonly string[]).includes(b.cAction)) throw new BadRequestException('The request is not valid.');
        if (!isAdmin && !b.nCaseid) throw new BadRequestException('Choose a case.');
        const cView: OcrView = isAdmin ? 'all' : 'case';
        const found = await this.rows('ocr3_run', { cView, nCaseid: b.nCaseid ?? null, nMasterid: b.nMasterid ?? null, nProcessid: b.nProcessid });
        if (!found) return { msg: -1, value: 'Could not change the run. Try again.' };
        if (!found.length || found[0]['msg'] !== 1) return { msg: -1, value: 'Process not found.' };
        const rows = await this.rows('ocr3_control', { nProcessid: b.nProcessid, cAction: b.cAction, nMasterid: b.nMasterid ?? null });
        if (!rows || !rows.length) return { msg: -1, value: 'Could not change the run. Try again.' };
        return { msg: rows[0]['msg'] === 1 ? 1 : -1, value: rows[0]['value'] };
    }

    /** Pause or resume all OCR (for example during a hearing). Super admin only. */
    async pauseAll(b: ocrPauseAllReq, isAdmin: boolean): Promise<OcrAnswer> {
        if (!isAdmin) throw new ForbiddenException({ msg: -1, value: 'Only a super admin can pause all OCR.', message: 'Only a super admin can pause all OCR.' });
        const rows = await this.rows('ocr3_control', { cAction: b.bPause ? 'pause_all' : 'resume_all', nMasterid: b.nMasterid ?? null });
        if (!rows || !rows.length) return { msg: -1, value: 'Could not change OCR. Try again.' };
        return { msg: rows[0]['msg'] === 1 ? 1 : -1, value: rows[0]['value'] };
    }

    async run(q: ocrRunReq, isAdmin: boolean): Promise<OcrAnswer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('ocr3_run', { cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null, nProcessid: q.nProcessid });
        if (!rows) return { msg: -1, value: READ_FAILED };
        const refused = OcrService.refusal(rows);
        if (refused) return refused;
        if (!rows.length) return { msg: -1, value: 'Process not found.' };
        return { msg: 1, value: rows[0] };
    }

    async files(q: ocrFilesReq, isAdmin: boolean): Promise<OcrAnswer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('ocr3_files', {
            cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null, nProcessid: q.nProcessid,
            cFilter: q.cFilter ?? 'all', nPage: q.nPage ?? 1, nPageSize: q.nPageSize ?? 50,
        });
        if (!rows) return { msg: -1, value: READ_FAILED };
        const refused = OcrService.refusal(rows);
        if (refused) return refused;
        return { msg: 1, value: rows, nTotal: Number(rows[0]?.['nResultTotal'] ?? 0) };
    }

    async pages(q: ocrPagesReq, isAdmin: boolean): Promise<OcrAnswer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('ocr3_pages', { cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null, nJobid: q.nJobid });
        if (!rows) return { msg: -1, value: READ_FAILED };
        return OcrService.refusal(rows) ?? { msg: 1, value: rows };
    }

    async events(q: ocrEventsReq, isAdmin: boolean): Promise<OcrAnswer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('ocr3_events', {
            cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null, nProcessid: q.nProcessid,
            nAfter: q.nAfter ?? null, nLimit: q.nLimit ?? 100,
        });
        if (!rows) return { msg: -1, value: READ_FAILED };
        return OcrService.refusal(rows) ?? { msg: 1, value: rows };
    }
}
