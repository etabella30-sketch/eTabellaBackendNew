import { ForbiddenException, Logger, NotFoundException, ServiceUnavailableException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { cardNotChecked } from '@app/global/utility/module-permission/card-key-check';
import type { ModuleScope } from '@app/global/utility/module-permission/module-permission';

/**
 * Exports and outputs card (front-end plan 2026-12-13-exports-and-outputs-card, finding X2): POST export/deleteexport.
 * public.et_export_delete_file deletes by id alone (cType 'S': the whole export by nExportid; otherwise one file by
 * nEDid), with no owner or case test, and the case-access interceptor checks only the body's nCaseid. So the route
 * reads the output first, the way the function picks it: its case and its creator (ExportMaster.nUserid).
 *
 * $1 caller, $2 cType, $3 nExportid, $4 nEDid: one row per output found, { nCaseid, nUserid, bAdmin }.
 */
export const EXPORT_OUTPUT_OWNER_SQL = `
SELECT x."nCaseid"::text AS "nCaseid", x."nUserid"::text AS "nUserid",
       EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin"
FROM (
    SELECT em."nCaseid", em."nUserid" FROM "ExportMaster" em
    WHERE $2::text = 'S' AND em."nExportid" = $3::uuid
    UNION ALL
    SELECT em."nCaseid", em."nUserid"
    FROM "ExportDetail" ed
    LEFT JOIN "ExportMaster" em ON em."nExportid" = ed."nExportid"
    WHERE $2::text IS DISTINCT FROM 'S' AND ed."nEDid" = $4::uuid
) x
`;

const logger = new Logger('ExportOutputAccess');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const idOrNull = (v: unknown): string | null => (typeof v === 'string' && UUID_RE.test(v) ? v : null);

export interface ExportOutputRef { nCaseid?: unknown; cType?: unknown; nExportid?: unknown; nEDid?: unknown }

/**
 * Who may delete an export output: the caller who made it (or a global admin), and only when it is stored in the case
 * the request names (404 otherwise: it is not an output of that case). Returns the scope the Delete outputs key is asked
 * in (the stored case), or null when the ids name no output (the function deletes nothing; it answers as today). 503
 * when the read fails.
 */
export async function assertCanDeleteExportOutput(db: Pick<DbService, 'rowQuery'>, nMasterid: unknown, ref: ExportOutputRef): Promise<ModuleScope | null> {
    const cType = typeof ref.cType === 'string' ? ref.cType : null;
    const nExportid = idOrNull(ref.nExportid);
    const nEDid = idOrNull(ref.nEDid);
    if (cType === 'S' ? !nExportid : !nEDid) return null;
    let res: any;
    try {
        res = await db.rowQuery(EXPORT_OUTPUT_OWNER_SQL, [nMasterid, cType, nExportid, nEDid]);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`export output look-up failed: ${res?.error?.message ?? res?.error}`);
        throw new ServiceUnavailableException(cardNotChecked().body);
    }
    const rows: any[] = Array.isArray(res.data) ? res.data : [];
    if (!rows.length) return null;
    const named = typeof ref.nCaseid === 'string' ? ref.nCaseid.toLowerCase() : null;
    if (rows.some((r) => typeof r?.nCaseid !== 'string' || r.nCaseid.toLowerCase() !== named)) {
        throw new NotFoundException({ msg: -1, value: 'This output is not in this case.' });
    }
    const bAdmin = rows[0]?.bAdmin === true;
    const caller = typeof nMasterid === 'string' ? nMasterid.toLowerCase() : null;
    if (!bAdmin && rows.some((r) => typeof r?.nUserid !== 'string' || r.nUserid.toLowerCase() !== caller)) {
        throw new ForbiddenException({ msg: -1, value: 'You can only delete outputs you made.' });
    }
    return { bAdmin, nCaseids: [named as string] };
}
