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

const REFUSED_TEXT: Readonly<Record<string, string>> = Object.freeze({ ED: ED_REFUSED_TEXT });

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
 * For a file several cases of the caller may grant (a document key, an export file): allowed when `code` is not
 * blocked in at least one of `nCaseids`, the cases through which the caller reads it. No case = access came from the
 * global admin rule, which no module limits. Any read error is a 503, even if a later case would allow.
 */
export async function assertModuleAllowedInSomeCase(reader: ModulePermissionReader, nMasterid: string, nCaseids: readonly string[], code: string): Promise<void> {
    if (!nCaseids.length) return;
    for (const nCaseid of nCaseids) {
        if (!isModuleBlocked(await readRow(reader, nMasterid, nCaseid), code)) return;
    }
    throw refused(code);
}
