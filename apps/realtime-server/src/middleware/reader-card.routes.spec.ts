import { READER } from '@app/global/utility/module-permission/reader-keys';
import { READER_ROUTES, ReaderLookups, StoredFact, readerRouteOf } from './reader-card.routes';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const C = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const OPEN = 71;

const fact = (over: Partial<StoredFact> = {}): StoredFact =>
    ({ nCaseid: CASE, cFType: 'F', owner: true, docs: [], tasks: [], contacts: [], statuses: [], reviews: [], groups: [], ...over });

type Mocked = ReaderLookups & { fact: jest.Mock; openReviewId: jest.Mock };
function lookups(stored: StoredFact | null | 'down' = fact(), open: number | null | 'down' = OPEN): Mocked {
    return { fact: jest.fn(async () => stored), openReviewId: jest.fn(async () => open) };
}
async function plan(method: string, path: string, src: Record<string, unknown>, L: Mocked = lookups()) {
    const route = readerRouteOf(method, path);
    if (!route) return undefined;
    return route.plan(src, L, USER);
}
const keysOf = async (...args: Parameters<typeof plan>) => ((await plan(...args)) as any).keys;

describe('readerRouteOf (path matching)', () => {
    it('matches the tail of the path, any case, a trailing slash, doubled slashes and a query', () => {
        expect(readerRouteOf('POST', '/fact/insertfact')?.base).toBe(READER.CREATE_FACT);
        expect(readerRouteOf('POST', '/realtimeapi/FACT/InsertFact/')).toBeDefined();
        expect(readerRouteOf('post', '/fact/insertfact?x=1')).toBeDefined();
        expect(readerRouteOf('POST', '//fact//insertfact')).toBeDefined();
    });
    it('does not confuse issue/sequence, issue/claim/sequence and the qfact ones', async () => {
        expect(await keysOf('POST', '/issue/sequence', { jIssues: [] })).toEqual([READER.REORDER]);
        expect(await keysOf('POST', '/issue/claim/sequence', { jClaims: [] })).toEqual([READER.REORDER]);
        expect(await keysOf('POST', '/issue/qfact/sequence', { nCaseid: CASE, jIssues: [] })).toEqual([READER.PIN_ISSUES]);
        expect(await keysOf('POST', '/issue/qfact/claim/sequence', { nCaseid: CASE, jClaims: [] })).toEqual([READER.PIN_ISSUES]);
    });
    it('a read, a route of no card key, or the wrong method is not matched', () => {
        expect(readerRouteOf('GET', '/issue/issuelist')).toBeUndefined();
        expect(readerRouteOf('POST', '/factsheet/unshare')).toBeUndefined();
        expect(readerRouteOf('GET', '/fact/insertfact')).toBeUndefined();
        expect(readerRouteOf('POST', '/issue/deletedemoissuedetail')).toBeUndefined();
        expect(readerRouteOf('POST', '/notfact/insertfact')).toBeUndefined();
    });
    it('the table has one row per METHOD path', () => {
        const seen = new Set(READER_ROUTES.map((r) => `${r.method} ${r.path.toLowerCase()}`));
        expect(seen.size).toBe(READER_ROUTES.length);
        expect(READER_ROUTES.length).toBe(34);
    });
});

describe('plans: keys and the objects whose case is checked', () => {
    it('claims and issues', async () => {
        expect(await plan('POST', '/issue/insertCategory', { nCaseid: CASE })).toEqual({ keys: [READER.CREATE_CLAIM], caseIds: [CASE], refs: [] });
        expect(await plan('PUT', '/issue/updateCategory', { nCaseid: CASE, nICid: A }))
            .toEqual({ keys: [READER.EDIT_CLAIM], caseIds: [CASE], refs: [{ kind: 'claim', ids: [A] }] });
        expect(await plan('PUT', '/issue/updateClaimDetail', { nICid: A })).toEqual({ keys: [READER.EDIT_CLAIM], caseIds: [], refs: [{ kind: 'claim', ids: [A] }] });
        expect(await keysOf('DELETE', '/issue/deleteCategory', { nICid: A })).toEqual([READER.DELETE_CLAIM]);
        expect(await keysOf('DELETE', '/issue/deleteClaim', { nICid: A })).toEqual([READER.DELETE_CLAIM]);
        expect(await plan('POST', '/issue/insertIssue', { nCaseid: CASE, nICid: A }))
            .toEqual({ keys: [READER.CREATE_ISSUE], caseIds: [CASE], refs: [{ kind: 'claim', ids: [A] }] });
        expect(await plan('PUT', '/issue/updateIssue', { nCaseid: CASE, nIid: B, nICid: A }))
            .toEqual({ keys: [READER.EDIT_ISSUE], caseIds: [CASE], refs: [{ kind: 'issue', ids: [B] }, { kind: 'claim', ids: [A] }] });
        expect(await plan('DELETE', '/issue/deleteIssue', { nIid: B })).toEqual({ keys: [READER.DELETE_ISSUE], caseIds: [], refs: [{ kind: 'issue', ids: [B] }] });
        expect(await plan('DELETE', '/issue/delete/multi/issue', { jIids: [A, B] })).toMatchObject({ refs: [{ kind: 'issue', ids: [A, B] }] });
        expect(await plan('POST', '/issue/sequence', { jIssues: [{ nIid: A, nSequence: 1 }, { nIid: B, nSequence: 2 }] }))
            .toMatchObject({ refs: [{ kind: 'issue', ids: [A, B] }] });
        expect(await plan('POST', '/issue/claim/sequence', { jClaims: JSON.stringify([{ nICid: A, nSequence: 1 }]) }))
            .toMatchObject({ refs: [{ kind: 'claim', ids: [A] }] });
        expect(await plan('POST', '/issue/qfact/sequence', { nCaseid: CASE, jIssues: [{ nIid: A, nQFactSequence: 1, bVisible: true }] }))
            .toEqual({ keys: [READER.PIN_ISSUES], caseIds: [CASE], refs: [{ kind: 'issue', ids: [A] }] });
        expect(await plan('POST', '/issue/setdefault', { nSesid: C, jDefault: [{ nIid: A }], cFlag: 'I' }))
            .toEqual({ keys: [READER.PIN_ISSUES], caseIds: [], refs: [{ kind: 'session', ids: [C] }, { kind: 'issue', ids: [A] }] });
    });

    it('ids are lower-cased and de-duplicated; ids the DTOs read as empty (0, null) are no id', async () => {
        expect(await plan('DELETE', '/issue/delete/multi/issue', { jIids: [A.toUpperCase(), A] })).toMatchObject({ refs: [{ kind: 'issue', ids: [A] }] });
        expect(await plan('PUT', '/issue/updateClaimDetail', { nICid: '0', nCaseid: 'null' })).toEqual({ keys: [READER.EDIT_CLAIM], caseIds: [], refs: [] });
    });

    it('marks (quick marks and issue marks)', async () => {
        expect(await plan('POST', '/fact/insertHighlights', { nCaseid: CASE, nSessionid: C }))
            .toEqual({ keys: [READER.DRAW_MARKS], caseIds: [CASE], refs: [{ kind: 'session', ids: [C] }] });
        expect(await keysOf('POST', '/issue/insertHighlights', { nCaseid: CASE, nSessionid: C })).toEqual([READER.DRAW_MARKS]);
        expect(await plan('POST', '/fact/deleteHighlights', { nHid: A })).toMatchObject({ refs: [{ kind: 'quickMark', ids: [A] }] });
        expect(await plan('DELETE', '/issue/deleteHighlights', { nHid: A })).toMatchObject({ refs: [{ kind: 'quickMark', ids: [A] }] });
        expect(await plan('POST', '/issue/removemultihighlights', { jHids: [A, B] })).toMatchObject({ refs: [{ kind: 'quickMark', ids: [A, B] }] });
        expect(await plan('POST', '/issue/updateHighlightIssueIds', { nSessionid: C, nCaseid: CASE, jHids: [A] }))
            .toEqual({ keys: [READER.DRAW_MARKS], caseIds: [CASE], refs: [{ kind: 'session', ids: [C] }, { kind: 'quickMark', ids: [A] }] });
        expect(await keysOf('POST', '/issue/insertIssueDetail', { nCaseid: CASE, nSessionid: C })).toEqual([READER.DRAW_MARKS]);
        expect(await plan('PUT', '/issue/updateIssueDetail', { nIDid: A, nCaseid: CASE, nSessionid: C }))
            .toMatchObject({ refs: [{ kind: 'issueDetail', ids: [A] }, { kind: 'session', ids: [C] }] });
        expect(await keysOf('DELETE', '/issue/deleteIssueDetail', { nIDid: A })).toEqual([READER.DRAW_MARKS]);
        expect(await keysOf('POST', '/issue/update/issuedetail/note', { nIDid: A })).toEqual([READER.DRAW_MARKS]);
    });

    it('QFact capture and create', async () => {
        expect(await plan('POST', '/fact/insertquickfact', { nCaseid: CASE, nSesid: C, nBDid: '0' }))
            .toEqual({ keys: [READER.CAPTURE_QFACT], caseIds: [CASE], refs: [{ kind: 'session', ids: [C] }] });
        expect(await plan('POST', '/fact/insertquickfact', { nCaseid: CASE, nBDid: A, jPrivateGroupids: [B] }))
            .toEqual({ keys: [READER.CAPTURE_QFACT, READER.PUT_MARKS_IN_GROUP], caseIds: [CASE], refs: [{ kind: 'document', ids: [A] }] });
        expect(await keysOf('POST', '/fact/insertquickfact', { nCaseid: CASE, nPrivateGroupid: null })).toEqual([READER.CAPTURE_QFACT]);
        expect(await keysOf('POST', '/fact/captureline', { nCaseid: CASE, nSesid: C })).toEqual([READER.CAPTURE_QFACT]);
        expect(await keysOf('POST', '/fact/captureline', { nCaseid: CASE, nSesid: C, jPrivateGroupids: [B] })).toEqual([READER.CAPTURE_QFACT, READER.PUT_MARKS_IN_GROUP]);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, cFtype: 'QF', nBDid: A, nSt: 2, jFl: JSON.stringify([[B, 1]]) }))
            .toEqual([READER.CAPTURE_QFACT]);
    });

    it('Fact create: dispute status, review status other than Open, links and groups each need their key', async () => {
        const L = lookups();
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, cFtype: 'F', nBDid: A, nSt: 0, nRv: OPEN, jFl: '[]' }, L))
            .toEqual({ keys: [READER.CREATE_FACT], caseIds: [CASE], refs: [{ kind: 'document', ids: [A] }] });
        expect(await keysOf('POST', '/fact/insertfact', {
            nCaseid: CASE, cFtype: 'F', nSt: 3, jFl: JSON.stringify([[B, 1]]), jPrivateGroupids: [C],
        })).toEqual([READER.CREATE_FACT, READER.SET_STATUS, READER.ADD_FACT_LINKS, READER.PUT_MARKS_IN_GROUP]);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nRv: OPEN + 1 })).toEqual([READER.CREATE_FACT, READER.SET_STATUS]);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nRv: 0, jTasks: JSON.stringify([A]) })).toEqual([READER.CREATE_FACT, READER.ADD_FACT_LINKS]);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nRv: 5 }, lookups(fact(), null))).toEqual([READER.CREATE_FACT, READER.SET_STATUS]);
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, nRv: 5 }, lookups(fact(), 'down'))).toBe('down');
    });

    it('convert: the stored QFact adds its case; only changed status, new links and changed groups need their keys', async () => {
        const L = lookups(fact({ cFType: 'QF', docs: [B], groups: [C] }));
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A, nSt: 0, jFl: JSON.stringify([[B, 1]]), jPrivateGroupids: [C] }, L))
            .toEqual({ keys: [READER.CONVERT_QFACT], caseIds: [CASE], refs: [] });
        expect(L.fact).toHaveBeenCalledWith(A, USER);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A, jFl: JSON.stringify([[A, 1]]) }, L))
            .toEqual([READER.CONVERT_QFACT, READER.ADD_FACT_LINKS]);
        const other = '33333333-3333-4333-8333-333333333333';
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A }, lookups(fact({ cFType: 'QF', nCaseid: other }))))
            .toEqual({ keys: [READER.CONVERT_QFACT], caseIds: [CASE, other], refs: [] });
    });

    it('convert of a QFact the caller does not own, a Fact, or an unknown id is a plain create (the SP inserts a new Fact)', async () => {
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A }, lookups(fact({ cFType: 'QF', owner: false })))).toEqual([READER.CREATE_FACT]);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A }, lookups(fact({ cFType: 'F' })))).toEqual([READER.CREATE_FACT]);
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A }, lookups(null))).toEqual({ keys: [READER.CREATE_FACT], caseIds: [CASE], refs: [] });
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A }, lookups('down'))).toBe('down');
    });

    it('factsheet/save: the stored type picks Edit QFact or Edit Fact; changes of status, links and groups need their keys', async () => {
        expect(await plan('POST', '/factsheet/save', { nFSid: A, nSt: 0 }, lookups(fact({ cFType: 'QF' }))))
            .toEqual({ keys: [READER.EDIT_QFACT], caseIds: [CASE], refs: [] });
        expect(await plan('POST', '/factsheet/save', { nFSid: A, nSt: 0, jFl: '[]', nSesid: C }))
            .toEqual({ keys: [READER.EDIT_FACT], caseIds: [CASE], refs: [{ kind: 'session', ids: [C] }] });
        const stored = fact({ statuses: [2], docs: [B], groups: [C] });
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nSt: 2, jFl: JSON.stringify([{ b: B }]), jPrivateGroupids: [C] }, lookups(stored)))
            .toEqual([READER.EDIT_FACT]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nSt: 1, jFl: JSON.stringify([{ b: B }, { b: A }]), jPrivateGroupids: [] }, lookups(stored)))
            .toEqual([READER.EDIT_FACT, READER.SET_STATUS, READER.ADD_FACT_LINKS, READER.PUT_MARKS_IN_GROUP]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, jContacts: JSON.stringify([{ c: B }]) }, lookups(stored)))
            .toEqual([READER.EDIT_FACT, READER.ADD_FACT_LINKS]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, jFl: '[]' }, lookups(stored))).toEqual([READER.EDIT_FACT]);
    });

    it('factsheet/save: review status compared with the stored one; none stored counts as Open; 0 changes nothing', async () => {
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nRv: OPEN }, lookups(fact({ reviews: [null] })))).toEqual([READER.EDIT_FACT]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nRv: 9 }, lookups(fact({ reviews: [9] })))).toEqual([READER.EDIT_FACT]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nRv: OPEN }, lookups(fact({ reviews: [9] })))).toEqual([READER.EDIT_FACT, READER.SET_STATUS]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nRv: 0 }, lookups(fact({ reviews: [9] })))).toEqual([READER.EDIT_FACT]);
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nSt: 0 }, lookups(fact({ statuses: [] })))).toEqual([READER.EDIT_FACT]);
    });

    it('a QFact save never asks the Fact-only keys (status, links)', async () => {
        expect(await keysOf('POST', '/factsheet/save', { nFSid: A, nSt: 2, nRv: 9, jFl: JSON.stringify([{ b: B }]) }, lookups(fact({ cFType: 'QF' }))))
            .toEqual([READER.EDIT_QFACT]);
    });

    it('quickfactupdate and factsheet/delete follow the stored type, never the body', async () => {
        expect(await keysOf('POST', '/fact/quickfactupdate', { nFSid: A }, lookups(fact({ cFType: 'QF' })))).toEqual([READER.EDIT_QFACT]);
        expect(await keysOf('POST', '/fact/quickfactupdate', { nFSid: A, jPrivateGroupids: [B] }, lookups(fact({ cFType: 'QF' }))))
            .toEqual([READER.EDIT_QFACT, READER.PUT_MARKS_IN_GROUP]);
        expect(await keysOf('POST', '/fact/quickfactupdate', { nFSid: A, jContacts: JSON.stringify([B]) }, lookups(fact())))
            .toEqual([READER.EDIT_FACT, READER.ADD_FACT_LINKS]);
        expect(await keysOf('POST', '/factsheet/delete', { nFSid: A }, lookups(fact({ cFType: 'QF' })))).toEqual([READER.DELETE_QFACT]);
        expect(await keysOf('POST', '/factsheet/delete', { nFSid: A }, lookups(fact({ cFType: 'F' })))).toEqual([READER.DELETE_FACT]);
        expect(await keysOf('POST', '/factsheet/delete', { nFSid: A, cFType: 'QF' }, lookups(fact({ cFType: 'F' })))).toEqual([READER.DELETE_FACT]);
    });

    it('an unknown fact is none (nothing to act on); a failed read is down', async () => {
        expect(await plan('POST', '/factsheet/delete', { nFSid: A }, lookups(null))).toBe('none');
        expect(await plan('POST', '/factsheet/save', { nFSid: A }, lookups('down'))).toBe('down');
        expect(await plan('POST', '/factsheet/delete', {}, lookups())).toBe('none');
    });

    it('DocLinks and comments', async () => {
        expect(await plan('POST', '/doclink/insertdoc', { nCaseid: CASE, nBundledetailid: A, nSesid: '' }))
            .toEqual({ keys: [READER.CREATE_DOCLINK], caseIds: [CASE], refs: [{ kind: 'document', ids: [A] }] });
        expect(await plan('POST', '/doclink/docdelete', { nDocid: A, nDMLids: '[]' })).toMatchObject({ keys: [READER.DELETE_DOCLINK], refs: [{ kind: 'docLink', ids: [A] }] });
        expect(await plan('GET', '/doclink/docdetail', { jDocids: JSON.stringify([A, B]) })).toMatchObject({ keys: [READER.OPEN_DOCLINK], refs: [{ kind: 'docLink', ids: [A, B] }] });
        expect(await plan('POST', '/comments/add', { nFSid: A, cComment: 'x' })).toMatchObject({ keys: [READER.COMMENT], refs: [{ kind: 'fact', ids: [A] }] });
    });

    it('a malformed id or list is invalid (fails closed)', async () => {
        expect(await plan('PUT', '/issue/updateCategory', { nICid: 'abc' })).toBe('invalid');
        expect(await plan('POST', '/issue/sequence', { jIssues: '{not json' })).toBe('invalid');
        expect(await plan('POST', '/issue/sequence', { jIssues: [{ nIid: 'x' }] })).toBe('invalid');
        expect(await plan('POST', '/issue/insertCategory', { nCaseid: 'zzz' })).toBe('invalid');
        expect(await plan('POST', '/fact/insertquickfact', { nCaseid: CASE, jPrivateGroupids: ['x'] })).toBe('invalid');
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, jFl: JSON.stringify([{ b: B }]) })).toBe('invalid');
        expect(await plan('POST', '/factsheet/save', { nFSid: A, jFl: JSON.stringify([[B]]) })).toBe('invalid');
        expect(await plan('POST', '/fact/insertfact', { nCaseid: CASE, nSt: 'x' })).toBe('invalid');
        expect(await plan('DELETE', '/issue/delete/multi/issue', { jIids: Array.from({ length: 5001 }, () => A) })).toBe('invalid');
    });
});
