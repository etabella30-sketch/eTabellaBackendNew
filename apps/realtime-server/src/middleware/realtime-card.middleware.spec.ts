import { RT, RT_DENIED } from '@app/global/utility/module-permission/realtime-keys';
import { CARD_NOT_CHECKED } from '@app/global/utility/module-permission/card-key-check';
import { LIVE_SESSION_MAX_AGE_HOURS } from '../services/session/session-access-gate';
import { REALTIME_QUICK_MARK_SESSION_SQL, REALTIME_SESSION_SQL } from './realtime-card-check';
import { RealtimeCardMiddleware } from './realtime-card.middleware';
import { REALTIME_ROUTES, realtimeRouteOf } from './realtime-card.routes';

const CASE = '11111111-1111-4111-8111-111111111111';
const OTHER_CASE = '44444444-4444-4444-8444-444444444444';
const USER = '22222222-2222-4222-8222-222222222222';
const LIVE = '33333333-3333-4333-8333-333333333333';
const ENDED = '55555555-5555-4555-8555-555555555555';
const HID = '66666666-6666-4666-8666-666666666666';
const DOC = '77777777-7777-4777-8777-777777777777';

interface Session { nSesid: string; nCaseid: string; bLive: boolean }
const SESSIONS: Session[] = [
    { nSesid: LIVE, nCaseid: CASE, bLive: true },
    { nSesid: ENDED, nCaseid: CASE, bLive: false },
];

/** A fake DbService answering by SQL text: sessions, quick marks, membership, key checks, the old-code row. */
function fakeDb(opts: {
    member?: boolean; allowed?: (nCaseid: string, key: string) => boolean; denied?: string[]; enforced?: string[];
    sessions?: Session[]; markSessions?: Record<string, string>; fail?: RegExp;
} = {}) {
    const calls: { text: string; params: any[] }[] = [];
    const sessions = opts.sessions ?? SESSIONS;
    const rowQuery = jest.fn(async (text: string, params: any[] = []) => {
        calls.push({ text, params });
        if (opts.fail && opts.fail.test(text)) return { success: false, error: 'boom' };
        if (text === REALTIME_SESSION_SQL) {
            const ids = (params[0] as string[]).map((s) => s.toLowerCase());
            return { success: true, data: sessions.filter((s) => ids.includes(s.nSesid)) };
        }
        if (text === REALTIME_QUICK_MARK_SESSION_SQL) {
            const ids = params[0] as string[];
            return { success: true, data: ids.map((h) => opts.markSessions?.[h]).filter(Boolean).map((nSesid) => ({ nSesid })) };
        }
        if (/et_my_case_allows/.test(text)) return { success: true, data: [{ ok: (opts.allowed ?? (() => true))(params[0], params[2]) }] };
        if (/"TeamRelation"/.test(text) && /AS ok/.test(text)) return { success: true, data: [{ ok: opts.member ?? true }] };
        throw new Error(`unexpected SQL: ${text}`);
    });
    const executeRef = jest.fn(async () => ({
        success: true, data: [[{ jPermission: opts.denied ?? [], jEnforced: opts.enforced ?? opts.denied ?? [] }]],
    }));
    return { db: { rowQuery, executeRef } as any, calls };
}

function run(db: any, req: Record<string, unknown>) {
    const res: any = { statusCode: 200, body: undefined };
    res.status = jest.fn((code: number) => { res.statusCode = code; return res; });
    res.json = jest.fn((body: unknown) => { res.body = body; return res; });
    const next = jest.fn();
    const full = { method: 'POST', originalUrl: '/fact/captureline', body: {}, query: {}, user: { userId: USER, isAdmin: false }, ...req };
    return new RealtimeCardMiddleware(db).use(full as any, res, next).then(() => ({ res, next }));
}
const refusedWith = (out: { res: any; next: jest.Mock }, key: string) => {
    expect(out.next).not.toHaveBeenCalled();
    expect(out.res.statusCode).toBe(403);
    expect(out.res.body).toEqual({ msg: -1, value: RT_DENIED[key], message: RT_DENIED[key], cCode: 'permission_denied', cKey: key });
};
const keyCalls = (calls: { text: string; params: any[] }[]) => calls.filter((c) => /et_my_case_allows/.test(c.text)).map((c) => c.params);

describe('realtime-server Realtime card routes', () => {
    it('the routes and the key each is about', () => {
        expect(REALTIME_ROUTES.map((r) => `${r.method} ${r.path} ${r.base}`)).toEqual([
            `POST fact/captureline ${RT.QUICK_MARK}`,
            `POST fact/insertHighlights ${RT.QUICK_MARK}`,
            `POST issue/insertHighlights ${RT.QUICK_MARK}`,
            `POST fact/deleteHighlights ${RT.QUICK_MARK}`,
            `DELETE issue/deleteHighlights ${RT.QUICK_MARK}`,
            `POST issue/removemultihighlights ${RT.QUICK_MARK}`,
            `POST fact/insertquickfact ${RT.MARK}`,
            `POST fact/insertfact ${RT.MARK}`,
            `POST doclink/insertdoc ${RT.MARK}`,
            `GET feed/pages/total ${RT.LIVE_FEED}`,
            `GET feed/pages/data ${RT.LIVE_FEED}`,
            `GET feed/annotations ${RT.LIVE_FEED}`,
            `GET session/sessiondata ${RT.LIVE_FEED}`,
            `GET session/SessionDataV2 ${RT.LIVE_FEED}`,
            `POST session/warnack ${RT.ACK_WARNINGS}`,
        ]);
        expect(realtimeRouteOf('POST', '/realtimeapi/fact/captureline')?.path).toBe('fact/captureline');
        expect(realtimeRouteOf('GET', '/realtimeapi/feed/pages/data?nSesid=x')?.path).toBe('feed/pages/data');
        expect(realtimeRouteOf('GET', '/fact/captureline')).toBeUndefined();
        expect(realtimeRouteOf('POST', '/fact/quickfactupdate')).toBeUndefined();
    });

    it('the session read is the live rule of session-access-gate (LIVE_SESSIONS_SQL), with each session\'s case', () => {
        expect(REALTIME_SESSION_SQL).toContain(`r."cStatus" IN ('R', 'A', 'L')`);
        expect(REALTIME_SESSION_SQL).toContain('"nCaseid"');
        expect(REALTIME_QUICK_MARK_SESSION_SQL).toContain('"RHighlights"');
        expect(REALTIME_QUICK_MARK_SESSION_SQL).toContain('"nSessionId"');
    });
});

describe('realtime-server RealtimeCardMiddleware', () => {
    it('a route of no Realtime key passes untouched (no SQL)', async () => {
        const { db, calls } = fakeDb();
        const { next } = await run(db, { originalUrl: '/fact/quickfactupdate', body: { nSesid: LIVE } });
        expect(next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('a super admin and a venue box (edge token) are not asked', async () => {
        const { db, calls } = fakeDb({ allowed: () => false });
        expect((await run(db, { user: { userId: USER, isAdmin: true }, isAdmin: true, body: { nCaseid: CASE, nSesid: LIVE } })).next).toHaveBeenCalled();
        expect((await run(db, { edge: { userId: USER }, body: { nCaseid: CASE, nSesid: LIVE } })).next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    describe('Quick Mark (D4: on top of the Reader keys, which ReaderCardMiddleware asks)', () => {
        it('captureline needs Quick Mark in the named case and in the session\'s case', async () => {
            const off = fakeDb({ allowed: (_c, key) => key !== RT.QUICK_MARK });
            refusedWith(await run(off.db, { body: { nCaseid: CASE, nSesid: LIVE } }), RT.QUICK_MARK);
            const on = fakeDb();
            expect((await run(on.db, { body: { nCaseid: CASE, nSesid: LIVE } })).next).toHaveBeenCalled();
            expect(keyCalls(on.calls)).toEqual([[CASE, USER, RT.QUICK_MARK]]);
        });

        it('captureline is a Realtime-only route: an ended session asks the key too', async () => {
            const off = fakeDb({ allowed: () => false });
            refusedWith(await run(off.db, { body: { nCaseid: CASE, nSesid: ENDED } }), RT.QUICK_MARK);
        });

        it('captureline in a case where the key is off, through another case\'s session: refused', async () => {
            const { db } = fakeDb({ allowed: (c) => c !== OTHER_CASE, sessions: [{ nSesid: LIVE, nCaseid: OTHER_CASE, bLive: true }] });
            refusedWith(await run(db, { body: { nCaseid: CASE, nSesid: LIVE } }), RT.QUICK_MARK);
        });

        it('a quick mark on a live session (insertHighlights) needs the key; on an ended session it does not', async () => {
            const off = fakeDb({ allowed: () => false });
            refusedWith(await run(off.db, { body: { nCaseid: CASE, nSessionid: LIVE } }), RT.QUICK_MARK);
            refusedWith(await run(off.db, { originalUrl: '/issue/insertHighlights', body: { nCaseid: CASE, nSessionid: LIVE } }), RT.QUICK_MARK);
            const ended = fakeDb({ allowed: () => false });
            expect((await run(ended.db, { originalUrl: '/fact/insertHighlights', body: { nCaseid: CASE, nSessionid: ENDED } })).next).toHaveBeenCalled();
            expect(keyCalls(ended.calls)).toEqual([]);
        });

        it('removing a quick mark takes its session from the stored mark (nHid / jHids), never the body', async () => {
            const off = fakeDb({ allowed: () => false, markSessions: { [HID]: LIVE } });
            refusedWith(await run(off.db, { originalUrl: '/fact/deleteHighlights', body: { nHid: HID, nSessionid: ENDED } }), RT.QUICK_MARK);
            refusedWith(await run(off.db, { method: 'DELETE', originalUrl: '/issue/deleteHighlights', body: { nHid: HID } }), RT.QUICK_MARK);
            refusedWith(await run(off.db, { originalUrl: '/issue/removemultihighlights', body: { jHids: JSON.stringify([HID]) } }), RT.QUICK_MARK);
            const ended = fakeDb({ allowed: () => false, markSessions: { [HID]: ENDED } });
            expect((await run(ended.db, { originalUrl: '/fact/deleteHighlights', body: { nHid: HID, nSessionid: LIVE } })).next).toHaveBeenCalled();
        });
    });

    describe('Mark in Realtime (D4): a mark on a LIVE session', () => {
        for (const url of ['/fact/insertquickfact', '/fact/insertfact', '/doclink/insertdoc']) {
            it(`${url} on a live session needs Mark in Realtime`, async () => {
                const off = fakeDb({ allowed: (_c, key) => key !== RT.MARK });
                refusedWith(await run(off.db, { originalUrl: url, body: { nCaseid: CASE, nSesid: LIVE } }), RT.MARK);
                const on = fakeDb();
                expect((await run(on.db, { originalUrl: url, body: { nCaseid: CASE, nSesid: LIVE } })).next).toHaveBeenCalled();
                expect(keyCalls(on.calls)).toEqual([[CASE, USER, RT.MARK]]);
            });

            it(`${url} on an ended day (the Reader's transcript tab) is not asked`, async () => {
                const { db, calls } = fakeDb({ allowed: () => false });
                expect((await run(db, { originalUrl: url, body: { nCaseid: CASE, nSesid: ENDED } })).next).toHaveBeenCalled();
                expect(keyCalls(calls)).toEqual([]);
            });

            it(`${url} on a document (no session) runs no SQL`, async () => {
                const { db, calls } = fakeDb({ allowed: () => false });
                expect((await run(db, { originalUrl: url, body: { nCaseid: CASE, nBDid: DOC, nBundledetailid: DOC, nSesid: '' } })).next).toHaveBeenCalled();
                expect(calls).toHaveLength(0);
            });
        }

        it('the session read asks the live rule with its age window', async () => {
            const { db, calls } = fakeDb();
            await run(db, { originalUrl: '/fact/insertfact', body: { nCaseid: CASE, nSesid: LIVE.toUpperCase() } });
            const read = calls.find((c) => c.text === REALTIME_SESSION_SQL);
            expect(read?.params).toEqual([[LIVE], LIVE_SESSION_MAX_AGE_HOURS]);
        });
    });

    describe('Open the live feed (D3: old code RT, switch rule) on the live reads', () => {
        const reads: [string, Record<string, string>][] = [
            ['/feed/pages/total', { nSesid: LIVE }],
            ['/feed/pages/data', { nSesid: LIVE }],
            ['/feed/annotations', { nSessionid: LIVE }],
            ['/session/sessiondata', { nSesid: LIVE }],
            ['/session/SessionDataV2', { nSesid: LIVE, nCaseid: CASE }],
        ];
        for (const [url, query] of reads) {
            it(`${url}: RT denied and its switch on refuses a live session`, async () => {
                const { db } = fakeDb({ denied: ['RT'] });
                refusedWith(await run(db, { method: 'GET', originalUrl: `${url}?x=1`, query }), RT.LIVE_FEED);
            });

            it(`${url}: RT denied with the switch off, or allowed, lets it through`, async () => {
                const off = fakeDb({ denied: ['RT'], enforced: [] });
                expect((await run(off.db, { method: 'GET', originalUrl: url, query })).next).toHaveBeenCalled();
                const on = fakeDb();
                expect((await run(on.db, { method: 'GET', originalUrl: url, query })).next).toHaveBeenCalled();
            });

            it(`${url}: an ended day is not asked (published and draft transcripts belong to other cards)`, async () => {
                const ended = Object.fromEntries(Object.entries(query).map(([k, v]) => [k, v === LIVE ? ENDED : v]));
                const { db } = fakeDb({ denied: ['RT'] });
                expect((await run(db, { method: 'GET', originalUrl: url, query: ended })).next).toHaveBeenCalled();
                expect(db.executeRef).not.toHaveBeenCalled();
            });
        }
    });

    describe('Acknowledge warnings (D5)', () => {
        it('needs the key in the session\'s case, live or not (the SP keeps its own rule after)', async () => {
            const off = fakeDb({ allowed: (_c, key) => key !== RT.ACK_WARNINGS });
            refusedWith(await run(off.db, { originalUrl: '/session/warnack', body: { nSesid: ENDED, cNote: 'ok' } }), RT.ACK_WARNINGS);
            const on = fakeDb();
            expect((await run(on.db, { originalUrl: '/session/warnack', body: { nSesid: LIVE } })).next).toHaveBeenCalled();
            expect(keyCalls(on.calls)).toEqual([[CASE, USER, RT.ACK_WARNINGS]]);
        });

        it('a hearing operator with no active team row in the case keeps today\'s rule', async () => {
            const { db } = fakeDb({ member: false, allowed: () => false });
            expect((await run(db, { originalUrl: '/session/warnack', body: { nSesid: LIVE } })).next).toHaveBeenCalled();
        });
    });

    it('the token user is checked, never one the body names', async () => {
        const { db, calls } = fakeDb();
        await run(db, { body: { nCaseid: CASE, nSesid: LIVE, nMasterid: '99999999-9999-4999-8999-999999999999', nUserid: '99999999-9999-4999-8999-999999999999' } });
        expect(keyCalls(calls)).toEqual([[CASE, USER, RT.QUICK_MARK]]);
    });

    it('no signed-in user: refused with the route\'s key, no SQL', async () => {
        const { db, calls } = fakeDb();
        refusedWith(await run(db, { user: undefined, body: { nCaseid: CASE, nSesid: LIVE } }), RT.QUICK_MARK);
        expect(calls).toHaveLength(0);
    });

    it('a session or quick mark that cannot be read: 503 Try again, nothing passes', async () => {
        for (const fail of [/RSessionMaster/, /RHighlights/, /et_my_case_allows/]) {
            const { db } = fakeDb({ fail, markSessions: { [HID]: LIVE } });
            const url = fail.source === 'RHighlights' ? '/fact/deleteHighlights' : '/fact/insertfact';
            const out = await run(db, { originalUrl: url, body: { nCaseid: CASE, nSesid: LIVE, nHid: HID } });
            expect(out.next).not.toHaveBeenCalled();
            expect(out.res.statusCode).toBe(503);
            expect(out.res.body).toEqual(expect.objectContaining({ message: CARD_NOT_CHECKED }));
        }
    });

    it('an unknown session adds no case: the route\'s own gates decide', async () => {
        const { db, calls } = fakeDb({ allowed: () => false, sessions: [] });
        expect((await run(db, { originalUrl: '/fact/insertfact', body: { nCaseid: CASE, nSesid: LIVE } })).next).toHaveBeenCalled();
        expect(keyCalls(calls)).toEqual([]);
    });
});
