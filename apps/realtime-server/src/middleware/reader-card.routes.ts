import {
    ReaderRoute, capturePlan, deleteFactPlan, editFactPlan, insertFactPlan, matchReaderRoute, planOf, syncPlan,
} from '@app/global/utility/module-permission/reader-card-plans';
import { READER } from '@app/global/utility/module-permission/reader-keys';
import { factsheetSaveLinks, quickUpdateLinks } from '@app/permissions';

export type { ReaderLookups, StoredFact } from '@app/global/utility/module-permission/reader-card-plans';

/**
 * Reader and analysis card (plan 2026-12-11, owner D1 (a)): the realtime-server routes of the card, the keys each asks
 * and the objects that name its case (the plans: @app/global reader-card-plans). ReaderCardMiddleware checks them.
 * Ids are read the way the DTOs read them (IsItUUID): absent, null, '', 'null', 'undefined' and '0' are no id.
 */
export const READER_ROUTES: readonly ReaderRoute[] = Object.freeze([
    // Claims and issues (realtime-server IssueController + rt-features IssuesController, both at 'issue').
    { method: 'POST', path: 'issue/insertCategory', base: READER.CREATE_CLAIM, plan: syncPlan((s) => planOf(s).case().done([READER.CREATE_CLAIM])) },
    { method: 'PUT', path: 'issue/updateCategory', base: READER.EDIT_CLAIM, plan: syncPlan((s) => planOf(s).case().ref('claim', 'nICid').done([READER.EDIT_CLAIM])) },
    { method: 'PUT', path: 'issue/updateClaimDetail', base: READER.EDIT_CLAIM, plan: syncPlan((s) => planOf(s).case().ref('claim', 'nICid').done([READER.EDIT_CLAIM])) },
    { method: 'DELETE', path: 'issue/deleteCategory', base: READER.DELETE_CLAIM, plan: syncPlan((s) => planOf(s).case().ref('claim', 'nICid').done([READER.DELETE_CLAIM])) },
    { method: 'DELETE', path: 'issue/deleteClaim', base: READER.DELETE_CLAIM, plan: syncPlan((s) => planOf(s).case().ref('claim', 'nICid').done([READER.DELETE_CLAIM])) },
    { method: 'POST', path: 'issue/insertIssue', base: READER.CREATE_ISSUE, plan: syncPlan((s) => planOf(s).case().ref('claim', 'nICid').done([READER.CREATE_ISSUE])) },
    { method: 'PUT', path: 'issue/updateIssue', base: READER.EDIT_ISSUE, plan: syncPlan((s) => planOf(s).case().ref('issue', 'nIid').ref('claim', 'nICid').done([READER.EDIT_ISSUE])) },
    { method: 'DELETE', path: 'issue/deleteIssue', base: READER.DELETE_ISSUE, plan: syncPlan((s) => planOf(s).case().ref('issue', 'nIid').done([READER.DELETE_ISSUE])) },
    { method: 'DELETE', path: 'issue/delete/multi/issue', base: READER.DELETE_ISSUE, plan: syncPlan((s) => planOf(s).case().many('issue', 'jIids').done([READER.DELETE_ISSUE])) },
    { method: 'POST', path: 'issue/sequence', base: READER.REORDER, plan: syncPlan((s) => planOf(s).case().many('issue', 'jIssues', 'nIid').done([READER.REORDER])) },
    { method: 'POST', path: 'issue/claim/sequence', base: READER.REORDER, plan: syncPlan((s) => planOf(s).case().many('claim', 'jClaims', 'nICid').done([READER.REORDER])) },
    { method: 'POST', path: 'issue/qfact/sequence', base: READER.PIN_ISSUES, plan: syncPlan((s) => planOf(s).case().many('issue', 'jIssues', 'nIid').done([READER.PIN_ISSUES])) },
    { method: 'POST', path: 'issue/qfact/claim/sequence', base: READER.PIN_ISSUES, plan: syncPlan((s) => planOf(s).case().many('claim', 'jClaims', 'nICid').done([READER.PIN_ISSUES])) },
    { method: 'POST', path: 'issue/setdefault', base: READER.PIN_ISSUES, plan: syncPlan((s) => planOf(s).case().ref('session', 'nSesid').many('issue', 'jDefault', 'nIid').done([READER.PIN_ISSUES])) },
    // Marks: quick marks (RHighlights) and issue marks (RIssueDetail).
    { method: 'POST', path: 'fact/insertHighlights', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('session', 'nSessionid').done([READER.DRAW_MARKS])) },
    { method: 'POST', path: 'issue/insertHighlights', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('session', 'nSessionid').done([READER.DRAW_MARKS])) },
    { method: 'POST', path: 'fact/deleteHighlights', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('quickMark', 'nHid').done([READER.DRAW_MARKS])) },
    { method: 'DELETE', path: 'issue/deleteHighlights', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('quickMark', 'nHid').done([READER.DRAW_MARKS])) },
    { method: 'POST', path: 'issue/removemultihighlights', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().many('quickMark', 'jHids').done([READER.DRAW_MARKS])) },
    {
        method: 'POST', path: 'issue/updateHighlightIssueIds', base: READER.DRAW_MARKS,
        plan: syncPlan((s) => planOf(s).case().ref('session', 'nSessionid').many('quickMark', 'jHids').done([READER.DRAW_MARKS])),
    },
    { method: 'POST', path: 'issue/insertIssueDetail', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('session', 'nSessionid').done([READER.DRAW_MARKS])) },
    {
        method: 'PUT', path: 'issue/updateIssueDetail', base: READER.DRAW_MARKS,
        plan: syncPlan((s) => planOf(s).case().ref('issueDetail', 'nIDid').ref('session', 'nSessionid').done([READER.DRAW_MARKS])),
    },
    { method: 'DELETE', path: 'issue/deleteIssueDetail', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('issueDetail', 'nIDid').done([READER.DRAW_MARKS])) },
    { method: 'POST', path: 'issue/update/issuedetail/note', base: READER.DRAW_MARKS, plan: syncPlan((s) => planOf(s).case().ref('issueDetail', 'nIDid').done([READER.DRAW_MARKS])) },
    // QFacts and Facts.
    { method: 'POST', path: 'fact/captureline', base: READER.CAPTURE_QFACT, plan: syncPlan((s) => capturePlan(s)) },
    { method: 'POST', path: 'fact/insertquickfact', base: READER.CAPTURE_QFACT, plan: syncPlan((s) => capturePlan(s, 'nBDid')) },
    { method: 'POST', path: 'fact/insertfact', base: READER.CREATE_FACT, plan: insertFactPlan },
    { method: 'POST', path: 'fact/quickfactupdate', base: READER.EDIT_FACT, plan: editFactPlan((s) => quickUpdateLinks(s as { jContacts?: unknown })) },
    { method: 'POST', path: 'factsheet/save', base: READER.EDIT_FACT, plan: editFactPlan((s) => factsheetSaveLinks(s as { jFl?: unknown })) },
    { method: 'POST', path: 'factsheet/delete', base: READER.DELETE_FACT, plan: deleteFactPlan },
    // DocLinks and comments.
    { method: 'POST', path: 'doclink/insertdoc', base: READER.CREATE_DOCLINK, plan: syncPlan((s) => planOf(s).case().ref('document', 'nBundledetailid').done([READER.CREATE_DOCLINK])) },
    { method: 'POST', path: 'doclink/docdelete', base: READER.DELETE_DOCLINK, plan: syncPlan((s) => planOf(s).case().ref('docLink', 'nDocid').done([READER.DELETE_DOCLINK])) },
    { method: 'GET', path: 'doclink/docdetail', base: READER.OPEN_DOCLINK, plan: syncPlan((s) => planOf(s).case().many('docLink', 'jDocids').done([READER.OPEN_DOCLINK])) },
    {
        method: 'POST', path: 'comments/add', base: READER.COMMENT,
        plan: syncPlan((s) => planOf(s).case().ref('fact', 'nFSid').ref('document', 'nBundledetailid').ref('session', 'nSesid').done([READER.COMMENT])),
    },
] as ReaderRoute[]);

/** The card route a request is (METHOD and the end of its URL path), or undefined. */
export const readerRouteOf = (method: string, url: string): ReaderRoute | undefined => matchReaderRoute(READER_ROUTES, method, url);
