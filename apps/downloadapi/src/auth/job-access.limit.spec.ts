import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { assertJobAccess, assertJobWithinLimit, JOB_CASE_SQL } from './job-access';

const USER = '11111111-1111-4111-8111-111111111111';
const JOB = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ENDED = { message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE };

function dbWith(isAdmin: boolean, allowed = true) {
    return { rowQuery: jest.fn(async (sql: string, _p?: unknown[]) => {
        // The membership statement also carries "bAdmin" and "nCaseid" (for the ED step), so match it first.
        if (/bAllowed/.test(sql)) return { success: true, data: [{ bAllowed: allowed, bAdmin: false, nCaseid: CASE }] };
        if (/bAdmin/.test(sql)) return { success: true, data: [{ bAdmin: isAdmin }] };
        return { success: true, data: [{ nCaseid: CASE }] };
    }) };
}
const gateAnswering = (verdict: any) => ({ check: jest.fn(async () => verdict) });

describe('download job access limit', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(() => { jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined); jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined); });
    afterAll(() => jest.restoreAllMocks());
    beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
    afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

    it('assertJobAccess, after its own check, refuses an ended caller with the 403 body and asks about the job\'s case', async () => {
        const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
        const db = dbWith(false);
        const err: any = await assertJobAccess(db as any, USER, JOB, { gate, isAdmin: false }).catch((e) => e);
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual(ENDED);
        expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }]);
        expect(db.rowQuery.mock.calls.find(([sql]) => sql === JOB_CASE_SQL)![1]).toEqual([JOB]);
    });
    it('a refused membership check is still refused first, and the limit is not asked', async () => {
        const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
        const err: any = await assertJobAccess(dbWith(false, false) as any, USER, JOB, { gate, isAdmin: false }).catch((e) => e);
        expect(err.getResponse()).toEqual({ msg: -1, value: 'You are not permitted to download this package' });
        expect(gate.check).not.toHaveBeenCalled();
    });
    it('an admin (middleware answer) passes with no job-case look-up; a non-ended caller passes', async () => {
        const db = dbWith(false);
        await assertJobWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, db as any, USER, JOB, true);
        expect(db.rowQuery).not.toHaveBeenCalled();
        await expect(assertJobWithinLimit(gateAnswering({ kind: 'pass' }) as any, dbWith(false) as any, USER, JOB, false)).resolves.toBeUndefined();
    });
    it('a failed check or look-up is a 503', async () => {
        const err: any = await assertJobWithinLimit(gateAnswering({ kind: 'unavailable' }) as any, dbWith(false) as any, USER, JOB, false).catch((e) => e);
        expect(err).toBeInstanceOf(ServiceUnavailableException);
        const bad = { rowQuery: jest.fn(async () => ({ success: false })) };
        const err2: any = await assertJobWithinLimit(gateAnswering({ kind: 'pass' }) as any, bad as any, USER, JOB, false).catch((e) => e);
        expect(err2.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
    });
    it('does nothing while the switch is off', async () => {
        delete process.env.CASE_ACCESS_ENFORCE;
        const db = dbWith(false);
        await assertJobWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, db as any, USER, JOB);
        expect(db.rowQuery).not.toHaveBeenCalled();
    });
});
