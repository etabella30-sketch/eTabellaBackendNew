import { ForbiddenException, ServiceUnavailableException } from '@nestjs/common';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access';
import { ACT, ACT_ALLOWED_CASES_SQL, ACT_DENIED } from '@app/global/utility/module-permission/activity-keys';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { CaseactivityService } from './caseactivity.service';
import { ATTENTION_ACCESS, ATTENTION_LIST, ATTENTION_SUMMARY } from './attention-documents.query';

/*
 * Activity and notifications card, Task S1 (plan docs/superpowers/plans/2026-12-13-activity-and-notifications-card.md
 * in the front-end repo): View case activity (act.view_case_activity) on the coreapi activity routes.
 *  - D1 (a): attention-summary and attention-documents ask it after their access checks.
 *  - D7 (a): the old Case Activity Log routes ask it in the named case; getcasels lists only the cases where it is on.
 *  - D5 (a), finding Y1: getuserlog shows only your own log, or anyone's to a super admin; anyone else 403 before the SP.
 */

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const CASE2 = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const ON = '11111111-1111-4111-8111-111111111111'; // member, key on in CASE
const OFF = '55555555-5555-4555-8555-555555555555'; // member, key off in CASE
const ADMIN = '22222222-2222-4222-8222-222222222222';
const OTHER = '33333333-3333-4333-8333-333333333333';

function world(opts: { keyDown?: boolean } = {}) {
    const keyOn = (c: string, u: string) => u === ADMIN || (u === ON && c === CASE);
    const rowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
        if (sql === ATTENTION_ACCESS) return { success: true, data: [{ allowed: true }] };
        if (sql === CASE_ACCESS_ADMIN_SQL) return { success: true, data: [{ bAdmin: p[0] === ADMIN }] };
        if (sql === ATTENTION_SUMMARY) return { success: true, data: [{ documentsAddedToday: 1, documentsUpdatedYesterday: 0 }] };
        if (sql === ATTENTION_LIST) return { success: true, data: [{ total: 0, rows: [] }] };
        if (opts.keyDown) return { success: false, error: 'db down' };
        if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: p[1] !== ADMIN }] };
        if (sql === CASE_KEY_SQL) return { success: true, data: [{ ok: keyOn(p[0], p[1]) }] };
        if (sql === ACT_ALLOWED_CASES_SQL) {
            return { success: true, data: (p[1] as string[]).filter((c) => keyOn(c, p[0])).map((c) => ({ nCaseid: c })) };
        }
        return { success: false, error: 'unexpected SQL' };
    });
    const executeRef = jest.fn(async (name: string) => {
        if (name === 'activity_casels') {
            return { success: true, data: [[{ nCaseid: CASE, cCasename: 'A' }, { nCaseid: CASE2, cCasename: 'B' }]] };
        }
        if (name === 'activity_paginate_scandata') return { success: true, data: [[]] };
        return { success: true, data: [[{ row: name }]] };
    });
    const gate = { check: jest.fn(async () => ({ kind: 'pass' })) };
    const service: CaseactivityService = Object.create(CaseactivityService.prototype);
    Object.assign(service, { db: { rowQuery, executeRef }, gate, dwexcel: { generateExcel: jest.fn(async () => 'x.xlsx') } });
    const ran = (name: string) => executeRef.mock.calls.some(([n]) => n === name);
    return { service, rowQuery, executeRef, ran };
}

const refusedBody = { msg: -1, value: ACT_DENIED[ACT.VIEW], message: ACT_DENIED[ACT.VIEW], cCode: 'permission_denied', cKey: ACT.VIEW };
const thrown = async (p: Promise<unknown>): Promise<any> => {
    try { await p; } catch (e) { return e; }
    throw new Error('did not throw');
};

describe('Activity card: coreapi activity routes', () => {
    describe('D1: attention-summary and attention-documents', () => {
        const summary = (u: string) => ({ nCaseid: CASE, nMasterid: u, day: '2026-09-15', timeZone: 'UTC' });
        const docs = (u: string) => ({ nCaseid: CASE, nMasterid: u, kind: 'added', from: '2026-09-14T00:00:00Z', to: '2026-09-15T00:00:00Z', asOf: '2026-09-15T00:00:00Z' });

        it('refuse with 403 and the key sentence when View case activity is off, before the data query', async () => {
            const w = world();
            const e1 = await thrown(w.service.attentionSummary(summary(OFF)));
            expect(e1).toBeInstanceOf(ForbiddenException);
            expect(e1.getResponse()).toEqual(refusedBody);
            const e2 = await thrown(w.service.attentionDocuments(docs(OFF)));
            expect(e2.getResponse()).toEqual(refusedBody);
            expect(w.rowQuery.mock.calls.some(([s]) => s === ATTENTION_SUMMARY || s === ATTENTION_LIST)).toBe(false);
        });

        it('answer when it is on, and for a super admin', async () => {
            const w = world();
            await expect(w.service.attentionSummary(summary(ON))).resolves.toMatchObject({ documentsAddedToday: 1 });
            await expect(w.service.attentionDocuments(docs(ADMIN))).resolves.toMatchObject({ total: 0 });
        });

        it('answer 503 when the key cannot be read', async () => {
            const e = await thrown(world({ keyDown: true }).service.attentionSummary(summary(ON)));
            expect(e).toBeInstanceOf(ServiceUnavailableException);
        });
    });

    describe('D7: the old Case Activity Log routes', () => {
        const routes: [string, string, (s: CaseactivityService, b: any) => Promise<any>][] = [
            ['getuserls', 'activity_userls', (s, b) => s.getUserls(b)],
            ['getsessionls', 'activity_session', (s, b) => s.getSessionls(b)],
            ['getConnections', 'activity_connections', (s, b) => s.getConnections({ ...b, nSesid: CASE2 })],
            ['getScandata', 'activity_scandata', (s, b) => s.getScandata(b)],
            ['scan_paginate', 'activity_paginate_scan', (s, b) => s.getScan_paginate({ ...b, jBundles: '[]' })],
            ['downlaodscan_paginate', 'activity_paginate_scandata', (s, b) => s.downlaodscan_paginate({ ...b, jBundles: '[]' })],
        ];

        it.each(routes)('%s: 403 with the key sentence when it is off; the function never runs', async (_r, fn, call) => {
            const w = world();
            const e = await thrown(call(w.service, { nCaseid: CASE, nMasterid: OFF }));
            expect(e).toBeInstanceOf(ForbiddenException);
            expect(e.getResponse()).toEqual(refusedBody);
            expect(w.ran(fn)).toBe(false);
        });

        it.each(routes)('%s: runs when it is on in the named case', async (_r, fn, call) => {
            const w = world();
            await call(w.service, { nCaseid: CASE, nMasterid: ON });
            expect(w.ran(fn)).toBe(true);
        });

        it.each(routes)('%s: a key on in another case does not count', async (_r, fn, call) => {
            const w = world();
            await expect(call(w.service, { nCaseid: CASE2, nMasterid: ON })).rejects.toBeInstanceOf(ForbiddenException);
            expect(w.ran(fn)).toBe(false);
        });

        it('getcasels lists only the cases where View case activity is on', async () => {
            const w = world();
            await expect(w.service.getCasels({ nMasterid: ON })).resolves.toEqual([{ nCaseid: CASE, cCasename: 'A' }]);
            await expect(w.service.getCasels({ nMasterid: ADMIN })).resolves.toHaveLength(2);
        });

        it('getcasels answers 503 when the key list cannot be read (no list)', async () => {
            const e = await thrown(world({ keyDown: true }).service.getCasels({ nMasterid: ON }));
            expect(e).toBeInstanceOf(ServiceUnavailableException);
        });
    });

    describe('D5 (Y1): getuserlog', () => {
        const log = (caller: string, nUserid: string) =>
            ({ nUserid, nCaseid: CASE, cType: 'L' as any, pageNumber: 1 as any, nMasterid: caller, startDt: '', endDt: '' });

        it('refuses anyone else\'s log with 403 before the function runs', async () => {
            const w = world();
            const e = await thrown(w.service.getUserLog(log(ON, OTHER), false));
            expect(e).toBeInstanceOf(ForbiddenException);
            expect(e.getResponse()).toMatchObject({ msg: -1, cCode: 'permission_denied' });
            expect(w.ran('activity_userLog')).toBe(false);
        });

        it('shows your own log when View case activity is on', async () => {
            const w = world();
            await w.service.getUserLog(log(ON, ON), false);
            expect(w.ran('activity_userLog')).toBe(true);
        });

        it('your own log still needs View case activity in the case', async () => {
            const w = world();
            await expect(w.service.getUserLog(log(OFF, OFF), false)).rejects.toBeInstanceOf(ForbiddenException);
            expect(w.ran('activity_userLog')).toBe(false);
        });

        it('shows anyone\'s log to a super admin (flag from the sign-in, or read from UserMaster)', async () => {
            const w = world();
            await w.service.getUserLog(log(ADMIN, OTHER), true);
            await w.service.getUserLog(log(ADMIN, OTHER), undefined);
            expect(w.executeRef.mock.calls.filter(([n]) => n === 'activity_userLog')).toHaveLength(2);
        });

        it('a user id in another case is the same person (letter case ignored)', async () => {
            const w = world();
            await w.service.getUserLog(log(ON, ON.toUpperCase()), false);
            expect(w.ran('activity_userLog')).toBe(true);
        });
    });
});
