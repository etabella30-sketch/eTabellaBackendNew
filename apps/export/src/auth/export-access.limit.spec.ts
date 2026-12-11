import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { assertDataExportWithinLimit, assertExportKeyWithinLimit, assertExportRerunWithinLimit } from './export-access';

const USER = '11111111-1111-4111-8111-111111111111';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const EXPORT = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const ENDED = { message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE };

function dbWith(isAdmin: boolean, caseRows: string[] = []) {
    return { rowQuery: jest.fn(async (sql: string, _params?: unknown[]) => /bAdmin/.test(sql)
        ? { success: true, data: [{ bAdmin: isAdmin }] }
        : { success: true, data: caseRows.map((nCaseid) => ({ nCaseid })) }) };
}
const gateAnswering = (verdict: any) => ({ check: jest.fn(async () => verdict) });

describe('export access limit helpers', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
    afterAll(() => jest.restoreAllMocks());
    beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
    afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

    describe('assertExportKeyWithinLimit (GET /download of an export file)', () => {
        it('asks the gate about the case(s) the recorded export belongs to; ended -> 403, admin and pass -> ok', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            const db = dbWith(false, [CASE]);
            await assertExportKeyWithinLimit(gate as any, db as any, USER, `export/ed${EXPORT}/a.pdf`);
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }]);
            expect(db.rowQuery.mock.calls.find(([sql]) => !/bAdmin/.test(sql))![1]).toEqual([`export/ed${EXPORT}/a.pdf`]);
            const err: any = await assertExportKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false, [CASE]) as any, USER, `export/ed${EXPORT}/a.pdf`).catch((e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(err.getResponse()).toEqual(ENDED);
            await expect(assertExportKeyWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(true, [CASE]) as any, USER, `export/ed${EXPORT}/a.pdf`)).resolves.toBeUndefined();
        });
        it('a failed look-up is a 503; a key that is not an export key is left to the existing gate', async () => {
            const bad = { rowQuery: jest.fn(async (sql: string, _params?: unknown[]) => /bAdmin/.test(sql) ? { success: true, data: [{ bAdmin: false }] } : { success: false }) };
            const err: any = await assertExportKeyWithinLimit(gateAnswering({ kind: 'pass' }) as any, bad as any, USER, `export/ed${EXPORT}/a.pdf`).catch((e) => e);
            expect(err).toBeInstanceOf(ServiceUnavailableException);
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await expect(assertExportKeyWithinLimit(gate as any, dbWith(false) as any, USER, 'doc/x/y')).resolves.toBeUndefined();
            expect(gate.check).not.toHaveBeenCalled();
        });
    });

    describe('assertExportRerunWithinLimit (export id; the gate finds the case through ExportMaster)', () => {
        it('names the export to the gate', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            await assertExportRerunWithinLimit(gate as any, dbWith(false) as any, USER, EXPORT);
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nExportid: EXPORT }]);
        });
        it('ended -> 403 body; failed -> 503; off -> nothing', async () => {
            const err: any = await assertExportRerunWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false) as any, USER, EXPORT).catch((e) => e);
            expect(err.getResponse()).toEqual(ENDED);
            const down: any = await assertExportRerunWithinLimit(gateAnswering({ kind: 'unavailable' }) as any, dbWith(false) as any, USER, EXPORT).catch((e) => e);
            expect(down).toBeInstanceOf(ServiceUnavailableException);
            delete process.env.CASE_ACCESS_ENFORCE;
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await expect(assertExportRerunWithinLimit(gate as any, dbWith(false) as any, USER, EXPORT)).resolves.toBeUndefined();
            expect(gate.check).not.toHaveBeenCalled();
        });
    });

    describe('assertDataExportWithinLimit (OutputDataExport id is not an ExportMaster id)', () => {
        it('reads the data export\'s case itself, then asks the gate', async () => {
            const gate = gateAnswering({ kind: 'pass' });
            const db = dbWith(false, [CASE]);
            await assertDataExportWithinLimit(gate as any, db as any, USER, EXPORT);
            const lookup = db.rowQuery.mock.calls.find(([sql]) => !/bAdmin/.test(sql))!;
            expect(lookup[0]).toContain('"OutputDataExport"');
            expect(lookup[1]).toEqual([EXPORT]);
            expect(gate.check).toHaveBeenCalledWith({ userId: USER, isAdmin: false }, [{ nCaseid: CASE }]);
        });
        it('ended -> 403 body; an id that is not a uuid is left to the existing gate', async () => {
            const err: any = await assertDataExportWithinLimit(gateAnswering({ kind: 'ended', nCaseid: CASE }) as any, dbWith(false, [CASE]) as any, USER, EXPORT).catch((e) => e);
            expect(err).toBeInstanceOf(ForbiddenException);
            expect(err.getResponse()).toEqual(ENDED);
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await expect(assertDataExportWithinLimit(gate as any, dbWith(false) as any, USER, 'nope')).resolves.toBeUndefined();
            expect(gate.check).not.toHaveBeenCalled();
        });
    });
    describe('the admin answer is taken first', () => {
        it('isAdmin=true: no look-up at all, no gate call (key, rerun and data-export helpers)', async () => {
            const db = dbWith(false, [CASE]);
            const gate = gateAnswering({ kind: 'ended', nCaseid: CASE });
            await assertExportKeyWithinLimit(gate as any, db as any, USER, `export/ed${EXPORT}/a.pdf`, true);
            await assertExportRerunWithinLimit(gate as any, db as any, USER, EXPORT, true);
            await assertDataExportWithinLimit(gate as any, db as any, USER, EXPORT, true);
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(gate.check).not.toHaveBeenCalled();
        });
        it('isAdmin=false: the UserMaster query is skipped, the gate is asked', async () => {
            const db = dbWith(true, [CASE]);
            const gate = gateAnswering({ kind: 'pass' });
            await assertExportKeyWithinLimit(gate as any, db as any, USER, `export/ed${EXPORT}/a.pdf`, false);
            expect(db.rowQuery.mock.calls.some(([sql]) => /bAdmin/.test(sql))).toBe(false);
            expect(gate.check).toHaveBeenCalledTimes(1);
        });
    });
});
