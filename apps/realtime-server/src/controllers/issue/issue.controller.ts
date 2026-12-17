import { Body, Controller, Delete, Get, HttpException, HttpStatus, Param, Post, Put, Query, Req, UsePipes, ValidationPipe } from '@nestjs/common';
import { CheckNavigatedata, DeleteIssueCategoryParam, DeleteIssueDetailParam, GetAllFactList, GetIssueDetailsGroupedParam, GetIssueDetailsParam, GetQfactList, GetQmarkList, HighlightListParam, InsertHighlightsRequestBody, InsertIssueDetailRequestBody, IssueCategoryRequestBody, IssueListParam, IssueRequestBody, UpdateIssueDetailRequestBody, annotationsReq, catListParam, defaultSetupReq, deleteHighlightsParam, deleteHighlightsRequestBody, deleteIssueRequestBody, getAnnotHighlightEEP, getIssueAnnotationListBody, getLastIssueMDL, isseDetailByIdBody, issuedetaillist_by_issueidBody, removeMultipleHighlightsReq, updateDetailIssueNote, updateHighlightIssueIdsReq, issueSequenceParam, IssueByidParam, claimSequenceParam, qfactSequenceParam, qfactClaimSequenceParam, UpdateClaimRequestBody, deleteClaimRequestBody } from '../../interfaces/issue.interface';
import { IssueService } from '../../services/issue/issue.service';
import { ApiTags } from '@nestjs/swagger';
import { RealtimeRequest } from '../../middleware/realtime-auth.middleware';
import { CaseAccessAssignmentRoute, CaseAccessSessionRoute } from '@app/permissions';

/**
 * The acting user for the SPs that check ownership: the JWT user RealtimeAuthMiddleware put on the
 * request. Undefined (middleware not wired) makes IssueService refuse with msg -1.
 */
function callerOf(req: RealtimeRequest): string | undefined {
  return req?.user?.userId || undefined;
}
/** Finding S2 (owner 2026-12-11): issue/setdefault is retired; it answers 410 with this sentence. */
export const SETDEFAULT_RETIRED = 'This call is no longer used.';

@ApiTags('Issue')
@Controller('issue')
export class IssueController {
  constructor(private readonly issu: IssueService) {
  }

  // The claims + issues list (issuelist_V2) and the issue / claim writes the venue box relays (insertIssue, updateIssue,
  // deleteIssue, delete/multi/issue, insertCategory, qfact/sequence, qfact/claim/sequence, updateClaimDetail) are the
  // shared issues feature since Phase 9 of the shared-libraries plan (@app/rt-features/issues IssuesController over
  // IssuesService, mounted in realtime-server.module.ts).

  @Get('getIssueCategorylist')
  async getList(@Query() query: catListParam): Promise<any> {
    return await this.issu.getIssueCategory(query);
  }

  @Get('getissuedetails')
  async getIssueDetails(@Query() query: GetIssueDetailsParam, @Req() req: RealtimeRequest): Promise<any> {
    // The whole token user (id and admin flag): the mark read gate checks case / session membership.
    return this.issu.getIssueDetails(query, req?.user);
  }

  @Post('getIssueAnnot')
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getIssueDetailsAnnot(@Body() body: GetIssueDetailsGroupedParam): Promise<any> {
    return this.issu.getIssueDetailsAnnot(body);
  }

  @Get('issuelist')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getIssueList(@Query() query: IssueListParam): Promise<any> {
    return this.issu.getIssueList(query);
  }

  @Put('updateCategory')
  async updateIssueCategory(@Body() body: IssueCategoryRequestBody, @Req() req: RealtimeRequest): Promise<any> {
    return this.issu.handleIssueCategory(body, 'U', callerOf(req));
  }

  @Delete('deleteCategory')
  async deleteIssueCategory(@Body() body: DeleteIssueCategoryParam, @Req() req: RealtimeRequest): Promise<any> {
    console.log('deleteCategory')
    return this.issu.deleteIssueCategory(body, callerOf(req));
  }

  @Post('insertIssueDetail')
  async insertIssueDetail(@Body() body: InsertIssueDetailRequestBody, @Req() req: RealtimeRequest): Promise<any> {
    console.log('insertIssueDetail', body)
    return this.issu.executeIssueDetailOperation(body, 'I', callerOf(req));
  }

  @Post('insertHighlights')
  @CaseAccessAssignmentRoute('quick mark in the live session: the session gate decides (assertCanAddQuickMark)')
  async insertHighlights(@Body() body: InsertHighlightsRequestBody, @Req() req: RealtimeRequest): Promise<any> {
    console.log('insertIssueDetail', body)
    // The whole token user (id and admin flag): the quick mark gate checks session visibility.
    return this.issu.insertHighlights(body, 'I', req?.user);
  }

  @Post('removemultihighlights')
  @CaseAccessAssignmentRoute('own quick marks: the B1 own-work rule decides (assertCanChangeCaseObjectsAsTeam)')
  async removemultihighlights(@Body() body: removeMultipleHighlightsReq, @Req() req: RealtimeRequest): Promise<any> {
    console.log('insertIssueDetail', body)
    return this.issu.removemultihighlights(body, req?.user);
  }

  @Delete('deleteHighlights')
  async deleteHighlights(@Body() body: deleteHighlightsParam, @Req() req: RealtimeRequest): Promise<any> {
    // The whole token user: the shared owner rule lets the owner or a platform admin delete (7b / D8).
    return this.issu.deleteHighlights(body, 'D', req?.user);
  }

  @Get('GetHighlightList')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async GetHighlightList(@Query() query: HighlightListParam): Promise<any> {
    return this.issu.GetHighlightLists(query);
  }
  @Put('updateIssueDetail')
  async updateIssueDetail(@Body() body: UpdateIssueDetailRequestBody, @Req() req: RealtimeRequest): Promise<any> {
    //fdfdg
    return this.issu.executeIssueDetailOperation(body, 'U', callerOf(req));
  }

  @Delete('deleteIssueDetail')
  async deleteIssueDetail(@Body() body: DeleteIssueDetailParam, @Req() req: RealtimeRequest): Promise<any> {
    return this.issu.executeIssueDetailOperation(body, 'D', callerOf(req));
  }

  /////////////////////////// new API for issue details

  @Get('getIssueDetailByIssueId')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getIssueDetailbyIsuseid(@Query() query: issuedetaillist_by_issueidBody): Promise<any> {
    return this.issu.getIssueDetailby_issue_id(query);
  }

  @Get('getIssueAnnotationList')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getIssueAnnotationList(@Query() query: getIssueAnnotationListBody): Promise<any> {
    return this.issu.getIssueAnnotationList(query);
  }

  @Get('getIssueDetailById')
  @UsePipes(new ValidationPipe({ transform: true }))
  async getIssueDetailById(@Query() query: isseDetailByIdBody, @Req() req: RealtimeRequest): Promise<any> {
    return this.issu.getIssueDetailById(query, req?.user);
  }

  // GET dynamiccombo (the code tables) is the shared code-tables feature since Phase 10 of the shared-libraries plan
  // (@app/rt-features/code-tables RealtimeCodeTableController over CodeTableService, mounted in realtime-server.module.ts).

  @Post('updateHighlightIssueIds')
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async updateHighlightIssueIds(@Body() body: updateHighlightIssueIdsReq, @Req() req: RealtimeRequest): Promise<any> {
    console.log('insertIssueDetail', body)
    return this.issu.updateHighlightIssueIds(body, callerOf(req));
  }

  @Get('getLastIssue')
  @UsePipes(new ValidationPipe({ transform: true }))
  async getArrengedIssue(@Query() query: getLastIssueMDL): Promise<any> {
    return this.issu.FilterLastSelecedIssued(query);
  }

  @Post('annothighlightexport')
  async getAnnotHighlightExport(@Body() body: getAnnotHighlightEEP, @Req() req: RealtimeRequest): Promise<any> {
    // 403 unless the token user can see nSessionid and it belongs to nCaseid (see IssueService).
    return this.issu.getAnnotHighlightExport(body, req?.user);
  }

  @Post('getannotationofpages')
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getAnnotationOfPages(@Body() body: getIssueAnnotationListBody): Promise<any> {
    return this.issu.getAnnotationOfPages(body);
  }

  @Post('deletedemoissuedetail')
  async deletedemoissuedetail(@Body() body: any, @Req() req: RealtimeRequest): Promise<any> {
    console.log('deleteCategory')
    // Task 19: the token user must be a member of body.nCaseid (see IssueService.deleteDemoIssueDetails).
    return this.issu.deleteDemoIssueDetails(body, callerOf(req));
  }

  @Post('setdefault')
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async serverBuilder(@Body() _body: defaultSetupReq): Promise<never> {
    // Finding S2 (owner 2026-12-11: retire it): this ran et_realtime_handle_issue_detail 'U' (the Mark update) with a
    // body that can never name a Mark, so it saved nothing, answered "Updated" and read the colour of any issue by
    // nLID. No client calls it. The DTO stays so a body naming a Mark is still a 400; nothing reaches the database.
    throw new HttpException({ msg: -1, value: SETDEFAULT_RETIRED, message: SETDEFAULT_RETIRED }, HttpStatus.GONE);
  }

  @Post('update/issuedetail/note')
  async updateIssueNote(@Body() body: updateDetailIssueNote, @Req() req: RealtimeRequest): Promise<any> {
    try {
      return await this.issu.updateIssueDetailNote(body, callerOf(req));
    } catch (error) {
      // Task 19: the mark change gate's 400 / 403 / 500 leave as HTTP errors (fixed text); anything else as before.
      if (error instanceof HttpException) throw error;
      return { msg: -1, error: error.message };
    }

  }

  @Get('issuedetail/annotations')
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getIssueAnnots(@Query() query: annotationsReq): Promise<any> {
    return this.issu.getIssueDetail(query);
  }

  @Get('qfacts/list')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getQfactList(@Query() query: GetQfactList): Promise<any> {
    return await this.issu.getQfactList(query);
  }

  @Get('qmarks/list')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getQmarkList(@Query() query: GetQmarkList): Promise<any> {
    return await this.issu.getQmarkList(query);
  }

  @Get('all/facts/list')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getAllFactList(@Query() query: GetAllFactList): Promise<any> {
    return await this.issu.getAllFactList(query);
  }

  @Get('navigate/checkdata')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async checkNavigatedata(@Query() query: CheckNavigatedata): Promise<any> {
    return this.issu.checkNavigatedata(query);
  }

  @Get('detail')
  @UsePipes(new ValidationPipe({ transform: true }))
  @CaseAccessSessionRoute('session', 'live session: a person with no active team row is served only on a session they are assigned to (Task 31, B1 + SESSION_ACCESS_SQL)')
  async getIssuebyid(@Query() query: IssueByidParam): Promise<any> {
    return this.issu.getIssuebyid(query);
  }

  @Post('sequence')
  async issueSecquence(@Body() body: issueSequenceParam, @Req() req: RealtimeRequest): Promise<any> {
    // Task 19: every issue named must be on a case the token user may change (see IssueService.issueSequence).
    return this.issu.issueSequence(body, callerOf(req));
  }


  @Post('claim/sequence')
  async claimSecquence(@Body() body: claimSequenceParam, @Req() req: RealtimeRequest): Promise<any> {
    // Task 19: every claim named must be on a case the token user may change (see IssueService.claimSequence).
    return this.issu.claimSequence(body, callerOf(req));
  }

  

  @Delete('deleteClaim')
  async deleteClaimDetail(@Body() body: deleteClaimRequestBody, @Req() req: RealtimeRequest): Promise<any> {
    return this.issu.deleteClaim(body, callerOf(req));
  }
}
