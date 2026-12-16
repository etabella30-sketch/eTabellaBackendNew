import { Injectable, Logger, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { oneCaseOf } from '@app/permissions';
import { NOT_CASE_ADMIN, missingPeopleKey } from '../team/people-card.middleware';

/** "Run OCR on existing documents" (migration 2026-12-16f; Documents > Pagination; Sensitive; off for every role at first). */
export const OCR_KEY = 'docs.run_ocr';
export const OCR_DENIED: Readonly<Record<string, string>> = Object.freeze({
    'case.view_case': 'You do not have permission to view this case.',
    [OCR_KEY]: 'You do not have permission to run OCR in this case.',
});
export const OCR_NOT_ONE_CASE = 'The section, folder and file named are not all in this case.';
const CASE_ADMIN_REQUIRED = 'Case Admin rights required';
const TRY_AGAIN = { msg: -1, value: 'Try again', message: 'Try again' };
const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * OCR Phase 2 (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md, K2): counting, starting and controlling OCR runs. A super
 * admin is let through; anyone else must name the case, every section, folder and file id of the body must be in it,
 * and they must be an active Case Admin there with View case and Run OCR on (the Documents card rule). Picked files
 * (jFiles, up to 2,000) are not read here: the database reads only the case's own files (et_ocr3_scope_files). Runs
 * after JwtMiddleware (which sets req.isAdmin and body.nMasterid from the token) and before the global
 * CaseAccessInterceptor. A check that cannot be read refuses (503).
 */
@Injectable()
export class OcrKeyMiddleware implements NestMiddleware {
    private readonly logger = new Logger(OcrKeyMiddleware.name);
    constructor(private readonly db: DbService) {}

    async use(req: Request, res: Response, next: NextFunction) {
        if (req['isAdmin'] === true) return next();
        const { jFiles: _picked, ...body } = (req.body ?? {}) as Record<string, unknown>;
        const nCaseid = typeof body['nCaseid'] === 'string' && UUID_TEXT.test(body['nCaseid']) ? body['nCaseid'] : '';
        if (!nCaseid) return res.status(403).json({ msg: -1, value: CASE_ADMIN_REQUIRED, message: CASE_ADMIN_REQUIRED });
        try {
            const theCase = await oneCaseOf(this.db, body);
            if (theCase === 'down') return res.status(503).json(TRY_AGAIN);
            if (theCase === 'none' || theCase !== nCaseid.toLowerCase()) {
                return res.status(403).json({ msg: -1, value: OCR_NOT_ONE_CASE, message: OCR_NOT_ONE_CASE, cCode: 'permission_denied' });
            }
            const missing = await missingPeopleKey(this.db, nCaseid, body['nMasterid'], [OCR_KEY]);
            if (missing === NOT_CASE_ADMIN) return res.status(403).json({ msg: -1, value: CASE_ADMIN_REQUIRED, message: CASE_ADMIN_REQUIRED });
            if (missing) {
                const sentence = OCR_DENIED[missing] ?? 'You do not have permission to do this in this case.';
                return res.status(403).json({ msg: -1, value: sentence, message: sentence, cCode: 'permission_denied', cKey: missing });
            }
        } catch (error) {
            this.logger.error(`OCR key check failed: ${(error as Error)?.message ?? error}`);
            return res.status(503).json(TRY_AGAIN);
        }
        next();
    }
}
