import { isCaseAccessEnforced } from '@app/global/case-access';
import { isUuid } from '../services/utility/safe-path';
import { parseRealtimeRoom, RowQueryDb, RT_SESSIONS_CACHE_KEY } from './realtime-socket-access';

/** Sent to one socket only, after it was removed from a session room because its case access ended. */
export const SESSION_ACCESS_ENDED_EVENT = 'session-access-ended';

/** Sessions among $1 whose case access has ended for user $2. A row = a definite "ended". */
export const ENDED_SESSIONS_SQL = `SELECT r."nSesid", r."nCaseid" FROM "RSessionMaster" r
 WHERE r."nSesid" = ANY($1::uuid[]) AND public.et_case_access_ended($2, r."nCaseid")`;

export interface SweepSocket {
  id: string;
  data?: any;
  rooms: Set<string>;
  leave(room: string): unknown;
  emit(event: string, payload: unknown): unknown;
}

const BATCH = 200;

/**
 * Periodic re-check of the live-session rooms a verified user socket has joined (per-case access limit).
 * Evicts only on a definite "ended" row; any query problem leaves the socket as it is.
 */
export class RealtimeAccessSweep {
  private running = false;

  constructor(
    private readonly db: RowQueryDb,
    private readonly enforced: () => boolean = isCaseAccessEnforced,
    private readonly log?: { warn(msg: string): void },
  ) { }

  async sweepOnce(sockets: Iterable<SweepSocket>): Promise<number> {
    if (this.running) return 0;
    this.running = true;
    let left = 0;
    try {
      if (!this.enforced()) return 0;
      for (const socket of sockets) {
        try {
          left += await this.sweepSocket(socket);
        } catch (err: any) {
          this.warn(err);
        }
      }
    } catch (err: any) {
      this.warn(err);
    } finally {
      this.running = false;
    }
    return left;
  }

  private async sweepSocket(socket: SweepSocket): Promise<number> {
    const data = socket?.data;
    if (!data || data.kind !== 'user' || !isUuid(data.userId) || data.isAdmin === true) return 0;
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
    let left = 0;
    for (let i = 0; i < ids.length; i += BATCH) {
      let rows: any[];
      try {
        const res: any = await this.db.rowQuery(ENDED_SESSIONS_SQL, [ids.slice(i, i + BATCH), data.userId]);
        if (!res?.success || !Array.isArray(res.data)) { this.warn(new Error('unexpected result')); continue; }
        rows = res.data;
      } catch (err: any) {
        this.warn(err);
        continue;
      }
      for (const row of rows) {
        const key = typeof row?.nSesid === 'string' ? row.nSesid.toLowerCase() : '';
        const rooms = held.get(key);
        if (!rooms) continue;
        held.delete(key);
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
        try {
          socket.emit(SESSION_ACCESS_ENDED_EVENT, { nSesid: key, nCaseid: String(row.nCaseid ?? '').toLowerCase() });
          left++;
        } catch (err: any) {
          this.warn(err);
        }
      }
    }
    return left;
  }

  private warn(err: any): void {
    try {
      this.log?.warn(`[rt-access-sweep] pass problem: ${typeof err?.message === 'string' ? err.message : 'error'}`);
    } catch { /* logging never breaks a pass */ }
  }
}
