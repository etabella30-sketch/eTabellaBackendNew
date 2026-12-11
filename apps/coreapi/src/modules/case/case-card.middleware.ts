import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';

/** The Case card's keys (PermissionCatalogue, 2026-12-11, D6/D7). */
export const EDIT_CASE_DETAILS = 'case.edit_case_details';
export const VIEW_CASE = 'case.view_case';

/**
 * True when the person may use `key` in the case: `et_my_case_allows` (migration 2026-12-11a) - a super admin, or an
 * open (not archived, access not ended) case where the key is on for them (own change, then team, then role). False on
 * a missing id or a database error: an unanswered check never lets anyone through.
 */
export async function caseAllows(db: DbService, nCaseid: unknown, nUserid: unknown, key: string): Promise<boolean> {
  if (typeof nCaseid !== 'string' || !nCaseid || typeof nUserid !== 'string' || !nUserid) return false;
  const res: any = await db.rowQuery('SELECT public.et_my_case_allows($1::uuid, $2::uuid, $3) AS ok', [nCaseid, nUserid, key]);
  return !!(res?.success && res?.data?.[0]?.ok === true);
}

/** A case admin of the case (an active Case Admin row) for whom every one of `keys` is on: the case admin side of the Case card. */
async function caseAdminWith(db: DbService, nCaseid: unknown, nUserid: unknown, ...keys: string[]): Promise<boolean> {
  if (typeof nCaseid !== 'string' || typeof nUserid !== 'string' || !keys.length) return false;
  if (!(await isCaseAdmin(db, nCaseid, nUserid))) return false;
  for (const key of keys) {
    if (!(await caseAllows(db, nCaseid, nUserid, key))) return false;
  }
  return true;
}

/**
 * `POST case/casebuilder` (2026-12-11, D6). A super admin creates and edits any case, as before. Anyone else may only
 * edit ('E'), and only a case they are an active Case Admin of with Edit case details AND View case on (owner
 * 2026-12-11: a case they cannot view is not theirs to edit); a new case ('N') or any other value is refused before the
 * database. The global ValidationPipe already keeps the body to the Edit case pop-up's
 * fields (CaseModal); `nMasterid` is the signed-in user (JwtMiddleware).
 */
@Injectable()
export class CaseEditMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = (req.body ?? {}) as Record<string, unknown>;
    if (body['permission'] !== 'E') {
      return res.status(403).json({ message: 'Admin rights required', cCode: 'permission_denied' });
    }
    if (!(await caseAdminWith(this.db, body['nCaseid'], body['nMasterid'], EDIT_CASE_DETAILS, VIEW_CASE))) {
      return res.status(403).json({ message: 'You do not have permission to edit this case.', cCode: 'permission_denied', cKey: EDIT_CASE_DETAILS });
    }
    next();
  }
}

/**
 * `POST case/casedelete` (Case card plan C2, 2026-12-11): a super admin only, refused before the database. It was
 * CaseAdminMiddleware: a case admin reached the procedure, which refused them with a 200 { msg: -1 }. The procedure's
 * own check stays.
 */
@Injectable()
export class CaseDeleteMiddleware implements NestMiddleware {
  use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    return res.status(403).json({ message: 'Admin rights required', cCode: 'permission_denied' });
  }
}

/**
 * `GET case/casedetail` (2026-12-11, D7): a super admin, or an active Case Admin of the case with View case on. It was
 * any Case Admin of the case (CaseAdminMiddleware); View case is now read strictly.
 */
@Injectable()
export class CaseViewMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const query = (req.query ?? {}) as Record<string, unknown>;
    if (!(await caseAdminWith(this.db, query['nCaseid'], query['nMasterid'], VIEW_CASE))) {
      return res.status(403).json({ message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: VIEW_CASE });
    }
    next();
  }
}
