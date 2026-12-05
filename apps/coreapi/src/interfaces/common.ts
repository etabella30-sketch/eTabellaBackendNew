import { IsItUUID } from "@app/global/decorator/is-uuid-nullable.decorator";
import { ApiProperty } from "@nestjs/swagger";
import { Transform } from "class-transformer";
import { IsInt, IsNumber, IsOptional, IsString, IsUUID, isString, IsNotEmpty, Max, Min } from 'class-validator';


// ComboCodeReq / ComboCodeRes (GET common/getcode) moved to @app/rt-features/code-tables (CodeTableQuery, CodeRow),
// Phase 10 of the shared-libraries plan; the Swagger docs live in @app/platform-cloud/docs/code-tables.docs.ts (D9a).

export class EmailparseReq {
  @ApiProperty({ example: '', description: 'cPath in only string' })
  // @Transform(({ value }) => value, { toClassOnly: true })
  @IsString()
  cPath: string;


  // The e-mail's own document (BundleDetail.nBundledetailid): it names the S3 folder id_<nId> the attachment copies
  // go to, so it is required and must be a plain uuid; the controller checks it is the document stored at cPath.
  @ApiProperty({ example: "uuid-string", description: 'nBundledetailid of the e-mail document stored at cPath' })
  @IsUUID()
  nId: string;

  @IsItUUID()
  nMasterid: string;

}


export class EmailAttachment {
  // The attachment's index in the e-mail (0, 1, ...). The legacy 2.0 caller sends it as a query string, which
  // @IsNumber alone never accepted (every call was 400): read 1-4 digits as a number, anything else stays as sent and fails.
  @ApiProperty({ example: 0, description: 'attachment index, 0-9999' })
  @Transform(({ value }) => (typeof value === 'string' && /^[0-9]{1,4}$/.test(value) ? Number(value) : value), { toClassOnly: true })
  @IsInt()
  @Min(0)
  @Max(9999)
  nId: number;

  @ApiProperty({ example: '', description: '' })
  // @Transform(({ value }) => value, { toClassOnly: true })
  @IsString()
  cPath: string;

  @IsItUUID()
  nMasterid: string;

}






export interface Email {
  from: string;
  to: string[];
  cc: string[];
  subject: string;
  body: string;
  attachments?: Array<{ filename: string; data: any }>;
  date: string;
}


export class IssuelistReq {


  @ApiProperty({ example: "uuid-string", description: 'nCaseid' })
  @IsItUUID()
  nCaseid: string;


  @IsItUUID()
  nMasterid?: string;

}



export class IssuelistRes {
  nIid?: string;
  cIName?: string;
  cColor?: string;
  nICid?: string;
  cCategory?: string;
  msg?: number;
  value?: string;
  error?: any;
}




// UserlistReq / UserlistRes (GET common/myteamusers) moved to @app/rt-features/team-users (TeamUsersCoreQuery) and
// @app/api-contracts (TeamUserRow), Phase 5 of the shared-libraries plan.


export class annotReq {


  @ApiProperty({ example: 1, description: 'nBundledetailid' })
  @IsItUUID()
  nBundledetailid: string;


  @IsItUUID()
  nMasterid?: string;

}

export class annotRes {
  nAId?: string;
  uuid?: string;
  type?: string;
  rects?: string;
  lines?: string;
  width?: string;
  cClr?: string;
  page?: string;
  nFSid?: string;
  nDocid?: string;
  nWebid?: string;
  msg?: number;
  value?: string;
  error?: any;
}




export class getcoloridMDL {


  @ApiProperty({ example: '[]', description: 'Issue IDs', required: true })
  @IsString()
  jIids: string;

  @IsItUUID()
  nMasterid?: string;

}


export interface EmailRes {
  from: string;
  to: string[];
  cc: string[];
  subject: string;
  body: string;
  attachments?: Array<{ filename: string; data: any }>;
  date: string;
  msg?: number;
  value?: string;
  error?: any;
}