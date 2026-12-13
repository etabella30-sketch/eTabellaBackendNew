import { matchReaderRoute } from '@app/global/utility/module-permission/reader-card-plans';
import { RT, RtKey } from '@app/global/utility/module-permission/realtime-keys';
import { RtRoute, rtIdList, rtIds, rtPlan } from './realtime-card-check';

/**
 * Realtime card (front-end plan 2026-12-13-realtime-card, owner D1, D3, D4, D5 (a)): the realtime-server routes of the
 * card and the key each asks. RealtimeCardMiddleware runs them after the sign-in middleware (the Reader card's keys on
 * the same writes are asked by ReaderCardMiddleware: D4 (a), both).
 *
 *  - Quick Mark: fact/captureline is the RT page's own route (always asked); the quick mark writes and removals of a
 *    live session (removals: the session of the stored mark).
 *  - Mark in Realtime: the QFact, Fact and DocLink creates on a live session.
 *  - Open the live feed (old code RT, switch rule): the reads of a live session's feed pages, marks and data.
 *  - Acknowledge warnings: session/warnack, in the session's case (the procedure keeps its own rule after).
 */
const ids = (s: Record<string, unknown>, ...names: string[]) => rtIds(...names.map((n) => s[n]));

/** A write or read that is a Realtime action only on a live session (nSesid / nSessionid). */
const onLiveSession = (key: RtKey) => (s: Record<string, unknown>) => {
    const sessions = ids(s, 'nSesid', 'nSessionid');
    return sessions.length ? rtPlan([key], { cases: [s['nCaseid']], sessions, liveOnly: true }) : 'none';
};
/** Removing quick marks: the live rule on the session of each stored mark. */
const quickMarkRemoval = (s: Record<string, unknown>) => {
    const quickMarks = [...ids(s, 'nHid'), ...rtIdList(s['jHids'])];
    return quickMarks.length ? rtPlan([RT.QUICK_MARK], { quickMarks, liveOnly: true }) : 'none';
};

export const REALTIME_ROUTES: readonly RtRoute[] = Object.freeze([
    {
        method: 'POST', path: 'fact/captureline', base: RT.QUICK_MARK,
        plan: (s) => rtPlan([RT.QUICK_MARK], { cases: [s['nCaseid']], sessions: ids(s, 'nSesid'), liveOnly: false }),
    },
    { method: 'POST', path: 'fact/insertHighlights', base: RT.QUICK_MARK, plan: onLiveSession(RT.QUICK_MARK) },
    { method: 'POST', path: 'issue/insertHighlights', base: RT.QUICK_MARK, plan: onLiveSession(RT.QUICK_MARK) },
    { method: 'POST', path: 'fact/deleteHighlights', base: RT.QUICK_MARK, plan: quickMarkRemoval },
    { method: 'DELETE', path: 'issue/deleteHighlights', base: RT.QUICK_MARK, plan: quickMarkRemoval },
    { method: 'POST', path: 'issue/removemultihighlights', base: RT.QUICK_MARK, plan: quickMarkRemoval },
    { method: 'POST', path: 'fact/insertquickfact', base: RT.MARK, plan: onLiveSession(RT.MARK) },
    { method: 'POST', path: 'fact/insertfact', base: RT.MARK, plan: onLiveSession(RT.MARK) },
    { method: 'POST', path: 'doclink/insertdoc', base: RT.MARK, plan: onLiveSession(RT.MARK) },
    { method: 'GET', path: 'feed/pages/total', base: RT.LIVE_FEED, plan: onLiveSession(RT.LIVE_FEED) },
    { method: 'GET', path: 'feed/pages/data', base: RT.LIVE_FEED, plan: onLiveSession(RT.LIVE_FEED) },
    { method: 'GET', path: 'feed/annotations', base: RT.LIVE_FEED, plan: onLiveSession(RT.LIVE_FEED) },
    { method: 'GET', path: 'session/sessiondata', base: RT.LIVE_FEED, plan: onLiveSession(RT.LIVE_FEED) },
    { method: 'GET', path: 'session/SessionDataV2', base: RT.LIVE_FEED, plan: onLiveSession(RT.LIVE_FEED) },
    {
        method: 'POST', path: 'session/warnack', base: RT.ACK_WARNINGS,
        plan: (s) => rtPlan([RT.ACK_WARNINGS], { sessions: ids(s, 'nSesid'), liveOnly: false }),
    },
] as RtRoute[]);

/** The card route of a realtime-server request (METHOD and the end of its URL path), or undefined. */
export const realtimeRouteOf = (method: string, url: string): RtRoute | undefined => matchReaderRoute(REALTIME_ROUTES, method, url);
