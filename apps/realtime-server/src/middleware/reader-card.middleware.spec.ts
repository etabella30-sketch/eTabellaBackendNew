import { READER, READER_DENIED, READER_NOT_CHECKED } from '@app/global/utility/module-permission/reader-keys';
import { READER_BAD_REQUEST, readerLookups } from '@app/global/utility/module-permission/reader-card-check';
import { ReaderCardMiddleware } from './reader-card.middleware';

const CASE = '11111111-1111-4111-8111-111111111111';
const CASE2 = '44444444-4444-4444-8444-444444444444';
const USER = '22222222-2222-4222-8222-222222222222';
const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

/**
 * A fake DbService answering by SQL text: membership (TeamRelation EXISTS), key checks (et_my_case_allows), the
 * module-permission row (pm_get_user_permission), object-to-case lookups and the stored fact.
 */
function fakeDb(opts: {
    member?: boolean; allowed?: (nCaseid: string, key: string) => boolean; refCases?: string[];
    fact?: Record<string, unknown> | null; groupsTable?: boolean; groups?: string[]; open?: number | null; fail?: RegExp;
} = {}) {
    const calls: { text: string; params: any[] }[] = [];
    const rowQuery = jest.fn(async (text: string, params: any[] = []) => {
        calls.push({ text, params });
        if (opts.fail && opts.fail.test(text)) return { success: false, error: 'boom' };
        if (/et_my_case_allows/.test(text)) return { success: true, data: [{ ok: (opts.allowed ?? (() => true))(params[0], params[2]) }] };
        if (/"TeamRelation"/.test(text) && /AS ok/.test(text)) return { success: true, data: [{ ok: opts.member ?? true }] };
        if (/unnest\(\$1::uuid\[\]\)/.test(text)) return { success: true, data: (opts.refCases ?? []).map((nCaseid) => ({ nCaseid })) };
        if (/to_regclass/.test(text)) return { success: true, data: [{ ok: opts.groupsTable ?? true }] };
        if (/"FactPrivateGroup"/.test(text)) return { success: true, data: (opts.groups ?? []).map((nGroupid) => ({ nGroupid })) };
        if (/FROM "FactMaster" f WHERE f\."nFSid" = \$1/.test(text)) return { success: true, data: opts.fact ? [opts.fact] : [] };
        if (/"Codemaster"/.test(text)) return { success: true, data: opts.open == null ? [] : [{ nCodeid: opts.open }] };
        throw new Error(`unexpected SQL: ${text}`);
    });
    const executeRef = jest.fn(async () => ({ success: true, data: [[{ jDenied: [], jEnforced: [] }]] }));
    return { db: { rowQuery, executeRef } as any, calls };
}

function run(db: any, req: Record<string, unknown>) {
    const res: any = { statusCode: 200, body: undefined };
    res.status = jest.fn((code: number) => { res.statusCode = code; return res; });
    res.json = jest.fn((body: unknown) => { res.body = body; return res; });
    const next = jest.fn();
    const full = { method: 'POST', originalUrl: '/issue/insertCategory', body: {}, query: {}, user: { userId: USER, isAdmin: false }, ...req };
    return new ReaderCardMiddleware(db).use(full as any, res, next).then(() => ({ res, next }));
}

describe('ReaderCardMiddleware', () => {
    it('a route of no card key passes untouched (no SQL)', async () => {
        const { db, calls } = fakeDb();
        const { next, res } = await run(db, { originalUrl: '/issue/issuelist', method: 'GET' });
        expect(next).toHaveBeenCalled();
        expect(res.status).not.toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('a super admin and a venue box (edge token) are not asked', async () => {
        const { db, calls } = fakeDb({ allowed: () => false });
        expect((await run(db, { isAdmin: true, body: { nCaseid: CASE } })).next).toHaveBeenCalled();
        expect((await run(db, { edge: { userId: USER }, body: { nCaseid: CASE } })).next).toHaveBeenCalled();
        expect(calls).toHaveLength(0);
    });

    it('no signed-in user is refused, naming the route key', async () => {
        const { db } = fakeDb();
        const { res, next } = await run(db, { user: undefined, body: { nCaseid: CASE } });
        expect(next).not.toHaveBeenCalled();
        expect(res.statusCode).toBe(403);
        expect(res.body.message).toContain(READER_DENIED[READER.CREATE_CLAIM]);
    });

    it('a member with the key passes; without it gets the 403 sentence and nothing runs', async () => {
        const ok = fakeDb();
        expect((await run(ok.db, { body: { nCaseid: CASE } })).next).toHaveBeenCalled();
        const no = fakeDb({ allowed: (_c, key) => key !== READER.CREATE_CLAIM });
        const { res, next } = await run(no.db, { body: { nCaseid: CASE } });
        expect(next).not.toHaveBeenCalled();
        expect(res.statusCode).toBe(403);
        expect(res.body).toMatchObject({ msg: -1, cKey: READER.CREATE_CLAIM });
        expect(res.body.message).toBe(READER_DENIED[READER.CREATE_CLAIM]);
        expect(res.body.cCode).toBe('permission_denied');
    });

    it('the token user is checked, never a user named in the body', async () => {
        const { db, calls } = fakeDb();
        await run(db, { body: { nCaseid: CASE, nMasterid: A, nUserid: A } });
        const keyCall = calls.find((c) => /et_my_case_allows/.test(c.text));
        expect(keyCall?.params).toEqual([CASE, USER, READER.CREATE_CLAIM]);
    });

    it('the case of a named object is looked up, and the key is checked in every case the request reaches', async () => {
        const { db, calls } = fakeDb({ refCases: [CASE2], allowed: (c) => c !== CASE2 });
        const { res, next } = await run(db, { method: 'PUT', originalUrl: '/issue/updateCategory', body: { nCaseid: CASE, nICid: A } });
        expect(next).not.toHaveBeenCalled();
        expect(res.statusCode).toBe(403);
        const ref = calls.find((c) => /unnest/.test(c.text));
        expect(ref?.text).toContain('"IssueCategory"');
        expect(ref?.params).toEqual([[A]]);
        const checked = calls.filter((c) => /et_my_case_allows/.test(c.text)).map((c) => c.params[0]);
        expect(checked).toEqual(expect.arrayContaining([CASE, CASE2]));
    });

    it('an object of no case (unknown id) adds no case; nothing named at all passes to the route', async () => {
        const { db, calls } = fakeDb({ refCases: [] });
        const { next } = await run(db, { method: 'DELETE', originalUrl: '/issue/deleteClaim', body: { nICid: A } });
        expect(next).toHaveBeenCalled();
        expect(calls.some((c) => /et_my_case_allows/.test(c.text))).toBe(false);
    });

    it('a session assignee (no active team row) keeps today\'s rule', async () => {
        const { db } = fakeDb({ member: false, allowed: () => false });
        expect((await run(db, { body: { nCaseid: CASE } })).next).toHaveBeenCalled();
    });

    it('a malformed id is a 400, never let through', async () => {
        const { db } = fakeDb();
        const { res, next } = await run(db, { method: 'PUT', originalUrl: '/issue/updateCategory', body: { nICid: 'abc' } });
        expect(next).not.toHaveBeenCalled();
        expect(res.statusCode).toBe(400);
        expect(res.body).toEqual({ msg: -1, value: 'Bad request', message: READER_BAD_REQUEST });
    });

    it('a failed read refuses with 503 (not checked)', async () => {
        const lookupDown = fakeDb({ fail: /unnest/ });
        const r1 = await run(lookupDown.db, { method: 'PUT', originalUrl: '/issue/updateCategory', body: { nICid: A } });
        expect(r1.res.statusCode).toBe(503);
        expect(r1.res.body.message).toBe(READER_NOT_CHECKED);
        expect(r1.next).not.toHaveBeenCalled();
        const keyDown = fakeDb({ fail: /et_my_case_allows/ });
        expect((await run(keyDown.db, { body: { nCaseid: CASE } })).res.statusCode).toBe(503);
        const factDown = fakeDb({ fail: /"FactMaster"/ });
        expect((await run(factDown.db, { originalUrl: '/factsheet/delete', body: { nFSid: A } })).res.statusCode).toBe(503);
    });

    it('factsheet/delete: the stored QFact asks Delete QFacts in the stored case; an unknown fact passes', async () => {
        const stored = { nCaseid: CASE2, cFType: 'QF', bOwner: true, jDocs: [], jTasks: [], jContacts: [], jStatuses: [], jReviews: [] };
        const { db, calls } = fakeDb({ fact: stored, allowed: (_c, key) => key !== READER.DELETE_QFACT });
        const { res } = await run(db, { originalUrl: '/factsheet/delete', body: { nFSid: A } });
        expect(res.statusCode).toBe(403);
        expect(calls.find((c) => /et_my_case_allows/.test(c.text))?.params).toEqual([CASE2, USER, READER.DELETE_QFACT]);
        const none = fakeDb({ fact: null });
        expect((await run(none.db, { originalUrl: '/factsheet/delete', body: { nFSid: A } })).next).toHaveBeenCalled();
    });

    it('GET doclink/docdetail reads its ids from the query', async () => {
        const { db, calls } = fakeDb({ refCases: [CASE], allowed: (_c, key) => key !== READER.OPEN_DOCLINK });
        const { res } = await run(db, { method: 'GET', originalUrl: '/doclink/docdetail?jDocids=x', query: { jDocids: JSON.stringify([A]) } });
        expect(res.statusCode).toBe(403);
        expect(calls.find((c) => /unnest/.test(c.text))?.text).toContain('"DocMaster"');
    });
});

describe('readerLookups (stored rows)', () => {
    it('reads a fact with its caller-owner flag, links, statuses, reviews and groups', async () => {
        const row = { nCaseid: CASE, cFType: 'F', bOwner: true, jDocs: [A], jTasks: [], jContacts: [], jStatuses: [2, null], jReviews: [null] };
        const { db, calls } = fakeDb({ fact: row, groups: [A.toUpperCase()] });
        const fact = await readerLookups(db).fact(A, USER);
        expect(fact).toEqual({ nCaseid: CASE, cFType: 'F', owner: true, docs: [A], tasks: [], contacts: [], statuses: [2, null], reviews: [null], groups: [A] });
        expect(calls.find((c) => /"FactMaster"/.test(c.text))?.params).toEqual([A, USER]);
    });

    it('without the Private Analysis Group tables (older schema) a fact has no groups', async () => {
        const row = { nCaseid: CASE, cFType: 'F', bOwner: true, jDocs: [], jTasks: [], jContacts: [], jStatuses: [], jReviews: [] };
        const { db, calls } = fakeDb({ fact: row, groupsTable: false });
        expect((await readerLookups(db).fact(A, USER) as any).groups).toEqual([]);
        expect(calls.some((c) => /FROM "FactPrivateGroup"/.test(c.text))).toBe(false);
    });

    it('no fact is null; a failed read is down; the Open review code is read from Codemaster', async () => {
        expect(await readerLookups(fakeDb({ fact: null }).db).fact(A, USER)).toBeNull();
        expect(await readerLookups(fakeDb({ fail: /"FactMaster"/ }).db).fact(A, USER)).toBe('down');
        expect(await readerLookups(fakeDb({ open: 71 }).db).openReviewId()).toBe(71);
        expect(await readerLookups(fakeDb({ open: null }).db).openReviewId()).toBeNull();
        expect(await readerLookups(fakeDb({ fail: /"Codemaster"/ }).db).openReviewId()).toBe('down');
    });
});
