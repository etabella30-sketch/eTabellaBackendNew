import { createParamDecorator, ExecutionContext, Logger } from '@nestjs/common';
import type { DbService } from '../db/pg/db.service';
import type { CaseAccessGateService, CaseAccessVerdict } from './case-access-gate';
import { caseAccessException, isCaseAccessEnforced } from './case-access.interceptor';

const logger = new Logger('CaseAccessLimit');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** $1 = nUserid. A platform admin whose account is active (UserMaster.isAdmin and cStatus 'A', as the download / export gates, G2). */
export const CASE_ACCESS_ADMIN_SQL =
  `SELECT EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin"`;

export interface CaseAccessLimitOptions {
  /**
   * Task 30 fix round 1 (C1): let a `revoked` answer (rows in the case, none active) pass. Only for the own-work helpers
   * (case-object-team-read.ts), whose cases were kept by an admin, an ACTIVE membership or the own-work text: a revoked
   * person can only have been kept by the own-work text, and is then served exactly as a person with no row.
   */
  readonly revokedPasses?: boolean;
}

/**
 * The access limit for a handler that works the case out itself (the download, export and upload helpers), after it
 * knows the caller: refuses with the interceptor's own 403 / 503 bodies. Inert unless the release switch is on (no
 * query at all then); a caller with no person id (service key) passes; a platform admin passes; a failed admin or
 * gate look-up is 503. `sources` are request-shaped objects (e.g. `{ nCaseid }`), read by the gate.
 */
export async function assertCaseAccessLimit(
  gate: Pick<CaseAccessGateService, 'check'>,
  db: Pick<DbService, 'rowQuery'>,
  userId: unknown,
  sources: readonly unknown[],
  enforced: () => boolean = isCaseAccessEnforced,
  isAdmin?: boolean,
  options: CaseAccessLimitOptions = {},
): Promise<void> {
  if (!enforced()) return;
  if (typeof userId !== 'string' || !UUID_RE.test(userId)) return;
  if (isAdmin === true) return;

  let verdict: CaseAccessVerdict;
  try {
    // The caller's middleware already said whether they are a platform admin when the handler could pass that on.
    if (isAdmin === undefined && await lookupIsAdmin(db, userId)) return;
    verdict = await gate.check({ userId, isAdmin: false }, sources);
  } catch (error) {
    // Any failure, a 503 included (one from elsewhere may carry another body), leaves as the fixed 503 below.
    logger.warn(`case access check failed: ${(error as Error)?.message ?? 'error'}`);
    verdict = { kind: 'unavailable' };
  }
  // Task 30 fix round 1 (C1): inside the own-work helpers an inactive person is a person with no row (the own-work text
  // has already decided), so a revoked answer is no refusal there.
  if (verdict.kind === 'revoked' && options.revokedPasses === true) return;
  if (verdict.kind === 'ended') {
    logger.warn(`case access ended: user=${userId} case=${verdict.nCaseid}`);
  }
  const refusal = caseAccessException(verdict);
  if (refusal) throw refusal;
}

/**
 * Whether the person is a platform admin, from UserMaster; 503 when it cannot be read. Used only where the handler has
 * no admin answer from its middleware (see callerIsAdminOf).
 */
export async function lookupIsAdmin(db: Pick<DbService, 'rowQuery'>, userId: string): Promise<boolean> {
  let bAdmin: unknown;
  try {
    const res: any = await db.rowQuery(CASE_ACCESS_ADMIN_SQL, [userId]);
    bAdmin = res?.success && Array.isArray(res.data) && res.data.length === 1 ? res.data[0]?.bAdmin : undefined;
  } catch (error) {
    logger.warn(`case access admin look-up failed: ${(error as Error)?.message ?? 'error'}`);
  }
  if (typeof bAdmin !== 'boolean') throw caseAccessException({ kind: 'unavailable' });
  return bAdmin;
}

/** The admin answer the sign-in middleware left on a request (`isAdmin`, or the stamped caller's `isPlatformAdmin`); undefined when it left none. */
export function callerIsAdminOf(req: any): boolean | undefined {
  if (req?.isAdmin === true || req?.etCaller?.isPlatformAdmin === true) return true;
  if (req?.isAdmin === false || req?.etCaller?.isPlatformAdmin === false) return false;
  return undefined;
}

/** Handler parameter: `callerIsAdminOf(request)`, handed to the case-limit helpers so they need no UserMaster query. */
export const CallerIsAdmin = createParamDecorator((_data: unknown, ctx: ExecutionContext): boolean | undefined =>
  callerIsAdminOf(ctx.switchToHttp().getRequest()));
