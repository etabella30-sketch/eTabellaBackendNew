import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { ContactController } from '../../controllers/contact/contact.controller';
import { WorkspaceController } from '../../controllers/workspace/workspace.controller';
import { ContactModule } from '../contact/contact.module';
import { WorkspaceModule } from '../workspace/workspace.module';
import { PresentationCardMiddleware } from './presentation-card.middleware';
import { PRESENTATION_CORE_ROUTES, presentationCoreRouteOf } from './presentation-card.routes';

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

function boundAfterSignIn(module: { configure(c: any): void }) {
    const { consumer, chains } = recordConsumer();
    module.configure(consumer);
    const at = indexOf(chains, PresentationCardMiddleware);
    expect(at).toBeGreaterThan(-1);
    expect(at).toBeGreaterThan(indexOf(chains, JwtMiddleware));
    return chains[at].routes;
}

describe('Presentation card wiring in coreapi', () => {
    it('contact: every participant, role and organisation route, after the sign-in', () => {
        expect(boundAfterSignIn(new ContactModule())).toEqual([ContactController]);
    });

    it('workspace: the participant reads, after the sign-in', () => {
        expect(boundAfterSignIn(new WorkspaceModule())).toEqual([WorkspaceController]);
    });

    it('every route of the table is one a wired controller serves', () => {
        const prefixes = ['contact/', 'workspace/'];
        for (const r of PRESENTATION_CORE_ROUTES) expect(prefixes.some((p) => r.path.startsWith(p))).toBe(true);
    });

    it('matches the end of the path, case-blind, query ignored; a longer name is not matched', () => {
        expect(presentationCoreRouteOf('POST', '/coreapi/contact/case/contactbuilder')?.path).toBe('contact/case/contactbuilder');
        expect(presentationCoreRouteOf('POST', '/contact/contactbuilder')?.path).toBe('contact/contactbuilder');
        expect(presentationCoreRouteOf('GET', '/Workspace/Participants/List?nCaseid=x')?.path).toBe('workspace/participants/list');
        expect(presentationCoreRouteOf('GET', '/contact/getcontactlistx')).toBeUndefined();
        expect(presentationCoreRouteOf('GET', '/contact/case/contactbuilder')).toBeUndefined();
    });
});
