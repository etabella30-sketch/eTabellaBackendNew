import { ForbiddenException } from '@nestjs/common';
import { CaseAccessAssignmentRoute, CaseAccessSessionRoute } from '@app/permissions';
import { lastValueFrom, of } from 'rxjs';
import { CaseAccessInterceptor, caseAccessAssignedOnly, caseAccessException } from './case-access.interceptor';

/*
 * Task 31 (review C2): the interceptor asks the gate for the `no_access` verdict on every case-scoped route, with the
 * route's assignment scope (@CaseAccessSessionRoute), and refuses it with the revoked body (the FE already reads that
 * code). The assignment allow-list (@CaseAccessAssignmentRoute) hands both no_access and revoked to the route's own rule.
 * Venue box edge tokens (family edge-online) keep today's answer: their case list is checked by CaseScopeGuard against
 * the token's cases (active row OR session assignment), so no_access passes for them; revoked is refused as before.
 */

const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';

class Routes {
  @CaseAccessSessionRoute('session', 'live session read') session() { return 1; }
  @CaseAccessSessionRoute('case', 'own rows') own() { return 1; }
  @CaseAccessAssignmentRoute('own rule decides') allow() { return 1; }
  plain() { return 1; }
}

function run(verdict: any, opts: { enforced: () => boolean }, route: Function, family = 'cloud-jwt', isPlatformAdmin = false) {
  const gate = { check: jest.fn(async () => verdict) };
  const handle = jest.fn(() => of('ok'));
  const req = {
    route: { path: '/case/caseinfo' }, method: 'GET', query: { nCaseid: C }, body: {},
    etCaller: { userId: U, family, isPlatformAdmin },
  };
  const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => req }), getHandler: () => route };
  const result = lastValueFrom(new CaseAccessInterceptor(gate as any, opts).intercept(ctx, { handle } as any));
  return { gate, handle, result };
}
const ON = { enforced: () => true };
const OFF = { enforced: () => false };
const NO = { kind: 'no_access', nCaseid: C };

describe('CaseAccessInterceptor no_access (Task 31)', () => {
  it('asks the gate for no_access, with the route scope, switch on and off', async () => {
    const p = Routes.prototype;
    const plainOn = run({ kind: 'pass' }, ON, p.plain);
    await plainOn.result;
    expect((plainOn.gate.check.mock.calls[0] as any[])[2]).toEqual({ noAccess: true });
    const plainOff = run({ kind: 'pass' }, OFF, p.plain);
    await plainOff.result;
    expect((plainOff.gate.check.mock.calls[0] as any[])[2]).toEqual({ noAccess: true, limit: false });
    const ses = run({ kind: 'pass' }, ON, p.session);
    await ses.result;
    expect((ses.gate.check.mock.calls[0] as any[])[2]).toEqual({ noAccess: true, assignment: 'session' });
    const own = run({ kind: 'pass' }, OFF, p.own);
    await own.result;
    expect((own.gate.check.mock.calls[0] as any[])[2]).toEqual({ noAccess: true, limit: false, assignment: 'case' });
  });

  it('no_access -> 403 with the revoked body; the handler never runs (no SP, no RecentFiles write)', async () => {
    for (const opts of [ON, OFF]) {
      const { result, handle } = run(NO, opts, Routes.prototype.plain);
      const err: any = await result.catch((e) => e);
      expect(err).toBeInstanceOf(ForbiddenException);
      expect(err.getResponse()).toEqual({ message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C });
      expect(handle).not.toHaveBeenCalled();
    }
    for (const route of [Routes.prototype.session, Routes.prototype.own]) {
      const { result, handle } = run(NO, ON, route);
      expect(await result.catch((e) => e)).toBeInstanceOf(ForbiddenException);
      expect(handle).not.toHaveBeenCalled();
    }
  });

  it('the assignment allow-list hands no_access and revoked to the route', async () => {
    for (const verdict of [NO, { kind: 'revoked', nCaseid: C }]) {
      const { result, handle } = run(verdict, ON, Routes.prototype.allow);
      expect(await result).toBe('ok');
      expect(handle).toHaveBeenCalledTimes(1);
    }
  });

  it('a venue box edge token keeps today: no_access passes, revoked is refused', async () => {
    const pass = run(NO, ON, Routes.prototype.plain, 'edge-online');
    expect(await pass.result).toBe('ok');
    const revoked = run({ kind: 'revoked', nCaseid: C }, ON, Routes.prototype.plain, 'edge-online');
    expect(await revoked.result.catch((e) => e)).toBeInstanceOf(ForbiddenException);
  });

  it('a platform admin reaches the gate as admin (the gate passes it with no query)', async () => {
    const { gate, result } = run({ kind: 'pass' }, ON, Routes.prototype.plain, 'cloud-jwt', true);
    expect(await result).toBe('ok');
    expect((gate.check.mock.calls[0] as any[])[0]).toEqual({ userId: U, isAdmin: true });
  });

  it('caseAccessException maps no_access to the revoked 403', () => {
    const err: any = caseAccessException({ kind: 'no_access', nCaseid: C });
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C });
  });
});

describe('CaseAccessInterceptor assigned pass (Task 31 fix round 1, I2)', () => {
  function runReq(verdict: any) {
    const gate = { check: jest.fn(async () => verdict) };
    const req: any = { route: { path: '/task/gettask' }, method: 'GET', query: { nCaseid: C }, body: {}, etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: false } };
    const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => req }), getHandler: () => Routes.prototype.own };
    return { req, result: lastValueFrom(new CaseAccessInterceptor(gate as any, ON).intercept(ctx, { handle: () => of('ok') } as any)) };
  }

  it('a pass that came from an assignment marks the request own-rows-only; a member pass does not', async () => {
    const a = runReq({ kind: 'pass', assigned: true });
    await a.result;
    expect(caseAccessAssignedOnly(a.req)).toBe(true);
    const m = runReq({ kind: 'pass' });
    await m.result;
    expect(caseAccessAssignedOnly(m.req)).toBe(false);
  });

  it('a request that never went through the gate is not marked', () => {
    expect(caseAccessAssignedOnly({})).toBe(false);
    expect(caseAccessAssignedOnly(null)).toBe(false);
  });
});
