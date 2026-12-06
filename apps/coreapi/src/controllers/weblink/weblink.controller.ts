import { BadRequestException, Body, Controller, Get, Post, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { WeblinkService } from '../../services/weblink/weblink.service';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { getWebdata, InsertWeb, resDeleteWeb, webDelete, webListbyids } from '../../interfaces/web.interface';
import { query } from 'express';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObjectsAsTeam, assertCanReadCaseObjects, CallerIsAdmin, CaseAccessGateService } from '@app/global/case-access';
import { jsonIdList, WEBLINK_OWNER_SESSION_ASSIGNED_SQL } from '@app/permissions';
import { assertCanAddWebLink } from '../../services/weblink/weblink-create-gate';
import { CaseAccessAssignmentRoute } from '@app/permissions';

/** et_web_delete's own refusal words for a caller who is not the link's owner (Task 26 reuses them for the team rule). */
const WEB_DELETE_REFUSED = 'You do not have a permission for delete';

@ApiBearerAuth('JWT')
@ApiTags('weblink')
@Controller('weblink')
export class WeblinkController {
    constructor(private weblinkserivce: WeblinkService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {

    }

    @Post('insertweb')
    @UsePipes(new ValidationPipe({ transform: true }))
    async insertWeb(@Body() body: InsertWeb, @CallerIsAdmin() isAdmin?: boolean): Promise<any> {
        // et_web_insert stores the link under the document's case and shares it: the token user (nMasterid, stamped
        // by JwtMiddleware) must be able to add to that case first. Task 19.
        await assertCanAddWebLink(this.db, this.gate, body?.nMasterid, body?.nBDid, isAdmin);
        let res = await this.weblinkserivce.insertWeb(body);
        if (res && res.nWebid) {
            return {
                msg: 1,
                value: 'Weblink inserted successfully',
                nWebid: res["nWebid"]
            }
        } else {
            return {
                msg: -1,
                value: 'Weblink not inserted successfully. Webid not found.',
                error: res
            }
        }
    }

    @Get('getwebData')
    async getWebData(@Query('url') url: string, @Query('nCaseid') nCaseid: number): Promise<any> {
        console.log('TEST LOCAL')
        return await this.weblinkserivce.getURLData(url, nCaseid);

        // res.favicon = await this.weblinkserivce.getFavicon(url);
        // res.screenshot = await this.weblinkserivce.getScreenshot(url,nCaseid);

    }


    @Get('getweblinklist')
    @UsePipes(new ValidationPipe({ transform: true }))    
    @UseInterceptors(LogInterceptor)
    @ApiId(77)
    async getWebLinkList(@Query() query: webListbyids): Promise<any> {
        // Task 20: public.et_web_link_list answers every jWebids link (URL, title, note, image) and who it is shared
        // with, by id alone, in any case. jWebids (a JSON array of web link ids; the SP's jsonb_array_elements_text reads
        // no other shape) may name only links of cases the token user (nMasterid, stamped by JwtMiddleware) may read: a
        // platform admin, or an active member whose access has not ended. Outside the try/catch below, which would
        // answer a refusal as 200. An empty list names nothing: the SP as before.
        const ids = jsonIdList(query?.jWebids);
        if (!ids) throw new BadRequestException({ msg: -1, value: 'Web link ids are required' });
        if (ids.length) {
            await assertCanReadCaseObjects(this.gate, this.db, query?.nMasterid, [{ kind: 'webLink', ids }], 'You are not permitted to read these web links');
        }
        try {
            query['ref'] = 2;
            let res = await this.weblinkserivce.getWebLinkList(query);
            return res;
        } catch (error) {
            return [{ msg: -1, value: 'Error in fetching weblink list', error: error }]
        }
    }


    @Post('deleteweb')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessAssignmentRoute('own web link: the B1 own-work rule decides (assertCanChangeCaseObjectsAsTeam)')
    async deleteWeb(@Body() body: webDelete): Promise<resDeleteWeb> {
        // Task 26 (C1 writes, audit §3.2): et_web_delete deletes for the link's owner in any case. Before it, the token
        // user (nMasterid, stamped by JwtMiddleware) must be a platform admin, an ACTIVE member of the link's case, or
        // its owner assigned to a session of that case; then the access limit of that case. A refusal is a 403 in the
        // SP's own owner words; the SP's owner rule still runs after.
        await assertCanChangeCaseObjectsAsTeam(this.gate, this.db, 'webLink', body?.nMasterid, [body?.nWebid], WEBLINK_OWNER_SESSION_ASSIGNED_SQL, WEB_DELETE_REFUSED);
        let res = await this.weblinkserivce.deleteWeb(body);
        return res[0];
    }
}
