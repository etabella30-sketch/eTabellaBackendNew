import { ForbiddenException } from '@nestjs/common';
import { assertTeamInCase, TEAM_IN_CASE_SQL, TEAM_NOT_IN_CASE_REFUSAL } from './team-override-target';

/**
 * Permission changes of a team (2026-12-08): the team must belong to the case the caller administers. The route is
 * behind CaseAdminMiddleware for nCaseid only, so a team id of another case must be refused here, before any procedure.
 */
describe('assertTeamInCase', () => {
    const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const TEAM = '44444444-4444-4444-8444-444444444444';

    const db = (answer: unknown) => ({
        rowQuery: jest.fn(async () => {
            if (answer === 'throw') throw new Error('down');
            return answer;
        }),
    });

    it('looks the team up with the case and the team, in that order', async () => {
        const d = db({ success: true, data: [{ bTeam: true }] });
        await assertTeamInCase(d as never, CASE, TEAM);
        expect(d.rowQuery).toHaveBeenCalledWith(TEAM_IN_CASE_SQL, [CASE, TEAM]);
    });

    it('pins the look-up to the case and the team', () => {
        expect(TEAM_IN_CASE_SQL).toBe(
            'SELECT EXISTS (SELECT 1 FROM "TeamMaster" t WHERE t."nTeamid" = $2::uuid AND t."nCaseid" = $1::uuid) AS "bTeam"',
        );
    });

    it('lets a team of the case through', async () => {
        await expect(assertTeamInCase(db({ success: true, data: [{ bTeam: true }] }) as never, CASE, TEAM)).resolves.toBeUndefined();
    });

    it.each([
        ['a team of another case', { success: true, data: [{ bTeam: false }] }],
        ['no row', { success: true, data: [] }],
        ['a row without the flag', { success: true, data: [{}] }],
        ['a flag that is not true', { success: true, data: [{ bTeam: 'true' }] }],
    ])('refuses %s with 403 "Team not in case"', async (_label, answer) => {
        const call = assertTeamInCase(db(answer) as never, CASE, TEAM);
        await expect(call).rejects.toBeInstanceOf(ForbiddenException);
        await expect(call).rejects.toMatchObject({ response: { msg: -1, value: TEAM_NOT_IN_CASE_REFUSAL } });
        expect(TEAM_NOT_IN_CASE_REFUSAL).toBe('Team not in case');
    });

    it.each([
        ['the look-up fails', { success: false }],
        ['the look-up answers no list', { success: true }],
        ['the look-up throws', 'throw'],
        ['the look-up answers nothing', undefined],
    ])('fails closed (403) when %s', async (_label, answer) => {
        const call = assertTeamInCase(db(answer) as never, CASE, TEAM);
        await expect(call).rejects.toBeInstanceOf(ForbiddenException);
        await expect(call).rejects.toMatchObject({ response: { msg: -1, value: TEAM_NOT_IN_CASE_REFUSAL } });
    });
});
