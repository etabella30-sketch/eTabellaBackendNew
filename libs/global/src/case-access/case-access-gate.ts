import { Injectable, Logger } from '@nestjs/common';
import {
  CASE_ACCESS_STATE_SQL,
  CASE_OF_REF_SQL,
  scanCaseRefs,
  CaseRef,
} from '@app/permissions';
import { ModuleRef } from '@nestjs/core';
import { DbService } from '../db/pg/db.service';

export type CaseAccessVerdict =
  | { kind: 'pass' }
  | { kind: 'ended'; nCaseid: string }
  | { kind: 'unavailable' };

export interface CaseAccessGateDeps {
  /** Rows on success, null when the query failed. */
  query(sql: string, params: readonly unknown[]): Promise<readonly Record<string, unknown>[] | null>;
  now(): number;
}

/** How long one person+case answer is trusted. */
export const CASE_ACCESS_STATE_CACHE_MS = 60_000;
/** How long a child id -> case answer is trusted. */
export const CASE_ACCESS_CHILD_CACHE_MS = 600_000;
export const CASE_ACCESS_CACHE_MAX = 10_000;
/** Distinct case references one request may carry; more is refused as unavailable, with no query. */
export const CASE_ACCESS_MAX_REFS = 200;

interface Entry<T> { value: T; atMs: number }

/** Younger than ttl; a negative age (clock stepped backwards) is not fresh. */
function fresh(now: number, atMs: number, ttl: number): boolean {
  const age = now - atMs;
  return age >= 0 && age < ttl;
}

/**
 * Stores one answer. Map order is insertion order, oldest first. At the cap, expired entries are dropped from the
 * front up to the first fresh one, then the oldest entry goes if the map is still full: each entry is dropped at most
 * once, so an insert never walks the fresh entries (no full scan). An expired entry left behind a fresh one (a clock
 * stepped back) is never served: every read checks freshness.
 */
function remember<T>(map: Map<string, Entry<T>>, key: string, value: T, now: number, ttl: number): void {
  map.delete(key); // re-insert so insertion order follows age
  if (map.size >= CASE_ACCESS_CACHE_MAX) {
    for (const [k, v] of map) {
      if (fresh(now, v.atMs, ttl)) break;
      map.delete(k);
    }
    if (map.size >= CASE_ACCESS_CACHE_MAX) {
      const oldest = map.keys().next();
      if (!oldest.done) map.delete(oldest.value);
    }
  }
  map.set(key, { value, atMs: now });
}

export class CaseAccessGate {
  private readonly stateCache = new Map<string, Entry<{ bMember: boolean; bEnded: boolean }>>();
  private readonly childCache = new Map<string, Entry<string>>();

  constructor(private readonly deps: CaseAccessGateDeps) {}

  async check(
    caller: { userId: string | null; isAdmin: boolean },
    sources: readonly unknown[],
  ): Promise<CaseAccessVerdict> {
    if (!caller || caller.isAdmin || !caller.userId) return { kind: 'pass' };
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

    const checkedCases = new Set<string>();
    for (const ref of refs) {
      const nCaseid = ref.kind === 'case' ? ref.id : await this.caseOf(ref);
      if (nCaseid === undefined) return { kind: 'unavailable' };
      if (nCaseid === null || checkedCases.has(nCaseid)) continue;
      checkedCases.add(nCaseid);

      const state = await this.stateOf(userId, nCaseid);
      if (state === null) return { kind: 'unavailable' };
      if (state.bMember && state.bEnded) return { kind: 'ended', nCaseid };
    }
    return { kind: 'pass' };
  }

  /** Entries held per cache (read-only, for tests and diagnostics). */
  get size(): { state: number; child: number } {
    return { state: this.stateCache.size, child: this.childCache.size };
  }

  /** Forget the cached answer for one person and case. */
  forget(nUserid: string, nCaseid: string): void {
    this.stateCache.delete(`${String(nUserid).toLowerCase()}:${String(nCaseid).toLowerCase()}`);
  }

  /** The case a child id belongs to; null when it has no row; undefined when the look-up failed. */
  private async caseOf(ref: CaseRef): Promise<string | null | undefined> {
    const key = `${ref.kind}:${ref.id}`;
    const now = this.deps.now();
    const hit = this.childCache.get(key);
    if (hit && fresh(now, hit.atMs, CASE_ACCESS_CHILD_CACHE_MS)) return hit.value;
    const sql = CASE_OF_REF_SQL[ref.kind as Exclude<CaseRef['kind'], 'case'>];
    const rows = await this.deps.query(sql, [ref.id]);
    if (rows === null) return undefined;
    const found = rows[0]?.nCaseid;
    if (typeof found !== 'string' || !found) return null;
    const nCaseid = found.toLowerCase();
    remember(this.childCache, key, nCaseid, now, CASE_ACCESS_CHILD_CACHE_MS);
    return nCaseid;
  }

  /**
   * The person's state in the case; null when the look-up failed (nothing is cached then). Only a member's answer
   * (pass or ended) is cached: a not-a-member answer is asked again next time, so case ids anyone can make up never
   * push real answers out of the cache.
   */
  private async stateOf(userId: string, nCaseid: string): Promise<{ bMember: boolean; bEnded: boolean } | null> {
    const key = `${userId}:${nCaseid}`;
    const now = this.deps.now();
    const hit = this.stateCache.get(key);
    if (hit && fresh(now, hit.atMs, CASE_ACCESS_STATE_CACHE_MS)) return hit.value;
    const rows = await this.deps.query(CASE_ACCESS_STATE_SQL, [userId, nCaseid]);
    if (rows === null || rows.length !== 1) return null;
    const state = { bMember: rows[0].bMember === true, bEnded: rows[0].bEnded === true };
    if (state.bMember) remember(this.stateCache, key, state, now, CASE_ACCESS_STATE_CACHE_MS);
    return state;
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
