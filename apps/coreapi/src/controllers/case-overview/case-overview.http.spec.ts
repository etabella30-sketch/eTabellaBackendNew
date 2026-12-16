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
import { CALLER_TEAMS_SQL, CASE_ADMIN_ROLE_ID, OUTSIDE_CALLER_TEAMS_SQL } from '@app/permissions';
import { CaseOverviewController } from './case-overview.controller';
import {
    CASE_ACCESS_ENDED_SQL, CASE_ADMIN_ROW_SQL, CASE_ALLOWS_SQL, CASE_EXISTS_SQL, CaseOverviewService,
} from '../../services/case-overview/case-overview.service';
import { CASE_TEAMS_SQL } from '../../services/team/team-case-scope';

// A real Nest HTTP app wired like CaseOverviewModule (JwtMiddleware on the controller) with main.ts's global
// ValidationPipe + HttpErrorFilter; only the database, Redis and config are mocked. The scope (bSuper, jTeams) must
// come from the token alone: a request that names it is refused, and nMasterid is the token's user.

const SECRET = 'case-overview-secret';
const SUPER = '11111111-1111-4111-8111-111111111111';
/** Case Admin of CASE with Edit case details and View case on. */
const ADMIN = '22222222-2222-4222-8222-222222222222';
/** A member of CASE (not Case Admin) for whom both keys are on: still no key date writes (D2). */
const MEMBER = '33333333-3333-4333-8333-333333333333';
/** Case Admin of CASE with both keys off. */
const ADMIN_NO_KEY = '55555555-5555-4555-8555-555555555555';
/** Case Admin of CASE with Edit case details on but View case off (fix round 1 ruling: not allowed to edit). */
const ADMIN_NO_VIEW = '77777777-7777-4777-8777-777777777777';
/** Case Admin of CASE with View case on and Edit case details off: reads the Overview, edits nothing. */
const ADMIN_VIEW_ONLY = '99999999-9999-4999-8999-999999999999';
/** The keys on per person in CASE (et_my_case_allows); typed out to pin the key text. */
const KEYS_ON: Record<string, string[]> = {
    [ADMIN]: ['case.edit_case_details', 'case.view_case'],
    [MEMBER]: ['case.edit_case_details', 'case.view_case'],
    [ADMIN_NO_VIEW]: ['case.edit_case_details'],
    [ADMIN_VIEW_ONLY]: ['case.view_case'],
};
const CASE_ADMINS = [ADMIN, ADMIN_NO_KEY, ADMIN_NO_VIEW, ADMIN_VIEW_ONLY];
/** CaseViewMiddleware's 403 body (modules/case/case-card.middleware.ts), typed out to pin it. */
const VIEW_DENIED = { message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: 'case.view_case' };
const CASE = '44444444-4444-4444-8444-444444444444';
const UNKNOWN_CASE = '66666666-6666-4666-8666-666666666666';
const TEAM_A = 'aaaaaaaa-0000-4000-8000-00000000000a';
const TEAM_B = 'bbbbbbbb-0000-4000-8000-00000000000b';
/** KD1: a live key date of CASE; KD_OTHER: one of another case; KD_NEW: the id an add gets. */
const KD1 = 'd1d1d1d1-0000-4000-8000-0000000000d1';
const KD_OTHER = 'd2d2d2d2-0000-4000-8000-0000000000d2';
const KD_NEW = 'd3d3d3d3-0000-4000-8000-0000000000d3';
/** node-pg reads a `date` column as a Date at local midnight. */
const pgDate = (day: string) => {
    const [y, m, d] = day.split('-').map(Number);
    return new Date(y, m - 1, d);
};

const summary = {
    documents: { total: 0, pdf: 0, other: 0, bytes: 0, addedToday: 0, failed: 0 },
    pagination: { pdf: 0, paginated: 0, notPaginated: 0, noTab: 0 },
    realtime: { sessions: 0, published: 0, drafts: 0, live: 0, lastStart: null },
    people: {
        signedInWeek: 0, total: 3, roles: 1, overrides: 1,
        teams: [{ nTeamid: TEAM_A, people: 2 }, { nTeamid: TEAM_B, people: 1 }], sides: [{ cSide: 'C', people: 3 }],
    },
    work: [{ nTeamid: TEAM_A, facts: 1 }, { nTeamid: TEAM_B, facts: 2 }],
};
/** Recent changes (Task 6) as node-pg reads the cursor: OUTSIDER is on TEAM_B only, so not on ADMIN's team (A). */
const OUTSIDER = '88888888-8888-4888-8888-888888888888';
const CHANGES = [
    { cId: `people-import:${KD_NEW}`, dWhen: new Date('2026-12-16T10:40:00.000Z'), cText: 'Sam Admin added 3 people from Excel' },
    { cId: `person-permissions:${SUPER}:${OUTSIDER}:202612161030`, dWhen: new Date('2026-12-16T10:30:00.000Z'), cText: 'Sam Admin changed permissions for Out Sider' },
    { cId: `team-permissions:${SUPER}:${TEAM_B}:202612161020`, dWhen: new Date('2026-12-16T10:20:00.000Z'), cText: 'Sam Admin changed permissions for the team B' },
    { cId: `person-permissions:${SUPER}:${MEMBER}:202612161015`, dWhen: new Date('2026-12-16T10:15:00.000Z'), cText: 'Sam Admin changed permissions for Mem Ber' },
    { cId: `documents:${MEMBER}:2026-12-16`, dWhen: new Date('2026-12-16T10:10:00.000Z'), cText: 'Mem Ber added 2 documents' },
];
const db = {
    executeRef: jest.fn(async (name: string, params: any) => {
        if (name === 'case_overview_changes') return { success: true, data: [CHANGES] };
        // The key date functions (migration 2026-12-16b): only a live key date of the case named matches.
        const ours = params?.nCaseid === CASE && params?.nKeydateid === KD1;
        if (name === 'case_keydate_list') {
            return { success: true, data: [[{ nKeydateid: KD1, dDate: pgDate('2027-01-15'), cTitle: 'Expert reports', bDone: false }]] };
        }
        if (name === 'case_keydate_save') {
            const id = params.nKeydateid == null ? KD_NEW : ours ? KD1 : null;
            const row = { nKeydateid: id, nCaseid: params.nCaseid, dDate: pgDate(params.dDate), cTitle: params.cTitle, bDone: params.bDone };
            return { success: true, data: [id ? [row] : []] };
        }
        if (name === 'case_keydate_remove') return { success: true, data: [ours ? [{ nKeydateid: KD1 }] : []] };
        return { success: true, data: [[{ jSummary: summary }]] };
    }),
    rowQuery: jest.fn(async (sql: string, params: any[]) => {
        if (sql === CASE_TEAMS_SQL) return { success: true, data: [{ nTeamid: TEAM_A }, { nTeamid: TEAM_B }] };
        // Recognised by its SQL text (fix round 1): a role read that drifts from CASE_ADMIN_ROW_SQL is unexpected here.
        if (sql === CASE_ADMIN_ROW_SQL) {
            const admin = params[0] === CASE && params[2] === CASE_ADMIN_ROLE_ID && CASE_ADMINS.includes(params[1]);
            return { success: true, data: admin ? [{ '?column?': 1 }] : [] };
        }
        if (sql === CALLER_TEAMS_SQL) return { success: true, data: [ADMIN, MEMBER, ADMIN_VIEW_ONLY].includes(params[1]) ? [{ nTeamid: TEAM_A }] : [] };
        if (sql === CASE_ACCESS_ENDED_SQL) return { success: true, data: [{ bEnded: false }] };
        if (sql === CASE_ALLOWS_SQL) return { success: true, data: [{ ok: params[0] === CASE && (KEYS_ON[params[1]] ?? []).includes(params[2]) }] };
        if (sql === CASE_EXISTS_SQL) return { success: true, data: [{ bCase: params[0] === CASE }] };
        // ADMIN and MEMBER share TEAM_A; OUTSIDER is on TEAM_B only.
        if (sql === OUTSIDE_CALLER_TEAMS_SQL) {
            const ids = (params[2] as string[]).filter((id) => params[0] !== CASE || params[1] !== ADMIN || ![ADMIN, MEMBER].includes(id));
            return { success: true, data: ids.map((nUserid) => ({ nUserid })) };
        }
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

/** HttpErrorFilter's body carries the thrown body as JSON text in detailedError. */
const thrownBody = (res: request.Response) => JSON.parse(res.body.detailedError);

describe('GET case-overview/summary (HTTP)', () => {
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
            { nCaseid: CASE, nMasterid: SUPER, bSuper: true, jTeams: [], cDay: '2026-12-16', cTz: 'Europe/London' });
    });

    it('gives a Case Admin their own team only', async () => {
        const res = await get(ADMIN, base).expect(200);
        expect(res.body.data).toMatchObject({ scope: 'team', teamIds: [TEAM_A], work: [{ nTeamid: TEAM_A, facts: 1 }] });
        expect(db.executeRef.mock.calls[0][1]).toMatchObject({ nMasterid: ADMIN, bSuper: false, jTeams: [TEAM_A] });
        // Final review FI4: people per team of their own team only; per side as counts.
        expect(res.body.data.people.teams).toEqual([{ nTeamid: TEAM_A, people: 2 }]);
        expect(res.body.data.people.sides).toEqual([{ cSide: 'C', people: 3 }]);
        expect(JSON.stringify(res.body)).not.toContain(TEAM_B);
    });

    it('never takes the scope from the request', async () => {
        await get(ADMIN, `${base}&bSuper=true`).expect(400);
        await get(ADMIN, `${base}&jTeams=${TEAM_B}`).expect(400);
        await get(ADMIN, `${base}&scope=case`).expect(400);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token\'s user, not an nMasterid the request names', async () => {
        await get(MEMBER, `${base}&nMasterid=${ADMIN}`).expect(403);
        expect(db.rowQuery).toHaveBeenCalledWith(CASE_ADMIN_ROW_SQL, [CASE, MEMBER, CASE_ADMIN_ROLE_ID]);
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

describe('GET case-overview/changes (HTTP, Task 6)', () => {
    const get = (userId: string, qs: string) =>
        request(app.getHttpServer()).get(`/case-overview/changes?${qs}`).set('Authorization', `Bearer ${tokenOf(userId)}`);
    const base = `nCaseid=${CASE}`;
    const iso = (row: { cId: string; dWhen: Date; cText: string }) => ({ cId: row.cId, dWhen: row.dWhen.toISOString(), cText: row.cText });

    it('needs a signed-in user and reads nothing without one', async () => {
        await request(app.getHttpServer()).get(`/case-overview/changes?${base}`).expect(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('gives the super admin every row, newest first, with the default of 8 asked for', async () => {
        const res = await get(SUPER, base).expect(200);
        expect(res.body).toEqual({ msg: 1, data: CHANGES.map(iso) });
        expect(db.executeRef).toHaveBeenCalledWith('case_overview_changes', { nCaseid: CASE, nMasterid: SUPER, bSuper: true, jTeams: [], nLimit: 8 });
    });

    it('gives a Case Admin the Task 2 scope (their own team) and drops the rows of other teams, people outside and imports', async () => {
        const res = await get(ADMIN, `${base}&nLimit=20`).expect(200);
        expect(db.executeRef).toHaveBeenCalledWith('case_overview_changes', { nCaseid: CASE, nMasterid: ADMIN, bSuper: false, jTeams: [TEAM_A], nLimit: 20 });
        expect(res.body).toEqual({ msg: 1, data: [CHANGES[3], CHANGES[4]].map(iso) });
        expect(JSON.stringify(res.body)).not.toMatch(new RegExp(`${OUTSIDER}|${TEAM_B}|from Excel|team B`));
    });

    it('refuses a member: 403 with the Case Admin body, nothing read', async () => {
        const res = await get(MEMBER, base).expect(403);
        expect(thrownBody(res)).toEqual({ msg: -1, value: 'Case Admin rights required' });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('never takes the scope from the request, and checks the token\'s user', async () => {
        await get(ADMIN, `${base}&bSuper=true`).expect(400);
        await get(ADMIN, `${base}&jTeams=${TEAM_B}`).expect(400);
        await get(MEMBER, `${base}&nMasterid=${ADMIN}`).expect(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('nLimit must be a whole number from 1 to 50; no case or a broken one is 400', async () => {
        for (const n of ['0', '51', '-3', '2.5', 'abc', '1e3']) await get(SUPER, `${base}&nLimit=${n}`).expect(400);
        await get(SUPER, `${base}&nLimit=1&nLimit=2`).expect(400);
        await get(SUPER, '').expect(400);
        await get(SUPER, 'nCaseid=nope').expect(400);
        expect(db.executeRef).not.toHaveBeenCalled();
        await get(SUPER, `${base}&nLimit=50`).expect(200);
        expect(db.executeRef.mock.calls[0][1]).toMatchObject({ nLimit: 50 });
    });
});

describe('case-overview key date routes (HTTP)', () => {
    const asUser = (userId: string) => `Bearer ${tokenOf(userId)}`;
    const list = (userId: string) =>
        request(app.getHttpServer()).get(`/case-overview/keydates?nCaseid=${CASE}`).set('Authorization', asUser(userId));
    const post = (route: string, userId: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post(`/case-overview/${route}`).set('Authorization', asUser(userId)).send(body);
    const newDate = { nCaseid: CASE, nKeydateid: null, dDate: '2027-03-10', cTitle: '  Witness statements ', bDone: false };
    const editRefused = { msg: -1, value: 'You cannot edit key dates in this case' };

    it('needs a signed-in user for every key date route and reads nothing without one', async () => {
        await request(app.getHttpServer()).get(`/case-overview/keydates?nCaseid=${CASE}`).expect(403);
        await request(app.getHttpServer()).post('/case-overview/keydate').send(newDate).expect(403);
        await request(app.getHttpServer()).post('/case-overview/keydate/remove').send({ nCaseid: CASE, nKeydateid: KD1 }).expect(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('GET keydates gives the super admin and a Case Admin with View case the list, each date as YYYY-MM-DD', async () => {
        for (const user of [SUPER, ADMIN, ADMIN_VIEW_ONLY]) {
            const res = await list(user).expect(200);
            expect(res.body).toEqual({ msg: 1, data: [{ nKeydateid: KD1, dDate: '2027-01-15', cTitle: 'Expert reports', bDone: false }] });
        }
        expect(db.executeRef).toHaveBeenCalledWith('case_keydate_list', { nCaseid: CASE });
    });

    it('GET keydates refuses a member: 403 with the Case Admin body, nothing read', async () => {
        const res = await list(MEMBER).expect(403);
        expect(res.body.statusCode).toBe(403);
        expect(thrownBody(res)).toEqual({ msg: -1, value: 'Case Admin rights required' });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('POST keydate: the super admin adds one; the author is the token\'s user, never the body\'s nMasterid', async () => {
        const res = await post('keydate', SUPER, { ...newDate, nMasterid: ADMIN }).expect(201);
        expect(res.body).toEqual({ msg: 1, data: { nKeydateid: KD_NEW, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: false } });
        expect(db.executeRef).toHaveBeenCalledWith('case_keydate_save',
            { nCaseid: CASE, nKeydateid: null, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: false, nMasterid: SUPER });
    });

    it('POST keydate: a Case Admin with Edit case details and View case saves; without them, or a member with them, gets 403', async () => {
        const saved = await post('keydate', ADMIN, { ...newDate, nKeydateid: KD1, bDone: true }).expect(201);
        expect(saved.body.data).toEqual({ nKeydateid: KD1, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: true });
        expect(db.executeRef.mock.calls[0][1]).toMatchObject({ nKeydateid: KD1, nMasterid: ADMIN });
        db.executeRef.mockClear();

        for (const user of [ADMIN_NO_KEY, ADMIN_NO_VIEW, MEMBER]) {
            const res = await post('keydate', user, newDate).expect(403);
            expect(res.body.statusCode).toBe(403);
            expect(thrownBody(res)).toEqual(editRefused);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('POST keydate: a bad date, a blank or long title, a bad flag or an unknown field is 400 and nothing is saved', async () => {
        const bad = await post('keydate', SUPER, { ...newDate, dDate: '2026-13-01' }).expect(400);
        expect(bad.body.statusCode).toBe(400);
        expect(thrownBody(bad)).toEqual({ msg: -1, value: 'Invalid date' });
        const blank = await post('keydate', SUPER, { ...newDate, cTitle: '\t\n ' }).expect(400);
        expect(thrownBody(blank)).toEqual({ msg: -1, value: 'Enter a title of 1 to 200 characters' });

        const others: Record<string, unknown>[] = [
            { dDate: '1899-12-31' }, { dDate: '2201-01-01' }, { dDate: '2027-03-10T00:00:00Z' }, { dDate: undefined },
            { cTitle: 'x'.repeat(201) }, { cTitle: undefined }, { bDone: 'yes' }, { bDone: undefined }, { nKeydateid: 'x' },
            { bRemoved: true }, { nCreateId: ADMIN },
        ];
        for (const over of others) await post('keydate', SUPER, { ...newDate, ...over }).expect(400);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('POST keydate: a key date of another case, or an unknown case, is 404', async () => {
        const other = await post('keydate', SUPER, { ...newDate, nKeydateid: KD_OTHER }).expect(404);
        expect(thrownBody(other)).toEqual({ msg: -1, value: 'Key date not found' });
        expect(db.executeRef).toHaveBeenCalledWith('case_keydate_save', expect.objectContaining({ nCaseid: CASE, nKeydateid: KD_OTHER }));

        db.executeRef.mockClear();
        const noCase = await post('keydate', SUPER, { ...newDate, nCaseid: UNKNOWN_CASE }).expect(404);
        expect(thrownBody(noCase)).toEqual({ msg: -1, value: 'Case not found' });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('a Case Admin with Edit case details but not View case gets 403 on save and remove (fix round 1, D2)', async () => {
        const saved = await post('keydate', ADMIN_NO_VIEW, { ...newDate, nKeydateid: KD1 }).expect(403);
        const removed = await post('keydate/remove', ADMIN_NO_VIEW, { nCaseid: CASE, nKeydateid: KD1 }).expect(403);
        for (const res of [saved, removed]) expect(thrownBody(res)).toEqual(editRefused);
        expect(db.rowQuery).toHaveBeenCalledWith(CASE_ALLOWS_SQL, [CASE, ADMIN_NO_VIEW, 'case.view_case']);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('POST keydate/remove: the soft remove function with the token\'s user; a missing row is 404; a member 403', async () => {
        const res = await post('keydate/remove', ADMIN, { nCaseid: CASE, nKeydateid: KD1, nMasterid: SUPER }).expect(201);
        expect(res.body).toEqual({ msg: 1 });
        expect(db.executeRef).toHaveBeenCalledWith('case_keydate_remove', { nCaseid: CASE, nKeydateid: KD1, nMasterid: ADMIN });

        const missing = await post('keydate/remove', SUPER, { nCaseid: CASE, nKeydateid: KD_OTHER }).expect(404);
        expect(thrownBody(missing)).toEqual({ msg: -1, value: 'Key date not found' });

        db.executeRef.mockClear();
        const refused = await post('keydate/remove', MEMBER, { nCaseid: CASE, nKeydateid: KD1 }).expect(403);
        expect(thrownBody(refused)).toEqual(editRefused);
        await post('keydate/remove', SUPER, { nCaseid: CASE }).expect(400);
        await post('keydate/remove', SUPER, { nCaseid: CASE, nKeydateid: KD1, bRemoved: true }).expect(400);
        expect(db.executeRef).not.toHaveBeenCalled();
        for (const [sql] of db.rowQuery.mock.calls) expect(sql).not.toMatch(/\bDELETE\b/i);
    });
});

describe('View case gates every Overview read (final review FI1)', () => {
    const reads = [
        ['summary', `nCaseid=${CASE}&cDay=2026-12-16&cTz=Europe%2FLondon`],
        ['changes', `nCaseid=${CASE}`],
        ['keydates', `nCaseid=${CASE}`],
    ] as const;
    const get = (route: string, userId: string, qs: string) =>
        request(app.getHttpServer()).get(`/case-overview/${route}?${qs}`).set('Authorization', `Bearer ${tokenOf(userId)}`);

    it('a Case Admin with View case off gets 403 with CaseViewMiddleware\'s body from summary, changes and keydates; nothing read', async () => {
        for (const user of [ADMIN_NO_KEY, ADMIN_NO_VIEW]) {
            for (const [route, qs] of reads) {
                const res = await get(route, user, qs).expect(403);
                expect(res.body.statusCode).toBe(403);
                expect(thrownBody(res)).toEqual(VIEW_DENIED);
            }
        }
        expect(db.rowQuery).toHaveBeenCalledWith(CASE_ALLOWS_SQL, [CASE, ADMIN_NO_KEY, 'case.view_case']);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('a Case Admin with View case on (Edit case details off) reads all three', async () => {
        for (const [route, qs] of reads) await get(route, ADMIN_VIEW_ONLY, qs).expect(200);
        expect(db.executeRef).toHaveBeenCalledTimes(3);
    });

    it('the super admin is not asked for View case (unchanged)', async () => {
        for (const [route, qs] of reads) await get(route, SUPER, qs).expect(200);
        expect(db.rowQuery.mock.calls.map(([sql]) => sql)).not.toContain(CASE_ALLOWS_SQL);
    });
});
