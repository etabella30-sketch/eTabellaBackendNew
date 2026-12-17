import { ApiProperty } from "@nestjs/swagger";
import { Transform } from "class-transformer";
import { ArrayMaxSize, ArrayUnique, IsArray, IsBoolean, IsIn, IsInt, IsNumber, IsOptional, IsString, IsUUID, Length, Matches, Max, MaxLength, Min, ValidateBy, ValidationArguments, isBoolean } from "class-validator";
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

/* ----- Global roles and users with their roles (2026-12-04, owner decision D5): super admin only ----- */
/*
 * The admin "Roles & permissions" page. AdminMiddleware lets only a super admin reach these routes (they are excluded
 * from CaseAdminMiddleware) and every et_global_* function checks UserMaster.isAdmin of nMasterid again. nMasterid is
 * always the signed-in user: JwtMiddleware overwrites it on GET (query) and POST (body).
 */

/** The highest PermissionModule.nPMid (16 modules in production, 2026-12-04). et_global_* refuse an unknown id too. */
export const GLOBAL_ROLE_MAX_MODULE = 16;
/** The largest page of users with their roles; a larger pageSize is lowered to it (et_global_userroles caps it too). */
export const GLOBAL_USER_ROLES_MAX_PAGE = 100;

/** Text is trimmed; anything else is left as it came, for the validators to refuse. */
const trimText = ({ value }: { value: unknown }) => (typeof value === 'string' ? value.trim() : value);
/** An empty query value (`?nRoleid=`) means "no filter". */
const emptyAsMissing = ({ value }: { value: unknown }) => (value === '' ? undefined : value);
/** A query page value: '' = the default; 1 to 9 digits become a number; anything else stays text for IsInt to refuse. */
const pageValue = ({ value }: { value: unknown }) => {
  if (value === '' || value === undefined || value === null) return undefined;
  if (typeof value === 'string' && /^[0-9]{1,9}$/.test(value.trim())) return Number(value.trim());
  return value;
};
const pageSizeValue = ({ value }: { value: unknown }) => {
  const size = pageValue({ value });
  return typeof size === 'number' ? Math.min(size, GLOBAL_USER_ROLES_MAX_PAGE) : size;
};

/** A role template: the denied module ids, whole numbers 1..16, each at most once ([] = deny nothing). */
function DeniedModules(): PropertyDecorator {
  return (target: object, key: string | symbol) => {
    const name = key as string;
    IsArray()(target, name);
    ArrayMaxSize(GLOBAL_ROLE_MAX_MODULE)(target, name);
    ArrayUnique()(target, name);
    IsInt({ each: true })(target, name);
    Min(1, { each: true })(target, name);
    Max(GLOBAL_ROLE_MAX_MODULE, { each: true })(target, name);
  };
}

/** The refusal (msg -1 with the function's reason, e.g. 'Not allowed') or failure ({ msg -1, value 'Failed' }) shape. */
export class globalRoleRefusal {
  msg: number;
  value: string;
}

/** GET permission/globalroles (et_global_rolelist): no client input. */
export class globalRoleListReq {
  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** One role of et_global_rolelist: the five defaults by nSrno, then the active global roles by name. */
export class globalRoleRow {
  nRoleid: string;
  cRole: string;
  bDefault: boolean;
  bCustom: boolean;
  /** null for a default role. */
  nBaseRoleid: string | null;
  /** null for a global role. */
  nSrno: number | null;
  /** The template: denied module ids, sorted. */
  jDenied: number[];
  /** Seeded cases whose setting for the role differs from the template. */
  nCasesDiffer: number;
  /** Distinct enabled people holding the role (active membership, super admins left out). */
  nHolders: number;
  nHoldersDisabled: number;
}

/**
 * POST permission/globalrole (et_global_rolebuilder): 'N' create (cRole; nCopyRoleid = a default or active global role;
 * jDenied = the template, or null / missing = the copy source's), 'E' rename (nRoleid, cRole), 'D' remove (nRoleid).
 * Which fields each action needs is checked by the function (refusals 'Name required', 'Role not found', ...).
 */
export class globalRoleBuilderReq {

  @ApiProperty({ example: 'N', description: "'N' create / 'E' rename / 'D' remove", required: true })
  @IsIn(['N', 'E', 'D'])
  permission: 'N' | 'E' | 'D';

  @ApiProperty({ example: 'Paralegal', description: "Role name ('N' / 'E'): trimmed, 1 to 50 characters", required: false })
  @IsOptional()
  @Transform(trimText)
  @IsString()
  @Length(1, 50)
  cRole?: string;

  @ApiProperty({ description: "Global role id ('E' / 'D')", required: false })
  @IsOptional()
  @IsUUID()
  nRoleid?: string;

  @ApiProperty({ description: "Role to copy ('N'): a default or an active global role", required: false })
  @IsOptional()
  @IsUUID()
  nCopyRoleid?: string;

  @ApiProperty({ type: [Number], nullable: true, example: [5, 15], description: "Denied module ids 1..16 ('N'); null / missing = the copy source's template", required: false })
  @IsOptional()
  @DeniedModules()
  jDenied?: number[] | null;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** The row of et_global_rolebuilder: 'Created' (nRoleid, nUsers 0) / 'Renamed' / 'Removed', or a refusal (msg -1). */
export class globalRoleBuilderRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  /** Distinct people holding the role ('Renamed', 'Role has users'). */
  nUsers?: number | null;
}

/** POST permission/globalrole/template (et_global_role_template): a default or active global role's new template. */
export class globalRoleTemplateReq {

  @ApiProperty({ description: 'A default or an active global role', required: true })
  @IsUUID()
  nRoleid: string;

  @ApiProperty({ type: [Number], example: [5, 15], description: 'Denied module ids 1..16; [] = deny nothing', required: true })
  @DeniedModules()
  jDenied: number[];

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** The row of et_global_role_template: 'Updated' with the new template, or a refusal (msg -1, the rest null). */
export class globalRoleTemplateRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  jDenied?: number[] | null;
  nCasesDiffer?: number | null;
}

/** GET permission/globalrole/apply-preview: one default or active global role. */
export class globalRoleApplyReq {

  @ApiProperty({ description: 'A default or an active global role', required: true })
  @IsUUID()
  nRoleid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** The largest bigint (et_global_role_apply reads nVersion as bigint), as text: 19 digits. */
const BIGINT_MAX_TEXT = '9223372036854775807';
/** The largest int (et_global_role_apply reads the counts as int). */
const INT_MAX = 2147483647;
/**
 * The preview's nVersion as given back: a whole number 0..2^53-1 becomes its digits; anything else stays as it came,
 * for the validators (a number past 2^53 has already lost digits: the client must send the text it got).
 */
const versionText = ({ value }: { value: unknown }) =>
  (typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? String(value) : value);
/** A count given back: 1 to 10 digits become a number (range checked by Max); anything else stays, for IsInt to refuse. */
const countValue = ({ value }: { value: unknown }) =>
  (typeof value === 'string' && /^[0-9]{1,10}$/.test(value) ? Number(value) : value);

/** Text of 1 to 19 digits within the bigint range (leading zeros allowed: '007' is 7). */
function IsBigintText(): PropertyDecorator {
  return ValidateBy({
    name: 'isBigintText',
    validator: {
      validate: (value: unknown) => typeof value === 'string' && /^[0-9]{1,19}$/.test(value)
        && (value.length < 19 || value <= BIGINT_MAX_TEXT),
      defaultMessage: (args: ValidationArguments) => `${args.property} must be a whole number 0 to ${BIGINT_MAX_TEXT}, as digits or a number`,
    },
  });
}

/** One of the preview's counts given back: a whole number 0..2147483647, or its digits. */
function PreviewCount(): PropertyDecorator {
  return (target: object, key: string | symbol) => {
    const name = key as string;
    Transform(countValue)(target, name);
    IsInt()(target, name);
    Min(0)(target, name);
    Max(INT_MAX)(target, name);
  };
}

/**
 * POST permission/globalrole/apply (et_global_role_apply): the role and what its preview showed. The apply recomputes
 * the change set under the global roles key and refuses with 'Changed since preview' (and the fresh values) when
 * nVersion or a count no longer matches; nothing is written then.
 */
export class globalRoleApplyCheckedReq {

  @ApiProperty({ description: 'A default or an active global role', required: true })
  @IsUUID()
  nRoleid: string;

  @ApiProperty({ type: String, pattern: '^[0-9]{1,19}$', example: '42', required: true,
    description: "The preview's nVersion as it came (text: a bigint); a whole number is accepted too" })
  @Transform(versionText)
  @IsBigintText()
  nVersion: string;

  @ApiProperty({ type: 'integer', minimum: 0, maximum: INT_MAX, example: 3, required: true,
    description: "The preview's nCases (a text of digits is accepted too)" })
  @PreviewCount()
  nCases: number;

  @ApiProperty({ type: 'integer', minimum: 0, maximum: INT_MAX, example: 7, required: true,
    description: "The preview's nPeople (a text of digits is accepted too)" })
  @PreviewCount()
  nPeople: number;

  @ApiProperty({ type: 'integer', minimum: 0, maximum: INT_MAX, example: 1, required: true,
    description: "The preview's nPeopleDisabled (a text of digits is accepted too)" })
  @PreviewCount()
  nPeopleDisabled: number;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/**
 * The row of et_global_role_apply_preview ('Preview') / et_global_role_apply ('Applied', or 'Changed since preview'
 * with the fresh values), or another refusal (the rest null), e.g. 'Roles are being updated, try again'.
 */
export class globalRoleApplyRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  /** Cases whose setting for the role differs from the template (= the cases the apply changes). */
  nCases?: number | null;
  /** Enabled people whose permissions the apply changes (each counted once); disabled ones apart. */
  nPeople?: number | null;
  nPeopleDisabled?: number | null;
  /** People whose permissions are left alone because they also hold another role actively in that case. */
  nSkipped?: number | null;
  /** The role's latest GlobalRoleLog id (0 when none; 'Applied': the apply's own): a bigint, always sent as text. */
  nVersion?: string | null;
  /** The role's template: the denied module ids. */
  jDenied?: number[] | null;
}

/** GET permission/userroles (et_global_userroles): every filter optional; an empty value = no filter / the default. */
export class globalUserRolesReq {

  @ApiProperty({ example: 'ada', description: 'Part of the first + last name or of the email (trimmed, any letter case)', required: false })
  @IsOptional()
  @Transform(trimText)
  @IsString()
  @MaxLength(100)
  cSearch?: string;

  @ApiProperty({ description: 'Only memberships with this role', required: false })
  @IsOptional()
  @Transform(emptyAsMissing)
  @IsUUID()
  nRoleid?: string;

  @ApiProperty({ description: 'Only memberships in this case', required: false })
  @IsOptional()
  @Transform(emptyAsMissing)
  @IsUUID()
  nCaseid?: string;

  @ApiProperty({ example: 1, description: 'Page, from 1 (default 1)', required: false })
  @IsOptional()
  @Transform(pageValue)
  @IsInt()
  @Min(1)
  pageNumber?: number;

  @ApiProperty({ example: 50, description: 'Rows per page (default 50; more than 100 is lowered to 100)', required: false })
  @IsOptional()
  @Transform(pageSizeValue)
  @IsInt()
  @Min(1)
  pageSize?: number;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** One person in one case. */
export class globalUserRoleRow {
  nUserid: string;
  cFname: string | null;
  cLname: string | null;
  cEmail: string | null;
  bSuperAdmin: boolean;
  cUserStatus: 'enabled' | 'disabled';
  nCaseid: string;
  cCasename: string | null;
  cCaseno: string | null;
  nTeamid: string | null;
  cTeamname: string | null;
  nRoleid: string | null;
  cRole: string | null;
  cRoleKind: 'default' | 'global' | 'case' | null;
}

/** The one row of et_global_userroles: the page and the total over all pages, or a refusal (msg -1, value only). */
export class globalUserRolesRes {
  msg: number;
  value: string;
  nTotal?: number;
  nPageNumber?: number;
  nPageSize?: number;
  jRows?: globalUserRoleRow[];
}

/**
 * POST permission/userrole (et_global_userrole_set): one person's role in one case, and nothing else about the person
 * (no profile field, no team). Their per-user permission exceptions in that case are reset to the new role's set.
 */
export class globalUserRoleSetReq {

  @ApiProperty({ description: 'The person', required: true })
  @IsUUID()
  nUserid: string;

  @ApiProperty({ description: 'The case (the person must have an active membership in it)', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'The new role: a default role, an active global role, or an active case role of this case', required: true })
  @IsUUID()
  nRoleid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/**
 * The row of et_global_userrole_set, always these six keys: 'Updated' (nRoleid = the new role, nPreviousRoleid = the
 * role the list showed, null for a membership without one), or a refusal (msg -1): 'Not allowed' / 'Invalid request'
 * (ids null), 'User not in case' (ids, previous null), 'Invalid role' / 'Same role' (ids, previous = the current role).
 * A database failure is { msg -1, value 'Failed' } only.
 */
export class globalUserRoleSetRes {
  msg: number;
  value: string;
  nUserid?: string | null;
  nCaseid?: string | null;
  nRoleid?: string | null;
  nPreviousRoleid?: string | null;
}

/* ----- The role catalogue and the role save (2026-12-09, role creation flow) ----- */

/** The size of the permission catalogue (PermissionCatalogue): a role's jOn cannot be longer. */
export const ROLE_CATALOGUE_SIZE = 185;
/** What a role applies to (RoleDetail.cAppliesTo). */
export const ROLE_APPLIES_TO = ['sessions', 'case', 'party', 'teams'] as const;

/** GET permission/catalogue (et_pm_catalogue) and GET permission/globalroles/coverage (et_global_role_coverage): no client input. */
export class catalogueReq {
  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** One permission of the catalogue, by nOrder. nPMid is set for the 16 legacy modules and null for the others. */
export class catalogueRow {
  cKey: string;
  cHeading: string;
  cGroup: string;
  cLabel: string;
  bSensitive: boolean;
  nOrder: number;
  nPMid: number | null;
  /** Where the role pages show it (migration 2026-12-10e_role_page_display_rules; absent before it): the card. */
  cShowHeading?: string;
  /** The group inside the card. */
  cShowGroup?: string;
  /** The order on the role pages. */
  nShowOrder?: number;
  /** Offered on the global role pages. */
  bShowGlobal?: boolean;
  /** Offered on a case's role pages. */
  bShowCase?: boolean;
  /** The label on a case's role pages; null: cLabel. */
  cCaseLabel?: string | null;
}

/** GET permission/globalroles/coverage: how many permissions of a heading a role has on (headings with none are left out). */
export class globalRoleCoverageReq extends catalogueReq { }

export class globalRoleCoverageRow {
  nRoleid: string;
  cHeading: string;
  nOn: number;
}

/** GET permission/globalrole/detail (et_global_role_detail): one default or active global role. */
export class globalRoleDetailReq {

  @ApiProperty({ description: 'A default or an active global role', required: true })
  @IsUUID()
  nRoleid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/**
 * The row of et_global_role_detail: 'Detail' with the role, or a refusal (msg -1, value, nRoleid, the rest null).
 * jOn = the cKeys that are on; cVersion = the text an edit must send back.
 */
export class globalRoleDetailRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  cRole?: string | null;
  bDefault?: boolean | null;
  nBaseRoleid?: string | null;
  cPurpose?: string | null;
  cAppliesTo?: string | null;
  nBasedOnRoleid?: string | null;
  jOn?: string[] | null;
  cVersion?: string | null;
}

/**
 * POST permission/globalrole/save (et_global_role_save). Create: no nRoleid (nBasedOnRoleid = the role copied, null = Blank).
 * Edit: nRoleid and the cVersion the page was opened with. jOn = every permission that is on (the catalogue keys).
 * An edit REPLACES purpose and applies-to: a field left out is cleared, so a client sends every field it wants kept.
 */
export class globalRoleSaveReq {

  @ApiProperty({ description: 'The role to edit; missing = create', required: false })
  @IsOptional()
  @IsUUID()
  nRoleid?: string;

  @ApiProperty({ example: 'Paralegal', description: 'Role name: trimmed, 1 to 50 characters', required: false })
  @IsOptional()
  @Transform(trimText)
  @IsString()
  @Length(1, 50)
  cRole?: string;

  @ApiProperty({ description: 'Create only: the role to copy; null = start from Blank', required: false, nullable: true })
  @IsOptional()
  @IsUUID()
  nBasedOnRoleid?: string | null;

  @ApiProperty({ type: [String], example: ['case.view_case'], description: `Every permission that is on: catalogue keys, at most ${ROLE_CATALOGUE_SIZE}, each once`, required: true })
  @IsArray()
  @ArrayMaxSize(ROLE_CATALOGUE_SIZE)
  @ArrayUnique()
  @IsString({ each: true })
  @Matches(/^[a-z]+\.[a-z0-9_]{1,44}$/, { each: true })
  jOn: string[];

  @ApiProperty({ description: 'What the role is for: trimmed, at most 200 characters', required: false })
  @IsOptional()
  @Transform(trimText)
  @IsString()
  @MaxLength(200)
  cPurpose?: string;

  @ApiProperty({ enum: ROLE_APPLIES_TO, required: false })
  @IsOptional()
  @IsIn([...ROLE_APPLIES_TO])
  cAppliesTo?: typeof ROLE_APPLIES_TO[number];

  @ApiProperty({ example: '4.2', description: 'Edit: the cVersion the role was opened with', required: false })
  @IsOptional()
  @IsString()
  @Matches(/^\d+\.\d+$/)
  cVersion?: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** The row of et_global_role_save: 'Saved' with the role and its new version, or a refusal (msg -1). */
export class globalRoleSaveRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  cVersion?: string | null;
}

/* ----- The roles of one case against the catalogue (2026-12-10, case role flow) ----- */

/**
 * The cVersion of a role in a case (et_case_role_version): '<revision>.<md5 hex>'. The page sends back what
 * caserole/detail returned; anything else (a global role's '<n>.<n>' included) is refused before the database.
 */
export const CASE_ROLE_VERSION_PATTERN = /^\d{1,10}\.[0-9a-f]{32}$/;

/** GET permission/caseroles/coverage (et_case_role_coverage): the roles valid in one case. Case admin of nCaseid. */
export class caseRoleCoverageReq {

  @ApiProperty({ description: 'The case', required: true })
  @IsUUID()
  nCaseid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/**
 * GET permission/caserole/catalogue (Roles and access card, 2026-12-11): the permission catalogue the role pages of a
 * case show. Case admin of nCaseid with View case (et_pm_catalogue stays a super admin's).
 */
export class caseCatalogueReq {

  @ApiProperty({ description: 'The case', required: true })
  @IsUUID()
  nCaseid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** GET permission/caserole/detail (et_case_role_detail): one role valid in one case. Case admin of nCaseid. */
export class caseRoleDetailReq extends caseRoleCoverageReq {

  @ApiProperty({ description: 'A default, an active global or a case role valid in the case', required: true })
  @IsUUID()
  nRoleid: string;
}

/**
 * The row of et_case_role_detail, always these fourteen keys: 'Detail' with the role, or a refusal (msg -1: 'Not allowed',
 * 'Invalid request', 'Role not found'; all keys but msg, value, nCaseid and nRoleid null). jOn = the catalogue keys on
 * in this case; jRoleOn = the role's global on-list (null for a case role); cVersion = the text a save must send back.
 */
export class caseRoleDetailRes {
  msg: number;
  value: string;
  nCaseid?: string | null;
  nRoleid?: string | null;
  cRole?: string | null;
  bDefault?: boolean | null;
  bCustom?: boolean | null;
  nBaseRoleid?: string | null;
  cPurpose?: string | null;
  cAppliesTo?: string | null;
  nBasedOnRoleid?: string | null;
  jOn?: string[] | null;
  jRoleOn?: string[] | null;
  cVersion?: string | null;
}

/**
 * POST permission/caserole/save (et_case_role_save). Create: nRoleid null or missing (nBasedOnRoleid = the role copied,
 * null = Blank). Edit: nRoleid and the cVersion the page was opened with. jOn = every permission that is on in this case.
 * cRole renames only a case role of this case; cPurpose / cAppliesTo are written only for a case role of this case
 * (an edit that leaves cPurpose out clears it; one that leaves cAppliesTo out keeps the stored one).
 */
export class caseRoleSaveReq {

  @ApiProperty({ description: 'The case', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'The role to edit; null or missing = create a role of this case', required: false, nullable: true })
  @IsOptional()
  @IsUUID()
  nRoleid?: string | null;

  @ApiProperty({ example: 'Paralegal', description: 'Role name: trimmed, 1 to 50 characters', required: false })
  @IsOptional()
  @Transform(trimText)
  @IsString()
  @Length(1, 50)
  cRole?: string;

  @ApiProperty({ description: 'Create only: the role to copy; null = start from Blank', required: false, nullable: true })
  @IsOptional()
  @IsUUID()
  nBasedOnRoleid?: string | null;

  @ApiProperty({ type: [String], example: ['case.view_case'], description: `Every permission that is on: catalogue keys, at most ${ROLE_CATALOGUE_SIZE}, each once`, required: true })
  @IsArray()
  @ArrayMaxSize(ROLE_CATALOGUE_SIZE)
  @ArrayUnique()
  @IsString({ each: true })
  @Matches(/^[a-z]+\.[a-z0-9_]{1,44}$/, { each: true })
  jOn: string[];

  @ApiProperty({ description: 'What the role is for: trimmed, at most 200 characters', required: false })
  @IsOptional()
  @Transform(trimText)
  @IsString()
  @MaxLength(200)
  cPurpose?: string;

  @ApiProperty({ enum: ROLE_APPLIES_TO, required: false })
  @IsOptional()
  @IsIn([...ROLE_APPLIES_TO])
  cAppliesTo?: typeof ROLE_APPLIES_TO[number];

  @ApiProperty({ example: '2.0123456789abcdef0123456789abcdef', description: 'Edit: the cVersion caserole/detail returned', required: false })
  @IsOptional()
  @IsString()
  @Matches(CASE_ROLE_VERSION_PATTERN)
  cVersion?: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** The row of et_case_role_save: 'Saved' with the role and its new version, or a refusal (msg -1; cVersion only on 'Changed since you opened it'). */
export class caseRoleSaveRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  cVersion?: string | null;
}

/**
 * POST permission/caserole/reset (et_case_role_reset, 2026-12-10b): "Reset to default" of one role in one case, all 185
 * permissions (the 16 coded ones as permission/resetpermission does; a default or global role then follows its global
 * values for the new ones, a case role gets its base's global values). Case admin of nCaseid. No version: a reset
 * always applies, and moves the role's cVersion.
 */
export class caseRoleResetReq {

  @ApiProperty({ description: 'The case', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'A default, an active global or a case role valid in the case', required: true })
  @IsUUID()
  nRoleid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/**
 * The row of et_case_role_reset: 'Reset' with the role and its new version, or a refusal (msg -1: 'Not allowed',
 * 'Invalid request', 'Roles are being updated, try again', 'Role not found', or what the inner reset refused; cVersion
 * null).
 */
export class caseRoleResetRes {
  msg: number;
  value: string;
  nRoleid?: string | null;
  cVersion?: string | null;
}

/* ----- One person's own permissions in a case (2026-12-08) ----- */

/** permission/useroverride: one permission of one person in one case. 'role' removes the person's own setting. */
export class userOverrideReq {

  @IsUUID()
  nCaseid: string;

  @IsUUID()
  nUserid: string;

  @IsInt()
  @Min(1)
  @Max(GLOBAL_ROLE_MAX_MODULE)
  nPMid: number;

  @IsIn(['role', 'allow', 'deny'])
  cState: 'role' | 'allow' | 'deny';

  /** The token user (JwtMiddleware writes it over whatever the client sent). */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;

}

export class userOverrideRes {
  msg: number;
  value: string;
  nUserid?: string;
  nPMid?: number;
  cOverride?: 'allow' | 'deny' | null;
  bValue?: boolean;
}

/* ----- One team's own permissions in a case (2026-12-08) ----- */

/** permission/teamoverride: one permission of one team in one case. 'role' removes the team's own setting. */
export class teamOverrideReq {

  @IsUUID()
  nCaseid: string;

  @IsUUID()
  nTeamid: string;

  @IsInt()
  @Min(1)
  @Max(GLOBAL_ROLE_MAX_MODULE)
  nPMid: number;

  @IsIn(['role', 'allow', 'deny'])
  cState: 'role' | 'allow' | 'deny';

  /** The token user (JwtMiddleware writes it over whatever the client sent). */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;

}

/** The row of et_pm_team_override_set: 'Updated' (with the team, permission, setting and member count) or a refusal (msg -1). */
export class teamOverrideRes {
  msg: number;
  value: string;
  nTeamid?: string;
  nPMid?: number;
  cOverride?: 'allow' | 'deny' | null;
  nMembers?: number;
}

/** permission/teammodules: the permissions of a team in a case; no team yet (not created) lists those of the role. */
export class teamModuleReq {

  @IsUUID()
  nCaseid: string;

  @IsOptional()
  @IsItUUID()
  nTeamid?: string;

  @IsOptional()
  @IsItUUID()
  nRoleid?: string;

  @IsOptional()
  @IsItUUID()
  nMasterid?: string;

}

/** A row of et_pm_team_modules, or one refusal row { msg -1, value 'Team not in case' | 'Invalid request' }. */
export class teamModuleRes {
  msg?: number;
  value?: string;
  nPMid?: number;
  cModule?: string;
  cType?: string;
  bRole?: boolean | null;
  cOverride?: 'allow' | 'deny' | null;
}

/* ----- Person and team changes of the new permissions (2026-12-10f) ----- */

/** A catalogue key of a new permission (the case page shows it, it has no nPMid; the database checks that). */
const CATALOGUE_KEY = /^[a-z]+\.[a-z0-9_]{1,44}$/;

/** GET permission/usercatalogue (et_pm_user_catalogue): the new permissions of one person in one case. Case admin of nCaseid. */
export class userCatalogueReq {

  @IsUUID()
  nCaseid: string;

  @IsUUID()
  nUserid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** A row of et_pm_user_catalogue: the role's value, the team verdict, the person's own change and the value now. */
export class userCatalogueRow {
  cKey: string;
  bRole: boolean;
  cTeam: 'allow' | 'deny' | null;
  cOverride: 'allow' | 'deny' | null;
  bValue: boolean;
}

/** POST permission/usercatalogueoverride (et_pm_user_catalogue_set): one new permission of one person in one case. */
export class userCatalogueOverrideReq {

  @IsUUID()
  nCaseid: string;

  @IsUUID()
  nUserid: string;

  @IsString()
  @Matches(CATALOGUE_KEY)
  cKey: string;

  @IsIn(['role', 'allow', 'deny'])
  cState: 'role' | 'allow' | 'deny';

  /** The token user (JwtMiddleware writes it over whatever the client sent). */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

export class userCatalogueOverrideRes {
  msg: number;
  value: string;
  nUserid?: string;
  cKey?: string;
  cOverride?: 'allow' | 'deny' | null;
  bValue?: boolean;
}

/** GET permission/teamcatalogue (et_pm_team_catalogue): the new permissions of a team (or of a role, for a team not created yet). */
export class teamCatalogueReq {

  @IsUUID()
  nCaseid: string;

  @IsOptional()
  @IsItUUID()
  nTeamid?: string;

  @IsOptional()
  @IsItUUID()
  nRoleid?: string;

  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** A row of et_pm_team_catalogue: the value of the role picked (null without a valid one) and the team's change. */
export class teamCatalogueRow {
  cKey: string;
  bRole: boolean | null;
  cOverride: 'allow' | 'deny' | null;
}

/** POST permission/teamcatalogueoverride (et_pm_team_catalogue_set): one new permission of one team in one case. */
export class teamCatalogueOverrideReq {

  @IsUUID()
  nCaseid: string;

  @IsUUID()
  nTeamid: string;

  @IsString()
  @Matches(CATALOGUE_KEY)
  cKey: string;

  @IsIn(['role', 'allow', 'deny'])
  cState: 'role' | 'allow' | 'deny';

  /** The token user (JwtMiddleware writes it over whatever the client sent). */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

export class teamCatalogueOverrideRes {
  msg: number;
  value: string;
  nTeamid?: string;
  cKey?: string;
  cOverride?: 'allow' | 'deny' | null;
  nMembers?: number;
}

/* ----- The caller's own admin scope (2026-12-11a) ----- */

/** GET permission/myadmin (et_pm_my_admin): the cases the CALLER administers. No parameter but the token user. */
export class myAdminReq {

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** One case of et_my_admin_cases: the caller holds an active Case Admin row, View case on, not archived, access not ended. */
export class myAdminCase {
  nCaseid: string;
  cCasename: string;
  cCaseno: string | null;
  dUpdateDt: string | null;
  nUsers: number;
  nTeams: number;
  jTeams: { nTeamid: string; cTeamname: string; cClr: string | null }[];
}

export class myAdminRes {
  msg: number;
  value?: string;
  bSuper?: boolean;
  jCases?: myAdminCase[];
}

/** GET permission/mycatalogue (et_pm_my_catalogue): the permission keys on for the CALLER in one case. */
export class myCatalogueReq {

  @IsUUID()
  nCaseid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

export class myCatalogueRes {
  msg: number;
  value?: string;
  bSuper?: boolean;
  bCaseAdmin?: boolean;
  jOn?: string[];
}
