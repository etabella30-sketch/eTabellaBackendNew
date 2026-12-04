import { Logger } from '@nestjs/common';
import type { DbService } from '../db/pg/db.service';
import type { CaseAccessGateService, CaseAccessVerdict } from './case-access-gate';
import { caseAccessException, isCaseAccessEnforced } from './case-access.interceptor';

const logger = new Logger('CaseAccessLimit');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** $1 = nUserid. The same admin test the download / export / upload access SQL uses (UserMaster.isAdmin). */
export const CASE_ACCESS_ADMIN_SQL =
  `SELECT EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true) AS "bAdmin"`;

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
): Promise<void> {
  if (!enforced()) return;
  if (typeof userId !== 'string' || !UUID_RE.test(userId)) return;

  let verdict: CaseAccessVerdict;
  try {
    const res: any = await db.rowQuery(CASE_ACCESS_ADMIN_SQL, [userId]);
    const bAdmin = res?.success && Array.isArray(res.data) && res.data.length === 1 ? res.data[0]?.bAdmin : undefined;
    if (typeof bAdmin !== 'boolean') {
      verdict = { kind: 'unavailable' };
    } else if (bAdmin) {
      return;
    } else {
      verdict = await gate.check({ userId, isAdmin: false }, sources);
    }
  } catch (error) {
    logger.warn(`case access check failed: ${(error as Error)?.message ?? 'error'}`);
    verdict = { kind: 'unavailable' };
  }
  if (verdict.kind === 'ended') {
    logger.warn(`case access ended: user=${userId} case=${verdict.nCaseid}`);
  }
  const refusal = caseAccessException(verdict);
  if (refusal) throw refusal;
}
