import { isCaseAccessEnforced } from '@app/global/case-access';
import { SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, SESSIONS_LIST_ACCESS_SQL } from '@app/permissions';
import { isUuid } from '../services/utility/safe-path';
import type { RealtimeFeedRule } from './realtime-feed-rule';
import { parseRealtimeRoom, RowQueryDb, RT_SESSIONS_CACHE_KEY } from './realtime-socket-access';

/**
 * Sent to one socket only, after it was removed from a room because its access ended or was taken away (Task 24).
 * Payload: { room, nSesid, nCaseid ('' when not known), reason: 'ended' (the access limit passed) | 'revoked' |
 * 'permission' (Realtime card: Open the live feed is refused in the session's case) }.
 */
export const ACCESS_REVOKED_EVENT = 'access-revoked';

/** Sessions among $1 whose case access has ended for user $2: only used to say WHY a revoked room was left. */
export const ENDED_SESSIONS_SQL = `SELECT r."nSesid", r."nCaseid" FROM "RSessionMaster" r
 WHERE r."nSesid" = ANY($1::uuid[]) AND public.et_case_access_ended($2, r."nCaseid")`;

export interface SweepSocket {
  id: string;
  data?: any;
  rooms: Set<string>;
  leave(room: string): unknown;
  emit(event: string, payload: unknown): unknown;
  disconnect?(close?: boolean): unknown;
}

const BATCH = 200;

/** Sockets of one pass whose re-check query failed, and the first failure's message: reported in one line. */
interface QueryFailures { sockets: number; first: unknown }

interface Pending { sockets: Iterable<SweepSocket>; users: Set<string> | null }

/**
 * Re-check of the live-session rooms a verified user socket has joined, against the JOIN rule (Task 24): the batch
 * form of SESSION_ACCESS_SQL (SESSIONS_LIST_ACCESS_SQL; its limit-off twin while CASE_ACCESS_ENFORCE is off, read on
 * every pass). A held session missing from a SUCCESSFUL answer is left (team row inactive or removed, assignment
 * removed, access ended, session deleted); a query problem leaves the socket as it is and the next pass tries again.
 * Run every REALTIME_ACCESS_RECHECK_MS over all local sockets, and on CASE-ACCESS-CHANGED for the users it names.
 * Global admins, service, anonymous and venue-box device sockets are never checked (devices live in `/edge`).
 */
export class RealtimeAccessSweep {
  private running = false;
  private pending: Pending | null = null;
  private drained: Promise<void> = Promise.resolve();
  private release: (() => void) | null = null;

  constructor(
    private readonly db: RowQueryDb,
    private readonly enforced: () => boolean = isCaseAccessEnforced,
    private readonly log?: { warn(msg: string): void },
    /** Realtime card (D1 + D3 (a)): Open the live feed, asked for every held session the access rule still allows. */
    private readonly feedRule?: RealtimeFeedRule,
  ) { }

  /** Resolves when no pass is running or waiting (tests, shutdown). */
  idle(): Promise<void> {
    return this.drained;
  }

  /**
   * One pass over `sockets` (only the sockets of `users` when given). A pass asked for while one runs is not lost: it
   * is merged into the one waiting (latest sockets, union of users, "everyone" wins) and runs right after; the call
   * itself then returns 0.
   */
  async sweepOnce(sockets: Iterable<SweepSocket>, users?: readonly string[] | null): Promise<number> {
    const wanted = users && users.length ? new Set(users.map(u => String(u).toLowerCase())) : null;
    if (this.running) {
      const prev = this.pending;
      const merged = !prev || !prev.users || !wanted ? null : new Set([...prev.users, ...wanted]);
      this.pending = { sockets, users: prev ? merged : wanted };
      return 0;
    }
    this.running = true;
    this.drained = new Promise<void>(resolve => { this.release = resolve; });
    let left = 0;
    try {
      left = await this.pass(sockets, wanted);
      while (this.pending) {
        const next = this.pending;
        this.pending = null;
        await this.pass(next.sockets, next.users);
      }
    } finally {
      this.running = false;
      const release = this.release;
      this.release = null;
      release?.();
    }
    return left;
  }

  private async pass(sockets: Iterable<SweepSocket>, users: Set<string> | null): Promise<number> {
    let left = 0;
    const failures: QueryFailures = { sockets: 0, first: undefined };
    try {
      const enforced = this.enforced() === true;
      for (const socket of sockets) {
        try {
          left += await this.sweepSocket(socket, users, enforced, failures);
        } catch (err: any) {
          this.warn(err);
        }
      }
    } catch (err: any) {
      this.warn(err);
    } finally {
      // A database that is down fails every socket: one line per pass, not one per socket per batch.
      if (failures.sockets) this.warnLine(`pass problem: ${failures.sockets} socket(s) not checked, the session access query failed: ${messageOf(failures.first)}`);
    }
    return left;
  }

  private async sweepSocket(socket: SweepSocket, users: Set<string> | null, enforced: boolean, failures: QueryFailures): Promise<number> {
    const data = socket?.data;
    if (!data || data.kind !== 'user' || !isUuid(data.userId) || data.isAdmin === true) return 0;
    if (users && !users.has(data.userId.toLowerCase())) return 0;
    // lower-case session id -> every room name this socket holds for it (joins are canonical, but any other
    // spelling still held must be found too: one left behind would keep the feed coming)
    const held = new Map<string, string[]>();
    for (const room of Array.from(socket.rooms ?? [])) {
      const parsed = parseRealtimeRoom(room);
      if (parsed?.kind !== 'session') continue;
      const key = parsed.nSesid.toLowerCase();
      const names = held.get(key);
      if (names) names.push(room);
      else held.set(key, [room]);
    }
    if (!held.size) return 0;

    const ids = Array.from(held.keys());
    const revoked: string[] = [];
    /** Held sessions left because Open the live feed is refused: session id to its case. */
    const refused = new Map<string, string>();
    let failed = false;
    const sql = enforced ? SESSIONS_LIST_ACCESS_SQL : SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL;
    for (let i = 0; i < ids.length; i += BATCH) {
      const batch = ids.slice(i, i + BATCH);
      let rows: any[];
      try {
        // A hung query stalls this pass, and so every later one, until the database ends it: the pool sets no statement_timeout.
        const res: any = await this.db.rowQuery(sql, [batch, data.userId]);
        if (!res?.success || !Array.isArray(res.data)) throw new Error('unexpected result');
        rows = res.data;
      } catch (err: any) {
        if (!failed) failures.sockets++;
        failed = true;
        if (failures.first === undefined) failures.first = err;
        continue; // unknown is not revoked: this batch stays as it is until the next pass
      }
      const still = new Set(rows.map(r => (typeof r?.nSesid === 'string' ? r.nSesid.toLowerCase() : '')).filter(Boolean));
      for (const id of batch) if (!still.has(id)) revoked.push(id);
      if (this.feedRule) {
        for (const id of batch) {
          if (!still.has(id)) continue;
          const verdict = await this.feedRule(id, data.userId);
          // unknown is not revoked: the room stays until the next pass
          if (verdict.answer === 'no') {
            revoked.push(id);
            refused.set(id, verdict.nCaseid ?? '');
          }
        }
      }
    }
    if (!revoked.length) return 0;

    const noLongerAllowed = revoked.filter(id => !refused.has(id));
    const endedCase = enforced && noLongerAllowed.length ? await this.endedCases(noLongerAllowed, data.userId) : new Map<string, string>();
    let left = 0;
    for (const key of revoked) {
      const rooms = held.get(key) ?? [];
      // The cached yes goes first, so a concurrent canSeeSession asks the database again instead of passing.
      if (data[RT_SESSIONS_CACHE_KEY] instanceof Map) data[RT_SESSIONS_CACHE_KEY].delete(key);
      let leftOne = false;
      for (const room of rooms) {
        try {
          await socket.leave(room);
          leftOne = true;
        } catch (err: any) {
          this.warn(err); // the other spellings are still left; this one is tried again on the next pass
        }
      }
      if (!leftOne) continue;
      const nCaseid = endedCase.get(key);
      const notice = refused.has(key)
        ? { room: `S${key}`, nSesid: key, nCaseid: refused.get(key) ?? '', reason: 'permission' }
        : { room: `S${key}`, nSesid: key, nCaseid: nCaseid ?? '', reason: nCaseid ? 'ended' : 'revoked' };
      try {
        socket.emit(ACCESS_REVOKED_EVENT, notice);
        left++;
      } catch (err: any) {
        this.warn(err);
      }
    }
    if (left && Array.from(socket.rooms ?? []).every(r => r === socket.id)) {
      try {
        socket.disconnect?.(true);
      } catch (err: any) {
        this.warn(err);
      }
    }
    return left;
  }

  /** Which of the revoked sessions ended by the access limit, with their case. A failure here only loses the reason. */
  private async endedCases(ids: string[], userId: string): Promise<Map<string, string>> {
    const out = new Map<string, string>();
    try {
      for (let i = 0; i < ids.length; i += BATCH) {
        const res: any = await this.db.rowQuery(ENDED_SESSIONS_SQL, [ids.slice(i, i + BATCH), userId]);
        if (!res?.success || !Array.isArray(res.data)) continue;
        for (const row of res.data) {
          if (typeof row?.nSesid === 'string' && typeof row?.nCaseid === 'string' && row.nCaseid) out.set(row.nSesid.toLowerCase(), row.nCaseid.toLowerCase());
        }
      }
    } catch { /* the eviction stands; it is reported as 'revoked' */ }
    return out;
  }

  private warn(err: any): void {
    this.warnLine(`pass problem: ${messageOf(err)}`);
  }

  private warnLine(text: string): void {
    try {
      this.log?.warn(`[rt-access-sweep] ${text}`);
    } catch { /* logging never breaks a pass */ }
  }
}

function messageOf(err: any): string {
  return typeof err?.message === 'string' ? err.message : 'error';
}
