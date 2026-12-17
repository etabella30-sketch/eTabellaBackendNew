import { ForbiddenException } from '@nestjs/common';
import 'reflect-metadata';
import { ValidationPipe } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { PermissionService } from './permission.service';
import { TEAM_IN_CASE_SQL } from '../team-override-target';
import { teamModuleReq, teamOverrideReq } from '../../../interfaces/permissions.interface';

/*
 * Permission changes of a team (2026-12-08): permission/teamoverride sets one permission of one team in one case to
 * 'role' (follow the team's role), 'allow' or 'deny'; permission/teammodules lists the permissions of a team (or of a
 * team not created yet, with only a role). The team must belong to the case before any procedure runs.
 */

const CASE = '33333333-3333-4333-8333-333333333333';
const CALLER = '11111111-1111-4111-8111-111111111111';
const TEAM = '44444444-4444-4444-8444-444444444444';
const OTHER_CASE_TEAM = '55555555-5555-4555-8555-555555555555';
const ROLE = '66666666-6666-4666-8666-666666666666';
const BUSY = { msg: -1, value: 'Roles are being updated, try again' };

describe('PermissionService: permission changes of a team', () => {
    const db = { executeRef: jest.fn(), rowQuery: jest.fn() };
    const service = new PermissionService(db as unknown as DbService, {} as RedisDbService);
    let teamInCase: boolean;

    beforeEach(() => {
        jest.resetAllMocks();
        teamInCase = true;
        db.rowQuery.mockImplementation(async (sql: string) => (sql === TEAM_IN_CASE_SQL
            ? { success: true, data: [{ bTeam: teamInCase }] }
            : { success: false }));
    });

    describe('setTeamOverride', () => {
        const body = (cState: 'role' | 'allow' | 'deny') => ({ nCaseid: CASE, nTeamid: TEAM, nPMid: 3, cState, nMasterid: CALLER });

        it.each(['allow', 'deny', 'role'] as const)('passes a %s body to pm_team_override_set and returns its row', async (cState) => {
            const row = { msg: 1, value: 'Updated', nTeamid: TEAM, nPMid: 3, cOverride: cState === 'role' ? null : cState, nMembers: 4 };
            db.executeRef.mockResolvedValue({ success: true, data: [[row]] });
            await expect(service.setTeamOverride(body(cState) as never)).resolves.toEqual(row);
            expect(db.executeRef).toHaveBeenCalledTimes(1);
            expect(db.executeRef).toHaveBeenCalledWith('pm_team_override_set', body(cState));
            expect(db.rowQuery).toHaveBeenCalledWith(TEAM_IN_CASE_SQL, [CASE, TEAM]);
        });

        it('refuses a team of another case with 403 and does not call the procedure', async () => {
            teamInCase = false;
            const call = service.setTeamOverride({ ...body('deny'), nTeamid: OTHER_CASE_TEAM } as never);
            await expect(call).rejects.toBeInstanceOf(ForbiddenException);
            await expect(call).rejects.toMatchObject({ response: { msg: -1, value: 'Team not in case' } });
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('refuses with 403 when the team look-up fails, and does not call the procedure', async () => {
            db.rowQuery.mockResolvedValue({ success: false });
            await expect(service.setTeamOverride(body('allow') as never)).rejects.toBeInstanceOf(ForbiddenException);
            db.rowQuery.mockRejectedValue(new Error('down'));
            await expect(service.setTeamOverride(body('allow') as never)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('answers "try again" while the roles are being updated', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: { code: '55P03' } });
            await expect(service.setTeamOverride(body('deny') as never)).resolves.toEqual(BUSY);
        });

        it('passes the procedure\'s own refusal row through', async () => {
            db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Team not in case' }]] });
            await expect(service.setTeamOverride(body('deny') as never)).resolves.toEqual({ msg: -1, value: 'Team not in case' });
        });

        it('does not hand the database text to the page on a failure', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: { message: 'relation "TeamPermissionOverride" ...' } });
            await expect(service.setTeamOverride(body('deny') as never)).resolves.toEqual({ msg: -1, value: 'updation failed' });
        });
    });

    describe('getTeamModules', () => {
        const rows = [{ nPMid: 1, cModule: 'Case', cType: 'M', bRole: true, cOverride: null }];

        it('looks the team up, then passes the query to pm_team_modules and returns its rows', async () => {
            db.executeRef.mockResolvedValue({ success: true, data: [rows] });
            const query = { nCaseid: CASE, nTeamid: TEAM, nRoleid: ROLE, nMasterid: CALLER };
            await expect(service.getTeamModules(query as never)).resolves.toEqual(rows);
            expect(db.rowQuery).toHaveBeenCalledWith(TEAM_IN_CASE_SQL, [CASE, TEAM]);
            expect(db.executeRef).toHaveBeenCalledWith('pm_team_modules', query);
        });

        it('refuses a team of another case with 403 and does not call the procedure', async () => {
            teamInCase = false;
            await expect(service.getTeamModules({ nCaseid: CASE, nTeamid: OTHER_CASE_TEAM } as never)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('refuses with 403 when the team look-up fails', async () => {
            db.rowQuery.mockResolvedValue({ success: false });
            await expect(service.getTeamModules({ nCaseid: CASE, nTeamid: TEAM } as never)).rejects.toBeInstanceOf(ForbiddenException);
            expect(db.executeRef).not.toHaveBeenCalled();
        });

        it('with no team (not created yet) makes no team look-up and passes the role on', async () => {
            db.executeRef.mockResolvedValue({ success: true, data: [rows] });
            const query = { nCaseid: CASE, nRoleid: ROLE, nMasterid: CALLER };
            await expect(service.getTeamModules(query as never)).resolves.toEqual(rows);
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(db.executeRef).toHaveBeenCalledWith('pm_team_modules', query);
        });

        it('passes the procedure\'s refusal row through', async () => {
            const refusal = [{ msg: -1, value: 'Invalid request' }];
            db.executeRef.mockResolvedValue({ success: true, data: [refusal] });
            await expect(service.getTeamModules({ nCaseid: CASE, nTeamid: TEAM } as never)).resolves.toEqual(refusal);
        });

        it('does not hand the database text to the page on a failure', async () => {
            db.executeRef.mockResolvedValue({ success: false, error: { message: 'relation ...' } });
            await expect(service.getTeamModules({ nCaseid: CASE, nTeamid: TEAM } as never)).resolves.toEqual({ msg: -1, value: 'Failed to fetch' });
        });
    });
});

/** The DTOs, run through the strict pipe the routes use (whitelist, forbid unknown keys, transform). */
describe('team permission DTOs', () => {
    const pipe = new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true });
    const run = (type: new () => object, value: object) => pipe.transform(value, { type: 'body', metatype: type });

    const good = { nCaseid: CASE, nTeamid: TEAM, nPMid: 3, cState: 'deny', nMasterid: CALLER };

    it.each(['role', 'allow', 'deny'])('teamOverrideReq accepts cState %s', async (cState) => {
        await expect(run(teamOverrideReq, { ...good, cState })).resolves.toMatchObject({ cState });
    });

    it.each([
        ['a state other than role, allow or deny', { cState: 'x' }],
        ['no state', { cState: undefined }],
        ['no team id', { nTeamid: undefined }],
        ['a team id that is not a UUID', { nTeamid: 'team-1' }],
        ['a case id that is not a UUID', { nCaseid: 'case-1' }],
        ['a permission number below 1', { nPMid: 0 }],
        ['a permission number above 16', { nPMid: 17 }],
        ['a permission number that is not whole', { nPMid: 2.5 }],
        ['an extra key', { nUserid: CALLER }],
    ])('teamOverrideReq refuses %s', async (_label, change) => {
        await expect(run(teamOverrideReq, { ...good, ...change })).rejects.toBeDefined();
    });

    it('teamModuleReq accepts a case with a team, with a role, with both, and with neither', async () => {
        for (const q of [{ nCaseid: CASE, nTeamid: TEAM }, { nCaseid: CASE, nRoleid: ROLE }, { nCaseid: CASE, nTeamid: TEAM, nRoleid: ROLE }, { nCaseid: CASE }]) {
            await expect(run(teamModuleReq, q)).resolves.toMatchObject(q);
        }
    });

    it.each([
        ['no case id', { nCaseid: undefined }],
        ['a team id that is not a UUID', { nTeamid: 'x' }],
        ['a role id that is not a UUID', { nRoleid: 'x' }],
    ])('teamModuleReq refuses %s', async (_label, change) => {
        await expect(run(teamModuleReq, { nCaseid: CASE, nTeamid: TEAM, ...change })).rejects.toBeDefined();
    });
});
