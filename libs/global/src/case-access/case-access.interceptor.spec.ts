import { ForbiddenException, Logger, Module, ServiceUnavailableException } from '@nestjs/common';
import { CaseAccessAssignmentRoute } from '@app/permissions';
import { Test } from '@nestjs/testing';
import { lastValueFrom, of, throwError } from 'rxjs';
import { DbService } from '../db/pg/db.service';
import { CaseAccessGate, CaseAccessGateService } from './case-access-gate';
import {
  CASE_ACCESS_ENFORCE_ENV,
  CASE_ACCESS_EXEMPT_PATHS,
  CaseAccessInterceptor,
  CaseAccessModule,
  isCaseAccessExempt,
} from './case-access.interceptor';

const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';

function run(req: any, verdict: any = { kind: 'pass' }, opts: any = { enforced: () => true }, type = 'http', handler?: any, route?: Function) {
  const gate = { check: jest.fn(typeof verdict === 'function' ? verdict : async () => verdict) };
  const handle = jest.fn(handler ?? (() => of('ok')));
  const ctx: any = { getType: () => type, switchToHttp: () => ({ getRequest: () => req }), ...(route ? { getHandler: () => route } : {}) };
  const result = lastValueFrom(new CaseAccessInterceptor(gate as any, opts).intercept(ctx, { handle } as any));
  return { gate, handle, result };
}
const jwtReq = (extra: any = {}) => ({
  path: '/fact/list', route: { path: '/fact/list' }, method: 'GET', query: { nCaseid: C }, body: { nSesid: 'x' },
  etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: false }, ...extra,
});

describe('CaseAccessInterceptor', () => {
  it('passes query and body of the request to the gate', async () => {
    const req = jwtReq();
    const { gate, handle, result } = run(req);
    expect(await result).toBe('ok');
    // Task 31: the gate is always asked for no_access too.
    expect(gate.check).toHaveBeenCalledWith({ userId: U, isAdmin: false }, [req.query, req.body], { noAccess: true });
    expect(handle).toHaveBeenCalledTimes(1);
  });

  it('ended -> 403 with the exact body, logging ids only', async () => {
    const warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    const { result, handle } = run(jwtReq({ query: { nCaseid: C, secret: 'S3CRET' } }), { kind: 'ended', nCaseid: C });
    const err: any = await result.catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: C });
    expect(handle).not.toHaveBeenCalled();
    const line = warn.mock.calls.map(c => String(c[0])).join('\n');
    expect(line).toContain(U);
    expect(line).toContain(C);
    expect(line).toContain('/fact/list');
    expect(line).not.toContain('S3CRET');
    warn.mockRestore();
  });

  it('unavailable -> 503 with the exact body', async () => {
    const { result, handle } = run(jwtReq(), { kind: 'unavailable' });
    const err: any = await result.catch(e => e);
    expect(err).toBeInstanceOf(ServiceUnavailableException);
    expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
    expect(handle).not.toHaveBeenCalled();
  });

  it('a throwing or rejecting gate becomes the 503 body; a throwing handler is not wrapped', async () => {
    for (const impl of [() => { throw new Error('boom'); }, async () => { throw new Error('boom'); }]) {
      const err: any = await run(jwtReq(), impl).result.catch(e => e);
      expect(err).toBeInstanceOf(ServiceUnavailableException);
      expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
    }
    const own = new Error('handler failed');
    const err: any = await run(jwtReq(), { kind: 'pass' }, { enforced: () => true }, 'http', () => throwError(() => own)).result.catch(e => e);
    expect(err).toBe(own);
  });

  it('admin flags reach the gate', async () => {
    const a = run(jwtReq({ isAdmin: true }));
    await a.result;
    expect(a.gate.check.mock.calls[0][0]).toEqual({ userId: U, isAdmin: true });
    const b = run(jwtReq({ etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: true } }));
    await b.result;
    expect(b.gate.check.mock.calls[0][0]).toEqual({ userId: U, isAdmin: true });
  });

  it('checks every family that carries a person id; passes callers without one', async () => {
    for (const family of ['cloud-jwt', 'edge-online', 'edge-box', 'service']) {
      const { gate } = run(jwtReq({ etCaller: { userId: U, family, isPlatformAdmin: false } }));
      expect(gate.check).toHaveBeenCalledTimes(1);
    }
    for (const etCaller of [undefined, { family: 'edge-box' }, { userId: 'not-a-uuid', family: 'service' }, { userId: '', family: 'cloud-jwt' }]) {
      const { gate, handle, result } = run(jwtReq({ etCaller, user: { userId: U } }), { kind: 'ended', nCaseid: C });
      expect(await result).toBe('ok');
      expect(gate.check).not.toHaveBeenCalled();
      expect(handle).toHaveBeenCalledTimes(1);
    }
  });

  it('an ended edge-online caller is refused', async () => {
    const err: any = await run(jwtReq({ etCaller: { userId: U, family: 'edge-online', isPlatformAdmin: false } }), { kind: 'ended', nCaseid: C }).result.catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
  });

  it('exempts only by route pattern, anchored on static segments', async () => {
    const cases: [string, string | undefined, boolean][] = [
      ['/permission/enforcement', '/permission/enforcement', true],
      ['/permission/usermanage', '/permission/usermanage', false],
      ['/admin-dashboard/users', '/admin-dashboard/users', true],
      ['/x/admin-dashboard/users', '/x/admin-dashboard/users', false],
      ['/user-dashboard/endedcases', '/user-dashboard/endedcases', true],
      ['/user-dashboard/caselist', '/user-dashboard/caselist', false],
      ['/notifications/auth/target', '/notifications/:id/target', false],
      ['/admin-dashboard/users', undefined, false],
      ['/auth/login', '/auth/login', false],
      ['/Admin-Dashboard/users', '/Admin-Dashboard/users', true],
    ];
    for (const [path, pattern, exempt] of cases) {
      const { gate } = run(jwtReq({ path, route: pattern === undefined ? undefined : { path: pattern } }));
      expect([path, pattern, gate.check.mock.calls.length === 0]).toEqual([path, pattern, exempt]);
    }
    expect(CASE_ACCESS_EXEMPT_PATHS).toEqual(['/permission/enforcement', '/admin-dashboard', '/user-dashboard/endedcases']);
  });

  it('a parameter or wildcard in the exempt position never matches', () => {
    expect(isCaseAccessExempt('/:a/endedcases')).toBe(false);
    expect(isCaseAccessExempt('/admin-dashboard*')).toBe(false);
    expect(isCaseAccessExempt('/(admin-dashboard)/x')).toBe(false);
    expect(isCaseAccessExempt('/admin-dashboardx/users')).toBe(false);
    expect(isCaseAccessExempt('/user-dashboard/endedcasesx')).toBe(false);
    expect(isCaseAccessExempt(undefined)).toBe(false);
  });

  it('skips configured global-prefix segments before matching', () => {
    expect(isCaseAccessExempt('/api/admin-dashboard/users', ['api'])).toBe(true);
    expect(isCaseAccessExempt('/api/admin-dashboard/users')).toBe(false);
  });

  it('the release switch: off checks membership only (an ended verdict passes), on checks the limit too', async () => {
    // Task 30 R1: an inactive team row refuses whatever the switch says; only the access limit waits for it.
    const req = jwtReq();
    const off = run(req, { kind: 'ended', nCaseid: C }, { enforced: () => false });
    expect(await off.result).toBe('ok');
    expect(off.gate.check).toHaveBeenCalledWith({ userId: U, isAdmin: false }, [req.query, req.body], { noAccess: true, limit: false });
    const on = run(jwtReq());
    await on.result;
    expect(on.gate.check).toHaveBeenCalledTimes(1);
    expect(on.gate.check.mock.calls[0][2]).toEqual({ noAccess: true });
  });

  it('by default the switch reads CASE_ACCESS_ENFORCE === "true" per request', async () => {
    expect(CASE_ACCESS_ENFORCE_ENV).toBe('CASE_ACCESS_ENFORCE');
    const saved = process.env[CASE_ACCESS_ENFORCE_ENV];
    try {
      delete process.env[CASE_ACCESS_ENFORCE_ENV];
      const off = run(jwtReq(), { kind: 'pass' }, null);
      await off.result;
      expect(off.gate.check.mock.calls[0][2]).toEqual({ noAccess: true, limit: false });
      process.env[CASE_ACCESS_ENFORCE_ENV] = 'true';
      const on = run(jwtReq(), { kind: 'pass' }, null);
      await on.result;
      expect(on.gate.check).toHaveBeenCalledTimes(1);
      expect(on.gate.check.mock.calls[0][2]).toEqual({ noAccess: true });
    } finally {
      if (saved === undefined) delete process.env[CASE_ACCESS_ENFORCE_ENV]; else process.env[CASE_ACCESS_ENFORCE_ENV] = saved;
    }
  });

  it('a non-HTTP context passes', async () => {
    const { gate, handle, result } = run(undefined, { kind: 'ended', nCaseid: C }, null, 'ws');
    expect(await result).toBe('ok');
    expect(gate.check).not.toHaveBeenCalled();
    expect(handle).toHaveBeenCalledTimes(1);
  });

  it('does not change the request', async () => {
    const req = jwtReq();
    const before = JSON.parse(JSON.stringify(req));
    await run(req).result;
    expect(req).toEqual(before);
    await run(req, { kind: 'ended', nCaseid: C }).result.catch(() => undefined);
    expect(req).toEqual(before);
  });
});

describe('CaseAccessInterceptor: an inactive team row is no case access (Task 30 R1)', () => {
  const REVOKED_BODY = { message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C };

  it.each([['on', true], ['off', false]])('switch %s: revoked -> 403 with the exact body, the handler never runs', async (_l, on) => {
    const { result, handle } = run(jwtReq(), { kind: 'revoked', nCaseid: C }, { enforced: () => on });
    const err: any = await result.catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual(REVOKED_BODY);
    expect(handle).not.toHaveBeenCalled();
  });

  it('switch off: a failed look-up is the 503 body (fails closed), a pass runs the handler', async () => {
    const bad: any = await run(jwtReq(), { kind: 'unavailable' }, { enforced: () => false }).result.catch(e => e);
    expect(bad).toBeInstanceOf(ServiceUnavailableException);
    const ok = run(jwtReq(), { kind: 'pass' }, { enforced: () => false });
    expect(await ok.result).toBe('ok');
  });

  it('switch off: exempt routes and callers without a person id are still not checked', async () => {
    const exempt = run(jwtReq({ path: '/user-dashboard/endedcases', route: { path: '/user-dashboard/endedcases' } }), { kind: 'revoked', nCaseid: C }, { enforced: () => false });
    expect(await exempt.result).toBe('ok');
    expect(exempt.gate.check).not.toHaveBeenCalled();
    const service = run(jwtReq({ etCaller: { family: 'service' } }), { kind: 'revoked', nCaseid: C }, { enforced: () => false });
    expect(await service.result).toBe('ok');
    expect(service.gate.check).not.toHaveBeenCalled();
  });

  it('admin flags reach the gate with the switch off (the gate passes an admin without a query)', async () => {
    const a = run(jwtReq({ isAdmin: true }), { kind: 'pass' }, { enforced: () => false });
    await a.result;
    expect(a.gate.check.mock.calls[0][0]).toEqual({ userId: U, isAdmin: true });
  });
});

describe('CaseAccessInterceptor with a real gate', () => {
  it('an array over 500 elements is refused with the 503 body', async () => {
    const gate = new CaseAccessGate({ now: () => 1, query: async () => [{ bMember: true, bEnded: false, bRevoked: false }] });
    const body = { jCaseids: [...Array.from({ length: 500 }, () => C), U] };
    const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => jwtReq({ body }) }) };
    const err: any = await lastValueFrom(new CaseAccessInterceptor(gate as any, { enforced: () => true }).intercept(ctx, { handle: () => of('ok') } as any)).catch(e => e);
    expect(err).toBeInstanceOf(ServiceUnavailableException);
    expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
  });
});

describe('CaseAccessModule in a host that does not export DbService app-wide', () => {
  it('boots, finds the host DbService lazily and runs a check', async () => {
    const rowQuery = jest.fn(async () => ({ success: true, data: [{ bMember: true, bEnded: true, bRevoked: false }] }));
    @Module({ providers: [{ provide: DbService, useValue: { rowQuery } }] })
    class DbModule {}
    @Module({ imports: [DbModule, CaseAccessModule] })
    class HostModule {}
    const mod = await Test.createTestingModule({ imports: [HostModule] }).compile();
    const gate = mod.get(CaseAccessGateService);
    expect(await gate.check({ userId: U, isAdmin: false }, [{ nCaseid: C }])).toEqual({ kind: 'ended', nCaseid: C });
    expect(rowQuery).toHaveBeenCalledTimes(1);
  });

  it('a host with no DbService yields unavailable, not a boot failure', async () => {
    @Module({ imports: [CaseAccessModule] })
    class BareHost {}
    const mod = await Test.createTestingModule({ imports: [BareHost] }).compile();
    const warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    expect(await mod.get(CaseAccessGateService).check({ userId: U, isAdmin: false }, [{ nCaseid: C }])).toEqual({ kind: 'unavailable' });
    warn.mockRestore();
  });
});

describe('CaseAccessInterceptor: the assignment allow-list (Task 30 fix round 1, C1)', () => {
  class Routes {
    @CaseAccessAssignmentRoute('live session read through the session gate')
    liveRead(): void { /* route */ }
    caseInfo(): void { /* route */ }
  }
  const allowed = Routes.prototype.liveRead;
  const other = Routes.prototype.caseInfo;
  const outcome = async (verdict: any, route: Function, enforced: boolean) => {
    const r = run(jwtReq(), verdict, { enforced: () => enforced }, 'http', undefined, route);
    const value = await r.result.then(v => ({ ran: true, value: v }), (e: any) => ({ ran: false, status: e?.getStatus?.(), body: e?.getResponse?.() }));
    return { ...value, handlerCalls: r.handle.mock.calls.length };
  };
  const REVOKED = { kind: 'revoked', nCaseid: C };
  const REMOVED = { kind: 'pass' }; // no team row: the gate passes and the route's own rule decides

  for (const enforced of [true, false]) {
    it(`switch ${enforced ? 'on' : 'off'}: an inactive person is refused on a route that is not allow-listed (403 revoked)`, async () => {
      const got = await outcome(REVOKED, other, enforced);
      expect(got).toEqual({ ran: false, status: 403, body: { message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C }, handlerCalls: 0 });
    });

    it(`switch ${enforced ? 'on' : 'off'}: on an allow-listed route an inactive person gets exactly what a removed person gets (the route's own rule)`, async () => {
      const inactive = await outcome(REVOKED, allowed, enforced);
      const removed = await outcome(REMOVED, allowed, enforced);
      expect(inactive).toEqual(removed);
      expect(inactive).toEqual({ ran: true, value: 'ok', handlerCalls: 1 });
    });

    it(`switch ${enforced ? 'on' : 'off'}: an allow-listed route still refuses an unavailable check (503)`, async () => {
      const got = await outcome({ kind: 'unavailable' }, allowed, enforced);
      expect(got.ran).toBe(false);
      expect((got as any).status).toBe(503);
    });
  }

  it('switch on: an ended member is refused on an allow-listed route too (the list only covers revoked)', async () => {
    const got = await outcome({ kind: 'ended', nCaseid: C }, allowed, true);
    expect(got).toEqual({ ran: false, status: 403, body: { message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: C }, handlerCalls: 0 });
  });

  it('an active member (pass) runs every route, listed or not', async () => {
    expect(await outcome({ kind: 'pass' }, other, true)).toEqual({ ran: true, value: 'ok', handlerCalls: 1 });
    expect(await outcome({ kind: 'pass' }, allowed, true)).toEqual({ ran: true, value: 'ok', handlerCalls: 1 });
  });

  it('a context without a handler is never allow-listed', async () => {
    const r = run(jwtReq(), REVOKED, { enforced: () => true });
    const err: any = await r.result.catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
  });
});
