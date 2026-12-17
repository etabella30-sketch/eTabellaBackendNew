import { RequestMethod } from '@nestjs/common';
import { METHOD_METADATA, PATH_METADATA } from '@nestjs/common/constants';
import { CaseOverviewModule } from './case-overview.module';
import { CaseOverviewController } from '../../controllers/case-overview/case-overview.controller';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { isCaseAccessExempt } from '@app/global/case-access';

function recordConsumer() {
    const chains: { middleware: unknown[]; exclude: unknown[]; routes: unknown[] }[] = [];
    const consumer: any = {
        apply: (...middleware: unknown[]) => {
            const chain = { middleware, exclude: [] as unknown[], routes: [] as unknown[] };
            chains.push(chain);
            const proxy = {
                exclude: (...routes: unknown[]) => { chain.exclude.push(...routes); return proxy; },
                forRoutes: (...routes: unknown[]) => { chain.routes.push(...routes); return consumer; },
            };
            return proxy;
        },
    };
    return { consumer, chains };
}

function controllerRoutes() {
    const proto = CaseOverviewController.prototype as any;
    return Object.getOwnPropertyNames(proto)
        .filter((name) => name !== 'constructor' && Reflect.hasMetadata(PATH_METADATA, proto[name]))
        .map((name) => ({
            path: `case-overview/${Reflect.getMetadata(PATH_METADATA, proto[name])}`,
            method: Reflect.getMetadata(METHOD_METADATA, proto[name]) as RequestMethod,
        }));
}

describe('CaseOverviewModule middleware wiring', () => {
    const { consumer, chains } = recordConsumer();
    new CaseOverviewModule().configure(consumer);

    it('signs in on the whole controller with no exceptions', () => {
        expect(chains).toEqual([{ middleware: [JwtMiddleware], exclude: [], routes: [CaseOverviewController] }]);
    });

    it('serves the summary, the three key date routes (Task 5) and the recent changes (Task 6)', () => {
        expect(controllerRoutes()).toEqual([
            { path: 'case-overview/summary', method: RequestMethod.GET },
            { path: 'case-overview/keydates', method: RequestMethod.GET },
            { path: 'case-overview/keydate', method: RequestMethod.POST },
            { path: 'case-overview/keydate/remove', method: RequestMethod.POST },
            { path: 'case-overview/changes', method: RequestMethod.GET },
        ]);
    });

    it('is not exempt from the per-case access gate', () => {
        for (const r of controllerRoutes()) expect(isCaseAccessExempt(`/${r.path}`)).toBe(false);
    });
});
