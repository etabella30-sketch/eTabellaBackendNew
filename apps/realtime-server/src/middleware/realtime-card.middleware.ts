import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import type { RealtimeRequest } from './realtime-auth.middleware';
import { realtimeCardVerdict } from './realtime-card-check';
import { realtimeRouteOf } from './realtime-card.routes';

/**
 * Realtime card (front-end plan 2026-12-13-realtime-card, owner D1-D5 (a)): the routes of REALTIME_ROUTES need their
 * Realtime key for a member of every case they reach (realtime-card-check.ts). Registered after the sign-in middleware
 * of the same controllers (RealtimeAuthMiddleware in RealtimeServerModule and EdgeModule, RealtimeAuthInjectMiddleware
 * in TranscriptModule), so req.user is the token user. Not asked: a super admin (req.isAdmin) and a venue box request
 * (req.edge: the box keeps today's rules). The rt-features controllers are also mounted by rt-edge (the venue box);
 * this middleware is wired only in realtime-server, so the box is unchanged.
 */
@Injectable()
export class RealtimeCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: RealtimeRequest, res: Response, next: NextFunction) {
        const route = realtimeRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || req.isAdmin === true || req.edge) return next();
        const src = ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;
        const refusal = await realtimeCardVerdict(this.db, route, src, req.user?.userId);
        if (refusal) return res.status(refusal.status).json(refusal.body);
        next();
    }
}
