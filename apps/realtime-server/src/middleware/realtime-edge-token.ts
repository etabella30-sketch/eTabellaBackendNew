import { Logger } from '@nestjs/common';
import type { Request } from 'express';
import { absentId } from '@app/api-kernel';
import { manifestCaselessRelayRows, manifestRelayRows } from '@app/api-contracts';
import { isCaseAccessEnforced } from '@app/global/case-access';
import { CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, CASES_LIST_AUDIENCE_SQL } from '@app/permissions';
import {
  EDGE_REVOCATION_REDIS_KEYS,
  EdgeKeyCache,
  EdgeKeyResolver,
  EdgeTokenClaims,
  edgeBearerFamily,
  edgeTokenCovers,
  isEdgeTokenError,
  verifyEdgeToken,
} from '@app/edge-token';

import { isUuid } from '../services/utility/safe-path';
import { CASE_OF_BUNDLE_DETAIL_SQL } from '../services/session/session-access-gate';

/**
 * D22 (spec §7 `realtime-auth.middleware.ts` "Edge-token branch", §8.4 "Where the edge token works"): the cloud
 * realtime-server accepts a venue box's EDGE TOKEN (the "room sign-in": ES256, `typ: edge+jwt`, issued by authapi)
 * on exactly the routes the box proxies to the cloud, and only for that box's cases.
 *
 *  - Routes: EDGE_TOKEN_ROUTES, the cloud paths of the rows the box relays (`local-or-cloud`, `cloud-read`,
 *    `cloud-write`), derived from ROUTE_MANIFEST (libs/api-contracts, Phase 3) exactly as the box's own table is, so
 *    the two lists cannot drift (route-manifest.spec.ts next to this app pins the set and checks every path is
 *    mounted here). Any other route refuses an edge token (403), whatever its own auth. Box-signed tokens (room code /
 *    operator, `typ: edge-box+jwt`, issuer `box:<id>`) are never valid here (401): only the box that minted one may
 *    read it.
 *  - Verification (libs/edge-token verifyEdgeToken): ES256 only, a `kid` of the published JWKS (authapi
 *    `GET edge/jwks`, configured as EDGE_TOKEN_JWKS and optionally fetched from EDGE_TOKEN_JWKS_URL), issuer, audience
 *    `edge:<edge>`, every claim, the 12 h / 24 h lifetime rules, `exp` with no skew, and the revocation list
 *    (authapi's Redis `edge:revoked:<jti>`; a failed lookup refuses).
 *  - Case scope: every case the request names, directly (nCaseid) or through what it names (a session, fact,
 *    highlight, DocLink, issue, category, issue detail, bundle file, section or folder), must be in the token's `cases` claim AND be
 *    assigned (RtEdgeCase) to that box while the box is active. A request that names no case refuses (403), except
 *    on a manifest row marked `caseless` (the code tables, Phase 10): that one is admitted when the token's cases
 *    include one assigned to the active box, and it reaches no case (`req.edge.cases` is empty).
 *  - The verified user is `sub`, never an admin (`isAdmin: false`); the caller then overwrites the request's identity
 *    keys with it exactly as for a cookie JWT. The browser binding (`user/<id>` in Redis) is not consulted.
 *  - The token is PERSON-BOUND (Task 20 fix round 3, F2; owner 2026-12-05: "A valid token does not override revoked
 *    access. Authorisation must reflect the user's current effective permissions."). Every request reads, with no
 *    cache, the person's CURRENT standing:
 *     - the account must still be active (UserMaster.cStatus = 'A', the rule et_signin and authapi's edge sign-in
 *       apply; review #10 read it with a 60 s cache, F2 reads it every request): 401 user_inactive;
 *     - every case the request reaches must be one the person may still work in: an ACTIVE team row or a session
 *       assignment in the case (@app/permissions CASES_LIST_AUDIENCE_SQL, the rule of the session lists; no
 *       platform-admin path, as authapi mints edge tokens with none): 403 case_not_allowed. A case-less row needs that
 *       standing in one case the box holds. The access limit's ended test (dAccessEnd) is part of it only while
 *       CASE_ACCESS_ENFORCE is on, as everywhere else (fix round 3b, M1; switch off: CASES_LIST_AUDIENCE_LIMIT_OFF_SQL,
 *       the same text without it). The session routes' own rule (SESSION_ACCESS_SQL) refuses an ended person whatever
 *       the switch, as before this round.
 *    A failed look-up refuses (503 check_unavailable). Only this person's requests are refused: nothing about the box
 *    or other people is read or changed, and the box's own device credential never reaches this file.
 *
 * Everything else, the cookie / Bearer JWT of the web app above all, is untouched: a token whose JWS header is not an
 * edge family never reaches this file.
 */

/**
 * The RT allowlist: method and cloud path (as the cloud declares it, no leading slash) of every row the venue box
 * relays, in manifest order: the session transcript reads (local on the box while it holds the session, else
 * proxied), the allowlisted reads and the allowlisted writes (marks, issues; v1 online only).
 */
export const EDGE_TOKEN_ROUTES: ReadonlyArray<{ readonly method: string; readonly path: string }> = Object.freeze(
  manifestRelayRows().map((row) => Object.freeze({ method: row.method, path: row.cloudPath as string })),
);

const ROUTE_KEYS: ReadonlySet<string> = new Set(EDGE_TOKEN_ROUTES.map((r) => `${r.method} /${r.path.toLowerCase()}`));

/**
 * Phase 10: the relay rows whose request names no case (the code tables; ROUTE_MANIFEST `caseless`). The case-scope
 * rule refuses a request that names no case; these are admitted on the box's standing alone (see `authenticate`).
 */
export const EDGE_TOKEN_CASELESS_ROUTES: ReadonlyArray<{ readonly method: string; readonly path: string }> = Object.freeze(
  manifestCaselessRelayRows().map((row) => Object.freeze({ method: row.method, path: row.cloudPath as string })),
);

const CASELESS_ROUTE_KEYS: ReadonlySet<string> = new Set(EDGE_TOKEN_CASELESS_ROUTES.map((r) => `${r.method} /${r.path.toLowerCase()}`));

/**
 * `METHOD /path` of a request as the allowlists key it: Express matches routes case-insensitively and with one
 * optional trailing slash, so the path is compared the same way. A percent-escape, backslash, dot or empty segment
 * never matches (null).
 */
export function edgeRouteKey(method: unknown, url: unknown): string | null {
  if (typeof method !== 'string' || typeof url !== 'string') return null;
  const raw = url.split('?')[0];
  if (!raw.startsWith('/') || raw.length > 512 || /[%\\\0\s]/.test(raw)) return null;
  const segments = raw.slice(1).split('/');
  if (segments[segments.length - 1] === '') segments.pop();
  if (!segments.length || segments.some((s) => s === '' || s === '.' || s === '..')) return null;
  return `${method.toUpperCase()} /${segments.join('/').toLowerCase()}`;
}

/** Is `METHOD url` on the RT allowlist? */
export function isEdgeTokenRoute(method: unknown, url: unknown): boolean {
  const key = edgeRouteKey(method, url);
  return key !== null && ROUTE_KEYS.has(key);
}

/** Is `METHOD url` a case-less row, admitted without a case (Phase 10)? */
export function isCaselessEdgeRoute(method: unknown, url: unknown): boolean {
  const key = edgeRouteKey(method, url);
  return key !== null && CASELESS_ROUTE_KEYS.has(key);
}

// ------------------------------------------------------------------------------------------------ case scope reads

/** The case of each session named (deleted sessions are not found). */
export const EDGE_SCOPE_SESSIONS_SQL =
  'SELECT "nSesid"::text AS "nSesid", "nCaseid"::text AS "nCaseid" FROM "RSessionMaster" WHERE "nSesid" = ANY($1::uuid[]) AND "dDelDt" IS NULL';

/** The cases of rows a request acts on, by the id key it names them with. */
export const EDGE_SCOPE_ENTITY_SQL: Readonly<Record<string, string>> = Object.freeze({
  fact: 'SELECT "nCaseid"::text AS "nCaseid" FROM "FactMaster" WHERE "nFSid" = ANY($1::uuid[])',
  highlight: 'SELECT "nCaseid"::text AS "nCaseid" FROM "RHighlights" WHERE "nHid" = ANY($1::uuid[])',
  doclink: 'SELECT "nCaseid"::text AS "nCaseid" FROM "DocMaster" WHERE "nDocid" = ANY($1::uuid[])',
  issue: 'SELECT "nCaseid"::text AS "nCaseid" FROM "RIssueMaster" WHERE "nIid" = ANY($1::uuid[])',
  category: 'SELECT "nCaseid"::text AS "nCaseid" FROM "IssueCategory" WHERE "nICid" = ANY($1::uuid[])',
  issueDetail: 'SELECT "nCaseid"::text AS "nCaseid" FROM "RIssueDetail" WHERE "nIDid" = ANY($1::uuid[])',
  // Phase 10c: the document reads of the RT page name a section or a folder (the DocLink picker, the dock).
  section: 'SELECT "nCaseid"::text AS "nCaseid" FROM "SectionMaster" WHERE "nSectionid" = ANY($1::uuid[])',
  bundle: 'SELECT s."nCaseid"::text AS "nCaseid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = ANY($1::uuid[])',
});

/** The request keys that name a row, and the read that finds its case. */
const ENTITY_KEYS: ReadonlyArray<readonly [string, keyof typeof EDGE_SCOPE_ENTITY_SQL | 'bundleDetail']> = [
  ['nFSid', 'fact'],
  ['nHid', 'highlight'],
  ['nDocid', 'doclink'],
  ['jDocids', 'doclink'],
  ['nIid', 'issue'],
  ['jIids', 'issue'],
  ['nICid', 'category'],
  ['nIDid', 'issueDetail'],
  ['nSectionid', 'section'],
  ['nBundleid', 'bundle'],
  ['nBundledetailid', 'bundleDetail'],
];

/** Review #10: is the token user's account still active (et_signin's rule)? $1 nUserid. No row: not active. Read every request (F2). */
export const EDGE_USER_ACTIVE_SQL = `SELECT ("cStatus" = 'A') AS "bActive" FROM "UserMaster" WHERE "nUserid" = $1::uuid`;

/** D22: the active box's assigned cases among $2 (spec README "Direct reads": RtEdgeCase of an active box). */
export const EDGE_BOX_CASES_SQL = `SELECT c."nCaseid"::text AS "nCaseid" FROM "RtEdgeCase" c
  JOIN "RtEdgeNode" n ON n."nEdgeid" = c."nEdgeid"
 WHERE c."nEdgeid" = $1 AND c."nCaseid" = ANY($2::uuid[]) AND n."cStatus" = 'A' AND n."dDelDt" IS NULL`;

const UUID_G = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;

/** Every UUID in a request value: a string (a JSON list included), an array or an object (3 levels deep). */
export function uuidsIn(value: unknown, depth = 0): string[] {
  if (value === null || value === undefined || depth > 3) return [];
  if (typeof value === 'string') return (value.match(UUID_G) ?? []).map((id) => id.toLowerCase());
  if (Array.isArray(value)) return value.flatMap((v) => uuidsIn(v, depth + 1));
  if (typeof value === 'object') return Object.values(value as Record<string, unknown>).flatMap((v) => uuidsIn(v, depth + 1));
  return [];
}

/**
 * An id value that means "no id": the ones the DTOs' IsItUUID turns into null before the controller runs (falsy,
 * 'null', 'undefined', '0'). The RT page sends nIDid='null', nSessionid='null' and nIid=0 for "none" (issue 03).
 * The rule lives in @app/api-kernel (actor-fields.ts) beside IsItUUID and is re-exported here so this scope check,
 * the shared DTOs and the box can never drift apart.
 */
export { absentId };

/** A request id value that is present but not usable (not "no id" and not a UUID): the request is refused. */
function badId(value: unknown): boolean {
  return !absentId(value) && !isUuid(value);
}

export interface RowQueryDb {
  rowQuery(text: string, params: any[]): Promise<any>;
}

export type EdgeScopeResult =
  | { ok: true; cases: string[] }
  | { ok: false; reason: 'NO_CASE' | 'BAD_ID' | 'UNKNOWN_SESSION' | 'UNKNOWN_CASE'; message: string }
  | { ok: false; reason: 'LOOKUP_FAILED'; message: string };

async function rows(db: RowQueryDb, text: string, params: any[]): Promise<any[]> {
  const res: any = await db.rowQuery(text, params);
  if (!res?.success || !Array.isArray(res.data)) throw new Error(String(res?.error ?? 'no rows'));
  return res.data;
}

/**
 * Every case the request names: its nCaseid, the case of each session it names (nSesid / nSessionid; an unknown or
 * deleted session refuses), and the case of each row it acts on (a row that does not exist names no case; a row
 * whose case is unknown refuses). Body and query both count. Never throws.
 */
export async function requestCases(db: RowQueryDb, req: Pick<Request, 'query' | 'body'>): Promise<EdgeScopeResult> {
  const sources = [req?.query, req?.body].filter((s): s is Record<string, any> => !!s && typeof s === 'object' && !Array.isArray(s));
  const cases = new Set<string>();
  const sessions = new Set<string>();
  const entities = new Map<string, Set<string>>();
  for (const src of sources) {
    for (const key of ['nCaseid']) {
      if (badId(src[key])) return { ok: false, reason: 'BAD_ID', message: `${key} is not an id` };
      if (isUuid(src[key])) cases.add(String(src[key]).toLowerCase());
    }
    for (const key of ['nSesid', 'nSessionid']) {
      if (badId(src[key])) return { ok: false, reason: 'BAD_ID', message: `${key} is not an id` };
      if (isUuid(src[key])) sessions.add(String(src[key]).toLowerCase());
    }
    for (const [key, kind] of ENTITY_KEYS) {
      const value = src[key];
      if (absentId(value)) continue;
      if (key.startsWith('n') && badId(value)) return { ok: false, reason: 'BAD_ID', message: `${key} is not an id` };
      const ids = uuidsIn(value);
      if (!ids.length) continue;
      if (!entities.has(kind)) entities.set(kind, new Set());
      ids.forEach((id) => entities.get(kind)!.add(id));
    }
  }
  try {
    if (sessions.size) {
      const found = await rows(db, EDGE_SCOPE_SESSIONS_SQL, [[...sessions]]);
      const byId = new Map(found.map((r) => [String(r?.nSesid ?? '').toLowerCase(), r?.nCaseid]));
      for (const id of sessions) {
        const nCaseid = byId.get(id);
        if (!isUuid(nCaseid)) return { ok: false, reason: 'UNKNOWN_SESSION', message: 'The session is not known' };
        cases.add(String(nCaseid).toLowerCase());
      }
    }
    for (const [kind, ids] of entities) {
      if (kind === 'bundleDetail') {
        for (const id of ids) {
          const found = await rows(db, CASE_OF_BUNDLE_DETAIL_SQL, [id]);
          for (const r of found) {
            if (!isUuid(r?.nCaseid)) return { ok: false, reason: 'UNKNOWN_CASE', message: 'The bundle file has no case' };
            cases.add(String(r.nCaseid).toLowerCase());
          }
        }
        continue;
      }
      const found = await rows(db, EDGE_SCOPE_ENTITY_SQL[kind], [[...ids]]);
      for (const r of found) {
        if (!isUuid(r?.nCaseid)) return { ok: false, reason: 'UNKNOWN_CASE', message: 'The item has no case' };
        cases.add(String(r.nCaseid).toLowerCase());
      }
    }
  } catch (error) {
    return { ok: false, reason: 'LOOKUP_FAILED', message: (error as Error)?.message ?? String(error) };
  }
  if (!cases.size) return { ok: false, reason: 'NO_CASE', message: 'The request names no case or session' };
  return { ok: true, cases: [...cases].sort() };
}

// ------------------------------------------------------------------------------------------------ the authenticator

/** What a request authenticated by an edge token carries (beside req.user). */
export interface EdgeRequestAuth {
  nEdgeid: string;
  jti: string;
  /** the cases this request reaches (all within the token's claim and the box's assignment) */
  cases: string[];
}

export type EdgeAuthOutcome =
  | { ok: true; userId: string; edge: EdgeRequestAuth; claims: EdgeTokenClaims }
  | { ok: false; status: number; cCode: string; message: string };

export interface EdgeTokenAuthDeps {
  config: { get(key: string): any };
  /** authapi's revocation keys live in the shared Redis */
  redis: { keyExists(key: string): Promise<any> };
  db: RowQueryDb;
  now?: () => number;
  /** GET the JWKS at a URL (default: global fetch, 5 s timeout) */
  fetchJson?: (url: string) => Promise<unknown>;
}

/** Config keys this branch reads. */
export const EDGE_TOKEN_CONFIG = Object.freeze({
  enabled: 'EDGE_ENABLED',
  /** Public JWKS of authapi's edge-token signer (`GET authapi/edge/jwks`), JSON. Also what boxes get in hello. */
  jwks: 'EDGE_TOKEN_JWKS',
  /** Optional: authapi's `edge/jwks` URL, fetched every JWKS_REFRESH_MS (the configured JWKS stays the fallback). */
  jwksUrl: 'EDGE_TOKEN_JWKS_URL',
});

export const JWKS_REFRESH_MS = 10 * 60 * 1000;
const JWKS_FETCH_TIMEOUT_MS = 5000;

const refuse = (status: number, cCode: string, message: string): EdgeAuthOutcome => ({ ok: false, status, cCode, message });

async function defaultFetchJson(url: string): Promise<unknown> {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), JWKS_FETCH_TIMEOUT_MS);
  (timer as any).unref?.();
  try {
    const res = await fetch(url, { signal: ctl.signal, headers: { Accept: 'application/json' } });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return await res.json();
  } finally {
    clearTimeout(timer);
  }
}

export class EdgeTokenAuthenticator {
  private readonly logger = new Logger('RealtimeEdgeToken');
  private readonly now: () => number;
  private readonly fetchJson: (url: string) => Promise<unknown>;
  private readonly configured = new EdgeKeyCache();
  private configuredRaw: unknown = undefined;
  private readonly fetched = new EdgeKeyCache();
  private fetchedAt = 0;
  private fetching: Promise<void> | null = null;

  constructor(private readonly deps: EdgeTokenAuthDeps) {
    this.now = deps.now ?? (() => Date.now());
    this.fetchJson = deps.fetchJson ?? defaultFetchJson;
  }

  private enabled(): boolean {
    const raw = String(this.deps.config.get(EDGE_TOKEN_CONFIG.enabled) ?? '').trim().toLowerCase();
    return raw === '1' || raw === 'true';
  }

  /** The keys to verify with: authapi's fetched JWKS when configured and fetched, else the configured JWKS. */
  async keys(): Promise<EdgeKeyResolver | null> {
    const raw = this.deps.config.get(EDGE_TOKEN_CONFIG.jwks);
    if (raw !== this.configuredRaw) {
      this.configuredRaw = raw;
      if (raw) {
        try {
          this.configured.update(typeof raw === 'string' ? JSON.parse(raw) : raw);
        } catch {
          this.logger.error(`${EDGE_TOKEN_CONFIG.jwks} is not valid JSON; edge tokens cannot be verified from it`);
        }
      }
    }
    const url = String(this.deps.config.get(EDGE_TOKEN_CONFIG.jwksUrl) ?? '').trim();
    if (url && this.now() - this.fetchedAt >= JWKS_REFRESH_MS) {
      const refresh = this.refresh(url);
      // Wait only when nothing at all can verify yet; otherwise refresh in the background.
      if (!this.fetched.size && !this.configured.size) await refresh;
    }
    if (this.fetched.size) return this.fetched.resolve;
    if (this.configured.size) return this.configured.resolve;
    return null;
  }

  private refresh(url: string): Promise<void> {
    if (this.fetching) return this.fetching;
    this.fetchedAt = this.now();
    this.fetching = this.fetchJson(url)
      .then((jwks) => {
        const update = this.fetched.update(jwks as any);
        if (!update.ok) this.logger.warn(`${url} returned no usable edge-token key; keeping the previous keys`);
      })
      .catch((error) => this.logger.warn(`edge-token JWKS fetch from ${url} failed: ${(error as Error)?.message ?? error}`))
      .finally(() => {
        this.fetching = null;
      });
    return this.fetching;
  }

  /**
   * Review #10 / F2: whether `nUserid`'s account is active NOW (read on every request: a switched-off account is refused
   * on its next request, a switched-on one served on its next). Null when it cannot be told (the caller refuses, fail
   * closed).
   */
  private async userIsActive(nUserid: string): Promise<boolean | null> {
    const id = String(nUserid ?? '').toLowerCase();
    if (!isUuid(id)) return false;
    try {
      const found = await rows(this.deps.db, EDGE_USER_ACTIVE_SQL, [id]);
      return found[0]?.bActive === true;
    } catch (error) {
      this.logger.warn(`edge-token user status lookup failed: ${(error as Error)?.message ?? error}`);
      return null;
    }
  }

  /**
   * F2: the cases among `cases` the person `nUserid` may still work in NOW: an ACTIVE team row or a session assignment
   * in the case, lower-cased; null when the look-up failed. The ended test (dAccessEnd) follows CASE_ACCESS_ENFORCE as
   * the rest of the access limit does (fix round 3b, M1): CASES_LIST_AUDIENCE_SQL while the switch is on,
   * CASES_LIST_AUDIENCE_LIMIT_OFF_SQL (the same text without the ended test) while it is off. Read on every request.
   */
  private async standing(nUserid: string, cases: readonly string[]): Promise<Set<string> | null> {
    if (!cases.length) return new Set();
    const text = isCaseAccessEnforced() ? CASES_LIST_AUDIENCE_SQL : CASES_LIST_AUDIENCE_LIMIT_OFF_SQL;
    try {
      const found = await rows(this.deps.db, text, [[...cases], String(nUserid).toLowerCase()]);
      return new Set(found.map((r) => String(r?.nCaseid ?? '').toLowerCase()));
    } catch (error) {
      this.logger.warn(`edge-token case standing lookup failed: ${(error as Error)?.message ?? error}`);
      return null;
    }
  }

  /**
   * The D22 decision for one request carrying an edge-family token. Never throws. Order: box-signed refused, edge off,
   * route allowlist, keys, signature and claims (+ expiry, revocation), the user's account active now (#10, F2), case
   * scope (claim), box assignment, the person's standing in those cases now (F2).
   */
  async authenticate(req: Pick<Request, 'method' | 'originalUrl' | 'url' | 'query' | 'body'>, token: string): Promise<EdgeAuthOutcome> {
    const family = edgeBearerFamily(token);
    if (family === 'box') {
      return refuse(401, 'box_token_refused', 'Room-code and operator sign-ins work only on the venue box.');
    }
    if (family !== 'online') return refuse(401, 'token_invalid', 'This room sign-in is not valid.');
    if (!this.enabled()) return refuse(503, 'edge_disabled', 'Venue boxes are switched off on this server.');
    if (!isEdgeTokenRoute(req.method, req.originalUrl || req.url)) {
      return refuse(403, 'route_not_allowed', 'A room sign-in cannot be used for this request. Open it on etabella.net.');
    }
    let keys: EdgeKeyResolver | null;
    try {
      keys = await this.keys();
    } catch {
      keys = null;
    }
    if (!keys) return refuse(503, 'keys_unavailable', 'Room sign-ins cannot be checked right now.');

    let claims: EdgeTokenClaims;
    try {
      claims = await verifyEdgeToken(token, keys, {
        nowMs: this.now(),
        revocation: {
          isRevoked: async (jti) => Number(await this.deps.redis.keyExists(EDGE_REVOCATION_REDIS_KEYS.jti(jti))) > 0,
        },
      });
    } catch (error) {
      if (isEdgeTokenError(error)) return refuse(error.status, error.code, error.message);
      this.logger.warn(`edge-token check failed: ${(error as Error)?.message ?? error}`);
      return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
    }

    const active = await this.userIsActive(claims.sub);
    if (active === null) return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
    if (!active) return refuse(401, 'user_inactive', 'This account is no longer active. Sign in on etabella.net again.');

    const scope = await requestCases(this.deps.db, req);
    if (scope.ok === false) {
      if (scope.reason === 'LOOKUP_FAILED') {
        this.logger.warn(`edge-token case scope lookup failed: ${scope.message}`);
        return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
      }
      // Phase 10: a case-less row (a code table) is admitted on the box's standing alone. The token's cases must
      // include one the active box is assigned, so the token of a box that was unlinked, or whose cases were all
      // taken away, still answers nothing; the request reaches no case.
      if (scope.reason === 'NO_CASE' && isCaselessEdgeRoute(req.method, req.originalUrl || req.url)) {
        const held = await this.boxAssigned(claims.edge, claims.cases);
        if (held === null) return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
        if (!held.size) return refuse(403, 'case_not_allowed', 'This room sign-in does not cover this case.');
        // F2: the person must still stand in one of those cases (active team row or session assignment; not ended
        // while CASE_ACCESS_ENFORCE is on, M1).
        const standing = await this.standing(claims.sub, [...held]);
        if (standing === null) return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
        if (!standing.size) return refuse(403, 'case_not_allowed', 'This room sign-in does not cover this case.');
        return { ok: true, userId: claims.sub, claims, edge: { nEdgeid: claims.edge, jti: claims.jti, cases: [] } };
      }
      return refuse(403, 'case_not_allowed', 'This room sign-in does not cover this case.');
    }
    if (!edgeTokenCovers(claims, scope.cases)) {
      return refuse(403, 'case_not_allowed', 'This room sign-in does not cover this case.');
    }
    const assigned = await this.boxAssigned(claims.edge, scope.cases);
    if (assigned === null) return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
    if (!scope.cases.every((id) => assigned.has(id))) {
      return refuse(403, 'case_not_allowed', 'This room sign-in does not cover this case.');
    }
    // F2: the person's CURRENT standing in every case the request reaches, whatever the token said when it was minted.
    const standing = await this.standing(claims.sub, scope.cases);
    if (standing === null) return refuse(503, 'check_unavailable', 'Room sign-ins cannot be checked right now.');
    if (!scope.cases.every((id) => standing.has(id))) {
      return refuse(403, 'case_not_allowed', 'This room sign-in does not cover this case.');
    }
    return { ok: true, userId: claims.sub, claims, edge: { nEdgeid: claims.edge, jti: claims.jti, cases: scope.cases } };
  }

  /** The cases among `cases` the active box `nEdgeid` is assigned (EDGE_BOX_CASES_SQL), lower-cased; null when the lookup failed. */
  private async boxAssigned(nEdgeid: string, cases: readonly string[]): Promise<Set<string> | null> {
    try {
      const found = await rows(this.deps.db, EDGE_BOX_CASES_SQL, [nEdgeid, [...cases]]);
      return new Set(found.map((r) => String(r?.nCaseid ?? '').toLowerCase()));
    } catch (error) {
      this.logger.warn(`edge-token box assignment lookup failed: ${(error as Error)?.message ?? error}`);
      return null;
    }
  }
}

/** True for a token whose JWS header names an edge family (an edge token or a box-signed token). */
export function isEdgeFamilyToken(token: unknown): boolean {
  return edgeBearerFamily(token) !== null;
}
