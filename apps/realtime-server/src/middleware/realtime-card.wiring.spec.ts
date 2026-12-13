import { DocLinkController } from '@app/rt-features/doclink';
import { FeedController } from '../controllers/feed/feed.controller';
import { FactController } from '../controllers/fact/fact.controller';
import { IssueController } from '../controllers/issue/issue.controller';
import { SessionController } from '../controllers/session/session.controller';
import { EdgeModule } from '../edge/edge.module';
import { TranscriptModule } from '../modules/transcript/transcript.module';
import { RealtimeServerModule } from '../realtime-server.module';
import { RealtimeAuthInjectMiddleware, RealtimeAuthMiddleware } from './realtime-auth.middleware';
import { RealtimeCardMiddleware } from './realtime-card.middleware';
import { REALTIME_ROUTES } from './realtime-card.routes';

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

describe('Realtime card wiring in realtime-server', () => {
    it('RealtimeServerModule: issue, feed and session routes are checked after RealtimeAuthMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new RealtimeServerModule().configure(consumer);
        const at = indexOf(chains, RealtimeCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthMiddleware));
        expect(chains[at].routes).toEqual([IssueController, FeedController, SessionController]);
        const auth = chains[indexOf(chains, RealtimeAuthMiddleware)].routes;
        for (const c of chains[at].routes) expect(auth).toContain(c);
    });

    it('TranscriptModule: the fact and DocLink writes are checked after RealtimeAuthInjectMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new TranscriptModule().configure(consumer);
        const at = indexOf(chains, RealtimeCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthInjectMiddleware));
        expect(chains[at].routes).toEqual([FactController, DocLinkController]);
        const auth = chains[indexOf(chains, RealtimeAuthInjectMiddleware)].routes;
        for (const c of chains[at].routes) expect(auth).toContain(c);
    });

    it('EdgeModule: the warning acknowledgement is checked after RealtimeAuthMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new EdgeModule().configure(consumer);
        const at = indexOf(chains, RealtimeCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthMiddleware));
        expect(chains[at].routes).toEqual([{ path: 'session/warnack', method: expect.anything() }]);
        expect(chains[indexOf(chains, RealtimeAuthMiddleware)].routes).toContainEqual(chains[at].routes[0]);
    });

    it('every route of the table belongs to one of the controllers the middleware is bound to', () => {
        const prefixes = ['fact/', 'issue/', 'doclink/', 'feed/', 'session/'];
        for (const r of REALTIME_ROUTES) expect(prefixes.some((p) => r.path.toLowerCase().startsWith(p))).toBe(true);
    });
});
