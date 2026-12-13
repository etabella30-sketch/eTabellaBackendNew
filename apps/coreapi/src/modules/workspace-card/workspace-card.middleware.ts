import { Injectable, Logger, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { isUuidText } from '@app/api-kernel';
import { DbService } from '@app/global/db/pg/db.service';
import { CardKeyDb, cardNotChecked } from '@app/global/utility/module-permission/card-key-check';
import { READER_REF_CASE_SQL } from '@app/global/utility/module-permission/reader-card-check';
import { workKeyRefused, workMemberKeyRefusal } from '@app/global/utility/module-permission/workspace-keys';
import { StoredTask, WorkLookups, WorkPlan, WorkRefKind, workspaceCoreRouteOf } from './workspace-card.routes';

/**
 * Workspace card (plan 2026-12-13-workspace-card in the front-end repo, owner D1-D4 (a)): the coreapi routes of
 * WORKSPACE_CORE_ROUTES (saved views, switching to Advanced mode, task writes and reads) need their key for a member of
 * every case the request reaches: the case it names and the stored case of every task, saved view, fact or document it
 * names. A super admin is not asked; a person with no active team row keeps today's rule. Runs after JwtMiddleware
 * (token user in nMasterid, req.isAdmin); the route's own checks (membership, owner, Advanced-mode lock) still run after.
 */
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

const sourceOf = (req: Request) => ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;

@Injectable()
export class WorkspaceCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: Request, res: Response, next: NextFunction) {
        const route = workspaceCoreRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || (req as any)['isAdmin'] === true) return next();
        const src = sourceOf(req);
        const user = src['nMasterid'];
        const send = (r: { status: number; body: unknown }) => res.status(r.status).json(r.body);
        if (!isUuidText(user)) return send(workKeyRefused(route.base));
        try {
            const plan = await route.plan(src, workLookups(this.db), (user as string).toLowerCase());
            if (plan === 'none') return next();
            if (plan === 'down') return send(cardNotChecked());
            const cases = await planCases(this.db, plan);
            if (cases === 'down') return send(cardNotChecked());
            for (const nCaseid of cases) {
                const refusal = await workMemberKeyRefusal(this.db, nCaseid, user, plan.keys);
                if (refusal) return send(refusal);
            }
        } catch (error) {
            logger.error(`workspace card check failed: ${(error as Error)?.message ?? error}`);
            return send(cardNotChecked());
        }
        next();
    }
}
