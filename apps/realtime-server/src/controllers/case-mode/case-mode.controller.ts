import { Body, Controller, Get, Post, Query, UseFilters, UseGuards, UsePipes, ValidationPipe } from '@nestjs/common';
import { IsIn, IsOptional, IsString, IsUUID } from 'class-validator';
import { Caller, CallerGuard, CaseScoped, CaseScopeGuard, DomainErrorFilter, RouteId, SHARED_VALIDATION } from '@app/api-kernel';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessSessionRoute, effectiveCaseMode } from '@app/permissions';
import { PgRowQuery } from '@app/platform-cloud';

export class CaseModeQuery {
  @IsUUID() nCaseid: string;
  @IsOptional() @IsString() nMasterid?: string;
  @IsOptional() @IsString() nUserid?: string;
}
export class CaseModeBody extends CaseModeQuery {
  @IsIn(['E', 'A']) cUIMode: 'E' | 'A';
}

/** Online venue clients share the same User × Case state as coreapi. Offline switches are refused. */
@Controller('team-setup')
@CaseScoped('nCaseid')
@UseGuards(CallerGuard, CaseScopeGuard)
@UsePipes(new ValidationPipe(SHARED_VALIDATION))
@UseFilters(DomainErrorFilter)
export class CaseModeController {
  constructor(private readonly db: DbService) {}

  @Get('uimode')
  @RouteId('core.uimode.get')
  @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
  async get(@Caller() caller: Caller, @Query() query: CaseModeQuery): Promise<unknown> {
    const row = (await this.execute('user_case_uimode_get', caller, { nCaseid: query.nCaseid })) as Record<string, unknown>;
    // Workspace card D4 (plan 2026-12-13): a stored Advanced without Use Advanced mode is told as Essential.
    if (row?.msg !== 1 || row.cUIMode !== 'A') return row;
    try {
      return { ...row, cUIMode: await effectiveCaseMode(new PgRowQuery(this.db), caller.userId, query.nCaseid, 'A') };
    } catch {
      return { msg: -1, value: 'Could not confirm the current case mode' };
    }
  }

  @Post('uimode')
  @RouteId('core.uimode.set')
  @CaseAccessSessionRoute('case', 'own rows: a person with no active team row is served only when assigned to a session of the case (Task 31, B2 own work)')
  async set(@Caller() caller: Caller, @Body() body: CaseModeBody): Promise<unknown> {
    return this.execute('user_case_uimode_set', caller, { nCaseid: body.nCaseid, cUIMode: body.cUIMode });
  }

  private async execute(fn: string, caller: Caller, fields: object): Promise<unknown> {
    const result = await this.db.executeRef(fn, { ...fields, nMasterid: caller.userId });
    return result.success ? result.data[0][0] : { msg: -1, value: 'Could not confirm the current case mode' };
  }
}
