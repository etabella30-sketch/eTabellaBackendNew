/**
 * Test-only: a small world of people, cases and case objects for the Task 19 change-gate specs (contact delete,
 * pagination stop, presentation schedule delete, upload replace, issue / claim writes). It answers the
 * CASE_OBJECTS_ACCESS_SQL look-ups (@app/permissions case-object-change.ts) the way Postgres would for this world,
 * and (Task 21) the CASE_OBJECTS_CASE_ADMIN_SQL look-ups, which add bCaseAdmin: an active TeamRelation row of the
 * object's case carrying the Case Admin role. Also the access-limit gate's check, and the Redis session JwtMiddleware
 * reads. No database, Redis or network.
 */
import * as jwt from 'jsonwebtoken';
import { CASE_OBJECTS_ACCESS_SQL, CASE_OBJECTS_CASE_ADMIN_SQL, CaseObjectKind } from '@app/permissions';
import { withActiveAccountCache } from '../middleware/account-status.testing';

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
/** Task 21: active team member of CASE_A holding the Case Admin role there. */
export const CASE_ADMIN = '66666666-6666-4666-8666-666666666666';
/** Task 21: Case Admin of CASE_B only. */
export const CASE_ADMIN_B = '77777777-7777-4777-8777-777777777777';
/** Task 21: Case Admin of CASE_A whose access to it has ended. */
export const ENDED_CASE_ADMIN = '88888888-8888-4888-8888-888888888888';
/** Task 21: CASE_A team row with the Case Admin role but a cStatus other than 'A'. */
export const INACTIVE_CASE_ADMIN = '99999999-9999-4999-8999-999999999999';

export const BROWSERS: Record<string, { id: string; a: boolean }> = {
  [MEMBER]: { id: 'browser-member', a: false },
  [ADMIN]: { id: 'browser-admin', a: true },
  [STRANGER]: { id: 'browser-stranger', a: false },
  [ENDED]: { id: 'browser-ended', a: false },
  [INACTIVE]: { id: 'browser-inactive', a: false },
  [CASE_ADMIN]: { id: 'browser-case-admin', a: false },
  [CASE_ADMIN_B]: { id: 'browser-case-admin-b', a: false },
  [ENDED_CASE_ADMIN]: { id: 'browser-ended-case-admin', a: false },
  [INACTIVE_CASE_ADMIN]: { id: 'browser-inactive-case-admin', a: false },
};

const TEAM: ReadonlyArray<{ u: string; c: string; status: string; ended: boolean; caseAdmin?: boolean }> = [
  { u: MEMBER, c: CASE_A, status: 'A', ended: false },
  { u: ENDED, c: CASE_A, status: 'A', ended: true },
  { u: INACTIVE, c: CASE_A, status: 'I', ended: false },
  { u: STRANGER, c: CASE_B, status: 'A', ended: false },
  { u: CASE_ADMIN, c: CASE_A, status: 'A', ended: false, caseAdmin: true },
  { u: CASE_ADMIN_B, c: CASE_B, status: 'A', ended: false, caseAdmin: true },
  { u: ENDED_CASE_ADMIN, c: CASE_A, status: 'A', ended: true, caseAdmin: true },
  { u: INACTIVE_CASE_ADMIN, c: CASE_A, status: 'I', ended: false, caseAdmin: true },
];
const ADMINS = new Set([ADMIN]);
const ENDED_USERS = new Set(TEAM.filter((t) => t.ended).map((t) => t.u));

/** Per object kind: object id -> the case it is stored under (null: an object with no case). */
export type CaseObjects = Partial<Record<CaseObjectKind, Record<string, string | null>>>;

const kindOf = (sql: string): CaseObjectKind | null =>
  (Object.keys(CASE_OBJECTS_ACCESS_SQL) as CaseObjectKind[]).find((kind) => CASE_OBJECTS_ACCESS_SQL[kind] === sql) ?? null;

/** The kind a CASE_OBJECTS_CASE_ADMIN_SQL text asks about (Task 21), or null. */
const caseAdminKindOf = (sql: string): CaseObjectKind | null =>
  (Object.keys(CASE_OBJECTS_CASE_ADMIN_SQL) as (keyof typeof CASE_OBJECTS_CASE_ADMIN_SQL)[])
    .find((kind) => CASE_OBJECTS_CASE_ADMIN_SQL[kind] === sql) ?? null;

/** The label lookups() records: the kind, with " (Case Admin)" for a CASE_OBJECTS_CASE_ADMIN_SQL look-up. */
const lookupOf = (sql: string): string | null => {
  const kind = kindOf(sql);
  if (kind) return kind;
  const adminKind = caseAdminKindOf(sql);
  return adminKind ? `${adminKind} (Case Admin)` : null;
};

/**
 * The rows Postgres would answer CASE_OBJECTS_ACCESS_SQL[kind] with, for this world; with `caseAdmin`, the rows of
 * CASE_OBJECTS_CASE_ADMIN_SQL[kind] (the same plus bCaseAdmin).
 */
export function caseObjectRows(objects: CaseObjects, kind: CaseObjectKind, userId: string, ids: readonly string[], caseAdmin = false) {
  const known = kind === 'case' ? { [CASE_A]: CASE_A, [CASE_B]: CASE_B, ...(objects.case ?? {}) } : objects[kind] ?? {};
  return ids.map((id) => {
    const nCaseid = Object.prototype.hasOwnProperty.call(known, id) ? known[id] : null;
    const row = TEAM.find((t) => t.u === userId && t.c === nCaseid);
    const answer = {
      nRefid: id,
      nCaseid,
      bAdmin: ADMINS.has(userId),
      bMember: !!nCaseid && row?.status === 'A',
      bEnded: !!nCaseid && !!row?.ended,
    };
    return caseAdmin ? { ...answer, bCaseAdmin: !!nCaseid && row?.status === 'A' && row?.caseAdmin === true } : answer;
  });
}

/**
 * A DbService.rowQuery stand-in: answers the CASE_OBJECTS_ACCESS_SQL and CASE_OBJECTS_CASE_ADMIN_SQL look-ups,
 * `{success: false}` for anything else. `failNext()` makes the next object look-up throw (a database outage).
 */
export function caseObjectWorld(objects: CaseObjects) {
  let fail = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    const kind = kindOf(sql);
    const adminKind = kind ? null : caseAdminKindOf(sql);
    if (!kind && !adminKind) return { success: false, error: 'unexpected SQL in the case-object world' };
    if (fail) {
      fail = false;
      throw new Error('connect ECONNREFUSED 10.0.0.9:5432 relation "secret_table" select * from');
    }
    return { success: true, data: caseObjectRows(objects, (kind ?? adminKind)!, params[0], params[1], !!adminKind) };
  });
  const gate = {
    check: jest.fn(async (caller: any, sources: any[]): Promise<any> =>
      (ENDED_USERS.has(caller?.userId) ? { kind: 'ended', nCaseid: sources[0]?.nCaseid } : { kind: 'pass' })),
  };
  const rds = {
    // Every account of this world is active: the sign-in check's account read (`ustatus/<id>`, G2) is answered from
    // the session's admin flag, so the database stand-in is not asked for it.
    getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null))),
    deleteValue: jest.fn(),
  };
  return {
    rowQuery,
    gate,
    rds,
    failNext: () => { fail = true; },
    /** The object look-ups made, as [kind, user, ids]; a Case Admin look-up is labelled "<kind> (Case Admin)". */
    lookups: () => rowQuery.mock.calls.filter(([sql]) => lookupOf(sql)).map(([sql, p]) => [lookupOf(sql), p[0], p[1]]),
  };
}

/** The Authorization header JwtMiddleware / RealtimeAuthMiddleware accept for `userId` (signed with SECRET). */
export const bearer = (userId: string) => ({ Authorization: `Bearer ${jwt.sign({ userId, broweserId: BROWSERS[userId].id }, SECRET)}` });

/** A ConfigService stand-in that knows only the JWT secret. */
export const jwtConfig = { get: (key: string) => (key === 'JWT_SECRET' ? SECRET : undefined) };
