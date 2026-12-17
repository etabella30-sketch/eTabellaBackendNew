import * as fs from 'fs';
import * as path from 'path';
import {
  BadRequestException, ForbiddenException, HttpException, NotFoundException, ServiceUnavailableException,
} from '@nestjs/common';
import { caseAccessException } from '@app/global/case-access';
import { CALLER_TEAMS_SQL, CASE_ADMIN_ROLE_ID, OUTSIDE_CALLER_TEAMS_SQL } from '@app/permissions';
import { CASE_TEAMS_SQL } from '../team/team-case-scope';
import {
  CASE_ACCESS_ENDED_SQL, CASE_ADMIN_ROW_SQL, CASE_ALLOWS_SQL, CASE_EXISTS_SQL, CaseOverviewService,
} from './case-overview.service';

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
  // Final review FI4: the active people counts the board draws (per team in scope; per side for every side, counts only).
  people: {
    signedInWeek: 5, total: 9, roles: 3, overrides: 2,
    teams: [{ nTeamid: TEAM_A, people: 4 }, { nTeamid: TEAM_B, people: 3 }, { nTeamid: TEAM_C, people: 2 }],
    sides: [{ cSide: 'C', people: 4 }, { cSide: 'R', people: 5 }],
  },
  work: [workRow(TEAM_A, 1), workRow(TEAM_B, 2), workRow(TEAM_C, 3)],
};

/**
 * Recent changes (Task 6), as node-pg reads et_case_overview_changes' cursor (dWhen a Date), newest first. ME is on
 * TEAM_A; PERSON_IN shares it, PERSON_OUT is on another team only.
 */
const ACTOR = '99999999-0000-4000-8000-000000000001';
const PERSON_IN = '99999999-0000-4000-8000-000000000002';
const PERSON_OUT = '99999999-0000-4000-8000-000000000003';
const IMPORT_LOG = '99999999-0000-4000-8000-000000000004';
const change = (cId: string, iso: string, cText: string) => ({ cId, dWhen: new Date(iso), cText });
const CHANGES = [
  change(`access-end:41:${PERSON_OUT}`, '2026-12-16T10:50:00.000Z', "Sam Admin changed when Out Person's access ends"),
  change(`access-end:40:${PERSON_IN}`, '2026-12-16T10:45:00.000Z', "Sam Admin changed when In Person's access ends"),
  change(`people-import:${IMPORT_LOG}`, '2026-12-16T10:40:00.000Z', 'Sam Admin added 3 people from Excel'),
  change(`team-permissions:${ACTOR}:${TEAM_C}:202612161035`, '2026-12-16T10:35:00.000Z', 'Sam Admin changed permissions for the team C'),
  change(`team-permissions:${ACTOR}:${TEAM_A}:202612161030`, '2026-12-16T10:30:00.000Z', 'Sam Admin changed permissions for the team A'),
  change(`person-permissions:${ACTOR}:${PERSON_OUT}:202612161025`, '2026-12-16T10:25:00.000Z', 'Sam Admin changed permissions for Out Person'),
  change(`person-permissions:none:${PERSON_IN}:202612161020`, '2026-12-16T10:20:00.000Z', 'Someone changed permissions for In Person'),
  change('role:17', '2026-12-16T10:15:00.000Z', 'Sam Admin created the role Witness'),
  change(`documents:${ACTOR}:2026-12-16`, '2026-12-16T10:10:00.000Z', 'Sam Admin added 3 documents'),
];
/** The route's answer for a row: the three fields, dWhen as ISO 8601 UTC text. */
const answered = (row: { cId: string; dWhen: Date; cText: string }) => ({ cId: row.cId, dWhen: row.dWhen.toISOString(), cText: row.cText });

/** Key dates (Task 5): KD1 is a live key date of CASE, KD_OTHER one of OTHER_CASE; KD_NEW is the id an add gets. */
const KD1 = 'd1d1d1d1-0000-4000-8000-0000000000d1';
const KD_OTHER = 'd2d2d2d2-0000-4000-8000-0000000000d2';
const KD_NEW = 'd3d3d3d3-0000-4000-8000-0000000000d3';
/** The two keys editing key dates needs, as for editing the case details (D2; typed out here to pin the key text). */
const EDIT_KEY = 'case.edit_case_details';
const VIEW_KEY = 'case.view_case';
const EDITOR_KEYS = [EDIT_KEY, VIEW_KEY];
/** CaseViewMiddleware's 403 body (apps/coreapi/src/modules/case/case-card.middleware.ts), typed out to pin it. */
const VIEW_DENIED = { message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: VIEW_KEY };
interface KeyDateFixture { nCaseid: string; nKeydateid: string; dDate: string; cTitle: string; bDone: boolean }
const KEY_DATES: KeyDateFixture[] = [
  { nCaseid: CASE, nKeydateid: KD1, dDate: '2027-01-15', cTitle: 'Expert reports', bDone: false },
  { nCaseid: OTHER_CASE, nKeydateid: KD_OTHER, dDate: '2027-02-01', cTitle: 'Other case date', bDone: true },
];
/** node-pg reads a `date` column as a Date at LOCAL midnight of that day (postgres-date), not as text. */
const pgDate = (day: string) => {
  const [y, m, d] = day.split('-').map(Number);
  return new Date(y, m - 1, d);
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
  /**
   * Keys et_my_case_allows(CASE, ME, key) says are on (it says nothing of the Case Admin role). Default: View case only,
   * a Case Admin who may open the case (final review FI1: every Overview read needs it); pass [] or [EDIT_KEY] for one
   * who may not.
   */
  keysOn?: string[];
  /** The SP's jSummary (null: no row). */
  summary?: unknown;
  spFails?: boolean;
  /** Any SP fails with this database error (text, or an error object with a SQLSTATE code). */
  spError?: unknown;
  /** Cases that exist (CaseMaster). Default: CASE and OTHER_CASE. */
  cases?: string[];
  /** Live key dates (not removed). Default: KEY_DATES. */
  keyDates?: KeyDateFixture[];
  /** Which lookups answer { success: false }. */
  failing?: Array<'caseTeams' | 'callerTeams' | 'ended' | 'caseAdmin' | 'allows' | 'caseExists' | 'outside'>;
  /** The rows et_case_overview_changes answers (Task 6). Default: CHANGES. */
  changes?: unknown[];
  /** People who share no active team with ME in CASE (OUTSIDE_CALLER_TEAMS_SQL). */
  outsideOf?: string[];
}

/** Fake DbService: rowQuery answers the scope lookups by their SQL; executeRef answers the SPs by name. */
function fakeDb(o: FakeDbOptions = {}) {
  const failing = new Set(o.failing ?? []);
  return {
    rowQuery: jest.fn(async (sql: string, params: unknown[]) => {
      if (sql === CASE_TEAMS_SQL) {
        if (failing.has('caseTeams')) return { success: false, error: 'db' };
        return { success: true, data: params[0] === CASE ? (o.caseTeams ?? []).map((nTeamid) => ({ nTeamid })) : [] };
      }
      // Recognised by its SQL text: a role read that drifts from CASE_ADMIN_ROW_SQL is "unexpected" here (fix round 1).
      if (sql === CASE_ADMIN_ROW_SQL) {
        if (failing.has('caseAdmin')) return { success: false, error: 'db' };
        const admin = params[1] === ME && params[2] === CASE_ADMIN_ROLE_ID && (o.caseAdminOf ?? []).includes(params[0] as string);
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
      if (sql === CASE_ALLOWS_SQL) {
        if (failing.has('allows')) return { success: false, error: 'db' };
        return { success: true, data: [{ ok: params[0] === CASE && params[1] === ME && (o.keysOn ?? [VIEW_KEY]).includes(params[2] as string) }] };
      }
      if (sql === CASE_EXISTS_SQL) {
        if (failing.has('caseExists')) return { success: false, error: 'db' };
        return { success: true, data: [{ bCase: (o.cases ?? [CASE, OTHER_CASE]).includes(params[0] as string) }] };
      }
      if (sql === OUTSIDE_CALLER_TEAMS_SQL) {
        if (failing.has('outside')) return { success: false, error: 'db' };
        // Of the ids asked ($3), those sharing no active team with the caller ($2) in the case ($1): another case or
        // another caller shares nothing.
        const outside = new Set(o.outsideOf ?? []);
        const mine = params[0] === CASE && params[1] === ME;
        const ids = (params[2] as string[]).filter((id) => !mine || outside.has(id));
        return { success: true, data: ids.map((nUserid) => ({ nUserid })) };
      }
      return { success: false, error: `unexpected SQL ${sql}` };
    }),
    executeRef: jest.fn(async (fn: string, p: Record<string, any>) => {
      if (o.spFails) return { success: false, error: 'connection refused' };
      if (o.spError !== undefined) return { success: false, error: o.spError };
      if (fn === 'case_overview_summary') {
        const summary = o.summary === undefined ? SUMMARY : o.summary;
        return { success: true, data: [summary === null ? [] : [{ jSummary: summary }]] };
      }
      if (fn === 'case_overview_changes') return { success: true, data: [o.changes ?? CHANGES] };
      // The key date functions of migration 2026-12-16b: only live rows of the case named, never another case's.
      const mine = (o.keyDates ?? KEY_DATES).filter((k) => k.nCaseid === p.nCaseid);
      const hit = mine.find((k) => k.nKeydateid === p.nKeydateid);
      if (fn === 'case_keydate_list') {
        return { success: true, data: [mine.map((k) => ({ nKeydateid: k.nKeydateid, dDate: pgDate(k.dDate), cTitle: k.cTitle, bDone: k.bDone }))] };
      }
      if (fn === 'case_keydate_save') {
        const id = p.nKeydateid == null ? KD_NEW : hit?.nKeydateid;
        return { success: true, data: [id ? [{ nKeydateid: id, nCaseid: p.nCaseid, dDate: pgDate(p.dDate), cTitle: p.cTitle, bDone: p.bDone }] : []] };
      }
      if (fn === 'case_keydate_remove') return { success: true, data: [hit ? [{ nKeydateid: hit.nKeydateid }] : []] };
      return { success: false, error: `unexpected SP ${fn}` };
    }),
  };
}

type FakeDb = ReturnType<typeof fakeDb>;
const serviceOf = (db: FakeDb) => new CaseOverviewService(db as never);
const query = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nMasterid: ME, cDay: DAY, cTz: TZ, ...over }) as never;
const sqlAsked = (db: FakeDb) => db.rowQuery.mock.calls.map((c) => c[0]);
const askedCaseAdmin = (db: FakeDb) => sqlAsked(db).includes(CASE_ADMIN_ROW_SQL);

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
    expect(db.executeRef).toHaveBeenCalledWith('case_overview_summary', { nCaseid: CASE, nMasterid: ME, bSuper: true, jTeams: [], cDay: DAY, cTz: TZ });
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
    expect(db.executeRef).toHaveBeenCalledWith('case_overview_summary', { nCaseid: CASE, nMasterid: ME, bSuper: false, jTeams: [TEAM_A], cDay: DAY, cTz: TZ });
    expect(res.data.scope).toBe('team');
    expect(res.data.teamIds).toEqual([TEAM_A]);
    expect(res.data.work).toEqual([workRow(TEAM_A, 1)]);
    // Case-level figures are the case's, unchanged.
    expect(res.data.documents).toEqual(SUMMARY.documents);
    // Final review FI4: people per team of the caller's own teams only (second guard); per side as counts.
    expect(res.data.people).toEqual({ ...SUMMARY.people, teams: [{ nTeamid: TEAM_A, people: 4 }] });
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

  it('the ended refusal is the case-access interceptor\'s own, with the case id lower-cased as the interceptor sends it', async () => {
    // Task 2 review N1: built by caseAccessException, not by hand, so the two can never drift apart.
    const upper = CASE.toUpperCase();
    const db = fakeDb({ caseAdminOf: [upper], myTeams: [TEAM_A], ended: true });
    const err = await refusal(serviceOf(db).summary(query({ nCaseid: upper }), false));

    const interceptors = caseAccessException({ kind: 'ended', nCaseid: CASE })!;
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getStatus()).toBe(interceptors.getStatus());
    expect(err.getResponse()).toEqual(interceptors.getResponse());
    expect(err.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a Case Admin with View case off gets the View case 403 (CaseViewMiddleware\'s body) and nothing is read', async () => {
    // Final review FI1: every Overview read needs View case, as the case read the board shows next to it does.
    for (const keysOn of [[], [EDIT_KEY]]) {
      const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], keysOn });
      const err = await refusal(serviceOf(db).summary(query(), false));

      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual(VIEW_DENIED);
      expect(db.rowQuery).toHaveBeenCalledWith(CASE_ALLOWS_SQL, [CASE, ME, VIEW_KEY]);
      expect(sqlAsked(db)).not.toContain(CALLER_TEAMS_SQL);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('ended access is checked before View case: an ended Case Admin with View case off gets the ended 403', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], ended: true, keysOn: [] });
    const err = await refusal(serviceOf(db).summary(query(), false));

    expect(err.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
    expect(sqlAsked(db)).not.toContain(CASE_ALLOWS_SQL);
  });

  it('a View case check the database cannot answer gives 503, never a 403 and never the figures', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['allows'] });
    const err = await refusal(serviceOf(db).summary(query(), false));

    expect(err).toBeInstanceOf(ServiceUnavailableException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Try again' });
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('super admin: View case is not asked (unchanged)', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A], keysOn: [] });
    await expect(serviceOf(db).summary(query(), true)).resolves.toMatchObject({ msg: 1 });
    expect(sqlAsked(db)).not.toContain(CASE_ALLOWS_SQL);
  });

  it('a database error while checking the Case Admin role gives 503, not 403', async () => {
    // Task 2 review N2: isCaseAdmin() reads a failed lookup as "not a Case Admin"; a genuine Case Admin must not be
    // told they have no rights because the database blinked.
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['caseAdmin'] });
    const err = await refusal(serviceOf(db).summary(query(), false));

    expect(err).toBeInstanceOf(ServiceUnavailableException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Try again' });
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ADMIN_ROW_SQL, [CASE, ME, CASE_ADMIN_ROLE_ID]);
    expect(sqlAsked(db)).not.toContain(CASE_ACCESS_ENDED_SQL);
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

  it('people: the counts the board needs and nothing else; a side row carries no team, an unknown side is dropped (FI4)', async () => {
    const people = {
      ...SUMMARY.people, cSecret: 'x',
      teams: [...SUMMARY.people.teams, { nTeamid: 'not-a-team', people: 1 }, { people: 7 }, null],
      sides: [{ cSide: 'C', people: 4, nTeamid: TEAM_C, cTeamname: 'Secret' }, { cSide: 'X', people: 1 }, { cSide: 'R', people: 5 }],
    };
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A, TEAM_B], summary: { ...SUMMARY, people } });
    const res = await serviceOf(db).summary(query(), false);
    expect(res.data.people).toEqual({
      signedInWeek: 5, total: 9, roles: 3, overrides: 2,
      teams: [{ nTeamid: TEAM_A, people: 4 }, { nTeamid: TEAM_B, people: 3 }],
      sides: [{ cSide: 'C', people: 4 }, { cSide: 'R', people: 5 }],
    });
    expect(JSON.stringify(res)).not.toMatch(new RegExp(`${TEAM_C}|Secret|cSecret`));
  });

  it('people from a function without the FI4 fields: zeros and empty lists, never undefined', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A], summary: { ...SUMMARY, people: { signedInWeek: 2 } } });
    const res = await serviceOf(db).summary(query(), true);
    expect(res.data.people).toEqual({ signedInWeek: 2, total: 0, roles: 0, overrides: 0, teams: [], sides: [] });
  });

  it('super admin: no signed-in user id gives 403 and the function is not called (it counts only what the caller can open)', async () => {
    for (const nMasterid of [undefined, 'not-a-uuid']) {
      const db = fakeDb({ caseTeams: [TEAM_A] });
      const err = await refusal(serviceOf(db).summary(query({ nMasterid }), true));
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(db.executeRef).not.toHaveBeenCalled();
      const chg = fakeDb({ caseTeams: [TEAM_A] });
      expect(await refusal(serviceOf(chg).changes(changesQuery({ nMasterid }), true))).toBeInstanceOf(ForbiddenException);
      expect(chg.executeRef).not.toHaveBeenCalled();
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

/*
 * Recent changes (plan .superpowers/sdd/2026-12-16-case-overview, Task 6) over et_case_overview_changes (migration
 * 2026-12-16c). Who: scopeOf, exactly as the summary. The function gets the scope built here (bSuper, jTeams) and does
 * the team filtering; the service filters again (second guard): for a Case Admin, Excel import rows never, a team's
 * row only for one of their teams, a person's row only when the person shares an active team with them.
 */
const changesQuery = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nMasterid: ME, ...over }) as never;

describe('CaseOverviewService.changes (GET case-overview/changes)', () => {
  it('super admin: the function with bSuper true, no teams and 8 rows; every row answered as cId, dWhen (ISO), cText', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A, TEAM_B, TEAM_C] });
    const res = await serviceOf(db).changes(changesQuery(), true);

    expect(db.executeRef).toHaveBeenCalledTimes(1);
    expect(db.executeRef).toHaveBeenCalledWith('case_overview_changes', { nCaseid: CASE, nMasterid: ME, bSuper: true, jTeams: [], nLimit: 8 });
    expect(res).toEqual({ msg: 1, data: CHANGES.slice(0, 8).map(answered) });
    // Nothing is filtered for the super admin, so nobody's teams are looked up.
    expect(sqlAsked(db)).not.toContain(OUTSIDE_CALLER_TEAMS_SQL);
  });

  it('super admin with nLimit: the function is asked for that many and the answer has no more', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A] });
    const res = await serviceOf(db).changes(changesQuery({ nLimit: 50 }), true);
    expect(db.executeRef.mock.calls[0][1]).toEqual({ nCaseid: CASE, nMasterid: ME, bSuper: true, jTeams: [], nLimit: 50 });
    expect(res.data).toEqual(CHANGES.map(answered));

    const three = fakeDb({ caseTeams: [TEAM_A] });
    const short = await serviceOf(three).changes(changesQuery({ nLimit: 3 }), true);
    expect(three.executeRef.mock.calls[0][1]).toMatchObject({ nLimit: 3 });
    expect(short.data).toEqual(CHANGES.slice(0, 3).map(answered));
  });

  it('Case Admin: the function with bSuper false and their own teams (the Task 2 scope)', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A, TEAM_B, TEAM_C], caseAdminOf: [CASE], myTeams: [TEAM_A, TEAM_B], outsideOf: [PERSON_OUT] });
    await serviceOf(db).changes(changesQuery({ nLimit: 50 }), false);

    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ADMIN_ROW_SQL, [CASE, ME, CASE_ADMIN_ROLE_ID]);
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ACCESS_ENDED_SQL, [ME, CASE]);
    expect(db.rowQuery).toHaveBeenCalledWith(CALLER_TEAMS_SQL, [CASE, ME]);
    expect(db.executeRef).toHaveBeenCalledWith('case_overview_changes',
      { nCaseid: CASE, nMasterid: ME, bSuper: false, jTeams: [TEAM_A, TEAM_B], nLimit: 50 });
  });

  it('the function gets exactly nCaseid, nMasterid, bSuper, jTeams and nLimit, built here; anything else in the query never reaches it', async () => {
    // The SQL is the guard for actors (task review fix 1: unnamed actors are "Someone" and "none" in the cId), so the
    // scope it gets must be the server's own: the caller's bSuper / jTeams / extra fields are never passed on.
    // nMasterid is the token's user (JwtMiddleware sets it), for the documents they can open (final review FI3).
    const sneaky = { bSuper: true, jTeams: [TEAM_C], cExtra: 'x', nLimit: 5 };
    const caseAdmin = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A] });
    await serviceOf(caseAdmin).changes(changesQuery(sneaky), false);
    expect(caseAdmin.executeRef).toHaveBeenCalledTimes(1);
    expect(caseAdmin.executeRef.mock.calls[0][0]).toBe('case_overview_changes');
    expect(caseAdmin.executeRef.mock.calls[0][1]).toStrictEqual({ nCaseid: CASE, nMasterid: ME, bSuper: false, jTeams: [TEAM_A], nLimit: 5 });

    const superAdmin = fakeDb({ caseTeams: [TEAM_A, TEAM_B] });
    await serviceOf(superAdmin).changes(changesQuery({ ...sneaky, bSuper: false }), true);
    expect(superAdmin.executeRef.mock.calls[0][1]).toStrictEqual({ nCaseid: CASE, nMasterid: ME, bSuper: true, jTeams: [], nLimit: 5 });
  });

  it('Case Admin: the function\'s unnamed-actor rows (Someone, "none") are answered as they are, not rewritten', async () => {
    const changes = [
      change('documents:none:2026-12-16', '2026-12-16T10:10:00.000Z', 'Someone added 3 documents'),
      change('role:9', '2026-12-16T10:09:00.000Z', 'Someone created the role Witness'),
      change(`team-permissions:none:${TEAM_A}:202612161008`, '2026-12-16T10:08:00.000Z', 'Someone changed permissions for the team A'),
    ];
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], changes });
    const res = await serviceOf(db).changes(changesQuery(), false);
    expect(res).toEqual({ msg: 1, data: changes.map(answered) });
  });

  it('Case Admin, second guard: no import row, no other team\'s row, no person outside their teams, even if the function sends them', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], outsideOf: [PERSON_OUT] });
    const res = await serviceOf(db).changes(changesQuery({ nLimit: 50 }), false);

    expect(res.data.map((r) => r.cText)).toEqual([
      "Sam Admin changed when In Person's access ends",
      'Sam Admin changed permissions for the team A',
      'Someone changed permissions for In Person',
      'Sam Admin created the role Witness',
      'Sam Admin added 3 documents',
    ]);
    const text = JSON.stringify(res);
    for (const hidden of [PERSON_OUT, TEAM_C, IMPORT_LOG, 'Out Person', 'from Excel']) expect(text).not.toContain(hidden);
    // One lookup for every person named, the caller's own team rule (outsideCallerTeams).
    const lookups = db.rowQuery.mock.calls.filter((c) => c[0] === OUTSIDE_CALLER_TEAMS_SQL);
    expect(lookups).toHaveLength(1);
    expect(lookups[0][1][0]).toBe(CASE);
    expect(lookups[0][1][1]).toBe(ME);
    expect([...(lookups[0][1][2] as string[])].sort()).toEqual([PERSON_IN, PERSON_OUT].sort());
  });

  it('Case Admin on no team: the case-level rows only (documents, roles), without asking about anyone', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [] });
    const res = await serviceOf(db).changes(changesQuery({ nLimit: 50 }), false);
    expect(db.executeRef.mock.calls[0][1]).toEqual({ nCaseid: CASE, nMasterid: ME, bSuper: false, jTeams: [], nLimit: 50 });
    expect(res.data.map((r) => r.cId)).toEqual(['role:17', `documents:${ACTOR}:2026-12-16`]);
    expect(sqlAsked(db)).not.toContain(OUTSIDE_CALLER_TEAMS_SQL);
  });

  it('Case Admin: no person row in the answer, no lookup; a row of a kind it does not know, or a broken id, is dropped', async () => {
    const changes = [
      change('documents:none:2026-12-16', '2026-12-16T10:10:00.000Z', 'Someone added 1 document'),
      change('unknown:1', '2026-12-16T10:09:00.000Z', 'Something else'),
      change('person-permissions:broken', '2026-12-16T10:08:00.000Z', 'Sam Admin changed permissions for X'),
      change(`team-permissions:${ACTOR}:${TEAM_A.toUpperCase()}:202612161007`, '2026-12-16T10:07:00.000Z', 'Sam Admin changed permissions for the team A'),
      change('team-permissions:x', '2026-12-16T10:06:00.000Z', 'Sam Admin changed permissions for the team ?'),
    ];
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], changes });
    const res = await serviceOf(db).changes(changesQuery(), false);
    expect(res.data.map((r) => r.cText)).toEqual(['Someone added 1 document', 'Sam Admin changed permissions for the team A']);
    expect(sqlAsked(db)).not.toContain(OUTSIDE_CALLER_TEAMS_SQL);
  });

  it('a row without text, without an id or without a real time is dropped; nothing but the three fields leaves', async () => {
    const changes = [
      { cId: 'role:1', dWhen: new Date('2026-12-16T10:00:00.000Z'), cText: 'Sam Admin created the role Witness', nSecret: 1 },
      { cId: 'role:2', dWhen: new Date('nope'), cText: 'Sam Admin created the role A' },
      { cId: 'role:3', dWhen: null, cText: 'Sam Admin created the role B' },
      { cId: 'role:4', dWhen: new Date('2026-12-16T09:00:00.000Z'), cText: null },
      { cId: null, dWhen: new Date('2026-12-16T09:00:00.000Z'), cText: 'Sam Admin created the role C' },
      null,
    ];
    const res = await serviceOf(fakeDb({ caseTeams: [TEAM_A], changes })).changes(changesQuery(), true);
    expect(res.data).toEqual([{ cId: 'role:1', dWhen: '2026-12-16T10:00:00.000Z', cText: 'Sam Admin created the role Witness' }]);
  });

  it('a member who is not Case Admin, or a Case Admin of another case, gets 403 and the function is not called', async () => {
    for (const opts of [{}, { caseAdminOf: [OTHER_CASE] }]) {
      const db = fakeDb({ myTeams: [TEAM_A], ...opts });
      const err = await refusal(serviceOf(db).changes(changesQuery(), false));
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Case Admin rights required' });
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('a Case Admin with View case off gets the View case 403 and the function is not called (final review FI1)', async () => {
    for (const keysOn of [[], [EDIT_KEY]]) {
      const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], keysOn });
      const err = await refusal(serviceOf(db).changes(changesQuery(), false));
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual(VIEW_DENIED);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('a Case Admin whose access has ended gets the ended 403', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], ended: true });
    const err = await refusal(serviceOf(db).changes(changesQuery(), false));
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual(caseAccessException({ kind: 'ended', nCaseid: CASE })!.getResponse());
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('nLimit that is not a whole number from 1 to 50, or no case, gets 400 before anything is read', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A] });
    for (const nLimit of [0, -1, 51, 1000, 2.5, Number.NaN, Number.POSITIVE_INFINITY, '5', null, true]) {
      const err = await refusal(serviceOf(db).changes(changesQuery({ nLimit }), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Invalid limit' });
    }
    for (const nCaseid of [undefined, null, 'x']) {
      const err = await refusal(serviceOf(db).changes(changesQuery({ nCaseid }), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Choose a case' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('accepts nLimit 1 and 50', async () => {
    for (const nLimit of [1, 50]) {
      const db = fakeDb({ caseTeams: [TEAM_A] });
      await serviceOf(db).changes(changesQuery({ nLimit }), true);
      expect(db.executeRef.mock.calls[0][1]).toMatchObject({ nLimit });
    }
  });

  it('the database failing gives 503 \'Try again\' with no database text', async () => {
    const cases: Array<[FakeDbOptions, boolean]> = [
      [{ caseTeams: [TEAM_A], spFails: true }, true],
      [{ caseTeams: [TEAM_A], failing: ['caseTeams'] }, true],
      [{ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['ended'] }, false],
      [{ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['callerTeams'] }, false],
      [{ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['caseAdmin'] }, false],
      // The second guard's lookup failing never lets a row through and never answers "no changes".
      [{ caseAdminOf: [CASE], myTeams: [TEAM_A], failing: ['outside'] }, false],
    ];
    for (const [opts, isAdmin] of cases) {
      const err = await refusal(serviceOf(fakeDb(opts)).changes(changesQuery(), isAdmin));
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(tryAgainBody);
      expect(JSON.stringify(err.getResponse())).not.toContain('connection refused');
    }
    const noCursor = fakeDb({ caseTeams: [TEAM_A] });
    noCursor.executeRef.mockResolvedValueOnce({ success: true, data: [] } as never);
    expect(await refusal(serviceOf(noCursor).changes(changesQuery(), true))).toBeInstanceOf(ServiceUnavailableException);
  });
});

/*
 * Key dates (plan .superpowers/sdd/2026-12-16-case-overview, Task 5) over the functions of migration 2026-12-16b.
 * Read (D3): scopeOf - the super admin, or a Case Admin of the case whose access has not ended. Write (D2):
 * canEditKeyDates - the super admin, or a Case Admin of the case with Edit case details on. The input is checked before
 * any database call; the case must exist and the key date must be a live one of THAT case, else 404. Nothing is ever
 * deleted: remove is the function that only sets bRemoved.
 */
const keyDatesQuery = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nMasterid: ME, ...over }) as never;
const saveBody = (over: Record<string, unknown> = {}) =>
  ({ nCaseid: CASE, nMasterid: ME, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: false, ...over }) as never;
const removeBody = (over: Record<string, unknown> = {}) => ({ nCaseid: CASE, nMasterid: ME, nKeydateid: KD1, ...over }) as never;
const editRefused = { msg: -1, value: 'You cannot edit key dates in this case' };
const tryAgainBody = { msg: -1, value: 'Try again' };
const spNames = (db: FakeDb) => db.executeRef.mock.calls.map((c) => c[0]);
/** ME as a Case Admin of CASE with Edit case details and View case on. */
const editorDb = (over: FakeDbOptions = {}) => fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], keysOn: EDITOR_KEYS, ...over });

describe('CaseOverviewService.keyDates (GET case-overview/keydates)', () => {
  it('super admin reads the live key dates of the case; each date leaves as YYYY-MM-DD, not a shifted instant', async () => {
    const db = fakeDb({ caseTeams: [TEAM_A] });
    const res = await serviceOf(db).keyDates(keyDatesQuery(), true);

    expect(db.executeRef).toHaveBeenCalledWith('case_keydate_list', { nCaseid: CASE });
    // node-pg gives a `date` as a Date at local midnight: as JSON that is the day before anywhere east of UTC (IST).
    expect(res).toEqual({ msg: 1, data: [{ nKeydateid: KD1, dDate: '2027-01-15', cTitle: 'Expert reports', bDone: false }] });
    expect(JSON.stringify(res)).not.toContain(KD_OTHER);
  });

  it('a Case Admin of the case with View case on reads them, with or without Edit case details', async () => {
    for (const keysOn of [[VIEW_KEY], EDITOR_KEYS]) {
      const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], keysOn });
      const res = await serviceOf(db).keyDates(keyDatesQuery(), false);
      expect(res.data).toEqual([{ nKeydateid: KD1, dDate: '2027-01-15', cTitle: 'Expert reports', bDone: false }]);
    }
  });

  it('a Case Admin with View case off gets the View case 403 and nothing is read (final review FI1)', async () => {
    for (const keysOn of [[], [EDIT_KEY]]) {
      const db = fakeDb({ caseAdminOf: [CASE], myTeams: [TEAM_A], keysOn });
      const err = await refusal(serviceOf(db).keyDates(keyDatesQuery(), false));
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual(VIEW_DENIED);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('passes on the four fields only, and a date already given as text unchanged', async () => {
    const db = fakeDb();
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[
      { nKeydateid: KD1, dDate: '2027-01-15', cTitle: 'Expert reports', bDone: true, nCaseid: CASE, bRemoved: false, nCreateId: ME },
    ]] } as never);
    const res = await serviceOf(db).keyDates(keyDatesQuery(), true);
    expect(res.data).toEqual([{ nKeydateid: KD1, dDate: '2027-01-15', cTitle: 'Expert reports', bDone: true }]);
  });

  it('a member who is not Case Admin, or a Case Admin of another case, gets 403 and nothing is read', async () => {
    for (const opts of [{ keysOn: EDITOR_KEYS }, { caseAdminOf: [OTHER_CASE], keysOn: EDITOR_KEYS }]) {
      const db = fakeDb({ myTeams: [TEAM_A], ...opts });
      const err = await refusal(serviceOf(db).keyDates(keyDatesQuery(), false));
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Case Admin rights required' });
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('a Case Admin whose access has ended gets the ended 403', async () => {
    const db = fakeDb({ caseAdminOf: [CASE], ended: true });
    const err = await refusal(serviceOf(db).keyDates(keyDatesQuery(), false));
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual(caseAccessException({ kind: 'ended', nCaseid: CASE })!.getResponse());
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('no case gives 400 before anything is read', async () => {
    const db = fakeDb();
    for (const nCaseid of [undefined, null, 'x']) {
      const err = await refusal(serviceOf(db).keyDates(keyDatesQuery({ nCaseid }), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Choose a case' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a read the database cannot answer gives 503 \'Try again\' with no database text', async () => {
    const cases: Array<[FakeDbOptions, boolean]> = [
      [{ spFails: true }, true],
      [{ caseAdminOf: [CASE], failing: ['caseAdmin'] }, false],
      [{ caseAdminOf: [CASE], failing: ['ended'] }, false],
    ];
    for (const [opts, isAdmin] of cases) {
      const err = await refusal(serviceOf(fakeDb(opts)).keyDates(keyDatesQuery(), isAdmin));
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(tryAgainBody);
    }
    const noCursor = fakeDb();
    noCursor.executeRef.mockResolvedValueOnce({ success: true, data: [] } as never);
    expect(await refusal(serviceOf(noCursor).keyDates(keyDatesQuery(), true))).toBeInstanceOf(ServiceUnavailableException);
  });
});

describe('CaseOverviewService.canEditKeyDates (D2)', () => {
  it('super admin: yes, without reading anything', async () => {
    const db = fakeDb();
    await expect(serviceOf(db).canEditKeyDates(CASE, ME, true)).resolves.toBe(true);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('a Case Admin of the case: yes only while Edit case details AND View case are both on for them (as editing the case)', async () => {
    // Fix round 1 ruling (D2): the same rights as POST case/casebuilder's CaseEditMiddleware (owner 2026-12-11: "a case
    // they cannot view is not theirs to edit"), checked in the same order: role, then Edit case details, then View case.
    const on = fakeDb({ caseAdminOf: [CASE], keysOn: EDITOR_KEYS });
    await expect(serviceOf(on).canEditKeyDates(CASE, ME, false)).resolves.toBe(true);
    expect(on.rowQuery.mock.calls).toEqual([
      [CASE_ADMIN_ROW_SQL, [CASE, ME, CASE_ADMIN_ROLE_ID]],
      [CASE_ALLOWS_SQL, [CASE, ME, EDIT_KEY]],
      [CASE_ALLOWS_SQL, [CASE, ME, VIEW_KEY]],
    ]);
    for (const keysOn of [[], [EDIT_KEY], [VIEW_KEY], ['case.edit_case', 'case.view']]) {
      await expect(serviceOf(fakeDb({ caseAdminOf: [CASE], keysOn })).canEditKeyDates(CASE, ME, false)).resolves.toBe(false);
    }
  });

  it('a member with both keys on, a Case Admin of another case, or no signed-in id: no', async () => {
    await expect(serviceOf(fakeDb({ keysOn: EDITOR_KEYS })).canEditKeyDates(CASE, ME, false)).resolves.toBe(false);
    await expect(serviceOf(fakeDb({ caseAdminOf: [OTHER_CASE], keysOn: EDITOR_KEYS })).canEditKeyDates(CASE, ME, false)).resolves.toBe(false);
    for (const userId of ['', 'not-a-uuid']) {
      await expect(serviceOf(fakeDb({ caseAdminOf: [CASE], keysOn: EDITOR_KEYS })).canEditKeyDates(CASE, userId, false)).resolves.toBe(false);
    }
  });

  it('a check the database cannot answer is 503, never a yes and never a 403', async () => {
    for (const failing of [['caseAdmin'], ['allows']] as Array<FakeDbOptions['failing']>) {
      const err = await refusal(serviceOf(fakeDb({ caseAdminOf: [CASE], keysOn: EDITOR_KEYS, failing })).canEditKeyDates(CASE, ME, false));
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(tryAgainBody);
    }
  });
});

describe('CaseOverviewService.saveKeyDate (POST case-overview/keydate)', () => {
  it('super admin adds a key date: the title saved trimmed, the caller as nMasterid, the row as the list gives it', async () => {
    const db = fakeDb();
    const res = await serviceOf(db).saveKeyDate(saveBody({ cTitle: '  Witness statements\t\n' }), true);

    expect(db.rowQuery).toHaveBeenCalledWith(CASE_EXISTS_SQL, [CASE]);
    expect(askedCaseAdmin(db)).toBe(false);
    expect(db.executeRef).toHaveBeenCalledTimes(1);
    expect(db.executeRef).toHaveBeenCalledWith('case_keydate_save',
      { nCaseid: CASE, nKeydateid: null, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: false, nMasterid: ME });
    expect(res).toEqual({ msg: 1, data: { nKeydateid: KD_NEW, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: false } });
  });

  it('super admin changes a key date of the case', async () => {
    const db = fakeDb();
    const res = await serviceOf(db).saveKeyDate(saveBody({ nKeydateid: KD1, bDone: true }), true);
    expect(db.executeRef.mock.calls[0][1]).toEqual(
      { nCaseid: CASE, nKeydateid: KD1, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: true, nMasterid: ME });
    expect(res.data).toEqual({ nKeydateid: KD1, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: true });
  });

  it('a Case Admin of the case with Edit case details and View case on saves', async () => {
    const db = editorDb();
    const res = await serviceOf(db).saveKeyDate(saveBody({ nKeydateid: KD1 }), false);
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ALLOWS_SQL, [CASE, ME, EDIT_KEY]);
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ALLOWS_SQL, [CASE, ME, VIEW_KEY]);
    expect(db.executeRef).toHaveBeenCalledWith('case_keydate_save', expect.objectContaining({ nCaseid: CASE, nKeydateid: KD1, nMasterid: ME }));
    expect(res).toEqual({ msg: 1, data: { nKeydateid: KD1, dDate: '2027-03-10', cTitle: 'Witness statements', bDone: false } });
  });

  it('a Case Admin without Edit case details gets 403 and nothing is saved', async () => {
    for (const keysOn of [[], [VIEW_KEY]]) {
      const db = editorDb({ keysOn });
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody(), false));
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual(editRefused);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('a Case Admin with Edit case details but not View case gets 403 on save and remove; nothing is written', async () => {
    // Fix round 1 ruling (D2): a case they cannot view is not theirs to edit (CaseEditMiddleware's rule).
    const db = editorDb({ keysOn: [EDIT_KEY] });
    const saved = await refusal(serviceOf(db).saveKeyDate(saveBody({ nKeydateid: KD1 }), false));
    const removed = await refusal(serviceOf(db).removeKeyDate(removeBody(), false));
    for (const err of [saved, removed]) {
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual(editRefused);
    }
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_ALLOWS_SQL, [CASE, ME, VIEW_KEY]);
    expect(sqlAsked(db)).not.toContain(CASE_EXISTS_SQL);
    expect(db.executeRef).not.toHaveBeenCalled();

    // With both keys on, the same Case Admin saves and removes.
    const both = editorDb();
    await expect(serviceOf(both).saveKeyDate(saveBody({ nKeydateid: KD1 }), false)).resolves.toMatchObject({ msg: 1 });
    await expect(serviceOf(both).removeKeyDate(removeBody(), false)).resolves.toEqual({ msg: 1 });
    expect(spNames(both)).toEqual(['case_keydate_save', 'case_keydate_remove']);
  });

  it('a member (even with the key on) or a Case Admin of another case gets 403 for save and remove', async () => {
    for (const opts of [{ keysOn: EDITOR_KEYS }, { caseAdminOf: [OTHER_CASE], keysOn: EDITOR_KEYS }]) {
      const db = fakeDb({ myTeams: [TEAM_A], ...opts });
      const saved = await refusal(serviceOf(db).saveKeyDate(saveBody({ nKeydateid: KD1 }), false));
      const removed = await refusal(serviceOf(db).removeKeyDate(removeBody(), false));
      for (const err of [saved, removed]) {
        expect(err).toBeInstanceOf(ForbiddenException);
        expect(err.getResponse()).toEqual(editRefused);
      }
      expect(db.executeRef).not.toHaveBeenCalled();
      // Refused before the case is looked up: a refusal says nothing about which cases exist.
      expect(sqlAsked(db)).not.toContain(CASE_EXISTS_SQL);
    }
  });

  it('a write with no signed-in user id is refused (the author must be the caller), even with the super admin flag', async () => {
    for (const nMasterid of [undefined, '', 'not-a-uuid']) {
      const db = fakeDb();
      expect(await refusal(serviceOf(db).saveKeyDate(saveBody({ nMasterid }), true))).toBeInstanceOf(ForbiddenException);
      expect(await refusal(serviceOf(db).removeKeyDate(removeBody({ nMasterid }), true))).toBeInstanceOf(ForbiddenException);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('a date that is not a real day, not YYYY-MM-DD, or outside 1900-01-01..2200-12-31 gets 400 before anything is read', async () => {
    const db = editorDb();
    for (const dDate of ['2026-13-01', '2026-02-30', '2027-02-29', '1899-12-31', '2201-01-01', '0000-01-01',
      '2026-12-20T00:00:00Z', '2026-12-20 ', '20261220', '2026-1-5', '', undefined, null, 20261220]) {
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody({ dDate }), false));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Invalid date' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('accepts the first and the last day of the range, and a leap day', async () => {
    for (const dDate of ['1900-01-01', '2200-12-31', '2028-02-29']) {
      const db = fakeDb();
      await expect(serviceOf(db).saveKeyDate(saveBody({ dDate }), true)).resolves.toMatchObject({ msg: 1, data: { dDate } });
      expect(db.executeRef.mock.calls[0][1]).toMatchObject({ dDate });
    }
  });

  it('a title blank after trimming (spaces, tabs, newlines) or over 200 characters gets 400 before anything is read', async () => {
    const db = editorDb();
    for (const cTitle of ['', '   ', '\t', '\t\t', '\n', ' \r\n\t ', '\u00a0', 'x'.repeat(201), `  ${'x'.repeat(201)}  `,
      undefined, null, 42]) {
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody({ cTitle }), false));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Enter a title of 1 to 200 characters' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a title of 1 to 200 characters (as Postgres counts them) is saved, trimmed', async () => {
    const long = 'x'.repeat(200);
    const calendars = '\u{1F4C5}'.repeat(200); // 200 characters, 400 UTF-16 code units
    for (const [cTitle, saved] of [[`\t ${long} \n`, long], [calendars, calendars], ['A', 'A'], [' Day 1 \t begins ', 'Day 1 \t begins']]) {
      const db = fakeDb();
      await serviceOf(db).saveKeyDate(saveBody({ cTitle }), true);
      expect(db.executeRef.mock.calls[0][1]).toMatchObject({ cTitle: saved });
    }
  });

  it('no case, a key date id that is not a uuid, or a done flag that is not true / false gets 400', async () => {
    const db = editorDb();
    for (const nCaseid of [undefined, null, 'x']) {
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody({ nCaseid }), false));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Choose a case' });
    }
    for (const nKeydateid of ['x', 42, `${KD1}0`, '']) {
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody({ nKeydateid }), false));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Choose a key date' });
    }
    for (const bDone of [undefined, null, 'true', 1]) {
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody({ bDone }), false));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Done must be true or false' });
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('an id of another case gets 404, and the function was asked for this case only', async () => {
    const db = fakeDb();
    const err = await refusal(serviceOf(db).saveKeyDate(saveBody({ nKeydateid: KD_OTHER }), true));
    expect(err).toBeInstanceOf(NotFoundException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Key date not found' });
    // Its update matches "nKeydateid" AND "nCaseid" = this case: no row matched, nothing of the other case changed.
    expect(db.executeRef).toHaveBeenCalledWith('case_keydate_save', expect.objectContaining({ nCaseid: CASE, nKeydateid: KD_OTHER }));
  });

  it('a removed or unknown key date gets 404', async () => {
    const err = await refusal(serviceOf(fakeDb({ keyDates: [] })).saveKeyDate(saveBody({ nKeydateid: KD1 }), true));
    expect(err).toBeInstanceOf(NotFoundException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Key date not found' });
  });

  it('an unknown case gets 404 before the function runs (a super admin passes the case gate for any id)', async () => {
    for (const [opts, isAdmin] of [[{ cases: [] }, true], [{ cases: [], caseAdminOf: [CASE], keysOn: EDITOR_KEYS }, false]] as Array<[FakeDbOptions, boolean]>) {
      const db = fakeDb(opts);
      const err = await refusal(serviceOf(db).saveKeyDate(saveBody(), isAdmin));
      expect(err).toBeInstanceOf(NotFoundException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Case not found' });
      expect(db.rowQuery).toHaveBeenCalledWith(CASE_EXISTS_SQL, [CASE]);
      expect(db.executeRef).not.toHaveBeenCalled();
    }
  });

  it('the database refusing the title or the date gives 400, not 503, with no database text', async () => {
    const refusedByDb: unknown[] = [
      'new row for relation "CaseKeyDate" violates check constraint "CaseKeyDate_cTitle_check"',
      'value too long for type character varying(200)',
      'null value in column "dDate" of relation "CaseKeyDate" violates not-null constraint',
      Object.assign(new Error('check'), { code: '23514' }),
      Object.assign(new Error('too long'), { code: '22001' }),
      Object.assign(new Error('not null'), { code: '23502' }),
    ];
    for (const spError of refusedByDb) {
      const err = await refusal(serviceOf(fakeDb({ spError })).saveKeyDate(saveBody(), true));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Check the date and title' });
    }
  });

  it('any other failure gives 503 \'Try again\' with no database text', async () => {
    const cases: Array<[FakeDbOptions, boolean]> = [
      [{ spFails: true }, true],
      [{ spError: Object.assign(new Error('terminating connection'), { code: '57P01' }) }, true],
      [{ failing: ['caseExists'] }, true],
      [{ caseAdminOf: [CASE], keysOn: EDITOR_KEYS, failing: ['caseAdmin'] }, false],
      [{ caseAdminOf: [CASE], keysOn: EDITOR_KEYS, failing: ['allows'] }, false],
    ];
    for (const [opts, isAdmin] of cases) {
      const err = await refusal(serviceOf(fakeDb(opts)).saveKeyDate(saveBody(), isAdmin));
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(tryAgainBody);
      expect(JSON.stringify(err.getResponse())).not.toContain('connection');
    }
    // An add that answers no row: the function always returns the row it inserted, so this is a failure, not a 404.
    const noRow = fakeDb();
    noRow.executeRef.mockResolvedValueOnce({ success: true, data: [[]] } as never);
    expect(await refusal(serviceOf(noRow).saveKeyDate(saveBody(), true))).toBeInstanceOf(ServiceUnavailableException);
  });
});

describe('CaseOverviewService.removeKeyDate (POST case-overview/keydate/remove)', () => {
  it('super admin removes through case_keydate_remove (the soft remove), with the caller as nMasterid', async () => {
    const db = fakeDb();
    const res = await serviceOf(db).removeKeyDate(removeBody(), true);
    expect(res).toEqual({ msg: 1 });
    expect(spNames(db)).toEqual(['case_keydate_remove']);
    expect(db.executeRef).toHaveBeenCalledWith('case_keydate_remove', { nCaseid: CASE, nKeydateid: KD1, nMasterid: ME });
    expect(db.rowQuery).toHaveBeenCalledWith(CASE_EXISTS_SQL, [CASE]);
    // Never a DELETE: no statement the service sends names one.
    for (const sql of sqlAsked(db)) expect(sql).not.toMatch(/\bDELETE\b|\bTRUNCATE\b/i);
  });

  it('a Case Admin with Edit case details removes; without it 403 and nothing is removed', async () => {
    const allowed = editorDb();
    await expect(serviceOf(allowed).removeKeyDate(removeBody(), false)).resolves.toEqual({ msg: 1 });
    expect(allowed.executeRef).toHaveBeenCalledWith('case_keydate_remove', { nCaseid: CASE, nKeydateid: KD1, nMasterid: ME });

    const db = editorDb({ keysOn: [] });
    const err = await refusal(serviceOf(db).removeKeyDate(removeBody(), false));
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual(editRefused);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a missing, already removed or other case\'s key date gives 404', async () => {
    for (const [opts, nKeydateid] of [[{}, KD_OTHER], [{ keyDates: [] }, KD1], [{}, KD_NEW]] as Array<[FakeDbOptions, string]>) {
      const db = fakeDb(opts);
      const err = await refusal(serviceOf(db).removeKeyDate(removeBody({ nKeydateid }), true));
      expect(err).toBeInstanceOf(NotFoundException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Key date not found' });
      expect(db.executeRef).toHaveBeenCalledWith('case_keydate_remove', { nCaseid: CASE, nKeydateid, nMasterid: ME });
    }
  });

  it('an unknown case gives 404 before the function runs', async () => {
    const db = fakeDb({ cases: [] });
    const err = await refusal(serviceOf(db).removeKeyDate(removeBody(), true));
    expect(err).toBeInstanceOf(NotFoundException);
    expect(err.getResponse()).toEqual({ msg: -1, value: 'Case not found' });
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('no case or no key date id (or one that is not a uuid) gives 400 before anything is read', async () => {
    const db = editorDb();
    for (const nKeydateid of [undefined, null, '', 'x']) {
      const err = await refusal(serviceOf(db).removeKeyDate(removeBody({ nKeydateid }), false));
      expect(err).toBeInstanceOf(BadRequestException);
      expect(err.getResponse()).toEqual({ msg: -1, value: 'Choose a key date' });
    }
    const noCase = await refusal(serviceOf(db).removeKeyDate(removeBody({ nCaseid: null }), false));
    expect(noCase.getResponse()).toEqual({ msg: -1, value: 'Choose a case' });
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a remove the database cannot answer gives 503 \'Try again\'', async () => {
    for (const opts of [{ spFails: true }, { failing: ['caseExists'] }] as FakeDbOptions[]) {
      const err = await refusal(serviceOf(fakeDb(opts)).removeKeyDate(removeBody(), true));
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(tryAgainBody);
    }
  });
});

describe('key dates: nothing is ever deleted', () => {
  it('the service source holds no DELETE, TRUNCATE or ORM delete', () => {
    const source = fs.readFileSync(path.join(__dirname, 'case-overview.service.ts'), 'utf8');
    expect(source).not.toMatch(/\bDELETE\s+FROM\b|\bTRUNCATE\b|\.(delete|remove|destroy)\w*\(/i);
  });
});
