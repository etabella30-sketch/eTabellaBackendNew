import { BadRequestException, Injectable, Logger } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisCacheService } from '../redis-cache/redis-cache/redis-cache.service';
import { DOC_DELETE_MAX_ITEMS, docDeleteApplyReq, docDeleteReq } from '../../interfaces/docdelete.interface';

type Rows = Record<string, unknown>[];
export type DocDeleteAnswer = { msg: number; value: unknown; [k: string]: unknown };

/**
 * Admin > Case > Documents delete (plan FE docs/superpowers/plans/2026-12-16-admin-delete.md; owner "Yes, as
 * recommended" 2026-12-16) through et_docdel (migration 2026-12-16h). Who may delete is checked before this by
 * DocDeleteKeyMiddleware (super admin, or Case Admin with View case and "Delete files, folders and sections") and again
 * by the procedure, which also checks every picked id is in the case and refuses while a file is uploading, in OCR,
 * being paginated, or while Pagination or Auto-hyperlink runs in the case. Deleted rows are kept in "DeletedItem" and
 * the stored files are not touched, so a delete can be put back (et_docdel_restore, no screen yet).
 */
@Injectable()
export class DocDeleteService {
    private readonly logger = new Logger(DocDeleteService.name);
    constructor(private readonly db: DbService, private readonly cache: RedisCacheService) {}

    private static lists(b: docDeleteReq): { jSections: string[]; jFolders: string[]; jFiles: string[] } {
        const jSections = b.jSections ?? [], jFolders = b.jFolders ?? [], jFiles = b.jFiles ?? [];
        const n = jSections.length + jFolders.length + jFiles.length;
        if (n < 1 || n > DOC_DELETE_MAX_ITEMS) {
            throw new BadRequestException(`Pick between 1 and ${DOC_DELETE_MAX_ITEMS} files, folders or sections at a time.`);
        }
        if (!b.nMasterid) throw new BadRequestException('Sign in again.');
        return { jSections, jFolders, jFiles };
    }

    private async call(params: Record<string, unknown>): Promise<Rows | null> {
        const res = await this.db.executeRef('docdel', params);
        if (!res?.success) return null;
        return (res.data?.[0] ?? []) as Rows;
    }

    private static counts(row: Record<string, unknown>): Record<string, unknown> {
        const { nSections, nFolders, nFiles, nMarks, nLinks, jNames } = row;
        return { nSections, nFolders, nFiles, nMarks, nLinks, jNames };
    }

    /** What would go: sections, folders, files, and the Marks and links on those files (which stay, hidden with them). */
    async preview(b: docDeleteReq): Promise<DocDeleteAnswer> {
        const lists = DocDeleteService.lists(b);
        const rows = await this.call({ cMode: 'preview', nCaseid: b.nCaseid, nMasterid: b.nMasterid, ...lists });
        if (!rows?.length) return { msg: -1, value: 'Could not count what would be deleted. Try again.' };
        const row = rows[0];
        if (row['msg'] !== 1) return { msg: -1, value: row['value'] ?? 'The request is not valid.' };
        return { msg: 1, value: DocDeleteService.counts(row) };
    }

    /** Deletes when the counts still match what the person confirmed; else msg 2 with the new counts and nothing changed. */
    async apply(b: docDeleteApplyReq): Promise<DocDeleteAnswer> {
        if (![b.nSections, b.nFolders, b.nFiles].every((n) => Number.isInteger(n) && n >= 0)) {
            throw new BadRequestException('Confirm the counts again.');
        }
        const lists = DocDeleteService.lists(b);
        const rows = await this.call({ cMode: 'apply', nCaseid: b.nCaseid, nMasterid: b.nMasterid, ...lists,
            nSections: b.nSections, nFolders: b.nFolders, nFiles: b.nFiles });
        if (!rows?.length) return { msg: -1, value: 'Nothing was deleted. Try again.' };
        const row = rows[0];
        if (row['msg'] === 2) return { msg: 2, value: row['value'], counts: DocDeleteService.counts(row) };
        if (row['msg'] !== 1) return { msg: -1, value: row['value'] ?? 'Nothing was deleted.' };
        try {
            await this.cache.updateCache({ nCaseid: b.nCaseid }, ['bundledetail']);
        } catch (error) {
            this.logger.warn(`Document cache not cleared after delete: ${(error as Error)?.message ?? error}`);
        }
        const { value, nDeleteid, nSections, nFolders, nFiles } = row;
        return { msg: 1, value, nDeleteid, nSections, nFolders, nFiles };
    }
}
