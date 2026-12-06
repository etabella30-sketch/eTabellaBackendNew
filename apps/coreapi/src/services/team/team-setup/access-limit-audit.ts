import { Injectable, Logger, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { logDataMdl } from '@app/global/interfaces/log.interface';

/*
 * Task 27 R3: one audit entry for every set, clear or refusal of a per-case access limit (POST team-setup/accesslimit).
 *
 * Mechanism: the existing log path Task 21 used for the stop-pagination audit: EventLogService.insertLog -> SP
 * et_log_insert -> the category's function from "LogCategory". Only categories routed to et_log_user still write
 * (et_log_permission / et_log_assign return a uuid from a function declared RETURNS integer and fail since the uuid
 * migration; Task 27 report A.3). et_log_user writes public."UserLog": nUserid = the actor, dCreateDt = now(),
 * nLCatid, cRemark, jOther = the jData below (old and new values included). No new table, SP or category row.
 *
 * Category 22 "Shared File/Folder" (et_log_user): no "access limit" category exists and adding one is a data change; 22
 * has no writer in the code and no reader (et_activity_userlog reads 1-5, 15, 51). cRemark and jData.cKind name the
 * event, so a reader can tell these rows apart. No token, password or request header is ever put in an entry.
 *
 * A failed audit write is logged (Logger.error, ids only) and never changes or blocks the limit write: the limit is
 * already committed by the time the entry is written, and answering an error after a committed change would tell the
 * administrator it failed (the convention of LogInterceptor and the pagination stop audit).
 */
export const ACCESS_LIMIT_LOG_CATEGORY = 22;
export const ACCESS_LIMIT_LOG_KIND = 'case_access_limit';

/** Set on the request by the controller once the service has written its entry; the middleware then writes none. */
export const ACCESS_LIMIT_AUDITED = '__accessLimitAudited';

/**
 * $1 = nCaseid, $2 = nUserid: the person's current limit in the case, as et_case_accesslimit_list reads it (any row
 * without an end = no limit, else the latest end). Not an ended test: it compares nothing with the clock.
 */
export const ACCESS_LIMIT_OLD_SQL =
  'SELECT CASE WHEN bool_or(t."dAccessEnd" IS NULL) THEN NULL ELSE max(t."dAccessEnd") END AS "dOld", count(*)::int AS "nRows" ' +
  'FROM "TeamRelation" t WHERE t."nCaseid" = $1::uuid AND t."nUserid" = $2::uuid';

/** The SP's refusal sentences (2026-12-05, 2026-12-06c/d) and the reason code each is logged with. */
export const ACCESS_LIMIT_REFUSAL_CODES: Readonly<Record<string, string>> = Object.freeze({
  'Not allowed': 'not_allowed',
  'Not a member': 'not_member',
  'Super admin cannot be limited': 'target_super_admin',
  'Cannot limit yourself': 'self',
  'A case admin cannot limit another case admin': 'target_case_admin',
  'Invalid date': 'invalid_date',
});

/**
 * Task 30 R3: the refusals of et_case_accesslimit_set that are about RIGHTS. POST team-setup/accesslimit answers them with
 * HTTP 403 and the same body ({ msg: -1, value }). 'Invalid date' is an input error and keeps its answer.
 */
export const ACCESS_LIMIT_FORBIDDEN_REFUSALS: ReadonlySet<string> = new Set([
  'Not allowed',
  'Not a member',
  'Super admin cannot be limited',
  'Cannot limit yourself',
  'A case admin cannot limit another case admin',
]);

export type AccessLimitResult = 'updated' | 'refused' | 'failed';

export interface AccessLimitAuditEntry {
  actor: unknown;
  nCaseid: unknown;
  nUserid: unknown;
  /** The limit before the call (null = no limit); undefined when it could not be read. */
  dOld?: unknown;
  /** The limit after the call (the old one when nothing was written); undefined when unknown. */
  dNew?: unknown;
  /** What the caller asked for (a date, a date-time or null). */
  dRequested?: unknown;
  cResult: AccessLimitResult;
  cCode: string;
  /** Task 27 R4: the zone a date was read in. */
  cTimezone?: string | null;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const REQUEST_RE = /^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2}))?$/;

const uuidOrNull = (v: unknown): string | null => (typeof v === 'string' && UUID_RE.test(v) ? v.toLowerCase() : null);

/** A stored or requested limit, as text: ISO for a Date, the string when it looks like a date, null, or '[invalid]'. */
export function auditValue(v: unknown): string | null | undefined {
  if (v === undefined) return undefined;
  if (v === null) return null;
  if (v instanceof Date) return Number.isNaN(v.getTime()) ? '[invalid]' : v.toISOString();
  if (typeof v === 'string') {
    if (REQUEST_RE.test(v)) return v;
    const t = new Date(v);
    return v.length <= 40 && /^\d{4}-\d{2}-\d{2}[ T]/.test(v) && !Number.isNaN(t.getTime()) ? t.toISOString() : '[invalid]';
  }
  return '[invalid]';
}

const REMARK: Record<string, string> = {
  set: 'Case access limit set',
  cleared: 'Case access limit cleared',
};

/** The log_insert payload for one entry; null when there is no actor to attribute it to. */
export function accessLimitLogData(e: AccessLimitAuditEntry, now: Date = new Date()): logDataMdl | null {
  const actor = uuidOrNull(e.actor);
  if (!actor) return null;
  const jData: Record<string, unknown> = {
    cKind: ACCESS_LIMIT_LOG_KIND,
    nActorid: actor,
    nCaseid: uuidOrNull(e.nCaseid),
    nUserid: uuidOrNull(e.nUserid),
    dOld: e.dOld === undefined ? null : auditValue(e.dOld),
    bOldKnown: e.dOld !== undefined,
    dNew: e.dNew === undefined ? null : auditValue(e.dNew),
    dRequested: e.dRequested === undefined ? null : auditValue(e.dRequested),
    cResult: e.cResult,
    cCode: e.cCode,
    dAt: now.toISOString(),
  };
  if (e.cTimezone !== undefined) jData.cTimezone = e.cTimezone;
  const cRemark = e.cResult === 'updated' ? (REMARK[e.cCode] ?? 'Case access limit changed')
    : e.cResult === 'refused' ? `Case access limit refused: ${e.cCode}` : `Case access limit failed: ${e.cCode}`;
  return { nLCatid: ACCESS_LIMIT_LOG_CATEGORY, nMasterid: actor, cRemark, jData };
}

/** Writes one entry; never throws. False when nothing was written (no actor, a throw, or a msg -1 answer). */
export async function writeAccessLimitAudit(log: Pick<EventLogService, 'insertLog'> | undefined, logger: Pick<Logger, 'error' | 'warn'>,
  e: AccessLimitAuditEntry): Promise<boolean> {
  const data = accessLimitLogData(e);
  const ids = `case ${uuidOrNull(e.nCaseid) ?? '?'}, user ${uuidOrNull(e.nUserid) ?? '?'}, ${e.cResult} ${e.cCode}`;
  if (!data) {
    logger.warn(`access limit audit skipped (no actor): ${ids}`);
    return false;
  }
  if (!log) {
    logger.error(`access limit audit not written (no log service): ${ids}`);
    return false;
  }
  try {
    const res: any = await log.insertLog(data);
    if (res && !Array.isArray(res) && Number(res.msg) === -1) {
      logger.error(`access limit audit not written: ${ids}`);
      return false;
    }
    return true;
  } catch (error) {
    logger.error(`access limit audit not written: ${ids}: ${(error as Error)?.message ?? 'error'}`);
    return false;
  }
}

/** The reason code of a refusal that never reached the service (middleware, validation pipe, interceptor). */
export function refusalCode(status: number, body: unknown): string {
  const b: any = body && typeof body === 'object' ? body : {};
  if (typeof b.cCode === 'string' && /^[a-z_]{1,40}$/.test(b.cCode)) return b.cCode;
  if (typeof b.detailedError === 'string') {
    try {
      const d = JSON.parse(b.detailedError);
      if (typeof d?.cCode === 'string' && /^[a-z_]{1,40}$/.test(d.cCode)) return d.cCode;
    } catch { /* not JSON */ }
  }
  if (status === 403 && b.message === 'Case Admin rights required') return 'not_case_admin';
  if (status === 400) return 'invalid_request';
  return `http_${status}`;
}

/**
 * On POST team-setup/accesslimit, after JwtMiddleware and before CaseAdminMiddleware: when the request ends with a
 * status of 400 or more and the service did not write the entry (it never ran), writes one 'refused' (4xx) or 'failed'
 * (5xx) entry with the reason code. Reads the response body only to find that code; changes nothing it sends.
 */
@Injectable()
export class AccessLimitAuditMiddleware implements NestMiddleware {
  private readonly logger = new Logger('AccessLimitAudit');

  constructor(private readonly log: EventLogService) { }

  use(req: Request, res: Response, next: NextFunction): void {
    let sent: unknown;
    const json = res.json.bind(res);
    res.json = ((body: unknown) => { sent = body; return json(body); }) as Response['json'];
    res.on('finish', () => {
      if ((req as any)[ACCESS_LIMIT_AUDITED] || res.statusCode < 400) return;
      const body: any = req.body && typeof req.body === 'object' ? req.body : {};
      void writeAccessLimitAudit(this.log, this.logger, {
        actor: body.nMasterid,
        nCaseid: body.nCaseid,
        nUserid: body.nUserid,
        dRequested: 'dAccessEnd' in body ? body.dAccessEnd : undefined,
        cResult: res.statusCode >= 500 ? 'failed' : 'refused',
        cCode: refusalCode(res.statusCode, sent),
      });
    });
    next();
  }
}
