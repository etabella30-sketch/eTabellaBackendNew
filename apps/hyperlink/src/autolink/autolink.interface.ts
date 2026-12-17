import { ApiProperty } from '@nestjs/swagger';
import { IsIn, IsOptional, IsUUID } from 'class-validator';
import { IsItUUID } from '@app/global/decorator/is-uuid-nullable.decorator';

/** v2.1 (owner 2026-12-15): link by tab references (T), exhibit numbers (E) or both (TE). */
export const AUTOLINK_KINDS = ['T', 'E', 'TE'] as const;
export type AutolinkKinds = (typeof AUTOLINK_KINDS)[number];

/** POST autolink/start: link a whole section, a folder and the folders below it, or one file. */
export class autolinkStartReq {
  @ApiProperty({ example: '', description: 'Case (UUID)', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ example: '', description: 'Section (UUID)', required: true })
  @IsUUID()
  nSectionid: string;

  @ApiProperty({ example: '', description: 'Folder (UUID): the folder and the folders below it', required: false })
  @IsOptional()
  @IsItUUID()
  nBundleid?: string;

  @ApiProperty({ example: '', description: 'One file (UUID)', required: false })
  @IsOptional()
  @IsItUUID()
  nBundledetailid?: string;

  @ApiProperty({ example: 'TE', description: 'What to link: T tab references, E exhibit numbers, TE both (default). A run replaces only the auto links of the kinds it links.', required: false })
  @IsOptional()
  @IsIn(AUTOLINK_KINDS)
  cKinds?: AutolinkKinds;

  /** Set by JwtMiddleware from the session. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}
