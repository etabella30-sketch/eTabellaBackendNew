import { Controller } from '@nestjs/common';
import { UploadService } from '../services/upload/upload.service';
import { Ctx, KafkaContext, MessagePattern, Payload } from '@nestjs/microservices';
import { IndexService } from '../services/index/index.service';
import { UsersService } from '../services/users/users.service';
import { PaginationService } from '../services/pagination/pagination.service';
import { BatchfileService } from '../services/batchfile/batchfile.service';
import { ExportService } from '../services/export/export.service';
import { RealtimeService } from '../services/realtime/realtime.service';
import { CASE_ACCESS_CHANGED_TOPIC, readCaseAccessChanged } from '@app/global/case-access';
import { EventsGateway } from '../events/events.gateway';
@Controller()
export class SocketController {

  constructor(private readonly upload: UploadService, private readonly index: IndexService, private user: UsersService, private readonly pagination: PaginationService,
    private readonly batchfile: BatchfileService, private readonly fileexport: ExportService, private readonly realtime: RealtimeService,
    private readonly gateway: EventsGateway) { }




  @MessagePattern('upload-response')
  handeAuth2(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for upload-response: `, message);
    // handle notification
    this.upload.emitMsg(message);
  }

  @MessagePattern('EXPORT-EXCEL-RESPONCE')
  handleExportExcel(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for EXPORT-EXCEL-RESPONCE: `, message);
    // handle notification
    this.upload.emitMsg(message, 'EXPORT-EXCEL-RESPONCE');
  }


  @MessagePattern('index-response')
  handeAuth3(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for index-response: `, message);
    // handle notification
    this.index.emitMsg(message);
  }




  @MessagePattern('LOGIN-VERIFY')
  onUserVerify(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for index-response: `, message);
    // handle notification
    this.user.emitMsg(message);
  }

  @MessagePattern('SESSION-ENDED')
  onUserSignOut(@Payload() message: any) {
    // Sign-out on one browser ends the user's other devices (authapi AuthService.signOut).
    return this.user.emitMsg(message, 'SESSION-ENDED');
  }
  @MessagePattern('pagination-response')
  handeAuth4(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for pagination-response: `, message);
    // handle notification
    this.pagination.emitMsg(message);
  }


  @MessagePattern('batchfile-response')
  handeAuth5(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for batchfile-response: `, message);
    // handle notification
    this.batchfile.emitMsg(message);
  }


  @MessagePattern('export-response')
  handeAuth6(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for export-response: `, message);
    // handle notification
    this.fileexport.emitMsg(message);
  }

  @MessagePattern('hyperlink-response')
  handleHyperlink(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for hyperlink-response: `, message);
    // handle notification
    this.upload.emitMsg(message, 'hyperlink-response');
  }

  @MessagePattern('realtime-response')
  realtimelink(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for realtime-response: `, message);
    // handle notification
    this.realtime.emitMsg(message);
  }

  @MessagePattern('download-message')
  downloadMessages(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for upload-response: `, message);
    // handle notification
    this.upload.emitMsg(message, 'download-message');
  }



  @MessagePattern('factsheet-comments')
  factCommentMsg(@Payload() message: any, @Ctx() context: KafkaContext) {
    console.log(`Received message for factsheet-comments: `, message);
    // handle notification
    this.realtime.emitCommentMsg(message);
  }

  @MessagePattern('private-groups-changed')
  privateGroupsChanged(@Payload() message: unknown) {
    return this.realtime.emitPrivateGroupsChanged(message);
  }

  /**
   * Task 24 (from coreapi and realtime-server): re-check the named users' open Presentation / FACT comment rooms now.
   * Fix round 1 (I3): the pass is queued, not awaited, so this consumer (LOGIN-VERIFY, comments, notifications share
   * it) never waits behind a re-check; recheckAccess never rejects.
   */
  @MessagePattern(CASE_ACCESS_CHANGED_TOPIC)
  async onCaseAccessChanged(@Payload() message: unknown): Promise<void> {
    const notice = readCaseAccessChanged(message);
    if (!notice) return;
    void this.gateway.recheckAccess(notice.userIds);
  }

}
