import { Logger } from '@nestjs/common';
import { isUuidText } from '@app/api-kernel';
import { CardKeyDb, CardKeyRefusal, cardNotChecked } from '@app/global/utility/module-permission/card-key-check';
import { RtKey, rtKeyRefused, rtMemberKeyRefusal } from '@app/global/utility/module-permission/realtime-keys';
import { LIVE_SESSIONS_SQL, LIVE_SESSION_MAX_AGE_HOURS } from '../services/session/session-access-gate';

/**
 * Realtime card (front-end plan 2026-12-13-realtime-card, owner D1-D5 (a)): the check behind RealtimeCardMiddleware.
 *
 * A route's plan names the keys it asks, the case the request names, the sessions it reaches (by id, or through a
 * stored quick mark) and whether only a LIVE session makes it a Realtime action. "Live" is the rule the server already
 * uses to keep a live transcript to the RT page (session-access-gate LIVE_SESSIONS_SQL: live status, started within
 * LIVE_SESSION_MAX_AGE_HOURS): the Reader's transcript tab and Evidence open and mark every ended day, published or
 * not, so those stay with the Reader and Documents cards. The keys are asked for a member of every case reached
 * (rtMemberKeyRefusal: a person with no active team row keeps today's rule); a read that fails is 503.
 */

/** Each session asked for: its case and whether it is live ($1 text[] session ids, $2 the age window in hours). */
export const REALTIME_SESSION_SQL = `SELECT l."nSesid", l."bLive", s."nCaseid"::text AS "nCaseid"
 FROM (${LIVE_SESSIONS_SQL}) l JOIN "RSessionMaster" s ON s."nSesid"::text = l."nSesid"`;

/** The session of each stored quick mark ($1 uuid[] nHid). */
export const REALTIME_QUICK_MARK_SESSION_SQL = `SELECT DISTINCT h."nSessionId"::text AS "nSesid"
 FROM "RHighlights" h WHERE h."nHid" = ANY($1::uuid[]) AND h."nSessionId" IS NOT NULL`;

export interface RtPlan {
    readonly keys: readonly RtKey[];
    /** Cases the request names (checked when the plan applies). */
    readonly cases: readonly string[];
    /** Sessions the request names. */
    readonly sessions: readonly string[];
    /** Stored quick marks the request names (their session is read). */
    readonly quickMarks: readonly string[];
    /** true: the keys are asked only when one of the sessions is live. */
    readonly liveOnly: boolean;
}

export interface RtRoute {
    readonly method: 'GET' | 'POST' | 'PUT' | 'DELETE';
    /** Controller path and handler path, as Nest routes them (matched case-blind at the end of the URL path). */
    readonly path: string;
    /** The key the route is about (the refusal names it when the caller is not identified). */
    readonly base: RtKey;
    /** 'none' = not this card's concern (let it through). */
    readonly plan: (src: Record<string, unknown>) => RtPlan | 'none';
}

export const rtId = (v: unknown): string | null => (isUuidText(v) ? (v as string).toLowerCase() : null);
export const rtIds = (...values: unknown[]): string[] => values.map(rtId).filter((v): v is string => v !== null);

/** A JSON array string (or an array) of ids, lower case; anything else gives none. */
export function rtIdList(value: unknown): string[] {
    let parsed: unknown = value;
    if (typeof value === 'string') {
        try { parsed = JSON.parse(value); } catch { return []; }
    }
    return Array.isArray(parsed) ? rtIds(...parsed) : [];
}

export const rtPlan = (keys: RtKey[], parts: { cases?: unknown[]; sessions?: string[]; quickMarks?: string[]; liveOnly: boolean }): RtPlan =>
    ({ keys, cases: rtIds(...(parts.cases ?? [])), sessions: parts.sessions ?? [], quickMarks: parts.quickMarks ?? [], liveOnly: parts.liveOnly });

const logger = new Logger('RealtimeCard');

async function rows(db: CardKeyDb, text: string, params: unknown[]): Promise<any[] | 'down'> {
    try {
        const res: any = await db.rowQuery(text, params as any[]);
        if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
        return Array.isArray(res.data) ? res.data : [];
    } catch (error) {
        logger.error(`realtime card read failed: ${(error as Error)?.message ?? error}`);
        return 'down';
    }
}

const lower = (v: unknown): string | null => (typeof v === 'string' && v ? v.toLowerCase() : null);

/** null = go on; otherwise the refusal to send. `user` is the token user (never one the body names). */
export async function realtimeCardVerdict(db: CardKeyDb, route: RtRoute, src: Record<string, unknown>, user: unknown): Promise<CardKeyRefusal | null> {
    if (!isUuidText(user)) return rtKeyRefused(route.base);
    try {
        const plan = route.plan(src ?? {});
        if (plan === 'none') return null;

        const sessions = new Set(plan.sessions);
        if (plan.quickMarks.length) {
            const marks = await rows(db, REALTIME_QUICK_MARK_SESSION_SQL, [plan.quickMarks]);
            if (marks === 'down') return cardNotChecked();
            for (const m of marks) { const id = lower(m?.nSesid); if (id) sessions.add(id); }
        }

        const cases = new Set<string>();
        let live = false;
        if (sessions.size) {
            const found = await rows(db, REALTIME_SESSION_SQL, [[...sessions], LIVE_SESSION_MAX_AGE_HOURS]);
            if (found === 'down') return cardNotChecked();
            for (const s of found) {
                if (s?.bLive === true) live = true;
                if (plan.liveOnly && s?.bLive !== true) continue;
                const c = lower(s?.nCaseid);
                if (c) cases.add(c);
            }
        }
        if (plan.liveOnly && !live) return null;
        for (const c of plan.cases) cases.add(c);

        for (const nCaseid of cases) {
            const refusal = await rtMemberKeyRefusal(db, nCaseid, user, plan.keys);
            if (refusal) return refusal;
        }
        return null;
    } catch (error) {
        logger.error(`realtime card check failed: ${(error as Error)?.message ?? error}`);
        return cardNotChecked();
    }
}
