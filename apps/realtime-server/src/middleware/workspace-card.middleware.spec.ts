import { WORK, WORK_DENIED } from '@app/global/utility/module-permission/workspace-keys';
import { CARD_NOT_CHECKED } from '@app/global/utility/module-permission/card-key-check';
import { WorkspaceCardMiddleware } from './workspace-card.middleware';
import { WORKSPACE_RT_ROUTES, workspaceRtRouteOf } from './workspace-card.routes';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const FACT = '33333333-3333-4333-8333-333333333333';

/** A fake DbService answering by SQL text: membership, key checks, the fact's case, the old-code row. */
function fakeDb(opts: { member?: boolean; allowed?: (nCaseid: string, key: string) => boolean; refCases?: string[]; denied?: string[]; fail?: RegExp } = {}) {
    const calls: { text: string; params: any[] }[] = [];
    const rowQuery = jest.fn(async (text: string, params: any[] = []) => {
        calls.push({ text, params });
        if (opts.fail && opts.fail.test(text)) return { success: false, error: 'boom' };
        if (/et_my_case_allows/.test(text)) return { success: true, data: [{ ok: (opts.allowed ?? (() => true))(params[0], params[2]) }] };
        if (/"TeamRelation"/.test(text) && /AS ok/.test(text)) return { success: true, data: [{ ok: opts.member ?? true }] };
        if (/unnest\(\$1::uuid\[\]\)/.test(text)) return { success: true, data: (opts.refCases ?? []).map((nCaseid) => ({ nCaseid })) };
        throw new Error(`unexpected SQL: ${text}`);
    });
    const executeRef = jest.fn(async () => ({ success: true, data: [[{ jPermission: opts.denied ?? [], jEnforced: opts.denied ?? [] }]] }));
    return { db: { rowQuery, executeRef } as any, calls };
}

function run(db: any, req: Record<string, unknown>) {
    const res: any = { statusCode: 200, body: undefined };
    res.status = jest.fn((code: number) => { res.statusCode = code; return res; });
    res.json = jest.fn((body: unknown) => { res.body = body; return res; });
    const next = jest.fn();
    const full = { method: 'POST', originalUrl: '/team-setup/uimode', body: {}, query: {}, user: { userId: USER, isAdmin: false }, ...req };
    return new WorkspaceCardMiddleware(db).use(full as any, res, next).then(() => ({ res, next }));
}

describe('realtime-server Workspace card routes', () => {
    it('the Advanced mode switch and both fact task reads', () => {
        expect(WORKSPACE_RT_ROUTES.map((r) => `${r.method} ${r.path} ${r.base}`)).toEqual([
            `POST team-setup/uimode ${WORK.ADVANCED}`,
            `GET fact/facttask ${WORK.VIEW_TASKS}`,
            `GET factsheet/tasks ${WORK.VIEW_TASKS}`,
        ]);
        expect(workspaceRtRouteOf('GET', '/realtimeapi/factsheet/tasks?nFSid=x')?.path).toBe('factsheet/tasks');
        expect(workspaceRtRouteOf('GET', '/team-setup/uimode')).toBeUndefined();
    });
});

describe('realtime-server WorkspaceCardMiddleware', () => {
    it('a route of no Workspace key passes untouched (no SQL)', async () => {
        const { db, calls } = fakeDb();
        const { next } = await run(db, { method: 'GET', originalUrl: '/team-setup/uimode', query: { nCaseid: CASE } });
        expect(next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('a super admin and a venue box (edge token) are not asked', async () => {
        const { db, calls } = fakeDb({ allowed: () => false });
        expect((await run(db, { isAdmin: true, body: { nCaseid: CASE, cUIMode: 'A' } })).next).toHaveBeenCalled();
        expect((await run(db, { edge: { userId: USER }, body: { nCaseid: CASE, cUIMode: 'A' } })).next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('switching to Advanced needs Use Advanced mode; back to Essential is never checked', async () => {
        const { db } = fakeDb({ allowed: (_c, key) => key !== WORK.ADVANCED });
        const refused = await run(db, { body: { nCaseid: CASE, cUIMode: 'A' } });
        expect(refused.next).not.toHaveBeenCalled();
        expect(refused.res.statusCode).toBe(403);
        expect(refused.res.body).toEqual(expect.objectContaining({ msg: -1, value: WORK_DENIED[WORK.ADVANCED], cKey: WORK.ADVANCED }));
        const essential = fakeDb({ allowed: () => false });
        expect((await run(essential.db, { body: { nCaseid: CASE, cUIMode: 'E' } })).next).toHaveBeenCalled();
        expect(essential.calls).toHaveLength(0);
    });

    it('the token user is checked, never one the body names', async () => {
        const { db, calls } = fakeDb();
        await run(db, { body: { nCaseid: CASE, cUIMode: 'A', nMasterid: '99999999-9999-4999-8999-999999999999' } });
        const keyCall = calls.find((c) => /et_my_case_allows/.test(c.text));
        expect(keyCall?.params).toEqual([CASE, USER, WORK.ADVANCED]);
    });

    it('a fact task read needs View tasks (old code TS, switch rule only: D3) in the fact\'s stored case', async () => {
        const off = fakeDb({ refCases: [CASE], denied: ['TS'] });
        const refused = await run(off.db, { method: 'GET', originalUrl: '/realtimeapi/factsheet/tasks', query: { nFSid: FACT } });
        expect(refused.res.statusCode).toBe(403);
        expect(refused.res.body.value).toBe(WORK_DENIED[WORK.VIEW_TASKS]);
        expect(off.calls.find((c) => /unnest/.test(c.text))?.params).toEqual([[FACT]]);
        expect((await run(fakeDb({ refCases: [CASE], denied: ['TS'] }).db, { method: 'GET', originalUrl: '/fact/facttask', query: { nFSid: FACT } })).res.statusCode).toBe(403);
        const catalogueOnly = fakeDb({ refCases: [CASE], allowed: (_c, key) => key !== WORK.VIEW_TASKS });
        expect((await run(catalogueOnly.db, { method: 'GET', originalUrl: '/fact/facttask', query: { nFSid: FACT } })).next).toHaveBeenCalled();
        const ok = fakeDb({ refCases: [CASE] });
        expect((await run(ok.db, { method: 'GET', originalUrl: '/fact/facttask', query: { nFSid: FACT } })).next).toHaveBeenCalled();
    });

    it('a person with no active team row keeps today\'s rule; a failed read is 503; no signed-in user is refused', async () => {
        const assignee = fakeDb({ member: false, allowed: () => false });
        expect((await run(assignee.db, { body: { nCaseid: CASE, cUIMode: 'A' } })).next).toHaveBeenCalled();
        const down = fakeDb({ fail: /unnest/ });
        const failed = await run(down.db, { method: 'GET', originalUrl: '/factsheet/tasks', query: { nFSid: FACT } });
        expect(failed.res.statusCode).toBe(503);
        expect(failed.res.body.message).toBe(CARD_NOT_CHECKED);
        const anon = fakeDb();
        const noUser = await run(anon.db, { user: undefined, body: { nCaseid: CASE, cUIMode: 'A' } });
        expect(noUser.res.statusCode).toBe(403);
        expect(noUser.res.body.cKey).toBe(WORK.ADVANCED);
    });
});
