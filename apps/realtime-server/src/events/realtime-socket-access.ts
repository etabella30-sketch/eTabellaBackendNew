import { isUuid } from '../services/utility/safe-path';

/**
 * Room and session-membership rules for realtime-server's socket.io gateway.
 *
 * Identity comes from the connection middleware (libs/global ws-auth: socket.data.kind / userId /
 * isAdmin). This file decides what a verified 'user' socket may join or read; 'anonymous' sockets
 * (transition mode only) and 'service' sockets are handled in the gateway.
 */

export type RealtimeRoom =
  | { kind: 'user'; userId: string }
  | { kind: 'session'; nSesid: string }
  | { kind: 'demo' };

/** Demo rooms the legacy app joins (`<nDemoid>` and `D<nDemoid>`). nDemoid is a small integer (the SP returns 1). */
const DEMO_ROOM_RE = /^D?\d{1,9}$/;

/**
 * Parses a join-room name into one of the shapes the frontends use:
 * `U<userId>` (own user room), `S<nSesid>` (live/recorded session feed), `<n>` / `D<n>` (legacy demo).
 * Anything else (including another socket's id, which is a private delivery room) returns null.
 * The id parts are strict (UUID / short integer), so a parsed name can never equal a socket id.
 */
export function parseRealtimeRoom(room: unknown): RealtimeRoom | null {
  if (typeof room !== 'string') return null;
  const name = room.trim();
  if (name.length > 1 && name[0] === 'U' && isUuid(name.slice(1))) return { kind: 'user', userId: name.slice(1) };
  if (name.length > 1 && name[0] === 'S' && isUuid(name.slice(1))) return { kind: 'session', nSesid: name.slice(1) };
  if (DEMO_ROOM_RE.test(name)) return { kind: 'demo' };
  return null;
}

/**
 * The one name a room is joined and left under. A session room is `S` + its lower-case id whatever spelling the
 * client sent (several spellings of one session would be several socket.io rooms, and the access sweep must find
 * them all); any other value is returned as given. Server emits use the database id, which PostgreSQL prints in
 * lower case.
 */
export function canonicalRoomName<T>(name: T): T | string {
  const room = parseRealtimeRoom(name);
  return room?.kind === 'session' ? `S${room.nSesid.toLowerCase()}` : name;
}

/** Room name a join-room / leave-room payload names: the object's `room`, or the payload itself when it is a string. */
export function roomNameOf(payload: unknown): string | null {
  const raw = typeof payload === 'string' ? payload : (payload as any)?.room;
  return typeof raw === 'string' && raw.trim() ? raw.trim() : null;
}

export const sameId = (a: unknown, b: unknown): boolean =>
  typeof a === 'string' && typeof b === 'string' && a.toLowerCase() === b.toLowerCase();

/**
 * Who may see a session: the same audience the session lists use today.
 * - an explicit assignment row in RSessionDetail (et_realtime_assignment; the legacy RT lists and
 *   et_realtime_livesession_bycaseid / et_realtime_sessiondata gate on it), or
 * - membership of the session's case in TeamRelation (the rule et_is_case_member encodes; the new
 *   frontend lists every session of an open case via et_realtime_combo_sessionlist), or
 * - a global admin (checked before the query).
 * Soft-deleted sessions (dDelDt) are excluded, as every session list excludes them.
 * Per-case access limit: both the assignment and the membership branch also require that the person's
 * access to the session's case has not ended (public.et_case_access_ended), so an assigned person is
 * limited the same way a team member is.
 * Task 20 fix round 2, F1 (owner 2026-12-05 "Yes, refuse those too"): the membership branch needs an ACTIVE
 * TeamRelation row (cStatus 'A', the active-member test of the session lists and of public.rt_entry_eligible), so
 * an inactive team row alone no longer opens, reads or joins a session. The assignment branch, the global admin
 * and the ended test are unchanged.
 */
export const SESSION_ACCESS_SQL = `SELECT 1 FROM "RSessionMaster" r
 WHERE r."nSesid" = $1 AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2 AND t."cStatus" = 'A'
                  AND NOT public.et_case_access_ended($2, r."nCaseid")))
 LIMIT 1`;

/**
 * The rule as it was before F1: a TeamRelation row of ANY status. Kept for ONE caller only, an HTTP request a venue
 * box relays with its edge token (RealtimeUser.viaEdgeToken, session-access-gate.ts callerCanSeeSession): the fix
 * round 2 brief leaves edge-token callers unchanged (task-20-report.md "Fix round 2 / F1"). It is SESSION_ACCESS_SQL
 * without the active test, nothing else (session-access-gate.spec.ts pins both).
 */
export const SESSION_ACCESS_ANY_STATUS_SQL = `SELECT 1 FROM "RSessionMaster" r
 WHERE r."nSesid" = $1 AND r."dDelDt" IS NULL
   AND (EXISTS (SELECT 1 FROM "RSessionDetail" d WHERE d."nSesid" = r."nSesid" AND d."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, r."nCaseid"))
     OR EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = r."nCaseid" AND t."nUserid" = $2
                  AND NOT public.et_case_access_ended($2, r."nCaseid")))
 LIMIT 1`;

export interface RowQueryDb {
  rowQuery(text: string, params?: any[]): Promise<any>;
}

/** How long a positive answer is trusted on one connection before it is asked again (the access limit can end meanwhile). */
export const REALTIME_ACCESS_RECHECK_MS = 60_000;

/** Per-socket cache of sessions this socket has been allowed into (positive results only): session id to the time it was checked. */
export const RT_SESSIONS_CACHE_KEY = 'rtSessions';
const CACHE_KEY = RT_SESSIONS_CACHE_KEY;
/** In-flight lookups on this socket, so concurrent checks for one session share a query. */
const PENDING_KEY = 'rtSessionsPending';

export class RealtimeSessionAccess {
  /** `accessSql`: the rule text asked; SESSION_ACCESS_SQL unless the caller is an edge-token request (see above). */
  constructor(
    private readonly db: RowQueryDb,
    private readonly now: () => number = Date.now,
    private readonly accessSql: string = SESSION_ACCESS_SQL,
  ) { }

  /**
   * True when the verified user on `client` may see session `nSesid`. Fails closed: a non-UUID id,
   * a socket without a verified user, or a lookup error all return false. Positive answers are cached
   * on `client.data` and trusted for REALTIME_ACCESS_RECHECK_MS; after that the next use asks again, and a
   * no removes the entry. Negative answers are never cached. A clock that moved back counts as expired.
   * There are no timers: the check happens on use. Global admins are never queried.
   */
  // A room already joined is re-checked every REALTIME_ACCESS_RECHECK_MS by RealtimeAccessSweep (realtime-access-sweep.ts).
  async canSeeSession(client: { data?: any }, nSesid: unknown): Promise<boolean> {
    const data = client?.data;
    if (!data || data.kind !== 'user' || !isUuid(data.userId) || !isUuid(nSesid)) return false;
    const key = nSesid.toLowerCase();
    const cache: Map<string, number> = data[CACHE_KEY] instanceof Map ? data[CACHE_KEY] : (data[CACHE_KEY] = new Map<string, number>());
    const checked = cache.get(key);
    if (checked !== undefined) {
      const age = this.now() - checked;
      if (age >= 0 && age < REALTIME_ACCESS_RECHECK_MS) return true;
    }
    if (data.isAdmin === true) {
      cache.set(key, this.now());
      return true;
    }
    // Clients send join-room and fetch-data back to back; share one lookup between them.
    const pending: Map<string, Promise<boolean>> = data[PENDING_KEY] instanceof Map ? data[PENDING_KEY] : (data[PENDING_KEY] = new Map());
    let lookup = pending.get(key);
    if (!lookup) {
      lookup = this.lookup(nSesid, data.userId).finally(() => pending.delete(key));
      pending.set(key, lookup);
    }
    const allowed = await lookup;
    if (allowed) cache.set(key, this.now());
    else cache.delete(key);
    return allowed;
  }

  private async lookup(nSesid: string, userId: string): Promise<boolean> {
    try {
      const res: any = await this.db.rowQuery(this.accessSql, [nSesid, userId]);
      return !!(res?.success && Array.isArray(res.data) && res.data.length);
    } catch {
      return false;
    }
  }
}
