import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { readerCardVerdict } from '@app/global/utility/module-permission/reader-card-check';
import type { RealtimeRequest } from './realtime-auth.middleware';
import { readerRouteOf } from './reader-card.routes';

/**
 * Reader and analysis card (front-end plan docs/superpowers/plans/2026-12-11-reader-and-analysis-card.md, owner D1 (a)):
 * the realtime-server writes of the card, and the DocLink detail read, need their card key in every case they reach
 * (route table: reader-card.routes.ts; the check: @app/global reader-card-check).
 *
 * Registered after the sign-in middleware of the same controllers (RealtimeAuthMiddleware in RealtimeServerModule,
 * RealtimeAuthInjectMiddleware in TranscriptModule), so req.user is the token user, never a user named in the body.
 * Not asked: a super admin (req.isAdmin) and a venue box request (req.edge: the box keeps today's rules). Membership
 * itself stays with CaseAccessInterceptor and the services' own gates; this middleware only adds the key.
 *
 * The rt-features controllers are also mounted by rt-edge (the venue box); this middleware is wired only here, so the
 * box is unchanged.
 */
@Injectable()
export class ReaderCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: RealtimeRequest, res: Response, next: NextFunction) {
        const route = readerRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || req.isAdmin === true || req.edge) return next();
        const src = ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;
        const verdict = await readerCardVerdict(this.db, route, src, req.user?.userId);
        if (!verdict) return next();
        return res.status(verdict.status).json(verdict.body);
    }
}
