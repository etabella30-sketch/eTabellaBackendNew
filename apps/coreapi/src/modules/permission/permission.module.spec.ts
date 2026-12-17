import { RequestMethod } from '@nestjs/common';
import { METHOD_METADATA, PATH_METADATA } from '@nestjs/common/constants';
import { PermissionModule } from './permission.module';
import { PermissionController } from '../../controllers/permission/permission.controller';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { CaseAdminMiddleware } from '@app/global/middleware/case.admin.middleware';
import { AdminMiddleware } from '@app/global/middleware/admin.middleware';
import {
    AccessPersonMiddleware, AccessPersonResetMiddleware, AccessReadMiddleware, AccessRoleBuilderMiddleware, AccessRoleResetMiddleware,
    AccessRoleSaveMiddleware, AccessTeamMiddleware,
} from './access-card.middleware';

/** Records what configure() applies, excludes and binds. */
function recordConsumer() {
    const chains: { middleware: any[]; exclude: any[]; routes: any[] }[] = [];
    const consumer: any = {
        apply: (...middleware: any[]) => {
            const chain = { middleware, exclude: [], routes: [] };
            chains.push(chain);
            const proxy = {
                exclude: (...routes: any[]) => { chain.exclude.push(...routes); return proxy; },
                forRoutes: (...routes: any[]) => { chain.routes.push(...routes); return consumer; },
            };
            return proxy;
        },
    };
    return { consumer, chains };
}

/** Every handler of PermissionController as { path: 'permission/<x>', method }. */
function controllerRoutes() {
    const proto = PermissionController.prototype as any;
    return Object.getOwnPropertyNames(proto)
        .filter((name) => name !== 'constructor' && Reflect.hasMetadata(PATH_METADATA, proto[name]))
        .map((name) => ({
            path: `permission/${Reflect.getMetadata(PATH_METADATA, proto[name])}`,
            method: Reflect.getMetadata(METHOD_METADATA, proto[name]) as RequestMethod,
        }));
}

const SWITCH_ROUTES = [
    { path: 'permission/enforcement', method: RequestMethod.GET },
    { path: 'permission/enforcement', method: RequestMethod.POST },
];

/** The global Roles & permissions page (owner decision D5, 2026-12-04): super admin only. */
const GLOBAL_ROLE_ROUTES = [
    { path: 'permission/globalroles', method: RequestMethod.GET },
    { path: 'permission/globalrole', method: RequestMethod.POST },
    { path: 'permission/globalrole/template', method: RequestMethod.POST },
    { path: 'permission/globalrole/apply-preview', method: RequestMethod.GET },
    { path: 'permission/globalrole/apply', method: RequestMethod.POST },
    { path: 'permission/userroles', method: RequestMethod.GET },
    { path: 'permission/userrole', method: RequestMethod.POST },
    // The role catalogue and the role save (2026-12-09, role creation flow).
    { path: 'permission/catalogue', method: RequestMethod.GET },
    { path: 'permission/globalrole/detail', method: RequestMethod.GET },
    { path: 'permission/globalroles/coverage', method: RequestMethod.GET },
    { path: 'permission/globalrole/save', method: RequestMethod.POST },
];

const SUPER_ADMIN_ROUTES = [...SWITCH_ROUTES, ...GLOBAL_ROLE_ROUTES];

/** The routes CaseAdminMiddleware covered before the case roles work (2026-12-04): they must stay covered. */
const CASE_ADMIN_ROUTES_BEFORE = [
    { path: 'permission/rolepermission', method: RequestMethod.GET },
    { path: 'permission/rolemodules', method: RequestMethod.GET },
    { path: 'permission/usermodules', method: RequestMethod.GET },
    { path: 'permission/userpermission', method: RequestMethod.GET },
    { path: 'permission/rolestatus', method: RequestMethod.POST },
    { path: 'permission/updatemodule', method: RequestMethod.POST },
    { path: 'permission/usermanage', method: RequestMethod.POST },
    { path: 'permission/updatequota', method: RequestMethod.POST },
    { path: 'permission/resetpermission', method: RequestMethod.POST },
];

describe('PermissionModule middleware wiring', () => {
    const { consumer, chains } = recordConsumer();
    new PermissionModule().configure(consumer);
    const [jwtChain, caseAdminChain, adminChain] = chains;
    const sameRoute = (a: { path: string; method: RequestMethod }) => (b: { path: string; method: RequestMethod }) =>
        a.path === b.path && a.method === b.method;
    /** Under CaseAdminMiddleware: bound to the whole controller and not excluded. */
    const caseAdminCovers = (r: { path: string; method: RequestMethod }) =>
        caseAdminChain.routes.includes(PermissionController) && !caseAdminChain.exclude.some(sameRoute(r));

    it('authenticates every permission route first', () => {
        expect(jwtChain.middleware).toEqual([JwtMiddleware]);
        expect(jwtChain.routes).toEqual([PermissionController]);
        expect(jwtChain.exclude).toEqual([]);
    });

    it('then requires case-admin rights on the controller, then super admin on the switch and the global role routes', () => {
        // Then the Roles and access card's chains (2026-12-11): see the describe below.
        expect(chains).toHaveLength(11);
        expect(caseAdminChain.middleware).toEqual([CaseAdminMiddleware]);
        expect(caseAdminChain.routes).toEqual([PermissionController]);
        expect(adminChain.middleware).toEqual([AdminMiddleware]);
        expect(adminChain.routes).toEqual(SUPER_ADMIN_ROUTES);
        expect(adminChain.exclude).toEqual([]);
    });

    it("exempts from case admin only the four GET reads of the caller's own permissions and the super-admin routes", () => {
        expect(caseAdminChain.exclude).toEqual([
            { path: 'permission/casepermission', method: RequestMethod.GET },
            { path: 'permission/permissionlist', method: RequestMethod.GET },
            // The caller's own admin scope (2026-12-11a): every signed-in user asks; the SQL keys on the token's nMasterid.
            { path: 'permission/myadmin', method: RequestMethod.GET },
            { path: 'permission/mycatalogue', method: RequestMethod.GET },
            ...SWITCH_ROUTES,
            ...GLOBAL_ROLE_ROUTES,
        ]);
        const routes = controllerRoutes();
        for (const ex of caseAdminChain.exclude) {
            expect(routes).toContainEqual(ex);
        }
    });

    it('keeps every route case admin covered before under case admin', () => {
        const routes = controllerRoutes();
        for (const r of CASE_ADMIN_ROUTES_BEFORE) {
            expect(routes).toContainEqual(r);
            expect(caseAdminCovers(r)).toBe(true);
        }
    });

    it('puts rolebuilder under case admin and the switch under super admin only', () => {
        const routes = controllerRoutes();
        const rolebuilder = { path: 'permission/rolebuilder', method: RequestMethod.POST };
        expect(routes).toContainEqual(rolebuilder);
        expect(caseAdminCovers(rolebuilder)).toBe(true);
        expect(adminChain.routes.some(sameRoute(rolebuilder))).toBe(false);
        for (const s of SWITCH_ROUTES) {
            expect(routes).toContainEqual(s);
            expect(caseAdminCovers(s)).toBe(false);
            expect(adminChain.routes.some(sameRoute(s))).toBe(true);
        }
    });

    it('puts every global role route under super admin only, never under case admin', () => {
        const routes = controllerRoutes();
        for (const g of GLOBAL_ROLE_ROUTES) {
            expect(routes).toContainEqual(g);
            expect(caseAdminCovers(g)).toBe(false);
            expect(adminChain.routes.some(sameRoute(g))).toBe(true);
        }
        // Exactly these eleven: a twelfth global role handler would have to be added to the list on purpose.
        expect(GLOBAL_ROLE_ROUTES).toHaveLength(11);
        expect(routes.filter((r) => /^permission\/(globalrole|userrole|catalogue)/.test(r.path))).toHaveLength(GLOBAL_ROLE_ROUTES.length);
    });

    it('puts the four case role routes (case role flow, 2026-12-10 and its reset, 2026-12-10b) under case admin of nCaseid, never in the super-admin chain', () => {
        const routes = controllerRoutes();
        const caseRoleRoutes = [
            { path: 'permission/caserole/detail', method: RequestMethod.GET },
            { path: 'permission/caseroles/coverage', method: RequestMethod.GET },
            // The catalogue the role pages of a case read (Roles and access card, 2026-12-11).
            { path: 'permission/caserole/catalogue', method: RequestMethod.GET },
            { path: 'permission/caserole/save', method: RequestMethod.POST },
            { path: 'permission/caserole/reset', method: RequestMethod.POST },
        ];
        for (const r of caseRoleRoutes) {
            expect(routes).toContainEqual(r);
            expect(caseAdminCovers(r)).toBe(true);
            expect(caseAdminChain.exclude.some(sameRoute(r))).toBe(false);
            expect(adminChain.routes.some(sameRoute(r))).toBe(false);
            expect(GLOBAL_ROLE_ROUTES.some(sameRoute(r))).toBe(false);
        }
        expect(routes.filter((r) => /^permission\/caseroles?\//.test(r.path))).toHaveLength(caseRoleRoutes.length);
    });

    it('puts the role change of one person in one case (POST permission/userrole) under super admin, not case admin', () => {
        // It carries an nCaseid, but the case admin of that case must not reach it: the global page is super admin only.
        const userrole = { path: 'permission/userrole', method: RequestMethod.POST };
        expect(controllerRoutes()).toContainEqual(userrole);
        expect(caseAdminCovers(userrole)).toBe(false);
        expect(adminChain.routes.some(sameRoute(userrole))).toBe(true);
    });

    it('leaves no route of the controller with JWT only, except the four reads of the caller\'s own permissions', () => {
        const jwtOnly = controllerRoutes().filter((r) => !caseAdminCovers(r) && !adminChain.routes.some(sameRoute(r)));
        expect(jwtOnly).toEqual(expect.arrayContaining([
            { path: 'permission/casepermission', method: RequestMethod.GET },
            { path: 'permission/permissionlist', method: RequestMethod.GET },
            { path: 'permission/myadmin', method: RequestMethod.GET },
            { path: 'permission/mycatalogue', method: RequestMethod.GET },
        ]));
        expect(jwtOnly).toHaveLength(4);
    });

    it('puts the four person / team routes of the new permissions (2026-12-10f) under case admin of nCaseid, never in the super-admin chain', () => {
        const routes = [
            { path: 'permission/usercatalogue', method: RequestMethod.GET },
            { path: 'permission/usercatalogueoverride', method: RequestMethod.POST },
            { path: 'permission/teamcatalogue', method: RequestMethod.GET },
            { path: 'permission/teamcatalogueoverride', method: RequestMethod.POST },
        ];
        for (const r of routes) {
            expect(controllerRoutes().some(sameRoute(r))).toBe(true);
            expect(jwtChain.routes).toEqual([PermissionController]);
            expect(caseAdminCovers(r)).toBe(true);
            expect(adminChain.routes.some(sameRoute(r))).toBe(false);
        }
    });

    it('gates every write route: super admin for the switch and the global roles, case admin for all the others', () => {
        const writes = controllerRoutes().filter((r) => r.method !== RequestMethod.GET);
        expect(writes.map((r) => r.path).sort()).toEqual([
            'permission/caserole/reset', 'permission/caserole/save', 'permission/enforcement', 'permission/globalrole','permission/globalrole/apply', 'permission/globalrole/save', 'permission/globalrole/template',
            'permission/resetpermission', 'permission/rolebuilder', 'permission/rolestatus',
            'permission/teamcatalogueoverride', 'permission/teamoverride', 'permission/updatemodule', 'permission/updatequota', 'permission/usercatalogueoverride', 'permission/usermanage',
            'permission/useroverride', 'permission/userrole',
        ]);
        for (const w of writes) {
            expect(w.method).toBe(RequestMethod.POST);
            const superAdminOnly = SUPER_ADMIN_ROUTES.some(sameRoute(w));
            expect(caseAdminCovers(w)).toBe(!superAdminOnly);
            expect(adminChain.routes.some(sameRoute(w))).toBe(superAdminOnly);
        }
    });

    it('uses only methods for which JwtMiddleware sets nMasterid from the token (GET, POST, PUT, DELETE)', () => {
        for (const r of controllerRoutes()) {
            expect([RequestMethod.GET, RequestMethod.POST, RequestMethod.PUT, RequestMethod.DELETE]).toContain(r.method);
        }
    });
});

describe('Roles and access card wiring (plan 2026-12-11-roles-and-access-card)', () => {
    const { consumer, chains } = recordConsumer();
    new PermissionModule().configure(consumer);
    const later = chains.slice(3);
    const post = (path: string) => ({ path: `permission/${path}`, method: RequestMethod.POST });
    const get = (path: string) => ({ path: `permission/${path}`, method: RequestMethod.GET });
    const routesOf = (mw: unknown) => later.filter((c) => c.middleware.includes(mw)).flatMap((c) => c.routes);

    it('runs every card check after CaseAdminMiddleware (they come after it in configure)', () => {
        expect(chains[1].middleware).toEqual([CaseAdminMiddleware]);
        for (const c of later) expect(c.exclude).toEqual([]);
    });

    it('makes the five routes no screen uses a super admin\'s alone', () => {
        expect(routesOf(AdminMiddleware)).toEqual([post('rolestatus'), get('userpermission'), post('usermanage'), post('updatequota'), post('updatemodule')]);
    });

    it.each([
        [AccessReadMiddleware, [get('rolepermission'), get('rolemodules'), get('caserole/detail'), get('caseroles/coverage'), get('caserole/catalogue'), get('usermodules'), get('usercatalogue'), get('teamcatalogue'), get('teammodules')]],
        [AccessRoleBuilderMiddleware, [post('rolebuilder')]],
        [AccessRoleSaveMiddleware, [post('caserole/save')]],
        [AccessRoleResetMiddleware, [post('caserole/reset')]],
        [AccessPersonMiddleware, [post('usercatalogueoverride'), post('useroverride')]],
        [AccessPersonResetMiddleware, [post('resetpermission')]],
        [AccessTeamMiddleware, [post('teamcatalogueoverride'), post('teamoverride')]],
    ])('binds %p to its routes', (mw, routes) => {
        expect(routesOf(mw)).toEqual(routes);
    });

    it('leaves no case-level route of the controller without a card check', () => {
        const checked = later.flatMap((c) => c.routes);
        const own = ['permission/casepermission', 'permission/permissionlist', 'permission/myadmin', 'permission/mycatalogue'];
        const caseLevel = controllerRoutes().filter((r) => !SUPER_ADMIN_ROUTES.some((s) => s.path === r.path && s.method === r.method) && !own.includes(r.path));
        for (const r of caseLevel) expect(checked).toContainEqual(r);
    });
});
