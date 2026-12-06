import { Controller, Optional } from '@nestjs/common';
import { MessagePattern, Payload } from '@nestjs/microservices';
import { CASE_ACCESS_CHANGED_TOPIC, CaseAccessGateService, forgetCaseAccessChange, readCaseAccessChanged } from '@app/global/case-access';
import { EventsGateway } from '../../events/events.gateway';

/**
 * Sign-in (LOGIN-VERIFY) or sign-out (SESSION-ENDED) on one browser, from authapi: tell the user's realtime
 * sockets, then close the ones on every other browser, so the live feed stops server-side even for a client that
 * ignores the event. The socket bound to the event's browser stays open.
 * CASE-ACCESS-CHANGED (Task 24, from coreapi and this server): re-check the named users' open session rooms now.
 */
@Controller()
export class AuthEventsController {
  constructor(private readonly gateway: EventsGateway, @Optional() private readonly gate?: CaseAccessGateService) { }

  @MessagePattern('LOGIN-VERIFY')
  onSignIn(@Payload() message: any) {
    return this.gateway.endOtherDevices(message?.data?.nMasterid, message?.data?.cBroweserid, 'LOGIN-VERIFY');
  }

  @MessagePattern('SESSION-ENDED')
  onSignOut(@Payload() message: any) {
    return this.gateway.endOtherDevices(message?.data?.nMasterid, message?.data?.cBroweserid, 'SESSION-ENDED');
  }

  /**
   * Task 24 fix round 1 (I3): the re-check is queued, not awaited, so this consumer group (LOGIN-VERIFY,
   * SESSION-ENDED) never waits behind a pass; recheckAccess never rejects and merges passes itself.
   */
  @MessagePattern(CASE_ACCESS_CHANGED_TOPIC)
  async onCaseAccessChanged(@Payload() message: unknown): Promise<void> {
    const notice = readCaseAccessChanged(message);
    if (!notice) return;
    // Task 30 fix round 1 (I2): this process's HTTP gate drops the answers the message names first.
    forgetCaseAccessChange(this.gate, notice);
    void this.gateway.recheckAccess(notice.userIds);
  }
}
