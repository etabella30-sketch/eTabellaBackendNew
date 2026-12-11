import { DbService } from '@app/global/db/pg/db.service';
import { Injectable } from '@nestjs/common';
import { isCaseAccessEnforced } from '@app/global/case-access/case-access.interceptor';
import { OCRFilelistQueue } from '../../interfaces/ocrqueue.interface';

/**
 * Task 31 fix round 1 (review C1): the cases where $1 holds an ACTIVE team row and have a pending OCR row, and the
 * uploaders of pending OCR rows in those cases. et_ocr_list itself lists them platform-wide.
 */
export const OCR_MEMBER_SCOPE_SQL =
  `SELECT COALESCE(array_agg(DISTINCT ol."nCaseid"), '{}') AS "aCases", COALESCE(array_agg(DISTINCT ol."nUserid"), '{}') AS "aUsers" ` +
  `FROM "OCRLog" ol JOIN "TeamRelation" tr ON tr."nCaseid" = ol."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A' ` +
  `WHERE ol."cStatus" NOT IN ('C', 'F')`;

/**
 * Task 31 fix round 2 (fix1-M3): OCR_MEMBER_SCOPE_SQL with the access limit, asked while CASE_ACCESS_ENFORCE is on: a
 * case whose access has ended for $1 is not listed (nor its uploaders).
 */
export const OCR_MEMBER_SCOPE_LIMIT_SQL =
  OCR_MEMBER_SCOPE_SQL + ` AND NOT public.et_case_access_ended($1::uuid, ol."nCaseid")`;

@Injectable()
export class OcrqueueService {

    constructor(private db: DbService) {

    }

    async getOcrdata(query: OCRFilelistQueue, isAdmin = false): Promise<any> {
        query["ref"] = 2
        let res = await this.db.executeRef('ocr_list', query);
        if (!res.success) return [];
        if (isAdmin) return res.data;
        // not a platform admin: only the caller's active cases and their uploaders; fail closed
        const [cases, users] = [(res.data || [])[0] || [], (res.data || [])[1] || []];
        const me = query?.nMasterid;
        const text = isCaseAccessEnforced() ? OCR_MEMBER_SCOPE_LIMIT_SQL : OCR_MEMBER_SCOPE_SQL;
        const scope = me ? await this.db.rowQuery(text, [me]) : null;
        const row = scope?.success ? scope.data?.[0] : null;
        if (!row) return [[], []];
        const aCases = new Set<string>((row.aCases || []).map((x: string) => String(x).toLowerCase()));
        const aUsers = new Set<string>((row.aUsers || []).map((x: string) => String(x).toLowerCase()));
        return [
            cases.filter((c: any) => aCases.has(String(c?.nCaseid).toLowerCase())),
            users.filter((u: any) => aUsers.has(String(u?.nUserid).toLowerCase())),
        ];
    }


    async getOcrFiledata(query: OCRFilelistQueue): Promise<any> {
        let res = await this.db.executeRef('ocr_filelist', query);
        if (res.success) {
            return res.data[0];
        } else {
            return []
        }
    }

}
