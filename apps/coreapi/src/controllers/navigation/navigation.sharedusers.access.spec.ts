import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { DOCLINK_VIEW_SQL } from '@app/permissions';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { NavigationModule } from '../../modules/navigation/navigation.module';
import { FilterService } from '../../services/filter/filter.service';
import { NavigationService } from '../../services/navigation/navigation.service';
import { NavigationController } from './navigation.controller';

/*
 * GET /navigation/sharedusers hands nId and cType to public.et_navigate_shared_users, which answers the user ids a
 * DocLink ('D', DMShared), a fact ('F', FMShared) or a web link ('W', WMShared) is shared with, by the id alone, in
 * whatever case it is (Part A: a member of another case got the list). Harness: NavigationModule's own wiring
 * (JwtMiddleware on NavigationController), the real controller and service, main.ts' pipe and filter; Redis, the
 * database and the access-limit gate are stand-ins. Rules, per type, the neighbour's that reads the object:
 *  - D: the DocLink view rule (libs/permissions doclink.ts DOCLINK_VIEW_SQL, coreapi doclink-access.ts
 *    viewableDocLinkIds): the owner or a DMShared recipient, no platform-admin bypass;
 *  - F: the fact view rule (et_fact_permissions.bCanView, coreapi fact-access.ts assertCanViewFact);
 *  - W: the web link's case (CASE_OBJECTS_ACCESS_SQL.webLink): a platform admin or an active member of it;
 * then, for all three, the access limit of the object's case.
 */

const DL_A = 'b0000000-0000-4000-8000-0000000000a1'; // a DocLink of CASE_A: owner MEMBER, shared with ENDED and INACTIVE
const DL_B = 'b0000000-0000-4000-8000-0000000000b1'; // a DocLink of CASE_B: owner STRANGER
const FS_A = 'c0000000-0000-4000-8000-0000000000a1'; // a fact of CASE_A: MEMBER and ENDED may view it
const FS_B = 'c0000000-0000-4000-8000-0000000000b1'; // a fact of CASE_B: STRANGER may view it
const W_A = 'a0000000-0000-4000-8000-0000000000a1';
const W_B = 'a0000000-0000-4000-8000-0000000000b1';
const UNKNOWN = 'e0000000-0000-4000-8000-0000000000ff';

const DOCLINK_AUDIENCE: Record<string, string[]> = { [DL_A]: [MEMBER, ENDED, INACTIVE], [DL_B]: [STRANGER] };
const FACT_VIEWERS: Record<string, string[]> = { [FS_A]: [MEMBER, ENDED], [FS_B]: [STRANGER] };

const world = caseObjectWorld({
    docLink: { [DL_A]: CASE_A, [DL_B]: CASE_B },
    fact: { [FS_A]: CASE_A, [FS_B]: CASE_B },
    webLink: { [W_A]: CASE_A, [W_B]: CASE_B },
});
let failDocView = false;
let failFactView = false;
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql !== DOCLINK_VIEW_SQL) return world.rowQuery(sql, params);
    if (failDocView) { failDocView = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
    const [ids, user] = params;
    return { success: true, data: ids.filter((id: string) => DOCLINK_AUDIENCE[id]?.includes(user)).map((nDocid: string) => ({ nDocid })) };
});
const USERS = [{ nUserid: STRANGER }];
const executeRef = jest.fn(async (fn: string, params: any): Promise<any> => {
    if (fn !== 'fact_permissions') return { success: true, data: USERS };
    if (failFactView) { failFactView = false; return { success: false, error: 'relation "secret_table" does not exist' }; }
    const viewers = FACT_VIEWERS[params.nFSid];
    return { success: true, data: [viewers ? [{ bCanView: viewers.includes(params.nUserid), bCanEdit: false }] : []] };
});
const db = { rowQuery, executeRef };
const spCalls = () => executeRef.mock.calls.filter(([fn]) => fn === 'navigate_shared_users');

@Module({
    controllers: [NavigationController],
    providers: [
        NavigationService,
        { provide: FilterService, useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (NavigationModule.prototype as any).configure.call(this, consumer);
    }
}

const REQUIRED = { msg: -1, value: 'An id and a type (D, F or W) are required' };

describe('GET /navigation/sharedusers: only a caller who may read the DocLink, fact or web link reads who it is shared with', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const shared = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/navigation/sharedusers').query(query).set(bearer(user));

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

    describe("cType 'D' (DocLink view rule: owner or recipient, no admin bypass)", () => {
        const REFUSED = { msg: -1, value: 'You are not permitted to read this DocLink' };

        it('refuses a caller who neither owns nor was shared the DocLink (a platform admin included) and an unknown one: 403, no SP', async () => {
            for (const [user, nId] of [[STRANGER, DL_A], [MEMBER, DL_B], [ADMIN, DL_A], [MEMBER, UNKNOWN]] as const) {
                const res = await shared(user, { nId, cType: 'D' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
        });

        it('serves the owner and a recipient, with the same SP arguments as before, after the access limit of its case', async () => {
            let res = await shared(MEMBER, { nId: DL_A, cType: 'D' });
            expect(res.status).toBe(200);
            expect(res.body).toEqual(USERS);
            expect(spCalls()).toEqual([['navigate_shared_users', { nId: DL_A, cType: 'D', nMasterid: MEMBER }]]);
            expect(world.lookups()).toEqual([['docLink', MEMBER, [DL_A]]]);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
            res = await shared(INACTIVE, { nId: DL_A, cType: 'D' }); // a recipient: the neighbour rule asks no membership
            expect(res.status).toBe(200);
        });

        it('refuses an ended recipient with the access-limit 403 and runs no SP', async () => {
            const res = await shared(ENDED, { nId: DL_A, cType: 'D' });
            expect(res.status).toBe(403);
            expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
            expect(spCalls()).toEqual([]);
        });

        it('a failed view look-up is a 500 with no database text, and runs no SP', async () => {
            failDocView = true;
            const res = await shared(MEMBER, { nId: DL_A, cType: 'D' });
            expect(res.status).toBe(500);
            expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to these DocLinks' });
            expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
            expect(spCalls()).toEqual([]);
        });
    });

    describe("cType 'F' (fact view rule, et_fact_permissions.bCanView)", () => {
        const REFUSED = { msg: -1, value: 'You are not permitted to view this fact' };

        it('refuses a caller who may not view the fact and an unknown fact: 403, no SP', async () => {
            for (const [user, nId] of [[STRANGER, FS_A], [MEMBER, FS_B], [INACTIVE, FS_A], [MEMBER, UNKNOWN]] as const) {
                const res = await shared(user, { nId, cType: 'F' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
        });

        it('serves a viewer, with the same SP arguments as before, after the access limit of its case', async () => {
            const res = await shared(MEMBER, { nId: FS_A, cType: 'F' });
            expect(res.status).toBe(200);
            expect(spCalls()).toEqual([['navigate_shared_users', { nId: FS_A, cType: 'F', nMasterid: MEMBER }]]);
            expect(executeRef).toHaveBeenCalledWith('fact_permissions', { nUserid: MEMBER, nFSid: FS_A });
            expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        });

        it('refuses an ended viewer with the access-limit 403 and runs no SP', async () => {
            const res = await shared(ENDED, { nId: FS_A, cType: 'F' });
            expect(res.status).toBe(403);
            expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
            expect(spCalls()).toEqual([]);
        });

        it('a failed permission look-up is a 500 with no database text, and runs no SP', async () => {
            failFactView = true;
            const res = await shared(MEMBER, { nId: FS_A, cType: 'F' });
            expect(res.status).toBe(500);
            expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this fact' });
            expect(JSON.stringify(res.body)).not.toMatch(/secret_table/i);
            expect(spCalls()).toEqual([]);
        });
    });

    describe("cType 'W' (the web link's case)", () => {
        const REFUSED = { msg: -1, value: 'You are not permitted to read this web link' };

        it('refuses a member of another case, an inactive team row and an unknown link: 403, no SP', async () => {
            for (const [user, nId] of [[STRANGER, W_A], [INACTIVE, W_A], [MEMBER, W_B], [MEMBER, UNKNOWN]] as const) {
                const res = await shared(user, { nId, cType: 'W' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
        });

        it('serves an active member, and a platform admin in any case (the access limit not asked for the admin)', async () => {
            expect((await shared(MEMBER, { nId: W_A, cType: 'W' })).status).toBe(200);
            expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
            jest.clearAllMocks();
            expect((await shared(ADMIN, { nId: W_B, cType: 'W' })).status).toBe(200);
            expect(world.gate.check).not.toHaveBeenCalled();
            expect(spCalls()).toEqual([['navigate_shared_users', { nId: W_B, cType: 'W', nMasterid: ADMIN }]]);
        });

        it('refuses an ended member with the access-limit 403; a failed look-up is a fixed 500', async () => {
            expect((await shared(ENDED, { nId: W_A, cType: 'W' })).status).toBe(403);
            world.failNext();
            const res = await shared(MEMBER, { nId: W_A, cType: 'W' });
            expect(res.status).toBe(500);
            expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
            expect(spCalls()).toEqual([]);
        });
    });

    it('answers 400 for a missing or malformed id, or a type other than D, F or W, and looks nothing up', async () => {
        for (const query of [{ cType: 'D' }, { nId: '', cType: 'D' }, { nId: '0', cType: 'F' }, { nId: W_A, cType: 'X' }, { nId: W_A, cType: 'w' }, { nId: W_A, cType: '' }]) {
            const res = await shared(MEMBER, query);
            expect({ query, status: res.status }).toEqual({ query, status: 400 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REQUIRED);
        }
        // The DTO itself refuses these (IsUUID on nId, IsString on cType), before the handler.
        expect((await shared(MEMBER, { nId: 'abc', cType: 'F' })).status).toBe(400);
        expect((await shared(MEMBER, { nId: W_A })).status).toBe(400);
        expect(executeRef).not.toHaveBeenCalled();
        expect(rowQuery).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await shared(STRANGER, { nId: W_A, cType: 'W', nMasterid: MEMBER })).status).toBe(403);
        expect((await shared(MEMBER, { nId: DL_A, cType: 'D', nMasterid: STRANGER })).status).toBe(200);
        expect(spCalls()).toEqual([['navigate_shared_users', { nId: DL_A, cType: 'D', nMasterid: MEMBER }]]);
    });
});
