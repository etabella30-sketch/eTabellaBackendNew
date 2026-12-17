import { ACTIVE_MEMBER_SQL, READER, READER_DENIED } from '@app/global/utility/module-permission/reader-keys';
import {
    DOCLINK_NOT_SHARED, DOCLINK_VISIBLE_SQL, ReaderCardMiddleware, ReaderHighlightPrefsMiddleware, ReaderPrivateGroupsMiddleware,
} from './reader-card.middleware';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';

function fakeDb(on: Set<string>, member = true) {
    return {
        rowQuery: jest.fn(async (sql: string, params: unknown[]) => {
            if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: member }] };
            return { success: true, data: [{ ok: on.has(String(params[2])) }] };
        }),
        executeRef: jest.fn(async () => ({ success: true, data: [[{ jPermission: [], jEnforced: [] }]] })),
    };
}
function res() {
    const r: any = { statusCode: 0, body: undefined };
    r.status = jest.fn((c: number) => { r.statusCode = c; return r; });
    r.json = jest.fn((b: unknown) => { r.body = b; return r; });
    return r;
}
const all = () => new Set<string>(Object.values(READER));
const without = (...k: string[]) => { const s = all(); k.forEach((x) => s.delete(x)); return s; };

describe('ReaderPrivateGroupsMiddleware (POST workspace/private-groups)', () => {
    const cases: Array<[string, string]> = [
        ['create', READER.CREATE_GROUP], ['rename', READER.RENAME_GROUP], ['delete', READER.DELETE_GROUP],
    ];
    it.each(cases)('%s needs %s: refused with the key when off, nothing reaches the route', async (operation, key) => {
        const mw = new ReaderPrivateGroupsMiddleware(fakeDb(without(key)) as any);
        const r = res(); const next = jest.fn();
        await mw.use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER, operation } } as any, r, next);
        expect(next).not.toHaveBeenCalled();
        expect(r.statusCode).toBe(403);
        expect(r.body).toMatchObject({ cCode: 'permission_denied', cKey: key, message: READER_DENIED[key as keyof typeof READER_DENIED] });
    });

    it.each(cases)('%s passes when its key is on', async (operation) => {
        const mw = new ReaderPrivateGroupsMiddleware(fakeDb(all()) as any);
        const next = jest.fn();
        await mw.use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER, operation } } as any, res(), next);
        expect(next).toHaveBeenCalled();
    });

    it('a super admin is not asked', async () => {
        const db = fakeDb(new Set());
        const next = jest.fn();
        await new ReaderPrivateGroupsMiddleware(db as any).use({ isAdmin: true, method: 'POST', body: { nCaseid: CASE, nMasterid: USER, operation: 'delete' } } as any, res(), next);
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('a session assignee (no active team row) keeps today\'s rule', async () => {
        const next = jest.fn();
        await new ReaderPrivateGroupsMiddleware(fakeDb(new Set(), false) as any)
            .use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER, operation: 'create' } } as any, res(), next);
        expect(next).toHaveBeenCalled();
    });

    it('an unknown operation is left to the route\'s validation (no key asked)', async () => {
        const db = fakeDb(new Set());
        const next = jest.fn();
        await new ReaderPrivateGroupsMiddleware(db as any).use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER, operation: 'list' } } as any, res(), next);
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });
});

describe('ReaderHighlightPrefsMiddleware (POST team-setup/highlight-prefs)', () => {
    it('needs Set highlight ranking', async () => {
        const r = res(); const next = jest.fn();
        await new ReaderHighlightPrefsMiddleware(fakeDb(without(READER.HIGHLIGHT_RANKING)) as any)
            .use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER } } as any, r, next);
        expect(next).not.toHaveBeenCalled();
        expect(r.statusCode).toBe(403);
        expect(r.body.cKey).toBe(READER.HIGHLIGHT_RANKING);
    });

    it('passes when on; a read (GET) is not this middleware\'s', async () => {
        const next = jest.fn();
        await new ReaderHighlightPrefsMiddleware(fakeDb(all()) as any).use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER } } as any, res(), next);
        expect(next).toHaveBeenCalledTimes(1);
        const db = fakeDb(new Set());
        await new ReaderHighlightPrefsMiddleware(db as any).use({ method: 'GET', query: { nCaseid: CASE, nMasterid: USER } } as any, res(), next);
        expect(next).toHaveBeenCalledTimes(2);
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('a check that cannot be read refuses with 503', async () => {
        const db = fakeDb(all());
        db.rowQuery.mockResolvedValue({ success: false, data: [] });
        const r = res(); const next = jest.fn();
        await new ReaderHighlightPrefsMiddleware(db as any).use({ method: 'POST', body: { nCaseid: CASE, nMasterid: USER } } as any, r, next);
        expect(r.statusCode).toBe(503);
        expect(next).not.toHaveBeenCalled();
    });
});

describe('a missing or malformed case id (private groups, highlight prefs)', () => {
    it.each([undefined, '', 'not-a-uuid'])('nCaseid %p is left to the route\'s validation (400), with no key read', async (nCaseid) => {
        const db = fakeDb(new Set());
        const next = jest.fn();
        await new ReaderHighlightPrefsMiddleware(db as any).use({ method: 'POST', body: { nCaseid, nMasterid: USER, bOn: true } } as any, res(), next);
        await new ReaderPrivateGroupsMiddleware(db as any).use({ method: 'POST', body: { nCaseid, nMasterid: USER, operation: 'create' } } as any, res(), next);
        expect(next).toHaveBeenCalledTimes(2);
        expect(db.rowQuery).not.toHaveBeenCalled();
    });
});

describe('ReaderCardMiddleware (coreapi legacy fact, comments, DocLinks, hyperlink file)', () => {
    const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

    function db(opts: { on?: Set<string>; refCases?: string[]; visible?: boolean; fail?: RegExp } = {}) {
        const calls: { sql: string; params: any[] }[] = [];
        const rowQuery = jest.fn(async (sql: string, params: any[] = []) => {
            calls.push({ sql, params });
            if (opts.fail && opts.fail.test(sql)) return { success: false, error: 'boom' };
            if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: true }] };
            if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: (opts.on ?? all()).has(String(params[2])) }] };
            if (sql === DOCLINK_VISIBLE_SQL) return { success: true, data: [{ ok: opts.visible ?? true }] };
            if (/unnest\(\$1::uuid\[\]\)/.test(sql)) return { success: true, data: (opts.refCases ?? [CASE]).map((nCaseid) => ({ nCaseid })) };
            throw new Error(`unexpected SQL ${sql}`);
        });
        return { db: { rowQuery, executeRef: jest.fn(async () => ({ success: true, data: [[{ jPermission: [], jEnforced: [] }]] })) } as any, calls };
    }
    async function call(d: any, req: Record<string, unknown>) {
        const r = res(); const next = jest.fn();
        await new ReaderCardMiddleware(d).use({ method: 'GET', body: {}, query: {}, ...req } as any, r, next);
        return { r, next };
    }
    const hyperlink = (query: Record<string, unknown>) => ({ method: 'GET', originalUrl: '/individual/gethyperlinkfile', query: { nMasterid: USER, ...query } });

    it('a route of no card key passes with no read', async () => {
        const { db: d, calls } = db();
        expect((await call(d, { originalUrl: '/fact/getfactdetail', query: { nMasterid: USER } })).next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('a super admin is not asked', async () => {
        const { db: d, calls } = db({ on: new Set() });
        expect((await call(d, { isAdmin: true, method: 'POST', originalUrl: '/fact/convertfact', body: { nFSid: A, nMasterid: USER } })).next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('checks the token user (nMasterid, set by JwtMiddleware) in the case of the object; key off = 403', async () => {
        const { db: d, calls } = db({ on: without(READER.CONVERT_QFACT) });
        const { r, next } = await call(d, { method: 'POST', originalUrl: '/fact/convertfact', body: { nFSid: A, nMasterid: USER, jLinktype: '[]' } });
        expect(next).not.toHaveBeenCalled();
        expect(r.statusCode).toBe(403);
        expect(r.body).toMatchObject({ cKey: READER.CONVERT_QFACT, message: READER_DENIED[READER.CONVERT_QFACT] });
        expect(calls.find((c) => /et_my_case_allows/.test(c.sql))?.params).toEqual([CASE, USER, READER.CONVERT_QFACT]);
    });

    it('addhighlight (Draw and highlight marks = old code AM) follows today\'s switch rule: refused only when denied AND switched on', async () => {
        const off = db();
        off.db.executeRef.mockResolvedValue({ success: true, data: [[{ jPermission: ['AM'], jEnforced: ['AM'] }]] });
        expect((await call(off.db, { method: 'POST', originalUrl: '/fact/addhighlight', body: { nFSid: A, nMasterid: USER } })).r.body)
            .toMatchObject({ cKey: READER.DRAW_MARKS });
        const notEnforced = db();
        notEnforced.db.executeRef.mockResolvedValue({ success: true, data: [[{ jPermission: ['AM'], jEnforced: [] }]] });
        expect((await call(notEnforced.db, { method: 'POST', originalUrl: '/fact/addhighlight', body: { nFSid: A, nMasterid: USER } })).next).toHaveBeenCalled();
    });

    it('comments/delete asks Comment on facts in the comment\'s case', async () => {
        const { db: d, calls } = db({ on: without(READER.COMMENT) });
        const { r } = await call(d, { method: 'DELETE', originalUrl: '/comments/delete', body: { nCid: B, nMasterid: USER } });
        expect(r.statusCode).toBe(403);
        expect(calls.find((c) => /unnest/.test(c.sql))?.sql).toContain('realtime."Comments"');
    });

    it('S1: gethyperlinkfile with a DocLink the caller neither made nor was shared is refused, key or not', async () => {
        const { db: d, calls } = db({ visible: false });
        const { r, next } = await call(d, hyperlink({ nBundledetailid: A, nDocid: B }));
        expect(next).not.toHaveBeenCalled();
        expect(r.statusCode).toBe(403);
        expect(r.body).toEqual({ msg: -1, value: DOCLINK_NOT_SHARED, message: DOCLINK_NOT_SHARED });
        expect(calls.find((c) => c.sql === DOCLINK_VISIBLE_SQL)?.params).toEqual([B, USER, A]);
    });

    it('S1: a visible DocLink with Open DocLinks on passes; Open DocLinks off is refused first', async () => {
        expect((await call(db().db, hyperlink({ nBundledetailid: A, nDocid: B }))).next).toHaveBeenCalled();
        const off = await call(db({ on: without(READER.OPEN_DOCLINK) }).db, hyperlink({ nBundledetailid: A, nDocid: B }));
        expect(off.r.body).toMatchObject({ cKey: READER.OPEN_DOCLINK });
    });

    it('gethyperlinkfile without a DocLink asks Follow hyperlinks and reads no DocLink', async () => {
        const { db: d, calls } = db({ on: without(READER.FOLLOW_HYPERLINKS) });
        const { r } = await call(d, hyperlink({ nBundledetailid: A }));
        expect(r.body).toMatchObject({ cKey: READER.FOLLOW_HYPERLINKS });
        expect(calls.some((c) => c.sql === DOCLINK_VISIBLE_SQL)).toBe(false);
        expect((await call(db().db, hyperlink({ nBundledetailid: A }))).next).toHaveBeenCalled();
    });

    it('a super admin opens any DocLink (no visibility read); a failed visibility read is 503', async () => {
        const admin = db({ visible: false });
        expect((await call(admin.db, { ...hyperlink({ nBundledetailid: A, nDocid: B }), isAdmin: true })).next).toHaveBeenCalled();
        expect(admin.calls).toHaveLength(0);
        const down = await call(db({ fail: /"DMShared"/ }).db, hyperlink({ nBundledetailid: A, nDocid: B }));
        expect(down.r.statusCode).toBe(503);
        expect(down.next).not.toHaveBeenCalled();
    });
});
