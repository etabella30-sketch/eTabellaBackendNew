import {
    NO_LINKS, ReaderRoute, capturePlan, deleteFactPlan, editFactPlan, insertFactPlan, matchReaderRoute, planOf, syncPlan,
} from '@app/global/utility/module-permission/reader-card-plans';
import { READER, ReaderKey } from '@app/global/utility/module-permission/reader-keys';
import { factUpdateLinks, quickUpdateLinks } from '@app/permissions';

/**
 * Reader and analysis card (front-end plan 2026-12-11-reader-and-analysis-card, owner D1 (a)): the coreapi routes of
 * the card that the realtime-server table (apps/realtime-server/src/middleware/reader-card.routes.ts) does not cover.
 * The legacy fact/* writes are no longer called by the front end (it writes through realtime-server) but are still
 * served, so they ask the same keys as their realtime twins. comments/* is served here only (edit and delete); the
 * DocLink routes are the shared rt-features controllers; individual/gethyperlinkfile is decision D4.
 */
const factRef = (key: ReaderKey) => syncPlan((s) => planOf(s).ref('fact', 'nFSid').done([key]));
const commentPlan = syncPlan((s) =>
    planOf(s).case().ref('fact', 'nFSid').ref('comment', 'nCid').ref('document', 'nBundledetailid').ref('session', 'nSesid').done([READER.COMMENT]));

export const READER_CORE_ROUTES: readonly ReaderRoute[] = Object.freeze([
    // Legacy fact writes (apps/coreapi/src/controllers/fact/fact.controller.ts).
    { method: 'POST', path: 'fact/insertfact', base: READER.CREATE_FACT, plan: insertFactPlan },
    { method: 'POST', path: 'fact/insertfact/v2', base: READER.CREATE_FACT, plan: insertFactPlan },
    { method: 'POST', path: 'fact/insertquickfact', base: READER.CAPTURE_QFACT, plan: syncPlan((s) => capturePlan(s, 'nBDid')) },
    { method: 'POST', path: 'fact/insertquickfact/v2', base: READER.CAPTURE_QFACT, plan: syncPlan((s) => capturePlan(s, 'nBDid')) },
    { method: 'POST', path: 'fact/factdelete', base: READER.DELETE_FACT, plan: deleteFactPlan },
    { method: 'POST', path: 'fact/factupdate', base: READER.EDIT_FACT, plan: editFactPlan((s) => factUpdateLinks(s as { jC?: unknown }), { dispute: 'nStatus' }) },
    { method: 'POST', path: 'fact/quickfactupdate', base: READER.EDIT_FACT, plan: editFactPlan((s) => quickUpdateLinks(s as { jContacts?: unknown })) },
    { method: 'POST', path: 'fact/update/factnote', base: READER.EDIT_FACT, plan: editFactPlan(NO_LINKS) },
    { method: 'POST', path: 'fact/convertfact', base: READER.CONVERT_QFACT, plan: factRef(READER.CONVERT_QFACT) },
    { method: 'POST', path: 'fact/addhighlight', base: READER.DRAW_MARKS, plan: factRef(READER.DRAW_MARKS) },
    { method: 'POST', path: 'fact/deletehighlight', base: READER.DRAW_MARKS, plan: factRef(READER.DRAW_MARKS) },
    // Fact comments (rt-features CommentsController + CommentsLiveController, mount 'live').
    { method: 'POST', path: 'comments/add', base: READER.COMMENT, plan: commentPlan },
    { method: 'PUT', path: 'comments/edit', base: READER.COMMENT, plan: commentPlan },
    { method: 'DELETE', path: 'comments/delete', base: READER.COMMENT, plan: commentPlan },
    // DocLinks (rt-features DocLinkController, mount 'rows').
    { method: 'POST', path: 'doclink/insertdoc', base: READER.CREATE_DOCLINK, plan: syncPlan((s) => planOf(s).case().ref('document', 'nBundledetailid').done([READER.CREATE_DOCLINK])) },
    { method: 'POST', path: 'doclink/docdelete', base: READER.DELETE_DOCLINK, plan: syncPlan((s) => planOf(s).case().ref('docLink', 'nDocid').done([READER.DELETE_DOCLINK])) },
    { method: 'GET', path: 'doclink/docdetail', base: READER.OPEN_DOCLINK, plan: syncPlan((s) => planOf(s).case().many('docLink', 'jDocids').done([READER.OPEN_DOCLINK])) },
    // D4: the file a hyperlink or a DocLink opens.
    {
        method: 'GET', path: 'individual/gethyperlinkfile', base: READER.FOLLOW_HYPERLINKS,
        plan: syncPlan((s) => {
            const p = planOf(s).ref('document', 'nBundledetailid').ref('docLink', 'nDocid');
            return p.done([p.refs.some((r) => r.kind === 'docLink') ? READER.OPEN_DOCLINK : READER.FOLLOW_HYPERLINKS]);
        }),
    },
] as ReaderRoute[]);

/** The card route of a coreapi request, or undefined. */
export const readerCoreRouteOf = (method: string, url: string): ReaderRoute | undefined => matchReaderRoute(READER_CORE_ROUTES, method, url);
