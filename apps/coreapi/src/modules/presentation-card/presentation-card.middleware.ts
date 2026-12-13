import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { presCardVerdict } from '@app/global/utility/module-permission/presentation-card-check';
import { presentationCoreRouteOf } from './presentation-card.routes';

/**
 * Presentation card (plan 2026-12-13-presentation-card in the front-end repo, owner D1 (a)): the coreapi participant
 * routes of PRESENTATION_CORE_ROUTES need their key for a member of every case the request reaches (the shared check:
 * @app/global presentation-card-check). A super admin is not asked; a person with no active team row keeps today's
 * rule. Runs after JwtMiddleware (token user in nMasterid, req.isAdmin); the route's own checks (membership, V7 object
 * gate, Advanced-mode lock) still run after.
 */
const sourceOf = (req: Request) => ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;

@Injectable()
export class PresentationCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: Request, res: Response, next: NextFunction) {
        const route = presentationCoreRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || (req as any)['isAdmin'] === true) return next();
        const src = sourceOf(req);
        const refusal = await presCardVerdict(this.db, route, src, src['nMasterid']);
        if (refusal) return res.status(refusal.status).json(refusal.body);
        next();
    }
}
