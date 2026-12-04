import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { assertCaseWithinLimit, assertKeyWithinLimit } from './download-access';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const ENDED = { message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE };

/** db: the first answer is the admin look-up, the rest are case look-ups. */
function dbWith(isAdmin: boolean, caseRows: string[] = []) {
    return { rowQuery: jest.fn(async (sql: string, _params?: unknown[]) => /bAdmin/.test(sql)
        ? { success: true, data: [{ bAdmin: isAdmin }] }
        : { success: true, data: caseRows.map((nCaseid) => ({ nCaseid })) }) };
}
const gateAnswering = (verdict: any) => ({ check: jest.fn(async () => verdict) });

describe('download access limit helpers', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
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
        it('checks every case the key could belong to: the uuid case, the legacy-integer case and the case(s) of a document stored under that key', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            const db = dbWith(false, [CASE, OTHER]);
            await assertKeyWithinLimit(gate as any, db as any, USER, 'doc/case1131/dc_1.pdf');
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }, { nCaseid: OTHER }]);
            const caseLookup = db.rowQuery.mock.calls.find(([sql]) => !/bAdmin/.test(sql))!;
            expect(caseLookup[1]).toEqual([USER, null, 1131, 'doc/case1131/dc_1.pdf']);
        });
        it('a uuid key passes its case to the look-up', async () => {
            const db = dbWith(false, [CASE]);
            await assertKeyWithinLimit(gateAnswering({ kind: 'pass' }) as any, db as any, USER, `doc/case${CASE.toUpperCase()}/a.pdf`);
            expect(db.rowQuery.mock.calls.find(([sql]) => !/bAdmin/.test(sql))![1]).toEqual([USER, CASE, null, `doc/case${CASE.toUpperCase()}/a.pdf`]);
        });
        it('an ended caller is refused; an admin passes', async () => {
            const err: any = await assertKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false, [CASE]) as any, USER, `doc/case${CASE}/a.pdf`).catch((e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(err.getResponse()).toEqual(ENDED);
            await expect(assertKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(true, [CASE]) as any, USER, `doc/case${CASE}/a.pdf`)).resolves.toBeUndefined();
        });
        it('a failed case look-up is a 503; a key that is not a case document is left to the existing gate', async () => {
            const bad = { rowQuery: jest.fn(async (sql: string, _params?: unknown[]) => /bAdmin/.test(sql) ? { success: true, data: [{ bAdmin: false }] } : { success: false }) };
            const err: any = await assertKeyWithinLimit(gateAnswering({ kind: 'pass' }) as any, bad as any, USER, `doc/case${CASE}/a.pdf`).catch((e) => e);
            expect(err).toBeInstanceOf(ServiceUnavailableException);
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await expect(assertKeyWithinLimit(gate as any, dbWith(false) as any, USER, 'profile/users/a.png')).resolves.toBeUndefined();
            expect(gate.check).not.toHaveBeenCalled();
        });
        it('does nothing while the switch is off', async () => {
            delete process.env.CASE_ACCESS_ENFORCE;
            const db = dbWith(false, [CASE]);
            await expect(assertKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, db as any, USER, `doc/case${CASE}/a.pdf`)).resolves.toBeUndefined();
            expect(db.rowQuery).not.toHaveBeenCalled();
        });
    });
});
