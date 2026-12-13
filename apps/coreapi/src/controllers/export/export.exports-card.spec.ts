import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { ADMIN, bearer, CASE_A, CASE_ADMIN, CASE_B, caseObjectWorld, jwtConfig, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { EXP, EXP_DENIED } from '@app/global/utility/module-permission/exports-keys';
import { BundleCreationModule } from '../../modules/bundle/bundle-creation.module';
import { ExportService } from '../../services/export/export.service';
import { ExportController } from './export.controller';
import { EXPORT_OUTPUT_OWNER_SQL } from './export-output-access';

/*
 * Exports and outputs card (front-end plan 2026-12-13-exports-and-outputs-card, owner D1/D6 (a); finding X2): the
 * export history routes. getexportdata asks Open Outputs; deleteexport asks Delete outputs in the stored export's case
 * and deletes only the caller's own (public.et_export_delete_file deletes by id alone); clearall asks Delete all
 * outputs and Delete outputs. Harness: BundleCreationModule's JwtMiddleware wiring, the real controller and service,
 * main.ts' global pipe and filter; Redis and the database are stand-ins. COLLEAGUE: a second active member of CASE_A.
 */
const COLLEAGUE = CASE_ADMIN;
const team: Record<string, string[]> = { [MEMBER]: [CASE_A], [COLLEAGUE]: [CASE_A], [STRANGER]: [CASE_B] };
const isMember = (u: string, c: string) => (team[u] ?? []).includes(c);

const EXP_M = 'e0000000-0000-4000-8000-0000000000a1'; // MEMBER's export of CASE_A
const EXP_C = 'e0000000-0000-4000-8000-0000000000a2'; // COLLEAGUE's export of CASE_A
const EXP_B = 'e0000000-0000-4000-8000-0000000000b1'; // STRANGER's export of CASE_B
const ED_M = 'ed000000-0000-4000-8000-0000000000a1';
const ED_C = 'ed000000-0000-4000-8000-0000000000a2';
const ED_B = 'ed000000-0000-4000-8000-0000000000b1';
const UNKNOWN = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const exportsTable = [
    { id: EXP_M, c: CASE_A, creator: MEMBER, details: [ED_M] },
    { id: EXP_C, c: CASE_A, creator: COLLEAGUE, details: [ED_C] },
    { id: EXP_B, c: CASE_B, creator: STRANGER, details: [ED_B] },
];

const keysOff = new Set<string>(); // `${user}|${case}|${key}`
const reads = { down: false };
const world = caseObjectWorld({});
const rowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
    if (reads.down) return { success: false, error: 'db down' };
    if (sql === EXPORT_OUTPUT_OWNER_SQL) {
        const [u, cType, nExportid, nEDid] = p;
        const found = cType === 'S'
            ? exportsTable.filter((e) => e.id === nExportid)
            : exportsTable.filter((e) => e.details.includes(nEDid));
        return { success: true, data: found.map((e) => ({ nCaseid: e.c, nUserid: e.creator, bAdmin: u === ADMIN })) };
    }
    if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: isMember(p[1], p[0]) }] };
    if (sql === CASE_KEY_SQL) {
        const [c, u, k] = p;
        return { success: true, data: [{ ok: u === ADMIN || !keysOff.has(`${u}|${c}|${k}`) }] };
    }
    return { success: false, error: 'unexpected SQL' };
});
const executeRef = jest.fn(async (fn: string) => ({ success: true, data: [fn === 'export_grid' ? [] : [{ msg: 1, value: 'Deleted' }]] }));
const db = { rowQuery, executeRef };

@Module({
    controllers: [ExportController],
    providers: [
        ExportService,
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (BundleCreationModule.prototype as any).configure.call(this, consumer);
    }
}

describe('coreapi export history: the Exports and outputs keys, and deleteexport deletes only your own (X2)', () => {
    let app: INestApplication;
    const http = () => request(app.getHttpServer());
    const off = (user: string, c: string, key: string) => keysOff.add(`${user}|${c}|${key}`);
    const body = (res: request.Response) => JSON.parse(res.body.detailedError ?? '{}');
    const refusedWith = (res: request.Response, key: string, what: string) => {
        const sentence = EXP_DENIED[key as keyof typeof EXP_DENIED];
        expect({ what, status: res.status, body: body(res) })
            .toEqual({ what, status: 403, body: { msg: -1, value: sentence, message: sentence, cCode: 'permission_denied', cKey: key } });
    };
    const spCalls = (fn: string) => executeRef.mock.calls.filter(([name]) => name === fn).length;
    const del = (user: string, b: Record<string, unknown>) => http().post('/export/deleteexport').set(bearer(user)).send(b);

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        app.useGlobalFilters(new HttpErrorFilter());
        await app.init();
    });

    afterAll(async () => {
        await app?.close();
        jest.restoreAllMocks();
    });

    beforeEach(() => jest.clearAllMocks());
    afterEach(() => {
        keysOff.clear();
        reads.down = false;
    });

    it('getexportdata asks Open Outputs in the case it names', async () => {
        off(MEMBER, CASE_A, EXP.OPEN);
        refusedWith(await http().get('/export/getexportdata').query({ nCaseid: CASE_A }).set(bearer(MEMBER)), EXP.OPEN, 'grid');
        expect(spCalls('export_grid')).toBe(0);
        expect((await http().get('/export/getexportdata').query({ nCaseid: CASE_A }).set(bearer(COLLEAGUE))).status).toBe(200);
        expect(spCalls('export_grid')).toBe(1);
    });

    it("deleteexport (X2): another case's output is 404 and another member's 403, whatever case the body names; nothing deleted", async () => {
        for (const [b, status] of [
            [{ nCaseid: CASE_A, cType: 'S', nExportid: EXP_B }, 404],
            [{ nCaseid: CASE_A, cType: 'D', nEDid: ED_B }, 404],
            [{ nCaseid: CASE_A, cType: 'S', nExportid: EXP_C }, 403],
            [{ nCaseid: CASE_A, cType: 'D', nEDid: ED_C }, 403],
        ] as const) {
            const res = await del(MEMBER, b);
            expect({ b, status: res.status }).toEqual({ b, status });
            expect(body(res)).toEqual(status === 404
                ? { msg: -1, value: 'This output is not in this case.' }
                : { msg: -1, value: 'You can only delete outputs you made.' });
        }
        // A stranger naming their own case and an output of CASE_A: still not found in their case.
        expect((await del(STRANGER, { nCaseid: CASE_B, cType: 'S', nExportid: EXP_M })).status).toBe(404);
        expect(spCalls('export_delete_file')).toBe(0);
    });

    it('deleteexport: the creator deletes their own export or one of its files; an id that names nothing is left to the SP', async () => {
        expect((await del(MEMBER, { nCaseid: CASE_A, cType: 'S', nExportid: EXP_M })).status).toBe(201);
        expect((await del(MEMBER, { nCaseid: CASE_A, cType: 'D', nEDid: ED_M })).status).toBe(201);
        expect((await del(MEMBER, { nCaseid: CASE_A, cType: 'S', nExportid: UNKNOWN })).status).toBe(201);
        expect(spCalls('export_delete_file')).toBe(3);
    });

    it("a global admin deletes anyone's output of the case named (not another case's)", async () => {
        expect((await del(ADMIN, { nCaseid: CASE_A, cType: 'S', nExportid: EXP_C })).status).toBe(201);
        expect((await del(ADMIN, { nCaseid: CASE_B, cType: 'S', nExportid: EXP_C })).status).toBe(404);
        expect(spCalls('export_delete_file')).toBe(1);
    });

    it("deleteexport asks Delete outputs in the stored export's case", async () => {
        off(MEMBER, CASE_A, EXP.DELETE);
        refusedWith(await del(MEMBER, { nCaseid: CASE_A, cType: 'S', nExportid: EXP_M }), EXP.DELETE, 'delete');
        expect(spCalls('export_delete_file')).toBe(0);
    });

    it('clearall asks Delete all outputs and Delete outputs (D6 a)', async () => {
        const clear = (user: string) => http().post('/export/clearall').set(bearer(user)).send({ nCaseid: CASE_A });
        off(MEMBER, CASE_A, EXP.DELETE_ALL);
        refusedWith(await clear(MEMBER), EXP.DELETE_ALL, 'clear all');
        keysOff.clear();
        off(MEMBER, CASE_A, EXP.DELETE);
        refusedWith(await clear(MEMBER), EXP.DELETE, 'clear all, delete off');
        expect(spCalls('export_clear_all_exports')).toBe(0);
        keysOff.clear();
        expect((await clear(MEMBER)).status).toBe(201);
        expect(spCalls('export_clear_all_exports')).toBe(1);
    });

    it('a read that fails is 503 and nothing is listed or deleted', async () => {
        reads.down = true;
        expect((await http().get('/export/getexportdata').query({ nCaseid: CASE_A }).set(bearer(MEMBER))).status).toBe(503);
        expect((await del(MEMBER, { nCaseid: CASE_A, cType: 'S', nExportid: EXP_M })).status).toBe(503);
        expect((await http().post('/export/clearall').set(bearer(MEMBER)).send({ nCaseid: CASE_A })).status).toBe(503);
        expect(executeRef).not.toHaveBeenCalled();
    });

    it("a person with no active team row in the case keeps today's rule (not asked)", async () => {
        off(STRANGER, CASE_A, EXP.OPEN);
        expect((await http().get('/export/getexportdata').query({ nCaseid: CASE_A }).set(bearer(STRANGER))).status).toBe(200);
    });
});
