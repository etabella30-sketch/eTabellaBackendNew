import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { isModuleBlocked, ModulePermissionReader, ModulePermissionRow } from '@app/permissions';
import { DbService } from '../../db/pg/db.service';

/**
 * Server side of the per-case module permissions (roles per case, Phase 2; design
 * docs/superpowers/specs/2026-12-05-roles-phase2-server-export-design.md in the front-end repo). The rule itself is
 * @app/permissions isModuleBlocked; this file binds its reader port to et_pm_get_user_permission and turns a blocked
 * module into the 403 the routes answer.
 *
 * No cache: one round trip per call, so a role change or a switch change applies at once (exports are rare).
 */

const logger = new Logger('ModulePermission');

/** Owner wording (decision P4, 2026-12-05) for a refused Export / Download. */
export const ED_REFUSED_TEXT = 'You do not have permission to export or download from this case.';

/** Owner wording (2026-12-05) for a refused upload: the same sentence for Upload (UL) and Upload to master bundle (UM). */
export const UPLOAD_REFUSED_TEXT = 'You do not have permission to upload to this case.';

const REFUSED_TEXT: Readonly<Record<string, string>> = Object.freeze({ ED: ED_REFUSED_TEXT, UL: UPLOAD_REFUSED_TEXT, UM: UPLOAD_REFUSED_TEXT });

const refused = (code: string) =>
    new ForbiddenException({ msg: -1, value: REFUSED_TEXT[code] ?? 'You do not have permission to do this in this case.' });
const unavailable = () => new ServiceUnavailableException({ msg: -1, value: 'Try again' });

/**
 * The reader port bound to et_pm_get_user_permission, called exactly as coreapi permission.service
 * getUserpermissionList does (executeRef('pm_get_user_permission', { nCaseid, nMasterid }), row = data[0][0]).
 * Throws when the call fails; null when the procedure returned no row.
 */
export function dbModulePermissionReader(db: Pick<DbService, 'executeRef'>): ModulePermissionReader {
    return {
        async read(nMasterid: string, nCaseid: string): Promise<ModulePermissionRow | null> {
            const res = await db.executeRef('pm_get_user_permission', { nCaseid, nMasterid });
            if (!res?.success) {
                throw new Error(`pm_get_user_permission failed: ${res?.error?.message ?? res?.error ?? 'no result'}`);
            }
            const row = res.data?.[0]?.[0];
            if (!row) return null;
            return { jPermission: row.jPermission ?? null, jEnforced: row.jEnforced ?? [] };
        },
    };
}

async function readRow(reader: ModulePermissionReader, nMasterid: string, nCaseid: string): Promise<ModulePermissionRow | null> {
    try {
        return await reader.read(nMasterid, nCaseid);
    } catch (error) {
        logger.error(`module permission read failed: ${(error as any)?.message ?? error}`);
        throw unavailable();
    }
}

/**
 * 403 `{ msg: -1, value: <owner sentence> }` when `code` is blocked for the user in the case (denied and switched
 * on); 503 `{ msg: -1, value: 'Try again' }` when the permission cannot be read (fail closed). Call it after the
 * route's case-membership check, with the token's nMasterid.
 */
export async function assertModuleAllowed(reader: ModulePermissionReader, nMasterid: string, nCaseid: string, code: string): Promise<void> {
    if (isModuleBlocked(await readRow(reader, nMasterid, nCaseid), code)) throw refused(code);
}

/**
 * Upload: UL then UM for the user in the case, from one read (the upload window needs both, owner decision
 * 2026-12-04). 403 with the upload sentence when either is denied and switched on; 503 "Try again" when the read
 * fails. Call it after the route's membership check and the access limit, before anything is claimed or written.
 */
export async function assertUploadAllowed(reader: ModulePermissionReader, nMasterid: string, nCaseid: string): Promise<void> {
    const row = await readRow(reader, nMasterid, nCaseid);
    for (const code of ['UL', 'UM']) {
        if (isModuleBlocked(row, code)) throw refused(code);
    }
}

/**
 * The case(s) a gate resolved for a route, handed to the module check that runs AFTER the per-case access limit
 * (order on every export route: membership, access limit, module permission).
 *  - bAdmin: the gate's own SQL said the caller is a global admin (UserMaster.isAdmin): no module limits them.
 *  - nCaseids: the cases through which the caller reaches the route (a file may be granted by several).
 *  - fallback: more granting cases, looked up only when every case above blocks the module (the document key's
 *    second chance); null when there are none.
 */
export interface ModuleScope {
    bAdmin: boolean;
    nCaseids: readonly string[];
    fallback?: () => Promise<ModuleScope | null>;
}

/**
 * Allowed when the scope is an admin's, or when `code` is not blocked in at least one of its cases (then in its
 * fallback cases). 403 (the module sentence) when every case blocks it; 503 when a read fails, and also when a
 * non-admin scope names no case at all: an empty list is never taken to mean "admin" (fail closed).
 */
export async function assertModuleAllowedInScope(reader: ModulePermissionReader, nMasterid: string, scope: ModuleScope, code: string): Promise<void> {
    if (scope.bAdmin === true) return;
    if (!scope.nCaseids.length) {
        logger.error('module permission check: the access gate named no case for a caller who is not an admin');
        throw unavailable();
    }
    for (const nCaseid of scope.nCaseids) {
        if (!isModuleBlocked(await readRow(reader, nMasterid, nCaseid), code)) return;
    }
    const more = scope.fallback ? await scope.fallback() : null;
    if (more) return assertModuleAllowedInScope(reader, nMasterid, more, code);
    throw refused(code);
}

/** Export / Download (ED) for a gate's scope, read through et_pm_get_user_permission. Call it after the access limit. */
export async function assertExportAllowed(db: Pick<DbService, 'executeRef'>, nMasterid: string, scope: ModuleScope): Promise<void> {
    await assertModuleAllowedInScope(dbModulePermissionReader(db), nMasterid, scope, 'ED');
}