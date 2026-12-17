import { CaseParticipantsController } from '../controllers/case-participants/case-participants.controller';
import { RealtimeServerModule } from '../realtime-server.module';
import { RealtimeAuthMiddleware } from './realtime-auth.middleware';
import { PresentationCardMiddleware } from './presentation-card.middleware';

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

describe('Presentation card wiring in realtime-server', () => {
    it('RealtimeServerModule: the participant list is checked after RealtimeAuthMiddleware', () => {
        const { consumer, chains } = recordConsumer();
        new RealtimeServerModule().configure(consumer);
        const at = indexOf(chains, PresentationCardMiddleware);
        expect(at).toBeGreaterThan(indexOf(chains, RealtimeAuthMiddleware));
        expect(chains[at].routes).toEqual([CaseParticipantsController]);
        expect(chains[indexOf(chains, RealtimeAuthMiddleware)].routes).toContain(CaseParticipantsController);
    });
});
