import { ApiProperty } from "@nestjs/swagger";
import { Type } from "class-transformer";
import { ArrayMaxSize, ArrayMinSize, ArrayUnique, IsArray, IsBoolean, IsEmail, IsIn, IsISO8601, IsInt, IsNotEmpty, IsNumber, IsOptional, IsString, IsUUID, Matches, MaxLength, Min, Validate, ValidateIf, ValidateNested, ValidatorConstraint, ValidatorConstraintInterface, isString } from "class-validator";
import { IsItUUID } from "@app/global/decorator/is-uuid-nullable.decorator";


export class TeamBuilderReq {

  @ApiProperty({ example: 0, description: 'Team id', required: true })
  @IsOptional()
  @IsItUUID()
  nTeamid: string;


  @ApiProperty({ example: '', description: 'Team Name', required: true })
  @IsString()
  @IsNotEmpty()
  cTeamname: string;

  @ApiProperty({ example: '', description: 'Team Color', required: true })
  @IsString()
  @IsNotEmpty()
  cClr: string;

  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  @IsNotEmpty()
  nCaseid: string;

  /** 'N' create, 'E' rename / recolour: what the 3.0 FE sends (admin-team-api.service.ts saveTeam). Task 27 fix 3 (C1):
   *  'D' is refused here; a team is deleted through team-setup/teamdelete, which runs with the team's own case. */
  @ApiProperty({ example: 'N', description: 'Permission: N (create) or E (edit)', required: true })
  @IsString()
  @IsIn(['N', 'E'])
  permission: string;

  /** The role new members of this team get (2026-12-08). A role id sets it, null clears it; with no key the team's
   *  default role stays as it is. et_teambuilder checks that the role is a default role or a role of this case. */
  @ApiProperty({ example: null, description: 'Default role of new members: role id, null (none) or absent (unchanged)', required: false })
  @ValidateIf((o) => o.nDefaultRoleid !== undefined && o.nDefaultRoleid !== null)
  @IsUUID()
  nDefaultRoleid?: string | null;

  /** Side of the team (2026-12-09): 'C' claimant, 'R' respondent, 'T' tribunal, 'S' service provider. A value sets it,
   *  null clears it; with no key the side stays as it is. A label only: it changes no permission. */
  @ApiProperty({ example: 'C', description: 'Side: C, R, T, S, null (not set) or absent (unchanged)', required: false })
  @ValidateIf((o) => o.cSide !== undefined && o.cSide !== null)
  @IsIn(['C', 'R', 'T', 'S'])
  cSide?: string | null;

  /** What the team does on the case (2026-12-09), up to 500 characters. Text sets it, null or blank clears it; with no
   *  key it stays as it is. */
  @ApiProperty({ example: '', description: 'Description: text up to 500 characters, null (none) or absent (unchanged)', required: false })
  @ValidateIf((o) => o.cDescription !== undefined && o.cDescription !== null)
  @IsString()
  @MaxLength(500)
  cDescription?: string | null;

  @IsItUUID()
  nMasterid?: string;

}



export class TeamBuilderRes {
  msg: Number;
  value: string;
  nTeamid?: string
  error?: any
}





export class TeamDeleteReq {

  @ApiProperty({ example: 0, description: 'Team id', required: true })
  @IsItUUID()
  nTeamid: string;

  /** The case the front end has open (People card, 2026-12-11): CaseAdminMiddleware reads it. The delete itself always
   *  runs in the team's own case (TeamMaster), never this one. */
  @ApiProperty({ description: 'Case id', required: false })
  @IsOptional()
  @IsItUUID()
  nCaseid?: string;

  @ApiProperty({ example: '', description: 'Permission', required: true })
  @IsString()
  @IsOptional()
  permission: string;

  @IsItUUID()
  nMasterid?: string;

}



export class TeamDeleteRes {
  msg: Number;
  value: string;
  nTeamid?: string
  error?: any
}

export class UserBuilderReq {

  @ApiProperty({ example: 0, description: 'User id', required: true })
  @IsOptional()
  @IsItUUID()
  nUserid: string;


  @ApiProperty({ example: '', description: 'First Name', required: true })
  @IsString()
  @IsNotEmpty()
  cFname: string;

  @ApiProperty({ example: '', description: 'Last Name', required: true })
  @IsString()
  @IsNotEmpty()
  cLname: string;

  @ApiProperty({ example: '', description: 'Email', required: true })
  @IsEmail()
  cEmail: Number;

  @ApiProperty({ example: '', description: 'Password', required: false })
  @IsOptional()
  @IsString()
  cPassword: string;

  @ApiProperty({ example: '', description: 'Profile', required: true })
  @IsString()
  @IsOptional()
  cProfile: string;

  @ApiProperty({ example: 0, description: 'Timezone', required: true })
  @IsNumber()
  @IsNotEmpty()
  nTZid: Number;

  @ApiProperty({ example: 0, description: 'Role id', required: false })
  @IsItUUID()
  @IsOptional()
  nRoleid: string;

  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  @IsOptional()
  nCaseid: string;


  @ApiProperty({ example: 0, description: 'Team id', required: false })
  @IsItUUID()
  @IsOptional()
  nTeamid: string;

  @ApiProperty({ example: 'E', description: "'N' create / 'E' edit (delete is team-setup/userdelete)", required: true })
  @IsString()
  @IsIn(['N', 'E'])
  permission: string;

  @IsItUUID()
  nMasterid?: string;

}

export class UserBuilderRes {
  msg: Number;
  value: string;
  nUserid?: string;
  nTeamid?: string;
  error?: any;
}


class UserDetail {
  @ApiProperty({ example: 0, description: 'User ID', required: true })
  @IsItUUID()
  u: string;

  @ApiProperty({ example: 0, description: 'Team ID', required: true })
  @IsItUUID()
  t: string;

  /** Case roles (2026-12-04): the role of a member new to the case (et_admin_case_teamsetup ignores it for a member
   *  already in the case; absent = Witness on a witness team, else Default User, as before).
   *  IsUUID, not IsItUUID: a malformed value ('', '0', 'null', text) is a 400, never silently dropped. */
  @ApiProperty({ description: 'Role ID in this case', required: false })
  @IsOptional()
  @IsUUID()
  r?: string;
}

export class teamSetup {
  @ApiProperty({ example: 0, description: 'Case ID', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ type: [UserDetail], description: 'User Details', required: true })
  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => UserDetail)
  jUsers: UserDetail[];

  @IsItUUID()
  nMasterid?: string;
}

export class teamSetupRes {
  msg: Number;
  value: string;
  error?: any;
}


export class UserDeleteReq {
  @ApiProperty({ example: 0, description: '' })
  @IsItUUID()
  nUserid: string;

  @IsItUUID()
  nMasterid?: string;

  @ApiProperty({ example: 'D', description: '' })
  @IsString()
  @IsIn(['D'])
  permission: string;
}


export class UserDeleteRes {
  msg: Number;
  value: string;
  error?: any;
}


export class TeamcolorRes {
  cClr?: string;
  msg?: Number;
  value?: string;
  error?: any;
}



/** POST team-setup/uimode — the caller switches their own UI mode. */
export class UiModeReq {

  @ApiProperty({ description: 'Case whose mode this signed-in user is changing', required: true })
  @IsItUUID()
  @IsNotEmpty()
  nCaseid: string;

  @ApiProperty({ example: 'E', description: "UI mode: 'E' Essential / 'A' Advanced", required: true })
  @IsString()
  @IsIn(['E', 'A'])
  cUIMode: 'E' | 'A';

  /** Injected from the JWT by the middleware — never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

export class UiModeRes {
  msg: number;
  value: string;
  cUIMode?: 'E' | 'A' | null;
  error?: any;
}

export class UiModeQuery {
  @ApiProperty({ description: 'Case whose mode to read' })
  @IsItUUID()
  @IsNotEmpty()
  nCaseid: string;

  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/* ----- Highlight colour preferences (owner 2026-11-23): one row per user and case, ids only ----- */

const HIGHLIGHT_ID = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
const HIGHLIGHT_ID_RE = new RegExp(`^${HIGHLIGHT_ID}$`, 'i');
const HIGHLIGHT_COMBO_RE = new RegExp(`^(team|private):${HIGHLIGHT_ID}(\\+${HIGHLIGHT_ID})+$`, 'i');
export const HIGHLIGHT_MAX_RANKED = 200;
export const HIGHLIGHT_MAX_COMBOS = 500;

/** jCombos: a plain object of at most 500 saved choices, each `team:<id>+<id>...` or `private:<id>+<id>...` naming one
 *  of the ids of its own combination. Anything else is refused before the database is reached. */
@ValidatorConstraint({ name: 'highlightCombos', async: false })
export class HighlightCombosConstraint implements ValidatorConstraintInterface {
  validate(value: unknown): boolean {
    if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
    const entries = Object.entries(value as Record<string, unknown>);
    if (entries.length > HIGHLIGHT_MAX_COMBOS) return false;
    return entries.every(([key, id]) => typeof id === 'string' && HIGHLIGHT_COMBO_RE.test(key)
      && key.slice(key.indexOf(':') + 1).toLowerCase().split('+').includes(id.toLowerCase()));
  }
  defaultMessage(): string { return 'jCombos must map a combination of Issue ids to one of those ids'; }
}

/** GET team-setup/highlight-prefs: the caller reads their own preferences for a case. */
export class HighlightPrefsQuery {
  @ApiProperty({ description: 'Case whose highlight preferences to read' })
  // Matches, not IsItUUID: IsItUUID lets a missing value through, and a case is required here.
  @Matches(HIGHLIGHT_ID_RE)
  nCaseid: string;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** POST team-setup/highlight-prefs: the caller saves their own preferences for a case. */
export class HighlightPrefsReq {
  @ApiProperty({ description: 'Case these preferences are for', required: true })
  // Matches, not IsItUUID: IsItUUID lets a missing value through, and a case is required here.
  @Matches(HIGHLIGHT_ID_RE)
  nCaseid: string;

  @ApiProperty({ description: 'The Highlight ranking is in use for this case', required: true })
  @IsBoolean()
  bOn: boolean;

  @ApiProperty({ example: 'D', description: "'D' Default ranking / 'M' My ranking", required: true })
  @IsIn(['D', 'M'])
  cMode: 'D' | 'M';

  @ApiProperty({ description: 'My ranking: Issue and Private Analysis Group ids, highest first; null = never set', required: false })
  @IsOptional()
  @IsArray()
  @ArrayMaxSize(HIGHLIGHT_MAX_RANKED)
  @ArrayUnique((id: unknown) => (typeof id === 'string' ? id.toLowerCase() : id))
  @Matches(HIGHLIGHT_ID_RE, { each: true })
  jMyOrder?: string[] | null;

  @ApiProperty({ description: 'Saved choices: {"team:<id>+<id>": "<id>"}', required: true })
  @Validate(HighlightCombosConstraint)
  jCombos: Record<string, string>;

  @ApiProperty({ description: 'The revision these preferences were read at (0 = none stored)', required: true })
  @IsInt()
  @Min(0)
  nRev: number;

  /** Injected from the JWT by the middleware, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

export class HighlightPrefsRes {
  /** 1 = read / saved; -1 = refused; -2 = saved from another window since it was read (the stored row comes back). */
  msg: number;
  value: string;
  bExists?: boolean;
  bOn?: boolean;
  cMode?: 'D' | 'M';
  jMyOrder?: string[] | null;
  jCombos?: Record<string, string>;
  nRev?: number;
}

/** GET team-setup/accesslimits - who in a case has an access end (case admin / super admin). */
export class AccessLimitListReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  /** Injected from the JWT by the middleware. */
  @IsItUUID()
  nMasterid?: string;
}

/**
 * Task 27 R4: the last valid day (YYYY-MM-DD, read in the case time zone by the server), or - kept for older clients -
 * a full ISO-8601 date-time with a time and an offset or Z (the SQL cast would also take words like 'now').
 */
const ACCESS_END_RE = /^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2}))?$/;

/** POST team-setup/accesslimit - set (a day or a date-time) or clear (null) a person's access end in a case. */
export class AccessLimitSetReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Person whose access is limited', required: true })
  @IsUUID()
  nUserid: string;

  /**
   * The key must always be sent: null clears the limit; a day (2027-01-14) is valid through the end of that day in the
   * case time zone; a date-time with time and offset (2027-01-14T23:59:59.000Z) is stored as sent.
   */
  @ApiProperty({ example: '2027-01-14', nullable: true, description: 'null clears; YYYY-MM-DD = last valid day in the case time zone; or ISO-8601 date-time with offset or Z', required: true })
  @ValidateIf((o) => o.dAccessEnd !== null)
  @IsString()
  @Matches(ACCESS_END_RE)
  @IsISO8601({ strict: true })
  dAccessEnd: string | null;

  /** Injected from the JWT by the middleware. */
  @IsItUUID()
  nMasterid?: string;
}

/** Case Users Import (owner 2026-12-10): at most this many people in one file (also checked by the browser and the function). */
export const CASE_MEMBERS_IMPORT_MAX_ROWS = 500;

/** One person of an import file, as typed: the function trims and matches each value. */
export class CaseMemberImportRowReq {
  @ApiProperty({ example: 2, description: 'Row number in the file (for the result list)', required: true })
  @IsInt()
  @Min(1)
  n: number;

  @ApiProperty({ example: 'ann@example.com', description: 'Email of an existing account', required: true })
  @IsString()
  @MaxLength(320)
  e: string;

  @ApiProperty({ example: 'Claimant', description: 'Team name in this case', required: true })
  @IsString()
  @MaxLength(200)
  t: string;

  @ApiProperty({ example: '', description: 'Case role name; empty = the team default role', required: true })
  @IsString()
  @MaxLength(200)
  r: string;

  @ApiProperty({ example: '', description: 'Access until: yyyy-mm-dd or dd/mm/yyyy, the last valid day in the case time zone; empty = none', required: true })
  @IsString()
  @MaxLength(40)
  d: string;
}

/** POST team-setup/members/bulk-add: adds people to a case (insert only); bDryRun checks the file without writing. */
export class CaseMembersBulkAddReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ example: true, description: 'true = check only, nothing is written', required: true })
  @IsBoolean()
  bDryRun: boolean;

  @ApiProperty({ description: 'A new id per Add click; the same id again returns the stored result (bReplay)', required: true })
  @IsUUID()
  cRequestId: string;

  @ApiProperty({ example: 'people.xlsx', description: 'File name, kept in the import log', required: false })
  @IsOptional()
  @IsString()
  @MaxLength(200)
  cFile?: string;

  @ApiProperty({ type: [CaseMemberImportRowReq], required: true })
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(CASE_MEMBERS_IMPORT_MAX_ROWS)
  @ValidateNested({ each: true })
  @Type(() => CaseMemberImportRowReq)
  jRows: CaseMemberImportRowReq[];

  /** Injected from the JWT by the middleware. */
  @IsItUUID()
  nMasterid?: string;
}

/** What happened to one row (or, on a dry run, what would happen). */
export type CaseMemberImportStatus =
  | 'ready' | 'added' | 'invalid_email' | 'duplicate_row' | 'account_not_found' | 'account_ambiguous' | 'account_inactive'
  | 'already_member' | 'team_not_found' | 'team_ambiguous' | 'role_not_found' | 'role_ambiguous' | 'role_not_allowed'
  | 'limit_not_allowed' | 'invalid_date' | 'old_changes';

export interface CaseMemberImportResultRow {
  n: number;
  e: string;
  nUserid: string | null;
  cName: string | null;
  cTeam: string | null;
  cRole: string | null;
  cStatus: CaseMemberImportStatus;
}

export interface CaseMembersBulkAddRes {
  msg: 1;
  bReplay: boolean;
  rows: CaseMemberImportResultRow[];
}

/** GET team-setup/members/export. */
export class CaseMembersExportReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  /** Injected from the JWT by the middleware. */
  @IsItUUID()
  nMasterid?: string;
}

/** GET team-setup/members/find (Add existing user by the exact email, 2026-12-11). */
export class CaseMemberFindReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ example: 'person@example.com', description: 'The exact email address of the person', required: true })
  @IsString()
  @MaxLength(320)
  cEmail: string;

  /** Injected from the JWT by the middleware. */
  @IsItUUID()
  nMasterid?: string;
}

export interface CaseMemberExportRow {
  cFname: string | null;
  cLname: string | null;
  cEmail: string | null;
  cTeam: string | null;
  cRole: string | null;
  dAccessEnd: string | null;
  nChanges: number;
}

export interface CaseMembersExportRes {
  msg: 1;
  cTimezone: string;
  rows: CaseMemberExportRow[];
}
