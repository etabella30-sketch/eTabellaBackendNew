import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import { TeamSetupService } from './team-setup.service';
import { CASE_ZONE_SQL } from './access-limit-zone';
import { ROLES_BUSY_VALUE } from '../../permission/roles-busy';

/*
 * Case Users Import / Export (owner 2026-12-10). The service hands the rows to et_case_members_bulk_add (insert only,
 * dry run, replay) and the case to et_case_members_export; it decides nothing about who is added. These tests pin what
 * it sends, how it answers, and that the live rooms are told only when somebody was really added.
 */

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const ADMIN = '99999999-9999-4999-8999-999999999999';
const P1 = '11111111-1111-4111-8111-111111111111';
const P2 = '22222222-2222-4222-8222-222222222222';
const REQ = 'abababab-abab-4bab-8bab-abababababab';

const spRow = (o: any) => ({ msg: 1, n: 2, e: 'a@example.test', nUserid: null, cName: null, cTeam: 'Claimant', cRole: null, cStatus: 'ready', bReplay: false, ...o });
const answer = (rows: any[]) => ({ success: true, data: [rows] });

function setup(executeRef: jest.Mock, zone: string | null = 'Asia/Kolkata') {
    const kafka = { sendMessage: jest.fn().mockResolvedValue(true) };
    const gate = { forget: jest.fn() };
    const rowQuery = jest.fn(async (sql: string) =>
        (sql === CASE_ZONE_SQL ? (zone === null ? { success: false } : { success: true, data: [{ nCaseid: CASE, cZone: zone }] }) : { success: true, data: [] }));
    const svc = new TeamSetupService({ executeRef, rowQuery } as any, {} as any, {} as any, gate as any, kafka as any);
    const announced = () => kafka.sendMessage.mock.calls.filter((c: any[]) => c[0] === CASE_ACCESS_CHANGED_TOPIC).map((c: any[]) => c[1]);
    return { svc, kafka, gate, rowQuery, announced };
}

const body = (o: any = {}) => ({
    nCaseid: CASE, nMasterid: ADMIN, bDryRun: false, cRequestId: REQ, cFile: 'people.xlsx',
    jRows: [{ n: 2, e: 'a@example.test', t: 'Claimant', r: '', d: '' }, { n: 3, e: 'b@example.test', t: 'Claimant', r: 'Presenter', d: '31/12/2099' }],
    ...o,
});
const superAdmin = { isAdmin: true } as any;
const caseAdmin = { isAdmin: false } as any;

beforeAll(() => jest.spyOn(console, 'log').mockImplementation(() => { }));
afterAll(() => jest.restoreAllMocks());

describe('TeamSetupService.bulkAddMembers', () => {
    it('sends the rows with the access end converted and bSuper from the request, never from the body', async () => {
        const executeRef = jest.fn().mockResolvedValue(answer([spRow({ cStatus: 'ready' }), spRow({ n: 3, cStatus: 'ready' })]));
        const { svc } = setup(executeRef);
        await svc.bulkAddMembers(body({ bDryRun: true, bSuper: true }) as any, caseAdmin);
        expect(executeRef).toHaveBeenCalledWith('case_members_bulk_add', {
            nCaseid: CASE, nMasterid: ADMIN, bSuper: false, bDryRun: true, cRequestId: REQ, cFile: 'people.xlsx',
            jRows: [{ n: 2, e: 'a@example.test', t: 'Claimant', r: '', a: null, x: null },
                    { n: 3, e: 'b@example.test', t: 'Claimant', r: 'Presenter', a: '2099-12-31T18:30:00.000Z', x: null }],
        });
        await svc.bulkAddMembers(body({ bDryRun: true }) as any, superAdmin);
        expect(executeRef.mock.calls[1][1].bSuper).toBe(true);
    });

    it('answers { msg 1, bReplay, rows } with the seven row fields only', async () => {
        const executeRef = jest.fn().mockResolvedValue(answer([
            spRow({ nUserid: P1, cName: 'Ann A', cRole: 'Default User', cStatus: 'added', extra: 'x' }),
            spRow({ n: 3, e: 'b@example.test', cStatus: 'account_not_found' })]));
        const { svc } = setup(executeRef);
        await expect(svc.bulkAddMembers(body() as any, superAdmin)).resolves.toEqual({
            msg: 1, bReplay: false, rows: [
                { n: 2, e: 'a@example.test', nUserid: P1, cName: 'Ann A', cTeam: 'Claimant', cRole: 'Default User', cStatus: 'added' },
                { n: 3, e: 'b@example.test', nUserid: null, cName: null, cTeam: 'Claimant', cRole: null, cStatus: 'account_not_found' }],
        });
    });

    it('a refusal of the function is a 403 { msg -1, value }', async () => {
        const { svc, announced } = setup(jest.fn().mockResolvedValue(answer([{ msg: -1, value: 'Not allowed' }])));
        const err = await svc.bulkAddMembers(body() as any, caseAdmin).catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'Not allowed' });
        expect(announced()).toEqual([]);
    });

    it('an invalid request answer of the function is a 400', async () => {
        const { svc } = setup(jest.fn().mockResolvedValue(answer([{ msg: -1, value: 'Invalid request' }])));
        const err = await svc.bulkAddMembers(body() as any, superAdmin).catch((e) => e);
        expect(err).toBeInstanceOf(BadRequestException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'Invalid request' });
    });

    it('tells the live rooms once, naming the people added, after a real import that added somebody', async () => {
        const executeRef = jest.fn().mockResolvedValue(answer([
            spRow({ nUserid: P1, cStatus: 'added' }), spRow({ n: 3, nUserid: P2, cStatus: 'already_member' })]));
        const { svc, announced, gate } = setup(executeRef);
        await svc.bulkAddMembers(body() as any, superAdmin);
        expect(announced()).toEqual([{ nCaseid: CASE, userIds: [P1] }]);
        expect(gate.forget).toHaveBeenCalledWith(P1, CASE);
        expect(gate.forget).toHaveBeenCalledTimes(1);
    });

    it('never tells them after a dry run, a replay, or a real import that added nobody', async () => {
        const dry = setup(jest.fn().mockResolvedValue(answer([spRow({ nUserid: P1, cStatus: 'ready' })])));
        await dry.svc.bulkAddMembers(body({ bDryRun: true }) as any, superAdmin);
        expect(dry.announced()).toEqual([]);
        const replay = setup(jest.fn().mockResolvedValue(answer([spRow({ nUserid: P1, cStatus: 'added', bReplay: true })])));
        await expect(replay.svc.bulkAddMembers(body() as any, superAdmin)).resolves.toMatchObject({ bReplay: true });
        expect(replay.announced()).toEqual([]);
        expect(replay.gate.forget).not.toHaveBeenCalled();
        const none = setup(jest.fn().mockResolvedValue(answer([spRow({ cStatus: 'account_not_found' })])));
        await none.svc.bulkAddMembers(body() as any, superAdmin);
        expect(none.announced()).toEqual([]);
    });

    it('a deadlock is the "try again" answer, without the database text', async () => {
        const { svc, announced } = setup(jest.fn().mockResolvedValue({ success: false, error: 'deadlock detected' }));
        await expect(svc.bulkAddMembers(body() as any, superAdmin)).resolves.toEqual({ msg: -1, value: ROLES_BUSY_VALUE });
        expect(announced()).toEqual([]);
    });

    it('a failed or thrown call is a 500 without the database text, and nothing is announced', async () => {
        const failed = setup(jest.fn().mockResolvedValue({ success: false, error: 'relation "x" does not exist' }));
        const e1 = await failed.svc.bulkAddMembers(body() as any, superAdmin).catch((e) => e);
        expect(e1).toBeInstanceOf(InternalServerErrorException);
        expect(JSON.stringify(e1.getResponse())).not.toContain('relation');
        expect(failed.announced()).toEqual([]);
        const thrown = setup(jest.fn().mockRejectedValue(new Error('connection reset')));
        const e2 = await thrown.svc.bulkAddMembers(body() as any, superAdmin).catch((e) => e);
        expect(e2).toBeInstanceOf(InternalServerErrorException);
        expect(JSON.stringify(e2.getResponse())).not.toContain('connection');
        expect(thrown.announced()).toEqual([]);
    });

    it('an unreadable case time zone refuses a file with an "Access until" day before the function runs', async () => {
        const executeRef = jest.fn();
        const { svc } = setup(executeRef, null);
        const err = await svc.bulkAddMembers(body() as any, superAdmin).catch((e) => e);
        expect(err).toBeInstanceOf(InternalServerErrorException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'Could not read the case time zone' });
        expect(executeRef).not.toHaveBeenCalled();
        executeRef.mockResolvedValue(answer([spRow({})]));
        await svc.bulkAddMembers(body({ jRows: [{ n: 2, e: 'a@example.test', t: 'Claimant', r: '', d: '' }] }) as any, superAdmin);
        expect(executeRef).toHaveBeenCalledTimes(1);
    });
});

describe('TeamSetupService.exportMembers', () => {
    it('sends the case, the caller and bSuper from the request; answers the seven fields and the case time zone', async () => {
        const executeRef = jest.fn().mockResolvedValue(answer([
            { msg: 1, cFname: 'Ann', cLname: 'A', cEmail: 'a@example.test', cTeam: 'Claimant', cRole: 'Default User', dAccessEnd: null, nChanges: 2, cPassword: 'hash', nUserid: P1 }]));
        const { svc } = setup(executeRef);
        await expect(svc.exportMembers({ nCaseid: CASE, nMasterid: ADMIN, bSuper: true } as any, caseAdmin)).resolves.toEqual({
            msg: 1, cTimezone: 'Asia/Kolkata',
            rows: [{ cFname: 'Ann', cLname: 'A', cEmail: 'a@example.test', cTeam: 'Claimant', cRole: 'Default User', dAccessEnd: null, nChanges: 2 }],
        });
        expect(executeRef).toHaveBeenCalledWith('case_members_export', { nCaseid: CASE, nMasterid: ADMIN, bSuper: false });
    });

    it('an unreadable case time zone is a 500 (the access ends could not be shown as days)', async () => {
        const { svc } = setup(jest.fn().mockResolvedValue(answer([{ msg: 1, cFname: 'Ann', cLname: 'A', cEmail: 'a@example.test', cTeam: 'T', cRole: 'R', dAccessEnd: null, nChanges: 0 }])), null);
        const err = await svc.exportMembers({ nCaseid: CASE, nMasterid: ADMIN } as any, superAdmin).catch((e) => e);
        expect(err).toBeInstanceOf(InternalServerErrorException);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'Could not read the case time zone' });
    });

    it('an empty case is an empty list', async () => {
        const { svc } = setup(jest.fn().mockResolvedValue(answer([])));
        await expect(svc.exportMembers({ nCaseid: CASE, nMasterid: ADMIN } as any, superAdmin)).resolves.toMatchObject({ msg: 1, rows: [] });
    });

    it('a refusal is a 403 { msg -1, value }; a failure is a 500 without the database text', async () => {
        const refused = setup(jest.fn().mockResolvedValue(answer([{ msg: -1, value: 'Not allowed' }])));
        const e1 = await refused.svc.exportMembers({ nCaseid: CASE, nMasterid: ADMIN } as any, caseAdmin).catch((e) => e);
        expect(e1).toBeInstanceOf(ForbiddenException);
        expect(e1.getResponse()).toEqual({ msg: -1, value: 'Not allowed' });
        const failed = setup(jest.fn().mockResolvedValue({ success: false, error: 'syntax error at "x"' }));
        const e2 = await failed.svc.exportMembers({ nCaseid: CASE, nMasterid: ADMIN } as any, superAdmin).catch((e) => e);
        expect(e2).toBeInstanceOf(InternalServerErrorException);
        expect(JSON.stringify(e2.getResponse())).not.toContain('syntax');
    });
});
