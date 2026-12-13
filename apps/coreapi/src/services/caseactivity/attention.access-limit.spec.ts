import { ForbiddenException, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { draftRecoveryRecordKey } from '@app/global/db/redis-db/draft-recovery-keys';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access';
import { CaseactivityService } from './caseactivity.service';
import { ATTENTION_ACCESS, ATTENTION_LIST, ATTENTION_RECOVERY_DOCUMENT_ACCESS, ATTENTION_SUMMARY } from './attention-documents.query';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { DraftRecoveryService } from '../draft-recovery/draft-recovery.service';

/*
 * Task 26, class A (audit §4): the four routes behind ATTENTION_ACCESS (caseactivity/attention-summary,
 * caseactivity/attention-documents, POST and GET draft-recovery/keys) already require an active member or a platform
 * admin of the case; they now also run the access limit of that case (assertCaseAccessLimit), which refuses an ENDED
 * member with the interceptor's 403 case_access_ended while CASE_ACCESS_ENFORCE is on and is inert while it is off. The
 * draft-recovery routes carry the case inside the body / the stored key (`caseId`, not a CASE_REF_KEYS key), so the
 * interceptor never saw it. ATTENTION_ACCESS itself is unchanged.
 */

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const DOC = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const MEMBER = '11111111-1111-4111-8111-111111111111';
const ENDED = '44444444-4444-4444-8444-444444444444';
const ADMIN = '22222222-2222-4222-8222-222222222222';
const STRANGER = '33333333-3333-4333-8333-333333333333';
const HASH = 'a'.repeat(64);

/** Who passes ATTENTION_ACCESS (admin or active member) and who is ended (et_case_access_ended). */
const ALLOWED = new Set([MEMBER, ENDED, ADMIN]);

function world() {
  const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
    if (sql === ATTENTION_ACCESS) return { success: true, data: [{ allowed: ALLOWED.has(params[1]) }] };
    if (sql === CASE_ACCESS_ADMIN_SQL) return { success: true, data: [{ bAdmin: params[0] === ADMIN }] };
    if (sql === ATTENTION_RECOVERY_DOCUMENT_ACCESS) return { success: true, data: [{ allowed: true }] };
    if (sql === ATTENTION_SUMMARY) return { success: true, data: [{ documentsAddedToday: 1, documentsUpdatedYesterday: 0 }] };
    if (sql === ATTENTION_LIST) return { success: true, data: [{ total: 0, rows: [] }] };
    // Activity card D1: View case activity is on here (its own spec: caseactivity.activity-card.spec.ts).
    if (sql === ACTIVE_MEMBER_SQL || sql === CASE_KEY_SQL) return { success: true, data: [{ ok: true }] };
    return { success: false, error: 'unexpected SQL' };
  });
  const gate = {
    check: jest.fn(async (caller: any, sources: any[]) =>
      (caller?.userId === ENDED ? { kind: 'ended', nCaseid: sources[0]?.nCaseid } : { kind: 'pass' })),
  };
  return { rowQuery, gate, data: () => rowQuery.mock.calls.filter(([s]) => s === ATTENTION_SUMMARY || s === ATTENTION_LIST) };
}

const summaryQuery = (user: string) => ({ nCaseid: CASE, nMasterid: user, day: '2026-09-15', timeZone: 'UTC' });
const listQuery = (user: string) => ({ nCaseid: CASE, nMasterid: user, kind: 'updated', from: '2026-09-14T00:00:00Z', to: '2026-09-15T00:00:00Z', asOf: '2026-09-15T00:00:00Z' });

function attention(w: ReturnType<typeof world>, withGate = true): CaseactivityService {
  const service = Object.create(CaseactivityService.prototype);
  Object.assign(service, { db: { rowQuery: w.rowQuery }, ...(withGate ? { gate: w.gate } : {}) });
  return service;
}

function recovery(w: ReturnType<typeof world>, withGate = true) {
  const records = new Map<string, string>();
  const redis: any = {
    getDraftRecoveryEpoch: jest.fn(async () => '0'),
    getValue: jest.fn(async (k: string) => records.get(k) ?? null),
    putDraftRecoveryIfEpoch: jest.fn(async (user: string, _b: string, _h: string, id: string, _e: string, v: string) => { records.set(draftRecoveryRecordKey(user, id), v); return true; }),
    getDraftRecoveryIfEpoch: jest.fn(async (user: string, _b: string, _h: string, id: string) => records.get(draftRecoveryRecordKey(user, id)) ?? null),
  };
  const config = { get: jest.fn(() => Buffer.alloc(32, 7).toString('base64')) } as unknown as ConfigService;
  const service = new DraftRecoveryService({ rowQuery: w.rowQuery } as any, redis, config, withGate ? (w.gate as any) : undefined);
  return { service, records };
}

const source = { caseId: CASE, sourceKind: 'pdf' as const, sourceId: DOC };

describe('Task 26 class A: ATTENTION_ACCESS routes run the access limit', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  beforeEach(() => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  describe('caseactivity/attention-summary and attention-documents', () => {
    it('refuse an ended member with 403 case_access_ended, before any document query (switch on)', async () => {
      const w = world();
      await expect(attention(w).attentionSummary(summaryQuery(ENDED))).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended', nCaseid: CASE }) });
      await expect(attention(w).attentionDocuments(listQuery(ENDED))).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      expect(w.data()).toEqual([]);
      expect(w.gate.check).toHaveBeenCalledWith({ userId: ENDED, isAdmin: false }, [{ nCaseid: CASE }]);
    });

    it('serve the ended member while the switch is off (membership still decides)', async () => {
      process.env.CASE_ACCESS_ENFORCE = 'false';
      const w = world();
      await expect(attention(w).attentionSummary(summaryQuery(ENDED))).resolves.toMatchObject({ documentsAddedToday: 1 });
      await expect(attention(w).attentionDocuments(listQuery(ENDED))).resolves.toMatchObject({ total: 0 });
      expect(w.gate.check).not.toHaveBeenCalled();
      await expect(attention(w).attentionSummary(summaryQuery(STRANGER))).rejects.toThrow(ForbiddenException);
    });

    it('serve an active member and a platform admin as before (admin: no gate call)', async () => {
      const w = world();
      await expect(attention(w).attentionSummary(summaryQuery(MEMBER))).resolves.toMatchObject({ documentsAddedToday: 1 });
      await expect(attention(w).attentionDocuments(listQuery(ADMIN))).resolves.toMatchObject({ total: 0 });
      expect(w.gate.check).toHaveBeenCalledTimes(1);
      expect(w.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE }]);
    });

    it('refuse a non-member with the route\'s own 403 and never ask the limit', async () => {
      const w = world();
      await expect(attention(w).attentionSummary(summaryQuery(STRANGER))).rejects.toThrow('Case access required');
      expect(w.gate.check).not.toHaveBeenCalled();
      expect(w.data()).toEqual([]);
    });

    it('fail closed (503) without the gate while the switch is on', async () => {
      const w = world();
      await expect(attention(w, false).attentionSummary(summaryQuery(MEMBER))).rejects.toMatchObject({ status: 503 });
      expect(w.data()).toEqual([]);
    });
  });

  describe('POST / GET draft-recovery/keys', () => {
    it('issue: an ended member gets 403 case_access_ended and nothing is stored (switch on)', async () => {
      const w = world();
      const { service, records } = recovery(w);
      await expect(service.issue(ENDED, 'browser', HASH, source)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      expect(records.size).toBe(0);
    });

    it('recover: a member whose access ended after the key was issued gets 403 case_access_ended, the key is not released', async () => {
      process.env.CASE_ACCESS_ENFORCE = 'false';
      const w = world();
      const { service } = recovery(w);
      const issued = await service.issue(ENDED, 'browser', HASH, source);
      process.env.CASE_ACCESS_ENFORCE = 'true';
      await expect(service.recover(ENDED, 'browser', HASH, issued.draftId)).rejects.toMatchObject({ status: 403, response: expect.objectContaining({ cCode: 'case_access_ended' }) });
      process.env.CASE_ACCESS_ENFORCE = 'false';
      await expect(service.recover(ENDED, 'browser', HASH, issued.draftId)).resolves.toMatchObject({ draftId: issued.draftId, caseId: CASE });
    });

    it('serves an active member and a platform admin; refuses a non-member with the route\'s own refusal, no limit asked', async () => {
      const w = world();
      const { service } = recovery(w);
      const issued = await service.issue(MEMBER, 'browser', HASH, source);
      await expect(service.recover(MEMBER, 'browser', HASH, issued.draftId)).resolves.toMatchObject({ key: issued.key });
      await expect(service.issue(ADMIN, 'browser', HASH, source)).resolves.toMatchObject({ draftId: expect.any(String) });
      w.gate.check.mockClear();
      await expect(service.issue(STRANGER, 'browser', HASH, source)).rejects.toThrow('Draft recovery unavailable for this source');
      expect(w.gate.check).not.toHaveBeenCalled();
    });

    it('fails closed (503) without the gate while the switch is on; nothing stored', async () => {
      const w = world();
      const { service, records } = recovery(w, false);
      await expect(service.issue(MEMBER, 'browser', HASH, source)).rejects.toMatchObject({ status: 503 });
      expect(records.size).toBe(0);
    });
  });
});
