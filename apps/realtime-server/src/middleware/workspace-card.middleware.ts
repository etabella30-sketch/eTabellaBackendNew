import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { workCardVerdict } from '@app/global/utility/module-permission/workspace-card-check';
import type { RealtimeRequest } from './realtime-auth.middleware';
import { workspaceRtRouteOf } from './workspace-card.routes';

/**
 * Workspace card (front-end plan 2026-12-13-workspace-card, owner D1-D4 (a)): the realtime-server routes of
 * WORKSPACE_RT_ROUTES need their key for a member of every case the request reaches (the shared check:
 * @app/global workspace-card-check). Registered after the sign-in middleware of the same controllers
 * (RealtimeAuthMiddleware in RealtimeServerModule, RealtimeAuthInjectMiddleware in TranscriptModule), so req.user is the
 * token user. Not asked: a super admin (req.isAdmin) and a venue box request (req.edge). The rt-features controllers are
 * also mounted by rt-edge (the venue box); this middleware is wired only here, so the box keeps today's rules.
 */
@Injectable()
export class WorkspaceCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: RealtimeRequest, res: Response, next: NextFunction) {
        const route = workspaceRtRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || req.isAdmin === true || req.edge) return next();
        const src = ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;
        const refusal = await workCardVerdict(this.db, route, src, req.user?.userId);
        if (refusal) return res.status(refusal.status).json(refusal.body);
        next();
    }
}
