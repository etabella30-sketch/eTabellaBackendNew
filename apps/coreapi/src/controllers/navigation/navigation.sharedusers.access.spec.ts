import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { DOCLINK_VIEW_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import {
    ADMIN, bearer, CASE_A, CASE_ADMIN, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, ENDED_CASE_ADMIN, INACTIVE,
    INACTIVE_CASE_ADMIN, jwtConfig, MEMBER, STRANGER,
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
 * database and the access-limit gate are stand-ins. Rules, per type:
 *  - D: the DocLink view rule (libs/permissions doclink.ts DOCLINK_VIEW_SQL, coreapi doclink-access.ts
 *    viewableDocLinkIds): the owner or a DMShared recipient, no platform-admin bypass;
 *  - F: the fact view rule (et_fact_permissions.bCanView, coreapi fact-access.ts assertCanViewFact);
 * then, for all three, the object's case (CASE_OBJECTS_ACCESS_SQL.docLink / fact / webLink, resolved on the server):
 * a platform admin or an active member of it (TeamRelation cStatus 'A'), and the access limit of that case
 * (assertCanReadCaseObjects). Task 20 fix round 1 (review I1, owner 2026-12-05 "No, team only": a DocLink or fact is
 * never shared outside the case's team) added the membership test to 'D' and 'F': before it, a recipient who had
 * left the team (no row) or whose row was switched off still read the share list. Fix round 2 (concern B1, owner
 * "Yes, own FACTs"): for 'F' only, when that test refuses, the FACT's OWNER (FactMaster."nUserid", read on the server)
 * who is assigned to a session of the FACT's case (FACT_OWNER_SESSION_ASSIGNED_SQL, the session-list rule's assignment
 * path) is served, after the access limit of that case. The stand-in answers that text from FACT_OWNER / ASSIGNED.
 */

const DL_A = 'b0000000-0000-4000-8000-0000000000a1'; // a DocLink of CASE_A: owner MEMBER, shared with ENDED and INACTIVE
const DL_B = 'b0000000-0000-4000-8000-0000000000b1'; // a DocLink of CASE_B: owner STRANGER
// A DocLink of CASE_A, owner MEMBER, shared while they were on the team with STRANGER (no CASE_A row now: removed),
// INACTIVE (row switched off) and ADMIN (a platform admin on no team).
const DL_A_SHARED_OUT = 'b0000000-0000-4000-8000-0000000000a2';
const FS_A = 'c0000000-0000-4000-8000-0000000000a1'; // a fact of CASE_A: MEMBER and ENDED may view it
const FS_B = 'c0000000-0000-4000-8000-0000000000b1'; // a fact of CASE_B: STRANGER may view it
// A fact of CASE_A the fact view rule lets MEMBER, STRANGER (removed from CASE_A's team), INACTIVE and ADMIN view.
const FS_A_SHARED_OUT = 'c0000000-0000-4000-8000-0000000000a2';
const W_A = 'a0000000-0000-4000-8000-0000000000a1';
const W_B = 'a0000000-0000-4000-8000-0000000000b1';
const UNKNOWN = 'e0000000-0000-4000-8000-0000000000ff';

// Fix round 2 (B1): FACTs owned by people who may lack an active CASE row.
const FS_OWN_A = 'c0000000-0000-4000-8000-0000000000a3'; // CASE_A, owner STRANGER (no CASE_A row, assigned in CASE_A)
const FS_OWN_A_BY_INACTIVE = 'c0000000-0000-4000-8000-0000000000a4'; // CASE_A, owner INACTIVE (inactive row, no assignment)
const FS_OWN_A_BY_INACTIVE_ASSIGNED = 'c0000000-0000-4000-8000-0000000000a5'; // CASE_A, owner INACTIVE_CASE_ADMIN (inactive row, assigned)
const FS_OWN_B = 'c0000000-0000-4000-8000-0000000000b2'; // CASE_B, owner MEMBER (no CASE_B row, no assignment anywhere)
const FS_OWN_B_ASSIGNED_ELSEWHERE = 'c0000000-0000-4000-8000-0000000000b3'; // CASE_B, owner CASE_ADMIN (assigned in CASE_A only)

const DOCLINK_AUDIENCE: Record<string, string[]> = {
    [DL_A]: [MEMBER, ENDED, INACTIVE], [DL_B]: [STRANGER], [DL_A_SHARED_OUT]: [MEMBER, STRANGER, INACTIVE, ADMIN],
};
const FACT_VIEWERS: Record<string, string[]> = {
    [FS_A]: [MEMBER, ENDED], [FS_B]: [STRANGER], [FS_A_SHARED_OUT]: [MEMBER, STRANGER, INACTIVE, ADMIN],
    // et_fact_permissions gives the owner bCanView; CASE_ADMIN_B is a recipient (FMShared) of FS_OWN_A.
    [FS_OWN_A]: [STRANGER, CASE_ADMIN_B, MEMBER], [FS_OWN_A_BY_INACTIVE]: [INACTIVE],
    [FS_OWN_A_BY_INACTIVE_ASSIGNED]: [INACTIVE_CASE_ADMIN], [FS_OWN_B]: [MEMBER], [FS_OWN_B_ASSIGNED_ELSEWHERE]: [CASE_ADMIN],
};
const FACT_CASE: Record<string, string> = {
    [FS_A]: CASE_A, [FS_B]: CASE_B, [FS_A_SHARED_OUT]: CASE_A, [FS_OWN_A]: CASE_A, [FS_OWN_A_BY_INACTIVE]: CASE_A,
    [FS_OWN_A_BY_INACTIVE_ASSIGNED]: CASE_A, [FS_OWN_B]: CASE_B, [FS_OWN_B_ASSIGNED_ELSEWHERE]: CASE_B,
};
/** FactMaster."nUserid" of each FACT. */
const FACT_OWNER: Record<string, string> = {
    [FS_A]: MEMBER, [FS_B]: STRANGER, [FS_A_SHARED_OUT]: MEMBER, [FS_OWN_A]: STRANGER, [FS_OWN_A_BY_INACTIVE]: INACTIVE,
    [FS_OWN_A_BY_INACTIVE_ASSIGNED]: INACTIVE_CASE_ADMIN, [FS_OWN_B]: MEMBER, [FS_OWN_B_ASSIGNED_ELSEWHERE]: CASE_ADMIN,
};
/** The cases each person holds an RSessionDetail row in (a non-deleted session of that case). */
const ASSIGNED: Record<string, string[]> = {
    [STRANGER]: [CASE_A], [CASE_ADMIN_B]: [CASE_A], [CASE_ADMIN]: [CASE_A], [INACTIVE_CASE_ADMIN]: [CASE_A],
};
/** public.et_case_access_ended(user, case): rows in the case, all past "dAccessEnd" (the world's ENDED people). */
const ENDED_IN: Record<string, string> = { [ENDED]: CASE_A, [ENDED_CASE_ADMIN]: CASE_A };

const world = caseObjectWorld({
    docLink: { [DL_A]: CASE_A, [DL_B]: CASE_B, [DL_A_SHARED_OUT]: CASE_A },
    fact: FACT_CASE,
    webLink: { [W_A]: CASE_A, [W_B]: CASE_B },
});
let failDocView = false;
let failFactView = false;
let failOwnerLookup = false;
const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
        if (failOwnerLookup) { failOwnerLookup = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
        const [user, nFSid] = params;
        const nCaseid = FACT_CASE[nFSid];
        if (!nCaseid) return { success: true, data: [] };
        const bOwnerAssigned = FACT_OWNER[nFSid] === user && (ASSIGNED[user] ?? []).includes(nCaseid) && ENDED_IN[user] !== nCaseid;
        return { success: true, data: [{ nCaseid, bOwnerAssigned }] };
    }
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

    describe("cType 'D' (DocLink view rule: owner or recipient, no admin bypass; then an active member of its case or a platform admin)", () => {
        const REFUSED = { msg: -1, value: 'You are not permitted to read this DocLink' };

        it('refuses a caller who neither owns nor was shared the DocLink (a platform admin included) and an unknown one: 403, no SP', async () => {
            for (const [user, nId] of [[STRANGER, DL_A], [MEMBER, DL_B], [ADMIN, DL_A], [MEMBER, UNKNOWN]] as const) {
                const res = await shared(user, { nId, cType: 'D' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
        });

        it('serves an active member who owns it or was shared it, with the same rows and SP arguments as before, after the access limit of its case', async () => {
            for (const nId of [DL_A, DL_A_SHARED_OUT]) {
                jest.clearAllMocks();
                const res = await shared(MEMBER, { nId, cType: 'D' });
                expect(res.status).toBe(200);
                expect(res.body).toEqual(USERS);
                expect(spCalls()).toEqual([['navigate_shared_users', { nId, cType: 'D', nMasterid: MEMBER }]]);
                expect(world.lookups()).toEqual([['docLink', MEMBER, [nId]]]);
                expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
            }
        });

        // Fix round 1 (review I1, owner "No, team only"). Before it the INACTIVE recipient got 200 here (the old line 133:
        // "a recipient: the neighbour rule asks no membership"), and so did a recipient who had left the team.
        it('refuses a recipient who is no longer on the case team (no row) or whose row is inactive: 403 in the route\'s body, no SP', async () => {
            for (const [user, nId] of [[STRANGER, DL_A_SHARED_OUT], [INACTIVE, DL_A], [INACTIVE, DL_A_SHARED_OUT]] as const) {
                const res = await shared(user, { nId, cType: 'D' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
            expect(world.gate.check).not.toHaveBeenCalled();
        });

        it('serves a platform admin the view rule allows (a recipient), on no team, the access limit not asked', async () => {
            const res = await shared(ADMIN, { nId: DL_A_SHARED_OUT, cType: 'D' });
            expect(res.status).toBe(200);
            expect(res.body).toEqual(USERS);
            expect(spCalls()).toEqual([['navigate_shared_users', { nId: DL_A_SHARED_OUT, cType: 'D', nMasterid: ADMIN }]]);
            expect(world.lookups()).toEqual([['docLink', ADMIN, [DL_A_SHARED_OUT]]]);
            expect(world.gate.check).not.toHaveBeenCalled();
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

    describe("cType 'F' (fact view rule, et_fact_permissions.bCanView; then an active member of its case or a platform admin)", () => {
        const REFUSED = { msg: -1, value: 'You are not permitted to view this fact' };

        it('refuses a caller who may not view the fact and an unknown fact: 403, no SP', async () => {
            for (const [user, nId] of [[STRANGER, FS_A], [MEMBER, FS_B], [INACTIVE, FS_A], [MEMBER, UNKNOWN]] as const) {
                const res = await shared(user, { nId, cType: 'F' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
        });

        it('serves a viewer who is an active member, with the same rows and SP arguments as before, after the access limit of its case', async () => {
            for (const nId of [FS_A, FS_A_SHARED_OUT]) {
                jest.clearAllMocks();
                const res = await shared(MEMBER, { nId, cType: 'F' });
                expect(res.status).toBe(200);
                expect(res.body).toEqual(USERS);
                expect(spCalls()).toEqual([['navigate_shared_users', { nId, cType: 'F', nMasterid: MEMBER }]]);
                expect(executeRef).toHaveBeenCalledWith('fact_permissions', { nUserid: MEMBER, nFSid: nId });
                expect(world.lookups()).toEqual([['fact', MEMBER, [nId]]]);
                expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
                // Fix round 2: an active member never reaches the owner-and-assigned look-up.
                expect(rowQuery).not.toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, expect.anything());
            }
        });

        // Fix round 1 (review I1, owner "No, team only"): before it the fact view rule alone decided, so a viewer who had
        // left the team or whose row was switched off still read the share list.
        it('refuses a viewer who is no longer on the case team (no row) or whose row is inactive: 403 in the route\'s body, no SP', async () => {
            for (const [user, nId] of [[STRANGER, FS_A_SHARED_OUT], [INACTIVE, FS_A_SHARED_OUT]] as const) {
                const res = await shared(user, { nId, cType: 'F' });
                expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            }
            expect(spCalls()).toEqual([]);
            expect(world.gate.check).not.toHaveBeenCalled();
        });

        it('serves a platform admin the fact view rule allows, on no team, the access limit not asked', async () => {
            const res = await shared(ADMIN, { nId: FS_A_SHARED_OUT, cType: 'F' });
            expect(res.status).toBe(200);
            expect(res.body).toEqual(USERS);
            expect(spCalls()).toEqual([['navigate_shared_users', { nId: FS_A_SHARED_OUT, cType: 'F', nMasterid: ADMIN }]]);
            expect(world.gate.check).not.toHaveBeenCalled();
            expect(rowQuery).not.toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, expect.anything());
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

        // Fix round 2 (concern B1, owner 2026-12-05 "Yes, own FACTs"): a person who works on the case through a session
        // assignment only may read the share list of a FACT they OWN. Nothing wider.
        describe('own FACT, session-assigned (no active team row)', () => {
            it('serves the owner assigned to a session of the FACT\'s case, the same rows an active member gets, after the access limit of that case', async () => {
                const member = await shared(MEMBER, { nId: FS_OWN_A, cType: 'F' });
                expect(member.status).toBe(200);
                jest.clearAllMocks();
                const res = await shared(STRANGER, { nId: FS_OWN_A, cType: 'F' });
                expect(res.status).toBe(200);
                expect(res.body).toEqual(member.body);
                expect(spCalls()).toEqual([['navigate_shared_users', { nId: FS_OWN_A, cType: 'F', nMasterid: STRANGER }]]);
                expect(rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [STRANGER, FS_OWN_A]);
                expect(world.gate.check).toHaveBeenCalledWith({ userId: STRANGER, isAdmin: false }, [{ nCaseid: CASE_A }]);
            });

            it('serves an owner whose team row is inactive but who is assigned to a session of the case', async () => {
                const res = await shared(INACTIVE_CASE_ADMIN, { nId: FS_OWN_A_BY_INACTIVE_ASSIGNED, cType: 'F' });
                expect(res.status).toBe(200);
                expect(world.gate.check).toHaveBeenCalledWith({ userId: INACTIVE_CASE_ADMIN, isAdmin: false }, [{ nCaseid: CASE_A }]);
            });

            it('refuses, in the route\'s body and with no SP: an assigned NON-owner (a recipient); an owner with no row and no assignment; an owner assigned only in another case; an inactive owner with no assignment', async () => {
                for (const [user, nId] of [
                    [CASE_ADMIN_B, FS_OWN_A], // FMShared recipient, assigned in CASE_A, not the owner
                    [MEMBER, FS_OWN_B], // owner, no CASE_B row, no assignment
                    [CASE_ADMIN, FS_OWN_B_ASSIGNED_ELSEWHERE], // owner, assigned in CASE_A only, FACT in CASE_B
                    [INACTIVE, FS_OWN_A_BY_INACTIVE], // owner, inactive CASE_A row, no assignment
                ] as const) {
                    const res = await shared(user, { nId, cType: 'F' });
                    expect({ user, nId, status: res.status }).toEqual({ user, nId, status: 403 });
                    expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
                    expect(rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [user, nId]);
                }
                expect(spCalls()).toEqual([]);
                expect(world.gate.check).not.toHaveBeenCalled();
            });

            it('takes the owner from the FACT row: the token user is asked about, whatever nMasterid the query carries', async () => {
                const res = await shared(CASE_ADMIN_B, { nId: FS_OWN_A, cType: 'F', nMasterid: STRANGER });
                expect(res.status).toBe(403);
                expect(rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, FS_OWN_A]);
                expect(rowQuery).not.toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [STRANGER, expect.anything()]);
                expect(spCalls()).toEqual([]);
            });

            it('type D is unchanged: an assigned person who is not a team member still gets no DocLink share list', async () => {
                const res = await shared(STRANGER, { nId: DL_A_SHARED_OUT, cType: 'D' });
                expect(res.status).toBe(403);
                expect(rowQuery).not.toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, expect.anything());
            });

            it('a failed owner look-up is a 500 with the fixed text and no database text, and runs no SP', async () => {
                failOwnerLookup = true;
                const res = await shared(STRANGER, { nId: FS_OWN_A, cType: 'F' });
                expect(res.status).toBe(500);
                expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
                expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
                expect(spCalls()).toEqual([]);
            });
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
