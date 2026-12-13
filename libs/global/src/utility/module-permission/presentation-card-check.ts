import { Logger } from '@nestjs/common';
import { isUuidText } from '@app/api-kernel';
import { CardKeyDb, CardKeyRefusal, cardNotChecked } from './card-key-check';
import { PRES, PresKey, presKeyRefused, presMemberKeyRefusal } from './presentation-keys';

/**
 * Presentation card (front-end plan 2026-12-13-presentation-card, owner D1 (a)): the shared part of the server check
 * of the participant routes. Each app keeps its table (coreapi: modules/presentation-card/presentation-card.routes.ts;
 * realtime-server: middleware/presentation-card.middleware.ts); a route's plan names the keys it asks and the cases it
 * reaches: the case the request names and the stored case of every participant, organisation or role it names (an
 * edit or delete takes the stored contact's case, never only the body's). presCardVerdict runs the plan for the
 * signed-in user in every one of those cases (presMemberKeyRefusal: a person with no active team row keeps today's rule;
 * a failed read is 503). The app middlewares skip a super admin.
 */

/** Objects whose case the check reads from the stored row. */
export type PresRefKind = 'contact' | 'company' | 'contactRole';

export interface PresPlan {
    readonly cases: readonly string[];
    readonly refs: readonly { kind: PresRefKind; ids: readonly string[] }[];
    readonly keys: readonly PresKey[];
}

/** 'none' = not this card's concern (let it through). */
export type PresPlanResult = PresPlan | 'none';

export interface PresRoute {
    readonly method: 'GET' | 'POST' | 'PUT' | 'DELETE';
    /** Controller path and handler path, as Nest routes them (matched case-blind at the end of the URL path). */
    readonly path: string;
    /** The key the route is about (the refusal names it when the caller is not identified). */
    readonly base: PresKey;
    readonly plan: (src: Record<string, unknown>) => PresPlanResult;
}

export const presId = (v: unknown): string | null => (isUuidText(v) ? (v as string).toLowerCase() : null);
export const presIds = (...values: unknown[]): string[] => values.map(presId).filter((v): v is string => v !== null);

export const presPlan = (keys: PresKey[], cases: unknown[] = [], refs: { kind: PresRefKind; ids: string[] }[] = []): PresPlan =>
    ({ keys, cases: presIds(...cases), refs: refs.filter((r) => r.ids.length) });

/** A participant read: View participants in the case it names (and the stored case of a contact it names). */
export const presRead = (s: Record<string, unknown>): PresPlan =>
    presPlan([PRES.VIEW], [s['nCaseid']], [{ kind: 'contact', ids: presIds(s['nContactid']) }]);

/**
 * A participant builder (contact/case/contactbuilder, contact/contactbuilder): 'N' adds in the body's case; 'D'
 * deletes and anything else edits the stored contact, asked in its stored case and in the body's.
 */
export const presContactWrite = (s: Record<string, unknown>): PresPlan => {
    if (s['permission'] === 'N') return presPlan([PRES.ADD], [s['nCaseid']]);
    const key = s['permission'] === 'D' ? PRES.DELETE : PRES.EDIT;
    return presPlan([key], [s['nCaseid']], [{ kind: 'contact', ids: presIds(s['nContactid']) }]);
};

/** A role or organisation builder: only a create ('N') is this card's; an edit or delete keeps today's rule. */
export const presRoleOrgCreate = (s: Record<string, unknown>): PresPlanResult =>
    (s['permission'] === 'N' ? presPlan([PRES.CREATE_ROLE_ORG], [s['nCaseid']]) : 'none');

const logger = new Logger('PresentationCard');

/** Where each kind of object keeps its case ($1 = the ids; `i.id` the one asked). */
export const PRES_REF_CASE_SQL: Readonly<Record<PresRefKind, string>> = Object.freeze({
    contact: `SELECT c."nCaseid" FROM "ContactMaster" c WHERE c."nContactid" = i.id`,
    company: `SELECT cc."nCaseid" FROM "ContactCompany" cc WHERE cc."nCompanyid" = i.id`,
    contactRole: `SELECT cr."nCaseid" FROM "ContactRole" cr WHERE cr."nCRoleid" = i.id`,
});

const refCasesSql = (caseOf: string) => `SELECT DISTINCT t."nCaseid"::text AS "nCaseid"
 FROM unnest($1::uuid[]) AS i(id) JOIN LATERAL (${caseOf} LIMIT 1) t ON true WHERE t."nCaseid" IS NOT NULL`;

/** The query that reads the stored cases of one kind of object ($1 = the ids). */
export const presRefCasesSql = (kind: PresRefKind): string => refCasesSql(PRES_REF_CASE_SQL[kind]);

/** Every case the plan reaches: its named cases plus the stored case of each object it names; 'down' on a failed read. */
async function planCases(db: CardKeyDb, plan: PresPlan): Promise<string[] | 'down'> {
    const cases = new Set(plan.cases.map((c) => c.toLowerCase()));
    for (const ref of plan.refs) {
        if (!ref.ids.length) continue;
        try {
            const res: any = await db.rowQuery(presRefCasesSql(ref.kind), [ref.ids]);
            if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
            for (const r of Array.isArray(res.data) ? res.data : []) if (typeof r?.nCaseid === 'string') cases.add(r.nCaseid.toLowerCase());
        } catch (error) {
            logger.error(`presentation card read failed: ${(error as Error)?.message ?? error}`);
            return 'down';
        }
    }
    return [...cases];
}

/** null = go on; otherwise the refusal to send. `user` is the token user (never one the body names). */
export async function presCardVerdict(db: CardKeyDb, route: PresRoute, src: Record<string, unknown>, user: unknown): Promise<CardKeyRefusal | null> {
    if (!isUuidText(user)) return presKeyRefused(route.base);
    try {
        const plan = route.plan(src);
        if (plan === 'none') return null;
        const cases = await planCases(db, plan);
        if (cases === 'down') return cardNotChecked();
        for (const nCaseid of cases) {
            const refusal = await presMemberKeyRefusal(db, nCaseid, user, plan.keys);
            if (refusal) return refusal;
        }
        return null;
    } catch (error) {
        logger.error(`presentation card check failed: ${(error as Error)?.message ?? error}`);
        return cardNotChecked();
    }
}
