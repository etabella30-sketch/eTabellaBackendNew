import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCaseAccessLimit, CaseAccessGateService, caseAccessException, isCaseAccessEnforced, lookupIsAdmin } from '@app/global/case-access';
import { ModuleScope } from '@app/global/utility/module-permission/module-permission';

const logger = new Logger('JobAccess');

type RowDb = Pick<DbService, 'rowQuery'>;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Case rule for a download job ($1 caller, $2 nDPid): a global admin, or a TeamRelation member of the
 * job's case. Packages are shared between the members of a case (insert_download_process hands an
 * existing package to the next member who asks for it), so this is the case rule and not "the user
 * who made it". Same membership rule as the download app's CASE_ACCESS_SQL. For the Export / Download check:
 * "bAdmin" (the caller is a global admin) and "nCaseid" (the job's case, null for an unknown job).
 */
export const JOB_ACCESS_SQL = `
SELECT (
    EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
    OR EXISTS (
        SELECT 1
        FROM download."ProcessMaster" p
        JOIN "TeamRelation" tr ON tr."nCaseid" = p."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'
        JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A'
        WHERE p."nDPid" = $2::uuid
    )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT p."nCaseid"::text FROM download."ProcessMaster" p WHERE p."nDPid" = $2::uuid) AS "nCaseid"
`;

/**
 * Gate for get/url: 403 unless JOB_ACCESS_SQL allows (nMasterid, nDPid); 500 when the lookup failed.
 * et_get_download_presigned_url answers for any nDPid, so without this any signed-in user could mint
 * a URL for another case's package.
 * Then the access limit (`limit`). Returns the scope for the Export / Download check the export routes
 * (get/url, startjob, retryjob; not deletejob / delete) run after this call, so after the limit.
 */
export async function assertJobAccess(db: RowDb, nMasterid: unknown, nDPid: unknown, limit?: JobLimit): Promise<ModuleScope> {
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid) || typeof nDPid !== 'string' || !UUID_RE.test(nDPid)) {
        throw new ForbiddenException({ msg: -1, value: 'You are not permitted to download this package' });
    }
    let res: any;
    try {
        res = await db.rowQuery(JOB_ACCESS_SQL, [nMasterid, nDPid]);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`job access lookup failed: ${res?.error?.message ?? res?.error}`);
        throw new InternalServerErrorException({ msg: -1, value: 'Could not check access to this download' });
    }
    if (res.data?.[0]?.bAllowed !== true) {
        throw new ForbiddenException({ msg: -1, value: 'You are not permitted to download this package' });
    }
    if (limit) await assertJobWithinLimit(limit.gate, db, nMasterid, nDPid, limit.isAdmin);
    const { bAdmin, nCaseid } = res.data[0];
    return { bAdmin: bAdmin === true, nCaseids: typeof nCaseid === 'string' ? [nCaseid] : [] };
}

/** The case a download job belongs to ($1 nDPid), for the access limit. */
export const JOB_CASE_SQL = `SELECT p."nCaseid"::text AS "nCaseid" FROM download."ProcessMaster" p WHERE p."nDPid" = $1::uuid`;

/** What assertJobAccess needs to apply the per-case access limit after its own check. */
export interface JobLimit { gate: Pick<CaseAccessGateService, 'check'>; isAdmin?: boolean }

/**
 * Per-case access limit for the job routes (get/url, startjob, retryjob, deletejob, delete): a caller whose access to
 * the job's case has ended is refused (403, same body as the interceptor; 503 when the check fails). Inert unless
 * CASE_ACCESS_ENFORCE; an admin is not looked up further.
 */
export async function assertJobWithinLimit(gate: JobLimit['gate'], db: RowDb, nMasterid: unknown, nDPid: unknown, isAdmin?: boolean): Promise<void> {
    if (!isCaseAccessEnforced()) return;
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid) || typeof nDPid !== 'string' || !UUID_RE.test(nDPid)) return;
    if (isAdmin === true || (isAdmin === undefined && await lookupIsAdmin(db, nMasterid))) return;
    const res: any = await db.rowQuery(JOB_CASE_SQL, [nDPid]).catch(() => null);
    if (!res?.success || !Array.isArray(res.data)) {
        logger.error(`job case look-up for the access limit failed: ${res?.error?.message ?? res?.error ?? 'the query returned no result'}`);
        throw caseAccessException({ kind: 'unavailable' });
    }
    const ids = res.data.map((row: any) => row?.nCaseid).filter((id: unknown): id is string => typeof id === 'string');
    if (ids.length) await assertCaseAccessLimit(gate, db, nMasterid, ids.map((nCaseid: string) => ({ nCaseid })), undefined, false);
}
