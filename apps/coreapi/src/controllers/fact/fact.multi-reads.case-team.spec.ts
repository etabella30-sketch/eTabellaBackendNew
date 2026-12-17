import { INestApplication, Logger, MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CASE_OBJECTS_ACCESS_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import {
    ADMIN, bearer, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { FactService } from '../../services/fact/fact.service';
import { UtilityService } from '../../services/utility/utility.service';
import { FactController } from './fact.controller';

/*
 * Task 26 (C1 reads, audit §3.2): coreapi GET fact/factdetail and fact/factissuelinks read several FACTs by jFSids.
 * Their only rule was the fact view rule (et_fact_permissions bCanView, per id: the owner or an FMShared recipient), so
 * a recipient who had left the case's team, whose row was switched off or who was never on it still read them. Now,
 * after the view rule, each id is kept only for a platform admin, an ACTIVE member of the FACT's case, or the FACT's
 * owner assigned to a session of that case (Task 20 fix round 3 B2's rule; teamCaseObjectIds with FACT_OWN_WORK), and
 * the access limit of the kept cases runs. Dropped ids never reach the SP; none left is the route's empty body; a
 * failed look-up its failure body. Harness: the real FactController and FactService behind IndividualModule's
 * JwtMiddleware (which writes the token user into nMasterid); the database, Redis and the gate are stand-ins.
 */

const F_A = 'c0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER; shared with STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B
const F_OWN = 'c0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const F_B = 'c0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER

const FACT_CASE: Record<string, string> = { [F_A]: CASE_A, [F_OWN]: CASE_A, [F_B]: CASE_B };
const FACT_OWNER: Record<string, string> = { [F_A]: MEMBER, [F_OWN]: CASE_ADMIN_B, [F_B]: STRANGER };
const VIEWERS: Record<string, string[]> = {
    [F_A]: [MEMBER, STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B],
    [F_OWN]: [CASE_ADMIN_B, MEMBER],
    [F_B]: [STRANGER],
};
/** The cases each person holds an RSessionDetail row in. */
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };

const ROWS = [{ nFSid: F_A, cText: 'secret' }];
const CURSORS2 = [ROWS, [{ nFMLid: 'l' }]];
const SP: Record<string, any> = { fact_get_detail: [ROWS], fact_get_issue_links: CURSORS2 };
/** Route, SP, the body an allowed caller gets, the body when no id is left. */
const ROUTES = [
    ['factdetail', 'fact_get_detail', ROWS, []],
    ['factissuelinks', 'fact_get_issue_links', CURSORS2, [[], []]],
] as const;

const world = caseObjectWorld({ fact: FACT_CASE });
let failOwner = false;
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
        if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
        const [user, nFSid] = params;
        const nCaseid = FACT_CASE[String(nFSid).toLowerCase()];
        return { success: true, data: nCaseid ? [{ nCaseid, bOwnerAssigned: FACT_OWNER[nFSid] === user && (ASSIGNED[user] ?? []).includes(nCaseid) }] : [] };
    }
    return world.rowQuery(sql, params);
});
const executeRef = jest.fn(async (name: string, params: any): Promise<any> => {
    if (name === 'fact_permissions') {
        const viewers = VIEWERS[String(params.nFSid).toLowerCase()];
        return { success: true, data: [viewers ? [{ bCanView: viewers.includes(params.nUserid), bCanEdit: false }] : []] };
    }
    if (name in SP) return { success: true, data: SP[name] };
    throw new Error(`unexpected SP ${name}`);
});
const db = { rowQuery, executeRef };
const spCalls = (sp: string) => executeRef.mock.calls.filter(([name]) => name === sp);
const spIds = (sp: string) => spCalls(sp).map(([, p]) => JSON.parse(p.jFSids));

@Module({
    controllers: [FactController],
    providers: [
        FactService,
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: UtilityService, useValue: {} },
        { provide: EventLogService, useValue: { log: jest.fn() } }, // LogInterceptor on fact/factdetail
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        // IndividualModule's wiring for FactController (individual.module.ts).
        consumer.apply(JwtMiddleware).forRoutes(FactController);
    }
}

describe('coreapi fact/factdetail, fact/factissuelinks: the fact view rule, then the case team per id (Task 26, C1)', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const get = (route: string, user: string, ids: string[], extra: Record<string, string> = {}) =>
        request(app.getHttpServer()).get(`/fact/${route}`).query({ jFSids: JSON.stringify(ids), ...extra }).set(bearer(user));

    beforeAll(async () => {
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication();
        await app.init();
    });
    afterAll(async () => { await app?.close(); });
    beforeEach(() => {
        process.env.CASE_ACCESS_ENFORCE = 'true';
        rowQuery.mockClear();
        executeRef.mockClear();
        world.gate.check.mockClear();
        failOwner = false;
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
        jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    });
    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
        jest.restoreAllMocks();
    });

    describe.each(ROUTES)('GET fact/%s', (route, sp, served, empty) => {
        it('serves an active member the same rows, after the access limit of the FACTs\' case', async () => {
            const res = await get(route, MEMBER, [F_A]);
            expect(res.body).toEqual(served);
            expect(spIds(sp)).toEqual([[F_A]]);
            expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [MEMBER, [F_A]]);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        });

        it('a recipient removed from (or never on) the case team: the id is dropped; none left is the empty body, no SP', async () => {
            const res = await get(route, STRANGER, [F_A]);
            expect(res.body).toEqual(empty);
            expect(spCalls(sp)).toEqual([]);
        });

        it('mixed ids: only those the caller may read as a team reach the SP, in their original spelling', async () => {
            const res = await get(route, STRANGER, [F_A, F_B.toUpperCase()]);
            expect(res.body).toEqual(served);
            expect(spIds(sp)).toEqual([[F_B.toUpperCase()]]);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: STRANGER, isAdmin: false }, [{ nCaseid: CASE_B }]);
        });

        it('a recipient whose team row is inactive: dropped, empty body, no SP', async () => {
            const res = await get(route, INACTIVE, [F_A]);
            expect(res.body).toEqual(empty);
            expect(spCalls(sp)).toEqual([]);
        });

        it('the FACT\'s owner assigned to a session of its case (no team row) is served, after the access limit', async () => {
            const res = await get(route, CASE_ADMIN_B, [F_OWN]);
            expect(res.body).toEqual(served);
            expect(spIds(sp)).toEqual([[F_OWN]]);
            expect(rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, F_OWN]);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
        });

        it('an assignment-only recipient who is NOT the owner: dropped, no SP', async () => {
            const res = await get(route, CASE_ADMIN_B, [F_A]);
            expect(res.body).toEqual(empty);
            expect(rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, F_A]);
            expect(spCalls(sp)).toEqual([]);
        });

        it('serves a platform admin the view rule allows, on no team; the access limit not asked', async () => {
            const res = await get(route, ADMIN, [F_A]);
            expect(res.body).toEqual(served);
            expect(world.gate.check).not.toHaveBeenCalled();
        });

        it('an ended member is refused by the access limit with the switch on (no SP) and served with it off', async () => {
            const res = await get(route, ENDED, [F_A]);
            expect(res.body).toMatchObject({ msg: -1 });
            expect(spCalls(sp)).toEqual([]);
            process.env.CASE_ACCESS_ENFORCE = 'false';
            const res2 = await get(route, ENDED, [F_A]);
            expect(res2.body).toEqual(served);
        });

        it('uses the token user, never the nMasterid the query carries', async () => {
            const res = await get(route, STRANGER, [F_A], { nMasterid: MEMBER });
            expect(res.body).toEqual(empty);
            expect(rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [STRANGER, [F_A]]);
            expect(rowQuery).not.toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [MEMBER, expect.anything()]);
            expect(spCalls(sp)).toEqual([]);
        });

        it('a failed case or owner look-up serves nothing: the route\'s failure body, no SP', async () => {
            world.failNext();
            const res = await get(route, MEMBER, [F_A]);
            expect(res.body).toEqual({ msg: -1, value: 'Fetch failed' });
            failOwner = true;
            const res2 = await get(route, CASE_ADMIN_B, [F_OWN]);
            expect(res2.body).toEqual({ msg: -1, value: 'Fetch failed' });
            expect(spCalls(sp)).toEqual([]);
        });
    });
});
