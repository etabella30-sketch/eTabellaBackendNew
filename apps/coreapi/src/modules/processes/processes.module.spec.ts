import { RequestMethod } from '@nestjs/common';
import { METHOD_METADATA, PATH_METADATA } from '@nestjs/common/constants';
import { ProcessesModule } from './processes.module';
import { ProcessesController } from '../../controllers/processes/processes.controller';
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
    const proto = ProcessesController.prototype as any;
    return Object.getOwnPropertyNames(proto)
        .filter((name) => name !== 'constructor' && Reflect.hasMetadata(PATH_METADATA, proto[name]))
        .map((name) => ({
            path: `processes/${Reflect.getMetadata(PATH_METADATA, proto[name])}`,
            method: Reflect.getMetadata(METHOD_METADATA, proto[name]) as RequestMethod,
        }));
}

describe('ProcessesModule middleware wiring', () => {
    const { consumer, chains } = recordConsumer();
    new ProcessesModule().configure(consumer);

    it('signs in on the whole controller with no exceptions', () => {
        expect(chains).toEqual([{ middleware: [JwtMiddleware], exclude: [], routes: [ProcessesController] }]);
    });

    it('serves exactly list, one, summary (GET) and cancel (POST)', () => {
        expect(controllerRoutes().sort((a, b) => a.path.localeCompare(b.path))).toEqual([
            { path: 'processes/cancel', method: RequestMethod.POST },
            { path: 'processes/list', method: RequestMethod.GET },
            { path: 'processes/one', method: RequestMethod.GET },
            { path: 'processes/summary', method: RequestMethod.GET },
        ]);
    });

    it('is not exempt from the per-case access gate', () => {
        for (const r of controllerRoutes()) expect(isCaseAccessExempt(`/${r.path}`)).toBe(false);
    });
});
