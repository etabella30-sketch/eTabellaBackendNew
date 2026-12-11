import { Injectable, Logger } from '@nestjs/common';
import {
  CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_CASE_ASSIGNED_SQL,
  CASE_ACCESS_FACT_OWNED_SQL,
  CASE_ACCESS_MEMBERSHIP_BATCH_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL,
  CASE_ACCESS_SESSION_ASSIGNED_SQL,
  CaseAccessSessionScope,
  CASE_ACCESS_STATE_BATCH_SQL,
  CASE_ACCESS_TASK_OWNED_SQL,
  CASE_OF_REFS_SQL,
  scanCaseRefs,
  CaseRef,
} from '@app/permissions';
import { ModuleRef } from '@nestjs/core';
import { DbService } from '../db/pg/db.service';

export type CaseAccessVerdict =
  /** `assigned`: a case of the request passed only through an assignment (Task 31 fix round 1, I2: own rows only). */
  | { kind: 'pass'; assigned?: true }
  | { kind: 'ended'; nCaseid: string }
  /**
   * Task 30 R1: rows in the case, none active: refused whatever CASE_ACCESS_ENFORCE says. Inactive = removed: on the
   * routes where an assignment covers a person with no row (@CaseAccessSessionRoute, the allow-list) it covers them too.
   */
  | { kind: 'revoked'; nCaseid: string }
  /** Task 31 (review C2): no team row in the case at all, asked for with `noAccess` (the HTTP gate) and not covered by an assignment. */
  | { kind: 'no_access'; nCaseid: string }
  | { kind: 'unavailable' };

/** `limit: false` reads membership only (the release switch is off): an ended limit then passes, a revoked person does not. */
export interface CaseAccessCheckOptions {
  limit?: boolean;
  /**
   * Task 31 (review C2): refuse a person with no team row in the case (`no_access`). Only the HTTP gate asks for it; the
   * helpers that run after their own membership or assignment rule keep the old answer (a person with no row passes).
   */
  noAccess?: boolean;
  /**
   * Task 31 (rulings Q2 / Q3): with `noAccess`, a case where the person has no ACTIVE row (no row or inactive rows only)
   * passes when an assignment covers it: 'session' = every session the request names in that case is assigned to the
   * person; 'case' = the person is assigned to a session of the case. With the limit on, an ended assignment is `ended`.
   */
  assignment?: CaseAccessSessionScope;
}

export interface CaseAccessGateDeps {
  /** Rows on success, null when the query failed. */
  query(sql: string, params: readonly unknown[]): Promise<readonly Record<string, unknown>[] | null>;
  now(): number;
  /** How long a pass is trusted (default CASE_ACCESS_STATE_CACHE_MS). The Nest service uses CASE_ACCESS_SERVICE_PASS_TTL_MS. */
  passTtlMs?: number;
}

/** How long one person+case answer is trusted (the default of a bare CaseAccessGate). */
export const CASE_ACCESS_STATE_CACHE_MS = 60_000;
/**
 * Task 30 fix round 1 (I2): how long a pass is trusted in every app that runs the HTTP gate (CaseAccessGateService).
 * coreapi and realtime-server also drop the answers a CASE-ACCESS-CHANGED message names at once
 * (case-access-cache-events.ts); in the apps that do not consume the topic (batchfile, download, downloadapi, export,
 * hyperlink, indexapi, pagination, presentation, sfu) this is the bound: a deactivated person is refused there within
 * 10 s (a revoked or ended answer is kept CASE_ACCESS_ENDED_TTL_MS).
 */
export const CASE_ACCESS_SERVICE_PASS_TTL_MS = 10_000;
/**
 * How long an "ended" answer is trusted. Short on purpose: only the process that saves a limit change forgets its own
 * cached answer, so every other process (realtime-server, download ...) sees a cleared limit within this time.
 */
export const CASE_ACCESS_ENDED_TTL_MS = 5_000;
/** How long a child id -> case answer is trusted. */
export const CASE_ACCESS_CHILD_CACHE_MS = 600_000;
export const CASE_ACCESS_CACHE_MAX = 10_000;
/** Distinct case references one request may carry; more is refused as unavailable, with no query. */
export const CASE_ACCESS_MAX_REFS = 200;

/** State-cache key prefixes: an answer read with the limit on ('L') or with membership only ('M', switch off). */
const STATE_MODES = ['L|', 'M|'] as const;

/** One cached answer: stored at atMs, trusted for its own ttlMs. */
interface Entry<T> { value: T; atMs: number; ttlMs: number }
interface CaseState { bMember: boolean; bEnded: boolean; bRevoked: boolean }
type ChildKind = Exclude<CaseRef['kind'], 'case'>;
type Row = Readonly<Record<string, unknown>>;

function hasOwn(row: Row, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(row, key);
}

/** The id a row echoes back is the id asked for at that position (ids are lower case; the database answers lower case). */
function sameId(echo: unknown, id: string): boolean {
  return typeof echo === 'string' && echo.toLowerCase() === id;
}

/**
 * Row i answers ids[i]: its case in lower case, or null when it has no row. The whole batch is null (every ref in it
 * unavailable) when the query failed or any row is odd: a row count other than the id count, a row that is not an
 * object, an echoed nRefid for another id, or an nCaseid that is neither null nor non-empty text.
 */
function readChildRows(rows: readonly Row[] | null, ids: readonly string[]): (string | null)[] | null {
  if (!Array.isArray(rows) || rows.length !== ids.length) return null;
  const out: (string | null)[] = [];
  for (let i = 0; i < ids.length; i++) {
    const row = rows[i];
    if (row === null || typeof row !== 'object' || !hasOwn(row, 'nCaseid')) return null;
    if (hasOwn(row, 'nRefid') && !sameId(row.nRefid, ids[i])) return null;
    const nCaseid = row.nCaseid;
    if (nCaseid === null) out.push(null);
    else if (typeof nCaseid === 'string' && nCaseid) out.push(nCaseid.toLowerCase());
    else return null;
  }
  return out;
}

/**
 * Row i answers ids[i]. The whole batch is null (every case in it unavailable, nothing cached) when the query failed or
 * any row is odd: a row count other than the id count, a row that is not an object, an echoed nCaseid for another case,
 * or a bMember / bEnded / bRevoked that is not a boolean.
 */
function readStateRows(rows: readonly Row[] | null, ids: readonly string[]): CaseState[] | null {
  if (!Array.isArray(rows) || rows.length !== ids.length) return null;
  const out: CaseState[] = [];
  for (let i = 0; i < ids.length; i++) {
    const row = rows[i];
    if (row === null || typeof row !== 'object') return null;
    if (hasOwn(row, 'nCaseid') && !sameId(row.nCaseid, ids[i])) return null;
    const { bMember, bEnded, bRevoked } = row;
    if (typeof bMember !== 'boolean' || typeof bEnded !== 'boolean' || typeof bRevoked !== 'boolean') return null;
    out.push({ bMember, bEnded, bRevoked });
  }
  return out;
}

/** Younger than ttl; a negative age (clock stepped backwards) is not fresh. */
function fresh(now: number, atMs: number, ttl: number): boolean {
  const age = now - atMs;
  return age >= 0 && age < ttl;
}

/** The entry, when it is still within its own TTL; undefined otherwise. Every read goes through here. */
function freshEntry<T>(map: Map<string, Entry<T>>, key: string, now: number): Entry<T> | undefined {
  const hit = map.get(key);
  return hit && fresh(now, hit.atMs, hit.ttlMs) ? hit : undefined;
}

/**
 * Stores one answer, trusted for `ttl`. Map order is insertion order, oldest first. At the cap, expired entries (each
 * by its own TTL) are dropped from the front up to the first fresh one, then the oldest entry goes if the map is still
 * full: each entry is dropped at most once, so an insert never walks the fresh entries (no full scan). An expired
 * entry left behind a fresh one (a clock stepped back, or a short "ended" answer behind a longer pass) is never
 * served: every read checks freshness by the entry's own TTL.
 */
function remember<T>(map: Map<string, Entry<T>>, key: string, value: T, now: number, ttl: number): void {
  map.delete(key); // re-insert so insertion order follows age
  if (map.size >= CASE_ACCESS_CACHE_MAX) {
    for (const [k, v] of map) {
      if (fresh(now, v.atMs, v.ttlMs)) break;
      map.delete(k);
    }
    if (map.size >= CASE_ACCESS_CACHE_MAX) {
      const oldest = map.keys().next();
      if (!oldest.done) map.delete(oldest.value);
    }
  }
  map.set(key, { value, atMs: now, ttlMs: ttl });
}

/** Task 31 fix round 1: the ref kinds an assignment may cover, per scope (fact / task refs also need the owner test). */
const SESSION_SCOPE_KINDS: ReadonlySet<CaseRef['kind']> = new Set(['case', 'session', 'fact']);
const CASE_SCOPE_KINDS: ReadonlySet<CaseRef['kind']> = new Set(['case', 'session', 'fact', 'task', 'bundleDetail', 'bundle', 'section', 'export', 'present', 'upload']);

/** The refs whose case is one of `wanted`, with that case. */
function outsideRefs(refs: readonly CaseRef[], caseOfRef: readonly (string | null | undefined)[], wanted: ReadonlySet<string>): { ref: CaseRef; nCaseid: string }[] {
  return refs.map((ref, i) => ({ ref, nCaseid: caseOfRef[i] }))
    .filter((x): x is { ref: CaseRef; nCaseid: string } => typeof x.nCaseid === 'string' && wanted.has(x.nCaseid));
}

export class CaseAccessGate {
  private readonly stateCache = new Map<string, Entry<CaseState>>();
  private readonly childCache = new Map<string, Entry<string>>();

  constructor(private readonly deps: CaseAccessGateDeps) {}

  async check(
    caller: { userId: string | null; isAdmin: boolean },
    sources: readonly unknown[],
    options: CaseAccessCheckOptions = {},
  ): Promise<CaseAccessVerdict> {
    if (!caller || caller.isAdmin || !caller.userId) return { kind: 'pass' };
    const limit = options.limit !== false;
    const userId = String(caller.userId).toLowerCase();

    const refs: CaseRef[] = [];
    const seenRef = new Set<string>();
    for (const source of sources) {
      const scan = scanCaseRefs(source);
      if (scan.overflow) return { kind: 'unavailable' }; // an array too long to read in full is never cut
      for (const ref of scan.refs) {
        const key = `${ref.kind}:${ref.id}`;
        if (seenRef.has(key)) continue;
        seenRef.add(key);
        refs.push(ref);
      }
    }
    if (refs.length === 0) return { kind: 'pass' };
    if (refs.length > CASE_ACCESS_MAX_REFS) return { kind: 'unavailable' };

    // Each ref's case: its own id, a child's case (null: no row), or undefined when the look-up failed.
    const children = await this.casesOf(refs);
    const caseOfRef = refs.map(ref => (ref.kind === 'case' ? ref.id : children.get(`${ref.kind}:${ref.id}`)));

    // The distinct cases the walk below can reach (in ref order, up to the first failed look-up), asked in one query.
    const reachable = new Set<string>(); // insertion order = ref order
    for (const nCaseid of caseOfRef) {
      if (nCaseid === undefined) break;
      if (nCaseid !== null) reachable.add(nCaseid);
    }
    const states = await this.statesOf(userId, [...reachable], limit);

    // Task 31: the cases where the person has no active row, answered by an assignment when the route allows one.
    let covered: Map<string, { bEnded: boolean }> | null = null;
    if (options.noAccess === true && options.assignment) {
      const outside = [...reachable].filter((nCaseid) => { const s = states.get(nCaseid); return s !== undefined && !s.bMember; });
      if (outside.length) {
        covered = options.assignment === 'session'
          ? await this.sessionAssignedCases(userId, refs, caseOfRef, outside, limit)
          : await this.caseAssignedCases(userId, refs, caseOfRef, outside, limit);
        if (covered === null) return { kind: 'unavailable' };
      }
    }

    // The refs in their original order: the first failed look-up, revoked case or (limit on) ended case decides.
    const checkedCases = new Set<string>();
    let assigned = false;
    for (const nCaseid of caseOfRef) {
      if (nCaseid === undefined) return { kind: 'unavailable' };
      if (nCaseid === null || checkedCases.has(nCaseid)) continue;
      checkedCases.add(nCaseid);

      const state = states.get(nCaseid);
      if (state === undefined) return { kind: 'unavailable' };
      if (!state.bMember && covered?.has(nCaseid)) {
        if (limit && covered.get(nCaseid)!.bEnded) return { kind: 'ended', nCaseid };
        assigned = true;
        continue;
      }
      if (state.bRevoked) return { kind: 'revoked', nCaseid };
      if (!state.bMember && options.noAccess === true) return { kind: 'no_access', nCaseid };
      if (limit && state.bMember && state.bEnded) return { kind: 'ended', nCaseid };
    }
    return assigned ? { kind: 'pass', assigned: true } : { kind: 'pass' };
  }

  /**
   * Task 31 fix round 1 (I1 / I2): of the refs in `outside` cases, the cases the request may NOT reach through an
   * assignment: any ref of a kind outside `allowed`, or a ref of an `owned` kind (fact, task) the person does not own
   * (the B1 / B2 owner test; a row shared with them is not theirs). null when a look-up failed or answered oddly.
   */
  private async blockedCases(
    userId: string, inOutside: readonly { ref: CaseRef; nCaseid: string }[], allowed: ReadonlySet<CaseRef['kind']>,
  ): Promise<Set<string> | null> {
    const blocked = new Set<string>();
    for (const { ref, nCaseid } of inOutside) if (!allowed.has(ref.kind)) blocked.add(nCaseid);
    for (const [kind, sql, key] of [['fact', CASE_ACCESS_FACT_OWNED_SQL, 'nFSid'], ['task', CASE_ACCESS_TASK_OWNED_SQL, 'nTaskid']] as const) {
      const items = inOutside.filter(({ ref, nCaseid }) => ref.kind === kind && !blocked.has(nCaseid));
      if (!items.length) continue;
      const ids = items.map(({ ref }) => ref.id);
      const rows = await this.deps.query(sql, [userId, ids]);
      if (!Array.isArray(rows) || rows.length !== ids.length) return null;
      for (let i = 0; i < ids.length; i++) {
        const row = rows[i];
        if (row === null || typeof row !== 'object' || !sameId(row[key], ids[i]) || typeof row.bOwned !== 'boolean') return null;
        if (!row.bOwned) blocked.add(items[i].nCaseid);
      }
    }
    return blocked;
  }

  /**
   * Task 31, scope 'session': of `outside` (cases where the person has no active row), those where the request names at
   * least one session and every session it names there is one the person is assigned to (not deleted). null when the
   * look-up failed or answered oddly. Never cached: the answer is the route's, not the person's.
   */
  private async sessionAssignedCases(
    userId: string, refs: readonly CaseRef[], caseOfRef: readonly (string | null | undefined)[], outside: readonly string[], limit: boolean,
  ): Promise<Map<string, { bEnded: boolean }> | null> {
    const out = new Map<string, { bEnded: boolean }>();
    const wanted = new Set(outside);
    const inOutside = outsideRefs(refs, caseOfRef, wanted);
    // Task 31 fix round 1 (I1): the assigned session covers its case for the session only. A case where the request
    // also names a document, bundle, section, task, export, upload or presentation is not covered (no_access); a fact
    // is allowed only when the person owns it (B1 own work).
    const blocked = await this.blockedCases(userId, inOutside, SESSION_SCOPE_KINDS);
    if (blocked === null) return null;
    const sessions = inOutside.filter(({ ref, nCaseid }) => ref.kind === 'session' && !blocked.has(nCaseid));
    if (!sessions.length) return out;
    const ids = sessions.map(({ ref }) => ref.id);
    const rows = await this.deps.query(limit ? CASE_ACCESS_SESSION_ASSIGNED_SQL : CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL, [userId, ids]);
    if (!Array.isArray(rows) || rows.length !== ids.length) return null;
    const verdicts = new Map<string, { ok: boolean; bEnded: boolean }>();
    for (let i = 0; i < ids.length; i++) {
      const row = rows[i];
      if (row === null || typeof row !== 'object' || !sameId(row.nSesid, ids[i])) return null;
      if (typeof row.bAssigned !== 'boolean' || typeof row.bEnded !== 'boolean') return null;
      const nCaseid = sessions[i].nCaseid as string;
      // The session must still be in the case the gate resolved it to (not deleted meanwhile, not moved).
      const ok = row.bAssigned && sameId(row.nCaseid, nCaseid);
      const prior = verdicts.get(nCaseid) ?? { ok: true, bEnded: false };
      verdicts.set(nCaseid, { ok: prior.ok && ok, bEnded: prior.bEnded || row.bEnded });
    }
    for (const [nCaseid, v] of verdicts) if (v.ok) out.set(nCaseid, { bEnded: v.bEnded });
    return out;
  }

  /** Task 31, scope 'case': of `outside`, the cases with a session (not deleted) the person is assigned to. null on failure. */
  private async caseAssignedCases(
    userId: string, refs: readonly CaseRef[], caseOfRef: readonly (string | null | undefined)[], outside: readonly string[], limit: boolean,
  ): Promise<Map<string, { bEnded: boolean }> | null> {
    // Task 31 fix round 1 (I2, Q1 / Q3): owner + assignment only. A FACT or task of the case named in the request must
    // be the person's own; one that reaches them only because it was shared with them leaves the case uncovered.
    const inOutside = outsideRefs(refs, caseOfRef, new Set(outside));
    const blocked = await this.blockedCases(userId, inOutside, CASE_SCOPE_KINDS);
    if (blocked === null) return null;
    // Task 31 fix round 2 (re-review out of scope 3): every session the request names in such a case must be one the
    // person is assigned to (an assignment to another session of the case does not reach this one; marknav/place).
    const sessions = inOutside.filter(({ ref, nCaseid }) => ref.kind === 'session' && !blocked.has(nCaseid));
    if (sessions.length) {
      const ids = sessions.map(({ ref }) => ref.id);
      const rows = await this.deps.query(limit ? CASE_ACCESS_SESSION_ASSIGNED_SQL : CASE_ACCESS_SESSION_ASSIGNED_MEMBERSHIP_SQL, [userId, ids]);
      if (!Array.isArray(rows) || rows.length !== ids.length) return null;
      for (let i = 0; i < ids.length; i++) {
        const row = rows[i];
        if (row === null || typeof row !== 'object' || !sameId(row.nSesid, ids[i])) return null;
        if (typeof row.bAssigned !== 'boolean') return null;
        if (!(row.bAssigned && sameId(row.nCaseid, sessions[i].nCaseid))) blocked.add(sessions[i].nCaseid as string);
      }
    }
    outside = outside.filter((nCaseid) => !blocked.has(nCaseid));
    if (!outside.length) return new Map();
    const rows = await this.deps.query(limit ? CASE_ACCESS_CASE_ASSIGNED_SQL : CASE_ACCESS_CASE_ASSIGNED_MEMBERSHIP_SQL, [userId, [...outside]]);
    if (!Array.isArray(rows) || rows.length !== outside.length) return null;
    const out = new Map<string, { bEnded: boolean }>();
    for (let i = 0; i < outside.length; i++) {
      const row = rows[i];
      if (row === null || typeof row !== 'object' || !sameId(row.nCaseid, outside[i])) return null;
      if (typeof row.bAssigned !== 'boolean' || typeof row.bEnded !== 'boolean') return null;
      if (row.bAssigned) out.set(outside[i], { bEnded: row.bEnded });
    }
    return out;
  }

  /** Entries held per cache (read-only, for tests and diagnostics). */
  get size(): { state: number; child: number } {
    return { state: this.stateCache.size, child: this.childCache.size };
  }

  /** Forget the cached answers (both modes) for one person and case. */
  forget(nUserid: string, nCaseid: string): void {
    const key = `${String(nUserid).toLowerCase()}:${String(nCaseid).toLowerCase()}`;
    for (const mode of STATE_MODES) this.stateCache.delete(`${mode}${key}`);
  }

  /** Forget every cached answer for one case, for every person (Task 30: a role's status changed for all its holders). */
  forgetCase(nCaseid: string): void {
    const suffix = `:${String(nCaseid).toLowerCase()}`;
    for (const key of [...this.stateCache.keys()]) if (key.endsWith(suffix)) this.stateCache.delete(key);
  }

  /** Forget every cached answer of one person, in every case (Task 30 fix round 1, I2: a change that names no case). */
  forgetUser(nUserid: string): void {
    const user = `${String(nUserid).toLowerCase()}:`;
    for (const key of [...this.stateCache.keys()]) if (STATE_MODES.some((mode) => key.startsWith(`${mode}${user}`))) this.stateCache.delete(key);
  }

  /** Forget every cached answer (Task 30 fix round 1, I2: a change that names neither a case nor a person). */
  forgetAll(): void {
    this.stateCache.clear();
  }

  /**
   * The case of each child ref, keyed `${kind}:${id}`: its case, or null when it has no row. One query per kind, with
   * that kind's uncached ids as one bound array. A ref whose batch failed or answered oddly has no entry (unavailable),
   * and nothing from that batch is cached.
   */
  private async casesOf(refs: readonly CaseRef[]): Promise<Map<string, string | null>> {
    const out = new Map<string, string | null>();
    const now = this.deps.now();
    const missing = new Map<ChildKind, string[]>(); // kinds in ref order; refs are already distinct per kind
    for (const ref of refs) {
      if (ref.kind === 'case') continue;
      const key = `${ref.kind}:${ref.id}`;
      const hit = freshEntry(this.childCache, key, now);
      if (hit) {
        out.set(key, hit.value);
        continue;
      }
      const ids = missing.get(ref.kind) ?? [];
      ids.push(ref.id);
      missing.set(ref.kind, ids);
    }
    for (const [kind, ids] of missing) {
      const found = readChildRows(await this.deps.query(CASE_OF_REFS_SQL[kind], [ids]), ids);
      if (found === null) continue;
      ids.forEach((id, i) => {
        const key = `${kind}:${id}`;
        const nCaseid = found[i];
        out.set(key, nCaseid);
        if (nCaseid !== null) remember(this.childCache, key, nCaseid, now, CASE_ACCESS_CHILD_CACHE_MS);
      });
    }
    return out;
  }

  /**
   * The person's state in each case, keyed by case id. The uncached cases are asked in one query, as one bound array.
   * A case whose batch failed or answered oddly has no entry (unavailable), and nothing from that batch is cached.
   * Only a member's or a revoked person's answer is cached, a pass for CASE_ACCESS_STATE_CACHE_MS and an ended or
   * revoked one for CASE_ACCESS_ENDED_TTL_MS (reactivated, the person is served again within 5 s): a not-a-member
   * answer is asked again next time, so case ids anyone can make up never push real answers out of the cache.
   */
  private async statesOf(userId: string, cases: readonly string[], limit: boolean): Promise<Map<string, CaseState>> {
    const out = new Map<string, CaseState>();
    const now = this.deps.now();
    const missing: string[] = [];
    // Task 30 fix round 1 (I1): with the limit off only membership is read (no et_case_access_ended), and its answers
    // are kept apart from the limit-on ones, so one mode's answer is never served to the other.
    const mode = limit ? STATE_MODES[0] : STATE_MODES[1];
    const sql = limit ? CASE_ACCESS_STATE_BATCH_SQL : CASE_ACCESS_MEMBERSHIP_BATCH_SQL;
    for (const nCaseid of cases) {
      const hit = freshEntry(this.stateCache, `${mode}${userId}:${nCaseid}`, now);
      if (hit) out.set(nCaseid, hit.value);
      else missing.push(nCaseid);
    }
    if (missing.length === 0) return out;
    const found = readStateRows(await this.deps.query(sql, [userId, missing]), missing);
    if (found === null) return out;
    missing.forEach((nCaseid, i) => {
      const state = found[i];
      out.set(nCaseid, state);
      if (!state.bMember && !state.bRevoked) return;
      const short = state.bRevoked || state.bEnded;
      remember(this.stateCache, `${mode}${userId}:${nCaseid}`, state, now, short ? CASE_ACCESS_ENDED_TTL_MS : (this.deps.passTtlMs ?? CASE_ACCESS_STATE_CACHE_MS));
    });
    return out;
  }
}

@Injectable()
export class CaseAccessGateService extends CaseAccessGate {
  private static readonly logger = new Logger('CaseAccessGate');

  /**
   * DbService is found at first use, anywhere in the host's container (no live host exports it app-wide; see
   * libs/platform-cloud/src/host-services.ts), so the module boots in every host.
   */
  constructor(ref: ModuleRef) {
    let found: DbService | undefined;
    const db = (): DbService => (found ??= ref.get(DbService, { strict: false }));
    super({
      now: () => Date.now(),
      passTtlMs: CASE_ACCESS_SERVICE_PASS_TTL_MS,
      query: async (sql, params) => {
        try {
          const res: any = await db().rowQuery(sql, [...params]);
          return res?.success && Array.isArray(res.data) ? res.data : null;
        } catch (error) {
          CaseAccessGateService.logger.warn(`case access look-up failed: ${(error as Error)?.message ?? 'error'}`);
          return null;
        }
      },
    });
  }
}
