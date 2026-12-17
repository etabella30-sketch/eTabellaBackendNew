import { RequestMethod } from '@nestjs/common';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { WorkspaceController } from '../../controllers/workspace/workspace.controller';
import { SidenavController } from '../../controllers/sidenav/sidenav.controller';
import { TaskController } from '../../controllers/task/task.controller';
import { AssignController } from '../../controllers/assign/assign.controller';
import { NavigationController } from '../../controllers/navigation/navigation.controller';
import { WorkspaceModule } from '../workspace/workspace.module';
import { IndividualModule } from '../individual/individual.module';
import { BundleCreationModule } from '../bundle/bundle-creation.module';
import { NavigationModule } from '../navigation/navigation.module';
import { TeamSetupModule } from '../team/team-setup.module';
import { WorkspaceCardMiddleware } from './workspace-card.middleware';
import { WORKSPACE_CORE_ROUTES } from './workspace-card.routes';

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
    const at = indexOf(chains, WorkspaceCardMiddleware);
    expect(at).toBeGreaterThan(-1);
    expect(at).toBeGreaterThan(indexOf(chains, JwtMiddleware));
    return chains[at].routes;
}

describe('Workspace card wiring in coreapi', () => {
    it('workspace: the views, task link and task reads of both controllers, after the sign-in', () => {
        expect(boundAfterSignIn(new WorkspaceModule())).toEqual([WorkspaceController, SidenavController]);
    });

    it('individual: every task route and the fact task read, after the sign-in', () => {
        expect(boundAfterSignIn(new IndividualModule())).toEqual([TaskController, { path: 'fact/facttask', method: RequestMethod.GET }]);
    });

    it('bundle creation: the task document links and reads, after the sign-in', () => {
        expect(boundAfterSignIn(new BundleCreationModule())).toEqual([AssignController]);
    });

    it('navigation: the fact and file task reads, after the sign-in', () => {
        expect(boundAfterSignIn(new NavigationModule())).toEqual([NavigationController]);
    });

    it('team setup: switching the UI mode, after the sign-in', () => {
        expect(boundAfterSignIn(new TeamSetupModule())).toEqual([{ path: 'team-setup/uimode', method: RequestMethod.POST }]);
    });

    it('every route of the table is served by a controller the middleware is bound to', () => {
        const prefixes = ['workspace/', 'sidenav/', 'task/', 'fact/facttask', 'assign/', 'navigation/', 'team-setup/uimode'];
        for (const r of WORKSPACE_CORE_ROUTES) expect(prefixes.some((p) => r.path.toLowerCase().startsWith(p))).toBe(true);
    });
});
