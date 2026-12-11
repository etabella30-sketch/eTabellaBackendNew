import { ForbiddenException } from '@nestjs/common';
import { CASE_ACCESS_ASSIGNED_ONLY_KEY, caseAccessSessionRouteOf } from '@app/permissions';
import { FactController } from './fact.controller';

/*
 * Task 31 fix round 2 (fix1-M1, live: "QFact and Mark create by the assignee on the RT page works"). The 3.0 RT page
 * creates a QFact by Quick Mark through GET fact/livecapture-context and POST fact/captureline. Both were plain case
 * routes, so a session assignee (no active team row) got 403 and the "You do not have access to this case" toast.
 * They now carry the 'session' scope: the gate serves only a session the caller is assigned to (bAssigned marker).
 * captureline writes the caller's own QFACT only (every look-up is by actor); the one way it shares is a Private
 * Analysis Group, so for a caller the interceptor marked assigned-only a 'mark' that names a group is refused (team
 * only, as fact-create.ts does for insertquickfact / insertfact). Members are unchanged.
 */
const SES = '33333333-3333-4333-8333-333333333333';
const CASE = '44444444-4444-4444-8444-444444444444';
const GROUP = '55555555-5555-4555-8555-555555555555';
const ME = '11111111-1111-4111-8111-111111111111';

const body = (over: Record<string, unknown> = {}) => ({
  nCaseid: CASE, nSesid: SES, nRequestid: '66666666-6666-4666-8666-666666666666', cRun: 'r1', identity: 'i1',
  page: 1, line: 1, action: 'mark', ...over,
}) as any;
const req = (assignedOnly: boolean) => ({ user: { userId: ME }, res: { setHeader: jest.fn() }, ...(assignedOnly ? { [CASE_ACCESS_ASSIGNED_ONLY_KEY]: true } : {}) }) as any;

function build() {
  const svc = { captureLiveLine: jest.fn(async () => ({ msg: 1, groups: [] })), liveCaptureContext: jest.fn(async () => ({ msg: 1, cRun: 'r1' })) };
  return { svc, ctrl: new FactController(svc as any) };
}

describe('fact/captureline and fact/livecapture-context for a session assignee (Task 31 fix round 2, fix1-M1)', () => {
  it("both routes carry the 'session' scope (the gate serves only an assigned session)", () => {
    const proto = FactController.prototype as any;
    expect(caseAccessSessionRouteOf(proto.captureLine)?.scope).toBe('session');
    expect(caseAccessSessionRouteOf(proto.liveCaptureContext)?.scope).toBe('session');
  });

  it('assigned-only: an unshared mark and an unmark are served', async () => {
    const { ctrl, svc } = build();
    await expect(ctrl.captureLine(body(), req(true))).resolves.toEqual({ msg: 1, groups: [] });
    await expect(ctrl.captureLine(body({ action: 'unmark' }), req(true))).resolves.toEqual({ msg: 1, groups: [] });
    await expect(ctrl.captureLine(body({ jPrivateGroupids: [] }), req(true))).resolves.toEqual({ msg: 1, groups: [] });
    expect(svc.captureLiveLine).toHaveBeenCalledTimes(3);
  });

  it('assigned-only: a mark filed in a Private Analysis Group is refused before any write', async () => {
    const { ctrl, svc } = build();
    await expect(ctrl.captureLine(body({ jPrivateGroupids: [GROUP] }), req(true))).rejects.toBeInstanceOf(ForbiddenException);
    await expect(ctrl.captureLine(body({ nPrivateGroupid: GROUP }), req(true))).rejects.toBeInstanceOf(ForbiddenException);
    expect(svc.captureLiveLine).not.toHaveBeenCalled();
  });

  it('members (no mark): a mark in a group is served as before', async () => {
    const { ctrl, svc } = build();
    await expect(ctrl.captureLine(body({ jPrivateGroupids: [GROUP] }), req(false))).resolves.toEqual({ msg: 1, groups: [] });
    expect(svc.captureLiveLine).toHaveBeenCalledTimes(1);
  });
});
