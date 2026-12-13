jest.mock('firebase-admin', () => ({ apps: [{}], messaging: jest.fn(), credential: { cert: jest.fn() }, initializeApp: jest.fn() }));
import { ACT } from '@app/global/utility/module-permission/activity-keys';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { NotificationService, NOTIFICATION_INSERT_SQL } from './notification.service';

/*
 * Activity and notifications card, Task S3, D4 (a): a notice of a case is announced (socket user-notification and the
 * Firebase push) only when the recipient's Use notification inbox key is on in that case. The notice is still saved
 * (the inbox shows it once the key is on); a key that cannot be read means no announcement. A notice with no case is
 * announced as before.
 */

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const ID = '33333333-3333-4333-8333-333333333333';
const message = { nUserid: USER, nCaseid: CASE, cTitle: 'Shared', cMsg: 'A resource was shared', cType: 'CS', cEventKey: 'source:one', cToken: 'tok' } as any;

function fixture(key: 'on' | 'off' | 'fail' | 'throw', target: any = { type: 'case', caseId: CASE }) {
    const rowQuery = jest.fn(async (sql: string, _p: any[]): Promise<any> => {
        if (sql === NOTIFICATION_INSERT_SQL) return { success: true, data: [{ target, nNTid: ID }] };
        if (sql === CASE_KEY_SQL) {
            if (key === 'throw') throw new Error('db down');
            return key === 'fail' ? { success: false, error: 'db down' } : { success: true, data: [{ ok: key === 'on' }] };
        }
        return { success: true, data: [] };
    });
    const service = new NotificationService({ rowQuery } as never);
    const socket = { to: jest.fn().mockReturnThis(), emit: jest.fn() };
    service.setServer(socket as never);
    const push = jest.spyOn(service, 'notification').mockResolvedValue({ msg: 1, res: 'sent' });
    const keyCalls = () => rowQuery.mock.calls.filter(([s]) => s === CASE_KEY_SQL);
    const statusUpdates = () => rowQuery.mock.calls.filter(([s]) => /SET "cStatus"=\$3/.test(s));
    return { rowQuery, service, socket, push, keyCalls, statusUpdates };
}

describe('Activity card: the push asks Use notification inbox (D4 a)', () => {
    it('key on: socket and push as before; the key is asked for the recipient in the notice\'s case', async () => {
        const f = fixture('on');
        await expect(f.service.emit(message)).resolves.toBe(true);
        expect(f.keyCalls()).toEqual([[CASE_KEY_SQL, [CASE, USER, ACT.INBOX]]]);
        expect(f.socket.emit).toHaveBeenCalledTimes(1);
        expect(f.push).toHaveBeenCalledTimes(1);
        expect(f.statusUpdates()[0][1]).toEqual([ID, USER, 'C']);
    });

    it.each(['off', 'fail', 'throw'] as const)('key %s: saved, but no socket, no push and no push outcome', async (key) => {
        const f = fixture(key);
        await expect(f.service.emit(message)).resolves.toBe(true);
        expect(f.rowQuery.mock.calls[0][0]).toBe(NOTIFICATION_INSERT_SQL);
        expect(f.socket.emit).not.toHaveBeenCalled();
        expect(f.push).not.toHaveBeenCalled();
        expect(f.statusUpdates()).toHaveLength(0);
    });

    it('the case is the resolved target\'s, also when the message names none', async () => {
        const f = fixture('off');
        await f.service.emit({ ...message, nCaseid: undefined });
        expect(f.keyCalls()[0][1]).toEqual([CASE, USER, ACT.INBOX]);
        expect(f.socket.emit).not.toHaveBeenCalled();
    });

    it('a notice with no case is announced as before, without a key read', async () => {
        const f = fixture('off', { type: 'information' });
        await f.service.emit({ ...message, nCaseid: undefined });
        expect(f.keyCalls()).toHaveLength(0);
        expect(f.socket.emit).toHaveBeenCalledTimes(1);
        expect(f.push).toHaveBeenCalledTimes(1);
    });
});
