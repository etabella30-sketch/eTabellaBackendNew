import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { DbService } from '../../db/pg/db.service';

/**
 * Documents card S2 (plan 2026-12-11-documents-card in the front-end repo, owner D4 (a)): the function keys checked in
 * the services outside coreapi (upload, pagination, hyperlink), by coreapi's rule (case-card.middleware caseAllows):
 * a key is on for a person in a case when et_my_case_allows says so (a super admin, or an open case where the key is on
 * for them: own change, then team, then role). View case is asked first. A failed read refuses (503 "Try again").
 */
const logger = new Logger('CaseKeys');

export const VIEW_CASE_KEY = 'case.view_case';

/** PermissionCatalogue keys of the Documents card that live in the upload, pagination and hyperlink services. */
export const DOCS_SERVICE_KEYS = Object.freeze({
    PAGINATE: 'docs.paginate',
    STOP_PAGINATION: 'docs.stop_pagination',
    AUTO_HYPERLINK: 'docs.auto_hyperlink',
    REPLACE_DUPLICATES: 'docs.replace_duplicate_documents',
} as const);

/** $1 case, $2 person, $3 key: one row { ok }. */
export const CASE_KEY_SQL = 'SELECT public.et_my_case_allows($1::uuid, $2::uuid, $3) AS ok';

/** The refusal sentence of each key; the front end adds who can give access. */
export const CASE_KEY_DENIED: Readonly<Record<string, string>> = Object.freeze({
    [VIEW_CASE_KEY]: 'You do not have permission to view this case.',
    [DOCS_SERVICE_KEYS.PAGINATE]: 'You do not have permission to paginate documents in this case.',
    [DOCS_SERVICE_KEYS.STOP_PAGINATION]: 'You do not have permission to stop pagination in this case.',
    [DOCS_SERVICE_KEYS.AUTO_HYPERLINK]: 'You do not have permission to run auto hyperlink in this case.',
    [DOCS_SERVICE_KEYS.REPLACE_DUPLICATES]: 'You do not have permission to replace documents in this case.',
});

const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const NIL_UUID = '00000000-0000-0000-0000-000000000000';
const isId = (v: unknown): v is string => typeof v === 'string' && UUID_TEXT.test(v);

const keyRefused = (key: string) => {
    const sentence = CASE_KEY_DENIED[key] ?? 'You do not have permission to do this in this case.';
    return new ForbiddenException({ msg: -1, value: sentence, message: sentence, cCode: 'permission_denied', cKey: key });
};
const unavailable = () => new ServiceUnavailableException({ msg: -1, value: 'Try again' });

/**
 * Resolves when View case and every one of `keys` are on for the person in the case. 403 `{ msg: -1, value, message,
 * cCode: 'permission_denied', cKey }` for the first key that is off (or a missing id); 503 `{ msg: -1, value: 'Try
 * again' }` when the check cannot be read. Call it after the route's own case and membership checks.
 */
export async function assertCaseKeys(db: Pick<DbService, 'rowQuery'>, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<void> {
    for (const key of [VIEW_CASE_KEY, ...keys.filter((k) => k !== VIEW_CASE_KEY)]) {
        if (!isId(nCaseid) || !isId(nUserid)) throw keyRefused(key);
        let res: any;
        try {
            res = await db.rowQuery(CASE_KEY_SQL, [nCaseid, nUserid, key]);
        } catch (error) {
            logger.error(`key check failed (${key}): ${(error as Error)?.message ?? error}`);
            throw unavailable();
        }
        if (!res?.success) {
            logger.error(`key check failed (${key}): ${res?.error?.message ?? res?.error ?? 'no result'}`);
            throw unavailable();
        }
        if (res.data?.[0]?.ok !== true) throw keyRefused(key);
    }
}

/**
 * True when an upload names a document to replace (complete-upload's nBundledetailid). The front end sends '0' or null
 * for a new upload; any other value counts as a replace, so a value that is not a document is checked, never let
 * through as new.
 */
export function isReplaceTarget(nBundledetailid: unknown): boolean {
    if (nBundledetailid === undefined || nBundledetailid === null || nBundledetailid === '' || nBundledetailid === 0
        || nBundledetailid === '0' || nBundledetailid === 'null' || nBundledetailid === 'undefined') return false;
    return !(typeof nBundledetailid === 'string' && nBundledetailid.toLowerCase() === NIL_UUID);
}
