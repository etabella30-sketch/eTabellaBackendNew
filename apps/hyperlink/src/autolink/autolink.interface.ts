import { ApiProperty } from '@nestjs/swagger';
import { IsOptional, IsUUID } from 'class-validator';
import { IsItUUID } from '@app/global/decorator/is-uuid-nullable.decorator';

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

  /** Set by JwtMiddleware from the session. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}
