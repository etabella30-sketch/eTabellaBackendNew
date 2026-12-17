import { Logger } from '@nestjs/common';
import { isUuidText } from '@app/api-kernel';
import { CardKeyDb, CardKeyRefusal, cardNotChecked } from './card-key-check';
import { READER_REF_CASE_SQL } from './reader-card-check';
import { WORK, WorkKey, workKeyRefused, workMemberKeyRefusal } from './workspace-keys';

/**
 * Workspace card (front-end plan 2026-12-13-workspace-card, owner D1-D4 (a)): the shared part of the card's server
 * check. Each app keeps a table of its routes (coreapi: workspace-card.routes.ts; realtime-server:
 * middleware/workspace-card.routes.ts); a route's plan names the keys it asks and the cases it reaches (the case the
 * request names and the stored case of every task, saved view, fact or document it names). workCardVerdict runs the
 * plan for the signed-in user: the keys in every one of those cases, for a member of the case (workMemberKeyRefusal: a
 * person with no active team row keeps today's rule; a failed read is 503). The app middlewares skip a super admin.
 */

/** Objects whose case the check reads from the stored row. */
export type WorkRefKind = 'task' | 'view' | 'fact' | 'document';

export interface WorkPlan {
    readonly cases: readonly string[];
    readonly refs: readonly { kind: WorkRefKind; ids: readonly string[] }[];
    readonly keys: readonly WorkKey[];
}

/** A stored task, for the task builder's edit: its case, the status and progress of its detail rows, its assignees. */
export interface StoredTask {
    nCaseid: string | null;
    statuses: (number | null)[];
    progress: (number | null)[];
    assignees: string[];
}

export interface WorkLookups {
    task(nTaskid: string): Promise<StoredTask | null | 'down'>;
}

/** 'none' = not this card's concern (let it through); 'down' = a stored row could not be read (503). */
export type WorkPlanResult = WorkPlan | 'none' | 'down';

export interface WorkRoute {
    readonly method: 'GET' | 'POST' | 'PUT' | 'DELETE';
    /** Controller path and handler path, as Nest routes them (matched case-blind at the end of the URL path). */
    readonly path: string;
    /** The key the route is about (the refusal names it when the caller is not identified). */
    readonly base: WorkKey;
    readonly plan: (src: Record<string, unknown>, lookups: WorkLookups, user: string) => Promise<WorkPlanResult>;
}

export const workId = (v: unknown): string | null => (isUuidText(v) ? (v as string).toLowerCase() : null);
export const workIds = (...values: unknown[]): string[] => values.map(workId).filter((v): v is string => v !== null);

/** A JSON array string (or an array) of ids, lower case; anything else gives none. */
export function workIdList(value: unknown): string[] {
    let parsed: unknown = value;
    if (typeof value === 'string') {
        try { parsed = JSON.parse(value); } catch { return []; }
    }
    return Array.isArray(parsed) ? workIds(...parsed) : [];
}

export const workPlan = (keys: WorkKey[], cases: unknown[] = [], refs: { kind: WorkRefKind; ids: string[] }[] = []): WorkPlan =>
    ({ keys, cases: workIds(...cases), refs: refs.filter((r) => r.ids.length) });

/** A route that names its case and asks `keys`. */
export const workInCase = (keys: WorkKey[]) => async (s: Record<string, unknown>) => workPlan(keys, [s['nCaseid']]);

/** Switching to Advanced needs Use Advanced mode; back to Essential never (D4). coreapi and realtime-server. */
export const WORK_UIMODE_ROUTE: WorkRoute = Object.freeze({
    method: 'POST', path: 'team-setup/uimode', base: WORK.ADVANCED,
    plan: async (s: Record<string, unknown>) => (s['cUIMode'] === 'A' ? workPlan([WORK.ADVANCED], [s['nCaseid']]) : 'none'),
} as WorkRoute);

/** A read of the tasks linked to a fact (nFSid): View tasks in the fact's stored case. */
export const workFactTasksRoute = (path: string): WorkRoute => Object.freeze({
    method: 'GET', path, base: WORK.VIEW_TASKS,
    plan: async (s: Record<string, unknown>) => workPlan([WORK.VIEW_TASKS], [], [{ kind: 'fact', ids: workIds(s['nFSid']) }]),
} as WorkRoute);

const logger = new Logger('WorkspaceCard');

/** Where each kind of object keeps its case ($1 = the ids; `i.id` the one asked). */
export const WORK_REF_CASE_SQL: Readonly<Record<WorkRefKind, string>> = Object.freeze({
    task: `SELECT t."nCaseid" FROM "TaskMaster" t WHERE t."nTaskid" = i.id`,
    view: `SELECT v."nCaseid" FROM "WorkspaceView" v WHERE v."nWVid" = i.id`,
    fact: READER_REF_CASE_SQL.fact,
    document: READER_REF_CASE_SQL.document,
});

const refCasesSql = (caseOf: string) => `SELECT DISTINCT t."nCaseid"::text AS "nCaseid"
 FROM unnest($1::uuid[]) AS i(id) JOIN LATERAL (${caseOf} LIMIT 1) t ON true WHERE t."nCaseid" IS NOT NULL`;

/**
 * A task for the task builder's edit ($1 nTaskid): its case, the status and progress of its detail rows, and its
 * assignees as TASK_ACCESS_SQL reads them (TaskShared joined to UserMaster).
 */
export const WORK_TASK_SQL = `SELECT t."nCaseid"::text AS "nCaseid",
  ARRAY(SELECT d."nStatus"::int FROM "TaskDetail" d WHERE d."nTaskid" = t."nTaskid") AS "jStatuses",
  ARRAY(SELECT d."nProgress"::int FROM "TaskDetail" d WHERE d."nTaskid" = t."nTaskid") AS "jProgress",
  COALESCE((SELECT jsonb_agg(DISTINCT ts."nUserid") FROM "TaskShared" ts JOIN "UserMaster" u ON u."nUserid" = ts."nUserid"
     WHERE ts."nTaskid" = t."nTaskid"), '[]'::jsonb) AS "jAssignees"
 FROM "TaskMaster" t WHERE t."nTaskid" = $1::uuid`;

async function rows(db: CardKeyDb, text: string, params: unknown[]): Promise<any[] | 'down'> {
    try {
        const res: any = await db.rowQuery(text, params as any[]);
        if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
        return Array.isArray(res.data) ? res.data : [];
    } catch (error) {
        logger.error(`workspace card read failed: ${(error as Error)?.message ?? error}`);
        return 'down';
    }
}

const numbers = (v: unknown): (number | null)[] =>
    (Array.isArray(v) ? v.map((n) => (n === null || n === undefined || !Number.isFinite(Number(n)) ? null : Number(n))) : []);
const texts = (v: unknown): string[] => (Array.isArray(v) ? v.filter((s) => typeof s === 'string').map((s) => s.toLowerCase()) : []);

/** The stored rows the plans read. */
export function workLookups(db: CardKeyDb): WorkLookups {
    return {
        async task(nTaskid: string): Promise<StoredTask | null | 'down'> {
            const found = await rows(db, WORK_TASK_SQL, [nTaskid]);
            if (found === 'down') return 'down';
            const row = found[0];
            if (!row) return null;
            return {
                nCaseid: typeof row.nCaseid === 'string' ? row.nCaseid.toLowerCase() : null,
                statuses: numbers(row.jStatuses),
                progress: numbers(row.jProgress),
                assignees: texts(row.jAssignees),
            };
        },
    };
}

/** Every case the plan reaches: its named cases plus the stored case of each object it names. */
async function planCases(db: CardKeyDb, plan: WorkPlan): Promise<string[] | 'down'> {
    const cases = new Set(plan.cases.map((c) => c.toLowerCase()));
    for (const ref of plan.refs) {
        if (!ref.ids.length) continue;
        const found = await rows(db, refCasesSql(WORK_REF_CASE_SQL[ref.kind]), [ref.ids]);
        if (found === 'down') return 'down';
        for (const r of found) if (typeof r?.nCaseid === 'string') cases.add(r.nCaseid.toLowerCase());
    }
    return [...cases];
}

/** null = go on; otherwise the refusal to send. `user` is the token user (never one the body names). */
export async function workCardVerdict(db: CardKeyDb, route: WorkRoute, src: Record<string, unknown>, user: unknown): Promise<CardKeyRefusal | null> {
    if (!isUuidText(user)) return workKeyRefused(route.base);
    try {
        const plan = await route.plan(src, workLookups(db), (user as string).toLowerCase());
        if (plan === 'none') return null;
        if (plan === 'down') return cardNotChecked();
        const cases = await planCases(db, plan);
        if (cases === 'down') return cardNotChecked();
        for (const nCaseid of cases) {
            const refusal = await workMemberKeyRefusal(db, nCaseid, user, plan.keys);
            if (refusal) return refusal;
        }
        return null;
    } catch (error) {
        logger.error(`workspace card check failed: ${(error as Error)?.message ?? error}`);
        return cardNotChecked();
    }
}
