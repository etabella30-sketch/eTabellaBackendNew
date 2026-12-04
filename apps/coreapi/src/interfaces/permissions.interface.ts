import { ApiProperty } from "@nestjs/swagger";
import { Transform } from "class-transformer";
import { IsBoolean, IsIn, IsInt, IsNumber, IsOptional, IsString, IsUUID, Max, MaxLength, Min, isBoolean } from "class-validator";
import { IsItUUID } from "@app/global/decorator/is-uuid-nullable.decorator";



export class rolePermissionReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @IsItUUID()
  nMasterid?: string;


  @IsOptional()
  @IsNumber()
  ref?: Number;

}



export class roleStatusReq {
  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'Role id', required: false })
  @IsItUUID()
  nRoleid: string;

  @ApiProperty({ example: 'A', description: 'Status', required: false })
  @IsString()
  cStatus: string;

  @IsItUUID()
  nMasterid?: string;
}

export class roleStatusRes {
  msg: number;
  value?: string;
  error?: any;
}





export class roleModuleReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'Role id', required: false })
  @IsOptional()
  @IsItUUID()
  nRoleid: string;

  @IsItUUID()
  nMasterid?: string;

}




export class roleModuleRes {
  msg?: Number;
  error?: any;
  value?: string;
  nPMid?: number;
  cModule?: string;
  bValue?: boolean;
}

export class userModuleReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'User id', required: false })
  @IsOptional()
  @IsItUUID()
  nUserid: string;

  @IsItUUID()
  nMasterid?: string;

}

export class userModuleRes {
  msg?: Number;
  error?: any;
  value?: string;
  nPMid?: number;
  cModule?: string;
  bValue?: boolean;
}



export class roleModuleUpdateReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'Role id', required: false })
  @IsOptional()
  @IsItUUID()
  nRoleid?: string;

  @ApiProperty({ example: 0, description: 'Userid id', required: false })
  @IsOptional()
  @IsItUUID()
  nUserid?: string;

  @ApiProperty({ example: 0, description: 'Permissin module id', required: false })
  @IsNumber()
  nPMid: number;


  @ApiProperty({ example: false, description: 'Value', required: false })
  @IsBoolean()
  bValue: Number;

  @IsItUUID()
  nMasterid?: string;

}


export class roleModuleUpdateRes {
  msg?: Number;
  error?: any;
  value?: string;
}




export class userPermissionReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;


  @IsItUUID()
  nMasterid?: string;

  @IsOptional()
  @IsNumber()
  ref?: Number;
}





export class userStatusReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'User id', required: false })
  @IsItUUID()
  nUserid: string;

  @ApiProperty({ example: 'A', description: 'Status', required: false })
  @IsString()
  cStatus: string;

  @IsItUUID()
  nMasterid?: string;

}




export class userStatusRes {
  msg?: Number;
  error?: any;
  value?: string;
}







export class userQuotaReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'User id', required: false })
  @IsItUUID()
  nUserid: string;

  @ApiProperty({ example: 0, description: 'Quota', required: false })
  @IsNumber()
  nQuota?: Number;

  @IsItUUID()
  nMasterid?: string;

}

export class userQuotaRes {
  msg?: Number;
  error?: any;
  value?: string;
}

export class userPermissionListReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @IsItUUID()
  nMasterid?: string;

}

export class roleModuleResetReq {

  @ApiProperty({ example: 0, description: 'Case id', required: false })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 0, description: 'Role id', required: false })
  @IsOptional()
  @IsItUUID()
  nRoleid?: string;

  @ApiProperty({ example: 0, description: 'Userid id', required: false })
  @IsOptional()
  @IsItUUID()
  nUserid?: string;

  @IsItUUID()
  nMasterid?: string;

}

/* ----- Case roles and the permission release switch (2026-12-04) ----- */

/**
 * POST permission/rolebuilder (et_case_rolebuilder): create ('N', a copy of nCopyRoleid), rename ('E') or remove
 * ('D') a custom role of nCaseid. CaseAdminMiddleware checks this body's nCaseid. The ids use IsUUID, not IsItUUID:
 * IsItUUID turns '', '0' or 'null' into null and lets a missing value through, and a case is required here.
 */
export class roleBuilderReq {

  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ example: 'N', description: "'N' create / 'E' rename / 'D' remove", required: true })
  @IsIn(['N', 'E', 'D'])
  permission: 'N' | 'E' | 'D';

  @ApiProperty({ description: "Custom role id ('E' / 'D')", required: false })
  @IsOptional()
  @IsUUID()
  nRoleid?: string;

  @ApiProperty({ example: 'Junior Counsel', description: "Role name ('N' / 'E'), at most 50 characters", required: false })
  @IsOptional()
  @IsString()
  @MaxLength(50)
  cRole?: string;

  @ApiProperty({ description: "Role of the case to copy ('N')", required: false })
  @IsOptional()
  @IsUUID()
  nCopyRoleid?: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** One row of et_case_rolebuilder; a refusal is msg -1 with value (e.g. 'Role has users' with nUsers). */
export class roleBuilderRes {
  msg: number;
  value?: string;
  nRoleid?: string | null;
  nUsers?: number | null;
  error?: any;
}

/** GET permission/enforcement (et_pm_enforcement_list): no client input; nMasterid is the caller, set from the JWT. */
export class enforcementListReq {
  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** One row of et_pm_enforcement_list (super admin); anyone else gets one row { msg -1, value 'Not allowed' }. */
export class enforcementRow {
  nPMid?: number;
  cModule?: string;
  cType?: string;
  bEnforce?: boolean;
  /** Distinct people denied the module in a case where they are an active member (super admins excluded). */
  nBlocked?: number;
  msg?: number;
  value?: string;
}

/** POST permission/enforcement (et_pm_enforcement_set): one permission's release switch on or off. Super admin only. */
export class enforcementSetReq {

  @ApiProperty({ example: 1, description: 'Permission module id (PermissionModule.nPMid)', required: true })
  @IsInt()
  @Min(1)
  @Max(999)
  nPMid: number;

  @ApiProperty({ example: true, description: 'true = the permission is enforced (denials are obeyed)', required: true })
  @IsBoolean()
  bEnforce: boolean;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

export class enforcementSetRes {
  msg: number;
  value?: string;
  error?: any;
}