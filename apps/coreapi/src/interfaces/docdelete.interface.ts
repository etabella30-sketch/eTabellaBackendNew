import { ApiProperty } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { ArrayMaxSize, IsArray, IsInt, IsOptional, IsUUID, Max, Min } from 'class-validator';

/**
 * Admin > Case > Documents delete (plan FE docs/superpowers/plans/2026-12-16-admin-delete.md): what the delete dialog
 * sends. The lists name what was picked; the database (et_docdel, migration 2026-12-16h) works out what goes with them
 * (folders below a folder in the same section, files in them, everything in a section) and checks every id is in the
 * case. nMasterid is set by the JWT middleware from the token, never by the browser.
 */
export const DOC_DELETE_MAX_ITEMS = 500;

/** POST docdelete/preview: what would be deleted (counts and the first names), nothing is changed. */
export class docDeleteReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Picked sections (Generic or Core Bundle only; never the Master Bundle)', required: false, type: [String] })
  @IsOptional()
  @IsArray()
  @ArrayMaxSize(DOC_DELETE_MAX_ITEMS)
  @IsUUID('all', { each: true })
  jSections?: string[];

  @ApiProperty({ description: 'Picked folders: each goes with every folder below it in its section and their files', required: false, type: [String] })
  @IsOptional()
  @IsArray()
  @ArrayMaxSize(DOC_DELETE_MAX_ITEMS)
  @IsUUID('all', { each: true })
  jFolders?: string[];

  @ApiProperty({ description: 'Picked files', required: false, type: [String] })
  @IsOptional()
  @IsArray()
  @ArrayMaxSize(DOC_DELETE_MAX_ITEMS)
  @IsUUID('all', { each: true })
  jFiles?: string[];

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** POST docdelete/apply: delete, only when what would go still matches the counts the person confirmed. */
export class docDeleteApplyReq extends docDeleteReq {
  @ApiProperty({ description: 'Sections the person confirmed', required: true })
  @Type(() => Number)
  @IsInt()
  @Min(0)
  @Max(1_000_000_000)
  nSections: number;

  @ApiProperty({ description: 'Folders the person confirmed', required: true })
  @Type(() => Number)
  @IsInt()
  @Min(0)
  @Max(1_000_000_000)
  nFolders: number;

  @ApiProperty({ description: 'Files the person confirmed', required: true })
  @Type(() => Number)
  @IsInt()
  @Min(0)
  @Max(1_000_000_000)
  nFiles: number;
}
