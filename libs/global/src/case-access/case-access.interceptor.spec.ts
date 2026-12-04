import { ForbiddenException, ServiceUnavailableException } from '@nestjs/common';
import { lastValueFrom, of } from 'rxjs';
import { CaseAccessInterceptor, CASE_ACCESS_EXEMPT_PATHS, isCaseAccessExempt } from './case-access.interceptor';

const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';

function run(req: any, verdict: any = { kind: 'pass' }, type = 'http') {
  const gate = { check: jest.fn().mockResolvedValue(verdict) };
  const handle = jest.fn(() => of('ok'));
  const ctx: any = { getType: () => type, switchToHttp: () => ({ getRequest: () => req }) };
  const result = lastValueFrom(new CaseAccessInterceptor(gate as any).intercept(ctx, { handle } as any));
  return { gate, handle, result };
}
const jwtReq = (extra: any = {}) => ({
  path: '/fact/list', method: 'GET', query: { nCaseid: C }, body: { nSesid: 'x' },
  etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: false }, ...extra,
});

describe('CaseAccessInterceptor', () => {
  it('passes query and body of the request to the gate', async () => {
    const req = jwtReq();
    const { gate, handle, result } = run(req);
    expect(await result).toBe('ok');
    expect(gate.check).toHaveBeenCalledWith({ userId: U, isAdmin: false }, [req.query, req.body]);
    expect(handle).toHaveBeenCalledTimes(1);
  });

  it('ended -> 403 with the exact body', async () => {
    const { result, handle } = run(jwtReq(), { kind: 'ended', nCaseid: C });
    const err: any = await result.catch(e => e);
    expect(err).toBeInstanceOf(ForbiddenException);
    expect(err.getResponse()).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: C });
    expect(handle).not.toHaveBeenCalled();
  });

  it('unavailable -> 503 with the exact body', async () => {
    const { result, handle } = run(jwtReq(), { kind: 'unavailable' });
    const err: any = await result.catch(e => e);
    expect(err).toBeInstanceOf(ServiceUnavailableException);
    expect(err.getResponse()).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
    expect(handle).not.toHaveBeenCalled();
  });

  it('admin flags reach the gate', async () => {
    const a = run(jwtReq({ isAdmin: true }));
    await a.result;
    expect(a.gate.check.mock.calls[0][0]).toEqual({ userId: U, isAdmin: true });
    const b = run(jwtReq({ etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: true } }));
    await b.result;
    expect(b.gate.check.mock.calls[0][0]).toEqual({ userId: U, isAdmin: true });
  });

  it('other callers and a missing caller pass with no check', async () => {
    for (const req of [
      jwtReq({ etCaller: { userId: U, family: 'edge-online' } }),
      jwtReq({ etCaller: undefined, user: { userId: U } }),
    ]) {
      const { gate, handle, result } = run(req, { kind: 'ended', nCaseid: C });
      expect(await result).toBe('ok');
      expect(gate.check).not.toHaveBeenCalled();
      expect(handle).toHaveBeenCalledTimes(1);
    }
  });

  it('each exempt prefix skips the gate', async () => {
    for (const p of ['/permission/enforcement', '/admin-dashboard/users', '/user-dashboard/endedcases', '/auth/login', '/api/admin-dashboard/users']) {
      const { gate, result } = run(jwtReq({ path: p }), { kind: 'ended', nCaseid: C });
      expect(await result).toBe('ok');
      expect(gate.check).not.toHaveBeenCalled();
    }
    expect(CASE_ACCESS_EXEMPT_PATHS).toHaveLength(4);
  });

  it('a crafted query string or lookalike path is not exempt', () => {
    expect(isCaseAccessExempt('/x?y=/admin-dashboard/')).toBe(false);
    expect(isCaseAccessExempt('/admin-dashboard/users')).toBe(true);
    expect(isCaseAccessExempt('/Admin-Dashboard/users')).toBe(true);
    expect(isCaseAccessExempt('/admin-dashboardx/users')).toBe(false);
    expect(isCaseAccessExempt('/user-dashboard/endedcasesx')).toBe(false);
    expect(isCaseAccessExempt(undefined)).toBe(false);
  });

  it('a crafted query path is checked', async () => {
    const { gate, result } = run(jwtReq({ path: '/x?y=/admin-dashboard/' }));
    await result;
    expect(gate.check).toHaveBeenCalledTimes(1);
  });

  it('a non-HTTP context passes', async () => {
    const { gate, handle, result } = run(undefined, { kind: 'ended', nCaseid: C }, 'ws');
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
