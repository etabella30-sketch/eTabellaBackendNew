import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { assertCaseWithinLimit, assertKeyWithinLimit } from './download-access';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const ENDED = { message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE };

/** Answers by which SQL asks: the admin look-up, the key's own cases (with bMember), or the cases of documents stored under the key. */
function dbWith(isAdmin: boolean, own: Array<{ nCaseid: string; bMember: boolean }> = [], doc: string[] = []) {
    return { rowQuery: jest.fn(async (sql: string, _params?: unknown[]) => {
        if (/bAdmin/.test(sql)) return { success: true, data: [{ bAdmin: isAdmin }] };
        if (/bMember/.test(sql)) return { success: true, data: own };
        return { success: true, data: doc.map((nCaseid) => ({ nCaseid })) };
    }) };
}
const queriesOf = (db: { rowQuery: jest.Mock }, re: RegExp) => db.rowQuery.mock.calls.filter(([sql]) => re.test(sql));
const gateAnswering = (verdict: any) => ({ check: jest.fn(async () => verdict) });

describe('download access limit helpers', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(() => { jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined); jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined); });
    afterAll(() => jest.restoreAllMocks());
    beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
    afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

    describe('assertCaseWithinLimit', () => {
        it('refuses an ended caller with the 403 body', async () => {
            const err: any = await assertCaseWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false) as any, USER, CASE).catch((e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(err.getResponse()).toEqual(ENDED);
        });
        it('lets an admin and a non-ended caller pass; the gate is asked about the case', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            await assertCaseWithinLimit(gate as any, dbWith(false) as any, USER, CASE);
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }]);
            const ended = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await expect(assertCaseWithinLimit(ended as any, dbWith(true) as any, USER, CASE)).resolves.toBeUndefined();
        });
        it('a failed check is a 503', async () => {
            const err: any = await assertCaseWithinLimit(gateAnswering({ kind: 'unavailable' }) as any, dbWith(false) as any, USER, CASE).catch((e) => e);
            expect(err).toBeInstanceOf(ServiceUnavailableException);
            expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
        });
        it('does nothing while the switch is off', async () => {
            delete process.env.CASE_ACCESS_ENFORCE;
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            const db = dbWith(false);
            await expect(assertCaseWithinLimit(gate as any, db as any, USER, CASE)).resolves.toBeUndefined();
            expect(gate.check).not.toHaveBeenCalled();
            expect(db.rowQuery).not.toHaveBeenCalled();
        });
    });

    describe('assertKeyWithinLimit', () => {
        const KEY = `doc/case${CASE}/a.pdf`;
        it('admin: no look-up at all (the middleware answer), and no gate call', async () => {
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            const db = dbWith(false);
            await assertKeyWithinLimit(gate as any, db as any, USER, KEY, true);
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(gate.check).not.toHaveBeenCalled();
        });
        it('with no middleware answer the admin look-up runs first and an admin stops there', async () => {
            const db = dbWith(true, [{ nCaseid: CASE, bMember: true }]);
            await assertKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, db as any, USER, KEY);
            expect(db.rowQuery).toHaveBeenCalledTimes(1);
            expect(queriesOf(db, /bAdmin/)).toHaveLength(1);
        });
        it('a member of the own case of the key: only that case is checked, the BundleDetail scan never runs', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            const db = dbWith(false, [{ nCaseid: CASE, bMember: true }], [OTHER]);
            await assertKeyWithinLimit(gate as any, db as any, USER, 'doc/case1131/dc_1.pdf', false);
            expect(queriesOf(db, /BundleDetail/)).toHaveLength(0);
            expect(queriesOf(db, /bMember/)[0][1]).toEqual([USER, null, 1131]);
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }]);
        });
        it('not a member of the case of the key (the second chance): the BundleDetail branch runs and its cases are checked too', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            const db = dbWith(false, [{ nCaseid: CASE, bMember: false }], [OTHER]);
            await assertKeyWithinLimit(gate as any, db as any, USER, KEY, false);
            const scan = queriesOf(db, /BundleDetail/);
            expect(scan).toHaveLength(1);
            expect(scan[0][1]).toEqual([USER, KEY]);
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }, { nCaseid: OTHER }]);
        });
        it('a key naming no existing case still takes the second chance', async () => {
            const gate = gateAnswering({ kind: 'ended', nCaseid: OTHER });
            const db = dbWith(false, [], [OTHER]);
            const err: any = await assertKeyWithinLimit(gate as any, db as any, USER, KEY, false).catch((e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(queriesOf(db, /BundleDetail/)).toHaveLength(1);
        });
        it('an ended caller is refused with the 403 body', async () => {
            const err: any = await assertKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false, [{ nCaseid: CASE, bMember: true }]) as any, USER, KEY, false).catch((e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(err.getResponse()).toEqual(ENDED);
        });
        it('a failed case look-up is a 503; a key that is not a case document is left to the existing gate', async () => {
            const bad = { rowQuery: jest.fn(async () => ({ success: false })) };
            const err: any = await assertKeyWithinLimit(gateAnswering({ kind: 'pass' }) as any, bad as any, USER, KEY, false).catch((e) => e);
            expect(err).toBeInstanceOf(ServiceUnavailableException);
            expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await expect(assertKeyWithinLimit(gate as any, dbWith(false) as any, USER, 'profile/users/a.png', false)).resolves.toBeUndefined();
            expect(gate.check).not.toHaveBeenCalled();
        });
        it('does nothing while the switch is off', async () => {
            delete process.env.CASE_ACCESS_ENFORCE;
            const db = dbWith(false, [{ nCaseid: CASE, bMember: true }]);
            await expect(assertKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, db as any, USER, KEY)).resolves.toBeUndefined();
            expect(db.rowQuery).not.toHaveBeenCalled();
        });
    });
});
