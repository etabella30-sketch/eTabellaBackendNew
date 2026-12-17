import { Body, Controller, Get, Post, Query, Req, Res } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { callerOf } from '@app/api-kernel';
import { CallerIsAdmin } from '@app/global/case-access';
import { CaseactivityService } from '../../services/caseactivity/caseactivity.service';
import { CaseLSReq, ConnectionsReq, dwdpathReq, ScanPaginationReq, UserLlogReq, UserLSReq } from '../../interfaces/caseactivity.interface';
import { query } from 'express';

@ApiBearerAuth('JWT')
@ApiTags('caseactivity')
@Controller('caseactivity')
export class CaseactivityController {

    @Get('attention-summary')
    async attentionSummary(@Query() query: Record<string, string>): Promise<any> {
        return this.caseactivityService.attentionSummary(query);
    }

    @Get('attention-documents')
    async attentionDocuments(@Query() query: Record<string, string>): Promise<any> {
        return this.caseactivityService.attentionDocuments(query);
    }

    constructor(private caseactivityService: CaseactivityService) { }

    @Get('getcasels')
    async getCasels(@Query() Query: CaseLSReq): Promise<any> {
        return this.caseactivityService.getCasels(Query);
    }

    @Get('getuserls')
    async getUserls(@Query() Query: UserLSReq): Promise<any> {
        return this.caseactivityService.getUserls(Query);
    }


    /** Your own log, or anyone's to a super admin (activity card D5 a, finding Y1). */
    @Get('getuserlog')
    async getUserlog(@Query() Query: UserLlogReq, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        return this.caseactivityService.getUserLog(Query, isAdmin);
    }

    @Get('getsessionls')
    async getSessionls(@Query() Query: UserLSReq): Promise<any> {
        return this.caseactivityService.getSessionls(Query);
    }


    @Get('getConnections')
    async getConnections(@Query() Query: ConnectionsReq): Promise<any> {
        return this.caseactivityService.getConnections(Query);
    }


    @Get('getBundledata')
    async getBundledata(@Query() Query: UserLSReq): Promise<any> {
        return this.caseactivityService.getBundledata(Query);
    }

    @Get('getScandata')
    async getScandata(@Query() Query: UserLSReq): Promise<any> {
        return this.caseactivityService.getScandata(Query);
    }

    @Get('getStoragedata')
    async getStorageSize(@Query() Query: UserLSReq): Promise<any> {
        return this.caseactivityService.getStorageSize(Query);
    }

    /** Per top-level Master Bundle folder: document count + byte total (Case Home). */
    @Get('getBundlesizes')
    async getBundleSizes(@Query() Query: UserLSReq): Promise<any> {
        return this.caseactivityService.getBundleSizes(Query);
    }

    @Get('scan_paginate')
    async getScan_paginate(@Query() query: ScanPaginationReq): Promise<any> {
        return await this.caseactivityService.getScan_paginate(query);
    }

    @Get('downlaodscan_paginate')
    async downlaodscan_paginate(@Query() query: ScanPaginationReq): Promise<any> {
        return await this.caseactivityService.downlaodscan_paginate(query);
    }


    /** The case export downlaodscan_paginate wrote; the service checks it against the verified caller (etCaller), never the query. */
    @Get('download')
    async downloadFile(@Query() query: dwdpathReq, @Req() req: unknown, @Res() res: Response, @CallerIsAdmin() isAdmin?: boolean) {
        return await this.caseactivityService.downloadFile(query, res, callerOf(req)?.userId, isAdmin);
    }

}
