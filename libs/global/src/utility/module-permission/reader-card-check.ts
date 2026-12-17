import { Logger } from '@nestjs/common';
import { isUuidText } from '@app/api-kernel';
import { ReaderLookups, ReaderPlan, ReaderRefKind, ReaderRoute, StoredFact } from './reader-card-plans';
import {
    ReaderKeyDb, ReaderRefusal, readerKeyRefused, readerMemberKeyRefusal, readerNotChecked,
} from './reader-keys';

/**
 * Reader and analysis card (front-end plan 2026-12-11-reader-and-analysis-card, owner D1 (a)): runs a route's plan
 * (reader-card-plans.ts), finds the case of every object it names and checks the card keys in each of those cases for
 * the signed-in user (readerMemberKeyRefusal: a super admin passes, a session assignee with no active team row keeps
 * today's rule, a failed read is 503). The app middlewares call readerCardVerdict after their sign-in middleware.
 */

export const READER_BAD_REQUEST = 'The request could not be read.';

/** Where each kind of object keeps its case ($1 = the ids; `i.id` the one asked). */
export const READER_REF_CASE_SQL: Readonly<Record<ReaderRefKind, string>> = Object.freeze({
    claim: `SELECT ic."nCaseid" FROM "IssueCategory" ic WHERE ic."nICid" = i.id`,
    issue: `SELECT COALESCE(im."nCaseid", ic."nCaseid") AS "nCaseid" FROM "RIssueMaster" im
     LEFT JOIN "IssueCategory" ic ON ic."nICid" = im."nICid" WHERE im."nIid" = i.id`,
    session: `SELECT s."nCaseid" FROM "RSessionMaster" s WHERE s."nSesid" = i.id`,
    quickMark: `SELECT h."nCaseid" FROM "RHighlights" h WHERE h."nHid" = i.id`,
    issueDetail: `SELECT d."nCaseid" FROM "RIssueDetail" d WHERE d."nIDid" = i.id`,
    document: `SELECT s."nCaseid" FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"
     JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid") WHERE b."nBundledetailid" = i.id`,
    docLink: `SELECT d."nCaseid" FROM "DocMaster" d WHERE d."nDocid" = i.id`,
    fact: `SELECT f."nCaseid" FROM "FactMaster" f WHERE f."nFSid" = i.id`,
    /** A comment (realtime."Comments".nCid): the case of its fact, else of its DocLink. */
    comment: `SELECT COALESCE(f."nCaseid", d."nCaseid") AS "nCaseid" FROM realtime."Comments" c
     LEFT JOIN "FactMaster" f ON f."nFSid" = c."nFSid" LEFT JOIN "DocMaster" d ON d."nDocid" = c."nDocid" WHERE c."nCid" = i.id`,
});

const refCasesSql = (caseOf: string) => `SELECT DISTINCT t."nCaseid"::text AS "nCaseid"
 FROM unnest($1::uuid[]) AS i(id) JOIN LATERAL (${caseOf} LIMIT 1) t ON true WHERE t."nCaseid" IS NOT NULL`;

/**
 * A fact for the plans ($1 nFSid, $2 the caller). The review status is read through to_jsonb so the query also runs on a
 * schema without FactDetail."nReviewid" (before 2026-11-03_fact_save_single_call): none read = none set.
 */
export const READER_FACT_SQL = `SELECT f."nCaseid"::text AS "nCaseid", f."cFType" AS "cFType", (f."nUserid" = $2::uuid) AS "bOwner",
  ARRAY(SELECT DISTINCT l."nBundledetailid"::text FROM "FMLinks" l WHERE l."nFSid" = f."nFSid" AND l."nBundledetailid" IS NOT NULL) AS "jDocs",
  ARRAY(SELECT DISTINCT t."nTaskid"::text FROM "FMTasks" t WHERE t."nFSid" = f."nFSid" AND t."nTaskid" IS NOT NULL) AS "jTasks",
  ARRAY(SELECT DISTINCT c."nContactid"::text FROM "FMContact" c WHERE c."nFSid" = f."nFSid" AND c."nContactid" IS NOT NULL) AS "jContacts",
  ARRAY(SELECT d."nStatus"::int FROM "FactDetail" d WHERE d."nFSid" = f."nFSid") AS "jStatuses",
  ARRAY(SELECT (to_jsonb(d) ->> 'nReviewid')::int FROM "FactDetail" d WHERE d."nFSid" = f."nFSid") AS "jReviews"
 FROM "FactMaster" f WHERE f."nFSid" = $1::uuid`;

/** Is there a Private Analysis Group table (2026-10-09_private_fact_groups)? */
export const READER_GROUPS_TABLE_SQL = `SELECT to_regclass('public."FactPrivateGroup"') IS NOT NULL AS ok`;
export const READER_FACT_GROUPS_SQL = `SELECT g."nGroupid"::text AS "nGroupid" FROM "FactPrivateGroup" g WHERE g."nFSid" = $1::uuid`;

/** The review status "Open" (category 27, an active row: the front end's default). */
export const READER_OPEN_REVIEW_SQL = `SELECT c."nCodeid"::int AS "nCodeid" FROM "Codemaster" c
 WHERE c."nCategoryid" = 27 AND c."cCodename" = 'Open' AND c."nSerialno" IS NOT NULL ORDER BY c."nSerialno", c."nCodeid" LIMIT 1`;

/** Per database: is the group table there (read once; the schema does not lose it while a server runs). */
const groupsTableOf = new WeakMap<object, boolean>();

const logger = new Logger('ReaderCardCheck');

async function rows(db: ReaderKeyDb, text: string, params: unknown[]): Promise<any[] | 'down'> {
    try {
        const res: any = await db.rowQuery(text, params as any[]);
        if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
        return Array.isArray(res.data) ? res.data : [];
    } catch (error) {
        logger.error(`reader card read failed: ${(error as Error)?.message ?? error}`);
        return 'down';
    }
}

const textList = (value: unknown): string[] => (Array.isArray(value) ? value.filter((v) => typeof v === 'string').map((v) => v.toLowerCase()) : []);
const numberList = (value: unknown): (number | null)[] =>
    (Array.isArray(value) ? value.map((v) => (v === null || v === undefined || !Number.isFinite(Number(v)) ? null : Number(v))) : []);

/** The stored rows the plans read, through DbService. */
export function readerLookups(db: ReaderKeyDb): ReaderLookups {
    return {
        async fact(nFSid: string, user: string): Promise<StoredFact | null | 'down'> {
            const found = await rows(db, READER_FACT_SQL, [nFSid, user]);
            if (found === 'down') return 'down';
            const row = found[0];
            if (!row) return null;
            let hasGroups = groupsTableOf.get(db);
            if (hasGroups === undefined) {
                const probe = await rows(db, READER_GROUPS_TABLE_SQL, []);
                if (probe === 'down') return 'down';
                hasGroups = probe[0]?.ok === true;
                groupsTableOf.set(db, hasGroups);
            }
            let groups: string[] = [];
            if (hasGroups) {
                const read = await rows(db, READER_FACT_GROUPS_SQL, [nFSid]);
                if (read === 'down') return 'down';
                groups = textList(read.map((g) => g?.nGroupid));
            }
            return {
                nCaseid: typeof row.nCaseid === 'string' ? row.nCaseid.toLowerCase() : null,
                cFType: String(row.cFType ?? ''),
                owner: row.bOwner === true,
                docs: textList(row.jDocs),
                tasks: textList(row.jTasks),
                contacts: textList(row.jContacts),
                statuses: numberList(row.jStatuses),
                reviews: numberList(row.jReviews),
                groups,
            };
        },
        async openReviewId(): Promise<number | null | 'down'> {
            const found = await rows(db, READER_OPEN_REVIEW_SQL, []);
            if (found === 'down') return 'down';
            const id = Number(found[0]?.nCodeid);
            return Number.isInteger(id) && id > 0 ? id : null;
        },
    };
}

/** Every case the plan reaches: its named cases plus the case of each object it names (unknown objects add none). */
export async function readerPlanCases(db: ReaderKeyDb, plan: ReaderPlan): Promise<string[] | 'down'> {
    const cases = new Set(plan.caseIds.map((id) => id.toLowerCase()));
    for (const ref of plan.refs) {
        if (!ref.ids.length) continue;
        const found = await rows(db, refCasesSql(READER_REF_CASE_SQL[ref.kind]), [ref.ids]);
        if (found === 'down') return 'down';
        for (const r of found) if (typeof r?.nCaseid === 'string') cases.add(r.nCaseid.toLowerCase());
    }
    return [...cases];
}

/** null = let the request through; else the refusal to send. */
export type ReaderVerdict = { status: number; body: unknown } | null;
const refuse = (r: ReaderRefusal): ReaderVerdict => ({ status: r.status, body: r.body });

/**
 * null to let the request through, else the refusal to send. `user` is the signed-in user (the token user); a super
 * admin and a venue box request are let through by the caller before this.
 */
export async function readerCardVerdict(db: ReaderKeyDb, route: ReaderRoute, src: Record<string, unknown>, user: unknown): Promise<ReaderVerdict> {
    if (!isUuidText(user)) return refuse(readerKeyRefused(route.base));
    try {
        const plan = await route.plan(src ?? {}, readerLookups(db), (user as string).toLowerCase());
        if (plan === 'none') return null;
        if (plan === 'down') return refuse(readerNotChecked());
        if (plan === 'invalid') return { status: 400, body: { msg: -1, value: 'Bad request', message: READER_BAD_REQUEST } };
        const cases = await readerPlanCases(db, plan);
        if (cases === 'down') return refuse(readerNotChecked());
        for (const nCaseid of cases) {
            const refusal = await readerMemberKeyRefusal(db, nCaseid, user, plan.keys);
            if (refusal) return refuse(refusal);
        }
        return null;
    } catch (error) {
        logger.error(`reader card check failed: ${(error as Error)?.message ?? error}`);
        return refuse(readerNotChecked());
    }
}
