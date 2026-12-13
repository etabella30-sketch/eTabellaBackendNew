import { ForbiddenException, InternalServerErrorException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertFilesInCase, caseIdsOf } from 'apps/download/src/auth/download-access';
import { assertCaseAccessLimit, CaseAccessGateService, isCaseAccessEnforced, lookupIsAdmin } from '@app/global/case-access';
import { ModuleScope } from '@app/global/utility/module-permission/module-permission';
import { cardNotChecked } from '@app/global/utility/module-permission/card-key-check';

const logger = new Logger('ExportAccess');

type RowDb = Pick<DbService, 'rowQuery'>;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * The only layout GET /download serves: a finished annotated-PDF export under ./assets,
 * `export/ed<nEDid>/<file>` (one exported document) or `export/ex<nExportid>/<file>` (the merged
 * file), where the id is a uuid or a legacy integer id (dev: ed<uuid> 1,562, ed<int> 344,
 * ex<int> 19 recorded paths, and no other shapes). Exactly three segments; the file name may not
 * hold a slash, backslash or control character, and may not be `.` or `..`. Only a cheap first
 * filter: the key must also be a path an export recorded (EXPORT_KEY_ACCESS_SQL).
 */
const EXPORT_KEY_RE = /^export\/e[dx](?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[1-9][0-9]{0,9})\/([^/\\\u0000-\u001f\u007f]{1,255})$/;

/** True when `key` has the shape of an export file (see EXPORT_KEY_RE). */
export function isExportKey(key: unknown): key is string {
    if (typeof key !== 'string') return false;
    const m = EXPORT_KEY_RE.exec(key);
    return !!m && m[1] !== '.' && m[1] !== '..';
}

/**
 * Read rule for an export file ($1 caller, $2 key): the key is a path an export recorded as its
 * output (ExportMaster.cExppath, or ExportDetail.cPath for a per-document export), and the caller
 * is a global admin, or made that export (ExportMaster.nUserid) and is a TeamRelation member of its case. A marked
 * PDF carries its creator's private marks and QFacts, so another member of the case does not get it (Exports and
 * outputs card, owner D9 (a), finding X4); the export history lists only the caller's own exports (et_export_grid).
 * For the Export / Download and key checks after the access limit: "bAdmin" (the caller is a global admin) and
 * "aCases" (the cases of the caller's own exports that recorded the key, where the caller is a member). Both tables
 * are small and the path columns have no index, so this is two sequential scans (dev: 772 + 4,958 rows).
 */
export const EXPORT_KEY_ACCESS_SQL = `
WITH x AS (
    SELECT em."nCaseid", em."nUserid" FROM "ExportMaster" em WHERE em."cExppath" = $2
    UNION ALL
    SELECT em."nCaseid", em."nUserid"
    FROM "ExportDetail" ed
    JOIN "ExportMaster" em ON em."nExportid" = ed."nExportid"
    WHERE ed."cPath" = $2
)
SELECT EXISTS (
    SELECT 1
    FROM x
    WHERE EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
       OR (x."nUserid" = $1::uuid
           AND EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = x."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A'))
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
ARRAY(
    SELECT DISTINCT x."nCaseid"::text
    FROM x
    WHERE x."nUserid" = $1::uuid
      AND EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = x."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
) AS "aCases"
`;

/**
 * Re-run rule for an existing annotated-PDF export ($1 caller, $2 nExportid): the caller created it
 * and may still read its case (global admin or TeamRelation member). et_export_get_data_1 picks the
 * export by id alone and renders it with the caller's own marks into the same file, so anyone else
 * would overwrite the owner's file.
 */
export const EXPORT_RERUN_ACCESS_SQL = `
SELECT EXISTS (
    SELECT 1
    FROM "ExportMaster" em
    WHERE em."nExportid" = $2::uuid
      AND em."nUserid" = $1::uuid
      AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = em."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
      )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT em."nCaseid"::text FROM "ExportMaster" em WHERE em."nExportid" = $2::uuid) AS "nCaseid"
`;

/**
 * Re-run rule for a case-data export ($1 caller, $2 OutputDataExport.nExportid): the caller created
 * it and may still read its case (global admin or TeamRelation member). et_output_data_export_get
 * checks the creator only, and data/regenerate reads the case's data afresh, so a creator taken off
 * the case would otherwise keep getting its new data.
 */
export const DATA_EXPORT_RERUN_ACCESS_SQL = `
SELECT EXISTS (
    SELECT 1
    FROM "OutputDataExport" o
    WHERE o."nExportid" = $2::uuid
      AND o."nCreateId" = $1::uuid
      AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
      )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT o."nCaseid"::text FROM "OutputDataExport" o WHERE o."nExportid" = $2::uuid) AS "nCaseid",
(SELECT o."cType" FROM "OutputDataExport" o WHERE o."nExportid" = $2::uuid) AS "cType"
`;

/**
 * Read rule for a case-data export's download URL ($1 caller, $2 OutputDataExport.nExportid): the caller created it
 * and is still a global admin or a TeamRelation member of the export's case. et_output_data_export_get only checks the
 * creator, so without the case part a creator taken off the case kept getting URLs; the creator part is here too (X8,
 * 2026-12-13) so the rule does not rest on the function's body alone, and anyone else gets a 403, not its 500.
 * "nCaseid": the export's case, for the ED check.
 */
export const DATA_EXPORT_READ_ACCESS_SQL = `
SELECT EXISTS (
    SELECT 1
    FROM "OutputDataExport" o
    WHERE o."nExportid" = $2::uuid
      AND o."nCreateId" = $1::uuid
      AND (
        EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A')
        OR EXISTS (SELECT 1 FROM "TeamRelation" tr JOIN "UserMaster" um ON um."nUserid" = tr."nUserid" AND um."cStatus" = 'A' WHERE tr."nCaseid" = o."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A')
      )
) AS "bAllowed",
EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
(SELECT o."nCaseid"::text FROM "OutputDataExport" o WHERE o."nExportid" = $2::uuid) AS "nCaseid"
`;

const fileRefused = () => new ForbiddenException({ msg: -1, value: 'You are not permitted to download this file' });
const filesRefused = () => new ForbiddenException({ msg: -1, value: 'You are not permitted to export these documents' });
const exportRefused = () => new ForbiddenException({ msg: -1, value: 'You are not permitted to run this export' });
const lookupFailed = () => new InternalServerErrorException({ msg: -1, value: 'Could not check access to this export' });

async function allowed(db: RowDb, sql: string, params: unknown[], what: string): Promise<boolean> {
    return (await lookup(db, sql, params, what))?.bAllowed === true;
}

/** First row of an access lookup; throws the 500 when the lookup failed. */
async function lookup(db: RowDb, sql: string, params: unknown[], what: string): Promise<any> {
    let res: any;
    try {
        res = await db.rowQuery(sql, params);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`${what} access lookup failed: ${res?.error?.message ?? res?.error}`);
        throw lookupFailed();
    }
    return res.data?.[0];
}

/**
 * The scope a gate hands on for the Export / Download check the route runs after the access limit: the gate SQL's
 * explicit admin flag and the row's case ("nCaseid"; none for an unknown id). An empty case list is never read as
 * admin (assertModuleAllowedInScope answers 503 for it).
 */
function scopeOfRow(row: any): ModuleScope {
    return { bAdmin: row?.bAdmin === true, nCaseids: typeof row?.nCaseid === 'string' ? [row.nCaseid] : [] };
}

/**
 * Read gate for GET /download?cPath: 403 unless the key is an export file (isExportKey) that an
 * export of a case the caller ($nMasterid, the token user) may read recorded; 500 when the lookup
 * failed. Nothing is opened before it passes. Returns the scope for the Export / Download check (the
 * admin flag and the caller's member cases the file was exported from), run after the access limit.
 */
export async function assertCanReadExport(db: RowDb, nMasterid: unknown, cPath: unknown): Promise<ModuleScope> {
    if (!isExportKey(cPath) || typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) throw fileRefused();
    const row = await lookup(db, EXPORT_KEY_ACCESS_SQL, [nMasterid, cPath], 'export file');
    if (row?.bAllowed !== true) throw fileRefused();
    const nCaseids = Array.isArray(row.aCases) ? row.aCases.filter((c: unknown): c is string => typeof c === 'string') : [];
    return { bAdmin: row.bAdmin === true, nCaseids };
}

/**
 * Gate for export-file/exportwithannot's jFiles, after assertCaseAccess: 403 unless every entry is a
 * canonical uuid string (any case) of a document in nCaseid; 500 when the lookup failed.
 * et_export_insert_data_1 reads each entry with ::uuid, which also takes braces, missing hyphens
 * and other spellings; the download app's assertFilesInCase skips any entry that is not a canonical
 * id (its SPs match with @>, so such an entry names nothing there), which here would let a document
 * of another case into the export unchecked. So any other spelling is refused before that check.
 */
export async function assertExportFilesInCase(db: RowDb, nCaseid: unknown, jFiles: unknown): Promise<void> {
    const ids = jFiles === undefined || jFiles === null ? [] : jFiles;
    if (!Array.isArray(ids) || !ids.every((id) => typeof id === 'string' && UUID_RE.test(id))) throw filesRefused();
    await assertFilesInCase(db, nCaseid, JSON.stringify(ids));
}

/**
 * Gate for export-file/retryexport and export-file/startexportfile: 403 unless
 * EXPORT_RERUN_ACCESS_SQL allows (nMasterid, nExportid); 500 when the lookup failed. Returns the scope for
 * the Export / Download check run after the access limit.
 */
export async function assertCanRerunExport(db: RowDb, nMasterid: unknown, nExportid: unknown): Promise<ModuleScope> {
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid) || typeof nExportid !== 'string' || !UUID_RE.test(nExportid)) {
        throw exportRefused();
    }
    const row = await lookup(db, EXPORT_RERUN_ACCESS_SQL, [nMasterid, nExportid], 'export');
    if (row?.bAllowed !== true) throw exportRefused();
    return scopeOfRow(row);
}

/**
 * Gate for data/regenerate: 403 unless DATA_EXPORT_RERUN_ACCESS_SQL allows (nMasterid, nExportid);
 * 500 when the lookup failed. Returns the scope for the Export / Download check run after the access limit, and the
 * stored export's type (its key is asked too: a re-run reads the case's data afresh).
 */
export async function assertCanRerunDataExport(db: RowDb, nMasterid: unknown, nExportid: unknown): Promise<ModuleScope & { cType: string | null }> {
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid) || typeof nExportid !== 'string' || !UUID_RE.test(nExportid)) {
        throw exportRefused();
    }
    const row = await lookup(db, DATA_EXPORT_RERUN_ACCESS_SQL, [nMasterid, nExportid], 'data export');
    if (row?.bAllowed !== true) throw exportRefused();
    return { ...scopeOfRow(row), cType: typeof row?.cType === 'string' ? row.cType : null };
}

/**
 * Gate for data/url (it had none: et_output_data_export_get checks the creator only): 403 unless
 * DATA_EXPORT_READ_ACCESS_SQL allows (nMasterid, nExportid), i.e. the caller made the export and is still a member of
 * its case or a global admin; 500 when the lookup failed. Returns the scope for the Export / Download check run after the
 * access limit.
 */
export async function assertCanReadDataExport(db: RowDb, nMasterid: unknown, nExportid: unknown): Promise<ModuleScope> {
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid) || typeof nExportid !== 'string' || !UUID_RE.test(nExportid)) {
        throw fileRefused();
    }
    const row = await lookup(db, DATA_EXPORT_READ_ACCESS_SQL, [nMasterid, nExportid], 'data export');
    if (row?.bAllowed !== true) throw fileRefused();
    return scopeOfRow(row);
}

/** The case(s) an export file key was recorded for ($1 key): ExportMaster.cExppath, or ExportDetail.cPath for a per-document export. */
export const EXPORT_KEY_CASES_SQL = `
SELECT em."nCaseid"::text AS "nCaseid" FROM "ExportMaster" em WHERE em."cExppath" = $1
UNION
SELECT em."nCaseid"::text AS "nCaseid"
FROM "ExportDetail" ed
JOIN "ExportMaster" em ON em."nExportid" = ed."nExportid"
WHERE ed."cPath" = $1
`;

/** The case of a case-data export ($1 OutputDataExport.nExportid; its ids are not ExportMaster ids). */
export const DATA_EXPORT_CASE_SQL = `SELECT o."nCaseid"::text AS "nCaseid" FROM "OutputDataExport" o WHERE o."nExportid" = $1::uuid`;

/**
 * The scope data/delete asks its key in (Exports and outputs card): the stored export's case, never the body's.
 * null when the id names no export (nothing to delete; the service answers as today); 503 when the read fails.
 */
export async function dataExportKeyScope(db: RowDb, nExportid: unknown, isAdmin?: boolean): Promise<ModuleScope | null> {
    if (typeof nExportid !== 'string' || !UUID_RE.test(nExportid)) return null;
    let res: any;
    try {
        res = await db.rowQuery(DATA_EXPORT_CASE_SQL, [nExportid]);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`data export case lookup failed: ${res?.error?.message ?? res?.error}`);
        const refusal = cardNotChecked();
        throw new ServiceUnavailableException(refusal.body);
    }
    const nCaseids = (res.data ?? []).map((r: any) => r?.nCaseid).filter((c: unknown): c is string => typeof c === 'string');
    return nCaseids.length ? { bAdmin: isAdmin === true, nCaseids } : null;
}

type Gate = Pick<CaseAccessGateService, 'check'>;

/**
 * Per-case access limit for GET /download of an export file, after assertCanReadExport: the case(s) the export
 * recorded for this key must not be one the caller's access to has ended (403, same body as the interceptor; 503 when
 * the check fails). Inert unless CASE_ACCESS_ENFORCE.
 */
export async function assertExportKeyWithinLimit(gate: Gate, db: RowDb, nMasterid: unknown, cPath: unknown, isAdmin?: boolean): Promise<void> {
    if (!isCaseAccessEnforced()) return;
    if (!isExportKey(cPath) || typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid)) return;
    if (isAdmin === true || (isAdmin === undefined && await lookupIsAdmin(db, nMasterid))) return;
    const ids = await caseIdsOf(db, EXPORT_KEY_CASES_SQL, [cPath]);
    if (ids.length) await assertCaseAccessLimit(gate, db, nMasterid, ids.map((nCaseid) => ({ nCaseid })), undefined, false);
}

/**
 * Per-case access limit for re-running an annotated-PDF export (export-file/retryexport, startexportfile), after
 * assertCanRerunExport: the gate finds the export's case through ExportMaster.
 */
export async function assertExportRerunWithinLimit(gate: Gate, db: RowDb, nMasterid: unknown, nExportid: unknown, isAdmin?: boolean): Promise<void> {
    await assertCaseAccessLimit(gate, db, nMasterid, [{ nExportid }], undefined, isAdmin);
}

/** Per-case access limit for the data-export routes that name only an OutputDataExport id (regenerate, url, delete). */
export async function assertDataExportWithinLimit(gate: Gate, db: RowDb, nMasterid: unknown, nExportid: unknown, isAdmin?: boolean): Promise<void> {
    if (!isCaseAccessEnforced()) return;
    if (typeof nMasterid !== 'string' || !UUID_RE.test(nMasterid) || typeof nExportid !== 'string' || !UUID_RE.test(nExportid)) return;
    if (isAdmin === true || (isAdmin === undefined && await lookupIsAdmin(db, nMasterid))) return;
    const ids = await caseIdsOf(db, DATA_EXPORT_CASE_SQL, [nExportid]);
    if (ids.length) await assertCaseAccessLimit(gate, db, nMasterid, ids.map((nCaseid) => ({ nCaseid })), undefined, false);
}
