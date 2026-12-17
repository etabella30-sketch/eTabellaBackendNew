import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { assertCaseAccessLimit, callerIsAdminOf, lookupIsAdmin } from './case-access-assert';
import { CASE_ACCESS_ENFORCE_ENV, caseAccessException, isCaseAccessEnforced } from './case-access.interceptor';

const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';

const adminDb = (isAdmin: boolean) => ({ rowQuery: jest.fn(async () => ({ success: true, data: [{ bAdmin: isAdmin }] })) });
const gateAnswering = (verdict: any) => ({ check: jest.fn(async () => verdict) });

describe('isCaseAccessEnforced', () => {
  const saved = process.env[CASE_ACCESS_ENFORCE_ENV];
  afterEach(() => { if (saved === undefined) delete process.env[CASE_ACCESS_ENFORCE_ENV]; else process.env[CASE_ACCESS_ENFORCE_ENV] = saved; });

  it('is true only for the exact text true', () => {
    delete process.env[CASE_ACCESS_ENFORCE_ENV];
    expect(isCaseAccessEnforced()).toBe(false);
    for (const v of ['', '1', 'TRUE', 'yes', 'false']) { process.env[CASE_ACCESS_ENFORCE_ENV] = v; expect(isCaseAccessEnforced()).toBe(false); }
    process.env[CASE_ACCESS_ENFORCE_ENV] = 'true';
    expect(isCaseAccessEnforced()).toBe(true);
  });
});

describe('caseAccessException', () => {
  it('builds the exact 403 and 503 bodies, and nothing for a pass', () => {
    const ended: any = caseAccessException({ kind: 'ended', nCaseid: C });
    expect(ended).toBeInstanceOf(ForbiddenException);
    expect(ended.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: C });
    const down: any = caseAccessException({ kind: 'unavailable' });
    expect(down).toBeInstanceOf(ServiceUnavailableException);
    expect(down.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
    expect(caseAccessException({ kind: 'pass' })).toBeNull();
  });
});

describe('assertCaseAccessLimit', () => {
  const on = () => true;
  beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
  afterAll(() => jest.restoreAllMocks());

  it('does nothing, and asks nothing, while the switch is off', async () => {
    const gate = gateAnswering({ kind: 'ended', nCaseid: C });
    const db = adminDb(false);
    await expect(assertCaseAccessLimit(gate as any, db as any, U, [{ nCaseid: C }], () => false)).resolves.toBeUndefined();
    expect(gate.check).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('passes a caller with no person id (service key) without asking', async () => {
    const gate = gateAnswering({ kind: 'ended', nCaseid: C });
    for (const who of [undefined, null, '', 'not-a-uuid', 7]) {
      await expect(assertCaseAccessLimit(gate as any, adminDb(false) as any, who, [{ nCaseid: C }], on)).resolves.toBeUndefined();
    }
    expect(gate.check).not.toHaveBeenCalled();
  });

  it('a platform admin passes, even when the gate would say ended', async () => {
    const gate = gateAnswering({ kind: 'ended', nCaseid: C });
    await expect(assertCaseAccessLimit(gate as any, adminDb(true) as any, U, [{ nCaseid: C }], on)).resolves.toBeUndefined();
    expect(gate.check).not.toHaveBeenCalled();
  });

  it('a non-ended caller passes; the gate is asked with the caller and the sources', async () => {
    const gate = gateAnswering({ kind: 'pass' });
    await assertCaseAccessLimit(gate as any, adminDb(false) as any, U.toUpperCase(), [{ nCaseid: C }], on);
    expect(gate.check).toHaveBeenCalledWith({ userId: U.toUpperCase(), isAdmin: false }, [{ nCaseid: C }]);
  });

  it('an ended caller is refused with the 403 body', async () => {
    const gate = gateAnswering({ kind: 'ended', nCaseid: C });
    const err: any = await assertCaseAccessLimit(gate as any, adminDb(false) as any, U, [{ nCaseid: C }], on).catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: C });
  });

  it('a failed check, a thrown gate, a failed or odd admin look-up all give 503', async () => {
    const down = { message: 'Access check unavailable.', cCode: 'check_unavailable' };
    const cases: Array<[any, any]> = [
      [gateAnswering({ kind: 'unavailable' }), adminDb(false)],
      [{ check: jest.fn(async () => { throw new Error('boom'); }) }, adminDb(false)],
      [gateAnswering({ kind: 'pass' }), { rowQuery: jest.fn(async () => ({ success: false })) }],
      [gateAnswering({ kind: 'pass' }), { rowQuery: jest.fn(async () => { throw new Error('db down'); }) }],
      [gateAnswering({ kind: 'pass' }), { rowQuery: jest.fn(async () => ({ success: true, data: [] })) }],
    ];
    for (const [gate, db] of cases) {
      const err: any = await assertCaseAccessLimit(gate, db, U, [{ nCaseid: C }], on).catch(e => e);
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual(down);
    }
  });

  it('a 503 thrown with another body by the gate or the admin look-up leaves only with the fixed body (task 14 H4)', async () => {
    const down = { message: 'Access check unavailable.', cCode: 'check_unavailable' };
    const foreign = () => new ServiceUnavailableException({ message: 'pool exhausted at db-7:5432', cCode: 'other', detail: 'x' });
    const cases: Array<[string, any, any]> = [
      ['gate, foreign body', { check: jest.fn(async () => { throw foreign(); }) }, adminDb(false)],
      ['gate, default body', { check: jest.fn(async () => { throw new ServiceUnavailableException(); }) }, adminDb(false)],
      ['admin look-up, foreign body', gateAnswering({ kind: 'pass' }), { rowQuery: jest.fn(async () => { throw foreign(); }) }],
    ];
    for (const [name, gate, db] of cases) {
      const err: any = await assertCaseAccessLimit(gate, db, U, [{ nCaseid: C }], on).catch(e => e);
      expect({ name, is503: err instanceof ServiceUnavailableException, body: err?.getResponse?.() }).toEqual({ name, is503: true, body: down });
    }
  });
});

describe('admin answer from the request', () => {
  const on = () => true;
  it('isAdmin true passes with no query and no gate call; false skips the admin query', async () => {
    const gate = gateAnswering({ kind: 'pass' });
    const db = adminDb(false);
    await assertCaseAccessLimit(gate as any, db as any, U, [{ nCaseid: C }], on, true);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(gate.check).not.toHaveBeenCalled();
    await assertCaseAccessLimit(gate as any, db as any, U, [{ nCaseid: C }], on, false);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(gate.check).toHaveBeenCalledWith({ userId: U, isAdmin: false }, [{ nCaseid: C }]);
  });

  it('callerIsAdminOf reads what the middleware put on the request, undefined when it put nothing', () => {
    expect(callerIsAdminOf({ isAdmin: true })).toBe(true);
    expect(callerIsAdminOf({ etCaller: { isPlatformAdmin: true } })).toBe(true);
    expect(callerIsAdminOf({ isAdmin: false })).toBe(false);
    expect(callerIsAdminOf({ etCaller: { isPlatformAdmin: false } })).toBe(false);
    expect(callerIsAdminOf({})).toBeUndefined();
    expect(callerIsAdminOf(undefined)).toBeUndefined();
  });

  it('lookupIsAdmin answers from UserMaster and is 503 when it cannot', async () => {
    expect(await lookupIsAdmin(adminDb(true) as any, U)).toBe(true);
    expect(await lookupIsAdmin(adminDb(false) as any, U)).toBe(false);
    const err: any = await lookupIsAdmin({ rowQuery: jest.fn(async () => ({ success: false })) } as any, U).catch(e => e);
    expect(err).toBeInstanceOf(ServiceUnavailableException);
  });
});

describe('assertCaseAccessLimit revokedPasses (Task 30 fix round 1, C1: the own-work helpers)', () => {
  beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
  afterAll(() => jest.restoreAllMocks());
  const on = () => true;

  it('refuses revoked by default (403 case_access_revoked)', async () => {
    const err: any = await assertCaseAccessLimit(gateAnswering({ kind: 'revoked', nCaseid: C }) as any, adminDb(false) as any, U, [{ nCaseid: C }], on, false).catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C });
  });

  it('with revokedPasses a revoked answer passes; ended and unavailable still refuse', async () => {
    await expect(assertCaseAccessLimit(gateAnswering({ kind: 'revoked', nCaseid: C }) as any, adminDb(false) as any, U, [{ nCaseid: C }], on, false, { revokedPasses: true })).resolves.toBeUndefined();
    const ended: any = await assertCaseAccessLimit(gateAnswering({ kind: 'ended', nCaseid: C }) as any, adminDb(false) as any, U, [{ nCaseid: C }], on, false, { revokedPasses: true }).catch(e => e);
    expect(ended.getResponse().cCode).toBe('case_access_ended');
    const down: any = await assertCaseAccessLimit(gateAnswering({ kind: 'unavailable' }) as any, adminDb(false) as any, U, [{ nCaseid: C }], on, false, { revokedPasses: true }).catch(e => e);
    expect(down).toBeInstanceOf(ServiceUnavailableException);
  });
});
