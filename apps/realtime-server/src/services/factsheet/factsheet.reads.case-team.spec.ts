import { Logger, Type } from '@nestjs/common';
import { Caller } from '@app/api-kernel';
import { PgRowQuery, PgSpExecutor } from '@app/platform-cloud';
import { CASE_OBJECTS_ACCESS_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { FACTSHEET_OPS, FACTSHEET_SP, FactsheetOperations, FactsheetRealtimeHttpModule, FactsheetService } from '@app/rt-features/factsheet';
import { ADMIN, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { TranscriptModule } from '../../modules/transcript/transcript.module';

/*
 * Task 26 (C1 reads, audit §3.2): realtime-server factsheet/detail, shared, issues, contacts, tasks, links (the shared
 * FactsheetController, also venue-box relay rows factsheet.*) and factsheet/permissions, factannotation (cloud only)
 * read one FACT by nFSid. Their rule was the fact view rule alone (owner or FMShared recipient), so a recipient who had
 * left the case's team, whose row was switched off or who was never on it still read the FACT. Now TranscriptModule
 * binds a subclass of the shared FactsheetService that runs Task 20 fix round 3 B2's rule first (assertCanReadFactAsTeam:
 * platform admin, ACTIVE member of the FACT's case, or the FACT's owner assigned to a session of that case) and the
 * access limit of that case; then the shared service (its view rule unchanged). A refusal is the route's existing
 * refusal body (detail / permissions: the not-viewable row; lists: [] / three empty cursors), no SP; a failed look-up
 * the failure row. A request the box relays with a person's edge token runs the same rule (as doclink/docdetail, Task 20
 * fix round 3b I1). rt-edge binds its own relay, never this class.
 */

const F_A = 'c0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER; shared with STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B
const F_OWN = 'c0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const F_B = 'c0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER

const FACT_CASE: Record<string, string> = { [F_A]: CASE_A, [F_OWN]: CASE_A, [F_B]: CASE_B };
const FACT_OWNER: Record<string, string> = { [F_A]: MEMBER, [F_OWN]: CASE_ADMIN_B, [F_B]: STRANGER };
const VIEWERS: Record<string, string[]> = {
  [F_A]: [MEMBER, STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B],
  [F_OWN]: [CASE_ADMIN_B, MEMBER],
  [F_B]: [STRANGER],
};
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };

const NOT_VIEWABLE = { msg: -1, value: 'You are not permitted to view this fact' };
const ROW = { nFSid: F_A, cText: 'secret' };
/** Operation, the SP it runs, the refusal body. factsheet/shared's served body passes through the team-scope filter (not under test). */
const READS = [
  ['detail', FACTSHEET_SP.detail, NOT_VIEWABLE],
  ['shared', FACTSHEET_SP.shared, []],
  ['issues', FACTSHEET_SP.issues, []],
  ['contacts', FACTSHEET_SP.contacts, []],
  ['tasks', FACTSHEET_SP.tasks, [[], [], []]],
  ['links', FACTSHEET_SP.links, []],
  ['annotation', FACTSHEET_SP.annotation, []],
] as const;

/** The class realtime-server's TranscriptModule binds to FACTSHEET_OPS. */
function boundOperations(): Type<FactsheetOperations> {
  const imports: any[] = Reflect.getMetadata('imports', TranscriptModule) ?? [];
  const factsheet = imports.find((entry) => entry?.module === FactsheetRealtimeHttpModule);
  const provider = (factsheet?.providers ?? []).find((p: any) => p?.provide === FACTSHEET_OPS);
  if (!provider?.useClass) throw new Error('TranscriptModule binds no FACTSHEET_OPS class');
  return provider.useClass;
}

const caller = (userId: string, family: Caller['family'] = 'cloud-jwt'): Caller =>
  ({ userId, family, isPlatformAdmin: userId === ADMIN, caseScope: family === 'edge-online' ? [CASE_A] : 'membership' });
const ask = (nFSid: string) => ({ nFSid, nMasterid: 'forged-by-client' }) as any;

function build(opts: { noGate?: boolean } = {}) {
  const world = caseObjectWorld({ fact: FACT_CASE });
  let failOwner = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      const [user, nFSid] = params;
      const nCaseid = FACT_CASE[nFSid];
      return { success: true, data: nCaseid ? [{ nCaseid, bOwnerAssigned: FACT_OWNER[nFSid] === user && (ASSIGNED[user] ?? []).includes(nCaseid) }] : [] };
    }
    return world.rowQuery(sql, params);
  });
  const executeRef = jest.fn(async (name: string, params: any): Promise<any> => {
    if (name === 'fact_permissions') {
      const viewers = VIEWERS[params.nFSid];
      return { success: true, data: [viewers ? [{ nFSid: params.nFSid, nUserid: FACT_OWNER[params.nFSid], bCanView: viewers.includes(params.nUserid), bCanEdit: false }] : []] };
    }
    if (name === FACTSHEET_SP.shared) return { success: true, data: [[]] };
    if (name === FACTSHEET_SP.tasks) return { success: true, data: [[ROW], [], []] };
    if ((Object.values(FACTSHEET_SP) as string[]).includes(name)) return { success: true, data: [[ROW]] };
    throw new Error(`unexpected SP ${name}`);
  });
  const db = { rowQuery, executeRef };
  const moduleRef = { get: jest.fn(() => db) };
  const Ops: any = boundOperations();
  const events = { deliver: jest.fn() };
  const ops: FactsheetOperations = new Ops(new PgSpExecutor(db as any), new PgRowQuery(db as any), events, opts.noGate ? undefined : world.gate, moduleRef);
  const spCalls = (sp: string) => executeRef.mock.calls.filter(([name]) => name === sp);
  return { ops, world, rowQuery, executeRef, spCalls, failOwnerNext: () => { failOwner = true; } };
}

const run = (ops: FactsheetOperations, op: string, who: Caller, nFSid: string): Promise<unknown> => (ops as any)[op](who, ask(nFSid));

describe('realtime-server factsheet/* reads: the case team, then the shared fact view rule (Task 26, C1)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('TranscriptModule binds a subclass of the shared FactsheetService (the shared class is unchanged for the box)', () => {
    const Ops = boundOperations();
    expect(Ops).not.toBe(FactsheetService);
    expect(Object.getPrototypeOf(Ops)).toBe(FactsheetService);
  });

  it('built without CaseAccessGateService: a stranger is still refused; an active member gets 503 while the limit is enforced', async () => {
    const b = build({ noGate: true });
    await expect(run(b.ops, 'contacts', caller(STRANGER), F_A)).resolves.toEqual([]);
    await expect(run(b.ops, 'contacts', caller(MEMBER), F_A)).rejects.toMatchObject({ status: 503 });
    expect(b.spCalls(FACTSHEET_SP.contacts)).toEqual([]);
  });

  describe.each(READS)('factsheet %s', (op, sp, refused) => {
    it('serves an active member, after the access limit of the FACT\'s case', async () => {
      const b = build();
      const res = await run(b.ops, op, caller(MEMBER), F_A);
      expect(res).not.toEqual(refused);
      expect(b.spCalls(sp)).toHaveLength(1);
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [MEMBER, [F_A]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it.each([
      ['removed from (or never on) the case team', STRANGER],
      ['whose team row is inactive', INACTIVE],
    ])('a recipient %s gets the refusal body; no SP', async (_why, user) => {
      const b = build();
      await expect(run(b.ops, op, caller(user), F_A)).resolves.toEqual(refused);
      expect(b.spCalls(sp)).toEqual([]);
    });

    it('the same for a request the venue box relays with the person\'s edge token', async () => {
      const b = build();
      await expect(run(b.ops, op, caller(STRANGER, 'edge-online'), F_A)).resolves.toEqual(refused);
      expect(b.spCalls(sp)).toEqual([]);
    });

    it('serves the FACT\'s owner assigned to a session of its case (no team row), after the access limit', async () => {
      const b = build();
      await run(b.ops, op, caller(CASE_ADMIN_B), F_OWN);
      expect(b.spCalls(sp)).toHaveLength(1);
      expect(b.rowQuery).toHaveBeenCalledWith(FACT_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, F_OWN]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an assignment-only recipient who is NOT the owner; no SP', async () => {
      const b = build();
      await expect(run(b.ops, op, caller(CASE_ADMIN_B), F_A)).resolves.toEqual(refused);
      expect(b.spCalls(sp)).toEqual([]);
    });

    it('serves a platform admin the view rule allows, on no team; the access limit not asked', async () => {
      const b = build();
      await run(b.ops, op, caller(ADMIN), F_A);
      expect(b.spCalls(sp)).toHaveLength(1);
      expect(b.world.gate.check).not.toHaveBeenCalled();
    });

    it('an ended member gets 403 case_access_ended with the switch on (no SP), and is served with it off', async () => {
      const b = build();
      await expect(run(b.ops, op, caller(ENDED), F_A)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      expect(b.spCalls(sp)).toEqual([]);
      process.env.CASE_ACCESS_ENFORCE = 'false';
      await run(b.ops, op, caller(ENDED), F_A);
      expect(b.spCalls(sp)).toHaveLength(1);
    });

    it('uses the verified caller, never the nMasterid the request carries', async () => {
      const b = build();
      await run(b.ops, op, caller(STRANGER), F_A);
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.fact, [STRANGER, [F_A]]);
      expect(b.rowQuery.mock.calls.some(([, p]) => p?.[0] === 'forged-by-client')).toBe(false);
    });

    it('a failed case or owner look-up serves nothing: the failure row, no SP', async () => {
      const b = build();
      b.world.failNext();
      await expect(run(b.ops, op, caller(MEMBER), F_A)).resolves.toMatchObject({ msg: -1, value: 'Fetch failed' });
      b.failOwnerNext();
      await expect(run(b.ops, op, caller(CASE_ADMIN_B), F_OWN)).resolves.toMatchObject({ msg: -1, value: 'Fetch failed' });
      expect(b.spCalls(sp)).toEqual([]);
    });
  });

  describe('factsheet/permissions (the et_fact_permissions row names the owner)', () => {
    it('a removed recipient gets the not-viewable row, an active member the row', async () => {
      const b = build();
      await expect(b.ops.permissions(caller(STRANGER), ask(F_A))).resolves.toEqual(NOT_VIEWABLE);
      await expect(b.ops.permissions(caller(MEMBER), ask(F_A))).resolves.toMatchObject({ nFSid: F_A, bCanView: true });
      await expect(b.ops.permissions(caller(ENDED), ask(F_A))).rejects.toMatchObject({ status: 403 });
    });
  });
});
