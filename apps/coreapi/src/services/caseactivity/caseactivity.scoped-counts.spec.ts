import { ForbiddenException } from '@nestjs/common';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { CaseactivityService } from './caseactivity.service';

/*
 * Finding S1 (2026-12-16, owner: Option B, D1-D3 (a)). Case Home's figures come from GET caseactivity/getBundledata,
 * getBundlesizes and getStoragedata. They counted the whole case (folders and files hidden from the caller, other
 * people's private folders, the S3 total of every upload). Now each route asks the scoped functions with the signed-in
 * caller (nMasterid, stamped by the sign-in middleware) and counts only what that caller can open:
 *  - getBundledata  -> et_activity_bundledata_scoped (2 cursors, same shapes; cursor 2 adds nBytes)
 *  - getBundlesizes -> et_case_bundle_sizes_scoped (same rows)
 *  - getStoragedata -> nBytes of et_activity_bundledata_scoped (D3 a: recorded sizes, no S3 listing)
 *  - D2 (a): no View case activity check (the figures only describe what the caller can open).
 */

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const USER = '11111111-1111-4111-8111-111111111111';

type Ref = { success: boolean; data?: any; error?: any };

function world(answer: (name: string) => Ref = () => ({ success: true, data: [] })) {
    const executeRef = jest.fn(async (name: string, _params: any): Promise<Ref> => answer(name));
    const rowQuery = jest.fn(async (_sql: string, _params?: any[]): Promise<any> => ({ success: false, error: 'unexpected SQL' }));
    const send = jest.fn(async () => { throw new Error('S3 must not be called'); });
    const service: CaseactivityService = Object.create(CaseactivityService.prototype);
    Object.assign(service, { db: { rowQuery, executeRef }, s3Client: { send } });
    return { service, executeRef, rowQuery, send };
}

const thrown = async (p: Promise<unknown>): Promise<any> => {
    try { await p; } catch (e) { return e; }
    throw new Error('did not throw');
};

const bundleData = {
    success: true,
    data: [
        [{ cType: 'PDF', nTotal: '3' }, { cType: 'DOCX', nTotal: '1' }],
        [{ nBids: '2', nBDids: '4', nBytes: '12345' }],
    ],
};

describe('Finding S1: Case Home counts only what the caller can open', () => {
    describe('getBundledata', () => {
        it('runs et_activity_bundledata_scoped with the case, the caller and 2 cursors, never the case-wide function', async () => {
            const w = world(() => bundleData);
            await expect(w.service.getBundledata({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual(bundleData.data);
            expect(w.executeRef).toHaveBeenCalledTimes(1);
            expect(w.executeRef).toHaveBeenCalledWith('activity_bundledata_scoped', { nCaseid: CASE, nMasterid: USER, ref: 2 });
        });

        it('sends only the case and the caller, whatever else the query carried', async () => {
            const w = world(() => bundleData);
            await w.service.getBundledata({ nCaseid: CASE, nMasterid: USER, nSesid: 'x' } as any);
            expect(w.executeRef.mock.calls[0][1]).toEqual({ nCaseid: CASE, nMasterid: USER, ref: 2 });
        });

        it('keeps the failure body when the function fails', async () => {
            const w = world(() => ({ success: false, error: 'boom' }));
            await expect(w.service.getBundledata({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual({ msg: -1, value: 'Failed to fetch', error: 'boom' });
        });
    });

    describe('getBundleSizes', () => {
        it('runs et_case_bundle_sizes_scoped with the case and the caller and answers its rows', async () => {
            const rows = [{ nBundleid: 'b', cBundletag: 'A', cBundlename: 'Pleadings', nDocs: '2', nBytes: '10' }];
            const w = world(() => ({ success: true, data: [rows] }));
            await expect(w.service.getBundleSizes({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual(rows);
            expect(w.executeRef).toHaveBeenCalledTimes(1);
            expect(w.executeRef).toHaveBeenCalledWith('case_bundle_sizes_scoped', { nCaseid: CASE, nMasterid: USER });
        });

        it('keeps the failure body when the function fails', async () => {
            const w = world(() => ({ success: false, error: 'boom' }));
            await expect(w.service.getBundleSizes({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual({ msg: -1, value: 'Failed to fetch', error: 'boom' });
        });
    });

    describe('getStorageSize', () => {
        it('answers the recorded bytes of the documents the caller can open, with no S3 listing', async () => {
            const w = world(() => bundleData);
            await expect(w.service.getStorageSize({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual({ msg: 1, totalSize: 12345 });
            expect(w.executeRef).toHaveBeenCalledWith('activity_bundledata_scoped', { nCaseid: CASE, nMasterid: USER, ref: 2 });
            expect(w.send).not.toHaveBeenCalled();
        });

        it('answers 0 bytes for a case with nothing the caller can open', async () => {
            const w = world(() => ({ success: true, data: [[], [{ nBids: '0', nBDids: '0', nBytes: '0' }]] }));
            await expect(w.service.getStorageSize({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual({ msg: 1, totalSize: 0 });
        });

        it.each([
            ['a failed function', { success: false, error: 'boom' }],
            ['no totals row', { success: true, data: [[]] }],
            ['no byte total', { success: true, data: [[], [{ nBids: '0', nBDids: '0' }]] }],
            ['a byte total that is not a number', { success: true, data: [[], [{ nBytes: 'abc' }]] }],
            ['a negative byte total', { success: true, data: [[], [{ nBytes: '-5' }]] }],
        ])('answers {msg:-1} (an unknown figure) for %s', async (_what, answer) => {
            const w = world(() => answer as Ref);
            await expect(w.service.getStorageSize({ nCaseid: CASE, nMasterid: USER })).resolves.toEqual({ msg: -1 });
            expect(w.send).not.toHaveBeenCalled();
        });
    });

    describe('the caller', () => {
        const calls: Array<[string, (s: CaseactivityService, b: any) => Promise<unknown>]> = [
            ['getBundledata', (s, b) => s.getBundledata(b)],
            ['getBundleSizes', (s, b) => s.getBundleSizes(b)],
            ['getStorageSize', (s, b) => s.getStorageSize(b)],
        ];

        it.each(calls)('%s refuses with 403 before any query when there is no signed-in caller', async (_name, call) => {
            for (const nMasterid of [undefined, '', 'not-a-uuid', 7]) {
                const w = world(() => bundleData);
                const e = await thrown(call(w.service, { nCaseid: CASE, nMasterid }));
                expect(e).toBeInstanceOf(ForbiddenException);
                expect(e.getResponse()).toEqual({ msg: -1, value: 'Case access required' });
                expect(w.executeRef).not.toHaveBeenCalled();
            }
        });

        it.each(calls)('%s refuses with 403 before any query when the case id is not a uuid', async (_name, call) => {
            const w = world(() => bundleData);
            const e = await thrown(call(w.service, { nCaseid: 'case-1', nMasterid: USER }));
            expect(e).toBeInstanceOf(ForbiddenException);
            expect(w.executeRef).not.toHaveBeenCalled();
        });

        it.each(calls)('%s asks no View case activity key (D2 a): every member keeps the figures', async (_name, call) => {
            const w = world(() => bundleData);
            await call(w.service, { nCaseid: CASE, nMasterid: USER });
            expect(w.rowQuery.mock.calls.some(([sql]) => sql === CASE_KEY_SQL)).toBe(false);
            expect(w.executeRef).toHaveBeenCalledTimes(1);
        });
    });
});
