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
import { FACT_CREATE_TARGET_SQL } from '@app/permissions';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectRows, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { IndividualModule } from '../../modules/individual/individual.module';
import { UtilityService } from '../../services/utility/utility.service';
import { WeblinkService } from '../../services/weblink/weblink.service';
import { WeblinkController } from './weblink.controller';

/*
 * POST /weblink/insertweb hands the body to public.et_web_insert, which stores a web link (WebMaster, WebDetail,
 * Annotations) on the document nBDid under that document's case, shares it with the jUsers it is given (WMShared) and
 * answers the notifications coreapi then sends. Nothing checked who may add to that case. Harness: IndividualModule's
 * own wiring (JwtMiddleware on WeblinkController), the real controller and service, main.ts' pipe and filter; only
 * Redis, the database, the notification sender and the access-limit gate are stand-ins. Rule: the fact create rule
 * (FACT_CREATE_TARGET_SQL via assertCanCreateFact, the neighbour that adds a mark to a document): a platform admin or
 * an active member of the document's case; then the access limit.
 */

const D_A = 'f0000000-0000-4000-8000-00000000000a'; // a document of CASE_A
const D_B = 'f0000000-0000-4000-8000-00000000000b'; // a document of CASE_B
const D_UNKNOWN = 'f0000000-0000-4000-8000-00000000000f';
const DOCS: Record<string, string> = { [D_A]: CASE_A, [D_B]: CASE_B };

const world = caseObjectWorld({});
const factTargets: any[] = [];
const rowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
    if (sql !== FACT_CREATE_TARGET_SQL) return world.rowQuery(sql, p);
    factTargets.push(p);
    const [nCaseid, user, nBDid] = p;
    const resolved = nCaseid ?? DOCS[nBDid] ?? null;
    const member = resolved ? caseObjectRows({}, 'case', user, [resolved])[0] : null;
    if (failLookup) { failLookup = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    return {
        success: true,
        data: [{ nCaseid: resolved, bCase: resolved === CASE_A || resolved === CASE_B, bMember: !!member?.bMember, bDocInCase: !nBDid || DOCS[nBDid] === resolved, bSessionInCase: true }],
    };
});
let failLookup = false;
const db = { rowQuery, executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, nWebid: 'web-1', jNotify: [{ nUserid: MEMBER }] }]] })) };
const utility = { sendNotification: jest.fn() };

@Module({
    controllers: [WeblinkController],
    providers: [
        WeblinkService,
        { provide: UtilityService, useValue: utility },
        { provide: HttpService, useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { log: jest.fn() } }, // LogInterceptor on weblink/getweblinklist
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (IndividualModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to add web links to this case' };
const web = (nBDid: unknown, extra: Record<string, unknown> = {}) => ({
    nBDid, cUrl: 'https://example.org/a', cTitle: 'A', cNote: 'n', cFavicon: '', jAn: '[]', jUsers: '[]', cType: 'S',
    cImg: '', jLinktype: '{}', jOT: '[]', ...extra,
});

describe('POST /weblink/insertweb: only an active member of the document\'s case (or a platform admin) adds a web link', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const insert = (user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post('/weblink/insertweb').set(bearer(user)).send(body);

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
        factTargets.length = 0;
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('refuses a member of another case, an inactive team row and an unknown document: 403, nothing stored or sent', async () => {
        for (const [user, nBDid] of [[STRANGER, D_A], [INACTIVE, D_A], [MEMBER, D_B], [MEMBER, D_UNKNOWN]]) {
            const res = await insert(user, web(nBDid));
            expect({ user, nBDid, status: res.status }).toEqual({ user, nBDid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(utility.sendNotification).not.toHaveBeenCalled();
    });

    it('stores the link for an active member of the document\'s case, with the same SP arguments as before', async () => {
        const res = await insert(MEMBER, web(D_A));
        expect(res.status).toBe(201);
        expect(res.body).toEqual({ msg: 1, value: 'Weblink inserted successfully', nWebid: 'web-1' });
        expect(db.executeRef.mock.calls).toEqual([['web_insert', { ...web(D_A), nMasterid: MEMBER }]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an ended member with the access-limit 403 and stores nothing', async () => {
        const res = await insert(ENDED, web(D_A));
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('stores the link for a platform admin on any case\'s document, without asking the access-limit gate', async () => {
        for (const nBDid of [D_A, D_B]) expect((await insert(ADMIN, web(nBDid))).status).toBe(201);
        expect(db.executeRef).toHaveBeenCalledTimes(2);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed or missing document id, and looks nothing up', async () => {
        for (const nBDid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null, '']) {
            const res = await insert(MEMBER, web(nBDid));
            expect({ nBDid, status: res.status }).toEqual({ nBDid, status: 400 });
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(factTargets).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and stores nothing', async () => {
        failLookup = true;
        const res = await insert(MEMBER, web(D_A));
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever user id the body carries', async () => {
        expect((await insert(STRANGER, web(D_A, { nMasterid: MEMBER }))).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect((await insert(MEMBER, web(D_A, { nMasterid: STRANGER }))).status).toBe(201);
        expect(db.executeRef.mock.calls[0][1]).toEqual({ ...web(D_A), nMasterid: MEMBER });
        expect(factTargets.map((p) => p[1])).toEqual([STRANGER, MEMBER]);
    });
});
