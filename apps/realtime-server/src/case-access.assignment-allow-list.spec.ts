import { Logger } from '@nestjs/common';
import { lastValueFrom, of } from 'rxjs';
import { CaseAccessInterceptor } from '@app/global/case-access';
import { caseAccessAssignmentRouteOf } from '@app/permissions';
import { FactsheetController } from '@app/rt-features/factsheet/http/factsheet.controller';
import { DocLinkController } from '@app/rt-features/doclink/http/doclink.controller';
import { FeedController } from './controllers/feed/feed.controller';
import { SessionController } from './controllers/session/session.controller';
import { RealtimeEntryController } from './controllers/session/realtime-entry.controller';
import { FactController } from './controllers/fact/fact.controller';
import { TranscriptController } from './controllers/transcript/transcript.controller';
import { IssueController } from './controllers/issue/issue.controller';

/*
 * Task 30 fix round 1 (C1, controller ruling 2026-12-06): realtime-server half of the allow-list check (see the coreapi
 * spec of the same name). The live session itself (the session gate) and the own FACT (the B1 own-work rule) are
 * served to an inactive + assigned person exactly as to a removed + assigned one; the rest of the case is refused.
 */
const U = '10000000-0000-4000-8000-000000000001';
const C = '20000000-0000-4000-8000-000000000001';
const S = '30000000-0000-4000-8000-000000000001';
const REVOKED_BODY = { message: 'You do not have access to this case.', cCode: 'case_access_revoked', nCaseid: C };

async function through(handler: Function, verdict: any, enforced: boolean) {
  const gate = { check: jest.fn(async () => verdict) };
  const req = { route: { path: '/x' }, query: { nCaseid: C, nSesid: S }, body: {}, etCaller: { userId: U, family: 'cloud-jwt', isPlatformAdmin: false } };
  const ctx: any = { getType: () => 'http', switchToHttp: () => ({ getRequest: () => req }), getHandler: () => handler };
  const handle = jest.fn(() => of('served'));
  const out = await lastValueFrom(new CaseAccessInterceptor(gate as any, { enforced: () => enforced }).intercept(ctx, { handle } as any))
    .then((value) => ({ served: true, value }), (e: any) => ({ served: false, status: e?.getStatus?.(), body: e?.getResponse?.() }));
  return { ...out, handlerRan: handle.mock.calls.length === 1 };
}

const INACTIVE_ASSIGNED = { kind: 'revoked', nCaseid: C };
const REMOVED_ASSIGNED = { kind: 'pass' };

const LIVE_SESSION: Array<[string, Function]> = [
  ['session/realtimedatabysesid', SessionController.prototype.getRealtimeSessionData],
  ['session/log/join', SessionController.prototype.joiningLog],
  ['session/activesession/detail', SessionController.prototype.getActiveSessionDetail],
  ['session/getSessionsByCaseId', SessionController.prototype.getSessionByCaseId],
  ['session/entry-status', RealtimeEntryController.prototype.status],
  ['feed/pages/total', FeedController.prototype.getTotalPages],
  ['feed/pages/data', FeedController.prototype.getList],
];
const OWN_FACT: Array<[string, Function]> = [
  ['fact/detail', FactController.prototype.getFactDetail],
  ['factsheet/detail', FactsheetController.prototype.detail],
  ['doclink/docdetail', DocLinkController.prototype.detail],
];
const REFUSED: Array<[string, Function]> = [
  ['transcript/get_transcripts (not the live session)', TranscriptController.prototype.gettranscripts],
  ['issue/issuelist', IssueController.prototype.getIssueList],
  ['fact/insertfact (creating needs an active membership)', FactController.prototype.insertfact],
];

describe('realtime-server: the assignment allow-list (Task 30 fix round 1, C1)', () => {
  beforeAll(() => jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined));
  afterAll(() => jest.restoreAllMocks());

  for (const enforced of [true, false]) {
    describe(`switch ${enforced ? 'on' : 'off'}`, () => {
      it.each([...LIVE_SESSION, ...OWN_FACT])('%s: inactive + assigned is served exactly as removed + assigned', async (_name, handler) => {
        expect(caseAccessAssignmentRouteOf(handler)).not.toBeNull();
        const inactive = await through(handler, INACTIVE_ASSIGNED, enforced);
        expect(inactive).toEqual(await through(handler, REMOVED_ASSIGNED, enforced));
        expect(inactive).toEqual({ served: true, value: 'served', handlerRan: true });
      });

      it.each(REFUSED)('%s: inactive + assigned is refused (403 revoked)', async (_name, handler) => {
        expect(caseAccessAssignmentRouteOf(handler)).toBeNull();
        expect(await through(handler, INACTIVE_ASSIGNED, enforced)).toEqual({ served: false, status: 403, body: REVOKED_BODY, handlerRan: false });
      });
    });
  }
});
