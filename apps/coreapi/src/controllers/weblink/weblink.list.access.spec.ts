import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { HttpService } from '@nestjs/axios';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { IndividualModule } from '../../modules/individual/individual.module';
import { UtilityService } from '../../services/utility/utility.service';
import { WeblinkService } from '../../services/weblink/weblink.service';
import { WeblinkController } from './weblink.controller';

/*
 * GET /weblink/getweblinklist hands jWebids (a JSON array of web link ids) to public.et_web_link_list, which answers
 * each link's URL, title, note and image and the people it is shared with, by id alone, in whatever case it is (its
 * author-or-recipient filter is commented out); its LogInterceptor then writes an event-log row. The handler's
 * try/catch answered any error as 200 `[{msg: -1}]`. Harness: IndividualModule's own wiring (JwtMiddleware on
 * WeblinkController), the real controller, service and LogInterceptor, main.ts' pipe and filter; Redis, the database,
 * the event log and the access-limit gate are stand-ins. Rule: a platform admin or an active member of every link's
 * case (WebMaster.nCaseid); a refused request runs no SP and writes no log row.
 */

const W_A1 = 'a0000000-0000-4000-8000-0000000000a1';
const W_A2 = 'a0000000-0000-4000-8000-0000000000a2';
const W_B = 'a0000000-0000-4000-8000-0000000000b1';
const W_UNKNOWN = 'a0000000-0000-4000-8000-0000000000ff';

const world = caseObjectWorld({ webLink: { [W_A1]: CASE_A, [W_A2]: CASE_A, [W_B]: CASE_B } });
const LINKS = [[{ nWebid: W_A1, cUrl: 'https://example.org/a', cTitle: 'A' }], [{ nWebid: W_A1, nUserid: MEMBER }]];
const db = { rowQuery: world.rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: LINKS })) };
const eventLog = { insertLog: jest.fn(async (..._args: any[]) => undefined) };

@Module({
    controllers: [WeblinkController],
    providers: [
        WeblinkService,
        { provide: UtilityService, useValue: {} },
        { provide: HttpService, useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: eventLog }, // the route's own LogInterceptor
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (IndividualModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to read these web links' };
const REQUIRED = { msg: -1, value: 'Web link ids are required' };

describe('GET /weblink/getweblinklist: only an active member of every link\'s case (or a platform admin) reads it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const list = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/weblink/getweblinklist').query(query).set(bearer(user));
    const ids = (value: unknown) => ({ jWebids: JSON.stringify(value) });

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

    it('refuses a member of another case, an inactive team row and an unknown link: 403 (not 200), no SP, no log row', async () => {
        for (const [user, value] of [[STRANGER, [W_A1]], [INACTIVE, [W_A1]], [MEMBER, [W_B]], [MEMBER, [W_UNKNOWN]]] as const) {
            const res = await list(user, ids(value));
            expect({ user, value, status: res.status }).toEqual({ user, value, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('one foreign link in the list refuses the whole request', async () => {
        expect((await list(MEMBER, ids([W_A1, W_A2, W_B]))).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('serves an active member of the links\' case, with the same SP arguments and log row as before', async () => {
        const res = await list(MEMBER, ids([W_A1, W_A2]));
        expect(res.status).toBe(200);
        expect(res.body).toEqual(LINKS);
        expect(db.executeRef.mock.calls).toEqual([['web_link_list', { jWebids: JSON.stringify([W_A1, W_A2]), nMasterid: MEMBER, ref: 2 }]]);
        expect(world.lookups()).toEqual([['webLink', MEMBER, [W_A1, W_A2]]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        await new Promise((resolve) => setImmediate(resolve));
        expect(eventLog.insertLog).toHaveBeenCalledTimes(1);
    });

    it('an empty list names no link: the SP answers it as before, nothing looked up', async () => {
        expect((await list(MEMBER, ids([]))).status).toBe(200);
        expect(world.lookups()).toEqual([]);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
    });

    it('refuses an ended member with the access-limit 403: no SP, no log row', async () => {
        const res = await list(ENDED, ids([W_A1]));
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('serves a platform admin for links of any case, the access limit not asked', async () => {
        expect((await list(ADMIN, ids([W_A1, W_B]))).status).toBe(200);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed list (one JSON string included: the SP cannot read it) and looks nothing up', async () => {
        for (const jWebids of ['not json', JSON.stringify(W_A1), '{}', JSON.stringify([W_A1, 'x']), JSON.stringify([1])]) {
            const res = await list(MEMBER, { jWebids });
            expect({ jWebids, status: res.status }).toEqual({ jWebids, status: 400 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REQUIRED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('a failed look-up is a 500 with no database text: no SP, no log row', async () => {
        world.failNext();
        const res = await list(MEMBER, ids([W_A1]));
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await list(STRANGER, { ...ids([W_A1]), nMasterid: MEMBER })).status).toBe(403);
        expect((await list(MEMBER, { ...ids([W_A1]), nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['web_link_list', { jWebids: JSON.stringify([W_A1]), nMasterid: MEMBER, ref: 2 }]]);
    });
});
