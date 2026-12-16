import { BadRequestException, ForbiddenException, HttpException, ServiceUnavailableException } from '@nestjs/common';
import { CALLER_TEAMS_SQL, CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { CASE_TEAMS_SQL } from '../team/team-case-scope';
import { CASE_ACCESS_ENDED_SQL, CaseOverviewService } from './case-overview.service';

/**
 * GET case-overview/summary (plan .superpowers/sdd/2026-12-16-case-overview, Task 2): every count of the case Overview
 * in one read (et_case_overview_summary). The scope comes from the signed-in user only: super admin = the whole case,
 * Case Admin of the case = their own teams, anyone else = 403. Hard rule (2026-10-06): a team never sees another
 * team's work, not even as counts; the service drops foreign work rows again after the function (second guard).
 */
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const OTHER_CASE = '0b8e1f3a-5d2c-4e7b-9a61-3c4d5e6f7a8b';
const ME = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const TEAM_A = 'aaaaaaaa-0000-4000-8000-00000000000a';
const TEAM_B = 'bbbbbbbb-0000-4000-8000-00000000000b';
const TEAM_C = 'cccccccc-0000-4000-8000-00000000000c';
const DAY = '2026-12-16';
const TZ = 'Asia/Kolkata';

const workRow = (nTeamid: string, n: number) => ({
  nTeamid, facts: n, qfacts: n, issues: n, claims: n, tasksOpen: n, tasksAll: n, tasksOverdue: 0, participants: n, marks: n,
});
const SUMMARY = {
  documents: { total: 12, pdf: 10, other: 2, bytes: 4096, addedToday: 1, failed: 0 },
  pagination: { pdf: 10, paginated: 4, notPaginated: 6, noTab: 2 },
  realtime: { sessions: 3, published: 1, drafts: 1, live: 1, lastStart: '2026-12-15T09:30:00.000Z' },
  people: { signedInWeek: 5 },
  work: [workRow(TEAM_A, 1), workRow(TEAM_B, 2), workRow(TEAM_C, 3)],
};

interface FakeDbOptions {
  /** Cases where ME holds the Case Admin role on an active row. */
  caseAdminOf?: string[];
  /** ME's active teams in CASE. */
  myTeams?: string[];
  /** Every team of CASE (TeamMaster). */
  caseTeams?: string[];
  /** et_case_access_ended(ME, CASE). */
  ended?: boolean;
  /** The SP's jSummary (null: no row). */
  summary?: unknown;
  spFails?: boolean;
  /** Which lookups answer { success: false }. */
  failing?: Array<'caseTeams' | 'callerTeams' | 'ended'>;
}

/** Fake DbService: rowQuery answers the scope lookups by their SQL; executeRef answers the SP. */
function fakeDb(o: FakeDbOptions = {}) {
  const failing = new Set(o.failing ?? []);
  return {
    rowQuery: jest.fn(async (sql: string, params: unknown[]) => {
      if (sql === CASE_TEAMS_SQL) {
        if (failing.has('caseTeams')) return { success: false, error: 'db' };
        return { success: true, data: params[0] === CASE ? (o.caseTeams ?? []).map((nTeamid) => ({ nTeamid })) : [] };
      }
      if (params?.[2] === CASE_ADMIN_ROLE_ID) {
        const admin = params[1] === ME && (o.caseAdminOf ?? []).includes(params[0] as string);
        return { success: true, data: admin ? [{ '?column?': 1 }] : [] };
      }
      if (sql === CALLER_TEAMS_SQL) {
        if (failing.has('callerTeams')) return { success: false, error: 'db' };
        return { success: true, data: params[0] === CASE && params[1] === ME ? (o.myTeams ?? []).map((nTeamid) => ({ nTeamid })) : [] };
      }
      if (sql === CASE_ACCESS_ENDED_SQL) {
        if (failing.has('ended')) return { success: false, error: 'db' };
        return { success: true, data: [{ bEnded: o.ended === true }] };
      }
      return { success: false, error: `unexpected SQL ${sql}` };
    }),
    executeRef: jest.fn(async (_fn: string, _params: Record<string, unknown>) => {
      if (o.spFails) return { success: false, error: 'connection refused' };
      const summary = o.summary === undefined ? SUMMARY : o.summary;
      return { success: true, data: [summary === null ? [] : [{ jSummary: summary }]] };
    }),
  };
}

type FakeDb = ReturnType<typeof fakeDb>;
const serviceOf = (db: FakeDb) => new CaseOverviewService(db as never);
const query = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nMasterid: ME, cDay: DAY, cTz: TZ, ...over }) as never;
const sqlAsked = (db: FakeDb) => db.rowQuery.mock.calls.map((c) => c[0]);
const askedCaseAdmin = (db: FakeDb) => db.rowQuery.mock.calls.some((c) => (c[1] as unknown[])?.[2] === CASE_ADMIN_ROLE_ID);

async function refusal(p: Promise<unknown>): Promise<HttpException> {
  try {
    await p;
  } catch (e) {
    return e as HttpException;
  }
  throw new Error('expected a refusal');
}

describe('CaseOverviewService.summary', () => {
  it('super admin: scope \'case\', every team of the case, SP called with bSuper true', async () => {
    const db = fakeDb({ caseTeams: [TEAM_B, TEAM_A, TEAM_C] });
    const res = await serviceOf(db).summary(query(), true);

    expect(db.executeRef).toHaveBeenCalledTimes(1);
    expect(db.executeRef).toHaveBeenCalledWith('case_overview_summary', { nCaseid: CASE, bSuper: true, jTeams: [], cDay: DAY, cTz: TZ });
    expect(res).toEqual({
      msg: 1,
      data: {
        scope: 'case', teamIds: [TEAM_A, TEAM_B, TEAM_C],
        documents: SUMMARY.documents, pagination: SUMMARY.pagination, realtime: SUMMARY.realtime, people: SUMMARY.people,
        work: SUMMARY.work,
      },
    });
  });

  it('super admin who is also a member of one team still gets scope \'case\'', async () => {
    // Review Focus 5: a super admin who is also the Case Admin of one team is never given the team view.
    const db = fakeDb({ caseTeams: [TEAM_A, TEAM_B], caseAdminOf: [CASE], myTeams: [TEAM_A] });
    const res = await serviceOf(db).summary(query(), true);

    expect(res.data.scope).toBe('case');
    expect(res.data.teamIds).toEqual([TEAM_A, TEAM_B]);
    expect(db.executeRef.mock.calls[0][1]).toMatchObject({ bSuper: true });
    expect(askedCaseAdmin(db)).toBe(false);
    expect(sqlAsked(db)).not.toContain(CALLER_TEAMS_SQL);
    expect(sqlAsked(db)).not.toContain(CASE_ACCESS_ENDED_SQL);
  });

  it('case admin: scope \'team\', teamIds = the caller\'s active teams, SP called with bSuper false and those teams', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A, TEAM_B, TEAM_C], caseAdminOf: [CASE], myTeams: [TEAM_A] });
    const res = await serviceOf(db).summary(query(), false);

    expect(db.rowQuery).toHaveBeenCalledWith(CALLER_TEAMS_SQL, [CASE, ME]);
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ACCESS_ENDED_SQL, [ME, CASE]);
    expect(db.executeRef).toHaveBeenCalledWith('case_overview_summary', { nCaseid: CASE, bSuper: false, jTeams: [TEAM_A], cDay: DAY, cTz: TZ });
    expect(res.data.scope).toBe('team');
    expect(res.data.teamIds).toEqual([TEAM_A]);
    expect(res.data.work).toEqual([workRow(TEAM_A, 1)]);
    // Case-level figures are the case's, unchanged.
    expect(res.data.documents).toEqual(SUMMARY.documents);
  });

  it('case admin: work rows of other teams are dropped even if the SP returns them', async () => {
    // Review Focus 1: a Case Admin on two teams of the case sees both, and never a third team's row.
    const summary = { ...SUMMARY, work: [workRow(TEAM_A, 1), workRow(TEAM_C, 3), workRow(TEAM_B.toUpperCase(), 2), { facts: 9 }] };
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A, TEAM_B], summary });
    const res = await serviceOf(db).summary(query(), false);

    expect(db.executeRef.mock.calls[0][1]).toMatchObject({ bSuper: false, jTeams: [TEAM_A, TEAM_B] });
    expect(res.data.teamIds).toEqual([TEAM_A, TEAM_B]);
    expect(res.data.work).toEqual([workRow(TEAM_A, 1), workRow(TEAM_B.toUpperCase(), 2)]);
    expect(JSON.stringify(res)).not.toContain(TEAM_C);
  });

  it('a member who is not case admin of this case gets 403 and the SP is not called', async () => {
    const db = fakeDb({ caseAdminOf: [], myTeams: [TEAM_A] });
    const err = await refusal(serviceOf(db).summary(query(), false));

    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Case Admin rights required' });
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(sqlAsked(db)).not.toContain(CALLER_TEAMS_SQL);
  });

  it('a case admin of another case gets 403', async () => {
    const db = fakeDb({ caseAdminOf: [OTHER_CASE], myTeams: [TEAM_A] });
    const err = await refusal(serviceOf(db).summary(query(), false));

    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Case Admin rights required' });
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a case admin whose access has ended gets 403', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], ended: true });
    const err = await refusal(serviceOf(db).summary(query(), false));

    expect(err).toBeInstanceOf(ForbiddenException);
    // The body the case-access interceptor sends for an ended access (the app shows its own message for it).
    expect(err.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ACCESS_ENDED_SQL, [ME, CASE]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a signed-in user id that is missing or not a uuid gets 403 unless super admin', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A] });
    expect(await refusal(serviceOf(db).summary(query({ nMasterid: undefined }), false))).toBeInstanceOf(ForbiddenException);
    expect(await refusal(serviceOf(db).summary(query({ nMasterid: 'not-a-uuid' }), false))).toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('an unknown time zone gets 400', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A] });
    // '' and NULL would silently give addedToday 0; '+05:30' is a zone to Intl but a reversed offset to Postgres.
    for (const cTz of ['Mars/Olympus', '', undefined, '+05:30', 'Asia/Kolkata; DROP']) {
      const err = await refusal(serviceOf(db).summary(query({ cTz }), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Unknown time zone' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('accepts the IANA zones the app sends', async () => {
    for (const cTz of ['UTC', 'Pacific/Auckland', 'America/Argentina/Buenos_Aires', 'Etc/GMT+5']) {
      const db = fakeDb({ caseTeams: [TEAM_A] });
      await expect(serviceOf(db).summary(query({ cTz }), true)).resolves.toMatchObject({ msg: 1 });
      expect(db.executeRef.mock.calls[0][1]).toMatchObject({ cTz });
    }
  });

  it('a day that is not a real date, or no case, gets 400 before anything is read', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A] });
    for (const cDay of ['2026-02-30', '2026-13-01', '16-12-2026', undefined]) {
      const err = await refusal(serviceOf(db).summary(query({ cDay }), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Invalid day' });
    }
    for (const nCaseid of [undefined, null, 'x']) {
      const err = await refusal(serviceOf(db).summary(query({ nCaseid }), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Choose a case' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('the database failing gives 503 \'Try again\'', async () => {
    const tryAgain = { msg: -1, value: 'Try again' };
    const cases: Array<[FakeDbOptions, boolean]> = [
      [{ caseTeams: [TEAM_A], spFails: true }, true],
      [{ caseTeams: [TEAM_A], summary: null }, true],
      [{ caseTeams: [TEAM_A], failing: ['caseTeams'] }, true],
      [{ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['ended'] }, false],
      [{ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['callerTeams'] }, false],
    ];
    for (const [opts, isAdmin] of cases) {
      const db = fakeDb(opts);
      const err = await refusal(serviceOf(db).summary(query(), isAdmin));
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(tryAgain);
      // Nothing of the database's own error text leaves.
      expect(JSON.stringify(err.getResponse())).not.toContain('connection refused');
    }
  });

  it('answers the five parts only, whatever else the function adds', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A], summary: { ...SUMMARY, work: [workRow(TEAM_A, 1)], extra: { secret: 1 } } });
    const res = await serviceOf(db).summary(query(), true);
    expect(Object.keys(res.data).sort()).toEqual(['documents', 'pagination', 'people', 'realtime', 'scope', 'teamIds', 'work']);
  });
});

describe('CaseOverviewService.scopeOf', () => {
  it('super admin = the case; a case admin = their teams; anyone else = 403', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A, TEAM_B], caseAdminOf: [CASE], myTeams: [TEAM_B] });
    await expect(serviceOf(db).scopeOf(CASE, ME, true)).resolves.toEqual({ scope: 'case', teamIds: [TEAM_A, TEAM_B] });
    await expect(serviceOf(db).scopeOf(CASE, ME, false)).resolves.toEqual({ scope: 'team', teamIds: [TEAM_B] });
    await expect(serviceOf(fakeDb({ myTeams: [TEAM_B] })).scopeOf(CASE, ME, false)).rejects.toBeInstanceOf(ForbiddenException);
  });
});
