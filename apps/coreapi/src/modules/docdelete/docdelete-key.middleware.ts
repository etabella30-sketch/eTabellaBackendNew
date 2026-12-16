import { Injectable, Logger, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { oneCaseOf } from '@app/permissions';
import { NOT_CASE_ADMIN, missingPeopleKey } from '../team/people-card.middleware';

/** "Delete files, folders and sections" (migration 2026-12-16i; Documents > Document Store; Sensitive; off for every role at first). */
export const DOC_DELETE_KEY = 'docs.delete_files_and_folders';
export const DOC_DELETE_DENIED: Readonly<Record<string, string>> = Object.freeze({
    'case.view_case': 'You do not have permission to view this case.',
    [DOC_DELETE_KEY]: 'You do not have permission to delete files, folders or sections in this case.',
});
export const DOC_DELETE_NOT_ONE_CASE = 'The items named are not all in this case.';
const CASE_ADMIN_REQUIRED = 'Case Admin rights required';
const TRY_AGAIN = { msg: -1, value: 'Try again', message: 'Try again' };
const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Admin Documents delete (plan FE docs/superpowers/plans/2026-12-16-admin-delete.md, owner D-2): counting and deleting.
 * A super admin is let through; anyone else must name the case, every single id of the body must be in it, and they
 * must be an active Case Admin there with View case and "Delete files, folders and sections" on (the Documents card
 * rule). The picked lists (jSections, jFolders, jFiles, up to 500 each) are not read here: et_docdel refuses the whole
 * request when one of them is not in the case, and checks again that the caller is a super admin or Case Admin. Runs
 * after JwtMiddleware (which sets req.isAdmin and body.nMasterid from the token) and before the global
 * CaseAccessInterceptor. A check that cannot be read refuses (503).
 */
@Injectable()
export class DocDeleteKeyMiddleware implements NestMiddleware {
    private readonly logger = new Logger(DocDeleteKeyMiddleware.name);
    constructor(private readonly db: DbService) {}

    async use(req: Request, res: Response, next: NextFunction) {
        if (req['isAdmin'] === true) return next();
        const { jSections: _s, jFolders: _f, jFiles: _d, ...body } = (req.body ?? {}) as Record<string, unknown>;
        const nCaseid = typeof body['nCaseid'] === 'string' && UUID_TEXT.test(body['nCaseid']) ? body['nCaseid'] : '';
        if (!nCaseid) return res.status(403).json({ msg: -1, value: CASE_ADMIN_REQUIRED, message: CASE_ADMIN_REQUIRED });
        try {
            const theCase = await oneCaseOf(this.db, body);
            if (theCase === 'down') return res.status(503).json(TRY_AGAIN);
            if (theCase === 'none' || theCase !== nCaseid.toLowerCase()) {
                return res.status(403).json({ msg: -1, value: DOC_DELETE_NOT_ONE_CASE, message: DOC_DELETE_NOT_ONE_CASE, cCode: 'permission_denied' });
            }
            const missing = await missingPeopleKey(this.db, nCaseid, body['nMasterid'], [DOC_DELETE_KEY]);
            if (missing === NOT_CASE_ADMIN) return res.status(403).json({ msg: -1, value: CASE_ADMIN_REQUIRED, message: CASE_ADMIN_REQUIRED });
            if (missing) {
                const sentence = DOC_DELETE_DENIED[missing] ?? 'You do not have permission to do this in this case.';
                return res.status(403).json({ msg: -1, value: sentence, message: sentence, cCode: 'permission_denied', cKey: missing });
            }
        } catch (error) {
            this.logger.error(`Delete key check failed: ${(error as Error)?.message ?? error}`);
            return res.status(503).json(TRY_AGAIN);
        }
        next();
    }
}
