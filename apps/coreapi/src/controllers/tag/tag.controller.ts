import { Body, Controller, Get, InternalServerErrorException, Post, Query, UsePipes, ValidationPipe } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { assertCanChangeCaseObject, CaseAccessGateService } from '@app/global/case-access';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { TagService } from '../../services/tag/tag.service';
import { TagCreateReq, TagCreateRes, TagReq } from '../../interfaces/tag.interface';
import { CaseAccessSessionRoute, isObjectId } from '@app/permissions';

/** $1 = tag id, $2 = caller: one row when the tag is the caller's own (TagMaster.nUserid). */
export const TAG_OWN_SQL = `SELECT 1 FROM "TagMaster" tm WHERE tm."nTagid" = $1::uuid AND tm."nUserid" = $2::uuid LIMIT 1`;

@ApiBearerAuth('JWT')
@ApiTags('tag')
@Controller('tag')
export class TagController {


    constructor(private readonly tagService: TagService,
        private readonly db: DbService,
        private readonly gate: CaseAccessGateService) {
    }

    /**
     * Security finding V7 (permission audit 2026-12-08): et_tag_builder edits ('E') and deletes ('D') a tag by nTagid
     * alone, in whatever case it is. Anything but a create ('N') needs the tag to be the caller's own (tags are a
     * person's own rows, also for a person served by a session assignment alone), or the caller to be a platform admin
     * or an active member of the tag's case (contactdelete's rule). 400 without an id, 403 on a refusal, 500 when a
     * look-up fails; nothing is written before. `nMasterid` is the token user JwtMiddleware stamped.
     */
    private async assertCanChangeTag(body: TagCreateReq): Promise<void> {
        if (body?.permission === 'N') return;
        const nMasterid = (body as { nMasterid?: unknown })?.nMasterid;
        if (isObjectId(body?.nTagid) && isObjectId(nMasterid)) {
            let own: any;
            try {
                own = await this.db.rowQuery(TAG_OWN_SQL, [body.nTagid, nMasterid]);
            } catch (error) {
                own = { success: false, error };
            }
            if (!own?.success || !Array.isArray(own.data)) throw new InternalServerErrorException({ msg: -1, value: 'Could not check access to this case' });
            if (own.data.length > 0) return;
        }
        await assertCanChangeCaseObject(this.gate, this.db, 'tag', nMasterid, body?.nTagid,
            { required: 'A tag id is required', refused: 'You are not permitted to change this tag' });
    }

    @Post('tagBuilder')
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async tagBuilder(@Body() body: TagCreateReq): Promise<TagCreateRes> {
        await this.assertCanChangeTag(body);
        const res = await this.tagService.tagBuilder(body);
        return res;
    }

    @Get('taglist')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async taglist(@Query() query: TagReq): Promise<any> {
        return await this.tagService.taglist(query);
    }
}
