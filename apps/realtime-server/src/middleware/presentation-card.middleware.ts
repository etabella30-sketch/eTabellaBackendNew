import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { matchReaderRoute } from '@app/global/utility/module-permission/reader-card-plans';
import { PresRoute, presCardVerdict, presRead } from '@app/global/utility/module-permission/presentation-card-check';
import { PRES } from '@app/global/utility/module-permission/presentation-keys';
import type { RealtimeRequest } from './realtime-auth.middleware';

/**
 * Presentation card (front-end plan 2026-12-13-presentation-card, owner D1 (a)): realtime-server's copy of the case
 * participant list (CaseParticipantsController, the Realtime page's Fact form picker) asks View participants (old code
 * CT, switch rule) for a member of the case (the shared check: @app/global presentation-card-check). Registered after
 * RealtimeAuthMiddleware, so req.user is the token user. Not asked: a super admin (req.isAdmin) and a venue box relay
 * (req.edge): the box keeps today's rules.
 */
export const PRESENTATION_RT_ROUTES: readonly PresRoute[] = Object.freeze([
    { method: 'GET', path: 'contact/getcontactlist', base: PRES.VIEW, plan: presRead },
] as PresRoute[]);

/** The card route of a realtime-server request, or undefined. */
export const presentationRtRouteOf = (method: string, url: string): PresRoute | undefined =>
    matchReaderRoute(PRESENTATION_RT_ROUTES, method, url);

@Injectable()
export class PresentationCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: RealtimeRequest, res: Response, next: NextFunction) {
        const route = presentationRtRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || req.isAdmin === true || req.edge) return next();
        const src = ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;
        const refusal = await presCardVerdict(this.db, route, src, req.user?.userId);
        if (refusal) return res.status(refusal.status).json(refusal.body);
        next();
    }
}
