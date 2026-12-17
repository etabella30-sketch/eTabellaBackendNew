import { BadRequestException, Injectable } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { processCancelReq, processListReq, processOneReq, processSummaryReq } from '../../interfaces/processes.interface';

/** Who sees which runs (plan auto-hyperlink-2026-12-15, decision 6). Decided here from the token, never from the browser. */
export type ProcessView = 'all' | 'case' | 'own';

type Answer = { msg: number; value: unknown; nTotal?: number; cView?: ProcessView };

/**
 * Admin > Processes (plan qa-reports/auto-hyperlink-2026-12-15, phase A): the background runs of a case, read from
 * "ProcessRun" through the et_process_* procedures.
 * - super admin: every case (nCaseid optional);
 * - Case Admin of the case: every run of the case;
 * - anyone else in the case: the runs they started.
 * The global case-access gate has already refused anyone without an active team row in nCaseid.
 */
@Injectable()
export class ProcessesService {
    constructor(private readonly db: DbService) {}

    private async view(nCaseid: string | undefined, nMasterid: string | undefined, isAdmin: boolean): Promise<ProcessView> {
        if (isAdmin) return 'all';
        if (!nCaseid) throw new BadRequestException('Choose a case.');
        return (await isCaseAdmin(this.db, nCaseid, nMasterid ?? '')) ? 'case' : 'own';
    }

    private async rows(fn: string, params: Record<string, unknown>): Promise<Record<string, unknown>[] | null> {
        const res = await this.db.executeRef(fn, params);
        if (!res?.success) return null;
        return (res.data?.[0] ?? []) as Record<string, unknown>[];
    }

    private refusal(rows: Record<string, unknown>[]): Answer | null {
        const first = rows[0];
        return first && first['msg'] !== 1 ? { msg: -1, value: first['value'] ?? 'The request is not valid.' } : null;
    }

    async list(q: processListReq, isAdmin: boolean): Promise<Answer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('process_list', {
            cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null, cKind: q.cKind ?? null, cStatus: q.cStatus ?? null,
            nPage: q.nPage ?? 1, nPageSize: q.nPageSize ?? 25,
        });
        if (!rows) return { msg: -1, value: 'Failed to read the processes.' };
        const refused = this.refusal(rows);
        if (refused) return refused;
        return { msg: 1, value: rows, nTotal: Number(rows[0]?.['nResultTotal'] ?? 0), cView };
    }

    async one(q: processOneReq, isAdmin: boolean): Promise<Answer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('process_get', { cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null, nProcessid: q.nProcessid });
        if (!rows) return { msg: -1, value: 'Failed to read the process.' };
        const refused = this.refusal(rows);
        if (refused) return refused;
        if (!rows.length) return { msg: -1, value: 'Process not found.' };
        return { msg: 1, value: rows[0] };
    }

    async summary(q: processSummaryReq, isAdmin: boolean): Promise<Answer> {
        const cView = await this.view(q.nCaseid, q.nMasterid, isAdmin);
        const rows = await this.rows('process_summary', { cView, nCaseid: q.nCaseid ?? null, nMasterid: q.nMasterid ?? null });
        if (!rows) return { msg: -1, value: 'Failed to read the processes.' };
        const refused = this.refusal(rows);
        if (refused) return refused;
        return { msg: 1, value: rows, cView };
    }

    async cancel(b: processCancelReq, isAdmin: boolean): Promise<Answer> {
        const cView = await this.view(b.nCaseid, b.nMasterid, isAdmin);
        const rows = await this.rows('process_cancel', { cView, nCaseid: b.nCaseid ?? null, nMasterid: b.nMasterid ?? null, nProcessid: b.nProcessid });
        if (!rows || !rows.length) return { msg: -1, value: 'Failed to cancel the process.' };
        return { msg: rows[0]['msg'] === 1 ? 1 : -1, value: rows[0]['value'] };
    }
}
