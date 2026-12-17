import { Logger } from '@nestjs/common';
import { TeamSetupService } from './team-setup.service';
import { dbWordsIn, pgError } from '../../db-failure-reply.testing';

const ME = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const CASE = '44444444-4444-4444-8444-444444444444';
const TEAM = '66666666-6666-4666-8666-666666666666';
const ADMIN_REQ = { isAdmin: true } as any;

/** Every procedure fails with a pg error; the team lookups name TEAM as a team of CASE. */
function build(opts: { failure?: () => any; hash?: () => Promise<string> } = {}) {
    const failure = opts.failure ?? (() => ({ success: false, error: pgError() }));
    const db = {
        executeRef: jest.fn(async () => failure()),
        rowQuery: jest.fn(async () => ({ success: true, data: [{ nCaseid: CASE, nTeamid: TEAM }] })),
    };
    const passHash = { hashPassword: jest.fn(opts.hash ?? (async () => 'hashed')) };
    const svc = new TeamSetupService(db as any, passHash as any, { deleteValue: jest.fn() } as any, {} as any);
    return { svc, db };
}

const STEPS: Array<[string, string, (svc: TeamSetupService) => Promise<any>]> = [
    ['teambuilder', 'Creation failed', (s) => s.caseBuilder({ nMasterid: ME, nCaseid: CASE, permission: 'N', cTeamname: 'T' } as any, ADMIN_REQ)],
    ['teamdelete', 'Deletion failed', (s) => s.deleteTeam({ nMasterid: ME, nTeamid: TEAM } as any, ADMIN_REQ)],
    ['userbuilder', 'Creation failed', (s) => s.userBuilder({ nMasterid: ME, nUserid: USER, permission: 'E', cFname: 'A' } as any, ADMIN_REQ)],
    ['assignteam', 'Update failed', (s) => s.teamAssignment({ nMasterid: ME, nCaseid: CASE, jUsers: JSON.stringify([{ u: USER, t: TEAM }]) } as any, ADMIN_REQ)],
    ['uimode set', 'Failed to update UI mode', (s) => s.setUiMode({ nMasterid: ME, nCaseid: CASE, cUIMode: 'A' } as any)],
    ['uimode get', 'Could not read the current case mode', (s) => s.getUiMode({ nMasterid: ME, nCaseid: CASE } as any)],
    ['userdelete', 'Failed to fetch', (s) => s.deleteUser({ nMasterid: ME, nUserid: USER } as any, ADMIN_REQ)],
];

describe('coreapi team-setup: a failed procedure answers without the database\'s words (Workspace card W4)', () => {
    let logged: jest.SpyInstance;
    beforeEach(() => { logged = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined); });
    afterEach(() => jest.restoreAllMocks());

    it.each(STEPS)('%s: { msg -1, value } only, and the failure is logged', async (_name, value, run) => {
        const { svc } = build();
        const reply = await run(svc);
        expect(reply).toEqual({ msg: -1, value });
        expect(dbWordsIn(reply)).toEqual([]);
        expect(String(logged.mock.calls.at(-1)?.[0])).toContain('23503');
    });

    it('userbuilder: an error thrown before the procedure (the password hash) is not sent either', async () => {
        const { svc } = build({ hash: async () => { throw pgError(); } });
        const reply = await svc.userBuilder({ nMasterid: ME, nUserid: USER, permission: 'E', cPassword: 'x' } as any, ADMIN_REQ);
        expect(reply).toEqual({ msg: -1, value: 'Creation failed' });
        expect(dbWordsIn(reply)).toEqual([]);
        expect(logged).toHaveBeenCalled();
    });

    it('assignteam: an error thrown by the procedure call is not sent either', async () => {
        const { svc } = build({ failure: () => { throw pgError(); } });
        const reply = await svc.teamAssignment({ nMasterid: ME, nCaseid: CASE, jUsers: JSON.stringify([{ u: USER, t: TEAM }]) } as any, ADMIN_REQ);
        expect(reply).toEqual({ msg: -1, value: 'Update failed' });
        expect(dbWordsIn(reply)).toEqual([]);
    });

    it('uimode set: a Case mode rule refusal still tells its own words', async () => {
        const refusal = { success: false, error: 'Use Advanced mode is not allowed for you on this case.', code: 'forbidden' };
        const { svc } = build({ failure: () => refusal });
        expect(await svc.setUiMode({ nMasterid: ME, nCaseid: CASE, cUIMode: 'A' } as any)).toEqual({ msg: -1, value: 'Failed to update UI mode', error: refusal.error });
    });
});
