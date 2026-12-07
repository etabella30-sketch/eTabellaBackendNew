import { BadRequestException, ForbiddenException, HttpException, InternalServerErrorException, Logger } from '@nestjs/common';

/*
 * Access rule of GET email/getemailparse and email/getattechment (security pass 2, S2). The order of the checks is
 * in EmailController.allow(): case key, membership (or global admin), the e-mail's own document (getemailparse),
 * access limit, Export / Download. Refusal bodies are caseactivity/download's, word for word.
 */

const logger = new Logger('EmailAccess');

/**
 * Which route needs Export / Download (ED). getattechment downloads a file; getemailparse publishes copies of the
 * attachments, so it needs ED too for now (owner, 2026-12-05). Owner's aim: reading an e-mail body without ED,
 * once the attachment copies are private; then set getemailparse to false (one line).
 */
export const EXPORT_REQUIRED = Object.freeze({ getemailparse: true, getattechment: true });

export const invalidFile = () => ({ msg: -1, value: 'Invalid file.' });
export const caseRefused = () => ({ msg: -1, value: 'Case access required' });
export const checkFailed = () => ({ msg: -1, value: 'Could not check access to this file.' });

/** The refusal for a failed case-key check (status from caseObjectKeyAccess). */
export function keyRefusal(status: 400 | 403 | 500): HttpException {
    if (status === 400) return new BadRequestException(invalidFile());
    if (status === 500) return new InternalServerErrorException(checkFailed());
    return new ForbiddenException(caseRefused());
}

/**
 * $1 nBundledetailid, $2 case (uuid), $3 cPath: the document exists, belongs to the case (its section, or its
 * bundle's section, is in the case: the join UPLOAD_DOCUMENT_ACCESS_SQL uses) and is stored at exactly cPath.
 * Read only.
 */
export const EMAIL_DOCUMENT_IN_CASE_SQL = `
SELECT EXISTS (
    SELECT 1
    FROM "BundleDetail" bd
    LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
    JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
    WHERE bd."nBundledetailid" = $1::uuid AND s."nCaseid" = $2::uuid AND bd."cPath" = $3
) AS "bInCase"
`;

/** 403 unless nBundledetailid is the case's document stored at cPath; 500 when it cannot be checked. */
export async function assertEmailDocumentInCase(
    db: { rowQuery(text: string, params?: any[]): Promise<any> },
    nBundledetailid: string,
    nCaseid: string,
    cPath: string,
): Promise<void> {
    let res: any;
    try {
        res = await db.rowQuery(EMAIL_DOCUMENT_IN_CASE_SQL, [nBundledetailid, nCaseid, cPath]);
    } catch (error) {
        res = { success: false, error };
    }
    if (!res?.success) {
        logger.error(`e-mail document look-up failed: case=${nCaseid}`);
        throw new InternalServerErrorException(checkFailed());
    }
    if (res.data?.[0]?.bInCase !== true) throw new ForbiddenException(caseRefused());
}
