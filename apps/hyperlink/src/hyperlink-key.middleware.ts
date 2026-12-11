import { HttpException, Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { DOCS_SERVICE_KEYS, assertCaseKeys } from '@app/global/utility/module-permission/case-keys';
import { oneCaseOf } from '@app/permissions';

export const HYPERLINK_NOT_ONE_CASE = 'The section, folder and file named are not all in this case.';
const CASE_ADMIN_REQUIRED = 'Case Admin rights required';
const TRY_AGAIN = { msg: -1, value: 'Try again' };

/**
 * Documents card S2 (plan 2026-12-11-documents-card, owner D4 (a)): starthyperlink, indexhyperlink and deephyperlink
 * write hyperlinks into the case's documents. A super admin is unchanged; anyone else must be an active Case Admin of
 * the one case every id of the body is in, with View case and Auto hyperlink on there. Runs after JwtMiddleware (which
 * sets req.isAdmin and body.nMasterid from the token) and before the global CaseAccessInterceptor.
 */
@Injectable()
export class HyperlinkKeyMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = (req.body ?? {}) as Record<string, unknown>;
    const nCaseid = await oneCaseOf(this.db, body);
    if (nCaseid === 'down') return res.status(503).json(TRY_AGAIN);
    if (nCaseid === 'none') {
      return res.status(403).json({ msg: -1, value: HYPERLINK_NOT_ONE_CASE, message: HYPERLINK_NOT_ONE_CASE, cCode: 'permission_denied' });
    }
    const nMasterid = typeof body['nMasterid'] === 'string' ? body['nMasterid'] : '';
    if (!(await isCaseAdmin(this.db, nCaseid, nMasterid))) {
      return res.status(403).json({ msg: -1, value: CASE_ADMIN_REQUIRED, message: CASE_ADMIN_REQUIRED });
    }
    try {
      await assertCaseKeys(this.db, nCaseid, nMasterid, [DOCS_SERVICE_KEYS.AUTO_HYPERLINK]);
    } catch (error) {
      if (error instanceof HttpException) return res.status(error.getStatus()).json(error.getResponse());
      return res.status(503).json(TRY_AGAIN);
    }
    next();
  }
}
