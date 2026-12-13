import { CardKeyDb } from '@app/global/utility/module-permission/card-key-check';
import { RT, rtMemberKeyRefusal } from '@app/global/utility/module-permission/realtime-keys';
import { isUuid } from '../services/utility/safe-path';

/**
 * Realtime card (front-end plan 2026-12-13-realtime-card, D1 + D3 (a)): may this person receive a session's live feed
 * over the socket? Open the live feed follows its old code RT (switch rule): RT denied AND its switch on refuses. Asked
 * for a member of the session's case only (rtMemberKeyRefusal: a person with no active team row, such as a session
 * assignee, keeps today's rule). RealtimeSessionAccess asks it on join-room / fetch-data / fetch-missing-page after
 * the session access rule (an unknown answer refuses there), and RealtimeAccessSweep on every pass (an unknown answer
 * keeps the room until the next pass). Super admins never reach it (both callers let them through first).
 */
export interface FeedVerdict {
  readonly answer: 'yes' | 'no' | 'unknown';
  /** The session's case, when it was read. */
  readonly nCaseid: string | null;
}

export type RealtimeFeedRule = (nSesid: string, userId: string) => Promise<FeedVerdict>;

/** $1 = the session id: its case. */
export const FEED_SESSION_CASE_SQL = `SELECT r."nCaseid"::text AS "nCaseid" FROM "RSessionMaster" r WHERE r."nSesid" = $1::uuid`;

export function realtimeFeedRule(db: CardKeyDb): RealtimeFeedRule {
  return async (nSesid: string, userId: string): Promise<FeedVerdict> => {
    if (!isUuid(nSesid) || !isUuid(userId)) return { answer: 'unknown', nCaseid: null };
    let nCaseid: string | null;
    try {
      const res: any = await db.rowQuery(FEED_SESSION_CASE_SQL, [nSesid]);
      if (!res?.success || !Array.isArray(res.data)) return { answer: 'unknown', nCaseid: null };
      const c = res.data[0]?.nCaseid;
      nCaseid = typeof c === 'string' && c ? c.toLowerCase() : null;
    } catch {
      return { answer: 'unknown', nCaseid: null };
    }
    // No such session: the access rule (which excludes deleted and unknown sessions) decides alone.
    if (!nCaseid) return { answer: 'yes', nCaseid: null };
    const refusal = await rtMemberKeyRefusal(db, nCaseid, userId, [RT.LIVE_FEED]);
    if (!refusal) return { answer: 'yes', nCaseid };
    return { answer: refusal.status === 403 ? 'no' : 'unknown', nCaseid };
  };
}
