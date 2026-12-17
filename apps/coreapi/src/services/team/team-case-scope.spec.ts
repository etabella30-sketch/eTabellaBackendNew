import { ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { TeamBuilderReq } from 'apps/coreapi/src/interfaces/team-setup.interface';
import { TeamSetupService } from './team-setup/team-setup.service';
import { CASE_ADMINS_OF_CASE_SQL, CASE_ADMINS_ON_TEAM_SQL, CASE_ADMIN_TARGET_REFUSAL } from './case-admin-target';
import { CASE_TEAMS_SQL, TEAM_CASE_SQL, TEAM_NOT_FOUND } from './team-case-scope';

/*
 * Task 27 fix round 3.
 * C1: team-setup/teambuilder is gated only by CaseAdminMiddleware on body.nCaseid, and et_teambuilder 'E' / 'D' act on
 *     the team id alone. A Case Admin of case X could rename or delete a team of case Y, and remove another Case Admin
 *     of X with 'D'. Now: teambuilder accepts only 'N' and 'E' (what the 3.0 FE sends); 'E' needs a team of
 *     body.nCaseid; teamdelete runs et_teambuilder 'D' with the team's own case; assignteam's team ids must be teams
 *     of body.nCaseid.
 * I1: assignteam compared ids case-insensitively in Nest, but et_admin_case_teamsetup matches jUsers as text, so an
 *     uppercase id of a kept member counted as missing in the SP (removed, then re-added with role r). Now: an id of
 *     another Case Admin must be sent exactly as the SP matches it (lowercase), else 403; and every id is lowercased
 *     before the SP.
 */

const CASE_X = '11111111-1111-4111-8111-111111111111';
const CASE_Y = '22222222-2222-4222-8222-222222222222';
const CALLER = '33333333-3333-4333-8333-333333333333'; // Case Admin of X
const OTHER_CA = '44444444-4444-4444-8444-44444444abcd'; // another Case Admin of X (hex letters: case matters as text)
const MEMBER = '55555555-5555-4555-8555-55555555abcd';
const SUPER = '66666666-6666-4666-8666-666666666666';
const TEAM_X = '77777777-7777-4777-8777-77777777abcd';
const TEAM_X2 = '78787878-7878-4787-8787-787878787878';
const TEAM_Y = '88888888-8888-4888-8888-888888888888';
const ROLE = '99999999-9999-4999-8999-99999999abcd';
const CA = CASE_ADMIN_ROLE_ID;

const asSuper = { isAdmin: true } as any;
const asCaseAdmin = { isAdmin: false } as any;

describe('Task 27 fix 3: team writes stay in the request case (C1) and ids match as the SP does (I1)', () => {
    let executeRef: jest.Mock;
    let rowQuery: jest.Mock;
    /** TeamMaster: team -> case. */
    const teams: Record<string, string> = { [TEAM_X]: CASE_X, [TEAM_X2]: CASE_X, [TEAM_Y]: CASE_Y };
    /** TeamRelation as the guards see it: [user, team, role]. */
    let rows: Array<[string, string, string]>;
    let teamLookupFails: boolean;
    let svc: TeamSetupService;

    const spCalls = (name: string) => executeRef.mock.calls.filter(([sp]) => sp === name);
    const writes = () => executeRef.mock.calls.map(([sp]) => sp);

    async function forbidden(promise: Promise<unknown>, value: string) {
        const err = await promise.then(() => null, (e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual({ msg: -1, value });
    }

    beforeEach(() => {
        rows = [[CALLER, TEAM_X, CA], [OTHER_CA, TEAM_X, CA], [MEMBER, TEAM_X2, ROLE]];
        teamLookupFails = false;
        executeRef = jest.fn(async () => ({ success: true, data: [[{ msg: 1, value: 'ok' }]] }));
        rowQuery = jest.fn(async (sql: string, params: string[]) => {
            if (sql === TEAM_CASE_SQL || sql === CASE_TEAMS_SQL) {
                if (teamLookupFails) return { success: false, error: 'db down' };
                if (sql === TEAM_CASE_SQL) {
                    const c = teams[String(params[0]).toLowerCase()];
                    return { success: true, data: c ? [{ nCaseid: c }] : [] };
                }
                return { success: true, data: Object.keys(teams).filter((t) => teams[t] === params[0]).map((nTeamid) => ({ nTeamid })) };
            }
            if (sql === CASE_ADMINS_OF_CASE_SQL) {
                return { success: true, data: [...new Set(rows.filter(([, , r]) => r === CA).map(([u]) => u))].map((nUserid) => ({ nUserid })) };
            }
            if (sql === CASE_ADMINS_ON_TEAM_SQL) {
                const cas = new Set(rows.filter(([, , r]) => r === CA).map(([u]) => u));
                return { success: true, data: [...new Set(rows.filter(([u, t]) => t === params[0] && cas.has(u)).map(([u]) => u))].map((nUserid) => ({ nUserid })) };
            }
            return { success: false, error: `unexpected ${sql}` };
        });
        svc = new TeamSetupService({ executeRef, rowQuery } as any, { hashPassword: jest.fn() } as any, { deleteValue: jest.fn() } as any, { forget: jest.fn() } as any);
    });

    describe('teambuilder request validation', () => {
        const check = async (permission: unknown) => validate(plainToInstance(TeamBuilderReq,
            { nCaseid: CASE_X, nTeamid: TEAM_X, cTeamname: 'A', cClr: 'red', permission }));

        it("accepts 'N' and 'E', what the 3.0 FE sends (admin-team-api.service.ts saveTeam)", async () => {
            expect(await check('N')).toEqual([]);
            expect(await check('E')).toEqual([]);
        });

        it("refuses 'D' (deletion goes through teamdelete) and anything else", async () => {
            for (const p of ['D', 'd', 'X', 'n']) {
                const errors = await check(p);
                expect(errors.map((e) => e.property)).toEqual(['permission']);
            }
        });
    });

    // 2026-12-09 team side and description (Admin 3.0 Teams). Both keys are optional: absent = left as it is.
    describe('teambuilder request validation: side and description', () => {
        const check = async (patch: Record<string, unknown>) => (await validate(plainToInstance(TeamBuilderReq,
            { nCaseid: CASE_X, nTeamid: TEAM_X, cTeamname: 'A', cClr: 'red', permission: 'E', ...patch }))).map((e) => e.property);

        it('accepts a request without the keys, with null, and with each side', async () => {
            expect(await check({})).toEqual([]);
            expect(await check({ cSide: null, cDescription: null })).toEqual([]);
            for (const cSide of ['C', 'R', 'T', 'S']) expect(await check({ cSide })).toEqual([]);
            expect(await check({ cDescription: 'x'.repeat(500) })).toEqual([]);
            expect(await check({ cDescription: '' })).toEqual([]);
        });

        it('refuses a side that is not C, R, T or S', async () => {
            for (const cSide of ['W', 'c', '', 'Claimant', 1, {}, ['C']]) expect(await check({ cSide })).toEqual(['cSide']);
        });

        it('refuses a description that is not text or is longer than 500 characters', async () => {
            for (const cDescription of ['x'.repeat(501), 5, {}, ['a']]) expect(await check({ cDescription })).toEqual(['cDescription']);
        });
    });

    describe('teambuilder (et_teambuilder)', () => {
        const build = (patch: any) => ({ nCaseid: CASE_X, cTeamname: 'A', cClr: 'red', nMasterid: CALLER, ...patch } as any);

        it("'E' on a team of another case is refused before the SP, as for an unknown team", async () => {
            await forbidden(svc.caseBuilder(build({ permission: 'E', nTeamid: TEAM_Y }), asCaseAdmin), TEAM_NOT_FOUND);
            await forbidden(svc.caseBuilder(build({ permission: 'E', nTeamid: '99999999-0000-4000-8000-000000000000' }), asCaseAdmin), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });

        it("'E' on a team of another case is refused for a super admin too (the request names case X)", async () => {
            await forbidden(svc.caseBuilder(build({ permission: 'E', nTeamid: TEAM_Y, nMasterid: SUPER }), asSuper), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });

        it("'E' without a team id, or when the lookup fails, is refused", async () => {
            await forbidden(svc.caseBuilder(build({ permission: 'E' }), asCaseAdmin), TEAM_NOT_FOUND);
            teamLookupFails = true;
            await forbidden(svc.caseBuilder(build({ permission: 'E', nTeamid: TEAM_X }), asCaseAdmin), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });

        it("'E' on a team of the request case runs et_teambuilder", async () => {
            await expect(svc.caseBuilder(build({ permission: 'E', nTeamid: TEAM_X.toUpperCase() }), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('teambuilder')).toHaveLength(1);
            expect(spCalls('teambuilder')[0][1]).toMatchObject({ nCaseid: CASE_X, permission: 'E' });
        });

        it("'N' creates the team under the request case", async () => {
            await expect(svc.caseBuilder(build({ permission: 'N' }), asCaseAdmin)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('teambuilder')[0][1]).toMatchObject({ nCaseid: CASE_X, permission: 'N' });
        });

        it("'D' (or anything but 'N' / 'E') reaching the service directly is refused before the SP", async () => {
            await forbidden(svc.caseBuilder(build({ permission: 'D', nTeamid: TEAM_X }), asCaseAdmin), TEAM_NOT_FOUND);
            await forbidden(svc.caseBuilder(build({ permission: 'D', nTeamid: TEAM_X, nMasterid: SUPER }), asSuper), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });
    });

    describe('teamdelete (et_teambuilder D) runs with the team\'s own case', () => {
        it('a super admin: the SP gets the case of the team', async () => {
            await expect(svc.deleteTeam({ nTeamid: TEAM_Y, nMasterid: SUPER } as any, asSuper)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('teambuilder')[0][1]).toMatchObject({ nTeamid: TEAM_Y, nCaseid: CASE_Y, permission: 'D' });
        });

        it('an unknown team, or a failed lookup, is refused before the SP', async () => {
            await forbidden(svc.deleteTeam({ nTeamid: '99999999-0000-4000-8000-000000000000', nMasterid: SUPER } as any, asSuper), TEAM_NOT_FOUND);
            teamLookupFails = true;
            await forbidden(svc.deleteTeam({ nTeamid: TEAM_Y, nMasterid: SUPER } as any, asSuper), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });

        it('a Case Admin deleting a team that holds another Case Admin keeps the round-2 refusal', async () => {
            await forbidden(svc.deleteTeam({ nTeamid: TEAM_X, nMasterid: CALLER } as any, asCaseAdmin), CASE_ADMIN_TARGET_REFUSAL);
            expect(writes()).toEqual([]);
        });
    });

    describe('assignteam (et_admin_case_teamsetup)', () => {
        const all = () => [{ u: CALLER, t: TEAM_X }, { u: OTHER_CA, t: TEAM_X }, { u: MEMBER, t: TEAM_X2 }];
        const assign = (jUsers: unknown, req = asCaseAdmin, nMasterid = CALLER) =>
            svc.teamAssignment({ nCaseid: CASE_X, jUsers, nMasterid } as any, req);

        it('I1: another Case Admin sent in uppercase is refused with 403 and no SP call (the 04b SP would remove them)', async () => {
            const jUsers = all().map((p) => (p.u === OTHER_CA ? { ...p, u: OTHER_CA.toUpperCase(), r: ROLE } : p));
            await forbidden(assign(jUsers), CASE_ADMIN_TARGET_REFUSAL);
            await forbidden(assign(JSON.stringify(jUsers)), CASE_ADMIN_TARGET_REFUSAL);
            expect(writes()).toEqual([]);
        });

        it('I1: every id reaches the SP in lowercase, so an ordinary member sent in uppercase is kept, not re-added', async () => {
            const jUsers = all().map((p) => (p.u === MEMBER ? { u: MEMBER.toUpperCase(), t: TEAM_X2.toUpperCase(), r: ROLE.toUpperCase() } : p));
            await expect(assign(jUsers)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('admin_case_teamsetup')[0][1].jUsers).toEqual([
                { u: CALLER, t: TEAM_X }, { u: OTHER_CA, t: TEAM_X }, { u: MEMBER, t: TEAM_X2, r: ROLE },
            ]);
        });

        it('C1: a team id of another case is refused before the SP, for a super admin too', async () => {
            const jUsers = all().map((p) => (p.u === MEMBER ? { ...p, t: TEAM_Y } : p));
            await forbidden(assign(jUsers), TEAM_NOT_FOUND);
            await forbidden(assign(jUsers, asSuper, SUPER), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });

        it('a failed team lookup refuses', async () => {
            teamLookupFails = true;
            await forbidden(assign(all()), TEAM_NOT_FOUND);
            expect(writes()).toEqual([]);
        });

        it('a move inside the case is unchanged', async () => {
            const jUsers = all().map((p) => (p.u === OTHER_CA ? { ...p, t: TEAM_X2 } : p));
            await expect(assign(jUsers)).resolves.toMatchObject({ msg: 1 });
            expect(spCalls('admin_case_teamsetup')).toHaveLength(1);
        });
    });
});
