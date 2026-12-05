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

import { FACT_VIEW_SQL, factTeamRead } from '@app/permissions';
import type { RowQuery } from '@app/api-kernel';
import { isCaseAccessEnforced } from '@app/global/case-access';

/** Sent to a socket taken out of a room because the person's access ended (Task 24); same name as realtime-server's. */
export const ACCESS_REVOKED_EVENT = 'access-revoked';

/** A row of PRESENT_STANDING_SQL. */
export interface PresentStandingRow {
  nCaseid?: unknown;
  bAccountActive?: unknown;
  bAdmin?: unknown;
  bHasRow?: unknown;
  bActiveRow?: unknown;
  bEnded?: unknown;
}

/**
 * Task 24 fix round 1 (I2, controller ruling) - the presentation rule beyond the host / member role: an active account
 * AND NOT (a team row in the presentation's case that is inactive - rows exist and none is active - or, while the
 * switch is on, ended). A person with no team row there (an external host / member) is governed by the role alone.
 * A platform admin is exempt from the team-row part, not from the account test. No row (unknown presentation): no.
 */
export function presentStanding(row: PresentStandingRow | undefined, enforced: boolean): { ok: boolean; nCaseid: string; reason: 'ended' | 'revoked' } {
  const nCaseid = isUuid(row?.nCaseid) ? row!.nCaseid.toLowerCase() : '';
  if (!row || row.bAccountActive !== true) return { ok: false, nCaseid, reason: 'revoked' };
  if (row.bAdmin === true) return { ok: true, nCaseid, reason: 'revoked' };
  if (row.bHasRow === true && row.bActiveRow !== true) return { ok: false, nCaseid, reason: 'revoked' };
  if (enforced && row.bEnded === true) return { ok: false, nCaseid, reason: 'ended' };
  return { ok: true, nCaseid, reason: 'revoked' };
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
 * Task 24 fix round 1 (I2, controller ruling): what the presentation rule needs beyond PRESENT_ROLE_SQL, for one
 * presentation ($1) and one person ($2): the presentation's case; an active account (et_user_login's sign-in test,
 * "cStatus" 'A' or a platform admin); the platform-admin flag; whether the person has any TeamRelation row in that
 * case, and an ACTIVE one; and the access limit's ended test (public.et_case_access_ended, which answers true only when
 * the person has rows there and all have passed "dAccessEnd"). Read only. presentStanding() turns the row into a verdict.
 */
export const PRESENT_STANDING_SQL = `SELECT p."nCaseid"::text AS "nCaseid",
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $2::uuid AND (u."cStatus" = 'A' OR u."isAdmin" = true)) AS "bAccountActive",
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $2::uuid AND u."isAdmin" = true) AS "bAdmin",
  EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = p."nCaseid" AND t."nUserid" = $2::uuid) AS "bHasRow",
  EXISTS (SELECT 1 FROM "TeamRelation" t WHERE t."nCaseid" = p."nCaseid" AND t."nUserid" = $2::uuid AND t."cStatus" = 'A') AS "bActiveRow",
  (p."nCaseid" IS NOT NULL AND public.et_case_access_ended($2::uuid, p."nCaseid")) AS "bEnded"
 FROM present."PresentationMaster" p WHERE p."nPresentid" = $1::uuid LIMIT 1`;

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
    // Task 24 fix round 1 (I2): the role AND the account / team-row test, the same function the re-check applies.
    const standing = await this.presentStandingOf(me, id);
    if (!standing?.ok) return null;
    cache.add(`P:${id}:${role}`);
    return role;
  }

  /** The ROW_QUERY port over this db: rows, or a throw when the lookup failed (factTeamRead's contract). */
  private readonly port: RowQuery = {
    rows: async (sql: string, params: readonly unknown[]) => {
      const res: any = await this.db.rowQuery(sql, [...params]);
      if (!res?.success) throw new Error(String(res?.error ?? 'unknown error'));
      return Array.isArray(res.data) ? res.data : [];
    },
  };

  /** presentStanding over PRESENT_STANDING_SQL, uncached; undefined when the lookup failed. */
  private async presentStandingOf(me: string, id: string): Promise<ReturnType<typeof presentStanding> | undefined> {
    const data = await this.rows(PRESENT_STANDING_SQL, [id, me], `presentation ${id} standing`);
    if (!data) return undefined;
    return presentStanding(data[0], isCaseAccessEnforced());
  }

  /** FACT_VIEW_SQL AND the Task 20 B2 read rule (factTeamRead), uncached; undefined when a lookup failed. */
  private async factStandingOf(me: string, id: string): Promise<{ ok: boolean; nCaseid: string; reason: 'ended' | 'revoked' } | undefined> {
    const views = await this.viewsFact(me, id);
    if (views === undefined) return undefined;
    try {
      const team = await factTeamRead(this.port, id, me, isCaseAccessEnforced());
      return { ok: views && team.ok, nCaseid: team.nCaseid, reason: views && team.ended ? 'ended' : 'revoked' };
    } catch (error) {
      this.onError(`fact ${id} team read lookup failed: ${(error as any)?.message ?? error}`);
      return undefined;
    }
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
   * Task 24: re-checks every Presentation and FACT comment room this socket is in, against the database, uncached,
   * with the SAME rule the join applies (fix round 1, I2): presentation = role AND presentStanding; fact = view AND
   * factTeamRead. Returns the rooms it must leave (and forgets their cached answers), plus how many rooms could not be
   * checked: a failed lookup keeps the room until the next pass; only a confirmed "no" evicts.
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
      let verdict: { ok: boolean; nCaseid: string; reason: 'ended' | 'revoked' } | undefined;
      if (kind === 'present') {
        const role = await this.roleOf(me, id);
        const standing = role === undefined ? undefined : await this.presentStandingOf(me, id);
        verdict = role === undefined || !standing ? undefined
          : { ok: !!role && standing.ok, nCaseid: standing.nCaseid, reason: role ? standing.reason : 'revoked' };
      } else verdict = await this.factStandingOf(me, id);
      if (!verdict) { out.failed++; continue; }
      if (verdict.ok) continue;
      const cache = cacheOf(client);
      if (kind === 'present') { cache.delete(`P:${id}:host`); cache.delete(`P:${id}:member`); } else cache.delete(`F:${id}`);
      out.revoked.push({ room, kind, id, nCaseid: verdict.nCaseid, reason: verdict.reason });
    }
    return out;
  }

  /**
   * Task 24 fix round 1 (C1): the people among `userIds` who may read fact `nFSid` under the FACT room's rule (view
   * AND the Task 20 B2 read rule), uncached, in the order given, once each: the U rooms a comment may go to. Fails
   * closed per person: one whose lookup fails is left out (and counted in the one error line).
   */
  async commentReaders(nFSid: unknown, userIds: unknown): Promise<string[]> {
    if (!isUuid(nFSid) || !Array.isArray(userIds)) return [];
    const id = nFSid.toLowerCase();
    const out: string[] = [];
    const seen = new Set<string>();
    let failed = 0;
    for (const user of userIds) {
      if (!isUuid(user) || seen.has(user.toLowerCase())) continue;
      seen.add(user.toLowerCase());
      const verdict = await this.factStandingOf(user, id);
      if (!verdict) failed++;
      else if (verdict.ok) out.push(user);
    }
    if (failed) this.onError(`fact ${id}: ${failed} comment recipient(s) left out, their access check failed`);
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
    // Task 24 fix round 1 (I2): the view rule AND the Task 20 B2 read rule, the same function the re-check applies.
    const standing = await this.factStandingOf(me, id);
    if (!standing?.ok) return false;
    cache.add(`F:${id}`);
    return true;
  }
}
