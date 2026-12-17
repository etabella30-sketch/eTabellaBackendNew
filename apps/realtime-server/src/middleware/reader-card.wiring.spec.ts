import { CommentsController } from '@app/rt-features/comments';
import { DocLinkController } from '@app/rt-features/doclink';
import { FactsheetController } from '@app/rt-features/factsheet';
import { IssuesController } from '@app/rt-features/issues';
import { FactController } from '../controllers/fact/fact.controller';
import { IssueController } from '../controllers/issue/issue.controller';
import { TranscriptModule } from '../modules/transcript/transcript.module';
import { RealtimeServerModule } from '../realtime-server.module';
import { ReaderCardMiddleware } from './reader-card.middleware';
import { READER_ROUTES } from './reader-card.routes';
import { RealtimeAuthInjectMiddleware, RealtimeAuthMiddleware } from './realtime-auth.middleware';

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

describe('Reader and analysis card wiring in realtime-server', () => {
    it('RealtimeServerModule: the issue and comment controllers are checked after RealtimeAuthMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new RealtimeServerModule().configure(consumer);
        const at = indexOf(chains, ReaderCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthMiddleware));
        expect(chains[at].routes).toEqual([IssueController, IssuesController, CommentsController]);
        const auth = chains[indexOf(chains, RealtimeAuthMiddleware)].routes;
        for (const c of chains[at].routes) expect(auth).toContain(c);
    });

    it('TranscriptModule: the fact, factsheet and DocLink controllers are checked after RealtimeAuthInjectMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new TranscriptModule().configure(consumer);
        const at = indexOf(chains, ReaderCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthInjectMiddleware));
        expect(chains[at].routes).toEqual([FactController, FactsheetController, DocLinkController]);
        const auth = chains[indexOf(chains, RealtimeAuthInjectMiddleware)].routes;
        for (const c of chains[at].routes) expect(auth).toContain(c);
    });

    it('every route of the table belongs to one of the controllers the middleware is bound to', () => {
        const prefixes = ['issue/', 'fact/', 'factsheet/', 'doclink/', 'comments/'];
        for (const r of READER_ROUTES) expect(prefixes.some((p) => r.path.toLowerCase().startsWith(p))).toBe(true);
    });
});
