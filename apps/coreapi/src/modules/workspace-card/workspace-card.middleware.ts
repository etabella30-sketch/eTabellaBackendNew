import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { workCardVerdict } from '@app/global/utility/module-permission/workspace-card-check';
import { workspaceCoreRouteOf } from './workspace-card.routes';

export { WORK_REF_CASE_SQL, WORK_TASK_SQL, workLookups } from '@app/global/utility/module-permission/workspace-card-check';

/**
 * Workspace card (plan 2026-12-13-workspace-card in the front-end repo, owner D1-D4 (a)): the coreapi routes of
 * WORKSPACE_CORE_ROUTES (saved views, switching to Advanced mode, task writes and reads) need their key for a member of
 * every case the request reaches: the case it names and the stored case of every task, saved view, fact or document it
 * names (the shared check: @app/global workspace-card-check). A super admin is not asked; a person with no active team
 * row keeps today's rule. Runs after JwtMiddleware (token user in nMasterid, req.isAdmin); the route's own checks
 * (membership, owner, Advanced-mode lock) still run after.
 */
const sourceOf = (req: Request) => ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;

@Injectable()
export class WorkspaceCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: Request, res: Response, next: NextFunction) {
        const route = workspaceCoreRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || (req as any)['isAdmin'] === true) return next();
        const src = sourceOf(req);
        const refusal = await workCardVerdict(this.db, route, src, src['nMasterid']);
        if (refusal) return res.status(refusal.status).json(refusal.body);
        next();
    }
}
