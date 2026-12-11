import 'reflect-metadata';
import { Logger } from '@nestjs/common';
import { from, lastValueFrom } from 'rxjs';
import { CaseAccessInterceptor } from '@app/global/case-access';
import { OcrqueueController } from './ocrqueue.controller';
import { OCR_MEMBER_SCOPE_LIMIT_SQL, OCR_MEMBER_SCOPE_SQL, OcrqueueService } from '../../services/ocrqueue/ocrqueue.service';

/*
 * Task 31 fix round 2.
 * fix1-M3: with the switch ON the OCR member scope also honours the access limit: a case whose access has ended for the
 * caller is not listed (nor its uploaders). With the switch OFF the active-row text is unchanged.
 * fix1-M5: the refusal of an assignee (no active team row) on get_ocrfilelist / get_ocrlist?nCaseid= is pinned at the
 * interceptor over the real handlers: 403, the handler never runs, the SP is never called, no rows go out; and the gate
 * is asked with no assignment scope (the routes carry no marker).
 */
const ME = '11111111-1111-4111-8111-111111111111';
const LIVE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const ENDED = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const U_LIVE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const U_ENDED = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';

const SP_ROWS = [
  [{ nCaseid: LIVE, cCasename: 'live' }, { nCaseid: ENDED, cCasename: 'ended' }],
  [{ nUserid: U_LIVE }, { nUserid: U_ENDED }],
];

function build() {
  const db = {
    executeRef: jest.fn().mockResolvedValue({ success: true, data: JSON.parse(JSON.stringify(SP_ROWS)) }),
    // Stand-in: the caller holds active rows in LIVE and ENDED; their access to ENDED has ended. Only the limit text
    // carries the ended test, so only it drops ENDED.
    rowQuery: jest.fn(async (text: string) => {
      if (text === OCR_MEMBER_SCOPE_SQL) return { success: true, data: [{ aCases: [LIVE, ENDED], aUsers: [U_LIVE, U_ENDED] }] };
      if (text === OCR_MEMBER_SCOPE_LIMIT_SQL) return { success: true, data: [{ aCases: [LIVE], aUsers: [U_LIVE] }] };
      throw new Error('unexpected query');
    }),
  };
  return { db, ctrl: new OcrqueueController(new OcrqueueService(db as any)) };
}

describe('ocrqueue: the access limit (Task 31 fix round 2, fix1-M3)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

  it('the limit text is the member text plus the ended test', () => {
    expect(OCR_MEMBER_SCOPE_LIMIT_SQL).toContain(`tr."cStatus" = 'A'`);
    expect(OCR_MEMBER_SCOPE_LIMIT_SQL).toContain('NOT public.et_case_access_ended($1::uuid, ol."nCaseid")');
    expect(OCR_MEMBER_SCOPE_SQL).not.toContain('et_case_access_ended');
  });

  it('switch ON: an ended case and its uploaders are not listed', async () => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    const { db, ctrl } = build();
    expect(await ctrl.getOcrdata({ nMasterid: ME } as any, false)).toEqual([[SP_ROWS[0][0]], [SP_ROWS[1][0]]]);
    expect(db.rowQuery).toHaveBeenCalledWith(OCR_MEMBER_SCOPE_LIMIT_SQL, [ME]);
  });

  it('switch OFF: the active-row scope as before (the ended case is still listed)', async () => {
    process.env.CASE_ACCESS_ENFORCE = 'false';
    const { db, ctrl } = build();
    expect(await ctrl.getOcrdata({ nMasterid: ME } as any, false)).toEqual(SP_ROWS);
    expect(db.rowQuery).toHaveBeenCalledWith(OCR_MEMBER_SCOPE_SQL, [ME]);
  });
});

describe('ocrqueue: an assignee is refused at the interceptor (Task 31 fix round 2, fix1-M5)', () => {
  beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
  afterAll(() => jest.restoreAllMocks());

  const NO_ACCESS = { kind: 'no_access', nCaseid: LIVE };

  async function through(name: 'getOcrFiledata' | 'getOcrdata', query: Record<string, unknown>, enforced: boolean) {
    const { db, ctrl } = build();
    const gate = { check: jest.fn(async () => NO_ACCESS) };
    const req = { route: { path: '/x' }, query, body: {}, etCaller: { userId: ME, family: 'cloud-jwt', isPlatformAdmin: false } };
    const handler = OcrqueueController.prototype[name];
    const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => req }), getHandler: () => handler };
    const handle = jest.fn(() => from((ctrl as any)[name]({ ...query, nMasterid: ME }, false) as Promise<unknown>));
    const out = await lastValueFrom(new CaseAccessInterceptor(gate as any, { enforced: () => enforced }).intercept(ctx, { handle } as any))
      .then((rows) => ({ status: 200, rows }), (e: any) => ({ status: e?.getStatus?.(), rows: undefined }));
    return { ...out, handlerRan: handle.mock.calls.length > 0, spCalls: db.executeRef.mock.calls.length, options: (gate.check.mock.calls[0] as any[])[2] };
  }

  for (const enforced of [true, false]) {
    it.each([
      ['get_ocrfilelist', 'getOcrFiledata', { nCaseid: LIVE }],
      ['get_ocrlist?nCaseid=', 'getOcrdata', { nCaseid: LIVE }],
    ] as const)(`switch ${enforced ? 'ON' : 'OFF'}: %s for a no-row assignee is 403 with no rows; the SP never runs`, async (_n, name, query) => {
      const r = await through(name, query, enforced);
      expect(r).toEqual(expect.objectContaining({ status: 403, rows: undefined, handlerRan: false, spCalls: 0 }));
      expect(r.options).toEqual(expect.objectContaining({ noAccess: true }));
      expect(r.options).not.toHaveProperty('assignment');
    });
  }
});
