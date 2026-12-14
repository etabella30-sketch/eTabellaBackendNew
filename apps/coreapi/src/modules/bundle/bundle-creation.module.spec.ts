import { RequestMethod } from '@nestjs/common';
import { BundleCreationModule } from './bundle-creation.module';
import { BundleCreationController } from '../../controllers/bundle/bundle-creation.controller';
import { BundlesController } from '../../controllers/bundle/bundles.controller';
import { AssignController } from '../../controllers/assign/assign.controller';
import { ExportController } from '../../controllers/export/export.controller';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { AdminMiddleware } from '@app/global/middleware/admin.middleware';
import {
    DocsColumnsMiddleware, DocsCopyMiddleware, DocsEditDetailsMiddleware, DocsFolderMiddleware, DocsImportTabsMiddleware,
    DocsMoveMiddleware, DocsReferencesMiddleware, DocsRenameFileMiddleware,
} from './documents-card.middleware';

/** Records what configure() applies and binds, in order. */
function recordConsumer() {
    const chains: { middleware: any[]; routes: any[] }[] = [];
    const consumer: any = {
        apply: (...middleware: any[]) => {
            const chain = { middleware, routes: [] as any[] };
            chains.push(chain);
            const proxy = {
                exclude: () => proxy,
                forRoutes: (...routes: any[]) => { chain.routes.push(...routes); return consumer; },
            };
            return proxy;
        },
    };
    return { consumer, chains };
}

const routeKey = (r: any) => (typeof r === 'string' ? r : `${r.method}:${r.path}`);

describe('BundleCreationModule middleware (Documents card, plan 2026-12-11-documents-card)', () => {
    const { consumer, chains } = recordConsumer();
    new BundleCreationModule().configure(consumer);

    it('authenticates every bundle, bundle creation, assign and export route first', () => {
        expect(chains[0].middleware).toEqual([JwtMiddleware]);
        expect(chains[0].routes).toEqual([BundlesController, BundleCreationController, AssignController, ExportController]);
    });

    // H1 / H2 (found 2026-12-11, owner D3 (a)): no screen calls these two routes, and any member of a case could delete or
    // rename any section but the Master Bundle (sectionbuilder: SectionMaster has no foreign key, its folders and files
    // were orphaned) or give themselves access to hidden documents (setpermission). Super admin only now.
    it('sectionbuilder and setpermission are super admin only, after the sign-in', () => {
        const admin = chains.findIndex(c => c.middleware.length === 1 && c.middleware[0] === AdminMiddleware);
        expect(admin).toBeGreaterThan(0);
        expect(chains[admin].routes.map(routeKey).sort()).toEqual([
            `${RequestMethod.POST}:bundles-creations/sectionbuilder`,
            `${RequestMethod.POST}:bundles-creations/setpermission`,
        ]);
    });

    // Documents card S1 (owner D1 (a)): each Document Store write behind its key middleware, after the sign-in.
    it.each([
        [DocsFolderMiddleware, ['bundlebuilder']],
        [DocsRenameFileMiddleware, ['renamefile']],
        [DocsEditDetailsMiddleware, ['updatebundledetail']],
        // Arrange sub-folders and Number tabs below a folder (plan tab-reference-assign-2026-12-14, owner D5): the key of
        // tab and folder references, as updatetab / updatetag. GET folderorder (read only) needs a case admin, as the tree.
        [DocsReferencesMiddleware, ['updatetab', 'updatetag', 'folderorder', 'folderorder/reset', 'autotab/preview', 'autotab/apply', 'autotab/undo', 'autotab/start']],
        [DocsColumnsMiddleware, ['updatedetails']],
        [DocsMoveMiddleware, ['movefiles']],
        [DocsCopyMiddleware, ['copyfiles']],
        [DocsImportTabsMiddleware, ['updatetabs']],
    ] as const)('%p guards exactly POST %p', (mw, paths) => {
        const i = chains.findIndex(c => c.middleware.length === 1 && c.middleware[0] === mw);
        expect(i).toBeGreaterThan(0);
        expect(chains[i].routes.map(routeKey).sort()).toEqual(paths.map(p => `${RequestMethod.POST}:bundles-creations/${p}`).sort());
    });

    it('AdminMiddleware refuses a caller who is not a super admin with 403 and lets a super admin through', () => {
        const mw = new AdminMiddleware();
        const res: any = { statusCode: 0, body: null, status(c: number) { this.statusCode = c; return this; }, json(b: unknown) { this.body = b; return this; } };
        const next = jest.fn();
        mw.use({ isAdmin: false } as any, res, next);
        expect(res.statusCode).toBe(403);
        expect(next).not.toHaveBeenCalled();
        mw.use({ isAdmin: true } as any, res, next);
        expect(next).toHaveBeenCalledTimes(1);
    });
});
