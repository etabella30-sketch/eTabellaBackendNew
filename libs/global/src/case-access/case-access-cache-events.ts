import { Controller, Optional } from '@nestjs/common';
import { MessagePattern, Payload } from '@nestjs/microservices';
import { CaseAccessGateService } from './case-access-gate';
import { CASE_ACCESS_CHANGED_TOPIC, CaseAccessChanged, readCaseAccessChanged } from './case-access-changed';

/** The part of the gate a CASE-ACCESS-CHANGED message touches. */
export type CaseAccessCacheForget = Pick<CaseAccessGateService, 'forget' | 'forgetCase' | 'forgetUser' | 'forgetAll'>;

/**
 * Task 30 fix round 1 (I2): drop the gate's cached answers a CASE-ACCESS-CHANGED message names: each named user in the
 * named case; everyone in the case when no user is named (a role changed); each named user everywhere when no case is
 * named; everything when neither is. The message never grants anything: at most the next request asks the database.
 */
export function forgetCaseAccessChange(gate: CaseAccessCacheForget | null | undefined, notice: CaseAccessChanged | null): void {
  if (!gate || !notice) return;
  if (notice.nCaseid && notice.userIds.length) for (const user of notice.userIds) gate.forget(user, notice.nCaseid);
  else if (notice.nCaseid) gate.forgetCase(notice.nCaseid);
  else if (notice.userIds.length) for (const user of notice.userIds) gate.forgetUser(user);
  else gate.forgetAll();
}

/**
 * Task 30 fix round 1 (I2): the shared CASE-ACCESS-CHANGED consumer for an app that runs the HTTP gate and has no
 * other handler for the topic (coreapi). An app that already handles the topic (realtime-server, its socket re-check)
 * calls forgetCaseAccessChange from that handler instead: one handler per topic per app.
 */
@Controller()
export class CaseAccessCacheEventsController {
  constructor(@Optional() private readonly gate?: CaseAccessGateService) {}

  @MessagePattern(CASE_ACCESS_CHANGED_TOPIC)
  async onCaseAccessChanged(@Payload() message: unknown): Promise<void> {
    forgetCaseAccessChange(this.gate, readCaseAccessChanged(message));
  }
}
