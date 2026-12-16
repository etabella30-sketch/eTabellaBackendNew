import { ApiProperty } from '@nestjs/swagger';
import { Transform } from 'class-transformer';
import { IsBoolean, IsInt, IsOptional, IsString, Matches, Max, MaxLength, Min } from 'class-validator';
import { IsItUUID } from '@app/global/decorator/is-uuid-nullable.decorator';

/** public.et_case_overview_summary (migration 2026-12-16a), called through executeRef. */
export const CASE_OVERVIEW_SUMMARY_SP = 'case_overview_summary';

/** public.et_case_overview_changes (migration 2026-12-16c), called through executeRef. */
export const CASE_OVERVIEW_CHANGES_SP = 'case_overview_changes';

/** Recent changes: how many rows when the request names no nLimit, and the most it may ask for. */
export const CHANGES_LIMIT_DEFAULT = 8;
export const CHANGES_LIMIT_MAX = 50;

/** public.et_case_keydate_list / _save / _remove (migration 2026-12-16b), called through executeRef. */
export const CASE_KEYDATE_LIST_SP = 'case_keydate_list';
export const CASE_KEYDATE_SAVE_SP = 'case_keydate_save';
export const CASE_KEYDATE_REMOVE_SP = 'case_keydate_remove';

/** The days a key date may fall on (YYYY-MM-DD, both included) and the longest title, in characters after trimming. */
export const KEYDATE_FIRST_DAY = '1900-01-01';
export const KEYDATE_LAST_DAY = '2200-12-31';
export const KEYDATE_TITLE_MAX = 200;

/**
 * GET case-overview/summary (Admin > Case > Overview, plan .superpowers/sdd/2026-12-16-case-overview, Task 2).
 * The scope (super admin: the whole case; Case Admin: their own teams) is never a field here: CaseOverviewService
 * works it out from the signed-in user, and forbidNonWhitelisted refuses a request that names it.
 */
export class OverviewSummaryReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  /** Set by the JWT middleware from the token, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;

  @ApiProperty({ description: "Today in the viewer's time zone, YYYY-MM-DD (for documents added today)", required: true })
  @Matches(/^\d{4}-\d{2}-\d{2}$/)
  cDay: string;

  @ApiProperty({ description: "The viewer's IANA time zone, e.g. Europe/London", required: true })
  @IsString()
  @MaxLength(64)
  cTz: string;
}

/** Who sees what: 'case' = every team of the case (super admin); 'team' = the caller's own active teams (Case Admin). */
export type OverviewScope = { readonly scope: 'case' | 'team'; readonly teamIds: readonly string[] };

/** One team's work in the case (no work table has a team column: the creator's active team, see the migration). */
export interface OverviewWorkRow {
  nTeamid: string;
  facts: number;
  qfacts: number;
  issues: number;
  claims: number;
  tasksOpen: number;
  tasksAll: number;
  tasksOverdue: number;
  participants: number;
  marks: number;
}

/** The function's "jSummary", as the service passes it on (work filtered to the scope's teams). */
export interface SummaryJson {
  documents: { total: number; pdf: number; other: number; bytes: number; addedToday: number; failed: number };
  pagination: { pdf: number; paginated: number; notPaginated: number; noTab: number };
  realtime: { sessions: number; published: number; drafts: number; live: number; lastStart: string | null };
  people: OverviewPeople;
  work: OverviewWorkRow[];
}

/**
 * The people figures of the summary (final review FI4): ACTIVE rows ("TeamRelation"."cStatus" 'A') only.
 * total / roles / overrides / teams are over the scope (every team for a super admin, the caller's own teams for a
 * Case Admin); sides are over every team of the case, as counts only (D1: never a team id or name).
 */
export interface OverviewPeople {
  signedInWeek: number;
  total: number;
  roles: number;
  overrides: number;
  teams: { nTeamid: string; people: number }[];
  sides: { cSide: OverviewSide; people: number }[];
}

export type OverviewSide = 'C' | 'R' | 'T' | 'S';

/**
 * GET case-overview/changes (Task 6): the newest changes of a case, read from the logs. Who: CaseOverviewService.scopeOf
 * (as the summary); the scope is never a field here, so forbidNonWhitelisted refuses a request that names it.
 */
export class OverviewChangesReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  /** Set by the JWT middleware from the token, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;

  @ApiProperty({
    description: `How many rows, a whole number from 1 to ${CHANGES_LIMIT_MAX} (default ${CHANGES_LIMIT_DEFAULT})`,
    required: false,
    example: CHANGES_LIMIT_DEFAULT,
  })
  @IsOptional()
  @Transform(({ value }) => (value === undefined || value === '' ? undefined : Number(value)), { toClassOnly: true })
  @IsInt()
  @Min(1)
  @Max(CHANGES_LIMIT_MAX)
  nLimit?: number;
}

/** One recent change: dWhen is an instant as ISO 8601 UTC text; cText is plain text (never HTML). */
export interface ChangeRow {
  cId: string;
  dWhen: string;
  cText: string;
}

/** One key date as the Overview gets it (a live row of public."CaseKeyDate"; dDate is the day, YYYY-MM-DD). */
export interface KeyDateRow {
  nKeydateid: string;
  dDate: string;
  cTitle: string;
  bDone: boolean;
}

/** GET case-overview/keydates (Task 5): the live key dates of a case. Who may read them: CaseOverviewService.scopeOf. */
export class KeyDatesReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  /** Set by the JWT middleware from the token, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/**
 * POST case-overview/keydate (Task 5): adds a key date (no nKeydateid) or changes a live one of THIS case. Who may:
 * CaseOverviewService.canEditKeyDates (D2). The day and the title are checked again in the service before the database
 * (a real calendar day 1900-01-01..2200-12-31; a title of 1 to 200 characters once trimmed, saved trimmed).
 */
export class KeyDateSaveReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ description: 'The key date to change; none or null adds one', required: false, nullable: true })
  @IsOptional()
  @IsItUUID()
  nKeydateid?: string | null;

  @ApiProperty({ description: 'The day, YYYY-MM-DD, from 1900-01-01 to 2200-12-31 (no time)', required: true })
  @IsString()
  @Matches(/^\d{4}-\d{2}-\d{2}$/)
  dDate: string;

  @ApiProperty({ description: 'Title: 1 to 200 characters once leading and trailing white space is trimmed', required: true })
  @IsString()
  cTitle: string;

  @ApiProperty({ description: 'Done', required: true })
  @IsBoolean()
  bDone: boolean;

  /** Set by the JWT middleware from the token, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}

/** POST case-overview/keydate/remove (Task 5): marks a live key date of THIS case removed (the row is kept). */
export class KeyDateRemoveReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ description: 'The key date to remove', required: true })
  @IsItUUID()
  nKeydateid: string;

  /** Set by the JWT middleware from the token, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;
}
