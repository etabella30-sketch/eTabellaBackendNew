/*
 * Task 27 R4: a per-case access limit chosen as a calendar day (YYYY-MM-DD) is valid through the END of that day in the
 * CASE time zone. The server stores the exclusive boundary in TeamRelation.dAccessEnd: the first instant of the next
 * day in that zone, as UTC. The ended rule (et_case_access_ended) then ends access exactly at that instant.
 *
 * The case zone is CaseMaster."cHearingTimezone" (IANA). It is read through to_jsonb(c) so the query answers NULL, and
 * does not fail, on a database where the column does not exist yet. No case zone (or not a valid IANA name): the zone
 * the server gives realtime sessions by default (the process zone, libs/feed-parse/src/timezone.ts serverTimezone),
 * else UTC.
 *
 * DEPLOYMENT (fix round 1, M9): that fallback is coreapi's OWN process zone, while the ruling names the zone
 * realtime-server gives sessions; they are separate processes and may differ. Either run coreapi with the same TZ as
 * realtime-server, or set ACCESS_LIMIT_DEFAULT_TZ (an IANA name) on coreapi to the zone realtime-server uses. A value
 * that is not a valid IANA name is ignored (the process zone is used).
 *
 * A day whose next midnight does not exist (a DST gap at 00:00, e.g. America/Santiago, America/Havana, Asia/Beirut)
 * ends at the first valid instant after the gap. A midnight that happens twice (a fall-back at 00:00) ends at the
 * earlier one.
 */

/** $1 = uuid[] of cases: one row per case with its zone (NULL when none or when the column is absent). */
export const CASE_ZONE_SQL =
  `SELECT c."nCaseid"::text AS "nCaseid", to_jsonb(c)->>'cHearingTimezone' AS "cZone" ` +
  `FROM public."CaseMaster" c WHERE c."nCaseid" = ANY($1::uuid[])`;

/** A calendar day as the FE sends it. */
export const ACCESS_LIMIT_DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

const DAY_MS = 86_400_000;
const formatters = new Map<string, Intl.DateTimeFormat>();

function formatter(zone: string): Intl.DateTimeFormat {
  let f = formatters.get(zone);
  if (!f) {
    f = new Intl.DateTimeFormat('en-US', {
      timeZone: zone, hourCycle: 'h23',
      year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', second: 'numeric',
    });
    formatters.set(zone, f);
  }
  return f;
}

/** True for a time zone name the runtime knows (IANA names and UTC). */
export function isIanaZone(z: unknown): z is string {
  if (typeof z !== 'string' || z.length === 0 || z.length > 64 || !/^[A-Za-z][A-Za-z0-9_+\-/]*$/.test(z)) return false;
  try {
    formatter(z);
    return true;
  } catch {
    return false;
  }
}

/**
 * The zone a realtime session gets when its case has none: ACCESS_LIMIT_DEFAULT_TZ when it is a valid IANA name (set it
 * to realtime-server's zone), else the server process zone, else UTC.
 */
export function serverDefaultZone(): string {
  const configured = process.env.ACCESS_LIMIT_DEFAULT_TZ;
  if (isIanaZone(configured)) return configured;
  const z = Intl.DateTimeFormat().resolvedOptions().timeZone;
  return isIanaZone(z) ? z : 'UTC';
}

/** The case zone when valid, else the fallback (the server default) when valid, else UTC. */
export function effectiveZone(caseZone: unknown, fallback: unknown = serverDefaultZone()): string {
  if (isIanaZone(caseZone)) return caseZone;
  return isIanaZone(fallback) ? fallback : 'UTC';
}

/** `YYYY-MM-DD` of a real calendar day (m is 1-12), else null. */
export function parseYmd(s: unknown): { y: number; m: number; d: number } | null {
  if (typeof s !== 'string' || !ACCESS_LIMIT_DATE_RE.test(s)) return null;
  const y = +s.slice(0, 4);
  const m = +s.slice(5, 7);
  const d = +s.slice(8, 10);
  const probe = new Date(Date.UTC(y, m - 1, d));
  if (probe.getUTCFullYear() !== y || probe.getUTCMonth() !== m - 1 || probe.getUTCDate() !== d) return null;
  return { y, m, d };
}

/** The local wall time at instant t, written as if it were UTC (whole seconds). */
function wall(t: number, zone: string): number {
  const p: Record<string, number> = {};
  for (const part of formatter(zone).formatToParts(t)) if (part.type !== 'literal') p[part.type] = +part.value;
  return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second);
}

/** wall - utc at instant t. */
function offset(t: number, zone: string): number {
  return wall(t, zone) - Math.floor(t / 1000) * 1000;
}

/**
 * The first instant of the day after `ymd` in `zone`, as a UTC Date (the exclusive end of `ymd`). Null for a bad day
 * or an unknown zone.
 */
export function startOfNextDayUtc(ymd: unknown, zone: string): Date | null {
  const p = parseYmd(ymd);
  if (!p || !isIanaZone(zone)) return null;
  const target = Date.UTC(p.y, p.m - 1, p.d + 1); // next midnight, as wall time
  const offsets = new Set([offset(target - DAY_MS, zone), offset(target, zone), offset(target + DAY_MS, zone)]);
  const exact = [...offsets].map((o) => target - o).filter((t) => wall(t, zone) === target);
  if (exact.length) return new Date(Math.min(...exact));
  // Midnight does not exist: binary-search the first instant whose wall time is at or after it.
  let lo = target - Math.max(...offsets); // wall(lo) < target
  let hi = target - Math.min(...offsets); // wall(hi) >= target
  while (hi - lo > 1000) {
    const mid = lo + Math.floor((hi - lo) / 2000) * 1000;
    if (wall(mid, zone) >= target) hi = mid; else lo = mid;
  }
  return new Date(hi);
}

/** The stored zone of each case (lower-case id -> zone or null); null when the query failed. Never throws. */
export async function readCaseZones(db: { rowQuery(sql: string, params?: any[]): Promise<any> }, caseIds: unknown[]):
  Promise<Map<string, string | null> | null> {
  try {
    const res = await db.rowQuery(CASE_ZONE_SQL, [caseIds]);
    if (!res?.success || !Array.isArray(res.data)) return null;
    return new Map(res.data.map((r: any) => [String(r.nCaseid).toLowerCase(), typeof r.cZone === 'string' ? r.cZone : null]));
  } catch {
    return null;
  }
}
