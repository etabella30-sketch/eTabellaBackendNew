/**
 * Test-only: a small world of people, cases and case objects for the Task 19 change-gate specs (contact delete,
 * pagination stop, presentation schedule delete, upload replace, issue / claim writes). It answers the
 * CASE_OBJECTS_ACCESS_SQL look-ups (@app/permissions case-object-change.ts) the way Postgres would for this world,
 * the access-limit gate's check, and the Redis session JwtMiddleware reads. No database, Redis or network.
 */
import * as jwt from 'jsonwebtoken';
import { CASE_OBJECTS_ACCESS_SQL, CaseObjectKind } from '@app/permissions';

export const SECRET = 'case-object-world-secret';
export const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
export const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
/** Active team member of CASE_A. */
export const MEMBER = '11111111-1111-4111-8111-111111111111';
/** Platform admin (UserMaster.isAdmin and the session's `a` flag), on no team. */
export const ADMIN = '22222222-2222-4222-8222-222222222222';
/** Active team member of CASE_B only. */
export const STRANGER = '33333333-3333-4333-8333-333333333333';
/** Active team member of CASE_A whose access to it has ended (TeamRelation.dAccessEnd passed). */
export const ENDED = '44444444-4444-4444-8444-444444444444';
/** On CASE_A's team with a cStatus other than 'A' (switched off by permission/usermanage). */
export const INACTIVE = '55555555-5555-4555-8555-555555555555';

export const BROWSERS: Record<string, { id: string; a: boolean }> = {
  [MEMBER]: { id: 'browser-member', a: false },
  [ADMIN]: { id: 'browser-admin', a: true },
  [STRANGER]: { id: 'browser-stranger', a: false },
  [ENDED]: { id: 'browser-ended', a: false },
  [INACTIVE]: { id: 'browser-inactive', a: false },
};

const TEAM: ReadonlyArray<{ u: string; c: string; status: string; ended: boolean }> = [
  { u: MEMBER, c: CASE_A, status: 'A', ended: false },
  { u: ENDED, c: CASE_A, status: 'A', ended: true },
  { u: INACTIVE, c: CASE_A, status: 'I', ended: false },
  { u: STRANGER, c: CASE_B, status: 'A', ended: false },
];
const ADMINS = new Set([ADMIN]);

/** Per object kind: object id -> the case it is stored under (null: an object with no case). */
export type CaseObjects = Partial<Record<CaseObjectKind, Record<string, string | null>>>;

const kindOf = (sql: string): CaseObjectKind | null =>
  (Object.keys(CASE_OBJECTS_ACCESS_SQL) as CaseObjectKind[]).find((kind) => CASE_OBJECTS_ACCESS_SQL[kind] === sql) ?? null;

/** The rows Postgres would answer CASE_OBJECTS_ACCESS_SQL[kind] with, for this world. */
export function caseObjectRows(objects: CaseObjects, kind: CaseObjectKind, userId: string, ids: readonly string[]) {
  const known = kind === 'case' ? { [CASE_A]: CASE_A, [CASE_B]: CASE_B, ...(objects.case ?? {}) } : objects[kind] ?? {};
  return ids.map((id) => {
    const nCaseid = Object.prototype.hasOwnProperty.call(known, id) ? known[id] : null;
    const row = TEAM.find((t) => t.u === userId && t.c === nCaseid);
    return {
      nRefid: id,
      nCaseid,
      bAdmin: ADMINS.has(userId),
      bMember: !!nCaseid && row?.status === 'A',
      bEnded: !!nCaseid && !!row?.ended,
    };
  });
}

/**
 * A DbService.rowQuery stand-in: answers the CASE_OBJECTS_ACCESS_SQL look-ups, `{success: false}` for anything else.
 * `failNext()` makes the next object look-up throw (a database outage).
 */
export function caseObjectWorld(objects: CaseObjects) {
  let fail = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    const kind = kindOf(sql);
    if (!kind) return { success: false, error: 'unexpected SQL in the case-object world' };
    if (fail) {
      fail = false;
      throw new Error('connect ECONNREFUSED 10.0.0.9:5432 relation "secret_table" select * from');
    }
    return { success: true, data: caseObjectRows(objects, kind, params[0], params[1]) };
  });
  const gate = {
    check: jest.fn(async (caller: any, sources: any[]): Promise<any> =>
      (caller?.userId === ENDED ? { kind: 'ended', nCaseid: sources[0]?.nCaseid } : { kind: 'pass' })),
  };
  const rds = {
    getValue: jest.fn(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null)),
    deleteValue: jest.fn(),
  };
  return {
    rowQuery,
    gate,
    rds,
    failNext: () => { fail = true; },
    /** The object look-ups made, as [kind, user, ids]. */
    lookups: () => rowQuery.mock.calls.filter(([sql]) => kindOf(sql)).map(([sql, p]) => [kindOf(sql), p[0], p[1]]),
  };
}

/** The Authorization header JwtMiddleware / RealtimeAuthMiddleware accept for `userId` (signed with SECRET). */
export const bearer = (userId: string) => ({ Authorization: `Bearer ${jwt.sign({ userId, broweserId: BROWSERS[userId].id }, SECRET)}` });

/** A ConfigService stand-in that knows only the JWT secret. */
export const jwtConfig = { get: (key: string) => (key === 'JWT_SECRET' ? SECRET : undefined) };
