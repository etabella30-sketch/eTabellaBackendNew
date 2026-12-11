import { RequestMethod } from '@nestjs/common';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { WorkspaceModule } from '../workspace/workspace.module';
import { TeamSetupModule } from '../team/team-setup.module';
import { CommentsController, CommentsLiveController } from '@app/rt-features/comments';
import { DocLinkController } from '@app/rt-features/doclink';
import { FactController } from '../../controllers/fact/fact.controller';
import { CommentsModule } from '../comments/comments.module';
import { IndividualModule } from '../individual/individual.module';
import { ReaderCardMiddleware, ReaderHighlightPrefsMiddleware, ReaderPrivateGroupsMiddleware } from './reader-card.middleware';
import { READER_CORE_ROUTES } from './reader-card.routes';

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
const indexOf = (chains: { middleware: any[] }[], mw: any) => chains.findIndex((c) => c.middleware.includes(mw));

describe('Reader and analysis card wiring in coreapi', () => {
    it('workspace: private-groups POST is checked after the sign-in, reads are not', () => {
        const { consumer, chains } = recordConsumer();
        new WorkspaceModule().configure(consumer);
        const at = indexOf(chains, ReaderPrivateGroupsMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, JwtMiddleware));
        expect(chains[at].routes).toEqual([{ path: 'workspace/private-groups', method: RequestMethod.POST }]);
    });

    it('team-setup: highlight-prefs POST is checked after the sign-in', () => {
        const { consumer, chains } = recordConsumer();
        new TeamSetupModule().configure(consumer);
        const at = indexOf(chains, ReaderHighlightPrefsMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, JwtMiddleware));
        expect(chains[at].routes).toEqual([{ path: 'team-setup/highlight-prefs', method: RequestMethod.POST }]);
    });

    it('individual: legacy fact and DocLink controllers and the hyperlink file GET are checked after the sign-in', () => {
        const { consumer, chains } = recordConsumer();
        new IndividualModule().configure(consumer);
        const at = indexOf(chains, ReaderCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, JwtMiddleware));
        expect(chains[at].routes).toEqual([FactController, DocLinkController, { path: 'individual/gethyperlinkfile', method: RequestMethod.GET }]);
    });

    it('comments: every comment controller is checked after the sign-in', () => {
        const { consumer, chains } = recordConsumer();
        new CommentsModule().configure(consumer);
        const at = indexOf(chains, ReaderCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, JwtMiddleware));
        expect(chains[at].routes).toEqual([CommentsController, CommentsLiveController]);
    });

    it('every route of the coreapi table is served by a controller the middleware is bound to', () => {
        const prefixes = ['fact/', 'comments/', 'doclink/', 'individual/gethyperlinkfile'];
        for (const r of READER_CORE_ROUTES) expect(prefixes.some((p) => r.path.toLowerCase().startsWith(p))).toBe(true);
    });
});
