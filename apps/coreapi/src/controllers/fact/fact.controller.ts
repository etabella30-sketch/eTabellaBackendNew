import { assertSaveStage, saveRefusal } from '@app/global/db/pg/save-transaction';
import { Body, Controller, Get, HttpException, HttpStatus, Post, Query, Req, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import type { Request } from 'express';
import { callerOf } from '@app/api-kernel';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { FactService } from '../../services/fact/fact.service';
import { addhighlight, factConvertMDL, factDetail, factDetailSingle, factNoteUpdateReq, factUpdate, highlightDelete, InsertFact, InsertFactV2, InsertQuickFact, InsertQuickFactV2, quickfactUpdate, resInsertFact } from '../../interfaces/fact.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { CaseAccessAssignmentRoute, CaseAccessSessionRoute } from '@app/permissions';

@ApiBearerAuth('JWT')
@ApiTags('fact')
@Controller('fact')
export class FactController {
    constructor(private readonly factservice: FactService) {
    }


    @Post('insertfact')
    @UsePipes(new ValidationPipe({ transform: true }))
    async insertfact(@Body() body: InsertFact, @Req() req?: Request): Promise<resInsertFact> {
        try {
            const inserted = await this.factservice.insertFact(body, callerOf(req));
            // R4-009: a rule's refusal (a share list on a convert, a recipient off the team) answers its own words.
            const refused = saveRefusal(inserted);
            if (refused) return refused as unknown as resInsertFact;
            const res = assertSaveStage(inserted);
            if (res && res.nFSid) {
                body["nFSid"] = res.nFSid;
                assertSaveStage(await this.factservice.insertFactDetail(body));
                assertSaveStage(await this.factservice.insertFactlink(body));
                assertSaveStage(await this.factservice.insertFactissues(body));
                assertSaveStage(await this.factservice.insertFactcontact(body));
                assertSaveStage(await this.factservice.insertFacttask(body));
                assertSaveStage(await this.factservice.insertFactteam(body));
                return {
                    msg: 1,
                    value: 'Fact inserted successfully',
                    nFSid: res["nFSid"],
                    color: res["color"]
                };
            } else {
                return { msg: -1, value: 'Fact not inserted successfully', error: res.error }
            }
        } catch (error) {
            if (error instanceof HttpException) throw error; // create gate: 403 / 500
            return { msg: -1, value: 'Fact not inserted successfully', error: error }
        }
    }

    @Post('factdelete')
    @UsePipes(new ValidationPipe({ transform: true }))
    async factdelete(@Body() body: factDetailSingle): Promise<any> {
        try {
            const res = await this.factservice.FactDelete(body);
            return res;
        } catch (error) {
            return { msg: -1, value: error.message, error: error }
        }
    }


    @Post('factupdate')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async factupdate(@Body() body: factUpdate, @Req() req?: Request): Promise<any> {
        try {
            const res = await this.factservice.factUpdate(body, callerOf(req));
            return res;
        } catch (error) {
            if (error instanceof HttpException) throw error; // edit gate: 403 / 404 / 500
            return { msg: -1, value: error.message, error: error }
        }
    }


    @Post('quickfactupdate')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async quickfactupdate(@Body() body: quickfactUpdate, @Req() req?: Request): Promise<any> {
        try {
            const res = await this.factservice.quickfactUpdate(body, callerOf(req));
            return res;
        } catch (error) {
            if (error instanceof HttpException) throw error; // edit gate: 403 / 404 / 500
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Get('factdetail')
    @UsePipes(new ValidationPipe({ transform: true }))    
    @UseInterceptors(LogInterceptor)
    @ApiId(72)
    @CaseAccessAssignmentRoute('own FACTs: the B1 own-work rule decides (teamCaseObjectIds with FACT_OWN_WORK)')
    async getFactdetail(@Query() query: factDetail): Promise<any> {
        try {
            const res = await this.factservice.getFactdetail(query);
            return res;
        } catch (error) {
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Get('factissuelinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessAssignmentRoute('own FACTs: the B1 own-work rule decides (teamCaseObjectIds with FACT_OWN_WORK)')
    async getFactIssuelinks(@Query() query: factDetail): Promise<any> {
        try {
            const res = await this.factservice.getFactIssuelinks(query);
            return res;
        } catch (error) {
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Get('factcontact')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
    async getFactContact(@Query() query: factDetailSingle): Promise<any> {
        try {
            const res = await this.factservice.getFactcontact(query);
            return res;
        } catch (error) {
            return { msg: -1, value: error.message, error: error }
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
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Get('factlinks')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
    async getFactlinks(@Query() query: factDetailSingle): Promise<any> {
        try {
            const res = await this.factservice.getFactlinks(query);
            return res;
        } catch (error) {
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Get('factshared')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessAssignmentRoute('own FACT: the B1 own-work rule decides (assertCanReadFactAsTeam)')
    async getFactshared(@Query() query: factDetailSingle): Promise<any> {
        try {
            const res = await this.factservice.getFactshared(query);
            return res;
        } catch (error) {
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Post('insertquickfact')
    @UsePipes(new ValidationPipe({ transform: true }))
    async insertQuickfact(@Body() body: InsertQuickFact, @Req() req?: Request): Promise<any> {
        try {
            const res = assertSaveStage(await this.factservice.insertQuickFact(body, callerOf(req)));
            if (res && res.nFSid) {
                body["nFSid"] = res.nFSid;
                assertSaveStage(await this.factservice.insertFactDetail(body));
                assertSaveStage(await this.factservice.insertFactissues(body));
                assertSaveStage(await this.factservice.insertFactcontact(body));
                return {
                    msg: 1,
                    value: 'Quick fact inserted successfully',
                    nFSid: res["nFSid"],
                    color: res["color"]
                };
            } else {
                return { msg: -1, value: 'Quick fact not inserted successfully', error: res.error }
            }
        } catch (error) {
            if (error instanceof HttpException) throw error; // create gate: 403 / 500
            return { msg: -1, value: 'Quick fact not inserted successfully', error: error }
        }
    }



    
    @Post('deletehighlight')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async deleteHighlight(@Body() body: highlightDelete): Promise<any> {
        try {
            const res = await this.factservice.deletehighlight(body);
            return res;
        } catch (error) {
            if (error instanceof HttpException) throw error; // edit gate: 403 / 404 / 500
            return { msg: -1, value: error.message, error: error }
        }
    }


    
    @Post('addhighlight')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async addhighlight(@Body() body: addhighlight): Promise<any> {
        try {
            const res = await this.factservice.addhighlight(body);
            return res;
        } catch (error) {
            if (error instanceof HttpException) throw error; // edit gate: 403 / 404 / 500
            return { msg: -1, value: error.message, error: error }
        }
    }



    

    @Post('convertfact')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async convertfact(@Body() body: factConvertMDL): Promise<any> {
        try {
            const res = await this.factservice.convertFact(body);
            return res;
        } catch (error) {
            if (error instanceof HttpException) throw error; // edit gate: 403 / 404 / 500
            return { msg: -1, value: error.message, error: error }
        }
    }



    @Post('update/factnote')
    @UsePipes(new ValidationPipe({ transform: true }))
    @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
    async updateFactNote(@Body() body: factNoteUpdateReq): Promise<any> {
        try {
            const res = await this.factservice.updateFactNote(body);
            return res;
        } catch (error) {
            if (error instanceof HttpException) throw error; // edit gate: 403 / 404 / 500
            return { msg: -1, value: error.message, error: error }
        }
    }

    @Post('insertquickfact/v2')
    @UsePipes(new ValidationPipe({ transform: true }))
    async insertQuickfactV2(@Body() body: InsertQuickFactV2, @Req() req?: Request): Promise<any> {
        try {
            const res = await this.factservice.insertQuickFactV2(body, callerOf(req));
            if (res && res.nFSid) {
                body["nFSid"] = res.nFSid;
                await this.factservice.insertFactDetailV2(body);
                await this.factservice.insertFactissuesV2(body);
                await this.factservice.insertFactcontactV2(body);
                return {
                    msg: 1,
                    value: 'Quick fact inserted successfully',
                    nFSid: res["nFSid"],
                    color: res["color"]
                };
            } else {
                return { msg: -1, value: 'Quick fact not inserted successfully', error: res.error }
            }
        } catch (error) {
            if (error instanceof HttpException) throw error; // create gate: 403 / 500
            return { msg: -1, value: 'Quick fact not inserted successfully', error: error }
        }
    }

    @Post('insertfact/v2')
    @UsePipes(new ValidationPipe({ transform: true }))
    async insertfactV2(@Body() body: InsertFactV2, @Req() req?: Request): Promise<resInsertFact> {
        try {
            const res = await this.factservice.insertFactV2(body, callerOf(req));
            const refused = saveRefusal(res); // R4-009: see insertfact
            if (refused) return refused as unknown as resInsertFact;
            if (res && res.nFSid) {
                body["nFSid"] = res.nFSid;
                await this.factservice.insertFactDetailV2(body);
                await this.factservice.insertFactlinkV2(body);
                await this.factservice.insertFactissuesV2(body);
                await this.factservice.insertFactcontactV2(body);
                await this.factservice.insertFacttaskV2(body);
                await this.factservice.insertFactteamV2(body);
                return {
                    msg: 1,
                    value: 'Fact inserted successfully',
                    nFSid: res["nFSid"],
                    color: res["color"]
                };
            } else {
                return { msg: -1, value: 'Fact not inserted successfully', error: res.error }
            }
        } catch (error) {
            if (error instanceof HttpException) throw error; // create gate: 403 / 500
            return { msg: -1, value: 'Fact not inserted successfully', error: error }
        }
    }
}
