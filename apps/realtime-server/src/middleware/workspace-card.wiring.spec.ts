import { FactsheetController } from '@app/rt-features/factsheet';
import { CaseModeController } from '../controllers/case-mode/case-mode.controller';
import { FactController } from '../controllers/fact/fact.controller';
import { TranscriptModule } from '../modules/transcript/transcript.module';
import { RealtimeServerModule } from '../realtime-server.module';
import { RealtimeAuthInjectMiddleware, RealtimeAuthMiddleware } from './realtime-auth.middleware';
import { WorkspaceCardMiddleware } from './workspace-card.middleware';
import { WORKSPACE_RT_ROUTES } from './workspace-card.routes';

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

describe('Workspace card wiring in realtime-server', () => {
    it('RealtimeServerModule: the case mode switch is checked after RealtimeAuthMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new RealtimeServerModule().configure(consumer);
        const at = indexOf(chains, WorkspaceCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthMiddleware));
        expect(chains[at].routes).toEqual([CaseModeController]);
        expect(chains[indexOf(chains, RealtimeAuthMiddleware)].routes).toContain(CaseModeController);
    });

    it('TranscriptModule: the fact and factsheet task reads are checked after RealtimeAuthInjectMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new TranscriptModule().configure(consumer);
        const at = indexOf(chains, WorkspaceCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthInjectMiddleware));
        expect(chains[at].routes).toEqual([FactController, FactsheetController]);
        const auth = chains[indexOf(chains, RealtimeAuthInjectMiddleware)].routes;
        for (const c of chains[at].routes) expect(auth).toContain(c);
    });

    it('every route of the table belongs to one of the controllers the middleware is bound to', () => {
        const prefixes = ['team-setup/uimode', 'fact/', 'factsheet/'];
        for (const r of WORKSPACE_RT_ROUTES) expect(prefixes.some((p) => r.path.toLowerCase().startsWith(p))).toBe(true);
    });
});
