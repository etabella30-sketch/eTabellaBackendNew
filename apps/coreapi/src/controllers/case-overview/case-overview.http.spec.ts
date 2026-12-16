import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { CALLER_TEAMS_SQL, CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { CaseOverviewController } from './case-overview.controller';
import { CASE_ACCESS_ENDED_SQL, CaseOverviewService } from '../../services/case-overview/case-overview.service';
import { CASE_TEAMS_SQL } from '../../services/team/team-case-scope';

// A real Nest HTTP app wired like CaseOverviewModule (JwtMiddleware on the controller) with main.ts's global
// ValidationPipe + HttpErrorFilter; only the database, Redis and config are mocked. The scope (bSuper, jTeams) must
// come from the token alone: a request that names it is refused, and nMasterid is the token's user.

const SECRET = 'case-overview-secret';
const SUPER = '11111111-1111-4111-8111-111111111111';
const ADMIN = '22222222-2222-4222-8222-222222222222';
const MEMBER = '33333333-3333-4333-8333-333333333333';
const CASE = '44444444-4444-4444-8444-444444444444';
const TEAM_A = 'aaaaaaaa-0000-4000-8000-00000000000a';
const TEAM_B = 'bbbbbbbb-0000-4000-8000-00000000000b';

const summary = {
    documents: { total: 0, pdf: 0, other: 0, bytes: 0, addedToday: 0, failed: 0 },
    pagination: { pdf: 0, paginated: 0, notPaginated: 0, noTab: 0 },
    realtime: { sessions: 0, published: 0, drafts: 0, live: 0, lastStart: null },
    people: { signedInWeek: 0 },
    work: [{ nTeamid: TEAM_A, facts: 1 }, { nTeamid: TEAM_B, facts: 2 }],
};
const db = {
    executeRef: jest.fn(async (_name: string, _params: any) => ({ success: true, data: [[{ jSummary: summary }]] })),
    rowQuery: jest.fn(async (sql: string, params: any[]) => {
        if (sql === CASE_TEAMS_SQL) return { success: true, data: [{ nTeamid: TEAM_A }, { nTeamid: TEAM_B }] };
        if (params?.[2] === CASE_ADMIN_ROLE_ID) return { success: true, data: params[1] === ADMIN ? [{ '?column?': 1 }] : [] };
        if (sql === CALLER_TEAMS_SQL) return { success: true, data: params[1] === ADMIN || params[1] === MEMBER ? [{ nTeamid: TEAM_A }] : [] };
        if (sql === CASE_ACCESS_ENDED_SQL) return { success: true, data: [{ bEnded: false }] };
        return { success: false, error: 'unexpected SQL' };
    }),
};
const rds = {
    getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify({ id: 'browser-1', a: key === `user/${SUPER}` }))),
    deleteValue: jest.fn(),
};

@Module({
    controllers: [CaseOverviewController],
    providers: [
        CaseOverviewService,
        { provide: DbService, useValue: db },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
    ],
})
class ProbeModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer.apply(JwtMiddleware).forRoutes(CaseOverviewController);
    }
}

const tokenOf = (userId: string) => jwt.sign({ userId, broweserId: 'browser-1' }, SECRET);

describe('GET case-overview/summary (HTTP)', () => {
    let app: INestApplication;

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [ProbeModule] }).compile();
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
        db.executeRef.mockClear();
        db.rowQuery.mockClear();
    });

    const get = (userId: string, qs: string) =>
        request(app.getHttpServer()).get(`/case-overview/summary?${qs}`).set('Authorization', `Bearer ${tokenOf(userId)}`);
    const base = `nCaseid=${CASE}&cDay=2026-12-16&cTz=Europe%2FLondon`;

    it('needs a signed-in user and reads nothing without one', async () => {
        await request(app.getHttpServer()).get(`/case-overview/summary?${base}`).expect(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('gives the super admin the whole case', async () => {
        const res = await get(SUPER, base).expect(200);
        expect(res.body.msg).toBe(1);
        expect(res.body.data.scope).toBe('case');
        expect(res.body.data.teamIds).toEqual([TEAM_A, TEAM_B]);
        expect(db.executeRef).toHaveBeenCalledWith('case_overview_summary',
            { nCaseid: CASE, bSuper: true, jTeams: [], cDay: '2026-12-16', cTz: 'Europe/London' });
    });

    it('gives a Case Admin their own team only', async () => {
        const res = await get(ADMIN, base).expect(200);
        expect(res.body.data).toMatchObject({ scope: 'team', teamIds: [TEAM_A], work: [{ nTeamid: TEAM_A, facts: 1 }] });
        expect(db.executeRef.mock.calls[0][1]).toMatchObject({ bSuper: false, jTeams: [TEAM_A] });
    });

    it('never takes the scope from the request', async () => {
        await get(ADMIN, `${base}&bSuper=true`).expect(400);
        await get(ADMIN, `${base}&jTeams=${TEAM_B}`).expect(400);
        await get(ADMIN, `${base}&scope=case`).expect(400);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token\'s user, not an nMasterid the request names', async () => {
        await get(MEMBER, `${base}&nMasterid=${ADMIN}`).expect(403);
        expect(db.rowQuery).toHaveBeenCalledWith(expect.any(String), [CASE, MEMBER, CASE_ADMIN_ROLE_ID]);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('refuses a broken day or zone before reading anything', async () => {
        await get(SUPER, `nCaseid=${CASE}&cDay=16-12-2026&cTz=UTC`).expect(400);
        await get(SUPER, `nCaseid=${CASE}&cDay=2026-12-16`).expect(400);
        await get(SUPER, `nCaseid=${CASE}&cDay=2026-12-16&cTz=Mars%2FOlympus`).expect(400);
        await get(SUPER, `nCaseid=nope&cDay=2026-12-16&cTz=UTC`).expect(400);
        expect(db.executeRef).not.toHaveBeenCalled();
    });
});
