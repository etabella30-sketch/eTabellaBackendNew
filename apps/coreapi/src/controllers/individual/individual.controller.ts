import { BadRequestException, Body, Controller, Get, Post, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { IndividualService } from '../../services/individual/individual.service';
import { DocinfoReq, DocinfoRes, fetchTabDataReq, getTabReq, hyperlinkFileReq, linkexplorerReq, locationShareToUsers, toolbarDataReq, updateBundleDetailRotation, updateShareLink } from '../../interfaces/individual.interface';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanReadCaseObjects, CaseAccessGateService } from '@app/global/case-access';
import { jsonIdList } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('individual')
@Controller('individual')
export class IndividualController {
    // db / gate: Nest injects both (DbService from SharedModule, CaseAccessGateService from CaseAccessModule); the `?`
    // only lets the specs that build the controller by hand leave them out. Without them the tabinfo gate fails closed.
    constructor(private readonly individualService: IndividualService,
        private readonly db?: DbService,
        private readonly gate?: CaseAccessGateService) {
    }


    @Get('tabinfo')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getCaseDetail(@Query() query: fetchTabDataReq): Promise<any> {
        // Task 20: public.et_individual_tabs answers each document's name and storage path by id alone, in any case. jFiles
        // (a JSON array of document ids, or one JSON string, as the SP's jsonb `@>` reads it) may name only documents of
        // cases the token user (nMasterid, stamped by JwtMiddleware) may read: a platform admin, or an active member whose
        // access has not ended. An empty list names nothing and is answered by the SP as before.
        const ids = jsonIdList(query?.jFiles, true);
        if (!ids) throw new BadRequestException({ msg: -1, value: 'Document ids are required' });
        if (ids.length) {
            await assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'document', ids }], 'You are not permitted to read these documents');
        }
        return await this.individualService.getTabData(query);
    }





    @Get('gettab')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getfetchtab(@Query() query: getTabReq): Promise<any> {
        return await this.individualService.getTab(query);
    }


    @Get('getDocinfo')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getDocinfo(@Query() query: DocinfoReq): Promise<DocinfoRes> {
        return await this.individualService.getDocinfo(query);
    }





    @Get('globannots')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getglobalannotas(@Query() query: DocinfoReq): Promise<DocinfoRes> {
        return await this.individualService.getglobalannotas(query);
    }


    @Post('updaterotation')
    async updateRotation(@Body() body: updateBundleDetailRotation): Promise<any> {
        return await this.individualService.updateRotation(body);
    }


    @Get('incomming/factlinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getIncommingFactLinks(@Query() query: linkexplorerReq): Promise<DocinfoRes> {
        return await this.individualService.getLinks(query, 'linkexplorer_incomming_factlinks');
    }

    @Get('incomming/doclinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getIncommingDocLink(@Query() query: linkexplorerReq): Promise<DocinfoRes> {
        return await this.individualService.getLinks(query, 'linkexplorer_incomming_doclinks');
    }



    @Get('outgoing/factlinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getOutgoingFactLinks(@Query() query: linkexplorerReq): Promise<DocinfoRes> {
        return await this.individualService.getLinks(query, 'linkexplorer_outgoing_factlinks');
    }

    @Get('outgoing/doclinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getOutgoingDocLink(@Query() query: linkexplorerReq): Promise<DocinfoRes> {
        return await this.individualService.getLinks(query, 'linkexplorer_outgoing_doclinks');
    }


    @Post('updatesharelink')
    async updateShareLink(@Body() body: updateShareLink): Promise<any> {
        return await this.individualService.updateShareLink(body);
    }


    @Post('locationshare/sharetousers')
    async locationshareSharetousers(@Body() body: locationShareToUsers): Promise<any> {
        return await this.individualService.locationshareSharetousers(body);
    }


    @Get('locationshare/sharedusers')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getSharesUsers(@Query() query: linkexplorerReq): Promise<DocinfoRes> {
        return await this.individualService.getSharesUsers(query);
    }

    @Get('gethyperlinkfile')
    @UsePipes(new ValidationPipe({ transform: true }))
    async gethyperlinkfile(@Query() query: hyperlinkFileReq): Promise<any> {
        return await this.individualService.getHyperLinkFiles(query);
    }


    @Get('toolbar/data')
    @UsePipes(new ValidationPipe({ transform: true }))
    async getToolbarData(@Query() query: toolbarDataReq): Promise<any> {
        return await this.individualService.getToolbarData(query);
    }
}
