import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { isUuidText } from '@app/api-kernel';
import { readerCardVerdict } from '@app/global/utility/module-permission/reader-card-check';
import { READER, readerMemberKeyRefusal, readerNotChecked } from '@app/global/utility/module-permission/reader-keys';
import { readerCoreRouteOf } from './reader-card.routes';

/**
 * Reader and analysis card (plan 2026-12-11-reader-and-analysis-card in the front-end repo, owner D1 (a)): the coreapi
 * writes of the card need their key for a member of the case (et_my_case_allows; Fact, QFact and DocLink writes also
 * the FDW switch rule: @app/global reader-keys). A super admin is not asked; a session assignee (no active team row)
 * keeps today's rule. Runs after JwtMiddleware (token user in nMasterid, req.isAdmin); membership itself is checked
 * after this by the global CaseAccessInterceptor.
 */
const sourceOf = (req: Request) => ((req.method === 'GET' ? req.query : req.body) ?? {}) as Record<string, unknown>;

abstract class ReaderKeyMiddleware implements NestMiddleware {
    constructor(protected readonly db: DbService) {}

    /** The keys the request needs; empty = not this middleware's concern. */
    protected abstract keysFor(req: Request, src: Record<string, unknown>): readonly string[];

    async use(req: Request, res: Response, next: NextFunction) {
        if ((req as any)['isAdmin'] === true) return next();
        const src = sourceOf(req);
        const keys = this.keysFor(req, src);
        if (!keys.length) return next();
        // No case to check the key in: the route's own validation refuses it (400; both DTOs require a uuid nCaseid).
        if (!isUuidText(src['nCaseid'])) return next();
        const refusal = await readerMemberKeyRefusal(this.db, src['nCaseid'], src['nMasterid'], keys);
        if (refusal) return res.status(refusal.status).json(refusal.body);
        next();
    }
}

const GROUP_KEY: Readonly<Record<string, string>> = Object.freeze({
    create: READER.CREATE_GROUP, rename: READER.RENAME_GROUP, delete: READER.DELETE_GROUP,
});

/** `POST workspace/private-groups`: create / rename / delete a Private Analysis Group (the SP scopes it to the case). */
@Injectable()
export class ReaderPrivateGroupsMiddleware extends ReaderKeyMiddleware {
    constructor(db: DbService) { super(db); }
    protected keysFor(req: Request, src: Record<string, unknown>): readonly string[] {
        if (req.method !== 'POST') return [];
        const key = GROUP_KEY[String(src['operation'] ?? '')];
        return key ? [key] : [];
    }
}

/** `POST team-setup/highlight-prefs`: Set highlight ranking. */
@Injectable()
export class ReaderHighlightPrefsMiddleware extends ReaderKeyMiddleware {
    constructor(db: DbService) { super(db); }
    protected keysFor(req: Request): readonly string[] {
        return req.method === 'POST' ? [READER.HIGHLIGHT_RANKING] : [];
    }
}

export const DOCLINK_NOT_SHARED = 'This DocLink is not shared with you.';

/**
 * Finding S1 (decision D4): may the caller open this DocLink? $1 nDocid, $2 the caller, $3 the document named
 * (nBundledetailid, or null). The DocLink view rule of doclink/docdetail: its maker or a DMShared recipient; and, when a
 * document is named, the DocLink is of that document's case (public.et_hyperlink_getdocument reads the DocLink by
 * nDocid alone).
 */
export const DOCLINK_VISIBLE_SQL = `SELECT EXISTS (
  SELECT 1 FROM "DocMaster" d
   WHERE d."nDocid" = $1::uuid
     AND (d."nUserid" = $2::uuid OR EXISTS (SELECT 1 FROM "DMShared" s WHERE s."nDocid" = d."nDocid" AND s."nUserid" = $2::uuid))
     AND ($3::uuid IS NULL OR d."nCaseid" IS NOT DISTINCT FROM (
       SELECT sm."nCaseid" FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"
         JOIN "SectionMaster" sm ON sm."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid")
        WHERE b."nBundledetailid" = $3::uuid LIMIT 1))
) AS ok`;

const idOrNull = (v: unknown): string | null => (isUuidText(v) ? (v as string).toLowerCase() : null);

/**
 * The card keys of the coreapi routes of READER_CORE_ROUTES (legacy fact writes, comments, DocLinks, the hyperlink
 * file), checked with the same plans as realtime-server (@app/global reader-card-check), for the token user JwtMiddleware
 * put in nMasterid. individual/gethyperlinkfile with a DocLink also needs the DocLink to be the caller's or shared with
 * them (S1). A super admin is not asked.
 */
@Injectable()
export class ReaderCardMiddleware implements NestMiddleware {
    constructor(private readonly db: DbService) {}

    async use(req: Request, res: Response, next: NextFunction) {
        const route = readerCoreRouteOf(req.method, req.originalUrl ?? req.url);
        if (!route || (req as any)['isAdmin'] === true) return next();
        const src = sourceOf(req);
        const user = src['nMasterid'];
        const verdict = await readerCardVerdict(this.db, route, src, user);
        if (verdict) return res.status(verdict.status).json(verdict.body);
        const nDocid = route.path === 'individual/gethyperlinkfile' ? idOrNull(src['nDocid']) : null;
        if (nDocid) {
            let visible: boolean | 'down';
            try {
                const read: any = await this.db.rowQuery(DOCLINK_VISIBLE_SQL, [nDocid, String(user).toLowerCase(), idOrNull(src['nBundledetailid'])]);
                visible = read?.success ? read.data?.[0]?.ok === true : 'down';
            } catch {
                visible = 'down';
            }
            if (visible === 'down') {
                const r = readerNotChecked();
                return res.status(r.status).json(r.body);
            }
            if (!visible) return res.status(403).json({ msg: -1, value: DOCLINK_NOT_SHARED, message: DOCLINK_NOT_SHARED });
        }
        next();
    }
}
