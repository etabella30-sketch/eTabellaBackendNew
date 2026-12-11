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
import { CASE_OBJECTS_ACCESS_SQL, WEBLINK_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import {
    ADMIN, bearer, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { IndividualModule } from '../../modules/individual/individual.module';
import { UtilityService } from '../../services/utility/utility.service';
import { WeblinkService } from '../../services/weblink/weblink.service';
import { WeblinkController } from './weblink.controller';

/*
 * Task 26 (C1 writes, audit §3.2): POST /weblink/deleteweb hands nWebid to public.et_web_delete, which deletes a web
 * link for its owner (WebMaster."nUserid") in any case, so an owner who had left the case's team, whose row was
 * switched off or who was ended still deleted it. Now, before the SP, the token user must be a platform admin, an
 * ACTIVE member of the web link's case, or its owner assigned to a session of that case
 * (WEBLINK_OWNER_SESSION_ASSIGNED_SQL); then the access limit of that case. A refusal is a 403 in the SP's own owner
 * words; nothing is deleted. The SP's owner rule still runs after. Harness: IndividualModule's wiring, the real
 * controller and service, main.ts' pipe and filter; Redis, the database and the gate are stand-ins.
 */

const W_A = 'a1000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER
const W_OWN = 'a1000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const W_B = 'a1000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER
const WEB_CASE: Record<string, string> = { [W_A]: CASE_A, [W_OWN]: CASE_A, [W_B]: CASE_B };
const OWNER: Record<string, string> = { [W_A]: MEMBER, [W_OWN]: CASE_ADMIN_B, [W_B]: STRANGER };
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };
const REFUSED = { msg: -1, value: 'You do not have a permission for delete' };

const world = caseObjectWorld({ webLink: WEB_CASE });
let failOwner = false;
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === WEBLINK_OWNER_SESSION_ASSIGNED_SQL) {
        if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
        const [user, ids] = params as [string, string[]];
        return { success: true, data: ids.filter((id) => WEB_CASE[id]).map((id) => ({ nRefid: id, nCaseid: WEB_CASE[id], bOwnerAssigned: OWNER[id] === user && (ASSIGNED[user] ?? []).includes(WEB_CASE[id]) })) };
    }
    return world.rowQuery(sql, params);
});
const executeRef = jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, value: 'Deleted' }]] }));
const db = { rowQuery, executeRef };

@Module({
    controllers: [WeblinkController],
    providers: [
        WeblinkService,
        { provide: UtilityService, useValue: { sendNotification: jest.fn() } },
        { provide: HttpService, useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { log: jest.fn() } },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (IndividualModule.prototype as any).configure.call(this, consumer);
    }
}

describe('POST /weblink/deleteweb: the web link\'s case team before et_web_delete (Task 26, C1 writes)', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const del = (user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post('/weblink/deleteweb').set(bearer(user)).send(body);
    const deletes = () => executeRef.mock.calls.filter(([name]) => name === 'web_delete');
    const detail = (res: request.Response) => JSON.parse(res.body.detailedError);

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
        rowQuery.mockClear();
        executeRef.mockClear();
        world.gate.check.mockClear();
        failOwner = false;
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });
    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('an owner who is an active member deletes as before, after the access limit', async () => {
        const res = await del(MEMBER, { nWebid: W_A });
        expect(res.status).toBe(201);
        expect(res.body).toEqual({ msg: 1, value: 'Deleted' });
        expect(deletes()).toEqual([['web_delete', { nWebid: W_A, nMasterid: MEMBER }]]);
        expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.webLink, [MEMBER, [W_A]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses a caller removed from (or never on) the case and an inactive team row: 403 in the owner words, no SP', async () => {
        for (const user of [STRANGER, INACTIVE]) {
            const res = await del(user, { nWebid: W_A });
            expect({ user, status: res.status }).toEqual({ user, status: 403 });
            expect(detail(res)).toEqual(REFUSED);
        }
        expect(deletes()).toEqual([]);
    });

    it('the owner assigned to a session of the case (no team row) deletes, after the access limit', async () => {
        expect((await del(CASE_ADMIN_B, { nWebid: W_OWN })).status).toBe(201);
        expect(rowQuery).toHaveBeenCalledWith(WEBLINK_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [W_OWN]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
        expect(deletes()).toHaveLength(1);
    });

    it('an assignment-only caller who is NOT the owner is refused; no SP', async () => {
        expect((await del(CASE_ADMIN_B, { nWebid: W_A })).status).toBe(403);
        expect(deletes()).toEqual([]);
    });

    it('a platform admin passes the team rule (the SP\'s owner rule still decides), the access limit not asked', async () => {
        expect((await del(ADMIN, { nWebid: W_B })).status).toBe(201);
        expect(world.gate.check).not.toHaveBeenCalled();
        expect(deletes()).toHaveLength(1);
    });

    it('an ended member gets 403 case_access_ended with the switch on (no SP), and reaches the SP with it off', async () => {
        const res = await del(ENDED, { nWebid: W_A });
        expect(res.status).toBe(403);
        expect(detail(res)).toMatchObject({ cCode: 'case_access_ended' });
        expect(deletes()).toEqual([]);
        process.env.CASE_ACCESS_ENFORCE = 'false';
        expect((await del(ENDED, { nWebid: W_A })).status).toBe(201);
    });

    it('uses the token user, never the nMasterid the body carries', async () => {
        const res = await del(STRANGER, { nWebid: W_A, nMasterid: MEMBER });
        expect(res.status).toBe(403);
        expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.webLink, [STRANGER, [W_A]]);
        expect(deletes()).toEqual([]);
    });

    it('a failed case or owner look-up deletes nothing: 500 with no database text', async () => {
        world.failNext();
        const res = await del(MEMBER, { nWebid: W_A });
        expect(res.status).toBe(500);
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table/);
        failOwner = true;
        expect((await del(CASE_ADMIN_B, { nWebid: W_OWN })).status).toBe(500);
        expect(deletes()).toEqual([]);
    });
});
