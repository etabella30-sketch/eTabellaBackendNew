import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { BundleCreationModule } from '../../modules/bundle/bundle-creation.module';
import { ExportService } from '../../services/export/export.service';
import { ExportController } from './export.controller';

/*
 * GET /export/getfiledata hands jFolders and jFiles (Postgres array literals, `{id,id}`) to public.et_export_files,
 * which lists the documents named and every document under the folders named (and their sub-folders), by id alone, in
 * whatever case they are (Part A: a member of another case got four rows). Harness: BundleCreationModule's
 * JwtMiddleware wiring, the real controller and service, main.ts' global pipe and filter; Redis, the database and the
 * access-limit gate are stand-ins. Rule: platform admin, or active member of the case of every folder and document.
 */

const D_A = 'd0000000-0000-4000-8000-0000000000a1';
const D_B = 'd0000000-0000-4000-8000-0000000000b1';
const F_A = 'f0000000-0000-4000-8000-0000000000a1';
const F_B = 'f0000000-0000-4000-8000-0000000000b1';

const world = caseObjectWorld({ document: { [D_A]: CASE_A, [D_B]: CASE_B }, folder: { [F_A]: CASE_A, [F_B]: CASE_B } });
const ROWS = [{ nBundledetailid: D_A, cFilename: 'a.pdf', cTab: '1', cPage: '1', cExhibitno: null, sorted_tab: [1], cFiletype: 'pdf' }];
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async () => ({ success: true, data: [ROWS] })) };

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

const REFUSED = { msg: -1, value: 'You are not permitted to read these documents' };
const REQUIRED = { msg: -1, value: 'Folder and document ids are required' };

describe('GET /export/getfiledata: only an active member of every folder\'s and document\'s case (or a platform admin) reads it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const files = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/export/getfiledata').query(query).set(bearer(user));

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

    beforeEach(() => {
        jest.clearAllMocks();
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('refuses a member of another case and an inactive team row, by folder or by document: 403, the SP not called', async () => {
        for (const [user, query] of [
            [STRANGER, { jFolders: `{${F_A}}` }], [INACTIVE, { jFiles: `{${D_A}}` }],
            [MEMBER, { jFolders: `{${F_B}}` }], [MEMBER, { jFiles: `{${D_B}}` }],
        ] as const) {
            const res = await files(user, query);
            expect({ user, query, status: res.status }).toEqual({ user, query, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('one foreign folder or document refuses the whole request', async () => {
        expect((await files(MEMBER, { jFolders: `{${F_A}}`, jFiles: `{${D_A},${D_B}}` })).status).toBe(403);
        expect((await files(MEMBER, { jFolders: `{${F_A},${F_B}}`, jFiles: `{${D_A}}` })).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves an active member of the case, with the same SP arguments as before', async () => {
        const query = { jFolders: `{${F_A}}`, jFiles: `{"${D_A}"}` };
        const res = await files(MEMBER, query);
        expect(res.status).toBe(200);
        expect(res.body).toEqual(ROWS);
        expect(db.executeRef.mock.calls).toEqual([['export_files', { ...query, nMasterid: MEMBER }]]);
        expect(world.lookups()).toEqual([['folder', MEMBER, [F_A]], ['document', MEMBER, [D_A]]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('nothing named (absent, empty, {}): the SP answers it as before, nothing looked up', async () => {
        for (const query of [{}, { jFolders: '', jFiles: '' }, { jFolders: '{}', jFiles: '{}' }]) {
            expect((await files(MEMBER, query)).status).toBe(200);
        }
        expect(world.lookups()).toEqual([]);
    });

    it('refuses an ended member with the access-limit 403 and runs no SP', async () => {
        const res = await files(ENDED, { jFiles: `{${D_A}}` });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves a platform admin in any case, the access limit not asked', async () => {
        expect((await files(ADMIN, { jFolders: `{${F_B}}`, jFiles: `{${D_A}}` })).status).toBe(200);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed list and looks nothing up', async () => {
        for (const query of [{ jFiles: D_A }, { jFiles: `[${D_A}]` }, { jFolders: '{NULL}' }, { jFolders: `{{${F_A}}}` }, { jFiles: `{${D_A},abc}` }]) {
            const res = await files(MEMBER, query);
            expect({ query, status: res.status }).toEqual({ query, status: 400 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REQUIRED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and runs no SP', async () => {
        world.failNext();
        const res = await files(MEMBER, { jFiles: `{${D_A}}` });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await files(STRANGER, { jFiles: `{${D_A}}`, nMasterid: MEMBER })).status).toBe(403);
        expect((await files(MEMBER, { jFiles: `{${D_A}}`, nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['export_files', { jFiles: `{${D_A}}`, nMasterid: MEMBER }]]);
    });
});
