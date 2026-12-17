import { Logger, Type } from '@nestjs/common';
import { Caller } from '@app/api-kernel';
import { PgRowQuery, PgSpExecutor } from '@app/platform-cloud';
import { CASE_OBJECTS_ACCESS_SQL, DOCLINK_OWNER_SESSION_ASSIGNED_SQL, DOCLINK_VIEW_SQL } from '@app/permissions';
import { DOCLINK_OPS, DocLinkHttpModule, DocLinkOperations, DocLinkService, DocLinkWrites } from '@app/rt-features/doclink';
import { ADMIN, CASE_A, CASE_ADMIN_B, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { TranscriptModule } from '../../modules/transcript/transcript.module';

/*
 * Task 20 fix round 3 (B2; owner 2026-12-05 "Yes, same rule"): realtime-server GET doclink/docdetail (many DocLinks:
 * their text, targets and share rows) and GET doclink/docshared (one DocLink's share list). Both are the shared
 * DocLinkService, whose rule is the DocLink view rule alone (owner or DMShared recipient), so a recipient who had left
 * the case's team, whose row was switched off or who was never on it still read them. Now, after the view rule, each
 * DocLink needs a platform admin, an ACTIVE member of its case, or its OWNER assigned to a session of that case (fix
 * round 2's own-work exception, over DocMaster."nUserid"), and the access limit of that case runs. A DocLink that fails
 * is dropped as the view rule drops one: none left is the route's empty answer ([[], [], []] / []), no SP; a failed
 * look-up the route's failure row.
 * rt-edge is untouched: the class is bound only in realtime-server's TranscriptModule (the box binds its relay). A
 * docdetail the venue box relays with a person's edge token (Caller family 'edge-online') runs the same rule as the
 * browser route (fix round 3b, I1). docshared is cloud only (not a relay row): the rule applies to every caller.
 * The class under test is the one the module really binds (read from TranscriptModule's metadata).
 */

const DL_A = 'b0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER; shared with STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B
const DL_OWN = 'b0000000-0000-4000-8000-0000000000a2'; // CASE_A, owner CASE_ADMIN_B (no CASE_A row, assigned in CASE_A)
const DL_B = 'b0000000-0000-4000-8000-0000000000b1'; // CASE_B, owner STRANGER; shared with MEMBER

const DOC_CASE: Record<string, string> = { [DL_A]: CASE_A, [DL_OWN]: CASE_A, [DL_B]: CASE_B };
const OWNER: Record<string, string> = { [DL_A]: MEMBER, [DL_OWN]: CASE_ADMIN_B, [DL_B]: STRANGER };
const AUDIENCE: Record<string, string[]> = {
  [DL_A]: [MEMBER, STRANGER, INACTIVE, ADMIN, ENDED, CASE_ADMIN_B],
  [DL_OWN]: [CASE_ADMIN_B, MEMBER],
  [DL_B]: [STRANGER, MEMBER],
};
const ASSIGNED: Record<string, string[]> = { [CASE_ADMIN_B]: [CASE_A] };

const DETAIL = [[{ nDocid: DL_A, jOText: 'secret text' }], [{ nDocid: DL_A, cFilename: 'secret.pdf' }], [{ nUserid: MEMBER }]];
const SHARED = [{ nUserid: STRANGER }, { nUserid: INACTIVE }];
const NONE = [[], [], []];
const FETCH_FAILED = { msg: -1, value: 'Fetch failed' };

/** The class realtime-server's TranscriptModule binds to DOCLINK_OPS (the shared DocLinkHttpModule registration). */
function boundOperations(): Type<DocLinkOperations> {
  const imports: any[] = Reflect.getMetadata('imports', TranscriptModule) ?? [];
  const docLink = imports.find((entry) => entry?.module === DocLinkHttpModule);
  const provider = (docLink?.providers ?? []).find((p: any) => p?.provide === DOCLINK_OPS);
  if (!provider?.useClass) throw new Error('TranscriptModule binds no DOCLINK_OPS class');
  return provider.useClass;
}

const caller = (userId: string, family: Caller['family'] = 'cloud-jwt'): Caller =>
  ({ userId, family, isPlatformAdmin: userId === ADMIN, caseScope: family === 'edge-online' ? [CASE_A] : 'membership' });
const ask = (...ids: string[]) => ({ jDocids: JSON.stringify(ids), nMasterid: 'forged-by-client' });
const one = (nDocid: string) => ({ nDocid, nMasterid: 'forged-by-client' }) as any;

function build(opts: { noGate?: boolean } = {}) {
  const world = caseObjectWorld({ docLink: DOC_CASE });
  let failOwner = false;
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === DOCLINK_VIEW_SQL) {
      const [ids, user] = params as [string[], string];
      return { success: true, data: ids.filter((id) => AUDIENCE[id]?.includes(user)).map((nDocid) => ({ nDocid })) };
    }
    if (sql === DOCLINK_OWNER_SESSION_ASSIGNED_SQL) {
      if (failOwner) { failOwner = false; throw new Error('connect ECONNREFUSED 10.0.0.9:5432 select * from secret_table'); }
      const [user, ids] = params as [string, string[]];
      return {
        success: true,
        data: ids.filter((id) => DOC_CASE[id]).map((id) => ({
          nRefid: id, nCaseid: DOC_CASE[id], bOwnerAssigned: OWNER[id] === user && (ASSIGNED[user] ?? []).includes(DOC_CASE[id]),
        })),
      };
    }
    return world.rowQuery(sql, params);
  });
  const executeRef = jest.fn(async (name: string) => {
    if (name === 'doc_detail') return { success: true, data: DETAIL };
    if (name === 'doc_get_shared') return { success: true, data: [SHARED] };
    throw new Error(`unexpected SP ${name}`);
  });
  const db = { rowQuery, executeRef };
  const writes: DocLinkWrites = { insert: jest.fn(), remove: jest.fn() };
  const moduleRef = { get: jest.fn(() => db) };
  const Ops: any = boundOperations();
  const ops: DocLinkOperations = new Ops(new PgSpExecutor(db as any), new PgRowQuery(db as any), writes, opts.noGate ? undefined : world.gate, moduleRef);
  const detailIds = () => executeRef.mock.calls.filter(([name]) => name === 'doc_detail').map(([, p]: any[]) => JSON.parse(p.jDocids));
  const sharedCalls = () => executeRef.mock.calls.filter(([name]) => name === 'doc_get_shared');
  return { ops, world, rowQuery, executeRef, detailIds, sharedCalls, failOwnerNext: () => { failOwner = true; } };
}

describe('realtime-server doclink/docdetail and doclink/docshared: the DocLink view rule, then the case team (Task 20 fix round 3, B2)', () => {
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

  it('TranscriptModule binds a subclass of the shared DocLinkService (the shared class itself is unchanged for the box)', () => {
    const Ops = boundOperations();
    expect(Ops).not.toBe(DocLinkService);
    expect(Object.getPrototypeOf(Ops)).toBe(DocLinkService);
  });

  // The gate is @Optional() so a module without the global CaseAccessModule still builds (transcript.production-wiring
  // .spec.ts builds TranscriptModule alone). Without it the team rule still runs and the limit fails closed.
  it('built without CaseAccessGateService: a stranger\'s ids are still dropped; an active member is refused 503 while the limit is enforced, never served', async () => {
    const b = build({ noGate: true });
    await expect(b.ops.detail(caller(STRANGER), ask(DL_A))).resolves.toEqual(NONE);
    await expect(b.ops.detail(caller(MEMBER), ask(DL_A))).rejects.toMatchObject({ status: 503 });
    await expect(b.ops.shared(caller(MEMBER), one(DL_A))).rejects.toMatchObject({ status: 503 });
    expect(b.detailIds()).toEqual([]);
    expect(b.sharedCalls()).toEqual([]);
  });

  describe('GET doclink/docdetail (many ids: refused ones are dropped)', () => {
    it('serves an active member the same rows as before, after the access limit of the DocLinks\' case', async () => {
      const b = build();
      await expect(b.ops.detail(caller(MEMBER), ask(DL_A))).resolves.toEqual(DETAIL);
      expect(b.detailIds()).toEqual([[DL_A]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it.each([
      ['removed from (or never on) the case team', STRANGER],
      ['whose team row is inactive', INACTIVE],
    ])('a recipient %s gets the empty cursors; et_doc_detail never runs', async (_why, user) => {
      const b = build();
      await expect(b.ops.detail(caller(user), ask(DL_A))).resolves.toEqual(NONE);
      expect(b.executeRef).not.toHaveBeenCalled();
    });

    it('serves the DocLink\'s OWNER assigned to a session of its case (no team row), after the access limit of that case', async () => {
      const b = build();
      await expect(b.ops.detail(caller(CASE_ADMIN_B), ask(DL_OWN))).resolves.toEqual(DETAIL);
      expect(b.rowQuery).toHaveBeenCalledWith(DOCLINK_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [DL_OWN]]);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('drops the DocLinks an assignment-only recipient does NOT own; keeps the one they own', async () => {
      const b = build();
      await expect(b.ops.detail(caller(CASE_ADMIN_B), ask(DL_A, DL_OWN))).resolves.toEqual(DETAIL);
      expect(b.detailIds()).toEqual([[DL_OWN]]);
      const c = build();
      await expect(c.ops.detail(caller(CASE_ADMIN_B), ask(DL_A))).resolves.toEqual(NONE);
      expect(c.executeRef).not.toHaveBeenCalled();
    });

    it('a mixed list keeps only the DocLinks of the member\'s own case, in order', async () => {
      const b = build();
      await expect(b.ops.detail(caller(MEMBER), ask(DL_B, DL_A, DL_OWN))).resolves.toEqual(DETAIL);
      expect(b.detailIds()).toEqual([[DL_A, DL_OWN]]);
    });

    it('serves a platform admin the view rule allows, on no team; the access limit not asked', async () => {
      const b = build();
      await expect(b.ops.detail(caller(ADMIN), ask(DL_A))).resolves.toEqual(DETAIL);
      expect(b.world.gate.check).not.toHaveBeenCalled();
    });

    it('an ended member gets the access-limit 403 case_access_ended; et_doc_detail never runs', async () => {
      const b = build();
      await expect(b.ops.detail(caller(ENDED), ask(DL_A))).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
      expect(b.executeRef).not.toHaveBeenCalled();
    });

    it('uses the verified caller, never the nMasterid the query carries', async () => {
      const b = build();
      await expect(b.ops.detail(caller(STRANGER), ask(DL_A))).resolves.toEqual(NONE);
      expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.docLink, [STRANGER, [DL_A]]);
      expect(b.rowQuery.mock.calls.some(([, p]) => JSON.stringify(p).includes('forged-by-client'))).toBe(false);
    });

    it('a failed case or owner look-up serves nothing: the failure row, no database text, no SP', async () => {
      const b = build();
      b.world.failNext();
      const res = await b.ops.detail(caller(MEMBER), ask(DL_A));
      expect(res).toEqual(FETCH_FAILED);
      expect(JSON.stringify(res)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
      const c = build();
      c.failOwnerNext();
      await expect(c.ops.detail(caller(CASE_ADMIN_B), ask(DL_OWN))).resolves.toEqual(FETCH_FAILED);
      expect(b.executeRef).not.toHaveBeenCalled();
      expect(c.executeRef).not.toHaveBeenCalled();
    });

    // Task 20 fix round 3b (I1): a docdetail the venue box relays with a person's edge token (Caller family
    // 'edge-online') runs the same team rule and own-work exception as the browser route. Before, it kept the view rule
    // alone, so a session-assigned recipient who is not the owner and has no active team row read the DocLink through
    // the box while the browser refused them (F2's standing check counts any session assignment as standing).
    describe('relayed by the venue box (edge-online caller): the same rule as the browser route', () => {
      it('an assigned recipient who is NOT the owner and has no active team row in the case is refused: the empty cursors, no SP', async () => {
        const b = build();
        await expect(b.ops.detail(caller(CASE_ADMIN_B, 'edge-online'), ask(DL_A))).resolves.toEqual(NONE);
        expect(b.rowQuery).toHaveBeenCalledWith(CASE_OBJECTS_ACCESS_SQL.docLink, [CASE_ADMIN_B, [DL_A]]);
        expect(b.rowQuery).toHaveBeenCalledWith(DOCLINK_OWNER_SESSION_ASSIGNED_SQL, [CASE_ADMIN_B, [DL_A]]);
        expect(b.executeRef).not.toHaveBeenCalled();
      });

      it('the same person, browser and box, gets the same answer', async () => {
        const browser = build();
        const box = build();
        const viaBrowser = await browser.ops.detail(caller(CASE_ADMIN_B), ask(DL_A, DL_OWN));
        const viaBox = await box.ops.detail(caller(CASE_ADMIN_B, 'edge-online'), ask(DL_A, DL_OWN));
        expect(viaBox).toEqual(viaBrowser);
        expect(box.detailIds()).toEqual(browser.detailIds());
        expect(box.detailIds()).toEqual([[DL_OWN]]);
      });

      it('an assigned OWNER (no team row) is served, after the access limit of the DocLink\'s case', async () => {
        const b = build();
        await expect(b.ops.detail(caller(CASE_ADMIN_B, 'edge-online'), ask(DL_OWN))).resolves.toEqual(DETAIL);
        expect(b.detailIds()).toEqual([[DL_OWN]]);
        expect(b.world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN_B, isAdmin: false }, [{ nCaseid: CASE_A }]);
      });

      it('an active member is served the same rows as before, after the access limit', async () => {
        const b = build();
        await expect(b.ops.detail(caller(MEMBER, 'edge-online'), ask(DL_A))).resolves.toEqual(DETAIL);
        expect(b.detailIds()).toEqual([[DL_A]]);
        expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
      });

      it.each([
        ['removed from (or never on) the case team', STRANGER],
        ['whose team row is inactive', INACTIVE],
      ])('a recipient %s is refused through the box as in the browser', async (_why, user) => {
        const b = build();
        await expect(b.ops.detail(caller(user, 'edge-online'), ask(DL_A))).resolves.toEqual(NONE);
        expect(b.executeRef).not.toHaveBeenCalled();
      });

      it('an ended member gets the access-limit 403 through the box; a failed look-up the failure row; neither runs the SP', async () => {
        const b = build();
        await expect(b.ops.detail(caller(ENDED, 'edge-online'), ask(DL_A))).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended' } });
        b.world.failNext();
        await expect(b.ops.detail(caller(MEMBER, 'edge-online'), ask(DL_A))).resolves.toEqual(FETCH_FAILED);
        expect(b.executeRef).not.toHaveBeenCalled();
      });
    });

    it('keeps the answers that need no look-up: a bad jDocids is the failure row; no matching id is the empty cursors', async () => {
      const b = build();
      await expect(b.ops.detail(caller(MEMBER), { jDocids: 'not json' } as any)).resolves.toEqual(FETCH_FAILED);
      await expect(b.ops.detail(caller(MEMBER), { jDocids: '["x"]' } as any)).resolves.toEqual(NONE);
      expect(b.rowQuery).not.toHaveBeenCalled();
      expect(b.executeRef).not.toHaveBeenCalled();
    });
  });

  describe('GET doclink/docshared (one id: a refusal is the empty list)', () => {
    it('serves an active member the same share list as before, after the access limit', async () => {
      const b = build();
      await expect(b.ops.shared(caller(MEMBER), one(DL_A))).resolves.toEqual(SHARED);
      expect(b.world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it.each([
      ['removed from (or never on) the case team', STRANGER],
      ['whose team row is inactive', INACTIVE],
      ['assigned to a session but not the owner', CASE_ADMIN_B],
    ])('a recipient %s gets []; et_doc_get_shared never runs', async (_why, user) => {
      const b = build();
      await expect(b.ops.shared(caller(user), one(DL_A))).resolves.toEqual([]);
      expect(b.sharedCalls()).toEqual([]);
    });

    it('serves the owner assigned to a session of the DocLink\'s case, and a platform admin the view rule allows', async () => {
      const b = build();
      await expect(b.ops.shared(caller(CASE_ADMIN_B), one(DL_OWN))).resolves.toEqual(SHARED);
      await expect(b.ops.shared(caller(ADMIN), one(DL_A))).resolves.toEqual(SHARED);
    });

    it('an ended member gets the access-limit 403; a failed look-up the failure row; neither runs the SP', async () => {
      const b = build();
      await expect(b.ops.shared(caller(ENDED), one(DL_A))).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended' } });
      b.world.failNext();
      await expect(b.ops.shared(caller(MEMBER), one(DL_A))).resolves.toEqual(FETCH_FAILED);
      expect(b.sharedCalls()).toEqual([]);
    });

    it('applies to every caller family (docshared is not a venue-box relay row)', async () => {
      const b = build();
      await expect(b.ops.shared(caller(STRANGER, 'edge-online'), one(DL_A))).resolves.toEqual([]);
      expect(b.sharedCalls()).toEqual([]);
    });
  });
});
