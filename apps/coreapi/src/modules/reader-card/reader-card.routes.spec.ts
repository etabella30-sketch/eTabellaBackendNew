import type { ReaderLookups, StoredFact } from '@app/global/utility/module-permission/reader-card-plans';
import { READER } from '@app/global/utility/module-permission/reader-keys';
import { READER_CORE_ROUTES, readerCoreRouteOf } from './reader-card.routes';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

const fact = (over: Partial<StoredFact> = {}): StoredFact =>
    ({ nCaseid: CASE, cFType: 'F', owner: true, docs: [], tasks: [], contacts: [], statuses: [], reviews: [], groups: [], ...over });
const lookups = (stored: StoredFact | null = fact()): ReaderLookups => ({ fact: jest.fn(async () => stored), openReviewId: jest.fn(async () => 71) });
async function plan(method: string, path: string, src: Record<string, unknown>, L: ReaderLookups = lookups()) {
    const route = readerCoreRouteOf(method, path);
    return route ? route.plan(src, L, USER) : undefined;
}
const keysOf = async (...args: Parameters<typeof plan>) => ((await plan(...args)) as any).keys;

describe('coreapi Reader card routes (legacy fact, comments, DocLinks, hyperlink file)', () => {
    it('one row per METHOD path; v2 routes are their own rows', () => {
        const seen = new Set(READER_CORE_ROUTES.map((r) => `${r.method} ${r.path.toLowerCase()}`));
        expect(seen.size).toBe(READER_CORE_ROUTES.length);
        expect(readerCoreRouteOf('POST', '/fact/insertfact/v2')?.path).toBe('fact/insertfact/v2');
        expect(readerCoreRouteOf('POST', '/fact/insertquickfact/v2')?.path).toBe('fact/insertquickfact/v2');
        expect(readerCoreRouteOf('GET', '/fact/getfactdetail')).toBeUndefined();
        expect(readerCoreRouteOf('GET', '/individual/tabinfo')).toBeUndefined();
    });

    it('legacy fact writes ask the same keys as their realtime twins', async () => {
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nBDid: A, nSt: 0, jFl: '[]' })).toEqual([READER.CREATE_FACT]);
        expect(await keysOf('POST', '/fact/insertfact/v2', { nCaseid: CASE, nSt: 2 })).toEqual([READER.CREATE_FACT, READER.SET_STATUS]);
        expect(await keysOf('POST', '/fact/insertfact', { nCaseid: CASE, nQFSid: A }, lookups(fact({ cFType: 'QF' })))).toEqual([READER.CONVERT_QFACT]);
        expect(await keysOf('POST', '/fact/insertquickfact', { nCaseid: CASE, nBDid: A })).toEqual([READER.CAPTURE_QFACT]);
        expect(await keysOf('POST', '/fact/insertquickfact/v2', { nCaseid: CASE, jPrivateGroupids: [B] })).toEqual([READER.CAPTURE_QFACT, READER.PUT_MARKS_IN_GROUP]);
        expect(await keysOf('POST', '/fact/factdelete', { nFSid: A }, lookups(fact({ cFType: 'QF' })))).toEqual([READER.DELETE_QFACT]);
        expect(await keysOf('POST', '/fact/factdelete', { nFSid: A })).toEqual([READER.DELETE_FACT]);
        expect(await keysOf('POST', '/fact/quickfactupdate', { nFSid: A }, lookups(fact({ cFType: 'QF' })))).toEqual([READER.EDIT_QFACT]);
        expect(await keysOf('POST', '/fact/update/factnote', { nFSid: A, jTexts: [] }, lookups(fact({ cFType: 'QF' })))).toEqual([READER.EDIT_QFACT]);
        expect(await keysOf('POST', '/fact/update/factnote', { nFSid: A, jTexts: [] })).toEqual([READER.EDIT_FACT]);
        expect(await plan('POST', '/fact/convertfact', { nFSid: A, jLinktype: '[]' })).toEqual({ keys: [READER.CONVERT_QFACT], caseIds: [], refs: [{ kind: 'fact', ids: [A] }] });
        expect(await plan('POST', '/fact/addhighlight', { nFSid: A })).toEqual({ keys: [READER.DRAW_MARKS], caseIds: [], refs: [{ kind: 'fact', ids: [A] }] });
        expect(await keysOf('POST', '/fact/deletehighlight', { nFSid: A, uuid: 'x' })).toEqual([READER.DRAW_MARKS]);
    });

    it('fact/factupdate: the dispute status is nStatus; jC / jT / jL new links ask Add fact links', async () => {
        const stored = fact({ statuses: [1], contacts: [A] });
        expect(await keysOf('POST', '/fact/factupdate', { nFSid: A, nStatus: 1, jC: JSON.stringify([A]), jT: '[]', jL: '[]' }, lookups(stored))).toEqual([READER.EDIT_FACT]);
        expect(await keysOf('POST', '/fact/factupdate', { nFSid: A, nStatus: 2, jC: JSON.stringify([A, B]), jT: '[]', jL: '[]' }, lookups(stored)))
            .toEqual([READER.EDIT_FACT, READER.SET_STATUS, READER.ADD_FACT_LINKS]);
        expect(await keysOf('POST', '/fact/factupdate', { nFSid: A, nSt: 5, nStatus: 1, jC: '[]', jT: '[]', jL: '[]' }, lookups(stored))).toEqual([READER.EDIT_FACT]);
    });

    it('comments: add, edit and delete ask Comment on facts, in the case of the fact or of the comment', async () => {
        expect(await plan('POST', '/comments/add', { nFSid: A, cMsg: 'x' })).toEqual({ keys: [READER.COMMENT], caseIds: [], refs: [{ kind: 'fact', ids: [A] }] });
        expect(await plan('PUT', '/comments/edit', { nCid: B, nFSid: A, cMsg: 'x' }))
            .toEqual({ keys: [READER.COMMENT], caseIds: [], refs: [{ kind: 'fact', ids: [A] }, { kind: 'comment', ids: [B] }] });
        expect(await plan('DELETE', '/comments/delete', { nCid: B })).toEqual({ keys: [READER.COMMENT], caseIds: [], refs: [{ kind: 'comment', ids: [B] }] });
        expect(readerCoreRouteOf('GET', '/comments/grid')).toBeUndefined();
    });

    it('DocLinks as on realtime-server', async () => {
        expect(await keysOf('POST', '/doclink/insertdoc', { nCaseid: CASE, nBundledetailid: A })).toEqual([READER.CREATE_DOCLINK]);
        expect(await keysOf('POST', '/doclink/docdelete', { nDocid: A })).toEqual([READER.DELETE_DOCLINK]);
        expect(await keysOf('GET', '/doclink/docdetail', { jDocids: JSON.stringify([A]) })).toEqual([READER.OPEN_DOCLINK]);
    });

    it('individual/gethyperlinkfile: a DocLink (nDocid) asks Open DocLinks; a document alone asks Follow hyperlinks', async () => {
        expect(await plan('GET', '/individual/gethyperlinkfile', { nBundledetailid: A, nDocid: B }))
            .toEqual({ keys: [READER.OPEN_DOCLINK], caseIds: [], refs: [{ kind: 'document', ids: [A] }, { kind: 'docLink', ids: [B] }] });
        expect(await plan('GET', '/individual/gethyperlinkfile', { nBundledetailid: A }))
            .toEqual({ keys: [READER.FOLLOW_HYPERLINKS], caseIds: [], refs: [{ kind: 'document', ids: [A] }] });
        expect(await plan('GET', '/individual/gethyperlinkfile', { nBundledetailid: A, nDocid: 'zz' })).toBe('invalid');
    });
});
