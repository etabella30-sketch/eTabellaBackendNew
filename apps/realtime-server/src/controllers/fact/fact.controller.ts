import { assertSaveStage, saveRefusal } from '@app/global/db/pg/save-transaction';
import {
  Body,
  Controller,
  ForbiddenException,
  Get,
  HttpException,
  Param,
  Post,
  Query,
  Req,
  UsePipes,
  ValidationPipe,
} from '@nestjs/common';
import { ApiTags } from '@nestjs/swagger';
import { Request } from 'express';
import { FactService, singleCallSave } from '../../services/fact/fact.service';
import { markWriteKey, onceWithinWindow } from '../../services/fact/mark-dedupe';
import type { RealtimeRequest } from '../../middleware/realtime-auth.middleware';
// import { FactFgaService } from '../../services/fact-fga/fact-fga.service';
import {
  FactDetailReq,
  factDetailSingle,
  InsertFact,
  InsertQuickFact,
  quickfactUpdate,
  UpdatePermissionsRequestBody,
} from '../../interfaces/fact.interface';
import {
  deleteHighlightsRequestBody,
  InsertHighlightsRequestBody,
} from '../../interfaces/issue.interface';
import { MarkWrite } from '../../interceptors/mark-write.interceptor';
import { SaveTiming } from './save-timing';
import { CaptureTiming } from '../../services/fact/live-qfact-timing';
import { LiveQfactCaptureRequest, LiveQfactContextRequest } from '../../interfaces/live-qfact-capture.dto';
import { CaseAccessAssignmentRoute, CaseAccessSessionRoute, requestIsAssignedOnly } from '@app/permissions';

// @MarkWrite (live mark sync, user decision 2026-10-05): after a successful write, the people who can see the mark
// are told that the marks of its session changed (interceptors/mark-write.interceptor.ts).

@ApiTags('fact')
@Controller('fact')
export class FactController {
  constructor(
    private factservice: FactService,
    // private factFgaService: FactFgaService,
  ) {}
  @Get('livecapture-context')
  @CaseAccessSessionRoute('session', 'Quick Mark capture context of the assigned session: a person with no active team row may capture only on a session they are assigned to (Task 31 fix round 2, fix1-M1)')
  @UsePipes(new ValidationPipe({transform:true,whitelist:true,forbidNonWhitelisted:true}))
  liveCaptureContext(@Query() query: LiveQfactContextRequest, @Req() req: RealtimeRequest) {
    return this.factservice.liveCaptureContext(query,req.user);
  }

  @Post('captureline')
  @CaseAccessSessionRoute('session', 'own QFACT by Quick Mark on the assigned session: a person with no active team row may capture only unshared (no Private Analysis Group) on a session they are assigned to (Task 31 fix round 2, fix1-M1)')
  @UsePipes(new ValidationPipe({transform:true,whitelist:true,forbidNonWhitelisted:true}))
  async captureLine(@Body() body: LiveQfactCaptureRequest, @Req() req: RealtimeRequest) {
    // Team only (Task 31 fix round 2): a caller here only through a session assignment may not file the QFACT in a
    // Private Analysis Group, the one way a capture shares it. Nothing is written.
    if (requestIsAssignedOnly(req) && body?.action === 'mark'
      && ((Array.isArray(body?.jPrivateGroupids) && body.jPrivateGroupids.length > 0) || (body?.nPrivateGroupid !== undefined && body?.nPrivateGroupid !== null))) {
      throw new ForbiddenException({ msg: -1, value: 'A QFACT on an assigned session cannot be filed in a Private Analysis Group' });
    }
    // Where the capture's time goes, as a Server-Timing header (live-qfact-timing.ts).
    const timing = new CaptureTiming();
    try { return await this.factservice.captureLiveLine(body,req.user,timing); }
    finally { timing.send(req.res); }
  }
  @Get('detail')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
  async getFactDetail(@Query() query: FactDetailReq): Promise<any> {
    return this.factservice.getFactDetailById(query);
  }

  @Post('quickfactupdate')
  @MarkWrite({ kind: 'F', op: 'update', idFrom: 'body.nFSid' })
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
  async quickfactupdate(@Body() body: quickfactUpdate, @Req() req?: RealtimeRequest): Promise<any> {
    return this.factservice.quickfactUpdate(body, req?.user);
  }

  @Get('factcontact')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
  async getFactContact(@Query() query: factDetailSingle): Promise<any> {
    return this.factservice.getFactcontact(query);
  }
  @Get('factshared')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
  async getFactshared(@Query() query: factDetailSingle): Promise<any> {
    return this.factservice.getFactshared(query);
  }

  @Post('insertquickfact')
  @CaseAccessSessionRoute('session', 'own FACT on the assigned session: a person with no active team row may create only an unshared fact on a session they are assigned to (Task 31 fix round 2, fix1-M1; fact-create.ts)')
  @MarkWrite({ kind: 'F', op: 'insert', idFrom: 'reply.nFSid' })
  @UsePipes(new ValidationPipe({ transform: true }))
  async insertQuickfact(@Body() body: InsertQuickFact, @Req() req: RealtimeRequest): Promise<any> {
    return onceWithinWindow(markWriteKey('insertquickfact', req.user?.userId, body), () => this.insertQuickfactOnce(body, req));
  }

  private async insertQuickfactOnce(body: InsertQuickFact, req: RealtimeRequest): Promise<any> {
    const timing = new SaveTiming();
    try {
      if (singleCallSave()) {
        // One database call for the whole save (FACT_SAVE_SINGLE_CALL, 2026-11-03).
        const saved = assertSaveStage(await this.factservice.saveFactSingleCall('quick', body, req.user));
        timing.step('save');
        return { msg: 1, value: 'Quick fact inserted successfully', nFSid: saved.nFSid, color: saved.color };
      }
      const res = assertSaveStage(await this.factservice.insertQuickFact(body, req.user));
      timing.step('fact');
      if (res && res.nFSid) {
        body['nFSid'] = res.nFSid;
        assertSaveStage(await this.factservice.insertFactDetail(body));
        timing.step('detail');
        assertSaveStage(await this.factservice.insertFactissues(body));
        timing.step('issues');
        assertSaveStage(await this.factservice.insertFactcontact(body));
        timing.step('contacts');
        assertSaveStage(await this.factservice.insertFactteam(body));
        timing.step('team');
        await this.factservice.markAsTranscriptIfPublished(body.nSesid, res.nFSid);
        timing.step('published');
        return {
          msg: 1,
          value: 'Quick fact inserted successfully',
          nFSid: res['nFSid'],
          color: res['color'],
        };
      } else {
        return {
          msg: -1,
          value: 'Quick fact not inserted successfully',
          error: res.error,
        };
      }
    } catch (error) {
      // The create gate's 403 / 500 must reach the client, not become a 200.
      if (error instanceof HttpException) throw error;
      return {
        msg: -1,
        value: 'Quick fact not inserted successfully',
        error: error,
      };
    } finally {
      timing.send(req.res);
    }
  }

  @Post('insertfact')
  @CaseAccessSessionRoute('session', 'own FACT on the assigned session: a person with no active team row may create only an unshared fact on a session they are assigned to (Task 31 fix round 2, fix1-M1; fact-create.ts)')
  @MarkWrite({ kind: 'F', op: 'insert', idFrom: 'reply.nFSid' })
  @UsePipes(new ValidationPipe({ transform: true }))
  async insertfact(@Body() body: InsertFact, @Req() req: RealtimeRequest): Promise<any> {
    return onceWithinWindow(markWriteKey('insertfact', req.user?.userId, body), () => this.insertfactOnce(body, req));
  }

  private async insertfactOnce(body: InsertFact, req: RealtimeRequest): Promise<any> {
    const timing = new SaveTiming();
    try {
      if (singleCallSave()) {
        // One database call for the whole save (FACT_SAVE_SINGLE_CALL, 2026-11-03).
        const saved = await this.factservice.saveFactSingleCall('full', body, req.user);
        timing.step('save');
        const refusedShare = saveRefusal(saved);
        if (refusedShare) return refusedShare;
        const ok = assertSaveStage(saved);
        return { msg: 1, value: 'Fact inserted successfully', nFSid: ok.nFSid, color: ok.color };
      }
      const inserted = await this.factservice.insertFact(body, req.user);
      timing.step('fact');
      // R4-009: a rule's refusal (a share list on a convert, a recipient off the team) answers its own words.
      const refused = saveRefusal(inserted);
      if (refused) return refused;
      const res = assertSaveStage(inserted);
      if (res && res.nFSid) {
        body['nFSid'] = res.nFSid;
        assertSaveStage(await this.factservice.insertFactDetail(body));
        timing.step('detail');
        await this.factservice.saveReviewStatus(res.nFSid, body.nRv);
        timing.step('review');
        assertSaveStage(await this.factservice.insertFactlink(body));
        timing.step('links');
        assertSaveStage(await this.factservice.insertFactissues(body));
        timing.step('issues');
        assertSaveStage(await this.factservice.insertFactcontact(body));
        timing.step('contacts');
        assertSaveStage(await this.factservice.insertFacttask(body));
        timing.step('tasks');
        assertSaveStage(await this.factservice.insertFactteam(body));
        timing.step('team');
        await this.factservice.markAsTranscriptIfPublished(body.nSesid, res.nFSid);
        timing.step('published');
        return {
          msg: 1,
          value: 'Fact inserted successfully',
          nFSid: res['nFSid'],
          color: res['color'],
        };
      } else {
        return {
          msg: -1,
          value: 'Fact not inserted successfully',
          error: res.error,
        };
      }
    } catch (error) {
      // The create gate's 403 / 500 must reach the client, not become a 200.
      if (error instanceof HttpException) throw error;
      return { msg: -1, value: 'Fact not inserted successfully', error: error };
    } finally {
      timing.send(req.res);
    }
  }

  @Get('facttask')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
  async getFacttask(@Query() query: factDetailSingle): Promise<any> {
    try {
      const res = await this.factservice.getFacttask(query);
      return res;
    } catch (error) {
      // The view gate's 403 / 404 / 500 must reach the client, not become a 200.
      if (error instanceof HttpException) throw error;
      return { msg: -1, value: error.message, error: error };
    }
  }

  @Post('insertHighlights')
  @MarkWrite({ kind: 'Q', op: 'insert', idFrom: 'reply.nHid' })
  @CaseAccessAssignmentRoute('quick mark in the live session: the session gate decides (assertCanAddQuickMark)')
  async insertHighlights(
    @Body() body: InsertHighlightsRequestBody,
    @Req() req: RealtimeRequest,
  ): Promise<any> {
    // The quick mark gate's 403 / 500 propagates (no try/catch here).
    return this.factservice.insertHighlights(body, 'I', req.user);
  }

  @Post('deleteHighlights')
  @MarkWrite({ kind: 'Q', op: 'delete', idFrom: 'body.nHid' })
  @CaseAccessAssignmentRoute('own quick marks: the B1 own-work rule decides (assertCanChangeCaseObjectsAsTeam)')
  async deleteHighlights(
    @Body() body: deleteHighlightsRequestBody,
    @Req() req: Request,
  ): Promise<any> {
    return this.factservice.deleteHighlights(body, 'D', !!req['isAdmin']);
  }

  // @Post('update/permissions')
  // async updatePermissions(
  //   @Body() body: UpdatePermissionsRequestBody,
  // ): Promise<any> {
  //   return this.factservice.updatePermissions(body);
  // }

  // @Get('permissions/:nFactid')
  // async getPermissions(
  //   @Param('nFactid') nFactid: string,
  //   @Query('userIds') userIds: string,
  // ): Promise<any> {
  //   const users = userIds.split(',').map((id) => ({ nUserid: id }));
  //   const perms = await this.factservice.getPermissions(nFactid, users);
  //   return { msg: 1, value: perms };
  // }

  // @Get('permissions-json/:userId')
  // @UsePipes(new ValidationPipe({ transform: true }))
  // async getFactPermissionsJson(
  //   @Param('userId') userId: string,
  //   @Query('consistency') consistency?: 'fully-consistent' | 'best-effort',
  // ): Promise<any> {
  //   try {
  //     const permissions = await this.factFgaService.getFactPermissionsJson(
  //       userId,
  //       consistency || 'fully-consistent',
  //     );
  //     return {
  //       msg: 1,
  //       value: permissions,
  //     };
  //   } catch (error) {
  //     return {
  //       msg: -1,
  //       value: 'Failed to get fact permissions',
  //       error: error.message,
  //     };
  //   }
  // }

  // @Get('users-permissions/:factId')
  // @UsePipes(new ValidationPipe({ transform: true }))
  // async getFactUserPermissions(
  //   @Param('factId') factId: string,
  // ): Promise<any> {
  //   try {
  //     const userPermissions = await this.factFgaService.getFactUserPermissions(factId);
  //     return {
  //       msg: 1,
  //       value: userPermissions,
  //     };
  //   } catch (error) {
  //     return {
  //       msg: -1,
  //       value: 'Failed to get fact user permissions',
  //       error: error.message,
  //     };
  //   }
  // }
  
}
