import { ApiProperty } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { ArrayMaxSize, ArrayMinSize, IsArray, IsBoolean, IsIn, IsInt, IsOptional, IsString, IsUUID, Matches, Max, MaxLength, Min } from 'class-validator';

/**
 * OCR Phase 2 (plan qa-reports/ocr-cpu-2026-12-16/PHASE2.md): what the OCR dialog sends and the OCR progress page reads.
 * nMasterid is set by the JWT middleware from the token, never by the browser.
 */
export const OCR_ENGINES = ['ppocr', 'tesseract'] as const;
/** English only until the owner answers D7 (other languages). */
export const OCR_LANGUAGES = ['eng'] as const;
export const OCR_ACTIONS = ['pause', 'resume', 'cancel', 'retry_failed'] as const;
export const OCR_FILE_FILTERS = ['all', 'working', 'waiting', 'done', 'searchable', 'failed', 'cancelled'] as const;
/** Pages like '3-7, 12' (the database checks the same shape again). */
export const OCR_PAGES_PATTERN = /^\s*\d+(\s*[-–]\s*\d+)?(\s*,\s*\d+(\s*[-–]\s*\d+)?)*\s*$/;

/** POST ocr/scope: which files a run would read (counts for the dialog). One of: a section, a folder, a file, picked files. */
export class ocrScopeReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Section id (with a folder or a file, or alone for the whole section)', required: false })
  @IsOptional()
  @IsUUID()
  nSectionid?: string;

  @ApiProperty({ description: 'Folder id: the folder and every folder below it', required: false })
  @IsOptional()
  @IsUUID()
  nBundleid?: string;

  @ApiProperty({ description: 'One file id', required: false })
  @IsOptional()
  @IsUUID()
  nBundledetailid?: string;

  @ApiProperty({ description: 'Picked file ids (1..2,000), in place of a section', required: false, type: [String] })
  @IsOptional()
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(2000)
  @IsUUID('all', { each: true })
  jFiles?: string[];

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** POST ocr/start: start one OCR run. */
export class ocrStartReq extends ocrScopeReq {
  @ApiProperty({ description: "Pages of one file only, like '3-7, 12'; every page when left out", required: false })
  @IsOptional()
  @IsString()
  @MaxLength(200)
  @Matches(OCR_PAGES_PATTERN, { message: 'The pages are not valid. Use pages like 3-7, 12.' })
  cPages?: string;

  @ApiProperty({ description: "'ppocr' (Accurate, default) or 'tesseract' (Quick)", required: false, enum: OCR_ENGINES })
  @IsOptional()
  @IsIn(OCR_ENGINES as unknown as string[])
  cEngine?: string;

  @ApiProperty({ description: "Language codes; 'eng' only for now", required: false, enum: OCR_LANGUAGES })
  @IsOptional()
  @IsIn(OCR_LANGUAGES as unknown as string[])
  cLanguages?: string;
}

/** POST ocr/control: pause, resume, cancel or retry the failed files of one run. */
export class ocrControlReq {
  @ApiProperty({ description: 'Case id (required unless super admin)', required: false })
  @IsOptional()
  @IsUUID()
  nCaseid?: string;

  @ApiProperty({ description: 'Process id', required: true })
  @IsUUID()
  nProcessid: string;

  @ApiProperty({ description: 'What to do', required: true, enum: OCR_ACTIONS })
  @IsIn(OCR_ACTIONS as unknown as string[])
  cAction: (typeof OCR_ACTIONS)[number];

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** POST ocr/pause-all: super admin only. */
export class ocrPauseAllReq {
  @ApiProperty({ description: 'true = pause all OCR, false = resume', required: true })
  @IsBoolean()
  bPause: boolean;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** GET ocr/run: one run for the progress page. */
export class ocrRunReq {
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

/** GET ocr/files: the run's files, filtered and paged. */
export class ocrFilesReq extends ocrRunReq {
  @ApiProperty({ description: 'Filter', required: false, enum: OCR_FILE_FILTERS })
  @IsOptional()
  @IsIn(OCR_FILE_FILTERS as unknown as string[])
  cFilter?: string;

  @ApiProperty({ description: 'Page, from 1', required: false })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(100000)
  nPage?: number;

  @ApiProperty({ description: 'Rows per page, 1..200 (default 50)', required: false })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(200)
  nPageSize?: number;
}

/** GET ocr/pages: one file's pages. */
export class ocrPagesReq {
  @ApiProperty({ description: 'Case id (required unless super admin)', required: false })
  @IsOptional()
  @IsUUID()
  nCaseid?: string;

  @ApiProperty({ description: 'File job id (from ocr/files)', required: true })
  @IsUUID()
  nJobid: string;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** GET ocr/events: the live log after a line. */
export class ocrEventsReq extends ocrRunReq {
  @ApiProperty({ description: 'Only lines after this one', required: false })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(0)
  nAfter?: number;

  @ApiProperty({ description: 'At most this many lines, 1..200 (default 100)', required: false })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(200)
  nLimit?: number;
}
