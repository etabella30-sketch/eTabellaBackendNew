import { ApiProperty } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { IsIn, IsInt, IsOptional, IsUUID, Max, Min } from 'class-validator';

/** Kinds of background process (ProcessRun.cKind, migration 2026-12-15 process_runs). */
export const PROCESS_KINDS = ['upload', 'conversion', 'ocr', 'pagination', 'hyperlink', 'batchfile', 'index', 'export', 'download'] as const;
/** Status filters: 'open' = waiting + running + stalled; 'finished' = done + partial + failed + cancelled; or one status. */
export const PROCESS_STATUS_FILTERS = ['open', 'finished', 'waiting', 'running', 'stalled', 'done', 'partial', 'failed', 'cancelled'] as const;

/** GET processes/list: runs a person may see (super admin: every case, nCaseid optional). */
export class processListReq {
  @ApiProperty({ description: 'Case id (required unless super admin)', required: false })
  @IsOptional()
  @IsUUID()
  nCaseid?: string;

  @ApiProperty({ description: 'One kind only', required: false, enum: PROCESS_KINDS })
  @IsOptional()
  @IsIn(PROCESS_KINDS as unknown as string[])
  cKind?: string;

  @ApiProperty({ description: "'open', 'finished' or one status", required: false, enum: PROCESS_STATUS_FILTERS })
  @IsOptional()
  @IsIn(PROCESS_STATUS_FILTERS as unknown as string[])
  cStatus?: string;

  @ApiProperty({ description: 'Page, from 1', required: false })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(100000)
  nPage?: number;

  @ApiProperty({ description: 'Rows per page, 1..100 (default 25)', required: false })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(100)
  nPageSize?: number;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** GET processes/one: one run and its failed or skipped files. */
export class processOneReq {
  @ApiProperty({ description: 'Case id (required unless super admin)', required: false })
  @IsOptional()
  @IsUUID()
  nCaseid?: string;

  @ApiProperty({ description: 'Process id', required: true })
  @IsUUID()
  nProcessid: string;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** GET processes/summary: per kind, running / waiting / stalled / failed in 24 h (the dashboard card). */
export class processSummaryReq {
  @ApiProperty({ description: 'Case id (required unless super admin)', required: false })
  @IsOptional()
  @IsUUID()
  nCaseid?: string;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** POST processes/cancel: ask a waiting or running run to stop after the file it is on. */
export class processCancelReq {
  @ApiProperty({ description: 'Case id (required unless super admin)', required: false })
  @IsOptional()
  @IsUUID()
  nCaseid?: string;

  @ApiProperty({ description: 'Process id', required: true })
  @IsUUID()
  nProcessid: string;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}
