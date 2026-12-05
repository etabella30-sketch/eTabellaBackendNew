/**
 * Room rules for socket-app's socket.io gateway (/socketservice/socket.io).
 *
 * Identity comes from the connection middleware (libs/global ws-auth: socket.data.kind / userId /
 * isAdmin). This file decides what a verified 'user' socket may join or drive; 'anonymous' sockets
 * (transition mode only) and 'service' sockets are handled in the gateway.
 *
 * Every lookup is a parametrised query on ids that were validated as UUIDs first. Lookups fail
 * closed (a query error is a "no"), and only positive answers are cached, on `client.data`, for
 * the life of the socket.
 */

import { CASE_ACCESS_STATE_BATCH_SQL, CASE_OF_REF_SQL, CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, CASES_LIST_AUDIENCE_SQL, FACT_VIEW_SQL } from '@app/permissions';
import { isCaseAccessEnforced } from '@app/global/case-access';

/** Sent to a socket taken out of a room because the person's access ended (Task 24); same name as realtime-server's. */
export const ACCESS_REVOKED_EVENT = 'access-revoked';

/**
 * Case standing (Task 24): an active team row or a session assignment in the case, the CASES_LIST_AUDIENCE rule
 * (libs/permissions). The access-limit end applies only while CASE_ACCESS_ENFORCE is on, read per call.
 */
export function caseStandingSql(enforced: boolean = isCaseAccessEnforced()): string {
  return enforced ? CASES_LIST_AUDIENCE_SQL : CASES_LIST_AUDIENCE_LIMIT_OFF_SQL;
}

type RoomKind = 'present' | 'fact';

/** One room a socket must leave: the room, its object, the object's case (or '') and why. */
export interface RoomRevocation {
  room: string;
  kind: RoomKind;
  id: string;
  nCaseid: string;
  reason: 'ended' | 'revoked';
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export const isUuid = (value: unknown): value is string => typeof value === 'string' && UUID_RE.test(value);

export const sameId = (a: unknown, b: unknown): boolean =>
  typeof a === 'string' && typeof b === 'string' && a.toLowerCase() === b.toLowerCase();

/** Room name a join/leave payload names: the object's `room`, or the payload itself when it is a string. */
export function roomNameOf(payload: unknown): string | null {
  const raw = typeof payload === 'string' ? payload : (payload as any)?.room;
  return typeof raw === 'string' && raw.trim() ? raw.trim() : null;
}

/** `<prefix><uuid>` -> the lower-cased uuid, else null. */
function idAfterPrefix(name: unknown, prefix: string): string | null {
  if (typeof name !== 'string') return null;
  const s = name.trim();
  if (!s.startsWith(prefix)) return null;
  const id = s.slice(prefix.length);
  return isUuid(id) ? id.toLowerCase() : null;
}

/** `P<nPresentid>` -> nPresentid. */
export const presentIdOfRoom = (name: unknown): string | null => idAfterPrefix(name, 'P');
/** `FACT_<nFSid>` -> nFSid. */
export const factIdOfRoom = (name: unknown): string | null => idAfterPrefix(name, 'FACT_');
/** `U<nUserid>` -> nUserid. */
export const userIdOfRoom = (name: unknown): string | null => idAfterPrefix(name, 'U');

export const presentRoom = (nPresentid: string): string => `P${nPresentid.toLowerCase()}`;
export const factRoom = (nFSid: string): string => `FACT_${nFSid.toLowerCase()}`;

/**
 * Host = PresentationMaster.nCreateid (the `isHost` of present.et_present_individual_detail, which
 * the legacy app uses to decide who drives the presentation); member = a present."PMUser" row
 * (et_present_insertupdate_users adds / removes them) that the host has not paused: the host's
 * pause sets PMUser.cStatus = 'I' before it sends present-pause-user, and the legacy app itself
 * never joins the room while its cUStatus is 'I'.
 */
export const PRESENT_ROLE_SQL = `SELECT (p."nCreateid" = $2) AS "isHost",
       EXISTS (SELECT 1 FROM present."PMUser" u
                WHERE u."nPresentid" = p."nPresentid" AND u."nUserid" = $2
                  AND u."cStatus" IS DISTINCT FROM 'I') AS "isMember"
  FROM present."PresentationMaster" p
 WHERE p."nPresentid" = $1
 LIMIT 1`;

/**
 * The bCanView rule of public.et_fact_permissions (the gate realtime-server's factsheet reads use): the fact's
 * owner, an FMShared recipient, or an active-member assignee of a task linked to the fact on its case; no admin /
 * case-role bypass. Defined once in @app/permissions (fact-audience.ts, Phase 10 of the shared-libraries plan, where
 * the comment broadcast lists the same viewers) and re-exported here for the gateway and its specs.
 */
export { FACT_VIEW_SQL };

export interface RowQueryDb {
  rowQuery(text: string, params?: any[]): Promise<any>;
}

export type PresentRole = 'host' | 'member';

/** Per-socket cache of positive answers: `P:<id>:host`, `P:<id>:member`, `F:<id>`. */
const CACHE_KEY = 'socketAcl';

function verifiedUser(client: { data?: any }): string | null {
  const data = client?.data;
  return data && data.kind === 'user' && isUuid(data.userId) ? data.userId : null;
}

function cacheOf(client: { data?: any }): Set<string> {
  const data = client.data;
  return data[CACHE_KEY] instanceof Set ? data[CACHE_KEY] : (data[CACHE_KEY] = new Set<string>());
}

/**
 * The role this socket was granted in presentation `nPresentid` when it joined the room (the cached
 * answer of SocketRoomAccess.presentRole; no query), or null. A user socket can only be in a `P`
 * room through that check, so a socket in the room always carries its role here.
 */
export function cachedPresentRole(client: { data?: any } | null | undefined, nPresentid: unknown): PresentRole | null {
  const cache = client?.data?.[CACHE_KEY];
  if (!(cache instanceof Set) || !isUuid(nPresentid)) return null;
  const id = nPresentid.toLowerCase();
  if (cache.has(`P:${id}:host`)) return 'host';
  if (cache.has(`P:${id}:member`)) return 'member';
  return null;
}

export class SocketRoomAccess {
  constructor(private readonly db: RowQueryDb, private readonly onError: (msg: string) => void = () => undefined) { }

  /**
   * The verified user's role in presentation `nPresentid`: 'host', 'member', or null (no access,
   * not a verified user, malformed id, or lookup error).
   */
  async presentRole(client: { data?: any }, nPresentid: unknown): Promise<PresentRole | null> {
    const me = verifiedUser(client);
    if (!me || !isUuid(nPresentid)) return null;
    const id = nPresentid.toLowerCase();
    const cache = cacheOf(client);
    if (cache.has(`P:${id}:host`)) return 'host';
    if (cache.has(`P:${id}:member`)) return 'member';
    const role = await this.roleOf(me, id);
    if (!role) return null;
    // Task 24: the role alone is not enough; the person must also still stand in the presentation's case.
    const standing = await this.standingIn(client, me, 'present', id);
    if (!standing?.ok) return null;
    cache.add(`P:${id}:${role}`);
    return role;
  }

  /** Rows of one parametrised query, or undefined after logging when the lookup failed. */
  private async rows(sql: string, params: any[], what: string): Promise<any[] | undefined> {
    try {
      const res: any = await this.db.rowQuery(sql, params);
      if (!res?.success) {
        this.onError(`${what} lookup failed: ${res?.error ?? 'unknown error'}`);
        return undefined;
      }
      return Array.isArray(res.data) ? res.data : [];
    } catch (error) {
      this.onError(`${what} lookup failed: ${(error as any)?.message ?? error}`);
      return undefined;
    }
  }

  /** 'host' / 'member' / null from PRESENT_ROLE_SQL, uncached; undefined when the lookup failed. */
  private async roleOf(me: string, id: string): Promise<PresentRole | null | undefined> {
    const data = await this.rows(PRESENT_ROLE_SQL, [id, me], `presentation ${id}`);
    if (!data) return undefined;
    const row = data[0];
    if (row?.isHost === true) return 'host';
    if (row?.isMember === true) return 'member';
    return null;
  }

  /** FACT_VIEW_SQL, uncached; undefined when the lookup failed. */
  private async viewsFact(me: string, id: string): Promise<boolean | undefined> {
    const data = await this.rows(FACT_VIEW_SQL, [id, me], `fact ${id}`);
    return data ? data.length > 0 : undefined;
  }

  /**
   * Whether the person stands in the case of presentation / fact `id` (caseStandingSql), with that case; undefined
   * when a lookup failed. A platform admin (socket.data.isAdmin, set at sign-in) needs no standing, as on HTTP.
   * An object with no case gives no standing.
   */
  private async standingIn(client: { data?: any }, me: string, kind: RoomKind, id: string): Promise<{ ok: boolean; nCaseid: string } | undefined> {
    if (client?.data?.isAdmin === true) return { ok: true, nCaseid: '' };
    const found = await this.rows(CASE_OF_REF_SQL[kind], [id], `${kind} ${id} case`);
    if (!found) return undefined;
    const nCaseid = found[0]?.nCaseid;
    if (!isUuid(nCaseid)) return { ok: false, nCaseid: '' };
    const caseId = nCaseid.toLowerCase();
    const audience = await this.rows(caseStandingSql(), [[caseId], me], `case ${caseId} standing`);
    if (!audience) return undefined;
    return { ok: audience.length > 0, nCaseid: caseId };
  }

  /** 'ended' when the switch is on and the person's access limit in the case has passed; otherwise 'revoked'. */
  private async reasonFor(me: string, nCaseid: string): Promise<'ended' | 'revoked'> {
    if (!nCaseid || !isCaseAccessEnforced()) return 'revoked';
    const data = await this.rows(CASE_ACCESS_STATE_BATCH_SQL, [me, [nCaseid]], `case ${nCaseid} access state`);
    return data?.[0]?.bEnded === true ? 'ended' : 'revoked';
  }

  /**
   * Task 24: re-checks every Presentation and FACT comment room this socket is in, against the database, uncached.
   * Returns the rooms it must leave (and forgets their cached answers), plus how many rooms could not be checked: a
   * failed lookup keeps the room until the next pass; only a confirmed "no" evicts.
   */
  async recheck(client: { data?: any; rooms?: Set<string> }): Promise<{ revoked: RoomRevocation[]; failed: number }> {
    const out = { revoked: [] as RoomRevocation[], failed: 0 };
    const me = verifiedUser(client);
    if (!me) return out;
    for (const room of Array.from(client.rooms ?? [])) {
      const pid = presentIdOfRoom(room);
      const fid = pid ? null : factIdOfRoom(room);
      const kind: RoomKind | null = pid ? 'present' : fid ? 'fact' : null;
      const id = pid ?? fid;
      if (!kind || !id) continue;
      const standing = await this.standingIn(client, me, kind, id);
      if (!standing) { out.failed++; continue; }
      const allowed = kind === 'present' ? await this.roleOf(me, id) : await this.viewsFact(me, id);
      if (allowed === undefined) { out.failed++; continue; }
      if (standing.ok && allowed) continue;
      const reason = standing.ok ? 'revoked' : await this.reasonFor(me, standing.nCaseid);
      const cache = cacheOf(client);
      if (kind === 'present') { cache.delete(`P:${id}:host`); cache.delete(`P:${id}:member`); } else cache.delete(`F:${id}`);
      out.revoked.push({ room, kind, id, nCaseid: standing.nCaseid, reason });
    }
    return out;
  }

  /** Drops a cached member answer (after the host paused this user), so the next join re-checks. */
  forgetPresentMember(client: { data?: any }, nPresentid: unknown): void {
    const cache = client?.data?.[CACHE_KEY];
    if (cache instanceof Set && isUuid(nPresentid)) cache.delete(`P:${nPresentid.toLowerCase()}:member`);
  }

  /** True when the verified user may view fact `nFSid` (et_fact_permissions bCanView). */
  async canViewFact(client: { data?: any }, nFSid: unknown): Promise<boolean> {
    const me = verifiedUser(client);
    if (!me || !isUuid(nFSid)) return false;
    const id = nFSid.toLowerCase();
    const cache = cacheOf(client);
    if (cache.has(`F:${id}`)) return true;
    if (!(await this.viewsFact(me, id))) return false;
    // Task 24: viewing the fact is not enough; the person must also still stand in the fact's case.
    const standing = await this.standingIn(client, me, 'fact', id);
    if (!standing?.ok) return false;
    cache.add(`F:${id}`);
    return true;
  }
}
