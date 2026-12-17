import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';
import { CALLER_TEAMS_SQL } from '@app/permissions';
import { CaseEditMiddleware, CaseViewMiddleware, EDIT_CASE_DETAILS, VIEW_CASE, caseAllows } from '../../modules/case/case-card.middleware';
import { CASE_ACCESS_ENDED_SQL, CASE_ADMIN_ROW_SQL, CASE_ALLOWS_SQL, CaseOverviewService } from './case-overview.service';

/*
 * Task 5 fix round 1 (review finding, Important). CaseOverviewService reads the Case Admin role and et_my_case_allows
 * itself (CASE_ADMIN_ROW_SQL, CASE_ALLOWS_SQL) so that a failed read is a 503, not a 403 (Task 2 review N2). Those two
 * statements are copies of access rules owned by the shared isCaseAdmin() and caseAllows(), and the Case Admin rule
 * has changed before (Task 30 R1 added "cStatus" = 'A'). This spec runs the REAL shared functions, and the real
 * CaseEditMiddleware (POST case/casebuilder, whose rights key dates must match: D2 ruling), against a recording
 * database. It fails as soon as either shared query, its parameter order, or the edit rule differs from the service.
 * Only white space and the case of unquoted words (SQL keywords; Postgres folds unquoted names to lower case anyway)
 * are ignored: quoted identifiers, literals, casts, operators and parameter numbers must match exactly.
 */
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';

/** Collapses white space and upper-cases every word outside double-quoted names and single-quoted literals. */
function normaliseSql(sql: string): string {
  return sql
    .split(/("(?:[^"]|"")*"|'(?:[^']|'')*')/)
    .map((part, i) => (i % 2 === 1 ? part : part.replace(/\s+/g, ' ').toUpperCase()))
    .join('')
    .trim();
}

interface Call { sql: string; params: unknown[] }
interface Answer { role: boolean; keys: string[] }

/**
 * A DbService that records every rowQuery. It answers the role read and the allows read by their (normalised) SQL, so a
 * shared query that drifts gets "unexpected SQL" and the decision comparisons below fail too.
 */
function recordingDb(answer: Answer) {
  const calls: Call[] = [];
  const rowQuery = jest.fn(async (sql: string, params: unknown[]) => {
    calls.push({ sql, params: [...params] });
    if (normaliseSql(sql) === normaliseSql(CASE_ADMIN_ROW_SQL)) return { success: true, data: answer.role ? [{ '?column?': 1 }] : [] };
    if (normaliseSql(sql) === normaliseSql(CASE_ALLOWS_SQL)) return { success: true, data: [{ ok: answer.keys.includes(params[2] as string) }] };
    return { success: false, error: `unexpected SQL ${sql}` };
  });
  return { db: { rowQuery } as never, calls };
}

const comparable = (calls: Call[]) => calls.map((c) => ({ sql: normaliseSql(c.sql), params: c.params }));

/** POST case/casebuilder's own decision for a Case Admin edit (permission 'E'), and the reads it made. */
async function caseEditDecision(answer: Answer): Promise<{ allowed: boolean; calls: Call[] }> {
  const { db, calls } = recordingDb(answer);
  const res = { status: jest.fn().mockReturnThis(), json: jest.fn().mockReturnThis() };
  const next = jest.fn();
  await new CaseEditMiddleware(db).use({ body: { permission: 'E', nCaseid: CASE, nMasterid: USER } } as never, res as never, next);
  return { allowed: next.mock.calls.length === 1, calls };
}

/** canEditKeyDates's decision for a person who is not a super admin, and the reads it made. */
async function keyDateEditDecision(answer: Answer): Promise<{ allowed: boolean; calls: Call[] }> {
  const { db, calls } = recordingDb(answer);
  return { allowed: await new CaseOverviewService(db).canEditKeyDates(CASE, USER, false), calls };
}

describe('normaliseSql (the comparison the parity checks use)', () => {
  it('ignores white space and the case of unquoted words only', () => {
    expect(normaliseSql('select 1\n  from "TeamRelation" where "cStatus" = \'A\'')).toBe(normaliseSql('SELECT 1 FROM "TeamRelation" WHERE "cStatus" = \'A\''));
    expect(normaliseSql('SELECT "cStatus"')).not.toBe(normaliseSql('SELECT "cstatus"'));
    expect(normaliseSql("WHERE x = 'A'")).not.toBe(normaliseSql("WHERE x = 'a'"));
    expect(normaliseSql("WHERE x = 'A  B'")).not.toBe(normaliseSql("WHERE x = 'A B'"));
    expect(normaliseSql('$1::uuid')).not.toBe(normaliseSql('$1'));
    expect(normaliseSql('"nUserid" = $2')).not.toBe(normaliseSql('"nUserid" = $3'));
  });
});

describe('CaseOverviewService SQL copies match the shared access rules (Task 5 fix round 1)', () => {
  it('isCaseAdmin() sends exactly CASE_ADMIN_ROW_SQL, with (case, user, Case Admin role)', async () => {
    const { db, calls } = recordingDb({ role: true, keys: [] });
    await expect(isCaseAdmin(db, CASE, USER)).resolves.toBe(true);
    expect(calls).toHaveLength(1);
    expect(normaliseSql(calls[0].sql)).toBe(normaliseSql(CASE_ADMIN_ROW_SQL));
    expect(calls[0].params).toEqual([CASE, USER, CASE_ADMIN_ROLE_ID]);
  });

  it('caseAllows() sends exactly CASE_ALLOWS_SQL, with (case, user, key)', async () => {
    const { db, calls } = recordingDb({ role: false, keys: [EDIT_CASE_DETAILS] });
    await expect(caseAllows(db, CASE, USER, EDIT_CASE_DETAILS)).resolves.toBe(true);
    expect(calls).toHaveLength(1);
    expect(normaliseSql(calls[0].sql)).toBe(normaliseSql(CASE_ALLOWS_SQL));
    expect(calls[0].params).toEqual([CASE, USER, EDIT_CASE_DETAILS]);
  });

  it('the service sends those reads with the same parameters, in the same order as the shared functions', async () => {
    const shared = recordingDb({ role: true, keys: [EDIT_CASE_DETAILS, VIEW_CASE] });
    await isCaseAdmin(shared.db, CASE, USER);
    await caseAllows(shared.db, CASE, USER, EDIT_CASE_DETAILS);
    await caseAllows(shared.db, CASE, USER, VIEW_CASE);

    const service = recordingDb({ role: true, keys: [EDIT_CASE_DETAILS, VIEW_CASE] });
    await expect(new CaseOverviewService(service.db).canEditKeyDates(CASE, USER, false)).resolves.toBe(true);
    expect(comparable(service.calls)).toEqual(comparable(shared.calls));
  });
});

describe('canEditKeyDates has the rights of editing the case details (D2 ruling, CaseEditMiddleware)', () => {
  // Every combination of the role and the two keys (and two keys that are not these). Failed reads are left out on
  // purpose: there the service answers 503 (N2) where the middleware answers 403.
  const keySets = [[], [EDIT_CASE_DETAILS], [VIEW_CASE], [EDIT_CASE_DETAILS, VIEW_CASE], ['case.edit_case', 'case.view']];
  for (const role of [true, false]) {
    for (const keys of keySets) {
      it(`role ${role ? 'on' : 'off'}, keys [${keys.join(', ')}]: same decision, same reads in the same order`, async () => {
        const middleware = await caseEditDecision({ role, keys });
        const service = await keyDateEditDecision({ role, keys });
        expect(service.allowed).toBe(middleware.allowed);
        expect(comparable(service.calls)).toEqual(comparable(middleware.calls));
      });
    }
  }

  it('allows only a Case Admin with both Edit case details and View case on', async () => {
    expect((await keyDateEditDecision({ role: true, keys: [EDIT_CASE_DETAILS, VIEW_CASE] })).allowed).toBe(true);
    expect((await keyDateEditDecision({ role: true, keys: [EDIT_CASE_DETAILS] })).allowed).toBe(false);
    expect((await keyDateEditDecision({ role: false, keys: [EDIT_CASE_DETAILS, VIEW_CASE] })).allowed).toBe(false);
  });
});

/*
 * Final review FI1: the Overview reads (summary, changes, key dates) need View case for a Case Admin, as the case read
 * next to them on the board does (GET case/casedetail behind CaseViewMiddleware). The refusal must be that
 * middleware's own 403 body, so the app shows the same "no permission to view" state for both.
 */
describe('Overview reads refuse like CaseViewMiddleware (final review FI1)', () => {
  /** CaseViewMiddleware's decision and body for a Case Admin read of the case (not a super admin). */
  async function viewMiddleware(answer: Answer): Promise<{ allowed: boolean; body: unknown }> {
    const { db } = recordingDb(answer);
    const res = { status: jest.fn().mockReturnThis(), json: jest.fn().mockReturnThis() };
    const next = jest.fn();
    await new CaseViewMiddleware(db).use({ query: { nCaseid: CASE, nMasterid: USER } } as never, res as never, next);
    return { allowed: next.mock.calls.length === 1, body: res.json.mock.calls[0]?.[0] };
  }
  /** scopeOf's decision and thrown body for the same person whose access has not ended. */
  async function overviewScope(answer: Answer): Promise<{ allowed: boolean; body: unknown }> {
    const rowQuery = jest.fn(async (sql: string, params: unknown[]) => {
      if (sql === CASE_ACCESS_ENDED_SQL) return { success: true, data: [{ bEnded: false }] };
      if (sql === CALLER_TEAMS_SQL) return { success: true, data: [] };
      return (recordingDb(answer).db as { rowQuery: (s: string, p: unknown[]) => Promise<unknown> }).rowQuery(sql, params);
    });
    try {
      await new CaseOverviewService({ rowQuery } as never).scopeOf(CASE, USER, false);
      return { allowed: true, body: undefined };
    } catch (e) {
      return { allowed: false, body: (e as { getResponse(): unknown }).getResponse() };
    }
  }

  it('a Case Admin with View case off: both refuse, with the same body', async () => {
    for (const keys of [[], [EDIT_CASE_DETAILS]]) {
      const mw = await viewMiddleware({ role: true, keys });
      const ov = await overviewScope({ role: true, keys });
      expect(mw.allowed).toBe(false);
      expect(ov.allowed).toBe(false);
      expect(ov.body).toEqual(mw.body);
    }
  });

  it('a Case Admin with View case on: both let them in', async () => {
    for (const keys of [[VIEW_CASE], [EDIT_CASE_DETAILS, VIEW_CASE]]) {
      expect((await viewMiddleware({ role: true, keys })).allowed).toBe(true);
      expect((await overviewScope({ role: true, keys })).allowed).toBe(true);
    }
  });

  it('not a Case Admin: both refuse (the Overview with its own Case Admin body)', async () => {
    expect((await viewMiddleware({ role: false, keys: [VIEW_CASE] })).allowed).toBe(false);
    expect((await overviewScope({ role: false, keys: [VIEW_CASE] })).allowed).toBe(false);
  });
});
